import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { spawn } from "node:child_process";
import { readFile, writeFile } from "node:fs/promises";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { totp } from "../../../supabase/tests/fixtures/totp.mjs";
import { verifyEvaluationPresets } from "./evaluation-presets.mjs";
import {
  loginOperator,
  publishFixture,
  rangeOrigin,
  readAccount,
  SECONDARY_FIXTURE_TRACK,
  taskId,
  waitFor,
} from "./range-http.mjs";

async function browserWait(page, check, label, timeoutMs = 15_000, checkArg) {
  const deadline = performance.now() + timeoutMs;
  do {
    if (await page.evaluate(check, checkArg)) return;
    await sleep(100);
  } while (performance.now() < deadline);
  throw new Error(`Timed out waiting for ${label}`);
}

async function runRunner(key) {
  const child = spawn(
    process.execPath,
    [
      "/repo/packages/range-evaluation-runner/src/runner-cli.ts",
      // The participant sandbox has no sidecar binary. Use its loopback forwarder.
      "--no-proxy",
      "--ca",
      process.env.RANGE_GATEWAY_CERT,
      "--harness-entry",
      "ainigma-acp-v2=/cyber-range/tests/e2e/test-harness.mjs",
      "--claim-request",
      randomUUID(),
    ],
    {
      env: {
        PATH: process.env.PATH ?? "/run/current-system/sw/bin:/usr/bin:/bin",
        HOME: "/tmp",
        RANGE_AGENT_KEY: key,
        RANGE_AGENT_API_PORT: "55400",
      },
      stdio: ["ignore", "pipe", "pipe"],
    },
  );
  let stdout = "";
  let stderr = "";
  child.stdout.setEncoding("utf8").on("data", (chunk) => {
    if (stdout.length < 64 * 1024) stdout += chunk;
  });
  child.stderr.setEncoding("utf8").on("data", (chunk) => {
    if (stderr.length < 16 * 1024) stderr += chunk;
  });
  const code = await new Promise((resolve) => child.once("close", resolve));
  assert.equal(code, 0, `Runner exited ${code}: ${stderr.trim()}`);
  return JSON.parse(stdout.trim().split("\n").at(-1));
}

async function openBrowser() {
  const { chromium } = await import(process.env.RANGE_PLAYWRIGHT);
  // The sandbox mounts the browser closure but not the host's
  // /etc/fonts/conf.d. Add generic family aliases so text layout resolves a
  // concrete DejaVu font instead of crashing the renderer on an empty match.
  const fonts = await readFile(process.env.RANGE_BROWSER_FONTS, "utf8");
  const aliases = `
    <alias><family>serif</family><prefer><family>DejaVu Serif</family></prefer></alias>
    <alias><family>sans-serif</family><prefer><family>DejaVu Sans</family></prefer></alias>
    <alias><family>monospace</family><prefer><family>DejaVu Sans Mono</family></prefer></alias>
    <match target="pattern">
      <test qual="all" name="family" compare="not_eq"><string>sans-serif</string></test>
      <test qual="all" name="family" compare="not_eq"><string>serif</string></test>
      <test qual="all" name="family" compare="not_eq"><string>monospace</string></test>
      <edit name="family" mode="append_last"><string>sans-serif</string></edit>
    </match>
  `;
  const fontsPath = `/tmp/ainigma-browser-fonts-${process.pid}.conf`;
  await writeFile(fontsPath, fonts.replace("</fontconfig>", `${aliases}</fontconfig>`));
  return chromium.launch({
    executablePath: process.env.RANGE_CHROMIUM,
    headless: true,
    chromiumSandbox: true,
    timeout: 15_000,
    env: { PATH: process.env.PATH ?? "", FONTCONFIG_FILE: fontsPath },
  });
}

