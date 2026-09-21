use crate::config::SandboxSpec;
use crate::error::{Result, WorkerError};
use crate::sandbox::{SandboxBackend, SandboxInstance, backend_for};
use crate::stop_guard::{StopGuard, StopGuardReason, StopGuardStore};
use std::net::TcpStream;
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime};

/// Whether a process exists. Used only with a backend-provided, durable
/// orphan-abort PID.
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

/// Best-effort SIGKILL for a backend-provided orphan-abort PID.
pub fn kill_pid(pid: u32) {
    #[cfg(unix)]
    unsafe {
        libc::kill(pid as i32, libc::SIGKILL);
    }
    #[cfg(not(unix))]
    let _ = pid;
}

// ============================================================================
// ProvisionedSandbox
// ============================================================================

/// How long `stop`/`destroy` wait for termination to be confirmed.
#[derive(Debug, Clone, Copy)]
pub struct StopPolicy {
    /// Upper bound for waiting until the sandbox is gone after `stop()`.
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

/// A running named sandbox managed through the runtime-neutral backend seam.
pub struct ProvisionedSandbox {
    instance: Box<dyn SandboxInstance>,
    spec: SandboxSpec,
    guards: StopGuardStore,
    reused_existing_sandbox: bool,
}

impl ProvisionedSandbox {
    /// Start or reconnect using the runtime persisted in the specification.
    pub fn start(spec: SandboxSpec) -> Result<Self> {
        let backend = backend_for(spec.runtime);
        Self::start_with_backend(spec, backend, StopGuardStore::default(), None)
    }

    /// Start (or reconnect to) a named sandbox using the given backend and stop-
    /// guard store. The backend seam lets the full provisioning logic be
    /// exercised without a real sandbox.
    ///
    /// `on_boot` is called (synchronously, on the calling thread) as soon as
    /// the boot subprocess is spawned — before the pull/ready phase — with
    /// its pid (the supervisor persists it to the record so a worker
    /// restart mid-provisioning can kill the orphaned boot in `recover()`).
    ///
    /// Fail-closed: if a stop guard (tombstone) exists for this `instance_id`,
    /// the start is blocked — a delayed or duplicate start must not silently
    /// recreate a sandbox that was intentionally stopped. This holds even when a sandbox
    /// with the name is running (a stale guard after an out-of-band restart
    /// must be cleared explicitly).
    pub fn start_with_backend(
        spec: SandboxSpec,
        backend: Arc<dyn SandboxBackend>,
        guards: StopGuardStore,
        on_boot: Option<Box<dyn FnOnce(Option<u32>) + Send>>,
    ) -> Result<Self> {
        spec.validate()?;
        if backend.runtime() != spec.runtime {
            return Err(WorkerError::InvalidSpec(format!(
                "sandbox specification selects {:?}, but worker backend is {:?}",
                spec.runtime,
                backend.runtime()
            )));
        }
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

        let instance = backend.attach(&spec)?;
        let reused_existing_sandbox = instance.try_connect_existing();
        let mut preparation_started = false;
        let result = (|| {
            if reused_existing_sandbox {
                instance.validate_reuse(&spec)?;
                preparation_started = true;
                instance.reconnect(&spec)
            } else {
                // Fail fast if the reserved host port is already bound by another
                // process (e.g. a leftover sandbox), so a collision is a clear up-front
                // error instead of a late boot failure deep in the virtio-net runtime.
                if let Some(host_port) = spec.service.as_ref().and_then(|s| s.host_port) {
                    check_host_port_free(host_port)?;
                }
                // This function runs on the bounded per-sandbox start thread;
                // image I/O never blocks the supervisor or async DB loop.
                preparation_started = true;
                instance.provision(&spec, on_boot)
            }
        })();
        if let Err(error) = result {
            if preparation_started {
                cleanup_failed_start(instance.as_ref(), &spec, reused_existing_sandbox);
            }
            instance.detach();
            return Err(error);
        }

        Ok(Self {
            instance,
            spec,
            guards,
            reused_existing_sandbox,
        })
    }

    pub fn instance_id(&self) -> &crate::config::InstanceId {
        &self.spec.instance_id
    }

    pub fn spec(&self) -> &SandboxSpec {
        &self.spec
    }

    /// The loopback host port the declared service is mapped to, if any.
    pub fn host_port(&self) -> Option<u16> {
        self.spec
            .service
            .as_ref()
            .and_then(|service| service.host_port)
    }

    pub fn reused_existing_sandbox(&self) -> bool {
        self.reused_existing_sandbox
    }

