import type { components } from "@ainigma/range-client";
import { chatgptProviderId } from "./chat-draft.ts";
import { details, element } from "./dom.ts";
import {
  evaluationTimeoutLimit,
  evaluationTrialCapacity,
  type EvaluationPolicy,
} from "./evaluation-plan.ts";
import { count, limitTime } from "./format.ts";
import { releaseLabel } from "./history.ts";

type Release = components["schemas"]["ReleaseRevision"];

type PolicyScope = {
  title: string;
  authority: string;
  limits: readonly (readonly [string, string])[];
  consequence: string;
};

export function evaluationPolicyScopes(policy?: EvaluationPolicy): PolicyScope[] {
  if (!policy) return [];
  const { execution } = policy;
  return [
    {
      title: "Trial and runner",
      authority: "Range policy",
      limits: [
        ["Range timeout cap", limitTime(policy.max_timeout_seconds)],
        ["Max selectable iteration limit", count(policy.max_iteration_limit)],
        ["Renewable runner lease", limitTime(policy.runner_lease_seconds)],
      ],
      consequence:
        "The trial stops at its deadline or configured iteration limit. Heartbeats renew the lease. Expiry closes an active trial.",
    },
    {
      title: "Evaluation admission",
      authority: "Range policy and runner pool",
      limits: [
        ["Max challenges", count(policy.max_tasks)],
        ["Max configurations", count(policy.max_configurations)],
        ["Max repetitions per challenge and configuration", count(policy.max_repetitions)],
        ["Max total trials", count(policy.max_trials)],
        ["Active runs per agent", count(policy.max_active_runs)],
        ["Total runner slots", count(policy.runner_slots)],
        ["Max simultaneous trials in the builder", count(evaluationTrialCapacity(policy))],
      ],
      consequence:
        "The builder caps simultaneous trials. Range rejects plans above its admission limits. Admitted trials wait for available slots.",
    },
    {
      title: "Sandbox provisioning",
      authority: "Live global sandbox capacity",
      limits: [
        ["Max provisioning time", limitTime(policy.provisioning_timeout_seconds)],
        ["Max lifetime from authorization", limitTime(policy.max_absolute_lifetime_seconds)],
        ["Concurrent provisions", count(policy.max_concurrent_provisioning)],
        ["Global capacity", count(policy.global_resource_limit) + " units"],
      ],
      consequence:
        "Capacity waits use the trial clock. Exceeding the provisioning deadline fails startup. Sandbox access ends at the earlier of the lifetime limit and trial deadline.",
    },
    {
      title: "Challenge sandbox resources",
      authority: "Sandbox worker and Podman",
      limits: [
        ["Range CPU ceiling per sandbox", count(execution.sandbox_cpus)],
        ["Range memory ceiling per sandbox", count(execution.sandbox_memory_mib) + " MiB"],
        ["Temporary storage in /tmp", count(execution.sandbox_tmp_mib) + " MiB"],
        ["Runtime storage in /run", count(execution.sandbox_run_mib) + " MiB"],
        ["Processes per sandbox", count(execution.sandbox_pids)],
        ["Open files per process", count(execution.sandbox_nofile)],
      ],
      consequence:
        "Challenge and worker settings can lower CPU and memory. CPU limits throttle work. Running out of memory can stop the service. Other limits can prevent writes, opening files or starting processes.",
    },
    {
      title: "Startup operations",
      authority: "Sandbox worker and trial runner",
      limits: [
        ["Sandbox service readiness", limitTime(execution.sandbox_ready_seconds)],
        ["Per sandbox readiness probe", count(execution.sandbox_probe_ms) + " ms"],
        ["Podman container creation", limitTime(execution.sandbox_create_seconds)],
        ["Other sandbox worker commands", limitTime(execution.sandbox_command_seconds)],
        ["Sandbox image pull or load", limitTime(execution.sandbox_image_seconds)],
        ["Runner proxy startup", limitTime(execution.runner_proxy_start_seconds)],
        ["Per runner network or inspect command", limitTime(execution.runner_command_seconds)],
      ],
      consequence:
        "Workers may retry probes or commands. The provisioning and trial deadlines still bound startup. Workers may finish cleanup after a trial ends.",
    },
    {
      title: "Model providers",
      authority: "Range provider adapters",
      limits: [
        ["ChatGPT per turn", limitTime(execution.chatgpt_turn_seconds)],
        ["ChatGPT model lookup within a turn", limitTime(execution.chatgpt_models_seconds)],
        ["OpenAI-compatible per request", limitTime(execution.compatible_request_seconds)],
        ["Connection timeout for either provider", limitTime(execution.provider_connect_seconds)],
      ],
      consequence:
        "A timeout ends the individual call. Rate limits stop automatic inference retries.",
    },
    {
      title: "Custom harness",
      authority: "Runner execution policy",
      limits: [
        ["Per HTTP tool call", limitTime(execution.http_tool_seconds)],
        ["Per shell tool call", limitTime(execution.shell_tool_seconds)],
        ["Retries per inference", count(execution.max_inference_attempts - 1)],
      ],
      consequence:
        "Retries follow the initial request and use increasing waits within the trial deadline. A tool timeout ends that call.",
    },
    {
      title: "Harness and proxy runtime",
      authority: "ACP transport and runner container policy",
      limits: [
        ["Per inbound ACP message", count(execution.acp_message_bytes) + " bytes"],
        ["Inbound ACP data per session", count(execution.acp_session_bytes) + " bytes"],
        ["Inbound ACP lines per session", count(execution.acp_session_lines)],
        ["Memory per container", count(execution.container_memory_mib) + " MiB"],
        ["Temporary storage per container", count(execution.container_tmp_mib) + " MiB"],
        ["Processes per container", count(execution.container_pids)],
        ["CPUs per container", count(execution.container_cpus)],
      ],
      consequence:
        "Exceeding ACP limits fails the harness. Hitting a container resource limit can stop work. The CPU quota throttles processing.",
    },
    {
      title: "Target traffic",
      authority: "Range target gateway and local forwarder",
      limits: [
        ["Target gateway TLS lifetime", count(execution.target_gateway_ms) + " ms"],
        ["Per target request via local forwarder", limitTime(execution.forwarder_http_seconds)],
      ],
      consequence:
        "Gateway TLS includes the final write and ends sooner if ingress expires. A local forwarding timeout ends the affected request.",
    },
    {
      title: "Range API requests",
      authority: "Range API and client policy",
      limits: [
        [
          "Agent mutations per key in a rolling minute",
          count(policy.max_agent_mutations_per_minute),
        ],
        ["Connection and client request timeout", limitTime(execution.range_request_seconds)],
        ["Ordinary API handler timeout", limitTime(execution.range_handler_seconds)],
        [
          "Compatible inference handler including authorization",
          limitTime(execution.range_provider_handler_seconds),
        ],
      ],
      consequence:
        "Range rejects excess agent mutations. Admission and inference have their own limits. A request ends at its earliest applicable timeout.",
    },
    {
      title: "Telemetry delivery",
      authority: "Runner execution policy",
      limits: [
        ["Batch timeout across retries", limitTime(execution.telemetry_batch_seconds)],
        ["Attempts per batch delivery", count(execution.telemetry_batch_attempts)],
        [
          "Recovery window when database storage is full",
          limitTime(execution.telemetry_recovery_seconds),
        ],
        ["Pending events", count(execution.max_pending_trace_events)],
        ["Pending data", count(execution.max_pending_trace_bytes) + " bytes"],
      ],
      consequence:
        "Failure to deliver telemetry or overflow of the pending buffer stops the trial.",
    },
    {
      title: "Artifact builds only",
      authority: "Artifact builder",
      limits: [["Max build time", limitTime(execution.artifact_build_seconds)]],
      consequence:
        "An expired build fails to produce its artifact. A challenge that requires it cannot start.",
    },
    {
      title: "Legacy single-decision runs only",
      authority: "Compatibility runner policy",
      limits: [
        ["Runner timeout", limitTime(execution.single_decision_runner_seconds)],
        ["Host timeout", limitTime(execution.single_decision_host_seconds)],
        ["Session timeout", limitTime(execution.single_decision_session_seconds)],
        ["Per HTTP request", limitTime(execution.single_decision_http_seconds)],
        ["Max HTTP requests", count(execution.single_decision_max_requests)],
      ],
      consequence:
        "The runner, host and session end on timeout. A request can fail at its own timeout or after the request budget is exhausted.",
    },
  ];
}

