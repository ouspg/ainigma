import { refreshSection } from "./dom.ts";
import {
  activityDetails,
  activityOverview,
  streamDetails,
  traceElement,
} from "./evaluation-inspector-details.ts";
import type { LiveTrialView, TraceAvailability } from "./evaluation-live.ts";
import { count, duration, timestamp } from "./format.ts";
import {
  activityOutcomeLabel,
  httpCaptureState,
  isRedactedHttpUrl,
  streamOutcomeLabel,
  streamToolLabel,
  outcomeLabels,
  toolCodeLabel,
  type ActivityRowView,
  type StreamEventView,
} from "./run-trace.ts";

const tabs = [
  { key: "stream", label: "Conversation" },
  { key: "telemetry", label: "Tools & models" },
  { key: "http", label: "Traffic" },
  { key: "prompt", label: "System prompt" },
] as const;

type TabKey = (typeof tabs)[number]["key"];

type Badge = { label: string; tone: "success" | "failure" | "neutral" };

type Entry = {
  key: string;
  category: string;
  marker: string;
  site?: string;
  title: string;
  preview: string;
  capturedAt: string;
  elapsed: number | null;
  badge: Badge | null;
  source: StreamEventView | ActivityRowView;
  search: (terms: readonly string[]) => boolean;
};

const streamCategories = {
  system_message: "Message",
  user_message: "Message",
  assistant_message: "Message",
  assistant_thought: "Reasoning",
  tool_call: "Tool",
  tool_result: "Tool",
  session_start: "Lifecycle",
  session_end: "Lifecycle",
  iteration_start: "Lifecycle",
  iteration_end: "Lifecycle",
  status: "Lifecycle",
  http_exchange: "Traffic",
} satisfies Record<StreamEventView["kind"], string>;

const markerLabels: Partial<Record<StreamEventView["kind"], string>> = {
  system_message: "System",
  user_message: "User",
  assistant_message: "Assistant",
  assistant_thought: "Reasoning",
  tool_call: "Tool call",
  tool_result: "Tool result",
};

const clock = new Intl.DateTimeFormat(undefined, {
  hour: "2-digit",
  minute: "2-digit",
  second: "2-digit",
  timeZone: "UTC",
  hourCycle: "h23",
});

function setText(node: Node, value: string) {
  if (node.textContent !== value) node.textContent = value;
}

function setNotice(node: HTMLElement, status: TraceAvailability, value: string) {
  node.dataset["tone"] = status === "retry" || status === "unavailable" ? "warning" : "neutral";
  node.hidden = !value;
  setText(node, value);
}

function compactText(text: string | null, length = 160) {
  const start = text?.trimStart() ?? "";
  const preview = start.slice(0, length).replace(/\s+/g, " ").trimEnd();
  return start.length > length ? `${preview}…` : preview;
}

function badgeFor(outcome: ActivityRowView["outcome"] | null, label?: string): Badge | null {
  if (outcome === null) return null;
  return {
    label: label ?? outcomeLabels[outcome],
    tone: outcome === "success" ? "success" : outcome === "unknown" ? "neutral" : "failure",
  };
}

function searchable(...fields: readonly (string | null)[]) {
  let indexed: string | undefined;
  return (terms: readonly string[]) => {
    if (!terms.length) return true;
    const haystack = (indexed ??= fields.join("\n").toLowerCase());
    return terms.every((term) => haystack.includes(term));
  };
}

function streamEntry(row: StreamEventView): Entry {
  const category = streamCategories[row.kind];
  const tool = category === "Tool" ? streamToolLabel(row) : null;
  const text = compactText(row.text);
  return {
    key: String(row.sequence),
    category,
    marker: markerLabels[row.kind] ?? category,
    title: row.heading,
    preview: [tool, text].filter(Boolean).join(" · ") || row.heading,
    capturedAt: row.captured_at,
    elapsed: null,
    badge:
      row.outcome === "unknown"
        ? null
        : badgeFor(row.outcome, streamOutcomeLabel(row) ?? undefined),
    source: row,
    search: searchable(
      row.heading,
      row.meta,
      row.tool_name,
      row.text,
      String(row.sequence),
      category,
    ),
  };
}

function httpTarget(url?: string) {
  if (!url) return;
  try {
    const parsed = new URL(url);
    return { site: parsed.host, path: parsed.pathname + parsed.search + parsed.hash };
  } catch {
    return;
  }
}

