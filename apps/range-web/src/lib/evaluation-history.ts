import { isRefusedTrial, type components } from "@ainigma/range-client";
import { details, routeLink } from "./dom.ts";
import { configurationDescription } from "./evaluation-plan.ts";
import { count, duration, runStatus, timestamp } from "./format.ts";
import { operatorLabel } from "./operator.ts";
import { totalTrialCost } from "./pricing/report.ts";

export type EvaluationSummary = components["schemas"]["EvaluationSummary"];
type Evaluation = components["schemas"]["EvaluationDetail"];

const statuses = { ...runStatus, queued: "Queued" };
const score = new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 });
const percentage = new Intl.NumberFormat(undefined, {
  style: "percent",
  maximumFractionDigits: 2,
});

export function stateLabel(status: keyof typeof statuses) {
  const label = document.createElement("span");
  label.className = "evaluation-state";
  label.dataset["state"] = status;
  label.textContent = statuses[status];
  return label;
}

export function evaluationTitle(configurations: readonly { model: string }[]) {
  const first = configurations[0];
  if (!first) return "Evaluation";
  const remaining = configurations.length - 1;
  return remaining
    ? `${first.model} + ${count(remaining)} ${remaining === 1 ? "configuration" : "configurations"}`
    : first.model;
}

function table(label: string, columns: readonly (string | HTMLElement)[]) {
  const wrapper = document.createElement("div");
  wrapper.className = "table-wrap";
  wrapper.tabIndex = 0;
  wrapper.setAttribute("role", "region");
  wrapper.setAttribute("aria-label", label);
  const table = document.createElement("table");
  table.setAttribute("role", "table");
  const head = table.createTHead();
  head.setAttribute("role", "rowgroup");
  const title = head.insertRow();
  title.setAttribute("role", "row");
  for (const column of columns) {
    const cell = document.createElement("th");
    cell.scope = "col";
    cell.setAttribute("role", "columnheader");
    cell.append(column);
    title.append(cell);
  }
  const body = table.createTBody();
  body.setAttribute("role", "rowgroup");
  wrapper.append(table);
  return { wrapper, body };
}

export function resultPoints(points: number | null, maximum: number) {
  return points === null ? "—" : score.format(points) + " / " + count(maximum);
}

function progress(finished: number, total: number) {
  const bar = document.createElement("progress");
  bar.max = total || 1;
  bar.value = finished;
  bar.setAttribute("aria-label", `${count(finished)} of ${count(total)} trials finished`);
  return bar;
}

export function matchesHistory(item: EvaluationSummary, search: string, status: string) {
  if (status && item.status !== status) return false;
  if (!search) return true;
  const fields = [
    item.evaluation_id,
    item.release_id,
    item.agent_private ? "" : item.agent_id,
    item.operator_name,
    ...item.configurations.flatMap(({ model, harness }) => [model, harness]),
  ]
    .join(" ")
    .toLowerCase();
  return search.split(/\s+/).every((part) => fields.includes(part));
}

function parallelism(
  data: Pick<EvaluationSummary, "max_parallel_challenges" | "max_parallel_repetitions">,
) {
  const { max_parallel_challenges: challenges, max_parallel_repetitions: repetitions } = data;
  return `Parallelism · ${count(challenges)} ${challenges === 1 ? "challenge" : "challenges"} × ${count(repetitions)} ${repetitions === 1 ? "repetition" : "repetitions"}`;
}

