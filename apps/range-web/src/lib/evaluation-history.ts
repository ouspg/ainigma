import type { components } from "@ainigma/range-client";
import { details, routeLink } from "./dom.ts";
import { configurationDescription } from "./evaluation-plan.ts";
import { count, duration, runStatus, timestamp } from "./format.ts";

type Summary = components["schemas"]["EvaluationSummary"];
type Evaluation = components["schemas"]["EvaluationDetail"];
type Trial = components["schemas"]["EvaluationTrial"];

const statuses = { ...runStatus, queued: "Queued" };
const score = new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 });

export function stateLabel(status: keyof typeof statuses) {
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

export function resultPoints(points: number | null, maximum: number) {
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
  const models = document.createElement("p");
  models.className = "evaluation-engine";
  models.textContent = item.configurations
    .map(({ model, harness }) => model + " · " + harness)
    .join("  /  ");
  const summary = document.createElement("p");
  summary.className = "hint";
  const challenges = item.max_parallel_challenges;
  const repetitions = item.max_parallel_repetitions;
  summary.textContent =
    `${count(item.finished_count)} / ${count(item.trial_count)} trials finished · ` +
    `Up to ${count(challenges)} ${challenges === 1 ? "challenge" : "challenges"} and ` +
    `${count(repetitions)} ${repetitions === 1 ? "repetition" : "repetitions"} per challenge at a time`;
  row.append(header, models, summary);
  return row;
}

export function evaluationRecord(data: Evaluation) {
  const record = details([
    ["Evaluation ID", data.evaluation_id],
    ["Created", timestamp(data.created_at)],
    ["Status", statuses[data.status]],
    ["Release", ""],
    ["Agent", ""],
    ["Maximum parallel challenges", count(data.max_parallel_challenges)],
    ["Maximum parallel repetitions per challenge", count(data.max_parallel_repetitions)],
  ]);
  record[3]
    ?.querySelector("dd")
    ?.append(routeLink("#standings/" + data.release_id, data.release_id));
  record[4]?.querySelector("dd")?.append(routeLink("#agents/" + data.agent_id, data.agent_id));
  return record;
}

function trialRow(row: HTMLTableRowElement, trial: Trial) {
  cells(row, [count(trial.repetition)]);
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

function challengeCell(
  trial: Trial,
  average:
    | {
        planned: number;
        finished: number;
        mean_points: number | null;
        mean_elapsed_ms: number | null;
      }
    | undefined,
  plannedDefault: number,
  rowSpan: number,
) {
  const cell = document.createElement("th");
  cell.scope = "rowgroup";
  if (rowSpan > 1) cell.rowSpan = rowSpan;
  const name = document.createElement("span");
  name.className = "evaluation-challenge-name";
  name.textContent = trial.task_key;
  const summary = document.createElement("span");
  summary.className = "hint evaluation-challenge-average";
  const elapsed = average?.mean_elapsed_ms;
  summary.textContent =
    "Scored " +
    count(average?.finished ?? 0) +
    " / " +
    count(average?.planned ?? plannedDefault) +
    " · Mean points " +
    resultPoints(average?.mean_points ?? null, trial.max_points) +
    " · Mean elapsed " +
    (elapsed == null ? "—" : duration(elapsed));
  cell.append(name, summary);
  return cell;
}

export function evaluationResults(data: Evaluation) {
  return evaluationGroups(data).map(({ configuration, runs, challenges }, index) => {
    const result = document.createElement("article");
    result.className = "evaluation-result";
    const title = heading(configuration.model);
    title.className = "evaluation-engine";
    const description = document.createElement("p");
    description.className = "hint evaluation-engine";
    description.textContent = configurationDescription(configuration);
    const tableOfTrials = table("Trials for " + configuration.model, [
      "Challenge",
      "Repetition",
      "Status",
      "Points",
      "Elapsed",
      "Run",
    ]);
    tableOfTrials.wrapper.dataset["configuration"] = String(index);
    const byChallenge = Map.groupBy(runs, (trial) => trial.task_id);
    for (const { trial, average } of challenges) {
      const group = byChallenge.get(trial.task_id) ?? [trial];
      group.forEach((rowTrial, position) => {
        const row = tableOfTrials.body.insertRow();
        if (position === 0)
          row.append(challengeCell(trial, average, configuration.repetitions, group.length));
        trialRow(row, rowTrial);
      });
    }
    result.append(title, description, tableOfTrials.wrapper);
    return result;
  });
}
