import { createRangeClient, type components } from "@ainigma/range-client";

import { setupAgents } from "./agents.ts";
import { setupEvaluations } from "./evaluations.ts";
import { setupCatalog } from "./catalog.ts";
import { setupEvidence, setupHistory } from "./history.ts";
import { controls, element, form, input, markCurrentRoute, message, required } from "./dom.ts";
import { parseRoute, uuid, type View } from "./format.ts";
import { apiError, type Binding, type Mutation, type Reply, type Request } from "./operations.ts";
import { watchRangeVersion, type RangeVersion } from "./range-version.ts";
import { setupReleaseBuilder } from "./release-builder.ts";
import { followingMessage, followRun, retryingMessage } from "./run-follow.ts";
import { setupTraceReader } from "./trace-reader.ts";
import { clearRunView, renderRun, showRunActivity, showRunStatus } from "./run-view.ts";
import { setupScoreboard } from "./scoreboard-view.ts";

type Session = components["schemas"]["Session"];
type Run = components["schemas"]["Run"];
type ActiveSession = { identity: Session; controller: AbortController };
const api = createRangeClient(window.location.origin);
const signin = element("signin");
const workspace = element("workspace");
const topbar = element("topbar");
const versionCommit = element("range-version-commit");
const versionStatus = element("range-version-status");
const login = form("login");
const loginControls = controls("login");
const views = document.querySelectorAll<HTMLElement>("[data-view]");
const signOut = required("sign-out", HTMLButtonElement);
const refreshRun = required("refresh-run", HTMLButtonElement);
const cancelRun = required("cancel-run", HTMLButtonElement);
const cancelRunDialog = required("cancel-run-dialog", HTMLDialogElement);
const deleteRun = required("delete-run", HTMLButtonElement);
const deleteRunDialog = required("delete-run-dialog", HTMLDialogElement);
const channel = new BroadcastChannel("ainigma-operator-session");

let session: ActiveSession | undefined;
let auth: AbortController | undefined;
let report: AbortController | undefined;
let liveRun: AbortController | undefined;
let expiryTimer: number | undefined;
let view: View | undefined;
let navigationVersion = 0;
let pendingMutation: Mutation | undefined;
let displayedRun: Run | undefined;
let checkingExpiry = false;
const signedIn = () => session !== undefined && validSession(session);
const operatorId = () => session?.identity.user_id;
const scoreboard = setupScoreboard(api, readAuthorized);
const runTrace = setupTraceReader(element("run-trace-inspector"), api, readAuthorized);
const catalog = setupCatalog(api, readAuthorized, mutate, signedIn);
const historyView = setupHistory(api, readAuthorized);
const releaseBuilder = setupReleaseBuilder(api, readAuthorized, mutate, (selectedRelease) => {
  void historyView.load({ selectedRelease });
});
const evaluations = setupEvaluations(api, readAuthorized, mutate, catalog, operatorId);
const agents = setupAgents(api, readAuthorized, mutate, signedIn, evaluations.useAgent);
catalog.onSelection(evaluations.selectionChanged);
const evidence = setupEvidence(api, readAuthorized);

function ownsRun(run: Run | undefined) {
  return !!run?.operator_id && run.operator_id === operatorId();
}

function syncRunControls() {
  refreshRun.setAttribute("aria-disabled", String(report !== undefined));
  const owned = ownsRun(displayedRun);
  cancelRun.hidden = !owned || displayedRun?.status !== "running";
  deleteRun.hidden = !owned || displayedRun?.status === "running";
  cancelRun.disabled = deleteRun.disabled = pendingMutation !== undefined || report !== undefined;
  if (cancelRun.hidden && cancelRunDialog.open) cancelRunDialog.close();
  if (deleteRun.hidden && deleteRunDialog.open) deleteRunDialog.close();
}

function showRun(run: Run) {
  displayedRun = run;
  renderRun(run, ownsRun(run));
  runTrace.show(
    { run_id: run.run_id, reason: run.reason ?? null, status: run.status, points: run.points },
    run.configuration?.harness ?? "Unavailable",
    run,
  );
  syncRunControls();
}

