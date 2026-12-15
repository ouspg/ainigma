import { z } from "zod";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";
import * as profile from "./chatgpt-profile.ts";
import {
  chatgpt,
  listModels,
  PlanLimit,
  PlanUnavailable,
  SignInRequired,
  withChatGPT,
} from "./chatgpt.ts";
import { policy } from "./fixture-policy.ts";
import { createHost } from "./host.ts";
import * as plan from "./plan.ts";
import { codexVersion } from "./model.ts";

const grant = "fixture-plan-grant";
const codexClientId = "app_EMoamEEZ73f0CkXaXp7hrann";
function unverifiedJwt(payload: unknown) {
  const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return [encode({ alg: "RS256", kid: "fixture" }), encode(payload), "signature"].join(".");
}
const diagnostic = "fixture-private-diagnostic";
const prompt = "Approve an invoice of 24?";
const decision = z.strictObject({ approved: z.boolean() });
const choice = { approved: true };
const selected = { visibility: "list", slug: "fixture-model", display_name: "Fixture Model" };
const selection = { model: selected.slug };
const network = vi.fn<typeof fetch>();
const active = () => new AbortController().signal;
const eventHeaders = { "content-type": "text/event-stream; charset=utf-8" };

function catalog(...models: unknown[]) {
  return Response.json({ models });
}

function completed(usage?: unknown, text = JSON.stringify(choice)) {
  return {
    type: "response.completed",
    response: {
      id: "fixture-response",
      status: "completed",
      model: selected.slug,
      usage,
      output: [
        { type: "reasoning", summary: [{ text: diagnostic }] },
        {
          type: "message",
          role: "assistant",
          status: "completed",
          content: [{ type: "output_text", text }],
        },
      ],
    },
  };
}

function events(...frames: unknown[]) {
  return new Response(frames.map((frame) => `data: ${JSON.stringify(frame)}\n\n`).join(""), {
    headers: eventHeaders,
  });
}

function queueInference(response: Response) {
  network.mockResolvedValueOnce(catalog(selected)).mockResolvedValueOnce(response);
}

function infer(signal = active()) {
  return chatgpt(selection, decision, async () => grant).infer(prompt, signal);
}

function checkRequest(call: number, endpoint: "models" | "responses", accessToken = grant) {
  const [url, options] = network.mock.calls[call]!;
  expect(url).toBe(`https://api.openai.com/v1/${endpoint}`);
  expect(options?.signal).toBeInstanceOf(AbortSignal);
  const request = new Request(url, options);
  expect(request.method).toBe(endpoint === "models" ? "GET" : "POST");
  expect(request.redirect).toBe("error");
  expect(request.cache).toBe("no-store");
  expect(request.credentials).toBe("omit");
  expect(Object.fromEntries(request.headers)).toEqual({
    authorization: "Bearer " + accessToken,
    accept: endpoint === "models" ? "application/json" : "text/event-stream",
    "content-type": "application/json",
  });
  return request;
}

