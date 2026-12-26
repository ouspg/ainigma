import { execFile } from "node:child_process";
import { isAbsolute, join } from "node:path";
import { z } from "zod";
import { executionPolicy } from "./execution-policy.ts";
import { usageSchema } from "./lifecycle.ts";
import {
  chatRequestSchema,
  maxContentBytes,
  maxPlanFrameBytes,
  maxReasoningItems,
  maxThinkingBytes,
  maxToolCalls,
  modelSelection,
  reasoningItemSchema,
  toolCallSchema,
  type ChatRequest,
  type ModelProvider,
  type ModelResponse,
  type ModelSelection,
} from "./model.ts";
import { answer } from "./protocol.ts";

// Stable public codes cross the host bundle boundary. The controller stops the
// batch, settles the current trial and leaves later trials pending.
export class SignInRequired extends Error {
  readonly code = "PLAN_SIGN_IN";
}
export class PlanLimit extends Error {
  readonly code = "PLAN_LIMIT";
}
export class PlanUnavailable extends Error {
  readonly code = "PLAN_UNAVAILABLE";
}

const maxMessageBytes = maxPlanFrameBytes;
type Request = ModelSelection &
  (
    | { action: "complete"; prompt: string; schema?: object }
    | { action: "chat"; messages: ChatRequest["messages"]; tools: ChatRequest["tools"] }
    | { action: "prepare_codex" }
  );
const planAuthorization = z.discriminatedUnion("kind", [
  z.strictObject({
    kind: z.literal("trial"),
    key: z.string().regex(/^ra_[a-f0-9]{64}$/),
    run_id: z.uuid().lowercase(),
  }),
  z.strictObject({
    kind: z.literal("operator"),
    access_token: z.string().min(1).max(16_384),
  }),
]);
export type PlanAuthorization = z.infer<typeof planAuthorization>;

const failure = z.strictObject({
  error: z.enum([
    "limited",
    "sign_in_required",
    "unavailable",
    "invalid_selection",
    "inference_failed",
  ]),
});
const completion = z.strictObject({
  text: z.string().min(1),
  usage: usageSchema.refine((value) => value.tool_calls === 0),
});
const chatCompletion = z
  .strictObject({
    text: z.string().max(maxContentBytes),
    thinking: z.string().max(maxThinkingBytes).optional(),
    reasoning_items: z.array(reasoningItemSchema).min(1).max(maxReasoningItems).optional(),
    tool_calls: z.array(toolCallSchema).min(1).max(maxToolCalls).optional(),
    usage: usageSchema,
  })
  .refine((reply) => reply.text.length > 0 || (reply.tool_calls?.length ?? 0) > 0)
  .refine((reply) => reply.usage.tool_calls === (reply.tool_calls?.length ?? 0));
const grant = z.strictObject({
  access_token: z
    .string()
    .max(32_768)
    .regex(/^[\w.~/+-]+=*$/),
  account_id: z
    .string()
    .regex(/^[A-Za-z0-9._-]{1,255}$/)
    .optional(),
});
export type CodexGrant = z.infer<typeof grant>;

// One command per decision. Only the trusted Rust executable receives the
// database settings. Never return process diagnostics, raw bytes or parse errors.
async function command(
  authorization: PlanAuthorization,
  request: Request,
  signal: AbortSignal,
): Promise<unknown> {
  const binary =
    process.env["RANGE_API_BIN"] ??
    join(process.env["CARGO_TARGET_DIR"] ?? "", "debug", "ainigma-range-api");
  const url = process.env["RANGE_DATABASE_URL"];
  if (!isAbsolute(binary) || !url) throw new Error("Missing or invalid plan settings");
  const identity = planAuthorization.parse(authorization);
  const env = {
    RANGE_DATABASE_URL: url,
    ...(identity.kind === "operator"
      ? {
          RANGE_SUPABASE_URL: process.env["RANGE_SUPABASE_URL"],
          RANGE_PUBLISHABLE_KEY: process.env["RANGE_PUBLISHABLE_KEY"],
        }
      : {}),
  };
  const input = JSON.stringify({ authorization: identity, request });
  if (Buffer.byteLength(input) > maxMessageBytes) throw new Error("Oversized plan command");
  signal.throwIfAborted();
  const output = await new Promise<Buffer>((resolve, reject) => {
    let stopping = false;
    let grace: NodeJS.Timeout | undefined;
    const child = execFile(
      binary,
      ["plan"],
      {
        env,
        encoding: "buffer",
        killSignal: "SIGKILL",
        maxBuffer: maxMessageBytes,
      },
      (error, stdout) => {
        signal.removeEventListener("abort", stop);
        clearTimeout(grace);
        if (error || stopping) reject(new Error("Plan command failed"));
        else resolve(stdout);
      },
    );
    // Rust may need to finish saving a single-use refresh token. Wait for
    // close even when cancelled, with a hard limit on that final write.
    function stop() {
      if (stopping) return;
      stopping = true;
      if (child.kill("SIGTERM")) grace = setTimeout(() => child.kill("SIGKILL"), 60_000);
    }
    signal.addEventListener("abort", stop, { once: true });
    child.stdin!.once("error", stop);
    child.stdin!.end(input);
  });
  const reply: unknown = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(output));
  const result = failure.safeParse(reply);
  if (!result.success) return reply;
  switch (result.data.error) {
    case "limited":
      throw new PlanLimit();
    case "sign_in_required":
      throw new SignInRequired();
    case "unavailable":
      throw new PlanUnavailable();
    case "invalid_selection":
    case "inference_failed":
      throw new Error("ChatGPT inference failed");
  }
}

