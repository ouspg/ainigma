//! The local sandbox supervisor.
//!
//! The engine's labelled list is the only local record of what exists
//! ([`crate::sandbox`]). The supervisor keeps what this process is doing in
//! memory and rebuilds everything else from the engine when it starts: a
//! running sandbox is adopted, one that does not run is `Died`. Nothing is
//! written to disk, and a start or stop that a crash interrupted is never
//! resumed: the database hands that work out again, and [`crate::launch`]/[`crate::stop`]
//! redo it from what the engine shows.
//!
//! Every engine call runs on a background thread: one per operation, plus
//! one liveness observation at a time. Results arrive on one channel and
//! [`SandboxSupervisor::poll`] applies them, the single point where a sandbox
//! changes state. An operation that outlives its deadline is resolved as
//! failed there, so a hung engine call never pins a sandbox.

use crate::config::{InstanceId, LabId, SandboxRuntime, SandboxSpec};
use crate::error::{Result, WorkerError};
use crate::fleet::{SandboxEvent, SandboxInfo, SandboxState};
use crate::lifecycle::{StopPolicy, launch, stop_with_cleanup};
use crate::port_allocator::PortAllocator;
use crate::sandbox::{ListedSandbox, SandboxBackend, backend_for};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::time::{Duration, Instant};

/// The host capacity budget.
#[derive(Debug, Clone)]
pub struct CapacityBudget {
    /// Maximum number of sandboxes this host may run.
    pub max_sandboxes: usize,
    /// Per-sandbox caps: a start requesting more is refused.
    pub max_memory_mib: u32,
    pub max_cpus: u8,
    pub max_storage_gib: u64,
    /// Aggregate admission limits. Deployments can intentionally overcommit
    /// physical resources, so these are not a guarantee of host headroom.
    pub total_memory_mib: u32,
    pub total_cpus: u8,
    pub total_storage_gib: u64,
}

impl CapacityBudget {
    /// Validate the budget: a per-sandbox cap must not exceed the aggregate
    /// total (otherwise no sandbox could ever be admitted).
    pub fn validate(&self) -> Result<()> {
        if self.max_sandboxes == 0
            || self.max_memory_mib == 0
            || self.max_cpus == 0
            || self.max_storage_gib == 0
            || self.total_memory_mib == 0
            || self.total_cpus == 0
            || self.total_storage_gib == 0
        {
            return Err(WorkerError::InvalidSpec(
                "capacity: counts and resource limits must be non-zero".to_string(),
            ));
        }
        if self.max_sandboxes > u16::MAX as usize {
            return Err(WorkerError::InvalidSpec(
                "capacity: max_sandboxes exceeds the available TCP port range".to_string(),
            ));
        }
        if self.max_memory_mib > self.total_memory_mib {
            return Err(WorkerError::InvalidSpec(
                "capacity: max_memory_mib exceeds total_memory_mib".to_string(),
            ));
        }
        if self.max_cpus > self.total_cpus {
            return Err(WorkerError::InvalidSpec(
                "capacity: max_cpus exceeds total_cpus".to_string(),
            ));
        }
        if self.max_storage_gib > self.total_storage_gib {
            return Err(WorkerError::InvalidSpec(
                "capacity: max_storage_gib exceeds total_storage_gib".to_string(),
            ));
        }
        Ok(())
    }
}

impl Default for CapacityBudget {
    fn default() -> Self {
        Self {
            max_sandboxes: 20,
            max_memory_mib: 8192,
            max_cpus: 4,
            max_storage_gib: 10,
            // 20 x 768 MiB per-resource reservation.
            total_memory_mib: 15360,
            total_cpus: 8,
            total_storage_gib: 200,
        }
    }
}

/// Supervisor configuration.
#[derive(Debug, Clone)]
pub struct SupervisorConfig {
    /// The one runtime this worker's sandboxes use.
    pub runtime: SandboxRuntime,
    /// How long a start, image pull included, may take before it is resolved
    /// as failed. Its port stays reserved one more timeout for a late boot.
    pub provisioning_timeout: Duration,
    /// Confirmation policy for stops. A stop is resolved as failed after
    /// twice its confirmation timeout.
    pub stop_policy: StopPolicy,
    /// The host capacity budget.
    pub capacity: CapacityBudget,
    /// First worker-owned loopback port. Infrastructure assigns disjoint
    /// ranges when multiple sandbox workers share one host.
    pub port_range_start: u16,
    /// Number of loopback ports reserved for this worker process.
    pub port_range_size: u16,
}

impl Default for SupervisorConfig {
    fn default() -> Self {
        Self {
            runtime: SandboxRuntime::default(),
            // Include a cold Podman pull and a same-image preparation wait.
            provisioning_timeout: Duration::from_secs(15 * 60),
            stop_policy: StopPolicy::default(),
            capacity: CapacityBudget::default(),
            port_range_start: crate::config::PORT_RANGE_START,
            port_range_size: crate::config::PORT_RANGE_SIZE,
        }
    }
}

/// One sandbox this process tracks.
#[derive(Debug)]
enum Entry {
    Starting {
        spec: SandboxSpec,
        op: Op,
        reconnecting: bool,
    },
    /// `since` orders it against liveness observations: one that began
    /// before the sandbox ran cannot declare it dead.
    Running {
        spec: SandboxSpec,
        since: u64,
        ready: bool,
    },
    Died {
        spec: SandboxSpec,
    },
    /// `known` is `None` for a sandbox only the engine knew.
    Stopping {
        known: Option<(SandboxSpec, Settled)>,
        op: Op,
    },
}

/// The state a stop started from, restored when the stop fails.
#[derive(Debug, Clone, Copy)]
enum Settled {
    Running { ready: bool },
    Died,
}

#[derive(Debug, Clone, Copy)]
struct Op {
    id: u64,
    deadline: Instant,
}

/// A start resolved by its deadline whose thread is still out. Until the
/// thread returns or `until` passes, its port stays reserved and the name
/// refuses new operations. Whenever the thread returns, a sandbox it booted
/// that nothing tracks as running is removed.
struct Abandoned {
    name: InstanceId,
    port: Option<u16>,
    until: Instant,
}

impl Abandoned {
    fn holds(&self) -> bool {
        Instant::now() < self.until
    }
}

enum Completion {
    Launched {
        name: InstanceId,
        op: u64,
        result: Result<()>,
    },
    Stopped {
        name: InstanceId,
        op: u64,
        result: Result<bool>,
    },
    Observed {
        seq: u64,
        result: Result<Vec<ListedSandbox>>,
    },
}

/// A ready lab from the startup database snapshot, awaiting adoption or cleanup.
struct UnadoptedLab {
    lab: LabId,
    missing: bool,
}

/// The fleet manager.
pub struct SandboxSupervisor {
    backend: Arc<dyn SandboxBackend>,
    config: SupervisorConfig,
    ports: PortAllocator,
    sandboxes: BTreeMap<InstanceId, Entry>,
    unadopted: HashMap<InstanceId, UnadoptedLab>,
    abandoned: HashMap<u64, Abandoned>,
    /// Also revokes pending storage deletions on background threads.
    fenced: Arc<AtomicBool>,
    /// Fence stops that cannot run until the last launch of that name returns.
    fence_stops: BTreeSet<InstanceId>,
    observing: bool,
    seq: u64,
    ops_tx: Sender<Completion>,
    ops_rx: Receiver<Completion>,
}

impl SandboxSupervisor {
    /// A supervisor over `backend` that adopts what the engine already holds.
    /// It fails when the engine cannot be listed: a worker that does not know
    /// what exists must not start new sandboxes.
    pub fn new(backend: Arc<dyn SandboxBackend>, config: SupervisorConfig) -> Result<Self> {
        Self::recover(backend, config, &[])
    }