beforeEach(() => {
  vi.stubGlobal("fetch", network.mockReset());
});
afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe("ChatGPT model discovery", () => {
  it("preserves provider order and projects only public fields of visible models", async () => {
    network.mockResolvedValueOnce(
      catalog(
        {
          ...selected,
          is_default: true,
          default_reasoning_level: "high",
          supported_reasoning_levels: [{ effort: "high" }, { effort: "low" }],
          instructions: diagnostic,
        },
        { visibility: "hidden", instructions: diagnostic },
        {
          ...selected,
          slug: "another-model",
          display_name: "Another Model",
          default_reasoning_level: "high",
          supported_reasoning_levels: null,
        },
        {
          ...selected,
          slug: "third-model",
          display_name: "Third Model",
          default_reasoning_level: null,
          supported_reasoning_levels: [{ effort: "medium" }],
        },
      ),
    );
    await expect(listModels(grant, active())).resolves.toStrictEqual([
      {
        id: "fixture-model",
        name: "Fixture Model",
        is_default: true,
        default_effort: "high",
        efforts: ["high", "low"],
      },
      {
        id: "another-model",
        name: "Another Model",
        is_default: false,
        default_effort: null,
        efforts: [],
      },
      {
        id: "third-model",
        name: "Third Model",
        is_default: false,
        default_effort: null,
        efforts: ["medium"],
      },
    ]);
    expect(checkRequest(0, "models").body).toBeNull();
    expect(network).toHaveBeenCalledOnce();
  });

  it.each([
    [
      "invalid JSON",
      () => new Response(diagnostic, { headers: { "content-type": "application/json" } }),
    ],
    ["untrusted model name", () => catalog({ ...selected, display_name: `<${diagnostic}>` })],
    ["duplicate model IDs", () => catalog(selected, selected)],
    ["oversized JSON", () => catalog({ ...selected, instructions: "x".repeat(4 * 1024 * 1024) })],
  ] as const)("fails closed on %s without provider details", async (_case, response) => {
    network.mockResolvedValueOnce(response());
    await expect(listModels(grant, active())).rejects.toThrow(/^ChatGPT catalog unavailable$/);
    expect(network).toHaveBeenCalledOnce();
  });

  it("returns a sign-in error for an unauthorized catalog response and discards its body", async () => {
    const response = Response.json({ error: diagnostic }, { status: 401 });
    network.mockResolvedValueOnce(response);
    await expect(listModels(grant, active())).rejects.toBeInstanceOf(SignInRequired);
    expect(response.bodyUsed).toBe(true);
    expect(network).toHaveBeenCalledOnce();
  });

  it("routes Codex-managed tokens to the account-scoped backend catalog", async () => {
    const token = unverifiedJwt({
      client_id: codexClientId,
      sub: "codex-user",
      "https://api.openai.com/auth": { chatgpt_account_id: "workspace-1" },
    });
    network.mockResolvedValueOnce(catalog(selected));
    await expect(listModels(token, active())).resolves.toMatchObject([{ id: selected.slug }]);
    const [url, options] = network.mock.calls[0]!;
    expect(url).toBe("https://chatgpt.com/backend-api/codex/models?client_version=" + codexVersion);
    const request = new Request(url, options);
    expect(request.headers.get("authorization")).toBe("Bearer " + token);
    expect(request.headers.get("chatgpt-account-id")).toBe("workspace-1");
    expect(request.headers.get("originator")).toBe("codex_cli_rs");
    expect(request.headers.get("openai-beta")).toBe("responses=experimental");
  });
});

describe("evaluation model and effort", () => {
  const { selectProvider } = createHost(policy);
  const supported = {
    ...selected,
    default_reasoning_level: "high",
    supported_reasoning_levels: [{ effort: "high" }, { effort: "low" }],
  };
  const result = completed(undefined, '{"approve":true}');

  it("binds the explicit selection, checks it each turn and never substitutes another effort", async () => {
    vi.spyOn(profile, "accessToken").mockResolvedValue(grant);
    vi.stubEnv("RANGE_CHATGPT_MODEL", "other-model");
    vi.stubEnv("RANGE_CHATGPT_EFFORT", "high");
    const request = { ...selection, effort: "low" };
    const provider = selectProvider("chatgpt", "ainigma-acp-v2", request);
    request.effort = "high";
    expect(provider).toMatchObject({ id: "chatgpt:fixture-model", effort: "low" });
    network
      .mockResolvedValueOnce(catalog(supported))
      .mockResolvedValueOnce(events(result))
      .mockResolvedValueOnce(catalog(selected, { ...supported, slug: "other-model" }));
    await expect(provider.infer(prompt, active())).resolves.toMatchObject({
      text: '{"approve":true}',
    });
    await expect(checkRequest(1, "responses").json()).resolves.toMatchObject({
      model: selected.slug,
      reasoning: { effort: "low" },
    });
    await expect(provider.infer(prompt, active())).rejects.toThrow(/^ChatGPT inference failed$/);
    checkRequest(2, "models");
    expect(network).toHaveBeenCalledTimes(3);
  });

  it("leaves an omitted effort to the provider even when the environment sets one", async () => {
    vi.spyOn(profile, "accessToken").mockResolvedValue(grant);
    vi.stubEnv("RANGE_CHATGPT_MODEL", selected.slug);
    vi.stubEnv("RANGE_CHATGPT_EFFORT", "low");
    expect(selectProvider("chatgpt", "codex")).toMatchObject({ effort: "low" });
    const provider = selectProvider("chatgpt", "ainigma-acp-v2", selection);
    expect(provider).not.toHaveProperty("effort");
    network.mockResolvedValueOnce(catalog(supported)).mockResolvedValueOnce(events(result));
    await provider.infer(prompt, active());
    await expect(checkRequest(1, "responses").json()).resolves.not.toHaveProperty("reasoning");
  });

  it("rejects a conflicting effort on the completed response", async () => {
    vi.spyOn(profile, "accessToken").mockResolvedValue(grant);
    const provider = selectProvider("chatgpt", "ainigma-acp-v2", { ...selection, effort: "low" });
    const response = { ...result.response, reasoning: { effort: "high" } };
    network
      .mockResolvedValueOnce(catalog(supported))
      .mockResolvedValueOnce(events({ ...result, response }));
    await expect(provider.infer(prompt, active())).rejects.toThrow(/^ChatGPT inference failed$/);
    expect(network).toHaveBeenCalledTimes(2);
  });

  it("rejects malformed or unknown selection fields before accessing the profile", () => {
    const token = vi.spyOn(profile, "accessToken");
    for (const invalid of [
      null,
      {},
      { model: "chatgpt:fixture-model" },
      { ...selection, thinking: "low" },
      ...[null, 1, "", "low\n", "a".repeat(33)].map((effort) => ({ ...selection, effort })),
    ]) {
      // @ts-expect-error The public boundary also receives untyped JavaScript inputs.
      expect(() => selectProvider("chatgpt", "codex", invalid)).toThrow(/^Invalid Codex model$/);
      // @ts-expect-error Reject the same malformed inputs on the direct path.
      expect(() => selectProvider("chatgpt", "ainigma-acp-v2", invalid)).toThrow(
        /^Invalid ChatGPT model$/,
      );
    }
    expect(token).not.toHaveBeenCalled();
    expect(network).not.toHaveBeenCalled();
  });
});

