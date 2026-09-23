use crate::error::{Result, WorkerError};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::str::FromStr;
use std::time::Duration;

pub const DEFAULT_CPUS: u8 = 1;
pub const DEFAULT_MEMORY_MIB: u32 = 512;
pub const DEFAULT_STORAGE_GIB: u64 = 2;
pub const DEFAULT_OVERLAY_GIB: u64 = 2;
pub const DEFAULT_LIFETIME: Duration = Duration::from_secs(45 * 60);
/// Default for `SandboxSpec.warn_ahead` (how far before the effective deadline
/// the `LifetimeWarning` fires).
pub const DEFAULT_WARN_AHEAD: Duration = Duration::from_secs(5 * 60);
/// Default for `SupervisorConfig.max_lifetime` — the per-incarnation
/// extension cap (the worker's policy; the DB is authoritative for the
/// initial lifetime and the extension quantum).
pub const DEFAULT_MAX_LIFETIME: Duration = Duration::from_secs(2 * 60 * 60);
/// Start of the worker-owned loopback port range.
pub const PORT_RANGE_START: u16 = 40000;
/// Number of reserved loopback ports (>= 100 sandboxes).
pub const PORT_RANGE_SIZE: u16 = 100;

/// Host runtime selected for an entire worker process. A manifest records the
/// runtime in every specification so a worker can never reinterpret an
/// existing sandbox using a different backend after reconfiguration.
///
/// `podman` is the default and is always available. The VM runtime exists only
/// with the `smolvm` feature: a build without it refuses to decode a manifest or
/// configuration naming `smolvm` instead of serving it with another isolation model.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum SandboxRuntime {
    #[cfg(feature = "smolvm")]
    SmolVm,
    #[default]
    Podman,
}

impl FromStr for SandboxRuntime {
    type Err = WorkerError;

    fn from_str(value: &str) -> Result<Self> {
        match value {
            #[cfg(feature = "smolvm")]
            "smolvm" => Ok(Self::SmolVm),
            #[cfg(not(feature = "smolvm"))]
            "smolvm" => Err(WorkerError::InvalidSpec(
                "the 'smolvm' runtime is not compiled into this build; rebuild with the `smolvm` feature or select the 'podman' runtime"
                    .to_string(),
            )),
            "podman" => Ok(Self::Podman),
            _ => Err(WorkerError::InvalidSpec(format!(
                "sandbox runtime must be 'smolvm' or 'podman' (got {value:?})"
            ))),
        }
    }
}

/// A reviewed, closed set of isolation policies. Profiles are selected by
/// trusted worker configuration, never by learner input or arbitrary OCI
/// metadata.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum IsolationProfile {
    /// Strong default. Podman additionally sets `no-new-privileges`.
    #[default]
    Standard,
    /// Shellcode exercises whose intended path executes a setuid binary.
    /// This omits only `no-new-privileges`; all other containment remains.
    SetuidExercise,
}

impl FromStr for IsolationProfile {
    type Err = WorkerError;

    fn from_str(value: &str) -> Result<Self> {
        match value {
            "standard" => Ok(Self::Standard),
            "setuid-exercise" => Ok(Self::SetuidExercise),
            _ => Err(WorkerError::InvalidSpec(format!(
                "isolation profile must be 'standard' or 'setuid-exercise' (got {value:?})"
            ))),
        }
    }
}

string_newtype!(
    InstanceId,
    r"The stable per-learner instance identity: names the sandbox, keys the fleet
registry, the stop guards, and the sandbox's persistent overlay/workload.
A newtype so it can never be confused with an [`AssignmentId`] or a
free-form string (the type captures the intent). Validation stays at the
fail-closed point ([`SandboxSpec::validate`]); the wrapper
itself does not validate (manifest/pgmq values are trusted producers)."
);

string_newtype!(
    AssignmentId,
    r"The label that groups sandboxes for assignment-wide teardown. A newtype so it
can never be confused with an [`InstanceId`] (they are distinct identities
that travel together in a [`SandboxSpec`])."
);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ResourceSpec {
    pub cpus: u8,
    pub memory_mib: u32,
    pub network: bool,
    pub storage_gib: u64,
    pub overlay_gib: u64,
}

