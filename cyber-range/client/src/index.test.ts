import { execFileSync } from "node:child_process";
import { describe, expect, it } from "vite-plus/test";

import rawPolicy from "./execution-policy.json" with { type: "json" };
import {
  createRangeClient,
  effectiveRunnerLimits,
  effectiveSandboxLimits,
  executionPolicy,
  providerDiagnosticText,
  providerErrorMessage,
  resolveExecutionPolicy,
} from "./index.ts";

const origin = "http://localhost:55400";
const runId = "515f7fe2-6752-4dcc-a749-facb4b1f7123";
const path = { run_id: runId };
const agent = { agent_id: runId, name: "Example", enabled: true };

it("derives strictly nested HTTP deadlines from overheads and rejects invalid limits", () => {
  expect(executionPolicy.compatible_request_seconds).toBe(300);
  expect(executionPolicy.range_provider_handler_seconds).toBe(306);
  expect(executionPolicy.range_request_seconds).toBe(308);
  expect(executionPolicy.provider_connect_seconds).toBeLessThan(
    executionPolicy.compatible_request_seconds,
  );
  expect(executionPolicy.compatible_request_seconds).toBeLessThan(
    executionPolicy.range_provider_handler_seconds,
  );
  expect(executionPolicy.range_provider_handler_seconds).toBeLessThan(
    executionPolicy.range_request_seconds,
  );
  expect(executionPolicy.range_handler_seconds).toBeLessThan(executionPolicy.range_request_seconds);

  const shorterInference = resolveExecutionPolicy({
    ...rawPolicy,
    provider_connect_seconds: 2,
    compatible_request_seconds: 5,
    range_handler_seconds: 12,
    range_provider_handler_overhead_seconds: 4,
    range_request_overhead_seconds: 2,
  });
  expect(shorterInference.range_provider_handler_seconds).toBe(9);
  expect(shorterInference.range_request_seconds).toBe(14);

  for (const invalid of [
    { ...rawPolicy, provider_connect_seconds: rawPolicy.compatible_request_seconds },
    { ...rawPolicy, provider_connect_seconds: rawPolicy.chatgpt_models_seconds },
    { ...rawPolicy, provider_connect_seconds: rawPolicy.chatgpt_turn_seconds },
    { ...rawPolicy, range_provider_handler_overhead_seconds: 0 },
    { ...rawPolicy, range_request_overhead_seconds: 0 },
    { ...rawPolicy, range_request_overhead_seconds: 1.5 },
    {
      ...rawPolicy,
      compatible_request_seconds: 0xffff_ffff,
      range_provider_handler_overhead_seconds: 1,
    },
    {
      ...rawPolicy,
      range_handler_seconds: 0xffff_ffff,
      range_request_overhead_seconds: 1,
    },
  ]) {
    expect(() => resolveExecutionPolicy(invalid)).toThrow(RangeError);
  }
});

it("applies independent per-field ceilings and rejects malformed task limits", () => {
  const site = {
    ...executionPolicy,
    container_cpus: 1,
    container_memory_mib: 512,
    container_pids: 128,
    container_tmp_mib: 64,
    sandbox_cpus: 2,
    sandbox_memory_mib: 1024,
  };
  expect(effectiveRunnerLimits(site, { cpu_percent: 50, pids: 200 })).toEqual({
    cpu_percent: 50,
    memory_mib: 512,
    tmp_mib: 64,
    pids: 128,
  });
  expect(effectiveSandboxLimits(site, { memory_mib: 256, cpus: 4 })).toEqual({
    cpus: 2,
    memory_mib: 256,
  });
  expect(effectiveSandboxLimits(site)).toEqual({ cpus: 2, memory_mib: 1024 });
  for (const invalid of [
    {},
    { memory_mib: 0 },
    { memory_mib: 99.1 },
    { memory_mib: 120, network: true },
  ]) {
    expect(() => effectiveRunnerLimits(site, invalid)).toThrow();
    expect(() => effectiveSandboxLimits(site, invalid)).toThrow();
  }
});

