//! Hardened rootless Podman sandbox backend.
//!
//! The outer Linux VM is the accepted security boundary for the temporary
//! teaching deployment. Each participant still receives a distinct user, mount,
//! PID, IPC, UTS, cgroup, and network namespace with no capabilities, no host
//! mounts, a read-only root filesystem, bounded tmpfs, and loopback-only
//! publication.

use super::podman_cli::{CommandOutput, run_podman};
use super::{
    DEV_PODMAN, ListedSandbox, MANAGED_LABEL, SPEC_LABEL, SandboxBackend, SandboxInstance,
    spec_label, wait_for_loopback_service,
};
use crate::image::{validate_local_image_id, validate_oci_reference};
use crate::sandbox::POLICY;
use crate::{
    ImageRef, InstanceId, IsolationProfile, Result, SandboxRuntime, SandboxSpec, WorkerError,
};
use serde::Deserialize;
use std::collections::BTreeMap;
use std::path::Path;
use std::time::Duration;

const INSTANCE_LABEL: &str = "io.ainigma.sandbox.instance";
const PROFILE_LABEL: &str = "io.ainigma.sandbox.profile";
const USER_NAMESPACE_SIZE: u32 = 65_536;

/// A shared rootless engine is partitioned by Compose project. The default
/// development stack retains its original label and resource names.
struct EngineScope {
    owner: String,
    prefix: String,
}

impl EngineScope {
    fn configured() -> Result<Self> {
        if !DEV_PODMAN {
            return Ok(Self::legacy());
        }
        match std::env::var("AINIGMA_SANDBOX_DEV_PROJECT") {
            Ok(project) => Self::development(&project),
            Err(std::env::VarError::NotPresent) => Ok(Self::legacy()),
            Err(_) => Err(WorkerError::InvalidSpec(
                "invalid AINIGMA_SANDBOX_DEV_PROJECT".into(),
            )),
        }
    }

    fn legacy() -> Self {
        Self {
            owner: MANAGED_LABEL.1.to_owned(),
            prefix: String::new(),
        }
    }

    fn development(project: &str) -> Result<Self> {
        if project.is_empty()
            || project.len() > 63
            || !project.as_bytes()[0].is_ascii_alphanumeric()
            || !project
                .bytes()
                .all(|byte| matches!(byte, b'a'..=b'z' | b'0'..=b'9' | b'_' | b'-'))
        {
            return Err(WorkerError::InvalidSpec(
                "invalid AINIGMA_SANDBOX_DEV_PROJECT".into(),
            ));
        }
        if project == "ainigma-dev" {
            return Ok(Self::legacy());
        }
        Ok(Self {
            owner: format!("{}.{project}", MANAGED_LABEL.1),
            prefix: format!("{project}-"),
        })
    }

    fn label(&self) -> String {
        format!("{}={}", MANAGED_LABEL.0, self.owner)
    }

    fn owns(&self, labels: &BTreeMap<String, String>) -> bool {
        labels.get(MANAGED_LABEL.0) == Some(&self.owner)
    }

    fn container_name(&self, id: &InstanceId) -> String {
        format!("ainigma-sandbox-{}{id}", self.prefix)
    }

    fn network_name(&self, id: &InstanceId) -> String {
        format!("ainigma-net-{}{id}", self.prefix)
    }
}

pub struct PodmanBackend;

impl SandboxBackend for PodmanBackend {
    fn runtime(&self) -> SandboxRuntime {
        SandboxRuntime::Podman
    }

    fn attach(&self, name: &InstanceId) -> Result<Box<dyn SandboxInstance>> {
        native_linux()?;
        Ok(Box::new(PodmanInstance {
            instance_id: name.clone(),
            scope: EngineScope::configured()?,
        }))
    }

    fn list(&self) -> Result<Vec<ListedSandbox>> {
        native_linux()?;
        let scope = EngineScope::configured()?;
        let output = command(
            &[
                "container",
                "ls",
                "--all",
                "--filter",
                &format!("label={}", scope.label()),
                "--format",
                "json",
            ],
            POLICY.command,
        )?
        .success("container ls")?;
        let entries: Vec<ListContainer> = serde_json::from_str(&output)
            .map_err(|error| podman_error(format!("container ls response: {error}")))?;
        Ok(entries
            .iter()
            .filter_map(|entry| entry.listed(&scope))
            .collect())
    }
}

struct PodmanInstance {
    scope: EngineScope,
    instance_id: InstanceId,
}

