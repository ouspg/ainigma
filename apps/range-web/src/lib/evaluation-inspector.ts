import { details } from "./dom.ts";
import type { LiveTelemetryView, LiveTrialView, TraceAvailability } from "./evaluation-live.ts";
import { count, duration, hitRate, timestamp } from "./format.ts";
import {
  conversationEntries,
  httpRequestDiagnostics,
  reasonPreview,
  toolCodeLabel,
  type ActivityRowView,
  type StreamEventView,
} from "./run-trace.ts";

type HttpRow = Extract<ActivityRowView, { kind: "http" }>;
type HttpExchange = NonNullable<HttpRow["http"]["exchange"]>;

const unavailableBodyLabels: Record<
  NonNullable<HttpExchange["request_body_unavailable"]>,
  string
> = {
  binary: "Binary body unavailable",
  encoded: "Encoded body unavailable",
  filtered: "Filtered during capture",
  incomplete: "Incomplete transfer",
};

const tabs = [
  ["conversation", "Conversation"],
  ["http", "HTTP requests"],
  ["activity", "Tools & inference"],
  ["prompt", "System prompt"],
] as const;

const requestMetadata = new Set([
  "Outcome",
  "Session",
  "Attempt",
  "Parent attempt",
  "Started",
  "Ended",
]);

function paragraph(className: string, value = "") {
  const node = document.createElement("p");
  node.className = className;
  node.textContent = value;
  return node;
}

function updateText(node: Node, value: string) {
  if (node.textContent !== value) node.textContent = value;
}

function updateStatus(node: HTMLElement, status: TraceAvailability, value: string) {
  const problem = status === "retry" || status === "unavailable";
  node.className = problem ? "feedback" : "hint";
  node.dataset["tone"] = problem ? "error" : "neutral";
  node.hidden = !value;
  updateText(node, value);
}

function telemetryNotice(trace: LiveTelemetryView, empty: string, hasRows: boolean) {
  if (trace.status !== "ready") return trace.message;
  if (trace.total > trace.retained) {
    return hasRows ? trace.message : `${empty} in retained telemetry. ${trace.message}`;
  }
  return hasRows ? "" : `${empty} recorded.`;
}

function traceList() {
  const list = document.createElement("ol");
  list.className = "record-list trace-list evaluation-inspector-list";
  list.setAttribute("role", "list");
  return list;
}

function streamEntryKey(row: StreamEventView) {
  return `${row.session_id}:${row.sequence}:${row.kind}:${row.iteration ?? ""}`;
}

function conversationItem(row: StreamEventView, open = false) {
  const item = document.createElement("li");
  item.className = `trace-entry trace-entry-`;
  item.dataset["kind"] = row.kind;
  const collapsible = row.text !== null;
  const content = collapsible ? document.createElement("details") : document.createElement("div");
  if (content instanceof HTMLDetailsElement) {
    content.open = open;
    content.className = "trace-details";
    content.dataset["entry"] = streamEntryKey(row);
  }
  const header = collapsible ? document.createElement("summary") : document.createElement("div");
  header.className = "record-heading";
  const title = document.createElement("strong");
  title.textContent = row.heading;
  const meta = document.createElement("span");
  meta.className = "hint";
  meta.textContent = row.meta;
  header.append(title, meta);
  if (row.text !== null && (row.kind === "iteration_end" || row.kind === "session_end")) {
    const preview = document.createElement("span");
    preview.className = "trace-reason-preview";
    preview.textContent = reasonPreview(row.text);
    header.append(preview);
  }
  content.append(header);
  if (row.text !== null) {
    const body = document.createElement("pre");
    body.className =
      row.kind === "tool_call" || row.kind === "tool_result"
        ? "trace-text trace-tool-text"
        : "trace-text trace-message-text";
    body.tabIndex = 0;
    body.textContent = row.text;
    content.append(body);
  }
  item.append(content);
  return item;
}

type ActivityStats = {
  count: number;
  success: number;
  failed: number;
  open: number;
  durationMs: number;
  measured: number;
  maxMs: number | null;
};

