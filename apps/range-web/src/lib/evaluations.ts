import type { components, createRangeClient } from "@ainigma/range-client";
import type { Draft } from "./chat-draft.ts";
import { element, form, message, required } from "./dom.ts";
import { setupEvaluationDraft } from "./evaluation-draft.ts";
import { evaluationRecord, evaluationResults, historyRow } from "./evaluation-history.ts";
import { apiError, type Mutate, type Read } from "./operations.ts";

type Client = ReturnType<typeof createRangeClient>;
type Request = components["schemas"]["EvaluationRequest"];

export function setupEvaluations(
  api: Client,
  read: Read,
  mutate: Mutate,
  getDraft: () => Draft | undefined,
) {
  const draft = setupEvaluationDraft(api, read, getDraft);
  const index = element("evaluation-index");
  const detail = element("evaluation-detail");
  const result = element("evaluation-detail-result");
  const results = element("evaluation-results");
  const historyList = element("evaluation-history-list");
  const older = required("evaluation-history-more", HTMLButtonElement);
  let cursor: string | null = null;
  const historyRefresh = required("evaluation-history-refresh", HTMLButtonElement);
  const detailRefresh = required("evaluation-detail-refresh", HTMLButtonElement);
  const retry = required("evaluation-retry", HTMLButtonElement);
  const cancel = required("evaluation-cancel-button", HTMLButtonElement);
  const cancelDialog = required("evaluation-cancel-dialog", HTMLDialogElement);
  let loading: AbortController | undefined;
  let pending: Request | undefined;
  let active: string | undefined;
  let cancellable = false;
  let busy = false;

  function sync() {
    draft.setBusy(busy || !!pending);
    retry.hidden = !pending;
    retry.disabled = busy;
    older.hidden = !cursor;
    older.disabled = historyRefresh.disabled = detailRefresh.disabled = !!loading;
    cancel.hidden = !cancellable;
    cancel.disabled = busy || !!loading;
  }

  function setBusy(value: boolean) {
    busy = value;
    sync();
  }

  function clear(reset = false) {
    active = undefined;
    loading?.abort();
    loading = undefined;
    cancellable = false;
    cancelDialog.close();
    if (reset) {
      pending = undefined;
      busy = false;
    }
    draft.clear(reset);
    cursor = null;
    historyList.replaceChildren();
    results.replaceChildren();
    element("evaluation-record").replaceChildren();
    result.hidden = true;
    for (const name of ["history", "detail", "cancel", "start"])
      message("evaluation-" + name + "-message", "");
    sync();
  }

  function open(id?: string) {
    active = id;
    index.hidden = id !== undefined;
    detail.hidden = id === undefined;
    if (id) void loadDetail(id);
    else {
      draft.open();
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

  async function loadDetail(evaluation_id: string, confirmCancellation = false) {
    if (loading) return;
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
        message(
          "evaluation-detail-message",
          apiError(reply, "No evaluation with this ID is available."),
          "error",
        );
        return;
      }
      if (data.evaluation_id !== evaluation_id) throw new Error("Evaluation mismatch");
      const expanded = new Set(
        Array.from(results.querySelectorAll<HTMLDetailsElement>("details[open]"), (item) =>
          Number(item.dataset["configuration"]),
        ),
      );
      element("evaluation-record").replaceChildren(...evaluationRecord(data));
      results.replaceChildren(...evaluationResults(data, expanded));
      cancellable = data.status === "queued" || data.status === "running";
      result.hidden = false;
      message("evaluation-detail-message", "");
      if (confirmCancellation)
        message(
          "evaluation-cancel-message",
          data.status === "cancelled" ? "Evaluation cancelled." : "Evaluation already finished.",
          "success",
        );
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
            "Evaluation queued. Open recent evaluations to view it.",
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
            pending || !reply
              ? "Start could not be confirmed. Retry the same request to recover the evaluation."
              : apiError(reply, "This release, challenge, or agent is no longer available."),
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
          reply && reply.response.status < 500
            ? apiError(reply, "No evaluation with this ID is available.")
            : "Cancellation could not be confirmed. Review the evaluation status before retrying.",
          "error",
        );
        void loadDetail(evaluation_id);
      },
    );
  });

  sync();
  return { open, clear, setBusy, selectionChanged: draft.selectionChanged };
}
