import type { ChildProcess } from "node:child_process";
import { randomUUID } from "node:crypto";
import { Socket } from "node:net";
import { isAbsolute } from "node:path";
import { Readable, Writable } from "node:stream";
import { finished } from "node:stream/promises";
import * as acp from "@agentclientprotocol/sdk/experimental/v2/unstable";
import { z } from "zod";
import { executionPolicy } from "./execution-policy.ts";
import { frames, readFrame, sendFrame } from "./frames.ts";

const privateResult = "ainigma.dev/private-result";
const resultVersion = 1;
const implementationVersion = "0.1.0";
const defaultCwd = "/evaluation";
const maxMessageBytes = executionPolicy.acp_message_bytes;
const maxInputBytes = executionPolicy.acp_session_bytes;
const maxInputLines = executionPolicy.acp_session_lines;
const byteLimit = z.uint32().positive().max(maxInputBytes).default(maxInputBytes);
const lineLimit = z.uint32().positive().max(maxInputLines).default(maxInputLines);
const sessionIdentity = z.string().min(1).max(1024);
const envelope = z.strictObject({
  version: z.literal(resultVersion),
  sessionId: sessionIdentity,
  payload: z.string().min(1),
});

type ResultValue = string | z.output<typeof envelope>;

export interface RunAcpOptions {
  /** Working directory to pass to `session/new`. Defaults to `/evaluation`. */
  readonly cwd?: string;
  /** Client capabilities advertised in `initialize`. */
  readonly capabilities?: acp.ClientCapabilities;
  /** Extra session setup fields. The runner controls `cwd`. */
  readonly session?: Omit<acp.NewSessionRequest, "cwd">;
  /**
   * Require the custom-harness private-result capability and read fd 3.
   * Native ACP harnesses that use another explicit result channel set this
   * to false and provide `result`.
   */
  readonly requirePrivateResult?: boolean;
  /** Explicit private result from a runner-owned channel such as an MCP tool. */
  readonly result?: Promise<string>;
  readonly onInitialize?: (response: acp.InitializeResponse) => void;
  readonly onState?: (update: acp.StateUpdate, sessionId: string) => void;
  /** Stop the session as soon as an explicit result arrives instead of waiting for idle. */
  readonly stopOnResult?: boolean;
  /** Adapters may only tighten the runner's ACP input limits. */
  readonly maxInputBytes?: number;
  readonly maxInputLines?: number;
}

function transport(
  output: Writable,
  input: Readable,
  onUpdate?: () => void,
  limits: {
    readonly bytes: number;
    readonly lines: number;
    readonly onExceeded?: (message: string) => void;
  } = {
    bytes: maxInputBytes,
    lines: maxInputLines,
  },
): acp.Stream {
  // The SDK limits each line but eagerly queues messages. Bound the whole
  // conversation before parsing, including floods of tiny lines.
  let bytes = 0;
  let lines = 0;
  const reader = Readable.toWeb(input, { strategy: { highWaterMark: 1 } }).getReader();
  const bounded = new ReadableStream<Uint8Array>({
    async pull(controller) {
      const read = await reader.read();
      if (read.done) return controller.close();
      const chunk: unknown = read.value;
      if (!(chunk instanceof Uint8Array)) throw new Error("Invalid ACP stream");
      bytes += chunk.byteLength;
      for (const byte of chunk) if (byte === 10) lines++;
      if (bytes > limits.bytes || lines > limits.lines) {
        const limit = bytes > limits.bytes ? `${limits.bytes} bytes` : `${limits.lines} lines`;
        const message = `ACP session input exceeded ${limit}.`;
        limits.onExceeded?.(message);
        await reader.cancel();
        throw new Error(message);
      }
      controller.enqueue(chunk);
    },
    cancel: () => reader.cancel(),
  });
  const stream = acp.ndJsonStream(Writable.toWeb(output), bounded, { maxMessageBytes });
  // Reject unsolicited responses before the SDK can log a peer-controlled ID.
  const pending = new Set<acp.JsonRpcId>();
  const writer = stream.writable.getWriter();
  return {
    writable: new WritableStream({
      write(message) {
        if ("method" in message && "id" in message) pending.add(message.id);
        return writer.write(message);
      },
    }),
    readable: stream.readable.pipeThrough(
      new TransformStream({
        transform(message, controller) {
          if ("method" in message) {
            if (message.method === "session/update") onUpdate?.();
          } else if (!pending.delete(message.id)) {
            throw new Error("Unsolicited ACP response");
          }
          controller.enqueue(message);
        },
      }),
    ),
  };
}

async function receiveResult(stream: Readable) {
  const input = frames(stream);
  const answer = envelope.parse(await readFrame(input));
  if (!(await input.next()).done) throw new Error("Duplicate private result");
  return answer;
}