it("preserves cancellation of an in-flight renewal across garbage collection", () => {
  // Keep --expose-gc confined to the child exercising Node's real Request implementation.
  const script = `
    import assert from "node:assert/strict";
    import { createRangeClient } from "./index.ts";
    const stop = new AbortController();
    const signal = AbortSignal.any([stop.signal, AbortSignal.timeout(60000)]);
    await createRangeClient("http://127.0.0.1:880").POST("/v1/ingress-tickets", {
      body: { run_id: "${runId}" },
      signal,
      async fetch(request) {
        await request.text();
        await new Promise(resolve => setImmediate(resolve));
        global.gc();
        stop.abort();
        assert.equal(request.signal.reason, signal.reason);
        return Response.json({ error: "unavailable" }, { status: 503 });
      },
    });
  `;
  execFileSync(process.execPath, ["--expose-gc", "--input-type=module", "--eval", script], {
    cwd: new URL(".", import.meta.url),
    timeout: 5000,
  });
});

it("validates provider failures separately and rejects untrusted extra fields", async () => {
  const client = createRangeClient(origin);
  const request = (failure: unknown) =>
    client.POST("/v1/catalog/compatible", {
      body: { action: "refresh", profile: "test" },
      fetch: async () => Response.json(failure, { status: 502 }),
    });
  const failure = { error: "invalid_api_key", provider_status: 401 };
  expect((await request(failure)).error).toEqual(failure);
  for (const invalid of [
    { ...failure, message: "secret" },
    { ...failure, error: "unauthorized" },
    { ...failure, provider_status: 200 },
    { ...failure, retry_after_seconds: -1 },
    { error: "invalid_api_key" },
  ])
    await expect(request(invalid)).rejects.toThrow("Invalid range response");
  await expect(
    client.GET("/v1/session", {
      fetch: async () => Response.json(failure, { status: 502 }),
    }),
  ).rejects.toThrow("Unexpected range response");
});

it("preserves bounded provider diagnostics on the operator routes only", async () => {
  const client = createRangeClient(origin);
  const discovery = (failure: unknown) =>
    client.POST("/v1/catalog/compatible", {
      body: { action: "refresh", profile: "test" },
      fetch: async () => Response.json(failure, { status: 502 }),
    });
  const completion = (failure: unknown) =>
    client.POST("/v1/catalog/chat", {
      body: { request_id: runId, provider: "test", model: "model", intent: "help_models" },
      fetch: async () => Response.json(failure, { status: 502 }),
    });
  const diagnostic = {
    message: "<strong>Unrecognized setting</strong>",
    code: "unknown_provider_code",
    type: "validation_error",
    param: "settings.mode",
    field: "mode",
    expected: "fast",
    received: "auto",
  };
  const failure = { error: "bad_request", provider_status: 400, diagnostic };
  for (const request of [discovery, completion]) {
    const { error } = await request(failure);
    expect(error).toEqual(failure);
    if (!error || !("provider_status" in error)) throw new Error("Expected a provider failure");
    expect(providerErrorMessage(error)).not.toContain(diagnostic.message);
    expect(providerDiagnosticText(error.diagnostic)).toBe(
      [
        "Message · <strong>Unrecognized setting</strong>",
        "Code · unknown_provider_code",
        "Type · validation_error",
        "Parameter · settings.mode",
        "Field · mode",
        "Expected · fast",
        "Received · auto",
      ].join("\n"),
    );
    for (const invalid of [
      { ...diagnostic, message: "x".repeat(1025) },
      { ...diagnostic, code: "x".repeat(129) },
      { ...diagnostic, received: 5 },
      { ...diagnostic, headers: {} },
    ]) {
      await expect(request({ ...failure, diagnostic: invalid })).rejects.toThrow(
        "Invalid range response",
      );
    }
  }
  await expect(
    client.POST("/v1/evaluations/inference", {
      body: { run_id: runId, prompt: "test" },
      fetch: async () => Response.json(failure, { status: 502 }),
    }),
  ).rejects.toThrow("Invalid range response");
});

