import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { after, before, test } from "node:test";
import { setTimeout } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { build } from "vite-plus";

const runPath = "/v1/runs/{run_id}";
const streamPath = `${runPath}/stream`;
const activityPath = `${runPath}/telemetry`;
const selectedRun = "1799b8cb-88ef-42c5-8060-70d847c5ac37";
const nextRun = "1799b8cb-88ef-42c5-8060-70d847c5ac38";
const earlierMessage = "Original ledger entry";
const finalMessage = "Final reconciliation note";
const capturedAt = "2026-01-01T00:00:00Z";

// The pinned Linux dev shell supplies the browser, driver and fonts together.
const browserTest = process.env.RANGE_PLAYWRIGHT ? test : test.skip;
let browser;
let script;
let styles;

before(async () => {
  const { RANGE_PLAYWRIGHT, RANGE_CHROMIUM, RANGE_BROWSER_FONTS } = process.env;
  if (!RANGE_PLAYWRIGHT) return;
  assert(RANGE_CHROMIUM && RANGE_BROWSER_FONTS);
  const { chromium } = await import(RANGE_PLAYWRIGHT);
  const entry = fileURLToPath(new URL("../src/lib/trace-reader.ts", import.meta.url));
  const bundle = await build({
    configFile: false,
    logLevel: "silent",
    build: {
      lib: { entry, name: "trace", formats: ["iife"] },
      minify: false,
      write: false,
    },
  });
  script = bundle[0].output.find((asset) => asset.type === "chunk").code;
  styles = await readFile(new URL("../src/styles/inspector.css", import.meta.url), "utf8");
  browser = await chromium.launch({
    executablePath: RANGE_CHROMIUM,
    headless: true,
    chromiumSandbox: true,
    timeout: 15_000,
    env: { PATH: process.env.PATH, FONTCONFIG_FILE: RANGE_BROWSER_FONTS },
  });
});

after(() => browser?.close());

function streamEvent(sequence, text, fields = {}) {
  return {
    sequence,
    schema_version: 1,
    captured_at: capturedAt,
    session_id: "document-review",
    kind: "assistant_message",
    iteration: sequence,
    text,
    ...fields,
  };
}

function capture(sequence, attempt, file) {
  return streamEvent(sequence, null, {
    kind: "http_exchange",
    http_exchange: {
      attempt_id: attempt,
      url: `https://files.example.test/${file}`,
      request_headers: [],
      response_headers: [{ name: "Content-Type", value: "text/plain" }],
      response_body: "Recorded ledger document\n".repeat(80).trimEnd(),
      request_body_truncated: false,
      response_body_truncated: false,
    },
  });
}

function activityEvent(sequence, attempt, kind, phase, fields) {
  return {
    sequence,
    schema_version: 1,
    captured_at: capturedAt,
    session_id: "document-review",
    event_id: `event-${sequence}`,
    attempt_id: attempt,
    kind,
    phase,
    ...fields,
  };
}

function recordedTrace() {
  const stream = Array.from({ length: 205 }, (_, i) => streamEvent(i + 1, `Review note ${i + 1}`));
  stream[0] = streamEvent(1, "Review each ledger.", { kind: "system_message" });
  stream[1] = streamEvent(2, `${"Review note. ".repeat(20)}${earlierMessage}`);
  stream[8] = capture(9, "capture-only", "archive.txt");
  stream[144] = capture(145, "matching-request", "ledger.txt");
  stream[194] = capture(195, "open-request", "working-copy.txt");
  stream[199] = streamEvent(200, "Summarize differences.", { kind: "system_message" });

  const activity = [];
  const add = (...fields) => activity.push(activityEvent(activity.length + 1, ...fields));
  const get = { method: "GET", destination_class: "external" };
  // The matching capture has an independent stream cursor. The HTTP phases
  // and inference 50's phases cross activity page boundaries.
  add("matching-request", "http", "start", get);
  for (let n = 1; n <= 110; n++) {
    const kind = n % 2 ? "tool" : "inference";
    const fields = n % 2 ? { tool_code: "file" } : { model: `Review model ${n}` };
    add(`attempt-${n}`, kind, "start", fields);
    add(`attempt-${n}`, kind, "end", { ...fields, outcome: "success", duration_ms: n });
  }
  add("matching-request", "http", "end", { ...get, outcome: "success", status: 218 });
  add("open-request", "http", "start", get);
  return { stream, activity };
}

function response(fixture, { endpoint, runId, query }) {
  if (endpoint === runPath) return { run_id: runId, http_requests: 0 };
  assert(endpoint === streamPath || endpoint === activityPath, `Unexpected GET ${endpoint}`);
  assert(Number.isSafeInteger(query?.after) && query.before === undefined, "Use an after cursor");
  const feed = endpoint === streamPath ? fixture.stream : fixture.activity;
  // The stream's first response reaches its byte budget before 100 events.
  const limit = endpoint === streamPath && query.after === 0 ? 70 : 100;
  const events = feed.filter((event) => event.sequence > query.after).slice(0, limit);
  return { events, next_after: events.at(-1)?.sequence ?? null };
}