function clearRun() {
  liveRun?.abort();
  liveRun = undefined;
  runTrace.clear();
  evidence.clear();
  displayedRun = undefined;
  cancelRunDialog.close();
  deleteRunDialog.close();
  element("cancel-run-id").textContent = "";
  element("delete-run-id").textContent = "";
  syncRunControls();
  clearRunView();
}

function clearReports() {
  clearRun();
  required("run-lookup", HTMLDetailsElement).open = false;
  for (const section of document.querySelectorAll<HTMLDetailsElement>("#run-result > details"))
    section.open = false;
  element("run-actions").hidden = true;
  message("run-cancellation-message", "");
  message("run-deletion-message", "");
  message("run-message", "");
}

function lock(messageText = "", showSignin = true) {
  session?.controller.abort();
  session = undefined;
  auth?.abort();
  auth = undefined;
  report?.abort();
  report = undefined;
  window.clearTimeout(expiryTimer);
  const hadPendingKey = pendingMutation === "issue" || pendingMutation === "rotate";
  checkingExpiry = false;
  pendingMutation = undefined;
  document.title = "Ainigma Range";
  workspace.hidden = true;
  topbar.hidden = true;
  signin.hidden = !showSignin;
  loginControls.disabled = false;
  for (const id of ["login", "find-run"]) form(id).reset();
  releaseBuilder.clear();
  releaseBuilder.setBusy(false);
  agents.reset();
  scoreboard.clear();
  historyView.clear();
  evaluations.clear(true);
  evaluations.setBusy(false);
  catalog.setBusy(false);
  catalog.reset();
  clearReports();
  message(
    "login-message",
    hadPendingKey
      ? `${messageText} A key change may have completed. Review the agent’s key history after signing in.`.trim()
      : messageText,
    messageText ? "error" : "neutral",
  );
  if (showSignin) element("signin-heading").focus();
}

function expires(current: ActiveSession) {
  const remaining = Date.parse(current.identity.expires_at) - Date.now();
  if (remaining > 0) return remaining;
  if (session === current) lock("Your operator session expired. Sign in to continue.");
  return 0;
}

function scheduleExpiry(current: ActiveSession) {
  window.clearTimeout(expiryTimer);
  const remaining = expires(current);
  if (remaining > 0)
    expiryTimer = window.setTimeout(
      () => scheduleExpiry(current),
      Math.min(remaining, 2_147_483_647),
    );
}

function showRangeVersion({ commit, status }: RangeVersion) {
  const shortCommit = commit?.slice(0, 7) ?? "";
  if (versionCommit.textContent !== shortCommit) versionCommit.textContent = shortCommit;
  versionCommit.title = commit ?? "";
  versionCommit.hidden = !commit;
  const label = {
    current: "Current",
    outdated: "Outdated",
    unknown: "Update status unavailable",
  }[status];
  if (versionStatus.textContent !== label) versionStatus.textContent = label;
  versionStatus.dataset["state"] = status;
}

function unlock(identity: Session) {
  const current = { identity, controller: new AbortController() };
  session = current;
  scheduleExpiry(current);
  if (session !== current) return;
  signin.hidden = true;
  workspace.hidden = false;
  topbar.hidden = false;
  watchRangeVersion(current.controller.signal, showRangeVersion);
  navigate(true);
}

function binding(current: ActiveSession, signal = current.controller.signal): Binding {
  return { headers: { "x-csrf-token": current.identity.csrf_token }, signal };
}

function validSession(current: ActiveSession, response?: Response) {
  if (session !== current) return false;
  if (response?.status === 401) {
    lock("Your operator session ended. Sign in to continue.");
    return false;
  }
  return expires(current) > 0;
}

async function readAuthorized<T>(request: Request<T>, signal: AbortSignal) {
  const current = session;
  const hash = window.location.hash;
  if (!current || signal.aborted || !validSession(current)) return undefined;
  const result = await request(
    binding(current, AbortSignal.any([current.controller.signal, signal])),
  );
  if (!validSession(current, result.response) || signal.aborted || hash !== window.location.hash)
    return undefined;
  if (result.data) void updateExpiry(current);
  return result;
}

