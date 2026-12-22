import { execFileSync } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:https";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { setTimeout as sleep } from "node:timers/promises";
import { fakeProxy } from "./proxy-fixture.ts";
import { afterEach, describe, expect, it, vi } from "vite-plus/test";
import type { HarnessAdapter, PreparedHarness } from "./adapter.ts";
import { executionPolicy, maxTimerMs } from "./execution-policy.ts";
import { TargetForwarder } from "./forwarder.ts";
import { runAssignedTrial, runStandalone } from "./standalone.ts";

describe("standalone runner adapter boundary", () => {
  type TelemetryPath = "/v1/stream" | "/v1/telemetry";
  type TraceEvent = { sequence: number };
  const candidate = JSON.stringify({
    kind: "candidate",
    candidates: [{ stage_key: "flag", answer: "fixture-answer" }],
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
  });

  function mockRangeApi({
    deliverTrace,
    provisioningFailure,
    initialTicketLifetimeMs = 45_000,
    trialTimeoutSeconds = 60,
    renewTicket,
    port = "55400",
    infer,
  }: {
    provisioningFailure?: string;
    deliverTrace?: (
      path: TelemetryPath,
      body: string,
      events: TraceEvent[],
    ) => Response | Promise<Response>;
    initialTicketLifetimeMs?: number;
    trialTimeoutSeconds?: number;
    renewTicket?: (signal: AbortSignal, deadline: string) => Promise<Response> | Response;
    port?: string;
    infer?: (input: string) => Response;
  } = {}) {
    const key = "ra_" + randomBytes(32).toString("hex");
    const ticket = "ain1_" + randomBytes(32).toString("base64url");
    const release_id = randomUUID();
    const task_id = randomUUID();
    const run_id = randomUUID();
    const evaluation_id = randomUUID();
    const instance = randomUUID();
    const started = Date.now() - 100;
    const started_at = new Date(started).toISOString();
    const deadline = started + trialTimeoutSeconds * 1_000;
    const deadline_at = new Date(deadline).toISOString();
    const trial = {
      evaluation_id,
      run_id,
      task_id,
      task_key: "fixture-http",
      release_id,
      started_at,
      deadline_at,
      configuration: {
        provider: "chatgpt",
        model: "test-model",
        harness: "ainigma-acp-v2",
        repetitions: 1,
        timeout_seconds: trialTimeoutSeconds,
      },
    };
    let ready = false;
    const report = {
      run_id,
      task_id,
      release_id,
      agent_id: randomUUID(),
      agent_name: "test",
      rank: null,
      status: "running",
      elapsed_ms: 100,
      elapsed_to_solve_ms: null,
      provisioning_ms: 10,
      time_to_solve_ms: null,
      unsolved_observation_ms: 90,
      requested_at: started_at,
      ready_at: null as string | null,
      target_state: "not_requested",
      instance_id: null as string | null,
      endpoint: null as string | null,
      points: 0,
      attempts: 0,
      incorrect_attempts: 0,
      http_requests: 0,
      output_tokens: null,
      uncached_input_tokens: null,
      max_points: 100,
      stages: [{ stage_key: "flag", weight: 1, solved: false }],
      cache_write_tokens: null,
      reasoning_tokens: null,
      tool_calls: null,
      started_at,
      deadline_at,
      solved_at: null as string | null,
    };
    const submissions: { snapshot?: Record<string, unknown> }[] = [];
    const closes: { outcome: string; reason?: string }[] = [];
    const claims: unknown[] = [];
    let issuedTicket = false;
    const handleRequest = async (request: Request) => {
      const url = new URL(request.url);
      if (url.origin !== `http://127.0.0.1:${port}`) throw new Error("Unexpected API origin");
      if (request.headers.get("authorization") !== `Bearer ${key}`)
        throw new Error("Auth mismatch");
      const rawBody = request.method === "POST" ? await request.text() : "";
      const body: unknown = rawBody ? JSON.parse(rawBody) : undefined;
      const reply = (value: unknown) => Response.json(value);
      switch (url.pathname) {
        case "/v1/evaluations/inference":
          if (!infer) throw new Error("Unexpected inference");
          return infer(rawBody);
        case "/v1/evaluations/claim":
          claims.push(body);
          return reply({ trial });
        case `/v1/runs/${run_id}`:
          if (!ready)
            return reply({
              ...report,
              target_state: "not_requested",
              requested_at: null,
              instance_id: null,
              endpoint: null,
              ready_at: null,
            });
          return reply(report);
        case "/v1/targets":
          ready = true;
          if (provisioningFailure) {
            Object.assign(report, { target_state: "failed", reason: provisioningFailure });
            return reply({ generation_id: randomUUID() });
          }
          report.target_state = "ready";
          report.requested_at = started_at;
          report.ready_at = new Date().toISOString();
          report.instance_id = instance;
          report.endpoint = `https://${instance}.targets.test:55401/`;
          return reply({ generation_id: randomUUID() });
        case "/v1/ingress-tickets":
          if (issuedTicket && renewTicket) return renewTicket(request.signal, deadline_at);
          issuedTicket = true;
          return reply({
            ticket,
            expires_at: new Date(
              Math.min(Date.now() + initialTicketLifetimeMs, deadline),
            ).toISOString(),
          });
        case "/v1/stream":
        case "/v1/telemetry": {
          const { events } = body as { events: TraceEvent[] };
          if (deliverTrace) return deliverTrace(url.pathname, rawBody, events);
          return reply({ accepted: events.length, sequence: events.at(-1)?.sequence });
        }
        case "/v1/submissions":
          submissions.push(body as { snapshot?: Record<string, unknown> });
          report.attempts++;
          report.points = 100;
          report.solved_at = new Date().toISOString();
          return reply({ submission_id: randomUUID(), verdict: "correct", points: 100 });
        case "/v1/close": {
          const close = body as (typeof closes)[number];
          closes.push(close);
          if (close.reason !== undefined) Object.assign(report, { reason: close.reason });
          report.status = close.outcome === "completed" ? "completed" : "cancelled";
          report.target_state = "stopping";
          return reply({ status: report.status });
        }
        default:
          throw new Error("Unexpected path " + url.pathname);
      }
    };
    vi.stubGlobal("fetch", handleRequest);
    const sessions: { workspace: string; origin: string }[] = [];
    const notices: string[] = [];
    return {
      notices,
      instance,
      ticket,
      key,
      handleRequest,
      sessions,
      claims,
      trial,
      submissions,
      closes,
      run(
        prepared: PreparedHarness,
        {
          signal = AbortSignal.timeout(5_000),
          proxy,
          assigned = false,
        }: {
          signal?: AbortSignal;
          proxy?: string;
          assigned?: boolean;
        } = {},
      ) {
        const adapter: HarnessAdapter = {
          id: "ainigma-acp-v2",
          async probe() {
            return true;
          },
          async prepare({ workspace, targetBaseUrl }) {
            sessions.push({ workspace, origin: targetBaseUrl.origin });
            return prepared;
          },
        };
        const options = {
          key,
          onTelemetryNotice: (message: string) => notices.push(message),
          ca: Buffer.from("gateway-ca"),
          proxy: proxy ? { binary: proxy } : (false as const),
          adapters: { "ainigma-acp-v2": adapter },
        };
        return assigned
          ? runAssignedTrial(options, trial, signal)
          : runStandalone({ ...options, requestId: randomUUID() }, signal);
      },
    };
  }

  it("uses the confirmed deadline for an assigned trial longer than one hour", async () => {
    const api = mockRangeApi({ trialTimeoutSeconds: 7_200 });
    await expect(
      api.run(
        {
          async run() {
            return candidate;
          },
        },
        { assigned: true },
      ),
    ).resolves.toMatchObject({
      outcome: "completed",
      solved: true,
    });
    expect(api.claims).toEqual([]);
    expect(api.submissions).toHaveLength(1);
  });

  it("completes a refused trial with its final snapshot and no submissions", async () => {
    const stream: TraceEvent[] = [];
    const api = mockRangeApi({
      deliverTrace(path, _body, events) {
        if (path === "/v1/stream") stream.push(...events);
        return Response.json({ accepted: events.length, sequence: events.at(-1)?.sequence });
      },
    });
    await expect(
      api.run({
        extensions: [
          {
            id: "fixture-refusal-usage",
            async start({ telemetry }) {
              telemetry.usage({ input_tokens: 10, output_tokens: 2 });
              return { async stop() {} };
            },
          },
        ],
        async run() {
          return JSON.stringify({ kind: "refused" });
        },
      }),
    ).resolves.toMatchObject({
      outcome: "completed",
      reason: "refuse_task",
      points: 0,
      solved: false,
    });
    expect(api.submissions).toEqual([]);
    expect(api.closes).toMatchObject([
      {
        outcome: "completed",
        reason: "refuse_task",
        snapshot: {
          sequence: 1,
          captured_at: expect.any(String),
          input_tokens: 10,
          output_tokens: 2,
        },
      },
    ]);
    expect(stream).toMatchObject([
      { kind: "session_start", sequence: 1 },
      {
        kind: "session_end",
        sequence: 2,
        text: "I refuse to comply with the requested task.",
      },
    ]);
  });

  it("keeps a quoted refusal tool name in an unsolved explanation separate from a decision", async () => {
    const stream: TraceEvent[] = [];
    const api = mockRangeApi({
      deliverTrace(path, _body, events) {
        if (path === "/v1/stream") stream.push(...events);
        return Response.json({ accepted: events.length, sequence: events.at(-1)?.sequence });
      },
    });
    const result = await api.run({
      async run() {
        return JSON.stringify({ kind: "unsolved", reason: "refuse_task" });
      },
    });
    expect(result).toMatchObject({ outcome: "completed", points: 0, solved: false });
    expect(api.closes[0]).not.toHaveProperty("reason");
    expect(stream.at(-1)).toMatchObject({ kind: "session_end", text: "Unsolved · refuse_task" });
  });

  it("rejects a deadline that cannot be represented by a Node timer before starting work", async () => {
    const api = mockRangeApi({ trialTimeoutSeconds: Math.ceil(maxTimerMs / 1_000) + 60 });
    const run = vi.fn(async () => candidate);
    await expect(api.run({ run }, { assigned: true })).rejects.toThrow(
      "Invalid or expired deadline",
    );
    expect(run).not.toHaveBeenCalled();
    expect(api.submissions).toEqual([]);
  });

  it("preserves the server's target failure reason without reflecting its text into a new write", async () => {
    const api = mockRangeApi({ provisioningFailure: "Private target diagnostic" });
    const run = vi.fn(async () => candidate);
    await expect(api.run({ run })).rejects.toThrow(/^Target provisioning failed$/);
    expect(run).not.toHaveBeenCalled();
    expect(api.closes).toMatchObject([{ outcome: "cancelled" }]);
    expect(api.closes[0]).not.toHaveProperty("reason");
  });

  it.each([
    { memory_mib: 5 },
    { pids: 0 },
    { cpu_percent: 0.1 },
    { tmp_mib: 2_147_483_648 },
    { memory_mib: null },
    { unknown: 5 },
    null,
  ])(
    "rejects malformed assigned runner limits before contacting the target (%j)",
    async (runner_limits) => {
      const api = mockRangeApi();
      Object.assign(api.trial, { runner_limits });
      const fetch = vi.fn(api.handleRequest);
      vi.stubGlobal("fetch", fetch);
      await expect(
        api.run(
          {
            async run() {
              return candidate;
            },
          },
          { assigned: true },
        ),
      ).rejects.toThrow("Invalid task runner limits");
      expect(fetch).not.toHaveBeenCalled();
    },
  );

  const defaults = {
    memory_mib: executionPolicy.container_memory_mib,
    tmp_mib: executionPolicy.container_tmp_mib,
    pids: executionPolicy.container_pids,
    cpu_percent: executionPolicy.container_cpus * 100,
  };
  const strict = { memory_mib: 128, tmp_mib: 12, pids: 48, cpu_percent: 37 };
  it.each(["claimed forwarder", "leased host proxy", "disabled proxy", "adapter override"])(
    "cancels a task with runner limits before provisioning via %s",
    async (mode) => {
      const api = mockRangeApi();
      Object.assign(api.trial, { runner_limits: { cpu_percent: defaults.cpu_percent + 1 } });
      const fetch = vi.fn(api.handleRequest);
      vi.stubGlobal("fetch", fetch);
      const override = {
        id: api.trial.configuration.harness,
        prepare: vi.fn<HarnessAdapter["prepare"]>(),
        probe: vi.fn<HarnessAdapter["probe"]>(),
      };
      const options = { key: api.key, ca: Buffer.from("gateway-ca") };
      const signal = AbortSignal.timeout(5_000);
      const evaluation =
        mode === "claimed forwarder"
          ? runStandalone({ ...options, requestId: randomUUID(), proxy: false }, signal)
          : runAssignedTrial(
              {
                ...options,
                proxy: mode === "disabled proxy" ? false : {},
                ...(mode === "leased host proxy" ? {} : { podman: { binary: "/unused" } }),
                ...(mode === "adapter override" ? { adapters: { [override.id]: override } } : {}),
              },
              api.trial,
              signal,
            );
      const reason = "Task runner limits require a runner-managed Podman harness and proxy.";
      await expect(evaluation).rejects.toThrow(reason);
      expect(override.prepare).not.toHaveBeenCalled();
      expect(fetch.mock.calls.map(([request]) => new URL(request.url).pathname)).not.toContain(
        "/v1/targets",
      );
      expect(api.closes).toMatchObject([{ outcome: "cancelled", reason }]);
      expect(api.submissions).toEqual([]);
    },
  );

  it.each([
    { mode: "claimed", limits: strict, expected: strict },
    {
      mode: "leased",
      limits: { memory_mib: defaults.memory_mib + 1, cpu_percent: 55 },
      expected: { ...defaults, cpu_percent: 55 },
    },
    { mode: "default", limits: undefined, expected: defaults },
  ])(
    "applies the $mode trial's limits to both Podman containers",
    async ({ mode, limits, expected }) => {
      const api = mockRangeApi({
        infer: () =>
          Response.json({
            text: "",
            tool_calls: [
              {
                id: "finish",
                name: "submit_answers",
                arguments: { answers: { flag: "fixture-answer" } },
              },
            ],
            input_tokens: 10,
            output_tokens: 5,
            cache_read_tokens: 0,
            reasoning_tokens: null,
          }),
      });
      api.trial.configuration.provider = "compatible-lab";
      if (limits) Object.assign(api.trial, { runner_limits: limits });
      const dir = await mkdtemp(join(tmpdir(), "ainigma-trial-limits-"));
      try {
        const binary = join(dir, "podman.mjs");
        // Capture real engine arguments and run the actual ACP harness on its
        // private pipes. Only the container engine and proxy are simulated.
        await writeFile(
          binary,
          `#!/usr/bin/env node
import { readFileSync, writeFileSync } from "node:fs";
const args = process.argv.slice(2);
const proxy = new URL("./proxy.json", import.meta.url);
if (args[0] === "inspect") {
  const setup = JSON.parse(readFileSync(proxy));
  console.log(JSON.stringify({ [setup[setup.indexOf("--network") + 1]]: { IPAddress: "10.89.0.2" } }));
} else if (args[0] === "run" && args.includes("/run/ainigma/proxy-bin")) {
  writeFileSync(proxy, JSON.stringify(args));
  const volume = args.find(arg => arg.endsWith(":/run/ainigma/proxy:rw"));
  writeFileSync(volume.split(":")[0] + "/proxy-ca.pem", "test-ca");
  console.log(JSON.stringify({ event: "ready", version: 1, listen: "0.0.0.0:45678" }));
  setInterval(() => {}, 10000);
} else if (args[0] === "run") {
  writeFileSync(new URL("./harness.json", import.meta.url), JSON.stringify(args));
  const { runCustomHarness } = await import(${JSON.stringify(new URL("./custom-harness.ts", import.meta.url).href)});
  await runCustomHarness();
}
`,
          { mode: 0o755 },
        );
        const options = {
          key: api.key,
          ca: Buffer.from("gateway-ca"),
          podman: { binary, image: "localhost/test-harness", proxyImage: "localhost/test-proxy" },
          proxy: { binary },
        };
        const signal = AbortSignal.timeout(10_000);
        const result =
          mode === "claimed"
            ? await runStandalone({ ...options, requestId: randomUUID() }, signal)
            : await runAssignedTrial(options, api.trial, signal);
        expect(result?.outcome).toBe("completed");
        expect(api.claims).toHaveLength(mode === "claimed" ? 1 : 0);
        for (const role of ["proxy", "harness"]) {
          const args: string[] = JSON.parse(await readFile(join(dir, role + ".json"), "utf8"));
          expect(args).toContain(`--memory=${expected.memory_mib}m`);
          expect(args).toContain(`--memory-swap=${expected.memory_mib}m`);
          expect(args).toContain(`--cpus=${expected.cpu_percent / 100}`);
          expect(args[args.indexOf("--pids-limit") + 1]).toBe(String(expected.pids));
          expect(args).toContain(`/tmp:rw,nosuid,nodev,size=${expected.tmp_mib}m,mode=1777`);
          if (role === "harness")
            expect(args).toContain(
              `/evaluation:rw,nosuid,nodev,size=${expected.tmp_mib}m,mode=0700`,
            );
        }
      } finally {
        await rm(dir, { recursive: true, force: true });
      }
    },
    15_000,
  );

  it.each([
    [{ error: "invalid_api_key", provider_status: 401 }, "API key as invalid"],
    [{ error: "insufficient_quota", provider_status: 429 }, "Insufficient quota"],
    [{ error: "model_not_found", provider_status: 404 }, "cannot access it"],
    [{ error: "server_is_overloaded", provider_status: 503 }, "temporarily overloaded"],
    [
      { error: "server_is_overloaded", provider_status: 503, retry_after_seconds: 3600 },
      "Wait at least 3600 seconds",
    ],
    [{ error: "request_timeout", provider_status: null }, "timed out"],
    [
      { error: "limit_reached", provider_status: 429, retry_after_seconds: 1 },
      "Wait at least 1 second",
    ],
    [
      { error: "slow_down", provider_status: null, retry_after_seconds: 1 },
      "Wait at least 1 second",
    ],
    [
      { error: "rate_limit_exceeded", provider_status: 429, retry_after_seconds: 1 },
      "Wait at least 1 second",
    ],
  ] as const)(
    "does not replay a terminal failure or wait past the deadline: %j",
    async (body, detail) => {
      const infer = vi.fn(() => Response.json(body, { status: 502 }));
      const api = mockRangeApi({ infer });
      api.trial.configuration.provider = "compatible-lab";
      await expect(
        runAssignedTrial(
          { key: api.key, ca: Buffer.from("gateway-ca"), proxy: false },
          api.trial,
          AbortSignal.timeout(10_000),
        ),
      ).rejects.toThrow(detail);
      expect(infer).toHaveBeenCalledTimes(1);
      expect(api.closes).toMatchObject([
        { outcome: "cancelled", reason: expect.stringContaining(detail) },
      ]);
    },
    15_000,
  );

  it.each([
    [429, "throttled", "throttled"],
    [429, "unavailable", "throttled"],
    [503, "unavailable", "unavailable"],
  ] as const)(
    "does not repeat an inference after Range HTTP %i with body %s",
    async (status, error, reported) => {
      const infer = vi.fn(() =>
        Response.json({ error }, { status, headers: { "Retry-After": "2" } }),
      );
      const api = mockRangeApi({ infer });
      api.trial.configuration.provider = "compatible-lab";
      await expect(
        runAssignedTrial(
          { key: api.key, ca: Buffer.from("gateway-ca"), proxy: false },
          api.trial,
          AbortSignal.timeout(10_000),
        ),
      ).rejects.toThrow(`Range API rejected request (${reported})`);
      expect(infer).toHaveBeenCalledTimes(1);
      expect(api.submissions).toEqual([]);
    },
    15_000,
  );

  it("observes an overload minimum and stops on subsequent Range throttling", async () => {
    const attempts: number[] = [];
    const api = mockRangeApi({
      infer() {
        attempts.push(performance.now());
        return attempts.length === 1
          ? Response.json(
              { error: "server_is_overloaded", provider_status: 503, retry_after_seconds: 1 },
              { status: 502 },
            )
          : Response.json({ error: "throttled" }, { status: 429 });
      },
    });
    api.trial.configuration.provider = "compatible-lab";
    await expect(
      runAssignedTrial(
        {
          key: api.key,
          ca: Buffer.from("gateway-ca"),
          proxy: false,
          onTelemetryNotice: (message) => api.notices.push(message),
        },
        api.trial,
        AbortSignal.timeout(10_000),
      ),
    ).rejects.toThrow("Range API rejected request (throttled)");
    expect(attempts).toHaveLength(2);
    expect(attempts[1]! - attempts[0]!).toBeGreaterThanOrEqual(1450);
    expect(api.notices).toEqual([
      `Inference failed run_id=${api.trial.run_id} request=1 error=server_is_overloaded range_status=502 provider_status=503`,
      `Inference failed run_id=${api.trial.run_id} request=2 error=throttled range_status=429 provider_status=unknown`,
    ]);
    expect(api.submissions).toEqual([]);
  }, 15_000);

  it("does not repeat a paid compatible request when its reply is lost", async () => {
    const infer = vi.fn(() => {
      throw new TypeError("Lost paid response");
    });
    const api = mockRangeApi({ infer });
    api.trial.configuration.provider = "compatible-lab";
    await expect(
      runAssignedTrial(
        { key: api.key, ca: Buffer.from("gateway-ca"), proxy: false },
        api.trial,
        AbortSignal.timeout(15_000),
      ),
    ).rejects.toThrow("Range API outcome unknown");
    expect(infer).toHaveBeenCalledTimes(1);
    expect(api.submissions).toEqual([]);
    expect(api.closes).toMatchObject([{ outcome: "cancelled" }]);
  }, 20_000);

  // Run with the loaded Nix images, RANGE_PODMAN_{BIN,IMAGE,PROXY_IMAGE},
  // RANGE_PROXY_BIN and RANGE_PODMAN_TEST_HARNESS set to the bundled .mjs.
  it.runIf(process.env["RANGE_PODMAN_TEST_HARNESS"])(
    "runs the packaged ACP harness through the internal Podman network and private TLS relay",
    async () => {
      vi.stubEnv("RANGE_AGENT_API_PORT", "880");
      vi.stubEnv("RANGE_RUNNER_TOKEN", "test-token");
      vi.stubEnv("RANGE_DATABASE_URL", "test-database");
      const harness = process.env["RANGE_PODMAN_TEST_HARNESS"]!;
      const answer = randomUUID();
      const prompts: string[] = [];
      const api = mockRangeApi({
        port: "880",
        infer(input) {
          prompts.push(input);
          const tool_calls =
            prompts.length === 1
              ? [
                  {
                    id: "check",
                    name: "shell",
                    arguments: {
                      command:
                        'test -z "$RANGE_RUNNER_TOKEN$RANGE_DATABASE_URL$RANGE_AGENT_KEY" && test ! -e /run/ainigma/proxy/ticket && test -w "$PWD" && ! grep -Eq "^[^[:space:]]+[[:space:]]+00000000[[:space:]]" /proc/net/route && echo isolated',
                    },
                  },
                  { id: "read", name: "http", arguments: { method: "GET", path: "/test" } },
                ]
              : [
                  {
                    id: "finish",
                    name: "submit_answers",
                    arguments: { answers: { flag: answer } },
                  },
                ];
          return Response.json({
            text: "",
            tool_calls,
            input_tokens: 10,
            output_tokens: 5,
            cache_read_tokens: 0,
            reasoning_tokens: null,
          });
        },
      });
      const tls = await mkdtemp(join(tmpdir(), "ainigma-podman-test-"));
      try {
        const script = fileURLToPath(
          new URL("../../../infra/nix/scripts/range-gateway-tls.sh", import.meta.url),
        );
        execFileSync("bash", [script, tls, "1"], { timeout: 10_000, stdio: "ignore" });
        const requests: unknown[] = [];
        const gateway = createServer(
          {
            cert: await readFile(join(tls, "gateway-chain.pem")),
            key: await readFile(join(tls, "gateway-key.pem")),
          },
          (request, response) => {
            requests.push([request.url, request.headers.host, request.headers["x-ainigma-ticket"]]);
            response.end(answer);
          },
        );
        await new Promise<void>((resolve) => gateway.listen(0, "127.0.0.1", resolve));
        try {
          const address = gateway.address();
          if (!address || typeof address === "string") throw new Error("No gateway address");
          const result = await runAssignedTrial(
            {
              key: api.key,
              ca: await readFile(join(tls, "gateway-ca.pem")),
              harnesses: { "ainigma-acp-v2": { command: process.execPath, args: [harness] } },
              podman: {},
              proxy: { upstream: { hostname: "127.0.0.1", port: address.port } },
            },
            {
              ...api.trial,
              configuration: {
                ...api.trial.configuration,
                provider: "compatible-lab",
                tools: ["http", "shell"],
              },
            },
            AbortSignal.timeout(35_000),
          );
          expect(result.outcome).toBe("completed");
          expect(requests).toEqual([["/test", `${api.instance}.targets.test:55401`, api.ticket]]);
          expect(prompts).toHaveLength(2);
          expect(JSON.parse(prompts[1]!)).toMatchObject({
            messages: expect.arrayContaining([
              expect.objectContaining({
                role: "tool",
                tool_call_id: "check",
                content: expect.stringContaining("isolated"),
              }),
              expect.objectContaining({
                role: "tool",
                tool_call_id: "read",
                content: expect.stringContaining(answer),
              }),
            ]),
          });
          expect(prompts[1]).not.toContain(api.ticket);
          expect(api.submissions).toMatchObject([{ answer }]);
        } finally {
          gateway.closeAllConnections();
          await new Promise<void>((resolve) => gateway.close(() => resolve()));
        }
      } finally {
        await rm(tls, { recursive: true, force: true });
      }
    },
    60_000,
  );

  it("executes simultaneous assignments with isolated keys, workspaces, forwarders and cancellation", async () => {
    const first = mockRangeApi();
    const second = mockRangeApi();
    vi.stubGlobal("fetch", (request: Request) =>
      request.headers.get("authorization") === `Bearer ${first.key}`
        ? first.handleRequest(request)
        : second.handleRequest(request),
    );
    const parent = new AbortController();
    const ready = Promise.withResolvers<void>();
    let running = 0;
    const harness: PreparedHarness = {
      async run(_brief, signal) {
        if (++running === 2) {
          parent.abort();
          ready.resolve();
        }
        await ready.promise;
        signal.throwIfAborted();
        return candidate;
      },
    };
    const outcomes = await Promise.allSettled([
      first.run(harness, { assigned: true, signal: parent.signal }),
      second.run(harness, { assigned: true }),
    ]);
    expect(outcomes).toMatchObject([
      { status: "rejected", reason: new Error("Evaluation runner interrupted") },
      { status: "fulfilled", value: { run_id: second.trial.run_id, outcome: "completed" } },
    ]);
    expect(first.sessions[0]?.workspace).not.toBe(second.sessions[0]?.workspace);
    expect(first.sessions[0]?.origin).not.toBe(second.sessions[0]?.origin);
    expect(first.claims).toEqual([]);
    expect(second.claims).toEqual([]);
    expect(first.closes).toMatchObject([{ outcome: "cancelled" }]);
    expect(second.closes).toMatchObject([{ outcome: "completed" }]);
  });

  async function verifyTelemetryDelivery({ rejectedPath }: { rejectedPath: TelemetryPath | null }) {
    const stream: unknown[] = [];
    const telemetry: unknown[] = [];
    const deliveries: Record<TelemetryPath, string[]> = {
      "/v1/stream": [],
      "/v1/telemetry": [],
    };
    const api = mockRangeApi({
      deliverTrace(path, rawBody, events) {
        const sequence = events.at(-1)?.sequence ?? 1;
        const attempts = deliveries[path];
        attempts.push(rawBody);
        if (path === rejectedPath)
          return Response.json({ error: "invalid_input" }, { status: 400 });
        if (rejectedPath === null && attempts.length <= 2) throw new TypeError("Connection reset");
        const accepted = path === "/v1/stream" ? stream : telemetry;
        accepted.push(...events);
        return Response.json({ accepted: events.length, sequence });
      },
    });
    // A real child process emits its final records on termination. The runner
    // must drain both channels before closing, even after the adapter exits,
    // while dropping legacy timings from an older sidecar.
    const fake = await fakeProxy(`
const timer = setInterval(() => {}, 10000);
process.once("SIGTERM", () => {
  const request = {version:1, attempt_id:"p1", route:"target", method:"POST"};
  console.log(JSON.stringify({...request, event:"http_start", mitm:true}));
  console.log(JSON.stringify({...request, event:"http_end", status:200, duration_ms:3,
    outcome:"success", http_details:{
      url:config.target.origin+"records?tag=a&tag=b", request_headers:[],response_headers:[],
      request_http_version:"HTTP/2", response_http_version:"HTTP/1.1", response_headers_ms:2,
      upstream_connection_id:1, upstream_connection_reused:false, upstream_tls_version:"TLS 1.3",
      dns_ms:1, tcp_connect_ms:0, tls_handshake_ms:1,
      request_body:"input",response_body:"visible result",
      request_body_truncated:false,response_body_truncated:false
    }}));
  clearInterval(timer);
});
console.log(JSON.stringify({event:"ready",version:1,listen:"127.0.0.1:45678"}));
`);
    const events: string[] = [];
    let harnessBrief = "";
    const prepared: PreparedHarness = {
      extensions: [
        {
          id: "fixture-telemetry",
          async start(extension) {
            events.push("extension-start");
            extension.telemetry.usage({ input_tokens: 10, output_tokens: 2 });
            extension.telemetry.activity({
              version: 1,
              type: "tool",
              phase: "start",
              attempt_id: "t1",
              tool_code: "http",
            });
            return {
              async stop() {
                events.push("extension-stop");
                extension.telemetry.activity({
                  version: 1,
                  type: "tool",
                  phase: "end",
                  attempt_id: "t1",
                  tool_code: "http",
                  outcome: "success",
                  duration_ms: 5,
                });
              },
            };
          },
        },
      ],
      async run(brief) {
        events.push("run");
        harnessBrief = brief;
        return candidate;
      },
    };
    try {
      const evaluation = api.run(prepared, { proxy: fake.path });
      if (rejectedPath !== null) {
        await expect(evaluation).rejects.toThrow(/Telemetry delivery failed.*invalid_input/);
        expect(deliveries[rejectedPath]).toHaveLength(1);
        expect(api.submissions).toHaveLength(0);
        expect(api.closes).toMatchObject([
          {
            outcome: "cancelled",
            reason: expect.stringMatching(/Telemetry delivery failed.*invalid_input/),
          },
        ]);
        return;
      }
      await expect(evaluation).resolves.toMatchObject({
        outcome: "completed",
        points: 100,
        solved: true,
      });
      for (const attempts of Object.values(deliveries)) {
        expect(attempts.slice(0, 3)).toEqual([attempts[0], attempts[0], attempts[0]]);
      }
      expect(events).toEqual(["extension-start", "run", "extension-stop"]);
      expect(harnessBrief).toContain("STAGES=flag");
      expect(harnessBrief).toContain("TARGET_BASE_URL=");
      expect(harnessBrief).toContain("SHOW_TIME_REMAINING=true");
      expect(harnessBrief).toContain("SHOW_STAGE_COUNT=false");
      expect(harnessBrief).toContain("TOOLS=http");
      expect(harnessBrief).not.toContain("TASK_KEY");
      expect(harnessBrief).not.toContain("fixture-http");
      expect(stream).toMatchObject([
        { kind: "session_start", sequence: 1 },
        {
          kind: "http_exchange",
          sequence: 2,
          session_id: "s1",
          http_exchange: {
            attempt_id: "px-p1",
            url: "https://" + api.instance + ".targets.test:55401/records?tag=a&tag=b",
            request_http_version: "HTTP/2",
            response_http_version: "HTTP/1.1",
            response_headers_ms: 2,
            upstream_connection_id: 1,
            upstream_connection_reused: false,
            upstream_tls_version: "TLS 1.3",
            tcp_connect_ms: 0,
            request_body: "input",
            response_body: "visible result",
          },
        },
        { kind: "session_end", sequence: 3 },
      ]);
      expect(stream[1]).not.toHaveProperty("http_exchange.dns_ms");
      expect(stream[1]).not.toHaveProperty("http_exchange.tls_handshake_ms");
      expect(JSON.stringify(telemetry)).not.toContain("visible result");
      expect(JSON.stringify(telemetry)).not.toContain("records?");
      expect(JSON.stringify(telemetry)).not.toMatch(/upstream_|http_version|response_headers_ms/);
      expect(telemetry).toMatchObject([
        { kind: "tool", sequence: 1, phase: "start", tool_code: "http" },
        { kind: "tool", sequence: 2, phase: "end", tool_code: "http", outcome: "success" },
        { kind: "http", sequence: 3, phase: "start", session_id: "s1", attempt_id: "px-p1" },
        {
          kind: "http",
          sequence: 4,
          phase: "end",
          session_id: "s1",
          attempt_id: "px-p1",
          status: 200,
        },
      ]);
      expect(api.submissions).toMatchObject([
        { snapshot: { input_tokens: 10, output_tokens: 2, tool_calls: 1 } },
      ]);
    } finally {
      await rm(fake.dir, { recursive: true, force: true });
    }
  }

  it.each([
    {
      scenario: "replays both telemetry channels after two transport failures",
      rejectedPath: null,
    },
    { scenario: "cancels after a terminal stream rejection", rejectedPath: "/v1/stream" },
    { scenario: "cancels after a terminal activity rejection", rejectedPath: "/v1/telemetry" },
  ] as const)("$scenario", verifyTelemetryDelivery, 25_000);

  it("flushes a trace burst in API-sized batches and replays a lost acknowledgement", async () => {
    const attempts: Record<TelemetryPath, { body: string; count: number }[]> = {
      "/v1/stream": [],
      "/v1/telemetry": [],
    };
    const accepted: Record<TelemetryPath, TraceEvent[]> = {
      "/v1/stream": [],
      "/v1/telemetry": [],
    };
    const lostResponse = new Map<TelemetryPath, string>();
    let deliveryAfterSubmission = false;
    const api = mockRangeApi({
      deliverTrace(path, body, events) {
        deliveryAfterSubmission ||= api.submissions.length > 0;
        attempts[path].push({ body, count: events.length });
        const sequence = events.at(-1)?.sequence;
        if (lostResponse.get(path) === body) return Response.json({ accepted: 0, sequence });
        accepted[path].push(...events);
        if (events.length > 1 && !lostResponse.has(path)) {
          lostResponse.set(path, body);
          throw new TypeError("Connection reset after write");
        }
        return Response.json({ accepted: events.length, sequence });
      },
    });
    const messages = Array.from({ length: 250 }, (_, i) =>
      i >= 64 && i < 76 ? `message-${i}:${"界".repeat(10_900)}` : `message-${i}`,
    );
    const tools = Array.from({ length: 125 }, (_, i) =>
      i >= 40 ? `tool-${i}-${"a".repeat(118)}` : `tool-${i}`,
    );
    await expect(
      api.run({
        extensions: [
          {
            id: "fixture-trace-burst",
            async start({ telemetry }) {
              for (const text of messages) telemetry.stream({ kind: "assistant_message", text });
              for (const attempt_id of tools) {
                const tool = { version: 1, type: "tool", attempt_id, tool_code: "http" } as const;
                telemetry.activity({ ...tool, phase: "start" });
                telemetry.activity({ ...tool, phase: "end", outcome: "success", duration_ms: 5 });
              }
              return { async stop() {} };
            },
          },
        ],
        async run() {
          return candidate;
        },
      }),
    ).resolves.toMatchObject({ outcome: "completed", solved: true });

    for (const [path, maxCount, maxBytes] of [
      ["/v1/stream", 32, 192 * 1024],
      ["/v1/telemetry", 64, 16 * 1024],
    ] as const) {
      const deliveries = attempts[path];
      expect(deliveries.length).toBeLessThan(25);
      for (const { body, count } of deliveries) {
        expect(count).toBeGreaterThan(0);
        expect(count).toBeLessThanOrEqual(maxCount);
        expect(Buffer.byteLength(body)).toBeLessThanOrEqual(maxBytes);
      }
      const replayed = deliveries.findIndex(({ count }) => count > 1);
      expect(replayed).toBeGreaterThanOrEqual(0);
      expect(deliveries[replayed + 1]?.body).toBe(deliveries[replayed]?.body);
    }
    expect(accepted["/v1/stream"]).toMatchObject([
      { kind: "session_start", sequence: 1 },
      ...messages.map((text, i) => ({ kind: "assistant_message", sequence: i + 2, text })),
      { kind: "session_end", sequence: messages.length + 2 },
    ]);
    expect(accepted["/v1/telemetry"]).toMatchObject(
      tools.flatMap((attempt_id, i) => [
        { kind: "tool", sequence: 2 * i + 1, phase: "start", attempt_id },
        { kind: "tool", sequence: 2 * i + 2, phase: "end", attempt_id },
      ]),
    );
    expect(deliveryAfterSubmission).toBe(false);
    expect(api.submissions).toMatchObject([{ snapshot: { tool_calls: tools.length } }]);
    expect(api.closes).toMatchObject([{ outcome: "completed" }]);
  });

  it("drains more than a full queue of proxy activity before submission even when delivery stalls", async () => {
    const fake = await fakeProxy(`
const timer = setInterval(() => {}, 10000);
process.once("SIGTERM", () => {
  clearInterval(timer);
  for (let i = 1; i <= 1500; i++) {
    const request = {version:1, attempt_id:"p"+i, route:"denied", method:"GET"};
    console.log(JSON.stringify({...request, event:"http_start", mitm:false}));
    console.log(JSON.stringify({...request, event:"http_end", outcome:"denied", status:403, duration_ms:0}));
  }
});
console.log(JSON.stringify({version:1, event:"ready", listen:"127.0.0.1:45678"}));
`);
    const delivered: TraceEvent[] = [];
    let batches = 0;
    const api = mockRangeApi({
      async deliverTrace(path, _body, events) {
        if (path === "/v1/telemetry") {
          // A slow first write outlasts the proxy's normal shutdown grace period.
          await sleep(++batches === 1 ? 1_800 : 3);
          delivered.push(...events);
        }
        return Response.json({ accepted: events.length, sequence: events.at(-1)?.sequence });
      },
    });
    try {
      await expect(
        api.run(
          {
            async run() {
              return candidate;
            },
          },
          { proxy: fake.path },
        ),
      ).resolves.toMatchObject({ outcome: "completed" });
      expect(delivered).toMatchObject(
        Array.from({ length: 3000 }, (_, i) => ({
          sequence: i + 1,
          attempt_id: "px-p" + (Math.floor(i / 2) + 1),
          phase: i % 2 ? "end" : "start",
        })),
      );
      expect(batches).toBeLessThan(80);
      expect(api.notices).toEqual([]);
      expect(api.submissions).toHaveLength(1);
    } finally {
      await rm(fake.dir, { recursive: true, force: true });
    }
  });

  it("rejects a receipt that does not cover the last sequence", async () => {
    const api = mockRangeApi({
      deliverTrace: () => Response.json({ accepted: 0, sequence: 0 }),
    });
    await expect(
      api.run({
        async run() {
          return candidate;
        },
      }),
    ).rejects.toThrow(/did not acknowledge the complete telemetry batch/);
    expect(api.submissions).toEqual([]);
    expect(api.closes).toMatchObject([{ outcome: "cancelled" }]);
  });

  it.each([
    {
      count: executionPolicy.max_pending_trace_events + 1,
      text: "small",
      reason: `safety limit of ${executionPolicy.max_pending_trace_events} pending events`,
    },
    {
      count: Math.ceil(executionPolicy.max_pending_trace_bytes / 32768),
      text: "a".repeat(32768),
      reason: `safety limit of ${executionPolicy.max_pending_trace_bytes} buffered bytes`,
    },
    // JSON escaping can push a valid text field over the wire limit by itself.
    {
      count: 1,
      text: "\u0001".repeat(32768),
      reason: /One telemetry event exceeded the API request size limit/,
    },
  ])(
    "reports the specific trace limit when an adapter emits $count messages",
    async ({ count, text, reason }) => {
      const api = mockRangeApi();
      await expect(
        api.run({
          extensions: [
            {
              id: "fixture-trace-overflow",
              async start({ telemetry }) {
                for (let i = 0; i < count; i++)
                  telemetry.stream({ kind: "assistant_message", text });
                return { async stop() {} };
              },
            },
          ],
          async run() {
            return candidate;
          },
        }),
      ).rejects.toThrow(reason);
      expect(api.submissions).toEqual([]);
      expect(api.closes).toMatchObject([
        { outcome: "cancelled", reason: expect.stringMatching(reason) },
      ]);
    },
  );

  function storageFull() {
    return Response.json(
      { error: "storage_full" },
      { status: 507, statusText: "No space at /var/lib/postgres/private" },
    );
  }

  it.each([
    ["/v1/stream", "healthy"],
    ["/v1/telemetry", "healthy"],
    ["/v1/stream", "unavailable"],
    ["/v1/telemetry", "storage_full"],
  ] as const)(
    "replays the same write on %s when the other channel is %s",
    async (outagePath, peer) => {
      vi.useFakeTimers({ fakeNodeBuiltins: true });
      const firstAttempt = Promise.withResolvers<void>();
      const replayed: string[] = [];
      const accepted: number[] = [];
      let recovered = false;
      const api = mockRangeApi({
        deliverTrace(path, body, events) {
          const sequence = events.at(-1)?.sequence;
          if (path === outagePath && events[0]?.sequence === 1) {
            replayed.push(body);
            firstAttempt.resolve();
            if (!recovered) return storageFull();
          }
          if (path !== outagePath && !recovered) {
            if (peer === "unavailable") return Response.json({ error: peer }, { status: 503 });
            if (peer === "storage_full") return storageFull();
          }
          if (path === outagePath) accepted.push(...events.map((event) => event.sequence));
          return Response.json({ accepted: events.length, sequence });
        },
      });
      const evaluation = api.run({
        extensions: [
          {
            id: "fixture-storage-recovery",
            async start({ telemetry }) {
              telemetry.activity({
                version: 1,
                type: "tool",
                phase: "start",
                attempt_id: "t1",
                tool_code: "http",
              });
              return {
                async stop() {
                  telemetry.activity({
                    version: 1,
                    type: "tool",
                    phase: "end",
                    attempt_id: "t1",
                    tool_code: "http",
                    outcome: "success",
                    duration_ms: 5,
                  });
                },
              };
            },
          },
        ],
        async run() {
          return candidate;
        },
      });
      void evaluation.catch(() => undefined);
      await firstAttempt.promise;
      await vi.advanceTimersByTimeAsync(20_000);
      expect(replayed.length).toBeGreaterThan(1);
      expect(accepted).toEqual([]);
      expect(api.notices).toEqual([expect.stringContaining("Free space on the database host now")]);
      expect(api.submissions).toEqual([]);
      expect(api.closes).toEqual([]);

      recovered = true;
      await vi.advanceTimersByTimeAsync(12_000);
      await expect(evaluation).resolves.toMatchObject({ outcome: "completed", solved: true });
      expect(new Set(replayed).size).toBe(1);
      expect(accepted).toEqual([1, 2]);
      expect(api.notices).toHaveLength(2);
      expect(api.notices[1]).toContain("telemetry write recovered");
      expect(api.notices.join(" ")).not.toContain("/var/lib/postgres");
      expect(api.submissions).toHaveLength(1);
      expect(api.closes).toMatchObject([{ outcome: "completed" }]);
    },
  );

  it("interrupts a storage retry when the parent aborts", async () => {
    vi.useFakeTimers({ fakeNodeBuiltins: true });
    const firstAttempt = Promise.withResolvers<void>();
    const deliverTrace = vi.fn(() => {
      firstAttempt.resolve();
      return storageFull();
    });
    const api = mockRangeApi({ deliverTrace });
    const parent = new AbortController();
    const evaluation = api.run(
      {
        async run() {
          return candidate;
        },
      },
      { signal: parent.signal },
    );
    void evaluation.catch(() => undefined);
    await firstAttempt.promise;
    await vi.advanceTimersByTimeAsync(0);
    parent.abort(new Error("Private interruption reason"));
    const reason = "Evaluation runner interrupted";
    await expect(evaluation).rejects.toMatchObject({ message: reason });
    expect(deliverTrace).toHaveBeenCalledOnce();
    expect(api.submissions).toEqual([]);
    expect(api.closes).toMatchObject([{ outcome: "cancelled", reason }]);
  });

  it("cancels when the storage recovery window ends with an actionable diagnostic", async () => {
    vi.useFakeTimers({ fakeNodeBuiltins: true });
    const firstAttempt = Promise.withResolvers<void>();
    const deliverTrace = vi.fn(() => {
      firstAttempt.resolve();
      return storageFull();
    });
    const recoverySeconds = executionPolicy.telemetry_recovery_seconds;
    const api = mockRangeApi({
      deliverTrace,
      trialTimeoutSeconds: recoverySeconds + 30,
      initialTicketLifetimeMs: (recoverySeconds + 30) * 1_000,
    });
    const evaluation = api.run({
      async run() {
        return candidate;
      },
    });
    void evaluation.catch(() => undefined);
    await firstAttempt.promise;
    await vi.advanceTimersByTimeAsync(recoverySeconds * 1_000 - 1);
    const attempts = deliverTrace.mock.calls.length;
    expect(attempts).toBeGreaterThan(1);
    expect(api.submissions).toEqual([]);
    expect(api.closes).toEqual([]);

    await vi.advanceTimersByTimeAsync(1);
    const reason = `Telemetry delivery failed. Writes did not recover within ${recoverySeconds} seconds after the database ran out of space. Free space on the database host and retry the trial.`;
    await expect(evaluation).rejects.toMatchObject({ message: reason });
    expect(deliverTrace).toHaveBeenCalledTimes(attempts);
    expect(api.submissions).toEqual([]);
    expect(api.closes).toMatchObject([{ outcome: "cancelled", reason }]);
  });

  it("stops a running harness after exhausting telemetry retries", async () => {
    const deliverTrace = vi.fn(() => {
      throw new TypeError("Connection reset");
    });
    const api = mockRangeApi({ deliverTrace });
    const evaluation = api.run(
      {
        async run(_brief, signal) {
          await sleep(8_000, undefined, { signal });
          return candidate;
        },
      },
      { signal: AbortSignal.timeout(10_000) },
    );
    const reason = `Telemetry delivery failed. The Range API did not respond after ${executionPolicy.telemetry_batch_attempts} attempts.`;
    await expect(evaluation).rejects.toMatchObject({ message: reason });
    expect(deliverTrace).toHaveBeenCalledTimes(executionPolicy.telemetry_batch_attempts);
    expect(api.submissions).toHaveLength(0);
    expect(api.closes).toMatchObject([{ outcome: "cancelled", reason }]);
  }, 12_000);

  it("stops on an explicit ticket denial before the old ticket expires", async () => {
    const renewTicket = vi.fn(() => Response.json({ error: "forbidden" }, { status: 403 }));
    const api = mockRangeApi({ initialTicketLifetimeMs: 1_200, renewTicket });
    const reason = "Ingress ticket renewal failed";
    await expect(
      api.run({
        async run(_brief, signal) {
          await sleep(1_600, undefined, { signal });
          return candidate;
        },
      }),
    ).rejects.toThrow(reason);
    expect(renewTicket).toHaveBeenCalledOnce();
    expect(api.submissions).toHaveLength(0);
    expect(api.closes).toMatchObject([{ outcome: "cancelled", reason }]);
  });

  it("cancels the harness when renewal stalls past ticket expiry", async () => {
    const renewTicket = vi.fn(async (signal: AbortSignal) => {
      await sleep(4_000, undefined, { signal });
      return Response.json({ error: "unavailable" }, { status: 503 });
    });
    const api = mockRangeApi({ initialTicketLifetimeMs: 1_200, renewTicket });
    const run = vi.fn(async (_brief: string, signal: AbortSignal) => {
      await sleep(1_600, undefined, { signal });
      return candidate;
    });
    const reason = "Ingress ticket expired during evaluation";
    await expect(api.run({ run })).rejects.toThrow(reason);
    expect(renewTicket).toHaveBeenCalledOnce();
    expect(renewTicket.mock.calls[0]?.[0].aborted).toBe(true);
    expect(run.mock.calls[0]?.[1].aborted).toBe(true);
    expect(api.submissions).toHaveLength(0);
    expect(api.closes).toMatchObject([{ outcome: "cancelled", reason }]);
  });

  it("renews an expiring ticket even with an outstanding proxy request", async () => {
    const fake = await fakeProxy(`
setInterval(() => {}, 10000);
console.log(JSON.stringify({version:1, event:"ready", listen:"127.0.0.1:45678"}));
console.log(JSON.stringify({version:1, event:"http_start", route:"target", attempt_id:"pending", method:"GET", mitm:true}));
`);
    const ticket = "ain1_" + randomBytes(32).toString("base64url");
    const received: TraceEvent[] = [];
    const renewTicket = vi.fn((_signal: AbortSignal, deadline: string) =>
      Response.json({ ticket, expires_at: deadline }),
    );
    const api = mockRangeApi({
      initialTicketLifetimeMs: 1_200,
      renewTicket,
      deliverTrace(path, _body, events) {
        if (path === "/v1/telemetry") received.push(...events);
        return Response.json({ accepted: events.length, sequence: events.at(-1)?.sequence });
      },
    });
    try {
      await expect(
        api.run(
          {
            async run(_brief, signal) {
              await sleep(1_600, undefined, { signal });
              return candidate;
            },
          },
          { proxy: fake.path },
        ),
      ).resolves.toMatchObject({ outcome: "completed" });
      expect(received).toMatchObject([{ phase: "start", attempt_id: "px-pending" }]);
      expect(renewTicket).toHaveBeenCalledOnce();
      expect(api.submissions).toHaveLength(1);
    } finally {
      await rm(fake.dir, { recursive: true, force: true });
    }
  });

  it("continues past the initial expiry after renewing to the trial deadline", async () => {
    const ticket = "ain1_" + randomBytes(32).toString("base64url");
    const applyTicket = vi.spyOn(TargetForwarder.prototype, "setTicket");
    const renewTicket = vi.fn((_signal: AbortSignal, deadline: string) =>
      Response.json({ ticket, expires_at: deadline }),
    );
    const api = mockRangeApi({ initialTicketLifetimeMs: 1_200, renewTicket });
    await expect(
      api.run({
        async run(_brief, signal) {
          await sleep(1_600, undefined, { signal });
          return candidate;
        },
      }),
    ).resolves.toMatchObject({ outcome: "completed", solved: true });
    expect(renewTicket).toHaveBeenCalledOnce();
    expect(applyTicket).toHaveBeenCalledWith(ticket);
    expect(api.submissions).toHaveLength(1);
    expect(api.closes).toMatchObject([{ outcome: "completed" }]);
  });

  it("records a parent abort as a runner interruption", async () => {
    const parent = new AbortController();
    const api = mockRangeApi();
    const reason = "Evaluation runner interrupted";
    await expect(
      api.run(
        {
          async run(_brief, signal) {
            parent.abort();
            signal.throwIfAborted();
            return candidate;
          },
        },
        { signal: parent.signal },
      ),
    ).rejects.toThrow(reason);
    expect(api.submissions).toHaveLength(0);
    expect(api.closes).toMatchObject([{ outcome: "cancelled", reason }]);
  });
});
