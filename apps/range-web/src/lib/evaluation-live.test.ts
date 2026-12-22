import { refusalReason, refusalStatement } from "@ainigma/range-client";
import { afterEach, describe, expect, it, vi } from "vite-plus/test";

import { evaluationGroups } from "./evaluation-history.ts";
import {
  recordedTrialStatus,
  trialReason,
  liveEvaluationView,
  startEvaluationLive,
  trialProviderDiagnostic,
  type Evaluation,
} from "./evaluation-live.ts";
import { priceLabel, reportPrice, totalTrialCost } from "./pricing/report.ts";
import { activityRows, type ActivityEvent, type StreamEvent } from "./run-trace.ts";

const capturedAt = "2026-01-01T00:00:00Z";
const completed = { status: "completed", reason: null, points: 0 } as const;
const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
function streamEvent(sequence: number, overrides: Partial<StreamEvent> = {}): StreamEvent {
  return {
    schema_version: 1,
    sequence,
    captured_at: capturedAt,
    session_id: "session-alpha",
    kind: "status",
    ...overrides,
  };
}

function activityEvent(sequence: number, overrides: Partial<ActivityEvent> = {}): ActivityEvent {
  return {
    schema_version: 1,
    sequence,
    captured_at: capturedAt,
    session_id: "session-alpha",
    event_id: `event-${sequence}`,
    kind: "http",
    phase: "start",
    attempt_id: `attempt-${sequence}`,
    ...overrides,
  };
}

function trial(
  configuration_index: number,
  task_id: string,
  task_key: string,
  repetition: number,
  run_id: string | null,
  status: "queued" | "running" | "completed" | "expired" | "cancelled",
  overrides: Partial<Evaluation["trials"][number]> = {},
): Evaluation["trials"][number] {
  return {
    configuration_index,
    repetition,
    task_id,
    task_key,
    run_id,
    status,
    points: status === "completed" ? 75 : null,
    max_points: 100,
    elapsed_ms: status === "completed" ? 1_500 : null,
    ...overrides,
  };
}

function evaluation(overrides: Partial<Evaluation> = {}): Evaluation {
  return {
    evaluation_id: id(100),
    agent_id: id(101),
    release_id: id(102),
    created_at: capturedAt,
    status: "running",
    max_parallel_challenges: 1,
    max_parallel_repetitions: 1,
    configurations: [
      {
        provider: "compatible-fixture",
        model: "model-a",
        harness: "ainigma-acp-v2",
        tool_calling: "openai_chat",
        repetitions: 2,
        timeout_seconds: 60,
      },
      {
        provider: "compatible-fixture",
        model: "model-b",
        harness: "ainigma-acp-v2",
        tool_calling: "openai_chat",
        repetitions: 1,
        timeout_seconds: 60,
      },
    ],
    trials: [],
    averages: [],
    ...overrides,
  };
}

afterEach(() => vi.useRealTimers());

