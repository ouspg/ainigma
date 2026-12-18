import type { components, createRangeClient } from "@ainigma/range-client";
import type { Draft } from "./chat-draft.ts";
import { controls, element, form, input, message, required, routeLink } from "./dom.ts";
import {
  configurationDescription,
  maxConfigurations,
  maxIterationLimit,
  maxRepetitions,
  maxTrials,
  plannedConfigurations,
  sameConfiguration,
  snapshotConfiguration,
  trialCount,
  type Configuration,
} from "./evaluation-plan.ts";
import { count, limitTime } from "./format.ts";
import { releaseLabel } from "./history.ts";
import { apiError, type Read } from "./operations.ts";

type Client = ReturnType<typeof createRangeClient>;
type Release = components["schemas"]["ReleaseRevision"];
type VersionedTask = Release["tasks"][number];
type Request = components["schemas"]["EvaluationRequest"];

export function ingressLimitSummary(task: VersionedTask): string[] {
  if (task.rate_limit_enabled === false) return ["Rate limits disabled"];
  const limits: string[] = [];
  if (task.max_concurrent_sessions !== null)
    limits.push(
      count(task.max_concurrent_sessions) +
        (task.max_concurrent_sessions === 1 ? " concurrent session" : " concurrent sessions"),
    );
  if (task.bucket_capacity !== null) limits.push(count(task.bucket_capacity) + " burst requests");
  if (task.refill_tokens !== null && task.refill_period_seconds !== null)
    limits.push(
      count(task.refill_tokens) + " requests per " + limitTime(task.refill_period_seconds),
    );
  if (task.rolling_hour_limit !== null)
    limits.push(count(task.rolling_hour_limit) + " requests per hour");
  return limits;
}

