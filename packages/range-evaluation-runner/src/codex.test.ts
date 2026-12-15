import { mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";
import { z } from "zod";
import * as profile from "./chatgpt-profile.ts";
import { codex, codexExecutable } from "./codex.ts";
import { policy } from "./fixture-policy.ts";
import { createHost } from "./host.ts";

const model = "gpt-6.2-sol";
const provider = "openai_chatgpt_plan";
const grant = "fixture-plan-grant";
const diagnostic = "fixture-private-diagnostic";
const prompt = "Approve an invoice of 24?";
const decision = z.strictObject({ approve: z.boolean() });
const text = '{"approve":true}';
const selected = { visibility: "list", slug: model, display_name: "Fixture Model" };
const network = vi.fn<typeof fetch>();
const token = vi.fn<(_signal: AbortSignal) => Promise<string>>();
const threadId = "4687bf21-6e25-43b6-9d8a-fb5691afdf7e";
const turnId = "9559e971-c0a0-4d1f-8ac3-ae4a521fd2e7";
const userAgent = "Ainigma Range/0.171.0 (NixOS 26.11.0; x86_64) unknown (Ainigma Range; 0.1.0)";
const hostOnlySecrets = [
  "OPENAI_API_KEY",
  "DATABASE_URL",
  "RANGE_AGENT_KEY",
  "RANGE_DATABASE_URL",
  "RANGE_CATALOG_OWNER",
  "PGPASSWORD",
];

const completedItem = (item: unknown) => ({
  method: "item/completed",
  params: { threadId, turnId, item },
});
const answer = (value = text) =>
  completedItem({ type: "agentMessage", id: "msg_1", text: value, phase: "final_answer" });
const usage = {
  inputTokens: 100,
  cachedInputTokens: 60,
  outputTokens: 10,
  reasoningOutputTokens: 3,
};
const accounting = (total: unknown = usage) => ({
  method: "thread/tokenUsage/updated",
  params: { threadId, turnId, tokenUsage: { total } },
});
const complete = (status = "completed") => ({
  method: "turn/completed",
  params: { threadId, turn: { id: turnId, status } },
});
const jsonl = (...frames: unknown[]) =>
  frames.map((frame) => JSON.stringify(frame) + "\n").join("");
const success = jsonl(answer(), accounting(), complete());

let dir: string;
beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "codex-fixture-"));
  vi.stubGlobal(
    "fetch",
    network.mockReset().mockResolvedValueOnce(Response.json({ models: [selected] })),
  );
  token.mockReset().mockResolvedValue(grant);
  vi.stubEnv("PATH", dir);
  vi.stubEnv("TMPDIR", dir);
  vi.stubEnv("HOME", join(dir, "ambient-home"));
  vi.stubEnv("CODEX_HOME", join(dir, "ambient-codex"));
  vi.stubEnv("ACCESS_TOKEN", diagnostic);
  for (const name of hostOnlySecrets) vi.stubEnv(name, diagnostic);
});
afterEach(async () => {
  vi.restoreAllMocks();
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  await rm(dir, { recursive: true, force: true });
});

// A real local process exercises JSONL over pipes, cancellation, isolation and EOF.
async function fixture({
  stream = success,
  agent = userAgent,
  observedModel = model,
  observedProvider = provider,
  networkAccess = false,
  exit = 0,
  closeAfterTurn = false,
}: {
  stream?: string;
  agent?: string;
  observedModel?: string;
  observedProvider?: string;
  networkAccess?: boolean;
  exit?: number;
  closeAfterTurn?: boolean;
} = {}) {
  const config = {
    ambientHomes: [process.env["HOME"], process.env["CODEX_HOME"]],
    marker: join(dir, "started"),
    requests: join(dir, "requests"),
    diagnostic,
    grant,
    agent,
    threadId,
    turnId,
    observedModel,
    observedProvider,
    networkAccess,
    stream,
    exit,
    closeAfterTurn,
  };
  const script = `#!${process.execPath}
const { appendFileSync, readdirSync, statSync, writeFileSync } = require("node:fs");
const { dirname } = require("node:path");
const { createInterface } = require("node:readline");
const config = ${JSON.stringify(config)};
const args = process.argv.slice(2);
const cwd = process.cwd();
writeFileSync(config.marker, JSON.stringify({
  args, cwd, pid: process.pid,
  workspaceMode: statSync(dirname(cwd)).mode & 0o777,
  files: readdirSync(cwd),
  tokenMatched: process.env.ACCESS_TOKEN === config.grant,
  inheritedHome: [process.env.HOME, process.env.CODEX_HOME].some(
    (value) => config.ambientHomes.includes(value),
  ),
  inheritedSecrets: Object.values(process.env).includes(config.diagnostic),
  env: Object.keys(process.env),
}));
process.stderr.write(config.diagnostic + "\\n");
if (!args.includes("app-server")) throw new Error(config.diagnostic);
process.exitCode = config.exit;
const input = createInterface({ input: process.stdin });
const methods = ["initialize", "initialized", "thread/start", "turn/start"];
input.on("line", (line) => {
  const { id, method, params } = JSON.parse(line);
  appendFileSync(config.requests, line + "\\n");
  if (method !== methods.shift()) throw new Error(config.diagnostic);
  const respond = (result) => process.stdout.write(JSON.stringify({ id, result }) + "\\n");
  switch (method) {
    case "initialize":
      respond({ userAgent: config.agent });
      break;
    case "thread/start":
      respond({
        thread: { id: config.threadId, ephemeral: true },
        model: config.observedModel,
        modelProvider: config.observedProvider,
        cwd: params.cwd,
        sandbox: { type: "readOnly", networkAccess: config.networkAccess },
        approvalPolicy: "never",
        instructionSources: [],
      });
      break;
    case "turn/start":
      respond({ turn: { id: config.turnId, status: "inProgress" } });
      process.stdout.write(config.stream);
      if (config.closeAfterTurn) {
        input.close();
        process.stdin.destroy();
      }
      break;
  }
});
`;
  await writeFile(join(dir, "codex"), script, { mode: 0o700 });
}

