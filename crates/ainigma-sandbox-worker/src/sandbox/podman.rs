//! Hardened rootless Podman sandbox backend.
//!
//! The outer Linux VM is the accepted security boundary for the temporary
//! teaching deployment. Each participant still receives a distinct user, mount,
//! PID, IPC, UTS, cgroup, and network namespace with no capabilities, no host
//! mounts, a read-only root filesystem, bounded tmpfs, and loopback-only
//! publication.

use super::podman_cli::{CommandOutput, run_podman};
use super::{
    ListedSandbox, MANAGED_LABEL, SPEC_LABEL, SandboxBackend, SandboxInstance, spec_label,
    wait_for_loopback_service,
};
use crate::image::{validate_local_image_id, validate_oci_reference};
use crate::{
    ImageRef, InstanceId, IsolationProfile, Result, SandboxRuntime, SandboxSpec, WorkerError,
};
use serde::Deserialize;
use std::collections::BTreeMap;
use std::path::Path;
use std::time::Duration;

const INSTANCE_LABEL: &str = "io.ainigma.sandbox.instance";
const PROFILE_LABEL: &str = "io.ainigma.sandbox.profile";
const COMMAND_TIMEOUT: Duration = Duration::from_secs(30);
const IMAGE_TIMEOUT: Duration = Duration::from_secs(300);
const USER_NAMESPACE_SIZE: u32 = 65_536;
const SANDBOX_SUBID_BASE: u32 = 200_000;

pub struct PodmanBackend;

impl SandboxBackend for PodmanBackend {
    fn runtime(&self) -> SandboxRuntime {
        SandboxRuntime::Podman
    }

    fn attach(&self, name: &InstanceId) -> Result<Box<dyn SandboxInstance>> {
        native_linux()?;
        Ok(Box::new(PodmanInstance {
            instance_id: name.clone(),
        }))
    }

    fn list(&self) -> Result<Vec<ListedSandbox>> {
        native_linux()?;
        let output = command(
            &[
                "container",
                "ls",
                "--all",
                "--filter",
                &managed_filter(),
                "--format",
                "json",
            ],
            COMMAND_TIMEOUT,
        )?
        .success("container ls")?;
        let entries: Vec<ListContainer> = serde_json::from_str(&output)
            .map_err(|error| podman_error(format!("container ls response: {error}")))?;
        let mut sandboxes = Vec::with_capacity(entries.len());
        for entry in entries {
            if !is_managed(&entry.labels) {
                continue;
            }
            let Some(instance) = entry.labels.get(INSTANCE_LABEL) else {
                continue;
            };
            // Only accept labels that map back to the deterministic name. A
            // malformed or spoofed same-UID container is ignored.
            let id = InstanceId::from(instance.clone());
            if container_name(&id) == entry.names.first().map(String::as_str).unwrap_or_default() {
                sandboxes.push(ListedSandbox::new(
                    instance.clone(),
                    entry.labels.get(SPEC_LABEL).map(String::as_str),
                    Some(entry.state == "running"),
                ));
            }
        }
        Ok(sandboxes)
    }
}

fn managed_filter() -> String {
    format!("label={}={}", MANAGED_LABEL.0, MANAGED_LABEL.1)
}

fn is_managed(labels: &BTreeMap<String, String>) -> bool {
    labels.get(MANAGED_LABEL.0).map(String::as_str) == Some(MANAGED_LABEL.1)
}

struct PodmanInstance {
    instance_id: InstanceId,
}

impl SandboxInstance for PodmanInstance {
    fn try_connect_existing(&self) -> bool {
        inspect_owned_container(&self.instance_id)
            .ok()
            .flatten()
            .is_some_and(|container| container.state.running)
    }

    fn validate_reuse(&self, spec: &SandboxSpec) -> Result<()> {
        let container = inspect_owned_container(&self.instance_id)?.ok_or_else(|| {
            podman_error(format!(
                "container {} disappeared",
                container_name(&self.instance_id)
            ))
        })?;
        validate_container_spec(&container, spec)?;
        if !container.state.running {
            return Err(podman_error(format!(
                "container {} is not running",
                container_name(&self.instance_id)
            )));
        }
        Ok(())
    }

