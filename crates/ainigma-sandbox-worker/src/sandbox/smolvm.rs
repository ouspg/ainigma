//! SmolVM sandbox backend, driven through the `smolmachines` SDK.
//!
//! The SDK runs the `smolvm` engine as a separate program of its own minor
//! version: `SMOLVM` names it explicitly; otherwise the SDK uses an installed
//! engine of that version, or fetches the matching release and checks it
//! against the release's checksums. A deployment sets `SMOLVM` and
//! `SMOLMACHINES_NO_DOWNLOAD=1`, so a worker never downloads code at runtime.
//!
//! Machines outlive this process. The engine's own machine record, filtered by
//! this worker's ownership label, is the only source of truth: an unlabeled
//! machine is never adopted, stopped or deleted.
//!
//! Every SmolVM-specific type is contained here; the supervisor sees only the
//! runtime-neutral sandbox traits.

use super::{
    ListedSandbox, MANAGED_LABEL, SPEC_LABEL, SandboxBackend, SandboxInstance, spec_label,
    wait_for_loopback_service,
};
use crate::{ImageRef, InstanceId, Result, SandboxRuntime, SandboxSpec, WorkerError};
use smolmachines::{ConnectOptions, ErrorKind, Machine, MachineState, Port};
use std::path::PathBuf;
use std::process::Stdio;

pub(crate) use crate::image::validate_oci_reference;

#[path = "smolvm/image.rs"]
mod image;

pub struct SmolVmBackend;

/// OCI process defaults translated into the engine's workload launch.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ImageLaunch {
    pub command: Vec<String>,
    pub env: Vec<(String, String)>,
    pub workdir: Option<String>,
    pub user: Option<String>,
}

/// What the engine boots: an absolute local path, never a registry reference.
#[derive(Debug, Clone)]
pub(crate) struct PreparedImage {
    pub source: PathBuf,
    pub launch: Option<ImageLaunch>,
}

/// The engine this worker drives. Resolving it at startup makes a missing or
/// incompatible engine stop the worker before it claims any work.
pub fn engine() -> Result<PathBuf> {
    Ok(smolmachines::engine_cli()?)
}

/// A tar archive or root directory, booted from where it is. The engine reads
/// only an absolute path as local; anything else names a registry image.
fn local_image(source: &ImageRef) -> Result<PreparedImage> {
    let path = match source {
        ImageRef::Tar(path) | ImageRef::RootfsDir(path) => path,
        ImageRef::Oci(_) => {
            return Err(WorkerError::Image(
                "OCI sources require instance-owned image preparation".into(),
            ));
        }
        ImageRef::Local(_) => {
            return Err(WorkerError::Image(
                "local Podman image IDs require the Podman runtime".into(),
            ));
        }
    };
    if !path.is_absolute() {
        return Err(WorkerError::InvalidSpec(format!(
            "SmolVM image path must be absolute: {}",
            path.display()
        )));
    }
    Ok(PreparedImage {
        source: path.clone(),
        launch: None,
    })
}

fn ports(spec: &SandboxSpec) -> Vec<Port> {
    spec.service
        .as_ref()
        .and_then(|service| {
            service
                .host_port
                .map(|host| Port::new(host, service.guest_port))
        })
        .into_iter()
        .collect()
}

/// Everything a machine is created from that must not differ when a running
/// machine is reused, as one digest.
/// The engine arguments that create this sandbox's machine. The SDK's
/// builder drops the overlay size for local machines (smolmachines 1.36.1),
/// which would leave the engine's larger default overlay in place of the
/// worker's storage accounting, so creation names every flag itself.
fn create_args(spec: &SandboxSpec, image: &PreparedImage) -> Result<Vec<String>> {
    let source = image.source.to_str().ok_or_else(|| {
        WorkerError::InvalidSpec(format!(
            "SmolVM image path must be UTF-8: {}",
            image.source.display()
        ))
    })?;
    let resources = &spec.resources;
    let mut args: Vec<String> = [
        "machine",
        "create",
        "--name",
        spec.instance_id().as_str(),
        "--image",
        source,
    ]
    .map(String::from)
    .into();
    for (flag, value) in [
        ("--cpus", resources.cpus.to_string()),
        ("--mem", resources.memory_mib.to_string()),
        ("--storage", resources.storage_gib.to_string()),
        ("--overlay", resources.overlay_gib.to_string()),
        (
            "--label",
            format!("{}={}", MANAGED_LABEL.0, MANAGED_LABEL.1),
        ),
        ("--label", format!("{SPEC_LABEL}={}", spec_label(spec)?)),
    ] {
        args.extend([flag.to_string(), value]);
    }
    if resources.network {
        args.push("--net".into());
    }
    for port in ports(spec) {
        args.extend(["-p".to_string(), format!("{}:{}", port.host, port.guest)]);
    }
    if let Some(launch) = &image.launch {
        for (key, value) in &launch.env {
            args.extend(["--env".to_string(), format!("{key}={value}")]);
        }
        if let Some(workdir) = &launch.workdir {
            args.extend(["--workdir".to_string(), workdir.clone()]);
        }
        if let Some(user) = &launch.user {
            args.extend(["--user".to_string(), user.clone()]);
        }
        args.push("--".into());
        args.extend(launch.command.iter().cloned());
    }
    Ok(args)
}

