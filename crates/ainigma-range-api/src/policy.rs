//! Deployment-wide execution limits for the API, gateway, workers and runner.
use std::{num::NonZeroU32, sync::LazyLock, time::Duration};

use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

#[derive(Clone, Copy, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize, ToSchema)]
#[serde(transparent)]
// OpenAPI's signed int32 format cannot represent the full u32 range.
#[schema(value_type = i64, minimum = 1, maximum = 4294967295_i64)]
pub struct PolicyLimit(pub NonZeroU32);

impl PolicyLimit {
    pub fn seconds(self) -> Duration {
        Duration::from_secs(self.0.get().into())
    }

    fn checked_add(self, overhead: Self) -> Option<Self> {
        self.0
            .get()
            .checked_add(overhead.0.get())
            .and_then(NonZeroU32::new)
            .map(Self)
    }
}

/// Authored deployment limits. Outer HTTP deadlines are derived from inner
/// budgets plus positive overheads so nesting holds by construction.
#[derive(Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
struct ExecutionPolicyConfig {
    artifact_build_seconds: PolicyLimit,
    runner_proxy_start_seconds: PolicyLimit,
    runner_command_seconds: PolicyLimit,
    sandbox_ready_seconds: PolicyLimit,
    sandbox_probe_ms: PolicyLimit,
    sandbox_create_seconds: PolicyLimit,
    sandbox_command_seconds: PolicyLimit,
    sandbox_image_seconds: PolicyLimit,
    sandbox_cpus: PolicyLimit,
    sandbox_memory_mib: PolicyLimit,
    sandbox_tmp_mib: PolicyLimit,
    sandbox_run_mib: PolicyLimit,
    sandbox_pids: PolicyLimit,
    sandbox_nofile: PolicyLimit,
    range_handler_seconds: PolicyLimit,
    range_provider_handler_overhead_seconds: PolicyLimit,
    range_request_overhead_seconds: PolicyLimit,
    provider_connect_seconds: PolicyLimit,
    chatgpt_models_seconds: PolicyLimit,
    target_gateway_ms: PolicyLimit,
    acp_message_bytes: PolicyLimit,
    acp_session_bytes: PolicyLimit,
    acp_session_lines: PolicyLimit,
    container_memory_mib: PolicyLimit,
    container_tmp_mib: PolicyLimit,
    container_pids: PolicyLimit,
    container_cpus: PolicyLimit,
    telemetry_batch_attempts: PolicyLimit,
    chatgpt_turn_seconds: PolicyLimit,
    compatible_request_seconds: PolicyLimit,
    http_tool_seconds: PolicyLimit,
    shell_tool_seconds: PolicyLimit,
    max_inference_attempts: PolicyLimit,
    telemetry_batch_seconds: PolicyLimit,
    telemetry_recovery_seconds: PolicyLimit,
    max_pending_trace_bytes: PolicyLimit,
    max_pending_trace_events: PolicyLimit,
    single_decision_runner_seconds: PolicyLimit,
    single_decision_host_seconds: PolicyLimit,
    single_decision_session_seconds: PolicyLimit,
    single_decision_http_seconds: PolicyLimit,
    single_decision_max_requests: PolicyLimit,
    forwarder_http_seconds: PolicyLimit,
}

