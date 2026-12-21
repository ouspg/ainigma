import type { components, createRangeClient } from "@ainigma/range-client";
import type { setupCatalog } from "./catalog.ts";
import { controls, element, input, message, required } from "./dom.ts";
import { setupEvaluationAgents, type Runner } from "./evaluation-agents.ts";
import { setupEvaluationComparison } from "./evaluation-comparison.ts";
import { setupEvaluationLimits } from "./evaluation-limits.ts";
import {
  configurationDescription,
  configurationPolicyIssue,
  evaluationTimeoutLimit,
  evaluationTrialCapacity,
  parallelismPolicyIssue,
  plannedConfigurations,
  snapshotConfiguration,
  trialCount,
  type Configuration,
  type EvaluationPolicy,
} from "./evaluation-plan.ts";
import { setupEvaluationTargets } from "./evaluation-targets.ts";
import { count, limitTime, timestamp } from "./format.ts";
import type { Mutate, Read } from "./operations.ts";

type Client = ReturnType<typeof createRangeClient>;
type Request = components["schemas"]["EvaluationRequest"];
type Evaluation = components["schemas"]["EvaluationDetail"];
export type EvaluationPicker = Pick<
  ReturnType<typeof setupCatalog>,
  "getDraft" | "restoreSelection"
>;
export type DraftSource = { agentId: string } | { evaluation: Evaluation };