// Verify a session again only after operator activity near its observed expiry.
async function updateExpiry(current: ActiveSession) {
  if (session !== current || checkingExpiry || expires(current) > 600_000) return;
  if (session !== current) return;
  checkingExpiry = true;
  try {
    const { data, response } = await api.GET("/v1/session", binding(current));
    if (!validSession(current, response)) return;
    if (
      data?.user_id === current.identity.user_id &&
      data.csrf_token === current.identity.csrf_token
    ) {
      current.identity = data;
      scheduleExpiry(current);
    } else if (data || response.status === 403) {
      lock("The operator session changed. Sign in to continue.");
    }
  } catch {
    // The last verified expiry still limits this view.
  } finally {
    if (session === current) checkingExpiry = false;
  }
}

async function restoreSession() {
  const attempt = new AbortController();
  auth = attempt;
  loginControls.disabled = true;
  try {
    const result = await api.GET("/v1/session", { signal: attempt.signal });
    if (auth !== attempt) return;
    if (result.data) unlock(result.data);
    else if (result.response.status !== 401)
      message("login-message", apiError(result, "Session unavailable."), "error");
  } catch {
    if (auth === attempt)
      message("login-message", "The operator session could not be checked.", "error");
  } finally {
    if (auth === attempt) {
      auth = undefined;
      loginControls.disabled = false;
      if (!session) signin.hidden = false;
    }
  }
}

async function signIn() {
  if (auth || session) return;
  const email = input("email").value;
  const password = input("password");
  const totp = input("totp");
  const body = { email, password: password.value, totp: totp.value };
  password.value = "";
  totp.value = "";
  const attempt = new AbortController();
  auth = attempt;
  loginControls.disabled = true;
  message("login-message", "Verifying credentials…");
  try {
    const result = await api.POST("/v1/login", { body, signal: attempt.signal });
    if (auth !== attempt) return;
    if (result.data) {
      login.reset();
      message("login-message", "");
      channel.postMessage("changed");
      unlock(result.data);
    } else {
      const detail =
        result.response.status === 401
          ? "Sign-in failed. Check your password and authenticator code."
          : apiError(result, "Operator account unavailable.");
      message("login-message", detail, "error");
    }
  } catch {
    if (auth === attempt)
      message("login-message", "Sign-in could not be confirmed. Try again.", "error");
  } finally {
    if (auth === attempt) {
      auth = undefined;
      loginControls.disabled = false;
    }
  }
}

login.addEventListener("submit", (event) => {
  event.preventDefault();
  void signIn();
});

async function endSession() {
  const current = session;
  if (!current) return;
  const attempt = new AbortController();
  const proof = binding(current, attempt.signal);
  lock("Signing out…");
  auth = attempt;
  loginControls.disabled = true;
  channel.postMessage("changed");
  try {
    const result = await api.POST("/v1/logout", { ...proof, body: {} });
    if (auth !== attempt) return;
    if (result.data?.logged_out || result.response.status === 401) {
      if (window.location.hash) {
        window.history.replaceState(null, "", window.location.pathname + window.location.search);
      }
      message("login-message", "Signed out.", "success");
    } else
      message(
        "login-message",
        "Server sign-out could not be confirmed. Sign in to replace this session.",
        "error",
      );
  } catch {
    if (auth === attempt)
      message(
        "login-message",
        "Server sign-out could not be confirmed. Sign in to replace this session.",
        "error",
      );
  } finally {
    if (auth === attempt) {
      auth = undefined;
      loginControls.disabled = false;
    }
  }
}

signOut.addEventListener("click", () => void endSession());

channel.addEventListener("message", (event) => {
  if (event.data === "changed" && (session || auth))
    lock("The operator session changed in another tab. Sign in to continue.");
});
window.addEventListener("pagehide", () => lock("", false));
window.addEventListener("pageshow", (event) => {
  if (event.persisted) void restoreSession();
});
document.addEventListener("visibilitychange", () => {
  if (!document.hidden && session) expires(session);
});

