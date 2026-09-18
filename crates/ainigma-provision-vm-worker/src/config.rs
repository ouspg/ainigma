use crate::error::{Result, WorkerError};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::time::Duration;

pub const DEFAULT_CPUS: u8 = 1;
pub const DEFAULT_MEMORY_MIB: u32 = 512;
pub const DEFAULT_STORAGE_GIB: u64 = 2;
pub const DEFAULT_OVERLAY_GIB: u64 = 2;
pub const DEFAULT_LIFETIME: Duration = Duration::from_secs(45 * 60);
/// Default for `VmSpec.warn_ahead` (how far before the effective deadline
/// the `LifetimeWarning` fires).
pub const DEFAULT_WARN_AHEAD: Duration = Duration::from_secs(5 * 60);
/// Default for `SupervisorConfig.max_lifetime` — the per-incarnation
/// extension cap (the worker's policy; the DB is authoritative for the
/// initial lifetime and the extension quantum).
pub const DEFAULT_MAX_LIFETIME: Duration = Duration::from_secs(2 * 60 * 60);
/// Start of the worker-owned loopback port range.
pub const PORT_RANGE_START: u16 = 40000;
/// Number of reserved loopback ports (>= 100 VMs).
pub const PORT_RANGE_SIZE: u16 = 100;