export function historyRow(item: EvaluationSummary) {
  const row = document.createElement("li");
  row.className = "evaluation-history-row";
  const identity = document.createElement("div");
  identity.className = "evaluation-history-identity";
  const link = routeLink(
    `#evaluations/${item.evaluation_id}`,
    evaluationTitle(item.configurations),
  );
  const created = document.createElement("time");
  created.dateTime = item.created_at;
  created.textContent = timestamp(item.created_at);
  const operator = operatorLabel(item.operator_name);
  link.setAttribute("aria-label", `${link.textContent}, ${operator}, ${created.textContent}`);
  const engines = document.createElement("p");
  engines.className = "hint evaluation-engine";
  engines.textContent =
    item.configurations.length === 1
      ? (item.configurations[0]?.harness ?? "")
      : item.configurations.map(({ model, harness }) => `${model} / ${harness}`).join(" · ");
  const byline = document.createElement("span");
  byline.className = "hint evaluation-history-byline";
  byline.append(operator, " · ", created);
  identity.append(link, engines, byline);

  const trialProgress = document.createElement("div");
  trialProgress.className = "evaluation-history-progress";
  const summary = document.createElement("span");
  summary.textContent = `${count(item.finished_count)}/${count(item.trial_count)} trials finished`;
  const settings = document.createElement("span");
  settings.textContent = parallelism(item);
  trialProgress.append(summary, progress(item.finished_count, item.trial_count), settings);
  row.append(identity, stateLabel(item.status), trialProgress);
  return row;
}

export function evaluationTrialCounts(trials: readonly Evaluation["trials"][number][]) {
  const byStatus = Map.groupBy(trials, (trial) => trial.status);
  const running = byStatus.get("running")?.length ?? 0;
  const queued = byStatus.get("queued")?.length ?? 0;
  const deleted = trials.filter((trial) => trial.deleted).length;
  const cancelled =
    byStatus.get("cancelled")?.filter((trial) => trial.run_id && !trial.deleted).length ?? 0;
  const expired = byStatus.get("expired")?.length ?? 0;
  const finished = trials.filter(
    (trial) => trial.deleted || (trial.run_id && trial.status !== "running"),
  ).length;
  const total = trials.length;
  const cancelledBeforeStart = total - finished - running - queued;
  return { running, queued, cancelled, expired, deleted, finished, total, cancelledBeforeStart };
}

export function evaluationProgress(data: Evaluation) {
  const { running, queued, cancelled, expired, deleted, finished, total, cancelledBeforeStart } =
    evaluationTrialCounts(data.trials);
  const label = document.createElement("strong");
  label.textContent = `${count(finished)} of ${count(total)} trials finished`;
  const title = document.createElement("div");
  title.className = "evaluation-progress-title";
  title.append(label, stateLabel(data.status));
  const breakdown = document.createElement("p");
  breakdown.className = "hint";
  breakdown.textContent = [
    parallelism(data),
    `Estimated API cost · ${totalTrialCost(data.trials)}`,
    ...(running ? [`${count(running)} running`] : []),
    ...(queued ? [`${count(queued)} queued`] : []),
    ...(cancelled ? [`${count(cancelled)} cancelled after starting`] : []),
    ...(expired ? [`${count(expired)} expired`] : []),
    ...(deleted ? [`${count(deleted)} with deleted runs`] : []),
    ...(cancelledBeforeStart ? [`${count(cancelledBeforeStart)} cancelled before start`] : []),
  ].join(" · ");
  return [title, progress(finished, total), breakdown];
}

export function evaluationRecord(data: Evaluation, owned: boolean) {
  const agentId = owned && !data.agent_private ? data.agent_id : null;
  const record = details([
    ["Release", ""],
    ["Agent", agentId ? "" : data.operator_id ? "Private agent" : "Unavailable"],
    ["Operator", operatorLabel(data.operator_name)],
    ["Evaluation ID", data.evaluation_id],
  ]);
  record[0]
    ?.querySelector("dd")
    ?.append(routeLink(`#standings/${data.release_id}`, data.release_id));
  if (agentId) record[1]?.querySelector("dd")?.append(routeLink(`#agents/${agentId}`, agentId));
  return record;
}

type Trial = Evaluation["trials"][number];

export function trialStatusLabel(
  trial: Pick<Trial, "status" | "points" | "max_points" | "deleted" | "reason">,
) {
  if (trial.deleted) return "Deleted";
  if (isRefusedTrial(trial)) return "Refused";
  if (trial.status !== "completed" || trial.points === null) return statuses[trial.status];
  if (trial.points === 0) return "Unsolved";
  return trial.points === trial.max_points ? "Solved" : "Partially solved";
}

