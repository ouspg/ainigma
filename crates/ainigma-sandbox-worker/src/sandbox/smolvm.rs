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

use super::{SandboxBackend, SandboxInstance, wait_for_loopback_service};
use crate::{ImageRef, InstanceId, Result, SandboxRuntime, SandboxSpec, WorkerError};
use sha2::{Digest, Sha256};
use smolmachines::{ConnectOptions, ErrorKind, Machine, MachineState, Port};
use std::path::PathBuf;
use std::process::Stdio;

pub(crate) use crate::image::validate_oci_reference;

#[path = "smolvm/image.rs"]
mod image;

/// Marks the machines this worker owns.
const MANAGED_LABEL: (&str, &str) = ("io.ainigma.sandbox.managed", "v1");
/// Digest of the immutable specification a machine was created from.
const SPEC_LABEL: &str = "io.ainigma.sandbox.spec";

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
fn spec_digest(spec: &SandboxSpec) -> String {
    let image = match &spec.image {
        ImageRef::Oci(reference) => format!("oci:{reference}"),
        ImageRef::Local(id) => format!("local:{id}"),
        ImageRef::Tar(path) => format!("tar:{}", path.display()),
        ImageRef::RootfsDir(path) => format!("dir:{}", path.display()),
    };
    let resources = &spec.resources;
    let ports: Vec<String> = ports(spec)
        .iter()
        .map(|port| format!("{}:{}", port.host, port.guest))
        .collect();
    let canonical = format!(
        "image={image}\ncpus={}\nmemory_mib={}\nnetwork={}\nstorage_gib={}\noverlay_gib={}\nports={}",
        resources.cpus,
        resources.memory_mib,
        resources.network,
        resources.storage_gib,
        resources.overlay_gib,
        ports.join(","),
    );
    base16ct::lower::encode_string(&Sha256::digest(canonical.as_bytes()))
}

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
        spec.instance_id.as_str(),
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
        ("--label", format!("{SPEC_LABEL}={}", spec_digest(spec))),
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
    Ok(Machine::attach(spec.instance_id.as_str())?)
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

