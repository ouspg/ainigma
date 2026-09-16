//! The worker: the main loop around the supervisor.
//!
//! The worker owns the process lifecycle, I/O, and command mapping; the
//! supervisor owns state, guarantees, and the tick/op threads. The worker
//! is DB-free in Phase 5: `NoCommandSource` (no queue yet) +
//! `NoopStateSink` (no snapshot yet). Phase 6 drops in a pgmq
//! `CommandSource` (in-flight long-poll in) and a pgmq **event** `StateSink`
//! (events out) — the loop shape does not change.
//!
//! Command lifecycle (no ack-on-accept): `wait_for_command` is a `pgmq.read`
//! — it makes the command **in-flight** (invisible, non-destructive) and the
//! message **stays in the queue** until a **terminal** domain transition
//! commits, at which point the **DB side** archives it (by message id). A
//! command is therefore never deleted unless its terminal outcome is durably
//! committed (no "queue deleted but DB outcome missing"). The worker does
//! **not** delete/ack the message — there is no `ack()` on `CommandSource`.
//! A transient (non-terminal) outcome is simply not archived (redelivery
//! retries); the ops are idempotent/state-guarded, so redelivery is safe.

use crate::config::{duration_seconds, VmSpec};
use crate::error::{Result, WorkerError};
use crate::fleet::{VmRecord, VmState};
use crate::supervisor::{SupervisorConfig, VmSupervisor};
use serde::{Deserialize, Serialize};
use std::sync::{
    Mutex,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};

/// The loop's pacing: the maximum wait for a command (Phase 6: the pgmq
/// long-poll window).
pub const DEFAULT_TICK_INTERVAL: Duration = Duration::from_secs(5);
/// The bounded wait for the graceful-shutdown drain.
pub const DEFAULT_SHUTDOWN_DRAIN_TIMEOUT: Duration = Duration::from_secs(30);

string_newtype!(
    CommandId,
    r"An opaque command identity (Phase 6: the pgmq message id). A newtype so a
command id can never be confused with an instance/assignment id."
);

string_newtype!(
    HostId,
    r"The worker's host identity (the snapshot key; Phase 6: the PostgREST
upsert key). A newtype so it can never be confused with an
instance/assignment id."
);

/// A self-contained worker command — the Phase 6 pgmq payload shape.
///
/// Everything the worker needs is in the command (ids, image, resources,
/// service, lifetime, warn-ahead, extension duration): the worker never
/// queries the DB to provision.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum WorkerCommand {
    /// Provision (or re-provision) an instance.
    Provision { spec: VmSpec },
    /// Stop the instance (strong stop: confirmed termination + guard).
    Stop { instance_id: crate::config::InstanceId },
    /// Restart the instance (fresh incarnation; the CTF restart semantics).
    Restart { instance_id: crate::config::InstanceId },
    /// A DB-authoritative lifetime extension (the duration is in the
    /// command; the worker caps it at the per-incarnation `max_lifetime`).
    Extend {
        instance_id: crate::config::InstanceId,
        #[serde(with = "duration_seconds")]
        duration: Duration,
    },
    /// Assignment-wide teardown.
    TerminateAssignment { assignment_id: crate::config::AssignmentId },
}

/// A received command: identity + payload.
#[derive(Debug, Clone)]
pub struct ReceivedCommand {
    pub id: CommandId,
    pub command: WorkerCommand,
}

/// A source of worker commands.
///
/// Phase 5: `NoCommandSource` (the control loop only). Phase 6: a pgmq
/// consumer — `wait_for_command` is the long-poll (`sleep_seconds`), an
/// in-flight, non-destructive read. The worker does **not** delete/ack
/// the message; the DB side archives it on the terminal commit (by
/// message id), so a command is never deleted unless its terminal
/// outcome is durably committed.
pub trait CommandSource: Send {
    /// Wait for the next command, up to `timeout` (the loop's pacing).
    ///
    /// Phase 6: a `pgmq.read` long-poll — it makes the command **in-flight**
    /// (invisible, non-destructive). The message **stays in the queue**; the
    /// worker does not delete/ack it. The DB side archives it on the
    /// terminal commit (by message id), so a command is never deleted unless
    /// its terminal outcome is durably committed.
    fn wait_for_command(
        &mut self,
        timeout: Duration,
    ) -> Result<Option<ReceivedCommand>>;
}

