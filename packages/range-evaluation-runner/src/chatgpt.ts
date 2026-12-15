import { createParser } from "eventsource-parser";
import { decodeJwt } from "jose";
import { z } from "zod";
import type { components } from "@ainigma/range-client";
import { PlanDisabled } from "./chatgpt-oauth.ts";
import { usageSchema } from "./lifecycle.ts";
import {
  catalogId,
  codexVersion,
  modelSelection,
  ProviderLimit,
  reasoningEffort,
  type ModelProvider,
  type ModelResponse,
  type ModelSelection,
} from "./model.ts";
import { answer } from "./protocol.ts";

type Model = components["schemas"]["Catalog"]["providers"][number]["models"][number];
const listed = z.object({
  slug: catalogId,
  display_name: z
    .string()
    .regex(/^[a-zA-Z0-9+._()-](?:[a-zA-Z0-9 +._()-]{0,126}[a-zA-Z0-9+._()-])?$/),
  default_reasoning_level: reasoningEffort.nullish(),
  supported_reasoning_levels: z
    .array(z.object({ effort: reasoningEffort }))
    .max(16)
    .nullish(),
  is_default: z.boolean().optional(),
});
const models = z.object({
  models: z.array(z.looseObject({ visibility: z.string().optional() })).max(512),
});
const codexAccountId = z.string().regex(/^[A-Za-z0-9._-]{1,255}$/);

export type ChatGptTokenContext = { mode: "plan" } | { mode: "codex"; accountId: string };

export function chatgptTokenContext(accessToken: string): ChatGptTokenContext {
  let claims: ReturnType<typeof decodeJwt>;
  try {
    claims = decodeJwt(accessToken);
  } catch {
    return { mode: "plan" };
  }
  if (typeof claims["client_id"] !== "string" || !claims["client_id"].startsWith("app_"))
    return { mode: "plan" };
  const auth = z
    .looseObject({ chatgpt_account_id: codexAccountId.optional() })
    .safeParse(claims["https://api.openai.com/auth"]);
  if (!auth.success || !auth.data.chatgpt_account_id)
    throw new Error("Invalid ChatGPT access token");
  return { mode: "codex", accountId: auth.data.chatgpt_account_id };
}

// Stable public codes cross the host bundle boundary. The controller must
// stop the plan, settle the current trial and leave later ones pending.
export class SignInRequired extends Error {
  readonly code = "PLAN_SIGN_IN";
}
export class PlanLimit extends ProviderLimit {
  readonly code = "PLAN_LIMIT";
}
export class PlanUnavailable extends Error {
  readonly code = "PLAN_UNAVAILABLE";
}

// Plan grants use the public API; validated Codex-managed grants use Codex's
// account-scoped backend. Never inherit provider endpoints, ambient API keys,
// conversation state or retry policies from a CLI.
async function request(
  path: "models" | "responses",
  accessToken: string,
  signal: AbortSignal,
  body?: string,
) {
  const format = path === "models" ? "application/json" : "text/event-stream";
  const context = chatgptTokenContext(accessToken);
  const url =
    context.mode === "codex"
      ? "https://chatgpt.com/backend-api/codex/" +
        path +
        (path === "models" ? "?client_version=" + codexVersion : "")
      : "https://api.openai.com/v1/" + path;
  const result = await fetch(url, {
    ...(body === undefined ? {} : { method: "POST", body }),
    headers: {
      authorization: "Bearer " + accessToken,
      accept: format,
      "content-type": "application/json",
      ...(context.mode === "codex" && {
        "chatgpt-account-id": context.accountId,
        originator: "codex_cli_rs",
        "OpenAI-Beta": "responses=experimental",
        "User-Agent": "codex_cli_rs/" + codexVersion,
      }),
    },
    signal,
    redirect: "error",
    cache: "no-store",
    credentials: "omit",
  });
  if (
    result.status !== 200 ||
    result.headers.get("content-type")?.split(";")[0] !== format ||
    !result.body
  ) {
    await result.body?.cancel();
    if (result.status === 401) throw new SignInRequired();
    if (result.status === 429) throw new PlanLimit();
    if (result.status === 403 || result.status === 503) throw new PlanUnavailable();
    throw new Error("ChatGPT request failed");
  }
  return result.body;
}

