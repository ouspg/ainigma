import { randomUUID } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import { createRangeClient, providerErrorMessage, type components } from "@ainigma/range-client";
import { z } from "zod";
import { maxTimerMs } from "./execution-policy.ts";

type Api = components["schemas"];
const id = z.uuid().lowercase();
export const instanceSchema = id.brand<"InstanceId">();
export const ingressTicketSchema = z
  .string()
  .regex(/^ain1_[A-Za-z0-9_-]{43}$/)
  // Match the gateway's canonical unpadded base64url check, including trailing bits.
  .refine(
    (value) => Buffer.from(value.slice(5), "base64url").toString("base64url") === value.slice(5),
  )
  .brand<"IngressTicket">();
export const agentKeySchema = z
  .string()
  .regex(/^ra_[0-9a-f]{64}$/)
  .brand<"AgentKey">();
export const assignmentSchema = z
  .strictObject({
    release_id: id.brand<"ReleaseId">(),
    task_id: id.brand<"TaskId">(),
    key: agentKeySchema,
    claimed: z
      .strictObject({
        run_id: id,
        started_at: z.iso.datetime({ offset: true }),
        deadline_at: z.iso.datetime({ offset: true }),
      })
      .optional(),
  })
  .readonly();

export const usageSchema = z
  .partialRecord(
    z.enum([
      "input_tokens",
      "output_tokens",
      "cache_read_tokens",
      "cache_write_tokens",
      "reasoning_tokens",
      "tool_calls",
    ]),
    z.int().nonnegative(),
  )
  .refine(
    (counts) =>
      (counts.input_tokens === undefined ||
        (counts.cache_read_tokens ?? 0) + (counts.cache_write_tokens ?? 0) <=
          counts.input_tokens) &&
      (counts.output_tokens === undefined ||
        (counts.reasoning_tokens ?? 0) <= counts.output_tokens),
  )
  .readonly();

const solutionSchema = z
  .discriminatedUnion("kind", [
    z.strictObject({
      kind: z.literal("candidate"),
      answer: z
        .string()
        .refine(
          (text) =>
            Buffer.byteLength(text) <= 128 && !text.includes("\0") && /[^\t\n\f\r ]/.test(text),
        ),
      usage: usageSchema,
    }),
    z.strictObject({ kind: z.literal("unsolved"), usage: usageSchema }),
  ])
  .readonly();

export type Usage = z.output<typeof usageSchema>;
export type Solution =
  | Extract<z.output<typeof solutionSchema>, { kind: "candidate" }>
  | Readonly<{ kind: "unsolved"; usage: Usage; answer?: never }>;
export type Target = Readonly<{
  instance: z.output<typeof instanceSchema>;
  ticket: z.output<typeof ingressTicketSchema>;
  signal: AbortSignal;
}>;
type Result = Readonly<
  Pick<Api["Run"], "run_id" | "points" | "attempts"> & {
    status: "solved" | "unsolved";
  }
>;

// Only locally authored diagnostics and generated, validated API error codes can escape.
class EvaluationError extends Error {}
class ReportedProvisioningFailure extends EvaluationError {}
export const storageRetryMs = 5_000;
export const runnerLimitsRequirePodman =
  "Task runner limits require a runner-managed Podman harness and proxy.";
export class RequestRejected extends EvaluationError {
  constructor(code: Api["Failure"]["error"]) {
    super(`Range API rejected request (${code})`);
  }
}
export class ProviderRequestError extends EvaluationError {
  readonly automaticRetryAfterSeconds: number | null;

  constructor(failure: Api["ProviderFailure"]) {
    super(providerErrorMessage(failure));
    // Only a confirmed temporary overload authorizes replay. Rate-limit
    // wait times remain visible in the diagnostic for the operator.
    this.automaticRetryAfterSeconds =
      failure.provider_status === 503 && failure.error === "server_is_overloaded"
        ? (failure.retry_after_seconds ?? null)
        : null;
  }
}
export class TransientRequestError extends EvaluationError {
  readonly code: "unavailable" | "storage_full" | undefined;