/// Each field is mandatory. Workers consume only the settings they enforce.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ExecutionPolicy {
    pub artifact_build_seconds: PolicyLimit,
    pub runner_proxy_start_seconds: PolicyLimit,
    pub runner_command_seconds: PolicyLimit,
    pub sandbox_ready_seconds: PolicyLimit,
    pub sandbox_probe_ms: PolicyLimit,
    pub sandbox_create_seconds: PolicyLimit,
    pub sandbox_command_seconds: PolicyLimit,
    pub sandbox_image_seconds: PolicyLimit,
    pub sandbox_cpus: PolicyLimit,
    pub sandbox_memory_mib: PolicyLimit,
    pub sandbox_tmp_mib: PolicyLimit,
    pub sandbox_run_mib: PolicyLimit,
    pub sandbox_pids: PolicyLimit,
    pub sandbox_nofile: PolicyLimit,
    pub range_request_seconds: PolicyLimit,
    pub range_handler_seconds: PolicyLimit,
    pub range_provider_handler_seconds: PolicyLimit,
    pub provider_connect_seconds: PolicyLimit,
    pub chatgpt_models_seconds: PolicyLimit,
    pub target_gateway_ms: PolicyLimit,
    pub acp_message_bytes: PolicyLimit,
    pub acp_session_bytes: PolicyLimit,
    pub acp_session_lines: PolicyLimit,
    pub container_memory_mib: PolicyLimit,
    pub container_tmp_mib: PolicyLimit,
    pub container_pids: PolicyLimit,
    pub container_cpus: PolicyLimit,
    pub telemetry_batch_attempts: PolicyLimit,
    pub chatgpt_turn_seconds: PolicyLimit,
    pub compatible_request_seconds: PolicyLimit,
    pub http_tool_seconds: PolicyLimit,
    pub shell_tool_seconds: PolicyLimit,
    pub max_inference_attempts: PolicyLimit,
    pub telemetry_batch_seconds: PolicyLimit,
    pub telemetry_recovery_seconds: PolicyLimit,
    pub max_pending_trace_bytes: PolicyLimit,
    pub max_pending_trace_events: PolicyLimit,
    pub single_decision_runner_seconds: PolicyLimit,
    pub single_decision_host_seconds: PolicyLimit,
    pub single_decision_session_seconds: PolicyLimit,
    pub single_decision_http_seconds: PolicyLimit,
    pub single_decision_max_requests: PolicyLimit,
    pub forwarder_http_seconds: PolicyLimit,
}

impl ExecutionPolicyConfig {
    fn resolve(self) -> Result<ExecutionPolicy, &'static str> {
        // Equal connect and request timeouts race TCP setup against the whole call.
        if self.provider_connect_seconds >= self.compatible_request_seconds
            || self.provider_connect_seconds >= self.chatgpt_models_seconds
            || self.provider_connect_seconds >= self.chatgpt_turn_seconds
        {
            return Err("provider connect timeout must be shorter than provider request timeouts");
        }
        let range_provider_handler_seconds = self
            .compatible_request_seconds
            .checked_add(self.range_provider_handler_overhead_seconds)
            .ok_or("derived range provider handler timeout overflowed")?;
        let range_request_seconds = self
            .range_handler_seconds
            .max(range_provider_handler_seconds)
            .checked_add(self.range_request_overhead_seconds)
            .ok_or("derived range request timeout overflowed")?;
        Ok(ExecutionPolicy {
            artifact_build_seconds: self.artifact_build_seconds,
            runner_proxy_start_seconds: self.runner_proxy_start_seconds,
            runner_command_seconds: self.runner_command_seconds,
            sandbox_ready_seconds: self.sandbox_ready_seconds,
            sandbox_probe_ms: self.sandbox_probe_ms,
            sandbox_create_seconds: self.sandbox_create_seconds,
            sandbox_command_seconds: self.sandbox_command_seconds,
            sandbox_image_seconds: self.sandbox_image_seconds,
            sandbox_cpus: self.sandbox_cpus,
            sandbox_memory_mib: self.sandbox_memory_mib,
            sandbox_tmp_mib: self.sandbox_tmp_mib,
            sandbox_run_mib: self.sandbox_run_mib,
            sandbox_pids: self.sandbox_pids,
            sandbox_nofile: self.sandbox_nofile,
            range_request_seconds,
            range_handler_seconds: self.range_handler_seconds,
            range_provider_handler_seconds,
            provider_connect_seconds: self.provider_connect_seconds,
            chatgpt_models_seconds: self.chatgpt_models_seconds,
            target_gateway_ms: self.target_gateway_ms,
            acp_message_bytes: self.acp_message_bytes,
            acp_session_bytes: self.acp_session_bytes,
            acp_session_lines: self.acp_session_lines,
            container_memory_mib: self.container_memory_mib,
            container_tmp_mib: self.container_tmp_mib,
            container_pids: self.container_pids,
            container_cpus: self.container_cpus,
            telemetry_batch_attempts: self.telemetry_batch_attempts,
            chatgpt_turn_seconds: self.chatgpt_turn_seconds,
            compatible_request_seconds: self.compatible_request_seconds,
            http_tool_seconds: self.http_tool_seconds,
            shell_tool_seconds: self.shell_tool_seconds,
            max_inference_attempts: self.max_inference_attempts,
            telemetry_batch_seconds: self.telemetry_batch_seconds,
            telemetry_recovery_seconds: self.telemetry_recovery_seconds,
            max_pending_trace_bytes: self.max_pending_trace_bytes,
            max_pending_trace_events: self.max_pending_trace_events,
            single_decision_runner_seconds: self.single_decision_runner_seconds,
            single_decision_host_seconds: self.single_decision_host_seconds,
            single_decision_session_seconds: self.single_decision_session_seconds,
            single_decision_http_seconds: self.single_decision_http_seconds,
            single_decision_max_requests: self.single_decision_max_requests,
            forwarder_http_seconds: self.forwarder_http_seconds,
        })
    }
}

