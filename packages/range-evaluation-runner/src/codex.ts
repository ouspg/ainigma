import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { once } from "node:events";
import { access, constants, mkdir, mkdtemp, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { delimiter, isAbsolute, join, resolve } from "node:path";
import { z } from "zod";
import { agentName } from "./chatgpt-oauth.ts";
import {
  chatgptTokenContext,
  PlanLimit,
  PlanUnavailable,
  SignInRequired,
  planIdentity,
  responseText,
  withChatGPT,
} from "./chatgpt.ts";
import { frames, readFrame, sendFrame } from "./frames.ts";
import { usageSchema, type Usage } from "./lifecycle.ts";
import {
  codexVersion,
  modelSelection,
  type ModelProvider,
  type ModelResponse,
  type ModelSelection,
} from "./model.ts";

function hostPath() {
  return (process.env["PATH"] ?? "").split(delimiter).filter(isAbsolute).slice(0, 128);
}

// Discovery checks the executable without launching a model or reading its user profile.
export async function codexExecutable(signal: AbortSignal) {
  for (const directory of hostPath()) {
    signal.throwIfAborted();
    const file = join(directory, "codex");
    try {
      if (!(await stat(file)).isFile()) continue;
      await access(file, constants.X_OK);
      return file;
    } catch (error) {
      const code = (error as NodeJS.ErrnoException).code;
      if (code !== "ENOENT" && code !== "ENOTDIR" && code !== "EACCES") throw error;
    }
  }
  return undefined;
}

const disabled = [
  "hooks",
  "shell_tool",
  "shell_snapshot",
  "apps",
  "plugins",
  "remote_plugin",
  "browser_use",
  "computer_use",
  "view_image",
  "image_generation",
  "memories",
  "goals",
  "skill_mcp_dependency_install",
  "code_mode",
  "unbounded_connection_retries",
];
function config(accessToken: string) {
  const context = chatgptTokenContext(accessToken);
  const base =
    context.mode === "codex"
      ? "https://chatgpt.com/backend-api/codex"
      : "https://api.openai.com/v1";
  return [
    'model_provider="openai_chatgpt_plan"',
    'model_providers.openai_chatgpt_plan.name="ChatGPT plan"',
    `model_providers.openai_chatgpt_plan.base_url="${base}"`,
    ...(context.mode === "codex"
      ? [
          `model_providers.openai_chatgpt_plan.http_headers={ "chatgpt-account-id" = "${context.accountId}", "originator" = "codex_cli_rs", "OpenAI-Beta" = "responses=experimental" }`,
        ]
      : []),
    'model_providers.openai_chatgpt_plan.env_key="ACCESS_TOKEN"',
    'model_providers.openai_chatgpt_plan.wire_api="responses"',
    "model_providers.openai_chatgpt_plan.requires_openai_auth=false",
    "model_providers.openai_chatgpt_plan.supports_websockets=false",
    "model_providers.openai_chatgpt_plan.request_max_retries=0",
    "model_providers.openai_chatgpt_plan.stream_max_retries=0",
    "project_doc_max_bytes=0",
    'web_search="disabled"',
    "agents.enabled=false",
    "tools.update_plan.enabled=false",
    "mcp_servers={}",
    "plugins._default.enabled=false",
    "apps._default.enabled=false",
    'history.persistence="none"',
    "analytics.enabled=false",
    "suppress_unstable_features_warning=true",
  ];
}

function args(accessToken: string) {
  return [
    "--no-daemon",
    "app-server",
    "--listen",
    "stdio://",
    "--strict-config",
    ...config(accessToken).flatMap((setting) => ["-c", setting]),
    ...disabled.flatMap((feature) => ["--disable", feature]),
    "--enable",
    "skip_host_skill_discovery",
  ];
}

const count = z.int().nonnegative();
const totals = z.object({
  inputTokens: count,
  cachedInputTokens: count,
  cacheWriteInputTokens: count.optional(),
  outputTokens: count,
  reasoningOutputTokens: count,
});
function measured(params: unknown): Usage {
  const {
    tokenUsage: { total },
  } = z.object({ tokenUsage: z.object({ total: totals }) }).parse(params);
  const counters = usageSchema.parse({
    input_tokens: total.inputTokens,
    output_tokens: total.outputTokens,
    cache_read_tokens: total.cachedInputTokens,
    ...(total.cacheWriteInputTokens === undefined
      ? {}
      : { cache_write_tokens: total.cacheWriteInputTokens }),
    reasoning_tokens: total.reasoningOutputTokens,
    tool_calls: 0,
  });
  // An empty app-server estimate is not a measurement.
  return total.inputTokens || total.outputTokens ? counters : { tool_calls: 0 };
}

const status = z.object({ httpStatusCode: z.int() });
function turnFailure(error: unknown): never {
  const { codexErrorInfo: info } = z
    .object({
      codexErrorInfo: z.union([
        z.string(),
        z.object({
          httpConnectionFailed: status.optional(),
          responseTooManyFailedAttempts: status.optional(),
        }),
      ]),
    })
    .parse(error);
  const http =
    typeof info === "string"
      ? undefined
      : (info.httpConnectionFailed?.httpStatusCode ??
        info.responseTooManyFailedAttempts?.httpStatusCode);
  if (http === 429 || info === "usageLimitExceeded") throw new PlanLimit();
  if (http === 401 || info === "unauthorized") throw new SignInRequired();
  if (http === 403 || http === 503) throw new PlanUnavailable();
  throw new Error("Codex turn failed");
}

const notification = z.object({
  method: z.string(),
  params: z.unknown(),
  id: z.never().optional(),
});
const item = z.object({ type: z.enum(["userMessage", "reasoning", "agentMessage"]) });
// The server echoes JSON-escaped input and its schema. Keep the smaller
// participant protocol limit unchanged.
const frameLimit = 256 * 1024;
async function turn(
  child: ChildProcessWithoutNullStreams,
  cwd: string,
  { model, effort }: ModelSelection,
  schema: z.ZodType,
  prompt: string,
  signal: AbortSignal,
): Promise<ModelResponse> {
  const events = frames(child.stdout, frameLimit);
  const send = (data: unknown) => sendFrame(child.stdin, data, signal, frameLimit);
  async function rpc(id: number, method: string, params: unknown) {
    await send({ id, method, params });
    const reply = z.object({
      id: z.literal(id),
      result: z.unknown(),
      error: z.never().optional(),
      method: z.never().optional(),
    });
    for (let i = 0; i < 16; i++) {
      const frame = await readFrame(events);
      const response = reply.safeParse(frame);
      if (response.success) return response.data.result;
      const event = notification.parse(frame);
      if (event.method === "remoteControl/status/changed")
        z.object({ status: z.literal("disabled") }).parse(event.params);
      else if (event.method !== "thread/started" && event.method !== "thread/status/changed")
        throw new Error("Unexpected RPC event");
    }
    throw new Error("Missing reply");
  }
  z.object({ userAgent: z.string().startsWith(agentName + "/" + codexVersion + " ") }).parse(
    await rpc(1, "initialize", {
      clientInfo: { name: agentName, title: agentName, version: "0.1.0" },
    }),
  );
  await send({ method: "initialized" });
  const modelProvider = "openai_chatgpt_plan";
  const {
    thread: { id: threadId },
  } = z
    .object({
      model: z.literal(model),
      modelProvider: z.literal(modelProvider),
      cwd: z.literal(cwd),
      approvalPolicy: z.literal("never"),
      sandbox: z.object({ type: z.literal("readOnly"), networkAccess: z.literal(false) }),
      instructionSources: z.tuple([]),
      thread: z.object({ id: z.uuid(), ephemeral: z.literal(true) }),
    })
    .parse(
      await rpc(2, "thread/start", {
        model,
        modelProvider,
        cwd,
        sandbox: "read-only",
        approvalPolicy: "never",
        ephemeral: true,
      }),
    );
  const {
    turn: { id: turnId },
  } = z.object({ turn: z.object({ id: z.uuid(), status: z.literal("inProgress") }) }).parse(
    await rpc(3, "turn/start", {
      threadId,
      effort,
      input: [{ type: "text", text: prompt, text_elements: [] }],
      outputSchema: z.toJSONSchema(schema),
    }),
  );
  const origin = z.object({ threadId: z.literal(threadId), turnId: z.literal(turnId) });
  const turnEvent = z.object({
    threadId: z.literal(threadId),
    turn: z.object({
      id: z.literal(turnId),
      status: z.string(),
      error: z.unknown().optional(),
      items: z.array(item).optional(),
    }),
  });
  let text: string | undefined;
  let usage: Usage | undefined;
  for (let i = 0; i < 8192; i++) {
    const { method, params } = notification.parse(await readFrame(events));
    switch (method) {
      case "account/rateLimits/updated":
      case "thread/status/changed":
        continue;
      case "turn/started":
        if (turnEvent.parse(params).turn.status !== "inProgress")
          throw new Error("Invalid turn start");
        continue;
      case "turn/completed": {
        const { turn: result } = turnEvent.parse(params);
        if (result.status === "failed") turnFailure(result.error);
        if (result.status !== "completed" || result.error != null)
          throw new Error("Incomplete turn");
        if (!text) throw new Error("Missing decision");
        child.stdin.end();
        if (!(await events.next()).done) throw new Error("Unexpected trailing event");
        return { text, usage: usage ?? { tool_calls: 0 } };
      }
    }
    origin.parse(params);
    switch (method) {
      case "item/started":
      case "item/completed": {
        const { item: entry } = z.object({ item: item.loose() }).parse(params);
        if (method === "item/completed" && entry.type === "agentMessage") {
          if (text !== undefined || (entry["phase"] != null && entry["phase"] !== "final_answer"))
            throw new Error("Ambiguous decision");
          text = responseText(z.string().parse(entry["text"]), schema);
        }
        break;
      }
      case "item/agentMessage/delta":
      case "item/reasoning/summaryTextDelta":
      case "item/reasoning/summaryPartAdded":
      case "item/reasoning/textDelta":
        break;
      case "thread/tokenUsage/updated":
        if (usage) throw new Error("Ambiguous accounting");
        usage = measured(params);
        break;
      case "error":
        turnFailure(z.object({ error: z.unknown() }).parse(params).error);
      default:
        throw new Error("Unexpected Codex event");
    }
  }
  throw new Error("Excessive Codex events");
}

// Only this process receives the short-lived access token. No personal Codex
// profile, operator environment, auth files or shared daemon are inherited.
async function invoke(
  dir: string,
  selection: ModelSelection,
  schema: z.ZodType,
  prompt: string,
  access: string,
  signal: AbortSignal,
): Promise<ModelResponse> {
  const cwd = join(dir, "work");
  const home = join(dir, ".codex");
  await mkdir(cwd);
  await mkdir(home);
  signal.throwIfAborted();
  const executable = await codexExecutable(signal);
  if (!executable) throw new Error("Codex is unavailable");
  signal.throwIfAborted();
  const child = spawn(executable, args(access), {
    cwd,
    detached: true,
    env: {
      HOME: dir,
      CODEX_HOME: home,
      ACCESS_TOKEN: access,
      PATH: hostPath().join(delimiter),
    },
  });
  let failed = false;
  let finished = false;
  function stop() {
    failed = true;
    if (child.pid === undefined || finished) return;
    try {
      process.kill(-child.pid, "SIGKILL");
    } catch {
      // The process group may already have exited. Still wait for close below.
      child.kill("SIGKILL");
    }
  }
  const closed = new Promise<number | null>((resolve) => {
    child.once("close", (code) => {
      finished = true;
      resolve(code);
    });
  });
  child.once("error", stop);
  child.stdin.once("error", stop);
  signal.addEventListener("abort", stop, { once: true });
  try {
    child.stderr.once("error", stop);
    child.stderr.resume();
    await once(child, "spawn", { signal });
    const result = await turn(child, cwd, selection, schema, prompt, signal);
    if ((await closed) !== 0 || failed) throw new Error("Unclean Codex exit");
    return result;
  } finally {
    signal.removeEventListener("abort", stop);
    if (!finished) stop();
    await closed;
  }
}

export function codex(
  requested: ModelSelection,
  schema: z.ZodType,
  token: (signal: AbortSignal) => Promise<string>,
): ModelProvider {
  const parsed = modelSelection.safeParse(requested);
  if (!parsed.success) throw new Error("Invalid Codex model");
  const selection = parsed.data;
  return {
    ...planIdentity(selection),
    infer(prompt, parent) {
      return withChatGPT(selection, prompt, parent, token, async (access, signal) => {
        const dir = await mkdtemp(resolve(tmpdir(), "ainigma-codex-"));
        try {
          return await invoke(dir, selection, schema, prompt, access, signal);
        } finally {
          await rm(dir, { recursive: true, force: true });
        }
      });
    },
  };
}
