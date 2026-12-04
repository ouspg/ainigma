//! Podman retains the OCI layers through a never-started container per VM.
//! Mounts survive worker exits and are released explicitly after VM death.
//! No Drop cleanup: a detached VMM still needs these files.

use super::{ImageLaunch, validate_oci_reference};
use crate::sandbox::podman_cli::{CommandOutput, run_podman};
use crate::sandbox::smolvm::PreparedImage;
use crate::{InstanceId, Result, WorkerError};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs::{self, File, OpenOptions},
    path::{Path, PathBuf},
    thread,
    time::{Duration, Instant},
};

const OWNER: &str = "io.ainigma.vm.instance";
const SOURCE: &str = "io.ainigma.vm.source";
const COMMAND_TIMEOUT: Duration = Duration::from_secs(30);
const PULL_TIMEOUT: Duration = Duration::from_secs(300);

pub(crate) fn prepare(instance: &InstanceId, reference: &str) -> Result<PreparedImage> {
    native_host()?;
    Store::production().prepare(instance, reference)
}

pub(crate) fn release(instance: &InstanceId, reference: Option<&str>) -> Result<()> {
    let store = Store::production();
    // prepare creates this directory before its first Podman call. A worker
    // using only local archives or root filesystems needs no Podman installation.
    if reference.is_none() && !store.root.try_exists()? {
        return Ok(());
    }
    native_host()?;
    store.release(instance, reference)
}

fn native_host() -> Result<()> {
    if cfg!(target_os = "linux") {
        Ok(())
    } else {
        Err(WorkerError::Image("Podman OCI mounts require a native Linux worker (local Podman and mount privileges); remote Podman on macOS cannot expose its rootfs here".into()))
    }
}

fn key(value: &str) -> String {
    base16ct::lower::encode_string(&Sha256::digest(value.as_bytes()))
}

struct Store<H> {
    root: PathBuf,
    host: H,
}

impl Store<SystemHost> {
    fn production() -> Self {
        Self {
            root: crate::sandbox::state_dir().join("smolvm-oci"),
            host: SystemHost,
        }
    }
}

impl<H: Host> Store<H> {
    fn identity(&self, instance: &InstanceId, reference: &str) -> String {
        key(&format!(
            "{}\n{}\n{reference}",
            self.root.display(),
            instance
        ))
    }

    fn lock(&self, name: &str) -> Result<File> {
        let locks = self.root.join("locks");
        fs::create_dir_all(&locks)?;
        let file = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(locks.join(name))?;
        let deadline = Instant::now() + PULL_TIMEOUT;
        loop {
            match file.try_lock() {
                Ok(()) => return Ok(file),
                Err(std::fs::TryLockError::WouldBlock) if Instant::now() < deadline => {
                    thread::sleep(Duration::from_millis(50))
                }
                Err(error) => {
                    return Err(WorkerError::Image(format!("image lock {name}: {error}")));
                }
            }
        }
    }

    fn lock_instance(&self, instance: &InstanceId) -> Result<File> {
        self.lock(&format!("vm-{}", key(instance.as_str())))
    }

    fn command(&self, args: &[&str]) -> Result<String> {
        self.host.run(args, COMMAND_TIMEOUT)?.success(args[0])
    }

    fn exists(&self, kind: &str, name: &str) -> Result<bool> {
        let output = self.host.run(&[kind, "exists", name], COMMAND_TIMEOUT)?;
        if output.code == 1 {
            return Ok(false);
        }
        output.success(&format!("{kind} exists"))?;
        Ok(true)
    }

    fn container(
        &self,
        name: &str,
        instance: &InstanceId,
        reference: &str,
    ) -> Result<Option<Container>> {
        if !self.exists("container", name)? {
            return Ok(None);
        }
        let text = self.command(&["container", "inspect", name])?;
        let container: Container = one(&text)?;
        if container.config.labels.get(OWNER).map(String::as_str) != Some(instance.as_str())
            || container.config.labels.get(SOURCE).map(String::as_str) != Some(reference)
            || container.state.status != "created"
        {
            return Err(WorkerError::Image(format!(
                "Podman container {name} is not an unchanged worker-owned image holder"
            )));
        }
        Ok(Some(container))
    }

