import { element, message, required, routeLink, setDetails } from "./dom.ts";
import { count, limitTime, timestamp } from "./format.ts";
import { runSummary, runTiming, runUsage, standingColumns } from "./run-evidence.ts";
import { dollars, priceSummary } from "./pricing/estimate.ts";
import { priceCaption, showPrice } from "./scoreboard-price.ts";
import {
  resultGroup,
  scoreboardGroups,
  validateScoreboard,
  type ResultGroup,
  type ScoreboardCohort,
  type ScoreboardRelease,
  type ScoreboardRun,
} from "./scoreboard.ts";

const states = [
  ["final", "Finalized"],
  ["provisional", "Provisional"],
  ["cancelled", "Cancelled"],
] as const;

function assignment({ task }: ScoreboardCohort) {
  return `${task.task_key} · v${task.version}`;
}

function conditions(group: ScoreboardCohort) {
  return [
    limitTime(group.duration_seconds) + " limit",
    count(group.token_limit) + " tokens max",
    group.brief_access === "at_readiness" ? "Brief at readiness" : "Brief before readiness",
  ].join(" · ");
}

function harnessName({ evaluation }: ScoreboardRun) {
  switch (evaluation.harness) {
    case "codex":
      return "Codex";
    case "ainigma-acp-v2":
      return "ACP v2";
    default:
      return evaluation.harness;
  }
}

function thinkingLevel({ evaluation }: ScoreboardRun) {
  return evaluation.effort ?? "Unreported";
}

function totalPrice({ price }: ScoreboardRun) {
  return price.kind === "estimated" ? dollars(price.picoUsd) : "Unavailable";
}

const columns = [
  ["Harness", harnessName],
  ["Thinking level", thinkingLevel],
  ["Total price", totalPrice],
  ...standingColumns,
  ["Tool calls", (run: ScoreboardRun) => count(run.tool_calls)],
] as const;

function cohortTable(group: ScoreboardCohort, commonRates: boolean) {
  const section = document.createElement("section");
  section.className = "board-group";
  const header = document.createElement("header");
  const heading = document.createElement("h2");
  heading.textContent = assignment(group);
  const limits = document.createElement("p");
  limits.textContent = conditions(group);
  header.append(heading, limits);

  const region = document.createElement("div");
  region.className = "table-wrap";
  region.tabIndex = 0;
  region.setAttribute("role", "region");
  const name = heading.textContent + " · " + limits.textContent;
  region.setAttribute("aria-label", name);
  const table = document.createElement("table");
  table.setAttribute("aria-label", name);
  const ranked = group.runs[0]?.rank != null;
  const labels = [...(ranked ? ["Rank"] : []), "Model", ...columns.map(([label]) => label), "Run"];
  const head = table.createTHead().insertRow();
  for (const label of labels) {
    const cell = document.createElement("th");
    cell.scope = "col";
    cell.textContent = label;
    if (label === "Model" || label === "Harness") cell.className = "board-identity";
    if (label === "Rank") cell.className = "board-rank";
    head.append(cell);
  }
  const body = table.createTBody();
  for (const run of group.runs) {
    const row = body.insertRow();
    if (run.rank !== null) {
      const rank = row.insertCell();
      rank.className = "board-rank";
      rank.textContent = count(run.rank);
    }
    const model = document.createElement("th");
    model.scope = "row";
    model.textContent = run.evaluation.model;
    const agent = document.createElement("small");
    agent.textContent = run.agent_name;
    model.append(agent);
    row.append(model);
    for (const [label, value] of columns) {
      const cell = row.insertCell();
      cell.dataset["label"] = label;
      if (label === "Total price" && !commonRates) {
        cell.textContent = "—";
        cell.title = "Open evidence for the original rate card.";
      } else {
        cell.textContent = value(run);
        if (label === "Total price" && run.price.kind === "unavailable")
          cell.title = run.price.reason;
      }
    }
    const link = routeLink(`#scoreboard/${run.run_id}`, "Evidence");
    link.setAttribute(
      "aria-label",
      `Evidence for ${run.evaluation.model} · ${run.agent_name} · ${name}`,
    );
    row.insertCell().append(link);
  }
  region.append(table);
  section.append(header, region);
  return section;
}

const evidenceSections = [
  ["board-run-summary", runSummary],
  ["board-run-usage", runUsage],
  ["board-run-timing", runTiming],
] as const;

function showEvidence(release: ScoreboardRelease, group: ScoreboardCohort, run: ScoreboardRun) {
  element("board-run-title").textContent = run.evaluation.model + " · Run evidence";
  element("board-run-context").textContent = [
    timestamp(release.published_at),
    assignment(group),
    conditions(group),
    group.assisted ? "Assisted" : "Unassisted",
    run.rank === null ? "Unranked" : "Rank " + count(run.rank),
  ].join(" · ");
  setDetails("board-run-settings", [
    ["Model", run.evaluation.model],
    ["Provider", run.evaluation.provider],
    ["Harness", harnessName(run)],
    ["Thinking level", thinkingLevel(run)],
    ["Agent", run.agent_name],
  ]);
  showPrice(element("board-run-price"), run.price);
  for (const [id, fields] of evidenceSections) {
    setDetails(
      id,
      fields.map(([label, value]) => [label, value(run)]),
    );
  }
  setDetails(
    "board-run-stages",
    run.stages.map((stage) => [
      stage.stage_key,
      (stage.solved ? "Solved" : "Unsolved") + " · Weight " + count(stage.weight),
    ]),
  );
}

