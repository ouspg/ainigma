import type { components } from "@ainigma/range-client";

import { details, routeLink } from "./dom.ts";
import { configurationDescription } from "./evaluation-plan.ts";
import { runStatus, timestamp } from "./format.ts";

type Agent = components["schemas"]["AgentSummary"];
type Key = components["schemas"]["KeyMetadata"];
type Run = components["schemas"]["AgentRun"];

export function validName(name: string) {
  return (
    name.length > 0 &&
    Array.from(name).length <= 64 &&
    name.trim() === name &&
    !/\p{Cc}/u.test(name)
  );
}

export function runnerDescription({ runner }: Agent) {
  if (!runner) return "No saved configuration";
  const { configuration, max_parallel_challenges, max_parallel_repetitions } = runner;
  return [
    configuration.model,
    configurationDescription(configuration),
    `Parallelism ${max_parallel_challenges} × ${max_parallel_repetitions}`,
  ].join(" · ");
}

const keyStatus: Record<Key["status"], string> = {
  active: "Active",
  expired: "Expired",
  revoked: "Revoked",
};

function statusLabel(label: string, active: boolean) {
  const status = document.createElement("span");
  status.className = "state-label";
  status.dataset["state"] = active ? "active" : "inactive";
  status.textContent = label;
  return status;
}

function headingRow(name: Node, status: Node) {
  const row = document.createElement("div");
  row.className = "record-heading";
  row.append(name, status);
  return row;
}

export function agentRow(agent: Agent) {
  const row = document.createElement("li");
  const id = document.createElement("code");
  id.textContent = agent.agent_id;
  row.append(
    headingRow(
      routeLink(`#agents/${agent.agent_id}`, agent.name),
      statusLabel(agent.enabled ? "Enabled" : "Disabled", agent.enabled),
    ),
    id,
  );
  if (agent.runner) {
    const summary = document.createElement("p");
    summary.className = "hint evaluation-engine";
    const { model, harness } = agent.runner.configuration;
    summary.textContent = model + " · " + harness;
    row.append(summary);
  }
  return row;
}

function keyAction(mode: "rotate" | "revoke", key: Key) {
  const button = document.createElement("button");
  const label = mode === "rotate" ? "Rotate" : "Revoke";
  button.type = "button";
  button.className = "button secondary";
  button.dataset["keyAction"] = mode;
  button.dataset["keyId"] = key.key_id;
  button.textContent = label;
  button.setAttribute("aria-label", `${label} key ${key.name} (${key.key_id})`);
  return button;
}

export function keyRow(key: Key, agentEnabled: boolean) {
  const row = document.createElement("li");
  const name = document.createElement("strong");
  name.textContent = key.name;
  const id = document.createElement("code");
  id.textContent = key.key_id;
  const dates = document.createElement("dl");
  dates.append(
    ...details([
      ["Created", timestamp(key.created_at)],
      ["Expires", timestamp(key.expires_at)],
      ["Last used", key.last_used_at ? timestamp(key.last_used_at) : "Never recorded"],
      ...(key.revoked_at ? [["Revoked", timestamp(key.revoked_at)] as const] : []),
    ]),
  );
  row.append(
    headingRow(name, statusLabel(keyStatus[key.status], key.status === "active")),
    id,
    dates,
  );
  if (agentEnabled && key.status === "active") {
    const actions = document.createElement("div");
    actions.className = "button-row";
    actions.append(keyAction("rotate", key), keyAction("revoke", key));
    row.append(actions);
  }
  return row;
}

export function agentRunRow(run: Run) {
  const row = document.createElement("li");
  const context = document.createElement("p");
  context.className = "hint";
  context.textContent = timestamp(run.started_at);
  context.append(" · ", routeLink(`#standings/${run.release_id}`, "Release scoreboard"));
  row.append(
    headingRow(
      routeLink(`#run/${run.run_id}`, run.run_id),
      statusLabel(runStatus[run.status], false),
    ),
    context,
  );
  return row;
}