    pub(crate) fn recover(
        backend: Arc<dyn SandboxBackend>,
        config: SupervisorConfig,
        ready: &[LabId],
    ) -> Result<Self> {
        config.capacity.validate()?;
        if backend.runtime() != config.runtime {
            return Err(WorkerError::InvalidSpec(format!(
                "supervisor runtime {:?} does not match backend {:?}",
                config.runtime,
                backend.runtime()
            )));
        }
        if config.port_range_size == 0
            || config
                .port_range_start
                .checked_add(config.port_range_size - 1)
                .is_none()
        {
            return Err(WorkerError::InvalidSpec(
                "worker port range must be non-empty and fit within TCP ports".to_string(),
            ));
        }
        let listed = backend.list()?;
        let (ops_tx, ops_rx) = channel();
        let mut supervisor = Self {
            ports: PortAllocator::with_range(config.port_range_start, config.port_range_size),
            backend,
            config,
            sandboxes: BTreeMap::new(),
            unadopted: ready
                .iter()
                .map(|&lab| {
                    (
                        InstanceId::for_lab(lab.instance),
                        UnadoptedLab { lab, missing: true },
                    )
                })
                .collect(),
            abandoned: HashMap::new(),
            fenced: Arc::default(),
            fence_stops: BTreeSet::new(),
            observing: false,
            seq: 0,
            ops_tx,
            ops_rx,
        };
        supervisor.read_inventory(listed, true);
        Ok(supervisor)
    }

    /// The production supervisor for the runtime its config selects.
    pub fn production(config: SupervisorConfig) -> Result<Self> {
        Self::new(backend_for(config.runtime), config)
    }

    /// Only a successful, complete listing proves absence. A same-name sandbox
    /// with an unreadable or conflicting identity is rechecked on the next pass.
    fn read_inventory(
        &mut self,
        listed: Vec<ListedSandbox>,
        startup: bool,
    ) -> HashMap<InstanceId, Option<bool>> {
        for expected in self.unadopted.values_mut() {
            expected.missing = true;
        }
        let mut running = HashMap::with_capacity(listed.len());
        for sandbox in listed {
            running.insert(sandbox.name.clone(), sandbox.running);
            if let Some(expected) = self.unadopted.get_mut(&sandbox.name) {
                if !sandbox.spec.as_ref().is_some_and(|spec| {
                    spec.lab == expected.lab && spec.runtime == self.config.runtime
                }) {
                    if startup {
                        tracing::warn!(sandbox = %sandbox.name, "ready lab has a conflicting or unreadable sandbox identity; rechecking on liveness passes");
                    }
                    expected.missing = false;
                    continue;
                }
                self.unadopted.remove(&sandbox.name);
                self.adopt(sandbox);
            } else if startup {
                self.adopt(sandbox);
            }
        }
        running
    }

    fn adopt(&mut self, listed: ListedSandbox) {
        let Some(spec) = listed
            .spec
            .filter(|spec| spec.runtime == self.config.runtime)
        else {
            tracing::warn!(
                sandbox = %listed.name,
                "a sandbox without a readable specification is left until its lab's cleanup removes it"
            );
            return;
        };
        let running = listed.running != Some(false);
        // Only a running sandbox holds its port; a dead one never frees it.
        let entry = if running
            && spec
                .host_port()
                .is_none_or(|port| self.ports.allocate_specific(port))
        {
            Entry::Running {
                spec,
                since: self.next_seq(),
                ready: true,
            }
        } else {
            if running {
                tracing::warn!(sandbox = %listed.name, "a running sandbox's port is outside this worker's range or taken; treating it as dead");
            }
            Entry::Died { spec }
        };
        self.sandboxes.insert(listed.name, entry);
    }

    // ------------------------------------------------------------------
    // Reads
    // ------------------------------------------------------------------

    pub fn state(&self, name: &InstanceId) -> Option<SandboxState> {
        self.sandboxes.get(name).map(Entry::state)
    }

    /// The specification of a tracked sandbox.
    pub fn spec(&self, name: &InstanceId) -> Option<&SandboxSpec> {
        self.sandboxes.get(name).and_then(Entry::spec)
    }

    /// Labs whose sandbox has died or was confirmed absent after restart.
    pub fn dead_labs(&self) -> Vec<LabId> {
        self.sandboxes
            .values()
            .filter_map(|entry| match entry {
                Entry::Died { spec } => Some(spec.lab),
                _ => None,
            })
            .chain(
                self.unadopted
                    .values()
                    .filter(|entry| entry.missing)
                    .map(|entry| entry.lab),
            )
            .collect()
    }

    /// A stale loss report for a missing lab has no local resource to remove.
    pub(crate) fn forget_ended_lab(&mut self, lab: LabId) -> Option<InstanceId> {
        let name = InstanceId::for_lab(lab.instance);
        if self
            .unadopted
            .get(&name)
            .is_some_and(|entry| entry.lab == lab)
        {
            self.unadopted.remove(&name);
        }
        matches!(self.sandboxes.get(&name), Some(Entry::Died { spec }) if spec.lab == lab)
            .then_some(name)
    }

    /// The live status of one sandbox. It asks the engine (one list call)
    /// and so blocks; the worker's own loop never needs it.
    pub fn info(&self, name: &InstanceId) -> Result<SandboxInfo> {
        Ok(self
            .list()?
            .into_iter()
            .find(|info| &info.name == name)
            .unwrap_or_else(|| SandboxInfo {
                name: name.clone(),
                tracked: None,
                engine: None,
            }))
    }

    /// The live status of every sandbox this process tracks or the engine
    /// holds, by name. It asks the engine (one list call) and so blocks.
    pub fn list(&self) -> Result<Vec<SandboxInfo>> {
        let mut engine: BTreeMap<InstanceId, ListedSandbox> = self
            .backend
            .list()?
            .into_iter()
            .map(|listed| (listed.name.clone(), listed))
            .collect();
        let mut infos: Vec<SandboxInfo> = self
            .sandboxes
            .iter()
            .map(|(name, entry)| SandboxInfo {
                name: name.clone(),
                tracked: Some(entry.state()),
                engine: engine.remove(name),
            })
            .collect();
        infos.extend(engine.into_values().map(|listed| SandboxInfo {
            name: listed.name.clone(),
            tracked: None,
            engine: Some(listed),
        }));
        infos.sort_by(|left, right| left.name.cmp(&right.name));
        Ok(infos)
    }

    /// Whether a stop is in flight or waiting for a launch to finish.
    pub fn stopping(&self) -> bool {
        !self.fence_stops.is_empty()
            || self
                .sandboxes
                .values()
                .any(|entry| matches!(entry, Entry::Stopping { .. }))
    }

    /// A managed sandbox with an unreadable label cannot be adopted. Check
    /// the engine too, without letting a hung list call block shutdown.
    pub(crate) fn confirm_stopped(&self, deadline: Instant) -> std::result::Result<(), String> {
        if let Some(name) = self.sandboxes.keys().next() {
            return Err(format!("no stop confirmation for {name}"));
        }
        let backend = Arc::clone(&self.backend);
        let (tx, rx) = channel();
        std::thread::spawn(move || {
            let _ = tx.send(backend.list());
        });
        let inventory = rx
            .recv_timeout(deadline.saturating_duration_since(Instant::now()))
            .map_err(|error| format!("could not confirm final sandbox inventory: {error}"))?
            .map_err(|error| error.to_string())?;
        if let Some(sandbox) = inventory
            .iter()
            .find(|sandbox| sandbox.running != Some(false))
        {
            return Err(format!("engine could not confirm stop of {}", sandbox.name));
        }
        Ok(())
    }

