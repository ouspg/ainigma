import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import {
  agentApi,
  apiWith,
  assertPublic,
  loginOperator,
  publishFixture,
  rejectApi,
  taskId,
} from "./range-http.mjs";

await test(
  "operators can recover lost key metadata and rotate a running agent exactly once",
  { timeout: 60_000 },
  async (t) => {
    const { call, headers } = await loginOperator();
    const { agent_id } = await call("agents", { name: "rotation-" + randomUUID() });
    const detail = async () => {
      const agent = await call("agents/" + agent_id);
      assert.ok(
        agent.keys.every((entry) => !("key" in entry)),
        "Inventory must never return bearer keys",
      );
      assertPublic(agent);
      return agent;
    };
    t.after(async () => {
      await call("agents/disable", { agent_id });
      await call("logout", {});
    });
    assert.deepEqual((await detail()).keys, []);
    for (const options of [
      { name: " " },
      { name: "x".repeat(65) },
      { name: "line\nbreak" },
      { expires_in_days: 0 },
      { expires_in_days: 366 },
      { expires_in_days: 1.5 },
    ]) {
      await rejectApi(call, "keys", { agent_id, ...options }, 400, "invalid_input");
    }
    await call("keys", { agent_id, name: "discarded", expires_in_days: 1 });
    const [lost] = (await detail()).keys;
    assert.deepEqual([lost.name, lost.status, lost.last_used_at], ["discarded", "active", null]);
    assert.ok(
      Math.abs(Date.parse(lost.expires_at) - Date.parse(lost.created_at) - 86_400_000) < 1000,
    );
    assert.ok((await call("revoke", { key_id: lost.key_id })).revoked);

    const release = await publishFixture(call);
    const original = await call("keys", { agent_id, name: "original" });
    const previous = agentApi(original.key);
    const request = {
      request_id: randomUUID(),
      release_id: release.release_id,
      task_id: taskId(release, "fixture-answer"),
    };
    const run = await previous("runs", request);
    const rotate = { key_id: original.key_id, name: "replacement" };
    const csrfMissing = apiWith({ origin: headers.origin, cookie: headers.cookie });
    await rejectApi(csrfMissing, "keys/rotate", rotate, 403, "forbidden");
    const results = await Promise.all([0, 1].map(() => call("keys/rotate", rotate, [200, 409])));
    assert.equal(results.filter((reply) => reply.error === "conflict").length, 1);
    const replacement = results.find((reply) => reply.key_id);
    assert.ok(
      replacement && replacement.key !== original.key,
      "rotation must issue one fresh credential",
    );
    await rejectApi(previous, "runs", request, 401, "unauthorized");
    const active = agentApi(replacement.key);
    assert.deepEqual(await active("runs", request), run);
    const { keys, runs } = await detail();
    assert.equal(keys.length, 3);
    assert.equal(runs.length, 1);
    assert.equal(runs[0].run_id, run.run_id);
    assert.ok(
      Number.isFinite(Date.parse(keys.find((key) => key.key_id === original.key_id).last_used_at)),
    );
    assert.deepEqual(
      keys.filter((entry) => entry.status === "active").map((entry) => entry.key_id),
      [replacement.key_id],
    );
    await active("close", { run_id: run.run_id, request_id: randomUUID(), outcome: "cancelled" });
    assert.ok((await call("agents/disable", { agent_id })).disabled);
    assert.ok((await detail()).keys.every((entry) => entry.status === "revoked"));
    await rejectApi(call, "keys", { agent_id }, 409, "conflict");
    await rejectApi(active, "runs/" + run.run_id, undefined, 401, "unauthorized");
  },
);

await test(
  "operator pagination uses scoped cursors and never returns key secrets",
  { timeout: 60_000 },
  async (t) => {
    const { call } = await loginOperator();
    t.after(() => call("logout", {}));
    const created = new Set();
    const prefix = randomUUID();
    for (let n = 0; n < 51; n++) {
      created.add((await call("agents", { name: prefix + "-" + n })).agent_id);
    }
    const first = await call("agents");
    assertPublic(first);
    assert.equal(first.agents.length, 50);
    assert.equal(first.next_after, first.agents.at(-1).agent_id);
    const second = await call("agents?after=" + first.next_after);
    assertPublic(second);
    const ids = [...first.agents, ...second.agents].map((row) => row.agent_id);
    assert.equal(new Set(ids).size, ids.length);
    for (const id of created) assert.ok(ids.includes(id));
    await rejectApi(call, "agents?after=" + randomUUID(), undefined, 404, "not_found");
    const [agent_id, other] = created;
    const { key_id } = await call("keys", { agent_id });
    await rejectApi(call, "agents/" + other + "?after=" + key_id, undefined, 404, "not_found");
    await call("revoke", { key_id });
  },
);

await test(
  "operators can follow evaluation history across a full page without skipping or repeating plans",
  { timeout: 60_000 },
  async (t) => {
    const { call } = await loginOperator();
    const release = await publishFixture(call);
    const { agent_id } = await call("agents", { name: "history-" + randomUUID() });
    const created = [];
    t.after(async () => {
      for (const evaluation_id of created) await call("evaluations/delete", { evaluation_id });
      await call("agents/disable", { agent_id });
      await call("logout", {});
    });

    const plan = {
      agent_id,
      release_id: release.release_id,
      task_ids: [taskId(release, "fixture-answer")],
      configurations: [
        {
          provider: "chatgpt",
          model: "test-model",
          harness: "ainigma-acp-v2",
          tool_calling: "openai_chat",
          repetitions: 1,
          timeout_seconds: 60,
        },
      ],
    };
    for (let n = 0; n < 31; n++) {
      const request = { ...plan, request_id: randomUUID() };
      const queued = await call("evaluations", request);
      created.push(queued.evaluation_id);
      if (n === 0) {
        assert.deepEqual(await call("evaluations", request), queued);
        await call("evaluations/cancel", queued);
      }
    }

    const first = await call("evaluations");
    assertPublic(first);
    assert.equal(first.evaluations.length, 30);
    assert.equal(first.next_after, first.evaluations.at(-1).evaluation_id);
    const second = await call("evaluations?after=" + first.next_after);
    assertPublic(second);
    const rows = [...first.evaluations, ...second.evaluations].filter(
      (row) => row.agent_id === agent_id,
    );
    assert.deepEqual(
      rows.map((row) => row.evaluation_id),
      created.toReversed(),
    );
    assert.equal(rows.at(-1).status, "cancelled");
    await rejectApi(call, "evaluations?after=" + randomUUID(), undefined, 404, "not_found");
  },
);