function emptyActivityStats(): ActivityStats {
  return { count: 0, success: 0, failed: 0, open: 0, durationMs: 0, measured: 0, maxMs: null };
}

function addActivity(stats: ActivityStats, row: ActivityRowView) {
  stats.count += 1;
  if (row.outcome === "success") stats.success += 1;
  else if (row.outcome === "unknown") stats.open += 1;
  else stats.failed += 1;
  if (row.duration_ms !== null) {
    stats.durationMs += row.duration_ms;
    stats.measured += 1;
    stats.maxMs = Math.max(stats.maxMs ?? 0, row.duration_ms);
  }
}

function statsCells(stats: ActivityStats) {
  return [
    count(stats.count),
    count(stats.success),
    count(stats.failed),
    count(stats.open),
    stats.measured > 0 ? duration(stats.durationMs) : "—",
    stats.measured > 0 ? duration(stats.durationMs / stats.measured) : "—",
    stats.maxMs === null ? "—" : duration(stats.maxMs),
  ];
}

function summaryItem(label: string, stats: ActivityStats, unit: string) {
  const item = document.createElement("div");
  const term = document.createElement("dt");
  term.textContent = label;
  const value = document.createElement("dd");
  const parts = [`${count(stats.count)} ${unit}${stats.count === 1 ? "" : "s"}`];
  if (stats.measured > 0) parts.push(duration(stats.durationMs));
  if (stats.failed > 0) parts.push(`${count(stats.failed)} failed`);
  if (stats.open > 0) parts.push(`${count(stats.open)} open`);
  value.textContent = parts.join(" · ");
  item.append(term, value);
  return item;
}

function appendCells(row: HTMLTableRowElement, values: readonly string[]) {
  for (const value of values) row.insertCell().textContent = value;
}

function activityTable(
  label: string,
  columns: readonly string[],
  rows: readonly { label: string; detail?: string; stats: ActivityStats }[],
) {
  const wrapper = document.createElement("div");
  wrapper.className = "table-wrap evaluation-activity-table";
  const table = document.createElement("table");
  table.setAttribute("aria-label", label);
  const head = table.createTHead().insertRow();
  for (const column of columns) {
    const cell = document.createElement("th");
    cell.scope = "col";
    cell.textContent = column;
    head.append(cell);
  }
  const body = table.createTBody();
  for (const row of rows) {
    const line = body.insertRow();
    const name = line.insertCell();
    const title = document.createElement("strong");
    title.textContent = row.label;
    name.append(title);
    if (row.detail) {
      const detail = document.createElement("span");
      detail.className = "hint evaluation-activity-detail";
      detail.textContent = row.detail;
      name.append(detail);
    }
    appendCells(line, statsCells(row.stats));
  }
  wrapper.append(table);
  return wrapper;
}

function activityOverview(rows: readonly ActivityRowView[]) {
  const tools = emptyActivityStats();
  const inference = emptyActivityStats();
  const toolGroups = new Map<string, { label: string; stats: ActivityStats }>();
  const inferenceGroups = new Map<
    string,
    { label: string; detail: string; stats: ActivityStats }
  >();
  for (const row of rows) {
    if (row.kind === "http") continue;
    if (row.kind === "tool") {
      addActivity(tools, row);
      const key = row.tool_code ?? "unknown";
      let group = toolGroups.get(key);
      if (!group) {
        group = { label: toolCodeLabel(row.tool_code), stats: emptyActivityStats() };
        toolGroups.set(key, group);
      }
      addActivity(group.stats, row);
      continue;
    }
    addActivity(inference, row);
    const provider = row.provider ?? "Unknown";
    const model = row.model ?? "Unknown";
    const key = `${provider}\u0000${model}`;
    let group = inferenceGroups.get(key);
    if (!group) {
      group = { label: model, detail: provider, stats: emptyActivityStats() };
      inferenceGroups.set(key, group);
    }
    addActivity(group.stats, row);
  }
  const byCount = (
    left: { label: string; stats: ActivityStats },
    right: { label: string; stats: ActivityStats },
  ) => right.stats.count - left.stats.count || left.label.localeCompare(right.label);
  return {
    tools,
    inference,
    toolGroups: [...toolGroups.values()].toSorted(byCount),
    inferenceGroups: [...inferenceGroups.values()].toSorted(byCount),
  };
}

