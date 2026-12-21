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
mod readiness;
#[cfg(feature = "smolvm")]
pub mod smolvm;

use crate::{InstanceId, Result, SandboxRuntime, SandboxSpec, ServiceSpec, WorkerError};
use readiness::wait_for_loopback_service;
use std::path::PathBuf;
use std::sync::{Arc, LazyLock};
use std::time::Duration;

/// Subset of the deployment policy relevant to both sandbox engines.
struct SandboxPolicy {
    range_cpus: u8,
    range_memory_mib: u32,
    tmp_mib: u32,
    run_mib: u32,
    pids: u32,
    nofile: u32,
    ready: Duration,
    probe: Duration,
    create: Duration,
    command: Duration,
    image: Duration,
}

static POLICY: LazyLock<SandboxPolicy> = LazyLock::new(|| {
    use std::num::NonZeroU32;

    #[derive(serde::Deserialize)]
    struct Policy {
        sandbox_cpus: std::num::NonZeroU8,
        sandbox_memory_mib: NonZeroU32,
        sandbox_tmp_mib: NonZeroU32,
        sandbox_run_mib: NonZeroU32,
        sandbox_pids: NonZeroU32,
        sandbox_nofile: NonZeroU32,
        sandbox_ready_seconds: NonZeroU32,
        sandbox_probe_ms: NonZeroU32,
        sandbox_create_seconds: NonZeroU32,
        sandbox_command_seconds: NonZeroU32,
        sandbox_image_seconds: NonZeroU32,
    }

    let p: Policy = serde_json::from_str(include_str!(
        "../../../../cyber-range/client/src/execution-policy.json"
    ))
    .expect("valid sandbox execution policy");
    SandboxPolicy {
        range_cpus: p.sandbox_cpus.get(),
        range_memory_mib: p.sandbox_memory_mib.get(),
        tmp_mib: p.sandbox_tmp_mib.get(),
        run_mib: p.sandbox_run_mib.get(),
        pids: p.sandbox_pids.get(),
        nofile: p.sandbox_nofile.get(),
        ready: Duration::from_secs(p.sandbox_ready_seconds.get().into()),
        probe: Duration::from_millis(p.sandbox_probe_ms.get().into()),
        create: Duration::from_secs(p.sandbox_create_seconds.get().into()),
        command: Duration::from_secs(p.sandbox_command_seconds.get().into()),
        image: Duration::from_secs(p.sandbox_image_seconds.get().into()),
    }
});

pub(crate) fn allowed_range_resources(resources: crate::ResourceSpec) -> bool {
    let profile = crate::ResourceSpec {
        cpus: resources.cpus,
        memory_mib: resources.memory_mib,
        ..crate::ResourceSpec::default()
    };
    resources == profile
        && resources.cpus <= POLICY.range_cpus
        && resources.memory_mib <= POLICY.range_memory_mib
}

pub use podman::PodmanBackend;
#[cfg(feature = "smolvm")]
pub use smolvm::SmolVmBackend;

// Only the Podman-only infra/dev build can use the development socket.
// Builds that include SmolVM (including --all-features) stay local.
const DEV_PODMAN: bool = cfg!(all(feature = "dev-podman", not(feature = "smolvm")));

/// Keep development inventory separate even when the host runs both workers.
pub(crate) const MANAGED_LABEL: (&str, &str) = (
    "io.ainigma.sandbox.managed",
    if DEV_PODMAN { "dev-v1" } else { "v1" },
);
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
            .and_then(parse_spec_label)
            .filter(|spec| spec.instance_id() == name);
        Self {
            name,
            spec,
            running,
        }
    }
}

/// Both engines store the same JSON. Older labels have no readiness field.
/// Restore their original policy before comparing immutable specifications.
fn parse_spec_label(label: &str) -> Option<SandboxSpec> {
    if let Ok(spec) = serde_json::from_str(label) {
        return Some(spec);
    }
    let mut old: serde_json::Value = serde_json::from_str(label).ok()?;
    let isolation = serde_json::from_value(old["isolation"].clone()).ok()?;
    let service = old.get_mut("service")?.as_object_mut()?;
    if service.contains_key("readiness") {
        return None;
    }
    let guest_port = serde_json::from_value(service.get("guest_port")?.clone()).ok()?;
    let legacy = ServiceSpec::legacy(isolation, guest_port);
    if legacy.guest_port != guest_port {
        return None;
    }
    service.insert(
        "readiness".into(),
        serde_json::to_value(legacy.readiness).ok()?,
    );
    serde_json::from_value(old).ok()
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{ImageRef, IsolationProfile, ResourceSpec};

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
                readiness: Default::default(),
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

    #[test]
    fn old_labels_restore_their_original_probe_and_never_mask_invalid_readiness() {
        use ainigma_task_service::Readiness;

        for (profile, port, expected) in [
            (IsolationProfile::Standard, 31337, Readiness::Tcp {}),
            (IsolationProfile::SetuidExercise, 31337, Readiness::Tcp {}),
            (
                IsolationProfile::RangeHttp {
                    deadline_epoch: 4_000_000_000,
                },
                8080,
                Readiness::legacy_http(),
            ),
        ] {
            let mut spec = service_spec(Some(40000));
            spec.isolation = profile;
            let service = spec.service.as_mut().unwrap();
            service.guest_port = port;
            service.readiness = expected;
            let mut label = serde_json::to_value(&spec).unwrap();
            label["service"]
                .as_object_mut()
                .unwrap()
                .remove("readiness");
            let listed = |label: &serde_json::Value| {
                ListedSandbox::new(
                    spec.instance_id().as_str(),
                    Some(&label.to_string()),
                    Some(true),
                )
                .spec
            };
            assert_eq!(listed(&label).as_ref(), Some(&spec));
            if matches!(profile, IsolationProfile::RangeHttp { .. }) {
                label["service"]["guest_port"] = 8081.into();
                assert!(listed(&label).is_none());
                label["service"]["guest_port"] = port.into();
            }
            label["service"]["readiness"] = serde_json::Value::Null;
            assert!(listed(&label).is_none());
            label["service"]["readiness"] = serde_json::json!({"type":"ssh","key":"private"});
            assert!(listed(&label).is_none());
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
}
