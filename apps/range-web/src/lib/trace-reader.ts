import type { components, createRangeClient } from "@ainigma/range-client";

import { setupEvaluationInspector } from "./evaluation-inspector.ts";
import {
  recordedTrialStatus,
  trialReason,
  type EvaluationUsage,
  type LiveTrialView,
  type TraceAvailability,
  type TraceKind,
  type TraceSubject,
} from "./evaluation-live.ts";
import { count } from "./format.ts";
import { apiError, type Read, type Reply } from "./operations.ts";
import { beginning, readBatch, TraceHistory, type TraceCursor } from "./trace-page.ts";

type Client = ReturnType<typeof createRangeClient>;
type Run = components["schemas"]["Run"];
type Channel = "stream" | "telemetry";

function usageOf(run: Run): EvaluationUsage {
  return {
    input_tokens: run.input_tokens ?? null,
    uncached_input_tokens: run.uncached_input_tokens,
    output_tokens: run.output_tokens,
    cache_read_tokens: run.cache_read_tokens ?? null,
    cache_write_tokens: run.cache_write_tokens,
    reasoning_tokens: run.reasoning_tokens,
    tool_calls: run.tool_calls,
    cache_hit_percent: run.cache_hit_percent ?? null,
    http_requests: run.http_requests,
  };
}

function button(label: string, action: () => void) {
  const node = document.createElement("button");
  node.type = "button";
  node.className = "button secondary compact";
  node.textContent = label;
  node.addEventListener("click", action);
  return node;
}

const labels = { stream: "Stream", telemetry: "Activity", usage: "Run usage" } as const;

