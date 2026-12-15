import type { components } from "@ainigma/range-client";
import { details, routeLink } from "./dom.ts";
import { configurationDescription } from "./evaluation-plan.ts";
import { count, duration, runStatus, timestamp } from "./format.ts";

type Summary = components["schemas"]["EvaluationSummary"];
type Evaluation = components["schemas"]["EvaluationDetail"];
type Trial = components["schemas"]["EvaluationTrial"];

const statuses = { ...runStatus, queued: "Queued" };
const score = new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 });

function stateLabel(status: keyof typeof statuses) {
  const label = document.createElement("span");
  label.className = "state-label evaluation-state";
  label.dataset["state"] = status;
  label.textContent = statuses[status];
  return label;
}

function heading(value: string) {
  const item = document.createElement("h3");
  item.textContent = value;
  return item;
}

function table(label: string, columns: readonly string[]) {
  const wrapper = document.createElement("div");
  wrapper.className = "table-wrap";
  const table = document.createElement("table");
  table.setAttribute("aria-label", label);
  const title = table.createTHead().insertRow();
  for (const column of columns) {
    const cell = document.createElement("th");
    cell.scope = "col";
    cell.textContent = column;
    title.append(cell);
  }
  const body = table.createTBody();
  wrapper.append(table);
  return { wrapper, body };
}

function cells(row: HTMLTableRowElement, values: readonly string[]) {
  for (const value of values) row.insertCell().textContent = value;
}

function resultPoints(points: number | null, maximum: number) {
  return points === null ? "—" : score.format(points) + " / " + count(maximum);
}

export function evaluationGroups(evaluation: Evaluation) {
  const trials = Map.groupBy(evaluation.trials, (trial) => trial.configuration_index);
  const averages = Map.groupBy(evaluation.averages, (average) => average.configuration_index);
  return evaluation.configurations.map((configuration, index) => {
    const runs = (trials.get(index) ?? []).toSorted(
      (left, right) =>
        left.task_key.localeCompare(right.task_key) || left.repetition - right.repetition,
    );
    const metrics = new Map(
      (averages.get(index) ?? []).map((average) => [average.task_id, average]),
    );
    const tasks = new Map(runs.map((trial) => [trial.task_id, trial]));
    return {
      configuration,
      runs,
      challenges: Array.from(tasks, ([task, trial]) => ({
        trial,
        average: metrics.get(task),
      })),
    };
  });
}

export function historyRow(item: Summary) {
  const row = document.createElement("li");
  const header = document.createElement("div");
  header.className = "record-heading";
  header.append(
    routeLink("#evaluations/" + item.evaluation_id, timestamp(item.created_at)),
    stateLabel(item.status),
  );
  const summary = document.createElement("p");
  summary.className = "hint";
  summary.textContent =
    count(item.finished_count) + " / " + count(item.trial_count) + " trials finished";
  row.append(header, summary);
  return row;
}

export function evaluationRecord(data: Evaluation) {
  const record = details([
    ["Evaluation ID", data.evaluation_id],
    ["Created", timestamp(data.created_at)],
    ["Status", statuses[data.status]],
    ["Release", ""],
    ["Agent", ""],
  ]);
  record[3]
    ?.querySelector("dd")
    ?.append(routeLink("#standings/" + data.release_id, data.release_id));
  record[4]?.querySelector("dd")?.append(routeLink("#agents/" + data.agent_id, data.agent_id));
  return record;
}

function trialRow(row: HTMLTableRowElement, trial: Trial) {
  cells(row, [trial.task_key, count(trial.repetition)]);
  row.insertCell().append(stateLabel(trial.status));
  cells(row, [
    resultPoints(trial.points, trial.max_points),
    trial.elapsed_ms === null ? "—" : duration(trial.elapsed_ms),
  ]);
  const run = row.insertCell();
  if (trial.run_id) {
    const link = routeLink("#run/" + trial.run_id, "Run detail");
    link.setAttribute(
      "aria-label",
      "View run for " + trial.task_key + ", repetition " + trial.repetition,
    );
    run.append(link);
  } else run.textContent = "—";
}

export function evaluationResults(data: Evaluation, expanded: ReadonlySet<number>) {
  return evaluationGroups(data).map(({ configuration, runs, challenges }, index) => {
    const result = document.createElement("article");
    result.className = "evaluation-result";
    const title = heading(configuration.model);
    title.className = "evaluation-engine";
    const description = document.createElement("p");
    description.className = "hint evaluation-engine";
    description.textContent = configurationDescription(configuration);
    const averages = table("Averages for " + configuration.model, [
      "Challenge",
      "Scored trials",
      "Mean points",
      "Mean elapsed",
    ]);
    for (const { trial, average } of challenges) {
      const elapsed = average?.mean_elapsed_ms;
      cells(averages.body.insertRow(), [
        trial.task_key,
        count(average?.finished ?? 0) +
          " / " +
          count(average?.planned ?? configuration.repetitions),
        resultPoints(average?.mean_points ?? null, trial.max_points),
        elapsed == null ? "—" : duration(elapsed),
      ]);
    }

    const trials = document.createElement("details");
    trials.dataset["configuration"] = String(index);
    trials.open = expanded.has(index);
    const summary = document.createElement("summary");
    summary.textContent = count(runs.length) + (runs.length === 1 ? " trial" : " trials");
    const tableOfTrials = table("Trials for " + configuration.model, [
      "Challenge",
      "Repetition",
      "Status",
      "Points",
      "Elapsed",
      "Run",
    ]);
    for (const trial of runs) trialRow(tableOfTrials.body.insertRow(), trial);
    trials.append(summary, tableOfTrials.wrapper);
    result.append(title, description, averages.wrapper, trials);
    return result;
  });
}