type UsageTotals = {
  seen: number;
  withUsage: number;
  input_tokens: number | null;
  output_tokens: number | null;
  cache_read_tokens: number | null;
  cache_write_tokens: number | null;
  reasoning_tokens: number | null;
  tool_calls: number | null;
  cache_hit_percent: number | null;
};

function eventUsage(rows: readonly ActivityRowView[]): UsageTotals {
  const keys = [
    "input_tokens",
    "output_tokens",
    "cache_read_tokens",
    "cache_write_tokens",
    "reasoning_tokens",
    "tool_calls",
  ] as const;
  const sums = new Map<(typeof keys)[number], number>(keys.map((key) => [key, 0]));
  const measured = new Map<(typeof keys)[number], number>(keys.map((key) => [key, 0]));
  let seen = 0;
  let withUsage = 0;
  for (const row of rows) {
    if (row.kind !== "inference") continue;
    seen += 1;
    let rowMeasured = false;
    for (const key of keys) {
      const value = row[key];
      if (value === null) continue;
      rowMeasured = true;
      sums.set(key, sums.get(key)! + value);
      measured.set(key, measured.get(key)! + 1);
    }
    if (rowMeasured) withUsage += 1;
  }
  const value = (key: (typeof keys)[number]) =>
    (measured.get(key) ?? 0) > 0 ? sums.get(key)! : null;
  const input = value("input_tokens");
  const cacheRead = value("cache_read_tokens");
  const cacheHit =
    input !== null && cacheRead !== null && input > 0 ? (cacheRead * 100) / input : null;
  return {
    seen,
    withUsage,
    input_tokens: input,
    output_tokens: value("output_tokens"),
    cache_read_tokens: cacheRead,
    cache_write_tokens: value("cache_write_tokens"),
    reasoning_tokens: value("reasoning_tokens"),
    tool_calls: value("tool_calls"),
    cache_hit_percent: cacheHit,
  };
}

function renderInferenceUsage(
  usage: LiveTrialView["usage"],
  status: TraceAvailability,
  statusMessage: string,
  rows: readonly ActivityRowView[],
) {
  const section = document.createElement("section");
  section.className = "evaluation-inference-usage";
  const heading = document.createElement("h4");
  heading.textContent = "Inference usage";
  section.append(heading);
  const events = eventUsage(rows);
  const hasRecorded =
    usage !== null &&
    [
      usage.input_tokens,
      usage.output_tokens,
      usage.cache_read_tokens,
      usage.cache_write_tokens,
      usage.reasoning_tokens,
      usage.tool_calls,
    ].some((value) => value !== null);
  const effective = hasRecorded
    ? {
        input_tokens: usage.input_tokens,
        output_tokens: usage.output_tokens,
        cache_read_tokens: usage.cache_read_tokens,
        cache_write_tokens: usage.cache_write_tokens,
        reasoning_tokens: usage.reasoning_tokens,
        tool_calls: usage.tool_calls,
        cache_hit_percent: usage.cache_hit_percent,
      }
    : events.withUsage > 0
      ? events
      : null;
  if (!effective) {
    section.append(
      paragraph(
        status === "retry" || status === "unavailable" ? "feedback" : "hint",
        statusMessage || "No inference usage recorded yet.",
      ),
    );
    if (status === "retry" || status === "unavailable") {
      const message = section.lastElementChild as HTMLElement;
      message.dataset["tone"] = "error";
    }
    return section;
  }
  const uncached =
    effective.input_tokens === null || effective.cache_read_tokens === null
      ? null
      : effective.input_tokens - effective.cache_read_tokens;
  const grid = document.createElement("dl");
  grid.className = "evaluation-usage-grid";
  grid.append(
    ...details([
      ["Input tokens", count(effective.input_tokens)],
      ["Uncached input", count(uncached)],
      ["Output tokens", count(effective.output_tokens)],
      ["Reasoning tokens", count(effective.reasoning_tokens)],
      ["Cache read", count(effective.cache_read_tokens)],
      ["Cache write", count(effective.cache_write_tokens)],
      ["Cache hit", hitRate(effective.cache_hit_percent, effective.input_tokens)],
      ["Tool calls", count(effective.tool_calls)],
    ]),
  );
  section.append(grid);
  if (!hasRecorded) {
    const coverage =
      events.withUsage < events.seen
        ? ` · ${count(events.withUsage)} of ${count(events.seen)} inference requests reported usage`
        : "";
    section.append(
      paragraph("hint", `From recorded inference events${coverage}; run usage not reported yet.`),
    );
  } else if (status === "retry" && statusMessage) section.append(paragraph("hint", statusMessage));
  return section;
}

