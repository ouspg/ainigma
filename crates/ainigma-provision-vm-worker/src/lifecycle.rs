use crate::config::{ResolvedImage, VmSpec};
use crate::error::{Result, WorkerError};
use crate::stop_guard::{StopGuard, StopGuardReason, StopGuardStore};
use smolvm::agent::{
    AgentManager, LaunchFeatures, PortMapping, PullOptions, RunConfig, VmResources,
};
use smolvm_protocol::OverlayInfo;
use std::net::TcpStream;
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime};

// ============================================================================
// Backend seam
//
// The provisioning logic in `ProvisionedVm` is written against these traits so
// it can be exercised without a real microVM (tests use a fake; production uses
// `SmolVmBackend`). The seam is deliberately narrow: it covers exactly the
// SmolVM operations the worker performs.
// ============================================================================

/// Abstraction over the concrete microVM runtime. `Sync` so a shared
/// `Arc<dyn VmBackend>` can cross threads (the supervisor's bounded start).
pub trait VmBackend: Send + Sync {
    /// Attach to a named VM (creates the handle; does not start it).
    fn attach(&self, spec: &VmSpec) -> Result<Arc<dyn VmInstance>>;
    /// Enumerate the named VMs currently running on this host (for
    /// `recover()`). Unrelated host resources are not listed.
    fn enumerate_running(&self) -> Result<Vec<crate::config::InstanceId>>;
    /// The boot (VMM) subprocess's pid for a named VM, from the on-disk
    /// pid file (written as soon as the boot is spawned, before the agent
    /// is ready). `recover()` uses it to kill an orphaned boot when the
    /// record's own `boot_pid` is missing (the worker died before the
    /// boot-pid report was applied).
    fn boot_pid(&self, spec: &VmSpec) -> Option<u32>;
    /// Whether the VM's process is alive (the pid file's process, after
    /// reaping a dead child). `Some(true)` = alive (even if the guest
    /// agent is busy/unreachable), `Some(false)` = the process is dead,
    /// `None` = unknown (no pid file / unreadable / malformed). This is
    /// the liveness probe for `tick()`/`start()`/`info()`/`recover()` —
    /// a vsock reachability probe would mark a VM with a busy agent as
    /// dead.
    fn process_alive(&self, instance_id: &crate::config::InstanceId) -> Option<bool>;
}

/// A named VM's lifecycle handle. `Send + Sync` so it can be shared through an
/// `Arc` across operations.
pub trait VmInstance: Send + Sync {
    /// Blocking image work, called only from this VM's provisioning thread.
    fn prepare_image(&self, source: &crate::ImageRef) -> Result<ResolvedImage> {
        source.resolve()
    }
    /// Release retained host image resources, only after confirmed VM death.
    /// Must be idempotent and survive attaching a new handle after recovery.
    fn release_image(&self) -> Result<()> {
        Ok(())
    }
    /// True if a VM with this name is already running and we reconnected to it.
    fn try_connect_existing(&self) -> bool;
    fn resources_match(&self, resources: &VmResources) -> bool;
    fn mounts_match(&self) -> bool;
    fn ports_match(&self, ports: &[PortMapping]) -> bool;
    /// Start the VM with the spec's resources, port mapping, and image features.
    /// Returns the boot subprocess's pid (the VMM process; it is the VM's
    /// parent and survives the caller's death, reparented to init) so the
    /// supervisor can kill an orphaned boot in `recover()`; `None` when the
    /// backend does not spawn a separate boot process (or reconnected to a
    /// running VM).
    fn start(
        &self,
        resources: &VmResources,
        ports: &[PortMapping],
        image: &ResolvedImage,
    ) -> Result<Option<u32>>;
    /// Open a fresh client connection (one per operation).
    fn connect(&self) -> Result<Box<dyn VmClient>>;
    fn stop(&self) -> Result<()>;
    /// Wipe the VM's storage (data directory) so a later start begins clean.
    fn cleanup_storage(&self);
    fn detach(&self);
    fn is_detached(&self) -> bool;
}

/// A single client session to the VM agent. Created per operation and used on
/// the calling thread (not `Send`).
pub trait VmClient {
    fn ping(&mut self) -> Result<()>;
    /// Pull/stage the resolved image (local: no network).
    fn pull(&mut self, reference: &str) -> Result<()>;
    /// Start the image's ENTRYPOINT in the background (detached) so it persists
    /// for the VM's lifetime. `overlay_id` keys the container's overlay so a
    /// later reconnect can rejoin it (the VM's instance identity — typed so it
    /// cannot be confused with the image reference); an empty command runs the
    /// image's own ENTRYPOINT+CMD.
    fn run(
        &mut self,
        reference: &str,
        overlay_id: &crate::config::InstanceId,
        launch: Option<&crate::ImageLaunch>,
    ) -> Result<()>;
    /// Prepare a per-workload overlay over the shared base image (the caching
    /// shortcut; idempotent — reuses if mounted, remounts if the upper exists).
    fn prepare_overlay(
        &mut self,
        image: &str,
        workload_id: &crate::config::InstanceId,
    ) -> Result<OverlayInfo>;
}

// ============================================================================
// Production backend (wraps SmolVM's AgentManager)
// ============================================================================

/// The production backend: wraps SmolVM's `AgentManager`.
pub struct SmolVmBackend;

