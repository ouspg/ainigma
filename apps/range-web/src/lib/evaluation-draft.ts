import type { components, createRangeClient } from "@ainigma/range-client";
import type { Draft } from "./chat-draft.ts";
import { controls, element, form, input, message, required, routeLink } from "./dom.ts";
import {
  configurationDescription,
  configurationPolicyIssue,
  evaluationTrialCapacity,
  parallelismPolicyIssue,
  plannedConfigurations,
  sameConfiguration,
  snapshotConfiguration,
  trialCount,
  type Configuration,
  type EvaluationPolicy,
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
  const parallelChallenges = input("evaluation-parallel-challenges");
  const parallelRepetitions = input("evaluation-parallel-repetitions");
  const parallelFields = [parallelChallenges, parallelRepetitions] as const;
  const showTimeRemaining = input("evaluation-show-time-remaining");
  const showStageCount = input("evaluation-show-stage-count");
  const add = required("evaluation-add", HTMLButtonElement);
  const submit = required("evaluation-submit", HTMLButtonElement);
  const refresh = required("evaluation-options-refresh", HTMLButtonElement);
  const moreReleases = required("evaluation-more-releases", HTMLButtonElement);
  const moreAgents = required("evaluation-more-agents", HTMLButtonElement);
  const preview = element("evaluation-plan-preview");
  const configurationList = element("evaluation-configurations");
  const parallelLimit = element("evaluation-parallel-limit");
  const parallelHint = element("evaluation-parallel-hint");
  const parallelMessage = element("evaluation-parallel-message");
  const releases = new Map<string, Release>();
  const configurations: Configuration[] = [];
  let policy: EvaluationPolicy | undefined;
  let policyLoad: AbortController | undefined;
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
    const iterationLimitValue =
      iterationLimit.value || iterationLimit.validity.badInput
        ? iterationLimit.valueAsNumber
        : undefined;
    const current =
      policy &&
      snapshotConfiguration(
        settings,
        policy,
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
    const parallelism = {
      max_parallel_challenges: parallelChallenges.valueAsNumber,
      max_parallel_repetitions: parallelRepetitions.valueAsNumber,
    };
    return {
      currentRelease,
      maxTimeout,
      settings,
      current,
      planned,
      taskIds,
      total,
      iterationLimitValue,
      parallelism,
      parallelismIssue: policy
        ? parallelismPolicyIssue(
            policy,
            parallelism.max_parallel_challenges,
            parallelism.max_parallel_repetitions,
          )
        : "",
    };
  }

  function planIssue(
    policy: EvaluationPolicy,
    {
      currentRelease,
      planned,
      taskIds,
      total,
      maxTimeout,
      settings,
      iterationLimitValue,
    }: ReturnType<typeof plan>,
  ) {
    if (!currentRelease) return "Choose a published release.";
    if (!taskIds.length) return "Select at least one challenge.";
    if (taskIds.length > policy.max_tasks)
      return `Select up to ${count(policy.max_tasks)} challenges.`;
    if (!agent.value) return "Choose an enabled agent.";
    if (!planned.length) {
      if (!settings?.model || !settings.harness) return "Choose a model and harness.";
      if (!settings.tool_calling) return "Choose a tool calling mode.";
      if (!settings.tools?.length) return "Choose at least one harness tool.";
      return (
        configurationPolicyIssue(policy, repetitions.valueAsNumber, iterationLimitValue) ||
        "Enter a whole number of seconds within the release’s timeout limit."
      );
    }
    if (planned.length > policy.max_configurations)
      return `Reduce the plan to ${count(policy.max_configurations)} configurations.`;
    const catalog = getDraft();
    if (!catalog) return "Waiting for the model catalog.";
    if (planned.some((item) => !catalog.supports(item)))
      return "A saved model, harness, thinking level, tool calling mode or harness tool is unavailable. Reconnect the provider or remove that configuration.";
    if (planned.some((item) => item.timeout_seconds > maxTimeout))
      return "Remove configurations that exceed this release’s timeout limit and add them with a shorter timeout.";
    if (
      planned.some((item) =>
        configurationPolicyIssue(policy, item.repetitions, item.iteration_limit),
      )
    )
      return "Remove configurations that exceed the current repetition or iteration limit and add them with lower values.";
    if (total > policy.max_trials)
      return `Reduce the number of challenges or repetitions to stay within the ${count(policy.max_trials)}-trial limit.`;
    return "";
  }

  function updateParallelismControls(issue: string) {
    const capacity = policy && evaluationTrialCapacity(policy);
    for (const field of parallelFields) {
      const peer = field === parallelChallenges ? parallelRepetitions : parallelChallenges;
      const limit = peer.valueAsNumber;
      field.max =
        capacity === undefined
          ? ""
          : String(
              Number.isSafeInteger(limit) && limit >= 1 && limit <= capacity
                ? Math.floor(capacity / limit)
                : capacity,
            );
      field.ariaInvalid = field.willValidate && !field.validity.valid ? "true" : null;
    }
    if (parallelMessage.textContent !== issue) parallelMessage.textContent = issue;
  }

  function selectionChanged() {
    const proposed = plan();
    const { current } = proposed;
    const duplicate = current && configurations.some((item) => sameConfiguration(item, current));
    const maxConfigurations = policy?.max_configurations;
    const maxed = maxConfigurations !== undefined && configurations.length >= maxConfigurations;

    fields.disabled = busy;
    refresh.disabled = busy || !!policyLoad || !!releaseLoad || !!agentLoad;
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
      ? `The limit is ${count(maxConfigurations)} configurations per evaluation.`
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

    updateParallelismControls(proposed.parallelismIssue);
    const issue = policy ? planIssue(policy, proposed) : "";
    element("evaluation-plan-message").textContent = issue;
    element("evaluation-total").textContent =
      count(proposed.total) + (proposed.total === 1 ? " trial" : " trials") + " planned";
    submit.disabled =
      !policy || !!issue || !!proposed.parallelismIssue || !!releaseLoad || !!agentLoad;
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

  function setPolicy(next: EvaluationPolicy | undefined) {
    policy = next;
    repetitions.max = next ? String(next.max_repetitions) : "";
    iterationLimit.max = next ? String(next.max_iteration_limit) : "";
    repetitions.disabled = iterationLimit.disabled = !next;
    const capacity = next && evaluationTrialCapacity(next);
    for (const field of parallelFields) {
      field.disabled = capacity === undefined;
      field.readOnly = capacity === 1;
      if (field.readOnly) field.value = "1";
    }
    if (!next || capacity === undefined) {
      parallelLimit.textContent = "";
      parallelHint.textContent = "";
      return;
    }
    const runnerCapacity =
      next.runner_slots === 1
        ? "1 runner slot configured."
        : `${count(next.runner_slots)} runner slots configured.`;
    const agentCapacity =
      capacity < next.runner_slots
        ? ` This agent can run ${count(capacity)} ${capacity === 1 ? "trial" : "trials"} at a time.`
        : "";
    parallelLimit.textContent =
      runnerCapacity +
      agentCapacity +
      (capacity === 1
        ? " Both limits are fixed at 1."
        : ` Parallel challenges × parallel repetitions must be ${count(capacity)} or less.`);
    parallelHint.textContent =
      capacity === 1
        ? "You can select multiple challenges and repetitions. They run one at a time."
        : "The runner starts distinct challenges first, then fills free slots with repetitions. Each challenge runs one configuration at a time. Evaluations share runner slots and agent capacity.";
  }

  async function loadPolicy() {
    if (policyLoad) return;
    const controller = new AbortController();
    policyLoad = controller;
    setPolicy(undefined);
    selectionChanged();
    message("evaluation-policy-message", "Loading evaluation limits…");
    try {
      const reply = await read(
        (proof) => api.GET("/v1/evaluations/policy", proof),
        controller.signal,
      );
      if (controller.signal.aborted) return;
      if (!reply?.data || evaluationTrialCapacity(reply.data) === undefined)
        throw new Error("Evaluation policy is unavailable");
      setPolicy(reply.data);
      message("evaluation-policy-message", "");
    } catch {
      if (!controller.signal.aborted)
        message(
          "evaluation-policy-message",
          "Evaluation limits could not be loaded. Refresh options to retry.",
          "error",
        );
    } finally {
      if (policyLoad === controller) {
        policyLoad = undefined;
        selectionChanged();
      }
    }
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
    void loadPolicy();
    if (!releases.size) void loadReleases();
    if (agent.options.length <= 1) void loadAgents();
  }

  function clear(reset = false) {
    if (releaseLoad) message("evaluation-release-message", "");
    if (agentLoad) message("evaluation-agent-message", "");
    policyLoad?.abort();
    policyLoad = undefined;
    setPolicy(undefined);
    message("evaluation-policy-message", "");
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
    if (busy || !policy || releaseLoad || agentLoad) return undefined;
    const proposed = plan();
    if (proposed.parallelismIssue || planIssue(policy, proposed)) return undefined;
    return {
      release_id: release.value,
      agent_id: agent.value,
      task_ids: proposed.taskIds,
      configurations: proposed.planned.slice(),
      ...proposed.parallelism,
    };
  }

  function setBusy(value: boolean) {
    busy = value;
    selectionChanged();
  }

  refresh.addEventListener("click", () => {
    void loadPolicy();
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
  for (const field of parallelFields) field.addEventListener("input", selectionChanged);
  showTimeRemaining.addEventListener("change", selectionChanged);
  showStageCount.addEventListener("change", selectionChanged);
  add.addEventListener("click", () => {
    const current = plan().current;
    if (
      busy ||
      !policy ||
      !current ||
      configurations.length >= policy.max_configurations ||
      configurations.some((item) => sameConfiguration(item, current))
    )
      return;
    configurations.push(current);
    showConfigurations();
    selectionChanged();
    configurationList.querySelector<HTMLButtonElement>("li:last-child button")?.focus();
  });

  return { open, clear, request, setBusy, selectionChanged };
}