/// Whether the machine's VM process runs: `None` when the engine reports a
/// state it cannot vouch for, so callers retain the resource.
fn liveness(machine: &smolmachines::MachineSummary) -> Option<bool> {
    match machine.state {
        MachineState::Stopped | MachineState::Deleted => Some(false),
        MachineState::Unknown => None,
        _ => vm_pid(machine.pid).map(crate::lifecycle::is_pid_alive),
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

impl SandboxBackend for SmolVmBackend {
    fn runtime(&self) -> SandboxRuntime {
        SandboxRuntime::SmolVm
    }

    fn attach(&self, spec: &SandboxSpec) -> Result<Box<dyn SandboxInstance>> {
        if spec.runtime != SandboxRuntime::SmolVm {
            return Err(WorkerError::InvalidSpec(format!(
                "SmolVM backend cannot attach {:?} specification",
                spec.runtime
            )));
        }
        Ok(Box::new(SmolVmInstance {
            instance_id: spec.instance_id.clone(),
            image: spec.image.clone(),
        }))
    }

    fn enumerate_running(&self) -> Result<Vec<InstanceId>> {
        let mut names: Vec<InstanceId> = Machine::list(&ConnectOptions::local(), &[MANAGED_LABEL])?
            .into_iter()
            .filter(|machine| liveness(machine) == Some(true))
            .map(|machine| InstanceId::from(machine.name))
            .collect();
        names.sort();
        Ok(names)
    }

    fn process_alive(&self, instance_id: &InstanceId) -> Option<bool> {
        match managed_machine(instance_id).ok()? {
            Some(machine) => liveness(&machine),
            None => Some(false),
        }
    }

    fn boot_pid(&self, spec: &SandboxSpec) -> Option<u32> {
        vm_pid(managed_machine(&spec.instance_id).ok()??.pid)
    }
}

struct SmolVmInstance {
    instance_id: InstanceId,
    image: ImageRef,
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
}

impl SandboxInstance for SmolVmInstance {
    fn try_connect_existing(&self) -> bool {
        matches!(
            managed_machine(&self.instance_id),
            Ok(Some(machine)) if machine.state == MachineState::Running
        )
    }

    fn validate_reuse(&self, spec: &SandboxSpec) -> Result<()> {
        let machine = managed_machine(&spec.instance_id)?.ok_or_else(|| {
            WorkerError::InvalidSpec(format!(
                "SmolVM {} is not a machine this worker created",
                spec.instance_id
            ))
        })?;
        if machine.labels.get(SPEC_LABEL) != Some(&spec_digest(spec)) {
            return Err(WorkerError::InvalidSpec(format!(
                "SmolVM {} was created from a different specification",
                spec.instance_id
            )));
        }
        Ok(())
    }

    fn provision(
        &self,
        spec: &SandboxSpec,
        on_boot: Option<Box<dyn FnOnce(Option<u32>) + Send>>,
    ) -> Result<()> {
        let image = self.prepare_image(&spec.image)?;
        // A stopped machine of this sandbox starts again with its own disks.
        let machine = match managed_machine(&spec.instance_id)? {
            Some(_) => {
                self.validate_reuse(spec)?;
                Machine::attach(spec.instance_id.as_str())?
            }
            None => create_machine(spec, &image)?,
        };
        machine.start()?;
        if let Some(on_boot) = on_boot {
            on_boot(vm_pid(machine.pid()));
        }
        wait_for_loopback_service(spec, "SmolVM")
    }

    fn reconnect(&self, spec: &SandboxSpec) -> Result<()> {
        self.prepare_image(&spec.image)?;
        if !self.try_connect_existing() {
            return Err(WorkerError::SandboxRuntime {
                runtime: "SmolVM",
                detail: format!("machine {} is not running", spec.instance_id),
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
        if let ImageRef::Oci(reference) = &self.image {
            // The VM reads the mounted root until its process is gone.
            if SmolVmBackend.process_alive(&self.instance_id) != Some(false) {
                return Err(WorkerError::Image(
                    "SmolVM process is not confirmed absent; retaining Podman mount".into(),
                ));
            }
            image::release(&self.instance_id, reference)?;
        }
        Ok(())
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
    use crate::{AssignmentId, IsolationProfile, ResourceSpec, ServiceSpec};
    use std::time::Duration;

    fn spec() -> SandboxSpec {
        SandboxSpec {
            instance_id: InstanceId::from("vm-one"),
            assignment_id: AssignmentId::from("assignment"),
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
            lifetime: Duration::from_secs(60),
            warn_ahead: Duration::ZERO,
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
        let spec_label = format!("{SPEC_LABEL}={}", spec_digest(&spec));
        assert_eq!(
            args,
            [
                "machine",
                "create",
                "--name",
                "vm-one",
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
                spec_label.as_str(),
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
    }

    #[test]
    fn every_immutable_field_changes_the_specification_digest() {
        let base = spec();
        let digest = spec_digest(&base);
        let mut changed = Vec::new();
        let mut next = base.clone();
        next.image = ImageRef::RootfsDir("/rootfs".into());
        changed.push(next);
        let mut next = base.clone();
        next.resources.cpus += 1;
        changed.push(next);
        let mut next = base.clone();
        next.resources.memory_mib += 1;
        changed.push(next);
        let mut next = base.clone();
        next.resources.network = !next.resources.network;
        changed.push(next);
        let mut next = base.clone();
        next.resources.storage_gib += 1;
        changed.push(next);
        let mut next = base.clone();
        next.resources.overlay_gib += 1;
        changed.push(next);
        let mut next = base.clone();
        next.service = None;
        changed.push(next);
        for spec in changed {
            assert_ne!(spec_digest(&spec), digest, "{spec:?}");
        }
        // The lifetime is supervised by the worker, not part of the machine.
        let mut next = base.clone();
        next.lifetime = Duration::from_secs(120);
        assert_eq!(spec_digest(&next), digest);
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