const invoke = (signal = AbortSignal.timeout(4_000), input = prompt) =>
  codex({ model }, decision, token).infer(input, signal);
const started = async () => JSON.parse(await readFile(join(dir, "started"), "utf8"));
const requests = async () =>
  (await readFile(join(dir, "requests"), "utf8"))
    .trimEnd()
    .split("\n")
    .map((line) => JSON.parse(line));
const fixtureFiles = ["codex", "requests", "started"];

function checkCatalogRequest() {
  expect(network).toHaveBeenCalledOnce();
  expect(token).toHaveBeenCalledExactlyOnceWith(expect.any(AbortSignal));
  const [url, options] = network.mock.calls[0]!;
  expect(url).toBe("https://api.openai.com/v1/models");
  const request = new Request(url, options);
  expect(request.method).toBe("GET");
  expect(request.headers.get("authorization")).toBe("Bearer " + grant);
}

describe("Codex app server", () => {
  it("uses the same plan grant for discovery and one isolated structured turn", async () => {
    await fixture();
    await expect(invoke()).resolves.toStrictEqual({
      text,
      usage: {
        input_tokens: 100,
        cache_read_tokens: 60,
        output_tokens: 10,
        reasoning_tokens: 3,
        tool_calls: 0,
      },
    });
    checkCatalogRequest();
    const info = await started();
    expect(info).toMatchObject({
      files: [],
      workspaceMode: 0o700,
      tokenMatched: true,
      inheritedHome: false,
      inheritedSecrets: false,
    });
    for (const name of hostOnlySecrets) {
      expect(info.env).not.toContain(name);
    }
    expect(info.args).toContain("app-server");
    expect(info.args.join(" ")).not.toContain(prompt);
    expect(info.args.join(" ")).not.toContain(grant);
    const calls = await requests();
    expect(calls.at(-1).params).not.toHaveProperty("effort");
    expect(calls).toMatchObject([
      { method: "initialize", params: { clientInfo: { name: "Ainigma Range" } } },
      { method: "initialized" },
      {
        method: "thread/start",
        params: {
          model,
          modelProvider: provider,
          cwd: info.cwd,
          approvalPolicy: "never",
          sandbox: "read-only",
          ephemeral: true,
        },
      },
      {
        method: "turn/start",
        params: {
          threadId,
          input: [{ type: "text", text: prompt }],
          outputSchema: z.toJSONSchema(decision),
        },
      },
    ]);
    expect(() => process.kill(info.pid, 0)).toThrow();
    expect((await readdir(dir)).sort()).toEqual(fixtureFiles);
  });

  it("configures the Codex backend for imported Codex credentials", async () => {
    const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
    const imported = [
      encode({ alg: "RS256", kid: "fixture" }),
      encode({
        client_id: "app_EMoamEEZ73f0CkXaXp7hrann",
        "https://api.openai.com/auth": { chatgpt_account_id: "workspace-1" },
      }),
      "signature",
    ].join(".");
    token.mockResolvedValue(imported);
    await fixture();
    await expect(invoke()).resolves.toMatchObject({ text });
    expect(network.mock.calls[0]?.[0]).toBe(
      "https://chatgpt.com/backend-api/codex/models?client_version=0.171.0",
    );
    const info = await started();
    const config = info.args.join(" ");
    expect(config).toContain('base_url="https://chatgpt.com/backend-api/codex"');
    expect(config).toContain('"chatgpt-account-id" = "workspace-1"');
    expect(config).toContain('"originator" = "codex_cli_rs"');
  });

  it("sends the advertised effort on turn/start and rejects a stale choice before launching Codex", async () => {
    await fixture();
    vi.spyOn(profile, "accessToken").mockResolvedValue(grant);
    const levels = [{ effort: "high" }, { effort: "low" }];
    network
      .mockReset()
      .mockResolvedValueOnce(
        Response.json({ models: [{ ...selected, supported_reasoning_levels: levels }] }),
      )
      .mockResolvedValueOnce(Response.json({ models: [selected] }));
    const provider = createHost(policy).selectProvider("chatgpt", "codex", {
      model,
      effort: "low",
    });
    await expect(provider.infer(prompt, AbortSignal.timeout(4000))).resolves.toMatchObject({
      text,
    });
    expect((await requests()).at(-1)).toMatchObject({
      method: "turn/start",
      params: { effort: "low" },
    });
    await expect(provider.infer(prompt, AbortSignal.timeout(4000))).rejects.toThrow(
      /^ChatGPT inference failed$/,
    );
    expect(await requests()).toHaveLength(4);
    expect(network).toHaveBeenCalledTimes(2);
  });

  it("keeps an explicit negative decision separate from turn failure", async () => {
    const negative = '{"approve":false}';
    await fixture({ stream: jsonl(answer(negative), complete()) });
    await expect(invoke()).resolves.toStrictEqual({ text: negative, usage: { tool_calls: 0 } });
  });

  it("reports cache writes when the app server measures them", async () => {
    await fixture({
      stream: jsonl(answer(), accounting({ ...usage, cacheWriteInputTokens: 7 }), complete()),
    });
    await expect(invoke()).resolves.toMatchObject({ usage: { cache_write_tokens: 7 } });
  });

  it.each([
    [
      "tool output",
      jsonl(
        completedItem({ type: "commandExecution", id: "tool_1" }),
        answer(),
        accounting(),
        complete(),
      ),
    ],
    ["duplicate final answers", jsonl(answer(), answer(), accounting(), complete())],
    [
      "commentary without a final answer",
      jsonl(
        completedItem({ type: "agentMessage", id: "msg_1", phase: "commentary", text }),
        accounting(),
        complete(),
      ),
    ],
    [
      "extra fields in the decision",
      jsonl(answer('{"approve":true,"private":true}'), accounting(), complete()),
    ],
    ["non-JSON decision", jsonl(answer(diagnostic), accounting(), complete())],
    ["failed turn", jsonl(answer(), accounting(), complete("failed"))],
    [
      "foreign turn",
      jsonl(answer(), accounting(), {
        ...complete(),
        params: { ...complete().params, turn: { id: threadId, status: "completed" } },
      }),
    ],
    [
      "missing usage counter",
      jsonl(answer(), accounting({ ...usage, outputTokens: undefined }), complete()),
    ],
    [
      "out-of-bounds usage",
      jsonl(answer(), accounting({ ...usage, cachedInputTokens: 101 }), complete()),
    ],
    [
      "unsafe usage count",
      jsonl(answer(), accounting({ ...usage, inputTokens: 2 ** 53 }), complete()),
    ],
    ["duplicate usage", jsonl(answer(), accounting(), accounting(), complete())],
    ["incomplete stream", success.trimEnd()],
    ["invalid JSON frame", diagnostic + "\n"],
    ["oversized frame", "x".repeat(1_100_000) + "\n"],
  ])("rejects %s without propagating private diagnostics", async (_label, stream) => {
    await fixture({ stream, closeAfterTurn: true });
    const result = invoke();
    await expect(result).rejects.toThrow(/^ChatGPT inference failed$/);
    await expect(result).rejects.not.toHaveProperty("cause");
    expect((await readdir(dir)).sort()).toEqual(fixtureFiles);
  });

  it("fails when the app server exits unsuccessfully after a complete response", async () => {
    await fixture({ exit: 2 });
    await expect(invoke()).rejects.toThrow(/^ChatGPT inference failed$/);
  });

  it.each([
    [{ agent: userAgent.replace("0.171.0", "0.172.0") }, ["initialize"]],
    [{ observedModel: "another-model" }, ["initialize", "initialized", "thread/start"]],
    [{ observedProvider: "openai" }, ["initialize", "initialized", "thread/start"]],
    [{ networkAccess: true }, ["initialize", "initialized", "thread/start"]],
  ] as const)(
    "refuses an incompatible client or thread before sending the prompt",
    async (options, methods) => {
      await fixture(options);
      await expect(invoke()).rejects.toThrow(/^ChatGPT inference failed$/);
      expect((await requests()).map(({ method }) => method)).toEqual(methods);
    },
  );

  it.each([
    [401, "PLAN_SIGN_IN"],
    [429, "PLAN_LIMIT"],
    [503, "PLAN_UNAVAILABLE"],
  ] as const)(
    "stops the batch on plan status %s without propagating diagnostics",
    async (httpStatusCode, code) => {
      const failure =
        httpStatusCode === 429 ? "responseTooManyFailedAttempts" : "httpConnectionFailed";
      await fixture({
        stream: jsonl({
          method: "error",
          params: {
            threadId,
            turnId,
            willRetry: false,
            error: { message: diagnostic, codexErrorInfo: { [failure]: { httpStatusCode } } },
          },
        }),
      });
      await expect(invoke()).rejects.toMatchObject({
        code,
        message: expect.not.stringContaining(diagnostic),
      });
    },
  );

  it("classifies a plan limit reported only on the failed turn", async () => {
    await fixture({
      stream: jsonl({
        method: "turn/completed",
        params: {
          threadId,
          turn: { id: turnId, status: "failed", error: { codexErrorInfo: "usageLimitExceeded" } },
        },
      }),
    });
    await expect(invoke()).rejects.toMatchObject({ code: "PLAN_LIMIT" });
  });

  it("keeps per-turn errors distinct from unavailable plans", async () => {
    await fixture({
      stream: jsonl({
        method: "error",
        params: { threadId, turnId, error: { codexErrorInfo: "contextWindowExceeded" } },
      }),
    });
    await expect(invoke()).rejects.toThrow(/^ChatGPT inference failed$/);
  });

  it("checks the current plan catalog before starting the client", async () => {
    network.mockReset().mockResolvedValueOnce(
      Response.json({
        models: [
          { ...selected, visibility: "hidden" },
          { ...selected, slug: "another-model" },
        ],
      }),
    );
    await fixture();
    await expect(invoke()).rejects.toThrow(/^ChatGPT inference failed$/);
    checkCatalogRequest();
    expect(await readdir(dir)).toEqual(["codex"]);
  });

  it("waits for exit and removes the workspace on cancellation", async () => {
    await fixture({ stream: "" });
    const controller = new AbortController();
    const cancelled = expect(invoke(controller.signal)).rejects.toThrow(
      /^ChatGPT cancelled or timed out$/,
    );
    try {
      await vi.waitFor(
        async () => {
          expect(await requests()).toContainEqual(
            expect.objectContaining({ method: "turn/start" }),
          );
        },
        { timeout: 3000 },
      );
    } finally {
      controller.abort(new Error(diagnostic));
      await cancelled;
    }
    const { pid } = await started();
    expect(() => process.kill(pid, 0)).toThrow();
    expect((await readdir(dir)).sort()).toEqual(fixtureFiles);
  });

  it("fails if the executable is unavailable and cleans up the workspace", async () => {
    await expect(invoke()).rejects.toThrow(/^ChatGPT inference failed$/);
    expect(await readdir(dir)).toEqual([]);
  });

  it("validates inputs and honors prior cancellation before accessing the plan", async () => {
    expect(() => codex({ model: "--profile" }, decision, token)).toThrow(/^Invalid Codex model$/);
    // @ts-expect-error The public boundary also receives untyped JavaScript inputs.
    expect(() => codex(undefined, decision, token)).toThrow(/^Invalid Codex model$/);
    await expect(invoke(AbortSignal.abort(diagnostic))).rejects.toThrow(
      /^ChatGPT cancelled or timed out$/,
    );
    for (const input of [" \n", "ä".repeat(16_385)]) {
      await expect(invoke(AbortSignal.timeout(1_000), input)).rejects.toThrow(
        /^ChatGPT inference failed$/,
      );
    }
    expect(token).not.toHaveBeenCalled();
    expect(network).not.toHaveBeenCalled();
    expect(await readdir(dir)).toEqual([]);
  });
});

it("discovers an executable on the host search path without running it", async () => {
  const signal = AbortSignal.timeout(2000);
  expect(await codexExecutable(signal)).toBeUndefined();
  await writeFile(join(dir, "codex"), "exit 6", { mode: 0o700 });
  expect(await codexExecutable(signal)).toBe(join(dir, "codex"));
  vi.stubEnv("PATH", ".");
  expect(await codexExecutable(signal)).toBeUndefined();
});
