import { ingressDescription } from "./ingress.ts";
import type { components, createRangeClient } from "@ainigma/range-client";
import { element, message, required, routeLink } from "./dom.ts";
import {
  deploymentResourceLimits,
  effectiveTaskLimitDetails,
} from "./evaluation-resource-limits.ts";
import { count, limitTime } from "./format.ts";
import { releaseLabel } from "./history.ts";
import type { Read } from "./operations.ts";

type Release = components["schemas"]["ReleaseRevision"];
type VersionedTask = Release["tasks"][number];
type Evaluation = components["schemas"]["EvaluationDetail"];

// The API schedules in request order. Keep the sequence from the historical
// trials, even when it differs from the release manifest's order.
export function orderedTasks(tasks: VersionedTask[], selected?: Set<string>) {
  if (!selected?.size) return tasks;
  const remaining = new Map(tasks.map((task) => [task.task_id, task]));
  const ordered: VersionedTask[] = [];
  for (const id of selected) {
    const task = remaining.get(id);
    if (!task) return undefined;
    ordered.push(task);
    remaining.delete(id);
  }
  return [...ordered, ...remaining.values()];
}

export function setupEvaluationTargets(
  api: ReturnType<typeof createRangeClient>,
  read: Read,
  changed: () => void,
) {
  const release = required("evaluation-release", HTMLSelectElement);
  const more = required("evaluation-more-releases", HTMLButtonElement);
  const challenges = element("evaluation-challenges");
  const tasks = element("evaluation-tasks");
  const resourceDefaults = element("evaluation-resource-defaults");
  const runnerDefaults = element("evaluation-runner-defaults");
  const sandboxCeilings = element("evaluation-sandbox-ceilings");
  const toggleTasks = required("evaluation-toggle-tasks", HTMLButtonElement);
  const releases = new Map<string, Release>();
  const limitRows = new Map<VersionedTask, HTMLElement>();
  let execution: components["schemas"]["ExecutionPolicy"] | undefined;
  let loading: AbortController | undefined;
  let next: string | null = null;
  // Keep the requested benchmark across aborted reads and transient errors.
  // An empty select during a retry must never imply "use the latest release".
  let pending: { id: string; taskIds: Set<string> } | undefined;

  function selected() {
    return releases.get(release.value);
  }

  function selectedTasks() {
    return Array.from(
      tasks.querySelectorAll<HTMLInputElement>("input:checked"),
      (choice) => choice.value,
    );
  }

  function showTaskLimits() {
    for (const [task, row] of limitRows) {
      row.replaceChildren(
        ...effectiveTaskLimitDetails(task, execution).map((text) => {
          const detail = document.createElement("span");
          detail.className = "evaluation-task-meta";
          detail.textContent = text;
          return detail;
        }),
      );
    }
  }

  function setExecutionPolicy(next: typeof execution) {
    execution = next;
    resourceDefaults.hidden = !next;
    const defaults = next && deploymentResourceLimits(next);
    runnerDefaults.textContent = defaults
      ? "Defaults for each harness and proxy container · " + defaults.runner
      : "";
    sandboxCeilings.textContent = defaults
      ? "Range ceilings for each challenge sandbox · " + defaults.sandbox
      : "";
    showTaskLimits();
  }

  function show(taskIds?: Set<string>) {
    const current = selected();
    tasks.replaceChildren();
    limitRows.clear();
    challenges.hidden = !current;
    if (!current) return;
    element("evaluation-release-limits").textContent =
      "Ticket lifetime up to " + limitTime(current.ticket_ttl_seconds);
    const ordered = orderedTasks(current.tasks, taskIds);
    if (!ordered) {
      release.value = "";
      challenges.hidden = true;
      return;
    }
    for (const task of ordered) {
      const row = document.createElement("li");
      const label = document.createElement("label");
      const choice = document.createElement("input");
      choice.type = "checkbox";
      choice.value = task.task_id;
      choice.checked = taskIds ? taskIds.has(task.task_id) : current.tasks.length === 1;
      const text = document.createElement("span");
      text.textContent = task.task_key;
      const metadata = document.createElement("span");
      metadata.className = "evaluation-task-meta";
      metadata.textContent = task.version + " · " + count(task.points) + " pts";
      const ingress = document.createElement("span");
      ingress.className = "evaluation-task-meta";
      ingress.textContent = "Ingress · " + ingressDescription(task);
      text.append(metadata, ingress);
      if (task.runner_limits || task.sandbox_limits) {
        const limits = document.createElement("span");
        limitRows.set(task, limits);
        text.append(limits);
      }
      label.append(choice, text);
      row.append(label);
      tasks.append(row);
    }
    showTaskLimits();
  }

  function store(item: Release, latest = false) {
    if (!releases.has(item.release_id))
      release.add(new Option(releaseLabel(item, latest), item.release_id));
    releases.set(item.release_id, item);
  }

  async function load(options: { after?: string; copy?: Evaluation } = {}) {
    if (loading) return;
    const { after, copy } = options;
    if (copy) {
      pending = {
        id: copy.release_id,
        taskIds: new Set(copy.trials.map((trial) => trial.task_id)),
      };
    } else if (!after && !pending && release.value) {
      pending = { id: release.value, taskIds: new Set(selectedTasks()) };
    }
    const { id, taskIds } = pending ?? { id: "", taskIds: new Set<string>() };
    const controller = new AbortController();
    loading = controller;
    changed();
    message("evaluation-release-message", "Loading releases…");
    const page = (query: { after?: string; release_id?: string }) =>
      read((proof) => api.GET("/v1/releases", { ...proof, params: { query } }), controller.signal);
    try {
      const reply = await page(after ? { after } : {});
      if (!reply || controller.signal.aborted) return;
      if (!reply.data) throw new Error("Release list unavailable");
      let pinned: Release | undefined;
      if (!after && id && !reply.data.releases.some((item) => item.release_id === id)) {
        const previous = await page({ release_id: id });
        if (!previous || controller.signal.aborted) return;
        if (!previous.data) throw new Error("Release unavailable");
        pinned = previous.data.releases.find((item) => item.release_id === id);
      }
      if (!after) {
        releases.clear();
        release.replaceChildren();
      }
      for (const [index, item] of reply.data.releases.entries()) store(item, !after && index === 0);
      if (pinned) store(pinned);
      next = reply.data.next_after;
      message("evaluation-release-message", "");
      if (after) return;
      if (id) release.value = id;
      show(id ? taskIds : undefined);
      if (id && !selected()) {
        release.add(new Option("Choose a release", ""), 0);
        release.value = "";
        message(
          "evaluation-release-message",
          "The previous release or challenge is unavailable. Choose a release to continue.",
          "error",
        );
      } else if (selected()) {
        pending = undefined;
      } else if (!releases.size) {
        release.replaceChildren(new Option("No published releases", ""));
        element("evaluation-release-message").append(
          routeLink("#publish", "Publish a release"),
          " to choose challenges.",
        );
      }
    } catch {
      if (!controller.signal.aborted) {
        if (!after) {
          next = null;
          releases.clear();
          release.replaceChildren();
          show();
        }
        message(
          "evaluation-release-message",
          "Releases could not be loaded. Refresh options to retry.",
          "error",
        );
      }
    } finally {
      if (loading === controller) {
        loading = undefined;
        changed();
      }
    }
  }

  function sync(selectedCount: number) {
    const total = selected()?.tasks.length ?? 0;
    element("evaluation-task-count").textContent =
      `${count(selectedCount)} of ${count(total)} selected`;
    toggleTasks.textContent = selectedCount === total ? "Clear selection" : "Select all";
    release.disabled = !!loading || !releases.size;
    more.hidden = !next;
    more.disabled = !!loading;
  }

  function clear(reset: boolean) {
    loading?.abort();
    loading = undefined;
    message("evaluation-release-message", "");
    if (!reset) return;
    next = null;
    pending = undefined;
    releases.clear();
    release.replaceChildren();
    show();
  }

  release.addEventListener("change", () => {
    pending = undefined;
    message("evaluation-release-message", "");
    show();
    changed();
  });
  more.addEventListener("click", () => {
    if (next) void load({ after: next });
  });
  toggleTasks.addEventListener("click", () => {
    const choices = tasks.querySelectorAll<HTMLInputElement>("input");
    const checked = selectedTasks().length !== choices.length;
    for (const choice of choices) choice.checked = checked;
    changed();
  });
  tasks.addEventListener("change", changed);

  return {
    load,
    clear,
    selected,
    selectedTasks,
    setExecutionPolicy,
    sync,
    get loading() {
      return !!loading;
    },
  };
}