    fn mounted(&self, id: &str) -> Result<Option<PathBuf>> {
        let mounts: Vec<Mounted> =
            serde_json::from_str(&self.command(&["mount", "--format", "json"])?)
                .map_err(|e| WorkerError::Image(format!("Podman mount response: {e}")))?;
        Ok(mounts
            .into_iter()
            .find(|m| m.container_id == id)
            .map(|m| m.mountpoint))
    }

    fn prepare(&self, instance: &InstanceId, reference: &str) -> Result<PreparedImage> {
        validate_oci_reference(reference)?;
        let identity = self.identity(instance, reference);
        let _owner_lock = self.lock_instance(instance)?;
        let name = format!("ainigma-vm-{identity}");
        let container = match self.container(&name, instance, reference)? {
            Some(container) => container,
            None => {
                // Same-image callers queue here; unrelated images still prepare
                // concurrently. Podman handles deduplication of shared layers.
                let _pull_lock = self.lock(&format!("image-{}", key(reference)))?;
                if !self.exists("image", reference)? {
                    self.host
                        .run(&["pull", "--quiet", reference], PULL_TIMEOUT)?
                        .success("pull")?;
                }
                self.command(&[
                    "create",
                    "--name",
                    &name,
                    "--pull=never",
                    "--network=none",
                    "--read-only",
                    "--image-volume=ignore",
                    "--entrypoint=/__ainigma_image_holder",
                    "--label",
                    &format!("{OWNER}={instance}"),
                    "--label",
                    &format!("{SOURCE}={reference}"),
                    reference,
                ])?;
                self.container(&name, instance, reference)?
                    .ok_or_else(|| WorkerError::Image("created image holder disappeared".into()))?
            }
        };
        // Inspect the ORIGINAL image: the holder overrides its entrypoint and
        // never runs. Its Image ID also pins platform selection across retries.
        let image: Image = one(&self.command(&["image", "inspect", &container.image])?)?;
        let launch = image.config.launch()?;
        let source = match self.mounted(&container.id)? {
            Some(path) => path,
            None => PathBuf::from(self.command(&["mount", &container.id])?.trim()),
        };
        if !source.is_absolute() || !source.is_dir() {
            return Err(WorkerError::Image(
                "Podman returned an inaccessible rootfs directory".into(),
            ));
        }
        let instance_dir = self.root.join("instances").join(&identity);
        let layers = instance_dir.join("layers");
        let view = instance_dir.join("view");
        // SmolVM detects a plain rootfs by /bin, /usr, /etc or /sbin. A single
        // explicit lower directory also handles scratch and Nix-only images.
        let target = layers.join("rootfs");
        fs::create_dir_all(&target)?;
        fs::create_dir_all(&view)?;
        self.host.mount_readonly(&source, &target)?;
        // Export a read-only view of the wrapper as well: guest root must not
        // be able to add more lower directories or replace launch metadata.
        self.host.mount_readonly(&layers, &view)?;
        Ok(PreparedImage {
            source: view,
            launch: Some(launch),
        })
    }

    fn release(&self, instance: &InstanceId, reference: Option<&str>) -> Result<()> {
        let _owner_lock = self.lock_instance(instance)?;
        if let Some(reference) = reference {
            return self.release_holder(instance, reference);
        }

        // Preparation can create a holder before SmolVM records a machine.
        // Filter by instance, then match the name derived from this store and
        // the holder's source. Another worker store may share this Podman user.
        let listed = self.command(&[
            "container",
            "ls",
            "--all",
            "--filter",
            &format!("label={OWNER}={instance}"),
            "--format",
            "json",
        ])?;
        let holders: Vec<ListedHolder> = serde_json::from_str(&listed)
            .map_err(|error| WorkerError::Image(format!("list Podman image holders: {error}")))?;
        for holder in holders {
            let reference = holder.labels.get(SOURCE).ok_or_else(|| {
                WorkerError::Image(format!(
                    "Podman image holder for {instance} has no source label"
                ))
            })?;
            let name = format!("ainigma-vm-{}", self.identity(instance, reference));
            if holder.names.contains(&name) {
                self.release_holder(instance, reference)?;
            }
        }
        Ok(())
    }