    // ------------------------------------------------------------------
    // Control
    // ------------------------------------------------------------------

    /// Start the sandbox for `spec` in the background; `Started` or
    /// `StartFailed` follows from [`poll`](Self::poll). A tracked sandbox of
    /// the same lab is replaced: a running one is checked and adopted with
    /// its port, a dead one is launched afresh. A different specification is
    /// refused.
    pub fn start(&mut self, mut spec: SandboxSpec) -> Result<()> {
        spec.validate()?;
        if spec.runtime != self.config.runtime {
            return Err(WorkerError::InvalidSpec(format!(
                "sandbox specification selects {:?}, but this worker owns {:?}",
                spec.runtime, self.config.runtime
            )));
        }
        let name = spec.instance_id();
        self.ensure_idle(&name)?;
        let running = match self.sandboxes.get(&name) {
            Some(Entry::Running { spec: existing, .. } | Entry::Died { spec: existing })
                if !same_immutable_spec(existing, &spec) =>
            {
                return Err(WorkerError::InvalidSpec(
                    "the existing sandbox has a different immutable specification".to_string(),
                ));
            }
            Some(Entry::Running { spec, .. }) => Some(spec),
            _ => None,
        };
        let reconnecting = running.is_some();
        self.admit(&spec, &name)?;
        if let Some(service) = spec.service.as_mut() {
            service.host_port = Some(match running.and_then(SandboxSpec::host_port) {
                Some(port) => port,
                None => self.allocate_port(&name, service.host_port)?,
            });
        }
        let op = self.new_op(self.config.provisioning_timeout);
        let (backend, tx, launched) =
            (Arc::clone(&self.backend), self.ops_tx.clone(), spec.clone());
        let thread_name = name.clone();
        std::thread::spawn(move || {
            let result = launch(backend.as_ref(), &launched);
            let _ = tx.send(Completion::Launched {
                name: thread_name,
                op: op.id,
                result,
            });
        });
        self.sandboxes.insert(
            name,
            Entry::Starting {
                spec,
                op,
                reconnecting,
            },
        );
        Ok(())
    }

    /// Stop and remove the sandbox of that name in the background; `Removed`
    /// or `StopFailed` follows from [`poll`](Self::poll). A name this process
    /// does not track is removed from the engine all the same, so a cleanup
    /// never depends on this process having seen the sandbox.
    pub fn remove(&mut self, name: &InstanceId) -> Result<()> {
        self.ensure_idle(name)?;
        if !self.stop_if_settled(name, true) {
            return Err(busy_error(name));
        }
        self.unadopted.remove(name);
        Ok(())
    }

    fn stop_if_settled(&mut self, name: &InstanceId, remove: bool) -> bool {
        let known = match self.sandboxes.remove(name) {
            None => None,
            Some(Entry::Running { spec, ready, .. }) => Some((spec, Settled::Running { ready })),
            Some(Entry::Died { spec }) => Some((spec, Settled::Died)),
            Some(busy) => {
                self.sandboxes.insert(name.clone(), busy);
                return false;
            }
        };
        self.spawn_stop(name.clone(), known, remove);
        true
    }

    /// Stop every sandbox but keep its disk, for a process that lost its
    /// fence: the stopped sandboxes stay listed, so the next worker reports
    /// them as dead labs. A launch can still create a sandbox after its
    /// provisioning timeout. Only a stop after that launch returns counts.
    pub fn stop_all(&mut self) {
        self.fenced.store(true, Ordering::Release);
        for (name, entry) in &self.sandboxes {
            if !matches!(entry, Entry::Stopping { .. }) {
                self.fence_stops.insert(name.clone());
            }
        }
        self.fence_stops
            .extend(self.abandoned.values().map(|op| op.name.clone()));
        self.dispatch_fence_stops();
    }

    fn dispatch_fence_stops(&mut self) {
        for name in std::mem::take(&mut self.fence_stops) {
            if self.abandoned.values().any(|op| op.name == name)
                || !self.stop_if_settled(&name, false)
            {
                self.fence_stops.insert(name);
            }
        }
    }

    /// Ask the engine, in the background, which sandboxes still run. A
    /// running sandbox the engine no longer runs or lists becomes `Died`.
    pub fn observe(&mut self) {
        if self.observing {
            return;
        }
        self.observing = true;
        let seq = self.next_seq();
        let (backend, tx) = (Arc::clone(&self.backend), self.ops_tx.clone());
        std::thread::spawn(move || {
            let _ = tx.send(Completion::Observed {
                seq,
                result: backend.list(),
            });
        });
    }

    /// Apply finished background work and resolve overdue operations. Never
    /// blocks.
    pub fn poll(&mut self) -> Vec<SandboxEvent> {
        self.poll_with_loss_reports(|_| {})
    }

