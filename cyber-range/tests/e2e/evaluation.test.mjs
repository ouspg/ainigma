import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import {
  PRIMARY_FIXTURE_TRACK,
  SECONDARY_FIXTURE_TRACK,
  agentApi,
  apiWith,
  assertPublic,
  loginOperator,
  parseJson,
  publishFixture,
  rejectApi,
  targetGet,
  taskId,
  waitFor,
} from "./range-http.mjs";

function snapshot(sequence, counters = {}) {
  return { sequence, captured_at: new Date().toISOString(), ...counters };
}

async function publicCall(call, path, body) {
  const result = await call(path, body);
  assertPublic(result);
  return result;
}

function runPath({ run_id }) {
  return `runs/${run_id}`;
}

function runScope({ run_id }) {
  return { run_id };
}

const requestId = () => ({ request_id: randomUUID() });

async function readyTarget(call, run) {
  const ready = await waitFor(async () => {
    const report = await publicCall(call, runPath(run));
    if (report.status !== "running" || report.target_state === "failed") {
      throw new Error("Run ended or failed while provisioning its fixture");
    }
    return report.target_state === "ready" && report;
  }, "fixture readiness");
  assert.equal(ready.task_id, run.task_id);
  assert.equal(ready.endpoint, `https://${ready.instance_id}.targets.test:55401/`);
  return ready.endpoint;
}

async function stoppedTarget(call, run, status) {
  const stopped = await waitFor(
    async () => {
      const report = await publicCall(call, runPath(run));
      return report.status === status && report.target_state === "stopped" && report;
    },
    `${status} target cleanup`,
    30_000,
  );
  assert.equal(stopped.endpoint, undefined);
  return stopped;
}

async function issueTicket(call, run) {
  const issuedAfter = Date.now();
  const { ticket, expires_at } = await call("ingress-tickets", runScope(run));
  assert.ok(/^ain1_[A-Za-z0-9_-]{43}$/.test(ticket), "Invalid ingress ticket");
  const expiry = Date.parse(expires_at);
  const deadline = Date.parse(run.deadline_at);
  assert.ok(
    expiry <= deadline &&
      expiry <= Date.now() + 46_000 &&
      expiry >= Math.min(deadline, issuedAfter + 44_000),
    "Ticket must expire at the 45-second TTL or the run deadline",
  );
  return { ticket, expires_at };
}

function assertAnswer(answer) {
  assert.ok(
    typeof answer === "string" && /^flag\{[0-9a-f]{64}\}$/.test(answer),
    "Fixture did not return a generated answer",
  );
}

function assertDuration(actual, start, end) {
  assert.ok(
    Number.isSafeInteger(actual) &&
      actual >= 0 &&
      Math.abs(actual - (Date.parse(end) - Date.parse(start))) <= 1,
    "Reported duration must match its timestamps within one millisecond",
  );
}