    fn release_holder(&self, instance: &InstanceId, reference: &str) -> Result<()> {
        validate_oci_reference(reference)?;
        let identity = self.identity(instance, reference);
        let name = format!("ainigma-vm-{identity}");
        // Verify ownership before changing either a mount or a container.
        let container = self.container(&name, instance, reference)?;
        let instance_dir = self.root.join("instances").join(identity);
        let view = instance_dir.join("view");
        let layers = instance_dir.join("layers");
        self.host.unmount(&view.join("rootfs"))?;
        self.host.unmount(&view)?;
        self.host.unmount(&layers.join("rootfs"))?;
        // Never recurse through a mount, and never prune shared Podman images.
        for dir in [view, layers.join("rootfs"), layers, instance_dir] {
            match fs::remove_dir(dir) {
                Ok(()) => {}
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                Err(e) => return Err(e.into()),
            }
        }
        // The labels are the recovery record. Keep them until every per-VM
        // mount and directory is gone, including after a partial cleanup.
        if let Some(container) = container {
            if self.mounted(&container.id)?.is_some() {
                self.command(&["unmount", &container.id])?;
            }
            self.command(&["rm", &container.id])?;
        }
        Ok(())
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ListedHolder {
    names: Vec<String>,
    labels: BTreeMap<String, String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Container {
    #[serde(alias = "ID")]
    id: String,
    image: String,
    config: ContainerConfig,
    state: ContainerState,
}
#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ContainerConfig {
    labels: BTreeMap<String, String>,
}
#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ContainerState {
    status: String,
}
#[derive(Deserialize)]
struct Mounted {
    #[serde(rename = "id")]
    container_id: String,
    mountpoint: PathBuf,
}
#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Image {
    config: ImageConfig,
}
#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ImageConfig {
    #[serde(default)]
    entrypoint: Option<Vec<String>>,
    #[serde(default)]
    cmd: Option<Vec<String>>,
    #[serde(default)]
    env: Option<Vec<String>>,
    #[serde(default)]
    working_dir: String,
    #[serde(default)]
    user: String,
}
impl ImageConfig {
    fn launch(self) -> Result<ImageLaunch> {
        let command: Vec<_> = self
            .entrypoint
            .into_iter()
            .flatten()
            .chain(self.cmd.into_iter().flatten())
            .collect();
        if command.is_empty() {
            return Err(WorkerError::InvalidSpec(
                "OCI image has no ENTRYPOINT or CMD".into(),
            ));
        }
        let env = self
            .env
            .into_iter()
            .flatten()
            .map(|entry| {
                entry
                    .split_once('=')
                    .map(|(k, v)| (k.to_owned(), v.to_owned()))
                    .ok_or_else(|| {
                        WorkerError::InvalidSpec("OCI environment entry must contain '='".into())
                    })
            })
            .collect::<Result<Vec<_>>>()?;
        Ok(ImageLaunch {
            command,
            env,
            workdir: (!self.working_dir.is_empty()).then_some(self.working_dir),
            user: (!self.user.is_empty()).then_some(self.user),
        })
    }
}

fn one<T: serde::de::DeserializeOwned>(text: &str) -> Result<T> {
    let mut entries: Vec<T> = serde_json::from_str(text)
        .map_err(|e| WorkerError::Image(format!("Podman inspect response: {e}")))?;
    if entries.len() != 1 {
        return Err(WorkerError::Image(
            "Podman inspect must return exactly one object".into(),
        ));
    }
    Ok(entries.remove(0))
}