function readUuid(id: string, feedback: string) {
  const field = input(id);
  if (uuid.test(field.value)) return field.value.toLowerCase();
  message(feedback, "Enter a valid ID in UUID format.", "error");
  field.focus();
  return undefined;
}

async function mutate<T>(
  id: Mutation,
  request: Request<T>,
  complete: (data: T, stillOnView: boolean) => void,
  missing: string,
  uncertain?: () => void,
  failed?: (result: Reply<T> | undefined, stillOnView: boolean) => void,
) {
  const current = session;
  if (!current || pendingMutation || !validSession(current)) return;
  const startedOn = navigationVersion;
  const startedHash = window.location.hash;
  const stillOnView = () => startedOn === navigationVersion && startedHash === window.location.hash;
  pendingMutation = id;
  releaseBuilder.setBusy(true);
  agents.setBusy(true);
  evaluations.setBusy(true);
  catalog.setBusy(true);
  syncRunControls();
  message(`${id}-message`, "Working…");
  try {
    const result = await request(binding(current));
    if (!validSession(current, result.response)) return;
    if (result.data) {
      complete(result.data, stillOnView());
      void updateExpiry(current);
    } else if (failed) failed(result, stillOnView());
    else if (uncertain && result.response.status >= 500) {
      message(`${id}-message`, "");
      uncertain();
    } else message(`${id}-message`, apiError(result, missing), "error");
  } catch {
    if (!validSession(current)) return;
    if (failed) failed(undefined, stillOnView());
    else if (uncertain) {
      message(`${id}-message`, "");
      uncertain();
    } else
      message(
        `${id}-message`,
        "The request could not be confirmed. Check its state before retrying.",
        "error",
      );
  } finally {
    if (session === current) {
      pendingMutation = undefined;
      releaseBuilder.setBusy(false);
      agents.setBusy(false);
      evaluations.setBusy(false);
      catalog.setBusy(false);
      syncRunControls();
    }
  }
}

async function loadRunActivity(
  id: string,
  proof: Binding,
  current: (response?: Response) => boolean,
) {
  try {
    const result = await api.GET("/v1/runs/{run_id}/activity", {
      ...proof,
      params: { path: { run_id: id } },
    });
    if (!current(result.response)) return "stop";
    if (result.data) {
      showRunActivity(result.data.events);
      return "continue";
    }
    const detail = apiError(result, "No run with this ID is available.");
    if (result.response.status === 403 || result.response.status === 404) {
      clearRun();
      message("run-message", detail, "error");
      return "stop";
    }
    message("run-activity-message", detail, "error");
    return "retry";
  } catch {
    if (!current()) return "stop";
    message("run-activity-message", "Run activity is temporarily unavailable.", "error");
    return "retry";
  }
}

function followRunDetails(
  id: string,
  operator: ActiveSession,
  hash: string,
  initial: "continue" | "retry",
) {
  const controller = new AbortController();
  liveRun = controller;
  const signal = AbortSignal.any([operator.controller.signal, controller.signal]);
  const current = (response?: Response) =>
    !signal.aborted && window.location.hash === hash && validSession(operator, response);
  message(
    "run-live-message",
    initial === "retry" ? retryingMessage : followingMessage,
    initial === "retry" ? "error" : "neutral",
  );
  followRun(
    signal,
    () => !document.hidden,
    async () => {
      if (!current()) return "stop";
      const proof = binding(operator, signal);
      try {
        const result = await api.GET("/v1/runs/{run_id}", {
          ...proof,
          params: { path: { run_id: id } },
        });
        if (!current(result.response)) return "stop";
        if (result.response.status === 403 || result.response.status === 404) {
          clearRun();
          message("run-message", apiError(result, "No run with this ID is available."), "error");
          return "stop";
        }
        if (!result.data || result.data.run_id !== id) throw new Error("Run unavailable");
        showRun(result.data);
        showRunStatus(result.data);
        const activity = await loadRunActivity(id, proof, current);
        if (activity === "stop") return "stop";
        const closed = result.data.status !== "running";
        const incomplete = activity === "retry";
        if (closed) {
          message(
            "run-live-message",
            incomplete
              ? "Run ended. Refresh the run to reload final activity and check target cleanup."
              : "Run ended. Refresh the run to check target cleanup.",
          );
          return "stop";
        }
        if (incomplete) throw new Error("Run details unavailable");
        if (element("run-live-message").textContent !== followingMessage)
          message("run-live-message", followingMessage);
        return "continue";
      } catch {
        if (!current()) return "stop";
        message("run-live-message", retryingMessage, "error");
        return "retry";
      }
    },
    initial,
  );
}

