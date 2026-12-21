use crate::error::{Result, WorkerError};
use ainigma_task_service::Readiness;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::str::FromStr;
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use uuid::Uuid;

pub const DEFAULT_CPUS: u8 = 1;
pub const DEFAULT_MEMORY_MIB: u32 = 512;
pub const DEFAULT_STORAGE_GIB: u64 = 2;
pub const DEFAULT_OVERLAY_GIB: u64 = 2;
/// Start of the worker-owned loopback port range.
pub const PORT_RANGE_START: u16 = 40000;
/// Number of reserved loopback ports (>= 100 sandboxes).
pub const PORT_RANGE_SIZE: u16 = 100;

/// Host runtime selected for an entire worker process. Every sandbox records
/// its runtime, so a worker never reinterprets one with a different backend
/// after reconfiguration.
///
/// `podman` is the default and is always available. The VM runtime exists only
/// with the `smolvm` feature: a build without it refuses a configuration or a
/// sandbox naming `smolvm` instead of serving it with another isolation model.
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
/// trusted worker configuration, never by participant input or arbitrary OCI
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
    /// Assigned by a fenced range delivery. Only the public deadline enters
    /// engine state. Generation images already contain their private inputs.
    /// The historical name is part of the engine label, independent of the probe.
    RangeHttp { deadline_epoch: u64 },
}

