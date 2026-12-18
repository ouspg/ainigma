import type { components } from "@ainigma/range-client";

import { details, element, message, required, setDetails } from "./dom.ts";
import { count, runStatus, timestamp } from "./format.ts";
import { runSummary, runTiming, runUsage } from "./run-evidence.ts";
import {
  activityRows,
  streamEventView,
  type ActivityEvent,
  type StreamEvent,
  type TraceState,
} from "./run-trace.ts";

type Run = components["schemas"]["Run"];
type RunEvent = components["schemas"]["RunEvent"];
type TraceKind = "stream" | "telemetry";

export function clearRunView() {
  element("run-result").hidden = true;
  for (const id of [
    "run-metrics",
    "run-stage-rows",
    "run-identities",
    "run-timing",
    "run-usage",
    "run-activity-events",
    "run-stream-events",
    "run-telemetry-events",
  ])
    element(id).replaceChildren();
  for (const id of ["run-activity-events", "run-stream-events", "run-telemetry-events"])
    element(id).hidden = true;
  message("run-activity-message", "");
  message("run-live-message", "");
  message("run-stream-message", "");
  message("run-telemetry-message", "");
  element("run-standings").removeAttribute("href");
  element("run-agent").removeAttribute("href");
}

const targetStatus: Record<Run["target_state"], string> = {
  not_requested: "Not requested",
  queued: "Queued",
  provisioning: "Provisioning",
  ready: "Ready",
  stopping: "Cleanup pending",
  stopped: "Stopped",
  expired: "Expired",
  failed: "Failed",
};

export function renderRun(run: Run) {
  const metrics: [string, string][] = [
    ["Target", targetStatus[run.target_state]],
    ...runSummary.map(([label, value]): [string, string] => [label, value(run)]),
  ];
  element("run-metrics").replaceChildren(
    ...metrics.map(([label, value]) => {
      const card = document.createElement("div");
      card.className = "card metric";
      const title = document.createElement("span");
      const amount = document.createElement("strong");
      title.textContent = label;
      amount.textContent = value;
      card.append(title, amount);
      return card;
    }),
  );
  element("run-stage-rows").replaceChildren(
    ...run.stages.map((stage) => {
      const row = document.createElement("tr");
      const name = document.createElement("th");
      name.scope = "row";
      name.className = "mono";
      name.textContent = stage.stage_key;
      row.append(name);
      row.insertCell().textContent = count(stage.weight);
      row.insertCell().textContent = stage.solved ? "Solved" : "Unsolved";
      return row;
    }),
  );
  const identities: [string, string][] = [
    ["Run ID", run.run_id],
    ["Release ID", run.release_id],
    ["Agent", run.agent_name],
    ["Agent ID", run.agent_id],
    ["Task ID", run.task_id],
    ["Instance ID", run.instance_id ?? "Unavailable"],
    ["Started", timestamp(run.started_at)],
    ["Deadline", timestamp(run.deadline_at)],
    ["Target requested", timestamp(run.requested_at)],
    ["Target ready", timestamp(run.ready_at)],
    ["Solved", timestamp(run.solved_at)],
  ];
  if (run.reason) identities.push(["Reason", run.reason]);
  setDetails("run-identities", identities);
  setDetails(
    "run-timing",
    runTiming.map(([label, value]) => [label, value(run)]),
  );
  setDetails(
    "run-usage",
    runUsage.map(([label, value]) => [label, value(run)]),
  );
  required("run-standings", HTMLAnchorElement).href = `#standings/${run.release_id}`;
  required("run-agent", HTMLAnchorElement).href = `#agents/${run.agent_id}`;
  element("run-result").hidden = false;
}

export function showRunStatus(run: Run) {
  const status = `${runStatus[run.status]} · Target ${targetStatus[run.target_state].toLowerCase()}`;
  if (element("run-message").textContent !== status) message("run-message", status);
}

const activityActions: Record<RunEvent["action"], string> = {
  start: "Run started",
  target: "Target requested",
  issue_ingress_ticket: "Ingress ticket issued",
  submit: "Answer attempt recorded",
  snapshot: "Measurement snapshot recorded",
  completed: "Run completed",
  cancelled: "Run cancelled",
  expired: "Run expired",
};

const activityActors: Record<RunEvent["actor"], string> = {
  agent: "Agent",
  operator: "Operator",
  system: "System",
};

export function showRunActivity(events: readonly RunEvent[]) {
  const list = element("run-activity-events");
  list.replaceChildren(
    ...events.map((event) => {
      const row = document.createElement("li");
      const summary = document.createElement("div");
      summary.className = "record-heading";
      const action = document.createElement("strong");
      action.textContent = activityActions[event.action];
      const details = document.createElement("span");
      details.className = "hint";
      const time = document.createElement("time");
      time.dateTime = event.occurred_at;
      time.textContent = timestamp(event.occurred_at);
      details.append(activityActors[event.actor], " · ", time);
      summary.append(action, details);
      row.append(summary);
      return row;
    }),
  );
  list.hidden = events.length === 0;
  const countLabel =
    events.length === 1 ? "1 event" : `${count(events.length)} events · Newest first`;
  message("run-activity-message", events.length ? countLabel : "No activity recorded.");
}

export function setTraceMessage(
  kind: TraceKind,
  value: string,
  tone: "error" | "success" | "neutral" = "neutral",
) {
  const id = `run-${kind}-message`;
  const node = element(id);
  if (node.textContent !== value || node.dataset["tone"] !== tone) message(id, value, tone);
}

export function showTraceCount(
  kind: TraceKind,
  { total, events }: TraceState<StreamEvent | ActivityEvent>,
) {
  const suffix =
    total > events.length ? ` · Showing latest ${count(events.length)} of ${count(total)}` : "";
  setTraceMessage(
    kind,
    total
      ? `${count(total)} ${total === 1 ? "event" : "events"} · Oldest first${suffix}`
      : "No events recorded.",
  );
}

export function renderStream(events: readonly StreamEvent[]) {
  const list = element("run-stream-events");
  const items = document.createDocumentFragment();
  for (const event of events.slice(list.childElementCount)) {
    const view = streamEventView(event);
    const item = document.createElement("li");
    const heading = document.createElement("div");
    heading.className = "record-heading";
    const title = document.createElement("strong");
    const meta = document.createElement("span");
    title.textContent = view.heading;
    meta.className = "hint";
    meta.textContent = view.meta;
    heading.append(title, meta);
    item.append(heading);
    if (view.text !== null) {
      const text = document.createElement("p");
      text.className = "trace-text";
      text.textContent = view.text;
      item.append(text);
    }
    items.append(item);
  }
  list.append(items);
  list.hidden = events.length === 0;
}

export function renderTelemetry(events: readonly ActivityEvent[]) {
  const list = element("run-telemetry-events");
  const rows = activityRows(events);
  const items = document.createDocumentFragment();
  for (const row of rows) {
    const item = document.createElement("li");
    const heading = document.createElement("div");
    heading.className = "record-heading";
    const title = document.createElement("strong");
    const phase = document.createElement("span");
    title.textContent = row.heading;
    phase.className = "hint";
    phase.textContent = row.phase;
    heading.append(title, phase);
    const values = document.createElement("dl");
    values.append(...details(row.details));
    item.append(heading, values);
    items.append(item);
  }
  list.replaceChildren(items);
  list.hidden = rows.length === 0;
}