/// Narrow seam for testing durable Podman interactions without root or a VMM.
trait Host {
    fn run(&self, args: &[&str], timeout: Duration) -> Result<CommandOutput>;
    fn mount_readonly(&self, source: &Path, target: &Path) -> Result<()>;
    fn unmount(&self, target: &Path) -> Result<()>;
}
struct SystemHost;
impl Host for SystemHost {
    fn run(&self, args: &[&str], timeout: Duration) -> Result<CommandOutput> {
        // Explicit local mode prevents CONTAINER_HOST from redirecting mounts
        // into a different machine. Registry authentication stays in Podman.
        run_podman(args, timeout)
    }
    fn mount_readonly(&self, source: &Path, target: &Path) -> Result<()> {
        mounts::readonly_bind(source, target)
    }
    fn unmount(&self, target: &Path) -> Result<()> {
        mounts::unmount(target)
    }
}

#[cfg(target_os = "linux")]
mod mounts {
    use super::*;
    use std::{
        ffi::CString,
        os::unix::{ffi::OsStrExt, fs::MetadataExt},
    };

    fn cpath(path: &Path) -> Result<CString> {
        CString::new(path.as_os_str().as_bytes())
            .map_err(|_| WorkerError::Image("mount path contains NUL".into()))
    }
    fn mounted(path: &Path) -> Result<Option<bool>> {
        if !path.try_exists()? {
            return Ok(None);
        }
        let canonical = path.canonicalize()?;
        let encoded = canonical
            .to_string_lossy()
            .replace('\\', "\\134")
            .replace(' ', "\\040")
            .replace('\t', "\\011")
            .replace('\n', "\\012");
        for line in fs::read_to_string("/proc/self/mountinfo")?.lines() {
            let fields: Vec<_> = line.split_whitespace().collect();
            if fields.get(4) == Some(&encoded.as_str()) {
                return Ok(Some(
                    fields
                        .get(5)
                        .is_some_and(|opts| opts.split(',').any(|v| v == "ro")),
                ));
            }
        }
        Ok(None)
    }
    pub(super) fn readonly_bind(source: &Path, target: &Path) -> Result<()> {
        if fs::symlink_metadata(target)?.file_type().is_symlink() {
            return Err(WorkerError::Image(
                "refusing a symlink as rootfs mountpoint".into(),
            ));
        }
        let existing = mounted(target)?;
        if existing.is_some() {
            let a = fs::metadata(source)?;
            let b = fs::metadata(target)?;
            if (a.dev(), a.ino()) != (b.dev(), b.ino()) {
                return Err(WorkerError::Image(
                    "rootfs mount points at a different source".into(),
                ));
            }
        }
        let src = cpath(source)?;
        let dst = cpath(target)?;
        if existing.is_none()
            && unsafe {
                libc::mount(
                    src.as_ptr(),
                    dst.as_ptr(),
                    std::ptr::null(),
                    libc::MS_BIND | libc::MS_REC,
                    std::ptr::null(),
                )
            } != 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
        if existing != Some(true)
            && unsafe {
                libc::mount(
                    std::ptr::null(),
                    dst.as_ptr(),
                    std::ptr::null(),
                    libc::MS_REMOUNT
                        | libc::MS_BIND
                        | libc::MS_RDONLY
                        | libc::MS_NOSUID
                        | libc::MS_NODEV,
                    std::ptr::null(),
                )
            } != 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
        if mounted(target)? != Some(true) {
            return Err(WorkerError::Image("rootfs mount is not read-only".into()));
        }
        Ok(())
    }
    pub(super) fn unmount(target: &Path) -> Result<()> {
        if mounted(target)?.is_some() && unsafe { libc::umount2(cpath(target)?.as_ptr(), 0) } != 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        Ok(())
    }
}
#[cfg(not(target_os = "linux"))]
mod mounts {
    use super::*;
    pub(super) fn readonly_bind(_: &Path, _: &Path) -> Result<()> {
        native_host()
    }
    pub(super) fn unmount(_: &Path) -> Result<()> {
        native_host()
    }
}

#[cfg(test)]
#[path = "image/tests.rs"]
mod tests;