it("omits empty and repeated provider diagnostic fields", () => {
  expect(providerDiagnosticText(undefined)).toBe("");
  expect(providerDiagnosticText({ message: " ", code: "" })).toBe("");
  expect(
    providerDiagnosticText({
      code: "invalid_value",
      type: "invalid_value",
      param: "settings.mode",
      field: "settings.mode",
    }),
  ).toBe("Code · invalid_value\nParameter · settings.mode");
});

it.each([
  [
    { error: "request_timeout", provider_status: 408 },
    "Model provider (HTTP 408): The provider reported that the request timed out.",
  ],
  [
    { error: "server_error", provider_status: 504 },
    "Model provider (HTTP 504): The gateway timed out waiting for an upstream response.",
  ],
  [
    { error: "request_timeout", provider_status: null },
    "Model provider: The request timed out without a usable result.",
  ],
] as const)("explains provider timeouts for completion and discovery (%j)", (failure, message) => {
  expect(providerErrorMessage(failure)).toBe(
    `${message} Completion and billing are unknown. Check provider usage before repeating the request.`,
  );
  expect(providerErrorMessage(failure, "discovery")).toBe(message);
  expect(providerErrorMessage({ ...failure, retry_after_seconds: 1 })).toBe(
    providerErrorMessage(failure),
  );
});

it.each([
  [
    "completion_truncated",
    "The reply reached the completion token limit. Reasoning and output share this budget. Increase the completion token limit or reduce reasoning effort.",
  ],
  ["content_filtered", "The provider’s content filter blocked the reply."],
  ["model_refusal", "The model refused to complete the request."],
  ["completion_error", "The provider reported an error while generating the reply."],
  [
    "invalid_tool_call",
    "The provider returned an invalid or unsupported tool call. Check the model’s tool support and the tool definitions.",
  ],
  ["too_many_tool_calls", "The model requested more than 32 tool calls in a single turn."],
  [
    "invalid_usage",
    "The provider returned invalid token usage. Check that the endpoint returns OpenAI-compatible usage counts.",
  ],
  ["empty_completion", "The model returned no usable text or tool calls."],
  [
    "context_length_exceeded",
    "The request exceeds the model’s context limit. Shorten the input or reduce the requested output.",
  ],
  ["unsupported_parameter", "The model or endpoint does not support a request parameter."],
  ["unsupported_value", "The model or endpoint does not support a supplied parameter value."],
  [
    "invalid_value",
    "The provider rejected a parameter value. Check the request and model settings.",
  ],
  ["missing_required_parameter", "The provider requires a parameter that was not supplied."],
  ["request_conflict", "The request conflicts with the provider’s current state."],
])("accepts and explains the sanitized inference failure %s", async (error, message) => {
  const failure = { error, provider_status: null };
  const { error: result } = await createRangeClient(origin).POST("/v1/evaluations/inference", {
    body: { run_id: runId, prompt: "test" },
    fetch: async () => Response.json(failure, { status: 502 }),
  });
  expect(result).toEqual(failure);
  if (!result || !("provider_status" in result)) throw new Error("Expected a provider failure");
  expect(providerErrorMessage(result)).toBe(`Model provider: ${message}`);
});

it("accepts inference completions with 256 KiB reasoning and 32 tool calls", async () => {
  const completion = {
    text: "Inspecting batch.",
    thinking: "r".repeat(256 * 1024),
    input_tokens: 48_328,
    output_tokens: 9_034,
    cache_read_tokens: 0,
    reasoning_tokens: 8_519,
    tool_calls: Array.from({ length: 32 }, (_, index) => ({
      id: `call_${index}`,
      name: "http",
      arguments: { method: "GET", path: `/item/${index}` },
    })),
  };
  expect(JSON.stringify(completion).length).toBeGreaterThan(256 * 1024);
  const { data } = await createRangeClient(origin).POST("/v1/evaluations/inference", {
    body: { run_id: runId, prompt: "test" },
    fetch: async () => Response.json(completion),
  });
  expect(data).toEqual(completion);
});