    fn provision(&self, spec: &SandboxSpec) -> Result<()> {
        validate_podman_spec(spec)?;
        let image = prepare_image(&spec.image)?;
        let name = container_name(&self.instance_id);
        // A stopped container of this lab is removed, never restarted.
        if let Some(container) = inspect_owned_container(&self.instance_id)? {
            if container.state.running {
                return Err(podman_error(format!(
                    "container {name} became running during provisioning"
                )));
            }
            command(&["rm", &name], COMMAND_TIMEOUT)?.success("rm")?;
        }
        ensure_network(spec)?;
        let args = create_arguments(spec, &image)?;
        command_owned(&args, COMMAND_TIMEOUT)?.success("create")?;
        command(&["start", &name], COMMAND_TIMEOUT)?.success("start")?;
        let running = inspect_owned_container(&self.instance_id)?
            .is_some_and(|container| container.state.running);
        if !running {
            return Err(podman_error(format!(
                "container {name} did not enter the running state"
            )));
        }
        wait_for_loopback_service(spec, "Podman")
    }

    fn reconnect(&self, spec: &SandboxSpec) -> Result<()> {
        self.validate_reuse(spec)?;
        wait_for_loopback_service(spec, "Podman")
    }

    fn stop(&self) -> Result<()> {
        let name = container_name(&self.instance_id);
        let Some(container) = inspect_owned_container(&self.instance_id)? else {
            return Ok(());
        };
        if !container.state.running {
            return Ok(());
        }
        let graceful = command(&["stop", "--time", "5", &name], COMMAND_TIMEOUT)?;
        if graceful.code != 0 {
            command(&["kill", &name], COMMAND_TIMEOUT)?.success("kill")?;
        }
        if inspect_owned_container(&self.instance_id)?
            .is_some_and(|container| container.state.running)
        {
            return Err(podman_error(format!(
                "container {name} remains running after stop"
            )));
        }
        Ok(())
    }

    fn cleanup_storage(&self) -> Result<()> {
        let name = container_name(&self.instance_id);
        if let Some(container) = inspect_owned_container(&self.instance_id)? {
            if container.state.running {
                return Err(podman_error(format!(
                    "refusing to remove running container {name}"
                )));
            }
            command(&["rm", &name], COMMAND_TIMEOUT)?.success("rm")?;
        }
        remove_owned_network(&self.instance_id)
    }
}

fn native_linux() -> Result<()> {
    if cfg!(target_os = "linux") {
        Ok(())
    } else {
        Err(WorkerError::InvalidSpec(
            "the production Podman backend requires a native Linux host".into(),
        ))
    }
}

fn validate_podman_spec(spec: &SandboxSpec) -> Result<()> {
    if spec.runtime != SandboxRuntime::Podman {
        return Err(WorkerError::InvalidSpec(format!(
            "Podman backend cannot start {:?} specification",
            spec.runtime
        )));
    }
    if spec.resources.network {
        return Err(WorkerError::InvalidSpec(
            "the Podman teaching profile forbids external container networking".into(),
        ));
    }
    if matches!(spec.image, ImageRef::RootfsDir(_)) {
        return Err(WorkerError::InvalidSpec(
            "Podman requires an OCI reference, local image ID, or image archive".into(),
        ));
    }
    Ok(())
}

fn prepare_image(image: &ImageRef) -> Result<String> {
    match image {
        ImageRef::Oci(reference) => {
            validate_oci_reference(reference)?;
            let exists = command(&["image", "exists", reference], COMMAND_TIMEOUT)?;
            match exists.code {
                0 => {}
                1 => {
                    command(&["pull", "--quiet", reference], IMAGE_TIMEOUT)?.success("pull")?;
                }
                _ => return Err(podman_error(exists.stderr.trim().to_owned())),
            }
            Ok(reference.clone())
        }
        ImageRef::Local(reference) => {
            validate_local_image_id(reference)?;
            let exists = command(&["image", "exists", reference], COMMAND_TIMEOUT)?;
            match exists.code {
                0 => Ok(reference.clone()),
                1 => Err(podman_error(format!(
                    "local image {reference} is not present in this Podman store"
                ))),
                _ => Err(podman_error(exists.stderr.trim().to_owned())),
            }
        }
        ImageRef::Tar(path) => load_archive(path),
        ImageRef::RootfsDir(_) => Err(WorkerError::InvalidSpec(
            "Podman cannot start an unpacked rootfs directory".into(),
        )),
    }
}