function contentText(content: unknown): string | undefined {
  if (Array.isArray(content)) {
    let text = "";
    for (const block of content) {
      if (!block || typeof block !== "object") return undefined;
      const value = block as { type?: unknown; text?: unknown };
      if (value.type !== "text" || typeof value.text !== "string") return undefined;
      text += value.text;
    }
    return text;
  }
  if (!content || typeof content !== "object") return undefined;
  const block = content as { type?: unknown; text?: unknown };
  return block.type === "text" && typeof block.text === "string" ? block.text : undefined;
}

function promptText(content: readonly acp.ContentBlock[] | null | undefined) {
  const block = content?.[0];
  return content?.length === 1 && block && acp.ContentBlock.isText(block) ? block.text : undefined;
}

function parseCwd(value: string | undefined) {
  const cwd = value ?? defaultCwd;
  if (!isAbsolute(cwd) || cwd.includes("\0")) throw new Error("Invalid ACP working directory");
  return cwd;
}

export interface ServeContext {
  readonly client: acp.AgentContext;
  readonly sessionId: string;
  readonly messageId: string;
}

/** One fresh prompt. The owner enforces the deadline and verifies child exit. */
export async function runAcp(
  child: ChildProcess,
  prompt: string,
  signal: AbortSignal,
  onUpdate?: (update: acp.SessionUpdate, sessionId: string) => void,
  options: RunAcpOptions = {},
): Promise<string> {
  const result = child.stdio[3];
  const requirePrivateResult = options.requirePrivateResult ?? true;
  if (!child.stdin || !child.stdout) throw new Error("Missing ACP pipes");
  if (requirePrivateResult && !options.result && !(result instanceof Readable))
    throw new Error("Missing ACP result pipe");
  const cwd = parseCwd(options.cwd);
  let inputFailure: string | undefined;

  let sessionId: string | undefined;
  const sessions = new Set<string>();
  let userMessageId: string | undefined;
  let userText = "";
  let userSawFullMessage = false;
  let phase: "waiting" | "running" | "idle" = "waiting";
  let promptActive = false;
  let closing = false;
  // The SDK drops malformed notifications. Reconcile received updates with
  // the ones it validated before accepting a result from this session.
  let pendingUpdates = 0;
  const idle = Promise.withResolvers<void>();
  const failed = Promise.withResolvers<never>();
  const fail = () => failed.reject(new Error("ACP session interrupted"));

  const addAnnouncedChild = (update: acp.SessionUpdate) => {
    if (!acp.SessionUpdate.isSubagentUpdate(update)) return true;
    const childId = update.sessionId;
    if (typeof childId !== "string" || !childId || childId === sessionId || childId.length > 1024)
      return false;
    sessions.add(childId);
    return true;
  };

  const emitState = (update: acp.StateUpdate, source: string) => {
    try {
      options.onState?.(update, source);
    } catch {
      fail();
      return;
    }
    if (source !== sessionId || !promptActive || closing) return;
    if (acp.StateUpdate.isRunning(update)) {
      if (phase === "idle") return fail();
      phase = "running";
      return;
    }
    if (acp.StateUpdate.isIdle(update)) {
      if (phase === "waiting") return fail();
      if (update.stopReason !== "end_turn") return fail();
      phase = "idle";
      idle.resolve();
    }
  };

  const connection = acp
    .client()
    .onRequest("session/request_permission", () => ({ outcome: { outcome: "cancelled" } }))
    .onNotification("session/update", ({ params: { sessionId: source, update } }) => {
      pendingUpdates--;
      if (!sessionId) return fail();
      const root = source === sessionId;
      if (!root && !sessions.has(source)) return fail();
      try {
        onUpdate?.(update, source);
      } catch {
        return fail();
      }
      if (root) {
        if (!addAnnouncedChild(update)) return fail();
        if (!promptActive || closing) {
          if (acp.SessionUpdate.isStateUpdate(update)) emitState(update, source);
          return;
        }
        if (acp.SessionUpdate.isUserMessage(update)) {
          const text = contentText(update.content);
          if (userMessageId !== undefined || userSawFullMessage || text === undefined)
            return fail();
          userMessageId = update.messageId;
          userText = text;
          userSawFullMessage = true;
        } else if (acp.SessionUpdate.isUserMessageChunk(update)) {
          const text = contentText(update.content);
          if (userSawFullMessage || text === undefined) return fail();
          if (userMessageId === undefined) userMessageId = update.messageId;
          else if (userMessageId !== update.messageId) return fail();
          userText += text;
        } else if (acp.SessionUpdate.isStateUpdate(update)) {
          emitState(update, source);
        }
      } else {
        if (!addAnnouncedChild(update)) return fail();
        if (acp.SessionUpdate.isStateUpdate(update)) emitState(update, source);
      }
    })
    .connect(
      transport(child.stdin, child.stdout, () => pendingUpdates++, {
        bytes: byteLimit.parse(options.maxInputBytes),
        lines: lineLimit.parse(options.maxInputLines),
        onExceeded(message) {
          inputFailure = message;
        },
      }),
    );
  const { agent } = connection;
  const stopped = AbortSignal.any([signal, connection.signal]);
  stopped.addEventListener("abort", fail, { once: true });

  let privatePipe: Readable | undefined;
  let resultPromise: Promise<ResultValue> | undefined = options.result;
  if (requirePrivateResult && !options.result) {
    if (!(result instanceof Readable)) throw new Error("Missing ACP result pipe");
    privatePipe = result;
    privatePipe.once("error", fail);
    privatePipe.once("readable", fail);
  } else if (!resultPromise) {
    throw new Error("Missing result channel");
  }
  // A promise resolved by a caller can settle before this path observes it;
  // keep that rejection handled while still rejecting if awaited later.
  void resultPromise?.catch(() => undefined);
  void failed.promise.catch(() => undefined);
  try {
    stopped.throwIfAborted();
    const initialized = await Promise.race([
      failed.promise,
      agent.request("initialize", {
        protocolVersion: 2,
        info: { name: "ainigma-runner", version: implementationVersion },
        ...(options.capabilities === undefined ? {} : { capabilities: options.capabilities }),
      }),
    ]);
    if (initialized.protocolVersion !== 2) throw new Error("Incompatible ACP harness");
    if (
      requirePrivateResult &&
      initialized.capabilities?.session?._meta?.[privateResult] !== resultVersion
    )
      throw new Error("Incompatible ACP harness");
    try {
      options.onInitialize?.(initialized);
    } catch {
      throw new Error("Incompatible ACP harness");
    }
    const session = await Promise.race([
      failed.promise,
      agent.request("session/new", { ...options.session, cwd }),
    ]);
    sessionId = sessionIdentity.parse(session.sessionId);
    privatePipe?.off("readable", fail);
    if (pendingUpdates !== 0) throw new Error("Unexpected ACP update");
    stopped.throwIfAborted();
    if (!resultPromise) {
      if (!privatePipe) throw new Error("Missing result channel");
      resultPromise = receiveResult(privatePipe);
      void resultPromise.catch(() => undefined);
    }

    promptActive = true;
    const promptPromise = agent.request("session/prompt", {
      sessionId,
      prompt: [{ type: "text", text: prompt }],
      idempotencyKey: randomUUID(),
    });
    let ack: Awaited<typeof promptPromise>;
    let answer: ResultValue;
    if (options.stopOnResult) {
      ack = await Promise.race([failed.promise, promptPromise]);
      answer = await Promise.race([failed.promise, resultPromise]);
    } else {
      [ack, answer] = await Promise.race([
        failed.promise,
        Promise.all([promptPromise, resultPromise, idle.promise]),
      ]);
    }
    if (!userMessageId || ack.messageId !== userMessageId || userText !== prompt)
      throw new Error("Mismatched ACP result");
    let payload: string;
    if (typeof answer === "string") payload = answer;
    else if (answer.sessionId === sessionId) payload = answer.payload;
    else throw new Error("Mismatched ACP result");

    closing = true;
    await Promise.race([failed.promise, agent.request("session/close", { sessionId })]);
    sessionId = undefined;
    if (pendingUpdates !== 0) throw new Error("Invalid ACP update");
    return payload;
  } catch {
    if (sessionId && !connection.signal.aborted) {
      // The session has already failed. Allow bounded cooperative cleanup
      // before the process owner enforces termination independently.
      await Promise.all([
        agent.notify("session/cancel", { sessionId }),
        agent.request(
          "session/close",
          { sessionId },
          { cancellationSignal: AbortSignal.timeout(250), stopWaitingOnCancel: true },
        ),
      ]).catch(() => connection.close());
    }
    throw new Error(
      signal.aborted ? "ACP session cancelled" : (inputFailure ?? "ACP session failed"),
    );
  } finally {
    stopped.removeEventListener("abort", fail);
    privatePipe?.off("readable", fail);
    privatePipe?.off("error", fail);
    connection.close();
    child.stdin.end();
    if (result instanceof Readable) result.destroy();
  }
}

