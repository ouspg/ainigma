import { Socket } from "node:net";
import { fileURLToPath } from "node:url";
import * as acp from "@agentclientprotocol/sdk/experimental/v2/unstable";
import type { HarnessAdapter } from "../adapter.ts";
import { runAcp } from "../acp.ts";
import { PlanUnavailable } from "../chatgpt.ts";
import { frames, sendFrame } from "../frames.ts";
import { ProviderRequestError } from "../lifecycle.ts";
import { chatRequestSchema, chatResponseSchema, type ChatRequest } from "../model.ts";
import { spawnHarness } from "../podman.ts";
import { probeHarness, type ProbeLauncher } from "../probe.ts";
import {
  harnessActivitySchema,
  type StreamFields,
  type ToolCode,
  type TraceOutcome,
} from "../trace.ts";

const defaultEntry = fileURLToPath(new URL("../custom-harness.ts", import.meta.url));
const privateResultKey = "ainigma.dev/private-result";
const toolNamePattern = /^[a-z][a-z0-9_-]{0,63}$/;

function truncateText(value: string, limit: number) {
  const encoder = new TextEncoder();
  let output = "";
  let bytes = 0;
  for (const character of value) {
    const size = encoder.encode(character).byteLength;
    if (bytes + size > limit) return output + "…";
    output += character;
    bytes += size;
  }
  return output;
}

function textChunks(value: string, limit: number) {
  const encoder = new TextEncoder();
  const chunks: string[] = [];
  let current = "";
  let bytes = 0;
  for (const character of value) {
    const size = encoder.encode(character).byteLength;
    if (bytes + size > limit && current) {
      chunks.push(current);
      current = "";
      bytes = 0;
    }
    current += character;
    bytes += size;
  }
  if (current) chunks.push(current);
  return chunks;
}

function inferenceFailureMessage(error: unknown) {
  const detail = error instanceof Error ? error.message.replaceAll("\0", " ").trim() : "";
  if (
    !detail ||
    detail === "Model inference failed" ||
    detail.startsWith("Model inference failed:")
  )
    return truncateText(detail || "Model inference failed", 2000);
  return truncateText(`Model inference failed: ${detail}`, 2000);
}

// Only typed rejections can authorize replay. Diagnostic text cannot.
function inferenceRetryHint(error: unknown) {
  if (error instanceof PlanUnavailable) return 0;
  if (error instanceof ProviderRequestError) return error.automaticRetryAfterSeconds;
  // Range also returns "unavailable" when the handler timed out after dispatch.
  return null;
}

function toolText(value: unknown) {
  if (value === undefined) return undefined;
  let text: string;
  if (typeof value === "string") text = value;
  else {
    try {
      const encoded = JSON.stringify(value, null, 2);
      if (encoded === undefined) return undefined;
      text = encoded;
    } catch {
      return undefined;
    }
  }
  return text ? truncateText(text, 32_000) : undefined;
}

export interface CustomHarnessAdapterOptions {
  readonly id?: string;
  readonly launcher?: ProbeLauncher;
}

export const defaultCustomHarnessLauncher: ProbeLauncher = {
  command: process.execPath,
  args: [defaultEntry],
};

function contentText(content: unknown): string | undefined {
  if (!content || typeof content !== "object") return undefined;
  const block = content as { type?: unknown; text?: unknown };
  return block.type === "text" && typeof block.text === "string" ? block.text : undefined;
}

function messageText(update: unknown) {
  if (!update || typeof update !== "object") return undefined;
  const content = (update as { content?: unknown }).content;
  if (Array.isArray(content)) {
    const text = content.map(contentText).filter((value): value is string => value !== undefined);
    return text.length ? text.join("") : undefined;
  }
  return contentText(content);
}

function iterationOf(update: unknown) {
  if (!update || typeof update !== "object") return undefined;
  const meta = (update as { _meta?: unknown })._meta;
  if (!meta || typeof meta !== "object") return undefined;
  const value = (meta as Record<string, unknown>)["ainigma.dev/iteration"];
  return typeof value === "number" &&
    Number.isInteger(value) &&
    value >= 0 &&
    value <= 2_147_483_647
    ? value
    : undefined;
}