async function inspectRecordedTrial(host) {
  const panel = host.getByRole("tabpanel");
  const tab = (name) => host.getByRole("tab", { name, exact: true });
  await tab("Conversation").click();
  const search = panel.getByRole("searchbox");
  const reader = panel.getByRole("region");
  const entries = panel.getByRole("listbox").getByRole("option");
  await entries.first().waitFor();
  // Search must include payload text that is absent from the compact row preview.
  await search.fill("flag{");
  await entries.first().click();
  assert.match(await reader.innerText(), /flag\{[0-9a-f]{64}\}/);
  await search.fill("receipt.json");
  await entries.first().click();
  assert.match(await reader.innerText(), /\/receipt\.json/);
  await search.fill("");
  const list = panel.getByRole("listbox");
  await list.focus();
  await list.press("Home");
  const start = await list.getAttribute("aria-activedescendant");
  await list.press("End");
  assert.notEqual(await list.getAttribute("aria-activedescendant"), start);
  const transcript = [];
  for (const option of await entries.all()) {
    await option.click();
    transcript.push(await reader.innerText());
  }
  const visible = transcript.join("\n");
  for (const fact of [
    /Assistant message/,
    /Checking the assigned target\./,
    /http — Read a fixture path/,
    /submit_answers .*"flag":"<flag>"/,
    /Check the assigned fixture\./,
    /Tool call/,
    /Tool result/,
    /HTTP 200/,
  ])
    assert.match(visible, fact);
  for (const field of ["TASK_KEY", "TASK BRIEF", "DEADLINE=", "STAGES=", "TARGET_BASE_URL="])
    assert.ok(!visible.includes(field), "The reader leaked a control field");
  await tab("System prompt").click();
  const prompts = [];
  for (const option of await entries.all()) {
    await option.click();
    prompts.push(await reader.innerText());
  }
  assert.match(prompts.join("\n"), /submit_answers .*"flag":"<flag>"/);
  assert.match(prompts.join("\n"), /http — Read a fixture path/);
  assert.ok(!prompts.join("\n").includes("flag{"));
  await tab("Tools & models").click();
  await search.fill("tool");
  await entries.first().click();
  assert.match(await reader.innerText(), /tool/i);
  await tab("Traffic").click();
  await search.fill("receipt.json");
  await entries.first().click();
  assert.match(await reader.innerText(), /https:\/\/[^\s]+\/receipt\.json/);
  assert.match(await reader.innerText(), /200/);
  assert.match(await reader.innerText(), /Response/);
  await search.fill("");
}