function renderActivityOverview(
  rows: readonly ActivityRowView[],
  usage: LiveTrialView["usage"],
  usageStatus: TraceAvailability,
  usageMessage: string,
) {
  const container = document.createElement("div");
  container.className = "evaluation-activity-overview";
  container.append(renderInferenceUsage(usage, usageStatus, usageMessage, rows));
  if (!rows.length) return container;
  const overview = activityOverview(rows);
  const summary = document.createElement("dl");
  summary.className = "evaluation-activity-summary";
  summary.append(
    summaryItem("Inference", overview.inference, "request"),
    summaryItem("Tool calls", overview.tools, "call"),
  );
  container.append(summary);
  if (overview.toolGroups.length) {
    const heading = document.createElement("h4");
    heading.textContent = "Tool calls by type";
    container.append(
      heading,
      activityTable(
        "Tool calls by type",
        ["Tool", "Calls", "Success", "Failed", "Open", "Total", "Mean", "Max"],
        overview.toolGroups,
      ),
    );
  }
  if (overview.inferenceGroups.length) {
    const heading = document.createElement("h4");
    heading.textContent = "Inference by model";
    container.append(
      heading,
      activityTable(
        "Inference by model",
        ["Model", "Requests", "Success", "Failed", "Open", "Total", "Mean", "Max"],
        overview.inferenceGroups,
      ),
    );
  }
  return container;
}

function httpValues(row: HttpRow) {
  const http = row.http;
  return [
    http.method,
    http.exchange?.url ?? http.destination,
    http.status === null ? "Unknown" : String(http.status),
    duration(http.duration_ms),
    count(http.request_bytes),
    count(http.response_bytes),
  ];
}

function queryParameters(url: string): [string, string][] | null {
  try {
    return [...new URL(url).searchParams];
  } catch {
    return null;
  }
}

function exchangePairs(pairs: readonly (readonly [string, string])[] | null) {
  if (!pairs) return paragraph("hint", "Unavailable");
  if (!pairs.length) return paragraph("hint", "None");
  const list = document.createElement("dl");
  list.className = "evaluation-exchange-pairs";
  list.append(
    ...details(pairs.map(([name, value]) => [name || "(empty name)", value || "(empty value)"])),
  );
  return list;
}

function exchangeBody(
  body: string | null | undefined,
  unavailable: HttpExchange["request_body_unavailable"],
  label: string,
) {
  if (body == null)
    return paragraph("hint", unavailable ? unavailableBodyLabels[unavailable] : "Unavailable");
  if (body === "") return paragraph("hint", "Empty");
  const text = document.createElement("pre");
  text.className = "evaluation-exchange-body";
  text.tabIndex = 0;
  text.setAttribute("role", "region");
  text.setAttribute("aria-label", label);
  text.textContent = body;
  return text;
}