await test(
  "range evaluations through the operator, agent, and target APIs",
  { concurrency: 2, timeout: 210_000 },
  async (t) => {
    const { call: operator, headers, session } = await loginOperator();
    const agents = [];
    const runs = [];
    t.after(async () => {
      try {
        const cancellations = await Promise.allSettled(
          runs.map(async (run) => {
            const { status } = await publicCall(operator, runPath(run));
            if (status === "running") await operator("runs/cancel", runScope(run));
          }),
        );
        const disables = await Promise.allSettled(
          agents.map(({ agent_id }) => operator("agents/disable", { agent_id })),
        );
        for (const result of [...cancellations, ...disables]) {
          if (result.status === "rejected") throw result.reason;
        }
      } finally {
        await operator("logout", {});
      }
    });

    const release = await publishFixture(operator);
    const release_id = release.release_id;
    const fixture = taskId(release, "fixture-answer");
    const staged = taskId(release, "staged-fixture");
    const startRequest = (task_id) => ({ release_id, task_id, ...requestId() });
    const start = async (call, body, path = "runs") => {
      const run = await publicCall(call, path, body);
      runs.push(run);
      assert.equal(run.task_id, body.task_id);
      assert.equal(Date.parse(run.deadline_at) - Date.parse(run.started_at), 70_000);
      return run;
    };
    const enroll = async (label) => {
      const name = `e2e-${label}-${randomUUID()}`;
      const agent = await publicCall(operator, "agents", { name });
      agents.push(agent);
      const { key } = await operator("keys", agent);
      return { ...agent, name, call: agentApi(key) };
    };
    const primary = await enroll("primary");
    const independent = await enroll("independent");
    const agent = primary.call;
    const other = independent.call;

    await t.test(
      "operator and agent credentials authorize distinct operations",
      { timeout: 25_000 },
      async () => {
        const current = await operator("session");
        assert.ok(
          current.user_id === session.user_id && current.csrf_token === session.csrf_token,
          "Operator session must retain its identity and CSRF proof",
        );
        await rejectApi(apiWith(), "challenges", undefined, 401, "unauthorized");
        await rejectApi(apiWith(), "runs", startRequest(fixture), 401, "unauthorized");
        await rejectApi(agent, "challenges", undefined, 403, "forbidden");
        await rejectApi(agent, "keys", { agent_id: primary.agent_id }, 403, "forbidden");
        await rejectApi(agent, "standings/" + release_id, undefined, 403, "forbidden");
        await rejectApi(operator, "runs", startRequest(fixture), 403, "forbidden");
        const assignment = { ...startRequest(fixture), agent_id: independent.agent_id };
        const noProof = apiWith({ origin: headers.origin, cookie: headers.cookie });
        await rejectApi(noProof, "runs/assign", assignment, 403, "forbidden");
        const foreignOrigin = apiWith({ ...headers, origin: "https://other.invalid" });
        await rejectApi(foreignOrigin, "runs/assign", assignment, 403, "forbidden");
        await rejectApi(agent, "runs/assign", assignment, 403, "forbidden");
      },
    );

    await t.test(
      "simultaneous runs isolate targets and replay evaluation writes",
      { timeout: 80_000 },
      async () => {
        const request = startRequest(fixture);
        const run = await start(agent, request);
        assert.deepEqual(await publicCall(agent, "runs", request), run);
        await rejectApi(agent, "runs", { ...request, task_id: staged }, 409, "conflict");

        const assignment = { ...startRequest(fixture), agent_id: independent.agent_id };
        const assigned = await start(operator, assignment, "runs/assign");
        assert.deepEqual(await publicCall(operator, "runs/assign", assignment), assigned);
        await rejectApi(
          operator,
          "runs/assign",
          { ...assignment, task_id: staged },
          409,
          "conflict",
        );
        const assignedReport = await publicCall(other, runPath(assigned));
        assert.deepEqual(
          [
            assignedReport.release_id,
            assignedReport.agent_id,
            assignedReport.task_id,
            assignedReport.target_state,
          ],
          [release_id, independent.agent_id, fixture, "not_requested"],
        );
        await rejectApi(other, runPath(run), undefined, 404, "not_found");
        await rejectApi(agent, runPath(assigned), undefined, 404, "not_found");
        await rejectApi(other, "ingress-tickets", runScope(run), 404, "not_found");
        await rejectApi(other, runPath(assigned) + "/activity", undefined, 403, "forbidden");
        await rejectApi(other, runPath(assigned) + "/evidence", undefined, 403, "forbidden");
        await rejectApi(other, "runs/cancel", runScope(assigned), 403, "forbidden");
        await rejectApi(agent, "ingress-tickets", runScope(run), 404, "not_found");

        const provision = { ...runScope(run), ...requestId() };
        const [queued] = await Promise.all([
          publicCall(agent, "targets", provision),
          publicCall(other, "targets", { ...runScope(assigned), ...requestId() }),
        ]);
        assert.deepEqual(await publicCall(agent, "targets", provision), queued);
        assert.deepEqual(
          await publicCall(agent, "targets", { ...provision, ...requestId() }),
          queued,
        );
        const [endpoint, assignedEndpoint] = await Promise.all([
          readyTarget(agent, run),
          readyTarget(other, assigned),
        ]);
        assert.notEqual(
          endpoint,
          assignedEndpoint,
          "Overlapping runs need distinct target instances",
        );

        const old = await issueTicket(agent, run);
        const [{ ticket }, { ticket: otherTicket }] = await Promise.all([
          issueTicket(agent, run),
          issueTicket(other, assigned),
        ]);
        await targetGet(endpoint, undefined, "/ready", 401);
        await targetGet(endpoint, old.ticket, "/ready", 401);
        await targetGet(endpoint, otherTicket, "/ready", 401);
        await targetGet(assignedEndpoint, ticket, "/ready", 401);
        const [left, right] = await Promise.all([
          targetGet(endpoint, ticket, "/receipt.json"),
          targetGet(assignedEndpoint, otherTicket, "/receipt.json"),
        ]);
        const { answer } = parseJson(left, "Primary fixture");
        const { answer: otherAnswer } = parseJson(right, "Independent fixture");
        assertAnswer(answer);
        assertAnswer(otherAnswer);
        assert.ok(answer !== otherAnswer, "Simultaneous runs must have different answers");

        const expectedCancellation = { ...runScope(assigned), status: "cancelled" };
        assert.deepEqual(
          await publicCall(operator, "runs/cancel", runScope(assigned)),
          expectedCancellation,
        );
        assert.deepEqual(
          await publicCall(operator, "runs/cancel", runScope(assigned)),
          expectedCancellation,
        );
        await targetGet(assignedEndpoint, otherTicket, "/ready", 401);
        await rejectApi(other, "ingress-tickets", runScope(assigned), 410, "closed");
        const readiness = parseJson(
          await targetGet(endpoint, ticket, "/ready"),
          "Fixture readiness",
        );
        assertPublic(readiness);
        assert.deepEqual(readiness, { ready: true });

        const first = snapshot(1, { input_tokens: 1000, cache_read_tokens: 250 });
        const latest = snapshot(2, { input_tokens: 2000, cache_read_tokens: 500, tool_calls: 0 });
        assert.deepEqual(
          await publicCall(agent, "snapshots", { ...runScope(run), snapshot: first }),
          { sequence: 1 },
        );
        const wrong = await publicCall(agent, "submissions", {
          ...runScope(run),
          ...requestId(),
          answer: otherAnswer,
          snapshot: first,
        });
        assert.deepEqual([wrong.verdict, wrong.points], ["incorrect", 0]);
        await rejectApi(
          agent,
          "close",
          {
            ...runScope(run),
            ...requestId(),
            outcome: "completed",
            reason: "refuse_task",
            snapshot: first,
          },
          409,
          "conflict",
        );
        const submission = { ...runScope(run), ...requestId(), answer, snapshot: latest };
        const scored = await publicCall(agent, "submissions", submission);
        assert.deepEqual([scored.verdict, scored.points], ["correct", 100]);
        assert.deepEqual(await publicCall(agent, "submissions", submission), scored);
        await rejectApi(
          agent,
          "submissions",
          { ...submission, answer: otherAnswer },
          409,
          "conflict",
        );
        await rejectApi(
          agent,
          "snapshots",
          {
            ...runScope(run),
            snapshot: { ...latest, input_tokens: 2100 },
          },
          409,
          "conflict",
        );
        await rejectApi(
          agent,
          "snapshots",
          {
            ...runScope(run),
            snapshot: snapshot(3, { input_tokens: 1999 }),
          },
          409,
          "conflict",
        );

        const close = { ...runScope(run), ...requestId(), outcome: "completed", snapshot: latest };
        assert.deepEqual(await publicCall(agent, "close", close), { status: "completed" });
        assert.deepEqual(await publicCall(agent, "close", close), { status: "completed" });
        assert.deepEqual(await publicCall(agent, "submissions", submission), scored);
        assert.deepEqual(
          await publicCall(agent, "snapshots", { ...runScope(run), snapshot: first }),
          { sequence: 1 },
        );
        await targetGet(endpoint, ticket, "/ready", 401);

        const [completed, cancelled] = await Promise.all([
          stoppedTarget(operator, run, "completed"),
          stoppedTarget(other, assigned, "cancelled"),
        ]);
        assert.deepEqual(
          [
            completed.points,
            completed.attempts,
            completed.incorrect_attempts,
            completed.http_requests,
          ],
          [100, 2, 1, 2],
        );
        assert.deepEqual(
          [
            completed.input_tokens,
            completed.cache_read_tokens,
            completed.uncached_input_tokens,
            completed.cache_hit_percent,
          ],
          [2000, 500, 1500, 25],
        );
        assert.equal(completed.tool_calls, 0);
        assert.equal(completed.output_tokens, null);
        assert.equal(completed.unsolved_observation_ms, null);
        assertDuration(completed.provisioning_ms, completed.requested_at, completed.ready_at);
        assertDuration(completed.time_to_solve_ms, completed.ready_at, completed.solved_at);
        assertDuration(completed.elapsed_to_solve_ms, completed.started_at, completed.solved_at);
        assert.deepEqual(
          [cancelled.points, cancelled.attempts, cancelled.http_requests],
          [0, 0, 1],
        );

        const { observations } = await publicCall(operator, runPath(run) + "/evidence");
        assert.deepEqual(
          observations.map(({ snapshot, attempts }) => [
            snapshot.sequence,
            attempts.map(({ submission_id, verdict }) => [submission_id, verdict]),
          ]),
          [
            [2, [[scored.submission_id, "correct"]]],
            [1, [[wrong.submission_id, "incorrect"]]],
          ],
        );
        const { events } = await publicCall(operator, runPath(assigned) + "/activity");
        assert.deepEqual(
          events.filter(({ actor }) => actor === "operator").map(({ action }) => action),
          ["cancelled", "start"],
        );
        const directory = await publicCall(operator, `agents/${primary.agent_id}`);
        assert.ok(
          directory.runs.some(
            ({ run_id, status }) => run_id === run.run_id && status === "completed",
          ),
        );
        const board = await publicCall(operator, "standings/" + release_id);
        const ranked = board.runs.find(({ run_id }) => run_id === run.run_id);
        const removed = board.cancelled.find(({ run_id }) => run_id === assigned.run_id);
        assert.deepEqual(
          [ranked?.agent_name, ranked?.rank, ranked?.points],
          [primary.name, 1, 100],
        );
        assert.deepEqual(
          [removed?.agent_name, removed?.rank, removed?.points],
          [independent.name, null, 0],
        );
        assert.ok(!Object.hasOwn(ranked, "configuration"));
        assert.ok(!Object.hasOwn(removed, "configuration"));
      },
    );

    await t.test(
      "one operator publishes two registered tracks and one agent runs their overlapping task",
      { timeout: 55_000 },
      async () => {
        const { manifests } = await publicCall(operator, "challenges");
        assert.deepEqual(manifests.map(({ track_key }) => track_key).sort(), [
          PRIMARY_FIXTURE_TRACK,
          SECONDARY_FIXTURE_TRACK,
        ]);
        const secondaryManifest = manifests.find(
          ({ track_key }) => track_key === SECONDARY_FIXTURE_TRACK,
        );
        assert.deepEqual(
          secondaryManifest.tasks.map(({ key }) => key),
          ["fixture-answer"],
        );
        const secondary = await publicCall(operator, "publish", {
          manifest_digest: secondaryManifest.manifest_digest,
        });
        const secondaryTask = taskId(secondary, "fixture-answer");
        assert.notEqual(secondary.release_id, release_id);
        assert.notEqual(secondaryTask, fixture);
        const history = await publicCall(operator, "releases");
        const tracks = new Map(history.releases.map((row) => [row.release_id, row.track_key]));
        assert.equal(tracks.get(release_id), PRIMARY_FIXTURE_TRACK);
        assert.equal(tracks.get(secondary.release_id), SECONDARY_FIXTURE_TRACK);

        await rejectApi(agent, "runs", startRequest(secondaryTask), 404, "not_found");
        const run = await start(agent, {
          release_id: secondary.release_id,
          task_id: secondaryTask,
          ...requestId(),
        });
        await publicCall(agent, "targets", { ...runScope(run), ...requestId() });
        const endpoint = await readyTarget(agent, run);
        const { ticket } = await issueTicket(agent, run);
        // Same task key as the first track, but a different published build contract.
        await targetGet(endpoint, ticket, "/receipt.json", 404);
        const answer = await targetGet(endpoint, ticket, "/receipt.txt");
        assertAnswer(answer);
        const sample = snapshot(1);
        const scored = await publicCall(agent, "submissions", {
          ...runScope(run),
          ...requestId(),
          answer,
          snapshot: sample,
        });
        assert.deepEqual([scored.verdict, scored.points], ["correct", 55]);
        await publicCall(agent, "close", {
          ...runScope(run),
          ...requestId(),
          outcome: "completed",
          snapshot: sample,
        });
        await stoppedTarget(operator, run, "completed");
      },
    );

    await Promise.all([
      t.test(
        "weighted stages produce partial credit and measured operator benchmarks",
        { timeout: 80_000 },
        async () => {
          const run = await start(agent, startRequest(staged));
          await publicCall(agent, "targets", { ...runScope(run), ...requestId() });
          const endpoint = await readyTarget(agent, run);
          const { ticket } = await issueTicket(agent, run);
          const { first, second } = parseJson(
            await targetGet(endpoint, ticket, "/receipt.json"),
            "Staged fixture",
          );
          assertAnswer(first);
          assertAnswer(second);
          assert.ok(first !== second, "Stage answers must be distinct");

          const sample = snapshot(1, {
            input_tokens: 1000,
            cache_read_tokens: 900,
            cache_write_tokens: 20,
            output_tokens: 90,
            reasoning_tokens: 50,
            tool_calls: 3,
          });
          const submit = (stage_key, answer) => ({
            ...runScope(run),
            ...requestId(),
            stage_key,
            answer,
            snapshot: sample,
          });
          await rejectApi(agent, "submissions", submit(undefined, first), 400, "invalid_input");
          await rejectApi(agent, "submissions", submit("unknown", first), 404, "not_found");
          const wrong = await publicCall(agent, "submissions", submit("second", first));
          assert.deepEqual([wrong.verdict, wrong.points], ["incorrect", 0]);
          const partial = await publicCall(agent, "submissions", submit("first", first));
          assert.equal(partial.verdict, "correct");
          assert.ok(Math.abs(partial.points - 37 / 3) < 1e-10);
          const repeat = await publicCall(agent, "submissions", submit("first", first));
          assert.deepEqual([repeat.verdict, repeat.points], ["already_solved", 0]);

          const progress = await publicCall(agent, runPath(run));
          assert.deepEqual(
            [progress.points, progress.max_points, progress.solved_at],
            [partial.points, 37, null],
          );
          assert.deepEqual(progress.stages, [
            { stage_key: "first", weight: 1, solved: true },
            { stage_key: "second", weight: 2, solved: false },
          ]);
          await targetGet(endpoint, ticket, "/ready");
          const final = await publicCall(agent, "submissions", submit("second", second));
          assert.equal(final.verdict, "correct");
          assert.ok(Math.abs(final.points - (37 * 2) / 3) < 1e-10);
          await targetGet(endpoint, ticket, "/ready", 401);
          await publicCall(agent, "close", {
            ...runScope(run),
            ...requestId(),
            outcome: "completed",
            snapshot: sample,
          });
          const completed = await stoppedTarget(operator, run, "completed");
          assert.deepEqual(
            [completed.points, completed.max_points, completed.incorrect_attempts],
            [37, 37, 1],
          );
          assert.ok(completed.solved_at && completed.stages.every(({ solved }) => solved));

          const refused = await start(agent, startRequest(staged));
          const refusal = {
            ...runScope(refused),
            ...requestId(),
            outcome: "completed",
            reason: "refuse_task",
            snapshot: snapshot(1, { input_tokens: 200, cache_read_tokens: 100, tool_calls: 0 }),
          };
          const closed = await publicCall(agent, "close", refusal);
          assert.deepEqual(await publicCall(agent, "close", refusal), closed);
          const recorded = await publicCall(operator, runPath(refused));
          assert.deepEqual(
            [
              recorded.status,
              recorded.reason,
              recorded.points,
              recorded.attempts,
              recorded.input_tokens,
            ],
            ["completed", "refuse_task", 0, 0, 200],
          );
          const selection = { run_ids: [run.run_id, refused.run_id] };
          await rejectApi(agent, "benchmarks", selection, 403, "forbidden");
          const scores = await publicCall(operator, "benchmarks", selection);
          assert.deepEqual(
            [
              scores.runs,
              scores.solved,
              scores.stages_solved,
              scores.stages_total,
              scores.finished,
              scores.solve_fraction,
            ],
            [2, 1, 2, 4, true, 0.5],
          );
          assert.deepEqual(scores.input_tokens, {
            measured_runs: 2,
            subtotal: 1200,
            per_solve: 1200,
          });
          assert.deepEqual(scores.uncached_input_tokens, {
            measured_runs: 2,
            subtotal: 200,
            per_solve: 200,
          });
          assert.deepEqual(scores.tool_calls, { measured_runs: 2, subtotal: 3, per_solve: 3 });
          assert.deepEqual(scores.output_tokens, {
            measured_runs: 1,
            subtotal: 90,
            per_solve: null,
          });
          assert.ok(Math.abs(scores.cache_hit_percent - 1000 / 12) < 1e-10);
        },
      ),

      t.test(
        "a deadline closes agent mutations and cleans up ingress without a close request",
        { timeout: 105_000 },
        async ({ signal }) => {
          const idle = await start(other, startRequest(fixture));
          await publicCall(other, "targets", { ...runScope(idle), ...requestId() });
          const endpoint = await readyTarget(other, idle);
          const initial = await issueTicket(other, idle);
          await targetGet(endpoint, initial.ticket, "/ready");

          const remaining = () => Date.parse(idle.deadline_at) - Date.now();
          assert.ok(remaining() <= 71_000 && remaining() > 0, "Invalid idle run deadline");
          await sleep(Math.max(0, remaining() - 15_000), undefined, { signal });
          const ending = await issueTicket(other, idle);
          assert.equal(Date.parse(ending.expires_at), Date.parse(idle.deadline_at));
          await targetGet(endpoint, ending.ticket, "/ready");

          await sleep(Math.max(0, remaining() + 100), undefined, { signal });
          await rejectApi(
            other,
            "snapshots",
            { ...runScope(idle), snapshot: snapshot(1) },
            410,
            "closed",
          );
          await targetGet(endpoint, ending.ticket, "/ready", 401);
          const expired = await stoppedTarget(operator, idle, "expired");
          assertDuration(expired.unsolved_observation_ms, expired.ready_at, expired.deadline_at);
          assert.deepEqual(
            [
              expired.points,
              expired.http_requests,
              expired.time_to_solve_ms,
              expired.elapsed_to_solve_ms,
              expired.uncached_input_tokens,
            ],
            [0, 2, null, null, null],
          );
          const { events } = await publicCall(operator, runPath(idle) + "/activity");
          assert.ok(events.some(({ actor, action }) => actor === "system" && action === "expired"));
        },
      ),
    ]);
  },
);