export function responseText(text: string, schema: z.ZodType | undefined) {
  if (schema === undefined) {
    if (Buffer.byteLength(text) > 64 * 1024) throw new Error("Oversized text");
    return text;
  }
  const decision = schema.parse(JSON.parse(answer.shape.text.parse(text)));
  return answer.shape.text.parse(JSON.stringify(decision));
}

type Turn = (
  selection: ModelSelection,
  prompt: string,
  signal: AbortSignal,
) => Promise<ModelResponse>;
type ChatTurn = (
  selection: ModelSelection,
  request: ChatRequest,
  signal: AbortSignal,
) => Promise<ModelResponse>;

function publicFailure(error: unknown, parent: AbortSignal, signal: AbortSignal): never {
  if (error instanceof PlanLimit)
    throw new PlanLimit("Check ChatGPT usage at https://chatgpt.com/settings/usage");
  if (error instanceof PlanUnavailable) throw new PlanUnavailable("ChatGPT plan unavailable");
  if (error instanceof SignInRequired)
    throw new SignInRequired("Connect ChatGPT in the operator catalog");
  if (parent.aborted) throw new Error("ChatGPT cancelled or timed out");
  if (signal.aborted)
    throw new Error(
      `ChatGPT turn timed out after ${executionPolicy.chatgpt_turn_seconds} seconds.`,
    );
  throw new Error("ChatGPT inference failed");
}

export function planProvider(
  requested: ModelSelection,
  name: "ChatGPT" | "Codex",
  turn: Turn,
  chatTurn?: ChatTurn,
): ModelProvider {
  const parsed = modelSelection.safeParse(requested);
  if (!parsed.success) throw new Error("Invalid " + name + " model");
  const selection = parsed.data;
  const turnMs = executionPolicy.chatgpt_turn_seconds * 1_000;
  return {
    id: "chatgpt:" + selection.model,
    ...(selection.effort === undefined ? {} : { effort: selection.effort }),
    async infer(prompt, parent) {
      const signal = AbortSignal.any([parent, AbortSignal.timeout(turnMs)]);
      try {
        signal.throwIfAborted();
        if (typeof prompt !== "string" || Buffer.byteLength(prompt) > 32 * 1024 || !prompt.trim())
          throw new Error("Invalid prompt");
        const response = await turn(selection, prompt, signal);
        signal.throwIfAborted();
        return response;
      } catch (error) {
        publicFailure(error, parent, signal);
      }
    },
    ...(chatTurn === undefined
      ? {}
      : {
          async chat(request: ChatRequest, parent: AbortSignal) {
            const signal = AbortSignal.any([parent, AbortSignal.timeout(turnMs)]);
            try {
              signal.throwIfAborted();
              const parsedRequest = chatRequestSchema.safeParse(request);
              if (!parsedRequest.success) throw new Error("Invalid chat request");
              const response = await chatTurn(selection, parsedRequest.data, signal);
              signal.throwIfAborted();
              return response;
            } catch (error) {
              publicFailure(error, parent, signal);
            }
          },
        }),
  };
}

export async function prepareCodex(
  authorization: PlanAuthorization,
  selection: ModelSelection,
  signal: AbortSignal,
): Promise<CodexGrant> {
  return grant.parse(
    await command(authorization, { action: "prepare_codex", ...selection }, signal),
  );
}

/** The direct path never receives a credential. Rust checks the selection and runs the turn. */
export function chatgpt(
  requested: ModelSelection,
  authorization: PlanAuthorization,
  schema?: z.ZodType,
): ModelProvider {
  return planProvider(
    requested,
    "ChatGPT",
    async (selection, prompt, signal) => {
      const reply = await command(
        authorization,
        {
          action: "complete",
          ...selection,
          prompt,
          ...(schema === undefined ? {} : { schema: z.toJSONSchema(schema) }),
        },
        signal,
      );
      const { text, usage } = completion.parse(reply);
      return { text: responseText(text, schema), usage };
    },
    async (selection, request, signal) => {
      const reply = await command(
        authorization,
        {
          action: "chat",
          ...selection,
          messages: request.messages,
          tools: request.tools,
        },
        signal,
      );
      const { text, thinking, reasoning_items, tool_calls, usage } = chatCompletion.parse(reply);
      return {
        text,
        ...(thinking === undefined ? {} : { thinking }),
        ...(reasoning_items === undefined ? {} : { reasoning_items }),
        ...(tool_calls === undefined ? {} : { tool_calls }),
        usage,
      };
    },
  );
}
