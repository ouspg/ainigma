//! SmolVM sandbox backend.
//!
//! Every SmolVM-specific type and guest-agent operation is contained here;
//! the supervisor sees only the runtime-neutral sandbox traits.

use super::{SandboxBackend, SandboxInstance, wait_for_loopback_service};
use crate::{ImageRef, InstanceId, Result, SandboxRuntime, SandboxSpec, WorkerError};
use smolvm::agent::{
    AgentManager, LaunchFeatures, PortMapping, PullOptions, RunConfig, VmResources,
};
use std::path::{Path, PathBuf};

pub(crate) use crate::image::validate_oci_reference;

#[path = "smolvm/image.rs"]
mod image;

pub struct SmolVmBackend;

/// OCI process defaults translated into a SmolVM guest-agent launch.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ImageLaunch {
    pub command: Vec<String>,
    pub env: Vec<(String, String)>,
    pub workdir: Option<String>,
    pub user: Option<String>,
}

pub fn is_boot_subprocess() -> bool {
    std::env::args_os().nth(1).as_deref() == Some(std::ffi::OsStr::new("_boot-vm"))
}

pub fn run_boot_subprocess() -> smolvm::Result<()> {
    let config = std::env::args_os()
        .nth(2)
        .ok_or_else(|| smolvm::Error::config("boot VM", "missing boot configuration path"))?;
    smolvm::internal_boot::run(PathBuf::from(config))
}

pub fn initialize_process_data_root() {
    smolvm::process::apply_system_data_root(false);
}

#[derive(Debug, Clone)]
pub(crate) struct PreparedImage {
    pub reference: String,
    pub packed_layers_dir: PathBuf,
    pub launch: Option<ImageLaunch>,
}

pub(crate) fn resolve_local_image(source: &ImageRef) -> Result<PreparedImage> {
    use smolvm::data::image_source::{
        ArchiveInput, ImageSource, ResolvedImage, resolve as resolve_image,
    };
    let source = match source {
        ImageRef::Oci(_) => {
            return Err(WorkerError::Image(
                "OCI sources require instance-owned SmolVM image preparation".into(),
            ));
        }
        ImageRef::Local(_) => {
            return Err(WorkerError::Image(
                "local Podman image IDs require the Podman runtime".into(),
            ));
        }
        ImageRef::Tar(path) => ImageSource::Archive(ArchiveInput::File(path.clone())),
        ImageRef::RootfsDir(path) => ImageSource::Directory(path.clone()),
    };
    match resolve_image(source)? {
        ResolvedImage::Local {
            reference,
            packed_layers_dir,
        } => Ok(PreparedImage {
            reference,
            packed_layers_dir,
            launch: None,
        }),
        ResolvedImage::Registry(_) => Err(WorkerError::InvalidSpec(
            "local image resolution unexpectedly returned a registry reference".into(),
        )),
    }
}

fn resources(spec: &SandboxSpec) -> Result<VmResources> {
    let resources = VmResources {
        cpus: spec.resources.cpus,
        memory_mib: spec.resources.memory_mib,
        network: spec.resources.network,
        storage_gib: Some(spec.resources.storage_gib),
        overlay_gib: Some(spec.resources.overlay_gib),
        ..Default::default()
    };
    resources.validate()?;
    Ok(resources)
}

fn ports(spec: &SandboxSpec) -> Vec<PortMapping> {
    spec.service
        .as_ref()
        .and_then(|service| {
            service.host_port.map(|host| PortMapping {
                host,
                guest: service.guest_port,
            })
        })
        .into_iter()
        .collect()
}

pub(crate) fn reap_pid_file(pid_file: &Path) {
    #[cfg(unix)]
    {
        let Ok(content) = std::fs::read_to_string(pid_file) else {
            return;
        };
        let Some(pid_str) = content.lines().next() else {
            return;
        };
        let Ok(pid) = pid_str.trim().parse::<i32>() else {
            return;
        };
        unsafe {
            libc::waitpid(pid, std::ptr::null_mut(), libc::WNOHANG);
        }
    }
    #[cfg(not(unix))]
    let _ = pid_file;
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
        let dir = smolvm::agent::vm_data_dir(spec.instance_id.as_str());
        reap_pid_file(&dir.join("agent.pid"));
        let manager = AgentManager::for_vm_with_sizes(
            spec.instance_id.as_str(),
            Some(spec.resources.storage_gib),
            Some(spec.resources.overlay_gib),
        )?;
        Ok(Box::new(SmolVmInstance {
            manager,
            instance_id: spec.instance_id.clone(),
            image: spec.image.clone(),
        }))
    }

    fn enumerate_running(&self) -> Result<Vec<InstanceId>> {
        let root = smolvm::agent::vm_cache_root();
        let mut names = Vec::new();
        let Ok(entries) = std::fs::read_dir(root) else {
            return Ok(names);
        };
        for entry in entries.flatten() {
            let raw = match std::fs::read_to_string(entry.path().join("name")) {
                Ok(raw) => raw.trim().to_string(),
                Err(_) => continue,
            };
            if raw.is_empty() {
                continue;
            }
            let instance_id = InstanceId::from(raw);
            if self.process_alive(&instance_id) == Some(true) {
                names.push(instance_id);
            }
        }
        names.sort();
        Ok(names)
    }

    fn process_alive(&self, instance_id: &InstanceId) -> Option<bool> {
        let pid_file = smolvm::agent::vm_data_dir(instance_id.as_str()).join("agent.pid");
        reap_pid_file(&pid_file);
        let content = std::fs::read_to_string(pid_file).ok()?;
        let pid: i32 = content.lines().next()?.trim().parse().ok()?;
        (pid > 0).then(|| crate::lifecycle::is_pid_alive(pid as u32))
    }

    fn boot_pid(&self, spec: &SandboxSpec) -> Option<u32> {
        let content = std::fs::read_to_string(
            smolvm::agent::vm_data_dir(spec.instance_id.as_str()).join("agent.pid"),
        )
        .ok()?;
        let pid: i32 = content.lines().next()?.trim().parse().ok()?;
        (pid > 0).then_some(pid as u32)
    }
}