function outcomeSummary(trials: readonly Trial[]) {
  const groups = Map.groupBy(trials, trialStatusLabel);
  return Array.from(groups, ([label, group]) =>
    groups.size === 1 ? label : `${count(group.length)} ${label.toLowerCase()}`,
  ).join(" · ");
}

function refusalRateLabel(trials: readonly Trial[]) {
  const completed = trials.filter(
    (trial) => !trial.deleted && trial.status === "completed" && trial.points !== null,
  );
  if (!completed.length) return "Refusal rate · No completed scored trials";
  const refused = completed.filter(isRefusedTrial).length;
  const rate = percentage.format(refused / completed.length);
  return `Refusal rate · ${rate} (${count(refused)} of ${count(completed.length)} completed)`;
}

export function evaluationGroups(data: Evaluation, owned = false) {
  const trials = Map.groupBy(data.trials, (trial) => trial.configuration_index);
  const averages = Map.groupBy(data.averages, (average) => average.configuration_index);
  return data.configurations.map((configuration, index) => {
    const ordered = (trials.get(index) ?? []).toSorted(
      (left, right) =>
        left.task_key.localeCompare(right.task_key) || left.repetition - right.repetition,
    );
    const byChallenge = Map.groupBy(ordered, (trial) => trial.task_id);
    const byTask = new Map(
      (averages.get(index) ?? []).map((average) => [average.task_id, average]),
    );
    const challenges = [...byChallenge].flatMap(([taskId, runs]) => {
      const trial = runs[0];
      if (!trial) return [];
      const run =
        runs.find((item) => item.status === "running" && item.run_id) ??
        runs.find((item) => item.run_id);
      return [
        {
          trial,
          average: byTask.get(taskId),
          planned: runs.length,
          cost: totalTrialCost(runs),
          inspectRunId: run?.run_id,
          outcomes: outcomeSummary(runs),
        },
      ];
    });
    return { configuration, challenges, refusalRate: owned ? refusalRateLabel(ordered) : null };
  });
}

function resultCell(row: HTMLTableRowElement, label: string, value: string) {
  const cell = row.insertCell();
  cell.setAttribute("role", "cell");
  const caption = document.createElement("span");
  caption.className = "evaluation-cell-label";
  caption.setAttribute("aria-hidden", "true");
  caption.textContent = label;
  cell.append(caption, value);
}

const resultColumns = [
  "Challenge",
  "Scored",
  "Mean points",
  "Mean elapsed",
  "Estimated API cost",
  "Trial trace",
] as const;

type Group = ReturnType<typeof evaluationGroups>[number];

function inspectButton(index: number, trial: Evaluation["trials"][number], runId: string) {
  const button = document.createElement("button");
  button.type = "button";
  button.className = "button secondary compact";
  button.dataset["inspectRun"] = runId;
  button.dataset["refreshKey"] = `${index}/${trial.task_id}`;
  button.textContent = "Inspect";
  button.setAttribute(
    "aria-label",
    `Inspect trial for ${trial.task_key}, configuration ${count(index + 1)}`,
  );
  return button;
}

// Keep task identity on the same axis for every configuration, even when
// the API has yet to report an average for a particular challenge.
export function resultMatrix(groups: readonly Group[]) {
  const tasks = new Map<string, string>();
  const byGroup = groups.map(
    ({ challenges }) =>
      new Map(
        challenges.map((item) => {
          tasks.set(item.trial.task_id, item.trial.task_key);
          return [item.trial.task_id, item];
        }),
      ),
  );
  return [...tasks]
    .sort((a, b) => a[1].localeCompare(b[1]))
    .map(([id, name]) => ({ name, entries: byGroup.map((group) => group.get(id)) }));
}