it("accepts OpenRouter-style catalogs and preserves aliases and variants on both catalog routes", async () => {
  const client = createRangeClient(origin);
  const ids = Array.from({ length: 2048 }, (_, i) =>
    i % 2 ? `~org/model-${i}:free` : `org/model-${i}:batch`,
  );
  const models = ids.map((id) => ({ id, name: id, efforts: [] }));
  const provider = { id: "compatible-router", name: "Router" };
  const result = await client.POST("/v1/catalog/compatible", {
    body: { action: "refresh", profile: "router" },
    fetch: async () =>
      Response.json({ profiles: [], endpoints: [{ ...provider, profile: "router", models }] }),
  });
  expect(result.data?.endpoints[0]?.models.map((model) => model.id)).toEqual(ids);
  const catalog = await client.GET("/v1/catalog", {
    fetch: async () =>
      Response.json({
        observed_at: null,
        harnesses: [],
        providers: [
          {
            ...provider,
            status: "discovered",
            models: models.map((model) => ({ ...model, is_default: false, default_effort: null })),
          },
        ],
      }),
  });
  expect(catalog.data?.providers[0]?.models.map((model) => model.id)).toEqual(ids);
});

it("accepts saved defaults for eight large compatible catalogs", async () => {
  const client = createRangeClient(origin);
  const defaults = {
    stop: Array.from({ length: 4 }, (_, i) => String(i).repeat(256)),
    logit_bias: Object.fromEntries(
      Array.from({ length: 128 }, (_, i) => [String(1_000_000_000 + i), 1 / 3]),
    ),
  };
  const models = Array.from({ length: 84 }, (_, i) => {
    const id = `model-${i}`;
    return { id, name: id, efforts: [], defaults };
  });
  const profiles = Array.from({ length: 8 }, (_, i) => ({
    id: `profile-${i}`,
    base_url: "https://example.test/v1",
    connection: {},
    header_names: [],
  }));
  const catalog = {
    profiles,
    endpoints: profiles.map(({ id }) => ({
      id: `compatible-${id}`,
      name: id,
      profile: id,
      models,
    })),
  };
  expect(JSON.stringify(catalog).length).toBeGreaterThan(3 * 1024 * 1024);
  const result = await client.POST("/v1/catalog/compatible", {
    body: { action: "refresh", profile: "profile-0" },
    fetch: async () => Response.json(catalog),
  });
  expect(result.data?.endpoints.at(-1)?.models.at(-1)?.defaults).toEqual(defaults);
});

const run = {
  ...path,
  task_id: runId,
  release_id: runId,
  agent_id: runId,
  agent_name: agent.name,
  status: "running",
  started_at: "2026-01-01T00:00:00Z",
  deadline_at: "2026-01-01T00:10:00Z",
  target_state: "queued",
  attempts: 0,
  incorrect_attempts: 0,
  points: 0,
  input_tokens: 0,
  cache_read_tokens: null,
  uncached_input_tokens: null,
  max_points: 37,
  stages: [{ stage_key: "award", weight: 1, solved: false }],
  cache_write_tokens: null,
  reasoning_tokens: null,
  tool_calls: null,
  output_tokens: null,
  requested_at: null,
  provisioning_ms: null,
  time_to_solve_ms: null,
  elapsed_to_solve_ms: null,
  unsolved_observation_ms: null,
  rank: null,
  elapsed_ms: 10,
  http_requests: 0,
};