async function loadReport(id: string) {
  const current = session;
  const hash = window.location.hash;
  if (!current || !validSession(current)) return;
  report?.abort();
  const controller = new AbortController();
  report = controller;
  clearRun();
  element("run-actions").hidden = false;
  const status = "run-message";
  message(status, "Loading run…");
  const proof = binding(current, AbortSignal.any([current.controller.signal, controller.signal]));
  const isCurrent = (response?: Response) =>
    report === controller && hash === window.location.hash && validSession(current, response);
  try {
    const result = await api.GET("/v1/runs/{run_id}", {
      ...proof,
      params: { path: { run_id: id } },
    });
    if (!isCurrent(result.response)) return;
    if (result.data) {
      if (result.data.run_id !== id) throw new Error("Run mismatch");
      const run = result.data;
      showRun(run);
      void evidence.load(id);
      showRunStatus(run);
      void updateExpiry(current);
      message("run-activity-message", "Loading run activity…");
      const activity = await loadRunActivity(id, proof, isCurrent);
      if (activity === "stop") return;
      if (run.status === "running" && isCurrent()) followRunDetails(id, current, hash, activity);
    } else {
      message(status, apiError(result, "No run with this ID is available."), "error");
      required("run-lookup", HTMLDetailsElement).open = true;
    }
  } catch {
    if (isCurrent()) message(status, "Results are unavailable. Try again.", "error");
  } finally {
    if (report === controller) {
      report = undefined;
      syncRunControls();
    }
  }
}

function eligibleRunAction(button: HTMLButtonElement) {
  const route = parseRoute(window.location.hash);
  if (
    route.view === "run" &&
    route.id === displayedRun?.run_id &&
    !button.hidden &&
    !button.disabled &&
    session &&
    validSession(session)
  )
    return route.id;
  return undefined;
}

refreshRun.addEventListener("click", () => {
  const route = parseRoute(window.location.hash);
  if (route.view === "run" && route.id && !report) void loadReport(route.id);
});

cancelRun.addEventListener("click", () => {
  const id = eligibleRunAction(cancelRun);
  if (!id) return;
  element("cancel-run-id").textContent = id;
  cancelRunDialog.showModal();
});

required("keep-run", HTMLButtonElement).addEventListener("click", () => cancelRunDialog.close());

form("confirm-run-cancellation").addEventListener("submit", (event) => {
  event.preventDefault();
  const id = eligibleRunAction(cancelRun);
  if (!id || !cancelRunDialog.open) return;
  cancelRunDialog.close();
  refreshRun.focus();
  void mutate(
    "run-cancellation",
    (proof) => api.POST("/v1/runs/cancel", { ...proof, body: { run_id: id } }),
    (data, stillOnView) => {
      if (!stillOnView) return;
      if (data.run_id !== id) throw new Error("Cancellation run mismatch");
      message("run-cancellation-message", "Run cancelled.", "success");
      void loadReport(id);
    },
    "No run with this ID is available.",
    undefined,
    (result, stillOnView) => {
      if (!stillOnView) return;
      const status = result?.response.status;
      if (status === 403 || status === 404) {
        report?.abort();
        report = undefined;
        clearRun();
        message("run-message", "");
      }
      if (
        !result ||
        (result.response.status >= 500 && !result.response.headers.has("Retry-After"))
      ) {
        message(
          "run-cancellation-message",
          "Cancellation could not be confirmed. Review the run status before retrying.",
          "error",
        );
        void loadReport(id);
      } else if (status === 409 || status === 410) {
        message("run-cancellation-message", "The run has already closed.", "error");
        void loadReport(id);
      } else {
        message(
          "run-cancellation-message",
          apiError(result, "No run with this ID is available."),
          "error",
        );
      }
    },
  );
});

