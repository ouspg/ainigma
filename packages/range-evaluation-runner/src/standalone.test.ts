import { randomBytes, randomUUID } from "node:crypto";
import { rm } from "node:fs/promises";
import { fakeProxy } from "./proxy-fixture.ts";
import { describe, expect, it, vi } from "vite-plus/test";
import type { HarnessAdapter } from "./adapter.ts";
import { runStandalone } from "./standalone.ts";

describe("standalone runner adapter boundary", () => {
  it("runs adapter extensions around the harness and folds their telemetry into the snapshot", async () => {
    const key = "ra_" + randomBytes(32).toString("hex");
    const ticket = "ain1_" + randomBytes(32).toString("base64url");
    const release_id = randomUUID();
    const task_id = randomUUID();
    const run_id = randomUUID();
    const evaluation_id = randomUUID();
    const instance = randomUUID();
    const started = Date.now() - 100;
    const started_at = new Date(started).toISOString();
    const deadline_at = new Date(started + 60_000).toISOString();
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
        timeout_seconds: 60,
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
    const stream: unknown[] = [];
    const telemetry: unknown[] = [];
    let submitted: { snapshot?: Record<string, unknown> } | undefined;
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
    const previous = globalThis.fetch;
    vi.stubGlobal("fetch", async (request: Request) => {
      const url = new URL(request.url);
      if (url.origin !== "http://127.0.0.1:55400") throw new Error("Unexpected API origin");
      if (request.headers.get("authorization") !== `Bearer ${key}`)
        throw new Error("Auth mismatch");
      const body = request.method === "POST" ? await request.json() : undefined;
      const reply = (value: unknown) => Response.json(value);
      switch (url.pathname) {
        case "/v1/evaluations/claim":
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
          report.target_state = "ready";
          report.requested_at = started_at;
          report.ready_at = new Date().toISOString();
          report.instance_id = instance;
          report.endpoint = `https://${instance}.targets.test:55401/`;
          return reply({ generation_id: randomUUID() });
        case "/v1/ingress-tickets":
          return reply({ ticket, expires_at: new Date(started + 45_000).toISOString() });
        case "/v1/stream": {
          const events = (body as { events: Array<{ sequence: number }> }).events ?? [];
          stream.push(...events);
          return reply({ accepted: events.length, sequence: events.at(-1)?.sequence ?? 1 });
        }
        case "/v1/telemetry": {
          const events = (body as { events: Array<{ sequence: number }> }).events ?? [];
          telemetry.push(...events);
          return reply({ accepted: events.length, sequence: events.at(-1)?.sequence ?? 1 });
        }
        case "/v1/submissions":
          submitted = body as { snapshot?: Record<string, unknown> };
          report.attempts++;
          report.points = 100;
          report.solved_at = new Date().toISOString();
          return reply({ submission_id: randomUUID(), verdict: "correct", points: 100 });
        case "/v1/close":
          report.status =
            (body as { outcome: string }).outcome === "completed" ? "completed" : "cancelled";
          report.target_state = "stopping";
          return reply({ status: report.status });
        default:
          throw new Error("Unexpected path " + url.pathname);
      }
    });
    const events: string[] = [];
    let harnessBrief = "";
    const adapter: HarnessAdapter = {
      id: "ainigma-acp-v2",
      async probe() {
        return true;
      },
      async prepare() {
        return {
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
            return JSON.stringify({
              kind: "candidate",
              candidates: [{ stage_key: "flag", answer: "fixture-answer" }],
            });
          },
        };
      },
    };
    try {
      const result = await runStandalone(
        {
          key,
          requestId: randomUUID(),
          ca: Buffer.from("gateway-ca"),
          proxy: { binary: fake.path },
          adapters: { "ainigma-acp-v2": adapter },
        },
        AbortSignal.timeout(20_000),
      );
      expect(result).toMatchObject({ outcome: "completed", points: 100, solved: true });
      expect(events).toEqual(["extension-start", "run", "extension-stop"]);
      expect(harnessBrief).toContain("STAGES=flag");
      expect(harnessBrief).toContain("TARGET_BASE_URL=");
      expect(harnessBrief).toContain("SHOW_TIME_REMAINING=true");
      expect(harnessBrief).toContain("SHOW_STAGE_COUNT=true");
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
            url: "https://" + instance + ".targets.test:55401/records?tag=a&tag=b",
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
        { kind: "tool", phase: "start", tool_code: "http" },
        { kind: "tool", phase: "end", tool_code: "http", outcome: "success" },
        { kind: "http", phase: "start", session_id: "s1", attempt_id: "px-p1" },
        { kind: "http", phase: "end", session_id: "s1", attempt_id: "px-p1", status: 200 },
      ]);
      expect(submitted?.snapshot).toMatchObject({
        input_tokens: 10,
        output_tokens: 2,
        tool_calls: 1,
      });
    } finally {
      await rm(fake.dir, { recursive: true, force: true });
      vi.unstubAllGlobals();
      globalThis.fetch = previous;
    }
  }, 25_000);
});