export function setupTraceReader(host: HTMLElement, api: Client, read: Read) {
  const body = document.createElement("div");
  body.id = host.id + "-reader";
  const inspector = setupEvaluationInspector(body);
  const controls = document.createElement("div");
  controls.className = "trace-controls";
  const state = document.createElement("span");
  state.className = "trace-state";
  const info = document.createElement("p");
  info.className = "feedback";
  info.setAttribute("role", "status");
  const sectionLabel = document.createElement("span");
  const previous = button("Previous section", () => changeSection(section - 1));
  const next = button("Next section", () => changeSection(section + 1));
  const follow = button("Pause live updates", () => {
    if (paused) resume();
    else {
      stop();
      paused = true;
      draw();
    }
  });
  const reset = button("Latest", resume);
  const retry = button("Retry", () => void load());
  controls.append(state, sectionLabel, previous, next, retry, reset, follow);
  host.replaceChildren(controls, info, body);
  host.hidden = true;

  let current: TraceSubject | undefined;
  let harness = "";
  let suppliedRun: Run | undefined;
  let history = new TraceHistory();
  let section = 0;
  let starts: TraceCursor[] = [beginning];
  let usage: EvaluationUsage | null = null;
  let paused = false;
  let pending: AbortController | undefined;
  let catchingUp = false;
  let reason: string | null = null;
  const status: Record<TraceKind, TraceAvailability> = {
    stream: "pending",
    telemetry: "pending",
    usage: "pending",
  };
  const errors = new Map<TraceKind, string>();

  function updateControls() {
    const running = current?.status === "running";
    const busy = pending !== undefined;
    const past = !!starts[section + 1];
    const label = paused
      ? "Paused"
      : past
        ? "History"
        : catchingUp || (status.stream === "pending" && status.telemetry === "pending")
          ? "Loading history…"
          : running
            ? "Live"
            : current
              ? recordedTrialStatus(
                  current,
                  !busy && status.stream === "ready" ? history.stream : [],
                )
              : "Recorded";
    if (state.textContent !== label) state.textContent = label;
    state.dataset["live"] = String(!paused && !past && running);
    previous.hidden = section === 0;
    next.hidden = !past;
    sectionLabel.hidden = starts.length === 1;
    sectionLabel.textContent =
      "Section " + count(section + 1) + " · Counts and search cover this section";
    follow.hidden = !running || past;
    follow.disabled = !paused && status.stream === "pending" && status.telemetry === "pending";
    follow.textContent = paused ? "Resume live" : "Pause live updates";
    reset.hidden = !paused || running || past;
    retry.hidden = errors.size === 0;
    retry.disabled = busy;
    const message = [...errors.values()].join(" ");
    if (info.textContent !== message) info.textContent = message;
    info.dataset["tone"] = "error";
    controls.setAttribute("aria-busy", String(busy));
  }

  function draw() {
    if (!current) return;
    updateControls();
    const view: LiveTrialView = {
      ...current,
      reason: reason ?? trialReason(current, [], []),
      stream: {
        status: status.stream,
        message: channelMessage("stream"),
        rows: history.conversation,
      },
      telemetry: {
        status: status.telemetry,
        message: channelMessage("telemetry"),
        rows: history.activity,
      },
      usage,
      usageStatus: status.usage,
      usageMessage: channelMessage("usage"),
    };
    inspector.show(view, harness);
    host.hidden = false;
  }

  function channelMessage(kind: TraceKind) {
    if (status[kind] === "pending") return "Loading " + labels[kind].toLowerCase() + "…";
    if (status[kind] !== "ready")
      return labels[kind] + " unavailable. Showing data already received.";
    return "";
  }

  function stop() {
    pending?.abort();
    pending = undefined;
    catchingUp = false;
  }

  function changeSection(index: number) {
    if (!starts[index]) return;
    stop();
    section = index;
    history = new TraceHistory(starts[index]);
    reason = null;
    status.stream = status.telemetry = "pending";
    errors.clear();
    inspector.clear();
    draw();
    resume();
  }

  function resume() {
    paused = false;
    void load();
  }

  // The run/evaluation status poll drives this reader. The two feeds have
  // independent cursors. Commit a batch only while it belongs to this trial.
  async function load() {
    if (!current || pending) return;
    const runId = current.run_id;
    const path = { run_id: runId };
    const controller = new AbortController();
    const { signal } = controller;
    pending = controller;
    updateControls();

    async function request<T>(kind: TraceKind, fetch: () => Promise<Reply<T> | undefined>) {
      try {
        const reply = await fetch();
        if (signal.aborted || !reply) return undefined;
        if (reply.data) return reply.data;
        if ([401, 403, 404].includes(reply.response.status)) {
          clear();
          info.textContent = "This trace is no longer available to this account.";
          info.dataset["tone"] = "error";
          host.hidden = false;
          controls.hidden = true;
          return undefined;
        }
        errors.set(kind, labels[kind] + " · " + apiError(reply, "Unavailable."));
      } catch {
        if (signal.aborted) return undefined;
        errors.set(kind, labels[kind] + " could not be loaded.");
      }
      return undefined;
    }

    async function batch<T extends { sequence: number }>(
      kind: Channel,
      fetch: (
        after: number,
      ) => Promise<{ events: readonly T[]; next_after?: number | null } | undefined>,
    ) {
      try {
        return await readBatch(history.cursor[kind], starts[section + 1]?.[kind], fetch);
      } catch {
        if (!signal.aborted) errors.set(kind, labels[kind] + " returned an invalid page.");
        return undefined;
      }
    }

    function record(kind: TraceKind, success: boolean) {
      if (success) {
        status[kind] = "ready";
        errors.delete(kind);
      } else if (errors.has(kind)) status[kind] = "retry";
    }

    function readUpdates(needStream: boolean, needActivity: boolean, first: boolean) {
      return Promise.all([
        needStream
          ? batch("stream", (after) =>
              request("stream", () =>
                read(
                  (proof) =>
                    api.GET("/v1/runs/{run_id}/stream", {
                      ...proof,
                      params: { path, query: { after } },
                    }),
                  signal,
                ),
              ),
            )
          : undefined,
        needActivity
          ? batch("telemetry", (after) =>
              request("telemetry", () =>
                read(
                  (proof) =>
                    api.GET("/v1/runs/{run_id}/telemetry", {
                      ...proof,
                      params: { path, query: { after } },
                    }),
                  signal,
                ),
              ),
            )
          : undefined,
        first
          ? (suppliedRun ??
            request("usage", () =>
              read((proof) => api.GET("/v1/runs/{run_id}", { ...proof, params: { path } }), signal),
            ))
          : undefined,
      ]);
    }

    let needStream = true;
    let needActivity = true;
    let first = true;
    const limit = starts[section + 1];
    do {
      const [stream, activity, run] = await readUpdates(needStream, needActivity, first);
      if (signal.aborted || !current) return;
      if (first) {
        if (run && run.run_id !== runId) errors.set("usage", "Run usage returned a different run.");
        else if (run) usage = usageOf(run);
        record("usage", run?.run_id === runId);
        first = false;
      }
      if (needStream) record("stream", !!stream);
      if (needActivity) record("telemetry", !!activity);

      const messages = stream?.events ?? [];
      const events = activity?.events ?? [];
      if (!limit && history.full && (messages.length || events.length)) {
        starts.push(history.cursor);
        break;
      }
      history.append(messages, events, (stream?.size ?? 0) + (activity?.size ?? 0));
      needStream = !!stream?.more;
      needActivity = !!activity?.more;
      catchingUp = needStream || needActivity;
      if (catchingUp) draw();
    } while (catchingUp);

    pending = undefined;
    catchingUp = false;
    if (
      !starts[section + 1] &&
      current.status !== "running" &&
      status.stream === "ready" &&
      status.telemetry === "ready"
    )
      reason = trialReason(current, history.stream, history.telemetry);
    draw();
  }

  function clear() {
    stop();
    current = suppliedRun = undefined;
    history = new TraceHistory();
    starts = [beginning];
    section = 0;
    usage = reason = null;
    paused = false;
    status.stream = status.telemetry = status.usage = "pending";
    errors.clear();
    updateControls();
    info.textContent = "";
    controls.hidden = false;
    inspector.clear();
    host.hidden = true;
  }

  return {
    clear,
    show(trial: TraceSubject, name: string, run?: Run) {
      const changed = current?.run_id !== trial.run_id;
      const finished = current?.status === "running" && trial.status !== "running";
      if (changed) clear();
      current = trial;
      suppliedRun = run;
      harness = name;
      if (changed) draw();
      if (finished && !paused && !starts[section + 1]) stop();
      if (!paused && !starts[section + 1] && (changed || finished || trial.status === "running"))
        void load();
      else if (finished) draw();
    },
  };
}