function activityBadgeLabel(row: ActivityRowView) {
  if (row.phase === "Start only") return "No end";
  if (row.phase === "Capture only") return row.phase;
  const outcome = activityOutcomeLabel(row);
  if (row.kind !== "http" || row.http.status === null) return outcome;
  const status = String(row.http.status);
  if (row.outcome === "success" || row.outcome === "http_error") return status;
  // Receiving headers doesn't guarantee the body arrived.
  return status + " · " + (row.outcome === "denied" ? "Denied" : outcome);
}

function activityEntry(row: ActivityRowView): Entry {
  const name = row.kind === "tool" ? toolCodeLabel(row.tool_code) : (row.model ?? row.heading);
  const category = row.kind === "tool" ? "Tool call" : "Inference";
  const title = row.kind === "tool" ? `${name} tool call` : name;
  const http = row.kind === "http" ? row.http : undefined;
  const url = http?.exchange?.url;
  const redacted = isRedactedHttpUrl(url);
  const denied = row.kind === "http" && httpCaptureState(row) === "proxy_denied";
  const target = denied
    ? "Blocked by proxy"
    : redacted
      ? "Destination redacted"
      : (url ?? (http ? `${http.destination} · URL unavailable` : undefined));
  const parsed = redacted ? undefined : httpTarget(url);
  const badge = badgeFor(row.outcome, activityBadgeLabel(row));
  return {
    key: row.key,
    category: denied ? "Proxy denied" : (http?.destination ?? category),
    marker: denied && http?.method === "OTHER" ? "Proxy" : (http?.method ?? category),
    ...(parsed?.site ? { site: parsed.site } : {}),
    title: target ?? title,
    preview: parsed?.path || (target ?? (row.provider ? `${name} · ${row.provider}` : name)),
    capturedAt: row.captured_at,
    elapsed: row.duration_ms,
    badge,
    source: row,
    search: searchable(
      http?.destination ?? null,
      http ? "HTTP request" : category,
      row.heading,
      target ?? null,
      ...row.details.map(([, value]) => value),
      badge?.label ?? null,
    ),
  };
}

function outcomeChip(badge: Badge) {
  const node = traceElement("span", "trace-outcome", badge.label);
  node.dataset["tone"] = badge.tone;
  return node;
}

const labels = {
  stream: {
    records: "Conversation entries",
    search: "Search events and messages",
    filter: "Event type",
  },
  telemetry: {
    records: "Tool and inference entries",
    search: "Search tools and models",
    filter: "Activity type",
  },
  http: {
    records: "Recorded requests",
    search: "Search method, URL, status",
    filter: "Destination",
  },
  prompt: { records: "System prompts", search: "Search prompts", filter: "" },
} satisfies Record<TabKey, { records: string; search: string; filter: string }>;

function icon(name: "previous" | "next") {
  const glyph = traceElement("span", "trace-chevron");
  glyph.dataset["direction"] = name;
  glyph.setAttribute("aria-hidden", "true");
  return glyph;
}