fn load_archive(path: &Path) -> Result<String> {
    let path = path
        .to_str()
        .ok_or_else(|| WorkerError::InvalidSpec("image archive path is not UTF-8".into()))?;
    let output = command(&["load", "--input", path], IMAGE_TIMEOUT)?.success("load")?;
    let mut loaded = output.lines().filter_map(|line| {
        ["Loaded image: ", "Loaded image(s): ", "Loaded image ID: "]
            .into_iter()
            .find_map(|prefix| line.trim().strip_prefix(prefix))
            .map(str::trim)
            .filter(|value| !value.is_empty())
    });
    let reference = loaded
        .next()
        .ok_or_else(|| podman_error("podman load did not report an image identity"))?;
    if loaded.next().is_some() {
        return Err(WorkerError::InvalidSpec(
            "image archive must contain exactly one image".into(),
        ));
    }
    let inspect = command(
        &["image", "inspect", "--format", "{{.ID}}", reference],
        COMMAND_TIMEOUT,
    )?
    .success("image inspect")?;
    loaded_image_id(&inspect)
}

/// The full image ID `podman image inspect` reports: Podman prints the bare
/// 64-digit hex ID, Docker-compatible output a `sha256:` prefix. Podman
/// resolves the bare full ID exactly, so it is what the sandbox is created from.
fn loaded_image_id(inspect: &str) -> Result<String> {
    let id = inspect.trim();
    let hex = id.strip_prefix("sha256:").unwrap_or(id);
    if hex.len() != 64
        || !hex
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
    {
        return Err(podman_error("podman returned an invalid loaded image ID"));
    }
    Ok(hex.to_owned())
}

fn create_arguments(spec: &SandboxSpec, image: &str) -> Result<Vec<String>> {
    let service = spec.service.as_ref().ok_or_else(|| {
        WorkerError::InvalidSpec("Podman challenge sandbox requires one TCP service".into())
    })?;
    let host_port = service.host_port.ok_or_else(|| {
        WorkerError::InvalidSpec("Podman challenge sandbox requires an allocated host port".into())
    })?;
    let instance_id = spec.instance_id();
    let name = container_name(&instance_id);
    let memory = format!("{}m", spec.resources.memory_mib);
    let cpus = spec.resources.cpus.to_string();
    let recorded = spec_label(spec)?;
    let profile = profile_name(spec.isolation);
    let mut args = vec![
        "create".into(),
        "--name".into(),
        name,
        "--pull=never".into(),
        "--restart=no".into(),
        format!("--uidmap=0:{SANDBOX_SUBID_BASE}:{USER_NAMESPACE_SIZE}"),
        format!("--gidmap=0:{SANDBOX_SUBID_BASE}:{USER_NAMESPACE_SIZE}"),
        "--cap-drop=ALL".into(),
        "--read-only".into(),
        "--read-only-tmpfs=false".into(),
        "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size=64m,mode=1777".into(),
        "--tmpfs=/run:rw,noexec,nosuid,nodev,size=16m,mode=0755".into(),
        "--ipc=private".into(),
        "--pid=private".into(),
        "--uts=private".into(),
        "--cgroupns=private".into(),
        "--memory".into(),
        memory.clone(),
        "--memory-swap".into(),
        memory,
        "--cpus".into(),
        cpus,
        // RLIMIT_NPROC would count unrelated processes owned by the rootless host UID.
        // The container cgroup provides the intended per-sandbox task bound.
        "--pids-limit=128".into(),
        "--ulimit=nofile=256:256".into(),
        "--ulimit=core=0:0".into(),
        "--log-driver=k8s-file".into(),
        "--log-opt=max-size=1mb".into(),
        "--stop-timeout=5".into(),
        "--network".into(),
        network_name(&instance_id),
        "--publish".into(),
        format!("127.0.0.1:{host_port}:{}/tcp", service.guest_port),
        "--label".into(),
        format!("{}={}", MANAGED_LABEL.0, MANAGED_LABEL.1),
        "--label".into(),
        format!("{INSTANCE_LABEL}={instance_id}"),
        "--label".into(),
        format!("{SPEC_LABEL}={recorded}"),
        "--label".into(),
        format!("{PROFILE_LABEL}={profile}"),
    ];
    if spec.isolation == IsolationProfile::Standard {
        args.push("--security-opt=no-new-privileges".into());
    }
    args.push(image.to_owned());
    Ok(args)
}