export function setupEvaluationDraft(api: Client, read: Read, getDraft: () => Draft | undefined) {
  const fields = controls("evaluation-start");
  const release = required("evaluation-release", HTMLSelectElement);
  const agent = required("evaluation-agent", HTMLSelectElement);
  const challenges = element("evaluation-challenges");
  const tasks = element("evaluation-tasks");
  const toggleTasks = required("evaluation-toggle-tasks", HTMLButtonElement);
  const timeout = input("evaluation-timeout");
  const repetitions = input("evaluation-repetitions");
  const iterationLimit = input("evaluation-iteration-limit");
  const showTimeRemaining = input("evaluation-show-time-remaining");
  const showStageCount = input("evaluation-show-stage-count");
  const add = required("evaluation-add", HTMLButtonElement);
  const submit = required("evaluation-submit", HTMLButtonElement);
  const refresh = required("evaluation-options-refresh", HTMLButtonElement);
  const moreReleases = required("evaluation-more-releases", HTMLButtonElement);
  const moreAgents = required("evaluation-more-agents", HTMLButtonElement);
  const preview = element("evaluation-plan-preview");
  const configurationList = element("evaluation-configurations");
  const releases = new Map<string, Release>();
  const configurations: Configuration[] = [];
  let releaseLoad: AbortController | undefined;
  let agentLoad: AbortController | undefined;
  let timeoutWasEdited = false;
  let busy = false;

  function selectedTasks() {
    return Array.from(
      tasks.querySelectorAll<HTMLInputElement>("input:checked"),
      (choice) => choice.value,
    );
  }

  function plan() {
    const currentRelease = releases.get(release.value);
    const maxTimeout = currentRelease?.duration_seconds ?? 0;
    const settings = getDraft()?.settings;
    const rawIterationLimit = iterationLimit.value.trim();
    const iterationLimitValue = rawIterationLimit === "" ? undefined : Number(rawIterationLimit);
    const current = snapshotConfiguration(
      settings,
      repetitions.valueAsNumber,
      timeout.valueAsNumber,
      maxTimeout,
      iterationLimitValue,
      showTimeRemaining.checked,
      showStageCount.checked,
    );
    const planned = plannedConfigurations(configurations, current);
    const taskIds = selectedTasks();
    const total = trialCount(taskIds.length, planned);
    return {
      currentRelease,
      maxTimeout,
      settings,
      current,
      planned,
      taskIds,
      total,
      iterationLimitInvalid:
        rawIterationLimit !== "" &&
        (iterationLimitValue === undefined ||
          !Number.isInteger(iterationLimitValue) ||
          iterationLimitValue < 1 ||
          iterationLimitValue > maxIterationLimit),
    };
  }

  function planIssue({
    currentRelease,
    planned,
    taskIds,
    total,
    maxTimeout,
    settings,
    iterationLimitInvalid,
  }: ReturnType<typeof plan>) {
    if (!currentRelease) return "Choose a published release.";
    if (!taskIds.length) return "Select at least one challenge.";
    if (!agent.value) return "Choose an enabled agent.";
    if (!planned.length) {
      if (!settings?.model || !settings.harness) return "Choose a model and harness.";
      if (!settings.tool_calling) return "Choose a tool calling mode.";
      if (!settings.tools?.length) return "Choose at least one harness tool.";
      if (!repetitions.validity.valid)
        return "Enter 1 to " + maxRepetitions + " whole repetitions per challenge.";
      if (iterationLimitInvalid)
        return (
          "Enter a whole iteration limit from 1 to " +
          count(maxIterationLimit) +
          ", or leave it empty."
        );
      return "Enter a whole number of seconds within the release’s timeout limit.";
    }
    const catalog = getDraft();
    if (!catalog) return "Waiting for the model catalog.";
    if (planned.some((item) => !catalog.supports(item)))
      return "A saved model, harness, thinking level, tool calling mode or harness tool is unavailable. Reconnect the provider or remove that configuration.";
    if (planned.some((item) => item.timeout_seconds > maxTimeout))
      return "Remove configurations that exceed this release’s timeout limit and add them with a shorter timeout.";
    if (total > maxTrials)
      return (
        "Reduce the number of challenges or repetitions to stay within the " +
        maxTrials +
        "-trial limit."
      );
    return "";
  }

  function selectionChanged() {
    const proposed = plan();
    const { current } = proposed;
    const duplicate = current && configurations.some((item) => sameConfiguration(item, current));
    const maxed = configurations.length >= maxConfigurations;

    fields.disabled = busy;
    refresh.disabled = busy || !!releaseLoad || !!agentLoad;
    release.disabled = !!releaseLoad || !releases.size;
    agent.disabled = !!agentLoad || agent.options.length <= 1;
    timeout.disabled = !proposed.currentRelease;
    moreReleases.disabled = !!releaseLoad;
    moreAgents.disabled = !!agentLoad;
    add.disabled = !proposed.current || !!duplicate || maxed;
    const taskNumber = proposed.currentRelease?.tasks.length ?? 0;
    toggleTasks.textContent =
      proposed.taskIds.length === taskNumber ? "Clear selection" : "Select all";

    element("evaluation-configuration-hint").textContent = maxed
      ? "This plan includes the maximum of " + maxConfigurations + " configurations."
      : duplicate
        ? "The current settings are already in the plan."
        : configurations.length
          ? "Only configurations in the plan will run. Add the current settings to include them."
          : "Start with the current settings or add configurations to compare.";
    const currentPreview = element("evaluation-current-preview");
    currentPreview.textContent =
      current && !configurations.length
        ? current.model + " · " + configurationDescription(current)
        : "";

    const issue = planIssue(proposed);
    element("evaluation-plan-message").textContent = issue;
    element("evaluation-total").textContent =
      count(proposed.total) + (proposed.total === 1 ? " trial" : " trials") + " planned";
    submit.disabled = !!issue || !!releaseLoad || !!agentLoad;
  }

  function showConfigurations() {
    configurationList.replaceChildren();
    for (const [index, item] of configurations.entries()) {
      const row = document.createElement("li");
      const content = document.createElement("div");
      const name = document.createElement("strong");
      name.className = "evaluation-engine";
      name.textContent = item.model;
      const metadata = document.createElement("p");
      metadata.className = "hint evaluation-engine";
      metadata.textContent = configurationDescription(item);
      content.append(name, metadata);
      const remove = document.createElement("button");
      remove.type = "button";
      remove.className = "button secondary compact";
      remove.textContent = "Remove";
      remove.setAttribute("aria-label", "Remove configuration " + (index + 1) + ", " + item.model);
      remove.addEventListener("click", () => {
        if (busy) return;
        configurations.splice(index, 1);
        showConfigurations();
        selectionChanged();
        const next =
          configurationList.querySelectorAll("button")[Math.min(index, configurations.length - 1)];
        if (next) next.focus();
        else if (!add.disabled) add.focus();
        else timeout.focus();
      });
      row.append(content, remove);
      configurationList.append(row);
    }
    preview.hidden = configurations.length === 0;
  }

  function showRelease(next: Release | undefined) {
    tasks.replaceChildren();
    challenges.hidden = !next;
    timeout.max = String(next?.duration_seconds ?? 0);
    if (!next) {
      element("evaluation-timeout-limit").textContent = "";
      element("evaluation-release-limits").textContent = "";
      selectionChanged();
      return;
    }
    if (!timeoutWasEdited) timeout.value = String(next.duration_seconds);
    element("evaluation-timeout-limit").textContent =
      "Up to " + limitTime(next.duration_seconds) + " for this release.";
    element("evaluation-release-limits").textContent =
      "Pinned release · Ticket up to " + limitTime(next.ticket_ttl_seconds);
    for (const task of next.tasks) {
      const row = document.createElement("li");
      const label = document.createElement("label");
      const choice = document.createElement("input");
      choice.type = "checkbox";
      choice.value = task.task_id;
      choice.checked = next.tasks.length === 1;
      const text = document.createElement("span");
      text.textContent = task.task_key;
      const metadata = document.createElement("span");
      metadata.className = "evaluation-task-meta";
      metadata.dataset["rateLimit"] = task.rate_limit_enabled === false ? "disabled" : "enabled";
      const limits = [task.version, count(task.points) + " pts", ...ingressLimitSummary(task)];
      metadata.textContent = limits.join(" · ");
      text.append(metadata);
      label.append(choice, text);
      row.append(label);
      tasks.append(row);
    }
    selectionChanged();
  }

  async function loadReleases(after?: string) {
    if (releaseLoad) return;
    const controller = new AbortController();
    releaseLoad = controller;
    const previous = releases.get(release.value);
    selectionChanged();
    message("evaluation-release-message", "Loading releases…");
    try {
      const reply = await read(
        (proof) => api.GET("/v1/releases", { ...proof, params: { query: after ? { after } : {} } }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted) return;
      if (!reply.data) {
        message("evaluation-release-message", apiError(reply, "No releases are visible."), "error");
        return;
      }
      if (!after) {
        releases.clear();
        release.replaceChildren();
      }
      for (const [index, item] of reply.data.releases.entries()) {
        if (!releases.has(item.release_id))
          release.add(new Option(releaseLabel(item, !after && index === 0), item.release_id));
        releases.set(item.release_id, item);
      }
      // Keep a release selected from an older page pinned when refreshing the latest page.
      if (previous && !releases.has(previous.release_id)) {
        releases.set(previous.release_id, previous);
        release.add(new Option(releaseLabel(previous), previous.release_id));
      }
      if (previous) release.value = previous.release_id;
      else showRelease(releases.get(release.value));
      const next = reply.data.next_after;
      moreReleases.hidden = !next;
      moreReleases.onclick = () => {
        if (next) void loadReleases(next);
      };
      message("evaluation-release-message", "");
      if (!releases.size) {
        release.replaceChildren(new Option("No published releases", ""));
        element("evaluation-release-message").append(
          routeLink("#publish", "Publish a release"),
          " to choose challenges.",
        );
      }
    } catch {
      if (!controller.signal.aborted)
        message(
          "evaluation-release-message",
          "Releases could not be loaded. Refresh options to retry.",
          "error",
        );
    } finally {
      if (releaseLoad === controller) {
        releaseLoad = undefined;
        selectionChanged();
      }
    }
  }

  async function loadAgents(after?: string) {
    if (agentLoad) return;
    const controller = new AbortController();
    agentLoad = controller;
    const previous = agent.value;
    selectionChanged();
    message("evaluation-agent-message", "Loading agents…");
    try {
      const reply = await read(
        (proof) => api.GET("/v1/agents", { ...proof, params: { query: after ? { after } : {} } }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted) return;
      if (!reply.data) {
        message(
          "evaluation-agent-message",
          apiError(reply, "No enabled agents are visible."),
          "error",
        );
        return;
      }
      if (!after) agent.replaceChildren(new Option("Choose an agent", ""));
      for (const item of reply.data.agents)
        if (item.enabled) agent.add(new Option(item.name, item.agent_id));
      if (Array.from(agent.options).some((item) => item.value === previous)) agent.value = previous;
      const next = reply.data.next_after;
      moreAgents.hidden = !next;
      moreAgents.onclick = () => {
        if (next) void loadAgents(next);
      };
      const empty = agent.options.length === 1 && !next;
      message("evaluation-agent-message", "");
      if (empty) {
        agent.replaceChildren(new Option("No enabled agents", ""));
        element("evaluation-agent-message").append(
          routeLink("#agents", "Register an agent"),
          " to receive trials.",
        );
      }
    } catch {
      if (!controller.signal.aborted)
        message(
          "evaluation-agent-message",
          "Agents could not be loaded. Refresh options to retry.",
          "error",
        );
    } finally {
      if (agentLoad === controller) {
        agentLoad = undefined;
        selectionChanged();
      }
    }
  }

  function open() {
    selectionChanged();
    if (!releases.size) void loadReleases();
    if (agent.options.length <= 1) void loadAgents();
  }

  function clear(reset = false) {
    if (releaseLoad) message("evaluation-release-message", "");
    if (agentLoad) message("evaluation-agent-message", "");
    releaseLoad?.abort();
    releaseLoad = undefined;
    agentLoad?.abort();
    agentLoad = undefined;
    if (reset) {
      busy = false;
      timeoutWasEdited = false;
      configurations.length = 0;
      releases.clear();
      form("evaluation-start").reset();
      release.replaceChildren();
      agent.replaceChildren();
      timeout.value = "";
      message("evaluation-release-message", "");
      message("evaluation-agent-message", "");
      moreReleases.hidden = moreAgents.hidden = true;
      showConfigurations();
      showRelease(undefined);
    }
    selectionChanged();
  }

  function request(): Omit<Request, "request_id"> | undefined {
    const proposed = plan();
    if (busy || releaseLoad || agentLoad || planIssue(proposed)) return undefined;
    return {
      release_id: release.value,
      agent_id: agent.value,
      task_ids: proposed.taskIds,
      configurations: proposed.planned.slice(),
    };
  }

  function setBusy(value: boolean) {
    busy = value;
    selectionChanged();
  }

  refresh.addEventListener("click", () => {
    void loadReleases();
    void loadAgents();
  });
  release.addEventListener("change", () => showRelease(releases.get(release.value)));
  toggleTasks.addEventListener("click", () => {
    const choices = tasks.querySelectorAll<HTMLInputElement>("input");
    const checked = selectedTasks().length !== choices.length;
    for (const choice of choices) choice.checked = checked;
    selectionChanged();
  });
  tasks.addEventListener("change", selectionChanged);
  agent.addEventListener("change", selectionChanged);
  timeout.addEventListener("input", () => {
    timeoutWasEdited = true;
    selectionChanged();
  });
  repetitions.addEventListener("input", selectionChanged);
  iterationLimit.addEventListener("input", selectionChanged);
  showTimeRemaining.addEventListener("change", selectionChanged);
  showStageCount.addEventListener("change", selectionChanged);
  add.addEventListener("click", () => {
    const current = plan().current;
    if (
      busy ||
      !current ||
      configurations.length >= maxConfigurations ||
      configurations.some((item) => sameConfiguration(item, current))
    )
      return;
    configurations.push(current);
    showConfigurations();
    selectionChanged();
    configurationList.querySelector<HTMLButtonElement>("li:last-child button")?.focus();
  });

  repetitions.max = String(maxRepetitions);
  return { open, clear, request, setBusy, selectionChanged };
}