struct SmolVmInstance {
    manager: AgentManager,
    instance_id: InstanceId,
    image: ImageRef,
}

impl SmolVmInstance {
    fn prepare_image(&self, source: &ImageRef) -> Result<PreparedImage> {
        match source {
            ImageRef::Oci(reference) => image::prepare(&self.instance_id, reference),
            ImageRef::Local(_) => Err(WorkerError::Image(
                "local Podman image IDs require the Podman runtime".into(),
            )),
            local => resolve_local_image(local),
        }
    }

    fn finish_start(&self, reference: &str, launch: Option<ImageLaunch>, run: bool) -> Result<()> {
        let mut client = self.manager.connect()?;
        client.ping()?;
        client.pull(reference, PullOptions::new())?;
        if run {
            client.run_container_detached(workload_config(reference, &self.instance_id, launch))?;
        }
        Ok(())
    }
}

impl SandboxInstance for SmolVmInstance {
    fn try_connect_existing(&self) -> bool {
        self.manager.try_connect_existing().is_some()
    }

    fn validate_reuse(&self, spec: &SandboxSpec) -> Result<()> {
        let resources = resources(spec)?;
        if !self.manager.resources_match(resources) {
            return Err(WorkerError::InvalidSpec(format!(
                "running SmolVM {} has different resources",
                spec.instance_id
            )));
        }
        if !self.manager.mounts_match(&[]) {
            return Err(WorkerError::InvalidSpec(format!(
                "running SmolVM {} has host mounts not owned by this worker",
                spec.instance_id
            )));
        }
        if !self.manager.ports_match(&ports(spec)) {
            return Err(WorkerError::InvalidSpec(format!(
                "running SmolVM {} has different port mappings",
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
        let PreparedImage {
            reference,
            packed_layers_dir,
            launch,
        } = self.prepare_image(&spec.image)?;
        let features = LaunchFeatures {
            packed_layers_dir: Some(packed_layers_dir),
            ..Default::default()
        };
        self.manager
            .start_with_full_config(Vec::new(), ports(spec), resources(spec)?, features)?;
        if let Some(on_boot) = on_boot {
            on_boot(self.manager.child_pid().map(|pid| pid as u32));
        }
        self.finish_start(&reference, launch, true)?;
        wait_for_loopback_service(spec, "SmolVM")
    }

    fn reconnect(&self, spec: &SandboxSpec) -> Result<()> {
        let image = self.prepare_image(&spec.image)?;
        self.finish_start(&image.reference, None, false)?;
        wait_for_loopback_service(spec, "SmolVM")
    }

    fn stop(&self) -> Result<()> {
        self.manager.kill();
        Ok(())
    }

    fn release_image(&self) -> Result<()> {
        if let ImageRef::Oci(reference) = &self.image {
            let pid_file = smolvm::agent::vm_data_dir(self.instance_id.as_str()).join("agent.pid");
            match SmolVmBackend.process_alive(&self.instance_id) {
                Some(false) => {}
                None if !pid_file.exists() => {}
                _ => {
                    return Err(WorkerError::Image(
                        "SmolVM process is not confirmed absent; retaining Podman mount".into(),
                    ));
                }
            }
            image::release(&self.instance_id, reference)?;
        }
        Ok(())
    }

    fn cleanup_storage(&self) -> Result<()> {
        self.manager.cleanup_data_dir();
        Ok(())
    }

    fn detach(&self) {
        self.manager.detach();
    }
}

fn workload_config(
    reference: &str,
    instance_id: &InstanceId,
    launch: Option<ImageLaunch>,
) -> RunConfig {
    let mut config = RunConfig::new(reference, Vec::new())
        .with_persistent_overlay(Some(instance_id.to_string()));
    if let Some(launch) = launch {
        config.command = launch.command;
        config.env = launch.env;
        config.workdir = launch.workdir;
        config.user = launch.user;
    }
    config
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn image_defaults_are_forwarded_without_registry_access() {
        let launch = ImageLaunch {
            command: vec!["/app/server".into(), "--port=31337".into()],
            env: vec![("CONFIG".into(), "a=b".into())],
            workdir: Some("/app".into()),
            user: Some("1000:1000".into()),
        };
        let config = workload_config("local-dir:prepared", &"vm-one".into(), Some(launch));
        assert_eq!(config.command, ["/app/server", "--port=31337"]);
        assert_eq!(config.env, [("CONFIG".into(), "a=b".into())]);
        assert_eq!(config.workdir.as_deref(), Some("/app"));
        assert_eq!(config.user.as_deref(), Some("1000:1000"));
    }
}