fn ensure_network(spec: &SandboxSpec) -> Result<()> {
    let instance_id = spec.instance_id();
    let name = network_name(&instance_id);
    let exists = command(&["network", "exists", &name], COMMAND_TIMEOUT)?;
    match exists.code {
        0 => validate_owned_network(&instance_id),
        1 => {
            command(
                &[
                    "network",
                    "create",
                    "--internal",
                    "--disable-dns",
                    "--opt",
                    "isolate=strict",
                    "--label",
                    &format!("{}={}", MANAGED_LABEL.0, MANAGED_LABEL.1),
                    "--label",
                    &format!("{INSTANCE_LABEL}={instance_id}"),
                    &name,
                ],
                COMMAND_TIMEOUT,
            )?
            .success("network create")?;
            validate_owned_network(&instance_id)
        }
        _ => Err(podman_error(exists.stderr.trim().to_owned())),
    }
}

fn validate_owned_network(instance_id: &InstanceId) -> Result<()> {
    let name = network_name(instance_id);
    let text =
        command(&["network", "inspect", &name], COMMAND_TIMEOUT)?.success("network inspect")?;
    let entries: Vec<NetworkInspect> = serde_json::from_str(&text)
        .map_err(|error| podman_error(format!("network inspect response: {error}")))?;
    let network = entries
        .as_slice()
        .first()
        .filter(|_| entries.len() == 1)
        .ok_or_else(|| podman_error("network inspect must return exactly one object"))?;
    if !is_managed(&network.labels)
        || network.labels.get(INSTANCE_LABEL).map(String::as_str) != Some(instance_id.as_str())
        || !network.internal
        || network.dns_enabled
    {
        return Err(podman_error(format!(
            "network {name} is not the expected worker-owned internal network"
        )));
    }
    Ok(())
}

fn remove_owned_network(instance_id: &InstanceId) -> Result<()> {
    let name = network_name(instance_id);
    let exists = command(&["network", "exists", &name], COMMAND_TIMEOUT)?;
    match exists.code {
        1 => Ok(()),
        0 => {
            validate_owned_network(instance_id)?;
            command(&["network", "rm", &name], COMMAND_TIMEOUT)?.success("network rm")?;
            Ok(())
        }
        _ => Err(podman_error(exists.stderr.trim().to_owned())),
    }
}

fn inspect_owned_container(instance_id: &InstanceId) -> Result<Option<ContainerInspect>> {
    let name = container_name(instance_id);
    let exists = command(&["container", "exists", &name], COMMAND_TIMEOUT)?;
    match exists.code {
        1 => return Ok(None),
        0 => {}
        _ => return Err(podman_error(exists.stderr.trim().to_owned())),
    }
    let text =
        command(&["container", "inspect", &name], COMMAND_TIMEOUT)?.success("container inspect")?;
    let entries: Vec<ContainerInspect> = serde_json::from_str(&text)
        .map_err(|error| podman_error(format!("container inspect response: {error}")))?;
    if entries.len() != 1 {
        return Err(podman_error(
            "container inspect must return exactly one object",
        ));
    }
    let container = entries.into_iter().next().expect("length checked");
    if !is_managed(&container.config.labels)
        || container
            .config
            .labels
            .get(INSTANCE_LABEL)
            .map(String::as_str)
            != Some(instance_id.as_str())
    {
        return Err(podman_error(format!(
            "container {name} is not owned by this worker instance"
        )));
    }
    Ok(Some(container))
}