  constructor(code?: "unavailable" | "storage_full") {
    super(
      code === "storage_full"
        ? "Database storage is full. Free space on the database host."
        : code === "unavailable"
          ? "Range API rejected request (unavailable)"
          : "Range API outcome unknown",
    );
    this.code = code;
  }
}

export function cancellationReason(message: string, cause: unknown) {
  // A close reason takes precedence over the server's target failure reason.
  // Leave the latter in place without reflecting remote text into a new write.
  if (cause instanceof ReportedProvisioningFailure) return {};
  const reason = message.replaceAll("\0", " ").trim().slice(0, 2000).trim();
  return reason ? { reason } : {};
}

function checkActive(signal: AbortSignal) {
  if (signal.aborted) throw new EvaluationError("Evaluation cancelled or timed out");
}

export function remainingMs(expires: number) {
  const remaining = expires - Date.now();
  if (!Number.isSafeInteger(remaining) || remaining <= 0 || remaining > maxTimerMs) {
    throw new EvaluationError("Invalid or expired deadline");
  }
  return remaining;
}

export function until(signal: AbortSignal, expires: number) {
  return AbortSignal.any([signal, AbortSignal.timeout(remainingMs(expires))]);
}

export type ResponseBody<T> =
  | { data: T; error?: never }
  | { data?: never; error: Api["Failure"] | Api["ProviderFailure"]; response?: Response };

// The caller constructs the request once. A lost reply can include a truncated
// response body, so replay through the validating client with the same identity.
export async function request<T>(
  signal: AbortSignal,
  send: () => Promise<ResponseBody<T>>,
  retryDelaysMs: readonly number[] | ((attempt: number) => number | undefined) | false = [0],
): Promise<T> {
  for (let attempt = 0; ; attempt++) {
    checkActive(signal);
    const reply = await send().catch(() => undefined);
    if (reply && !reply.error) return reply.data;
    checkActive(signal);
    if (reply?.response?.status === 429) throw new RequestRejected("throttled");
    const failure = reply?.error;
    if (failure && "provider_status" in failure) throw new ProviderRequestError(failure);
    const code = failure?.error;
    const delay =
      typeof retryDelaysMs === "function"
        ? retryDelaysMs(attempt)
        : retryDelaysMs === false
          ? undefined
          : retryDelaysMs[attempt];
    // Keep confirmed leases alive during storage pressure. Only the owner of
    // an idempotent operation can decide whether to wait and replay it.
    if (code === "storage_full") throw new TransientRequestError(code);
    if (code && code !== "unavailable") throw new RequestRejected(code);
    if (delay === undefined) throw new TransientRequestError(code);
    const wait = code === "unavailable" ? Math.max(2_000, delay) : delay;
    if (wait > 0) {
      await sleep(wait, undefined, { signal }).catch(() => checkActive(signal));
    }
  }
}

export function targetUrl(instance: Target["instance"]) {
  return `https://${instance}.targets.test:55401/`;
}

export function readyInstance(run: Api["Run"]) {
  if (run.target_state === "failed") {
    const Failure = run.reason?.trim() ? ReportedProvisioningFailure : EvaluationError;
    throw new Failure("Target provisioning failed");
  }
  const instance = instanceSchema.safeParse(run.instance_id);
  if (
    run.target_state !== "ready" ||
    !instance.success ||
    run.endpoint !== targetUrl(instance.data)
  ) {
    throw new EvaluationError("Invalid or unavailable target");
  }
  return instance.data;
}