function setupEntries(panel: HTMLElement, key: TabKey) {
  const { records, search, filter } = labels[key];
  const pageSize = 100;
  const notice = traceElement("p", "trace-notice");
  const overview = traceElement("details", "trace-page-overview");
  const overviewBody = traceElement("div", "trace-page-overview-body");
  overview.hidden = true;
  overview.append(traceElement("summary", "", "Usage & activity summary"), overviewBody);

  const columns = traceElement("div", "trace-columns");
  const index = traceElement("div", "trace-index");
  const filters = traceElement("div", "trace-filters");
  const searchField = traceElement("label", "trace-search");
  const searchLabel = traceElement("span", "trace-sr-only", search);
  const query = document.createElement("input");
  query.type = "search";
  query.placeholder = search;
  query.autocomplete = "off";
  searchField.append(searchLabel, query);
  const options = document.createElement("select");
  options.setAttribute("aria-label", filter);
  options.hidden = !filter;
  filters.append(searchField, options);
  const countLine = traceElement("div", "trace-index-heading");
  const matchCount = traceElement("p", "trace-match-count");
  matchCount.setAttribute("role", "status");
  const order = traceElement("span", "", "UTC");
  countLine.append(matchCount, order);
  const list = traceElement("div", "trace-entry-list");
  list.id = `${panel.id}-entries`;
  list.setAttribute("role", "listbox");
  list.setAttribute("aria-label", records);
  list.tabIndex = 0;
  const indexEmpty = traceElement("p", "trace-empty");
  const pager = traceElement("div", "trace-index-pages");
  pager.setAttribute("role", "group");
  pager.setAttribute("aria-label", records + " navigation");
  function pageButton(text: string, destination: () => number) {
    const button = traceElement("button", "button secondary compact", text);
    button.type = "button";
    button.addEventListener("click", () => step(destination()));
    return button;
  }
  const first = pageButton("First", () => 0);
  const back = pageButton("Prev", () => pageStart - pageSize);
  const ahead = pageButton("Next", () => pageStart + pageSize);
  const last = pageButton("Last", () => visible.length - 1);
  const jump = document.createElement("input");
  jump.type = "number";
  jump.min = "1";
  jump.placeholder = "Entry #";
  jump.setAttribute("aria-label", "Go to entry number");
  const go = pageButton("Go", () =>
    jump.value && jump.reportValidity() ? jump.valueAsNumber - 1 : -1,
  );
  jump.addEventListener("keydown", (event) => {
    if (event.key === "Enter") {
      event.preventDefault();
      go.click();
    }
  });
  pager.append(first, back, jump, go, ahead, last);
  index.append(filters, countLine, list, indexEmpty, pager);

  const reader = traceElement("section", "trace-reader");
  reader.id = `${panel.id}-reader`;
  list.setAttribute("aria-controls", reader.id);
  const readerBar = traceElement("div", "trace-reader-bar");
  const time = traceElement("time", "trace-reader-time");
  const steps = traceElement("div", "trace-step-controls");
  const previous = traceElement("button", "trace-step");
  const next = traceElement("button", "trace-step");
  const position = traceElement("span", "trace-reader-position");
  for (const [button, direction, title] of [
    [previous, "previous", "Previous entry"],
    [next, "next", "Next entry"],
  ] as const) {
    button.type = "button";
    button.setAttribute("aria-label", title);
    button.title = title;
    button.append(icon(direction));
  }
  steps.append(previous, position, next);
  readerBar.append(time, steps);
  const readerScroll = traceElement("div", "trace-reader-scroll");
  readerScroll.tabIndex = 0;
  readerScroll.setAttribute("role", "region");
  const title = traceElement("h3", "trace-reader-title");
  title.id = `${reader.id}-heading`;
  readerScroll.setAttribute("aria-labelledby", title.id);
  const titleLine = traceElement("header", "trace-reader-heading");
  const headingBadges = traceElement("div", "trace-reader-badges");
  titleLine.append(title, headingBadges);
  const content = traceElement("div", "trace-reader-content");
  readerScroll.append(titleLine, content);
  reader.append(readerBar, readerScroll);
  columns.append(index, reader);
  panel.append(notice, overview, columns);

  let entries: readonly Entry[] = [];
  let visible: readonly Entry[] = [];
  let selected = -1;
  let pageStart = 0;
  let rendered: readonly Entry[] = [];
  let shown: Entry | undefined;
  let shownHarness = "";
  let harness = "";

  function emptyReader() {
    time.removeAttribute("datetime");
    setText(time, "");
    setText(title, "");
    headingBadges.replaceChildren();
    content.replaceChildren();
  }

  function showSelected(move = false, keepDetails = false) {
    const entry = visible[selected];
    const current = list.children[selected - pageStart];
    const before = list.querySelector('[aria-selected="true"]');
    if (before !== current) before?.setAttribute("aria-selected", "false");
    if (current) {
      current.setAttribute("aria-selected", "true");
      list.setAttribute("aria-activedescendant", current.id);
      if (move) {
        const top = current.getBoundingClientRect().top - list.getBoundingClientRect().top;
        const bottom = top + current.clientHeight;
        if (top < 0) list.scrollTop += top;
        else if (bottom > list.clientHeight) list.scrollTop += bottom - list.clientHeight;
      }
    } else list.removeAttribute("aria-activedescendant");

    readerBar.hidden = !entry;
    readerScroll.hidden = !entry;
    if (shown === entry && shownHarness === harness) return;
    shown = entry;
    shownHarness = harness;
    if (!entry) {
      emptyReader();
      return;
    }
    time.dateTime = entry.capturedAt;
    setText(time, timestamp(entry.capturedAt));
    setText(title, entry.title);
    headingBadges.replaceChildren(
      ...(key === "http"
        ? [
            traceElement(
              "span",
              "trace-outcome",
              entry.marker === "Unknown" ? "Unknown method" : entry.marker,
            ),
          ]
        : []),
      ...(entry.badge ? [outcomeChip(entry.badge)] : []),
    );
    const focused =
      keepDetails && content.contains(document.activeElement)
        ? document.activeElement?.textContent
        : null;
    const openGroups = keepDetails
      ? new Map(
          [...content.querySelectorAll("details")].map((group) => [
            group.firstElementChild?.textContent,
            group.open,
          ]),
        )
      : undefined;
    content.replaceChildren(
      ...("sequence" in entry.source
        ? streamDetails(entry.source, harness)
        : activityDetails(entry.source)),
    );
    if (openGroups) {
      for (const group of content.querySelectorAll("details")) {
        const summary = group.querySelector("summary");
        group.open = openGroups.get(summary?.textContent) ?? group.open;
        if (summary && focused === summary.textContent) summary.focus({ preventScroll: true });
      }
    }
  }

  function select(index: number, move = false, keepReaderPosition = false) {
    const scrollTop = keepReaderPosition ? readerScroll.scrollTop : 0;
    selected = index;
    renderPage(keepReaderPosition);
    showSelected(move, keepReaderPosition);
    setText(position, index < 0 ? "" : `${count(index + 1)} / ${count(visible.length)}`);
    previous.setAttribute("aria-disabled", String(index <= 0));
    next.setAttribute("aria-disabled", String(index < 0 || index === visible.length - 1));
    readerScroll.scrollTop = scrollTop;
  }

  function optionFor(entry: Entry, index: number) {
    const option = traceElement("div", "trace-option");
    option.id = `${list.id}-${index}`;
    option.dataset["index"] = String(index);
    option.dataset["category"] = entry.marker;
    option.setAttribute("role", "option");
    option.setAttribute("aria-selected", "false");
    const top = traceElement("div", "trace-option-top");
    const captured = traceElement(
      "time",
      "trace-option-time",
      clock.format(new Date(entry.capturedAt)),
    );
    captured.dateTime = entry.capturedAt;
    captured.title = timestamp(entry.capturedAt);
    const timing = traceElement("span", "trace-option-timing");
    timing.append(captured);
    if (entry.elapsed !== null) timing.append(` · ${duration(entry.elapsed)}`);
    const identity = traceElement("span", "trace-option-identity");
    identity.append(traceElement("span", "trace-option-marker", entry.marker));
    if (entry.site) identity.append(traceElement("span", "trace-option-site", entry.site));
    top.append(identity, timing);
    const bottom = traceElement("div", "trace-option-bottom");
    bottom.append(traceElement("span", "trace-option-preview", entry.preview));
    if (entry.badge) bottom.append(outcomeChip(entry.badge));
    option.append(top, bottom);

    option.setAttribute("aria-posinset", String(index + 1));
    return option;
  }

  function renderPage(keepScroll: boolean) {
    const start = selected < 0 ? 0 : selected - (selected % pageSize);
    const page = visible.slice(start, start + pageSize);
    const scrollTop = keepScroll && start === pageStart ? list.scrollTop : 0;
    const updated = start !== pageStart;
    pageStart = start;
    page.forEach((entry, index) => {
      const existing = list.children[index];
      if (!existing || updated || rendered[index] !== entry) {
        const node = optionFor(entry, start + index);
        if (existing) existing.replaceWith(node);
        else list.append(node);
      }
      const option = list.children[index]!;
      if (option.getAttribute("aria-setsize") !== String(visible.length))
        option.setAttribute("aria-setsize", String(visible.length));
    });
    while (list.children.length > page.length) list.lastElementChild!.remove();
    rendered = page;
    if (updated || keepScroll) list.scrollTop = scrollTop;
    pager.hidden = visible.length <= pageSize;
    first.disabled = selected <= 0;
    back.disabled = start === 0;
    ahead.disabled = start + page.length >= visible.length;
    last.disabled = selected >= visible.length - 1;
    jump.max = String(visible.length);
    const total = count(entries.length);
    const matched = count(visible.length);
    const scope = visible.length === entries.length ? total : matched + " of " + total;
    setText(
      matchCount,
      pager.hidden
        ? scope + (entries.length === 1 ? " entry" : " entries")
        : `${count(start + 1)}–${count(start + page.length)} of ${matched}${visible.length === entries.length ? "" : " matches"}`,
    );
  }

  function draw(fromFilter = false) {
    const previousKey = visible[selected]?.key;
    const words = query.value.toLowerCase().match(/\S+/g) ?? [];
    const category = options.value;
    visible = entries.filter(
      (entry) => (!category || entry.category === category) && entry.search(words),
    );
    const selectedIndex = visible.findIndex((entry) => entry.key === previousKey);
    order.hidden = !visible.length;
    list.hidden = !visible.length;
    if (selectedIndex < 0 || fromFilter) list.scrollTop = 0;
    select(visible.length ? Math.max(selectedIndex, 0) : -1, fromFilter, selectedIndex >= 0);
    columns.dataset["empty"] = String(entries.length === 0);
    indexEmpty.hidden = visible.length > 0;
    setText(
      indexEmpty,
      entries.length ? "No entries match the filters." : `No ${records.toLowerCase()} recorded.`,
    );
  }

  function step(index: number) {
    if (index >= 0 && index < visible.length && index !== selected) select(index, true);
  }

  query.addEventListener("input", () => draw(true));
  options.addEventListener("change", () => draw(true));
  previous.addEventListener("click", () => step(selected - 1));
  next.addEventListener("click", () => step(selected + 1));
  list.addEventListener("click", (event) => {
    if (!(event.target instanceof HTMLElement)) return;
    const option = event.target.closest<HTMLElement>("[data-index]");
    if (!option || !list.contains(option)) return;
    list.focus({ preventScroll: true });
    step(Number(option.dataset["index"]));
  });
  list.addEventListener("keydown", (event) => {
    if (event.altKey || event.ctrlKey || event.metaKey) return;
    let target: number;
    switch (event.key) {
      case "ArrowDown":
        target = selected + 1;
        break;
      case "ArrowUp":
        target = selected - 1;
        break;
      case "Home":
        target = 0;
        break;
      case "End":
        target = visible.length - 1;
        break;
      default:
        return;
    }
    event.preventDefault();
    step(target);
  });

  return {
    show(next: readonly Entry[], nextHarness = "") {
      const harnessChanged = harness !== nextHarness;
      harness = nextHarness;
      if (
        entries === next ||
        (entries.length &&
          entries.length === next.length &&
          entries.every((item, i) => item === next[i]))
      ) {
        if (harnessChanged) showSelected();
        return;
      }
      entries = next;
      if (filter) {
        const previousCategory = options.value;
        const categories = new Set(entries.map(({ category }) => category));
        if (previousCategory) categories.add(previousCategory);
        const all = key === "http" ? "All destinations" : "All types";
        const choices = [
          ["", all] as const,
          ...[...categories].sort().map((category) => [category, category] as const),
        ];
        if (
          options.options.length !== choices.length ||
          choices.some(([value], i) => options.options[i]?.value !== value)
        )
          options.replaceChildren(
            ...choices.map(([value, label]) => {
              const option = traceElement("option", "", label);
              option.value = value;
              return option;
            }),
          );
        options.value = previousCategory;
      }
      draw();
    },
    notice(status: TraceAvailability, value: string) {
      setNotice(notice, status, value);
    },
    overview(trial: LiveTrialView, rows: readonly ActivityRowView[]) {
      refreshSection(overviewBody, activityOverview(trial, rows));
      overview.hidden = false;
    },
    clear() {
      entries = [];
      visible = [];
      selected = -1;
      pageStart = 0;
      jump.value = "";
      rendered = [];
      shown = undefined;
      shownHarness = "";
      harness = "";
      query.value = "";
      options.replaceChildren();
      list.replaceChildren();
      list.removeAttribute("aria-activedescendant");
      setText(matchCount, "");
      setText(position, "");
      setText(indexEmpty, "");
      previous.setAttribute("aria-disabled", "true");
      next.setAttribute("aria-disabled", "true");
      overview.open = false;
      overview.hidden = true;
      overviewBody.replaceChildren();
      setNotice(notice, "ready", "");
      emptyReader();
      list.scrollTop = 0;
      readerScroll.scrollTop = 0;
    },
  };
}