/// No command source (Phase 5): the worker runs the control loop only
/// (tick, manifest, graceful shutdown). The production mutation path is
/// the Phase 6 queue; the CLI is read-only.
#[derive(Default)]
pub struct NoCommandSource;

impl CommandSource for NoCommandSource {
    fn wait_for_command(
        &mut self,
        timeout: Duration,
    ) -> Result<Option<ReceivedCommand>> {
        std::thread::sleep(timeout);
        Ok(None)
    }
}

/// An in-memory command source (tests): a FIFO queue with a bounded
/// wait.
pub struct InMemoryCommandSource {
    queue: Mutex<std::collections::VecDeque<ReceivedCommand>>,
}

impl InMemoryCommandSource {
    pub fn new() -> Self {
        Self {
            queue: Mutex::new(std::collections::VecDeque::new()),
        }
    }
    /// Queue a command for the loop to pick up (returns its id).
    pub fn push(&self, command: WorkerCommand) -> CommandId {
        let mut queue = self.queue.lock().unwrap();
        let id = CommandId::new(format!("test-{}-{}", command.label(), queue.len()));
        queue.push_back(ReceivedCommand {
            id: id.clone(),
            command,
        });
        id
    }
}

impl Default for InMemoryCommandSource {
    fn default() -> Self {
        Self::new()
    }
}