// Bound decoded data as well as elapsed time. The models response can include
// large provider instructions. Nothing outside our projection enters the UI.
async function consume(stream: ReadableStream<Uint8Array>, feed: (chunk: string) => void) {
  const decoder = new TextDecoder("utf-8", { fatal: true });
  const reader = stream.getReader();
  let bytes = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if ((bytes += value.length) > 4 * 1024 * 1024) throw new Error("Oversized response");
      feed(decoder.decode(value, { stream: true }));
    }
    feed(decoder.decode());
  } finally {
    await reader.cancel();
  }
}

export async function listModels(accessToken: string, parent: AbortSignal): Promise<Model[]> {
  const signal = AbortSignal.any([parent, AbortSignal.timeout(8000)]);
  try {
    const source = await request("models", accessToken, signal);
    let json = "";
    await consume(source, (chunk) => {
      json += chunk;
    });
    const result: Model[] = [];
    const ids = new Set<string>();
    for (const entry of models.parse(JSON.parse(json)).models) {
      if (entry.visibility !== undefined && entry.visibility !== "list") continue;
      const model = listed.parse(entry);
      const efforts = model.supported_reasoning_levels?.map((level) => level.effort) ?? [];
      const fallback = model.default_reasoning_level ?? null;
      if (
        ids.has(model.slug) ||
        result.length >= 256 ||
        new Set(efforts).size !== efforts.length ||
        (fallback !== null && efforts.length && !efforts.includes(fallback)) ||
        (model.is_default && result.some((item) => item.is_default))
      )
        throw new Error("Inconsistent models");
      ids.add(model.slug);
      result.push({
        id: model.slug,
        name: model.display_name,
        is_default: model.is_default ?? false,
        efforts,
        default_effort: efforts.length ? fallback : null,
      });
    }
    return result;
  } catch (error) {
    if (
      error instanceof SignInRequired ||
      error instanceof PlanLimit ||
      error instanceof PlanUnavailable
    )
      throw error;
    throw new Error("ChatGPT catalog unavailable");
  }
}

const counter = z.int().nonnegative();
const measurements = z.object({
  input_tokens: counter.nullish(),
  output_tokens: counter.nullish(),
  input_tokens_details: z
    .object({ cached_tokens: counter.nullish(), cache_write_tokens: counter.nullish() })
    .nullish(),
  output_tokens_details: z.object({ reasoning_tokens: counter.nullish() }).nullish(),
});
const complete = z.object({
  status: z.literal("completed"),
  model: catalogId,
  reasoning: z.object({ effort: reasoningEffort.nullish() }).nullish(),
  usage: measurements.nullish(),
  output: z
    .array(
      z.discriminatedUnion("type", [
        z.object({ type: z.literal("reasoning") }),
        z.object({
          type: z.literal("message"),
          role: z.literal("assistant"),
          status: z.literal("completed"),
          content: z.tuple([z.object({ type: z.literal("output_text"), text: z.string().min(1) })]),
        }),
      ]),
    )
    .max(16),
});
export function responseText(text: string, schema: z.ZodType | undefined) {
  if (schema === undefined) {
    if (Buffer.byteLength(text) > 64 * 1024) throw new Error("Oversized text");
    return text;
  }
  const decision = schema.parse(JSON.parse(answer.shape.text.parse(text)));
  return answer.shape.text.parse(JSON.stringify(decision));
}

function completion(
  response: unknown,
  { model, effort }: ModelSelection,
  schema: z.ZodType | undefined,
): ModelResponse {
  const { output, usage, reasoning, model: observed } = complete.parse(response);
  const messages = output.filter((item) => item.type === "message");
  if (observed !== model || messages.length !== 1) throw new Error("Ambiguous response");
  if (effort !== undefined && reasoning?.effort != null && reasoning.effort !== effort)
    throw new Error("Unexpected reasoning effort");
  const text = responseText(messages[0]!.content[0].text, schema);
  const totals = {
    input_tokens: usage?.input_tokens,
    output_tokens: usage?.output_tokens,
    cache_read_tokens: usage?.input_tokens_details?.cached_tokens,
    cache_write_tokens: usage?.input_tokens_details?.cache_write_tokens,
    reasoning_tokens: usage?.output_tokens_details?.reasoning_tokens,
    tool_calls: 0,
  };
  return {
    text,
    usage: usageSchema.parse(
      Object.fromEntries(Object.entries(totals).filter(([, v]) => v != null)),
    ),
  };
}