impl Default for ResourceSpec {
    fn default() -> Self {
        Self {
            cpus: DEFAULT_CPUS,
            memory_mib: DEFAULT_MEMORY_MIB,
            network: false,
            storage_gib: DEFAULT_STORAGE_GIB,
            overlay_gib: DEFAULT_OVERLAY_GIB,
        }
    }
}

impl ResourceSpec {
    pub fn validate(&self) -> Result<()> {
        if !(1..=16).contains(&self.cpus) {
            return Err(WorkerError::InvalidSpec(format!(
                "cpus must be between 1 and 16 (got {})",
                self.cpus
            )));
        }
        if !(64..=65_536).contains(&self.memory_mib) {
            return Err(WorkerError::InvalidSpec(format!(
                "memory_mib must be between 64 and 65536 (got {})",
                self.memory_mib
            )));
        }
        if self.storage_gib == 0 {
            return Err(WorkerError::InvalidSpec(
                "storage_gib must be greater than zero".to_string(),
            ));
        }
        if self.overlay_gib == 0 {
            return Err(WorkerError::InvalidSpec(
                "overlay_gib must be greater than zero".to_string(),
            ));
        }
        Ok(())
    }
}

/// A guest TCP service mapped to a worker-owned loopback host port.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServiceSpec {
    /// Port the guest's service listens on.
    pub guest_port: u16,
    /// Host loopback port allocated from the worker-owned range.
    pub host_port: Option<u16>,
}

/// Runtime-neutral image inputs. Backends resolve these without giving a
/// learner workload registry credentials.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ImageRef {
    /// Fully qualified, immutable registry reference: registry/repo@sha256:….
    /// Backends retain shared layers without exposing registry credentials.
    Oci(String),
    /// An immutable image ID already present in the worker's local Podman
    /// store. This is never pulled from a registry.
    Local(String),
    /// A `docker save` / `podman save` tar archive (optionally gzipped).
    Tar(PathBuf),
    /// An already-unpacked root filesystem directory (used as-is, no extraction).
    RootfsDir(PathBuf),
}

