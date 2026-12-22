import { routeLink } from "./dom.ts";
import { count, duration, localDateTime } from "./format.ts";
import { operatorLabel } from "./operator.ts";
import { priceBreakdown, reportPrice } from "./pricing/report.ts";
import { configurationField, runOutcome, score, stageProgress } from "./run-evidence.ts";
import {
  assignmentLabel,
  type ResultGroup,
  type ScoreboardRun,
  type ScoreboardTask,
} from "./scoreboard.ts";

function span(className: string, value: string) {
  const node = document.createElement("span");
  node.className = className;
  node.textContent = value;
  return node;
}

function metric(row: HTMLTableRowElement, label: string, value: string | Node) {
  const cell = row.insertCell();
  cell.className = "board-metric";
  cell.setAttribute("role", "cell");
  const mobileLabel = span("board-mobile-label", label);
  mobileLabel.setAttribute("aria-hidden", "true");
  cell.append(mobileLabel, value);
}

function tokens(run: ScoreboardRun) {
  const wrapper = span("board-tokens", "");
  for (const [label, value] of [
    ["In", run.input_tokens],
    ["Out", run.output_tokens],
  ] as const) {
    const line = span("board-token-line", "");
    line.append(span("board-muted", label), count(value));
    wrapper.append(line);
  }
  return wrapper;
}

export function scoreboardTable(
  task: ScoreboardTask,
  runs: readonly ScoreboardRun[],
  group: ResultGroup,
  choice: (run: ScoreboardRun) => HTMLInputElement,
) {
  const section = document.createElement("section");
  section.className = "board-group";
  const header = document.createElement("header");
  const heading = document.createElement("h2");
  heading.textContent = task.task_key;
  header.append(
    heading,
    span(
      "board-muted",
      `v${task.version} · ${count(runs.length)} ${runs.length === 1 ? "run" : "runs"}`,
    ),
  );
  if (group === "ranked") {
    const solved = runs.filter((run) => run.solved_at != null).length;
    header.append(span("board-solved", `${count(solved)} of ${count(runs.length)} solved`));
  }
  const table = document.createElement("table");
  const ranked = group === "ranked";
  table.className = "board-table";
  table.setAttribute("role", "table");
  table.setAttribute("aria-label", assignmentLabel(task));
  const head = table.createTHead();
  head.setAttribute("role", "rowgroup");
  const headerRow = head.insertRow();
  headerRow.setAttribute("role", "row");
  for (const label of [
    ...(ranked ? ["Rank"] : []),
    "Configuration and result",
    "Operator",
    "Points",
    "Stages solved",
    "Elapsed",
    "Reported tokens",
    "Estimated API cost",
    "Run evidence",
    "Benchmark",
  ]) {
    const cell = document.createElement("th");
    cell.scope = "col";
    cell.setAttribute("role", "columnheader");
    cell.textContent = label;
    headerRow.append(cell);
  }
  const body = table.createTBody();
  body.setAttribute("role", "rowgroup");
  for (const run of runs) {
    const row = body.insertRow();
    row.setAttribute("role", "row");
    row.dataset["run"] = run.run_id;
    if (ranked) {
      const rank = row.insertCell();
      rank.className = "board-rank";
      rank.textContent = `#${count(run.rank)}`;
      rank.setAttribute("role", "cell");
    }
    const configuration = document.createElement("th");
    configuration.className = "board-configuration";
    configuration.scope = "row";
    configuration.setAttribute("role", "rowheader");
    if (run.configuration) {
      const thinking = span("board-thinking", "");
      thinking.append(span("board-muted", "Thinking level · "), configurationField(run, "effort"));
      configuration.append(
        span("board-model", configurationField(run, "model")),
        span("board-muted board-harness", configurationField(run, "harness")),
        thinking,
      );
    } else {
      configuration.append(span("board-muted", "Configuration unavailable"));
    }
    const outcome = runOutcome(run);
    const status = span("board-run-status", outcome.label);
    status.dataset["outcome"] = outcome.kind;
    configuration.append(status);
    row.append(configuration);
    metric(row, "Operator", operatorLabel(run.operator_name));
    const points = span("board-points", score(run));
    if (run.max_points > 0) {
      const meter = document.createElement("progress");
      meter.setAttribute("aria-hidden", "true");
      meter.max = run.max_points;
      meter.value = run.points;
      points.append(meter);
    }
    metric(row, "Points", points);
    metric(row, "Stages solved", stageProgress(run));
    metric(row, "Elapsed", duration(run.elapsed_ms));
    metric(row, "Reported tokens", tokens(run));
    metric(row, "Estimated API cost", priceBreakdown(reportPrice(run)));

    const evidence = row.insertCell();
    evidence.className = "board-evidence";
    evidence.setAttribute("role", "cell");
    const time = document.createElement("time");
    const started = new Date(run.started_at);
    time.dateTime = started.toISOString();
    time.textContent = `Started ${localDateTime.format(started)}`;
    const link = routeLink(`#run/${run.run_id}`, "Evidence");
    link.setAttribute("aria-label", `Evidence for run ${run.run_id}`);
    link.className = "board-evidence-link";
    evidence.append(time, link);

    const benchmark = row.insertCell();
    benchmark.className = "board-choice";
    benchmark.setAttribute("role", "cell");
    const label = document.createElement("label");
    label.append(choice(run), span("board-mobile-label", "Benchmark"));
    benchmark.append(label);
  }
  section.append(header, table);
  return section;
}
