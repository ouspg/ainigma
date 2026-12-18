import type { components } from "@ainigma/range-client";

import { element, message, routeLink } from "./dom.ts";
import { count } from "./format.ts";
import { standingColumns, standingConfigurationColumns } from "./run-evidence.ts";

type Standing = components["schemas"]["Standing"];
type Standings = components["schemas"]["Standings"];

const standingGroups = ["standings", "provisional", "cancelled"] as const;

export function clearStandingsView() {
  for (const group of standingGroups) {
    element(`${group}-result`).hidden = true;
    for (const part of ["rows", "count", "empty"]) element(`${group}-${part}`).replaceChildren();
  }
  message("standings-message", "");
}

function showStandingGroup(
  group: (typeof standingGroups)[number],
  runs: readonly Standing[],
  total: number,
  choice: (run: Standing) => HTMLInputElement,
) {
  const rows = runs.map((run) => {
    const row = document.createElement("tr");
    if (group === "standings") row.insertCell().textContent = count(run.rank);
    row.insertCell().append(choice(run));
    for (const [, value] of standingConfigurationColumns) {
      const cell = row.insertCell();
      cell.className = "standing-configuration";
      cell.textContent = value(run);
    }
    for (const [, value] of standingColumns) row.insertCell().textContent = value(run);
    const task = row.insertCell();
    task.className = "task-id mono";
    task.textContent = run.task_id;
    row.insertCell().append(routeLink(`#run/${run.run_id}`, run.run_id));
    return row;
  });
  element(`${group}-rows`).replaceChildren(...rows);
  element(`${group}-table`).hidden = rows.length === 0;
  element(`${group}-result`).hidden = false;
  const empty = element(`${group}-empty`);
  empty.hidden = rows.length > 0;
  empty.textContent = "No runs in this group.";
  element(`${group}-count`).textContent =
    total > rows.length
      ? `${count(rows.length)} of ${count(total)} shown`
      : `${count(total)} ${total === 1 ? "run" : "runs"}`;
}

export function renderStandings(
  standings: Standings,
  release: string,
  choice: (run: Standing) => HTMLInputElement,
) {
  const groups = [
    ["standings", standings.runs, standings.total_ranked],
    ["provisional", standings.provisional, standings.total_provisional],
    ["cancelled", standings.cancelled, standings.total_cancelled],
  ] as const;
  if (
    groups.some(
      ([group, runs, total]) =>
        total < runs.length ||
        runs.some(
          (run) =>
            run.release_id !== release ||
            (group === "standings" ? run.rank == null : run.rank != null),
        ),
    )
  )
    throw new Error("Standing groups do not match the release");
  for (const [group, runs, total] of groups) showStandingGroup(group, runs, total, choice);
}