impl IsolationProfile {
    /// Also used when routing an adopted sandbox. A stale engine record
    /// cannot extend the absolute deadline supplied by the database.
    pub(crate) fn remaining(self) -> Result<Option<Duration>> {
        let Self::RangeHttp { deadline_epoch } = self else {
            return Ok(None);
        };
        let remaining = UNIX_EPOCH
            .checked_add(Duration::from_secs(deadline_epoch))
            .and_then(|deadline| deadline.duration_since(SystemTime::now()).ok())
            .filter(|duration| !duration.is_zero())
            .ok_or_else(|| WorkerError::InvalidSpec("range deadline expired".into()))?;
        Ok(Some(remaining))
    }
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

/// The engine-side name of one sandbox: its machine or container name. A
/// worker's own sandboxes always take it from their lab
/// ([`InstanceId::for_lab`]), so a name and a lab never disagree; other names
/// come only from the engine's list.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct InstanceId(String);

impl std::fmt::Display for InstanceId {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl From<&str> for InstanceId {
    fn from(value: &str) -> Self {
        Self(value.to_string())
    }
}

impl From<String> for InstanceId {
    fn from(value: String) -> Self {
        Self(value)
    }
}

impl InstanceId {
    /// The sandbox name of a database lab instance.
    pub fn for_lab(instance: Uuid) -> Self {
        Self(format!("sandbox-{}", instance.simple()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// The database lab a sandbox serves: the lab instance and the incarnation
/// of that instance. It is recorded on the sandbox itself, so a restarted
/// worker knows which lab each of its sandboxes belongs to.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct LabId {
    pub instance: Uuid,
    pub incarnation: Uuid,
}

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
#[serde(deny_unknown_fields)]
pub struct ServiceSpec {
    /// Port the guest's service listens on.
    pub guest_port: u16,
    /// Host loopback port allocated from the worker-owned range.
    pub host_port: Option<u16>,
    /// Checked on both initial launch and reconnect.
    pub readiness: Readiness,
}

impl ServiceSpec {
    /// Host-port allocation is optional only before the supervisor admits a launch.
    pub(crate) fn allocated_port(&self) -> Result<u16> {
        self.host_port.ok_or_else(|| {
            WorkerError::InvalidSpec("service requires an allocated host port".into())
        })
    }

    /// Defaults for releases and engine labels predating service declarations.
    pub(crate) fn legacy(isolation: IsolationProfile, teaching_port: u16) -> Self {
        let (guest_port, readiness) = match isolation {
            IsolationProfile::RangeHttp { .. } => (8080, Readiness::legacy_http()),
            IsolationProfile::Standard | IsolationProfile::SetuidExercise => {
                (teaching_port, Readiness::Tcp {})
            }
        };
        Self {
            guest_port,
            host_port: None,
            readiness,
        }
    }
}

/// Runtime-neutral image inputs. Backends resolve these without giving a
/// participant workload registry credentials.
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

/// Everything that defines one sandbox. A backend records it on the sandbox
/// when creating it, so the engine's own list is the complete local record.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SandboxSpec {
    pub lab: LabId,
    /// Runtime chosen by trusted worker configuration.
    pub runtime: SandboxRuntime,
    /// Reviewed runtime policy; never participant-controlled.
    pub isolation: IsolationProfile,
    pub image: ImageRef,
    pub resources: ResourceSpec,
    /// Optional guest TCP service (loopback-mapped). `None` when no guest
    /// service is declared.
    pub service: Option<ServiceSpec>,
}

impl SandboxSpec {
    /// The sandbox's engine-side name.
    pub fn instance_id(&self) -> InstanceId {
        InstanceId::for_lab(self.lab.instance)
    }

    /// The allocated loopback host port, if a service is declared.
    pub fn host_port(&self) -> Option<u16> {
        self.service.as_ref().and_then(|service| service.host_port)
    }

    pub fn validate(&self) -> Result<()> {
        self.image.validate()?;
        self.resources.validate()?;
        self.isolation.remaining()?;
        if matches!(self.isolation, IsolationProfile::RangeHttp { .. })
            && (self.runtime != SandboxRuntime::Podman
                || !matches!(self.image, ImageRef::Local(_))
                || !crate::sandbox::allowed_range_resources(self.resources)
                || self.service.is_none())
        {
            return Err(WorkerError::InvalidSpec(
                "unsupported range sandbox profile".into(),
            ));
        }
        self.validate_service()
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

/// Whether a host port is within the worker-owned reserved range.
pub fn is_in_port_range(port: u16) -> bool {
    (PORT_RANGE_START..PORT_RANGE_START.saturating_add(PORT_RANGE_SIZE)).contains(&port)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spec() -> SandboxSpec {
        SandboxSpec {
            lab: LabId {
                instance: Uuid::from_u128(1),
                incarnation: Uuid::from_u128(2),
            },
            runtime: SandboxRuntime::default(),
            isolation: IsolationProfile::Standard,
            image: ImageRef::Tar(PathBuf::from("/tmp/image.tar")),
            resources: ResourceSpec::default(),
            service: None,
        }
    }

    #[test]
    fn default_resource_shape_is_small_for_a_local_demo() {
        assert_eq!(ResourceSpec::default().cpus, 1);
        assert_eq!(ResourceSpec::default().memory_mib, 512);
        assert!(!ResourceSpec::default().network);
    }

    #[test]
    fn the_sandbox_name_derives_from_its_lab() {
        let instance = Uuid::from_u128(0xabc);
        let mut value = spec();
        value.lab.instance = instance;
        assert_eq!(value.instance_id(), InstanceId::for_lab(instance));
        assert_eq!(
            value.instance_id().as_str(),
            format!("sandbox-{}", instance.simple())
        );
    }

    #[test]
    fn a_spec_round_trips_through_its_recorded_form() {
        let mut value = spec();
        value.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: Some(PORT_RANGE_START),
            readiness: Readiness::Ssh {},
        });
        let recorded = serde_json::to_string(&value).expect("serialize");
        assert_eq!(
            serde_json::from_str::<SandboxSpec>(&recorded).expect("decode"),
            value
        );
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
        // A declared service's loopback mapping is provided by the port
        // mapping, not by `network`.
        let mut value = spec();
        value.resources.network = false;
        value
            .validate()
            .expect("a local image must not require network");
    }

    #[test]
    fn service_rejects_zero_guest_port() {
        let mut value = spec();
        value.service = Some(ServiceSpec {
            guest_port: 0,
            host_port: None,
            readiness: Readiness::Tcp {},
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
            readiness: Readiness::Tcp {},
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
            readiness: Readiness::Tcp {},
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
        // A `None` host port means "the supervisor allocates it"; only an
        // explicit out-of-range port is rejected at spec level.
        let mut value = spec();
        value.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: None,
            readiness: Readiness::Tcp {},
        });
        value
            .validate()
            .expect("a missing host port is allocated by the supervisor");
    }
}