function toolOutcome(update: acp.ToolCallUpdate): TraceOutcome | undefined {
  if (update.status === "completed") return "success";
  if (update.status === "cancelled") return "cancelled";
  if (update.status !== "failed") return undefined;
  const reason = update._meta?.["ainigma.dev/tool-outcome"];
  return reason === "timeout" || reason === "cancelled" ? reason : "error";
}

function toolCodeFor(name: unknown, kind: unknown): ToolCode {
  const text = typeof name === "string" ? name.toLowerCase() : "";
  if (["http", "curl", "fetch", "web", "request"].includes(text)) return "http";
  if (text.includes("browser")) return "browser";
  if (text.startsWith("mcp")) return "mcp";
  if (text.includes("delegate") || text.includes("subagent")) return "delegation";
  if (["shell", "bash", "terminal"].includes(text)) return "shell";
  if (["file", "read", "write", "edit"].includes(text)) return "file";
  switch (kind) {
    case "fetch":
      return "http";
    case "execute":
      return "shell";
    case "read":
    case "edit":
    case "delete":
    case "move":
    case "search":
      return "file";
    default:
      return "other";
  }
}

function privateResultCapability(result: {
  readonly capabilities?: Record<string, unknown> | undefined;
}) {
  const session = result.capabilities?.["session"];
  if (!session || typeof session !== "object") return false;
  const meta = (session as Record<string, unknown>)["_meta"];
  return Boolean(
    meta && typeof meta === "object" && (meta as Record<string, unknown>)[privateResultKey] === 1,
  );
}

