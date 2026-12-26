import { mkdir, mkdtemp, readFile, readdir, rename, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";
import { z } from "zod";
import { fixtureOperator, fixturePlan } from "./fixture-plan.ts";
import { policy } from "./fixture-policy.ts";
import { createHost } from "./host.ts";
import { maxPlanFrameBytes } from "./model.ts";
import { chatgpt } from "./plan.ts";

const model = "fixture-model";
const prompt = "Approve an invoice of 24?";
const diagnostic = "fixture-private-diagnostic";
const decision = z.strictObject({ approve: z.boolean() });
const usage = { tool_calls: 0 };
const complete = { text: '{"approve":true}', usage };
const active = () => AbortSignal.timeout(4_000);
const failed = /^ChatGPT inference failed$/;
const { selectProvider } = createHost(policy);

let dir: string;
let plan: ReturnType<typeof fixturePlan>;
beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "plan-command-"));
  plan = fixturePlan(dir);
  for (const name of ["OPENAI_API_KEY", "ACCESS_TOKEN", "PGPASSWORD", "RANGE_AGENT_KEY"])
    vi.stubEnv(name, diagnostic);
});
afterEach(async () => {
  vi.unstubAllEnvs();
  await rm(dir, { recursive: true, force: true });
});

describe("private plan pipe", () => {
  it("uses a fresh process for each prompt and preserves exact text and unknown measurements", async () => {
    const provider = chatgpt(model, fixtureOperator.access_token);
    expect(provider.id).toBe("chatgpt:" + model);
    const long = "é".repeat(32 * 1024 - 1) + "\n ";
    const inputs = [prompt, "é".repeat(16 * 1024)];
    for (const [index, text] of ["  Total €24.\n", long].entries()) {
      const expected = { text, usage: { output_tokens: 15, tool_calls: 0 } };
      await plan.reply(expected);
      await expect(provider.infer(inputs[index]!, active())).resolves.toStrictEqual(expected);
    }
    const turns = await plan.calls();
    expect(turns.map((turn) => turn.request)).toEqual(
      inputs.map((prompt) => ({ action: "complete", model, prompt })),
    );
    expect(turns.map((turn) => turn.authorization)).toEqual([fixtureOperator, fixtureOperator]);
    expect(turns[0]!.pid).not.toBe(turns[1]!.pid);
  });

  it("binds the selected model, effort and schema and preserves all measured counters", async () => {
    vi.stubEnv("RANGE_CHATGPT_MODEL", "other-model");
    vi.stubEnv("RANGE_CHATGPT_EFFORT", "high");
    const selection = { model, effort: "low" };
    const provider = selectProvider("chatgpt", "ainigma-acp-v2", selection, fixtureOperator);
    selection.effort = "high";
    expect(provider).toMatchObject({ id: "chatgpt:" + model, effort: "low" });
    const measured = {
      input_tokens: 40,
      output_tokens: 12,
      cache_read_tokens: 9,
      cache_write_tokens: 0,
      reasoning_tokens: 3,
      tool_calls: 0,
    };
    await plan.reply({ text: ' { "approve": true } ', usage: measured });
    await expect(provider.infer(prompt, active())).resolves.toStrictEqual({
      text: complete.text,
      usage: measured,
    });
    await plan.reply({ error: "invalid_selection" });
    await expect(provider.infer(prompt, active())).rejects.toThrow(failed);
    const request = {
      action: "complete",
      model,
      effort: "low",
      prompt,
      schema: z.toJSONSchema(policy.decision),
    };
    expect((await plan.calls()).map((turn) => turn.request)).toEqual([request, request]);
  });

  it("leaves an omitted effort to the provider and accepts the range shell binary path", async () => {
    await plan.reply(complete);
    await mkdir(join(dir, "debug"));
    await rename(plan.binary, join(dir, "debug", "ainigma-range-api"));
    vi.stubEnv("RANGE_API_BIN", undefined);
    vi.stubEnv("CARGO_TARGET_DIR", dir);
    vi.stubEnv("RANGE_CHATGPT_MODEL", model);
    vi.stubEnv("RANGE_CHATGPT_EFFORT", "low");
    expect(selectProvider("chatgpt", "codex", undefined, fixtureOperator)).toMatchObject({
      effort: "low",
    });
    const provider = selectProvider("chatgpt", "ainigma-acp-v2", { model }, fixtureOperator);
    expect(provider).not.toHaveProperty("effort");
    await expect(provider.infer(prompt, active())).resolves.toStrictEqual(complete);
    expect((await plan.calls())[0]!.request).not.toHaveProperty("effort");
  });

  it.each([
    ["limited", "PLAN_LIMIT"],
    ["sign_in_required", "PLAN_SIGN_IN"],
    ["unavailable", "PLAN_UNAVAILABLE"],
  ])("returns only a stable public error for %s and never retries", async (error, code) => {
    await plan.reply({ error });
    const result = chatgpt(model, fixtureOperator.access_token).infer(prompt, active());
    await expect(result).rejects.toMatchObject({
      code,
      message: expect.not.stringContaining(diagnostic),
    });
    await expect(result).rejects.not.toHaveProperty("cause");
    expect(await plan.calls()).toHaveLength(1);
  });

  it("rejects malformed settings and selection before starting the command", async () => {
    await plan.reply(complete);
    for (const invalid of ["", "chatgpt:other", "x".repeat(65), "model\n"])
      expect(() => chatgpt(invalid, fixtureOperator.access_token)).toThrow(
        /^Invalid ChatGPT model$/,
      );
    for (const invalid of [
      null,
      {},
      { model, thinking: "low" },
      { model, effort: "" },
      { model, effort: "high\n" },
    ]) {
      // @ts-expect-error The public boundary also receives untyped JavaScript inputs.
      expect(() => selectProvider("chatgpt", "ainigma-acp-v2", invalid, fixtureOperator)).toThrow(
        /^Invalid ChatGPT model$/,
      );
      // @ts-expect-error Both harnesses validate the same model selection.
      expect(() => selectProvider("chatgpt", "codex", invalid, fixtureOperator)).toThrow(
        /^Invalid Codex model$/,
      );
    }
    for (const [key, value] of [
      ["RANGE_API_BIN", "./ainigma-range-api"],
      ["RANGE_DATABASE_URL", undefined],
    ] as const) {
      const previous = process.env[key];
      vi.stubEnv(key, value);
      await expect(
        chatgpt(model, fixtureOperator.access_token).infer(prompt, active()),
      ).rejects.toThrow(failed);
      vi.stubEnv(key, previous);
    }
    await expect(chatgpt(model, "").infer(prompt, active())).rejects.toThrow(failed);
    expect(await readdir(dir)).toEqual(["ainigma-range-api"]);
  });

  it("keeps a failed turn distinct from an unavailable plan", async () => {
    await plan.reply({ error: "inference_failed" });
    const result = chatgpt(model, fixtureOperator.access_token).infer(prompt, active());
    await expect(result).rejects.toThrow(failed);
    await expect(result).rejects.not.toHaveProperty("code");
    expect(await plan.calls()).toHaveLength(1);
  });

  it("rejects invalid prompts, oversized requests and prior cancellation without launching", async () => {
    await plan.reply(complete);
    for (const input of [" \n", "é".repeat(16 * 1024) + "!"])
      await expect(
        chatgpt(model, fixtureOperator.access_token).infer(input, active()),
      ).rejects.toThrow(failed);
    const oversized = decision.describe("é".repeat(maxPlanFrameBytes / 2));
    await expect(
      chatgpt(model, fixtureOperator.access_token, oversized).infer(prompt, active()),
    ).rejects.toThrow(failed);
    await expect(
      chatgpt(model, fixtureOperator.access_token).infer(prompt, AbortSignal.abort(diagnostic)),
    ).rejects.toThrow(/^ChatGPT cancelled or timed out$/);
    expect(await readdir(dir)).toEqual(["ainigma-range-api"]);
  });

  it("validates the structured decision before and after applying the schema", async () => {
    for (const text of [
      diagnostic,
      '{"approve":true,"private":true}',
      complete.text.padStart(4097),
    ]) {
      await plan.reply({ text, usage });
      await expect(
        chatgpt(model, fixtureOperator.access_token, decision).infer(prompt, active()),
      ).rejects.toThrow(failed);
    }
    await plan.reply({ text: "{}", usage });
    const expanded = z.strictObject({ note: z.string().default("x".repeat(4097)) });
    await expect(
      chatgpt(model, fixtureOperator.access_token, expanded).infer(prompt, active()),
    ).rejects.toThrow(failed);
  });

  it("rejects unexpected grants, diagnostics, missing tool counts and impossible accounting", async () => {
    for (const value of [
      { access_token: diagnostic },
      { ...complete, access_token: diagnostic },
      { error: "limited", private: diagnostic },
      { text: "", usage },
      { text: "é".repeat(32 * 1024) + "!", usage },
      { text: "ok", usage: {} },
      { text: "ok", usage: { tool_calls: 1 } },
      { text: "ok", usage: { ...usage, output_tokens: 1, reasoning_tokens: 2 } },
      { text: "ok", usage: { ...usage, input_tokens: 2 ** 53 } },
      { text: "ok", usage: { ...usage, unknown: diagnostic } },
    ]) {
      await plan.reply(value);
      const result = chatgpt(model, fixtureOperator.access_token).infer(prompt, active());
      await expect(result).rejects.toThrow(failed);
      await expect(result).rejects.not.toHaveProperty("cause");
    }
  });

  it.each([
    'process.stdout.write("private")',
    "process.stdout.write(Buffer.from([0xff]))",
    `process.stdout.write(" ".repeat(${maxPlanFrameBytes}) + JSON.stringify({ text: "ok", usage: {tool_calls: 0} }))`,
    'process.stdout.write(JSON.stringify({ text: "ok", usage: {tool_calls: 0} })); process.exitCode = 1',
  ])("discards malformed output and command errors", async (body) => {
    // Record the request before execFile can kill the child for excess output.
    await plan.script(`setImmediate(() => { ${body} });`);
    const result = chatgpt(model, fixtureOperator.access_token).infer(prompt, active());
    await expect(result).rejects.toThrow(failed);
    await expect(result).rejects.not.toHaveProperty("cause");
    expect(await plan.calls()).toHaveLength(1);
  });

  it("waits for a graceful cancellation and hides the private abort reason", async () => {
    await plan.script(`
      process.once("SIGTERM", () => setTimeout(() => {
        appendFileSync(${JSON.stringify(join(dir, "saved"))}, "saved");
        process.exit(0);
      }, 50));
      setInterval(() => {}, 1_000);
    `);
    const controller = new AbortController();
    const result = expect(
      chatgpt(model, fixtureOperator.access_token).infer(prompt, controller.signal),
    ).rejects.toThrow(/^ChatGPT cancelled or timed out$/);
    try {
      await vi.waitFor(async () => expect(await plan.calls()).toHaveLength(1), { timeout: 3_000 });
    } finally {
      controller.abort(new Error(diagnostic));
      await result;
    }
    expect(await readFile(join(dir, "saved"), "utf8")).toBe("saved");
    const pid = (await plan.calls())[0]!.pid;
    expect(() => process.kill(pid, 0)).toThrow();
  });

  it("forces a stuck process to exit after the cancellation grace period", async () => {
    await plan.script('process.on("SIGTERM", () => {}); setInterval(() => {}, 1_000)');
    const controller = new AbortController();
    const result = expect(
      chatgpt(model, fixtureOperator.access_token).infer(prompt, controller.signal),
    ).rejects.toThrow(/^ChatGPT cancelled or timed out$/);
    await vi.waitFor(async () => expect(await plan.calls()).toHaveLength(1), { timeout: 3_000 });
    const pid = (await plan.calls())[0]!.pid;
    vi.useFakeTimers({ toFake: ["setTimeout"] });
    try {
      controller.abort();
      await vi.advanceTimersByTimeAsync(59_999);
      expect(() => process.kill(pid, 0)).not.toThrow();
      await vi.advanceTimersByTimeAsync(1);
      await result;
      expect(() => process.kill(pid, 0)).toThrow();
    } finally {
      vi.useRealTimers();
    }
  });

  it("sends canonical chat messages and tools and preserves validated tool calls", async () => {
    const request = {
      messages: [
        { role: "system" as const, content: "System instructions" },
        { role: "user" as const, content: "Audit the target." },
      ],
      tools: [
        {
          name: "http",
          description: "Send an HTTP request.",
          inputSchema: {
            type: "object",
            properties: { method: { type: "string" } },
          },
        },
      ],
    };
    const reply = {
      text: "Checking.",
      tool_calls: [{ id: "call_1", name: "http", arguments: { method: "GET", path: "/" } }],
      usage: { input_tokens: 12, output_tokens: 3, tool_calls: 1 },
    };
    await plan.reply(reply);
    const provider = chatgpt(model, fixtureOperator.access_token);
    expect(provider).toHaveProperty("chat");
    await expect(provider.chat!(request, active())).resolves.toStrictEqual(reply);
    expect((await plan.calls()).map((turn) => turn.request)).toEqual([
      {
        action: "chat",
        model,
        messages: request.messages,
        tools: request.tools,
      },
    ]);
  });

  it("rejects malformed chat requests and inconsistent tool call accounting", async () => {
    const request = {
      messages: [{ role: "user" as const, content: "Audit the target." }],
      tools: [
        {
          name: "http",
          description: "Send an HTTP request.",
          inputSchema: { type: "object" },
        },
      ],
    };
    // Create the fixture binary without logging any request.
    await plan.script("process.exit(1)");
    for (const invalid of [
      { messages: [], tools: request.tools },
      { messages: request.messages, tools: [] },
      { messages: [{ role: "assistant" }], tools: request.tools },
    ]) {
      await expect(
        // @ts-expect-error The provider boundary also receives untyped JavaScript inputs.
        chatgpt(model, fixtureOperator.access_token).chat!(invalid, active()),
      ).rejects.toThrow(failed);
    }
    expect(await readdir(dir)).toEqual(["ainigma-range-api"]);

    const call = { id: "call_1", name: "http", arguments: {} };
    for (const invalid of [
      { text: "ok", tool_calls: [call], usage: { tool_calls: 0 } },
      { text: "ok", tool_calls: [call], usage: {} },
      { text: "", usage: { tool_calls: 0 } },
      { text: "", tool_calls: [{ ...call, id: "bad id" }], usage: { tool_calls: 1 } },
      { text: "", tool_calls: [{ ...call, arguments: "bad" }], usage: { tool_calls: 1 } },
    ]) {
      await plan.reply(invalid);
      await expect(
        chatgpt(model, fixtureOperator.access_token).chat!(request, active()),
      ).rejects.toThrow(failed);
    }
  });
});