export function setupEvaluationInspector(host: HTMLElement) {
  const prefix = host.id || "evaluation-inspector";
  host.classList.add("trace-inspector");
  const tablist = traceElement("div", "trace-tabs");
  tablist.setAttribute("role", "tablist");
  tablist.setAttribute("aria-label", "Trace views");
  const panels = tabs.map(({ key, label }, index) => {
    const button = traceElement("button", "trace-tab", label);
    const total = traceElement("span", "trace-tab-count");
    total.setAttribute("aria-hidden", "true");
    total.title = "Recorded entries across loaded pages";
    button.append(total);
    button.type = "button";
    button.id = `${prefix}-tab-${key}`;
    button.setAttribute("role", "tab");
    button.addEventListener("click", () => activate(index));
    const panel = traceElement("div", "trace-panel");
    panel.id = `${prefix}-panel-${key}`;
    panel.setAttribute("role", "tabpanel");
    panel.setAttribute("aria-labelledby", button.id);
    button.setAttribute("aria-controls", panel.id);
    tablist.append(button);
    return { button, total, panel, controls: setupEntries(panel, key) };
  });
  let activeTab = 0;
  function activate(index: number) {
    activeTab = index;
    panels.forEach(({ button, panel }, position) => {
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
    panels[index]!.button.focus();
  });

  const reason = traceElement("details", "trace-run-reason");
  const reasonSummary = traceElement("summary", "");
  const reasonText = traceElement("p", "");
  reasonText.tabIndex = 0;
  reason.append(reasonSummary, reasonText);
  host.replaceChildren(reason, tablist, ...panels.map(({ panel }) => panel));
  host.hidden = true;
  activate(0);

  const [conversation, activity, traffic, prompt] = panels;
  let runId: string | undefined;
  let streamRows: LiveTrialView["stream"]["rows"] | undefined;
  const cache = new WeakMap<Entry["source"], Entry>();
  function entry(row: Entry["source"]) {
    const stored = cache.get(row);
    if (stored) return stored;
    const item = "sequence" in row ? streamEntry(row) : activityEntry(row);
    cache.set(row, item);
    return item;
  }
  let telemetryRows: LiveTrialView["telemetry"]["rows"] | undefined;
  let activityRows: ActivityRowView[] = [];
  let usageSignature = "";

  function reset() {
    for (const { controls, total } of panels) {
      controls.clear();
      setText(total, "");
    }
    reason.open = false;
    reason.hidden = true;
    setText(reasonSummary, "");
    setText(reasonText, "");
    streamRows = undefined;
    telemetryRows = undefined;
    activityRows = [];
    usageSignature = "";
  }

  return {
    show(trial: LiveTrialView, harness: string) {
      if (runId !== trial.run_id) {
        reset();
        runId = trial.run_id;
      }
      reason.hidden = !trial.reason;
      setText(
        reasonSummary,
        trial.reason ? `Run diagnostic · ${compactText(trial.reason, 100)}` : "",
      );
      setText(reasonText, trial.reason ?? "");
      const streamChanged = streamRows !== trial.stream.rows;
      if (streamChanged) {
        streamRows = trial.stream.rows;
        const entries = streamRows.map(entry);
        conversation!.controls.show(entries);
        setText(conversation!.total, count(entries.length));
        const prompts = streamRows
          .filter((row) => row.kind === "system_message" && row.text !== null)
          .map(entry);
        prompt!.controls.show(prompts, harness);
        setText(prompt!.total, count(prompts.length));
      }
      conversation!.controls.notice(trial.stream.status, trial.stream.message);
      prompt!.controls.notice(
        trial.stream.status,
        trial.stream.status === "ready" ? "" : trial.stream.message,
      );

      const telemetryChanged = telemetryRows !== trial.telemetry.rows;
      if (telemetryChanged) {
        telemetryRows = trial.telemetry.rows;
        activityRows = telemetryRows.filter((row) => row.kind !== "http");
        const requests = telemetryRows.filter((row) => row.kind === "http");
        activity!.controls.show(activityRows.map(entry));
        traffic!.controls.show(requests.map(entry));
        setText(activity!.total, count(activityRows.length));
        setText(traffic!.total, count(requests.length));
      }
      const usage = JSON.stringify([trial.usage, trial.usageStatus, trial.usageMessage]);
      if (telemetryChanged || usageSignature !== usage) {
        usageSignature = usage;
        activity!.controls.overview(trial, activityRows);
      }
      activity!.controls.notice(trial.telemetry.status, trial.telemetry.message);
      traffic!.controls.notice(trial.telemetry.status, trial.telemetry.message);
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