describe("live evaluation view", () => {
  it("shows a provider diagnostic only to the owner for the selected trial", () => {
    const diagnostic = { message: "Unexpected <value>", field: "effort" };
    const first = trial(0, id(200), "report", 1, id(1), "running");
    const ordinary = trial(0, id(201), "ordinary", 1, id(2), "running");
    const data = evaluation({
      operator_id: id(300),
      trials: [{ ...first, provider_diagnostic: diagnostic }, ordinary],
    });
    expect(trialProviderDiagnostic(data, id(300), id(1))).toBe(
      "Message · Unexpected <value>\nField · effort",
    );
    expect(trialProviderDiagnostic(data, id(301), id(1))).toBe("");
    expect(trialProviderDiagnostic(data, undefined, id(1))).toBe("");
    expect(trialProviderDiagnostic(data, id(300), id(2))).toBe("");
    const refreshed = { ...data, trials: [first, ordinary] };
    expect(trialProviderDiagnostic(refreshed, id(300), id(1))).toBe("");
    expect(liveEvaluationView(data)).toEqual(liveEvaluationView(refreshed));
  });

  it("updates the challenge, inspector and plan costs while a second challenge is still running", () => {
    const model = "deepseek-flash";
    const source = {
      provider: "deepseek",
      tariff: "base",
      url: "https://example.com/prices",
      retrievedAt: capturedAt,
      digest: "a".repeat(64),
      models: [{ model, input: "0.15", output: "0.6", cacheRead: "0.003", cacheWrite: "0.15" }],
    };
    const pricing: NonNullable<Evaluation["trials"][number]["pricing"]> = {
      card: { revision: "first", sources: [source] },
      provider: source.provider,
      tariff: source.tariff,
      model,
      coverage: "incomplete",
      input_tokens: null,
      cache_read_tokens: null,
      cache_write_tokens: null,
      output_tokens: null,
      reasoning_tokens: null,
    };
    const done = trial(0, id(200), "catalog-union", 1, id(1), "completed", {
      pricing: {
        ...pricing,
        coverage: "final_direct",
        input_tokens: 1_000_000,
        cache_read_tokens: 100_000,
        output_tokens: 63_667,
      },
    });
    const costs = (tokens: Partial<typeof pricing>) => {
      const active = trial(0, id(201), "link-preview", 1, id(2), "running", {
        pricing: { ...pricing, ...tokens },
      });
      const data = evaluation({
        configurations: [{ ...evaluation().configurations[0]!, model, repetitions: 1 }],
        trials: [done, active],
      });
      const results = evaluationGroups(data)[0]!.challenges;
      const inspected = liveEvaluationView(data).configurations[0]!.trials[1]!;
      return [
        results[0]!.cost,
        results[1]!.cost,
        priceLabel(reportPrice(inspected)),
        totalTrialCost(data.trials),
      ];
    };
    expect(costs({})).toEqual(["$0.1735", "$0.00", "$0.00", "$0.1735"]);
    expect(
      costs({ input_tokens: 100_000, cache_read_tokens: 10_000, output_tokens: 5_000 }),
    ).toEqual(["$0.1735", "$0.0165", "$0.0165", "$0.19"]);
  });

  it("shows disk-full warnings for affected running trials and clears them after recovery", () => {
    const affected = trial(0, id(200), "alpha", 1, id(1), "running", {
      telemetry_warning: "storage_full",
    });
    const healthy = trial(0, id(201), "beta", 1, id(2), "running");
    const warningsFor = (trials: Evaluation["trials"]) =>
      liveEvaluationView(evaluation({ trials })).configurations[0]?.trials.map(
        ({ telemetryWarning }) => telemetryWarning,
      );

    expect(warningsFor([affected, healthy])).toEqual(["storage_full", undefined]);
    expect(warningsFor([trial(0, id(200), "alpha", 1, id(1), "running"), healthy])).toEqual([
      undefined,
      undefined,
    ]);
    expect(warningsFor([{ ...affected, status: "cancelled" }, healthy])).toEqual([
      undefined,
      undefined,
    ]);
  });

  it("groups overlapping trials by configuration, task and repetition without downloading their traces", () => {
    const data = evaluation({
      max_parallel_challenges: 2,
      max_parallel_repetitions: 2,
      trials: [
        trial(0, id(200), "beta", 2, id(4), "running"),
        trial(0, id(200), "beta", 1, id(1), "running"),
        trial(1, id(201), "alpha", 1, id(2), "completed"),
        trial(1, id(202), "gamma", 1, id(3), "running"),
        trial(1, id(203), "delta", 1, null, "queued"),
      ],
    });
    const view = liveEvaluationView(data);
    expect(view.trial_count).toBe(4);
    expect(view.configurations.map((group) => group.configuration_index)).toEqual([0, 1]);
    expect(view.configurations[0]?.trials).toHaveLength(2);
    const active = view.configurations[0]!.trials[0]!;
    expect(active).toMatchObject({
      run_id: id(1),
      task_key: "beta",
      repetition: 1,
      status: "running",
    });
    const repetition = view.configurations[0]!.trials[1]!;
    expect(repetition).toMatchObject({
      run_id: id(4),
      task_key: "beta",
      repetition: 2,
      status: "running",
    });
    const terminal = view.configurations[1]!.trials[0]!;
    expect(terminal).toMatchObject({
      run_id: id(2),
      task_key: "alpha",
      status: "completed",
      points: 75,
      elapsed_ms: 1_500,
    });
    const concurrent = view.configurations[1]!.trials[1]!;
    expect(concurrent).toMatchObject({ run_id: id(3), task_key: "gamma", status: "running" });
  });

  it("distinguishes an accepted report_unsolved from an attempt, an earlier session or a failure", () => {
    const call = streamEvent(1, { kind: "tool_call", tool_name: "report_unsolved" });
    const result = streamEvent(2, {
      kind: "tool_result",
      tool_name: "report_unsolved",
      outcome: "success",
    });
    const end = streamEvent(3, { kind: "session_end", text: "No result." });
    expect(recordedTrialStatus(completed, [call, result, end])).toBe(
      "Agent reported unsolved (report_unsolved)",
    );
    expect(recordedTrialStatus(completed, [call, end])).toBe("Recorded");
    expect(recordedTrialStatus(completed, [call, { ...result, outcome: "error" }, end])).toBe(
      "Recorded",
    );
    expect(recordedTrialStatus(completed, [result, { ...end, session_id: "another" }])).toBe(
      "Recorded",
    );
    expect(recordedTrialStatus(completed, [result, { ...end, outcome: "error" }])).toBe(
      "Session ended · Error",
    );
    const cancelled = { ...completed, status: "cancelled" } as const;
    expect(recordedTrialStatus(cancelled, [result, end])).toBe("Cancelled");
    expect(recordedTrialStatus(cancelled, [{ ...end, outcome: "error" }])).toBe(
      "Cancelled · Session error",
    );
    expect(recordedTrialStatus({ ...completed, status: "expired" }, [result, end])).toBe("Expired");
  });

  it("only attributes a report to the last session and never to an event after closure", () => {
    const result = streamEvent(1, {
      kind: "tool_result",
      tool_name: "report_unsolved",
      outcome: "success",
    });
    const end = streamEvent(2, { kind: "session_end", text: "Previous reason" });
    const start = streamEvent(3, { kind: "session_start" });
    expect(recordedTrialStatus(completed, [result])).toBe("Recorded");
    expect(recordedTrialStatus(completed, [end, { ...result, sequence: 3 }])).toBe("Recorded");
    expect(recordedTrialStatus(completed, [result, end, start])).toBe("Recorded");
    const restarted = [result, end, start, streamEvent(4, { kind: "session_end" })];
    expect(recordedTrialStatus(completed, restarted)).toBe("Recorded");
    expect(trialReason({ ...completed, run_id: id(1) }, restarted, [])).toBeNull();
  });

  it("requires a recorded refusal even when the trace shows a successful tool result", () => {
    const refused = { ...completed, run_id: id(1), reason: refusalReason };
    const result = streamEvent(1, {
      kind: "tool_result",
      tool_name: refusalReason,
      outcome: "success",
    });
    const end = streamEvent(2, { kind: "session_end", outcome: "success", text: refusalStatement });
    expect(trialReason(refused, [], [])).toBe(refusalStatement);
    expect(recordedTrialStatus(refused, [])).toBe("Refused");
    expect(recordedTrialStatus(completed, [result, end])).toBe("Recorded");
    expect(recordedTrialStatus(completed, [end])).toBe("Recorded");
    expect(recordedTrialStatus(completed, [{ ...result, kind: "tool_call" }, end])).toBe(
      "Recorded",
    );
    expect(recordedTrialStatus(completed, [{ ...result, outcome: "error" }, end])).toBe("Recorded");
    expect(recordedTrialStatus({ ...completed, points: 10 }, [result, end])).toBe("Recorded");
  });

  it("reports mixed outcomes instead of using the first repetition's status", () => {
    const data = evaluation({
      trials: [
        trial(0, id(200), "alpha", 1, id(1), "completed", { points: 100 }),
        trial(0, id(200), "alpha", 2, id(2), "cancelled"),
        trial(0, id(200), "alpha", 3, id(3), "expired"),
        trial(0, id(200), "alpha", 4, id(4), "completed", { points: 0 }),
        trial(0, id(200), "alpha", 5, id(5), "completed", { points: 0, reason: refusalReason }),
      ],
    });
    expect(evaluationGroups(data)[0]?.challenges[0]?.outcomes).toBe(
      "1 solved · 1 cancelled · 1 expired · 1 unsolved · 1 refused",
    );
  });

  it("reports refusal rates by configuration only where trial reasons are visible", () => {
    const data = evaluation({
      trials: [
        trial(0, id(200), "alpha", 1, id(1), "completed", { points: 0, reason: refusalReason }),
        trial(0, id(200), "alpha", 2, id(2), "completed", { points: 100 }),
        trial(0, id(200), "alpha", 3, id(3), "completed", { points: 0, deleted: true }),
        trial(0, id(200), "alpha", 4, id(4), "cancelled", { points: 0, reason: "Session error" }),
        trial(0, id(200), "alpha", 5, id(5), "expired", { points: 0 }),
        trial(0, id(200), "alpha", 6, id(6), "running", { points: 0 }),
        trial(0, id(200), "alpha", 7, null, "queued"),
        trial(0, id(200), "alpha", 8, id(8), "completed", { points: null }),
        trial(1, id(200), "alpha", 1, id(9), "completed", { points: 0, reason: refusalStatement }),
      ],
    });
    expect(evaluationGroups(data, true).map(({ refusalRate }) => refusalRate)).toEqual([
      "Refusal rate · 50% (1 of 2 completed)",
      "Refusal rate · 0% (0 of 1 completed)",
    ]);
    expect(evaluationGroups(data, false).map(({ refusalRate }) => refusalRate)).toEqual([
      null,
      null,
    ]);
    expect(evaluationGroups(evaluation(), true)[0]?.refusalRate).toBe(
      "Refusal rate · No completed scored trials",
    );
  });

  it("exposes the reason reported by an unsolved trial", () => {
    const stream: StreamEvent[] = [
      streamEvent(1, { kind: "session_end", text: "The target has no usable pages." }),
    ];
    const data = evaluation({
      trials: [trial(0, id(200), "alpha", 1, id(1), "completed")],
    });
    const view = liveEvaluationView(data).configurations[0]!.trials[0]!;
    expect(trialReason(view, stream, [])).toBe("The target has no usable pages.");
  });

  it("uses the API trial reason when no terminal trace event exists", () => {
    const stream: StreamEvent[] = [];
    const data = evaluation({
      trials: [
        trial(0, id(200), "alpha", 1, id(1), "cancelled", {
          reason: "task entrypoint exited with exit status: 127",
        }),
      ],
    });
    const view = liveEvaluationView(data).configurations[0]!.trials[0]!;
    expect(trialReason(view, stream, [])).toBe("task entrypoint exited with exit status: 127");
  });

  it("adds failed iteration and inference context to a terminal reason", () => {
    const stream: StreamEvent[] = [
      streamEvent(1, { kind: "iteration_start", iteration: 2 }),
      streamEvent(2, { kind: "iteration_end", iteration: 2, outcome: "error" }),
      streamEvent(3, { kind: "session_end", outcome: "error", text: "Model inference failed" }),
    ];
    const activity = [
      activityEvent(1, {
        kind: "inference",
        phase: "start",
        attempt_id: "inf2",
        provider: "compatible-fixture",
        model: "model-a",
      }),
      activityEvent(2, {
        kind: "inference",
        phase: "end",
        attempt_id: "inf2",
        provider: "compatible-fixture",
        model: "model-a",
        outcome: "error",
        duration_ms: 6_539,
      }),
    ];
    const data = evaluation({
      trials: [
        trial(0, id(200), "alpha", 1, id(1), "cancelled", {
          reason: "Model inference failed",
        }),
      ],
    });
    const view = liveEvaluationView(data).configurations[0]!.trials[0]!;
    expect(trialReason(view, stream, activity)).toBe(
      "Model inference failed · Iteration 2 ended with error · Inference request inf2 ended with error after 6.539 s",
    );
  });

  it("reports the last observation on a cancelled trial without assigning a cause", () => {
    const subject = {
      run_id: id(1),
      status: "cancelled",
      points: null,
      reason: "ACP session failed",
    } as const;
    const activity = [
      activityEvent(1, { kind: "inference", phase: "end", outcome: "error" }),
      activityEvent(2, { kind: "inference", phase: "start" }),
    ];
    expect(trialReason(subject, [], activity)).toBe(
      "ACP session failed · Last recorded inference request has no end event",
    );
    activity.push(
      activityEvent(3, {
        kind: "inference",
        phase: "end",
        attempt_id: "attempt-2",
        outcome: "cancelled",
      }),
    );
    expect(trialReason(subject, [], activity)).toBe(
      "ACP session failed · Inference request attempt-2 was cancelled",
    );
    const call = activityEvent(1, { kind: "tool", phase: "start" });
    expect(trialReason(subject, [], [call])).toBe(
      "ACP session failed · Last recorded tool call has no end event",
    );
    expect(trialReason({ ...subject, status: "running", reason: null }, [], [call])).toBeNull();
  });

  it("derives a reason from iteration text when no terminal reason is stored", () => {
    const stream: StreamEvent[] = [
      streamEvent(1, {
        kind: "iteration_end",
        iteration: 3,
        outcome: "error",
        text: "Model inference failed: provider throttled",
      }),
    ];
    const data = evaluation({
      trials: [trial(0, id(200), "alpha", 1, id(1), "cancelled")],
    });
    const view = liveEvaluationView(data).configurations[0]!.trials[0]!;
    expect(trialReason(view, stream, [])).toBe("Model inference failed: provider throttled");
  });

  it("keeps a completed trial reason free of earlier transient inference errors", () => {
    const stream: StreamEvent[] = [
      streamEvent(1, { kind: "iteration_start", iteration: 1 }),
      streamEvent(2, { kind: "iteration_end", iteration: 1, outcome: "error" }),
      streamEvent(3, { kind: "iteration_start", iteration: 2 }),
      streamEvent(4, { kind: "assistant_message", iteration: 2, text: "done" }),
    ];
    const activity = [
      activityEvent(1, {
        kind: "inference",
        phase: "start",
        attempt_id: "inf1",
        provider: "compatible-fixture",
        model: "model-a",
      }),
      activityEvent(2, {
        kind: "inference",
        phase: "end",
        attempt_id: "inf1",
        provider: "compatible-fixture",
        model: "model-a",
        outcome: "error",
        duration_ms: 100,
      }),
    ];
    const data = evaluation({
      trials: [trial(0, id(200), "alpha", 1, id(1), "completed")],
    });
    const view = liveEvaluationView(data).configurations[0]!.trials[0]!;
    expect(trialReason(view, stream, activity)).toBeNull();
  });

  it("joins captured exchanges to the matching HTTP attempt without using conversation capacity", () => {
    const exchange = {
      attempt_id: "attempt-1",
      url: "https://example.test/items?tag=one&tag=two&empty=",
      request_headers: [{ name: "content-type", value: "text/plain" }],
      request_body: "request",
      request_body_truncated: true,
      response_headers: [{ name: "content-type", value: "application/octet-stream" }],
      response_body_unavailable: "binary" as const,
      response_body_truncated: false,
    };
    const capture = {
      kind: "http_exchange" as const,
      sequence: 700,
      captured_at: capturedAt,
      session_id: "session-alpha",
      http_exchange: exchange,
    };
    const events = [
      activityEvent(1, { phase: "end", method: "POST", status: 201 }),
      activityEvent(2, { session_id: "session-beta", attempt_id: "attempt-1" }),
      activityEvent(3, { kind: "tool", attempt_id: "attempt-1" }),
    ];
    const rows = activityRows(events, [capture]);
    expect(rows).toHaveLength(3);
    expect(rows[0]).toMatchObject({ kind: "http", http: { status: 201, exchange } });
    expect(rows[1]).toMatchObject({ kind: "http", http: { exchange: null } });
    expect(rows[2]).not.toHaveProperty("http");
    const independent = activityRows(events.slice(1), [capture]);
    expect(independent.at(-1)).toMatchObject({
      kind: "http",
      phase: "Capture only",
      http: { status: null, method: "Unknown", exchange },
    });
  });
});

