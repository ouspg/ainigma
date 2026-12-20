import type { components, createRangeClient } from "@ainigma/range-client";
import { element, form, message, required, routeLink } from "./dom.ts";
import {
  setupEvaluationDraft,
  type DraftSource,
  type EvaluationPicker,
} from "./evaluation-draft.ts";
import {
  evaluationRecord,
  evaluationResults,
  historyRow,
  resultPoints,
  stateLabel,
} from "./evaluation-history.ts";
import { setupEvaluationInspector } from "./evaluation-inspector.ts";
import {
  EvaluationLiveStore,
  liveEvaluationView,
  refreshEvaluationTraces,
  startEvaluationLive,
  type Evaluation,
  type LiveConfigurationView,
  type LiveReply,
  type LiveTrialView,
  type TracePollOptions,
} from "./evaluation-live.ts";
import { configurationDescription } from "./evaluation-plan.ts";
import { count, duration } from "./format.ts";
import { apiError, type Binding, type Mutate, type Read, type Reply } from "./operations.ts";
import { followingMessage, retryingMessage } from "./run-follow.ts";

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

function refreshDetailSection(container: HTMLElement, children: HTMLElement[]) {
  if (
    children.length === container.childNodes.length &&
    children.every((node, index) => node.isEqualNode(container.childNodes.item(index)))
  )
    return;

  const focused = document.activeElement;
  const href =
    focused instanceof HTMLAnchorElement && container.contains(focused)
      ? focused.getAttribute("href")
      : null;
  const tableSelector = ".table-wrap[data-configuration]";
  const scrolls = new Map(
    Array.from(container.querySelectorAll<HTMLElement>(tableSelector), (table) => [
      table.dataset["configuration"],
      { left: table.scrollLeft, top: table.scrollTop, focused: table === focused },
    ]),
  );

  container.replaceChildren(...children);

  for (const table of container.querySelectorAll<HTMLElement>(tableSelector)) {
    const scroll = scrolls.get(table.dataset["configuration"]);
    if (!scroll) continue;
    table.scrollLeft = scroll.left;
    table.scrollTop = scroll.top;
    if (scroll.focused && document.activeElement === document.body)
      table.focus({ preventScroll: true });
  }
  if (href !== null && document.activeElement === document.body) {
    Array.from(container.querySelectorAll<HTMLAnchorElement>("a[href]"))
      .find((link) => link.getAttribute("href") === href)
      ?.focus({ preventScroll: true });
  }
}

function liveTrialItem(trial: LiveTrialView) {
  const item = document.createElement("li");
  item.className = "evaluation-live-trial";
  item.dataset["run"] = trial.run_id;
  const head = document.createElement("div");
  head.className = "evaluation-live-trial-head";
  const title = document.createElement("strong");
  title.textContent = `${trial.task_key} · repetition ${count(trial.repetition)}`;
  const meta = document.createElement("div");
  meta.className = "evaluation-live-meta";
  meta.append(stateLabel(trial.status));
  const points = document.createElement("span");
  points.textContent = `Points ${resultPoints(trial.points, trial.max_points)}`;
  const elapsed = document.createElement("span");
  elapsed.textContent = `Elapsed ${trial.elapsed_ms === null ? "—" : duration(trial.elapsed_ms)}`;
  const link = routeLink(`#run/${trial.run_id}`, "Run detail");
  link.setAttribute("aria-label", `View run for ${trial.task_key}, repetition ${trial.repetition}`);
  meta.append(points, elapsed, link);
  head.append(title, meta);
  item.append(head);
  if (trial.telemetryWarning === "storage_full") {
    const warning = document.createElement("p");
    warning.className = "evaluation-live-warning";
    warning.textContent = "Telemetry write blocked by full database storage.";
    item.append(warning);
  }
  if (trial.reason) {
    const reason = document.createElement("p");
    reason.className = "hint evaluation-live-reason";
    reason.textContent = `Reason: ${trial.reason}`;
    item.append(reason);
  }
  return item;
}