describe("ChatGPT direct inference", () => {
  it("uses the saved profile for independent plain-text turns and preserves the exact text", async () => {
    const token = vi.spyOn(profile, "accessToken").mockResolvedValue(grant);
    const model = plan.chatgpt(selected.slug);
    expect(model.id).toBe("chatgpt:" + selected.slug);
    const text = "é".repeat(32 * 1024 - 1) + "\n ";
    for (const [index, input, output] of [
      [0, "Summarize the invoice.", "  Total €24.\n"],
      [2, "é".repeat(16 * 1024), text],
    ] as const) {
      queueInference(events(completed({ output_tokens: 15 }, output)));
      await expect(model.infer(input, active())).resolves.toStrictEqual({
        text: output,
        usage: { output_tokens: 15, tool_calls: 0 },
      });
      checkRequest(index, "models");
      await expect(checkRequest(index + 1, "responses").json()).resolves.toStrictEqual({
        model: selected.slug,
        input: [{ role: "user", content: input }],
        store: false,
        stream: true,
        tools: [],
      });
    }
    expect(token).toHaveBeenCalledTimes(2);
    expect(network).toHaveBeenCalledTimes(4);
  });

  it("routes Codex-managed tokens to the Codex backend for inference", async () => {
    const token = unverifiedJwt({
      client_id: codexClientId,
      sub: "codex-user",
      "https://api.openai.com/auth": { chatgpt_account_id: "workspace-1" },
    });
    network
      .mockResolvedValueOnce(catalog(selected))
      .mockResolvedValueOnce(events(completed({ output_tokens: 1 })));
    const model = chatgpt(selection, undefined, async () => token);
    await expect(model.infer(prompt, active())).resolves.toMatchObject({
      usage: { output_tokens: 1, tool_calls: 0 },
    });
    expect(network.mock.calls[1]?.[0]).toBe("https://chatgpt.com/backend-api/codex/responses");
    const request = new Request(network.mock.calls[1]![0], network.mock.calls[1]![1]);
    expect(request.headers.get("chatgpt-account-id")).toBe("workspace-1");
    expect(request.headers.get("originator")).toBe("codex_cli_rs");
    expect(request.headers.get("openai-beta")).toBe("responses=experimental");
  });

  it("rejects malformed selections and invalid prompts before accessing the profile", async () => {
    const token = vi.fn(async () => grant);
    const run = vi.fn(async () => choice);
    for (const model of ["", "chatgpt:other", "x".repeat(65), "model\n"]) {
      expect(() => plan.chatgpt(model)).toThrow(/^Invalid ChatGPT model$/);
      await expect(withChatGPT({ model }, prompt, active(), token, run)).rejects.toThrow(
        /^ChatGPT inference failed$/,
      );
    }
    for (const input of [" \n", "é".repeat(16 * 1024) + "!"]) {
      await expect(withChatGPT(selection, input, active(), token, run)).rejects.toThrow(
        /^ChatGPT inference failed$/,
      );
    }
    expect(run).not.toHaveBeenCalled();
    expect(token).not.toHaveBeenCalled();
    expect(network).not.toHaveBeenCalled();
  });

  it("stops a cancelled turn before sending its grant to the catalog", async () => {
    const controller = new AbortController();
    const token = async () => {
      controller.abort(new Error(diagnostic));
      return grant;
    };
    const run = vi.fn(async () => choice);
    await expect(withChatGPT(selection, prompt, controller.signal, token, run)).rejects.toThrow(
      /^ChatGPT cancelled or timed out$/,
    );
    expect(network).not.toHaveBeenCalled();
    expect(run).not.toHaveBeenCalled();
  });

  it("rejects oversized plain text, tool calls and multiple messages without partial output", async () => {
    const model = chatgpt(selection, undefined, async () => grant);
    const { response } = completed();
    for (const output of [
      completed(undefined, "é".repeat(32 * 1024) + "!").response.output,
      [...response.output, { type: "function_call", arguments: diagnostic }],
      [...response.output, response.output[1]],
    ]) {
      queueInference(events({ type: "response.completed", response: { ...response, output } }));
      await expect(model.infer(prompt, active())).rejects.toThrow(/^ChatGPT inference failed$/);
    }
    expect(network).toHaveBeenCalledTimes(6);
  });

  it("bounds and validates structured decisions before returning them", async () => {
    vi.spyOn(profile, "accessToken").mockResolvedValue(grant);
    const model = plan.chatgpt(selected.slug, decision);
    for (const text of [
      diagnostic,
      JSON.stringify({ ...choice, unexpected: diagnostic }),
      JSON.stringify(choice).padStart(4097),
    ]) {
      queueInference(events(completed(undefined, text)));
      await expect(model.infer(prompt, active())).rejects.toThrow(/^ChatGPT inference failed$/);
    }
    const expanded = z.strictObject({ note: z.string().default("x".repeat(4097)) });
    queueInference(events(completed(undefined, "{}")));
    await expect(plan.chatgpt(selected.slug, expanded).infer(prompt, active())).rejects.toThrow(
      /^ChatGPT inference failed$/,
    );
    expect(network).toHaveBeenCalledTimes(8);
  });

  it("uses fresh tool-free requests and returns only the decision and measured counters", async () => {
    const deadline = vi.spyOn(AbortSignal, "timeout");
    const token = vi.fn<(_signal: AbortSignal) => Promise<string>>();
    const nextGrant = "replacement-plan-grant";
    token.mockResolvedValueOnce(grant).mockResolvedValueOnce(nextGrant);
    const model = chatgpt(selection, decision, token);
    queueInference(
      events(
        { type: "response.output_text.delta", delta: diagnostic },
        completed({
          input_tokens: 40,
          output_tokens: 12,
          total_tokens: 52,
          input_tokens_details: { cached_tokens: 9, cache_write_tokens: 0 },
          output_tokens_details: { reasoning_tokens: 3 },
        }),
      ),
    );
    queueInference(events(completed({ input_tokens: null, input_tokens_details: null })));

    await expect(model.infer(prompt, active())).resolves.toStrictEqual({
      text: JSON.stringify(choice),
      usage: {
        input_tokens: 40,
        output_tokens: 12,
        cache_read_tokens: 9,
        cache_write_tokens: 0,
        reasoning_tokens: 3,
        tool_calls: 0,
      },
    });
    const nextPrompt = "Approve an invoice of 47?";
    await expect(model.infer(nextPrompt, active())).resolves.toStrictEqual({
      text: JSON.stringify(choice),
      usage: { tool_calls: 0 },
    });

    for (const [index, accessToken, text] of [
      [0, grant, prompt],
      [2, nextGrant, nextPrompt],
    ] as const) {
      expect(checkRequest(index, "models", accessToken).body).toBeNull();
      await expect(checkRequest(index + 1, "responses", accessToken).json()).resolves.toStrictEqual(
        {
          model: selected.slug,
          input: [{ role: "user", content: text }],
          store: false,
          stream: true,
          tools: [],
          text: {
            format: {
              type: "json_schema",
              name: "decision",
              schema: z.toJSONSchema(decision),
              strict: true,
            },
          },
        },
      );
    }
    expect(network).toHaveBeenCalledTimes(4);
    expect(token).toHaveBeenCalledTimes(2);
    expect(deadline.mock.calls).toEqual([[90_000], [8000], [90_000], [8000]]);
  });

  it("does not fall back when the selected model is no longer visible", async () => {
    network.mockResolvedValueOnce(
      catalog({ ...selected, visibility: "hidden" }, { ...selected, slug: "another-model" }),
    );
    await expect(infer()).rejects.toThrow(/^ChatGPT inference failed$/);
    expect(network).toHaveBeenCalledOnce();
    checkRequest(0, "models");
  });

  it.each([
    [401, SignInRequired, /^Connect ChatGPT in the operator catalog$/],
    [429, PlanLimit, /^Check ChatGPT usage at https:\/\/chatgpt\.com\/settings\/usage$/],
  ] as const)(
    "surfaces HTTP %i with public guidance and no retry",
    async (status, error, message) => {
      queueInference(Response.json({ error: diagnostic }, { status }));
      const result = infer();
      await expect(result).rejects.toBeInstanceOf(error);
      await expect(result).rejects.toThrow(message);
      expect(network).toHaveBeenCalledTimes(2);
    },
  );

  it.each([
    { type: "error", code: "subscription_sharing_usage_limit_exceeded", message: diagnostic },
    {
      type: "response.failed",
      response: {
        error: { code: "subscription_sharing_usage_limit_exceeded", message: diagnostic },
      },
    },
  ])(
    "returns a plan limit for the provider's $type event without sending another request",
    async (frame) => {
      queueInference(events(frame));
      const result = infer();
      await expect(result).rejects.toBeInstanceOf(PlanLimit);
      await expect(result).rejects.toThrow(
        /^Check ChatGPT usage at https:\/\/chatgpt\.com\/settings\/usage$/,
      );
      expect(network).toHaveBeenCalledTimes(2);
    },
  );

  it.each([
    [
      "incomplete outcome",
      () => events({ type: "response.incomplete", response: { message: diagnostic } }),
    ],
    ["private error", () => events({ type: "error", code: "provider_error", message: diagnostic })],
    [
      "truncated event after completion",
      () =>
        new Response(`data: ${JSON.stringify(completed())}\n\ndata: {"type":`, {
          headers: eventHeaders,
        }),
    ],
    [
      "truncated event",
      () => new Response(`data: ${JSON.stringify(completed())}\n`, { headers: eventHeaders }),
    ],
    [
      "oversized stream",
      () =>
        events(
          { type: "response.output_text.delta", delta: "x".repeat(4 * 1024 * 1024) },
          completed(),
        ),
    ],
    [
      "wrong model",
      () => {
        const event = completed();
        return events({ ...event, response: { ...event.response, model: "another-model" } });
      },
    ],
  ] as const)("does not return an answer for a %s", async (_case, response) => {
    queueInference(response());
    const result = infer();
    await expect(result).rejects.toThrow(/^ChatGPT inference failed$/);
    await expect(result).rejects.not.toHaveProperty("cause");
    expect(network).toHaveBeenCalledTimes(2);
  });

  it("distinguishes a temporary plan outage from exhausted usage", async () => {
    queueInference(
      events({
        type: "response.failed",
        response: { error: { code: "subscription_sharing_usage_unavailable" } },
      }),
    );
    await expect(infer()).rejects.toBeInstanceOf(PlanUnavailable);
    expect(network).toHaveBeenCalledTimes(2);
  });

  it("sanitizes transport errors and does not retry the inference", async () => {
    network.mockResolvedValueOnce(catalog(selected)).mockRejectedValueOnce(new Error(diagnostic));
    const result = infer();
    await expect(result).rejects.toThrow(/^ChatGPT inference failed$/);
    await expect(result).rejects.not.toHaveProperty("cause");
    expect(network).toHaveBeenCalledTimes(2);
  });

  it("cancels the response stream through the request signal and hides the private abort reason", async () => {
    const controller = new AbortController();
    const started = Promise.withResolvers<AbortSignal>();
    network.mockResolvedValueOnce(catalog(selected)).mockImplementationOnce(async (_url, init) => {
      const signal = init?.signal;
      if (!signal) throw new Error("Missing request signal");
      const body = new ReadableStream<Uint8Array>({
        start(stream) {
          signal.addEventListener("abort", () => stream.error(signal.reason), { once: true });
        },
      });
      started.resolve(signal);
      return new Response(body, { headers: eventHeaders });
    });
    const result = expect(infer(controller.signal)).rejects.toThrow(
      /^ChatGPT cancelled or timed out$/,
    );
    const requestSignal = await started.promise;
    controller.abort(new Error(diagnostic));
    await result;
    expect(requestSignal.aborted).toBe(true);
    expect(network).toHaveBeenCalledTimes(2);
  });
});