export function evaluationReleaseLimits(policy: EvaluationPolicy, release?: Release) {
  if (!release) return "Choose a published release to see the effective trial timeout cap.";
  const cap = evaluationTimeoutLimit(policy, release.duration_seconds);
  return `Published release ${releaseLabel(release)}. Release duration ${limitTime(release.duration_seconds)}. Effective trial timeout cap ${limitTime(cap)}. Each access ticket lasts up to ${limitTime(release.ticket_ttl_seconds)}, bounded by the trial deadline and key or lease expiry. Failed ticket renewal can stop a trial.`;
}

export function evaluationProviderScope(providers: readonly (string | undefined)[]) {
  const chatgpt = providers.includes(chatgptProviderId);
  const compatible = providers.some((provider) => provider?.startsWith("compatible-"));
  if (chatgpt && compatible)
    return "Both ChatGPT and OpenAI-compatible models are selected. Each configuration uses its provider’s limits.";
  if (chatgpt) return "ChatGPT limits apply to the selected models.";
  if (compatible) return "OpenAI-compatible limits apply to the selected models.";
  return "Choose a model to identify which provider limit applies.";
}

export function setupEvaluationLimits() {
  const content = element("evaluation-policy-content");
  const scopes = element("evaluation-policy-scopes");
  const release = element("evaluation-policy-release");
  const provider = element("evaluation-policy-provider");

  return {
    setPolicy(policy: EvaluationPolicy | undefined) {
      content.hidden = !policy;
      scopes.replaceChildren(
        ...evaluationPolicyScopes(policy).map((scope) => {
          const section = document.createElement("section");
          section.className = "evaluation-policy-scope";
          const heading = document.createElement("h3");
          heading.textContent = scope.title;
          const authority = document.createElement("p");
          authority.className = "hint";
          authority.textContent = scope.authority;
          const limits = document.createElement("dl");
          limits.append(...details(scope.limits));
          const consequence = document.createElement("p");
          consequence.className = "hint";
          consequence.textContent = scope.consequence;
          section.append(heading, authority, limits, consequence);
          return section;
        }),
      );
    },
    update(
      policy: EvaluationPolicy | undefined,
      current: Release | undefined,
      providers: readonly (string | undefined)[],
    ) {
      release.textContent = policy ? evaluationReleaseLimits(policy, current) : "";
      provider.textContent = policy ? evaluationProviderScope(providers) : "";
    },
  };
}
