import type { components } from "@ainigma/range-client";

import { element, message, required, routeLink } from "./dom.ts";
import { count } from "./format.ts";
import { runSummary, runTiming, runUsage, standingConfigurationColumns } from "./run-evidence.ts";

type StandingsRun = components["schemas"]["Standing"];

function row(label: string, first: string | Node, second: string | Node) {
  const result = document.createElement("tr");
  const heading = document.createElement("th");
  heading.scope = "row";
  heading.textContent = label;
  result.append(heading);
  result.insertCell().append(first);
  result.insertCell().append(second);
  return result;
}

export function setupComparison(authorized: (release: string) => boolean) {
  const first = required("compare-first", HTMLSelectElement);
  const second = required("compare-second", HTMLSelectElement);
  const reset = required("clear-comparison", HTMLButtonElement);
  const section = element("run-comparison");
  const table = element("comparison-table");
  const rows = element("comparison-rows");
  const ranked = new Map<string, StandingsRun>();
  let release: string | undefined;
  const prompt = "Choose two ranked runs for the same task.";

  function clearSelection() {
    first.value = "";
    second.value = "";
    for (const select of [first, second]) {
      for (const option of select.options) option.disabled = false;
    }
    reset.disabled = true;
    table.hidden = true;
    rows.replaceChildren();
    message("comparison-status", prompt);
  }

  function clear() {
    release = undefined;
    ranked.clear();
    first.replaceChildren();
    second.replaceChildren();
    clearSelection();
    section.hidden = true;
  }

  function compare() {
    if (!release || !authorized(release)) {
      clear();
      return;
    }
    const left = ranked.get(first.value);
    const right = ranked.get(second.value);
    for (const select of [first, second]) {
      const peer = select === first ? right : left;
      for (const option of select.options) {
        const candidate = ranked.get(option.value);
        option.disabled =
          peer !== undefined &&
          candidate !== undefined &&
          (candidate.run_id === peer.run_id || candidate.task_id !== peer.task_id);
      }
    }
    reset.disabled = !left && !right;
    if (!left || !right || left === right || left.task_id !== right.task_id) {
      rows.replaceChildren();
      table.hidden = true;
      message("comparison-status", prompt);
      return;
    }
    rows.replaceChildren(
      ...standingConfigurationColumns.map(([label, value]) =>
        row(label, value(left), value(right)),
      ),
      row(
        "Run ID",
        routeLink(`#run/${left.run_id}`, left.run_id),
        routeLink(`#run/${right.run_id}`, right.run_id),
      ),
      row("Task rank", count(left.rank), count(right.rank)),
      ...[...runSummary, ...runTiming, ...runUsage].map(([label, value]) =>
        row(label, value(left), value(right)),
      ),
    );
    table.hidden = false;
    message("comparison-status", `Comparison for task ${left.task_id}.`);
  }

  first.addEventListener("change", compare);
  second.addEventListener("change", compare);
  reset.addEventListener("click", () => {
    if (!release || !authorized(release)) {
      clear();
      return;
    }
    clearSelection();
    first.focus();
  });

  function show(runs: readonly StandingsRun[], releaseId: string) {
    clear();
    if (!authorized(releaseId)) return;
    const tasks = Map.groupBy(runs, (run) => run.task_id);
    const options = document.createDocumentFragment();
    options.append(new Option("Select a run", ""));
    for (const [taskId, taskRuns] of tasks) {
      if (taskRuns.length < 2) continue;
      const group = document.createElement("optgroup");
      group.label = `Task ${taskId}`;
      for (const run of taskRuns) {
        ranked.set(run.run_id, run);
        const label = [`Rank ${count(run.rank)}`];
        if (run.configuration) label.push(run.configuration.model, run.configuration.harness);
        label.push(run.run_id);
        group.append(new Option(label.join(" · "), run.run_id));
      }
      options.append(group);
    }
    if (ranked.size < 2) return;
    release = releaseId;
    first.append(options.cloneNode(true));
    second.append(options);
    clearSelection();
    section.hidden = false;
  }

  return { clear, show };
}
