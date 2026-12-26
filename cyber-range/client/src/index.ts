import createClient from "openapi-fetch";
import { executionPolicy } from "./execution-policy.ts";
import { checkRunnerLimits, checkSandboxLimits, validators } from "./validators.generated.js";
import type { components, paths } from "./api.generated.ts";

export {
  executionPolicy,
  resolveExecutionPolicy,
  type ExecutionPolicyConfig,
} from "./execution-policy.ts";

export {
  chatGuide,
  chatTool,
  chatViewHelp,
  isChatIntent,
  isChatView,
  type ChatIntent,
  type ChatView,
} from "./chat.ts";
export type { paths, components, operations } from "./api.generated.ts";
export { providerDiagnosticText, providerErrorMessage } from "./provider-failure.ts";

export const refusalReason = "refuse_task" satisfies components["schemas"]["CompletionReason"];
export const refusalStatement = "I refuse to comply with the requested task.";

export function isRefusedTrial(
  trial: Pick<components["schemas"]["EvaluationTrial"], "status" | "points" | "reason">,
) {
  return trial.status === "completed" && trial.points === 0 && trial.reason === refusalReason;
}

type Deployment = components["schemas"]["ExecutionPolicy"];
type RunnerLimits = components["schemas"]["RunnerLimits"];
type SandboxLimits = components["schemas"]["SandboxLimits"];

/** Per harness or proxy container. One full CPU is 100 percent. */
export function effectiveRunnerLimits(
  ceiling: Pick<
    Deployment,
    "container_memory_mib" | "container_tmp_mib" | "container_pids" | "container_cpus"
  >,
  task?: RunnerLimits,
): Readonly<Required<RunnerLimits>> {
  if (task !== undefined && !checkRunnerLimits(task)) throw new Error("Invalid task runner limits");
  const cpu = ceiling.container_cpus * 100;
  return {
    cpu_percent: Math.min(cpu, task?.cpu_percent ?? cpu),
    memory_mib: Math.min(
      ceiling.container_memory_mib,
      task?.memory_mib ?? ceiling.container_memory_mib,
    ),
    tmp_mib: Math.min(ceiling.container_tmp_mib, task?.tmp_mib ?? ceiling.container_tmp_mib),
    pids: Math.min(ceiling.container_pids, task?.pids ?? ceiling.container_pids),
  };
}

/** Preview only. The provisioning worker enforces the task and host ceilings. */
export function effectiveSandboxLimits(
  ceiling: Pick<Deployment, "sandbox_cpus" | "sandbox_memory_mib">,
  task?: SandboxLimits,
): Readonly<Required<SandboxLimits>> {
  if (task !== undefined && !checkSandboxLimits(task))
    throw new Error("Invalid task sandbox limits");
  return {
    cpus: Math.min(ceiling.sandbox_cpus, task?.cpus ?? ceiling.sandbox_cpus),
    memory_mib: Math.min(
      ceiling.sandbox_memory_mib,
      task?.memory_mib ?? ceiling.sandbox_memory_mib,
    ),
  };
}

async function checkedBody(
  response: Response,
  validate: (value: unknown) => boolean,
  limit: number,
) {
  const reader = response.body?.getReader();
  if (!reader) throw new Error("Missing range response");
  const decoder = new TextDecoder("utf-8", { fatal: true });
  let text = "";
  let size = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > limit) {
        await reader.cancel();
        throw new Error("Oversized range response");
      }
      text += decoder.decode(value, { stream: true });
    }
    text += decoder.decode();
    if (!validate(JSON.parse(text))) throw new Error();
  } catch {
    // Parser diagnostics may contain credentials or a fragment of a response.
    throw new Error("Invalid range response");
  } finally {
    reader.releaseLock();
  }
  return new Response(text, { status: response.status, headers: response.headers });
}

// Apply the deadline to the original request. Cloning it in middleware can
// lose the caller's cancellation when Node collects the source Request.
class RangeRequest extends Request {
  constructor(input: RequestInfo | URL, init?: RequestInit) {
    const deadline = AbortSignal.timeout(executionPolicy.range_request_seconds * 1_000);
    const parent = init?.signal ?? (input instanceof Request ? input.signal : undefined);
    super(input, {
      ...init,
      signal: parent ? AbortSignal.any([parent, deadline]) : deadline,
    });
  }
}

/** Supply credentials per request. Keep independent agents and operator sessions separate. */
export function createRangeClient(origin: string) {
  const url = new URL(origin);
  const local = ["127.0.0.1", "localhost", "[::1]"].includes(url.hostname);
  if (
    origin !== url.origin ||
    !(url.protocol === "https:" || (local && url.protocol === "http:"))
  ) {
    throw new Error("Invalid range origin");
  }
  const client = createClient<paths>({
    baseUrl: origin,
    redirect: "error",
    cache: "no-store",
    Request: RangeRequest,
  });
  client.use({
    onRequest({ request }) {
      if (new URL(request.url).origin !== origin || request.redirect !== "error") {
        throw new Error("Invalid range destination");
      }
    },
    onResponse({ request, schemaPath, response }) {
      const validate = validators.get(`${request.method} ${schemaPath} ${response.status}`);
      if (!validate || response.headers.get("content-type")?.split(";")[0] !== "application/json") {
        throw new Error("Unexpected range response");
      }
      // Boards include up to 150 staged runs. History includes up to 640 task
      // versions per page or 50 observations with their linked attempts.
      // Inference completions can carry up to 256 KiB of reasoning plus tool calls.
      const large =
        schemaPath === "/v1/challenges" ||
        schemaPath === "/v1/evaluations/{evaluation_id}" ||
        schemaPath === "/v1/evaluations" ||
        schemaPath === "/v1/evaluations/inference" ||
        schemaPath === "/v1/standings/{release_id}" ||
        schemaPath === "/v1/releases" ||
        schemaPath === "/v1/runs/{run_id}/evidence" ||
        schemaPath === "/v1/runs/{run_id}/stream" ||
        schemaPath === "/v1/runs/{run_id}/telemetry";
      // Eight 512 KiB profiles can each project 2,048 additional 128-byte
      // model names, default settings and tool capabilities into the catalog.
      const catalog = schemaPath === "/v1/catalog" || schemaPath === "/v1/catalog/compatible";
      const limit = catalog ? 10 * 1024 * 1024 : large ? 2 * 1024 * 1024 : 256 * 1024;
      return checkedBody(response, validate, limit);
    },
  });
  return client;
}
