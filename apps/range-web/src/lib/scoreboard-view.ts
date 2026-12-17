import type { components, createRangeClient } from "@ainigma/range-client";
import { apiError, type Read } from "./operations.ts";
import {
  scoreboardGroups,
  validateScoreboard,
  type ResultGroup,
  type ScoreboardRelease,
  type ScoreboardRun,
  type ScoreboardStandings,
  type ScoreboardTask,
} from "./scoreboard.ts";
import { element, message, required, routeLink } from "./dom.ts";
import { releaseLabel } from "./history.ts";
import { count, duration, hitRate, runStatus } from "./format.ts";
import { points } from "./run-evidence.ts";

type Client = ReturnType<typeof createRangeClient>;
type ReleaseHistory = components["schemas"]["ReleaseHistory"];

const states = [
  ["ranked", "Ranked"],
  ["provisional", "Running"],
  ["cancelled", "Cancelled"],
] as const;

const columns = [
  ["Points", (run: ScoreboardRun) => `${points(run.points)} / ${points(run.max_points)}`],
  [
    "Stages solved",
    (run: ScoreboardRun) =>
      `${count(run.stages.filter((stage) => stage.solved).length)} / ${count(run.stages.length)}`,
  ],
  ["Status", (run: ScoreboardRun) => runStatus[run.status]],
  ["Elapsed", (run: ScoreboardRun) => duration(run.elapsed_ms)],
  ["Input tokens", (run: ScoreboardRun) => count(run.input_tokens)],
  ["Output tokens", (run: ScoreboardRun) => count(run.output_tokens)],
  ["Cache hit", (run: ScoreboardRun) => hitRate(run.cache_hit_percent, run.input_tokens)],
  ["HTTP requests", (run: ScoreboardRun) => count(run.http_requests)],
  ["Tool calls", (run: ScoreboardRun) => count(run.tool_calls)],
] as const;

function assignment(task: ScoreboardTask) {
  return `${task.task_key} · v${task.version}`;
}

function resultLabel(result: ResultGroup) {
  return result === "provisional" ? "running" : result;
}

function taskTable(task: ScoreboardTask, runs: readonly ScoreboardRun[], group: ResultGroup) {
  const section = document.createElement("section");
  section.className = "board-group";
  const heading = document.createElement("h2");
  heading.textContent = assignment(task);
  const meta = document.createElement("p");
  meta.textContent = `${count(task.points)} points · ${count(runs.length)} returned ${
    runs.length === 1 ? "run" : "runs"
  }`;
  const table = document.createElement("table");
  table.setAttribute("aria-label", assignment(task) + " · " + resultLabel(group));
  const header = table.createTHead().insertRow();
  const labels = [
    ...(group === "ranked" ? ["Rank"] : []),
    "Agent",
    ...columns.map(([label]) => label),
    "Run",
  ];
  for (const label of labels) {
    const cell = document.createElement("th");
    cell.scope = "col";
    cell.textContent = label;
    if (label === "Rank") cell.className = "board-rank";
    header.append(cell);
  }
  const body = table.createTBody();
  for (const run of runs) {
    const row = body.insertRow();
    row.dataset["run"] = run.run_id;
    if (group === "ranked") {
      const rank = row.insertCell();
      rank.className = "board-rank";
      rank.textContent = count(run.rank);
    }
    const agent = document.createElement("th");
    agent.scope = "row";
    agent.append(routeLink(`#agents/${run.agent_id}`, run.agent_name));
    row.append(agent);
    for (const [label, value] of columns) {
      const cell = row.insertCell();
      cell.dataset["label"] = label;
      cell.textContent = value(run);
    }
    const evidence = routeLink(`#run/${run.run_id}`, "Evidence");
    evidence.setAttribute("aria-label", `Open run evidence for ${run.agent_name}`);
    row.insertCell().append(evidence);
  }
  section.append(heading, meta, table);
  return section;
}