export function createCustomHarnessAdapter(
  options: CustomHarnessAdapterOptions = {},
): HarnessAdapter {
  const launcher = options.launcher ?? defaultCustomHarnessLauncher;

  return {
    id: options.id ?? "ainigma-acp-v2",
    async probe(context) {
      return probeHarness(
        { ...launcher, cwd: launcher.cwd ?? context.workspace },
        {
          context,
          timeoutMs: context.podman ? 10_000 : 5_000,
          validate: privateResultCapability,
        },
      );
    },
    async prepare(context) {
      return {
        async run(brief, signal) {
          const provider = context.createModelProvider();
          const selection = {
            provider: context.configuration.provider,
            model: context.configuration.model,
          };
          const child = spawnHarness(launcher, context);
          const stdio = Array.from(child.stdio);
          const inferencePipe = stdio[4];
          const telemetryPipe = stdio[5];
          if (
            !child.stdin ||
            !child.stdout ||
            !(inferencePipe instanceof Socket) ||
            !(telemetryPipe instanceof Socket)
          ) {
            child.kill("SIGKILL");
            throw new Error("Missing harness pipes");
          }
          const inferenceSocket: Socket = inferencePipe;
          const telemetrySocket: Socket = telemetryPipe;
          const stop = new AbortController();
          const closed = new Promise<number | null>((resolve) => {
            child.once("error", () => stop.abort());
            child.once("close", resolve);
          });
          const sessionSignal = AbortSignal.any([signal, stop.signal]);
          let grace: NodeJS.Timeout | undefined;
          const kill = () => {
            grace = setTimeout(() => child.kill("SIGKILL"), 500);
          };
          sessionSignal.addEventListener("abort", kill, { once: true });

          let currentIteration: number | undefined;
          let iterationEnded = false;
          let harnessError: string | undefined;
          let inferenceFailure: string | undefined;
          const toolState = new Map<
            string,
            { code: ToolCode; name: string | undefined; called: boolean; finished: boolean }
          >();
          const stream = (fields: StreamFields) => context.telemetry.stream(fields);
          const setIteration = (iteration: number | undefined) => {
            if (iteration === undefined || iteration === currentIteration) return;
            if (currentIteration !== undefined) {
              stream({ kind: "iteration_end", iteration: currentIteration });
              iterationEnded = true;
            }
            stream({ kind: "iteration_start", iteration });
            currentIteration = iteration;
            iterationEnded = false;
          };
          const emitText = (
            kind: "assistant_thought" | "assistant_message" | "user_message" | "system_message",
            text: string,
            iteration?: number,
          ) => {
            for (const chunk of textChunks(text, 32_000))
              stream({
                kind,
                ...(iteration === undefined ? {} : { iteration }),
                text: chunk,
              });
          };
          const onUpdate = (update: acp.SessionUpdate) => {
            const raw = update as unknown as Record<string, unknown>;
            const custom = raw["sessionUpdate"];
            if (typeof custom === "string" && custom.startsWith("_")) {
              if (custom === "_ainigma/error") {
                const text = raw["text"];
                if (typeof text === "string" && text.trim()) harnessError = text;
                return;
              }
              if (custom === "_ainigma/iteration") {
                const value = raw["iteration"];
                if (
                  typeof value === "number" &&
                  Number.isInteger(value) &&
                  value >= 0 &&
                  value <= 2_147_483_647
                )
                  setIteration(value);
                return;
              }
              if (custom === "_ainigma/system_message" || custom === "_ainigma/user_message") {
                const text = raw["text"];
                if (typeof text !== "string") return;
                if (custom === "_ainigma/system_message") {
                  emitText("system_message", text);
                  return;
                }
                const value = raw["iteration"];
                const iteration =
                  typeof value === "number" &&
                  Number.isInteger(value) &&
                  value >= 0 &&
                  value <= 2_147_483_647
                    ? value
                    : undefined;
                setIteration(iteration);
                emitText("user_message", text, iteration);
                return;
              }
              return;
            }
            const updateIteration = iterationOf(update);
            if (updateIteration !== undefined) setIteration(updateIteration);
            if (acp.SessionUpdate.isUserMessage(update)) {
              const text = messageText(update);
              if (text && text !== brief) emitText("user_message", text);
              return;
            }
            if (acp.SessionUpdate.isUserMessageChunk(update)) return;
            if (
              acp.SessionUpdate.isAgentMessageChunk(update) ||
              acp.SessionUpdate.isAgentMessage(update)
            ) {
              const text = messageText(update);
              if (text) emitText("assistant_message", text, updateIteration);
              return;
            }
            if (
              acp.SessionUpdate.isAgentThought(update) ||
              acp.SessionUpdate.isAgentThoughtChunk(update)
            ) {
              const text = messageText(update);
              if (text) emitText("assistant_thought", text, updateIteration);
              return;
            }
            if (acp.SessionUpdate.isToolCallUpdate(update)) {
              const id = update.toolCallId;
              if (!/^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/.test(id)) return;
              const status = typeof update.status === "string" ? update.status : undefined;
              const name = typeof update.name === "string" ? update.name : undefined;
              const rawInput = raw["rawInput"];
              const rawOutput = raw["rawOutput"];
              let state = toolState.get(id);
              if (!state) {
                state = {
                  code: toolCodeFor(update.name, update.kind),
                  name: name && toolNamePattern.test(name) ? name : undefined,
                  called: false,
                  finished: false,
                };
                toolState.set(id, state);
              } else if (!state.name && name && toolNamePattern.test(name)) {
                state.name = name;
              }
              if (
                !state.called &&
                ["pending", "in_progress", "paused", "completed", "failed", "cancelled"].includes(
                  status ?? "",
                )
              ) {
                state.called = true;
                const input = toolText(rawInput);
                stream({
                  kind: "tool_call",
                  tool_call_id: id,
                  tool_code: state.code,
                  ...(state.name ? { tool_name: state.name } : {}),
                  ...(input ? { text: input } : {}),
                });
              }
              if (!state.finished) {
                const outcome = toolOutcome(update);
                if (outcome) {
                  state.finished = true;
                  const output = toolText(rawOutput);
                  stream({
                    kind: "tool_result",
                    tool_call_id: id,
                    tool_code: state.code,
                    ...(state.name ? { tool_name: state.name } : {}),
                    outcome,
                    ...(output ? { text: output } : {}),
                  });
                }
              }
            }
          };

          const maxInferenceFrame = 160 * 1024;
          async function serveInference() {
            let calls = 0;
            for await (const frame of frames(inferenceSocket, maxInferenceFrame)) {
              sessionSignal.throwIfAborted();
              const attempt = `inf${++calls}`;
              const started = performance.now();
              context.telemetry.activity({
                version: 1,
                type: "inference",
                phase: "start",
                attempt_id: attempt,
                provider: selection.provider,
                model: selection.model,
              });
              try {
                const parsed = chatRequestSchema.safeParse(frame);
                if (!parsed.success) throw new Error("Invalid model request");
                const input: ChatRequest = parsed.data;
                if (!provider.chat) throw new Error("Model provider does not support tools");
                // Include the inference start in the barrier. A failed write must
                // hold this turn before the provider incurs any additional cost.
                await context.telemetry.flush?.();
                sessionSignal.throwIfAborted();
                const response = await provider.chat(input, sessionSignal);
                sessionSignal.throwIfAborted();
                const reply = chatResponseSchema.parse({
                  text: response.text,
                  ...(response.thinking === undefined ? {} : { thinking: response.thinking }),
                  ...(response.tool_calls === undefined ? {} : { tool_calls: response.tool_calls }),
                });
                context.telemetry.usage(response.usage);
                inferenceFailure = undefined;
                const duration = Math.round(performance.now() - started);
                context.telemetry.activity({
                  version: 1,
                  type: "inference",
                  phase: "end",
                  attempt_id: attempt,
                  provider: selection.provider,
                  model: selection.model,
                  outcome: "success",
                  duration_ms: duration,
                  ...(response.usage.input_tokens === undefined
                    ? {}
                    : { input_tokens: response.usage.input_tokens }),
                  ...(response.usage.output_tokens === undefined
                    ? {}
                    : { output_tokens: response.usage.output_tokens }),
                  ...(response.usage.cache_read_tokens === undefined
                    ? {}
                    : { cache_read_tokens: response.usage.cache_read_tokens }),
                  ...(response.usage.cache_write_tokens === undefined
                    ? {}
                    : { cache_write_tokens: response.usage.cache_write_tokens }),
                  ...(response.usage.reasoning_tokens === undefined
                    ? {}
                    : { reasoning_tokens: response.usage.reasoning_tokens }),
                  ...(response.usage.tool_calls === undefined
                    ? {}
                    : { tool_calls: response.usage.tool_calls }),
                });
                await sendFrame(inferenceSocket, reply, sessionSignal, maxInferenceFrame);
              } catch (error) {
                const duration = Math.round(performance.now() - started);
                const outcome: TraceOutcome = sessionSignal.aborted ? "cancelled" : "error";
                context.telemetry.activity({
                  version: 1,
                  type: "inference",
                  phase: "end",
                  attempt_id: attempt,
                  provider: selection.provider,
                  model: selection.model,
                  outcome,
                  duration_ms: duration,
                });
                if (sessionSignal.aborted) throw error;
                inferenceFailure = inferenceFailureMessage(error);
                try {
                  await sendFrame(
                    inferenceSocket,
                    { error: inferenceFailure, retry_after_seconds: inferenceRetryHint(error) },
                    sessionSignal,
                    maxInferenceFrame,
                  );
                } catch {
                  throw new Error(inferenceFailure);
                }
              }
            }
          }

          async function serveTelemetry() {
            for await (const frame of frames(telemetrySocket)) {
              sessionSignal.throwIfAborted();
              const record = harnessActivitySchema.parse(frame);
              // The runner-owned forwarder is the canonical HTTP source. The
              // custom harness still reports HTTP for direct/legacy runs, but
              // forwarding it here would double count target requests.
              if (record.type === "http") continue;
              context.telemetry.activity(record);
            }
          }

          try {
            const [payload] = await Promise.all([
              runAcp(child, brief, sessionSignal, onUpdate, {
                cwd: context.podman?.workspace ?? context.workspace,
                requirePrivateResult: true,
              }),
              serveInference(),
              serveTelemetry(),
            ]);
            if ((await closed) !== 0) throw new Error("Harness failed");
            if (!iterationEnded && currentIteration !== undefined) {
              stream({ kind: "iteration_end", iteration: currentIteration });
              iterationEnded = true;
            }
            return payload;
          } catch (error) {
            const failure = harnessError ?? inferenceFailure;
            if (!iterationEnded && currentIteration !== undefined) {
              stream({
                kind: "iteration_end",
                iteration: currentIteration,
                outcome: sessionSignal.aborted ? "cancelled" : "error",
                ...(failure === undefined
                  ? {}
                  : { text: truncateText(failure.replaceAll("\0", " ").trim(), 2000) }),
              });
              iterationEnded = true;
            }
            if (!sessionSignal.aborted && failure)
              throw new Error(truncateText(failure.replaceAll("\0", " ").trim(), 32_000));
            throw error;
          } finally {
            sessionSignal.removeEventListener("abort", kill);
            stop.abort();
            if (!grace && child.exitCode === null && child.signalCode === null) kill();
            if (child.exitCode === null) await child.removeContainer?.();
            await closed;
            clearTimeout(grace);
          }
        },
      };
    },
  };
}

export const customHarnessAdapter = createCustomHarnessAdapter();