fn create_machine(spec: &SandboxSpec, image: &PreparedImage) -> Result<Machine> {
    let output = smolmachines::engine_command()?
        .args(create_args(spec, image)?)
        .stdin(Stdio::null())
        // Set, it ties the VM's life to this process; see the SDK's assets.rs.
        .env_remove("SMOLVM_BOOT_BINARY")
        .output()?;
    if !output.status.success() {
        return Err(WorkerError::SandboxRuntime {
            runtime: "SmolVM",
            detail: format!(
                "machine create failed: {}",
                String::from_utf8_lossy(&output.stderr).trim()
            ),
        });
    }
    Ok(Machine::attach(spec.instance_id().as_str())?)
}

/// This worker's machine of that name, from the engine's record. `None` means
/// the engine knows no machine of that name carrying this worker's label.
fn managed_machine(instance_id: &InstanceId) -> Result<Option<smolmachines::MachineSummary>> {
    Ok(Machine::list(&ConnectOptions::local(), &[MANAGED_LABEL])?
        .into_iter()
        .find(|machine| machine.name == instance_id.as_str()))
}

/// The VM process the engine reports, when it reports a real one.
fn vm_pid(pid: Option<i32>) -> Option<u32> {
    pid.and_then(|pid| u32::try_from(pid).ok())
        .filter(|pid| *pid > 0)
}

/// Whether a process of the engine-reported VM PID exists.
fn is_pid_alive(pid: u32) -> bool {
    unsafe { libc::kill(pid as i32, 0) == 0 }
}

/// Whether the machine's VM process runs: `None` when the engine reports a
/// state it cannot vouch for, so callers retain the resource.
fn liveness(machine: &smolmachines::MachineSummary) -> Option<bool> {
    match machine.state {
        MachineState::Stopped | MachineState::Deleted => Some(false),
        MachineState::Unknown => None,
        _ => vm_pid(machine.pid).map(is_pid_alive),
    }
}

/// Machine operations that are already done count as done: stopping a
/// stopped machine, or deleting a missing one.
fn idempotent(result: smolmachines::Result<()>, done: &[ErrorKind]) -> Result<()> {
    match result {
        Err(error) if done.contains(&error.kind()) => Ok(()),
        other => Ok(other?),
    }
}

/// Whether this worker's machine of that name runs, as the engine reports it.
fn machine_alive(instance_id: &InstanceId) -> Option<bool> {
    match managed_machine(instance_id).ok()? {
        Some(machine) => liveness(&machine),
        None => Some(false),
    }
}

impl SandboxBackend for SmolVmBackend {
    fn runtime(&self) -> SandboxRuntime {
        SandboxRuntime::SmolVm
    }

    fn attach(&self, name: &InstanceId) -> Result<Box<dyn SandboxInstance>> {
        Ok(Box::new(SmolVmInstance {
            instance_id: name.clone(),
        }))
    }

    fn list(&self) -> Result<Vec<ListedSandbox>> {
        Ok(Machine::list(&ConnectOptions::local(), &[MANAGED_LABEL])?
            .into_iter()
            .map(|machine| {
                ListedSandbox::new(
                    machine.name.clone(),
                    machine.labels.get(SPEC_LABEL).map(String::as_str),
                    liveness(&machine),
                )
            })
            .collect())
    }
}

struct SmolVmInstance {
    instance_id: InstanceId,
}

impl SmolVmInstance {
    fn prepare_image(&self, source: &ImageRef) -> Result<PreparedImage> {
        match source {
            ImageRef::Oci(reference) => image::prepare(&self.instance_id, reference),
            local => local_image(local),
        }
    }

    /// A handle to this sandbox's machine, only when this worker owns it.
    fn owned_machine(&self) -> Result<Option<Machine>> {
        match managed_machine(&self.instance_id)? {
            Some(_) => Ok(Some(Machine::attach(self.instance_id.as_str())?)),
            None => Ok(None),
        }
    }

    /// The specification recorded on this sandbox's machine.
    fn recorded_spec(&self) -> Result<Option<SandboxSpec>> {
        Ok(managed_machine(&self.instance_id)?.and_then(|machine| {
            ListedSandbox::new(
                machine.name.clone(),
                machine.labels.get(SPEC_LABEL).map(String::as_str),
                None,
            )
            .spec
        }))
    }

    /// Release an OCI image view, once no VM process can read it.
    fn release_oci(&self, image: &ImageRef) -> Result<()> {
        if let ImageRef::Oci(reference) = image {
            if machine_alive(&self.instance_id) != Some(false) {
                return Err(WorkerError::Image(
                    "SmolVM process is not confirmed absent; retaining Podman mount".into(),
                ));
            }
            image::release(&self.instance_id, reference)?;
        }
        Ok(())
    }
}

