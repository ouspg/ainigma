//! Runtime-neutral sandbox boundary.
//!
//! The engine (SmolVM or Podman) is the only local record of what exists:
//! every sandbox a worker creates carries [`MANAGED_LABEL`] and its full
//! [`SandboxSpec`] under [`SPEC_LABEL`], so [`SandboxBackend::list`] tells a
//! restarted worker everything it needs. Backends own only runtime-specific
//! image preparation, launch, observation, and cleanup.

#[cfg(test)]
pub(crate) mod fake;
mod podman;
mod podman_cli;
#[cfg(feature = "smolvm")]
pub mod smolvm;

use crate::{InstanceId, Result, SandboxRuntime, SandboxSpec, WorkerError};
use std::net::{SocketAddr, TcpStream};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

pub use podman::PodmanBackend;
#[cfg(feature = "smolvm")]
pub use smolvm::SmolVmBackend;

/// The label every sandbox of this worker carries; nothing else is touched.
pub(crate) const MANAGED_LABEL: (&str, &str) = ("io.ainigma.sandbox.managed", "v1");
/// The label that records a sandbox's [`SandboxSpec`] as JSON.
pub(crate) const SPEC_LABEL: &str = "io.ainigma.sandbox.spec";

/// One worker-owned sandbox, as the engine records it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ListedSandbox {
    pub name: InstanceId,
    /// The specification recorded on it. `None` when the label is missing,
    /// unreadable, or names a different sandbox (one an older worker made):
    /// such a sandbox is never adopted, only removed by name.
    pub spec: Option<SandboxSpec>,
    /// Whether its process runs; `None` when the engine cannot tell.
    pub running: Option<bool>,
}

impl ListedSandbox {
    pub(crate) fn new(
        name: impl Into<String>,
        spec_label: Option<&str>,
        running: Option<bool>,
    ) -> Self {
        let name = InstanceId::from(name.into());
        let spec = spec_label
            .and_then(|label| serde_json::from_str::<SandboxSpec>(label).ok())
            .filter(|spec| spec.instance_id() == name);
        Self {
            name,
            spec,
            running,
        }
    }
}

/// The [`SPEC_LABEL`] value that records `spec`.
pub(crate) fn spec_label(spec: &SandboxSpec) -> Result<String> {
    serde_json::to_string(spec)
        .map_err(|error| WorkerError::InvalidSpec(format!("record sandbox specification: {error}")))
}

/// A process-wide sandbox runtime.
pub trait SandboxBackend: Send + Sync {
    fn runtime(&self) -> SandboxRuntime;
    /// A handle to the worker-owned sandbox of that name; it need not exist.
    fn attach(&self, name: &InstanceId) -> Result<Box<dyn SandboxInstance>>;
    /// Every sandbox carrying [`MANAGED_LABEL`], from the engine's own record,
    /// in one engine call.
    fn list(&self) -> Result<Vec<ListedSandbox>>;
}

/// A stable-name handle to one sandbox.
pub trait SandboxInstance: Send {
    /// True only when this exact worker-owned sandbox is running.
    fn try_connect_existing(&self) -> bool;

    /// Fail closed if the existing sandbox was created from another
    /// specification.
    fn validate_reuse(&self, spec: &SandboxSpec) -> Result<()>;

    /// Create the sandbox from `spec`, recording `spec` on it, start it, and
    /// verify that it is ready. A stopped sandbox of the same name is removed
    /// first: labs are disposable, so a sandbox never boots from an old disk.
    fn provision(&self, spec: &SandboxSpec) -> Result<()>;

    /// Re-establish any runtime-owned image resources of a running sandbox
    /// and verify readiness without running the workload a second time.
    fn reconnect(&self, spec: &SandboxSpec) -> Result<()>;

    fn stop(&self) -> Result<()>;

    /// Release image resources after confirmed termination. Idempotent.
    fn release_image(&self) -> Result<()> {
        Ok(())
    }

    /// Remove the sandbox and its writable state after confirmed
    /// termination. Idempotent: a missing sandbox is already removed.
    fn cleanup_storage(&self) -> Result<()>;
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
    use crate::{ImageRef, IsolationProfile, ResourceSpec, ServiceSpec};

    fn service_spec(host_port: Option<u16>) -> SandboxSpec {
        SandboxSpec {
            lab: crate::LabId {
                instance: uuid::Uuid::from_u128(1),
                incarnation: uuid::Uuid::from_u128(2),
            },
            runtime: SandboxRuntime::Podman,
            isolation: IsolationProfile::Standard,
            image: ImageRef::RootfsDir(PathBuf::from("/unused")),
            resources: ResourceSpec::default(),
            service: Some(ServiceSpec {
                guest_port: 31337,
                host_port,
            }),
        }
    }

    #[test]
    fn a_listed_sandbox_is_adoptable_only_with_its_own_recorded_spec() {
        let spec = service_spec(Some(40000));
        let label = spec_label(&spec).unwrap();
        let listed = ListedSandbox::new(spec.instance_id().as_str(), Some(&label), Some(true));
        assert_eq!(listed.spec.as_ref(), Some(&spec));
        // A label naming another sandbox, an unreadable one, or none at all
        // leaves the sandbox removable by name but never adoptable.
        assert_eq!(
            ListedSandbox::new("sandbox-other", Some(&label), None).spec,
            None
        );
        assert_eq!(
            ListedSandbox::new(spec.instance_id().as_str(), Some("digest"), None).spec,
            None
        );
        assert_eq!(
            ListedSandbox::new(spec.instance_id().as_str(), None, None).spec,
            None
        );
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
