import type { components } from "@ainigma/range-client";

import { element, message, required, setDetails } from "./dom.ts";
import { count, timestamp } from "./format.ts";
import { operatorLabel } from "./operator.ts";
import { showReportPrice } from "./pricing/report.ts";
import {
  configurationField,
  runStatusLabel,
  runSummary,
  runTiming,
  runUsage,
} from "./run-evidence.ts";
type Run = components["schemas"]["Run"];
type RunEvent = components["schemas"]["RunEvent"];

export function clearRunView() {
  element("run-result").hidden = true;
  element("heading-run").textContent = "Run detail";
  for (const id of [
    "run-metrics",
    "run-stage-rows",
    "run-identities",
    "run-timing",
    "run-usage",
    "run-cost",
    "run-activity-events",
  ])
    element(id).replaceChildren();
  element("run-activity-events").hidden = true;
  message("run-activity-message", "");
  message("run-live-message", "");
  element("run-standings").removeAttribute("href");
  element("run-agent").removeAttribute("href");
  element("run-agent").hidden = true;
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

export function renderRun(run: Run, owned: boolean) {
  const agentId = owned && !run.agent_private ? run.agent_id : null;
  element("heading-run").textContent = agentId
    ? run.agent_name
    : (run.configuration?.model ?? "Run detail");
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
  const identities: (readonly [string, string])[] = [
    ["Run ID", run.run_id],
    ["Release ID", run.release_id],
    ["Operator", operatorLabel(run.operator_name)],
    ["Model", configurationField(run, "model")],
    ["Harness", configurationField(run, "harness")],
    ["Thinking level", configurationField(run, "effort")],
    ...(agentId
      ? ([
          ["Agent", run.agent_name],
          ["Agent ID", agentId],
        ] as const)
      : []),
    ["Task ID", run.task_id],
    ["Instance ID", run.instance_id ?? "Unavailable"],
    ["Started", timestamp(run.started_at)],
    ["Deadline", timestamp(run.deadline_at)],
    ["Target requested", timestamp(run.requested_at)],
    ["Target ready", timestamp(run.ready_at)],
    ["Solved", timestamp(run.solved_at)],
  ];
  setDetails("run-identities", identities);
  setDetails(
    "run-timing",
    runTiming.map(([label, value]) => [label, value(run)]),
  );
  setDetails(
    "run-usage",
    runUsage.map(([label, value]) => [label, value(run)]),
  );
  showReportPrice(element("run-cost"), run);
  required("run-standings", HTMLAnchorElement).href = `#standings/${run.release_id}`;
  const agent = required("run-agent", HTMLAnchorElement);
  agent.hidden = !agentId;
  if (agentId) agent.href = `#agents/${agentId}`;
  else agent.removeAttribute("href");
  element("run-result").hidden = false;
}

export function showRunStatus(run: Run) {
  const status =
    run.target_state === "failed"
      ? runStatusLabel(run)
      : `${runStatusLabel(run)} · Target ${targetStatus[run.target_state].toLowerCase()}`;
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