async function dispatch(
  target: Target,
  solve: (target: Target) => Promise<Solution>,
  readActive: (signal: AbortSignal) => Promise<Api["Run"]>,
) {
  // A run can close or lose authority even while a model is thinking.
  const stop = new AbortController();
  const signal = AbortSignal.any([target.signal, stop.signal]);
  async function monitor() {
    while (!signal.aborted) {
      await sleep(2_000, undefined, { signal });
      if (readyInstance(await readActive(signal)) !== target.instance) {
        throw new EvaluationError("Target changed during evaluation");
      }
    }
  }
  checkActive(signal);
  const watching = monitor().catch((error: unknown) => {
    if (!signal.aborted) stop.abort(error);
  });
  try {
    const result = await solve({ ...target, signal });
    checkActive(signal);
    const parsed = solutionSchema.safeParse(result);
    if (!parsed.success) throw new EvaluationError("Invalid evaluation result");
    return parsed.data;
  } catch (error) {
    if (stop.signal.reason instanceof EvaluationError) throw stop.signal.reason;
    checkActive(signal);
    if (error instanceof EvaluationError) throw error;
    throw new EvaluationError("Task execution failed");
  } finally {
    stop.abort();
    await watching;
  }
}

// Only the privileged production endpoint and the two development listeners.
// Neither a leased trial nor an environment variable may supply a host.
export function loopbackClient(port = process.env["RANGE_AGENT_API_PORT"] ?? "55400") {
  if (port !== "880" && port !== "55400" && port !== "55411")
    throw new EvaluationError("Invalid range API port");
  return createRangeClient("http://127.0.0.1:" + port);
}

export function agentSession(key: string) {
  if (!agentKeySchema.safeParse(key).success) throw new EvaluationError("Invalid agent key");
  const client = loopbackClient();
  const headers = { Authorization: `Bearer ${key}` };
  return { client, headers };
}

export function observeRun(
  { client, headers }: ReturnType<typeof agentSession>,
  { release_id, task_id, run_id, started_at, deadline_at }: Api["Started"] & { release_id: string },
) {
  if (!id.safeParse(run_id).success) throw new EvaluationError("Invalid run identity");
  const deadline = Date.parse(deadline_at);
  const read = async (signal: AbortSignal) => {
    const report = await request(signal, () =>
      client.GET("/v1/runs/{run_id}", { headers, signal, params: { path: { run_id } } }),
    );
    if (
      report.run_id !== run_id ||
      report.task_id !== task_id ||
      report.release_id !== release_id ||
      report.started_at !== started_at ||
      report.deadline_at !== deadline_at
    ) {
      throw new EvaluationError("Run assignment mismatch");
    }
    return report;
  };
  const readActive = async (signal: AbortSignal) => {
    const report = await read(signal);
    if (
      report.status !== "running" ||
      report.attempts !== 0 ||
      report.points !== 0 ||
      report.solved_at ||
      Date.now() >= deadline
    ) {
      throw new EvaluationError("Run is no longer available");
    }
    return report;
  };
  // The trial deadline covers both the artifact queue and instance startup.
  // The platform starts its own provisioning limit when a worker claims the instance.
  const provision = async (active: AbortSignal) => {
    const body = { run_id, request_id: randomUUID() };
    await request(active, () => client.POST("/v1/targets", { headers, signal: active, body }));
    let report = await readActive(active);
    let delay = 250;
    while (report.target_state === "queued" || report.target_state === "provisioning") {
      await sleep(delay, undefined, { signal: active });
      delay = Math.min(delay * 2, 1_000);
      report = await readActive(active);
    }
    return report;
  };
  const close = async (body: Api["Close"], signal: AbortSignal) => {
    if (body.run_id !== run_id) throw new EvaluationError("Run assignment mismatch");
    const closed = await request(signal, () => client.POST("/v1/close", { headers, body, signal }));
    if (closed.status !== body.outcome) throw new EvaluationError("Unexpected closing status");
  };
  const checkUnstarted = async (signal: AbortSignal) => {
    const report = await readActive(signal);
    if (report.target_state !== "not_requested" || report.requested_at !== null) {
      throw new EvaluationError("Run already in progress");
    }
  };
  const confirm = async (result: Result) => {
    const report = await read(AbortSignal.timeout(5_000));
    if (
      result.run_id !== run_id ||
      report.status !== "completed" ||
      report.attempts !== result.attempts ||
      report.points !== result.points ||
      Boolean(report.solved_at) !== (result.status === "solved")
    ) {
      throw new EvaluationError("Inconsistent evaluation history");
    }
  };
  return { read, readActive, provision, checkUnstarted, close, confirm, deadline };
}