string_newtype!(
    InstanceId,
    r"The stable per-learner instance identity: names the VM, keys the fleet
registry, the stop guards, and the guest's persistent overlay/workload.
A newtype so it can never be confused with an [`AssignmentId`] or a
free-form string (the type captures the intent). Validation stays at the
fail-closed point (`VmSpec::validate` → smolvm's name check); the wrapper
itself does not validate (manifest/pgmq values are trusted producers)."
);

string_newtype!(
    AssignmentId,
    r"The label that groups VMs for assignment-wide teardown. A newtype so it
can never be confused with an [`InstanceId`] (they are distinct identities
that travel together in a [`VmSpec`])."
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

    pub(crate) fn to_smolvm(self) -> smolvm::agent::VmResources {
        smolvm::agent::VmResources {
            cpus: self.cpus,
            memory_mib: self.memory_mib,
            network: self.network,
            storage_gib: Some(self.storage_gib),
            overlay_gib: Some(self.overlay_gib),
            ..Default::default()
        }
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

/// Image inputs. OCI images are pulled and mounted by host Podman on the
/// per-VM start thread. The guest never receives registry credentials.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ImageRef {
    /// Fully qualified, immutable registry reference: registry/repo@sha256:….
    /// Podman retains shared layers; each VM owns a never-started container.
    Oci(String),
    /// A `docker save` / `podman save` tar archive (optionally gzipped).
    Tar(PathBuf),
    /// An already-unpacked root filesystem directory (used as-is, no extraction).
    RootfsDir(PathBuf),
}

/// A resolved, launchable local image. Produced host-side (no VM required):
/// a tar is content-hashed and staged into SmolVM's shared archive cache, an
/// unpacked directory is canonicalized and used in place; OCI uses an owned,
/// read-only Podman mount. The guest reads the
/// `packed_layers_dir` through a virtiofs mount and skips any network pull.
#[derive(Debug, Clone)]
pub struct ResolvedImage {
    /// The reference to pass to pull/run (`local:<hash>` / `local-dir:<path>`).
    pub reference: String,
    /// Host directory mounted into the guest via virtiofs (packed layers).
    pub packed_layers_dir: PathBuf,
    /// Image defaults from Podman inspect. Local archives retain SmolVM's
    /// existing metadata resolution when this is absent.
    pub launch: Option<crate::image::ImageLaunch>,
}

impl ImageRef {
    /// Validate a pinned OCI reference or a non-empty local path. Local
    /// existence and OCI availability are checked during image preparation.
    pub fn validate(&self) -> Result<()> {
        match self {
            ImageRef::Oci(reference) => crate::image::validate_oci_reference(reference),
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

    /// Resolve to a launchable local image. For a tar this stages the archive
    /// into SmolVM's content-addressed cache (identical inputs dedupe and
    /// re-runs skip staging); for a directory it canonicalizes and uses it in
    /// place. OCI needs instance-owned preparation via the VM backend and
    /// cannot be resolved with this local-source helper.
    pub fn resolve(&self) -> Result<ResolvedImage> {
        use smolvm::data::image_source::{
            ArchiveInput, ImageSource, ResolvedImage as SmolResolved, resolve as smol_resolve,
        };
        let source = match self {
            ImageRef::Oci(_) => {
                return Err(WorkerError::Image(
                    "OCI sources require an instance-owned Podman mount; use VM start".into(),
                ));
            }
            ImageRef::Tar(path) => ImageSource::Archive(ArchiveInput::File(path.clone())),
            ImageRef::RootfsDir(path) => ImageSource::Directory(path.clone()),
        };
        match smol_resolve(source)? {
            SmolResolved::Local {
                reference,
                packed_layers_dir,
            } => Ok(ResolvedImage {
                reference,
                packed_layers_dir,
                launch: None,
            }),
            // Unreachable from our two variants; guard against a smolvm change.
            SmolResolved::Registry(_) => Err(WorkerError::InvalidSpec(
                "local image resolution unexpectedly returned a registry reference".to_string(),
            )),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VmSpec {
    /// Stable per-learner instance identity; names the VM and keys the fleet.
    pub instance_id: InstanceId,
    /// Label that groups VMs for assignment-wide teardown.
    pub assignment_id: AssignmentId,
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

impl VmSpec {
    pub fn validate(&self) -> Result<()> {
        smolvm::data::validate_vm_name(self.instance_id.as_str(), "instance_id")
            .map_err(WorkerError::InvalidSpec)?;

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

    /// The loopback port mapping for the declared service, if any. Present only
    /// when a service is declared *and* a host port is set (both are required by
    /// validation). Auto-allocation of the host port arrives with the
    /// `PortAllocator` (Phase 3.1); until then the caller supplies it.
    pub fn port_mapping(&self) -> Option<smolvm::agent::PortMapping> {
        let service = self.service.as_ref()?;
        let host = service.host_port?;
        Some(smolvm::agent::PortMapping {
            host,
            guest: service.guest_port,
        })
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

    fn spec() -> VmSpec {
        VmSpec {
            instance_id: InstanceId::from("alpine-demo"),
            assignment_id: AssignmentId::from("demo-assignment"),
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

    static TEMP_COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

    fn temp_counter() -> u64 {
        TEMP_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    }

    #[test]
    fn image_ref_rootfs_dir_resolves_to_local_reference() {
        let dir = std::env::temp_dir().join(format!(
            "ainigma-rootfs-test-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        std::fs::create_dir_all(&dir).expect("create temp rootfs dir");
        let image = ImageRef::RootfsDir(dir.clone());
        let resolved = image.resolve().expect("dir should resolve");
        assert!(
            resolved.reference.starts_with("local-dir:"),
            "reference: {}",
            resolved.reference
        );
        assert_eq!(resolved.packed_layers_dir, dir.canonicalize().unwrap());
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn image_ref_tar_missing_file_fails_resolve() {
        let image = ImageRef::Tar(PathBuf::from("/nonexistent-ainigma-image.tar"));
        image
            .resolve()
            .expect_err("missing tar must fail to resolve");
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

    #[test]
    fn port_mapping_derived_from_service() {
        let mut value = spec();
        assert!(value.port_mapping().is_none(), "no service => no mapping");
        value.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: Some(PORT_RANGE_START),
        });
        let mapping = value.port_mapping().expect("mapping should be present");
        assert_eq!(mapping.host, PORT_RANGE_START);
        assert_eq!(mapping.guest, 31337);
    }
}