deleteRun.addEventListener("click", () => {
  const id = eligibleRunAction(deleteRun);
  if (!id) return;
  element("delete-run-id").textContent = id;
  deleteRunDialog.showModal();
});

form("confirm-run-deletion").addEventListener("submit", (event) => {
  if (!(event.submitter instanceof HTMLButtonElement) || event.submitter.value !== "confirm")
    return;
  event.preventDefault();
  const id = eligibleRunAction(deleteRun);
  if (!id || !deleteRunDialog.open) return;
  deleteRunDialog.close();
  refreshRun.focus();
  const missing = "No run with this ID is available for deletion.";
  void mutate(
    "run-deletion",
    (proof) => api.POST("/v1/runs/delete", { ...proof, body: { run_id: id } }),
    (data, current) => {
      if (data.run_id !== id) throw new Error("Deletion run mismatch");
      if (!current) return;
      window.history.replaceState(null, "", "#run");
      navigate(true);
      message("run-deletion-message", "Run deleted.", "success");
    },
    missing,
    undefined,
    (reply, current) => {
      if (!current) return;
      const feedback =
        reply?.response.status === 409
          ? "Wait for the run to finish before deleting it."
          : reply && reply.response.status < 500
            ? apiError(reply, missing)
            : "Deletion could not be confirmed. Review the run status before retrying.";
      message("run-deletion-message", feedback, "error");
      void loadReport(id);
    },
  );
});

function navigate(focus = false) {
  if (!session) return;
  const route = parseRoute(window.location.hash);
  navigationVersion += 1;
  report?.abort();
  report = undefined;
  agents.clear();
  historyView.clear();
  releaseBuilder.clear();
  evaluations.clear();
  catalog.visit(route.view);
  clearReports();
  const section = route.view === "standings" ? "scoreboard" : route.view;
  for (const node of views) node.hidden = node.dataset["view"] !== section;
  markCurrentRoute(section === "run" ? "scoreboard" : section);
  if (route.view === "run") {
    input("run-id").value = route.id ?? "";
    required("run-lookup", HTMLDetailsElement).open = !route.id;
    if (route.id) void loadReport(route.id);
  }
  if (route.view === "agents") agents.open(route.id);
  if (route.view === "scoreboard") scoreboard.open(route.id);
  if (route.view === "standings") scoreboard.openRelease(route.id);
  if (route.view === "evaluations") evaluations.open(route.id);
  if (route.view === "publish") {
    void releaseBuilder.load();
    void historyView.load();
  }
  const heading =
    route.view === "evaluations"
      ? element(
          !route.id
            ? "evaluation-history-heading"
            : route.id === "new"
              ? "evaluation-plan-heading"
              : "evaluation-detail-heading",
        )
      : element(`heading-${section}`);
  const title = heading.textContent?.trim();
  document.title = title ? `${title} · Ainigma Range` : "Ainigma Range";
  if (
    focus ||
    view !== section ||
    section === "agents" ||
    section === "evaluations" ||
    section === "run"
  )
    heading.focus();
  view = section;
}

form("find-run").addEventListener("submit", (event) => {
  event.preventDefault();
  const id = readUuid("run-id", "run-message");
  if (!id) return;
  const hash = `#run/${id}`;
  if (window.location.hash === hash) void loadReport(id);
  else window.location.hash = hash;
});

window.addEventListener("hashchange", () => navigate());
document.querySelector(".skip-link")?.addEventListener("click", (event) => {
  event.preventDefault();
  element("main").focus();
});
void restoreSession();