impl SandboxInstance for PodmanInstance {
    fn try_connect_existing(&self) -> bool {
        inspect_owned_container(self)
            .ok()
            .flatten()
            .is_some_and(|container| container.state.running)
    }

    fn validate_reuse(&self, spec: &SandboxSpec) -> Result<()> {
        validate_podman_spec(spec)?;
        let container = inspect_owned_container(self)?.ok_or_else(|| {
            podman_error(format!(
                "container {} disappeared",
                self.scope.container_name(&self.instance_id)
            ))
        })?;
        validate_container_spec(&container, spec)?;
        if !container.state.running {
            return Err(podman_error(format!(
                "container {} is not running",
                self.scope.container_name(&self.instance_id)
            )));
        }
        Ok(())
    }

    fn provision(&self, spec: &SandboxSpec) -> Result<()> {
        validate_podman_spec(spec)?;
        let image = prepare_image(&spec.image)?;
        let name = self.scope.container_name(&self.instance_id);
        // A stopped container of this lab is removed, never restarted.
        if let Some(container) = inspect_owned_container(self)? {
            if container.state.running {
                return Err(podman_error(format!(
                    "container {name} became running during provisioning"
                )));
            }
            command(&["rm", &name], POLICY.command)?.success("rm")?;
        }
        ensure_network(self)?;
        let args = create_arguments(&self.scope, spec, &image)?;
        command_owned(&args, create_timeout(spec.isolation)?)?.success("create")?;
        spec.isolation.remaining()?;
        command(&["start", &name], POLICY.command)?.success("start")?;
        self.reconnect(spec)
    }

    fn reconnect(&self, spec: &SandboxSpec) -> Result<()> {
        self.validate_reuse(spec)?;
        wait_for_loopback_service(spec, "Podman")
    }

    fn stop(&self) -> Result<()> {
        let name = self.scope.container_name(&self.instance_id);
        let Some(container) = inspect_owned_container(self)? else {
            return Ok(());
        };
        if !container.state.running {
            return Ok(());
        }
        let graceful = command(&["stop", "--time", "5", &name], POLICY.command)?;
        if graceful.code != 0 {
            command(&["kill", &name], POLICY.command)?.success("kill")?;
        }
        if inspect_owned_container(self)?.is_some_and(|container| container.state.running) {
            return Err(podman_error(format!(
                "container {name} remains running after stop"
            )));
        }
        Ok(())
    }

    fn cleanup_storage(&self) -> Result<()> {
        let name = self.scope.container_name(&self.instance_id);
        if let Some(container) = inspect_owned_container(self)? {
            if container.state.running {
                return Err(podman_error(format!(
                    "refusing to remove running container {name}"
                )));
            }
            command(&["rm", &name], POLICY.command)?.success("rm")?;
        }
        remove_owned_network(self)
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
    spec.validate()?;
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
            let exists = command(&["image", "exists", reference], POLICY.command)?;
            match exists.code {
                0 => {}
                1 => {
                    command(&["pull", "--quiet", reference], POLICY.image)?.success("pull")?;
                }
                _ => return Err(podman_error(exists.stderr.trim().to_owned())),
            }
            Ok(reference.clone())
        }
        ImageRef::Local(reference) => {
            validate_local_image_id(reference)?;
            let exists = command(&["image", "exists", reference], POLICY.command)?;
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
    let output = command(&["load", "--input", path], POLICY.image)?.success("load")?;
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
        POLICY.command,
    )?
    .success("image inspect")?;
    loaded_image_id(&inspect).map(str::to_owned)
}

/// The full image ID `podman image inspect` reports: Podman prints the bare
/// 64-digit hex ID, Docker-compatible output a `sha256:` prefix. Podman
/// resolves the bare full ID exactly, so it is what the sandbox is created from.
fn loaded_image_id(inspect: &str) -> Result<&str> {
    let id = inspect.trim();
    let hex = id.strip_prefix("sha256:").unwrap_or(id);
    if hex.len() != 64
        || !hex
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
    {
        return Err(podman_error("podman returned an invalid loaded image ID"));
    }
    Ok(hex)
}

fn create_timeout(isolation: IsolationProfile) -> Result<Duration> {
    Ok(isolation
        .remaining()?
        .map_or(POLICY.create, |left| left.min(POLICY.create)))
}