function exchangeField(label: string, value: Node, truncated?: boolean) {
  const row = document.createElement("div");
  const term = document.createElement("dt");
  const description = document.createElement("dd");
  term.textContent = label;
  description.append(value);
  if (truncated) description.append(paragraph("hint", "Capture truncated."));
  row.append(term, description);
  return row;
}

function exchangeSection(label: string, fields: readonly HTMLElement[]) {
  const section = document.createElement("section");
  const heading = document.createElement("h4");
  const list = document.createElement("dl");
  heading.textContent = label;
  list.className = "evaluation-exchange-fields";
  list.append(...fields);
  section.append(heading, list);
  return section;
}

function exchangeDetails(exchange: HttpExchange | null | undefined) {
  if (!exchange) return [paragraph("hint", "HTTP exchange details are unavailable.")];
  const url = document.createElement("code");
  url.textContent = exchange.url;
  return [
    exchangeSection("Request", [
      exchangeField("URL", url),
      exchangeField("Query parameters", exchangePairs(queryParameters(exchange.url))),
      exchangeField(
        "Headers",
        exchangePairs(exchange.request_headers.map(({ name, value }) => [name, value])),
        exchange.request_headers_truncated,
      ),
      exchangeField(
        "Body",
        exchangeBody(exchange.request_body, exchange.request_body_unavailable, "Request body"),
        exchange.request_body_truncated,
      ),
    ]),
    exchangeSection("Response", [
      exchangeField(
        "Headers",
        exchangePairs(exchange.response_headers.map(({ name, value }) => [name, value])),
        exchange.response_headers_truncated,
      ),
      exchangeField(
        "Body",
        exchangeBody(exchange.response_body, exchange.response_body_unavailable, "Response body"),
        exchange.response_body_truncated,
      ),
    ]),
  ];
}

function makeRequestRow(key: string, detailId: string, select: (key: string) => void) {
  const element = document.createElement("tr");
  const heading = document.createElement("th");
  heading.scope = "row";
  const button = document.createElement("button");
  button.type = "button";
  button.className = "evaluation-request-link";
  button.setAttribute("aria-controls", detailId);
  button.addEventListener("click", () => select(key));
  const time = document.createElement("time");
  button.append(time);
  heading.append(button);
  element.append(heading);
  const cells = Array.from({ length: 6 }, () => element.insertCell());
  return { element, button, time, cells };
}

