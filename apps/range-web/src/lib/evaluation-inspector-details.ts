import { details } from "./dom.ts";
import type { LiveTrialView } from "./evaluation-live.ts";
import { count, duration, hitRate } from "./format.ts";
import {
  httpCaptureState,
  httpRequestDiagnostics,
  isRedactedHttpUrl,
  streamOutcomeLabel,
  toolCodeLabel,
  type ActivityRowView,
  type StreamEventView,
} from "./run-trace.ts";

type HttpRow = Extract<ActivityRowView, { kind: "http" }>;
type HttpExchange = NonNullable<HttpRow["http"]["exchange"]>;
type Fields = readonly (readonly [string, string])[];

const shellOutcomeHint =
  "The harness reports the shell command's execution outcome. Inspect Traffic for recorded HTTP responses.";

const unavailableBodyLabels: Record<
  NonNullable<HttpExchange["request_body_unavailable"]>,
  string
> = {
  binary: "Binary body unavailable",
  encoded: "Encoded body unavailable",
  filtered: "Filtered during capture",
  incomplete: "Body capture incomplete",
};

const usageFields = [
  ["Input tokens", "input_tokens"],
  ["Output tokens", "output_tokens"],
  ["Reasoning tokens", "reasoning_tokens"],
  ["Cache read", "cache_read_tokens"],
  ["Cache write", "cache_write_tokens"],
  ["Tool calls", "tool_calls"],
] as const;

type UsageField = (typeof usageFields)[number][1];