const event = z.object({
  type: z.string(),
  response: z.unknown().optional(),
  code: z.string().nullish(),
});
async function streamResult(
  stream: ReadableStream<Uint8Array>,
  selection: ModelSelection,
  schema: z.ZodType | undefined,
) {
  let result: ModelResponse | undefined;
  let count = 0;
  const parser = createParser({
    maxBufferSize: 256 * 1024,
    onError() {
      throw new Error("Invalid stream");
    },
    onEvent({ data, event: name }) {
      if (++count > 8192) throw new Error("Too many events");
      if (data === "[DONE]" && result) return;
      const frame = event.parse(JSON.parse(data));
      if (result || (name && name !== frame.type)) throw new Error("Unexpected event");
      if (frame.type === "response.completed") {
        result = completion(frame.response, selection, schema);
      } else if (
        frame.type === "error" ||
        frame.type === "response.failed" ||
        frame.type === "response.incomplete"
      ) {
        const code =
          frame.code ??
          z.object({ error: z.object({ code: z.string() }) }).safeParse(frame.response).data?.error
            .code;
        if (code === "subscription_sharing_usage_limit_exceeded") throw new PlanLimit();
        if (code === "subscription_sharing_usage_unavailable") throw new PlanUnavailable();
        if (code === "subscription_sharing_invalid_user") throw new SignInRequired();
        throw new Error("Incomplete response");
      }
    },
  });
  let tail = "";
  await consume(stream, (chunk) => {
    tail = (tail + chunk).slice(-4);
    parser.feed(chunk);
  });
  if (!result || !/(?:\r?\n\r?\n|\r\r)$/.test(tail)) throw new Error("Interrupted response");
  return result;
}

function checkModel(selection: ModelSelection) {
  const result = modelSelection.safeParse(selection);
  if (!result.success) throw new Error("Invalid ChatGPT model");
  return result.data;
}

export function planIdentity({ model, effort }: ModelSelection) {
  return { id: "chatgpt:" + model, ...(effort === undefined ? {} : { effort }) };
}

/** Recheck the selected model for each turn before handing the grant to a trusted local caller. */
export async function withChatGPT<T>(
  selection: ModelSelection,
  prompt: string,
  parent: AbortSignal,
  token: (signal: AbortSignal) => Promise<string>,
  run: (access: string, signal: AbortSignal) => Promise<T>,
): Promise<T> {
  const signal = AbortSignal.any([parent, AbortSignal.timeout(90_000)]);
  try {
    signal.throwIfAborted();
    const { model, effort } = checkModel(selection);
    if (typeof prompt !== "string" || Buffer.byteLength(prompt) > 32768 || !prompt.trim())
      throw new Error("Invalid prompt");
    const access = await token(signal);
    signal.throwIfAborted();
    const current = (await listModels(access, signal)).find((item) => item.id === model);
    if (!current || (effort !== undefined && !current.efforts.includes(effort)))
      throw new Error("Model or effort unavailable");
    signal.throwIfAborted();
    const result = await run(access, signal);
    signal.throwIfAborted();
    return result;
  } catch (error) {
    if (error instanceof PlanLimit)
      throw new PlanLimit("Check ChatGPT usage at https://chatgpt.com/settings/usage");
    if (error instanceof PlanUnavailable) throw new PlanUnavailable("ChatGPT plan unavailable");
    if (error instanceof SignInRequired || error instanceof PlanDisabled)
      throw new SignInRequired("Connect ChatGPT in the operator catalog");
    throw new Error(signal.aborted ? "ChatGPT cancelled or timed out" : "ChatGPT inference failed");
  }
}

/** One fresh, tool-free response, optionally constrained by a decision schema. */
export function chatgpt(
  requested: ModelSelection,
  schema: z.ZodType | undefined,
  token: (signal: AbortSignal) => Promise<string>,
): ModelProvider {
  const selection = checkModel(requested);
  const { model, effort } = selection;
  return {
    ...planIdentity(selection),
    infer(prompt, parent) {
      return withChatGPT(selection, prompt, parent, token, async (access, signal) => {
        const source = await request(
          "responses",
          access,
          signal,
          JSON.stringify({
            model,
            reasoning: effort === undefined ? undefined : { effort },
            input: [{ role: "user", content: prompt }],
            store: false,
            stream: true,
            tools: [],
            text:
              schema === undefined
                ? undefined
                : {
                    format: {
                      type: "json_schema",
                      name: "decision",
                      schema: z.toJSONSchema(schema),
                      strict: true,
                    },
                  },
          }),
        );
        return streamResult(source, selection, schema);
      });
    },
  };
}