    /// Report from the completed observation. Repeat any unacknowledged
    /// losses on subsequent passes until cleanup removes the sandbox.
    pub(crate) fn poll_with_loss_reports(
        &mut self,
        mut report: impl FnMut(LabId),
    ) -> Vec<SandboxEvent> {
        let mut events = Vec::new();
        while let Ok(completion) = self.ops_rx.try_recv() {
            match completion {
                Completion::Launched { name, op, result } => {
                    self.apply_launch(name, op, result, &mut events)
                }
                Completion::Stopped { name, op, result } => {
                    self.apply_stop(name, op, result, &mut events)
                }
                Completion::Observed { seq, result } => {
                    self.apply_observation(seq, result);
                    for lab in self.dead_labs() {
                        report(lab);
                    }
                }
            }
        }
        self.resolve_overdue(&mut events);
        self.dispatch_fence_stops();
        events
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    fn apply_launch(
        &mut self,
        name: InstanceId,
        op: u64,
        result: Result<()>,
        events: &mut Vec<SandboxEvent>,
    ) {
        if let Some(abandoned) = self.abandoned.remove(&op) {
            if let Some(port) = abandoned.port {
                self.ports.free(port);
            }
            if self.fence_stops.contains(&name) {
                // The fence stop handles the late boot and keeps its disk.
                return;
            }
            // A start that finished after its deadline may have booted a
            // sandbox nothing tracks as running: remove it.
            if result.is_ok() && matches!(self.state(&name), None | Some(SandboxState::Died)) {
                let known = match self.sandboxes.remove(&name) {
                    Some(Entry::Died { spec }) => Some((spec, Settled::Died)),
                    _ => None,
                };
                self.spawn_stop(name, known, true);
            }
            return;
        }
        let current = matches!(self.sandboxes.get(&name), Some(Entry::Starting { op: started, .. }) if started.id == op);
        let Some(Entry::Starting {
            spec, reconnecting, ..
        }) = current.then(|| self.sandboxes.remove(&name)).flatten()
        else {
            return;
        };
        match result {
            Ok(()) => {
                let since = self.next_seq();
                self.sandboxes.insert(
                    name.clone(),
                    Entry::Running {
                        spec,
                        since,
                        ready: true,
                    },
                );
                events.push(SandboxEvent::Started { instance_id: name });
            }
            Err(error) => {
                if let Some(port) = self.failed_start(name.clone(), spec, reconnecting) {
                    self.ports.free(port);
                }
                events.push(SandboxEvent::StartFailed {
                    instance_id: name,
                    error: error.to_string(),
                });
            }
        }
    }

    /// Return the port a fresh launch can release (or hold for a late boot).
    /// A failed reconnect proves nothing about termination. Its original
    /// reservation stays with the sandbox for retry, observation or cleanup.
    fn failed_start(
        &mut self,
        name: InstanceId,
        spec: SandboxSpec,
        reconnecting: bool,
    ) -> Option<u16> {
        if reconnecting {
            let since = self.next_seq();
            self.sandboxes.insert(
                name,
                Entry::Running {
                    spec,
                    since,
                    ready: false,
                },
            );
            None
        } else {
            let port = spec.host_port();
            self.sandboxes.insert(name, Entry::Died { spec });
            port
        }
    }

    fn apply_stop(
        &mut self,
        name: InstanceId,
        op: u64,
        result: Result<bool>,
        events: &mut Vec<SandboxEvent>,
    ) {
        // A stop resolved by its deadline was already reverted; the engine
        // and the next removal own what its late result did.
        let current = matches!(self.sandboxes.get(&name), Some(Entry::Stopping { op: stopping, .. }) if stopping.id == op);
        let Some(Entry::Stopping { known, .. }) =
            current.then(|| self.sandboxes.remove(&name)).flatten()
        else {
            return;
        };
        match result {
            Ok(removed) => {
                if let Some((spec, Settled::Running { .. })) = &known
                    && let Some(port) = spec.host_port()
                {
                    self.ports.free(port);
                }
                events.push(if removed {
                    SandboxEvent::Removed { instance_id: name }
                } else {
                    SandboxEvent::Stopped { instance_id: name }
                });
            }
            Err(error) => {
                self.restore(name.clone(), known);
                events.push(SandboxEvent::StopFailed {
                    instance_id: name,
                    error: error.to_string(),
                });
            }
        }
    }

    fn apply_observation(&mut self, seq: u64, result: Result<Vec<ListedSandbox>>) {
        self.observing = false;
        let listed = match result {
            Ok(listed) => listed,
            Err(error) => {
                tracing::warn!(%error, "could not list the engine's sandboxes; keeping their last known state");
                return;
            }
        };
        let running = self.read_inventory(listed, false);
        let dead: Vec<InstanceId> = self
            .sandboxes
            .iter()
            .filter(|(name, entry)| {
                matches!(entry, Entry::Running { since, .. } if *since < seq)
                    && matches!(running.get(*name), None | Some(Some(false)))
            })
            .map(|(name, _)| name.clone())
            .collect();
        for name in dead {
            if let Some(Entry::Running { spec, .. }) = self.sandboxes.remove(&name) {
                tracing::warn!(sandbox = %name, "a running sandbox is gone");
                if let Some(port) = spec.host_port() {
                    self.ports.free(port);
                }
                self.sandboxes.insert(name, Entry::Died { spec });
            }
        }
    }

    fn resolve_overdue(&mut self, events: &mut Vec<SandboxEvent>) {
        let now = Instant::now();
        let overdue: Vec<InstanceId> = self
            .sandboxes
            .iter()
            .filter(|(_, entry)| entry.op().is_some_and(|op| op.deadline <= now))
            .map(|(name, _)| name.clone())
            .collect();
        for name in overdue {
            match self.sandboxes.remove(&name) {
                Some(Entry::Starting {
                    spec,
                    op,
                    reconnecting,
                }) => {
                    let port = self.failed_start(name.clone(), spec, reconnecting);
                    self.abandoned.insert(
                        op.id,
                        Abandoned {
                            name: name.clone(),
                            port,
                            until: now + self.config.provisioning_timeout,
                        },
                    );
                    events.push(SandboxEvent::StartFailed {
                        instance_id: name,
                        error: "the start did not finish within the provisioning timeout"
                            .to_string(),
                    });
                }
                Some(Entry::Stopping { known, .. }) => {
                    self.restore(name.clone(), known);
                    events.push(SandboxEvent::StopFailed {
                        instance_id: name,
                        error: "the stop did not finish within twice its confirmation timeout"
                            .to_string(),
                    });
                }
                Some(entry) => {
                    self.sandboxes.insert(name, entry);
                }
                None => {}
            }
        }
        for abandoned in self.abandoned.values_mut() {
            if !abandoned.holds()
                && let Some(port) = abandoned.port.take()
            {
                self.ports.free(port);
            }
        }
    }

    /// Restore the state a failed stop started from; its port was never freed.
    fn restore(&mut self, name: InstanceId, known: Option<(SandboxSpec, Settled)>) {
        let entry = match known {
            Some((spec, Settled::Running { ready })) => Entry::Running {
                spec,
                since: self.next_seq(),
                ready,
            },
            Some((spec, Settled::Died)) => Entry::Died { spec },
            None => return,
        };
        self.sandboxes.insert(name, entry);
    }

    fn spawn_stop(
        &mut self,
        name: InstanceId,
        known: Option<(SandboxSpec, Settled)>,
        remove: bool,
    ) {
        // Normal removal must not check a port since reassigned to another
        // sandbox. During fencing all ports must close, even for a late boot
        // whose original reservation expired before we lost the fence.
        let host_port = match &known {
            Some((spec, Settled::Running { .. })) => spec.host_port(),
            Some((spec, Settled::Died)) if !remove => spec.host_port(),
            _ => None,
        };
        let op = self.new_op(2 * self.config.stop_policy.confirm_timeout);
        let (backend, tx, policy) = (
            Arc::clone(&self.backend),
            self.ops_tx.clone(),
            self.config.stop_policy,
        );
        let thread_name = name.clone();
        let fenced = Arc::clone(&self.fenced);
        std::thread::spawn(move || {
            let result =
                stop_with_cleanup(backend.as_ref(), &thread_name, host_port, policy, || {
                    remove && !fenced.load(Ordering::Acquire)
                });
            let _ = tx.send(Completion::Stopped {
                name: thread_name,
                op: op.id,
                result,
            });
        });
        self.sandboxes.insert(name, Entry::Stopping { known, op });
    }

    /// Refuse a second operation on a sandbox whose last one is still out.
    fn ensure_idle(&self, name: &InstanceId) -> Result<()> {
        let busy = self.fenced.load(Ordering::Acquire)
            || matches!(
                self.sandboxes.get(name),
                Some(Entry::Starting { .. } | Entry::Stopping { .. })
            )
            || self
                .abandoned
                .values()
                .any(|abandoned| &abandoned.name == name && abandoned.holds());
        if busy {
            return Err(busy_error(name));
        }
        Ok(())
    }

    fn allocate_port(&mut self, name: &InstanceId, requested: Option<u16>) -> Result<u16> {
        let refuse = |detail: String| WorkerError::CapacityExceeded {
            instance_id: name.clone(),
            detail,
        };
        match requested {
            Some(port) if self.ports.allocate_specific(port) => Ok(port),
            Some(port) => Err(refuse(format!("host port {port} is already allocated"))),
            None => self
                .ports
                .allocate()
                .ok_or_else(|| refuse("no free loopback ports in the reserved range".to_string())),
        }
    }

    /// Capacity admission: per-sandbox caps and the aggregate host budget,
    /// counting every tracked sandbox except the one `spec` replaces. A dead
    /// sandbox stays counted until it is removed.
    fn admit(&self, spec: &SandboxSpec, replacing: &InstanceId) -> Result<()> {
        let budget = &self.config.capacity;
        let reserved: Vec<&SandboxSpec> = self
            .sandboxes
            .iter()
            .filter(|(name, _)| *name != replacing)
            .filter_map(|(_, entry)| entry.spec())
            .collect();
        let refuse = |detail: &str| {
            Err(WorkerError::CapacityExceeded {
                instance_id: replacing.clone(),
                detail: detail.to_string(),
            })
        };
        let storage = |spec: &SandboxSpec| {
            spec.resources
                .storage_gib
                .saturating_add(spec.resources.overlay_gib)
        };
        if reserved.len() >= budget.max_sandboxes {
            return refuse("sandbox count at the host ceiling");
        }
        if spec.resources.memory_mib > budget.max_memory_mib {
            return refuse("per-sandbox memory cap exceeded");
        }
        if spec.resources.cpus > budget.max_cpus {
            return refuse("per-sandbox CPU cap exceeded");
        }
        if storage(spec) > budget.max_storage_gib {
            return refuse("per-sandbox storage cap exceeded");
        }
        let memory: u64 = reserved
            .iter()
            .map(|reserved| reserved.resources.memory_mib as u64)
            .sum();
        if memory + spec.resources.memory_mib as u64 > budget.total_memory_mib as u64 {
            return refuse("aggregate host memory budget exceeded");
        }
        let cpus: u64 = reserved
            .iter()
            .map(|reserved| reserved.resources.cpus as u64)
            .sum();
        if cpus + spec.resources.cpus as u64 > budget.total_cpus as u64 {
            return refuse("aggregate host CPU budget exceeded");
        }
        let total_storage: u64 = reserved.iter().map(|reserved| storage(reserved)).sum();
        if total_storage.saturating_add(storage(spec)) > budget.total_storage_gib {
            return refuse("aggregate host storage budget exceeded");
        }
        Ok(())
    }

    fn new_op(&mut self, timeout: Duration) -> Op {
        Op {
            id: self.next_seq(),
            deadline: Instant::now() + timeout,
        }
    }

    fn next_seq(&mut self) -> u64 {
        self.seq += 1;
        self.seq
    }
}

impl Entry {
    fn state(&self) -> SandboxState {
        match self {
            Entry::Starting { .. } => SandboxState::Starting,
            Entry::Running { ready: true, .. } => SandboxState::Running,
            Entry::Running { ready: false, .. } => SandboxState::Unready,
            Entry::Died { .. } => SandboxState::Died,
            Entry::Stopping { .. } => SandboxState::Stopping,
        }
    }