impl CommandSource for InMemoryCommandSource {
    fn wait_for_command(
        &mut self,
        timeout: Duration,
    ) -> Result<Option<ReceivedCommand>> {
        let deadline = Instant::now() + timeout;
        loop {
            if let Some(command) = self.queue.lock().unwrap().pop_front() {
                return Ok(Some(command));
            }
            if Instant::now() >= deadline {
                return Ok(None);
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}

impl WorkerCommand {
    /// A short label for test command ids.
    fn label(&self) -> &'static str {
        match self {
            WorkerCommand::Provision { .. } => "provision",
            WorkerCommand::Stop { .. } => "stop",
            WorkerCommand::Restart { .. } => "restart",
            WorkerCommand::Extend { .. } => "extend",
            WorkerCommand::TerminateAssignment { .. } => "terminate",
        }
    }
}

/// A sink for the fleet's outbound messages (best-effort; a DB outage
/// never gates the control loop).
///
/// Phase 5: `NoopStateSink`. Phase 6: a pgmq **event** queue — the
/// drained `VmEvent`s (with the ingress meta + the command message id)
/// are sent to the event queue. This is repurposed from a full-state
/// `vm_instances` upsert to an event stream (see the plan, 6.0).
pub trait StateSink: Send {
    fn publish(&mut self, host_id: &HostId, records: &[VmRecord]) -> Result<()>;
}

/// No state sink (Phase 5): the local manifest is the only durable state.
#[derive(Default)]
pub struct NoopStateSink;

impl StateSink for NoopStateSink {
    fn publish(&mut self, _host_id: &HostId, _records: &[VmRecord]) -> Result<()> {
        Ok(())
    }
}

/// The worker's configuration (env + defaults; the Phase 6 Supabase
/// connection fields — the pooler host/port, the DB user/password, and
/// the command + event queue names — are added with the bridge).
#[derive(Debug, Clone)]
pub struct WorkerConfig {
    /// The host identity that keys the events (Phase 6).
    pub host_id: HostId,
    /// The loop's pacing: the maximum wait for a command (Phase 6: the
    /// pgmq long-poll window).
    pub tick_interval: Duration,
    /// The bounded wait for the graceful-shutdown drain.
    pub shutdown_drain_timeout: Duration,
    /// The supervisor's configuration.
    pub supervisor: SupervisorConfig,
}

impl WorkerConfig {
    /// Env + defaults: `AINIGMA_HOST_ID` (or `HOSTNAME`, or
    /// `ainigma-host`), `AINIGMA_WORKER_TICK_SECS`,
    /// `AINIGMA_WORKER_DRAIN_SECS`. A missing or malformed value
    /// falls back to the default (the knobs are low-risk: loop pacing
    /// and the drain bound); the Phase 6 connection fields (pooler
    /// host/port, DB user/password, queue names) will fail startup when
    /// missing/malformed instead.
    pub fn from_env() -> Self {
        Self {
            host_id: HostId::new(
                std::env::var("AINIGMA_HOST_ID")
                    .or_else(|_| std::env::var("HOSTNAME"))
                    .unwrap_or_else(|_| "ainigma-host".to_string()),
            ),
            tick_interval: std::env::var("AINIGMA_WORKER_TICK_SECS")
                .ok()
                .and_then(|value| value.parse().ok())
                .map(Duration::from_secs)
                .unwrap_or(DEFAULT_TICK_INTERVAL),
            shutdown_drain_timeout: std::env::var("AINIGMA_WORKER_DRAIN_SECS")
                .ok()
                .and_then(|value| value.parse().ok())
                .map(Duration::from_secs)
                .unwrap_or(DEFAULT_SHUTDOWN_DRAIN_TIMEOUT),
            supervisor: SupervisorConfig::default(),
        }
    }
}

impl Default for WorkerConfig {
    fn default() -> Self {
        Self {
            host_id: HostId::new("ainigma-host"),
            tick_interval: DEFAULT_TICK_INTERVAL,
            shutdown_drain_timeout: DEFAULT_SHUTDOWN_DRAIN_TIMEOUT,
            supervisor: SupervisorConfig::default(),
        }
    }
}

/// The outcome of handling a command (drives logging + whether the
/// command is a *terminal* outcome the DB side can archive on).
#[derive(Debug, Clone)]
pub enum CommandOutcome {
    /// The op was accepted (in flight) — the terminal event (e.g.
    /// `Started`/`Failed`) arrives later via the event sink; the command
    /// stays in the queue until that terminal commit.
    Accepted,
    /// A permanent no-op (unknown instance, already in the target state,
    /// a cap refusal) — a *terminal* outcome in itself (no VM change);
    /// the DB side archives the command now.
    Noop(String),
    /// A transient failure (backend/probe) or an op in flight — *not*
    /// terminal; the command is not archived (redelivery retries).
    Transient(String),
}

impl CommandOutcome {
    /// Whether this is a *terminal* outcome the DB side may archive the
    /// command on (a `Noop` is terminal; `Accepted` resolves to a terminal
    /// event later; `Transient` is not terminal — redelivery retries).
    pub fn is_terminal(&self) -> bool {
        matches!(self, Self::Noop(_))
    }
}

/// Map a self-contained command to a supervisor call (the Phase 6
/// mapping, per the plan).
///
/// State-based, not error-string-based: the record's state decides the
/// outcome. An op that arrives while another op is in flight
/// (`Starting`/`Stopping`) is **transient** (not terminal — redelivery
/// applies it after the in-flight op resolves); a permanent no-op
/// (unknown instance, already in the target state, an invalid spec, a
/// cap refusal) is **terminal** (the DB side archives the command now;
/// redelivery cannot help).
pub fn handle_command(
    supervisor: &mut VmSupervisor,
    command: &WorkerCommand,
) -> CommandOutcome {
    // The record's state, when a record exists (the state decides the
    // outcome; the supervisor's state guards remain the backstop).
    let state_of = |id: &crate::config::InstanceId| {
        supervisor.info(id).map(|info| info.record.state)
    };

    match command {
        WorkerCommand::Provision { spec } => {
            match state_of(&spec.instance_id) {
                // No record: a fresh provision. An invalid spec is a
                // permanent refusal (redelivery cannot help) — terminal.
                None => match supervisor.start(spec.clone()) {
                    Ok(_) => CommandOutcome::Accepted,
                    Err(WorkerError::InvalidSpec(detail)) => {
                        CommandOutcome::Noop(format!("invalid spec: {detail}"))
                    }
                    Err(error) => CommandOutcome::Transient(error.to_string()),
                },
                // Running: an idempotent reconnect (never a second VM).
                Some(VmState::Running) => match supervisor.start(spec.clone()) {
                    Ok(_) => CommandOutcome::Accepted,
                    Err(error) => CommandOutcome::Transient(error.to_string()),
                },
                // A recorded non-running VM is a fresh run (the CTF
                // restart semantics).
                Some(
                    VmState::Stopped
                    | VmState::Failed
                    | VmState::Died,
                ) => match supervisor.restart(&spec.instance_id) {
                    Ok(_) => CommandOutcome::Accepted,
                    Err(error) => CommandOutcome::Transient(error.to_string()),
                },
                // An op is in flight: redelivery applies the provision
                // after it resolves (a start/restart now would race the
                // in-flight op).
                Some(VmState::Starting | VmState::Stopping) => {
                    CommandOutcome::Transient("an op is in flight; retry".to_string())
                }
            }
        }
        WorkerCommand::Stop { instance_id } => match state_of(instance_id) {
            None => CommandOutcome::Noop(format!("{instance_id}: no such instance")),
            Some(VmState::Running | VmState::Died) => match supervisor.stop(instance_id) {
                Ok(()) => CommandOutcome::Accepted,
                Err(error) => CommandOutcome::Transient(error.to_string()),
            },
            // The stop is pending: redelivery applies it after the
            // in-flight op resolves (discarding it would lose the stop).
            Some(VmState::Starting | VmState::Stopping) => {
                CommandOutcome::Transient("an op is in flight; retry".to_string())
            }
            // Already stopped/failed: the stop is done (the VM is gone).
            Some(VmState::Stopped | VmState::Failed) => {
                CommandOutcome::Noop(format!("{instance_id}: already stopped"))
            }
        },
        WorkerCommand::Restart { instance_id } => match state_of(instance_id) {
            None => CommandOutcome::Noop(format!("{instance_id}: no such instance")),
            Some(VmState::Starting | VmState::Stopping) => {
                CommandOutcome::Transient("an op is in flight; retry".to_string())
            }
            // Running / Died / Stopped / Failed: the restart is accepted
            // from all of these (the stop phase skips the kill for a
            // known-gone VM).
            Some(_) => match supervisor.restart(instance_id) {
                Ok(_) => CommandOutcome::Accepted,
                Err(error) => CommandOutcome::Transient(error.to_string()),
            },
        },
        WorkerCommand::Extend {
            instance_id,
            duration,
        } => match state_of(instance_id) {
            None => CommandOutcome::Noop(format!("{instance_id}: no such instance")),
            Some(VmState::Running | VmState::Died) => {
                match supervisor.extend(instance_id, *duration) {
                    Ok(()) => CommandOutcome::Accepted,
                    // A cap refusal is permanent for this incarnation
                    // (restart is the only path) — terminal.
                    Err(WorkerError::LifetimeCapExceeded { detail, .. }) => {
                        CommandOutcome::Noop(format!("{instance_id}: {detail}"))
                    }
                    Err(error) => CommandOutcome::Transient(error.to_string()),
                }
            }
            // In flight: redelivery retries after it resolves. Released
            // (stopped/failed): the extension is a permanent no-op.
            Some(VmState::Starting | VmState::Stopping) => {
                CommandOutcome::Transient("an op is in flight; retry".to_string())
            }
            Some(VmState::Stopped | VmState::Failed) => {
                CommandOutcome::Noop(format!("{instance_id}: not reserved"))
            }
        },
        WorkerCommand::TerminateAssignment { assignment_id } => {
            // The op stops the assignment's Running/Died VMs; a
            // non-empty assignment with nothing to stop is still a
            // satisfied (idempotent) teardown.
            if supervisor.list_by_assignment(assignment_id).is_empty() {
                CommandOutcome::Noop(format!("no VMs for assignment {assignment_id}"))
            } else {
                supervisor.terminate_assignment(assignment_id);
                CommandOutcome::Accepted
            }
        }
    }
}

/// The worker's main loop (Phase 5: no queue; Phase 6: the pgmq
/// long-poll is the wait).
///
/// The loop is fault-tolerant by design: a failed command wait (a DB
/// outage) logs and retries on the next tick — it never kills the
/// worker (the worker stays autonomous under a DB outage); a failed
/// snapshot is best-effort (the next event / full-state upsert covers it).
pub fn run_worker(
    supervisor: &mut VmSupervisor,
    source: &mut dyn CommandSource,
    sink: &mut dyn StateSink,
    config: &WorkerConfig,
    shutdown: &AtomicBool,
) {
    // Log the pre-loop events (e.g. a `ManifestLoadFailed` from the
    // constructor's fail-open manifest load).
    for event in supervisor.drain_events() {
        log_event(&event);
    }
    while !shutdown.load(Ordering::SeqCst) {
        // 1. Resolve in-flight ops that completed since the last tick
        //    (the manifest flush happens here), and log the queued
        //    events (a `CapacityRefused` / `ManifestSaveFailed` from the
        //    previous iteration's command handling).
        for event in supervisor.poll_completions() {
            log_event(&event);
        }
        for event in supervisor.drain_events() {
            log_event(&event);
        }
        // 2. Wait for a command (bounded — the loop's pacing; Phase 6:
        //    the pgmq long-poll). A failure is transient (a DB outage):
        //    log and retry on the next tick — never kill the worker.
        let command = match source.wait_for_command(config.tick_interval) {
            Ok(command) => command,
            Err(error) => {
                tracing::warn!(
                    "command wait failed: {error}; retrying on the next tick"
                );
                None
            }
        };
        if let Some(command) = command {
            let outcome = handle_command(supervisor, &command.command);
            // No ack: the command stays in-flight (in the queue) until the
            // DB side archives it on the terminal commit. `Accepted`
            // resolves to a terminal event later; a `Noop` is terminal in
            // itself; a `Transient` is not terminal (redelivery retries).
            // The outcome is logged; the terminal event (carrying the
            // message id) is what the DB side archives on.
            log_command_outcome(&command.id, &outcome);
        }
        // 3. Liveness, deadlines, warnings, backstops (the manifest
        //    flush happens here).
        for event in supervisor.tick() {
            log_event(&event);
        }
        // 4. Best-effort state snapshot (Phase 6: the PostgREST upsert).
        if let Err(error) = sink.publish(&config.host_id, &supervisor.list()) {
            tracing::warn!(
                "state snapshot failed: {error}; the next full-state upsert covers it"
            );
        }
    }
    // The loop exited on shutdown: apply any completion that arrived
    // during the last wait (without this, a start that finished just
    // before the signal would stay `Starting` and be left to
    // `recover()` adoption — the drain below should stop it properly).
    for event in supervisor.poll_completions() {
        log_event(&event);
    }
}

fn log_event(event: &crate::fleet::VmEvent) {
    match event {
        crate::fleet::VmEvent::StopFailed { .. }
        | crate::fleet::VmEvent::ManifestLoadFailed { .. }
        | crate::fleet::VmEvent::ManifestSaveFailed { .. }
        | crate::fleet::VmEvent::LifetimeExtensionRefused { .. } => {
            tracing::warn!(?event, "fleet event")
        }
        _ => tracing::info!(?event, "fleet event"),
    }
}

/// Log a command's handling outcome. A `Transient` (not terminal —
/// redelivery retries) is a warning; `Accepted`/`Noop` are info.
fn log_command_outcome(id: &CommandId, outcome: &CommandOutcome) {
    match outcome {
        CommandOutcome::Transient(detail) => {
            tracing::warn!(%id, %detail, "command not terminal (redelivery retries)")
        }
        CommandOutcome::Noop(detail) => {
            tracing::info!(%id, %detail, "command no-op (terminal)")
        }
        CommandOutcome::Accepted => {
            tracing::info!(%id, "command accepted (terminal event follows)")
        }
    }
}

/// The graceful-shutdown drain: stop everything, then wait (bounded) for
/// the in-flight stop ops to resolve. An in-flight `Starting` is *not*
/// waited for (the start backstop outlives the drain; it is left to
/// process death + manifest recovery — `recover()` re-adopts a VM that
/// came up, fails one whose boot child was killed). The manifest is
/// flushed by the last `poll_completions` (the dirty flag).
pub fn drain_shutdown(supervisor: &mut VmSupervisor, timeout: Duration) {
    supervisor.shutdown_all();
    let deadline = Instant::now() + timeout;
    loop {
        supervisor.poll_completions();
        let pending = supervisor
            .list()
            .iter()
            .filter(|record| matches!(record.state, VmState::Stopping))
            .count();
        if pending == 0 || Instant::now() >= deadline {
            break;
        }
        std::thread::sleep(Duration::from_millis(200));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{DEFAULT_LIFETIME, DEFAULT_WARN_AHEAD, ImageRef, ResourceSpec, VmSpec};
    use crate::lifecycle::{VmBackend, VmClient, VmInstance};
    use crate::manifest::JsonFileManifestStore;
    use crate::stop_guard::StopGuardStore;
    use crate::supervisor::{SupervisorConfig, VmSupervisor};
    use std::collections::HashMap;
    use std::sync::{Arc, Mutex};
    use std::sync::atomic::{AtomicBool, Ordering};

    // ------------------------------------------------------------------
    // Minimal world-based fake (name-keyed, like the supervisor tests).
    // ------------------------------------------------------------------

    type World = Arc<Mutex<HashMap<crate::config::InstanceId, bool>>>;

    struct FakeBackend {
        world: World,
    }

    impl FakeBackend {
        fn new() -> Arc<Self> {
            Arc::new(Self {
                world: Arc::new(Mutex::new(HashMap::new())),
            })
        }
    }

    struct FakeInstance {
        name: crate::config::InstanceId,
        world: World,
    }

    struct FakeClient;

    impl VmBackend for FakeBackend {
        fn attach(&self, spec: &VmSpec) -> Result<Arc<dyn VmInstance>> {
            self.world.lock().unwrap().entry(spec.instance_id.clone()).or_insert(false);
            Ok(Arc::new(FakeInstance {
                name: spec.instance_id.clone(),
                world: Arc::clone(&self.world),
            }))
        }
        fn enumerate_running(&self) -> Result<Vec<crate::config::InstanceId>> {
            Ok(self
                .world
                .lock()
                .unwrap()
                .iter()
                .filter(|(_, running)| **running)
                .map(|(name, _)| name.clone())
                .collect())
        }
        fn boot_pid(&self, _spec: &VmSpec) -> Option<u32> {
            None
        }
        fn process_alive(&self, instance_id: &crate::config::InstanceId) -> Option<bool> {
            self.world
                .lock()
                .unwrap()
                .get(instance_id)
                .copied()
        }
    }

    impl VmInstance for FakeInstance {
        fn try_connect_existing(&self) -> bool {
            *self.world.lock().unwrap().get(&self.name).unwrap_or(&false)
        }
        fn resources_match(&self, _resources: &smolvm::agent::VmResources) -> bool {
            true
        }
        fn mounts_match(&self) -> bool {
            true
        }
        fn ports_match(&self, _ports: &[smolvm::agent::PortMapping]) -> bool {
            true
        }
        fn start(
            &self,
            _resources: &smolvm::agent::VmResources,
            _ports: &[smolvm::agent::PortMapping],
            _image: &crate::config::ResolvedImage,
        ) -> Result<Option<u32>> {
            *self.world.lock().unwrap().entry(self.name.clone()).or_insert(false) = true;
            Ok(None)
        }
        fn connect(&self) -> Result<Box<dyn VmClient>> {
            Ok(Box::new(FakeClient))
        }
        fn stop(&self) -> Result<()> {
            *self.world.lock().unwrap().entry(self.name.clone()).or_insert(false) = false;
            Ok(())
        }
        fn cleanup_storage(&self) {}
        fn detach(&self) {}
        fn is_detached(&self) -> bool {
            true
        }
    }

    impl VmClient for FakeClient {
        fn ping(&mut self) -> Result<()> {
            Ok(())
        }
        fn pull(&mut self, _reference: &str) -> Result<()> {
            Ok(())
        }
        fn run(&mut self, _reference: &str, _overlay_id: &crate::config::InstanceId) -> Result<()> {
            Ok(())
        }
        fn prepare_overlay(
            &mut self,
            _image: &str,
            _workload_id: &crate::config::InstanceId,
        ) -> Result<smolvm_protocol::OverlayInfo> {
            Ok(smolvm_protocol::OverlayInfo {
                rootfs_path: "/rootfs".to_string(),
                upper_path: "/upper".to_string(),
                work_path: "/work".to_string(),
            })
        }
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    static TEMP_COUNTER: std::sync::atomic::AtomicU64 =
        std::sync::atomic::AtomicU64::new(0);

    fn temp_dir() -> std::path::PathBuf {
        let n = TEMP_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        std::env::temp_dir().join(format!(
            "ainigma-worker-test-{}-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos(),
            n
        ))
    }

    fn spec(instance_id: &str) -> VmSpec {
        let dir = std::env::temp_dir().join(format!(
            "ainigma-worker-rootfs-{}-{}",
            std::process::id(),
            TEMP_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
        ));
        std::fs::create_dir_all(&dir).expect("create rootfs dir");
        VmSpec {
            instance_id: crate::config::InstanceId::from(instance_id),
            assignment_id: crate::config::AssignmentId::from("assignment-test"),
            image: ImageRef::RootfsDir(dir),
            resources: ResourceSpec::default(),
            service: None,
            lifetime: DEFAULT_LIFETIME,
            warn_ahead: DEFAULT_WARN_AHEAD,
        }
    }

    fn supervisor() -> VmSupervisor {
        VmSupervisor::new(
            FakeBackend::new(),
            StopGuardStore::new(temp_dir()),
            SupervisorConfig::default(),
            Box::new(JsonFileManifestStore::new(temp_dir().join("manifest.json"))),
        )
        .expect("supervisor")
    }

    fn wait_resolved(supervisor: &mut VmSupervisor, timeout: Duration) {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            supervisor.poll_completions();
            let pending = supervisor
                .list()
                .iter()
                .filter(|record| matches!(record.state, VmState::Starting | VmState::Stopping))
                .count();
            if pending == 0 {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    #[test]
    fn command_serde_roundtrip() {
        let command = WorkerCommand::Extend {
            instance_id: crate::config::InstanceId::from("vm-1"),
            duration: Duration::from_secs(900),
        };
        let json = serde_json::to_string(&command).expect("serialize");
        let back: WorkerCommand = serde_json::from_str(&json).expect("deserialize");
        assert_eq!(serde_json::to_string(&back).expect("reserialize"), json);
    }

    #[test]
    fn provision_command_starts_a_fresh_vm() {
        let mut supervisor = supervisor();
        let outcome = handle_command(&mut supervisor, &WorkerCommand::Provision { spec: spec("vm-1") });
        assert!(matches!(outcome, CommandOutcome::Accepted), "{outcome:?}");
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-1")
            .expect("record");
        assert_eq!(record.state, VmState::Running);
    }

    #[test]
    fn provision_command_restarts_a_stopped_record() {
        let mut supervisor = supervisor();
        handle_command(&mut supervisor, &WorkerCommand::Provision { spec: spec("vm-1") });
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        supervisor.stop(&crate::config::InstanceId::from("vm-1")).expect("stop");
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        // A provision for a stopped record is a fresh run (restart).
        let outcome = handle_command(&mut supervisor, &WorkerCommand::Provision { spec: spec("vm-1") });
        assert!(matches!(outcome, CommandOutcome::Accepted), "{outcome:?}");
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-1")
            .expect("record");
        assert_eq!(record.incarnation, 2, "a fresh incarnation");
    }

    #[test]
    fn stop_of_unknown_instance_is_a_noop() {
        let mut supervisor = supervisor();
        let outcome = handle_command(
            &mut supervisor,
            &WorkerCommand::Stop { instance_id: crate::config::InstanceId::from("ghost") },
        );
        assert!(matches!(outcome, CommandOutcome::Noop(_)), "{outcome:?}");
        assert!(outcome.is_terminal(), "a no-op is terminal (archived now)");
    }

    #[test]
    fn extend_of_unknown_instance_is_a_noop() {
        let mut supervisor = supervisor();
        let outcome = handle_command(
            &mut supervisor,
            &WorkerCommand::Extend {
                instance_id: crate::config::InstanceId::from("ghost"),
                duration: Duration::from_secs(600),
            },
        );
        assert!(matches!(outcome, CommandOutcome::Noop(_)), "{outcome:?}");
    }

    #[test]
    fn terminate_of_unknown_assignment_is_a_noop() {
        let mut supervisor = supervisor();
        let outcome = handle_command(
            &mut supervisor,
            &WorkerCommand::TerminateAssignment { assignment_id: crate::config::AssignmentId::from("ghost") },
        );
        assert!(matches!(outcome, CommandOutcome::Noop(_)), "{outcome:?}");
    }

    #[test]
    fn the_loop_processes_commands_and_exits_on_shutdown() {
        let supervisor = supervisor();
        let source = InMemoryCommandSource::new();
        let config = WorkerConfig {
            tick_interval: Duration::from_millis(50),
            ..WorkerConfig::default()
        };
        let shutdown = Arc::new(AtomicBool::new(false));
        source.push(WorkerCommand::Provision { spec: spec("vm-1") });
        let shutdown_for_thread = Arc::clone(&shutdown);
        let worker = std::thread::spawn(move || {
            let mut supervisor = supervisor;
            let mut source = source;
            let mut sink = NoopStateSink;
            run_worker(&mut supervisor, &mut source, &mut sink, &config, &shutdown_for_thread)
        });
        // Give the loop a pass (it processes the provision), then shut it
        // down. The loop must exit cleanly (no panic) on the signal.
        std::thread::sleep(Duration::from_millis(200));
        shutdown.store(true, Ordering::SeqCst);
        worker.join().expect("the worker exits cleanly on shutdown");
    }

    #[test]
    fn stop_while_starting_is_transient() {
        // A stop that arrives while a start is in flight must not be
        // discarded (the DB wanted the VM stopped) — it is transient /
        // not terminal (redelivery applies it after the start resolves).
        let mut supervisor = supervisor();
        let spec = spec("vm-1");
        supervisor.start(spec.clone()).expect("start accepted");
        let outcome = handle_command(
            &mut supervisor,
            &WorkerCommand::Stop { instance_id: crate::config::InstanceId::from("vm-1") },
        );
        assert!(matches!(outcome, CommandOutcome::Transient(_)), "{outcome:?}");
        assert!(!outcome.is_terminal(), "a transient is not terminal (redelivery retries)");
        wait_resolved(&mut supervisor, Duration::from_secs(5));
    }

    #[test]
    fn provision_with_an_invalid_spec_is_a_noop() {
        // An invalid spec is a permanent refusal (redelivery cannot
        // help) — it is terminal (archived now), not redelivered forever.
        // (The supervisor is built with the default config: max_lifetime =
        // DEFAULT_MAX_LIFETIME.)
        let mut supervisor = supervisor();
        let mut spec = spec("vm-1");
        spec.lifetime = crate::config::DEFAULT_MAX_LIFETIME + Duration::from_secs(1);
        let outcome =
            handle_command(&mut supervisor, &WorkerCommand::Provision { spec });
        assert!(matches!(outcome, CommandOutcome::Noop(_)), "{outcome:?}");
        assert!(outcome.is_terminal(), "a no-op is terminal (archived now)");
    }

    #[test]
    fn stop_of_a_stopped_record_is_a_noop() {
        let mut supervisor = supervisor();
        handle_command(&mut supervisor, &WorkerCommand::Provision { spec: spec("vm-1") });
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        supervisor.stop(&crate::config::InstanceId::from("vm-1")).expect("stop");
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        let outcome = handle_command(
            &mut supervisor,
            &WorkerCommand::Stop { instance_id: crate::config::InstanceId::from("vm-1") },
        );
        assert!(matches!(outcome, CommandOutcome::Noop(_)), "{outcome:?}");
    }

    #[test]
    fn extend_of_a_stopped_record_is_a_noop() {
        let mut supervisor = supervisor();
        handle_command(&mut supervisor, &WorkerCommand::Provision { spec: spec("vm-1") });
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        supervisor.stop(&crate::config::InstanceId::from("vm-1")).expect("stop");
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        let outcome = handle_command(
            &mut supervisor,
            &WorkerCommand::Extend {
                instance_id: crate::config::InstanceId::from("vm-1"),
                duration: Duration::from_secs(600),
            },
        );
        assert!(matches!(outcome, CommandOutcome::Noop(_)), "{outcome:?}");
    }

    #[test]
    fn provision_while_stopping_is_transient() {
        let mut supervisor = supervisor();
        handle_command(&mut supervisor, &WorkerCommand::Provision { spec: spec("vm-1") });
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        supervisor.stop(&crate::config::InstanceId::from("vm-1")).expect("stop");
        // While the stop is in flight, a provision is transient
        // (redelivery applies it after the stop resolves).
        let outcome =
            handle_command(&mut supervisor, &WorkerCommand::Provision { spec: spec("vm-1") });
        assert!(matches!(outcome, CommandOutcome::Transient(_)), "{outcome:?}");
        wait_resolved(&mut supervisor, Duration::from_secs(5));
    }

    #[test]
    fn drain_shutdown_stops_and_resolves() {
        let mut supervisor = supervisor();
        supervisor.start(spec("vm-1")).expect("start");
        wait_resolved(&mut supervisor, Duration::from_secs(5));
        drain_shutdown(&mut supervisor, Duration::from_secs(10));
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-1")
            .expect("record");
        assert_eq!(record.state, VmState::Stopped, "drained to a confirmed stop");
    }

    #[test]
    fn worker_config_defaults() {
        let config = WorkerConfig::default();
        assert_eq!(config.host_id.as_str(), "ainigma-host");
        assert_eq!(config.tick_interval, DEFAULT_TICK_INTERVAL);
        assert_eq!(config.shutdown_drain_timeout, DEFAULT_SHUTDOWN_DRAIN_TIMEOUT);
    }
}