/// Reap the named VM's boot subprocess if it has already exited.
///
/// The boot subprocess is a child of this process (SmolVM spawns it via
/// `Command::new` in-process). `waitpid(WNOHANG)` reaps it only when it
/// has exited; a still-running child returns 0 and a PID that is not our
/// child (e.g. a VM started by a previous worker instance) returns ECHILD —
/// both benign. Without this, a dead VM's zombie keeps passing the stop's
/// liveness check (`kill(pid, 0)`) indefinitely: nothing else reaps it
/// (SmolVM's selective reaper is Linux-only and belongs to its `serve`
/// supervisor, not to embedders).
fn reap_pid_file(pid_file: &std::path::Path) {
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

/// Whether a pid is alive (`kill(pid, 0)` — passes for zombies; the
/// caller must reap or kill to distinguish).
pub fn is_pid_alive(pid: u32) -> bool {
    #[cfg(unix)]
    {
        unsafe { libc::kill(pid as i32, 0) == 0 }
    }
    #[cfg(not(unix))]
    {
        let _ = pid;
        false
    }
}

/// Kill a pid (SIGKILL). Used by `recover()` to abort an orphaned boot
/// subprocess (a late boot must not start an untracked VM on a released
/// port). Best-effort: a dead pid is a no-op.
pub fn kill_pid(pid: u32) {
    #[cfg(unix)]
    {
        unsafe {
            libc::kill(pid as i32, libc::SIGKILL);
        }
    }
    #[cfg(not(unix))]
    let _ = pid;
}

impl VmBackend for SmolVmBackend {
    fn attach(&self, spec: &VmSpec) -> Result<Arc<dyn VmInstance>> {
        // This process is the parent of the VM's boot subprocess (SmolVM
        // spawns it through this process). A dead VM's child stays a
        // zombie until reaped, and the stop's liveness check
        // (`kill(pid, 0)`) then reports the dead VM as alive. Reap it
        // before every stop / probe.
        let dir = smolvm::agent::vm_data_dir(spec.instance_id.as_str());
        reap_pid_file(&dir.join("agent.pid"));
        let manager = AgentManager::for_vm_with_sizes(
            spec.instance_id.as_str(),
            Some(spec.resources.storage_gib),
            Some(spec.resources.overlay_gib),
        )?;
        Ok(Arc::new(SmolVmInstance {
            manager: Arc::new(manager),
            instance_id: spec.instance_id.clone(),
            image: spec.image.clone(),
        }))
    }

    fn enumerate_running(&self) -> Result<Vec<crate::config::InstanceId>> {
        // The per-VM data dirs hold a plaintext `name` file; a VM counts
        // as running when its process is alive (the pid file's process,
        // after reaping — a vsock probe would miss a VM with a busy
        // agent). No manager is needed (and none is created, so a probe
        // can never stop a VM).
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
            let instance_id = crate::config::InstanceId::from(raw);
            if self.process_alive(&instance_id) == Some(true) {
                names.push(instance_id);
            }
        }
        names.sort();
        Ok(names)
    }

    fn process_alive(&self, instance_id: &crate::config::InstanceId) -> Option<bool> {
        let dir = smolvm::agent::vm_data_dir(instance_id.as_str());
        let pid_file = dir.join("agent.pid");
        // Reap before the liveness check: a dead child of this process
        // stays a zombie (and passes `kill(pid, 0)`) until reaped.
        reap_pid_file(&pid_file);
        let content = std::fs::read_to_string(&pid_file).ok()?;
        let pid: i32 = content.lines().next()?.trim().parse().ok()?;
        // A non-positive pid is a malformed pid file: unknown, not dead
        // (a `as u32` cast would wrap it into a huge, never-alive pid).
        (pid > 0).then(|| is_pid_alive(pid as u32))
    }

    fn boot_pid(&self, spec: &VmSpec) -> Option<u32> {
        let dir = smolvm::agent::vm_data_dir(spec.instance_id.as_str());
        let content = std::fs::read_to_string(dir.join("agent.pid")).ok()?;
        let pid_str = content.lines().next()?.trim();
        let pid: i32 = pid_str.parse().ok()?;
        (pid > 0).then_some(pid as u32)
    }
}

struct SmolVmInstance {
    manager: Arc<AgentManager>,
    instance_id: crate::InstanceId,
    image: crate::ImageRef,
}

impl VmInstance for SmolVmInstance {
    fn prepare_image(&self, source: &crate::ImageRef) -> Result<ResolvedImage> {
        match source {
            crate::ImageRef::Oci(reference) => crate::image::prepare(&self.instance_id, reference),
            local => local.resolve(),
        }
    }
    fn release_image(&self) -> Result<()> {
        if let crate::ImageRef::Oci(reference) = &self.image {
            let pid_file = smolvm::agent::vm_data_dir(self.instance_id.as_str()).join("agent.pid");
            match SmolVmBackend.process_alive(&self.instance_id) {
                Some(false) => {}
                None if !pid_file.exists() => {}
                _ => {
                    return Err(WorkerError::Image(
                        "VM process is not confirmed absent; retaining Podman mount".into(),
                    ));
                }
            }
            crate::image::release(&self.instance_id, reference)?;
        }
        Ok(())
    }
    fn try_connect_existing(&self) -> bool {
        self.manager.try_connect_existing().is_some()
    }
    fn resources_match(&self, resources: &VmResources) -> bool {
        self.manager.resources_match(resources.clone())
    }
    fn mounts_match(&self) -> bool {
        self.manager.mounts_match(&[])
    }
    fn ports_match(&self, ports: &[PortMapping]) -> bool {
        self.manager.ports_match(ports)
    }
    fn start(
        &self,
        resources: &VmResources,
        ports: &[PortMapping],
        image: &ResolvedImage,
    ) -> Result<Option<u32>> {
        // A local image (staged tar / unpacked dir) is mounted into the guest
        // via virtiofs; the agent reads it and skips any network pull.
        let features = LaunchFeatures {
            packed_layers_dir: Some(image.packed_layers_dir.clone()),
            ..Default::default()
        };
        self.manager
            .start_with_full_config(Vec::new(), ports.to_vec(), resources.clone(), features)
            .map_err(WorkerError::from)?;
        // The boot (VMM) subprocess's pid — it is the VM's parent and
        // survives the worker's death (reparented to init).
        Ok(self.manager.child_pid().map(|pid| pid as u32))
    }
    fn connect(&self) -> Result<Box<dyn VmClient>> {
        let client = self.manager.connect()?;
        Ok(Box::new(SmolVmClient { client }))
    }
    fn stop(&self) -> Result<()> {
        // Force stop by default. The guest agent in the current
        // agent-rootfs build does not support safe shutdown, so a
        // graceful stop always fails and leaves the VM alive — there
        // is no guest to flush anyway. The force kill is
        // identity-verified (PID start-time or the unique boot-config
        // argv match — no PID-reuse risk); `confirm_termination`
        // re-verifies the termination (process gone, port closed), so
        // a failed kill still surfaces as `StopNotConfirmed`.
        //
        // If the agent is upgraded to a build that advertises
        // `quiesced-shutdown-v1` (smolvm >= 1.16.1 agent-rootfs),
        // try the graceful stop first — it quiesces the guest
        // filesystem before the power cut, so no buffered write is
        // lost:
        //
        //     if self.manager.stop().is_err() {
        //         self.manager.kill();
        //     }
        self.manager.kill();
        Ok(())
    }
    fn cleanup_storage(&self) {
        self.manager.cleanup_data_dir();
    }
    fn detach(&self) {
        self.manager.detach();
    }
    fn is_detached(&self) -> bool {
        self.manager.is_detached()
    }
}

struct SmolVmClient {
    client: smolvm::agent::AgentClient,
}

fn workload_config(
    reference: &str,
    overlay_id: &crate::InstanceId,
    launch: Option<&crate::ImageLaunch>,
) -> RunConfig {
    let mut config =
        RunConfig::new(reference, Vec::new()).with_persistent_overlay(Some(overlay_id.to_string()));
    if let Some(launch) = launch {
        config.command = launch.command.clone();
        config.env = launch.env.clone();
        config.workdir = launch.workdir.clone();
        config.user = launch.user.clone();
    }
    config
}