    fn spec(&self) -> Option<&SandboxSpec> {
        match self {
            Entry::Starting { spec, .. } | Entry::Running { spec, .. } | Entry::Died { spec } => {
                Some(spec)
            }
            Entry::Stopping { known, .. } => known.as_ref().map(|(spec, _)| spec),
        }
    }

    fn op(&self) -> Option<Op> {
        match self {
            Entry::Starting { op, .. } | Entry::Stopping { op, .. } => Some(*op),
            Entry::Running { .. } | Entry::Died { .. } => None,
        }
    }
}

fn busy_error(name: &InstanceId) -> WorkerError {
    WorkerError::SandboxUnavailable {
        instance_id: name.clone(),
        detail: "another operation on this sandbox is in flight; retry".to_string(),
    }
}

/// Whether two specifications describe the same sandbox. The host port is
/// assigned by the supervisor after admission, so a redelivered claim, which
/// carries none, still matches.
pub(crate) fn same_immutable_spec(existing: &SandboxSpec, requested: &SandboxSpec) -> bool {
    let without_port = |spec: &SandboxSpec| {
        let mut spec = spec.clone();
        if let Some(service) = spec.service.as_mut() {
            service.host_port = None;
        }
        spec
    };
    without_port(existing) == without_port(requested)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::ServiceSpec;
    use crate::lifecycle::tests::lab_spec;
    use crate::sandbox::fake::FakeEngine;

    fn config() -> SupervisorConfig {
        SupervisorConfig {
            stop_policy: StopPolicy {
                confirm_timeout: Duration::from_millis(500),
                poll_interval: Duration::from_millis(10),
            },
            ..SupervisorConfig::default()
        }
    }

    fn supervisor(engine: &FakeEngine) -> SandboxSupervisor {
        SandboxSupervisor::new(Arc::new(engine.clone()), config()).unwrap()
    }

    /// Poll until background work produces an event (or two seconds pass).
    fn next_events(supervisor: &mut SandboxSupervisor) -> Vec<SandboxEvent> {
        let deadline = Instant::now() + Duration::from_secs(2);
        loop {
            let events = supervisor.poll();
            if !events.is_empty() || Instant::now() >= deadline {
                return events;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    fn with_service(mut spec: SandboxSpec, host_port: Option<u16>) -> SandboxSpec {
        spec.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port,
            readiness: Default::default(),
        });
        spec
    }

    #[test]
    fn startup_adopts_what_the_engine_holds() {
        let engine = FakeEngine::default();
        let running = with_service(lab_spec(1), Some(40050));
        let stopped = with_service(lab_spec(2), Some(40051));
        engine.insert(&running, true);
        engine.insert(&stopped, false);
        engine.insert_labelled("sandbox-from-an-older-worker", Some("digest".into()), true);
        let mut supervisor = supervisor(&engine);
        assert_eq!(
            supervisor.state(&running.instance_id()),
            Some(SandboxState::Running)
        );
        assert_eq!(
            supervisor.state(&stopped.instance_id()),
            Some(SandboxState::Died)
        );
        assert_eq!(supervisor.dead_labs(), [stopped.lab]);
        assert_eq!(
            supervisor.state(&InstanceId::from("sandbox-from-an-older-worker")),
            None,
            "an unreadable sandbox is never adopted"
        );
        // The adopted running sandbox still holds its port; the stopped one
        // reserves none.
        assert!(matches!(
            supervisor.allocate_port(&running.instance_id(), Some(40050)),
            Err(WorkerError::CapacityExceeded { .. })
        ));
        assert_eq!(
            supervisor
                .allocate_port(&stopped.instance_id(), Some(40051))
                .unwrap(),
            40051
        );
    }

    #[test]
    fn restart_reports_only_confirmed_absences_and_rechecks_conflicting_identity() {
        let engine = FakeEngine::default();
        let survivor = lab_spec(1);
        let missing = lab_spec(2);
        let unreadable = lab_spec(3);
        let conflicting = lab_spec(4);
        let mut other = conflicting.clone();
        other.lab.incarnation = missing.lab.incarnation;
        engine.insert(&survivor, true);
        engine.hide_liveness(&survivor.instance_id());
        engine.insert_labelled(unreadable.instance_id().as_str(), None, true);
        engine.insert(&other, false);
        let ready = [survivor.lab, missing.lab, unreadable.lab, conflicting.lab];
        let recover = || SandboxSupervisor::recover(Arc::new(engine.clone()), config(), &ready);
        engine.fail_lists(true);
        assert!(recover().is_err());
        engine.fail_lists(false);
        let mut supervisor = recover().unwrap();
        assert_eq!(supervisor.dead_labs(), [missing.lab]);
        assert_eq!(
            supervisor.state(&survivor.instance_id()),
            Some(SandboxState::Running)
        );
        assert_eq!(supervisor.state(&conflicting.instance_id()), None);
        assert_eq!(supervisor.forget_ended_lab(missing.lab), None);

        engine.insert(&unreadable, true);
        engine.delete(&conflicting.instance_id());
        engine.fail_lists(true);
        supervisor.apply_observation(10, engine.list());
        assert!(
            supervisor.dead_labs().is_empty(),
            "a failed listing proves no new losses"
        );
        engine.fail_lists(false);
        supervisor.apply_observation(11, engine.list());
        assert_eq!(
            supervisor.spec(&unreadable.instance_id()),
            Some(&unreadable)
        );
        assert_eq!(supervisor.dead_labs(), [conflicting.lab]);
        supervisor.apply_observation(12, engine.list());
        assert_eq!(
            supervisor.dead_labs(),
            [conflicting.lab],
            "a failed loss report can be retried"
        );
    }

    #[test]
    fn a_worker_that_cannot_list_the_engine_does_not_start() {
        let engine = FakeEngine::default();
        engine.fail_lists(true);
        assert!(SandboxSupervisor::new(Arc::new(engine), config()).is_err());
    }

    #[test]
    fn a_start_runs_in_the_background_and_reports_its_outcome() {
        let engine = FakeEngine::default();
        let mut supervisor = supervisor(&engine);
        let spec = lab_spec(1);
        supervisor.start(spec.clone()).unwrap();
        assert_eq!(
            supervisor.state(&spec.instance_id()),
            Some(SandboxState::Starting)
        );
        assert_eq!(
            next_events(&mut supervisor),
            [SandboxEvent::Started {
                instance_id: spec.instance_id()
            }]
        );
        assert_eq!(
            supervisor.state(&spec.instance_id()),
            Some(SandboxState::Running)
        );
        assert!(engine.running(&spec.instance_id()));
    }

    #[test]
    fn a_failed_start_leaves_a_dead_sandbox_that_a_new_start_replaces() {
        let engine = FakeEngine::default();
        engine.fail_provisions(true);
        let mut supervisor = supervisor(&engine);
        let spec = lab_spec(1);
        supervisor.start(spec.clone()).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::StartFailed { .. }]
        ));
        assert_eq!(
            supervisor.state(&spec.instance_id()),
            Some(SandboxState::Died)
        );
        engine.fail_provisions(false);
        supervisor.start(spec.clone()).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Started { .. }]
        ));
        assert!(engine.running(&spec.instance_id()));
    }

    #[test]
    fn restarting_a_running_sandbox_checks_it_and_keeps_its_port() {
        let engine = FakeEngine::default();
        let adopted = with_service(lab_spec(1), Some(40060));
        let mut legacy = serde_json::to_value(&adopted).unwrap();
        legacy["service"]
            .as_object_mut()
            .unwrap()
            .remove("readiness");
        engine.insert_labelled(
            adopted.instance_id().as_str(),
            Some(legacy.to_string()),
            true,
        );
        let mut supervisor = supervisor(&engine);
        let mut changed = with_service(lab_spec(1), None);
        changed.service.as_mut().unwrap().readiness =
            ainigma_task_service::Readiness::legacy_http();
        assert!(matches!(
            supervisor.start(changed),
            Err(WorkerError::InvalidSpec(_))
        ));
        // A redelivered provision carries no port; the running sandbox keeps
        // the one it was created with.
        supervisor.start(with_service(lab_spec(1), None)).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Started { .. }]
        ));
        assert_eq!(supervisor.spec(&adopted.instance_id()), Some(&adopted));
        let name = adopted.instance_id();
        assert_eq!(
            engine.calls(),
            ["list".to_string(), format!("reconnect:{name}")]
        );
    }

    #[test]
    fn a_different_specification_for_a_tracked_sandbox_is_refused() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let mut supervisor = supervisor(&engine);
        let mut other = spec.clone();
        other.resources.memory_mib += 1;
        assert!(matches!(
            supervisor.start(other),
            Err(WorkerError::InvalidSpec(_))
        ));
    }

    #[test]
    fn a_busy_sandbox_refuses_a_second_operation() {
        let engine = FakeEngine::default();
        engine.delay_provisions(Duration::from_millis(200));
        let mut supervisor = supervisor(&engine);
        let spec = lab_spec(1);
        supervisor.start(spec.clone()).unwrap();
        assert!(supervisor.start(spec.clone()).is_err());
        assert!(supervisor.remove(&spec.instance_id()).is_err());
    }

    #[test]
    fn capacity_counts_every_tracked_sandbox_including_dead_ones() {
        let engine = FakeEngine::default();
        engine.insert(&lab_spec(1), false);
        let mut config = config();
        config.capacity.max_sandboxes = 1;
        let mut supervisor = SandboxSupervisor::new(Arc::new(engine.clone()), config).unwrap();
        assert!(matches!(
            supervisor.start(lab_spec(2)),
            Err(WorkerError::CapacityExceeded { .. })
        ));
        // Replacing the dead sandbox itself is admitted.
        supervisor.start(lab_spec(1)).unwrap();
    }

    #[test]
    fn the_aggregate_budget_counts_every_resource_including_the_overlay() {
        let engine = FakeEngine::default();
        engine.insert(&lab_spec(1), true);
        let refused = |tune: fn(&mut CapacityBudget)| {
            let mut config = config();
            tune(&mut config.capacity);
            let mut supervisor = SandboxSupervisor::new(Arc::new(engine.clone()), config).unwrap();
            matches!(
                supervisor.start(lab_spec(2)),
                Err(WorkerError::CapacityExceeded { .. })
            )
        };
        let one = lab_spec(1).resources;
        let storage = one.storage_gib + one.overlay_gib;
        assert!(refused(|budget| {
            budget.max_memory_mib = 512;
            budget.total_memory_mib = 512 + 511;
        }));
        assert!(refused(|budget| {
            budget.max_cpus = 1;
            budget.total_cpus = 1;
        }));
        assert!(refused(|budget| {
            budget.max_storage_gib = 4;
            budget.total_storage_gib = 2 * 4 - 1;
        }));
        assert_eq!(storage, 4, "the overlay counts toward storage");
        assert!(!refused(|_| {}), "the default budget admits a second lab");
    }

    #[test]
    fn a_budget_with_zero_or_inverted_limits_is_refused() {
        let zero = CapacityBudget {
            max_sandboxes: 0,
            ..CapacityBudget::default()
        };
        assert!(zero.validate().is_err());
        let inverted = CapacityBudget {
            max_memory_mib: CapacityBudget::default().total_memory_mib + 1,
            ..CapacityBudget::default()
        };
        assert!(inverted.validate().is_err());
        let mut config = config();
        config.capacity = inverted;
        assert!(SandboxSupervisor::new(Arc::new(FakeEngine::default()), config).is_err());
    }

    #[cfg(feature = "smolvm")]
    #[test]
    fn a_supervisor_refuses_a_backend_for_another_runtime() {
        let mut config = config();
        config.runtime = SandboxRuntime::SmolVm;
        assert!(SandboxSupervisor::new(Arc::new(FakeEngine::default()), config).is_err());
    }

    #[test]
    fn a_slow_start_does_not_hold_up_other_sandboxes() {
        let engine = FakeEngine::default();
        let running = lab_spec(3);
        engine.insert(&running, true);
        engine.delay_provisions(Duration::from_millis(500));
        let mut supervisor = supervisor(&engine);
        supervisor.start(lab_spec(1)).unwrap();
        supervisor.remove(&running.instance_id()).unwrap();
        assert_eq!(
            next_events(&mut supervisor),
            [SandboxEvent::Removed {
                instance_id: running.instance_id()
            }]
        );
        assert_eq!(
            supervisor.state(&lab_spec(1).instance_id()),
            Some(SandboxState::Starting),
            "the removal finished while the slow start still runs"
        );
    }

    #[test]
    fn a_removal_deletes_the_sandbox_and_frees_its_port() {
        let engine = FakeEngine::default();
        let spec = with_service(lab_spec(1), Some(40070));
        engine.insert(&spec, true);
        let mut supervisor = supervisor(&engine);
        let name = spec.instance_id();
        supervisor.remove(&name).unwrap();
        assert_eq!(supervisor.state(&name), Some(SandboxState::Stopping));
        assert_eq!(
            next_events(&mut supervisor),
            [SandboxEvent::Removed {
                instance_id: name.clone()
            }]
        );
        assert_eq!(supervisor.state(&name), None);
        assert!(!engine.exists(&name));
        assert_eq!(supervisor.allocate_port(&name, Some(40070)).unwrap(), 40070);
    }

    #[test]
    fn a_name_this_process_never_saw_is_removed_from_the_engine() {
        let engine = FakeEngine::default();
        let mut supervisor = supervisor(&engine);
        let spec = lab_spec(1);
        // The engine holds it, but only an older worker's unreadable label.
        engine.insert_labelled(spec.instance_id().as_str(), Some("digest".into()), false);
        supervisor.remove(&spec.instance_id()).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Removed { .. }]
        ));
        assert!(!engine.exists(&spec.instance_id()));
        // And removing something the engine does not hold is already done.
        let absent = lab_spec(2).instance_id();
        supervisor.remove(&absent).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Removed { .. }]
        ));
    }

    #[test]
    fn a_failed_stop_restores_the_sandbox_with_its_port() {
        let engine = FakeEngine::default();
        engine.fail_stops(true);
        let spec = with_service(lab_spec(1), Some(40080));
        engine.insert(&spec, true);
        let mut supervisor = supervisor(&engine);
        let name = spec.instance_id();
        supervisor.remove(&name).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::StopFailed { .. }]
        ));
        assert_eq!(supervisor.state(&name), Some(SandboxState::Running));
        assert!(supervisor.allocate_port(&name, Some(40080)).is_err());
    }

    #[test]
    fn an_observation_marks_vanished_and_stopped_sandboxes_dead() {
        let engine = FakeEngine::default();
        let killed = with_service(lab_spec(1), Some(40090));
        let deleted = lab_spec(2);
        let healthy = lab_spec(3);
        for spec in [&killed, &deleted, &healthy] {
            engine.insert(spec, true);
        }
        let mut supervisor = supervisor(&engine);
        engine.kill(&killed.instance_id());
        engine.delete(&deleted.instance_id());
        supervisor.observe();
        let deadline = Instant::now() + Duration::from_secs(2);
        while supervisor.dead_labs().len() < 2 && Instant::now() < deadline {
            supervisor.poll();
            std::thread::sleep(Duration::from_millis(5));
        }
        let mut dead = supervisor.dead_labs();
        dead.sort_by_key(|lab| lab.instance);
        assert_eq!(dead, [killed.lab, deleted.lab]);
        assert_eq!(
            supervisor.state(&healthy.instance_id()),
            Some(SandboxState::Running)
        );
        // A dead sandbox released its port.
        assert_eq!(
            supervisor
                .allocate_port(&killed.instance_id(), Some(40090))
                .unwrap(),
            40090
        );
    }

    #[test]
    fn an_observation_older_than_a_start_cannot_declare_it_dead() {
        let engine = FakeEngine::default();
        let mut supervisor = supervisor(&engine);
        let spec = lab_spec(1);
        // The list taken before the sandbox existed arrives after it runs.
        let seq = supervisor.next_seq();
        supervisor.start(spec.clone()).unwrap();
        next_events(&mut supervisor);
        supervisor.apply_observation(seq, Ok(Vec::new()));
        assert_eq!(
            supervisor.state(&spec.instance_id()),
            Some(SandboxState::Running)
        );
    }

    #[test]
    fn an_overdue_start_fails_and_its_late_sandbox_is_removed() {
        let engine = FakeEngine::default();
        engine.delay_provisions(Duration::from_millis(300));
        let mut config = config();
        config.provisioning_timeout = Duration::from_millis(50);
        let mut supervisor = SandboxSupervisor::new(Arc::new(engine.clone()), config).unwrap();
        let spec = lab_spec(1);
        let name = spec.instance_id();
        supervisor.start(spec.clone()).unwrap();
        std::thread::sleep(Duration::from_millis(80));
        assert!(matches!(
            supervisor.poll().as_slice(),
            [SandboxEvent::StartFailed { .. }]
        ));
        assert_eq!(supervisor.state(&name), Some(SandboxState::Died));
        assert!(
            supervisor.remove(&name).is_err(),
            "the abandoned start still owns the name"
        );
        // The late boot is removed rather than left running untracked.
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Removed { .. }]
        ));
        assert!(!engine.exists(&name));
    }

    #[test]
    fn fence_loss_revokes_an_in_flight_removal_before_disk_deletion() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        let name = spec.instance_id();
        engine.insert(&spec, true);
        let mut supervisor = supervisor(&engine);
        let resume = engine.pause_next_stop();
        supervisor.remove(&name).unwrap();
        supervisor.stop_all();
        resume.send(()).unwrap();
        assert!(matches!(
            settle(&mut supervisor).as_slice(),
            [SandboxEvent::Stopped { .. }]
        ));
        assert!(engine.exists(&name) && !engine.running(&name));
        assert_eq!(engine.count("delete", &name), 0);
    }

    #[test]
    fn a_fence_stop_checks_the_port_even_after_releasing_its_reservation() {
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        let engine = FakeEngine::default();
        let spec = with_service(lab_spec(1), Some(port));
        engine.insert(&spec, false);
        let mut supervisor = supervisor(&engine);
        assert_eq!(
            supervisor.state(&spec.instance_id()),
            Some(SandboxState::Died)
        );
        supervisor.stop_all();
        assert!(matches!(
            settle(&mut supervisor).as_slice(),
            [SandboxEvent::StopFailed { .. }]
        ));
        assert!(engine.exists(&spec.instance_id()));
    }

    #[test]
    fn stopping_everything_keeps_the_stopped_sandboxes_listed() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let mut supervisor = supervisor(&engine);
        supervisor.stop_all();
        assert!(supervisor.stopping());
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Stopped { .. }]
        ));
        assert!(!supervisor.stopping());
        let name = spec.instance_id();
        assert!(engine.exists(&name) && !engine.running(&name));
    }

    /// Poll until no stop is in flight, collecting every event.
    fn settle(supervisor: &mut SandboxSupervisor) -> Vec<SandboxEvent> {
        let deadline = Instant::now() + Duration::from_secs(2);
        let mut events = supervisor.poll();
        while supervisor.stopping() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(5));
            events.extend(supervisor.poll());
        }
        events
    }

    #[test]
    fn a_fresh_start_takes_a_port_from_the_worker_range_and_records_it() {
        let engine = FakeEngine::default();
        let mut config = config();
        config.port_range_start = 40094;
        config.port_range_size = 2;
        let mut supervisor = SandboxSupervisor::new(Arc::new(engine.clone()), config).unwrap();
        let first = with_service(lab_spec(1), None);
        supervisor.start(first.clone()).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Started { .. }]
        ));
        let name = first.instance_id();
        assert_eq!(
            supervisor.spec(&name).and_then(SandboxSpec::host_port),
            Some(40094)
        );
        let recorded = engine.list().unwrap();
        assert_eq!(
            recorded[0].spec.as_ref().and_then(SandboxSpec::host_port),
            Some(40094),
            "the sandbox records the port it was given"
        );
        supervisor.start(with_service(lab_spec(2), None)).unwrap();
        assert!(
            matches!(
                supervisor.start(with_service(lab_spec(3), None)),
                Err(WorkerError::CapacityExceeded { .. })
            ),
            "a start is refused once the range is exhausted"
        );
    }

    #[test]
    fn removing_a_dead_sandbox_never_probes_the_port_it_released() {
        // Another lab may hold the port a dead sandbox used; its removal must
        // not mistake that lab's open port for its own.
        let reused = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = reused.local_addr().unwrap().port();
        let engine = FakeEngine::default();
        let dead = with_service(lab_spec(1), Some(port));
        engine.insert(&dead, false);
        let mut supervisor = supervisor(&engine);
        supervisor.remove(&dead.instance_id()).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Removed { .. }]
        ));
        drop(reused);
    }

    #[test]
    fn two_adopted_sandboxes_recording_one_port_never_both_run() {
        let engine = FakeEngine::default();
        engine.insert(&with_service(lab_spec(1), Some(40085)), true);
        engine.insert(&with_service(lab_spec(2), Some(40085)), true);
        let supervisor = supervisor(&engine);
        let states: Vec<_> = [1, 2]
            .map(|lab| supervisor.state(&lab_spec(lab).instance_id()).unwrap())
            .into();
        assert!(states.contains(&SandboxState::Running));
        assert!(
            states.contains(&SandboxState::Died),
            "the second is cleaned up, not run on a shared port"
        );
    }

    #[test]
    fn an_unknown_liveness_answer_is_not_death() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        engine.hide_liveness(&spec.instance_id());
        let mut supervisor = supervisor(&engine);
        assert_eq!(
            supervisor.state(&spec.instance_id()),
            Some(SandboxState::Running)
        );
        supervisor.observe();
        let deadline = Instant::now() + Duration::from_millis(300);
        while Instant::now() < deadline {
            supervisor.poll();
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(
            supervisor.state(&spec.instance_id()),
            Some(SandboxState::Running)
        );
        assert!(supervisor.dead_labs().is_empty());
    }

    #[test]
    fn a_dead_sandbox_being_removed_is_no_longer_reported() {
        let engine = FakeEngine::default();
        engine.delay_stops(Duration::from_millis(100));
        let spec = lab_spec(1);
        engine.insert(&spec, false);
        let mut supervisor = supervisor(&engine);
        assert_eq!(supervisor.dead_labs(), [spec.lab]);
        supervisor.remove(&spec.instance_id()).unwrap();
        assert!(supervisor.dead_labs().is_empty());
    }

    #[test]
    fn an_overdue_stop_restores_the_sandbox_and_its_late_result_is_ignored() {
        let engine = FakeEngine::default();
        engine.delay_stops(Duration::from_millis(300));
        let spec = with_service(lab_spec(1), Some(40086));
        engine.insert(&spec, true);
        let mut config = config();
        config.stop_policy.confirm_timeout = Duration::from_millis(50);
        let mut supervisor = SandboxSupervisor::new(Arc::new(engine.clone()), config).unwrap();
        let name = spec.instance_id();
        supervisor.remove(&name).unwrap();
        std::thread::sleep(Duration::from_millis(150));
        assert!(matches!(
            supervisor.poll().as_slice(),
            [SandboxEvent::StopFailed { .. }]
        ));
        assert_eq!(supervisor.state(&name), Some(SandboxState::Running));
        assert!(
            supervisor.allocate_port(&name, Some(40086)).is_err(),
            "the port stays reserved"
        );
        // The late stop finishes, but the restored sandbox is left for the
        // next removal (or observation) to settle.
        std::thread::sleep(Duration::from_millis(300));
        assert!(supervisor.poll().is_empty());
        assert_eq!(supervisor.state(&name), Some(SandboxState::Running));
        engine.delay_stops(Duration::ZERO);
        supervisor.remove(&name).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Removed { .. }]
        ));
    }

    #[test]
    fn a_stopping_sandbox_refuses_a_second_operation() {
        let engine = FakeEngine::default();
        engine.delay_stops(Duration::from_millis(200));
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let mut supervisor = supervisor(&engine);
        supervisor.remove(&spec.instance_id()).unwrap();
        assert!(supervisor.start(spec.clone()).is_err());
        assert!(supervisor.remove(&spec.instance_id()).is_err());
    }

    #[test]
    fn starting_and_stopping_sandboxes_hold_their_capacity() {
        let engine = FakeEngine::default();
        let stopping = lab_spec(2);
        engine.insert(&stopping, true);
        engine.delay_provisions(Duration::from_millis(300));
        engine.delay_stops(Duration::from_millis(300));
        let mut config = config();
        config.capacity.max_sandboxes = 2;
        let mut supervisor = SandboxSupervisor::new(Arc::new(engine.clone()), config).unwrap();
        supervisor.remove(&stopping.instance_id()).unwrap();
        supervisor.start(lab_spec(1)).unwrap();
        assert!(matches!(
            supervisor.start(lab_spec(3)),
            Err(WorkerError::CapacityExceeded { .. })
        ));
    }

    #[cfg(feature = "smolvm")]
    #[test]
    fn a_sandbox_of_another_runtime_is_neither_started_nor_adopted() {
        let engine = FakeEngine::default();
        let mut foreign = lab_spec(1);
        foreign.runtime = SandboxRuntime::SmolVm;
        engine.insert(&foreign, true);
        let mut supervisor = supervisor(&engine);
        assert_eq!(supervisor.state(&foreign.instance_id()), None);
        let mut requested = lab_spec(2);
        requested.runtime = SandboxRuntime::SmolVm;
        assert!(matches!(
            supervisor.start(requested),
            Err(WorkerError::InvalidSpec(_))
        ));
    }

    #[test]
    fn stopping_everything_includes_dead_sandboxes() {
        let engine = FakeEngine::default();
        let running = lab_spec(1);
        let dead = lab_spec(2);
        engine.insert(&running, true);
        engine.insert(&dead, false);
        let mut supervisor = supervisor(&engine);
        supervisor.stop_all();
        let events = settle(&mut supervisor);
        assert_eq!(events.len(), 2, "{events:?}");
        for spec in [&running, &dead] {
            assert_eq!(engine.count("stop", &spec.instance_id()), 1);
        }
    }

    #[test]
    fn a_failed_delete_is_reported_and_the_removal_can_be_repeated() {
        let engine = FakeEngine::default();
        engine.fail_deletes(true);
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let mut supervisor = supervisor(&engine);
        let name = spec.instance_id();
        supervisor.remove(&name).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::StopFailed { .. }]
        ));
        assert!(
            engine.exists(&name),
            "a failed removal is never reported done"
        );
        assert!(
            supervisor.state(&name).is_some(),
            "the sandbox stays tracked"
        );
        engine.fail_deletes(false);
        supervisor.remove(&name).unwrap();
        assert!(matches!(
            next_events(&mut supervisor).as_slice(),
            [SandboxEvent::Removed { .. }]
        ));
        assert!(!engine.exists(&name));
    }

    #[test]
    fn info_reports_the_engine_now_beside_what_this_process_tracks() {
        let engine = FakeEngine::default();
        let adopted = lab_spec(1);
        engine.insert(&adopted, true);
        engine.insert_labelled("sandbox-from-an-older-worker", Some("digest".into()), true);
        let supervisor = supervisor(&engine);
        // The engine sees a death before this process observes it.
        engine.kill(&adopted.instance_id());
        let info = supervisor.info(&adopted.instance_id()).unwrap();
        assert_eq!(info.tracked, Some(SandboxState::Running));
        let live = info.engine.expect("the engine holds it");
        assert_eq!(live.running, Some(false));
        assert_eq!(live.spec, Some(adopted.clone()));

        let older = InstanceId::from("sandbox-from-an-older-worker");
        let info = supervisor.info(&older).unwrap();
        assert_eq!(info.tracked, None, "never adopted");
        assert_eq!(info.engine.map(|listed| listed.spec), Some(None));

        let absent = lab_spec(2).instance_id();
        assert_eq!(
            supervisor.info(&absent).unwrap(),
            SandboxInfo {
                name: absent,
                tracked: None,
                engine: None,
            }
        );
        let names: Vec<_> = supervisor
            .list()
            .unwrap()
            .into_iter()
            .map(|info| info.name)
            .collect();
        assert_eq!(
            names,
            [adopted.instance_id(), older],
            "every sandbox, by name"
        );
        engine.fail_lists(true);
        assert!(
            supervisor.info(&adopted.instance_id()).is_err(),
            "no stale answer"
        );
    }

    #[test]
    fn a_redelivered_claim_without_a_port_matches_its_sandbox() {
        let existing = with_service(lab_spec(1), Some(40000));
        let requested = with_service(lab_spec(1), None);
        assert!(same_immutable_spec(&existing, &requested));
        let mut other = requested.clone();
        other.resources.cpus += 1;
        assert!(!same_immutable_spec(&existing, &other));
    }
}