    /// Strong stop: terminate the sandbox's process subtree, wait for the sandbox to be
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
    /// lives outside the sandbox's data directory, so the wipe cannot remove it.
    pub fn destroy(&self) -> Result<()> {
        self.destroy_with_policy(StopPolicy::default())
    }

    /// Strong stop + storage wipe with an explicit confirmation policy.
    pub fn destroy_with_policy(&self, policy: StopPolicy) -> Result<()> {
        self.confirm_stop(policy, StopGuardReason::Destroyed)?;
        self.instance.cleanup_storage()
    }

    /// The strong-stop sequence for this sandbox (see [`confirm_stop`]).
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

    /// Leave the named sandbox running after this process exits.
    pub fn detach(&self) {
        self.instance.detach();
    }
}

/// The strong-stop sequence, operating on any attached sandbox instance. Every
/// step must succeed; a failure at any step aborts before the guard is
/// written and before storage is touched.
pub fn confirm_stop(
    instance: &dyn SandboxInstance,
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
    instance: &dyn SandboxInstance,
    instance_id: &crate::config::InstanceId,
    host_port: Option<u16>,
    policy: StopPolicy,
) -> Result<()> {
    // 1. Ask the selected backend to stop its identity-verified resource;
    //    a still-running sandbox is an error.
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

    // 2. Wait for the sandbox to be gone (agent unreachable / process dead).
    wait_for_vm_gone(instance, instance_id, deadline, policy.poll_interval)?;
    // 3. Verify the loopback service port is closed (when a service is
    //    declared). A still-open port means the sandbox's process is not fully
    //    gone.
    if let Some(host_port) = host_port {
        check_host_port_closed(instance_id, host_port, deadline, policy.poll_interval)?;
    }
    instance.release_image()?;
    Ok(())
}

impl Drop for ProvisionedSandbox {
    fn drop(&mut self) {
        // Detach, never kill: the handle can outlive the sandbox's desired
        // lifetime — in the worker, a start's completion sits in the
        // supervisor's channel until it is applied, and a clean process
        // exit (or a send failure after the supervisor was dropped)
        // drops it while the sandbox is running. A drop-kill would then kill
        // a running (or booting) sandbox on a clean worker exit; the sandbox must
        // survive (reparented) and `recover()` re-adopts it. The stop
        // paths are explicit: `stop()` (the API), and the late-completion
        // kill in the supervisor's `apply_start_resolution` (fail-closed).
        self.instance.detach();
    }
}

/// Fail fast if the reserved host port is already bound by another process
/// (e.g. a leftover sandbox), so a port collision is a clear up-front error instead
/// of a late boot failure deep in the virtio-net runtime. Probes the loopback
/// address the virtio-net publisher binds; the probe is released immediately, so
/// a concurrent bind in the tiny window before the sandbox starts would still surface
/// as the runtime's own `Address in use` error (a rare race, acceptable).
fn check_host_port_free(host_port: u16) -> Result<()> {
    match std::net::TcpListener::bind(("127.0.0.1", host_port)) {
        Ok(_probe) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::AddrInUse => {
            Err(WorkerError::InvalidSpec(format!(
                "host port {host_port} is already in use; pick another port in the reserved range (40000-40099) or stop the sandbox using it"
            )))
        }
        Err(error) => Err(WorkerError::Io(error)),
    }
}

/// Wait until the sandbox is gone (agent unreachable / process dead), bounded by
/// the overall stop-confirmation deadline.
fn wait_for_vm_gone(
    instance: &dyn SandboxInstance,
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
                detail: "sandbox is still reachable when its confirmation deadline elapsed"
                    .to_string(),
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

fn cleanup_failed_start(
    instance: &dyn SandboxInstance,
    spec: &SandboxSpec,
    reused_existing_sandbox: bool,
) {
    if reused_existing_sandbox {
        return;
    }
    if let Err(error) = confirm_termination(
        instance,
        &spec.instance_id,
        spec.service.as_ref().and_then(|s| s.host_port),
        StopPolicy::default(),
    ) {
        tracing::warn!(%error, "failed to clean up sandbox after startup failure");
    }
}

// ============================================================================
// Tests (run the full provisioning logic without a real sandbox)
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{DEFAULT_LIFETIME, ResourceSpec, SandboxSpec, ServiceSpec};
    use std::sync::Mutex;

    /// A backend that records calls and returns canned results, so the full
    /// `ProvisionedSandbox::start` orchestration runs without a real microVM.
    #[derive(Default)]
    struct FakeRecord {
        calls: Vec<String>,
        provisioned_service: Option<Option<(u16, u16)>>,
    }

    struct FakeSandboxState {
        running: bool,
        stop_fails: bool,
        stop_blocks: bool,
    }

    struct FakeSandboxBackend {
        record: Arc<Mutex<FakeRecord>>,
        state: Arc<Mutex<FakeSandboxState>>,
    }

    struct FakeSandboxInstance {
        record: Arc<Mutex<FakeRecord>>,
        state: Arc<Mutex<FakeSandboxState>>,
    }

    impl SandboxBackend for FakeSandboxBackend {
        fn runtime(&self) -> crate::SandboxRuntime {
            crate::SandboxRuntime::default()
        }

        fn attach(&self, spec: &SandboxSpec) -> Result<Box<dyn SandboxInstance>> {
            self.record
                .lock()
                .unwrap()
                .calls
                .push(format!("attach:{}", spec.instance_id));
            Ok(Box::new(FakeSandboxInstance {
                record: Arc::clone(&self.record),
                state: Arc::clone(&self.state),
            }))
        }

        fn enumerate_running(&self) -> Result<Vec<crate::config::InstanceId>> {
            Ok(Vec::new())
        }

        fn process_alive(&self, _instance_id: &crate::config::InstanceId) -> Option<bool> {
            Some(self.state.lock().unwrap().running)
        }
    }

    impl SandboxInstance for FakeSandboxInstance {
        fn try_connect_existing(&self) -> bool {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("try_connect_existing".to_string());
            self.state.lock().unwrap().running
        }

        fn validate_reuse(&self, _spec: &SandboxSpec) -> Result<()> {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("validate_reuse".to_string());
            Ok(())
        }

        fn provision(
            &self,
            spec: &SandboxSpec,
            on_boot: Option<Box<dyn FnOnce(Option<u32>) + Send>>,
        ) -> Result<()> {
            let service = spec.service.as_ref().map(|service| {
                (
                    service.host_port.expect("allocated host port"),
                    service.guest_port,
                )
            });
            let mut record = self.record.lock().unwrap();
            record.calls.push("provision".to_string());
            record.provisioned_service = Some(service);
            drop(record);
            self.state.lock().unwrap().running = true;
            if let Some(on_boot) = on_boot {
                on_boot(None);
            }
            Ok(())
        }

        fn reconnect(&self, _spec: &SandboxSpec) -> Result<()> {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("reconnect".to_string());
            Ok(())
        }

        fn stop(&self) -> Result<()> {
            self.record.lock().unwrap().calls.push("stop".to_string());
            let mut state = self.state.lock().unwrap();
            if state.stop_fails {
                return Err(WorkerError::SandboxRuntime {
                    runtime: "fake",
                    detail: "simulated stop failure".into(),
                });
            }
            if !state.stop_blocks {
                state.running = false;
            }
            Ok(())
        }

        fn cleanup_storage(&self) -> Result<()> {
            self.record
                .lock()
                .unwrap()
                .calls
                .push("cleanup_storage".to_string());
            Ok(())
        }

        fn detach(&self) {
            self.record.lock().unwrap().calls.push("detach".to_string());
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

    fn spec_with(image: crate::config::ImageRef, instance_id: &str) -> SandboxSpec {
        SandboxSpec {
            instance_id: crate::config::InstanceId::from(instance_id),
            assignment_id: crate::config::AssignmentId::from("demo-assignment"),
            runtime: crate::SandboxRuntime::default(),
            isolation: crate::IsolationProfile::Standard,
            image,
            resources: ResourceSpec::default(),
            service: None,
            lifetime: DEFAULT_LIFETIME,
            warn_ahead: std::time::Duration::from_secs(300),
        }
    }

    /// Everything a test needs: the started sandbox, the call record, the simulated
    /// sandbox state, and the stop-guard store (a per-test temp directory).
    struct FakeEnv {
        vm: ProvisionedSandbox,
        record: Arc<Mutex<FakeRecord>>,
        state: Arc<Mutex<FakeSandboxState>>,
        guards: StopGuardStore,
    }

    fn start_with_fake(spec: SandboxSpec, running: bool) -> FakeEnv {
        start_with_fake_state(
            spec,
            FakeSandboxState {
                running,
                stop_fails: false,
                stop_blocks: false,
            },
        )
    }

    fn start_with_fake_state(spec: SandboxSpec, state: FakeSandboxState) -> FakeEnv {
        let dir = make_temp_dir();
        let guards = StopGuardStore::new(dir);
        let record = Arc::new(Mutex::new(FakeRecord::default()));
        let state = Arc::new(Mutex::new(state));
        let backend = FakeSandboxBackend {
            record: Arc::clone(&record),
            state: Arc::clone(&state),
        };
        let vm =
            ProvisionedSandbox::start_with_backend(spec, Arc::new(backend), guards.clone(), None)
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
    fn start_new_sandbox_provisions_once() {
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
        assert!(record.calls.contains(&"provision".to_string()));
        assert!(!record.calls.contains(&"validate_reuse".to_string()));
        assert_eq!(record.provisioned_service, Some(None));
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

        assert!(
            env.vm.reused_existing_sandbox(),
            "should report a reused sandbox"
        );
        let record = env.record.lock().unwrap();
        assert!(record.calls.contains(&"try_connect_existing".to_string()));
        assert!(record.calls.contains(&"validate_reuse".to_string()));
        assert!(record.calls.contains(&"reconnect".to_string()));
        assert!(!record.calls.contains(&"provision".to_string()));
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
        assert_eq!(record.provisioned_service, Some(Some((40000, 31337))));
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
        // Keep the OS-assigned listener open while obtaining its port. Picking
        // a port with a bind/drop/rebind sequence races other workspace test
        // processes and can poison this suite's socket-test mutex.
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).expect("bind a free port");
        let port = listener.local_addr().expect("listener address").port();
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
        let listener =
            std::net::TcpListener::bind(("127.0.0.1", 0)).expect("bind a temporary forward");
        let port = listener.local_addr().expect("listener address").port();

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
    fn fresh_start_uses_provision_not_reconnect() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, false);
        let record = env.record.lock().unwrap();
        assert!(record.calls.contains(&"provision".to_string()));
        assert!(!record.calls.contains(&"reconnect".to_string()));
        drop(record);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    #[test]
    fn existing_start_uses_reconnect_not_provision() {
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, true);
        let record = env.record.lock().unwrap();
        assert!(record.calls.contains(&"reconnect".to_string()));
        assert!(!record.calls.contains(&"provision".to_string()));
        drop(record);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(env.guards.dir()).ok();
    }

    fn fresh_fake_backend(running: bool) -> Arc<dyn SandboxBackend> {
        Arc::new(FakeSandboxBackend {
            record: Arc::new(Mutex::new(FakeRecord::default())),
            state: Arc::new(Mutex::new(FakeSandboxState {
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
            "sandbox is running before stop"
        );

        env.vm.stop().expect("stop should succeed");

        assert!(
            !env.state.lock().unwrap().running,
            "sandbox is gone after stop"
        );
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
        // Regression: a `ProvisionedSandbox` dropped while its sandbox is running
        // (e.g. a start completion dropped on a clean worker exit) must
        // detach, never kill — the sandbox survives (reparented) and
        // `recover()` re-adopts it. A drop-kill would have killed a
        // running/booting sandbox.
        let name = crate::config::InstanceId::from(unique_name());
        let dir = make_temp_dir();
        let spec = spec_with(
            crate::config::ImageRef::RootfsDir(dir.clone()),
            name.as_str(),
        );
        let env = start_with_fake(spec, true);
        assert!(
            env.state.lock().unwrap().running,
            "sandbox running before drop"
        );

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
            "the sandbox survives the drop"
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
            FakeSandboxState {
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
        assert!(
            env.state.lock().unwrap().running,
            "the sandbox stays reserved"
        );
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
            FakeSandboxState {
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

        // Simulate the sandbox's publisher still holding the loopback port.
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
            FakeSandboxState {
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
        let error = match ProvisionedSandbox::start_with_backend(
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
        ProvisionedSandbox::start_with_backend(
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
        // Simulate an out-of-band restart: the sandbox is running again, but the
        // guard was never cleared.
        env.state.lock().unwrap().running = true;

        let error = match ProvisionedSandbox::start_with_backend(
            spec,
            fresh_fake_backend(true),
            env.guards.clone(),
            None,
        ) {
            Err(error) => error,
            Ok(_) => panic!("a stale guard must block even a running sandbox (fail-closed)"),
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

        let error = match ProvisionedSandbox::start_with_backend(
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
    #[cfg(feature = "smolvm")]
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

        crate::sandbox::smolvm::reap_pid_file(&pid_file);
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
        crate::sandbox::smolvm::reap_pid_file(&pid_file);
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
