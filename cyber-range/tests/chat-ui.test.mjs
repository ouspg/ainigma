import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { test } from "node:test";

const origin = "https://range-chat.invalid";
const csrf = "fixture-only";
const provider = "compatible-fixture";
const model = "fixture-model";
const harnessName = "Local catalog fixture harness";
const catalog = {
  observed_at: null,
  harnesses: [
    { id: "fixture-harness", name: harnessName, available: true, provider_ids: [provider] },
  ],
  providers: [
    {
      id: provider,
      name: "Fixture provider",
      status: "discovered",
      models: [
        { id: model, name: "Fixture model", is_default: true, default_effort: null, efforts: [] },
      ],
    },
  ],
};

const turns = [
  {
    user: "If I compare two runs, what should I check first?\nMiksi juuri tämä?",
    result: { tool: "reply", text: "First check what the runs have in common. <b>Same task?</b>" },
  },
  {
    user: "Which test runners could I use for that comparison?",
    result: { tool: "options", intent: "options_harnesses", text: "Here are the harnesses." },
  },
  {
    user: "Choose harness fixture-harness",
    result: { tool: "choose", intent: "choose_harness", text: "I can select that harness." },
  },
  {
    user: "Please open the page where I can see the ranking.",
    result: { tool: "navigate", intent: "navigate_standings", text: "Opening Standings." },
  },
  {
    user: "And where do the completed entries appear on this page?",
    result: { tool: "reply", text: "Look in the ranked results." },
  },
  {
    user: "Are incomplete entries shown in the same list?",
    result: { tool: "reply", text: "They appear separately." },
  },
  {
    user: "Can you make a change I did not authorize?",
    result: { tool: "navigate", intent: "publish_release", text: "Invalid fixture response." },
  },
  {
    user: "What can I do in this new conversation?",
    result: { tool: "reply", text: "You can ask how the range works." },
  },
];

const assetTypes = new Map([
  [".css", "text/css"],
  [".js", "text/javascript"],
  [".woff2", "font/woff2"],
  [".woff", "font/woff"],
]);

