import type { components, createRangeClient } from "@ainigma/range-client";
import { apiError, type Read } from "./operations.ts";
import {
  scoreboardGroups,
  scoreboardResults,
  validateScoreboard,
  type ResultGroup,
  type ScoreboardRelease,
  type ScoreboardRun,
  type ScoreboardStandings,
  type ScoreboardTask,
} from "./scoreboard.ts";
import { element, message, required, routeLink } from "./dom.ts";
import { releaseLabel } from "./history.ts";
import { count } from "./format.ts";
import { standingColumns, standingConfigurationColumns } from "./run-evidence.ts";

type Client = ReturnType<typeof createRangeClient>;
type ReleaseHistory = components["schemas"]["ReleaseHistory"];

const states = [
  ["ranked", "Ranked"],
  ["provisional", "Running"],
  ["cancelled", "Cancelled"],
] as const;

const columns = [
  ...standingColumns,
  ["HTTP requests", (run: ScoreboardRun) => count(run.http_requests)],
  ["Tool calls", (run: ScoreboardRun) => count(run.tool_calls)],
  [
    "Started",
    (run: ScoreboardRun) => {
      const time = document.createElement("time");
      time.dateTime = new Date(run.started_at).toISOString();
      // Keep date and time together in the narrow benchmark table.
      time.textContent = time.dateTime.slice(0, 10) + "\n" + time.dateTime.slice(11, 19) + " UTC";
      return time;
    },
  ],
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
  // The narrow-screen layout changes display properties on the table elements.
  table.setAttribute("role", "table");
  table.setAttribute("aria-label", assignment(task) + " · " + resultLabel(group));
  const head = table.createTHead();
  head.setAttribute("role", "rowgroup");
  const header = head.insertRow();
  header.setAttribute("role", "row");
  const labels = [
    ...(group === "ranked" ? ["Rank"] : []),
    ...standingConfigurationColumns.map(([label]) => label),
    ...columns.map(([label]) => label),
    "Run",
  ];
  for (const label of labels) {
    const cell = document.createElement("th");
    cell.scope = "col";
    cell.setAttribute("role", "columnheader");
    cell.textContent = label;
    if (label === "Rank") cell.className = "board-rank";
    if (label === "Model" || label === "Harness") cell.className = "board-configuration";
    header.append(cell);
  }
  const body = table.createTBody();
  body.setAttribute("role", "rowgroup");
  for (const run of runs) {
    const row = body.insertRow();
    row.setAttribute("role", "row");
    row.dataset["run"] = run.run_id;
    if (group === "ranked") {
      const rank = row.insertCell();
      rank.className = "board-rank";
      rank.textContent = count(run.rank);
      rank.setAttribute("role", "cell");
    }
    for (const [label, value] of standingConfigurationColumns) {
      const cell = document.createElement(label === "Model" ? "th" : "td");
      if (label === "Model") cell.scope = "row";
      cell.setAttribute("role", label === "Model" ? "rowheader" : "cell");
      cell.className = "board-configuration";
      cell.dataset["label"] = label;
      cell.textContent = value(run);
      row.append(cell);
    }
    for (const [label, value] of columns) {
      const cell = row.insertCell();
      cell.setAttribute("role", "cell");
      cell.dataset["label"] = label;
      cell.append(value(run));
    }
    const evidence = routeLink(`#run/${run.run_id}`, "Evidence");
    evidence.setAttribute("aria-label", `Evidence for run ${run.run_id}`);
    const cell = row.insertCell();
    cell.setAttribute("role", "cell");
    cell.append(evidence);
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
  const liveStandings = required("board-standings", HTMLAnchorElement);
  const results = element("board-results");
  let releases: ScoreboardRelease[] = [];
  let retainedRelease: ScoreboardRelease | undefined;
  let standings: ScoreboardStandings | undefined;
  let nextAfter: string | undefined;
  let result: ResultGroup = "ranked";
  let loadingReleases: AbortController | undefined;
  let loadingStandings: AbortController | undefined;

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
    return (
      releases.find((entry) => entry.release_id === release.value) ??
      (retainedRelease?.release_id === release.value ? retainedRelease : undefined)
    );
  }

  function selectRelease(preferred: string) {
    const available = retainedRelease ? [...releases, retainedRelease] : releases;
    release.replaceChildren(
      ...available.map(
        (entry, index) => new Option(releaseLabel(entry, index === 0), entry.release_id),
      ),
    );
    if (available.some((entry) => entry.release_id === preferred)) release.value = preferred;
  }

  function selectTask(preferred = "") {
    const selected = currentRelease();
    task.replaceChildren(
      new Option("All assignments", ""),
      ...(selected?.tasks.map((entry) => new Option(assignment(entry), entry.task_id)) ?? []),
    );
    if (selected?.tasks.some((entry) => entry.task_id === preferred)) task.value = preferred;
  }

  function render() {
    const selected = currentRelease();
    const groups = standings && scoreboardResults(standings, task.value);
    for (const { state, label, button } of buttons) {
      button.setAttribute("aria-pressed", String(result === state));
      if (!selected || !groups) {
        button.textContent = label;
        button.removeAttribute("title");
        continue;
      }
      const { rows, releaseTotal, bounded } = groups[state];
      const lowerBound = task.value !== "" && bounded;
      const stateCount = count(task.value ? rows.length : releaseTotal);
      button.textContent = `${label} (${stateCount}${lowerBound ? "+" : ""})`;
      if (lowerBound) button.title = "More runs may be available for this assignment.";
      else button.removeAttribute("title");
    }
    if (!selected || !groups) return;
    const { rows, releaseTotal, bounded } = groups[result];
    const assignments = scoreboardGroups(selected, rows);
    const visible = rows.length;
    const totalNote = bounded
      ? ` Only some of the ${count(releaseTotal)} ${resultLabel(result)} runs in this release are shown.`
      : "";
    element("board-summary").textContent = `Showing ${count(visible)} ${
      visible === 1 ? "run" : "runs"
    }${task.value ? " for the selected assignment" : " across this release"}.${totalNote}`;
    results.replaceChildren(
      ...assignments.map((group) => taskTable(group.task, group.runs, result)),
    );
    if (!assignments.length) {
      const empty = document.createElement("p");
      empty.className = "hint";
      empty.textContent = `No ${resultLabel(result)} runs ${bounded ? "were returned" : "are recorded"} for this selection.`;
      results.append(empty);
    }
  }

  function resetResults() {
    standings = undefined;
    results.replaceChildren();
    element("board-summary").textContent = "";
    render();
  }

  function syncOlder() {
    older.disabled = loadingReleases !== undefined || loadingStandings !== undefined;
  }

  async function loadStandings() {
    const selected = currentRelease();
    if (!selected) return;
    const releaseId = selected.release_id;
    loadingStandings?.abort();
    const controller = new AbortController();
    loadingStandings = controller;
    syncOlder();
    resetResults();
    liveStandings.href = `#standings/${releaseId}`;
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
      if (controller.signal.aborted) return;
      if (!reply) return;
      if (!reply.data) {
        const unavailable = reply.response.status === 403 || reply.response.status === 404;
        if (unavailable) liveStandings.href = "#standings";
        if (unavailable && retainedRelease?.release_id === releaseId) {
          retainedRelease = undefined;
          selectRelease("");
          selectTask();
          void loadStandings();
          return;
        }
        message(
          "board-message",
          apiError(reply, "No standings are available for this release."),
          "error",
        );
        return;
      }
      validateScoreboard(selected, reply.data);
      standings = reply.data;
      message("board-message", "");
      browse.hidden = false;
      render();
    } catch {
      if (!controller.signal.aborted) {
        resetResults();
        message(
          "board-message",
          "Scoreboard data is unavailable or inconsistent. Refresh to try again.",
          "error",
        );
      }
    } finally {
      if (loadingStandings === controller) loadingStandings = undefined;
      syncOlder();
    }
  }

  async function loadReleases(after?: string) {
    const previousRelease = currentRelease();
    const previousTask = task.value;
    if (after) {
      if (!nextAfter || after !== nextAfter || loadingReleases || loadingStandings) return;
    } else {
      loadingReleases?.abort();
      loadingStandings?.abort();
      loadingStandings = undefined;
      resetResults();
      nextAfter = undefined;
      older.hidden = true;
      browse.hidden = true;
    }
    const controller = new AbortController();
    loadingReleases = controller;
    syncOlder();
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
        if (reply.response.status === 403) clear();
        message("board-message", apiError(reply, "Published releases are unavailable."), "error");
        return;
      }
      const data: ReleaseHistory = reply.data;
      nextAfter = data.next_after ?? undefined;
      if (after) {
        const existing = new Set(releases.map((entry) => entry.release_id));
        releases.push(...data.releases.filter((entry) => !existing.has(entry.release_id)));
      } else {
        releases = data.releases;
        // A selected immutable release may be beyond the newest page. Its standings
        // request checks access again while the ordinary history cursor stays intact.
        retainedRelease = nextAfter ? previousRelease : undefined;
      }
      if (releases.some((entry) => entry.release_id === retainedRelease?.release_id))
        retainedRelease = undefined;
      older.hidden = nextAfter === undefined;
      selectRelease(previousRelease?.release_id ?? "");
      if (!releases.length) {
        liveStandings.href = "#standings";
        task.replaceChildren();
        message("board-message", "No published releases are available.");
        return;
      }
      if (after) {
        message("board-message", "");
        browse.hidden = false;
        return;
      }
      selectTask(previousTask);
      browse.hidden = false;
      void loadStandings();
    } catch {
      if (!controller.signal.aborted)
        message(
          "board-message",
          "Published releases are unavailable. Refresh to try again.",
          "error",
        );
    } finally {
      if (loadingReleases === controller) loadingReleases = undefined;
      syncOlder();
    }
  }

  release.addEventListener("change", () => {
    loadingReleases?.abort();
    loadingReleases = undefined;
    result = "ranked";
    selectTask();
    void loadStandings();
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
    releases = [];
    retainedRelease = undefined;
    nextAfter = undefined;
    result = "ranked";
    browse.hidden = true;
    release.replaceChildren();
    task.replaceChildren();
    older.hidden = true;
    syncOlder();
    resetResults();
    liveStandings.href = "#standings";
    message("board-message", "");
  }

  function open(runId?: string) {
    if (runId) {
      window.location.hash = `#run/${runId}`;
      return;
    }
    if (standings) {
      if (loadingReleases) {
        loadingReleases.abort();
        loadingReleases = undefined;
        syncOlder();
        message("board-message", "");
      }
      render();
    } else void loadReleases();
  }

  return { open, clear };
}