impl ImageRef {
    /// Validate a pinned OCI reference, local Podman image ID, or non-empty
    /// local path. Local existence and OCI availability are checked during
    /// image preparation.
    pub fn validate(&self) -> Result<()> {
        match self {
            ImageRef::Oci(reference) => crate::image::validate_oci_reference(reference),
            ImageRef::Local(reference) => crate::image::validate_local_image_id(reference),
            ImageRef::Tar(path) | ImageRef::RootfsDir(path) => {
                if path.as_os_str().is_empty() {
                    return Err(WorkerError::InvalidSpec(
                        "image path must not be empty".to_string(),
                    ));
                }
                Ok(())
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SandboxSpec {
    /// Stable per-learner instance identity; names the sandbox and keys the fleet.
    pub instance_id: InstanceId,
    /// Label that groups sandboxes for assignment-wide teardown.
    pub assignment_id: AssignmentId,
    /// Runtime chosen by trusted worker configuration and persisted for safe
    /// recovery. Old manifests default to SmolVM.
    #[serde(default)]
    pub runtime: SandboxRuntime,
    /// Reviewed runtime policy; never learner-controlled.
    #[serde(default)]
    pub isolation: IsolationProfile,
    pub image: ImageRef,
    pub resources: ResourceSpec,
    /// Optional guest TCP service (loopback-mapped). `None` when no guest
    /// service is declared.
    pub service: Option<ServiceSpec>,
    #[serde(with = "duration_seconds")]
    pub lifetime: Duration,
    /// How far before the effective deadline the `LifetimeWarning` fires
    /// (the DB's per-student policy; default 5 min).
    #[serde(with = "duration_seconds", default = "default_warn_ahead")]
    pub warn_ahead: Duration,
}

fn default_warn_ahead() -> Duration {
    DEFAULT_WARN_AHEAD
}

impl SandboxSpec {
    pub fn validate(&self) -> Result<()> {
        validate_instance_id(self.instance_id.as_str())?;

        if self.assignment_id.as_str().trim().is_empty() {
            return Err(WorkerError::InvalidSpec(
                "assignment_id must not be empty".to_string(),
            ));
        }

        self.image.validate()?;

        self.resources.validate()?;
        self.validate_service()?;

        if self.lifetime.is_zero() {
            return Err(WorkerError::InvalidSpec(
                "lifetime must be at least one second".to_string(),
            ));
        }
        // The extension cap is worker config, not spec policy:
        // `spec.lifetime <= config.max_lifetime` is checked at `start()`.

        Ok(())
    }

    fn validate_service(&self) -> Result<()> {
        let Some(service) = &self.service else {
            return Ok(());
        };
        if service.guest_port == 0 {
            return Err(WorkerError::InvalidSpec(
                "service.guest_port must be non-zero".to_string(),
            ));
        }
        // A `None` host port is valid: the supervisor's `PortAllocator`
        // allocates one from the reserved range. An explicit port must be in
        // the reserved range.
        if let Some(host_port) = service.host_port
            && !is_in_port_range(host_port)
        {
            return Err(WorkerError::InvalidSpec(format!(
                "service.host_port {} is outside the reserved range {}-{}",
                host_port,
                PORT_RANGE_START,
                PORT_RANGE_START.saturating_add(PORT_RANGE_SIZE - 1)
            )));
        }
        Ok(())
    }
}

fn validate_instance_id(value: &str) -> Result<()> {
    if value.is_empty()
        || value.len() > 63
        || !value.as_bytes()[0].is_ascii_alphanumeric()
        || !value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"_.-".contains(&byte))
    {
        return Err(WorkerError::InvalidSpec(
            "instance_id must be 1-63 ASCII letters, digits, '.', '_' or '-', beginning with a letter or digit"
                .into(),
        ));
    }
    Ok(())
}

/// Whether a host port is within the worker-owned reserved range.
pub fn is_in_port_range(port: u16) -> bool {
    (PORT_RANGE_START..PORT_RANGE_START.saturating_add(PORT_RANGE_SIZE)).contains(&port)
}

pub mod duration_seconds {
    use serde::{Deserialize, Deserializer, Serializer};
    use std::time::Duration;

    pub fn serialize<S>(duration: &Duration, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_u64(duration.as_secs())
    }

    pub fn deserialize<'de, D>(deserializer: D) -> Result<Duration, D::Error>
    where
        D: Deserializer<'de>,
    {
        let seconds = u64::deserialize(deserializer)?;
        Ok(Duration::from_secs(seconds))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spec() -> SandboxSpec {
        SandboxSpec {
            instance_id: InstanceId::from("alpine-demo"),
            assignment_id: AssignmentId::from("demo-assignment"),
            runtime: SandboxRuntime::default(),
            isolation: IsolationProfile::Standard,
            image: ImageRef::Tar(PathBuf::from("/tmp/image.tar")),
            resources: ResourceSpec::default(),
            service: None,
            lifetime: DEFAULT_LIFETIME,
            warn_ahead: DEFAULT_WARN_AHEAD,
        }
    }

    #[test]
    fn default_resource_shape_is_small_for_a_local_demo() {
        assert_eq!(ResourceSpec::default().cpus, 1);
        assert_eq!(ResourceSpec::default().memory_mib, 512);
        assert!(!ResourceSpec::default().network);
    }

    #[test]
    fn legacy_specs_take_the_default_runtime_and_profile() {
        let mut value = serde_json::to_value(spec()).expect("serialize");
        let object = value.as_object_mut().expect("spec object");
        object.remove("runtime");
        object.remove("isolation");
        let decoded: SandboxSpec = serde_json::from_value(value).expect("legacy spec");
        assert_eq!(decoded.runtime, SandboxRuntime::default());
        assert_eq!(decoded.isolation, IsolationProfile::Standard);
    }

    /// A build without the VM runtime must reject a specification that names it
    /// rather than decode it as another runtime.
    #[cfg(not(feature = "smolvm"))]
    #[test]
    fn a_build_without_smolvm_rejects_a_vm_specification() {
        let mut value = serde_json::to_value(spec()).expect("serialize");
        value
            .as_object_mut()
            .expect("spec object")
            .insert("runtime".into(), "smolvm".into());
        assert!(serde_json::from_value::<SandboxSpec>(value).is_err());
    }

    #[test]
    fn runtime_and_profile_names_are_closed_sets() {
        assert_eq!(
            "podman".parse::<SandboxRuntime>().unwrap(),
            SandboxRuntime::Podman
        );
        #[cfg(feature = "smolvm")]
        assert_eq!(
            "smolvm".parse::<SandboxRuntime>().unwrap(),
            SandboxRuntime::SmolVm
        );
        #[cfg(not(feature = "smolvm"))]
        assert!(
            "smolvm".parse::<SandboxRuntime>().is_err(),
            "a build without the smolvm feature must refuse the runtime"
        );
        assert_eq!(
            "setuid-exercise".parse::<IsolationProfile>().unwrap(),
            IsolationProfile::SetuidExercise
        );
        assert!("docker".parse::<SandboxRuntime>().is_err());
        assert!("custom".parse::<IsolationProfile>().is_err());
    }

    #[test]
    fn local_image_does_not_require_network() {
        // Registry pull is gone: a local image needs no outbound network, and a
        // declared service's loopback mapping is provided by the port mapping
        // (virtio-net), not by `network`.
        let mut value = spec();
        value.resources.network = false;
        value
            .validate()
            .expect("a local image must not require network");
    }

    #[test]
    fn mandatory_assignment_id_is_required() {
        let mut value = spec();
        value.assignment_id = AssignmentId::from("   ");
        let error = value
            .validate()
            .expect_err("empty assignment_id must be rejected");
        assert!(error.to_string().contains("assignment_id"));
    }

    #[test]
    fn mandatory_instance_id_is_required() {
        let mut value = spec();
        value.instance_id = InstanceId::from("");
        let error = value
            .validate()
            .expect_err("empty instance_id must be rejected");
        assert!(error.to_string().contains("instance_id"));
    }

    #[test]
    fn service_rejects_zero_guest_port() {
        let mut value = spec();
        value.service = Some(ServiceSpec {
            guest_port: 0,
            host_port: None,
        });
        let error = value
            .validate()
            .expect_err("zero guest port must be rejected");
        assert!(error.to_string().contains("guest_port"));
    }

    #[test]
    fn service_rejects_host_port_outside_range() {
        let mut value = spec();
        value.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: Some(9999),
        });
        let error = value
            .validate()
            .expect_err("out-of-range host port must be rejected");
        assert!(error.to_string().contains("reserved range"));
    }

    #[test]
    fn service_accepts_host_port_in_range() {
        let mut value = spec();
        value.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: Some(PORT_RANGE_START),
        });
        value
            .validate()
            .expect("in-range host port should be accepted");
    }