impl VmClient for SmolVmClient {
    fn ping(&mut self) -> Result<()> {
        self.client.ping().map(|_| ()).map_err(WorkerError::from)
    }
    fn pull(&mut self, reference: &str) -> Result<()> {
        self.client
            .pull(reference, PullOptions::new())
            .map(|_| ())
            .map_err(WorkerError::from)
    }
    fn run(
        &mut self,
        reference: &str,
        overlay_id: &crate::config::InstanceId,
        launch: Option<&crate::ImageLaunch>,
    ) -> Result<()> {
        self.client
            .run_container_detached(workload_config(reference, overlay_id, launch))
            .map(|_| ())
            .map_err(WorkerError::from)
    }
    fn prepare_overlay(
        &mut self,
        image: &str,
        workload_id: &crate::config::InstanceId,
    ) -> Result<OverlayInfo> {
        self.client
            .prepare_overlay(image, workload_id.as_str())
            .map_err(WorkerError::from)
    }
}

// ============================================================================
// ProvisionedVm
// ============================================================================

/// How long `stop`/`destroy` wait for termination to be confirmed.
#[derive(Debug, Clone, Copy)]
pub struct StopPolicy {
    /// Upper bound for waiting until the VM is gone after `stop()`.
    pub confirm_timeout: Duration,
    /// Poll interval for the "is it gone" check.
    pub poll_interval: Duration,
}

impl Default for StopPolicy {
    fn default() -> Self {
        Self {
            confirm_timeout: Duration::from_secs(10),
            poll_interval: Duration::from_millis(100),
        }
    }
}

/// A running named SmolVM, managed through the backend seam. The guest service
/// (if declared) is reached over the worker-owned loopback port mapping; there
/// is no worker-owned shell — interactive debugging is done out-of-band (e.g.
/// `smolvm machine exec`) or through the guest service itself.
pub struct ProvisionedVm {
    instance: Arc<dyn VmInstance>,
    spec: VmSpec,
    guards: StopGuardStore,
    reused_existing_vm: bool,
}

impl ProvisionedVm {
    /// Start (or reconnect to) a named VM using the production SmolVM backend
    /// and the default stop-guard store.
    pub fn start(spec: VmSpec) -> Result<Self> {
        Self::start_with_backend(
            spec,
            Arc::new(SmolVmBackend),
            StopGuardStore::default(),
            None,
        )
    }

    /// Start (or reconnect to) a named VM using the given backend and stop-
    /// guard store. The backend seam lets the full provisioning logic be
    /// exercised without a real VM.
    ///
    /// `on_boot` is called (synchronously, on the calling thread) as soon as
    /// the boot subprocess is spawned — before the pull/ready phase — with
    /// its pid (the supervisor persists it to the record so a worker
    /// restart mid-provisioning can kill the orphaned boot in `recover()`).
    ///
    /// Fail-closed: if a stop guard (tombstone) exists for this `instance_id`,
    /// the start is blocked — a delayed or duplicate start must not silently
    /// recreate a VM that was intentionally stopped. This holds even when a VM
    /// with the name is running (a stale guard after an out-of-band restart
    /// must be cleared explicitly).
    pub fn start_with_backend(
        spec: VmSpec,
        backend: Arc<dyn VmBackend>,
        guards: StopGuardStore,
        on_boot: Option<Box<dyn FnOnce(Option<u32>) + Send>>,
    ) -> Result<Self> {
        spec.validate()?;
        match guards.load(&spec.instance_id) {
            Ok(None) => {}
            Ok(Some(guard)) => {
                return Err(WorkerError::StopGuardActive {
                    instance_id: spec.instance_id.clone(),
                    stopped_at: guard.stopped_at,
                });
            }
            Err(error) => {
                return Err(WorkerError::StopGuardUnreadable {
                    instance_id: spec.instance_id.clone(),
                    detail: error.to_string(),
                });
            }
        }

        let resources = spec.resources.to_smolvm();
        resources.validate()?;
        let ports = spec
            .port_mapping()
            .map(|mapping| vec![mapping])
            .unwrap_or_default();

        let instance = backend.attach(&spec)?;
        let reused_existing_vm = instance.try_connect_existing();
        let mut preparation_started = false;
        let result = (|| {
            if reused_existing_vm {
                if !instance.resources_match(&resources) {
                    return Err(WorkerError::InvalidSpec(format!(
                        "running VM {} has different resources; stop it before changing cpus, memory, network, or disk sizes",
                        spec.instance_id
                    )));
                }
                if !instance.mounts_match() {
                    return Err(WorkerError::InvalidSpec(format!(
                        "running VM {} has host mounts that this worker does not own; stop it before reusing the VM",
                        spec.instance_id
                    )));
                }
                if !instance.ports_match(&ports) {
                    return Err(WorkerError::InvalidSpec(format!(
                        "running VM {} has different port mappings; stop it before changing the service mapping",
                        spec.instance_id
                    )));
                }
            } else {
                // Fail fast if the reserved host port is already bound by another
                // process (e.g. a leftover VM), so a collision is a clear up-front
                // error instead of a late boot failure deep in the virtio-net runtime.
                if let Some(mapping) = spec.port_mapping() {
                    check_host_port_free(mapping.host)?;
                }
            }
            // This entire function runs on the per-VM start thread. A slow pull
            // never occupies the supervisor or async DB coordinator.
            preparation_started = true;
            let image = instance.prepare_image(&spec.image)?;
            if !reused_existing_vm {
                let boot_pid = instance.start(&resources, &ports, &image)?;
                if let Some(on_boot) = on_boot {
                    on_boot(boot_pid);
                }
            }

            finish_start(
                instance.as_ref(),
                &image,
                &spec.instance_id,
                reused_existing_vm,
            )
        })();
        if let Err(error) = result {
            if preparation_started {
                cleanup_failed_start(instance.as_ref(), &spec, reused_existing_vm);
            }
            instance.detach();
            return Err(error);
        }

        Ok(Self {
            instance,
            spec,
            guards,
            reused_existing_vm,
        })
    }

    pub fn instance_id(&self) -> &crate::config::InstanceId {
        &self.spec.instance_id
    }

    pub fn spec(&self) -> &VmSpec {
        &self.spec
    }

    /// The loopback host port the declared service is mapped to, if any.
    pub fn host_port(&self) -> Option<u16> {
        self.spec
            .service
            .as_ref()
            .and_then(|service| service.host_port)
    }

    pub fn reused_existing_vm(&self) -> bool {
        self.reused_existing_vm
    }

