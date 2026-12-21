import type { ChildProcess } from "node:child_process";
import { randomUUID } from "node:crypto";
import { z } from "zod";
import { executionPolicy } from "./execution-policy.ts";
import { frames, readFrame, sendFrame } from "./frames.ts";
import {
  agentSession,
  assignmentSchema,
  observeRun,
  readyInstance,
  request,
  runnerLimitsRequirePodman,
  until,
} from "./lifecycle.ts";
import { publicBrief, type Harness } from "./harness.ts";
import { codexVersion, type ModelProvider, type ModelSelection } from "./model.ts";
import { answer, identifier, inference, report } from "./protocol.ts";

import { codex } from "./codex.ts";
import {
  chatgpt,
  PlanLimit,
  PlanUnavailable,
  SignInRequired,
  type PlanAuthorization,
} from "./chatgpt.ts";

export function createHost<Task, Decision>(harness: Harness<Task, Decision>) {
  const harnessId = identifier.parse(harness.id);

  // Bind the model and execution method once on the host. Neither the
  // participant nor the adapter chooses credentials or a fallback model.
  function selectProvider(
    name: string,
    method = "ainigma-acp-v2",
    selection: ModelSelection = {
      model: process.env["RANGE_CHATGPT_MODEL"] ?? "",
      effort: process.env["RANGE_CHATGPT_EFFORT"],
    },
    authorization: PlanAuthorization,
  ) {
    if (name !== "chatgpt") throw new Error("Unknown model provider");
    switch (method) {
      case "ainigma-acp-v2":
        return { ...chatgpt(selection, authorization, harness.decision), harness: method };
      case "codex":
        return {
          ...codex(selection, authorization, harness.decision),
          harness: method,
          harness_version: codexVersion,
        };
      default:
        throw new Error("Unknown evaluation harness");
    }
  }

  // Run one isolated worker with one assignment. stdout is a private protocol.
  // Nothing can request a command, choose a provider or change an assignment.
  async function coordinate(
    child: ChildProcess,
    { task_key, ...assignment }: z.input<typeof assignmentSchema> & { task_key: string },
    provider: ModelProvider,
    parent: AbortSignal,
  ) {
    const { stdin, stdout, stderr } = child;
    if (!stdin || !stdout || !stderr) throw new Error("Missing runner pipes");
    const stop = new AbortController();
    const signal = AbortSignal.any([
      parent,
      stop.signal,
      AbortSignal.timeout(executionPolicy.single_decision_host_seconds * 1_000),
    ]);
    let phase = "startup";
    const failed = () => stop.abort();
    stdin.on("error", failed);
    stderr.setEncoding("utf8");
    stderr.on("data", (chunk: unknown) => {
      if (typeof chunk !== "string") return;
      const label =
        /^Evaluation stopped during (assignment|lifecycle|read|session|inference|decision|complete|score)\n$/.exec(
          chunk,
        )?.[1];
      if (label) phase = label;
    });
    const exit = new Promise<number | null>((resolve) => {
      child.once("error", failed);
      child.once("close", resolve);
      child.once("exit", failed);
    });
    const messages = frames(stdout);
    // EOF lets the participant close its run while its network and key still work.
    // Allow the runner's five-second cancellation request before stopping a stuck child.
    let grace: NodeJS.Timeout | undefined;
    const shutdown = () => {
      if (grace) return;
      stdin.end();
      grace = setTimeout(() => child.kill("SIGKILL"), 7000);
    };
    signal.addEventListener("abort", shutdown, { once: true });
    try {
      signal.throwIfAborted();
      identifier.parse(task_key);
      z.strictObject({ type: z.literal("ready"), harness: z.literal(harnessId) }).parse(
        await readFrame(messages),
      );
      const validated = assignmentSchema.parse(assignment);
      const { claimed } = validated;
      await sendFrame(stdin, validated, signal);
      phase = "provisioning";
      const input = inference.parse(await readFrame(messages));
      const task = harness.task.parse(input.task);
      if (harness.taskKey(task) !== task_key) throw new Error("Task mismatch");
      if (claimed) {
        const run = observeRun(agentSession(validated.key), { ...validated, ...claimed });
        if (readyInstance(await run.readActive(signal)) !== input.instance) {
          throw new Error("Instance mismatch");
        }
      }
      phase = "provider";
      const start = performance.now();
      const response = answer.parse(
        await provider.infer(publicBrief(input.instance, harness.prompt(task)), signal),
      );
      const duration_ms = Math.round(performance.now() - start);
      phase = "result";
      await sendFrame(stdin, response, signal);
      const result = report.parse(await readFrame(messages));
      if (claimed && result.run_id !== claimed.run_id) throw new Error("Run mismatch");
      if (!(await messages.next()).done || (await exit) !== 0)
        throw new Error("Runner protocol failed");
      return { result, usage: response.usage, duration_ms };
    } catch (error) {
      if (
        error instanceof PlanLimit ||
        error instanceof PlanUnavailable ||
        error instanceof SignInRequired
      )
        throw error;
      throw new Error("Evaluation failed during " + phase);
    } finally {
      signal.removeEventListener("abort", shutdown);
      stop.abort();
      shutdown();
      await exit;
      clearTimeout(grace);
    }
  }

  // The range binds endpoint, model and effort to the trial. A lost completion
  // cannot safely be retried. Only the public decision schema belongs in the prompt.
  function compatibleProvider(
    { client, headers }: ReturnType<typeof agentSession>,
    run_id: string,
    provider: string,
  ): ModelProvider {
    return {
      id: provider,
      async infer(brief, signal) {
        const schema = JSON.stringify(z.toJSONSchema(harness.decision));
        const prompt = brief + "\nReturn only JSON matching this schema.\n" + schema;
        if (
          Buffer.byteLength(prompt) > 15_000 ||
          Buffer.byteLength(JSON.stringify({ run_id, prompt })) > 16 * 1024
        )
          throw new Error("Decision prompt too long");
        const { text, ...counts } = await request(
          signal,
          () =>
            client.POST("/v1/evaluations/inference", { headers, signal, body: { run_id, prompt } }),
          false,
        );
        const usage = Object.fromEntries(
          Object.entries(counts).filter(([, value]) => value !== null),
        );
        return answer.parse({ text, usage });
      },
    };
  }

  // Launch a fixed, trusted participant only after an authenticated claim.
  // The host never accepts a program, provider URL or token from a trial.
  async function runNext(
    { key, request_id }: { key: string; request_id: string },
    launch: () => ChildProcess,
    parent: AbortSignal,
  ) {
    const session = agentSession(key);
    const { client, headers } = session;
    if (!z.uuid().lowercase().safeParse(request_id).success) throw new Error("Invalid claim ID");
    const body = { request_id };
    const signal = AbortSignal.any([parent, AbortSignal.timeout(10_000)]);
    const { trial } = await request(signal, () =>
      client.POST("/v1/evaluations/claim", { headers, signal, body }),
    );
    if (!trial) return null;
    const {
      evaluation_id,
      configuration,
      run_id,
      started_at,
      deadline_at,
      task_id,
      release_id,
      task_key,
    } = trial;
    const run = observeRun(session, trial);
    const active = until(parent, run.deadline);
    await run.checkUnstarted(active);
    const requiresPodman = trial.runner_limits !== undefined;
    try {
      // The single-decision participant is launched directly on this host.
      if (requiresPodman) throw new Error(runnerLimitsRequirePodman);
      const { provider, model, effort, harness: method, timeout_seconds } = configuration;
      if (
        !identifier.safeParse(task_key).success ||
        run.deadline - Date.parse(started_at) !== timeout_seconds * 1000
      ) {
        throw new Error("Invalid claimed assignment");
      }
      let selected: ModelProvider;
      if (provider === "chatgpt") {
        selected = selectProvider(
          provider,
          method,
          { model, effort },
          { kind: "trial", key, run_id },
        );
      } else if (
        /^compatible-[a-z0-9][a-z0-9._-]{0,31}$/.test(provider) &&
        method === "ainigma-acp-v2"
      ) {
        selected = compatibleProvider(session, run_id, provider);
      } else {
        throw new Error("Unsupported evaluation configuration");
      }
      const claimed = { run_id, started_at, deadline_at };
      const completed = await coordinate(
        launch(),
        { key, release_id, task_id, task_key, claimed },
        selected,
        active,
      );
      await run.confirm(completed.result);
      return { evaluation_id, ...completed };
    } catch (error) {
      // The participant normally closes its own run. Cover startup and pipe
      // failures too, without changing a result already recorded by the API.
      const cleanup = AbortSignal.timeout(5_000);
      if ((await run.read(cleanup)).status === "running") {
        await run.close(
          {
            run_id,
            outcome: "cancelled",
            request_id: randomUUID(),
            ...(requiresPodman ? { reason: runnerLimitsRequirePodman } : {}),
          },
          cleanup,
        );
      }
      throw error;
    }
  }

  return { harnessId, selectProvider, coordinate, runNext };
}