export function traceElement<Tag extends keyof HTMLElementTagNameMap>(
  tag: Tag,
  className: string,
  text?: string,
): HTMLElementTagNameMap[Tag] {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function fieldGrid(entries: Fields) {
  const grid = traceElement("dl", "trace-field-grid");
  grid.append(...details(entries));
  return grid;
}

function section(label: string, ...content: HTMLElement[]) {
  const block = traceElement("section", "trace-detail-section");
  block.append(traceElement("h4", "", label), ...content);
  return block;
}

function disclosure(label: string, isOpen: boolean, ...content: HTMLElement[]) {
  const block = traceElement("details", "trace-disclosure");
  block.open = isOpen;
  const body = traceElement("div", "trace-disclosure-content");
  body.append(...content);
  block.append(traceElement("summary", "", label), body);
  return block;
}

function capturedText(label: string, value: string, code: boolean) {
  const text = traceElement("pre", `trace-content${code ? " trace-content-code" : ""}`, value);
  text.setAttribute("aria-label", label);
  return text;
}

export function streamDetails(row: StreamEventView, harness: string): HTMLElement[] {
  const outcome = streamOutcomeLabel(row);
  const fields = fieldGrid([
    ["Sequence", count(row.sequence)],
    ["Session", row.session_id],
    ...(row.iteration == null ? [] : ([["Iteration", count(row.iteration)]] as const)),
    ...(outcome == null ? [] : ([["Outcome", outcome]] as const)),
    ...(row.kind === "system_message" && harness ? ([["Harness", harness]] as const) : []),
    ...(row.tool_call_id ? ([["Tool call ID", row.tool_call_id]] as const) : []),
    ...(row.tool_code ? ([["Tool code", toolCodeLabel(row.tool_code)]] as const) : []),
  ]);
  const isTool = row.kind === "tool_call" || row.kind === "tool_result";
  const body =
    row.text === null
      ? traceElement("p", "trace-hint", "No text was recorded for this entry.")
      : row.text === ""
        ? traceElement("p", "trace-hint", "Empty text")
        : capturedText(row.heading, row.text, isTool);
  const shellResult = row.kind === "tool_result" && row.tool_code === "shell";
  return shellResult
    ? [fields, traceElement("p", "trace-hint", shellOutcomeHint), body]
    : [fields, body];
}

function readUsage(usage: Record<UsageField, number | null>): Fields {
  return usageFields.map(([label, key]) => [label, count(usage[key])]);
}

function queryParameters(url: string): Fields | null {
  try {
    return [...new URL(url).searchParams];
  } catch {
    return null;
  }
}

function pairs(entries: Fields | null, truncated = false) {
  const block = traceElement("div", "trace-pairs-block");
  if (entries === null || entries.length === 0) {
    block.append(
      traceElement("p", "trace-hint", entries === null ? "Unavailable" : "None recorded"),
    );
  } else {
    const list = traceElement("dl", "trace-pairs");
    for (const [name, value] of entries) {
      const pair = traceElement("div", "");
      pair.append(
        traceElement("dt", "", name || "(empty name)"),
        traceElement("dd", "", value || "(empty value)"),
      );
      list.append(pair);
    }
    block.append(list);
  }
  if (truncated)
    block.append(traceElement("p", "trace-notice", "Headers truncated during capture."));
  return block;
}

function exchangeBody(
  label: string,
  value: string | null | undefined,
  unavailable: HttpExchange["request_body_unavailable"],
  truncated: boolean,
) {
  const block = traceElement("div", "trace-pairs-block");
  block.append(
    value
      ? capturedText(label, value, true)
      : traceElement(
          "p",
          "trace-hint",
          value === ""
            ? "Empty body"
            : unavailable
              ? unavailableBodyLabels[unavailable]
              : "Unavailable",
        ),
  );
  if (truncated) block.append(traceElement("p", "trace-notice", "Body truncated during capture."));
  return block;
}

function exchangeField(label: string, content: HTMLElement) {
  const row = traceElement("div", "");
  const value = traceElement("dd", "");
  value.append(content);
  row.append(traceElement("dt", "", label), value);
  return row;
}

function exchangeSide(exchange: HttpExchange, side: "request" | "response") {
  const isRequest = side === "request";
  const label = isRequest ? "Request" : "Response";
  const fields = traceElement("dl", "trace-exchange-fields");
  if (isRequest)
    fields.append(exchangeField("Query parameters", pairs(queryParameters(exchange.url))));
  fields.append(
    exchangeField(
      "Headers",
      pairs(
        exchange[`${side}_headers`].map(({ name, value }) => [name, value]),
        exchange[`${side}_headers_truncated`],
      ),
    ),
    exchangeField(
      "Body",
      exchangeBody(
        `${label} body`,
        exchange[`${side}_body`],
        exchange[`${side}_body_unavailable`],
        exchange[`${side}_body_truncated`],
      ),
    ),
  );
  return disclosure(label, true, fields);
}

function trafficDetails(row: HttpRow) {
  const { exchange } = row.http;
  const redacted = isRedactedHttpUrl(exchange?.url);
  const state = httpCaptureState(row);
  const metadata = row.details.filter(([name]) => name !== "Destination" && name !== "Method");
  const overview = fieldGrid([
    ["Phase", row.phase],
    ["Destination class", row.http.destination],
    ...metadata,
  ]);
  if (state === "proxy_denied") {
    return [
      overview,
      traceElement(
        "p",
        "trace-notice",
        "The proxy blocked this request before forwarding it upstream. No target URL or HTTP exchange was recorded.",
      ),
    ];
  }
  const { connection, timing } = httpRequestDiagnostics(row.http);
  const measurements = fieldGrid([
    ...timing,
    ["DNS lookup", duration(exchange?.dns_ms ?? null)],
    ["TLS handshake", duration(exchange?.tls_handshake_ms ?? null)],
  ]);
  const timingDetails = disclosure(
    "Proxy timing and connection",
    false,
    measurements,
    traceElement("p", "trace-hint", "Time to response headers includes connection setup."),
    fieldGrid(connection),
  );
  const payloads = redacted
    ? [traceElement("p", "trace-notice", "URL, headers and bodies are hidden for shared runs.")]
    : exchange
      ? [exchangeSide(exchange, "request"), exchangeSide(exchange, "response")]
      : [
          traceElement(
            "p",
            "trace-notice",
            state === "awaiting_end"
              ? "This section contains only the request start. The response and outcome are unknown."
              : "HTTP exchange content is unavailable in the loaded telemetry.",
          ),
        ];
  const captureOnly = row.phase === "Capture only";
  return [
    overview,
    ...(captureOnly
      ? [
          traceElement(
            "p",
            "trace-hint",
            "This section contains only the HTTP exchange. The attempt outcome and duration are unknown.",
          ),
        ]
      : []),
    timingDetails,
    ...payloads,
  ];
}

export function activityDetails(row: ActivityRowView) {
  if (row.kind === "http") return trafficDetails(row);
  const content: HTMLElement[] = [fieldGrid([["Phase", row.phase], ...row.details])];
  if (row.kind === "inference") content.push(section("Request usage", fieldGrid(readUsage(row))));
  if (row.kind === "tool" && row.tool_code === "shell" && row.phase !== "Start only")
    content.push(traceElement("p", "trace-hint", shellOutcomeHint));
  return content;
}

type ActivityStats = {
  count: number;
  success: number;
  failed: number;
  startOnly: number;
  unknown: number;
  durationMs: number;
  measured: number;
  maxMs: number | null;
};

type ActivityGroup = { label: string; detail: string | undefined; stats: ActivityStats };

function emptyActivityStats(): ActivityStats {
  return {
    count: 0,
    success: 0,
    failed: 0,
    startOnly: 0,
    unknown: 0,
    durationMs: 0,
    measured: 0,
    maxMs: null,
  };
}

function activityStats(row: ActivityRowView, groups: Map<string, ActivityGroup>) {
  const label = row.kind === "tool" ? toolCodeLabel(row.tool_code) : (row.model ?? "Unknown");
  const detail = row.kind === "inference" ? (row.provider ?? "Unknown") : undefined;
  const key = JSON.stringify([row.kind, label, detail]);
  let group = groups.get(key);
  if (!group) {
    group = { label, detail, stats: emptyActivityStats() };
    groups.set(key, group);
  }
  const { stats } = group;
  stats.count += 1;
  if (row.outcome === "success") stats.success += 1;
  else if (row.outcome !== "unknown") stats.failed += 1;
  else if (row.phase === "Start only") stats.startOnly += 1;
  else stats.unknown += 1;
  if (row.duration_ms !== null) {
    stats.durationMs += row.duration_ms;
    stats.measured += 1;
    stats.maxMs = Math.max(stats.maxMs ?? 0, row.duration_ms);
  }
}

function activityTable(
  label: string,
  unit: "Calls" | "Requests",
  groups: Map<string, ActivityGroup>,
) {
  const wrap = traceElement("div", "trace-summary-table");
  wrap.tabIndex = 0;
  wrap.dataset["refreshKey"] = unit;
  wrap.setAttribute("role", "region");
  wrap.setAttribute("aria-label", label);
  const table = document.createElement("table");
  table.setAttribute("aria-label", label);
  const head = table.createTHead().insertRow();
  for (const column of [
    "Name",
    unit,
    "Success",
    "Failed",
    "Start only",
    "Unknown",
    "Total",
    "Mean",
    "Max",
  ]) {
    const cell = traceElement("th", "", column);
    cell.scope = "col";
    head.append(cell);
  }
  const body = table.createTBody();
  const ordered = [...groups.values()].sort(
    (left, right) => right.stats.count - left.stats.count || left.label.localeCompare(right.label),
  );
  for (const { label, detail, stats } of ordered) {
    const row = body.insertRow();
    const name = traceElement("th", "", label);
    name.scope = "row";
    if (detail) name.append(traceElement("span", "trace-hint", detail));
    row.append(name);
    for (const value of [
      count(stats.count),
      count(stats.success),
      count(stats.failed),
      count(stats.startOnly),
      count(stats.unknown),
      stats.measured ? duration(stats.durationMs) : "—",
      stats.measured ? duration(stats.durationMs / stats.measured) : "—",
      stats.maxMs === null ? "—" : duration(stats.maxMs),
    ]) {
      row.insertCell().textContent = value;
    }
  }
  wrap.append(table);
  return section(label, wrap);
}

export function loadedUsage(rows: readonly ActivityRowView[]) {
  const finished = rows.filter((row) => row.kind === "inference" && row.phase !== "Start only");
  function sum(field: UsageField) {
    if (!finished.length) return null;
    let total = 0;
    for (const row of finished) {
      const value = row[field];
      if (value === null || value < 0 || !Number.isSafeInteger(value)) return null;
      total += value;
      if (!Number.isSafeInteger(total)) return null;
    }
    return total;
  }
  const usage = Object.fromEntries(usageFields.map(([, key]) => [key, sum(key)])) as Record<
    UsageField,
    number | null
  >;
  const input = usage.input_tokens;
  const cached = usage.cache_read_tokens;
  const valid = input !== null && cached !== null && cached <= input;
  return {
    usage,
    requests: finished.length,
    uncached: valid ? input - cached : null,
    cacheHit: valid && input > 0 ? (100 * cached) / input : null,
  };
}

export function activityOverview(trial: LiveTrialView, rows: readonly ActivityRowView[]) {
  const content: HTMLElement[] = [];
  const runUsage = trial.usage;
  if (runUsage && usageFields.some(([, key]) => runUsage[key] !== null)) {
    content.push(
      section(
        "Run inference usage",
        fieldGrid([
          ...readUsage(runUsage),
          ["Uncached input", count(runUsage.uncached_input_tokens)],
          ["Cache hit", hitRate(runUsage.cache_hit_percent, runUsage.input_tokens)],
        ]),
      ),
    );
  } else {
    const loaded = loadedUsage(rows);
    if (loaded.requests) {
      content.push(
        section(
          "Loaded inference usage",
          fieldGrid([
            ...readUsage(loaded.usage),
            ["Uncached input", count(loaded.uncached)],
            ["Cache hit", hitRate(loaded.cacheHit, loaded.usage.input_tokens)],
          ]),
          traceElement(
            "p",
            "trace-hint",
            `Only totals measured for every finished inference in this section are shown. Finished requests · ${count(loaded.requests)}`,
          ),
        ),
      );
    }
    content.push(
      traceElement("p", "trace-hint", trial.usageMessage || "Run-level usage is unavailable."),
    );
  }
  const tools = new Map<string, ActivityGroup>();
  const models = new Map<string, ActivityGroup>();
  for (const row of rows) {
    if (row.kind === "tool") activityStats(row, tools);
    else if (row.kind === "inference") activityStats(row, models);
  }
  if (tools.size) content.push(activityTable("Loaded tool calls by type", "Calls", tools));
  if (models.size) content.push(activityTable("Loaded inference by model", "Requests", models));
  return content;
}