    /// Strong stop: terminate the VM's process subtree, wait for the VM to be
    /// gone, verify the loopback service port is closed (when a service is
    /// declared), then write a stop guard (tombstone) that blocks a delayed or
    /// duplicate start until it is explicitly cleared.
    ///
    /// Returns `Ok` only after the termination is confirmed. On failure the
    /// resource stays reserved: no guard is written and storage is untouched.
    pub fn stop(&self) -> Result<()> {
        self.stop_with_policy(StopPolicy::default())
    }

    /// Strong stop with an explicit confirmation policy (tests use a short
    /// timeout).
    pub fn stop_with_policy(&self, policy: StopPolicy) -> Result<()> {
        self.confirm_stop(policy, StopGuardReason::Stopped)
    }

    /// Strong stop + storage wipe, so a later start begins clean. The wipe
    /// happens only after the termination is confirmed; an unconfirmed stop
    /// leaves storage intact. The stop guard is written before the wipe and
    /// lives outside the VM's data directory, so the wipe cannot remove it.
    pub fn destroy(&self) -> Result<()> {
        self.destroy_with_policy(StopPolicy::default())
    }

    /// Strong stop + storage wipe with an explicit confirmation policy.
    pub fn destroy_with_policy(&self, policy: StopPolicy) -> Result<()> {
        self.confirm_stop(policy, StopGuardReason::Destroyed)?;
        self.instance.cleanup_storage();
        Ok(())
    }

    /// The strong-stop sequence for this VM (see [`confirm_stop`]).
    fn confirm_stop(&self, policy: StopPolicy, reason: StopGuardReason) -> Result<()> {
        confirm_stop(
            self.instance.as_ref(),
            self.instance_id(),
            self.host_port(),
            policy,
            &self.guards,
            reason,
        )
    }

    /// Leave the named VM running after this process exits.
    pub fn detach(&self) {
        self.instance.detach();
    }
}

/// The strong-stop sequence, operating on any attached VM instance. Every
/// step must succeed; a failure at any step aborts before the guard is
/// written and before storage is touched.
pub fn confirm_stop(
    instance: &dyn VmInstance,
    instance_id: &crate::config::InstanceId,
    host_port: Option<u16>,
    policy: StopPolicy,
    guards: &StopGuardStore,
    reason: StopGuardReason,
) -> Result<()> {
    confirm_termination(instance, instance_id, host_port, policy)?;
    // 4. Write the tombstone (atomic, fsynced) that blocks a delayed or
    //    duplicate start until it is explicitly cleared.
    let guard = StopGuard {
        instance_id: instance_id.clone(),
        stopped_at: SystemTime::now(),
        reason,
    };
    guards
        .write(&guard)
        .map_err(|error| WorkerError::StopGuardWriteFailed {
            instance_id: instance_id.clone(),
            detail: error.to_string(),
        })?;
    Ok(())
}

/// The termination part of a strong stop (steps 1–3), without the guard
/// write. For callers that must decide about the tombstone themselves (the
/// supervisor applies the guard only when it records the confirmed stop,
/// so "guard written" and "record says stopped" are established together).
pub fn confirm_termination(
    instance: &dyn VmInstance,
    instance_id: &crate::config::InstanceId,
    host_port: Option<u16>,
    policy: StopPolicy,
) -> Result<()> {
    // 1. Terminate the process subtree. SmolVM performs an
    //    identity-verified kill (PID + start time, vsock ack, or the
    //    unique boot-config cmdline match), SIGTERM then SIGKILL, and
    //    waits for exit; a still-alive process is an error.
    if let Err(error) = instance.stop() {
        return Err(WorkerError::StopNotConfirmed {
            instance_id: instance_id.clone(),
            detail: format!("stop failed: {error}"),
        });
    }
    // The guest agent and the host-side port forward do not necessarily
    // disappear in the same scheduler turn.  Treat the policy as one overall
    // confirmation budget, rather than accepting a dead agent and checking
    // the forward exactly once (which races a real VMM teardown).
    let deadline = Instant::now() + policy.confirm_timeout;

    // 2. Wait for the VM to be gone (agent unreachable / process dead).
    wait_for_vm_gone(instance, instance_id, deadline, policy.poll_interval)?;
    // 3. Verify the loopback service port is closed (when a service is
    //    declared). A still-open port means the VM's process is not fully
    //    gone.
    if let Some(host_port) = host_port {
        check_host_port_closed(instance_id, host_port, deadline, policy.poll_interval)?;
    }
    instance.release_image()?;
    Ok(())
}

impl Drop for ProvisionedVm {
    fn drop(&mut self) {
        // Detach, never kill: the handle can outlive the VM's desired
        // lifetime — in the worker, a start's completion sits in the
        // supervisor's channel until it is applied, and a clean process
        // exit (or a send failure after the supervisor was dropped)
        // drops it while the VM is running. A drop-kill would then kill
        // a running (or booting) VM on a clean worker exit; the VM must
        // survive (reparented) and `recover()` re-adopts it. The stop
        // paths are explicit: `stop()` (the API), and the late-completion
        // kill in the supervisor's `apply_start_resolution` (fail-closed).
        self.instance.detach();
    }
}

fn finish_start(
    instance: &dyn VmInstance,
    image: &ResolvedImage,
    instance_id: &crate::config::InstanceId,
    reused_existing_vm: bool,
) -> Result<()> {
    let mut client = instance.connect()?;
    client.ping()?;
    // Pull the resolved local reference (not a registry ref): the guest reads
    // the virtiofs-mounted packed layers and skips any network pull.
    client.pull(&image.reference)?;
    // Start the image's ENTRYPOINT in the background (detached) so it persists
    // for the VM's lifetime. A fresh start has no running container yet; a
    // reconnect reuses the already-running one, so skip the run there.
    if !reused_existing_vm {
        client.run(&image.reference, instance_id, image.launch.as_ref())?;
    }
    Ok(())
}

/// Fail fast if the reserved host port is already bound by another process
/// (e.g. a leftover VM), so a port collision is a clear up-front error instead
/// of a late boot failure deep in the virtio-net runtime. Probes the loopback
/// address the virtio-net publisher binds; the probe is released immediately, so
/// a concurrent bind in the tiny window before the VM starts would still surface
/// as the runtime's own `Address in use` error (a rare race, acceptable).
fn check_host_port_free(host_port: u16) -> Result<()> {
    match std::net::TcpListener::bind(("127.0.0.1", host_port)) {
        Ok(_probe) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::AddrInUse => {
            Err(WorkerError::InvalidSpec(format!(
                "host port {host_port} is already in use; pick another port in the reserved range (40000-40099) or stop the VM using it"
            )))
        }
        Err(error) => Err(WorkerError::Io(error)),
    }
}

