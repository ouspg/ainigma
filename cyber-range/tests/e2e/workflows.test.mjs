import assert from "node:assert/strict";
import { createHash, randomUUID, X509Certificate } from "node:crypto";
import { readFile } from "node:fs/promises";
import { test } from "node:test";
import {
  agentApi,
  loginOperator,
  publishFixture,
  targetGet,
  taskId,
  waitFor,
} from "./range-http.mjs";

async function openBrowser() {
  const { chromium } = await import(process.env.RANGE_PLAYWRIGHT);
  const certificate = new X509Certificate(
    await readFile(process.env.RANGE_GATEWAY_LEAF ?? process.env.RANGE_GATEWAY_CERT),
  );
  const pin = createHash("sha256")
    .update(certificate.publicKey.export({ type: "spki", format: "der" }))
    .digest("base64");
  return chromium.launch({
    executablePath: process.env.RANGE_CHROMIUM,
    headless: true,
    chromiumSandbox: true,
    timeout: 15_000,
    args: [
      "--host-resolver-rules=MAP *.targets.test 127.0.0.1",
      "--ignore-certificate-errors-spki-list=" + pin,
    ],
  });
}

// Chromium applies Fetch overrides to one request only. Reject any redirect
// before forwarding a ticket, even if it stays on the same origin.
async function receipt(browser, endpoint, ticket, variant) {
  const context = await browser.newContext({ serviceWorkers: "block" });
  try {
    const page = await context.newPage();
    page.setDefaultTimeout(7500);
    const client = await context.newCDPSession(page);
    client.on("Fetch.requestPaused", async ({ requestId, request, redirectedRequestId }) => {
      if (redirectedRequestId || new URL(request.url).origin !== new URL(endpoint).origin) {
        await client.send("Fetch.failRequest", { requestId, errorReason: "BlockedByClient" });
        return;
      }
      const headers = Object.entries(request.headers).map(([name, value]) => ({ name, value }));
      headers.push({ name: "x-ainigma-ticket", value: ticket });
      await client.send("Fetch.continueRequest", { requestId, headers });
    });
    await client.send("Fetch.enable");
    const marker = await page.goto(endpoint + "variant.txt");
    assert.equal(marker.status(), 200);
    assert.equal((await marker.text()).trim(), variant);
    const { status, cache, answer } = await page.evaluate(async () => {
      const response = await fetch("/receipt.json", { redirect: "error" });
      return {
        status: response.status,
        cache: response.headers.get("cache-control"),
        answer: (await response.json()).answer,
      };
    });
    assert.equal(status, 200);
    assert.equal(cache, "no-store");
    assert.ok(/^flag\{[0-9a-f]{64}\}$/.test(answer), "Expected a generated receipt");
    const persisted = await page.evaluate(() =>
      JSON.stringify([localStorage, sessionStorage, location.href]),
    );
    assert.ok(!persisted.includes(answer));

    return answer;
  } finally {
    await context.close();
  }
}

await test(
  "browser ingress serves the configured variant and scoring rejects a different run's receipt",
  { timeout: 150_000 },
  async (t) => {
    const { call: operator } = await loginOperator();
    const release = await publishFixture(operator);
    const { agent_id } = await operator("agents", { name: "browser-" + randomUUID() });
    const agent = agentApi((await operator("keys", { agent_id })).key);
    const browser = await openBrowser();
    t.after(async () => {
      await browser.close();
      await operator("agents/disable", { agent_id });
      await operator("logout", {});
    });
    let previousAnswer;
    for (const [variant, points] of [
      ["first", 37],
      ["second", 63],
    ]) {
      const task_id = taskId(release, "workflow-" + variant);
      const { run_id } = await agent("runs", {
        release_id: release.release_id,
        task_id,
        request_id: randomUUID(),
      });
      const report = () => agent("runs/" + run_id);
      try {
        await agent("targets", { run_id, request_id: randomUUID() });
        const ready = await waitFor(async () => {
          const state = await report();
          assert.notEqual(state.target_state, "failed");
          return state.target_state === "ready" && state;
        }, "browser fixture readiness");
        assert.equal(ready.endpoint, "https://" + ready.instance_id + ".targets.test:55401/");
        const { ticket } = await agent("ingress-tickets", { run_id });
        await targetGet(ready.endpoint, undefined, "/receipt.json", 401);
        const answer = await receipt(browser, ready.endpoint, ticket, variant);
        assert.ok(answer !== previousAnswer, "Independent runs must have different receipts");
        const snapshot = { sequence: 1, captured_at: new Date().toISOString() };
        const submit = (value) =>
          agent("submissions", { run_id, answer: value, request_id: randomUUID(), snapshot });
        const wrong = await submit(previousAnswer ?? "incorrect");
        previousAnswer = answer;
        assert.deepEqual([wrong.verdict, wrong.points], ["incorrect", 0]);
        const award = await submit(answer);
        assert.deepEqual([award.verdict, award.points], ["correct", points]);
        await agent("close", { run_id, request_id: randomUUID(), outcome: "completed", snapshot });
        await targetGet(ready.endpoint, ticket, "/receipt.json", 401);
        const stopped = await waitFor(async () => {
          const state = await report();
          return state.target_state === "stopped" && state;
        }, "browser fixture cleanup");
        assert.deepEqual([stopped.attempts, stopped.points, stopped.task_id], [2, points, task_id]);
      } finally {
        if ((await report()).status === "running") await operator("runs/cancel", { run_id });
      }
    }
  },
);