const RAW_POLICY: &str = include_str!("../../../cyber-range/client/src/execution-policy.json");

pub static EXECUTION: LazyLock<ExecutionPolicy> = LazyLock::new(|| {
    serde_json::from_str::<ExecutionPolicyConfig>(RAW_POLICY)
        .expect("valid Range execution policy")
        .resolve()
        .expect("valid Range execution policy deadlines")
});

#[cfg(test)]
mod tests {
    use super::*;

    fn limit(value: u32) -> PolicyLimit {
        PolicyLimit(NonZeroU32::new(value).unwrap())
    }

    fn config() -> ExecutionPolicyConfig {
        serde_json::from_str(RAW_POLICY).unwrap()
    }

    #[test]
    fn derives_strictly_nested_http_deadlines() {
        let policy = *EXECUTION;
        assert_eq!(policy.compatible_request_seconds, limit(300));
        assert_eq!(policy.range_provider_handler_seconds, limit(306));
        assert_eq!(policy.range_request_seconds, limit(308));
        assert!(policy.provider_connect_seconds < policy.compatible_request_seconds);
        assert!(policy.compatible_request_seconds < policy.range_provider_handler_seconds);
        assert!(policy.range_provider_handler_seconds < policy.range_request_seconds);
        assert!(policy.range_handler_seconds < policy.range_request_seconds);
    }

    #[test]
    fn outer_request_deadline_still_exceeds_ordinary_handler_when_inference_is_shorter() {
        let resolved = ExecutionPolicyConfig {
            provider_connect_seconds: limit(2),
            compatible_request_seconds: limit(5),
            range_handler_seconds: limit(12),
            range_provider_handler_overhead_seconds: limit(4),
            range_request_overhead_seconds: limit(2),
            ..config()
        }
        .resolve()
        .unwrap();
        assert_eq!(resolved.range_provider_handler_seconds, limit(9));
        assert_eq!(resolved.range_request_seconds, limit(14));
    }

    #[test]
    fn rejects_invalid_connect_timeouts_and_overflowing_derived_deadlines() {
        let base = config();
        for invalid in [
            ExecutionPolicyConfig {
                provider_connect_seconds: base.compatible_request_seconds,
                ..base
            },
            ExecutionPolicyConfig {
                provider_connect_seconds: base.chatgpt_models_seconds,
                ..base
            },
            ExecutionPolicyConfig {
                provider_connect_seconds: base.chatgpt_turn_seconds,
                ..base
            },
            ExecutionPolicyConfig {
                compatible_request_seconds: limit(u32::MAX),
                range_provider_handler_overhead_seconds: limit(1),
                ..base
            },
            ExecutionPolicyConfig {
                range_handler_seconds: limit(u32::MAX),
                range_request_overhead_seconds: limit(1),
                ..base
            },
        ] {
            assert!(invalid.resolve().is_err());
        }
    }
}