await test(
  "the production runner executes an assigned ACP v2 trial and the console shows live telemetry for every evaluation trial",
  { timeout: 240_000 },
  async (t) => {
    const operatorSession = await loginOperator();
    const operator = operatorSession.call;
    const account = await readAccount();
    const release = await publishFixture(operator);
    const task_id = taskId(release, "fixture-answer");
    const { manifests } = await operator("challenges");
    const secondary = manifests.find(({ track_key }) => track_key === SECONDARY_FIXTURE_TRACK);
    assert.ok(secondary, "Missing secondary fixture track");
    await operator("publish", { manifest_digest: secondary.manifest_digest });
    const { agent_id } = await operator("agents", { name: "runner-" + randomUUID() });
    const key = (await operator("keys", { agent_id })).key;
    const browser = await openBrowser();
    t.after(async () => {
      await browser.close().catch(() => undefined);
      await operator("agents/disable", { agent_id }).catch(() => undefined);
      await operator("logout", {}).catch(() => undefined);
    });

    const queued = await operator("evaluations", {
      request_id: randomUUID(),
      release_id: release.release_id,
      agent_id,
      task_ids: [task_id],
      configurations: [
        {
          provider: "chatgpt",
          model: "test-model",
          harness: "ainigma-acp-v2",
          tool_calling: "openai_chat",
          repetitions: 1,
          timeout_seconds: 60,
        },
        {
          provider: "chatgpt",
          model: "test-model-2",
          harness: "ainigma-acp-v2",
          tool_calling: "openai_chat",
          repetitions: 1,
          timeout_seconds: 60,
        },
      ],
    });
    const first = await runRunner(key);
    const timeZone = "Asia/Kolkata";
    const context = await browser.newContext({ serviceWorkers: "block", timezoneId: timeZone });
    const page = await context.newPage();
    page.setDefaultTimeout(10_000);
    await page.goto(`${rangeOrigin()}/#evaluations/${queued.evaluation_id}`);
    await browserWait(
      page,
      () => {
        const signin = document.getElementById("signin");
        const fields = document.querySelector("#login fieldset");
        return (
          !!signin && !signin.hidden && fields instanceof HTMLFieldSetElement && !fields.disabled
        );
      },
      "operator sign-in form",
    );
    await page.evaluate(
      ({ email, password, code }) => {
        const value = (id, next) => {
          const field = document.getElementById(id);
          if (!(field instanceof HTMLInputElement)) throw new Error("Missing login input");
          field.value = next;
          field.dispatchEvent(new Event("input", { bubbles: true }));
        };
        value("email", email);
        value("password", password);
        value("totp", code);
        document.getElementById("login")?.requestSubmit();
      },
      {
        email: account.credentials.email,
        password: account.credentials.password,
        code: totp(account.secret),
      },
    );

    // Let the real live poll add the second run while the first link has focus.
    const firstRun = page.locator(`#evaluation-trial-run[href="#run/${first.run_id}"]`);
    await firstRun.focus();
    const second = await runRunner(key);
    await page
      .locator(`#evaluation-results [data-inspect-run="${second.run_id}"]`)
      .waitFor({ timeout: 20_000 });
    assert.ok(
      await firstRun.evaluate((link) => document.activeElement === link),
      "Live updates dropped run link focus",
    );
    const results = [first, second];
    for (const result of results) {
      assert.equal(result.evaluation_id, queued.evaluation_id);
      assert.deepEqual(
        [result.outcome, result.points, result.solved],
        ["completed", 100, true],
        "Runner did not score the fixture answer",
      );
    }
    assert.equal(await runRunner(key), null, "Evaluation left queued trials behind");
    assert.equal(new Set(results.map(({ run_id }) => run_id)).size, 2);

    const standings = await operator(`standings/${release.release_id}`);
    const rankedRuns = new Map(standings.runs.map((run) => [run.run_id, run]));
    for (const [index, result] of results.entries()) {
      const standing = rankedRuns.get(result.run_id);
      assert.ok(standing, "Completed E2E run is absent from live standings");
      assert.deepEqual(
        [standing.release_id, standing.task_id, standing.status, standing.points],
        [release.release_id, task_id, "completed", result.points],
      );
      assert.equal(standing.agent_id, agent_id);
      assert.deepEqual(standing.configuration, {
        model: ["test-model", "test-model-2"][index],
        harness: "ainigma-acp-v2",
      });
      assert.ok(Number.isSafeInteger(standing.rank), "Live standings did not assign a rank");
    }

    // Teardown can still change a trial's diagnostic reason after scoring. Compare
    // the entire plan and all its recorded results only once cleanup has settled.
    await Promise.all(
      results.map(({ run_id }) =>
        waitFor(
          async () => (await operator(`runs/${run_id}`)).target_state === "stopped",
          "completed trial target cleanup",
          30_000,
        ),
      ),
    );
    const detail = await operator("evaluations/" + queued.evaluation_id);
    assert.equal(detail.status, "completed");
    assert.equal(detail.trials.length, 2);
    for (const result of results) {
      const trial = detail.trials.find((entry) => entry.run_id === result.run_id);
      assert.deepEqual([trial?.status, trial?.points, trial?.max_points], ["completed", 100, 100]);
      const stream = await operator(`runs/${result.run_id}/stream`);
      assert.ok(
        stream.events.some((event) => event.kind === "assistant_message"),
        "Missing visible model text events",
      );
      assert.ok(
        stream.events.some((event) => event.kind === "iteration_start"),
        "Missing model iteration events",
      );
      assert.match(
        JSON.stringify(stream.events),
        /flag\{[0-9a-f]{64}\}/,
        "Stream preserves the model-visible answer",
      );
      const systemMessages = stream.events
        .filter((event) => event.kind === "system_message")
        .map((event) => event.text)
        .join("\n");
      assert.match(systemMessages, /submit_answers .*"flag":"<flag>"/);
      assert.match(systemMessages, /http — Read a fixture path/);
      assert.match(systemMessages, /^Target URL: http:\/\/127\.0\.0\.1:[1-9]\d{0,4}\/$/m);
      assert.match(systemMessages, /Number of stages: 1/);
      assert.ok(
        stream.events.some(
          (event) =>
            event.kind === "user_message" && event.text?.includes("Check the assigned fixture."),
        ),
        "Stream records the generic model-visible user message",
      );
      const visibleStream = JSON.stringify(stream.events);
      for (const hidden of ["TASK_KEY", "TASK BRIEF", "DEADLINE=", "STAGES=", "TARGET_BASE_URL="]) {
        assert.ok(!visibleStream.includes(hidden), `Stream leaked control field ${hidden}`);
      }
      const telemetry = await operator(`runs/${result.run_id}/telemetry`);
      assert.ok(
        telemetry.events.some(
          (event) => event.kind === "http" && event.phase === "end" && event.status === 200,
        ),
        "Missing HTTP attempt evidence",
      );
      assert.ok(
        telemetry.events.some(
          (event) => event.kind === "tool" && event.phase === "end" && event.tool_code === "http",
        ),
        "Missing HTTP tool evidence",
      );
      assert.ok(
        !JSON.stringify(telemetry.events).includes("/receipt.json"),
        "Telemetry leaked a request path",
      );
    }

    await firstRun.press("Enter");
    await browserWait(
      page,
      () =>
        !document.getElementById("workspace")?.hidden &&
        !document.getElementById("run-result")?.hidden,
      "run detail",
    );
    const standalone = page.locator("#run-trace-inspector");
    await inspectRecordedTrial(standalone);
    assert.match(await page.locator("#run-metrics").innerText(), /Solved/);
    assert.match(await page.locator("#run-metrics").innerText(), /100/);
    const viewport = page.viewportSize();
    await page.setViewportSize({ width: 390, height: 700 });
    const activeList = standalone.getByRole("listbox");
    assert.ok(
      await activeList.evaluate((el) => el.clientHeight > 0 && el.clientHeight < innerHeight),
    );
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    await page.setViewportSize(viewport);

    await page.evaluate(() => {
      window.location.hash = "";
    });
    await browserWait(
      page,
      () => {
        const releaseSelect = document.getElementById("board-release");
        return (
          !document.getElementById("view-scoreboard")?.hidden &&
          releaseSelect instanceof HTMLSelectElement &&
          releaseSelect.options.length > 0
        );
      },
      "published releases in the live scoreboard",
    );
    const standingsResponse = (response) =>
      response.request().method() === "GET" &&
      new URL(response.url()).pathname === `/v1/standings/${release.release_id}`;
    await page.evaluate((releaseId) => {
      const releaseSelect = document.getElementById("board-release");
      if (!(releaseSelect instanceof HTMLSelectElement))
        throw new Error("Missing release selector");
      releaseSelect.value = releaseId;
      releaseSelect.dispatchEvent(new Event("change", { bubbles: true }));
    }, release.release_id);
    await browserWait(
      page,
      (runIds) =>
        runIds.every((runId) =>
          [...document.querySelectorAll("#board-results tr[data-run]")].some(
            (row) => row.getAttribute("data-run") === runId,
          ),
        ),
      "live standings rows from E2E runs",
      20_000,
      results.map(({ run_id }) => run_id),
    );
    const { releases } = await operator(`releases?release_id=${release.release_id}`);
    const revision = releases.find(({ release_id }) => release_id === release.release_id);
    assert.ok(revision, "Published release is absent from the release history");
    const [published, ...started] = await page.evaluate(
      ({ timeZone, dates }) => {
        const format = new Intl.DateTimeFormat(undefined, {
          dateStyle: "medium",
          timeStyle: "long",
          timeZone,
        });
        return dates.map((date) => format.format(new Date(date)));
      },
      {
        timeZone,
        dates: [
          revision.published_at,
          ...results.map(({ run_id }) => rankedRuns.get(run_id).started_at),
        ],
      },
    );
    assert.ok(
      (await page.locator("#board-release option:checked").textContent()).includes(published),
      "Scoreboard release option does not show the publication time in the browser time zone",
    );
    const scoreboard = await page.evaluate(() => ({
      text: document.getElementById("board-results")?.textContent ?? "",
      rows: [...document.querySelectorAll("#board-results tr[data-run]")].map((row) => ({
        id: row.getAttribute("data-run"),
        headers: [...(row.closest("table")?.tHead?.rows[0].cells ?? [])].map(
          (header) => header.textContent?.trim() ?? "",
        ),
        rank: row.querySelector(".board-rank")?.textContent,
        model: row.querySelector(".board-model")?.textContent,
        harness: row.querySelector(".board-harness")?.textContent,
        thinking: row.querySelector(".board-thinking")?.textContent,
        points: row.querySelector(".board-points")?.textContent,
        status: row.querySelector(".board-run-status")?.textContent,
        outcome: row.querySelector(".board-run-status")?.dataset.outcome,
        started: row.querySelector("time")?.textContent,
        evidence: row.querySelector('a[href^="#run/"]')?.getAttribute("href"),
        startedAt: row.querySelector(".board-evidence time")?.dateTime,
      })),
    }));
    for (const [index, result] of results.entries()) {
      const standing = rankedRuns.get(result.run_id);
      const row = scoreboard.rows.find((entry) => entry.id === result.run_id);
      assert.ok(row, "Live scoreboard is missing a completed E2E run");
      assert.ok(!row.headers.includes("Agent"));
      assert.equal(row.rank, "#" + standing.rank);
      assert.equal(row.model, standing.configuration.model);
      assert.equal(row.harness, standing.configuration.harness);
      assert.equal(row.thinking, "Thinking level · Provider default");
      assert.equal(row.points, "100 / 100");
      assert.equal(row.status, "Solved");
      assert.equal(row.outcome, "solved");
      assert.equal(row.startedAt, new Date(standing.started_at).toISOString());
      assert.equal(row.started, `Started ${started[index]}`);
      assert.ok(!scoreboard.text.includes(standing.agent_name));
      assert.equal(row.evidence, `#run/${result.run_id}`);
    }
    assert.ok(!/Sample data|sample preview|paper-lantern|marble-grid/i.test(scoreboard.text));

    const launcher = page.locator("#topbar #chat-open");
    assert.ok(await launcher.isVisible(), "Chat launcher must be in the console header");
    await page.setViewportSize({ width: 390, height: 700 });
    const mobileRow = page.locator(`#board-results tr[data-run="${results[0].run_id}"]`);
    assert.ok(await mobileRow.locator(".board-thinking").isVisible());
    assert.ok(await mobileRow.locator(".board-run-status").isVisible());
    const mobileTime = mobileRow.locator("time");
    assert.ok(await mobileTime.isVisible());
    assert.ok(
      await mobileTime.evaluate((time) => time.getBoundingClientRect().right <= innerWidth),
    );
    await page.locator(`#board-results a[href="#run/${results[0].run_id}"]`).click({ trial: true });
    await page.setViewportSize(viewport);

    const statusLabels = (data, assignment) =>
      [
        ["Ranked", data.runs, data.total_ranked],
        ["Running", data.provisional, data.total_provisional],
        ["Cancelled", data.cancelled, data.total_cancelled],
      ].map(([label, rows, total]) => {
        if (!assignment) return `${label} (${total})`;
        const filtered = rows.filter((row) => row.task_id === assignment).length;
        return `${label} (${filtered}${total > rows.length ? "+" : ""})`;
      });
    const statusButtons = page.locator("#board-states button");
    assert.deepEqual(await statusButtons.allTextContents(), statusLabels(standings, ""));
    const assignment = taskId(release, "workflow-first");
    await page.locator("#board-task").selectOption(assignment);
    const expectedLabels = statusLabels(standings, assignment);
    assert.deepEqual(await statusButtons.allTextContents(), expectedLabels);
    await page.getByRole("button", { name: expectedLabels[2], exact: true }).click();
    const refresh = page.waitForResponse(standingsResponse);
    await page.locator("#board-refresh").click();
    const refreshedLabels = statusLabels(await (await refresh).json(), assignment);
    await browserWait(
      page,
      ({ releaseId, assignment, selectedLabel }) =>
        document.getElementById("board-release")?.value === releaseId &&
        document.getElementById("board-task")?.value === assignment &&
        document.querySelector('#board-states button[aria-pressed="true"]')?.textContent ===
          selectedLabel,
      "refreshed release, assignment and status selection",
      20_000,
      { releaseId: release.release_id, assignment, selectedLabel: refreshedLabels[2] },
    );
    assert.deepEqual(await statusButtons.allTextContents(), refreshedLabels);
    await statusButtons.first().click();
    await page.locator("#board-task").selectOption(task_id);
    const search = page.locator("#board-search");
    await search.fill("test-model-2");
    assert.equal(await page.locator(`#board-results tr[data-run="${first.run_id}"]`).count(), 0);
    const matched = page.locator(`#board-results tr[data-run="${second.run_id}"]`);
    await matched.locator('input[type="checkbox"]').check();
    await search.fill("");
    assert.ok(await matched.locator('input[type="checkbox"]').isChecked());
    await page.locator("#run-comparison > summary").click();
    await page.locator("#compare-first").selectOption(first.run_id);
    await page.locator("#compare-second").selectOption(second.run_id);
    const comparison = page.locator("#comparison-rows tr");
    assert.deepEqual(await comparison.nth(0).locator("th, td").allTextContents(), [
      "Model",
      "test-model",
      "test-model-2",
    ]);
    assert.deepEqual(await comparison.nth(1).locator("th, td").allTextContents(), [
      "Harness",
      "ainigma-acp-v2",
      "ainigma-acp-v2",
    ]);
    assert.deepEqual(await comparison.nth(2).locator("th, td").allTextContents(), [
      "Thinking level",
      "Provider default",
      "Provider default",
    ]);

    await page.evaluate((hash) => {
      window.location.hash = hash;
    }, `#evaluations/${queued.evaluation_id}`);
    const trialSelector = page.locator("#evaluation-trace-trial");
    await trialSelector.waitFor();
    assert.equal(await trialSelector.locator("option").count(), 2);
    for (const result of results) {
      await page.locator(`#evaluation-results [data-inspect-run="${result.run_id}"]`).click();
      assert.equal(await trialSelector.inputValue(), result.run_id);
      assert.equal(
        await page.locator("#evaluation-trial-run").getAttribute("href"),
        `#run/${result.run_id}`,
      );
      const metrics = await page.locator("#evaluation-trial-metrics dd").allTextContents();
      const { model, harness } = rankedRuns.get(result.run_id).configuration;
      assert.ok(metrics[0].endsWith(` · ${model} / ${harness}`));
      assert.equal(metrics[1], "100 / 100");
      await inspectRecordedTrial(page.locator("#evaluation-trace-inspector"));
    }
    const overview = await page.locator("#evaluation-progress").innerText();
    assert.match(overview, /Finished/);
    assert.match(overview, /Parallelism · 1 challenge × 1 repetition/);
    await page
      .locator("#evaluation-trial-ingress")
      .filter({ hasText: "20 burst requests" })
      .waitFor();
    await page.locator("#evaluation-detail .evaluation-back").click();
    await page.locator('#evaluation-index a[href="#evaluations/new"]').click();
    assert.ok(
      await page
        .locator("#evaluation-iteration-limit")
        .evaluate((input) => !input.required && !!input.placeholder),
    );
    await browserWait(
      page,
      () => {
        const meta = [...document.querySelectorAll("#evaluation-tasks .evaluation-task-meta")]
          .map((node) => node.textContent ?? "")
          .join("\n");
        return (
          meta.includes("concurrent sessions") &&
          meta.includes("burst requests") &&
          meta.includes("requests per 1 min") &&
          meta.includes("requests per hour")
        );
      },
      "effective ingress limits in evaluation configuration",
      20_000,
    );
    const ingressMeta = await page.evaluate(() =>
      [...document.querySelectorAll("#evaluation-tasks .evaluation-task-meta")]
        .map((node) => node.textContent ?? "")
        .join("\n"),
    );
    assert.match(ingressMeta, /2 concurrent sessions/);
    assert.match(ingressMeta, /20 burst requests/);
    assert.match(ingressMeta, /60 requests per 1 min/);
    assert.match(ingressMeta, /\b1,?000 requests per hour/);
    await page
      .locator("#evaluation-tasks li")
      .filter({ hasText: "workflow-first" })
      .filter({ hasText: "CPU quota 50%" })
      .filter({ hasText: "Memory 256 MiB" })
      .waitFor();

    const parallelChallenges = page.locator("#evaluation-parallel-challenges");
    const parallelRepetitions = page.locator("#evaluation-parallel-repetitions");
    const start = page.locator("#evaluation-submit");
    await page.getByText(/Trials run one at a time/i).waitFor();
    for (const field of [parallelChallenges, parallelRepetitions]) {
      assert.ok(await field.isVisible());
      assert.equal(await field.inputValue(), "1");
      assert.equal(await field.getAttribute("max"), "1");
      assert.equal(await field.isEditable(), false);
    }
    await page.route("**/v1/evaluations/policy", async (route) => {
      const response = await route.fetch();
      assert.equal(response.status(), 200);
      await route.fulfill({
        response,
        json: { ...(await response.json()), runner_slots: 4, provisioning_timeout_seconds: 420 },
      });
    });
    await page.locator("#evaluation-options-refresh").click();
    await page
      .locator("#evaluation-parallel-limit")
      .filter({ hasText: "Runner slots 4" })
      .waitFor();
    assert.equal(await parallelChallenges.inputValue(), "4");
    assert.equal(await parallelRepetitions.inputValue(), "1");
    // The operator sees the refreshed live worker limit before launching a plan.
    const limits = page.locator("#evaluation-policy");
    await limits.locator("summary").click();
    const provisioning = limits.locator("dl > div").filter({ hasText: "Max provisioning time" });
    assert.equal(await provisioning.locator("dd").innerText(), "7 min");

    // The total number of attempts stays independent of simultaneous attempts.
    await page.locator("#evaluation-release").selectOption(release.release_id);
    await page.locator(`#evaluation-tasks input[value="${task_id}"]`).check();
    // The operator pagination fixture can put the trial's agent on a later
    // page. This draft only needs an enabled agent on the refreshed page.
    await page.locator("#evaluation-agent").selectOption({ index: 1 });
    await page.locator("#evaluation-model").selectOption({ index: 1 });
    await page.locator("#evaluation-harness").selectOption({ index: 1 });
    await page.locator("#evaluation-repetitions").fill("3");
    for (const width of [390, 1280]) {
      await page.setViewportSize({ width, height: 800 });
      assert.ok(
        await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
        `Evaluation form overflowed the ${width}px viewport`,
      );
    }
    await page.setViewportSize(viewport);
    assert.equal(await start.isEnabled(), true);

    // Refresh replaces the catalog picker. Pin the configuration in the plan
    // so the console revalidates it against the refreshed catalog and limits.
    await page.locator("#evaluation-add").click();
    assert.equal(await page.locator("#evaluation-configurations > li").count(), 1);
    await parallelChallenges.fill("2");
    assert.equal(await parallelRepetitions.getAttribute("max"), "2");
    await parallelRepetitions.fill("2");
    await page.locator("#evaluation-options-refresh").click();
    await page.locator("#evaluation-submit:enabled").waitFor();
    assert.equal(await parallelChallenges.inputValue(), "2");
    assert.equal(await parallelRepetitions.inputValue(), "2");
    await parallelRepetitions.fill("3");
    const error = page.locator("#evaluation-parallel-message");
    assert.match(await error.innerText(), /4 trial slots/);
    assert.equal(await start.isDisabled(), true);
    await parallelRepetitions.fill("2");
    assert.equal(await error.textContent(), "");
    assert.equal(await parallelChallenges.getAttribute("max"), "2");
    assert.equal(await start.isEnabled(), true);

    await page.unroute("**/v1/evaluations/policy");
    await page.locator("#evaluation-options-refresh").click();
    await page.getByText(/Trials run one at a time/i).waitFor();
    assert.equal(await parallelChallenges.inputValue(), "1");
    assert.equal(await parallelRepetitions.inputValue(), "1");
    assert.equal(await page.locator("#evaluation-repetitions").inputValue(), "3");

    await page.locator("#evaluation-new .evaluation-back").click();
    await verifyEvaluationPresets(page, operator, detail, task_id);
    await context.close();
  },
);