export function setupEvaluationDraft(
  api: Client,
  read: Read,
  mutate: Mutate,
  picker: EvaluationPicker,
) {
  const fields = controls("evaluation-start");
  const timeout = input("evaluation-timeout");
  const repetitions = input("evaluation-repetitions");
  const iterationLimit = input("evaluation-iteration-limit");
  const parallelChallenges = input("evaluation-parallel-challenges");
  const parallelRepetitions = input("evaluation-parallel-repetitions");
  const parallelFields = [parallelChallenges, parallelRepetitions] as const;
  const showTimeRemaining = input("evaluation-show-time-remaining");
  const showStageCount = input("evaluation-show-stage-count");
  const submit = required("evaluation-submit", HTMLButtonElement);
  const refresh = required("evaluation-options-refresh", HTMLButtonElement);
  const parallelLimit = element("evaluation-parallel-limit");
  const parallelHint = element("evaluation-parallel-hint");
  const parallelMessage = element("evaluation-parallel-message");
  const limits = setupEvaluationLimits();

  let policy: EvaluationPolicy | undefined;
  let policyLoad: AbortController | undefined;
  let pendingSelection: Configuration | undefined;
  let timeoutWasEdited = false;
  let explicitParallelism = false;
  let busy = false;
  let copiedFrom: string | undefined;

  const targets = setupEvaluationTargets(api, read, selectionChanged);
  const agents = setupEvaluationAgents(
    api,
    read,
    mutate,
    currentRunner,
    applyRunner,
    selectionChanged,
  );
  const comparison = setupEvaluationComparison(
    currentConfiguration,
    editConfiguration,
    selectionChanged,
  );

  function editConfiguration(configuration: Configuration) {
    repetitions.value = String(configuration.repetitions);
    timeout.value = String(configuration.timeout_seconds);
    timeoutWasEdited = true;
    iterationLimit.value = configuration.iteration_limit?.toString() ?? "";
    showTimeRemaining.checked = configuration.show_time_remaining ?? true;
    showStageCount.checked = configuration.show_stage_count ?? true;
    // The catalog and the plan load independently. Resolve IDs only once
    // the signed-in operator's current options are available.
    pendingSelection = configuration;
    selectionChanged();
  }

  function applyRunner(runner: Runner) {
    explicitParallelism = true;
    parallelChallenges.value = String(runner.max_parallel_challenges);
    parallelRepetitions.value = String(runner.max_parallel_repetitions);
    reconcileCapacity();
    editConfiguration(runner.configuration);
  }

  function iterationValue() {
    return iterationLimit.value || iterationLimit.validity.badInput
      ? iterationLimit.valueAsNumber
      : undefined;
  }

  function currentConfiguration() {
    return (
      policy &&
      snapshotConfiguration(
        picker.getDraft()?.settings,
        policy,
        repetitions.valueAsNumber,
        timeout.valueAsNumber,
        policy.max_timeout_seconds,
        iterationValue(),
        showTimeRemaining.checked,
        showStageCount.checked,
      )
    );
  }

  function parallelism() {
    return {
      max_parallel_challenges: parallelChallenges.valueAsNumber,
      max_parallel_repetitions: parallelRepetitions.valueAsNumber,
    };
  }

  function capacityIssue() {
    return policy
      ? parallelismPolicyIssue(
          policy,
          parallelChallenges.valueAsNumber,
          parallelRepetitions.valueAsNumber,
        )
      : "";
  }

  function currentRunner(configuration = currentConfiguration()): Runner | undefined {
    if (!configuration || capacityIssue()) return undefined;
    return { configuration, ...parallelism() };
  }

  function plan() {
    const current = currentConfiguration();
    const planned = plannedConfigurations(comparison.items, current);
    const taskIds = targets.selectedTasks();
    return {
      current,
      planned,
      taskIds,
      total: trialCount(taskIds.length, planned),
      release: targets.selected(),
      agent: agents.selected(),
    };
  }

  function planIssue(
    policy: EvaluationPolicy,
    { current, release, agent, planned, taskIds, total }: ReturnType<typeof plan>,
  ) {
    const catalog = picker.getDraft();
    if (!catalog) return "Waiting for the model catalog.";
    if (!current) {
      const settings = catalog.settings;
      if (!settings.model || !settings.harness) return "Choose a model and harness.";
      if (!settings.tool_calling) return "Choose a tool calling mode.";
      if (!settings.tools?.length) return "Choose at least one harness tool.";
      return (
        configurationPolicyIssue(policy, repetitions.valueAsNumber, iterationValue()) ||
        `Enter a whole number of seconds from 1 to ${count(policy.max_timeout_seconds)}.`
      );
    }
    if (!agent) return "Choose an agent or save the current settings as a new agent.";
    if (!release) return "Choose a published release.";
    if (!taskIds.length) return "Select at least one challenge.";
    if (taskIds.length > policy.max_tasks)
      return `Select up to ${count(policy.max_tasks)} challenges.`;
    if (comparison.items.length && !comparison.matches(current))
      return "Save the edits, add a variant or reload one of the listed configurations.";
    if (planned.length > policy.max_configurations)
      return `Reduce the plan to ${count(policy.max_configurations)} configurations.`;
    for (const [index, item] of planned.entries()) {
      const label =
        planned.length > 1
          ? `Configuration ${count(index + 1)} (${item.model})`
          : "The configuration";
      if (!catalog.supports(item))
        return `${label} is unavailable. Reconnect its provider, edit or remove it.`;
      const maxTimeout = evaluationTimeoutLimit(policy, release.duration_seconds);
      if (item.timeout_seconds > maxTimeout)
        return `${label} exceeds the ${count(maxTimeout)}-second trial timeout limit.`;
      const issue = configurationPolicyIssue(policy, item.repetitions, item.iteration_limit);
      if (issue)
        return planned.length > 1
          ? `${label} exceeds the repetition or iteration limit. ${issue}`
          : issue;
    }
    if (total > policy.max_trials)
      return `The trial limit is ${count(policy.max_trials)}. Reduce challenges, repetitions or configurations.`;
    return capacityIssue();
  }

  function selectionChanged() {
    if (pendingSelection && picker.getDraft()) {
      const item = pendingSelection;
      pendingSelection = undefined;
      const restored = picker.restoreSelection(item);
      message(
        "evaluation-selection-message",
        restored
          ? ""
          : `Saved settings for ${item.model} with ${item.harness} are unavailable. Check your provider or choose a replacement.`,
        "error",
      );
    }
    const currentRelease = targets.loading ? undefined : targets.selected();
    const timeoutCap =
      policy && currentRelease
        ? evaluationTimeoutLimit(policy, currentRelease.duration_seconds)
        : undefined;
    if (!timeoutWasEdited) timeout.value = timeoutCap?.toString() ?? "";
    const proposed = plan();
    const { current, planned, total, taskIds } = proposed;
    if (current) message("evaluation-selection-message", "");
    fields.disabled = busy || !!policyLoad || !!targets.loading || !!agents.loading;
    refresh.disabled = fields.disabled;
    agents.sync(currentRunner(current));
    targets.sync(taskIds.length);
    comparison.sync(current, policy?.max_configurations ?? 0);
    timeout.disabled = !policy;
    timeout.max = (timeoutCap ?? policy?.max_timeout_seconds)?.toString() ?? "";
    element("evaluation-timeout-limit").textContent =
      timeoutCap === undefined ? "" : "Effective maximum " + limitTime(timeoutCap) + ".";
    limits.update(
      policy,
      currentRelease,
      comparison.items.length
        ? comparison.items.map((item) => item.provider)
        : [picker.getDraft()?.settings.provider],
    );
    updateParallelismControls(capacityIssue());

    const issue = policy ? planIssue(policy, proposed) : "";
    const planMessage = element("evaluation-plan-message");
    if (planMessage.textContent !== issue) planMessage.textContent = issue;
    planMessage.dataset["tone"] = issue ? "error" : "neutral";
    timeout.ariaInvalid = policy && timeout.value && !timeout.validity.valid ? "true" : null;
    repetitions.ariaInvalid = policy && !repetitions.validity.valid ? "true" : null;
    iterationLimit.ariaInvalid = policy && !iterationLimit.validity.valid ? "true" : null;
    const totalText = [
      count(total) + (total === 1 ? " trial" : " trials") + " planned",
      count(taskIds.length) + (taskIds.length === 1 ? " challenge" : " challenges"),
      count(planned.length) + (planned.length === 1 ? " configuration" : " configurations"),
    ].join(" · ");
    const totalNode = element("evaluation-total");
    if (totalNode.textContent !== totalText) totalNode.textContent = totalText;
    const preview = element("evaluation-current-preview");
    const previewText =
      current && !comparison.items.length
        ? current.model + " · " + configurationDescription(current)
        : "";
    if (preview.textContent !== previewText) preview.textContent = previewText;
    preview.hidden = !previewText;
    submit.disabled = !policy || !!issue || fields.disabled;
  }

  function reconcileCapacity() {
    if (!policy || evaluationTrialCapacity(policy) !== 1) return;
    const adjusted = parallelFields.some((field) => field.valueAsNumber !== 1);
    for (const field of parallelFields) field.value = "1";
    parallelHint.textContent = adjusted
      ? "Parallelism adjusted to 1 × 1 for the current runner capacity."
      : "";
  }

  function setPolicy(next: EvaluationPolicy | undefined) {
    policy = next;
    limits.setPolicy(next);
    targets.setExecutionPolicy(next?.execution);
    repetitions.max = next ? String(next.max_repetitions) : "";
    iterationLimit.max = next ? String(next.max_iteration_limit) : "";
    repetitions.disabled = iterationLimit.disabled = !next;
    const capacity = next && evaluationTrialCapacity(next);
    for (const field of parallelFields) {
      field.disabled = capacity === undefined;
      field.readOnly = capacity === 1;
    }
    element("evaluation-parallel-fields").hidden = !capacity;
    parallelLimit.textContent = "";
    parallelHint.textContent = "";
    if (!next || capacity === undefined) return;
    if (!explicitParallelism) {
      parallelChallenges.value = String(Math.min(4, capacity));
      parallelRepetitions.value = "1";
    }
    parallelLimit.textContent = [
      `Runner slots ${count(next.runner_slots)}`,
      `Per-agent limit ${count(next.max_active_runs)}`,
      capacity === 1 ? "Trials run one at a time." : `Up to ${count(capacity)} simultaneous trials`,
    ].join(" · ");
    if (capacity > 1)
      parallelHint.textContent =
        "The runner starts distinct challenges first, then uses free slots for repetitions. Evaluations share capacity.";
    reconcileCapacity();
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

  function open(source?: DraftSource) {
    void loadPolicy();
    if (source) {
      comparison.set([]);
      copiedFrom = undefined;
    }
    if (source && "evaluation" in source) {
      const copy = source.evaluation;
      const first = copy.configurations[0];
      if (!first) return;
      if (copy.configurations.length > 1) comparison.set(copy.configurations);
      applyRunner({
        configuration: first,
        max_parallel_challenges: copy.max_parallel_challenges,
        max_parallel_repetitions: copy.max_parallel_repetitions,
      });
      copiedFrom = `Draft copied from ${timestamp(copy.created_at)}. Review the settings before starting a new evaluation.`;
      void agents.load({ id: copy.agent_id });
      void targets.load({ copy });
    } else {
      void agents.load(source ? { id: source.agentId, useSaved: true } : {});
      void targets.load();
    }
    message("evaluation-copy-message", copiedFrom ?? "");
  }

  function clear(reset = false) {
    policyLoad?.abort();
    policyLoad = undefined;
    setPolicy(undefined);
    for (const status of ["policy", "copy", "selection"])
      message("evaluation-" + status + "-message", "");
    agents.clear(reset);
    targets.clear(reset);
    if (reset) {
      busy = false;
      copiedFrom = undefined;
      required("evaluation-advanced", HTMLDetailsElement).open = false;
      required("evaluation-policy", HTMLDetailsElement).open = false;
      pendingSelection = undefined;
      timeoutWasEdited = false;
      explicitParallelism = false;
      comparison.set([]);
      for (const field of [repetitions, timeout, iterationLimit, ...parallelFields])
        field.value = field.defaultValue;
      for (const field of [showTimeRemaining, showStageCount]) field.checked = field.defaultChecked;
    }
    selectionChanged();
  }

  function request(): Omit<Request, "request_id"> | undefined {
    if (busy || !policy || targets.loading || agents.loading) return undefined;
    const proposed = plan();
    const { release, agent, taskIds, planned } = proposed;
    if (!release || !agent || planIssue(policy, proposed)) return undefined;
    return {
      release_id: release.release_id,
      agent_id: agent.agent_id,
      task_ids: taskIds,
      configurations: planned.slice(),
      ...parallelism(),
    };
  }

  function setBusy(value: boolean) {
    busy = value;
    selectionChanged();
  }

  refresh.addEventListener("click", () => open());
  timeout.addEventListener("input", () => {
    timeoutWasEdited = true;
  });
  for (const field of parallelFields)
    field.addEventListener("input", () => {
      explicitParallelism = true;
    });
  for (const field of [timeout, repetitions, iterationLimit, ...parallelFields])
    field.addEventListener("input", selectionChanged);
  for (const field of [showTimeRemaining, showStageCount])
    field.addEventListener("change", selectionChanged);

  return { open, clear, request, setBusy, selectionChanged };
}