fn validate_container_spec(container: &ContainerInspect, spec: &SandboxSpec) -> Result<()> {
    let labels = &container.config.labels;
    let recorded = ListedSandbox::new(
        spec.instance_id().as_str(),
        labels.get(SPEC_LABEL).map(String::as_str),
        None,
    )
    .spec;
    if recorded.as_ref() != Some(spec)
        || labels.get(PROFILE_LABEL).map(String::as_str) != Some(profile_name(spec.isolation))
    {
        return Err(WorkerError::InvalidSpec(format!(
            "existing Podman container {} has a different immutable specification",
            container_name(&spec.instance_id())
        )));
    }
    Ok(())
}

fn profile_name(profile: IsolationProfile) -> &'static str {
    match profile {
        IsolationProfile::Standard => "standard",
        IsolationProfile::SetuidExercise => "setuid-exercise",
    }
}

fn container_name(instance_id: &InstanceId) -> String {
    format!("ainigma-sandbox-{instance_id}")
}

fn network_name(instance_id: &InstanceId) -> String {
    format!("ainigma-net-{instance_id}")
}

fn command(args: &[&str], timeout: Duration) -> Result<CommandOutput> {
    run_podman(args, timeout).map_err(as_podman_error)
}

fn command_owned(args: &[String], timeout: Duration) -> Result<CommandOutput> {
    let borrowed: Vec<&str> = args.iter().map(String::as_str).collect();
    command(&borrowed, timeout)
}

fn as_podman_error(error: WorkerError) -> WorkerError {
    match error {
        WorkerError::SandboxRuntime { .. } => error,
        other => podman_error(other.to_string()),
    }
}