impl SandboxInstance for SmolVmInstance {
    fn try_connect_existing(&self) -> bool {
        matches!(
            managed_machine(&self.instance_id),
            Ok(Some(machine)) if machine.state == MachineState::Running
        )
    }

    fn validate_reuse(&self, spec: &SandboxSpec) -> Result<()> {
        if self.recorded_spec()?.as_ref() != Some(spec) {
            return Err(WorkerError::InvalidSpec(format!(
                "SmolVM {} was not created from this specification",
                self.instance_id
            )));
        }
        Ok(())
    }

    fn provision(&self, spec: &SandboxSpec) -> Result<()> {
        // A stopped machine of this lab is removed like any other, never
        // restarted from its old disk.
        self.stop()?;
        self.release_image()?;
        self.cleanup_storage()?;
        let image = self.prepare_image(&spec.image)?;
        let machine = match create_machine(spec, &image) {
            Ok(machine) => machine,
            Err(error) => {
                // No machine records the image, so release its view here.
                if let Err(release) = self.release_oci(&spec.image) {
                    tracing::warn!(%release, "could not release the image of a machine that was never created");
                }
                return Err(error);
            }
        };
        machine.start()?;
        wait_for_loopback_service(spec, "SmolVM")
    }

    fn reconnect(&self, spec: &SandboxSpec) -> Result<()> {
        self.prepare_image(&spec.image)?;
        if !self.try_connect_existing() {
            return Err(WorkerError::SandboxRuntime {
                runtime: "SmolVM",
                detail: format!("machine {} is not running", self.instance_id),
            });
        }
        wait_for_loopback_service(spec, "SmolVM")
    }

    fn stop(&self) -> Result<()> {
        match self.owned_machine()? {
            Some(machine) => idempotent(
                machine.stop(),
                &[ErrorKind::NotFound, ErrorKind::InvalidState],
            ),
            None => Ok(()),
        }
    }

    fn release_image(&self) -> Result<()> {
        // The VM reads the mounted root until its process is gone; the machine
        // records which image that is until it is deleted.
        match self.recorded_spec()? {
            Some(spec) => self.release_oci(&spec.image),
            None => Ok(()),
        }
    }

    fn cleanup_storage(&self) -> Result<()> {
        match self.owned_machine()? {
            Some(machine) => idempotent(machine.delete(), &[ErrorKind::NotFound]),
            None => Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{IsolationProfile, LabId, ResourceSpec, ServiceSpec};
    use uuid::Uuid;

    fn spec() -> SandboxSpec {
        SandboxSpec {
            lab: LabId {
                instance: Uuid::from_u128(1),
                incarnation: Uuid::from_u128(2),
            },
            runtime: SandboxRuntime::SmolVm,
            isolation: IsolationProfile::Standard,
            image: ImageRef::Oci(format!(
                "registry.example/course/task@sha256:{}",
                "a".repeat(64)
            )),
            resources: ResourceSpec::default(),
            service: Some(ServiceSpec {
                guest_port: 31337,
                host_port: Some(40000),
            }),
        }
    }

    #[test]
    fn the_machine_carries_the_specification_and_image_defaults() {
        let spec = spec();
        let image = PreparedImage {
            source: PathBuf::from("/var/lib/ainigma-sandbox-worker/oci/view"),
            launch: Some(ImageLaunch {
                command: vec!["/app/server".into(), "--port=31337".into()],
                env: vec![("CONFIG".into(), "a=b".into())],
                workdir: Some("/app".into()),
                user: Some("1000:1000".into()),
            }),
        };
        let args = create_args(&spec, &image).unwrap();
        let recorded = format!("{SPEC_LABEL}={}", spec_label(&spec).unwrap());
        let name = spec.instance_id();
        assert_eq!(
            args,
            [
                "machine",
                "create",
                "--name",
                name.as_str(),
                "--image",
                "/var/lib/ainigma-sandbox-worker/oci/view",
                "--cpus",
                "1",
                "--mem",
                "512",
                "--storage",
                "2",
                "--overlay",
                "2",
                "--label",
                "io.ainigma.sandbox.managed=v1",
                "--label",
                recorded.as_str(),
                "-p",
                "40000:31337",
                "--env",
                "CONFIG=a=b",
                "--workdir",
                "/app",
                "--user",
                "1000:1000",
                "--",
                "/app/server",
                "--port=31337",
            ]
        );
        // The recorded label alone restores the specification.
        let listed = ListedSandbox::new(
            name.as_str(),
            recorded.strip_prefix(&format!("{SPEC_LABEL}=")),
            Some(true),
        );
        assert_eq!(listed.spec, Some(spec));
    }

    #[test]
    fn only_absolute_local_images_reach_the_engine() {
        assert!(local_image(&ImageRef::Tar("demo-image.tar".into())).is_err());
        assert!(local_image(&ImageRef::RootfsDir("rootfs".into())).is_err());
        let image = local_image(&ImageRef::Tar("/images/demo.tar".into())).unwrap();
        assert_eq!(image.source, PathBuf::from("/images/demo.tar"));
        assert!(image.launch.is_none());
    }
}
