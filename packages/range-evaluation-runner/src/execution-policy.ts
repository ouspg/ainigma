import { z } from "zod";
import policy from "../../../cyber-range/client/src/execution-policy.json" with { type: "json" };

// Node treats an overflowing delay as a one-millisecond timer.
export const maxTimerMs = 2_147_483_647;
const count = z.uint32().positive();
const seconds = count.max(Math.floor(maxTimerMs / 1_000));

// Fail closed if a runner setting is missing, while allowing other workers
// to add their own settings without changing the runner.
export const executionPolicy = z
  .object({
    runner_proxy_start_seconds: seconds,
    runner_command_seconds: seconds,
    acp_message_bytes: count,
    acp_session_bytes: count,
    acp_session_lines: count,
    container_memory_mib: count,
    container_tmp_mib: count,
    container_pids: count,
    container_cpus: count,
    telemetry_batch_attempts: count,
    chatgpt_turn_seconds: seconds,
    http_tool_seconds: seconds,
    forwarder_http_seconds: seconds,
    shell_tool_seconds: seconds,
    max_inference_attempts: count,
    telemetry_batch_seconds: seconds,
    telemetry_recovery_seconds: seconds,
    max_pending_trace_bytes: count,
    max_pending_trace_events: count,
    single_decision_runner_seconds: seconds,
    single_decision_host_seconds: seconds,
    single_decision_session_seconds: seconds,
    single_decision_http_seconds: seconds,
    single_decision_max_requests: count,
  })
  .readonly()
  .parse(policy);
