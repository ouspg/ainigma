import type { components, createRangeClient } from "@ainigma/range-client";
import {
  details,
  element,
  form,
  input,
  message,
  refreshSection,
  required,
  setDetails,
} from "./dom.ts";
import {
  setupEvaluationDraft,
  type DraftSource,
  type EvaluationPicker,
} from "./evaluation-draft.ts";
import {
  evaluationProgress,
  evaluationRecord,
  evaluationResults,
  evaluationTitle,
  historyRow,
  matchesHistory,
  resultPoints,
  trialStatusLabel,
  type EvaluationSummary,
} from "./evaluation-history.ts";
import {
  evaluationOwnedBy,
  liveEvaluationView,
  startEvaluationLive,
  trialProviderDiagnostic,
  type Evaluation,
  type TrialSummary,
} from "./evaluation-live.ts";
import { declaredTaskLimitDetails } from "./evaluation-resource-limits.ts";
import { count, duration, evaluationLimitsRoute, timestamp, uuid } from "./format.ts";
import { apiError, type Mutate, type Read, type Reply } from "./operations.ts";
import { ingressDescription } from "./ingress.ts";
import { operatorLabel } from "./operator.ts";
import { showReportPrice } from "./pricing/report.ts";
import { setupTraceReader } from "./trace-reader.ts";

type Client = ReturnType<typeof createRangeClient>;
type Request = components["schemas"]["EvaluationRequest"];

function evaluationMutationError<T>(
  reply: Reply<T> | undefined,
  missing: string,
  uncertain: string,
) {
  return reply && (reply.response.status < 500 || reply.error?.error === "storage_full")
    ? apiError(reply, missing)
    : uncertain;
}

function inProgress(data: Evaluation) {
  return data.status === "queued" || data.status === "running";
}

