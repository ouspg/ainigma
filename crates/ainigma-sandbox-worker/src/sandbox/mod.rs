//! Runtime-neutral sandbox boundary.
//!
//! The supervisor owns durable intent and orchestration. Backends own only
//! runtime-specific image preparation, launch, observation, and cleanup.

mod podman;
mod podman_cli;
#[cfg(feature = "smolvm")]
pub mod smolvm;

use crate::{InstanceId, Result, SandboxRuntime, SandboxSpec};
use std::net::{SocketAddr, TcpStream};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

pub use podman::PodmanBackend;
#[cfg(feature = "smolvm")]
pub use smolvm::SmolVmBackend;

/// A process-wide sandbox runtime.
pub trait SandboxBackend: Send + Sync {
    fn runtime(&self) -> SandboxRuntime;
    fn attach(&self, spec: &SandboxSpec) -> Result<Box<dyn SandboxInstance>>;
    fn enumerate_running(&self) -> Result<Vec<InstanceId>>;

    /// Runtime process ID used only to abort an orphaned, incomplete launch.
    /// Backends without a safe raw-process identity return `None`.
    fn boot_pid(&self, _spec: &SandboxSpec) -> Option<u32> {
        None
    }

    /// `Some(true/false)` is an authoritative runtime observation; `None`
    /// means the runtime could not determine liveness and callers retain the
    /// resource rather than guessing.
    fn process_alive(&self, instance_id: &InstanceId) -> Option<bool>;
}

/// A stable-name handle to one sandbox.
pub trait SandboxInstance: Send {
    /// True only when this exact worker-owned sandbox is running.
    fn try_connect_existing(&self) -> bool;

    /// Fail closed if a running sandbox does not implement the requested
    /// immutable specification.
    fn validate_reuse(&self, spec: &SandboxSpec) -> Result<()>;

    /// Prepare and launch a new (or previously stopped) sandbox, then verify
    /// that its runtime is ready. `on_boot` is invoked as soon as a backend
    /// has a safe orphan-abort PID; it may receive `None` when no such PID
    /// exists.
    fn provision(
        &self,
        spec: &SandboxSpec,
        on_boot: Option<Box<dyn FnOnce(Option<u32>) + Send>>,
    ) -> Result<()>;

    /// Re-establish any runtime-owned image resources and verify readiness
    /// without running the workload entrypoint a second time.
    fn reconnect(&self, spec: &SandboxSpec) -> Result<()>;

    fn stop(&self) -> Result<()>;

    /// Release image resources after confirmed termination. Idempotent.
    fn release_image(&self) -> Result<()> {
        Ok(())
    }

    /// Remove writable runtime state after confirmed termination. Idempotent.
    fn cleanup_storage(&self) -> Result<()>;

    /// Relinquish an in-process handle without stopping the sandbox.
    fn detach(&self) {}
}

pub fn backend_for(runtime: SandboxRuntime) -> Arc<dyn SandboxBackend> {
    match runtime {
        #[cfg(feature = "smolvm")]
        SandboxRuntime::SmolVm => Arc::new(SmolVmBackend),
        SandboxRuntime::Podman => Arc::new(PodmanBackend),
    }
}

pub(crate) fn state_dir() -> PathBuf {
    std::env::var_os("AINIGMA_SANDBOX_STATE_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/var/lib/ainigma-sandbox-worker"))
}

/// Verify the declared service through the exact loopback route handed to
/// ingress. This runs on a bounded provisioning thread, never the async
/// coordinator. A TCP accept is the runtime-neutral readiness contract.
pub(crate) fn wait_for_loopback_service(spec: &SandboxSpec, runtime: &'static str) -> Result<()> {
    const READY_TIMEOUT: Duration = Duration::from_secs(30);
    wait_for_loopback_service_with_timeout(spec, runtime, READY_TIMEOUT)
}

fn wait_for_loopback_service_with_timeout(
    spec: &SandboxSpec,
    runtime: &'static str,
    ready_timeout: Duration,
) -> Result<()> {
    const PROBE_TIMEOUT: Duration = Duration::from_millis(200);
    const RETRY_DELAY: Duration = Duration::from_millis(50);

    let Some(host_port) = spec.service.as_ref().and_then(|service| service.host_port) else {
        return Ok(());
    };
    let address = SocketAddr::from(([127, 0, 0, 1], host_port));
    let deadline = Instant::now() + ready_timeout;
    let mut last_error = None;
    while Instant::now() < deadline {
        let remaining = deadline.saturating_duration_since(Instant::now());
        match TcpStream::connect_timeout(&address, remaining.min(PROBE_TIMEOUT)) {
            Ok(stream) => {
                drop(stream);
                return Ok(());
            }
            Err(error) => last_error = Some(error),
        }
        std::thread::sleep(RETRY_DELAY.min(deadline.saturating_duration_since(Instant::now())));
    }
    Err(crate::WorkerError::SandboxRuntime {
        runtime,
        detail: format!(
            "service on {address} did not accept a connection within {}s: {}",
            ready_timeout.as_secs_f64(),
            last_error
                .map(|error| error.to_string())
                .unwrap_or_else(|| "no probe completed".into())
        ),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{AssignmentId, ImageRef, IsolationProfile, ResourceSpec, ServiceSpec};

    fn service_spec(host_port: Option<u16>) -> SandboxSpec {
        SandboxSpec {
            instance_id: InstanceId::from("ready-probe"),
            assignment_id: AssignmentId::from("assignment"),
            runtime: SandboxRuntime::Podman,
            isolation: IsolationProfile::Standard,
            image: ImageRef::RootfsDir(PathBuf::from("/unused")),
            resources: ResourceSpec::default(),
            service: Some(ServiceSpec {
                guest_port: 31337,
                host_port,
            }),
            lifetime: Duration::from_secs(60),
            warn_ahead: Duration::ZERO,
        }
    }

    #[cfg(feature = "smolvm")]
    #[test]
    fn the_vm_runtime_selects_the_vm_backend() {
        assert_eq!(
            backend_for(SandboxRuntime::SmolVm).runtime(),
            SandboxRuntime::SmolVm
        );
    }

    #[test]
    fn the_container_runtime_selects_the_podman_backend() {
        assert_eq!(
            backend_for(SandboxRuntime::Podman).runtime(),
            SandboxRuntime::Podman
        );
    }

    #[test]
    fn readiness_uses_the_worker_owned_loopback_port() {
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        wait_for_loopback_service_with_timeout(
            &service_spec(Some(port)),
            "test",
            Duration::from_millis(100),
        )
        .unwrap();
    }

    #[test]
    fn readiness_fails_closed_when_the_service_is_absent() {
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        drop(listener);
        let error = wait_for_loopback_service_with_timeout(
            &service_spec(Some(port)),
            "test",
            Duration::from_millis(20),
        )
        .expect_err("an absent service must not become ready");
        assert!(error.to_string().contains("did not accept"));
    }
}