describe("range contract", () => {
  it("accepts optional trial diagnostics only on the evaluation detail", async () => {
    const client = createRangeClient(origin);
    const trial = {
      configuration_index: 0,
      run_id: runId,
      task_id: run.task_id,
      task_key: "test",
      repetition: 1,
      status: "running",
      elapsed_ms: null,
      points: null,
      max_points: run.max_points,
    };
    const read = (trials: object[]) =>
      client.GET("/v1/evaluations/{evaluation_id}", {
        params: { path: { evaluation_id: runId } },
        fetch: async () =>
          Response.json({
            evaluation_id: runId,
            agent_id: run.agent_id,
            release_id: run.release_id,
            operator_id: runId,
            created_at: run.started_at,
            status: "running",
            max_parallel_challenges: 1,
            max_parallel_repetitions: 1,
            configurations: [
              {
                provider: "test",
                model: "model",
                harness: "ainigma-acp-v2",
                repetitions: 1,
                timeout_seconds: 60,
              },
            ],
            trials,
            averages: [],
          }),
      });
    const diagnostic = { message: "Model input rejected", field: "messages" };
    const withDiagnostic = { ...trial, provider_diagnostic: diagnostic };
    expect((await read([withDiagnostic])).data?.trials).toEqual([withDiagnostic]);
    expect((await read([trial])).data?.trials).toEqual([trial]);
    await expect(
      client.GET("/v1/runs/{run_id}", {
        params: { path },
        fetch: async () => Response.json({ ...run, provider_diagnostic: diagnostic }),
      }),
    ).rejects.toThrow("Invalid range response");
  });

  it("accepts legacy and measured HTTP exchanges and rejects invalid observations", async () => {
    const client = createRangeClient(origin);
    const preview = {
      attempt_id: "http-1",
      url: "https://target.test/",
      request_headers: [],
      response_headers: [],
      request_body_truncated: false,
      response_body_truncated: false,
    };
    const observed = {
      ...preview,
      request_http_version: "HTTP/1.1",
      response_http_version: "HTTP/2",
      upstream_tls_version: "TLS 1.3",
      upstream_connection_id: 1,
      upstream_connection_reused: false,
      tcp_connect_ms: 2,
      response_headers_ms: 9,
    };
    const historical = { ...observed, dns_ms: 0, tls_handshake_ms: 7 };
    const read = (http_exchange: object) => {
      const event = {
        schema_version: 1,
        sequence: 1,
        session_id: "s1",
        captured_at: run.started_at,
        kind: "http_exchange",
        http_exchange,
      };
      return client.GET("/v1/runs/{run_id}/stream", {
        params: { path },
        fetch: async () => Response.json({ events: [event], next_after: 1 }),
      });
    };
    for (const exchange of [preview, observed, historical]) {
      expect((await read(exchange)).data?.events[0]?.http_exchange).toEqual(exchange);
    }
    for (const invalid of [
      { request_http_version: "HTTP/1.5" },
      { response_http_version: null },
      { upstream_tls_version: "unknown" },
      { upstream_connection_id: 0 },
      { upstream_connection_reused: "false" },
      { dns_ms: -1 },
      { tcp_connect_ms: 0.1 },
      { tls_handshake_ms: null },
      { response_headers_ms: Number.MAX_SAFE_INTEGER + 1 },
    ]) {
      await expect(read({ ...observed, ...invalid })).rejects.toThrow("Invalid range response");
    }
  });

  it("accepts unknown model effort and rejects unexpected provider data", async () => {
    const client = createRangeClient(origin);
    const read = (catalog: object) =>
      client.GET("/v1/catalog", { fetch: async () => Response.json(catalog) });
    const empty = { observed_at: null, harnesses: [], providers: [] };
    expect((await read(empty)).data).toEqual(empty);
    const model = {
      id: "local.1",
      name: "Local 1",
      is_default: false,
      default_effort: null,
      efforts: [],
    };
    const provider = { id: "test", name: "Test", status: "discovered", models: [model] };
    const catalog = {
      managed: true,
      observed_at: run.started_at,
      harnesses: [{ id: "example", name: "Example", provider_ids: ["test"] }],
      providers: [provider],
    };
    expect((await read(catalog)).data).toEqual(catalog);
    const endpoint = {
      ...catalog,
      profiles: [{ id: "lab", base_url: "https://models.example.org/v1" }],
      providers: [
        {
          ...provider,
          id: "compatible-lab",
          models: [{ ...model, id: "lab/Model-1", name: "lab/Model-1" }],
        },
      ],
      harnesses: [{ id: "ainigma-acp-v2", name: "ACP", provider_ids: ["compatible-lab"] }],
    };
    expect((await read(endpoint)).data).toEqual(endpoint);
    for (const invalid of [
      { managed: null },
      {
        profiles: [{ id: "test", base_url: "https://models.example.org/v1", api_key: "sensitive" }],
      },
      { observed_at: undefined },
      { observed_at: "unknown" },
      { providers: [{ ...provider, status: "unknown" }] },
      { providers: [{ ...provider, token: "sensitive" }] },
      { providers: [{ ...provider, models: [{ ...model, id: "unsafe/name?token" }] }] },
      { providers: [{ ...provider, models: [{ ...model, default_effort: undefined }] }] },
      { providers: [{ ...provider, models: [{ ...model, efforts: ["invalid effort"] }] }] },
    ]) {
      await expect(read({ ...catalog, ...invalid })).rejects.toThrow("Invalid range response");
    }
  });

  it("validates the chat response shape, tool and Unicode length", async () => {
    const client = createRangeClient(origin);
    const post = (body: object) =>
      client.POST("/v1/catalog/chat", {
        body: { request_id: runId, provider: "test", model: "model", intent: "help_models" },
        fetch: async () => Response.json(body),
      });
    const reply = { text: "🌊".repeat(1800), tool: "help" };
    expect((await post(reply)).data).toEqual(reply);
    for (const invalid of [
      { tool: "click" },
      { tool: undefined },
      { text: "" },
      { text: reply.text + "!" },
      { arguments: {} },
      { url: "https://example.test/" },
    ]) {
      await expect(post({ ...reply, ...invalid })).rejects.toThrow("Invalid range response");
    }
  });

  it("limits connection responses to the local continuation URL and revocation status", async () => {
    const client = createRangeClient(origin);
    const token = "a".repeat(64);
    const url = `http://127.0.0.1:8080/connect/${token}`;
    const post = (body: object) =>
      client.POST("/v1/catalog/connection", {
        body: { action: "connect" },
        fetch: async () => Response.json(body),
      });
    const reply = { continue_url: url, revocation_unconfirmed: false };
    expect((await post(reply)).data).toEqual(reply);
    for (const invalid of [
      { continue_url: undefined },
      { continue_url: `https://example.test/connect/${token}` },
      { continue_url: `${url}?other` },
      { continue_url: `${url}/` },
      { revocation_unconfirmed: undefined },
      { access_token: "sensitive" },
    ]) {
      await expect(post({ ...reply, ...invalid })).rejects.toThrow("Invalid range response");
    }
  });

  it("returns an ordered list of tasks for one published offering", async () => {
    const client = createRangeClient(origin);
    const first = { task_id: runId, task_key: "orders-1" };
    const second = { task_id: "c2fd3abf-339a-4543-a987-d3687e070566", task_key: "orders-2" };
    const release = {
      release_id: runId,
      offering_id: runId,
      route_key: "orders",
      task_id: first.task_id,
    };
    const publish = (tasks: unknown) =>
      client.POST("/v1/publish", {
        body: { manifest_digest: "a".repeat(64) },
        fetch: async () => Response.json({ ...release, tasks }),
      });
    expect((await publish([first, second])).data).toEqual({ ...release, tasks: [first, second] });
    for (const invalid of [
      undefined,
      [],
      Array(65).fill(first),
      [{ ...first, task_key: "invalid key" }],
      [{ ...first, task_id: "bad" }],
      [{ ...first, extra: true }],
    ]) {
      await expect(publish(invalid)).rejects.toThrow("Invalid range response");
    }
  });

  it("preserves task selection or omission when starting a run", async () => {
    const client = createRangeClient(origin);
    const start = { release_id: runId, request_id: runId };
    for (const body of [start, { ...start, task_id: runId }]) {
      const { data } = await client.POST("/v1/runs", {
        body,
        fetch: async (request) => {
          expect(await request.json()).toStrictEqual(body);
          return Response.json({
            run_id: runId,
            task_id: runId,
            started_at: run.started_at,
            deadline_at: run.deadline_at,
          });
        },
      });
      expect(data?.task_id).toBe(runId);
    }
  });

  it("distinguishes an authorized outcome from a safe API error", async () => {
    const client = createRangeClient(origin);
    const result = await client.POST("/v1/close", {
      body: {
        run_id: runId,
        request_id: runId,
        outcome: "completed",
        snapshot: { sequence: 1, captured_at: "2026-01-01T00:01:00Z" },
      },
      fetch: async () => Response.json({ status: "completed" }),
    });
    expect(result.data?.status).toBe("completed");
    const denied = await client.GET("/v1/runs/{run_id}", {
      params: { path },
      fetch: async () => Response.json({ error: "unauthorized" }, { status: 401 }),
    });
    expect(denied.error?.error).toBe("unauthorized");
  });

  it("rejects unsafe integer counters, unknown states and additional fields", async () => {
    const client = createRangeClient(origin);
    const read = (extra: object) =>
      client.GET("/v1/runs/{run_id}", {
        params: { path },
        fetch: async () => Response.json({ ...run, ...extra }),
      });
    expect((await read({})).data?.input_tokens).toBe(0);
    const endpoint = `https://${runId}.targets.test:55401/`;
    expect(
      (await read({ target_state: "ready", instance_id: runId, endpoint })).data?.endpoint,
    ).toBe(endpoint);
    for (const invalid of [
      { input_tokens: 2 ** 53 },
      { output_tokens: 2 ** 53 },
      { uncached_input_tokens: 2 ** 53 },
      { provisioning_ms: undefined },
      { time_to_solve_ms: -1 },
      { elapsed_to_solve_ms: 0.1 },
      { unsolved_observation_ms: "10" },
      { elapsed_ms: -1 },
      { http_requests: 1.5 },
      { requested_at: "yesterday" },
      { rank: 0 },
      { status: "unknown" },
      { owner: runId },
      { target_state: "ready", endpoint: "https://invalid.example/" },
    ]) {
      await expect(read(invalid)).rejects.toThrow("Invalid range response");
    }
  });

  it("pages agent metadata without accepting credentials or excess rows", async () => {
    const client = createRangeClient(origin);
    const list = (agents: object[]) =>
      client.GET("/v1/agents", {
        params: { query: { after: runId } },
        fetch: async (request) => {
          expect(request.url).toBe(`${origin}/v1/agents?after=${runId}`);
          return Response.json({ agents, next_after: null });
        },
      });
    expect((await list([agent])).data?.agents).toEqual([agent]);
    await expect(list(Array(51).fill(agent))).rejects.toThrow("Invalid range response");
    const key = {
      key_id: runId,
      name: "local",
      status: "active",
      created_at: null,
      expires_at: "2026-02-01T00:00:00Z",
      revoked_at: null,
      last_used_at: null,
    };
    const detail = (extra: object) =>
      client.GET("/v1/agents/{agent_id}", {
        params: { path: { agent_id: runId }, query: { after: runId } },
        fetch: async () =>
          Response.json({ agent, keys: [key], runs: [], next_after: runId, ...extra }),
      });
    expect((await detail({})).data?.keys[0]).toEqual(key);
    for (const invalid of [
      { keys: [{ ...key, key: "sensitive" }] },
      { keys: [{ ...key, verifier: "sensitive" }] },
      { keys: [{ ...key, status: "unknown" }] },
      { keys: Array(51).fill(key) },
      { next_after: "bad" },
      {
        runs: Array(21).fill({
          run_id: runId,
          release_id: runId,
          status: run.status,
          started_at: run.started_at,
        }),
      },
    ]) {
      await expect(detail(invalid)).rejects.toThrow("Invalid range response");
    }
  });

  it("validates the operator's saved runner and rejects credentials or task selections", async () => {
    const client = createRangeClient(origin);
    const runner = {
      configuration: {
        provider: "compatible-lab",
        model: "lab/model",
        harness: "ainigma-acp-v2",
        repetitions: 2,
        timeout_seconds: 45,
      },
      max_parallel_challenges: 2,
      max_parallel_repetitions: 1,
    };
    const saved = { ...agent, runner, runner_revision: runId };
    const save = (extra: object) =>
      client.POST("/v1/agents/{agent_id}/runner", {
        params: { path: { agent_id: runId } },
        body: { runner, expected_revision: runId },
        fetch: async (request) => {
          expect(request.url).toBe(`${origin}/v1/agents/${runId}/runner`);
          expect(await request.json()).toEqual({ runner, expected_revision: runId });
          return Response.json({ ...saved, ...extra });
        },
      });
    expect((await save({})).data).toEqual(saved);
    for (const invalid of [
      { runner_revision: "stale" },
      { runner: { ...runner, task_ids: [runId] } },
      { runner: { ...runner, max_parallel_challenges: 0 } },
      { runner: { ...runner, configuration: { ...runner.configuration, credential: "private" } } },
    ]) {
      await expect(save(invalid)).rejects.toThrow("Invalid range response");
    }
  });

  it("limits evaluation history to the plan's ordered model and harness labels", async () => {
    const client = createRangeClient(origin);
    const labels = [
      { model: "lab/model", harness: "fixture" },
      { model: "model-2", harness: "other" },
    ];
    const operator = { operator_id: runId, operator_name: "Operator" };
    const history = (configurations: object[]) =>
      client.GET("/v1/evaluations", {
        fetch: async () =>
          Response.json({
            operators: [operator],
            evaluations: [
              {
                ...operator,
                evaluation_id: runId,
                agent_id: runId,
                release_id: runId,
                created_at: run.started_at,
                status: "queued",
                max_parallel_challenges: 1,
                max_parallel_repetitions: 1,
                trial_count: 2,
                finished_count: 0,
                configurations,
              },
            ],
            next_after: null,
          }),
      });
    const page = (await history(labels)).data;
    expect(page?.operators).toEqual([operator]);
    expect(page?.evaluations[0]).toMatchObject({ ...operator, configurations: labels });
    for (const invalid of [[], Array(9).fill(labels[0]), [{ ...labels[0], provider: "private" }]]) {
      await expect(history(invalid)).rejects.toThrow("Invalid range response");
    }
  });

  it("preserves separate ranked, provisional and cancelled standings with bounded pages", async () => {
    const client = createRangeClient(origin);
    const ranked = {
      ...run,
      configuration: { model: "lab/model", harness: "fixture", effort: "high" },
      status: "completed",
      target_state: "stopped",
      rank: 1,
      requested_at: run.started_at,
      ready_at: "2026-01-01T00:00:00.010Z",
      solved_at: "2026-01-01T00:00:00.010Z",
      provisioning_ms: 10,
      elapsed_to_solve_ms: 10,
      time_to_solve_ms: 0,
      cache_read_tokens: 0,
      uncached_input_tokens: 0,
    };
    const cancelled = {
      ...run,
      status: "cancelled",
      configuration: { model: "lab/model", harness: "fixture" },
    };
    const standings = {
      runs: [ranked],
      provisional: [run],
      cancelled: [cancelled],
      total_ranked: 1,
      total_provisional: 1,
      total_cancelled: 1,
    };
    const read = (extra: object) =>
      client.GET("/v1/standings/{release_id}", {
        params: { path: { release_id: runId } },
        fetch: async () => Response.json({ ...standings, ...extra }),
      });
    expect((await read({})).data).toEqual(standings);
    for (const invalid of [
      { provisional: [{ ...run, endpoint: `https://${runId}.targets.test:55401/` }] },
      { runs: [{ ...ranked, elapsed_to_solve_ms: -1 }] },
      { runs: [{ ...ranked, configuration: { ...ranked.configuration, effort: null } }] },
      { runs: [{ ...ranked, configuration: { ...ranked.configuration, provider: "private" } }] },
      { cancelled: [{ ...cancelled, uncached_input_tokens: undefined }] },
      { runs: Array(101).fill(ranked) },
      { provisional: Array(26).fill(run) },
      { cancelled: Array(26).fill(cancelled) },
      { total_ranked: -1 },
    ]) {
      await expect(read(invalid)).rejects.toThrow("Invalid range response");
    }
  });

  it("keeps malformed bodies out of diagnostics", async () => {
    const client = createRangeClient(origin);
    await expect(
      client.GET("/v1/runs/{run_id}", {
        params: { path },
        fetch: async () =>
          new Response("sensitive marker", { headers: { "content-type": "application/json" } }),
      }),
    ).rejects.toThrow(/^Invalid range response$/);
  });
});