export function setupScoreboard() {
  const release = required("board-release", HTMLSelectElement);
  const task = required("board-task", HTMLSelectElement);
  const assistance = required("board-assistance", HTMLSelectElement);
  const browse = element("board-browse");
  const evidence = element("board-evidence");
  const results = element("board-results");
  let releases: readonly ScoreboardRelease[] = [];
  let result: ResultGroup = "final";

  const buttons = states.map(([state, label]) => {
    const button = document.createElement("button");
    button.type = "button";
    button.addEventListener("click", () => {
      result = state;
      render();
    });
    element("board-states").append(button);
    return { state, label, button };
  });

  function selectRelease() {
    const current = releases[release.selectedIndex];
    if (!current) return;
    const assignments = new Map(
      current.cohorts.map((group) => [group.task.task_id, assignment(group)]),
    );
    task.replaceChildren(
      new Option("All tasks", ""),
      ...Array.from(assignments, ([id, label]) => new Option(label, id)),
    );
  }

  function render() {
    const current = releases[release.selectedIndex];
    if (!current) return;
    const assisted = assistance.value === "assisted";
    let groups: ScoreboardCohort[] = [];
    for (const { state, label, button } of buttons) {
      const subset = scoreboardGroups(current, { assisted, result: state, taskId: task.value });
      const total = subset.reduce((sum, group) => sum + group.runs.length, 0);
      button.textContent = label + " (" + count(total) + ")";
      button.setAttribute("aria-pressed", String(result === state));
      if (state === result) groups = subset;
    }
    element("board-ranking").textContent =
      result !== "final"
        ? "Only finalized, unassisted runs receive ranks."
        : assisted
          ? "Assisted runs are unranked."
          : "Equal scores share a rank within each group.";
    const summary = priceSummary(groups.flatMap((group) => group.runs.map((run) => run.price)));
    element("board-price-total").textContent = priceCaption(summary);
    results.replaceChildren(
      ...groups.map((group) => cohortTable(group, summary.kind === "common")),
    );
    if (!groups.length) {
      const empty = document.createElement("p");
      empty.className = "hint";
      empty.textContent = "No runs match these filters.";
      results.append(empty);
    }
  }

  release.addEventListener("change", () => {
    selectRelease();
    render();
  });
  for (const filter of [task, assistance]) filter.addEventListener("change", render);

  function clear() {
    releases = [];
    result = "final";
    assistance.selectedIndex = 0;
    browse.hidden = evidence.hidden = true;
    for (const node of [release, task, results]) node.replaceChildren();
    for (const { button, label } of buttons) {
      button.textContent = label;
      button.removeAttribute("aria-pressed");
    }
    for (const [id] of evidenceSections) element(id).replaceChildren();
    for (const id of [
      "board-ranking",
      "board-price-total",
      "board-run-title",
      "board-run-context",
      "board-run-settings",
      "board-run-price",
      "board-run-stages",
    ])
      element(id).replaceChildren();
    message("board-message", "");
  }

  function replace(snapshot: readonly ScoreboardRelease[]) {
    clear();
    try {
      validateScoreboard(snapshot);
    } catch {
      message("board-message", "Results are inconsistent. Reload the full scoreboard.", "error");
      return;
    }
    if (!snapshot.length) {
      message("board-message", "No releases available.");
      return;
    }
    releases = snapshot;
    release.replaceChildren(
      ...releases.map((item) => new Option(timestamp(item.published_at), item.release_id)),
    );
    selectRelease();
  }

  function open(runId?: string) {
    if (!releases.length) return;
    message("board-message", "");
    const returning = !evidence.hidden;
    if (runId) {
      for (const item of releases) {
        for (const group of item.cohorts) {
          const run = group.runs.find((candidate) => candidate.run_id === runId);
          if (!run) continue;
          if (release.value !== item.release_id) {
            release.value = item.release_id;
            selectRelease();
          }
          if (task.value && task.value !== group.task.task_id) task.value = group.task.task_id;
          assistance.value = group.assisted ? "assisted" : "unassisted";
          result = resultGroup(run.status);
          showEvidence(item, group, run);
          browse.hidden = true;
          evidence.hidden = false;
          element("board-run-title").focus();
          return;
        }
      }
      message("board-message", "This run is unavailable in the current scoreboard.", "error");
    }
    evidence.hidden = true;
    browse.hidden = false;
    render();
    if (returning) element("heading-scoreboard").focus();
  }

  return { replace, open, clear };
}