async function mount(t, fixtures, beforeReply = async () => {}) {
  const page = await browser.newPage();
  t.after(() => page.close());
  page.setDefaultTimeout(5000);
  const pageErrors = [];
  page.on("pageerror", (error) => pageErrors.push(error));
  t.after(() => assert.deepEqual(pageErrors, []));
  await page.route("**/*", (route) => route.abort());
  const requests = [];
  const aborted = [];
  const fixtureErrors = [];
  await page.exposeFunction("traceReply", async (request) => {
    requests.push(request);
    try {
      const fixture = fixtures[request.runId];
      assert(fixture, "Unknown fixture run");
      const reply = response(fixture, request);
      const status = (await beforeReply(request)) ?? 200;
      return status === 200 ? { data: reply, response: { status } } : { response: { status } };
    } catch (error) {
      fixtureErrors.push(error);
      throw error;
    }
  });
  t.after(() => assert.deepEqual(fixtureErrors, []));
  await page.exposeFunction("traceAborted", (id) => aborted.push(id));
  await page.setContent('<main id="trace-inspector"></main>');
  await page.addStyleTag({
    content: `${styles}\n[hidden] { display: none !important; }\n:root { --sans: sans-serif; --mono: monospace; }`,
  });
  await page.addScriptTag({ content: script });
  await page.evaluate(() => {
    let id = 0;
    const settled = new Set();
    globalThis.traceSettled = settled;
    const api = {
      async GET(endpoint, { params, signal }) {
        const request = { id: ++id, endpoint, runId: params.path.run_id, query: params.query };
        const onAbort = () => void globalThis.traceAborted(request.id);
        signal.addEventListener("abort", onAbort, { once: true });
        try {
          return await globalThis.traceReply(request);
        } finally {
          signal.removeEventListener("abort", onAbort);
          settled.add(request.id);
        }
      },
    };
    const host = document.querySelector("#trace-inspector");
    const reader = globalThis.trace.setupTraceReader(host, api, (call, signal) => call({ signal }));
    globalThis.selectTrial = (runId, status) =>
      reader.show({ run_id: runId, status, reason: null }, "Document reviewer");
  });
  const host = page.locator("#trace-inspector");
  return {
    requests,
    aborted,
    host,
    tab: (name) => host.getByRole("tab", { name, exact: true }),
    panel: host.getByRole("tabpanel"),
    show: (runId, status = "running") =>
      page.evaluate(([run, state]) => globalThis.selectTrial(run, state), [runId, status]),
    waitForReply: (id) =>
      page.waitForFunction((request) => globalThis.traceSettled.has(request), id),
  };
}

async function badge(tab, count) {
  await tab
    .locator(".trace-tab-count")
    .filter({ hasText: new RegExp(`^${count}$`) })
    .waitFor();
}

const sharedTraffic = browserTest(
  "shared traffic identifies redacted destinations and hides the payload panes",
  async (t) => {
    const record = capture(1, "shared-request", "unused.txt");
    record.http_exchange = {
      attempt_id: "shared-request",
      url: "https://redacted.invalid/",
      request_headers: [],
      response_headers: [],
      request_body_unavailable: "filtered",
      response_body_unavailable: "filtered",
      request_body_truncated: false,
      response_body_truncated: false,
    };
    const { tab, panel, show } = await mount(t, {
      [selectedRun]: {
        stream: [record],
        activity: [
          activityEvent(1, "shared-request", "http", "start", {
            method: "GET",
            destination_class: "provider",
          }),
        ],
      },
    });
    await show(selectedRun, "completed");
    await badge(tab("Traffic"), 1);
    await tab("Traffic").click();
    await panel.getByRole("option", { name: /Destination redacted/ }).click();
    await panel.getByText("URL, headers and bodies are hidden for shared runs.").waitFor();
    assert.doesNotMatch(await panel.innerText(), /redacted\.invalid|Query parameters/);
  },
);