function setupHttpPanel(panel: HTMLElement, prefix: string) {
  const notice = paragraph("hint");
  const captureNotice = paragraph("hint");
  const filter = document.createElement("label");
  filter.className = "evaluation-request-filter";
  filter.textContent = "Filter by method, destination, status, or URL";
  const query = document.createElement("input");
  query.type = "search";
  filter.append(query);
  const summary = paragraph("hint");
  summary.setAttribute("role", "status");

  const wrap = document.createElement("div");
  wrap.className = "table-wrap evaluation-request-table";
  wrap.tabIndex = 0;
  wrap.setAttribute("role", "region");
  wrap.setAttribute("aria-label", "Recorded HTTP requests");
  const table = document.createElement("table");
  table.setAttribute("aria-label", "Recorded HTTP requests");
  const header = table.createTHead().insertRow();
  for (const label of [
    "Time (UTC)",
    "Method",
    "Destination",
    "Status",
    "Duration",
    "Request bytes",
    "Response bytes",
  ]) {
    const cell = document.createElement("th");
    cell.scope = "col";
    cell.textContent = label;
    header.append(cell);
  }
  const body = table.createTBody();
  wrap.append(table);

  const detail = document.createElement("section");
  detail.id = `${prefix}-request-detail`;
  detail.className = "evaluation-request-detail";
  detail.hidden = true;
  const detailHeading = document.createElement("h3");
  detailHeading.textContent = "Request details";
  detailHeading.id = `${detail.id}-heading`;
  detail.setAttribute("aria-labelledby", detailHeading.id);
  const fields = document.createElement("dl");
  fields.className = "evaluation-request-metadata";
  const timing = document.createElement("section");
  timing.className = "evaluation-request-timing";
  const timingHeading = document.createElement("h4");
  timingHeading.textContent = "Proxy timing";
  const timingFields = document.createElement("dl");
  timingFields.className = "evaluation-request-metadata";
  timing.append(
    timingHeading,
    timingFields,
    paragraph("hint", "Connection setup is included in time to response headers."),
  );
  const exchange = document.createElement("div");
  exchange.className = "evaluation-exchange";
  detail.append(detailHeading, fields, timing, exchange);
  panel.append(notice, captureNotice, filter, summary, wrap, detail);

  const controls = new Map<string, ReturnType<typeof makeRequestRow>>();
  let rows: readonly HttpRow[] = [];
  let selected: string | undefined;
  let detailSignature = "";
  let visibleExchange: HttpExchange | null | undefined;

  function draw() {
    const remaining = new Set(rows.map((row) => row.key));
    for (const [key, control] of controls) {
      if (remaining.has(key)) continue;
      control.element.remove();
      controls.delete(key);
    }
    if (selected !== undefined && !remaining.has(selected)) selected = undefined;

    const terms = query.value.toLowerCase().match(/\S+/g) ?? [];
    const previousFocus = document.activeElement;
    let position = body.firstElementChild;
    let visible = 0;
    let current: HttpRow | undefined;
    for (const row of rows) {
      let control = controls.get(row.key);
      if (!control) {
        control = makeRequestRow(row.key, detail.id, select);
        controls.set(row.key, control);
      }
      if (position === control.element) position = position.nextElementSibling;
      else body.insertBefore(control.element, position);

      const values = httpValues(row);
      const searchable = terms.length
        ? [...values.slice(0, 3), row.http.exchange?.url ?? ""].join(" ").toLowerCase()
        : "";
      const match = terms.every((term) => searchable.includes(term));
      control.element.hidden = !match;
      if (!match) continue;
      visible += 1;
      const expanded = row.key === selected;
      if (expanded) current = row;
      const label = timestamp(row.http.captured_at);
      const destination = row.http.exchange?.url ?? row.http.destination;
      const accessibleName = `${row.http.method} request · ${destination} · ${label}`;
      if (control.button.getAttribute("aria-label") !== accessibleName)
        control.button.setAttribute("aria-label", accessibleName);
      if (control.button.getAttribute("aria-expanded") !== String(expanded))
        control.button.setAttribute("aria-expanded", String(expanded));
      if (control.time.dateTime !== row.http.captured_at)
        control.time.dateTime = row.http.captured_at;
      updateText(control.time, label);
      control.cells.forEach((cell, index) => updateText(cell, values[index]!));
    }
    if (
      previousFocus instanceof HTMLButtonElement &&
      body.contains(previousFocus) &&
      previousFocus.closest("tr")?.hidden === false &&
      document.activeElement !== previousFocus
    ) {
      previousFocus.focus({ preventScroll: true });
    }

    filter.hidden = rows.length === 0;
    wrap.hidden = visible === 0;
    const message = !rows.length
      ? ""
      : !visible
        ? "No HTTP requests match the filter."
        : `${count(visible)} ${visible === 1 ? "HTTP request" : "HTTP requests"}${visible < rows.length ? ` of ${count(rows.length)}` : ""} · Oldest first`;
    updateText(summary, message);

    detail.hidden = current === undefined;
    const diagnostics = current && httpRequestDiagnostics(current.http);
    const metadata = current
      ? [
          ["Phase", current.phase] as const,
          ...(diagnostics?.connection ?? []),
          ...current.details.filter(([name]) => requestMetadata.has(name)),
        ]
      : [];
    const measurements = diagnostics?.timing ?? [];
    const signature = JSON.stringify([metadata, measurements]);
    if (detailSignature !== signature) {
      detailSignature = signature;
      fields.replaceChildren(...details(metadata));
      timingFields.replaceChildren(...details(measurements));
    }
    if (visibleExchange !== current?.http.exchange) {
      visibleExchange = current?.http.exchange;
      exchange.replaceChildren(...(current ? exchangeDetails(visibleExchange) : []));
    }
  }

  function select(key: string) {
    selected = selected === key ? undefined : key;
    draw();
  }

  query.addEventListener("input", draw);
  return {
    show(trace: LiveTelemetryView) {
      rows = trace.rows.filter((row): row is HttpRow => row.kind === "http");
      updateStatus(
        notice,
        trace.status,
        telemetryNotice(trace, "No HTTP requests", rows.length > 0),
      );
      const omitted = trace.omittedHttpExchanges;
      captureNotice.hidden = omitted === 0;
      updateText(
        captureNotice,
        omitted === 0
          ? ""
          : `${count(omitted)} older HTTP ${omitted === 1 ? "capture was" : "captures were"} omitted from this view.`,
      );
      draw();
    },
    clear() {
      rows = [];
      selected = undefined;
      query.value = "";
      notice.hidden = true;
      captureNotice.hidden = true;
      draw();
      wrap.scrollTop = 0;
      wrap.scrollLeft = 0;
    },
  };
}