function comparisonMatrix(groups: readonly Group[]) {
  const headers = groups.map(({ configuration, refusalRate }, index) => {
    const header = document.createElement("div");
    const title = document.createElement("strong");
    title.textContent = `${count(index + 1)} · ${configuration.model}`;
    const settings = document.createElement("span");
    settings.textContent = configurationDescription(configuration);
    header.append(title, settings);
    if (refusalRate) {
      const metric = document.createElement("span");
      metric.textContent = refusalRate;
      header.append(metric);
    }
    return header;
  });
  const { wrapper, body } = table("Challenge results by model and harness", [
    "Challenge",
    ...headers,
  ]);
  wrapper.dataset["refreshKey"] = "matrix";
  wrapper.classList.add("evaluation-matrix");
  for (const { name, entries } of resultMatrix(groups)) {
    const row = body.insertRow();
    const label = document.createElement("th");
    label.scope = "row";
    label.textContent = name;
    row.append(label);
    entries.forEach((entry, index) => {
      const cell = row.insertCell();
      if (!entry) {
        cell.textContent = "Not assigned";
        return;
      }
      const { trial, outcomes, average, planned, inspectRunId, cost } = entry;
      const score = document.createElement("strong");
      const points = average?.mean_points;
      score.textContent = points == null ? outcomes : resultPoints(points, trial.max_points);
      cell.append(score);
      if (points != null && trial.max_points > 0) {
        const bar = document.createElement("progress");
        bar.max = trial.max_points;
        bar.value = points;
        bar.setAttribute("aria-hidden", "true");
        cell.append(bar);
      }
      const metrics = document.createElement("span");
      const elapsed = average?.mean_elapsed_ms;
      metrics.textContent = [
        `${count(average?.finished ?? 0)}/${count(average?.planned ?? planned)} scored`,
        elapsed != null ? duration(elapsed) : "",
        points != null ? outcomes : "",
      ]
        .filter(Boolean)
        .join(" · ");
      cell.append(metrics);
      const total = document.createElement("span");
      total.textContent = `Estimated API cost · ${cost}`;
      cell.append(total);
      if (inspectRunId) cell.append(inspectButton(index, trial, inspectRunId));
    });
  }
  return wrapper;
}

export function evaluationResults(data: Evaluation, owned: boolean) {
  const groups = evaluationGroups(data, owned);
  if (groups.length > 1) return [comparisonMatrix(groups)];
  return groups.map(({ configuration, challenges, refusalRate }, index) => {
    const result = document.createElement("article");
    result.className = "evaluation-result";
    const title = document.createElement("h3");
    title.className = "evaluation-engine";
    title.textContent = configuration.model;
    const description = document.createElement("p");
    description.className = "hint evaluation-engine";
    description.textContent = configurationDescription(configuration);
    result.append(title, description);
    if (refusalRate) {
      const metric = document.createElement("p");
      metric.className = "hint";
      metric.textContent = refusalRate;
      result.append(metric);
    }
    const results = table(
      `Configuration ${count(index + 1)} results for ${configuration.model}`,
      resultColumns,
    );
    results.wrapper.dataset["refreshKey"] = String(index);
    for (const { trial, average, planned, inspectRunId, cost, outcomes } of challenges) {
      const row = results.body.insertRow();
      row.setAttribute("role", "row");
      const name = document.createElement("th");
      name.scope = "row";
      name.setAttribute("role", "rowheader");
      name.textContent = trial.task_key;
      const outcome = document.createElement("div");
      outcome.className = "hint";
      outcome.textContent = outcomes;
      name.append(outcome);
      row.append(name);
      resultCell(
        row,
        resultColumns[1],
        `${count(average?.finished ?? 0)} / ${count(average?.planned ?? planned)}`,
      );
      resultCell(
        row,
        resultColumns[2],
        resultPoints(average?.mean_points ?? null, trial.max_points),
      );
      const elapsed = average?.mean_elapsed_ms;
      resultCell(row, resultColumns[3], elapsed == null ? "—" : duration(elapsed));
      resultCell(row, resultColumns[4], cost);
      const trace = row.insertCell();
      trace.className = "evaluation-result-trace";
      trace.setAttribute("role", "cell");
      if (inspectRunId) trace.append(inspectButton(index, trial, inspectRunId));
      else trace.textContent = "—";
    }
    result.append(results.wrapper);
    return result;
  });
}