fn create_arguments(scope: &EngineScope, spec: &SandboxSpec, image: &str) -> Result<Vec<String>> {
    let service = spec.service.as_ref().ok_or_else(|| {
        WorkerError::InvalidSpec("Podman challenge sandbox requires one TCP service".into())
    })?;
    let host_port = service.allocated_port()?;
    let instance_id = spec.instance_id();
    let name = scope.container_name(&instance_id);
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
        "--cap-drop=ALL".into(),
        "--read-only".into(),
        "--read-only-tmpfs=false".into(),
        format!(
            "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size={}m,mode=1777",
            POLICY.tmp_mib
        ),
        format!(
            "--tmpfs=/run:rw,noexec,nosuid,nodev,size={}m,mode=0755",
            POLICY.run_mib
        ),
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
        // The cgroup limits tasks across all UIDs in this sandbox.
        format!("--pids-limit={}", POLICY.pids),
        format!("--ulimit=nofile={0}:{0}", POLICY.nofile),
        "--ulimit=core=0:0".into(),
        "--stop-timeout=5".into(),
        "--network".into(),
        scope.network_name(&instance_id),
        "--publish".into(),
        format!("127.0.0.1:{host_port}:{}/tcp", service.guest_port),
        "--label".into(),
        scope.label(),
        "--label".into(),
        format!("{INSTANCE_LABEL}={instance_id}"),
        "--label".into(),
        format!("{SPEC_LABEL}={recorded}"),
        "--label".into(),
        format!("{PROFILE_LABEL}={profile}"),
    ];
    if DEV_PODMAN {
        // The shared developer engine may have only one subordinate block.
        // Intermediate ID 0 is the host user, so start at 1.
        args.extend([
            format!("--uidmap=0:1:{USER_NAMESPACE_SIZE}"),
            format!("--gidmap=0:1:{USER_NAMESPACE_SIZE}"),
        ]);
    } else {
        // Let Podman reserve a distinct block until removal. Exhaustion must fail creation.
        args.push(format!("--userns=auto:size={USER_NAMESPACE_SIZE}"));
    }
    if spec.isolation != IsolationProfile::SetuidExercise {
        args.push("--security-opt=no-new-privileges".into());
    }
    if let IsolationProfile::RangeHttp { deadline_epoch } = spec.isolation {
        let timeout = spec
            .isolation
            .remaining()?
            .expect("range profile")
            .as_secs();
        if timeout == 0 || timeout > u64::from(u32::MAX) {
            // A zero timeout disables Podman's independent limit.
            return Err(WorkerError::InvalidSpec("invalid range lifetime".into()));
        }
        args.extend([
            "--user=65532:65532".into(),
            "--log-driver=none".into(),
            "--http-proxy=false".into(),
            "--no-hosts".into(),
            "--dns=none".into(),
            "--image-volume=ignore".into(),
            "--no-healthcheck".into(),
            format!("--timeout={timeout}"),
            format!("--env=AINIGMA_DEADLINE_EPOCH={deadline_epoch}"),
        ]);
    } else {
        args.extend([
            "--log-driver=k8s-file".into(),
            "--log-opt=max-size=1mb".into(),
        ]);
    }
    args.push(image.to_owned());
    Ok(args)
}

fn ensure_network(instance: &PodmanInstance) -> Result<()> {
    let instance_id = &instance.instance_id;
    let name = instance.scope.network_name(instance_id);
    let exists = command(&["network", "exists", &name], POLICY.command)?;
    match exists.code {
        0 => validate_owned_network(instance),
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
                    &instance.scope.label(),
                    "--label",
                    &format!("{INSTANCE_LABEL}={instance_id}"),
                    &name,
                ],
                POLICY.command,
            )?
            .success("network create")?;
            validate_owned_network(instance)
        }
        _ => Err(podman_error(exists.stderr.trim().to_owned())),
    }
}