async function sendResult(sessionId: string, payload: string, signal: AbortSignal) {
  const socket = new Socket({ fd: 3, readable: false, writable: true });
  try {
    await sendFrame(socket, envelope.parse({ version: resultVersion, sessionId, payload }), signal);
    await finished(socket.end(), { readable: false, signal });
  } finally {
    socket.destroy();
  }
}

function checkScope(params: acp.NewSessionRequest, expectedCwd?: string) {
  if (
    !params.cwd ||
    !isAbsolute(params.cwd) ||
    params.cwd.length > 4096 ||
    params.cwd.includes("\0") ||
    (expectedCwd !== undefined && params.cwd !== expectedCwd) ||
    params.mcpServers?.length ||
    params.additionalDirectories?.length ||
    params.systemPrompt != null
  ) {
    throw acp.RequestError.invalidParams();
  }
}

/** Agent side of an ephemeral session. No conversation or answer is retained for replay. */
export async function serveAcp(
  respond: (prompt: string, signal: AbortSignal, context: ServeContext) => Promise<string>,
  onError?: (error: unknown, context: ServeContext) => Promise<void> | void,
): Promise<void> {
  const sessionId = randomUUID();
  const messageId = randomUUID();
  const cancellation = new AbortController();
  const { signal } = cancellation;
  let session: "new" | "open" | "closed" = "new";
  let sessionCwd: string | undefined;
  let accepted:
    | { readonly key: string | null | undefined; readonly work: Promise<void> }
    | undefined;
  let state: acp.StateUpdate = { state: "idle", background: [] };
  function requireSession(id: string) {
    if (id !== sessionId || session !== "open") throw acp.RequestError.sessionNotFound(id);
  }
  function sendState(client: acp.AgentContext) {
    return client.notify("session/update", {
      sessionId,
      update: { sessionUpdate: "state_update", ...state },
    });
  }
  async function run(client: acp.AgentContext, text: string) {
    const context = { client, sessionId, messageId };
    try {
      await client.notify("session/update", {
        sessionId,
        update: {
          sessionUpdate: "user_message",
          messageId,
          content: [{ type: "text", text }],
        },
      });
      state = { state: "running", background: [] };
      await sendState(client);
      signal.throwIfAborted();
      const payload = await respond(text, signal, context);
      signal.throwIfAborted();
      await sendResult(sessionId, payload, signal);
      signal.throwIfAborted();
      state = { state: "idle", stopReason: "end_turn", background: [] };
    } catch (error) {
      if (process.env["AINIGMA_DEBUG_HARNESS"])
        process.stderr.write(String(error instanceof Error ? error.stack : error) + "\n");
      if (!signal.aborted) {
        try {
          await onError?.(error, context);
        } catch {
          // Preserve the original failure when error reporting is unavailable.
        }
      }
      state = signal.aborted
        ? { state: "idle", stopReason: "cancelled", background: [] }
        : { state: "idle", stopReason: "error", background: [] };
    }
    await sendState(client);
  }
  const connection = acp
    .agent()
    .onRequest("initialize", () => ({
      protocolVersion: 2,
      info: { name: "ainigma-harness", version: implementationVersion },
      capabilities: { session: { _meta: { [privateResult]: resultVersion } } },
    }))
    .onRequest("session/new", ({ params }) => {
      checkScope(params);
      if (session !== "new") throw acp.RequestError.invalidParams();
      session = "open";
      sessionCwd = params.cwd;
      return { sessionId };
    })
    .onRequest("session/list", ({ params }) => ({
      sessions:
        session === "open" &&
        sessionCwd !== undefined &&
        (params.cwd == null || params.cwd === sessionCwd)
          ? [{ sessionId, cwd: sessionCwd }]
          : [],
    }))
    .onRequest("session/resume", async ({ params, client }) => {
      requireSession(params.sessionId);
      checkScope(params, sessionCwd);
      if (params.replayFrom) {
        if (!acp.ReplayFrom.isStart(params.replayFrom)) throw acp.RequestError.invalidParams();
        await client.notify("session/update", {
          sessionId,
          update: { sessionUpdate: "replay_complete" },
        });
      }
      await sendState(client);
      return {};
    })
    .onRequest("session/prompt", ({ params, client }) => {
      requireSession(params.sessionId);
      const text = promptText(params.prompt);
      if (text === undefined) throw acp.RequestError.invalidParams();
      if (accepted) {
        if (!accepted.key || params.idempotencyKey !== accepted.key)
          throw acp.RequestError.invalidParams();
      } else {
        // The reply acknowledges insertion. Work finishes in a later state update.
        accepted = {
          key: params.idempotencyKey,
          work: run(client, text).catch(() => connection.close()),
        };
      }
      return { messageId };
    })
    .onNotification("session/cancel", ({ params }) => {
      if (params.sessionId === sessionId && accepted) cancellation.abort();
    })
    .onRequest("session/close", async ({ params }) => {
      requireSession(params.sessionId);
      session = "closed";
      cancellation.abort();
      await accepted?.work;
      return {};
    })
    .connect(transport(process.stdout, process.stdin));
  await connection.closed;
  cancellation.abort();
  await accepted?.work;
}
