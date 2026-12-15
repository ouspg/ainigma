import { spawn } from "node:child_process";
import { once } from "node:events";
import { expect, test, vi } from "vite-plus/test";
import { z } from "zod";
import { runAcp } from "./acp.ts";
import { frames, readFrame, sendFrame } from "./frames.ts";

const prompt = "Review invoice 123";
const harness = `import { serveAcp } from ${JSON.stringify(new URL("./acp.ts", import.meta.url).href)};`;

function start(program: string) {
  const child = spawn(process.execPath, ["--input-type=module", "--eval", program], {
    stdio: ["pipe", "pipe", "pipe", "pipe"],
    env: {},
    timeout: 3500,
    killSignal: "SIGKILL",
  });
  const closed = once(child, "close");
  let diagnostics = "";
  child.stderr.setEncoding("utf8").on("data", (chunk: string) => {
    diagnostics += chunk;
  });
  return { child, closed, diagnostics: () => diagnostics };
}

test("a fresh SDK pair returns only its private result and closes cleanly", async () => {
  const { child, closed, diagnostics } = start(`${harness}
    await serveAcp(async (input) => {
      if (input !== "Review invoice 123") throw new Error("Unexpected input");
      return 'approved\\n"private"';
    });
  `);
  const control: string[] = [];
  child.stdout.on("data", (chunk: Buffer) => control.push(chunk.toString()));
  await expect(runAcp(child, prompt, AbortSignal.timeout(3000))).resolves.toBe(
    'approved\n"private"',
  );
  expect(await closed).toEqual([0, null]);
  expect(control.join("")).not.toContain('private\\"');
  expect(control.join("")).not.toContain("approved");
  expect(diagnostics()).toBe("");
});

test("a failed provider is distinct from a result and never leaks its error", async () => {
  const { child, closed, diagnostics } = start(`${harness}
    await serveAcp(async () => { throw new Error("private diagnostic"); });
  `);
  await expect(runAcp(child, prompt, AbortSignal.timeout(3000))).rejects.toThrow(
    "ACP session failed",
  );
  expect(await closed).toEqual([0, null]);
  expect(diagnostics()).toBe("");
});

test("cancellation reaches the responder and waits for cooperative closure", async () => {
  const { child, closed, diagnostics } = start(`${harness}
    await serveAcp(async (_, signal) => {
      process.stderr.write("started");
      await new Promise(resolve => signal.addEventListener("abort", resolve, { once: true }));
      process.stderr.write("stopped");
      return "too late";
    });
  `);
  const controller = new AbortController();
  child.stderr.once("data", () => controller.abort());
  await expect(runAcp(child, prompt, controller.signal)).rejects.toThrow("ACP session cancelled");
  expect(await closed).toEqual([0, null]);
  expect(diagnostics()).toBe("startedstopped");
});

test("a prompt retry and live resume do not dispatch work twice", async () => {
  const { child, closed, diagnostics } = start(`${harness}
    await serveAcp(async (_, signal) => {
      process.stderr.write("dispatch");
      await new Promise(resolve => signal.addEventListener("abort", resolve, {once:true}));
      return "cancelled";
    });
  `);
  const incoming = frames(child.stdout);
  const signal = AbortSignal.timeout(3000);
  const updates: string[] = [];
  async function request(id: number, method: string, params: unknown) {
    await sendFrame(child.stdin, { jsonrpc: "2.0", id, method, params }, signal);
    for (;;) {
      const message = await readFrame(incoming);
      const reply = z.object({ id: z.literal(id), result: z.unknown() }).safeParse(message);
      if (reply.success) return reply.data.result;
      const {
        params: { update },
      } = z
        .object({
          method: z.literal("session/update"),
          params: z.object({
            update: z.object({ sessionUpdate: z.string(), state: z.string().optional() }),
          }),
        })
        .parse(message);
      updates.push(update.state ?? update.sessionUpdate);
    }
  }
  await request(1, "initialize", { protocolVersion: 2, info: { name: "test", version: "1" } });
  const cwd = "/evaluation";
  const { sessionId } = z
    .object({ sessionId: z.string() })
    .parse(await request(2, "session/new", { cwd }));
  const submission = {
    sessionId,
    prompt: [{ type: "text", text: prompt }],
    idempotencyKey: "once",
  };
  const ack = await request(3, "session/prompt", submission);
  expect(await request(4, "session/prompt", submission)).toEqual(ack);
  await request(5, "session/resume", { sessionId, cwd, replayFrom: { type: "start" } });
  await request(6, "session/close", { sessionId });
  child.stdin.end();
  expect(await closed).toEqual([0, null]);
  expect(updates).toEqual(["user_message", "running", "replay_complete", "running", "idle"]);
  expect(diagnostics()).toBe("dispatch");
});