/// Wait until the VM is gone (agent unreachable / process dead), bounded by
/// the overall stop-confirmation deadline.
fn wait_for_vm_gone(
    instance: &dyn VmInstance,
    instance_id: &crate::config::InstanceId,
    deadline: Instant,
    poll_interval: Duration,
) -> Result<()> {
    loop {
        if !instance.try_connect_existing() {
            return Ok(());
        }
        if Instant::now() >= deadline {
            return Err(WorkerError::StopNotConfirmed {
                instance_id: instance_id.clone(),
                detail: "VM is still reachable when its confirmation deadline elapsed".to_string(),
            });
        }
        sleep_until_next_probe(deadline, poll_interval);
    }
}

/// Verify the loopback service port is closed: a connection attempt must be
/// refused. The VMM may release the agent socket before releasing its host
/// forward, so retry within the same overall confirmation budget.  It remains
/// fail-closed if the forward never closes or if probes keep failing.
fn check_host_port_closed(
    instance_id: &crate::config::InstanceId,
    host_port: u16,
    deadline: Instant,
    poll_interval: Duration,
) -> Result<()> {
    let address = std::net::SocketAddr::from(([127, 0, 0, 1], host_port));
    let detail = loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        let probe_timeout = remaining.min(poll_interval).max(Duration::from_millis(1));
        let detail = match TcpStream::connect_timeout(&address, probe_timeout) {
            Err(error) if error.kind() == std::io::ErrorKind::ConnectionRefused => return Ok(()),
            Ok(_still_listening) => format!("host port {host_port} is still open"),
            Err(error) => format!("host port {host_port} probe failed: {error}"),
        };
        if Instant::now() >= deadline {
            break detail;
        }
        sleep_until_next_probe(deadline, poll_interval);
    };
    Err(WorkerError::StopNotConfirmed {
        instance_id: instance_id.clone(),
        detail,
    })
}

fn sleep_until_next_probe(deadline: Instant, poll_interval: Duration) {
    let sleep_for = deadline
        .saturating_duration_since(Instant::now())
        .min(poll_interval);
    if !sleep_for.is_zero() {
        std::thread::sleep(sleep_for);
    }
}

fn cleanup_failed_start(instance: &dyn VmInstance, spec: &VmSpec, reused_existing_vm: bool) {
    if reused_existing_vm {
        return;
    }
    if let Err(error) = confirm_termination(
        instance,
        &spec.instance_id,
        spec.service.as_ref().and_then(|s| s.host_port),
        StopPolicy::default(),
    ) {
        tracing::warn!(%error, "failed to clean up VM after startup failure");
    }
}