export function setupEvaluations(
  api: Client,
  read: Read,
  mutate: Mutate,
  picker: EvaluationPicker,
  operatorId: () => string | undefined,
) {
  const draft = setupEvaluationDraft(api, read, mutate, picker);
  const index = element("evaluation-index");
  const builder = element("evaluation-new");
  const detail = element("evaluation-detail");
  const result = element("evaluation-detail-result");
  const results = element("evaluation-results");
  const progress = element("evaluation-progress");
  const record = element("evaluation-record");
  const declaredLimits = required("evaluation-declared-limits", HTMLDetailsElement);
  const declaredTasks = element("evaluation-declared-limit-tasks");
  const rerun = required("evaluation-rerun", HTMLButtonElement);
  const storageAlert = element("evaluation-storage-alert");
  const liveEmpty = element("evaluation-live-empty");
  const traceWorkspace = element("evaluation-trace-workspace");
  const traceTrial = required("evaluation-trace-trial", HTMLSelectElement);
  const traceHost = element("evaluation-trace-inspector");
  const providerDiagnostic = required("evaluation-provider-diagnostic", HTMLDetailsElement);
  const diagnosticText = element("evaluation-provider-diagnostic-text");
  const trialSummary = element("evaluation-trial-summary");
  const trialCost = element("evaluation-trial-cost");
  const trialRun = required("evaluation-trial-run", HTMLAnchorElement);
  const inspector = setupTraceReader(traceHost, api, read);
  const inspectableTrials = new Map<
    string,
    { trial: TrialSummary; harness: string; label: string }
  >();
  let traceChoices = "";
  const historyList = element("evaluation-history-list");
  const historySearch = input("evaluation-history-search");
  const historyStatus = required("evaluation-history-status", HTMLSelectElement);
  const historyScope = required("evaluation-history-scope", HTMLSelectElement);
  const historyOperator = required("evaluation-history-operator", HTMLSelectElement);
  const historyDirect = required("evaluation-history-direct", HTMLAnchorElement);
  const historyClear = required("evaluation-history-clear", HTMLButtonElement);
  const historyRefresh = required("evaluation-history-refresh", HTMLButtonElement);
  const historyMore = required("evaluation-history-more", HTMLButtonElement);
  const historyNew = required("evaluation-history-new", HTMLAnchorElement);
  const detailRefresh = required("evaluation-detail-refresh", HTMLButtonElement);
  const retry = required("evaluation-retry", HTMLButtonElement);
  const cancel = required("evaluation-cancel-button", HTMLButtonElement);
  const cancelDialog = required("evaluation-cancel-dialog", HTMLDialogElement);
  const deleteButton = required("evaluation-delete-button", HTMLButtonElement);
  const deleteDialog = required("evaluation-delete-dialog", HTMLDialogElement);
  const history = new Map<string, EvaluationSummary>();
  let cursor: string | null = null;
  let historyLoaded = false;
  let loading: AbortController | undefined;
  let liveAbort: AbortController | undefined;
  let liveStop: (() => void) | undefined;
  let pending: Request | undefined;
  let source: DraftSource | undefined;
  let active: string | undefined;
  let detailData: Evaluation | undefined;
  let detailVerified = false;
  let busy = false;

  function ownsEvaluation(data: Evaluation | undefined) {
    return evaluationOwnedBy(data, operatorId());
  }

  function sync() {
    draft.setBusy(busy || !!pending);
    retry.hidden = !pending;
    retry.disabled = busy;
    historyNew.textContent = pending ? "Recover unconfirmed start" : "New evaluation";
    historyMore.hidden = !cursor;
    historyMore.disabled = historyRefresh.disabled = detailRefresh.disabled = !!loading;
    const owned = ownsEvaluation(detailData);
    rerun.hidden = !owned || detailData?.agent_private === true;
    rerun.disabled = busy || !!loading || !!pending || !detailVerified;
    cancel.hidden = !owned || !detailData || !inProgress(detailData);
    cancel.disabled = busy || !!loading || !detailVerified;
    if (cancel.hidden && cancelDialog.open) {
      cancelDialog.close();
      if (detailVerified && owned) {
        element("evaluation-record-heading").focus();
        message("evaluation-cancel-message", "Evaluation already finished.", "success");
      }
    }
    deleteButton.hidden = !owned || !detailData || inProgress(detailData);
    deleteButton.disabled = busy || !!loading || !detailVerified;
    if (deleteButton.hidden && deleteDialog.open) deleteDialog.close();
    historyOperator.disabled = historyScope.value === "mine";
  }

  function setBusy(value: boolean) {
    busy = value;
    sync();
  }

  function setLiveMessage(value: string, tone: "error" | "success" | "neutral" = "neutral") {
    const node = element("evaluation-live-message");
    if (node.textContent !== value || node.dataset["tone"] !== tone)
      message("evaluation-live-message", value, tone);
  }

  function stopLive() {
    liveStop?.();
    liveStop = undefined;
    liveAbort?.abort();
    liveAbort = undefined;
  }

  const trialIngress = element("evaluation-trial-ingress");
  let releaseLoad: AbortController | undefined;
  const ingressByTask = new Map<string, string>();

  function showIngress() {
    const entry = inspectableTrials.get(traceTrial.value);
    const description = entry && ingressByTask.get(entry.trial.task_id);
    trialIngress.textContent =
      "Ingress · " + (description ?? (releaseLoad ? "Loading limits…" : "Limits unavailable"));
  }

  // Fetch only the evaluation's pinned release, independently of live trace polling.
  async function loadIngress(release_id: string) {
    releaseLoad?.abort();
    const controller = new AbortController();
    releaseLoad = controller;
    try {
      const reply = await read(
        (proof) => api.GET("/v1/releases", { ...proof, params: { query: { release_id } } }),
        controller.signal,
      );
      if (controller.signal.aborted) return;
      const release = reply?.data?.releases.find((item) => item.release_id === release_id);
      for (const task of release?.tasks ?? [])
        ingressByTask.set(task.task_id, ingressDescription(task));
    } catch {
      // A release lookup failure must leave the trial trace available.
    } finally {
      if (releaseLoad === controller) {
        releaseLoad = undefined;
        showIngress();
      }
    }
  }

  function setProviderDiagnostic(text: string) {
    if (diagnosticText.textContent !== text) {
      providerDiagnostic.open = false;
      diagnosticText.textContent = text;
    }
    providerDiagnostic.hidden = !text;
  }

  function showInspection() {
    const entry = inspectableTrials.get(traceTrial.value);
    trialSummary.hidden = !entry;
    if (!entry) {
      setProviderDiagnostic("");
      inspector.clear();
      return;
    }
    const { trial, harness, label } = entry;
    showIngress();
    trialRun.href = `#run/${trial.run_id}`;
    setDetails("evaluation-trial-metrics", [
      ["Configuration", label],
      ["Points", resultPoints(trial.points, trial.max_points)],
      ["Elapsed", trial.elapsed_ms === null ? "—" : duration(trial.elapsed_ms)],
      ["Status", trialStatusLabel(trial)],
    ]);
    showReportPrice(trialCost, trial);
    setProviderDiagnostic(
      trialProviderDiagnostic(detailVerified ? detailData : undefined, operatorId(), trial.run_id),
    );
    inspector.show(trial, harness);
  }

  function clearInspection() {
    inspectableTrials.clear();
    traceChoices = "";
    traceTrial.replaceChildren();
    traceWorkspace.hidden = true;
    trialSummary.hidden = true;
    element("evaluation-trial-metrics").replaceChildren();
    trialCost.replaceChildren();
    trialRun.href = "#run";
    setProviderDiagnostic("");
    inspector.clear();
    storageAlert.textContent = "";
  }

  function renderLive() {
    const groups = detailData ? liveEvaluationView(detailData).configurations : [];
    liveEmpty.hidden = groups.length > 0;
    if (!groups.length) {
      clearInspection();
      return;
    }

    const selected = traceTrial.value;
    inspectableTrials.clear();
    for (const { configuration_index, configuration, trials } of groups) {
      const label = `${count(configuration_index + 1)} · ${configuration.model} / ${configuration.harness}`;
      for (const trial of trials)
        inspectableTrials.set(trial.run_id, { trial, harness: configuration.harness, label });
    }
    const choiceKey = JSON.stringify(
      groups.flatMap(({ trials }) =>
        trials.map((trial) => [trial.run_id, trialStatusLabel(trial)]),
      ),
    );
    if (traceChoices !== choiceKey) {
      traceChoices = choiceKey;
      traceTrial.replaceChildren(
        ...groups.map(({ configuration_index, configuration, trials }) => {
          const group = document.createElement("optgroup");
          group.label = [
            count(configuration_index + 1) + ". " + configuration.model,
            configuration.harness,
            configuration.effort,
          ]
            .filter(Boolean)
            .join(" · ");
          group.append(
            ...trials.map(
              (trial) =>
                new Option(
                  `${trial.task_key} · repetition ${count(trial.repetition)} · ${trialStatusLabel(trial)}`,
                  trial.run_id,
                ),
            ),
          );
          return group;
        }),
      );
      const running = [...inspectableTrials.values()].find(
        ({ trial }) => trial.status === "running",
      );
      traceTrial.value = inspectableTrials.has(selected)
        ? selected
        : (running?.trial.run_id ?? traceTrial.options.item(0)?.value ?? "");
    }
    traceWorkspace.hidden = false;
    showInspection();

    const storageFull = [...inspectableTrials.values()].some(
      ({ trial }) => trial.telemetryWarning === "storage_full",
    );
    const alert = storageFull
      ? "Database storage is full. Free space on the database host. Telemetry retries are bounded by the recovery window, trial deadline and runner lease."
      : "";
    if (storageAlert.textContent !== alert) storageAlert.textContent = alert;
  }

  traceTrial.addEventListener("change", showInspection);
  results.addEventListener("click", (event) => {
    if (!(event.target instanceof HTMLButtonElement)) return;
    const run = event.target.dataset["inspectRun"];
    if (!run || !inspectableTrials.has(run)) return;
    traceTrial.value = run;
    showInspection();
    traceTrial.focus();
  });

  function showDetail(data: Evaluation) {
    if (
      !detailData ||
      detailData.operator_name !== data.operator_name ||
      detailData.operator_id !== data.operator_id ||
      detailData.agent_private !== data.agent_private ||
      detailData.agent_id !== data.agent_id
    ) {
      element("evaluation-detail-heading").textContent = evaluationTitle(data.configurations);
      element("evaluation-detail-subtitle").textContent = timestamp(data.created_at);
      record.replaceChildren(...evaluationRecord(data, ownsEvaluation(data)));
      document.title = `${evaluationTitle(data.configurations)} · Ainigma Range`;
    }
    detailData = data;
    detailVerified = true;
    const declarations = declaredTaskLimitDetails(data.trials);
    declaredLimits.hidden = !declarations.length;
    refreshSection(declaredTasks, details(declarations));
    refreshSection(progress, evaluationProgress(data));
    refreshSection(results, evaluationResults(data, ownsEvaluation(data)));
    result.hidden = false;
    renderLive();
    sync();
  }

  function clearDetail() {
    stopLive();
    if (detailData) document.title = "Evaluation · Ainigma Range";
    releaseLoad?.abort();
    releaseLoad = undefined;
    ingressByTask.clear();
    detailData = undefined;
    detailVerified = false;
    clearInspection();
    result.hidden = true;
    record.replaceChildren();
    declaredLimits.open = false;
    declaredLimits.hidden = true;
    declaredTasks.replaceChildren();
    progress.replaceChildren();
    results.replaceChildren();
    element("evaluation-detail-heading").textContent = "Evaluation";
    element("evaluation-detail-subtitle").textContent = "";
    setLiveMessage("");
  }

  function clear(reset = false) {
    active = undefined;
    loading?.abort();
    loading = undefined;
    clearDetail();
    cancelDialog.close();
    deleteDialog.close();
    if (reset) {
      document.title = "Ainigma Range";
      pending = undefined;
      source = undefined;
      busy = false;
      historySearch.value = historyStatus.value = "";
      historyScope.value = "all";
      historyOperator.replaceChildren(new Option("All operators", ""));
    }
    clearHistory();
    draft.clear(reset);
    for (const name of ["history", "history-notice", "detail", "cancel", "delete", "start"])
      message("evaluation-" + name + "-message", "");
    sync();
  }

  function open(id?: string) {
    active = id;
    index.hidden = id !== undefined;
    builder.hidden = id !== "new";
    detail.hidden = id === undefined || id === "new";
    if (id === "new") {
      if (window.location.hash === evaluationLimitsRoute)
        required("evaluation-policy", HTMLDetailsElement).open = true;
      draft.open(source);
      source = undefined;
      if (pending)
        message(
          "evaluation-start-message",
          "An earlier start is unconfirmed. Retry the same request to recover the evaluation.",
          "error",
        );
    } else if (id) {
      void loadDetail(id);
    } else {
      void loadHistory();
    }
  }

  function clearHistory() {
    history.clear();
    historyLoaded = false;
    cursor = null;
    renderHistory();
  }

  function renderHistory() {
    const query = historySearch.value.trim().toLowerCase();
    const status = historyStatus.value;
    const rows = [...history.values()].filter((item) => matchesHistory(item, query, status));
    const filtered = !!(query || status || historyScope.value === "mine" || historyOperator.value);
    historyClear.hidden = !filtered;
    historyDirect.hidden = !uuid.test(query) || history.has(query);
    if (!historyDirect.hidden) historyDirect.href = `#evaluations/${query}`;
    else historyDirect.removeAttribute("href");
    const summary = element("evaluation-history-count");
    if (!historyLoaded) summary.textContent = "";
    else if (!history.size)
      summary.textContent = filtered
        ? "No evaluations match these filters."
        : "No evaluations yet.";
    else if (!rows.length)
      summary.textContent = cursor
        ? "No matches in loaded evaluations. Load older evaluations to keep searching."
        : "No evaluations match these filters.";
    else if (filtered)
      summary.textContent = `${count(rows.length)} of ${count(history.size)} loaded evaluations`;
    else
      summary.textContent = `${count(rows.length)} ${rows.length === 1 ? "evaluation" : "evaluations"} · Newest first`;
    historyList.replaceChildren(...rows.map(historyRow));
  }

  async function loadHistory(after?: string) {
    if (loading) return;
    const operator_id = historyScope.value === "mine" ? operatorId() : historyOperator.value;
    if (historyScope.value === "mine" && !operator_id) return;
    const controller = new AbortController();
    loading = controller;
    sync();
    message("evaluation-history-message", "Loading evaluations…");
    try {
      const reply = await read(
        (proof) =>
          api.GET("/v1/evaluations", {
            ...proof,
            params: { query: { ...(after && { after }), ...(operator_id && { operator_id }) } },
          }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted) return;
      if (!reply.data) {
        if (reply.response.status === 403 || reply.response.status === 404) clearHistory();
        message(
          "evaluation-history-message",
          apiError(reply, "No evaluations are available."),
          "error",
        );
        return;
      }
      if (!after) history.clear();
      for (const item of reply.data.evaluations) history.set(item.evaluation_id, item);
      const selectedOperator = historyOperator.selectedOptions.item(0);
      const byName = Map.groupBy(reply.data.operators, ({ operator_name }) =>
        operatorLabel(operator_name),
      );
      const options = [...byName]
        .sort(([left], [right]) => left.localeCompare(right))
        .flatMap(([name, operators]) =>
          operators.map(
            ({ operator_id }) =>
              new Option(
                operators.length === 1 ? name : `${name} · ${operator_id.slice(0, 8)}`,
                operator_id,
              ),
          ),
        );
      if (
        selectedOperator?.value &&
        !options.some((option) => option.value === selectedOperator.value)
      )
        options.push(selectedOperator);
      historyOperator.replaceChildren(new Option("All operators", ""), ...options);
      historyOperator.value = selectedOperator?.value ?? "";
      cursor = reply.data.next_after;
      historyLoaded = true;
      message("evaluation-history-message", "");
      renderHistory();
    } catch {
      if (!controller.signal.aborted)
        message(
          "evaluation-history-message",
          "Evaluation history could not be loaded. Refresh history to retry.",
          "error",
        );
    } finally {
      if (loading === controller) {
        loading = undefined;
        sync();
      }
    }
  }

  function fetchEvaluation(evaluation_id: string, signal: AbortSignal) {
    return read(
      (proof) =>
        api.GET("/v1/evaluations/{evaluation_id}", {
          ...proof,
          params: { path: { evaluation_id } },
        }),
      signal,
    );
  }

  function follow(evaluationId: string) {
    const controller = new AbortController();
    liveAbort = controller;
    const { signal } = controller;
    liveStop = startEvaluationLive({
      evaluationId,
      signal,
      visible: () => !document.hidden,
      fetchEvaluation: async (requestSignal) => {
        const reply = await fetchEvaluation(evaluationId, requestSignal);
        if (!reply) return undefined;
        const status = reply.response.status;
        if ((status === 403 || status === 404) && active === evaluationId && !signal.aborted) {
          clearDetail();
          message(
            "evaluation-detail-message",
            apiError(reply, "No evaluation with this ID is available."),
            "error",
          );
          sync();
        }
        return reply.data ? { data: reply.data, status } : { status };
      },
      onEvaluation: (next) => {
        if (active === evaluationId && !signal.aborted && next.evaluation_id === evaluationId)
          showDetail(next);
      },
      onMessage: (text, tone) => {
        if (active === evaluationId && !signal.aborted) setLiveMessage(text, tone);
      },
    });
  }

  async function loadDetail(evaluation_id: string, confirmCancellation = false) {
    if (loading) return;
    stopLive();
    detailVerified = false;
    setProviderDiagnostic("");
    const controller = new AbortController();
    loading = controller;
    sync();
    message("evaluation-detail-message", "Loading evaluation…");
    try {
      const reply = await fetchEvaluation(evaluation_id, controller.signal);
      if (!reply || controller.signal.aborted) return;
      const data = reply.data;
      if (!data) {
        if (reply.response.status < 500) clearDetail();
        setLiveMessage("");
        message(
          "evaluation-detail-message",
          apiError(reply, "No evaluation with this ID is available."),
          "error",
        );
        return;
      }
      if (data.evaluation_id !== evaluation_id) throw new Error("Evaluation mismatch");
      if (!ingressByTask.size) void loadIngress(data.release_id);
      showDetail(data);
      message("evaluation-detail-message", "");
      if (confirmCancellation)
        message(
          "evaluation-cancel-message",
          data.status === "cancelled" ? "Evaluation cancelled." : "Evaluation already finished.",
          "success",
        );
      if (inProgress(data)) follow(evaluation_id);
      else setLiveMessage("");
    } catch {
      if (!controller.signal.aborted) {
        setLiveMessage("");
        message(
          "evaluation-detail-message",
          "Evaluation could not be loaded. Refresh the evaluation to retry.",
          "error",
        );
      }
    } finally {
      if (loading === controller) {
        loading = undefined;
        sync();
      }
    }
  }

  function prepare(next: DraftSource) {
    if (!busy && !pending) source = next;
    window.location.hash = "#evaluations/new";
  }
  rerun.addEventListener("click", () => {
    if (detailData && !rerun.hidden && !rerun.disabled) prepare({ evaluation: detailData });
  });

  function start(body: Request) {
    pending = body;
    sync();
    void mutate(
      "evaluation-start",
      (proof) => api.POST("/v1/evaluations", { ...proof, body }),
      (data, current) => {
        pending = undefined;
        if (current || active !== "new") draft.clear(true);
        if (current) window.location.hash = `#evaluations/${data.evaluation_id}`;
        else if (active === "new") {
          const feedback = element("evaluation-start-message");
          const link = document.createElement("a");
          link.href = `#evaluations/${data.evaluation_id}`;
          link.textContent = "Open evaluation";
          message("evaluation-start-message", "Evaluation queued. ", "success");
          feedback.append(link);
        } else if (active === undefined && !index.hidden) void loadHistory();
      },
      "This release, challenge, or agent is no longer available.",
      undefined,
      (reply) => {
        if (reply && reply.response.status < 500) pending = undefined;
        message(
          "evaluation-start-message",
          evaluationMutationError(
            reply,
            "This release, challenge, or agent is no longer available.",
            "Start could not be confirmed. Retry the same request to recover the evaluation.",
          ),
          "error",
        );
      },
    );
  }

  form("evaluation-start").addEventListener("submit", (event) => {
    event.preventDefault();
    if (busy || pending) return;
    const request = draft.request();
    if (request) start({ ...request, request_id: crypto.randomUUID() });
  });
  retry.addEventListener("click", () => {
    if (pending && !busy) start(pending);
  });
  historySearch.addEventListener("input", renderHistory);
  historySearch.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.isComposing) return;
    const query = historySearch.value.trim().toLowerCase();
    if (uuid.test(query)) window.location.hash = `#evaluations/${query}`;
  });
  historyStatus.addEventListener("change", renderHistory);
  function changeHistoryScope() {
    loading?.abort();
    loading = undefined;
    clearHistory();
    void loadHistory();
  }

  historyScope.addEventListener("change", () => {
    historyOperator.value = "";
    changeHistoryScope();
  });
  historyOperator.addEventListener("change", changeHistoryScope);
  historyClear.addEventListener("click", () => {
    historySearch.value = historyStatus.value = "";
    if (historyScope.value === "mine" || historyOperator.value) {
      historyScope.value = "all";
      historyOperator.value = "";
      changeHistoryScope();
    } else renderHistory();
    historySearch.focus();
  });
  historyMore.addEventListener("click", () => {
    if (cursor) void loadHistory(cursor);
  });
  historyRefresh.addEventListener("click", () => void loadHistory());
  detailRefresh.addEventListener("click", () => {
    if (active && active !== "new") void loadDetail(active);
  });

  cancel.addEventListener("click", () => {
    if (!cancel.hidden && !cancel.disabled) cancelDialog.showModal();
  });
  form("evaluation-cancel").addEventListener("submit", (event) => {
    if (!(event.submitter instanceof HTMLButtonElement) || event.submitter.value !== "confirm")
      return;
    event.preventDefault();
    const evaluation_id = detailData?.evaluation_id;
    if (!evaluation_id || cancel.hidden || cancel.disabled || !cancelDialog.open) return;
    cancelDialog.close();
    element("evaluation-record-heading").focus();
    void mutate(
      "evaluation-cancel",
      (proof) => api.POST("/v1/evaluations/cancel", { ...proof, body: { evaluation_id } }),
      (data, current) => {
        if (data.evaluation_id !== evaluation_id) throw new Error("Evaluation mismatch");
        if (!current) {
          if (active === undefined && !index.hidden) void loadHistory();
          return;
        }
        message("evaluation-cancel-message", "Checking cancellation…");
        void loadDetail(evaluation_id, true);
      },
      "No evaluation with this ID is available.",
      undefined,
      (reply, current) => {
        if (!current) return;
        message(
          "evaluation-cancel-message",
          evaluationMutationError(
            reply,
            "No evaluation with this ID is available.",
            "Cancellation could not be confirmed. Review the evaluation status before retrying.",
          ),
          "error",
        );
        void loadDetail(evaluation_id);
      },
    );
  });

  deleteButton.addEventListener("click", () => {
    if (!deleteButton.hidden && !deleteButton.disabled) deleteDialog.showModal();
  });
  form("evaluation-delete").addEventListener("submit", (event) => {
    if (!(event.submitter instanceof HTMLButtonElement) || event.submitter.value !== "confirm")
      return;
    event.preventDefault();
    const evaluation_id = detailData?.evaluation_id;
    if (!evaluation_id || deleteButton.hidden || deleteButton.disabled || !deleteDialog.open)
      return;
    deleteDialog.close();
    element("evaluation-record-heading").focus();
    void mutate(
      "evaluation-delete",
      (proof) => api.POST("/v1/evaluations/delete", { ...proof, body: { evaluation_id } }),
      (data, current) => {
        if (data.evaluation_id !== evaluation_id) throw new Error("Evaluation mismatch");
        if (!current) {
          if (active === undefined && !index.hidden) {
            clearHistory();
            void loadHistory();
          }
          return;
        }
        clear();
        window.history.replaceState(null, "", "#evaluations");
        open();
        const heading = element("evaluation-history-heading");
        heading.focus();
        document.title = `${heading.textContent} · Ainigma Range`;
        message("evaluation-history-notice-message", "Evaluation deleted.", "success");
      },
      "No evaluation with this ID is available.",
      undefined,
      (reply, current) => {
        if (!current) return;
        message(
          "evaluation-delete-message",
          evaluationMutationError(
            reply,
            "No evaluation with this ID is available.",
            "Deletion could not be confirmed. Refresh the evaluation before retrying.",
          ),
          "error",
        );
        void loadDetail(evaluation_id);
      },
    );
  });

  sync();
  return {
    open,
    clear,
    setBusy,
    selectionChanged: draft.selectionChanged,
    useAgent: (agentId: string) => prepare({ agentId }),
  };
}