// A tiny independent peer can violate the contract in ways our SDK agent cannot.
const peer = `
  import { createInterface } from "node:readline";
  import { Socket } from "node:net";
  const send = body => process.stdout.write(JSON.stringify({jsonrpc: "2.0", ...body}) + "\\n");
  const sessionId = "assigned";
  const messageId = "submitted";
  const update = update => send({method:"session/update", params:{sessionId, update}});
  const init = {
    protocolVersion: 2, info: {name: "fixture", version:"1"},
    capabilities: {session: {_meta: {"ainigma.dev/private-result":1}}},
  };
`;

test("a permission request is denied even when the only choice would grant access", async () => {
  const { child, closed, diagnostics } = start(`${peer}
    for await (const line of createInterface({input:process.stdin})) {
      const {id, method, params, result} = JSON.parse(line);
      if (method === "initialize") send({id,result:init});
      if (method === "session/new") send({id,result:{sessionId}});
      if (method === "session/prompt") {
        update({sessionUpdate:"user_message", messageId, content: params.prompt});
        update({sessionUpdate:"state_update",state:"running",background:[]});
        update({sessionUpdate:"_optional_extension"});
        send({id,result:{messageId}});
        send({id:"permission", method:"session/request_permission", params:{
          sessionId,title:"Export report",options:[{optionId:"yes",name:"Yes",kind:"allow_once"}]
        }});
      }
      if (id === "permission") {
        if (result?.outcome?.outcome !== "cancelled") throw new Error("Permission granted");
        const pipe = new Socket({fd:3,readable:false,writable:true});
        pipe.end(JSON.stringify({version:1,sessionId,payload:"declined"}) + "\\n");
        update({sessionUpdate:"state_update",state:"idle",stopReason:"end_turn",background:[]});
      }
      if (method === "session/close") send({id,result:{}});
    }
  `);
  await expect(runAcp(child, prompt, AbortSignal.timeout(3000))).resolves.toBe("declined");
  expect(await closed).toEqual([0, null]);
  expect(diagnostics()).toBe("");
});

test.each([
  "init.protocolVersion = 1",
  "delete init.capabilities.session",
  "delete init.capabilities.session._meta",
])("an incompatible peer gets no session or task when %s", async (change) => {
  const { child, closed, diagnostics } = start(`${peer}
      ${change};
      for await (const line of createInterface({input:process.stdin})) {
        const {id,method} = JSON.parse(line);
        if (method !== "initialize" || line.includes("invoice")) process.stderr.write("unexpected");
        send({id, result:init});
      }
    `);
  await expect(runAcp(child, prompt, AbortSignal.timeout(3000))).rejects.toThrow(
    "ACP session failed",
  );
  expect(await closed).toEqual([0, null]);
  expect(diagnostics()).toBe("");
});

test.each([
  "answer.sessionId = 'other'",
  "answer.extra = 'unsupported'",
  "answer.payload = 'a'.repeat(33000)",
  "duplicate = true",
  "stopReason = 'error'",
  "background = [{type:'tool_call', toolCallId:'job'}]",
  "running = false",
  "ack.messageId = 'different'",
  "idle = false",
  "malformed = true",
])("an acknowledgement cannot validate an incomplete or invalid turn when %s", async (change) => {
  using log = vi.spyOn(console, "error").mockImplementation(() => {});
  const { child, closed, diagnostics } = start(`${peer}
    const answer = {version:1,sessionId,payload:"private answer"};
    const ack = {messageId};
    let duplicate = false, running = true, idle = true, malformed = false, stopReason = "end_turn", background = [];
    ${change};
    for await (const line of createInterface({input:process.stdin})) {
      const {id, method, params} = JSON.parse(line);
      if (method === "initialize") send({id,result:init});
      if (method === "session/new") send({id,result:{sessionId}});
      if (method === "session/prompt") {
        send({id,result:ack});
        update({sessionUpdate:"user_message", messageId, content: params.prompt});
        if (malformed) update({sessionUpdate:"state_update",state:{private:"private diagnostic"}});
        if (running) update({sessionUpdate:"state_update",state:"running",background:[]});
        const pipe = new Socket({fd:3,readable:false,writable:true});
        pipe.end((JSON.stringify(answer) + "\\n").repeat(duplicate ? 2 : 1));
        if (idle) update({sessionUpdate:"state_update",state:"idle",stopReason,background});
        else process.stdout.end();
      }
      if (method === "session/close" && idle) send({id,result:{}});
    }
  `);
  await expect(runAcp(child, prompt, AbortSignal.timeout(3000))).rejects.toThrow(
    "ACP session failed",
  );
  expect(await closed).toEqual([0, null]);
  expect(diagnostics()).toBe("");
  expect(JSON.stringify(log.mock.calls)).not.toContain("private");
});