// ============================================================================
// Tests (run the full provisioning logic without a real VM)
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{DEFAULT_LIFETIME, ResourceSpec, ServiceSpec, VmSpec};
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicBool, Ordering};

    #[test]
    fn oci_launch_metadata_is_forwarded_to_smolvm_without_registry_access() {
        let launch = crate::ImageLaunch {
            command: vec!["/app/server".into(), "--port=31337".into()],
            env: vec![("CONFIG".into(), "a=b".into())],
            workdir: Some("/app".into()),
            user: Some("1000:1000".into()),
        };
        let config = workload_config("local-dir:prepared", &"vm-one".into(), Some(&launch));
        assert_eq!(config.command, launch.command);
        assert_eq!(config.env, launch.env);
        assert_eq!(config.workdir, launch.workdir);
        assert_eq!(config.user, launch.user);
        // Legacy tar images still obtain process defaults from the guest's
        // imported image config instead of overriding them with host metadata.
        let legacy = workload_config("local:archive", &"vm-two".into(), None);
        assert!(legacy.command.is_empty());
        assert!(legacy.env.is_empty());
        assert!(legacy.user.is_none());
    }

    /// A backend that records calls and returns canned results, so the full
    /// `ProvisionedVm::start` orchestration runs without a real microVM.
    #[derive(Default)]
    struct FakeRecord {
        calls: Vec<String>,
        start_ports: Option<Vec<PortMapping>>,
        start_ref: Option<String>,
        pull_ref: Option<String>,
        run_ref: Option<String>,
        run_overlay: Option<String>,
    }

    /// Simulated VM liveness and stop behavior.
    struct FakeVmState {
        /// A VM with this name is running and reachable.
        running: bool,
        /// `stop()` returns an error (SmolVM could not confirm the kill).
        stop_fails: bool,
        /// `stop()` returns Ok but the VM stays reachable (stuck teardown).
        stop_blocks: bool,
    }

    struct FakeVmBackend {
        record: Arc<Mutex<FakeRecord>>,
        state: Arc<Mutex<FakeVmState>>,
    }

    struct FakeVmInstance {
        record: Arc<Mutex<FakeRecord>>,
        state: Arc<Mutex<FakeVmState>>,
        detached: Arc<AtomicBool>,
    }

    struct FakeVmClient {
        record: Arc<Mutex<FakeRecord>>,
    }

    impl VmBackend for FakeVmBackend {
        fn attach(&self, spec: &VmSpec) -> Result<Arc<dyn VmInstance>> {
            self.record
                .lock()
                .unwrap()
                .calls
                .push(format!("attach:{}", spec.instance_id));
            Ok(Arc::new(FakeVmInstance {
                record: Arc::clone(&self.record),
                state: Arc::clone(&self.state),
                detached: Arc::new(AtomicBool::new(false)),
            }))
        }

        fn enumerate_running(&self) -> Result<Vec<crate::config::InstanceId>> {
            Ok(Vec::new())
        }

        fn boot_pid(&self, _spec: &VmSpec) -> Option<u32> {
            None
        }

        fn process_alive(&self, _instance_id: &crate::config::InstanceId) -> Option<bool> {
            Some(self.state.lock().unwrap().running)
        }
    }

    impl VmInstance for FakeVmInstance {
        fn try_connect_existing(&self) -> bool {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("try_connect_existing".to_string());
            self.state.lock().unwrap().running
        }
        fn resources_match(&self, _resources: &VmResources) -> bool {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("resources_match".to_string());
            true
        }
        fn mounts_match(&self) -> bool {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("mounts_match".to_string());
            true
        }
        fn ports_match(&self, _ports: &[PortMapping]) -> bool {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("ports_match".to_string());
            true
        }
        fn start(
            &self,
            _resources: &VmResources,
            ports: &[PortMapping],
            image: &ResolvedImage,
        ) -> Result<Option<u32>> {
            let mut record = self.record.lock().unwrap();
            record.calls.push("start".to_string());
            record.start_ports = Some(ports.to_vec());
            record.start_ref = Some(image.reference.clone());
            drop(record);
            self.state.lock().unwrap().running = true;
            Ok(None)
        }
        fn connect(&self) -> Result<Box<dyn VmClient>> {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("connect".to_string());
            Ok(Box::new(FakeVmClient {
                record: Arc::clone(&self.record),
            }))
        }
        fn stop(&self) -> Result<()> {
            self.record.lock().unwrap().calls.push("stop".to_string());
            let mut state = self.state.lock().unwrap();
            if state.stop_fails {
                return Err(WorkerError::SmolVm(smolvm::Error::agent(
                    "stop (fake)",
                    "simulated: process still alive after stop attempts",
                )));
            }
            if !state.stop_blocks {
                state.running = false;
            }
            Ok(())
        }
        fn cleanup_storage(&self) {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("cleanup_storage".to_string());
        }
        fn detach(&self) {
            self.record.lock().unwrap().calls.push("detach".to_string());
            self.detached.store(true, Ordering::SeqCst);
        }
        fn is_detached(&self) -> bool {
            self.detached.load(Ordering::SeqCst)
        }
    }

    impl VmClient for FakeVmClient {
        fn ping(&mut self) -> Result<()> {
            self.record.lock().unwrap().calls.push("ping".to_string());
            Ok(())
        }
        fn pull(&mut self, reference: &str) -> Result<()> {
            let mut record = self.record.lock().unwrap();
            record.calls.push("pull".to_string());
            record.pull_ref = Some(reference.to_string());
            Ok(())
        }
        fn run(
            &mut self,
            reference: &str,
            overlay_id: &crate::config::InstanceId,
            _launch: Option<&crate::ImageLaunch>,
        ) -> Result<()> {
            let mut record = self.record.lock().unwrap();
            record.calls.push("run".to_string());
            record.run_ref = Some(reference.to_string());
            record.run_overlay = Some(overlay_id.to_string());
            Ok(())
        }
        fn prepare_overlay(
            &mut self,
            image: &str,
            workload_id: &crate::config::InstanceId,
        ) -> Result<OverlayInfo> {
            self.record
                .lock()
                .unwrap()
                .calls
                .push(format!("prepare_overlay:{image}:{workload_id}"));
            Ok(OverlayInfo {
                rootfs_path: "/rootfs".to_string(),
                upper_path: "/upper".to_string(),
                work_path: "/work".to_string(),
            })
        }
    }

    static TEMP_COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    // The worker owns a deliberately small fixed port range.  Tests that
    // bind a real loopback listener serialize access to it; fake supervisors
    // otherwise run in parallel without opening sockets.
    static TEST_SOCKET_PORT_LOCK: Mutex<()> = Mutex::new(());

    fn temp_counter() -> u64 {
        TEMP_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    }

    fn unique_name() -> String {
        format!("test-{}-{}", std::process::id(), temp_counter())
    }

    fn make_temp_dir() -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(unique_name());
        std::fs::create_dir_all(&dir).expect("create temp dir");
        dir
    }

    fn spec_with(image: crate::config::ImageRef, instance_id: &str) -> VmSpec {
        VmSpec {
            instance_id: crate::config::InstanceId::from(instance_id),
            assignment_id: crate::config::AssignmentId::from("demo-assignment"),
            image,
            resources: ResourceSpec::default(),
            service: None,
            lifetime: DEFAULT_LIFETIME,
            warn_ahead: std::time::Duration::from_secs(300),
        }
    }

    /// Everything a test needs: the started VM, the call record, the simulated
    /// VM state, and the stop-guard store (a per-test temp directory).
    struct FakeEnv {
        vm: ProvisionedVm,
        record: Arc<Mutex<FakeRecord>>,
        state: Arc<Mutex<FakeVmState>>,
        guards: StopGuardStore,
    }

    fn start_with_fake(spec: VmSpec, running: bool) -> FakeEnv {
        start_with_fake_state(
            spec,
            FakeVmState {
                running,
                stop_fails: false,
                stop_blocks: false,
            },
        )
    }

    fn start_with_fake_state(spec: VmSpec, state: FakeVmState) -> FakeEnv {
        let dir = make_temp_dir();
        let guards = StopGuardStore::new(dir);
        let record = Arc::new(Mutex::new(FakeRecord::default()));
        let state = Arc::new(Mutex::new(state));
        let backend = FakeVmBackend {
            record: Arc::clone(&record),
            state: Arc::clone(&state),
        };
        let vm = ProvisionedVm::start_with_backend(spec, Arc::new(backend), guards.clone(), None)
            .expect("start should succeed");
        FakeEnv {
            vm,
            record,
            state,
            guards,
        }
    }

    /// A free port in the worker-owned reserved range, for real-socket tests.
    fn free_reserved_port() -> u16 {
        // Supervisor-only fake tests allocate from the low end of the range.
        // Socket tests use the high end so parallel unit tests do not make a
        // fake supervisor observe a real listener on its allocated port.
        for port in (crate::config::PORT_RANGE_START
            ..crate::config::PORT_RANGE_START + crate::config::PORT_RANGE_SIZE)
            .rev()
        {
            if std::net::TcpListener::bind(("127.0.0.1", port)).is_ok() {
                return port;
            }
        }
        panic!("no free port in the reserved range");
    }

    #[test]
    fn start_new_vm_stages_image_and_pulls_resolved_reference() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, false);

        let record = env.record.lock().unwrap();
        assert!(
            record.calls.iter().any(|c| c.starts_with("attach:")),
            "attach"
        );
        assert!(
            record.calls.contains(&"start".to_string()),
            "start a new VM"
        );
        assert!(record.calls.contains(&"ping".to_string()), "ping");
        assert!(record.calls.contains(&"pull".to_string()), "pull");
        // No reconnect path for a fresh VM.
        assert!(
            !record.calls.contains(&"resources_match".to_string()),
            "no resources_match"
        );
        // The pull uses the resolved local reference, not the raw dir path.
        let pull_ref = record.pull_ref.clone().unwrap();
        assert!(pull_ref.starts_with("local-dir:"), "pull ref: {pull_ref}");
        let start_ref = record.start_ref.clone().unwrap();
        assert_eq!(pull_ref, start_ref, "start and pull use the same reference");
        // No service declared => no port mapping.
        assert!(
            record.start_ports.clone().unwrap().is_empty(),
            "no service => no port mapping"
        );
        drop(record);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn start_existing_vm_reconnects_without_starting() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, true);

        assert!(env.vm.reused_existing_vm(), "should report a reused VM");
        let record = env.record.lock().unwrap();
        assert!(record.calls.contains(&"try_connect_existing".to_string()));
        assert!(
            record.calls.contains(&"resources_match".to_string()),
            "verify resources"
        );
        assert!(
            record.calls.contains(&"mounts_match".to_string()),
            "verify mounts"
        );
        assert!(
            record.calls.contains(&"ports_match".to_string()),
            "verify ports"
        );
        assert!(record.calls.contains(&"ping".to_string()));
        assert!(record.calls.contains(&"pull".to_string()));
        assert!(
            !record.calls.contains(&"start".to_string()),
            "must not start an existing VM"
        );
        drop(record);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn start_passes_port_mapping_for_declared_service() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let mut spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        spec.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: Some(40000),
        });
        let env = start_with_fake(spec, false);

        let record = env.record.lock().unwrap();
        let ports = record.start_ports.clone().unwrap();
        assert_eq!(ports.len(), 1, "one mapping for one service");
        assert_eq!(ports[0].host, 40000);
        assert_eq!(ports[0].guest, 31337);
        drop(record);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn host_port_accessor_returns_service_host_port() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let mut spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        spec.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: Some(40001),
        });
        let env = start_with_fake(spec, false);
        assert_eq!(env.vm.host_port(), Some(40001));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn check_host_port_free_detects_a_bound_port() {
        let _socket_port_guard = TEST_SOCKET_PORT_LOCK.lock().expect("socket port lock");
        // Bind a port (the OS assigns a free one), verify the check flags it as
        // in use, then release it and verify the check passes (retries — on a
        // shared host the port can be taken by another process, or held
        // briefly, right after the drop).
        let port = free_reserved_port();
        let listener = std::net::TcpListener::bind(("127.0.0.1", port)).expect("bind a free port");
        let err = check_host_port_free(port).expect_err("a bound port must be detected as in use");
        assert!(err.to_string().contains("already in use"));
        drop(listener);
        for _ in 0..20 {
            if check_host_port_free(port).is_ok() {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        check_host_port_free(port).expect("the port is free after the listener is dropped");
    }

    #[test]
    fn check_host_port_closed_tolerates_a_short_vmm_forward_teardown_race() {
        let _socket_port_guard = TEST_SOCKET_PORT_LOCK.lock().expect("socket port lock");
        let instance_id = crate::config::InstanceId::from(unique_name());
        let port = free_reserved_port();
        let listener =
            std::net::TcpListener::bind(("127.0.0.1", port)).expect("bind a temporary forward");

        // A real VMM can make its guest agent unreachable shortly before its
        // TCP forward is released.  Closing this listener after the first
        // probe exercises exactly that bounded confirmation window.
        let closer = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(50));
            drop(listener);
        });
        let deadline = Instant::now() + Duration::from_millis(250);
        check_host_port_closed(&instance_id, port, deadline, Duration::from_millis(10))
            .expect("a shortly delayed forward teardown is confirmed");
        closer.join().expect("forward closer joins");
    }

    #[test]
    fn start_runs_the_image_entrypoint_on_a_fresh_start() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, false);
        let record = env.record.lock().unwrap();
        assert!(
            record.calls.contains(&"run".to_string()),
            "a fresh start must run the entrypoint"
        );
        assert_eq!(
            record.run_overlay.as_deref(),
            Some(name.as_str()),
            "the run is keyed by the instance id"
        );
        drop(record);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn start_does_not_rerun_the_entrypoint_on_reconnect() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, true);
        let record = env.record.lock().unwrap();
        assert!(
            !record.calls.contains(&"run".to_string()),
            "a reconnect must not rerun the entrypoint"
        );
        drop(record);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    fn fresh_fake_backend(running: bool) -> Arc<dyn VmBackend> {
        Arc::new(FakeVmBackend {
            record: Arc::new(Mutex::new(FakeRecord::default())),
            state: Arc::new(Mutex::new(FakeVmState {
                running,
                stop_fails: false,
                stop_blocks: false,
            })),
        })
    }

    /// A short confirmation policy so a stuck stop fails quickly in tests.
    fn short_stop_policy() -> StopPolicy {
        StopPolicy {
            confirm_timeout: Duration::from_millis(200),
            poll_interval: Duration::from_millis(20),
        }
    }

    #[test]
    fn destroy_stops_wipes_storage_and_writes_guard() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, false);

        env.vm.destroy().expect("destroy should succeed");
        let record = env.record.lock().unwrap();
        assert!(record.calls.contains(&"stop".to_string()), "stop");
        assert!(
            record.calls.contains(&"cleanup_storage".to_string()),
            "wipe storage"
        );
        // The wipe happens only after the confirmed stop.
        let stop_idx = record.calls.iter().position(|c| c == "stop").unwrap();
        let wipe_idx = record
            .calls
            .iter()
            .position(|c| c == "cleanup_storage")
            .unwrap();
        assert!(stop_idx < wipe_idx, "stop before wipe");
        drop(record);
        let guard = env
            .guards
            .load(&name)
            .expect("guard load")
            .expect("guard should be written");
        assert_eq!(guard.reason, StopGuardReason::Destroyed, "guard reason");
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn stop_confirms_gone_and_writes_guard() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, false);
        assert!(
            env.state.lock().unwrap().running,
            "VM is running before stop"
        );

        env.vm.stop().expect("stop should succeed");

        assert!(!env.state.lock().unwrap().running, "VM is gone after stop");
        let guard = env
            .guards
            .load(&name)
            .expect("guard load")
            .expect("guard should be written");
        assert_eq!(guard.instance_id, name);
        assert_eq!(guard.reason, StopGuardReason::Stopped, "guard reason");
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn stop_is_idempotent() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, false);

        env.vm.stop().expect("first stop should succeed");
        env.vm.stop().expect("a second stop should also succeed");
        assert!(env.guards.load(&name).unwrap().is_some(), "guard present");
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn a_dropped_handle_detaches_but_never_stops_the_vm() {
        // Regression: a `ProvisionedVm` dropped while its VM is running
        // (e.g. a start completion dropped on a clean worker exit) must
        // detach, never kill — the VM survives (reparented) and
        // `recover()` re-adopts it. A drop-kill would have killed a
        // running/booting VM.
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, true);
        assert!(env.state.lock().unwrap().running, "VM running before drop");

        drop(env.vm);

        let record = env.record.lock().unwrap();
        assert!(
            record.calls.contains(&"detach".to_string()),
            "drop detaches: {:?}",
            record.calls
        );
        assert!(
            !record.calls.contains(&"stop".to_string()),
            "drop must not stop: {:?}",
            record.calls
        );
        drop(record);
        assert!(
            env.state.lock().unwrap().running,
            "the VM survives the drop"
        );
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn stop_fails_when_the_stop_call_fails() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake_state(
            spec,
            FakeVmState {
                running: true,
                stop_fails: true,
                stop_blocks: false,
            },
        );

        let error = env
            .vm
            .stop_with_policy(short_stop_policy())
            .expect_err("an unconfirmed stop must fail");
        assert!(
            matches!(error, WorkerError::StopNotConfirmed { .. }),
            "error: {error}"
        );
        assert!(env.state.lock().unwrap().running, "the VM stays reserved");
        assert!(
            env.guards.load(&name).unwrap().is_none(),
            "no guard written"
        );
        let record = env.record.lock().unwrap();
        assert!(
            !record.calls.contains(&"cleanup_storage".to_string()),
            "storage untouched"
        );
        drop(record);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn stop_fails_when_the_vm_stays_reachable() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake_state(
            spec,
            FakeVmState {
                running: true,
                stop_fails: false,
                stop_blocks: true,
            },
        );

        let error = env
            .vm
            .stop_with_policy(short_stop_policy())
            .expect_err("a stuck stop must fail at the timeout");
        assert!(
            matches!(error, WorkerError::StopNotConfirmed { .. }),
            "error: {error}"
        );
        assert!(
            env.guards.load(&name).unwrap().is_none(),
            "no guard written"
        );
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn stop_fails_while_the_service_port_is_still_open() {
        let _socket_port_guard = TEST_SOCKET_PORT_LOCK.lock().expect("socket port lock");
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let host_port = free_reserved_port();
        let mut spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        spec.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: Some(host_port),
        });
        let env = start_with_fake(spec, false);

        // Simulate the VM's publisher still holding the loopback port.
        let listener =
            std::net::TcpListener::bind(("127.0.0.1", host_port)).expect("bind the host port");

        let error = env
            .vm
            .stop()
            .expect_err("a still-open port must fail the stop");
        assert!(
            matches!(error, WorkerError::StopNotConfirmed { .. }),
            "error: {error}"
        );
        assert!(
            env.guards.load(&name).unwrap().is_none(),
            "no guard written"
        );

        // The publisher dies: the port is released, the stop confirms.
        drop(listener);
        env.vm
            .stop()
            .expect("stop should succeed once the port is closed");
        assert!(env.guards.load(&name).unwrap().is_some(), "guard written");
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn destroy_keeps_storage_when_the_stop_is_unconfirmed() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake_state(
            spec,
            FakeVmState {
                running: true,
                stop_fails: false,
                stop_blocks: true,
            },
        );

        env.vm
            .destroy_with_policy(short_stop_policy())
            .expect_err("an unconfirmed destroy must fail");
        let record = env.record.lock().unwrap();
        assert!(
            !record.calls.contains(&"cleanup_storage".to_string()),
            "storage stays intact when the stop is unconfirmed"
        );
        drop(record);
        assert!(
            env.guards.load(&name).unwrap().is_none(),
            "no guard written"
        );
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn start_is_blocked_by_a_guard_until_it_is_cleared() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec.clone(), false);
        env.vm.stop().expect("stop writes the guard");

        // A delayed or duplicate start is blocked.
        let error = match ProvisionedVm::start_with_backend(
            spec.clone(),
            fresh_fake_backend(false),
            env.guards.clone(),
            None,
        ) {
            Err(error) => error,
            Ok(_) => panic!("a guarded start must be blocked"),
        };
        assert!(
            matches!(error, WorkerError::StopGuardActive { .. }),
            "error: {error}"
        );

        // An explicit clear unblocks it.
        env.guards.clear(&name).expect("clear the guard");
        ProvisionedVm::start_with_backend(
            spec,
            fresh_fake_backend(false),
            env.guards.clone(),
            None,
        )
        .expect("start succeeds after the guard is cleared");
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn start_is_blocked_by_a_guard_even_when_the_vm_is_running() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec.clone(), false);
        env.vm.stop().expect("stop writes the guard");
        // Simulate an out-of-band restart: the VM is running again, but the
        // guard was never cleared.
        env.state.lock().unwrap().running = true;

        let error = match ProvisionedVm::start_with_backend(
            spec,
            fresh_fake_backend(true),
            env.guards.clone(),
            None,
        ) {
            Err(error) => error,
            Ok(_) => panic!("a stale guard must block even a running VM (fail-closed)"),
        };
        assert!(
            matches!(error, WorkerError::StopGuardActive { .. }),
            "error: {error}"
        );
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn start_is_blocked_by_an_unreadable_guard() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec.clone(), false);
        // Corrupt the guard file.
        std::fs::write(env.guards.path(&name).unwrap(), b"not json").expect("corrupt the guard");

        let error = match ProvisionedVm::start_with_backend(
            spec,
            fresh_fake_backend(false),
            env.guards.clone(),
            None,
        ) {
            Err(error) => error,
            Ok(_) => panic!("an unreadable guard must block (fail-closed)"),
        };
        assert!(
            matches!(error, WorkerError::StopGuardUnreadable { .. }),
            "error: {error}"
        );
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    #[cfg(unix)]
    // Intentional: the test creates a zombie (a SIGKILL'd child that is
    // not waited on) to verify the reaper removes it.
    #[allow(clippy::zombie_processes)]
    fn reap_pid_file_reaps_an_exited_child_but_not_a_running_one() {
        use std::process::{Command, Stdio};
        use std::time::Duration;

        // A child we SIGKILL and do NOT wait on becomes a zombie: visible
        // to `kill(pid, 0)` until reaped — exactly what the stop's
        // liveness check sees.
        let dead = Command::new("sleep")
            .arg("30")
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .spawn()
            .expect("spawn child");
        let dead_pid = dead.id() as i32;
        unsafe {
            libc::kill(dead_pid, 9);
        }
        std::thread::sleep(Duration::from_millis(300));
        assert_eq!(
            unsafe { libc::kill(dead_pid, 0) },
            0,
            "the zombie is still visible before the reap"
        );

        let dir = std::env::temp_dir().join(format!(
            "ainigma-reap-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        std::fs::create_dir_all(&dir).expect("create dir");
        let pid_file = dir.join("agent.pid");
        std::fs::write(&pid_file, format!("{dead_pid}\n12345\n")).expect("write pid file");

        reap_pid_file(&pid_file);
        assert_eq!(
            unsafe { libc::kill(dead_pid, 0) },
            -1,
            "the zombie was reaped (kill(pid, 0) now fails)"
        );

        // A still-running child is untouched (waitpid WNOHANG returns 0).
        let mut live = Command::new("sleep")
            .arg("30")
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .spawn()
            .expect("spawn child");
        let live_pid = live.id() as i32;
        std::fs::write(&pid_file, format!("{live_pid}\n")).expect("write pid file");
        reap_pid_file(&pid_file);
        assert_eq!(
            unsafe { libc::kill(live_pid, 0) },
            0,
            "a running child is untouched"
        );
        live.kill().ok();
        live.wait().ok();
        std::fs::remove_dir_all(&dir).ok();
    }
}