const liveTrace = browserTest(
  "the live trace joins independent pages and keeps the selected request through completion",
  { timeout: 25_000 },
  async (t) => {
    const fixture = recordedTrace();
    const { requests, host, tab, panel, show } = await mount(t, { [selectedRun]: fixture });
    await show(selectedRun);
    await badge(tab("Conversation"), 202);
    await badge(tab("Tools & models"), 110);
    await badge(tab("Traffic"), 3);
    await badge(tab("System prompt"), 2);
    await host.getByText("Live", { exact: true }).waitFor();
    const cursors = (endpoint) =>
      requests.filter((r) => r.endpoint === endpoint).map((r) => r.query.after);
    assert.deepEqual(cursors(streamPath), [0, 70, 170, 205]);
    assert.deepEqual(cursors(activityPath), [0, 100, 200, 223]);

    const search = panel.getByRole("searchbox");
    const reader = panel.getByRole("region");
    const definition = (value) =>
      reader.getByRole("definition").filter({ hasText: new RegExp(`^${value}$`) });
    const list = panel.getByRole("listbox");
    const options = list.getByRole("option");
    const shown = await options.count();
    assert(shown > 0 && shown <= 100, `Visible conversation page contains ${shown} entries`);
    const loaded = requests.length;
    const jump = panel.getByRole("spinbutton", { name: "Go to entry number" });
    await jump.fill("201");
    await jump.press("Enter");
    await reader.getByText("Review note 204", { exact: true }).waitFor();
    await search.fill(earlierMessage);
    await reader.getByText(earlierMessage, { exact: false }).waitFor();
    await badge(tab("Conversation"), 202);

    await tab("System prompt").click();
    await options.filter({ hasText: "Review each ledger." }).click();
    await reader.getByText("Review each ledger.", { exact: true }).waitFor();
    await options.filter({ hasText: "Summarize differences." }).click();
    await reader.getByText("Summarize differences.", { exact: true }).waitFor();

    await tab("Tools & models").click();
    await search.fill("attempt-50");
    assert.equal(await options.count(), 1);
    await definition("Start → End").waitFor();
    await definition("50 ms").waitFor();
    await badge(tab("Tools & models"), 110);

    await tab("Traffic").click();
    await options.filter({ hasText: "/archive.txt" }).click();
    await definition("Capture only").waitFor();
    await options.filter({ hasText: "/ledger.txt" }).click();
    await definition("Start → End").waitFor();
    await definition("218").waitFor();
    await reader.getByLabel("Response body").waitFor();
    await options.filter({ hasText: "/working-copy.txt" }).click();
    await definition("Start only").waitFor();
    const disclosure = reader.getByText("Proxy timing and connection", { exact: true });
    await disclosure.click();
    const scroll = await reader.evaluate((node) => {
      node.scrollTop = 90;
      return node.scrollTop;
    });
    assert(scroll > 0);
    assert.equal(requests.length, loaded);

    async function workingCopyRemainsSelected() {
      assert.match(
        await list.getByRole("option", { selected: true }).innerText(),
        /working-copy\.txt/,
      );
      assert.equal(await disclosure.evaluate((node) => node.parentElement.open), true);
      assert.equal(await reader.evaluate((node) => node.scrollTop), scroll);
    }

    fixture.stream.push(streamEvent(206, "New review note"), streamEvent(207, "Review continues"));
    fixture.activity.push(
      activityEvent(224, "open-request", "http", "end", {
        method: "GET",
        destination_class: "external",
        status: 204,
        outcome: "success",
      }),
    );
    await show(selectedRun);
    await definition("204").waitFor();
    await badge(tab("Conversation"), 204);
    await badge(tab("Traffic"), 3);
    await host.getByText("Live", { exact: true }).waitFor();
    await workingCopyRemainsSelected();
    assert.equal(await disclosure.evaluate((node) => node === document.activeElement), true);

    const pause = host.getByRole("button", { name: "Pause live updates" });
    await pause.click();
    const firstPause = requests.length;
    fixture.stream.push(streamEvent(208, "Review resumed"));
    await show(selectedRun);
    assert.equal(requests.length, firstPause);
    await host.getByRole("button", { name: "Resume live" }).click();
    await badge(tab("Conversation"), 205);
    await host.getByText("Live", { exact: true }).waitFor();

    await pause.click();
    const pausedAt = requests.length;
    for (let sequence = 209; sequence <= 321; sequence++) {
      fixture.stream.push(
        streamEvent(sequence, sequence === 321 ? finalMessage : `Review note ${sequence}`),
      );
    }
    await show(selectedRun, "completed");
    await host.getByRole("button", { name: "Latest", exact: true }).waitFor();
    assert.equal(requests.length, pausedAt);
    await badge(tab("Conversation"), 205);

    await host.getByRole("button", { name: "Latest", exact: true }).click();
    await badge(tab("Conversation"), 318);
    await host.getByText("Recorded", { exact: true }).waitFor();
    await badge(tab("Traffic"), 3);
    await workingCopyRemainsSelected();
    await tab("Conversation").click();
    assert.equal(await search.inputValue(), earlierMessage);
    await search.fill(finalMessage);
    await reader.getByText(finalMessage, { exact: true }).waitFor();
  },
);