export function setupScoreboard(api: Client, read: Read) {
  const release = required("board-release", HTMLSelectElement);
  const task = required("board-task", HTMLSelectElement);
  const browse = element("board-browse");
  const older = required("board-older", HTMLButtonElement);
  const refresh = required("board-refresh", HTMLButtonElement);
  const results = element("board-results");
  let releases: ScoreboardRelease[] = [];
  let standings: ScoreboardStandings | undefined;
  let nextAfter: string | undefined;
  let result: ResultGroup = "ranked";
  let loadingReleases: AbortController | undefined;
  let loadingStandings: AbortController | undefined;
  let releaseVersion = 0;
  let releaseReady = false;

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

  function currentRelease() {
    return releases.find((entry) => entry.release_id === release.value);
  }

  function selectTask() {
    const selected = currentRelease();
    task.replaceChildren(
      new Option("All assignments", ""),
      ...(selected?.tasks.map((entry) => new Option(assignment(entry), entry.task_id)) ?? []),
    );
  }

  function render() {
    const selected = currentRelease();
    if (!selected || !standings) return;
    const total =
      result === "ranked"
        ? standings.total_ranked
        : result === "provisional"
          ? standings.total_provisional
          : standings.total_cancelled;
    for (const { state, label, button } of buttons) {
      const stateTotal =
        state === "ranked"
          ? standings.total_ranked
          : state === "provisional"
            ? standings.total_provisional
            : standings.total_cancelled;
      button.textContent = `${label} (${count(stateTotal)})`;
      button.setAttribute("aria-pressed", String(result === state));
    }
    const groups = scoreboardGroups(selected, standings, { result, taskId: task.value });
    const visible = groups.reduce((sum, group) => sum + group.runs.length, 0);
    const totalNote =
      total >
      (result === "ranked"
        ? standings.runs.length
        : result === "provisional"
          ? standings.provisional.length
          : standings.cancelled.length)
        ? ` The API reports ${count(total)} ${resultLabel(result)} runs across this release; the returned list is bounded.`
        : "";
    element("board-summary").textContent = `Showing ${count(visible)} ${
      visible === 1 ? "run" : "runs"
    }${task.value ? " for the selected assignment" : " across this release"}.${totalNote}`;
    results.replaceChildren(...groups.map((group) => taskTable(group.task, group.runs, result)));
    if (!groups.length) {
      const empty = document.createElement("p");
      empty.className = "hint";
      empty.textContent = `No ${resultLabel(result)} runs are recorded for this selection.`;
      results.append(empty);
    }
  }

  async function loadStandings(releaseId: string) {
    const selected = releases.find((entry) => entry.release_id === releaseId);
    if (!selected) return;
    loadingStandings?.abort();
    const controller = new AbortController();
    loadingStandings = controller;
    const version = ++releaseVersion;
    standings = undefined;
    results.replaceChildren();
    element("board-summary").textContent = "";
    for (const { button, label } of buttons) {
      button.textContent = label;
      button.removeAttribute("aria-pressed");
    }
    message("board-message", "Loading standings…");
    try {
      const reply = await read(
        (proof) =>
          api.GET("/v1/standings/{release_id}", {
            ...proof,
            params: { path: { release_id: selected.release_id } },
          }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted || version !== releaseVersion) return;
      if (!reply.data) {
        message(
          "board-message",
          apiError(reply, "No standings are available for this release."),
          "error",
        );
        return;
      }
      validateScoreboard(selected, reply.data);
      standings = reply.data;
      releaseReady = true;
      message("board-message", "");
      browse.hidden = false;
      render();
    } catch {
      if (!controller.signal.aborted && version === releaseVersion)
        message(
          "board-message",
          "Scoreboard data is unavailable or inconsistent. Refresh to try again.",
          "error",
        );
    } finally {
      if (loadingStandings === controller) loadingStandings = undefined;
    }
  }

  async function loadReleases(after?: string) {
    if (after) {
      if (!nextAfter || after !== nextAfter) return;
    } else {
      loadingReleases?.abort();
      loadingStandings?.abort();
      releases = [];
      standings = undefined;
      nextAfter = undefined;
      releaseReady = false;
      older.hidden = true;
      release.replaceChildren();
      task.replaceChildren();
      results.replaceChildren();
      browse.hidden = true;
    }
    const controller = new AbortController();
    loadingReleases = controller;
    message("board-message", after ? "Loading older releases…" : "Loading published releases…");
    try {
      const reply = await read(
        (proof) =>
          api.GET("/v1/releases", {
            ...proof,
            params: { query: after ? { after } : {} },
          }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted) return;
      if (!reply.data) {
        message("board-message", apiError(reply, "Published releases are unavailable."), "error");
        return;
      }
      const data: ReleaseHistory = reply.data;
      const existing = new Set(releases.map((entry) => entry.release_id));
      const added = data.releases.filter((entry) => !existing.has(entry.release_id));
      releases.push(...added);
      nextAfter = data.next_after ?? undefined;
      older.hidden = nextAfter === undefined;
      const selectedRelease = release.value;
      release.replaceChildren(
        ...releases.map(
          (entry, index) => new Option(releaseLabel(entry, index === 0), entry.release_id),
        ),
      );
      if (selectedRelease && releases.some((entry) => entry.release_id === selectedRelease))
        release.value = selectedRelease;
      if (!releases.length) {
        message("board-message", "No published releases are available.");
        return;
      }
      if (after) {
        message("board-message", "");
        browse.hidden = false;
        return;
      }
      selectTask();
      browse.hidden = false;
      void loadStandings(release.value);
    } catch {
      if (!controller.signal.aborted)
        message(
          "board-message",
          "Published releases are unavailable. Refresh to try again.",
          "error",
        );
    } finally {
      if (loadingReleases === controller) loadingReleases = undefined;
    }
  }

  release.addEventListener("change", () => {
    result = "ranked";
    selectTask();
    void loadStandings(release.value);
  });
  task.addEventListener("change", render);
  older.addEventListener("click", () => {
    if (nextAfter) void loadReleases(nextAfter);
  });
  refresh.addEventListener("click", () => void loadReleases());

  function clear() {
    loadingReleases?.abort();
    loadingStandings?.abort();
    loadingReleases = loadingStandings = undefined;
    releaseVersion += 1;
    releases = [];
    standings = undefined;
    nextAfter = undefined;
    releaseReady = false;
    result = "ranked";
    browse.hidden = true;
    release.replaceChildren();
    task.replaceChildren();
    results.replaceChildren();
    older.hidden = true;
    for (const { button, label } of buttons) {
      button.textContent = label;
      button.removeAttribute("aria-pressed");
    }
    element("board-states").replaceChildren(...buttons.map(({ button }) => button));
    element("board-summary").textContent = "";
    message("board-message", "");
  }

  function open(runId?: string) {
    if (runId) {
      window.location.hash = `#run/${runId}`;
      return;
    }
    if (!releaseReady && !loadingReleases) void loadReleases();
    else if (standings) render();
    browse.hidden = false;
  }

  return { open, clear };
}
