import type { components, createRangeClient } from "@ainigma/range-client";
import { setupBenchmark } from "./benchmark.ts";
import { setupComparison } from "./comparison.ts";
import { element, form, input, message, required } from "./dom.ts";
import { count, uuid } from "./format.ts";
import { releaseLabel } from "./history.ts";
import { apiError, type Read } from "./operations.ts";
import { scoreboardTable } from "./scoreboard-table.ts";
import {
  assignmentLabel,
  filterScoreboardRuns,
  scoreboardGroups,
  scoreboardResults,
  validateScoreboard,
  type ResultGroup,
  type ScoreboardRelease,
  type ScoreboardStandings,
} from "./scoreboard.ts";

type Client = ReturnType<typeof createRangeClient>;
type ReleaseHistory = components["schemas"]["ReleaseHistory"];

const states = {
  ranked: "Ranked",
  provisional: "Running",
  cancelled: "Cancelled",
} satisfies Record<ResultGroup, string>;

export function setupScoreboard(api: Client, read: Read) {
  const release = required("board-release", HTMLSelectElement);
  const task = required("board-task", HTMLSelectElement);
  const releaseId = input("release-id");
  const search = input("board-search");
  const filters = required("board-filters", HTMLDetailsElement);
  const narrow = window.matchMedia("(max-width: 62rem)");
  const visibility = required("board-visibility", HTMLDetailsElement);
  function setDisclosureLayout() {
    filters.open = visibility.open = !narrow.matches;
  }
  setDisclosureLayout();
  narrow.addEventListener("change", setDisclosureLayout);
  const order = required("board-order", HTMLSelectElement);
  const older = required("board-older", HTMLButtonElement);
  const refresh = required("board-refresh", HTMLButtonElement);
  const browse = element("board-browse");
  const results = element("board-results");
  const summary = element("board-summary");
  const benchmark = setupBenchmark(api, read);
  const comparison = setupComparison();
  let history: ReleaseHistory | undefined;
  let directRelease: ScoreboardRelease | undefined;
  let selection: string | undefined;
  let board: { release: ScoreboardRelease; standings: ScoreboardStandings } | undefined;
  let result: ResultGroup = "ranked";
  let loading: AbortController | undefined;

  const buttons = (Object.keys(states) as ResultGroup[]).map((state) => {
    const button = document.createElement("button");
    button.type = "button";
    button.addEventListener("click", () => {
      result = state;
      render();
    });
    element("board-states").append(button);
    return { state, button };
  });

  function render() {
    if (!board) return;
    const groups = scoreboardResults(board.standings, task.value);
    for (const { state, button } of buttons) {
      const { rows, releaseTotal, bounded } = groups[state];
      const lowerBound = task.value !== "" && bounded;
      const total = count(task.value ? rows.length : releaseTotal);
      button.setAttribute("aria-pressed", String(result === state));
      button.textContent = `${states[state]} (${total}${lowerBound ? "+" : ""})`;
      if (lowerBound) button.title = "More runs may be available for this assignment.";
      else button.removeAttribute("title");
    }
    const { rows, releaseTotal, bounded } = groups[result];
    const filterCount =
      Number(!!task.value) + Number(!!search.value.trim()) + Number(order.value !== "default");
    element("board-active-filters").textContent = filterCount ? `(${count(filterCount)})` : "";
    const visible = filterScoreboardRuns(rows, search.value, order.value);
    const assignments = scoreboardGroups(board.release, visible);
    const returnedNote = bounded
      ? ` The API returned a subset of ${count(releaseTotal)} ${states[result].toLowerCase()} runs in this release.`
      : "";
    summary.textContent =
      `Showing ${count(visible.length)}${visible.length < rows.length ? ` of ${count(rows.length)} returned` : ""} ` +
      `${visible.length === 1 && visible.length === rows.length ? "run" : "runs"}.${returnedNote}`;
    results.replaceChildren(
      ...assignments.map(({ task, runs }) => scoreboardTable(task, runs, result, benchmark.choice)),
    );
    if (!assignments.length) {
      const empty = document.createElement("p");
      empty.className = "board-empty";
      empty.textContent =
        rows.length || bounded
          ? "No returned runs match these filters."
          : `No ${states[result].toLowerCase()} runs for this selection.`;
      results.append(empty);
    }
  }

  function clearResults() {
    board = undefined;
    filters.hidden = browse.hidden = true;
    results.replaceChildren();
    summary.textContent = "";
    comparison.clear();
    benchmark.clear();
  }

  function syncControls() {
    const busy = loading !== undefined;
    refresh.setAttribute("aria-disabled", String(busy));
    older.setAttribute("aria-disabled", String(busy));
    older.hidden = !history?.next_after;
    release.disabled = release.options.length === 0;
  }

  function showReleases() {
    const releases = history?.releases ?? [];
    const entries = releases.map(
      (entry, index) => new Option(releaseLabel(entry, index === 0), entry.release_id),
    );
    if (directRelease && !releases.some((entry) => entry.release_id === directRelease?.release_id))
      entries.push(new Option(releaseLabel(directRelease), directRelease.release_id));
    if (entries.length && !entries.some((entry) => entry.value === selection))
      entries.unshift(new Option("Choose a release", ""));
    release.replaceChildren(...entries);
    release.value = selection ?? "";
    if (release.selectedIndex < 0 && entries[0]?.value === "") release.selectedIndex = 0;
    syncControls();
  }

  const loadPage = (signal: AbortSignal, query: { after?: string; release_id?: string } = {}) =>
    read((proof) => api.GET("/v1/releases", { ...proof, params: { query } }), signal);

  async function load(label: string, work: (signal: AbortSignal) => Promise<void>) {
    loading?.abort();
    const controller = new AbortController();
    loading = controller;
    syncControls();
    message("board-message", label);
    try {
      await work(controller.signal);
    } catch {
      if (!controller.signal.aborted)
        message("board-message", "Scoreboard data is unavailable. Refresh to try again.", "error");
    } finally {
      if (loading === controller) {
        loading = undefined;
        syncControls();
      }
    }
  }

  function loadBoard(id: string | undefined, reload = false) {
    if (selection !== id) {
      search.value = "";
      task.value = "";
      order.value = "default";
      result = "ranked";
    }
    selection = id;
    const previousTask = task.value;
    clearResults();
    if (reload) {
      history = undefined;
      directRelease = undefined;
      showReleases();
    }
    void load("Loading release results…", async (signal) => {
      if (!history) {
        const page = await loadPage(signal);
        if (!page || signal.aborted) return;
        if (!page.data) {
          message("board-message", apiError(page, "Published releases are unavailable."), "error");
          return;
        }
        history = page.data;
      }
      let current = id
        ? history.releases.find((entry) => entry.release_id === id)
        : history.releases[0];
      if (!current && id) {
        const reply = await loadPage(signal, { release_id: id });
        if (!reply || signal.aborted) return;
        current = reply.data?.releases.find((entry) => entry.release_id === id);
        directRelease = current;
        if (!current) {
          showReleases();
          const missing = "No published release with this ID is available.";
          message("board-message", reply.data ? missing : apiError(reply, missing), "error");
          return;
        }
      }
      if (!current) {
        showReleases();
        message("board-message", "No published releases are available.");
        return;
      }
      const release_id = current.release_id;
      selection = release_id;
      showReleases();
      const reply = await read(
        (proof) =>
          api.GET("/v1/standings/{release_id}", { ...proof, params: { path: { release_id } } }),
        signal,
      );
      if (!reply || signal.aborted) return;
      if (!reply.data) {
        if (
          directRelease?.release_id === release_id &&
          [403, 404].includes(reply.response.status)
        ) {
          directRelease = undefined;
          showReleases();
        }
        message(
          "board-message",
          apiError(reply, "No standings are available for this release."),
          "error",
        );
        return;
      }
      validateScoreboard(current, reply.data);
      board = { release: current, standings: reply.data };
      task.replaceChildren(
        new Option("All assignments", ""),
        ...current.tasks.map(
          (assignment) => new Option(assignmentLabel(assignment), assignment.task_id),
        ),
      );
      if (current.tasks.some((assignment) => assignment.task_id === previousTask))
        task.value = previousTask;
      comparison.show(current, reply.data.runs);
      try {
        render();
      } catch (error) {
        clearResults();
        throw error;
      }
      filters.hidden = browse.hidden = false;
      message("board-message", "");
    });
  }

  function open(runId?: string) {
    if (runId) {
      window.location.replace(`#run/${runId}`);
      return;
    }
    loadBoard(selection, true);
  }

  function openRelease(id?: string) {
    releaseId.value = id ?? "";
    if (!id) open();
    else loadBoard(id, true);
  }

  function chooseRelease(id: string) {
    const hash = `#standings/${id}`;
    if (window.location.hash === hash) loadBoard(id);
    else window.location.hash = hash;
  }

  release.addEventListener("change", () => {
    if (release.value) chooseRelease(release.value);
  });
  task.addEventListener("change", render);
  search.addEventListener("input", render);
  order.addEventListener("change", render);
  older.addEventListener("click", () => {
    const after = history?.next_after;
    if (!after || loading) return;
    const restoreFocus = document.activeElement === older;
    let appended = false;
    void load("Loading older releases…", async (signal) => {
      const page = await loadPage(signal, { after });
      if (signal.aborted || !history) return;
      if (!page) {
        message("board-message", "");
        return;
      }
      if (!page.data) {
        message("board-message", apiError(page, "Older releases are unavailable."), "error");
        return;
      }
      const known = new Set(history.releases.map((entry) => entry.release_id));
      history.releases.push(...page.data.releases.filter((entry) => !known.has(entry.release_id)));
      history.next_after = page.data.next_after;
      showReleases();
      appended = true;
      message("board-message", "Older releases are available in the release selector.");
    }).then(() => {
      if (
        appended &&
        restoreFocus &&
        (document.activeElement === older || document.activeElement === document.body)
      )
        release.focus();
    });
  });
  refresh.addEventListener("click", () => {
    if (!loading) loadBoard(selection, true);
  });
  releaseId.addEventListener("input", () => releaseId.setCustomValidity(""));
  form("find-standings").addEventListener("submit", (event) => {
    event.preventDefault();
    const id = releaseId.value.trim().toLowerCase();
    if (!uuid.test(id)) {
      releaseId.setCustomValidity("Enter a valid release UUID.");
      releaseId.reportValidity();
      return;
    }
    chooseRelease(id);
  });

  function clear() {
    loading?.abort();
    loading = undefined;
    history = directRelease = selection = undefined;
    result = "ranked";
    task.replaceChildren();
    element("board-active-filters").textContent = "";
    setDisclosureLayout();
    search.value = "";
    order.value = "default";
    releaseId.setCustomValidity("");
    form("find-standings").reset();
    required("board-release-lookup", HTMLDetailsElement).open = false;
    clearResults();
    showReleases();
    message("board-message", "");
  }

  return { open, openRelease, clear };
}