await test(
  "the console sends free-text chat and applies only restricted local tools",
  { timeout: 45_000 },
  async () => {
    const { RANGE_UI_DIR, RANGE_PLAYWRIGHT, RANGE_CHROMIUM, RANGE_BROWSER_FONTS } = process.env;
    assert(RANGE_UI_DIR && RANGE_PLAYWRIGHT && RANGE_CHROMIUM && RANGE_BROWSER_FONTS);
    const { chromium } = await import(RANGE_PLAYWRIGHT);
    const browser = await chromium.launch({
      executablePath: RANGE_CHROMIUM,
      headless: true,
      chromiumSandbox: true,
      timeout: 15_000,
      env: { PATH: process.env.PATH, FONTCONFIG_FILE: RANGE_BROWSER_FONTS },
    });
    const requests = [];
    const unexpected = [];
    const firstReply = Promise.withResolvers();
    const reference = "be93ef92-9b9e-4d26-b2ec-d67259478c89";
    const attempts = [];
    try {
      const context = await browser.newContext({ serviceWorkers: "block" });
      const page = await context.newPage();
      page.setDefaultTimeout(7500);
      await context.route("**/*", async (route) => {
        const request = route.request();
        const url = new URL(request.url());
        const method = request.method();
        if (url.origin === origin && !url.search) {
          switch (method + " " + url.pathname) {
            case "GET /v1/session":
              for (const selector of ["#signin", "#workspace", ".topbar"]) {
                if (await page.locator(selector).isVisible())
                  unexpected.push(`${selector} visible before the session response`);
              }
              return route.fulfill({
                json: {
                  user_id: "00000000-0000-4000-8000-000000000001",
                  csrf_token: csrf,
                  expires_at: new Date(Date.now() + 3_600_000).toISOString(),
                },
              });
            case "GET /v1/releases":
              return route.fulfill({ json: { releases: [], next_after: null } });
            case "GET /v1/catalog":
              return route.fulfill({ json: catalog });
            case "POST /v1/catalog/chat": {
              const index = requests.length;
              const body = request.postDataJSON();
              if (index === 0) {
                attempts.push(body);
                if (attempts.length === 1) {
                  await firstReply.promise;
                  return route.fulfill({ json: { text: "Stale reply", tool: "reply" } });
                }
                if (attempts.length === 2) {
                  return route.fulfill({
                    status: 503,
                    headers: { "x-request-id": reference, "retry-after": "2" },
                    json: { error: "unavailable" },
                  });
                }
              }
              requests.push({ body, csrf: request.headers()["x-csrf-token"] });
              if (turns[index]) return route.fulfill({ json: turns[index].result });
              break;
            }
            case "GET /":
              return route.fulfill({
                contentType: "text/html",
                body: await readFile(join(RANGE_UI_DIR, "index.html")),
              });
          }
          const asset = /^\/_astro\/([A-Za-z0-9._-]+(\.[A-Za-z0-9]+))$/.exec(url.pathname);
          const contentType = assetTypes.get(asset?.[2]);
          if (method === "GET" && contentType) {
            return route.fulfill({
              contentType,
              body: await readFile(join(RANGE_UI_DIR, "_astro", asset[1])),
            });
          }
        }
        unexpected.push(method + " " + url.origin + url.pathname);
        return route.abort();
      });

      await page.goto(origin + "/#run");
      await page.locator("#view-run").waitFor();
      await page.locator("#run-id").fill("00000000-0000-4000-8000-000000000002");
      await page.locator("#chat-open").click();
      const thread = page.getByRole("log", { name: "Conversation", includeHidden: true });
      const input = page.getByRole("textbox", { name: "Message", exact: true });
      const send = page.getByRole("button", { name: "Send message" });
      const feedback = page.locator("#chat-feedback");
      async function submit(text) {
        await input.fill(text);
        await send.click();
      }

      await submit("Explain cache hits");
      await thread.getByText("Local guide", { exact: true }).waitFor();
      assert.equal(requests.length, 0);

      await page.getByRole("button", { name: "Chat settings" }).click();
      const engine = page.getByLabel("Chat model", { exact: true });
      await engine.selectOption({ label: "Fixture model (Fixture provider)" });
      await page.getByRole("button", { name: "Back to chat" }).click();
      assert.equal(await thread.getByText("Local guide", { exact: true }).count(), 0);

      const [line1, line2] = turns[0].user.split("\n");
      await input.fill(line1);
      await input.press("Shift+Enter");
      await input.pressSequentially(line2);
      assert.equal(await input.inputValue(), turns[0].user);
      await Promise.all([page.waitForRequest(origin + "/v1/catalog/chat"), input.press("Enter")]);
      await feedback.filter({ hasText: /Thinking/ }).waitFor();
      assert.equal(await thread.getAttribute("aria-busy"), "true");
      await send.waitFor({ state: "hidden" });
      await page.getByRole("button", { name: "Stop response" }).waitFor();
      assert.equal(await thread.getByText(turns[0].result.text).count(), 0);
      await page.getByRole("button", { name: "Stop response" }).click();
      const retry = page.getByRole("button", { name: "Retry" });
      await retry.waitFor();
      firstReply.resolve();
      await retry.click();
      await feedback.filter({ hasText: reference }).waitFor();
      await retry.click();
      await thread.getByText(turns[0].result.text).waitFor();
      assert.equal(await thread.getByText("Stale reply").count(), 0);
      assert.equal(await thread.locator(".from-operator").count(), 1);
      assert.equal(new Set(attempts.map((body) => body.request_id)).size, 3);
      for (const body of attempts) {
        assert.deepEqual({ ...body, request_id: null }, { ...attempts[0], request_id: null });
      }
      assert.equal(await thread.locator("b").count(), 0);
      assert.equal(await thread.getAttribute("aria-busy"), "false");

      for (const turn of turns.slice(1, -2)) {
        await submit(turn.user);
        await thread.getByText(turn.result.text).waitFor();
        if (turn.result.tool === "options") {
          await thread.getByText(harnessName, { exact: false }).waitFor();
          await thread.getByText("Tool call", { exact: false }).first().waitFor();
          await thread.getByText("Tool result", { exact: false }).first().waitFor();
        }
        if (turn.result.tool === "choose") {
          const chosen = page.locator("#evaluation-harness option:checked");
          assert.equal(await chosen.textContent(), harnessName);
        }
        if (turn.result.tool === "navigate") {
          const confirm = page.locator("#chat-confirm-navigation");
          await confirm.waitFor();
          assert.equal(new URL(page.url()).hash, "#run");
          assert.equal(await confirm.textContent(), "Open Scoreboard");
          await confirm.click();
          await page.waitForURL(origin + "/#standings");
          await page.locator("#view-scoreboard").waitFor();
          await page
            .locator("#board-message")
            .getByText("No published releases are available.")
            .waitFor();
        }
      }

      // A completed reply must be on screen, even after the status bar
      // changes height or a narrow viewport reflows the conversation.
      for (const width of [1280, 390]) {
        await page.setViewportSize({ width, height: 720 });
        await page.waitForFunction(
          () => {
            const panel = document.querySelector("#chat-panel").getBoundingClientRect();
            const log = document.querySelector("#chat-thread");
            const latest = log.lastElementChild.lastElementChild.getBoundingClientRect();
            return (
              panel.left >= 0 &&
              panel.right <= innerWidth &&
              latest.bottom <= log.getBoundingClientRect().bottom + 1
            );
          },
          undefined,
          { timeout: 2000 },
        );
      }

      const invalid = turns.at(-2);
      await submit(invalid.user);
      await page.locator('#chat-feedback[data-tone="error"]').waitFor();
      assert.equal(await thread.getByText(invalid.result.text).count(), 0);
      assert.equal(new URL(page.url()).hash, "#standings");
      await page.getByRole("button", { name: "Close chat" }).click();
      await page.getByRole("button", { name: "Open chat" }).click();
      assert.equal((await thread.textContent()).trim(), "");
      const restarted = turns.at(-1);
      await submit(restarted.user);
      await thread.getByText(restarted.result.text).waitFor();

      assert.equal(requests.length, turns.length);
      const requestIds = new Set();
      for (const [index, request] of requests.entries()) {
        assert.equal(request.csrf, csrf);
        const { request_id, ...command } = request.body;
        assert.match(request_id, /^[0-9a-f-]{36}$/);
        requestIds.add(request_id);
        const history =
          index === turns.length - 1
            ? []
            : turns.slice(Math.max(0, index - 4), index).map(({ user, result }) => ({
                user,
                assistant: result.text,
              }));
        if (history.length === 0 && command.history === undefined) command.history = [];
        assert.deepEqual(command, {
          message: turns[index].user,
          provider,
          model,
          view: index <= 3 ? "run" : "standings",
          history,
        });
      }
      assert.equal(requestIds.size, turns.length);
      assert.deepEqual(unexpected, []);
    } finally {
      firstReply.resolve();
      await browser.close();
    }
  },
);
