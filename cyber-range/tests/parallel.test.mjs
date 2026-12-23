import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { executionPolicy } from "../client/src/execution-policy.ts";
import {
  agentApi,
  apiWith,
  loginOperator,
  publishFixture,
  rejectApi,
  taskId,
} from "./e2e/range-http.mjs";

// Run in the trusted test process. Browser and harness processes never receive this token.
await test(
  "replicas claim distinct work and cancellation is scoped to one evaluation",
  { timeout: 60_000 },
  async (t) => {
    const { call: operator } = await loginOperator();
    const release = await publishFixture(operator);
    const { agent_id } = await operator("agents", { name: "parallel-" + randomUUID() });
    const agent = agentApi((await operator("keys", { agent_id })).key);
    const headers = { authorization: "Bearer " + process.env.RANGE_RUNNER_TOKEN };
    const runner = apiWith(headers);
    const leases = new Map();
    async function claim(id = randomUUID()) {
      const { lease } = await apiWith({ ...headers, "x-runner-request-id": id })(
        "runner/lease",
        {},
      );
      if (lease) leases.set(lease.lease_id, lease);
      return lease;
    }
    const plans = [];
    t.after(async () => {
      for (const plan of plans) await operator("evaluations/cancel", plan);
      for (const lease_id of leases.keys()) await runner("runner/release", { lease_id });
      for (const plan of plans) await operator("evaluations/delete", plan);
      await operator("agents/disable", { agent_id });
      await operator("logout", {});
    });
    const policy = await operator("evaluations/policy");
    assert.deepEqual(policy.execution, executionPolicy);
    assert.equal(policy.max_active_runs, 8);
    assert.equal(policy.runner_slots, Number(process.env.RANGE_RUNNER_CONCURRENCY));
    const task_ids = ["fixture-answer", "staged-fixture", "workflow-first"].map((key) =>
      taskId(release, key),
    );
    async function queue(options) {
      const plan = await operator("evaluations", {
        agent_id,
        request_id: randomUUID(),
        release_id: release.release_id,
        task_ids,
        configurations: [
          {
            provider: "chatgpt",
            model: "test-model",
            harness: "ainigma-acp-v2",
            repetitions: 2,
            timeout_seconds: 60,
          },
        ],
        ...options,
      });
      plans.push(plan);
      return plan.evaluation_id;
    }
    const first = await queue({ max_parallel_challenges: 2 });
    const same = randomUUID();
    const [a, replay] = await Promise.all([claim(same), claim(same)]);
    assert.ok(a && replay && a.lease_id === replay.lease_id && a.agent_key === replay.agent_key);
    assert.equal(a.trial.evaluation_id, first);
    const contenders = await Promise.all([claim(), claim(), claim()]);
    const winners = contenders.filter(Boolean);
    assert.equal(winners.length, 1);
    const [b] = winners;
    assert.notEqual(a.trial.task_id, b.trial.task_id);
    assert.equal(b.trial.evaluation_id, first);
    await rejectApi(agentApi(a.agent_key), "runs/" + b.trial.run_id, undefined, 404, "not_found");
    const second = await queue({});
    const sibling = await claim();
    assert.equal(sibling.trial.evaluation_id, second);
    const standalone = () => agent("evaluations/claim", { request_id: randomUUID() });
    assert.equal((await standalone()).trial, null);
    await operator("evaluations/cancel", plans[0]);
    const detail = await operator("evaluations/" + first);
    assert.equal(detail.max_parallel_challenges, 2);
    assert.equal(detail.trials.filter((trial) => trial.run_id).length, 2);
    assert.ok(detail.trials.every((trial) => trial.status === "cancelled"));
    assert.equal(await claim(same), null);
    for (const lease of [a, b, sibling]) {
      const beat = await runner("runner/heartbeat", { lease_id: lease.lease_id });
      assert.equal(beat.valid, lease === sibling);
    }
    const remaining = await operator("evaluations/" + second);
    assert.equal(remaining.max_parallel_challenges, 1);
    assert.equal(remaining.trials.filter((trial) => trial.status === "running").length, 1);
    assert.equal(remaining.max_parallel_repetitions, 1);
    await operator("evaluations/cancel", plans[1]);

    // Three challenges and three repetitions allow nine trials, sharing eight slots.
    const mixed = await queue({
      max_parallel_challenges: 3,
      max_parallel_repetitions: 3,
      configurations: [
        {
          provider: "chatgpt",
          model: "test-model",
          harness: "ainigma-acp-v2",
          repetitions: 3,
          timeout_seconds: 60,
        },
      ],
    });
    const spread = new Set();
    for (const _task of task_ids) {
      const lease = await claim();
      assert.equal(lease.trial.evaluation_id, mixed);
      assert.deepEqual(
        lease.trial.runner_limits,
        lease.trial.task_key === "workflow-first" ? { cpu_percent: 50 } : undefined,
      );
      spread.add(lease.trial.task_id);
    }
    assert.deepEqual(spread, new Set(task_ids));
    for (let filled = task_ids.length; filled < policy.max_active_runs - 1; filled++) {
      const lease = await claim();
      assert.equal(lease.trial.evaluation_id, mixed);
      assert.ok(spread.has(lease.trial.task_id));
    }
    const lastSlot = (await Promise.all([claim(), claim()])).filter(Boolean);
    assert.equal(lastSlot.length, 1);
    assert.ok(spread.has(lastSlot[0].trial.task_id));
    assert.equal(await claim(), null);
    assert.equal((await standalone()).trial, null);
    const active = await operator("evaluations/" + mixed);
    for (const trial of active.trials) {
      const limited = trial.task_key === "workflow-first";
      assert.deepEqual(trial.sandbox_limits, limited ? { memory_mib: 256 } : undefined);
      assert.deepEqual(trial.runner_limits, limited ? { cpu_percent: 50 } : undefined);
    }
    assert.equal(active.max_parallel_repetitions, 3);
    assert.equal(
      active.trials.filter((trial) => trial.status === "running").length,
      policy.max_active_runs,
    );
  },
);
