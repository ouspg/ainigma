//! Deployment-wide execution limits for the API, gateway, workers and runner.
use std::{num::NonZeroU32, sync::LazyLock, time::Duration};

use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

#[derive(Clone, Copy, Deserialize, Serialize, ToSchema)]
#[serde(transparent)]
// OpenAPI's signed int32 format cannot represent the full u32 range.
#[schema(value_type = i64, minimum = 1, maximum = 4294967295_i64)]
pub struct PolicyLimit(pub NonZeroU32);

impl PolicyLimit {
    pub fn seconds(self) -> Duration {
        Duration::from_secs(self.0.get().into())
    }
}

/// Each field is mandatory. Workers consume only the settings they enforce.
#[derive(Clone, Copy, Deserialize, Serialize, ToSchema)]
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

impl ExecutionPolicy {
    // Equal limits race the outer cancellation against delivery of the inner error.
    fn nested_http_deadlines(&self) -> bool {
        self.provider_connect_seconds.seconds() < self.compatible_request_seconds.seconds()
            && self.compatible_request_seconds.seconds()
                < self.range_provider_handler_seconds.seconds()
            && self.range_provider_handler_seconds.seconds() < self.range_request_seconds.seconds()
            && self.range_handler_seconds.seconds() < self.range_request_seconds.seconds()
    }
}

pub static EXECUTION: LazyLock<ExecutionPolicy> = LazyLock::new(|| {
    let policy: ExecutionPolicy = serde_json::from_str(include_str!(
        "../../../cyber-range/client/src/execution-policy.json"
    ))
    .expect("valid Range execution policy");
    assert!(
        policy.nested_http_deadlines(),
        "Range HTTP deadlines must be strictly nested"
    );
    policy
});

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_colliding_or_inverted_http_deadlines() {
        let policy = *EXECUTION;
        for invalid in [
            ExecutionPolicy {
                provider_connect_seconds: policy.compatible_request_seconds,
                ..policy
            },
            ExecutionPolicy {
                range_provider_handler_seconds: policy.provider_connect_seconds,
                ..policy
            },
            ExecutionPolicy {
                range_request_seconds: policy.range_provider_handler_seconds,
                ..policy
            },
            ExecutionPolicy {
                range_handler_seconds: policy.range_request_seconds,
                ..policy
            },
        ] {
            assert!(!invalid.nested_http_deadlines());
        }
    }
}
