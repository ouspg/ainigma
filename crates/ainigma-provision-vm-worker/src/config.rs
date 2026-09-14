use crate::error::{Result, WorkerError};
use serde::{Deserialize, Serialize};
use std::path::{Component, Path, PathBuf};
use std::time::Duration;

pub const DEFAULT_CPUS: u8 = 1;
pub const DEFAULT_MEMORY_MIB: u32 = 512;
pub const DEFAULT_STORAGE_GIB: u64 = 2;
pub const DEFAULT_OVERLAY_GIB: u64 = 2;
pub const MAX_ACTIVE_SHELL_SESSIONS_PER_VM: usize = 1;
pub const DEFAULT_LIFETIME: Duration = Duration::from_secs(45 * 60);
pub const MAX_LIFETIME: Duration = Duration::from_secs(2 * 60 * 60);
// Keep this component short: macOS gives processes a relatively long
// per-user temporary-directory prefix, and Unix socket paths are bounded.
const SOCKET_ROOT_NAME: &str = "ainigma-vm";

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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ShellServiceSpec {
    pub host_socket: PathBuf,
    pub shell_path: PathBuf,
    pub tty: bool,
}

impl Default for ShellServiceSpec {
    fn default() -> Self {
        Self {
            host_socket: PathBuf::new(),
            shell_path: PathBuf::from("/bin/sh"),
            tty: false,
        }
    }
}

impl ShellServiceSpec {
    pub fn validate(&self) -> Result<()> {
        validate_socket_path(&self.host_socket, "host_socket")?;
        validate_socket_path(&self.shell_path, "shell_path")?;
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VmSpec {
    pub name: String,
    pub image: String,
    pub resources: ResourceSpec,
    pub shell_service: ShellServiceSpec,
    #[serde(with = "duration_seconds")]
    pub lifetime: Duration,
}

impl VmSpec {
    pub fn validate(&self) -> Result<()> {
        smolvm::data::validate_vm_name(&self.name, "VM name").map_err(WorkerError::InvalidSpec)?;

        if self.image.trim().is_empty() {
            return Err(WorkerError::InvalidSpec(
                "image must not be empty".to_string(),
            ));
        }
        if self.image.chars().any(char::is_whitespace) {
            return Err(WorkerError::InvalidSpec(
                "image must not contain whitespace".to_string(),
            ));
        }

        self.resources.validate()?;
        self.shell_service.validate()?;
        validate_managed_socket_path(&self.name, &self.shell_service.host_socket)?;

        if self.lifetime.is_zero() || self.lifetime > MAX_LIFETIME {
            return Err(WorkerError::InvalidSpec(format!(
                "lifetime must be between one second and {} seconds",
                MAX_LIFETIME.as_secs()
            )));
        }
        if !self.resources.network {
            return Err(WorkerError::InvalidSpec(
                "network access is required to pull an OCI image; pass --net".to_string(),
            ));
        }

        Ok(())
    }
}

/// Root directory for worker-owned per-VM Unix sockets.
pub fn managed_socket_root() -> PathBuf {
    std::env::temp_dir().join(SOCKET_ROOT_NAME)
}

/// Default host socket for a named VM.
pub fn default_socket_path(name: &str) -> PathBuf {
    managed_socket_dir(name).join("shell.sock")
}

pub(crate) fn managed_socket_dir(name: &str) -> PathBuf {
    // Use the same bounded, deterministic directory component as SmolVM's
    // VM data directory. Unix socket paths are short on macOS and Linux, so
    // using the full VM name here would make otherwise valid names fail.
    managed_socket_root().join(smolvm::agent::vm_dir_hash(name))
}

fn validate_managed_socket_path(name: &str, socket: &Path) -> Result<()> {
    let expected_parent = managed_socket_dir(name);
    if socket.parent() != Some(expected_parent.as_path()) {
        return Err(WorkerError::InvalidSpec(format!(
            "host_socket must be inside the worker-managed VM directory {}",
            expected_parent.display()
        )));
    }
    Ok(())
}

fn validate_socket_path(path: &Path, field: &str) -> Result<()> {
    let text = path
        .to_str()
        .ok_or_else(|| WorkerError::InvalidSpec(format!("{field} must be valid UTF-8")))?;
    if text.is_empty() {
        return Err(WorkerError::InvalidSpec(format!(
            "{field} must not be empty"
        )));
    }
    if !path.is_absolute() {
        return Err(WorkerError::InvalidSpec(format!(
            "{field} must be an absolute path (got {text:?})"
        )));
    }
    if path
        .components()
        .any(|component| matches!(component, Component::CurDir | Component::ParentDir))
    {
        return Err(WorkerError::InvalidSpec(format!(
            "{field} must not contain dot or parent path components"
        )));
    }
    if text.len() > 100 {
        return Err(WorkerError::InvalidSpec(format!(
            "{field} is too long for a Unix socket path"
        )));
    }
    if !text
        .bytes()
        .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'/' | b'_' | b'-' | b'.'))
    {
        return Err(WorkerError::InvalidSpec(format!(
            "{field} contains an unsupported character: {text:?}"
        )));
    }
    Ok(())
}

mod duration_seconds {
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

    fn spec(network: bool) -> VmSpec {
        VmSpec {
            name: "alpine-demo".to_string(),
            image: "alpine:3.22".to_string(),
            resources: ResourceSpec {
                network,
                ..Default::default()
            },
            shell_service: ShellServiceSpec {
                host_socket: default_socket_path("alpine-demo"),
                ..Default::default()
            },
            lifetime: DEFAULT_LIFETIME,
        }
    }

    #[test]
    fn default_resource_shape_is_small_for_a_local_demo() {
        assert_eq!(ResourceSpec::default().cpus, 1);
        assert_eq!(ResourceSpec::default().memory_mib, 512);
        assert!(!ResourceSpec::default().network);
    }

    #[test]
    fn oci_image_pull_requires_network() {
        let error = spec(false)
            .validate()
            .expect_err("network must be required");
        assert!(error.to_string().contains("required to pull"));
    }

    #[test]
    fn socket_paths_reject_shell_metacharacters() {
        let mut value = spec(true);
        value.shell_service.host_socket = managed_socket_dir("alpine-demo").join("a;rm");
        let error = value.validate().expect_err("unsafe path must be rejected");
        assert!(error.to_string().contains("unsupported"));
    }

    #[test]
    fn socket_paths_must_be_worker_managed() {
        let mut value = spec(true);
        value.shell_service.host_socket = PathBuf::from("/tmp/alpine-demo.sock");
        let error = value
            .validate()
            .expect_err("unmanaged path must be rejected");
        assert!(error.to_string().contains("worker-managed"));
    }

    #[test]
    fn default_socket_path_is_bounded_and_vm_scoped() {
        let path = default_socket_path(&"a".repeat(256));
        assert!(path.to_string_lossy().len() <= 100);
        assert_eq!(
            path.file_name().and_then(|name| name.to_str()),
            Some("shell.sock")
        );
        assert_eq!(
            path.parent().and_then(Path::parent),
            Some(managed_socket_root().as_path())
        );
    }
}