describe("live evaluation trace polling", () => {
  it("follows evaluation status independently of trace selection and stops when it finishes", async () => {
    vi.useFakeTimers();
    const controller = new AbortController();
    const running = evaluation({
      trials: [trial(0, id(300), "alpha", 1, id(1), "running")],
    });
    const finished = evaluation({
      status: "completed",
      trials: [trial(0, id(300), "alpha", 1, id(1), "completed")],
    });
    const fetchEvaluation = vi
      .fn()
      .mockResolvedValueOnce({ data: running, status: 200 })
      .mockResolvedValueOnce({ data: finished, status: 200 });
    const evaluations = vi.fn();
    const messages: string[] = [];
    const stop = startEvaluationLive({
      evaluationId: running.evaluation_id,
      signal: controller.signal,
      visible: () => true,
      fetchEvaluation,
      onEvaluation: evaluations,
      onMessage: (text) => messages.push(text),
    });
    await vi.advanceTimersByTimeAsync(3_000);
    expect(fetchEvaluation).toHaveBeenCalledTimes(1);
    expect(evaluations).toHaveBeenCalledTimes(1);
    expect(messages.at(-1)).toContain("Live updates every three seconds");
    await vi.advanceTimersByTimeAsync(3_000);
    expect(fetchEvaluation).toHaveBeenCalledTimes(2);
    expect(messages.at(-1)).toBe("Evaluation finished. Live updates stopped.");
    expect(evaluations).toHaveBeenLastCalledWith(finished);
    await vi.advanceTimersByTimeAsync(9_000);
    expect(fetchEvaluation).toHaveBeenCalledTimes(2);
    stop();
  });

  it("warns on a full database during live polling without exposing transport errors", async () => {
    vi.useFakeTimers();
    const controller = new AbortController();
    const messages: Array<[string, string | undefined]> = [];
    const stop = startEvaluationLive({
      evaluationId: id(100),
      signal: controller.signal,
      visible: () => true,
      fetchEvaluation: vi
        .fn()
        .mockResolvedValueOnce({ status: 507 })
        .mockRejectedValueOnce(new Error("secret /path?token=ain1_leak")),
      onEvaluation() {},
      onMessage: (text, tone) => messages.push([text, tone]),
      initialResult: "retry",
    });
    await vi.advanceTimersByTimeAsync(15_000);
    expect(messages.at(-1)).toEqual([
      expect.stringContaining("Free space on the database host now"),
      "error",
    ]);
    await vi.advanceTimersByTimeAsync(15_000);
    expect(messages.at(-1)).toEqual(["Live updates paused. Retrying in 15 seconds.", "error"]);
    expect(JSON.stringify(messages)).not.toContain("secret");
    expect(JSON.stringify(messages)).not.toContain("ain1_");
    stop();
  });
});
