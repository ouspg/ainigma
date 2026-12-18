import { createRangeClient, type components } from "@ainigma/range-client";

import { setupAgents } from "./agents.ts";
import { setupBenchmark } from "./benchmark.ts";
import { setupEvaluations } from "./evaluations.ts";
import { setupCatalog } from "./catalog.ts";
import { setupComparison } from "./comparison.ts";
import { setupEvidence, setupHistory } from "./history.ts";
import {
  controls,
  details,
  element,
  form,
  input,
  markCurrentRoute,
  message,
  required,
  routeLink,
  setDetails,
} from "./dom.ts";
import { count, parseRoute, runStatus, timestamp, uuid, type View } from "./format.ts";
import { apiError, type Binding, type Mutation, type Reply, type Request } from "./operations.ts";
import { setupReleaseBuilder } from "./release-builder.ts";
import {
  runSummary,
  runTiming,
  runUsage,
  standingColumns,
  standingConfigurationColumns,
} from "./run-evidence.ts";
import { followingMessage, followRun, retryingMessage } from "./run-follow.ts";
import {
  activityEventLimit,
  activityRows,
  emptyTraceState,
  mergeTracePage,
  streamEventLimit,
  streamEventView,
  tracePageLoopLimit,
  tracePageSize,
  type ActivityEvent,
  type StreamEvent,
  type TraceState,
} from "./run-trace.ts";
import { setupScoreboard } from "./scoreboard-view.ts";

type Session = components["schemas"]["Session"];
type Run = components["schemas"]["Run"];
type RunEvent = components["schemas"]["RunEvent"];
type Standing = components["schemas"]["Standing"];
type Standings = components["schemas"]["Standings"];
type ActiveSession = { identity: Session; controller: AbortController };
const api = createRangeClient(window.location.origin);
const signin = element("signin");
const workspace = element("workspace");
const topbar = element("topbar");
const login = form("login");
const loginControls = controls("login");
const views = document.querySelectorAll<HTMLElement>("[data-view]");
const signOut = required("sign-out", HTMLButtonElement);
const refreshRun = required("refresh-run", HTMLButtonElement);
const cancelRun = required("cancel-run", HTMLButtonElement);
const cancelRunDialog = required("cancel-run-dialog", HTMLDialogElement);
const streamDetails = required("run-stream-details", HTMLDetailsElement);
const telemetryDetails = required("run-telemetry-details", HTMLDetailsElement);
const channel = new BroadcastChannel("ainigma-operator-session");

let session: ActiveSession | undefined;
let auth: AbortController | undefined;
let report: AbortController | undefined;
let liveRun: AbortController | undefined;
let streamTrace: TraceState<StreamEvent> = emptyTraceState<StreamEvent>();
let telemetryTrace: TraceState<ActivityEvent> = emptyTraceState<ActivityEvent>();
let expiryTimer: number | undefined;
let view: View | undefined;
let navigationVersion = 0;
let pendingMutation: Mutation | undefined;
let cancellableRun: string | undefined;
let checkingExpiry = false;
const signedIn = () => session !== undefined && validSession(session);
const agents = setupAgents(api, readAuthorized, mutate, signedIn);
const scoreboard = setupScoreboard(api, readAuthorized);
const standingGroups = ["standings", "provisional", "cancelled"] as const;
const benchmark = setupBenchmark(api, readAuthorized);
const catalog = setupCatalog(api, readAuthorized, mutate, signedIn);
const historyView = setupHistory(api, readAuthorized);
const releaseBuilder = setupReleaseBuilder(api, readAuthorized, mutate, (selectedRelease) => {
  void historyView.load({ selectedRelease });
});
const evaluations = setupEvaluations(api, readAuthorized, mutate, catalog.getDraft);
catalog.onSelection(evaluations.selectionChanged);
const evidence = setupEvidence(api, readAuthorized);
const comparison = setupComparison((release) => {
  const route = parseRoute(window.location.hash);
  return (
    session !== undefined &&
    validSession(session) &&
    route.view === "standings" &&
    route.id === release
  );
});

function syncRunControls() {
  refreshRun.setAttribute("aria-disabled", String(report !== undefined));
  cancelRun.hidden = cancellableRun === undefined;
  cancelRun.disabled = pendingMutation !== undefined;
}