export function setupEvaluationInspector(host: HTMLElement) {
  const prefix = host.id || "evaluation-inspector";
  host.classList.add("evaluation-inspector");
  const tablist = document.createElement("div");
  tablist.className = "evaluation-inspector-tabs";
  tablist.setAttribute("role", "tablist");
  tablist.setAttribute("aria-label", "Trial trace");
  const controls = tabs.map(([name, label], index) => {
    const button = document.createElement("button");
    button.type = "button";
    button.id = `${prefix}-tab-${name}`;
    button.textContent = label;
    button.setAttribute("role", "tab");
    button.addEventListener("click", () => activate(index));
    const panel = document.createElement("div");
    panel.className = "evaluation-inspector-panel";
    panel.id = `${prefix}-panel-${name}`;
    panel.setAttribute("role", "tabpanel");
    panel.setAttribute("aria-labelledby", button.id);
    panel.tabIndex = 0;
    button.setAttribute("aria-controls", panel.id);
    tablist.append(button);
    return { button, panel };
  });
  let activeTab = 0;
  function activate(index: number) {
    activeTab = index;
    controls.forEach(({ button, panel }, position) => {
      const active = position === index;
      button.setAttribute("aria-selected", String(active));
      button.tabIndex = active ? 0 : -1;
      panel.hidden = !active;
    });
  }
  tablist.addEventListener("keydown", (event) => {
    let index: number;
    switch (event.key) {
      case "ArrowLeft":
        index = (activeTab + tabs.length - 1) % tabs.length;
        break;
      case "ArrowRight":
        index = (activeTab + 1) % tabs.length;
        break;
      case "Home":
        index = 0;
        break;
      case "End":
        index = tabs.length - 1;
        break;
      default:
        return;
    }
    event.preventDefault();
    activate(index);
    controls[index]!.button.focus();
  });

  const conversation = traceList();
  const streamStatus = paragraph("hint");
  controls[0]!.panel.append(streamStatus, conversation);
  const http = setupHttpPanel(controls[1]!.panel, prefix);
  const activity = document.createElement("div");
  const activityStatus = paragraph("hint");
  controls[2]!.panel.append(activityStatus, activity);
  const prompt = document.createElement("dl");
  prompt.className = "evaluation-prompt-meta";
  prompt.append(...details([["Harness", ""]]));
  const harnessName = prompt.querySelector("dd")!;
  const promptList = document.createElement("div");
  promptList.className = "evaluation-prompt-list";
  const promptEmpty = paragraph("hint", "No system prompt was recorded for this trial.");
  controls[3]!.panel.append(prompt, promptList, promptEmpty);
  const trialReason = paragraph("hint evaluation-trial-reason");
  trialReason.hidden = true;
  host.replaceChildren(trialReason, tablist, ...controls.map(({ panel }) => panel));
  host.hidden = true;
  activate(0);

  let runId: string | undefined;
  let streamSignature = "";
  let activitySignature = "";
  let promptSignature = "";
  let promptInitialized = false;

  function reset() {
    http.clear();
    conversation.replaceChildren();
    activity.replaceChildren();
    updateText(streamStatus, "");
    updateText(activityStatus, "");
    updateText(harnessName, "");
    promptList.replaceChildren();
    promptEmpty.hidden = false;
    updateText(trialReason, "");
    trialReason.hidden = true;
    streamSignature = "";
    activitySignature = "";
    promptSignature = "";
    promptInitialized = false;
  }

  return {
    show(trial: LiveTrialView, harness: string) {
      if (runId !== trial.run_id) {
        reset();
        runId = trial.run_id;
      }
      updateText(trialReason, trial.reason ? `Trial reason: ${trial.reason}` : "");
      trialReason.hidden = !trial.reason;
      updateStatus(streamStatus, trial.stream.status, trial.stream.message);
      const stream = trial.stream.rows
        .map((row) => `${row.sequence}:${row.kind}:${row.text?.length ?? 0}`)
        .join(",");
      if (stream !== streamSignature) {
        streamSignature = stream;
        const openEntries = new Set(
          Array.from(
            conversation.querySelectorAll<HTMLDetailsElement>(
              "details.trace-details[open][data-entry]",
            ),
            (details) => details.dataset["entry"],
          ).filter((key): key is string => key !== undefined),
        );
        conversation.replaceChildren(
          ...conversationEntries(trial.stream.rows).map((row) =>
            conversationItem(row, openEntries.has(streamEntryKey(row))),
          ),
        );
      }
      const systemPrompt = trial.stream.rows.filter(
        (row) => row.kind === "system_message" && row.text !== null,
      );
      const promptSignatureNext = JSON.stringify(
        systemPrompt.map((row) => [row.sequence, row.meta, row.text]),
      );
      if (promptSignatureNext !== promptSignature) {
        promptSignature = promptSignatureNext;
        const initiallyOpen = !promptInitialized;
        if (systemPrompt.length > 0) promptInitialized = true;
        const openPrompts = new Set(
          Array.from(
            promptList.querySelectorAll<HTMLDetailsElement>(
              "details.evaluation-prompt-block[open][data-entry]",
            ),
            (block) => block.dataset["entry"],
          ).filter((key): key is string => key !== undefined),
        );
        promptList.replaceChildren(
          ...systemPrompt.map((row) => {
            const block = document.createElement("details");
            const promptKey = `${row.session_id}:${row.sequence}:${row.kind}`;
            block.className = "trace-details evaluation-prompt-block";
            block.dataset["entry"] = promptKey;
            block.open = initiallyOpen || openPrompts.has(promptKey);
            const summary = document.createElement("summary");
            summary.className = "record-heading";
            const title = document.createElement("strong");
            title.textContent = row.heading;
            const meta = document.createElement("span");
            meta.className = "hint";
            meta.textContent = row.meta;
            summary.append(title, meta);
            const body = document.createElement("pre");
            body.className = "trace-text trace-message-text";
            body.tabIndex = 0;
            body.textContent = row.text;
            block.append(summary, body);
            return block;
          }),
        );
      }
      promptEmpty.hidden = systemPrompt.length > 0;
      const rows = trial.telemetry.rows.filter((row) => row.kind !== "http");
      updateStatus(
        activityStatus,
        trial.telemetry.status,
        telemetryNotice(trial.telemetry, "No tool or inference activity", rows.length > 0),
      );
      const telemetry = JSON.stringify([rows, trial.usage, trial.usageStatus, trial.usageMessage]);
      if (telemetry !== activitySignature) {
        activitySignature = telemetry;
        activity.replaceChildren(
          renderActivityOverview(rows, trial.usage, trial.usageStatus, trial.usageMessage),
        );
      }
      http.show(trial.telemetry);
      updateText(harnessName, harness);
      host.hidden = false;
    },
    clear() {
      reset();
      runId = undefined;
      host.hidden = true;
      activate(0);
    },
  };
}
