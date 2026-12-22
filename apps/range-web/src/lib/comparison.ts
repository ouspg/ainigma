import { element, message, required, routeLink } from "./dom.ts";
import { count } from "./format.ts";
import { operatorLabel } from "./operator.ts";
import { priceBreakdown, reportPrice } from "./pricing/report.ts";
import { configurationField, runSummary, runTiming, runUsage } from "./run-evidence.ts";
import {
  assignmentLabel,
  scoreboardGroups,
  type ScoreboardRelease,
  type ScoreboardRun,
} from "./scoreboard.ts";

function row(label: string, first: string | Node, second: string | Node) {
  const result = document.createElement("tr");
  const heading = document.createElement("th");
  heading.scope = "row";
  heading.textContent = label;
  const displayedValue = (cell: string | Node) =>
    typeof cell === "string"
      ? cell
      : cell instanceof HTMLDetailsElement
        ? cell.firstElementChild?.textContent
        : undefined;
  const left = displayedValue(first);
  const right = displayedValue(second);
  if (left !== undefined && right !== undefined && left !== right) {
    result.dataset["difference"] = "true";
    heading.setAttribute("aria-label", `${label}, values differ`);
  }
  result.append(heading);
  result.insertCell().append(first);
  result.insertCell().append(second);
  return result;
}

export function setupComparison() {
  const first = required("compare-first", HTMLSelectElement);
  const second = required("compare-second", HTMLSelectElement);
  const reset = required("clear-comparison", HTMLButtonElement);
  const section = required("run-comparison", HTMLDetailsElement);
  const table = element("comparison-table");
  const rows = element("comparison-rows");
  const ranked = new Map<string, { run: ScoreboardRun; assignment: string }>();
  const prompt = "Choose two ranked runs for the same assignment.";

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
    ranked.clear();
    first.replaceChildren();
    second.replaceChildren();
    clearSelection();
    section.open = false;
    section.hidden = true;
  }

  function compare() {
    const left = ranked.get(first.value)?.run;
    const right = ranked.get(second.value)?.run;
    for (const select of [first, second]) {
      const peer = select === first ? right : left;
      for (const option of select.options) {
        const candidate = ranked.get(option.value)?.run;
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
      row("Model", configurationField(left, "model"), configurationField(right, "model")),
      row("Harness", configurationField(left, "harness"), configurationField(right, "harness")),
      row(
        "Thinking level",
        configurationField(left, "effort"),
        configurationField(right, "effort"),
      ),
      row("Operator", operatorLabel(left.operator_name), operatorLabel(right.operator_name)),
      row(
        "Run ID",
        routeLink(`#run/${left.run_id}`, left.run_id),
        routeLink(`#run/${right.run_id}`, right.run_id),
      ),
      row("Task rank", count(left.rank), count(right.rank)),
      row(
        "Estimated API cost",
        priceBreakdown(reportPrice(left)),
        priceBreakdown(reportPrice(right)),
      ),
      ...[...runSummary, ...runTiming, ...runUsage].map(([label, value]) =>
        row(label, value(left), value(right)),
      ),
    );
    table.hidden = false;
    message(
      "comparison-status",
      `${ranked.get(left.run_id)?.assignment}. Highlighted measurements have different displayed values.`,
    );
  }

  first.addEventListener("change", compare);
  second.addEventListener("change", compare);
  reset.addEventListener("click", () => {
    clearSelection();
    first.focus();
  });

  function show(release: ScoreboardRelease, standings: readonly ScoreboardRun[]) {
    const options = document.createDocumentFragment();
    options.append(new Option("Select a run", ""));
    for (const { task, runs } of scoreboardGroups(release, standings)) {
      if (runs.length < 2) continue;
      const group = document.createElement("optgroup");
      group.label = assignmentLabel(task);
      for (const run of runs) {
        ranked.set(run.run_id, { run, assignment: group.label });
        const label = [
          `Rank ${count(run.rank)}`,
          configurationField(run, "model"),
          configurationField(run, "harness"),
          ...(run.configuration ? [`Thinking level (${configurationField(run, "effort")})`] : []),
          operatorLabel(run.operator_name),
          run.run_id.slice(0, 8),
        ];
        group.append(new Option(label.join(" · "), run.run_id));
      }
      options.append(group);
    }
    if (!ranked.size) return;
    first.append(options.cloneNode(true));
    second.append(options);
    clearSelection();
    section.hidden = false;
  }

  return { clear, show };
}