function clearRun() {
  liveRun?.abort();
  liveRun = undefined;
  streamTrace = emptyTraceState<StreamEvent>();
  telemetryTrace = emptyTraceState<ActivityEvent>();
  evidence.clear();
  cancellableRun = undefined;
  cancelRunDialog.close();
  element("cancel-run-id").textContent = "";
  syncRunControls();
  element("run-result").hidden = true;
  for (const id of [
    "run-metrics",
    "run-stage-rows",
    "run-identities",
    "run-timing",
    "run-usage",
    "run-activity-events",
    "run-stream-events",
    "run-telemetry-events",
  ])
    element(id).replaceChildren();
  for (const id of ["run-activity-events", "run-stream-events", "run-telemetry-events"])
    element(id).hidden = true;
  message("run-activity-message", "");
  message("run-live-message", "");
  message("run-stream-message", "");
  message("run-telemetry-message", "");
  element("run-standings").removeAttribute("href");
  element("run-agent").removeAttribute("href");
}

function clearReports() {
  clearRun();
  streamDetails.open = false;
  telemetryDetails.open = false;
  element("run-actions").hidden = true;
  message("run-cancellation-message", "");
  message("run-message", "");
  comparison.clear();
  benchmark.clear();
  for (const group of standingGroups) {
    element(`${group}-result`).hidden = true;
    for (const part of ["rows", "count", "empty"]) element(`${group}-${part}`).replaceChildren();
  }
  message("standings-message", "");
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
  workspace.hidden = true;
  topbar.hidden = true;
  signin.hidden = !showSignin;
  loginControls.disabled = false;
  for (const id of ["login", "find-run", "find-standings"]) form(id).reset();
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

function unlock(identity: Session) {
  const current = { identity, controller: new AbortController() };
  session = current;
  scheduleExpiry(current);
  if (session !== current) return;
  signin.hidden = true;
  workspace.hidden = false;
  topbar.hidden = false;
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

const targetStatus: Record<Run["target_state"], string> = {
  not_requested: "Not requested",
  queued: "Queued",
  provisioning: "Provisioning",
  ready: "Ready",
  stopping: "Cleanup pending",
  stopped: "Stopped",
  expired: "Expired",
  failed: "Failed",
};

function showRun(run: Run) {
  const metrics: [string, string][] = [
    ["Target", targetStatus[run.target_state]],
    ...runSummary.map(([label, value]): [string, string] => [label, value(run)]),
  ];
  element("run-metrics").replaceChildren(
    ...metrics.map(([label, value]) => {
      const card = document.createElement("div");
      card.className = "card metric";
      const title = document.createElement("span");
      const amount = document.createElement("strong");
      title.textContent = label;
      amount.textContent = value;
      card.append(title, amount);
      return card;
    }),
  );
  element("run-stage-rows").replaceChildren(
    ...run.stages.map((stage) => {
      const row = document.createElement("tr");
      const name = document.createElement("th");
      name.scope = "row";
      name.className = "mono";
      name.textContent = stage.stage_key;
      row.append(name);
      row.insertCell().textContent = count(stage.weight);
      row.insertCell().textContent = stage.solved ? "Solved" : "Unsolved";
      return row;
    }),
  );
  const identities: [string, string][] = [
    ["Run ID", run.run_id],
    ["Release ID", run.release_id],
    ["Agent", run.agent_name],
    ["Agent ID", run.agent_id],
    ["Task ID", run.task_id],
    ["Instance ID", run.instance_id ?? "Unavailable"],
    ["Started", timestamp(run.started_at)],
    ["Deadline", timestamp(run.deadline_at)],
    ["Target requested", timestamp(run.requested_at)],
    ["Target ready", timestamp(run.ready_at)],
    ["Solved", timestamp(run.solved_at)],
  ];
  if (run.reason) identities.push(["Reason", run.reason]);
  setDetails("run-identities", identities);
  setDetails(
    "run-timing",
    runTiming.map(([label, value]) => [label, value(run)]),
  );
  setDetails(
    "run-usage",
    runUsage.map(([label, value]) => [label, value(run)]),
  );
  required("run-standings", HTMLAnchorElement).href = `#standings/${run.release_id}`;
  required("run-agent", HTMLAnchorElement).href = `#agents/${run.agent_id}`;
  element("run-result").hidden = false;
  if (run.status !== "running" && cancelRunDialog.open) cancelRunDialog.close();
  cancellableRun = run.status === "running" ? run.run_id : undefined;
  syncRunControls();
}

const activityActions: Record<RunEvent["action"], string> = {
  start: "Run started",
  target: "Target requested",
  issue_ingress_ticket: "Ingress ticket issued",
  submit: "Answer attempt recorded",
  snapshot: "Measurement snapshot recorded",
  completed: "Run completed",
  cancelled: "Run cancelled",
  expired: "Run expired",
};

const activityActors: Record<RunEvent["actor"], string> = {
  agent: "Agent",
  operator: "Operator",
  system: "System",
};

function showRunActivity(events: readonly RunEvent[]) {
  const list = element("run-activity-events");
  list.replaceChildren(
    ...events.map((event) => {
      const row = document.createElement("li");
      const summary = document.createElement("div");
      summary.className = "record-heading";
      const action = document.createElement("strong");
      action.textContent = activityActions[event.action];
      const details = document.createElement("span");
      details.className = "hint";
      const time = document.createElement("time");
      time.dateTime = event.occurred_at;
      time.textContent = timestamp(event.occurred_at);
      details.append(activityActors[event.actor], " · ", time);
      summary.append(action, details);
      row.append(summary);
      return row;
    }),
  );
  list.hidden = events.length === 0;
  const countLabel =
    events.length === 1 ? "1 event" : `${count(events.length)} events · Newest first`;
  message("run-activity-message", events.length ? countLabel : "No activity recorded.");
}

function setTraceMessage(
  id: string,
  value: string,
  tone: "error" | "success" | "neutral" = "neutral",
) {
  const node = element(id);
  if (node.textContent !== value || node.dataset["tone"] !== tone) message(id, value, tone);
}

function showTraceCount(
  kind: "stream" | "telemetry",
  { total, events }: TraceState<StreamEvent | ActivityEvent>,
) {
  const suffix =
    total > events.length ? ` · Showing latest ${count(events.length)} of ${count(total)}` : "";
  setTraceMessage(
    `run-${kind}-message`,
    total
      ? `${count(total)} ${total === 1 ? "event" : "events"} · Oldest first${suffix}`
      : "No events recorded.",
  );
}

function renderStream() {
  const list = element("run-stream-events");
  const items = document.createDocumentFragment();
  for (const event of streamTrace.events.slice(list.childElementCount)) {
    const view = streamEventView(event);
    const item = document.createElement("li");
    const heading = document.createElement("div");
    heading.className = "record-heading";
    const title = document.createElement("strong");
    const meta = document.createElement("span");
    title.textContent = view.heading;
    meta.className = "hint";
    meta.textContent = view.meta;
    heading.append(title, meta);
    item.append(heading);
    if (view.text !== null) {
      const text = document.createElement("p");
      text.className = "trace-text";
      text.textContent = view.text;
      item.append(text);
    }
    items.append(item);
  }
  list.append(items);
  list.hidden = streamTrace.events.length === 0;
}

function renderTelemetry() {
  const list = element("run-telemetry-events");
  const rows = activityRows(telemetryTrace.events);
  const items = document.createDocumentFragment();
  for (const row of rows) {
    const item = document.createElement("li");
    const heading = document.createElement("div");
    heading.className = "record-heading";
    const title = document.createElement("strong");
    const phase = document.createElement("span");
    title.textContent = row.heading;
    phase.className = "hint";
    phase.textContent = row.phase;
    heading.append(title, phase);
    const values = document.createElement("dl");
    values.append(...details(row.details));
    item.append(heading, values);
    items.append(item);
  }
  list.replaceChildren(items);
  list.hidden = rows.length === 0;
}

// Keep polling the trace cursors, but only build the long lists when inspected.
streamDetails.addEventListener("toggle", () => {
  if (streamDetails.open) renderStream();
});
telemetryDetails.addEventListener("toggle", () => {
  if (telemetryDetails.open) renderTelemetry();
});

function showStandingGroup(
  group: (typeof standingGroups)[number],
  runs: readonly Standing[],
  total: number,
) {
  const rows = runs.map((run) => {
    const row = document.createElement("tr");
    if (group === "standings") row.insertCell().textContent = count(run.rank);
    row.insertCell().append(benchmark.choice(run));
    for (const [, value] of standingConfigurationColumns) {
      const cell = row.insertCell();
      cell.className = "standing-configuration";
      cell.textContent = value(run);
    }
    for (const [, value] of standingColumns) row.insertCell().textContent = value(run);
    const task = row.insertCell();
    task.className = "task-id mono";
    task.textContent = run.task_id;
    row.insertCell().append(routeLink(`#run/${run.run_id}`, run.run_id));
    return row;
  });
  element(`${group}-rows`).replaceChildren(...rows);
  element(`${group}-table`).hidden = rows.length === 0;
  element(`${group}-result`).hidden = false;
  const empty = element(`${group}-empty`);
  empty.hidden = rows.length > 0;
  empty.textContent = "No runs in this group.";
  element(`${group}-count`).textContent =
    total > rows.length
      ? `${count(rows.length)} of ${count(total)} shown`
      : `${count(total)} ${total === 1 ? "run" : "runs"}`;
}

function showStandings(standings: Standings, release: string) {
  const groups = [
    ["standings", standings.runs, standings.total_ranked],
    ["provisional", standings.provisional, standings.total_provisional],
    ["cancelled", standings.cancelled, standings.total_cancelled],
  ] as const;
  if (
    groups.some(
      ([group, runs, total]) =>
        total < runs.length ||
        runs.some(
          (run) =>
            run.release_id !== release ||
            (group === "standings" ? run.rank == null : run.rank != null),
        ),
    )
  )
    throw new Error("Standing groups do not match the release");
  for (const [group, runs, total] of groups) showStandingGroup(group, runs, total);
  comparison.show(standings.runs, release);
  message("standings-message", "Release standings loaded.");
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

async function loadRunStream(
  id: string,
  proof: Binding,
  current: (response?: Response) => boolean,
): Promise<"continue" | "retry" | "stop"> {
  if (!current()) return "stop";
  try {
    for (let page = 0; page < tracePageLoopLimit; page += 1) {
      if (!current()) return "stop";
      const before = streamTrace;
      const result = await api.GET("/v1/runs/{run_id}/stream", {
        ...proof,
        params: {
          path: { run_id: id },
          query: before.cursor === undefined ? {} : { after: before.cursor },
        },
      });
      if (!current(result.response)) return "stop";
      if (!result.data) {
        if (result.response.status === 403 || result.response.status === 404) {
          clearRun();
          message("run-message", apiError(result, "No run with this ID is available."), "error");
          return "stop";
        }
        setTraceMessage(
          "run-stream-message",
          apiError(result, "Live stream is unavailable."),
          "error",
        );
        return "retry";
      }
      streamTrace = mergeTracePage(before, result.data, streamEventLimit);
      showTraceCount("stream", streamTrace);
      if (streamDetails.open && before.total !== streamTrace.total) renderStream();
      if (result.data.next_after === null) return "continue";
      if (streamTrace.cursor === before.cursor) return "continue";
    }
    return "continue";
  } catch {
    if (!current()) return "stop";
    setTraceMessage("run-stream-message", "Live stream is temporarily unavailable.", "error");
    return "retry";
  }
}

async function loadRunTelemetry(
  id: string,
  proof: Binding,
  current: (response?: Response) => boolean,
  drain: boolean,
): Promise<"continue" | "retry" | "stop"> {
  if (!current()) return "stop";
  try {
    for (let page = 0; page < tracePageLoopLimit; page += 1) {
      if (!current()) return "stop";
      const before = telemetryTrace;
      const result = await api.GET("/v1/runs/{run_id}/telemetry", {
        ...proof,
        params: {
          path: { run_id: id },
          query: before.cursor === undefined ? {} : { after: before.cursor },
        },
      });
      if (!current(result.response)) return "stop";
      if (!result.data) {
        if (result.response.status === 403 || result.response.status === 404) {
          clearRun();
          message("run-message", apiError(result, "No run with this ID is available."), "error");
          return "stop";
        }
        setTraceMessage(
          "run-telemetry-message",
          apiError(result, "Telemetry activity is unavailable."),
          "error",
        );
        return "retry";
      }
      telemetryTrace = mergeTracePage(before, result.data, activityEventLimit);
      showTraceCount("telemetry", telemetryTrace);
      if (telemetryDetails.open && before.total !== telemetryTrace.total) renderTelemetry();
      if (result.data.next_after === null) return "continue";
      if (telemetryTrace.cursor === before.cursor) return "continue";
      if (!drain && result.data.events.length < tracePageSize) return "continue";
    }
    return "continue";
  } catch {
    if (!current()) return "stop";
    setTraceMessage(
      "run-telemetry-message",
      "Telemetry activity is temporarily unavailable.",
      "error",
    );
    return "retry";
  }
}

function showRunStatus(run: Run) {
  const status = `${runStatus[run.status]} · Target ${targetStatus[run.target_state].toLowerCase()}`;
  if (element("run-message").textContent !== status) message("run-message", status);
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
        const stream = await loadRunStream(id, proof, current);
        if (stream === "stop") return "stop";
        const telemetry = await loadRunTelemetry(id, proof, current, closed);
        if (telemetry === "stop") return "stop";
        const incomplete = activity === "retry" || stream === "retry" || telemetry === "retry";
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

async function loadReport(kind: "run" | "standings", id: string) {
  const current = session;
  const hash = window.location.hash;
  if (!current || !validSession(current)) return;
  report?.abort();
  const controller = new AbortController();
  report = controller;
  if (kind === "run") {
    clearRun();
    element("run-actions").hidden = false;
  } else clearReports();
  const status = `${kind}-message`;
  message(status, kind === "run" ? "Loading run…" : "Loading standings…");
  const proof = binding(current, AbortSignal.any([current.controller.signal, controller.signal]));
  const isCurrent = (response?: Response) =>
    report === controller && hash === window.location.hash && validSession(current, response);
  try {
    if (kind === "run") {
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
        message("run-stream-message", "Loading live stream…");
        message("run-telemetry-message", "Loading telemetry activity…");
        const activity = await loadRunActivity(id, proof, isCurrent);
        if (activity === "stop") return;
        const closed = run.status !== "running";
        const stream = await loadRunStream(id, proof, isCurrent);
        if (stream === "stop") return;
        const telemetry = await loadRunTelemetry(id, proof, isCurrent, closed);
        if (telemetry === "stop") return;
        if (!closed && isCurrent())
          followRunDetails(
            id,
            current,
            hash,
            activity === "retry" || stream === "retry" || telemetry === "retry"
              ? "retry"
              : "continue",
          );
      } else message(status, apiError(result, "No run with this ID is available."), "error");
    } else {
      const result = await api.GET("/v1/standings/{release_id}", {
        ...proof,
        params: { path: { release_id: id } },
      });
      if (!isCurrent(result.response)) return;
      if (result.data) {
        showStandings(result.data, id);
        void updateExpiry(current);
      } else message(status, apiError(result, "No release with this ID is available."), "error");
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

function eligibleCancellation() {
  const route = parseRoute(window.location.hash);
  if (
    route.view === "run" &&
    route.id === cancellableRun &&
    !pendingMutation &&
    session &&
    validSession(session)
  )
    return cancellableRun;
  return undefined;
}

refreshRun.addEventListener("click", () => {
  const route = parseRoute(window.location.hash);
  if (route.view === "run" && route.id && !report) void loadReport("run", route.id);
});

cancelRun.addEventListener("click", () => {
  const id = eligibleCancellation();
  if (!id) return;
  element("cancel-run-id").textContent = id;
  cancelRunDialog.showModal();
});

required("keep-run", HTMLButtonElement).addEventListener("click", () => cancelRunDialog.close());

form("confirm-run-cancellation").addEventListener("submit", (event) => {
  event.preventDefault();
  const id = eligibleCancellation();
  if (!id || !cancelRunDialog.open) return;
  cancelRunDialog.close();
  refreshRun.focus();
  cancellableRun = undefined;
  void mutate(
    "run-cancellation",
    (proof) => api.POST("/v1/runs/cancel", { ...proof, body: { run_id: id } }),
    (data, stillOnView) => {
      if (!stillOnView) return;
      if (data.run_id !== id) throw new Error("Cancellation run mismatch");
      message("run-cancellation-message", "Run cancelled.", "success");
      void loadReport("run", id);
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
        void loadReport("run", id);
      } else if (status === 409 || status === 410) {
        message("run-cancellation-message", "The run has already closed.", "error");
        void loadReport("run", id);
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
  for (const node of views) node.hidden = node.dataset["view"] !== route.view;
  markCurrentRoute(route.view);
  if (focus || view !== route.view || route.view === "agents" || route.view === "evaluations")
    element(`heading-${route.view}`).focus();
  view = route.view;
  if (route.view === "run" || route.view === "standings") {
    input(route.view === "run" ? "run-id" : "release-id").value = route.id ?? "";
    if (route.id) void loadReport(route.view, route.id);
  }
  if (route.view === "agents") agents.open(route.id);
  if (route.view === "scoreboard") scoreboard.open(route.id);
  if (route.view === "evaluations") evaluations.open(route.id);
  if (route.view === "publish") {
    void releaseBuilder.load();
    void historyView.load();
  }
}

for (const kind of ["run", "standings"] as const) {
  form(`find-${kind}`).addEventListener("submit", (event) => {
    event.preventDefault();
    const id = readUuid(kind === "run" ? "run-id" : "release-id", `${kind}-message`);
    if (!id) return;
    const hash = `#${kind}/${id}`;
    if (window.location.hash === hash) void loadReport(kind, id);
    else window.location.hash = hash;
  });
}

window.addEventListener("hashchange", () => navigate());
document.querySelector(".skip-link")?.addEventListener("click", (event) => {
  event.preventDefault();
  element("main").focus();
});
void restoreSession();