fn validate_owned_network(instance: &PodmanInstance) -> Result<()> {
    let instance_id = &instance.instance_id;
    let name = instance.scope.network_name(instance_id);
    let text =
        command(&["network", "inspect", &name], POLICY.command)?.success("network inspect")?;
    let entries: Vec<NetworkInspect> = serde_json::from_str(&text)
        .map_err(|error| podman_error(format!("network inspect response: {error}")))?;
    let network = entries
        .as_slice()
        .first()
        .filter(|_| entries.len() == 1)
        .ok_or_else(|| podman_error("network inspect must return exactly one object"))?;
    if !instance.scope.owns(&network.labels)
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

fn remove_owned_network(instance: &PodmanInstance) -> Result<()> {
    let name = instance.scope.network_name(&instance.instance_id);
    let exists = command(&["network", "exists", &name], POLICY.command)?;
    match exists.code {
        1 => Ok(()),
        0 => {
            validate_owned_network(instance)?;
            command(&["network", "rm", &name], POLICY.command)?.success("network rm")?;
            Ok(())
        }
        _ => Err(podman_error(exists.stderr.trim().to_owned())),
    }
}

fn inspect_owned_container(instance: &PodmanInstance) -> Result<Option<ContainerInspect>> {
    let instance_id = &instance.instance_id;
    let name = instance.scope.container_name(instance_id);
    let exists = command(&["container", "exists", &name], POLICY.command)?;
    match exists.code {
        1 => return Ok(None),
        0 => {}
        _ => return Err(podman_error(exists.stderr.trim().to_owned())),
    }
    let text =
        command(&["container", "inspect", &name], POLICY.command)?.success("container inspect")?;
    let entries: Vec<ContainerInspect> = serde_json::from_str(&text)
        .map_err(|error| podman_error(format!("container inspect response: {error}")))?;
    if entries.len() != 1 {
        return Err(podman_error(
            "container inspect must return exactly one object",
        ));
    }
    let container = entries.into_iter().next().expect("length checked");
    if !instance.scope.owns(&container.config.labels)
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

/// Inventory and reconnect must agree about identity. Keep a conflicting
/// container visible by name for cleanup, but never adopt its specification.
fn listed_container(
    name: &str,
    labels: &BTreeMap<String, String>,
    image_id: &str,
    running: bool,
) -> ListedSandbox {
    let mut listed = ListedSandbox::new(
        name,
        labels.get(SPEC_LABEL).map(String::as_str),
        Some(running),
    );
    listed.spec = listed.spec.filter(|spec| {
        if labels.get(PROFILE_LABEL).map(String::as_str) != Some(profile_name(spec.isolation)) {
            return false;
        }
        match &spec.image {
            ImageRef::Local(expected) => loaded_image_id(image_id)
                .is_ok_and(|id| expected.strip_prefix("sha256:") == Some(id)),
            _ => !matches!(spec.isolation, IsolationProfile::RangeHttp { .. }),
        }
    });
    listed
}

fn validate_container_spec(container: &ContainerInspect, spec: &SandboxSpec) -> Result<()> {
    let listed = listed_container(
        spec.instance_id().as_str(),
        &container.config.labels,
        &container.image,
        container.state.running,
    );
    if listed.spec.as_ref() != Some(spec) {
        return Err(WorkerError::InvalidSpec(format!(
            "existing Podman container {} has a different immutable specification",
            spec.instance_id()
        )));
    }
    Ok(())
}

fn profile_name(profile: IsolationProfile) -> &'static str {
    match profile {
        IsolationProfile::Standard => "standard",
        IsolationProfile::SetuidExercise => "setuid-exercise",
        IsolationProfile::RangeHttp { .. } => "range-http-v1",
    }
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
    #[serde(default)]
    image: String,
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
    // Unlike Image (a display name), ImageID is the actual local image.
    #[serde(default, rename = "ImageID")]
    image_id: String,
    #[serde(default)]
    labels: BTreeMap<String, String>,
    #[serde(default)]
    names: Vec<String>,
    #[serde(default)]
    state: String,
}

impl ListContainer {
    fn listed(&self, scope: &EngineScope) -> Option<ListedSandbox> {
        let instance = self.labels.get(INSTANCE_LABEL)?;
        // Only accept labels that map back to the deterministic name.
        if !scope.owns(&self.labels)
            || self.names.first()? != &scope.container_name(&InstanceId::from(instance.as_str()))
        {
            return None;
        }
        Some(listed_container(
            instance,
            &self.labels,
            &self.image_id,
            self.state == "running",
        ))
    }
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
                readiness: Default::default(),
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
    fn podman_inventory_matches_the_selected_engine() {
        let args = create_arguments(
            &EngineScope::legacy(),
            &spec(IsolationProfile::Standard),
            "sha256:image",
        )
        .unwrap();
        let (owner, other) = if DEV_PODMAN {
            ("dev-v1", "v1")
        } else {
            ("v1", "dev-v1")
        };
        let key = "io.ainigma.sandbox.managed";
        let scope = EngineScope::legacy();
        assert_eq!(scope.label(), format!("{key}={owner}"));
        assert!(args.contains(&format!("{key}={owner}")));
        assert!(scope.owns(&BTreeMap::from([(key.into(), owner.into())])));
        assert!(!scope.owns(&BTreeMap::from([(key.into(), other.into())])));
    }

    fn assert_user_namespace(args: &[String]) {
        let mappings = args
            .iter()
            .map(String::as_str)
            .filter(|arg| {
                arg.starts_with("--userns")
                    || arg.starts_with("--uidmap")
                    || arg.starts_with("--gidmap")
            })
            .collect::<Vec<_>>();
        if cfg!(all(feature = "dev-podman", not(feature = "smolvm"))) {
            assert_eq!(mappings, ["--uidmap=0:1:65536", "--gidmap=0:1:65536"]);
        } else {
            assert_eq!(mappings, ["--userns=auto:size=65536"]);
        }
    }

    #[test]
    fn sibling_projects_have_disjoint_inventory_even_for_the_same_instance() {
        let spec = spec(IsolationProfile::Standard);
        let id = spec.instance_id();
        let teaching = EngineScope::development("ainigma-dev").unwrap();
        let range = EngineScope::development("range-test-1234").unwrap();
        let other = EngineScope::development("range-test-12345").unwrap();
        assert_eq!(teaching.label(), EngineScope::legacy().label());
        assert_eq!(
            teaching.container_name(&id),
            format!("ainigma-sandbox-{id}")
        );
        assert_eq!(teaching.network_name(&id), format!("ainigma-net-{id}"));
        let labels = BTreeMap::from([
            (MANAGED_LABEL.0.into(), range.owner.clone()),
            (INSTANCE_LABEL.into(), id.to_string()),
        ]);
        assert!(range.owns(&labels));
        let args = create_arguments(&range, &spec, "sha256:image").unwrap();
        assert!(args.contains(&range.label()));
        assert!(args.contains(&range.container_name(&id)));
        assert!(args.contains(&range.network_name(&id)));
        for foreign in [teaching, other] {
            assert!(!foreign.owns(&labels));
            assert!(!args.contains(&foreign.container_name(&id)));
            assert!(!args.contains(&foreign.network_name(&id)));
            assert!(!range.owns(&BTreeMap::from([(MANAGED_LABEL.0.into(), foreign.owner)])));
        }
    }

    #[test]
    fn malformed_project_names_cannot_fall_back_to_the_default_inventory() {
        for invalid in [
            "",
            "-test",
            "Upper",
            "../test",
            "a=b",
            "a b",
            &"a".repeat(64),
        ] {
            assert!(EngineScope::development(invalid).is_err());
        }
    }

    #[test]
    fn container_creation_never_extends_a_range_deadline() {
        use std::time::{SystemTime, UNIX_EPOCH};

        assert_eq!(
            create_timeout(IsolationProfile::Standard).unwrap(),
            POLICY.create
        );
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_secs();
        let range = |deadline_epoch| create_timeout(IsolationProfile::RangeHttp { deadline_epoch });
        assert_eq!(
            range(now + POLICY.create.as_secs() + 60).unwrap(),
            POLICY.create
        );
        assert!(range(now + 10).unwrap() <= Duration::from_secs(10));
        assert!(range(now).is_err());
    }

    #[test]
    fn range_generation_keeps_isolation_for_a_declared_ssh_service() {
        use std::time::{SystemTime, UNIX_EPOCH};

        let deadline_epoch = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_secs()
            + 60;
        let mut spec = spec(IsolationProfile::RangeHttp { deadline_epoch });
        let image = format!("sha256:{}", "a".repeat(64));
        spec.image = ImageRef::Local(image.clone());
        let service = spec.service.as_mut().unwrap();
        service.guest_port = 2222;
        service.readiness = ainigma_task_service::Readiness::Ssh {};
        spec.validate().unwrap();
        let args = create_arguments(&EngineScope::legacy(), &spec, &image).unwrap();
        assert_user_namespace(&args);
        for required in [
            "--pull=never",
            "--read-only",
            "--security-opt=no-new-privileges",
            "--user=65532:65532",
            "--log-driver=none",
            "--http-proxy=false",
            "--image-volume=ignore",
            "--no-healthcheck",
            "127.0.0.1:40000:2222/tcp",
        ] {
            assert!(args.iter().any(|arg| arg == required), "missing {required}");
        }
        assert_eq!(args.last(), Some(&image));
        assert_eq!(
            args.iter()
                .filter(|arg| arg.starts_with("--env"))
                .collect::<Vec<_>>(),
            [&format!("--env=AINIGMA_DEADLINE_EPOCH={deadline_epoch}")]
        );
        assert!(args.iter().any(|arg| arg.starts_with("--timeout=")));

        spec.service.as_mut().unwrap().host_port = None;
        assert!(wait_for_loopback_service(&spec, "Podman").is_err());
        spec.image = ImageRef::Tar("/artifacts/task.tar".into());
        assert!(validate_podman_spec(&spec).is_err());
    }

    #[test]
    fn standard_profile_has_all_required_containment() {
        let args = create_arguments(
            &EngineScope::legacy(),
            &spec(IsolationProfile::Standard),
            "sha256:image",
        )
        .unwrap();
        assert_user_namespace(&args);
        for required in [
            "--cap-drop=ALL",
            "--read-only",
            "--security-opt=no-new-privileges",
            &format!("--pids-limit={}", POLICY.pids),
            &format!("--ulimit=nofile={0}:{0}", POLICY.nofile),
        ] {
            assert!(args.iter().any(|arg| arg == required), "missing {required}");
        }
        assert!(args.iter().any(|arg| arg == "127.0.0.1:40000:31337/tcp"));
        assert!(!args.iter().any(|arg| arg == "--privileged"));
    }

    #[test]
    fn setuid_profile_omits_no_new_privileges_but_keeps_other_containment() {
        let standard = create_arguments(
            &EngineScope::legacy(),
            &spec(IsolationProfile::Standard),
            "sha256:image",
        )
        .unwrap();
        let setuid = create_arguments(
            &EngineScope::legacy(),
            &spec(IsolationProfile::SetuidExercise),
            "sha256:image",
        )
        .unwrap();
        let nnp = "--security-opt=no-new-privileges".to_string();
        assert_user_namespace(&setuid);
        assert!(standard.contains(&nnp));
        assert!(!setuid.contains(&nnp));
        for required in [
            "--cap-drop=ALL",
            "--read-only",
            &format!("--pids-limit={}", POLICY.pids),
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
        let args = create_arguments(&EngineScope::legacy(), &spec, "sha256:image").unwrap();
        let recorded = format!("{SPEC_LABEL}={}", spec_label(&spec).unwrap());
        assert!(args.contains(&recorded));
        let instance = format!("{INSTANCE_LABEL}={}", spec.instance_id());
        assert!(args.contains(&instance));
    }

    #[test]
    fn inventory_checks_the_actual_image_id_before_adopting_a_managed_container() {
        let scope = EngineScope::legacy();
        let mut spec = spec(IsolationProfile::RangeHttp {
            deadline_epoch: 4_000_000_000,
        });
        spec.service.as_mut().unwrap().guest_port = 8080;
        let digest = "a".repeat(64);
        spec.image = ImageRef::Local(format!("sha256:{digest}"));
        let id = spec.instance_id();
        let mut row = serde_json::json!({
            "Names": [scope.container_name(&id)],
            "State": "running",
            "Image": format!("sha256:{digest}"),
            "ImageID": digest,
            "Labels": {
                (MANAGED_LABEL.0): scope.owner,
                (INSTANCE_LABEL): id.as_str(),
                (SPEC_LABEL): spec_label(&spec).unwrap(),
                (PROFILE_LABEL): profile_name(spec.isolation),
            },
        });
        let listed = |value: &serde_json::Value| {
            serde_json::from_value::<ListContainer>(value.clone())
                .unwrap()
                .listed(&scope)
                .unwrap()
        };
        assert_eq!(listed(&row).spec.as_ref(), Some(&spec));
        row["ImageID"] = "b".repeat(64).into();
        let conflicting = listed(&row);
        assert_eq!(conflicting.name, id, "cleanup retains ownership");
        assert!(conflicting.spec.is_none());
        row.as_object_mut().unwrap().remove("ImageID");
        assert!(
            listed(&row).spec.is_none(),
            "Image cannot substitute for ImageID"
        );
        row["ImageID"] = digest.into();
        row["Labels"][PROFILE_LABEL] = "standard".into();
        assert!(listed(&row).spec.is_none());
        row["Labels"][PROFILE_LABEL] = profile_name(spec.isolation).into();
        spec.image = ImageRef::Tar("/artifacts/task.tar".into());
        row["Labels"][SPEC_LABEL] = spec_label(&spec).unwrap().into();
        assert!(listed(&row).spec.is_none());
    }

    #[test]
    fn reuse_requires_the_recorded_spec_and_profile() {
        let mut spec = spec(IsolationProfile::Standard);
        spec.image = ImageRef::Local(format!("sha256:{}", "a".repeat(64)));
        let container = |labels: &[(&str, String)]| ContainerInspect {
            image: "a".repeat(64),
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
        let mut inspected = container(&[recorded.clone(), profile.clone()]);
        assert!(validate_container_spec(&inspected, &spec).is_ok());
        let mut changed_probe = spec.clone();
        changed_probe.service.as_mut().unwrap().readiness = ainigma_task_service::Readiness::Ssh {};
        assert!(validate_container_spec(&inspected, &changed_probe).is_err());
        inspected.image = "b".repeat(64);
        assert!(validate_container_spec(&inspected, &spec).is_err());
        inspected.image.clear();
        assert!(validate_container_spec(&inspected, &spec).is_err());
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
    fn free_host_port() -> u16 {
        (crate::PORT_RANGE_START..crate::PORT_RANGE_START + crate::PORT_RANGE_SIZE)
            .find(|port| std::net::TcpListener::bind(("127.0.0.1", *port)).is_ok())
            .expect("free reserved port")
    }

    #[cfg(target_os = "linux")]
    fn subordinate_id_bases(spec: &SandboxSpec) -> Result<[u32; 2]> {
        let name = EngineScope::legacy().container_name(&spec.instance_id());
        let pid = command(
            &["inspect", "--format", "{{.State.Pid}}", &name],
            POLICY.command,
        )?
        .success("inspect")?
        .trim()
        .parse::<u32>()
        .map_err(|_| podman_error("invalid container PID"))?;
        // Read both maps from the rootless engine's user namespace, where
        // intermediate UID and GID 0 belong to the worker.
        let maps = command(
            &[
                "unshare",
                "cat",
                &format!("/proc/{pid}/uid_map"),
                &format!("/proc/{pid}/gid_map"),
            ],
            POLICY.command,
        )?
        .success("read kernel ID maps")?;
        let ids = maps
            .split_ascii_whitespace()
            .map(str::parse::<u32>)
            .collect::<std::result::Result<Vec<_>, _>>()
            .map_err(|_| podman_error("invalid kernel ID maps"))?;
        match ids.as_slice() {
            [0, uid, USER_NAMESPACE_SIZE, 0, gid, USER_NAMESPACE_SIZE] if *uid > 0 && *gid > 0 => {
                Ok([*uid, *gid])
            }
            _ => Err(podman_error(format!("unexpected kernel ID maps: {maps}"))),
        }
    }

    #[cfg(target_os = "linux")]
    fn verify_disjoint_id_maps(first: &SandboxSpec) -> Result<()> {
        let mut peer = first.clone();
        peer.lab.instance = Uuid::new_v4();
        peer.service.as_mut().unwrap().host_port = Some(free_host_port());
        let instance = PodmanBackend.attach(&peer.instance_id())?;
        let result = (|| {
            instance.provision(&peer)?;
            let a = subordinate_id_bases(first)?;
            let b = subordinate_id_bases(&peer)?;
            if a.into_iter()
                .zip(b)
                .any(|(x, y)| x.abs_diff(y) < USER_NAMESPACE_SIZE)
            {
                return Err(podman_error(format!("overlapping ID maps: {a:?}, {b:?}")));
            }
            Ok(())
        })();
        instance.stop()?;
        instance.cleanup_storage()?;
        result
    }

    #[cfg(target_os = "linux")]
    #[test]
    #[ignore = "requires rootless Podman, two subordinate ID blocks and AINIGMA_PODMAN_TEST_IMAGE with a digest-pinned TCP service on port 31337"]
    fn real_rootless_podman_lifecycle_is_recoverable_and_removable() {
        let reference = std::env::var("AINIGMA_PODMAN_TEST_IMAGE")
            .expect("set AINIGMA_PODMAN_TEST_IMAGE to a digest-pinned TCP service on port 31337");
        validate_oci_reference(&reference).expect("digest-pinned image");
        let host_port = free_host_port();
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
            if !DEV_PODMAN {
                verify_disjoint_id_maps(&spec)?;
            }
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