    #[test]
    fn port_range_boundaries() {
        assert!(is_in_port_range(PORT_RANGE_START));
        assert!(is_in_port_range(PORT_RANGE_START + PORT_RANGE_SIZE - 1));
        assert!(!is_in_port_range(PORT_RANGE_START - 1));
        assert!(!is_in_port_range(PORT_RANGE_START + PORT_RANGE_SIZE));
    }

    #[test]
    fn image_ref_tar_validates() {
        let image = ImageRef::Tar(PathBuf::from("/tmp/image.tar"));
        image.validate().expect("tar path should be valid");
    }

    #[test]
    fn image_ref_rootfs_dir_validates() {
        let image = ImageRef::RootfsDir(PathBuf::from("/tmp/rootfs"));
        image.validate().expect("rootfs dir path should be valid");
    }

    #[test]
    fn image_ref_rejects_empty_path() {
        let image = ImageRef::Tar(PathBuf::new());
        let error = image.validate().expect_err("empty path must be rejected");
        assert!(error.to_string().contains("image path"));
    }

    #[test]
    fn service_accepts_missing_host_port_for_allocation() {
        // A `None` host port means "the supervisor allocates it" (Phase 3.1);
        // only an explicit out-of-range port is rejected at spec level.
        let mut value = spec();
        value.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: None,
        });
        value
            .validate()
            .expect("a missing host port is allocated by the supervisor");
    }
}