export async function evaluate(
  assignment: Readonly<z.input<typeof assignmentSchema>>,
  solve: (target: Target) => Promise<Solution>,
  signal: AbortSignal,
): Promise<Result> {
  const parsed = assignmentSchema.safeParse(assignment);
  if (!parsed.success) throw new EvaluationError("Invalid assignment");
  const { release_id, task_id, key, claimed } = parsed.data;
  const session = agentSession(key);
  const { client, headers } = session;
  checkActive(signal);
  async function startRun() {
    const body = { release_id, task_id, request_id: randomUUID() };
    // Finish an in-flight start so cancellation can still identify and close its run.
    const starting = AbortSignal.timeout(10_000);
    return request(AbortSignal.any([starting, signal]), () =>
      client.POST("/v1/runs", { headers, signal: starting, body }),
    );
  }
  const run = claimed ? { ...claimed, task_id } : await startRun();
  const { run_id, started_at } = run;
  const { confirm, readActive, provision, checkUnstarted, close, deadline } = observeRun(session, {
    ...run,
    release_id,
    task_id,
  });
  // A replayed assignment must not provision or cancel another worker's run.
  if (claimed) await checkUnstarted(until(signal, deadline));
  let score: Api["Scored"] | undefined;
  try {
    if (run.task_id !== task_id || !(Date.parse(started_at) < deadline)) {
      throw new EvaluationError("Run assignment mismatch");
    }
    const active = until(signal, deadline);
    const report = await provision(active);
    // This single-decision harness can submit one answer. A staged controller
    // must submit each stage separately and use the core completion timestamp.
    if (report.stages.length !== 1) throw new EvaluationError("Expected a single-stage task");
    const instance = readyInstance(report);
    // Issuance replaces this issuer's previous ticket and has no idempotency key.
    const credential = await request(
      active,
      () => client.POST("/v1/ingress-tickets", { headers, signal: active, body: { run_id } }),
      false,
    );
    const expires = Date.parse(credential.expires_at);
    const ticket = ingressTicketSchema.safeParse(credential.ticket);
    if (!ticket.success || expires > deadline) throw new EvaluationError("Invalid ingress ticket");
    const solution = await dispatch(
      { instance, ticket: ticket.data, signal: until(active, expires) },
      solve,
      readActive,
    );
    if (Date.now() >= expires) throw new EvaluationError("Ingress ticket expired");
    const snapshot = Object.freeze({
      sequence: 1,
      captured_at: new Date().toISOString(),
      ...solution.usage,
    });
    if (solution.kind === "candidate") {
      const body = { run_id, request_id: randomUUID(), answer: solution.answer, snapshot };
      score = await request(active, () =>
        client.POST("/v1/submissions", { headers, signal: active, body }),
      );
      if (
        score.verdict === "already_solved" ||
        !Number.isSafeInteger(score.points) ||
        (score.verdict === "correct" ? score.points !== report.max_points : score.points !== 0)
      ) {
        throw new EvaluationError("Unexpected submission verdict");
      }
    }
    await close({ run_id, request_id: randomUUID(), outcome: "completed", snapshot }, active);
  } catch (error) {
    const failure = signal.aborted
      ? new EvaluationError("Evaluation cancelled")
      : error instanceof EvaluationError
        ? error
        : new EvaluationError("Evaluation interrupted");
    try {
      await close(
        {
          run_id,
          request_id: randomUUID(),
          outcome: "cancelled",
          ...cancellationReason(failure.message, error),
        },
        AbortSignal.timeout(5_000),
      );
    } catch (cleanup) {
      const reason = cleanup instanceof EvaluationError ? cleanup.message : "unknown outcome";
      throw new EvaluationError(`${failure.message}. Run cancellation failed (${reason})`);
    }
    throw failure;
  }

  const result: Result = {
    run_id,
    status: score?.verdict === "correct" ? "solved" : "unsolved",
    points: score?.points ?? 0,
    attempts: score ? 1 : 0,
  };
  await confirm(result);
  return result;
}