fn podman_error(detail: impl Into<String>) -> WorkerError {
    WorkerError::SandboxRuntime {
        runtime: "Podman",
        detail: detail.into(),
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ContainerInspect {
    config: ContainerConfig,
    state: ContainerState,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ContainerConfig {
    #[serde(default)]
    labels: BTreeMap<String, String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ContainerState {
    running: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ListContainer {
    #[serde(default)]
    labels: BTreeMap<String, String>,
    #[serde(default)]
    names: Vec<String>,
    #[serde(default)]
    state: String,
}

#[derive(Deserialize)]
struct NetworkInspect {
    #[serde(default)]
    labels: BTreeMap<String, String>,
    internal: bool,
    dns_enabled: bool,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{LabId, ResourceSpec, ServiceSpec};
    use std::path::PathBuf;
    use uuid::Uuid;

    fn spec(profile: IsolationProfile) -> SandboxSpec {
        SandboxSpec {
            lab: LabId {
                instance: Uuid::from_u128(1),
                incarnation: Uuid::from_u128(2),
            },
            runtime: SandboxRuntime::Podman,
            isolation: profile,
            image: ImageRef::Tar(PathBuf::from("/artifacts/task.tar")),
            resources: ResourceSpec::default(),
            service: Some(ServiceSpec {
                guest_port: 31337,
                host_port: Some(40000),
            }),
        }
    }

    #[test]
    fn loaded_image_id_accepts_only_a_full_image_id() {
        let hex = "581e82de28cd2cbe013ba12ca10dbb4e5cfbacd136481b1846e82cfea2146f33";
        assert_eq!(loaded_image_id(&format!("{hex}\n")).unwrap(), hex);
        assert_eq!(loaded_image_id(&format!("sha256:{hex}")).unwrap(), hex);
        for invalid in [
            "",
            "581e82de28cd",
            "sha256:",
            &hex.to_uppercase(),
            &format!("{hex}0"),
        ] {
            assert!(loaded_image_id(invalid).is_err(), "accepted {invalid:?}");
        }
    }

    #[test]
    fn standard_profile_has_all_required_containment() {
        let args = create_arguments(&spec(IsolationProfile::Standard), "sha256:image").unwrap();
        for required in [
            "--cap-drop=ALL",
            "--read-only",
            "--security-opt=no-new-privileges",
            "--pids-limit=128",
        ] {
            assert!(args.iter().any(|arg| arg == required), "missing {required}");
        }
        assert!(args.iter().any(|arg| arg == "127.0.0.1:40000:31337/tcp"));
        assert!(!args.iter().any(|arg| arg == "--privileged"));
    }

    #[test]
    fn setuid_profile_omits_no_new_privileges_but_keeps_other_containment() {
        let standard = create_arguments(&spec(IsolationProfile::Standard), "sha256:image").unwrap();
        let setuid =
            create_arguments(&spec(IsolationProfile::SetuidExercise), "sha256:image").unwrap();
        let nnp = "--security-opt=no-new-privileges".to_string();
        assert!(standard.contains(&nnp));
        assert!(!setuid.contains(&nnp));
        for required in [
            "--cap-drop=ALL",
            "--read-only",
            "--pids-limit=128",
            "--cgroupns=private",
        ] {
            assert!(
                setuid.iter().any(|arg| arg == required),
                "missing {required}"
            );
        }
        assert!(!setuid.iter().any(|arg| arg == "--privileged"));
        assert!(!setuid.iter().any(|arg| arg.starts_with("--ulimit=nproc=")));
    }

    #[test]
    fn the_container_records_its_specification() {
        let spec = spec(IsolationProfile::Standard);
        let args = create_arguments(&spec, "sha256:image").unwrap();
        let recorded = format!("{SPEC_LABEL}={}", spec_label(&spec).unwrap());
        assert!(args.contains(&recorded));
        let instance = format!("{INSTANCE_LABEL}={}", spec.instance_id());
        assert!(args.contains(&instance));
    }

    #[test]
    fn reuse_requires_the_recorded_spec_and_profile() {
        let spec = spec(IsolationProfile::Standard);
        let container = |labels: &[(&str, String)]| ContainerInspect {
            config: ContainerConfig {
                labels: labels
                    .iter()
                    .map(|(key, value)| (key.to_string(), value.clone()))
                    .collect(),
            },
            state: ContainerState { running: true },
        };
        let recorded = (SPEC_LABEL, spec_label(&spec).unwrap());
        let profile = (PROFILE_LABEL, "standard".to_string());
        assert!(
            validate_container_spec(&container(&[recorded.clone(), profile.clone()]), &spec)
                .is_ok()
        );
        let mut other = spec.clone();
        other.resources.memory_mib += 1;
        assert!(
            validate_container_spec(&container(&[recorded.clone(), profile.clone()]), &other)
                .is_err()
        );
        let setuid = (PROFILE_LABEL, "setuid-exercise".to_string());
        assert!(validate_container_spec(&container(&[recorded, setuid]), &spec).is_err());
        assert!(validate_container_spec(&container(&[profile]), &spec).is_err());
    }

    #[cfg(target_os = "linux")]
    #[test]
    #[ignore = "requires rootless Podman and AINIGMA_PODMAN_TEST_IMAGE with a digest-pinned TCP service on port 31337"]
    fn real_rootless_podman_lifecycle_is_recoverable_and_removable() {
        let reference = std::env::var("AINIGMA_PODMAN_TEST_IMAGE")
            .expect("set AINIGMA_PODMAN_TEST_IMAGE to a digest-pinned TCP service on port 31337");
        validate_oci_reference(&reference).expect("digest-pinned image");
        let listener = (crate::PORT_RANGE_START..crate::PORT_RANGE_START + crate::PORT_RANGE_SIZE)
            .find_map(|port| {
                std::net::TcpListener::bind(("127.0.0.1", port))
                    .ok()
                    .map(|listener| (port, listener))
            })
            .expect("free reserved port");
        let host_port = listener.0;
        drop(listener.1);
        let mut spec = spec(IsolationProfile::Standard);
        spec.lab.instance = Uuid::new_v4();
        spec.image = ImageRef::Oci(reference);
        spec.service.as_mut().expect("service").host_port = Some(host_port);
        let backend = PodmanBackend;
        let instance = backend.attach(&spec.instance_id()).expect("attach");
        let result = (|| -> Result<()> {
            instance.provision(&spec)?;
            assert!(
                backend
                    .list()?
                    .iter()
                    .any(|listed| listed.spec.as_ref() == Some(&spec))
            );
            assert!(instance.try_connect_existing());
            instance.validate_reuse(&spec)?;
            instance.stop()?;
            instance.cleanup_storage()?;
            assert!(!instance.try_connect_existing());
            Ok(())
        })();
        let _ = instance.stop();
        let cleanup = instance.cleanup_storage();
        result.expect("real Podman lifecycle");
        cleanup.expect("idempotent Podman cleanup");
    }
}