const switchingTrial = browserTest(
  "selecting another trial aborts its predecessor's pending pages",
  { timeout: 15_000 },
  async (t) => {
    const delayed = Promise.withResolvers();
    const requested = Promise.withResolvers();
    const switched = { stream: [streamEvent(1, "Replacement trial note")], activity: [] };
    t.after(() => delayed.resolve());
    const { aborted, host, tab, panel, show, waitForReply } = await mount(
      t,
      { [selectedRun]: recordedTrace(), [nextRun]: switched },
      (request) => {
        if (
          request.runId === selectedRun &&
          request.endpoint === streamPath &&
          request.query.after === 70
        ) {
          requested.resolve(request.id);
          return delayed.promise;
        }
      },
    );
    await show(selectedRun);
    const oldRequest = await Promise.race([
      requested.promise,
      setTimeout(5_000, undefined, { ref: false }),
    ]);
    assert(oldRequest, "The original trial requested the second stream page");
    await show(nextRun, "completed");
    await panel.getByRole("region").getByText("Replacement trial note").waitFor();
    assert(aborted.includes(oldRequest), "Changing trials aborted the prior stream request");
    delayed.resolve();
    await waitForReply(oldRequest);
    await badge(tab("Conversation"), 1);
    await badge(tab("Traffic"), 0);
    assert.doesNotMatch(await host.innerText(), /Original ledger entry|working-copy\.txt/);
  },
);

const traceRecovery = browserTest(
  "partial refreshes retain counts and reading position until access is revoked",
  { timeout: 15_000 },
  async (t) => {
    const fixture = recordedTrace();
    let activityStatus = 200;
    const { host, panel, show, tab } = await mount(t, { [selectedRun]: fixture }, ({ endpoint }) =>
      endpoint === activityPath ? activityStatus : 200,
    );
    await show(selectedRun);
    await badge(tab("Tools & models"), 110);
    await tab("Tools & models").click();
    await panel.getByText("Usage & activity summary").click();
    const table = panel.getByRole("region", { name: "Loaded inference by model" });
    const body = panel.locator(".trace-page-overview-body");
    await table.focus();
    await body.evaluate((node) => {
      node.scrollTop = 100;
    });
    const top = await body.evaluate((node) => node.scrollTop);
    assert(top > 0);
    fixture.stream.push(streamEvent(206, "Another message"));
    fixture.activity.push(
      activityEvent(224, "new-model", "inference", "end", {
        model: "Another model",
        outcome: "success",
      }),
    );
    activityStatus = 503;
    await show(selectedRun);
    await badge(tab("Conversation"), 203);
    const retry = host.getByRole("button", { name: "Retry" });
    await retry.waitFor();
    await badge(tab("Tools & models"), 110);
    await badge(tab("Traffic"), 3);
    activityStatus = 200;
    await show(selectedRun);
    await retry.waitFor({ state: "hidden" });
    await badge(tab("Tools & models"), 111);
    await badge(tab("Traffic"), 3);
    assert.equal(await table.evaluate((node) => node === document.activeElement), true);
    assert.equal(await body.evaluate((node) => node.scrollTop), top);
    fixture.activity.push(
      activityEvent(225, "body-failed", "http", "end", {
        method: "GET",
        status: 200,
        outcome: "timeout",
        destination_class: "target",
      }),
    );
    await show(selectedRun);
    await badge(tab("Traffic"), 4);
    await tab("Traffic").click();
    await panel.getByRole("option").getByText("200 · Timeout", { exact: true }).waitFor();
    activityStatus = 403;
    await show(selectedRun);
    await host.getByText("This trace is no longer available to this account.").waitFor();
    assert.equal(await host.getByRole("tabpanel").count(), 0);
    assert.doesNotMatch(
      await host.textContent(),
      /Original ledger entry|Another model|working-copy\\.txt/,
    );
  },
);

const terminalStatus = browserTest(
  "the recorded status distinguishes an agent's unsolved report from cancellation",
  { timeout: 15_000 },
  async (t) => {
    const unsolved = {
      stream: [
        streamEvent(1, null, {
          kind: "tool_result",
          tool_name: "report_unsolved",
          tool_call_id: "end",
          tool_code: "other",
          outcome: "success",
        }),
        streamEvent(2, "No matching result.", { kind: "session_end" }),
      ],
      activity: [],
    };
    const cancelled = {
      stream: [streamEvent(1, "Provider failed.", { kind: "session_end", outcome: "error" })],
      activity: [],
    };
    const { host, show } = await mount(t, { [selectedRun]: unsolved, [nextRun]: cancelled });
    await show(selectedRun, "completed");
    await host.getByText("Agent reported unsolved (report_unsolved)", { exact: true }).waitFor();
    await show(nextRun, "cancelled");
    await host.getByText("Cancelled · Session error", { exact: true }).waitFor();
    assert.doesNotMatch(await host.innerText(), /report_unsolved/);
  },
);

await Promise.all([sharedTraffic, liveTrace, switchingTrial, traceRecovery, terminalStatus]);