function liveConfiguration(group: LiveConfigurationView) {
  const article = document.createElement("article");
  article.className = "evaluation-live-config";
  article.dataset["configuration"] = String(group.configuration_index);
  const heading = document.createElement("h3");
  heading.className = "evaluation-engine";
  heading.textContent = group.configuration.model;
  const description = document.createElement("p");
  description.className = "hint evaluation-engine";
  description.textContent = configurationDescription(group.configuration);
  const trials = document.createElement("ol");
  trials.className = "evaluation-live-trials";
  trials.setAttribute("role", "list");
  trials.append(...group.trials.map(liveTrialItem));
  article.append(heading, description, trials);
  return article;
}

export function setupEvaluations(
  api: Client,
  read: Read,
  mutate: Mutate,
  picker: EvaluationPicker,
) {
  const draft = setupEvaluationDraft(api, read, mutate, picker);
  const rerun = required("evaluation-rerun", HTMLButtonElement);
  let source: DraftSource | undefined;
  const index = element("evaluation-index");
  const detail = element("evaluation-detail");
  const result = element("evaluation-detail-result");
  const results = element("evaluation-results");
  const liveSummaries = element("evaluation-live-configurations");
  const storageAlert = element("evaluation-storage-alert");
  const liveEmpty = element("evaluation-live-empty");
  const traceWorkspace = element("evaluation-trace-workspace");
  const traceDetails = required("evaluation-trace-details", HTMLDetailsElement);
  const traceTrial = required("evaluation-trace-trial", HTMLSelectElement);
  const inspector = setupEvaluationInspector(element("evaluation-trace-inspector"));
  const liveStore = new EvaluationLiveStore();
  const inspectableTrials = new Map<string, { trial: LiveTrialView; harness: string }>();
  let summaryKey = "";
  const historyList = element("evaluation-history-list");
  const older = required("evaluation-history-more", HTMLButtonElement);
  let cursor: string | null = null;
  const historyRefresh = required("evaluation-history-refresh", HTMLButtonElement);
  const detailRefresh = required("evaluation-detail-refresh", HTMLButtonElement);
  const retry = required("evaluation-retry", HTMLButtonElement);
  const cancel = required("evaluation-cancel-button", HTMLButtonElement);
  const cancelDialog = required("evaluation-cancel-dialog", HTMLDialogElement);
  const deleteButton = required("evaluation-delete-button", HTMLButtonElement);
  const deleteDialog = required("evaluation-delete-dialog", HTMLDialogElement);
  let loading: AbortController | undefined;
  let liveAbort: AbortController | undefined;
  let liveStop: (() => void) | undefined;
  let pending: Request | undefined;
  let active: string | undefined;
  let detailId: string | undefined;
  let detailData: Evaluation | undefined;
  let cancellable = false;
  let deletable = false;
  let busy = false;

  function sync() {
    draft.setBusy(busy || !!pending);
    retry.hidden = !pending;
    retry.disabled = busy;
    older.hidden = !cursor;
    older.disabled = historyRefresh.disabled = detailRefresh.disabled = !!loading;
    rerun.disabled = busy || !!loading || !!pending || !detailData;
    cancel.hidden = !cancellable;
    cancel.disabled = busy || !!loading;
    deleteButton.hidden = !deletable;
    deleteButton.disabled = busy || !!loading;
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

  function readLive<T>(
    request: (proof: Binding) => Promise<Reply<T>>,
    signal: AbortSignal,
  ): Promise<LiveReply<T>> {
    return read(request, signal).then(
      (reply) => {
        if (!reply) return undefined;
        const status = reply.response.status;
        return reply.data === undefined ? { status } : { data: reply.data, status };
      },
      () => ({ status: 0 }),
    );
  }

  function traceOptions(signal: AbortSignal): TracePollOptions {
    return {
      store: liveStore,
      signal,
      concurrency: 4,
      fetchStream: (runId, after, requestSignal) =>
        readLive(
          (proof) =>
            api.GET("/v1/runs/{run_id}/stream", {
              ...proof,
              params: {
                path: { run_id: runId },
                query: after === undefined ? {} : { after },
              },
            }),
          requestSignal,
        ),
      fetchTelemetry: (runId, after, requestSignal) =>
        readLive(
          (proof) =>
            api.GET("/v1/runs/{run_id}/telemetry", {
              ...proof,
              params: {
                path: { run_id: runId },
                query: after === undefined ? {} : { after },
              },
            }),
          requestSignal,
        ),
      fetchRun: (runId, requestSignal) =>
        readLive(
          (proof) =>
            api.GET("/v1/runs/{run_id}", {
              ...proof,
              params: { path: { run_id: runId } },
            }),
          requestSignal,
        ),
    };
  }

  function renderLive() {
    const groups = detailData ? liveEvaluationView(detailData, liveStore).configurations : [];
    if (!groups.length) {
      clearInspection();
      liveEmpty.hidden = !detailData;
      return;
    }

    const selected = traceTrial.value;
    inspectableTrials.clear();
    for (const { configuration, trials } of groups) {
      for (const trial of trials) {
        inspectableTrials.set(trial.run_id, { trial, harness: configuration.harness });
      }
    }
    const sameChoices =
      traceTrial.options.length === inspectableTrials.size &&
      Array.from(inspectableTrials.keys()).every(
        (id, i) => traceTrial.options.item(i)?.value === id,
      );
    if (!sameChoices) {
      traceTrial.replaceChildren(
        ...groups.map(({ configuration, trials }) => {
          const group = document.createElement("optgroup");
          group.label = [configuration.model, configuration.harness, configuration.effort]
            .filter(Boolean)
            .join(" · ");
          group.append(
            ...trials.map(
              (trial) =>
                new Option(
                  `${trial.task_key} · repetition ${count(trial.repetition)}`,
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
    liveEmpty.hidden = true;
    traceDetails.hidden = false;
    traceWorkspace.hidden = false;
    showInspection();

    const storageFull = groups.some(({ trials }) =>
      trials.some((trial) => trial.telemetryWarning === "storage_full"),
    );
    const alert = storageFull
      ? "Database storage is full. Free space on the database host now. The runner retries telemetry for up to 90 seconds, or until the trial deadline or runner lease expires."
      : "";
    if (storageAlert.textContent !== alert) storageAlert.textContent = alert;

    const nextSummary = JSON.stringify(
      groups.map(({ configuration, trials }) => [
        configuration,
        trials.map((trial) => [
          trial.run_id,
          trial.task_key,
          trial.repetition,
          trial.status,
          trial.points,
          trial.max_points,
          trial.elapsed_ms,
          trial.reason,
          trial.telemetryWarning,
        ]),
      ]),
    );
    if (summaryKey !== nextSummary) {
      summaryKey = nextSummary;
      refreshDetailSection(liveSummaries, groups.map(liveConfiguration));
    }
  }

  function showInspection() {
    const entry = inspectableTrials.get(traceTrial.value);
    if (entry) inspector.show(entry.trial, entry.harness);
    else inspector.clear();
  }

  function clearInspection() {
    inspectableTrials.clear();
    traceTrial.replaceChildren();
    traceDetails.hidden = true;
    traceWorkspace.hidden = true;
    liveEmpty.hidden = true;
    inspector.clear();
    summaryKey = "";
    liveSummaries.replaceChildren();
    storageAlert.textContent = "";
  }

  traceTrial.addEventListener("change", showInspection);

  function showDetail(data: Evaluation) {
    detailData = data;
    refreshDetailSection(element("evaluation-record"), evaluationRecord(data));
    refreshDetailSection(results, evaluationResults(data));
    cancellable = data.status === "queued" || data.status === "running";
    deletable = true;
    result.hidden = false;
    renderLive();
    sync();
  }

  function clear(reset = false) {
    active = undefined;
    stopLive();
    loading?.abort();
    loading = undefined;
    detailId = undefined;
    detailData = undefined;
    liveStore.clear();
    cancellable = false;
    deletable = false;
    cancelDialog.close();
    deleteDialog.close();
    if (reset) {
      pending = undefined;
      source = undefined;
      busy = false;
    }
    draft.clear(reset);
    cursor = null;
    historyList.replaceChildren();
    results.replaceChildren();
    clearInspection();
    element("evaluation-record").replaceChildren();
    result.hidden = true;
    for (const name of ["history", "detail", "cancel", "delete", "start"])
      message("evaluation-" + name + "-message", "");
    setLiveMessage("");
    sync();
  }

  function open(id?: string) {
    active = id;
    index.hidden = id !== undefined;
    detail.hidden = id === undefined;
    if (id) void loadDetail(id);
    else {
      stopLive();
      liveStore.clear();
      detailId = undefined;
      detailData = undefined;
      cancellable = false;
      deletable = false;
      clearInspection();
      setLiveMessage("");
      draft.open(source);
      source = undefined;
      if (pending)
        message(
          "evaluation-start-message",
          "An earlier start is unconfirmed. Retry it to recover the evaluation.",
          "error",
        );
      void loadHistory();
    }
  }

  async function loadHistory(after?: string) {
    if (loading) return;
    const controller = new AbortController();
    loading = controller;
    sync();
    message("evaluation-history-message", "Loading evaluations…");
    try {
      const reply = await read(
        (proof) =>
          api.GET("/v1/evaluations", { ...proof, params: { query: after ? { after } : {} } }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted) return;
      if (!reply.data) {
        message(
          "evaluation-history-message",
          apiError(reply, "No evaluations are available."),
          "error",
        );
        return;
      }
      const rows = reply.data.evaluations;
      cursor = reply.data.next_after;
      if (!after) historyList.replaceChildren();
      historyList.append(...rows.map(historyRow));
      message("evaluation-history-message", rows.length ? "" : "No evaluations yet.");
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

  async function followEvaluation(
    evaluation_id: string,
    data: Evaluation,
    liveSignal: AbortSignal,
  ) {
    const options = traceOptions(liveSignal);
    const traceStatus = await refreshEvaluationTraces(options, data);
    if (liveSignal.aborted || active !== evaluation_id) return;
    renderLive();
    const terminal = data.status !== "queued" && data.status !== "running";
    if (terminal) {
      setLiveMessage(
        traceStatus === "retry"
          ? "Evaluation finished. Some traces are still loading; refresh to retry."
          : "Evaluation finished. Live updates stopped.",
        traceStatus === "retry" ? "error" : "neutral",
      );
      return;
    }
    setLiveMessage(
      traceStatus === "retry" ? retryingMessage : followingMessage,
      traceStatus === "retry" ? "error" : "neutral",
    );
    liveStop = startEvaluationLive({
      ...options,
      evaluationId: evaluation_id,
      signal: liveSignal,
      visible: () => !document.hidden,
      fetchEvaluation: (requestSignal) =>
        readLive(
          (proof) =>
            api.GET("/v1/evaluations/{evaluation_id}", {
              ...proof,
              params: { path: { evaluation_id } },
            }),
          requestSignal,
        ),
      onEvaluation: (next) => {
        if (active !== evaluation_id || liveSignal.aborted) return;
        if (next.evaluation_id !== evaluation_id) return;
        if (detailId !== evaluation_id) {
          detailId = evaluation_id;
          liveStore.clear();
        }
        showDetail(next);
      },
      onUpdate: () => {
        if (active === evaluation_id && !liveSignal.aborted) renderLive();
      },
      onMessage: (text, tone) => {
        if (active === evaluation_id && !liveSignal.aborted) setLiveMessage(text, tone);
      },
      initialResult: traceStatus === "retry" ? "retry" : "continue",
    });
  }

  async function loadDetail(evaluation_id: string, confirmCancellation = false) {
    if (loading) return;
    stopLive();
    const controller = new AbortController();
    loading = controller;
    sync();
    message("evaluation-detail-message", "Loading evaluation…");
    try {
      const reply = await read(
        (proof) =>
          api.GET("/v1/evaluations/{evaluation_id}", {
            ...proof,
            params: { path: { evaluation_id } },
          }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted) return;
      const data = reply.data;
      if (!data) {
        result.hidden = true;
        cancellable = false;
        deletable = false;
        detailId = undefined;
        detailData = undefined;
        liveStore.clear();
        clearInspection();
        setLiveMessage("");
        message(
          "evaluation-detail-message",
          apiError(reply, "No evaluation with this ID is available."),
          "error",
        );
        return;
      }
      if (data.evaluation_id !== evaluation_id) throw new Error("Evaluation mismatch");
      if (detailId !== evaluation_id) {
        detailId = evaluation_id;
        liveStore.clear();
      }
      showDetail(data);
      message("evaluation-detail-message", "");
      if (confirmCancellation)
        message(
          "evaluation-cancel-message",
          data.status === "cancelled" ? "Evaluation cancelled." : "Evaluation already finished.",
          "success",
        );
      const liveController = new AbortController();
      liveAbort = liveController;
      void followEvaluation(evaluation_id, data, liveController.signal).catch(() => {
        if (!liveController.signal.aborted && active === evaluation_id) {
          setLiveMessage("Live trial telemetry could not be loaded. Refresh to retry.", "error");
        }
      });
    } catch {
      if (!controller.signal.aborted) {
        cancellable = false;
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
    window.location.hash = "#evaluations";
  }
  rerun.addEventListener("click", () => {
    if (detailData && !rerun.disabled) prepare({ evaluation: detailData });
  });

  function start(body: Request) {
    pending = body;
    sync();
    void mutate(
      "evaluation-start",
      (proof) => api.POST("/v1/evaluations", { ...proof, body }),
      (data, current) => {
        pending = undefined;
        if (current) window.location.hash = "#evaluations/" + data.evaluation_id;
        else
          message(
            "evaluation-start-message",
            "Evaluation queued. The runner executes it automatically. Open recent evaluations to view its live telemetry.",
            "success",
          );
      },
      "This release, challenge, or agent is no longer available.",
      undefined,
      (reply, current) => {
        if (reply && reply.response.status < 500) pending = undefined;
        if (current)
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
  older.addEventListener("click", () => {
    if (cursor) void loadHistory(cursor);
  });
  historyRefresh.addEventListener("click", () => void loadHistory());
  detailRefresh.addEventListener("click", () => {
    if (active) void loadDetail(active);
  });

  cancel.addEventListener("click", () => {
    if (active && cancellable && !busy && !loading) cancelDialog.showModal();
  });
  form("evaluation-cancel").addEventListener("submit", (event) => {
    if (!(event.submitter instanceof HTMLButtonElement) || event.submitter.value !== "confirm")
      return;
    event.preventDefault();
    const evaluation_id = active;
    if (!evaluation_id || !cancellable || busy || loading || !cancelDialog.open) return;
    cancelDialog.close();
    detailRefresh.focus();
    void mutate(
      "evaluation-cancel",
      (proof) => api.POST("/v1/evaluations/cancel", { ...proof, body: { evaluation_id } }),
      (data, current) => {
        if (!current) return;
        if (data.evaluation_id !== evaluation_id) throw new Error("Evaluation mismatch");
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
    if (active && deletable && !busy && !loading) deleteDialog.showModal();
  });
  form("evaluation-delete").addEventListener("submit", (event) => {
    if (!(event.submitter instanceof HTMLButtonElement) || event.submitter.value !== "confirm")
      return;
    event.preventDefault();
    const evaluation_id = active;
    if (!evaluation_id || !deletable || busy || loading || !deleteDialog.open) return;
    deleteDialog.close();
    deleteButton.focus();
    void mutate(
      "evaluation-delete",
      (proof) => api.POST("/v1/evaluations/delete", { ...proof, body: { evaluation_id } }),
      (data, current) => {
        if (!current) return;
        if (data.evaluation_id !== evaluation_id) throw new Error("Evaluation mismatch");
        open();
        if (window.location.hash.startsWith("#evaluations/"))
          window.history.replaceState(null, "", "#evaluations");
        message("evaluation-history-message", "Evaluation deleted.", "success");
      },
      "No evaluation with this ID is available.",
      undefined,
      (reply, current) => {
        if (!current) return;
        message(
          "evaluation-delete-message",
          reply?.error?.error === "conflict"
            ? "Cancel the running evaluation before deleting it."
            : evaluationMutationError(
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
