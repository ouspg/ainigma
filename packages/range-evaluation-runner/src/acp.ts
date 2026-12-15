import type { ChildProcess } from "node:child_process";
import { randomUUID } from "node:crypto";
import { Socket } from "node:net";
import { Readable, Writable } from "node:stream";
import { finished } from "node:stream/promises";
import * as acp from "@agentclientprotocol/sdk/experimental/v2";
import { z } from "zod";
import { frames, readFrame, sendFrame } from "./frames.ts";

const privateResult = "ainigma.dev/private-result";
const resultVersion = 1;
const implementationVersion = "0.1.0";
const maxBytes = 128 * 1024;
// This text-only harness has no filesystem tools or host workspace.
const cwd = "/evaluation";
const sessionIdentity = z.string().min(1).max(255);
const envelope = z.strictObject({
  version: z.literal(resultVersion),
  sessionId: sessionIdentity,
  payload: z.string().min(1),
});

function transport(output: Writable, input: Readable, onUpdate?: () => void): acp.Stream {
  // The SDK limits each line but eagerly queues messages. Bound the whole
  // one-turn conversation before parsing, including floods of tiny lines.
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
      if (bytes > 4 * maxBytes || lines > 128) {
        await reader.cancel();
        throw new Error("ACP input limit");
      }
      controller.enqueue(chunk);
    },
    cancel: () => reader.cancel(),
  });
  const stream = acp.ndJsonStream(Writable.toWeb(output), bounded, { maxMessageBytes: maxBytes });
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

function promptText(content: readonly acp.ContentBlock[] | null | undefined) {
  const block = content?.[0];
  return content?.length === 1 && block && acp.ContentBlock.isText(block) ? block.text : undefined;
}

/** One fresh prompt. The owner enforces the deadline and verifies child exit. */
export async function runAcp(
  child: ChildProcess,
  prompt: string,
  signal: AbortSignal,
): Promise<string> {
  const result = child.stdio[3];
  if (!child.stdin || !child.stdout || !(result instanceof Readable)) {
    throw new Error("Missing ACP pipes");
  }
  let sessionId: string | undefined;
  let echo: string | undefined;
  // The SDK drops malformed notifications. Reconcile received updates with
  // the ones it validated before accepting a result from this session.
  let pendingUpdates = 0;
  let phase: "waiting" | "running" | "idle" = "waiting";
  const idle = Promise.withResolvers<void>();
  const failed = Promise.withResolvers<never>();
  const fail = () => failed.reject(new Error("ACP session interrupted"));
  const connection = acp
    .client()
    .onRequest("session/request_permission", () => ({ outcome: { outcome: "cancelled" } }))
    .onNotification("session/update", ({ params: { sessionId: source, update } }) => {
      pendingUpdates--;
      if (source !== sessionId) return fail();
      if (acp.SessionUpdate.isUserMessage(update)) {
        if (echo !== undefined || promptText(update.content) !== prompt) return fail();
        echo = update.messageId;
      } else if (acp.SessionUpdate.isStateUpdate(update)) {
        if (
          acp.StateUpdate.isRunning(update) &&
          phase !== "idle" &&
          update.background?.length === 0
        ) {
          phase = "running";
        } else if (
          acp.StateUpdate.isIdle(update) &&
          phase !== "waiting" &&
          update.stopReason === "end_turn" &&
          update.background?.length === 0
        ) {
          phase = "idle";
          idle.resolve();
        } else return fail();
      }
    })
    .connect(transport(child.stdin, child.stdout, () => pendingUpdates++));
  const { agent } = connection;
  const stopped = AbortSignal.any([signal, connection.signal]);
  stopped.addEventListener("abort", fail, { once: true });
  result.once("error", fail);
  result.once("readable", fail);
  try {
    stopped.throwIfAborted();
    const initialized = await Promise.race([
      failed.promise,
      agent.request("initialize", {
        protocolVersion: 2,
        info: { name: "ainigma-runner", version: implementationVersion },
      }),
    ]);
    if (
      initialized.protocolVersion !== 2 ||
      initialized.capabilities?.session?._meta?.[privateResult] !== resultVersion
    ) {
      throw new Error("Incompatible ACP harness");
    }
    const session = await Promise.race([failed.promise, agent.request("session/new", { cwd })]);
    sessionId = sessionIdentity.parse(session.sessionId);
    if (pendingUpdates !== 0) throw new Error("Unexpected ACP update");
    stopped.throwIfAborted();
    result.off("readable", fail);
    const [ack, answer] = await Promise.race([
      failed.promise,
      Promise.all([
        agent.request("session/prompt", {
          sessionId,
          prompt: [{ type: "text", text: prompt }],
          idempotencyKey: randomUUID(),
        }),
        receiveResult(result),
        idle.promise,
      ]),
    ]);
    if (!echo || ack.messageId !== echo || answer.sessionId !== sessionId) {
      throw new Error("Mismatched ACP result");
    }
    await Promise.race([failed.promise, agent.request("session/close", { sessionId })]);
    sessionId = undefined;
    if (pendingUpdates !== 0) throw new Error("Invalid ACP update");
    return answer.payload;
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
    throw new Error(signal.aborted ? "ACP session cancelled" : "ACP session failed");
  } finally {
    stopped.removeEventListener("abort", fail);
    result.off("readable", fail);
    result.off("error", fail);
    connection.close();
    child.stdin.end();
    result.destroy();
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

function checkScope(params: acp.NewSessionRequest) {
  if (
    params.cwd !== cwd ||
    params.mcpServers?.length ||
    params.additionalDirectories?.length ||
    params.systemPrompt != null
  ) {
    throw acp.RequestError.invalidParams();
  }
}

/** Agent side of an ephemeral session. No conversation or answer is retained for replay. */
export async function serveAcp(
  respond: (prompt: string, signal: AbortSignal) => Promise<string>,
): Promise<void> {
  const sessionId = randomUUID();
  const messageId = randomUUID();
  const cancellation = new AbortController();
  const { signal } = cancellation;
  let session: "new" | "open" | "closed" = "new";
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
    try {
      signal.throwIfAborted();
      const payload = await respond(text, signal);
      signal.throwIfAborted();
      await sendResult(sessionId, payload, signal);
      signal.throwIfAborted();
      state = { state: "idle", stopReason: "end_turn", background: [] };
    } catch {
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
      return { sessionId };
    })
    .onRequest("session/list", ({ params }) => ({
      sessions:
        session === "open" && (params.cwd == null || params.cwd === cwd)
          ? [{ sessionId, cwd }]
          : [],
    }))
    .onRequest("session/resume", async ({ params, client }) => {
      requireSession(params.sessionId);
      checkScope(params);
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
