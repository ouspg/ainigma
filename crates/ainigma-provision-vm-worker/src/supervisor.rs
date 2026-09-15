//! The fleet manager: many named microVMs under one supervisor.
//!
//! The registry (records) is the source of truth for state. VM handles are
//! transient: `start` detaches the VM so it outlives the handle; `stop` /
//! `destroy` / liveness probes re-attach by name. A re-attached manager is
//! always `detach()`ed before drop so it can never stop a VM it did not
//! start (SmolVM's drop cleanup only fires for managers that own the child
//! process — and `try_connect_existing` gives a manager that ownership when
//! the VM's PID verifies).
//!
//! Guarantees (per the plan):
//! - **Idempotent start:** an existing running VM is reconnected, never a
//!   second VM; a stop guard blocks (fail-closed); the capacity budget
//!   admits.
//! - **Non-blocking start:** `start` returns immediately with `Starting`;
//!   the provisioning thread runs in the background; a start stuck past
//!   the provisioning timeout is `Failed` by the `tick()` backstop, and a
//!   late completion stops the VM (fail-closed).
//! - **Non-blocking stop:** `stop`/`destroy` return immediately with
//!   `Stopping`; the stop thread runs the strong stop (kill + bounded
//!   confirmation, no guard write); the confirmed stop is applied in
//!   `poll_completions` (guard written, record `Stopped`, port released);
//!   an unconfirmed stop reverts the record and emits `StopFailed` (the
//!   resource stays reserved).
//! - **`tick()`:** liveness observation (dead VM → `Died`, kept reserved),
//!   per-VM lifetime and inactivity bounds (background destroy ops),
//!   in-flight start/stop backstops (lost threads). The
//!   assignment-wide deadline is *not* scheduled here.
//! - **`recover()`:** re-adopt running VMs in the registry, quarantine
//!   running VMs not in the registry (left untouched), confirm the absence
//!   of registry VMs that are gone; in-flight starts/stops are skipped
//!   (their threads own the records).
//!
//! All long-running work (start, stop, destroy, restart, shutdown) runs in
//! one background thread per op invocation; all completions arrive on a
//! single channel applied by `poll_completions` (the single point where
//! in-flight records resolve).

use crate::config::VmSpec;
use crate::error::{Result, WorkerError};
use crate::fleet::{
    CleanupState, RecoveryReport, StopReason, StoppingInfo, VmEvent, VmInfo, VmRecord, VmState,
};
use crate::lifecycle::{
    ProvisionedVm, SmolVmBackend, StopPolicy, VmBackend, VmInstance, confirm_termination,
};
use crate::port_allocator::PortAllocator;
use crate::stop_guard::{StopGuard, StopGuardReason, StopGuardStore};
use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::{Duration, SystemTime};

/// The host capacity budget (3.6).
#[derive(Debug, Clone)]
pub struct CapacityBudget {
    /// Maximum number of VMs this host may run.
    pub max_vms: usize,
    /// Per-VM caps: a start requesting more is refused.
    pub max_memory_mib: u32,
    pub max_cpus: u8,
    pub max_storage_gib: u64,
    /// Aggregate host capacity available for VMs (host headroom already
    /// subtracted).
    pub total_memory_mib: u32,
    pub total_cpus: u8,
    pub total_storage_gib: u64,
}

impl CapacityBudget {
    /// Validate the budget: a per-VM cap must not exceed the aggregate
    /// total (otherwise no VM could ever be admitted).
    pub fn validate(&self) -> Result<()> {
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
            max_vms: 20,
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
    /// Per-VM inactivity bound (no `note_activity` this long → clean).
    pub inactivity_timeout: Duration,
    /// Bounding timeout for a start: the `tick()` backstop fails a start
    /// stuck this long (a hung boot/pull is a failure), and a backstopped
    /// start's port is released one more timeout after the backstop.
    pub provisioning_timeout: Duration,
    /// Confirmation policy for stops.
    pub stop_policy: StopPolicy,
    /// The host capacity budget.
    pub capacity: CapacityBudget,
}

impl Default for SupervisorConfig {
    fn default() -> Self {
        Self {
            inactivity_timeout: Duration::from_secs(30 * 60),
            provisioning_timeout: Duration::from_secs(120),
            stop_policy: StopPolicy::default(),
            capacity: CapacityBudget::default(),
        }
    }
}

/// The fleet manager.
pub struct VmSupervisor {
    backend: Arc<dyn VmBackend>,
    guards: StopGuardStore,
    config: SupervisorConfig,
    ports: PortAllocator,
    registry: BTreeMap<String, VmRecord>,
    events: Vec<VmEvent>,
    /// Completions of background op threads (start and stop). All
    /// in-flight `Starting`/`Stopping` transitions are applied in
    /// `poll_completions` — the single point where they resolve.
    ops_tx: std::sync::mpsc::Sender<Completion>,
    ops_rx: std::sync::mpsc::Receiver<Completion>,
    /// `instance_id` → when the tick backstop marked a stuck start
    /// `Failed`; the port is released one more provisioning timeout later
    /// (a late completion may still arrive and must not collide with a
    /// re-allocated port).
    start_backstops: std::collections::HashMap<String, SystemTime>,
}

/// The result of a background op thread. One thread per op invocation
/// (each `start`/`stop`/`restart` spawns its own); all completions arrive
/// on the single `ops_rx` channel.
enum Completion {
    /// A provisioning thread finished: the `ProvisionedVm` (if the start
    /// succeeded) plus the identity of the start it belongs to.
    Start {
        instance_id: String,
        incarnation: u64,
        result: std::result::Result<ProvisionedVm, WorkerError>,
    },
    /// A stop thread finished. The attached instance is always returned
    /// (on failure the VM may still be running — the supervisor detaches
    /// it so the handle's drop never re-stops a tracked VM); `error`
    /// is `None` when the termination was confirmed.
    Stop {
        instance_id: String,
        incarnation: u64,
        /// The pre-stop state (for the revert on failure; also decides
        /// whether the thread killed/confirmed or skipped straight to the
        /// restart chain for a known-gone VM).
        from: VmState,
        wipe: bool,
        restart: bool,
        reason: StopReason,
        instance: Option<Arc<dyn VmInstance>>,
        error: Option<WorkerError>,
    },
}

impl VmSupervisor {
    /// A supervisor over an explicit backend, guard store, and config.
    /// Fails on an invalid capacity budget (a per-VM cap above the
    /// aggregate total).
    pub fn new(
        backend: Arc<dyn VmBackend>,
        guards: StopGuardStore,
        config: SupervisorConfig,
    ) -> Result<Self> {
        config.capacity.validate()?;
        let (ops_tx, ops_rx) = std::sync::mpsc::channel();
        Ok(Self {
            backend,
            guards,
            config,
            ports: PortAllocator::default(),
            registry: BTreeMap::new(),
            events: Vec::new(),
            ops_tx,
            ops_rx,
            start_backstops: std::collections::HashMap::new(),
        })
    }

    /// The production supervisor: SmolVM backend, default guard store,
    /// default config.
    pub fn production() -> Result<Self> {
        Self::new(
            Arc::new(SmolVmBackend),
            StopGuardStore::default(),
            SupervisorConfig::default(),
        )
    }

    // ------------------------------------------------------------------
    // Reads
    // ------------------------------------------------------------------

    /// The records for all managed VMs.
    pub fn list(&self) -> Vec<VmRecord> {
        self.registry.values().cloned().collect()
    }

    /// The records for one assignment.
    pub fn list_by_assignment(&self, assignment_id: &str) -> Vec<VmRecord> {
        self.registry
            .values()
            .filter(|record| record.assignment_id() == assignment_id)
            .cloned()
            .collect()
    }

    /// A record plus a live liveness probe.
    pub fn info(&self, instance_id: &str) -> Option<VmInfo> {
        let record = self.registry.get(instance_id)?.clone();
        Some(VmInfo {
            alive: self.probe_alive(&record.spec) == Some(true),
            record,
        })
    }

    /// The events produced so far (cleared on read).
    pub fn drain_events(&mut self) -> Vec<VmEvent> {
        std::mem::take(&mut self.events)
    }

    // ------------------------------------------------------------------
    // Control
    // ------------------------------------------------------------------

    /// Non-blocking, idempotent start: an existing running VM is
    /// reconnected (never a second VM); an in-flight start is refused
    /// ("starting; retry"); an existing non-running VM is refused (use
    /// `restart`); an orphaned stop guard (no registry record) is cleared
    /// — its protection window ended with the previous worker process,
    /// and the guard is proof the VM was confirmed absent; the capacity
    /// budget admits. Returns immediately with the record in `Starting`;
    /// the ready signal is the `Started` event from
    /// [`poll_completions`](Self::poll_completions) (a start
    /// stuck past the provisioning timeout is `Failed` by the `tick()`
    /// backstop). (The standalone CLI path still blocks on any guard.)
    pub fn start(&mut self, spec: VmSpec) -> Result<VmInfo> {
        spec.validate()?;
        let id = spec.instance_id.clone();

        // 1. Idempotency.
        if let Some(record) = self.registry.get(&id) {
            match record.state {
                VmState::Running => match self.probe_alive(&record.spec) {
                    Some(true) => {
                        return Ok(VmInfo {
                            alive: true,
                            record: record.clone(),
                        });
                    }
                    Some(false) => {
                        let event = self.mark_died(&id);
                        self.events.push(event);
                        return Err(WorkerError::VmUnavailable {
                            instance_id: id,
                            detail: "the VM process is gone; use restart".to_string(),
                        });
                    }
                    None => {
                        return Err(WorkerError::VmUnavailable {
                            instance_id: id,
                            detail: "liveness probe failed; retry".to_string(),
                        });
                    }
                },
                VmState::Starting => {
                    return Err(WorkerError::VmUnavailable {
                        instance_id: id,
                        detail: "starting; retry".to_string(),
                    });
                }
                VmState::Stopping => {
                    return Err(WorkerError::VmUnavailable {
                        instance_id: id,
                        detail: "stopping; retry".to_string(),
                    });
                }
                other => {
                    return Err(WorkerError::VmUnavailable {
                        instance_id: id,
                        detail: format!("state: {other:?}; use restart"),
                    });
                }
            }
        }

        // 2. Stop guard. Every recorded state returned above, so a guard
        // seen here has no registry record: it is orphaned. Its
        // protection window (blocking a delayed start from the previous
        // worker process) ended with that process, and the guard is proof
        // the VM was confirmed absent — clear it and proceed, so a
        // delayed queue start fulfils as a fresh VM. An unreadable guard
        // still blocks (fail-closed: it may be a valid guard that was
        // only half written).
        match self.guards.load(&id) {
            Ok(None) => {}
            Ok(Some(_guard)) => {
                self.guards.clear(&id)?;
            }
            Err(error) => {
                return Err(WorkerError::StopGuardUnreadable {
                    instance_id: id,
                    detail: error.to_string(),
                });
            }
        }

        // 3. Capacity + port + non-blocking start (record `Starting`,
        //    provisioning thread spawned).
        self.start_pending(spec, 1)
    }

    /// A durable idempotent restart: clean the old resource (confirmed
    /// stop if running, storage wipe), clear its stop guard (the restart
    /// owns the clear — the CTF "restart = new run" flow), then start a
    /// fresh incarnation. Fully non-blocking: the record goes `Stopping`
    /// (the stop phase), and the apply of the confirmed stop clears the
    /// guard, wipes the storage, and starts the fresh incarnation
    /// (`Starting` → the `Started` event is the ready signal). A failed
    /// stop reverts and never starts. Refused while a start or stop is
    /// in flight (a storage wipe during boot would race the
    /// provisioning thread).
    pub fn restart(&mut self, instance_id: &str) -> Result<VmInfo> {
        let record = self
            .registry
            .get(instance_id)
            .ok_or_else(|| WorkerError::VmNotFound {
                instance_id: instance_id.to_string(),
            })?
            .clone();
        match record.state {
            VmState::Starting => {
                return Err(WorkerError::VmUnavailable {
                    instance_id: instance_id.to_string(),
                    detail: "starting; retry".to_string(),
                })
            }
            VmState::Stopping => {
                return Err(WorkerError::VmUnavailable {
                    instance_id: instance_id.to_string(),
                    detail: "stopping; retry".to_string(),
                })
            }
            // Running / Died / Stopped / Failed: accepted. The stop phase
            // kills + confirms for Running/Died; a known-gone VM
            // (Stopped/Failed) skips straight to the restart chain.
            _ => {}
        }
        // The stop phase (with the restart flag); the apply of the
        // confirmed stop does the guard clear, the wipe, and the fresh
        // incarnation (`start_pending` with `incarnation + 1`).
        self.stop_op(instance_id, StopReason::Stopped, true, true)?;
        // The record is `Stopping`; the fresh incarnation arrives via
        // `poll_completions`. Report the in-flight state.
        Ok(self.registry.get(instance_id).map(|record| VmInfo {
            alive: false,
            record: record.clone(),
        }).expect("record exists"))
    }

    /// A non-blocking stop: the record goes `Stopping` (counts toward
    /// capacity, holds the port) and a stop thread runs the strong stop
    /// (kill + bounded confirmation, no guard write). The confirmed stop
    /// is applied in `poll_completions` (guard written, record `Stopped`,
    /// port released, `Stopped` event); an unconfirmed stop reverts the
    /// record to its pre-stop state and emits `StopFailed` (the resource
    /// stays reserved). Accepted from `Running` and `Died`.
    pub fn stop(&mut self, instance_id: &str) -> Result<()> {
        self.stop_op(instance_id, StopReason::Stopped, false, false)
    }

    /// A non-blocking destroy: a confirmed stop + storage wipe (the wipe
    /// happens only after the termination is confirmed; an unconfirmed
    /// stop reverts and leaves storage intact).
    pub fn destroy(&mut self, instance_id: &str) -> Result<()> {
        self.stop_op(instance_id, StopReason::Destroyed, true, false)
    }

    /// The non-blocking stop core: record `Stopping` (pre-stop state +
    /// issue time for the revert/backstop) and spawn the stop thread.
    /// `restart` marks the op as the stop phase of a `restart` (the
    /// apply clears the guard and starts a fresh incarnation instead of
    /// writing the tombstone).
    fn stop_op(
        &mut self,
        instance_id: &str,
        reason: StopReason,
        wipe: bool,
        restart: bool,
    ) -> Result<()> {
        let record = self
            .registry
            .get(instance_id)
            .ok_or_else(|| WorkerError::VmNotFound {
                instance_id: instance_id.to_string(),
            })?
            .clone();
        let from = match record.state {
            VmState::Running | VmState::Died => record.state,
            // A `restart` from a known-gone record skips the stop phase's
            // kill/confirm (the record already proves the absence).
            VmState::Stopped | VmState::Failed if restart => record.state,
            VmState::Starting => {
                return Err(WorkerError::VmUnavailable {
                    instance_id: instance_id.to_string(),
                    detail: "starting; retry".to_string(),
                })
            }
            VmState::Stopping => {
                return Err(WorkerError::VmUnavailable {
                    instance_id: instance_id.to_string(),
                    detail: "stopping; retry".to_string(),
                })
            }
            other => {
                return Err(WorkerError::VmUnavailable {
                    instance_id: instance_id.to_string(),
                    detail: format!("state: {other:?}; use restart"),
                })
            }
        };
        let spec = record.spec.clone();
        let incarnation = record.incarnation;
        let host_port = record.host_port();
        let policy = self.config.stop_policy;
        if let Some(record) = self.registry.get_mut(instance_id) {
            record.state = VmState::Stopping;
            record.stopping = Some(StoppingInfo {
                from,
                issued_at: SystemTime::now(),
            });
        }
        // Spawn the stop thread (one per op). It does only the blocking
        // backend work (attach + kill + confirmation); the guard write,
        // record transition, port release, and events happen in
        // `apply_stop_resolution` (single writer). A known-gone VM
        // (`Stopped`/`Failed` pre-state — the `restart` chain) skips the
        // kill/confirm: the record already proves the absence.
        let backend = Arc::clone(&self.backend);
        let tx = self.ops_tx.clone();
        let instance_id = instance_id.to_string();
        std::thread::spawn(move || {
            let (instance, error) = match backend.attach(&spec) {
                Ok(instance) => {
                    let error = match from {
                        VmState::Running | VmState::Died => {
                            confirm_termination(instance.as_ref(), &instance_id, host_port, policy)
                                .err()
                        }
                        _ => None,
                    };
                    (Some(instance), error)
                }
                Err(error) => (None, Some(error)),
            };
            let _ = tx.send(Completion::Stop {
                instance_id,
                incarnation,
                from,
                wipe,
                restart,
                reason,
                instance,
                error,
            });
        });
        Ok(())
    }

    /// Refresh the inactivity bound for a running VM.
    pub fn note_activity(&mut self, instance_id: &str) -> Result<()> {
        self.require_running(instance_id)?;
        if let Some(record) = self.registry.get_mut(instance_id) {
            record.last_activity = SystemTime::now();
        }
        Ok(())
    }

    /// Assignment-wide teardown: destroy every resource-holding VM
    /// (running or dead-but-uncleaned) labeled with `assignment_id`. The
    /// deadline *triggering* is external (assignment config / DB); this is
    /// the public entry point that executes it. Non-blocking: each VM
    /// gets a background destroy op; the `Destroyed` events arrive via
    /// `poll_completions`, unconfirmed stops revert (reserved, `StopFailed`).
    pub fn terminate_assignment(&mut self, assignment_id: &str) {
        let ids: Vec<String> = self
            .registry
            .values()
            .filter(|record| {
                record.assignment_id() == assignment_id
                    && matches!(record.state, VmState::Running | VmState::Died)
            })
            .map(|record| record.instance_id().to_string())
            .collect();
        for id in ids {
            // A VM already `Stopping` (a stop in flight) is skipped:
            // the in-flight op owns it.
            let _ = self.stop_op(&id, StopReason::AssignmentTerminated, true, false);
        }
    }

    /// Stop every existing VM (background; storage kept, guards written
    /// on confirmation). Non-blocking: the `Stopped` events arrive via
    /// `poll_completions`; the records are the source of truth for
    /// "shutdown complete" (nothing left `Running`/`Died`/`Stopping`).
    /// In-flight starts are not stopped here — the provisioning thread
    /// dies with the process, and a VM it still boots is an orphan
    /// that the durable-manifest recovery (Phase 4) confirms stopped.
    pub fn shutdown_all(&mut self) {
        let ids: Vec<String> = self
            .registry
            .values()
            .filter(|record| matches!(record.state, VmState::Running | VmState::Died))
            .map(|record| record.instance_id().to_string())
            .collect();
        for id in ids {
            let _ = self.stop_op(&id, StopReason::ShutdownAll, false, false);
        }
    }

    /// Periodic liveness observation + bound enforcement. For every running
    /// VM: detect a dead VM (`Died`, kept reserved), enforce the per-VM
    /// lifetime and inactivity bounds (background destroy op). For every
    /// in-flight start: a start stuck past the provisioning timeout (a
    /// lost thread) is `Failed`; its port is kept until a late completion
    /// or one more provisioning timeout. For every in-flight stop: a stop
    /// stuck past twice the confirmation timeout (a lost thread) reverts
    /// to its pre-stop state (`StopFailed`). The assignment-wide deadline
    /// is *not* scheduled here.
    pub fn tick(&mut self) -> Vec<VmEvent> {
        let mut events = Vec::new();
        let now = SystemTime::now();

        // 0. In-flight start backstop (a lost thread).
        let starting_ids: Vec<String> = self
            .registry
            .values()
            .filter(|record| record.state == VmState::Starting)
            .map(|record| record.instance_id().to_string())
            .collect();
        for id in starting_ids {
            let Some(record) = self.registry.get(&id).cloned() else {
                continue;
            };
            if now <= record.created_at + self.config.provisioning_timeout {
                continue;
            }
            if let Some(record) = self.registry.get_mut(&id) {
                record.state = VmState::Failed;
                record.stop_reason = Some(StopReason::Failed);
            }
            // The port stays allocated: a late completion may still
            // arrive (its VM must not collide with a re-allocated port).
            self.start_backstops.insert(id.clone(), now);
            events.push(VmEvent::Failed {
                instance_id: id,
                error: "provisioning timeout".to_string(),
            });
        }
        // 0b. Release backstopped starts' ports one more provisioning
        // timeout after the backstop (no late completion by then).
        let to_release: Vec<String> = self
            .start_backstops
            .iter()
            .filter(|(_, failed_at)| {
                now > **failed_at + self.config.provisioning_timeout
            })
            .map(|(id, _)| id.clone())
            .collect();
        for id in to_release {
            self.release_start_port(&id);
        }
        self.start_backstops.retain(|_, failed_at| {
            now <= *failed_at + self.config.provisioning_timeout
        });
        // 0c. In-flight stop backstop (a lost thread): the stop thread is
        // self-bounded (kill + the confirmation timeout), so this fires
        // only for a dead thread — twice the confirmation timeout after
        // the issue. Reverts to the pre-stop state (reserved) and emits
        // `StopFailed`; a late completion may still arrive and complete
        // the stop (it is idempotent).
        let stopping_ids: Vec<String> = self
            .registry
            .values()
            .filter(|record| record.state == VmState::Stopping)
            .map(|record| record.instance_id().to_string())
            .collect();
        for id in stopping_ids {
            let Some(record) = self.registry.get(&id).cloned() else {
                continue;
            };
            let Some(stopping) = record.stopping else {
                continue;
            };
            let deadline = stopping.issued_at + 2 * self.config.stop_policy.confirm_timeout;
            if now <= deadline {
                continue;
            }
            self.revert_stopping(&id);
            events.push(VmEvent::StopFailed {
                instance_id: id,
                error: "stop thread lost (confirmation timeout exceeded)".to_string(),
            });
        }

        let ids: Vec<String> = self
            .registry
            .values()
            .filter(|record| record.state == VmState::Running)
            .map(|record| record.instance_id().to_string())
            .collect();
        for id in ids {
            let Some(record) = self.registry.get(&id).cloned() else {
                continue;
            };
            // 1. Liveness. A probe error is "unknown": keep running.
            match self.probe_alive(&record.spec) {
                Some(true) => {}
                Some(false) => {
                    let event = self.mark_died(&id);
                    events.push(event);
                    continue;
                }
                None => continue,
            }
            // 2. Per-VM lifetime bound (background destroy op; the
            //    `Destroyed` event arrives via `poll_completions`).
            if now > record.created_at + record.lifetime() {
                let _ = self.stop_op(&id, StopReason::LifetimeExpired, true, false);
                continue;
            }
            // 3. Inactivity bound.
            if now <= record.last_activity + self.config.inactivity_timeout {
                continue;
            }
            let _ = self.stop_op(&id, StopReason::Inactive, true, false);
        }
        events
    }

    /// Reconcile the registry with the host: re-adopt running VMs that are
    /// in the registry, quarantine running VMs that are not (left
    /// untouched), and confirm the absence of registry VMs that are gone.
    pub fn recover(&mut self) -> Result<RecoveryReport> {
        let running = self.backend.enumerate_running()?;
        let mut report = RecoveryReport::default();

        // 1. Registry entries.
        let ids: Vec<String> = self.registry.keys().cloned().collect();
        for id in ids {
            let Some(record) = self.registry.get(&id).cloned() else {
                continue;
            };
            if record.state == VmState::Starting {
                // In flight: the start thread (or the tick backstop)
                // owns this record. (A `Starting` record loaded from the
                // manifest after a worker restart is orphaned — Phase 4
                // handles it: confirmed stop + `Failed`.)
                continue;
            }
            if record.state == VmState::Stopping {
                // In flight: the stop thread (or the tick backstop)
                // owns this record. (A `Stopping` record loaded from the
                // manifest after a worker restart is orphaned — Phase 4
                // handles it: re-probe, revert to `Running`, or complete
                // the stop.)
                continue;
            }
            let in_enumeration = running.contains(&id);
            match record.state {
                VmState::Running => {
                    if in_enumeration {
                        report.readopted.push(id.clone());
                        self.events.push(VmEvent::Readopted { instance_id: id });
                    } else {
                        // Confirm the absence with a per-VM probe (the
                        // enumeration may miss a VM transiently).
                        match self.probe_alive(&record.spec) {
                            Some(true) => {
                                report.readopted.push(id.clone());
                                self.events.push(VmEvent::Readopted { instance_id: id });
                            }
                            _ => {
                                let event = self.mark_died(&id);
                                self.events.push(event);
                                report.confirmed_gone.push(id);
                            }
                        }
                    }
                }
                _ => {
                    // A non-running record but the VM is running: an
                    // out-of-band start (the guard should have blocked it).
                    // Re-adopt: a running VM must be tracked.
                    if in_enumeration {
                        // The port was released when the record stopped:
                        // re-claim it. If another tracked VM now holds it,
                        // the out-of-band VM is a conflict — stop it
                        // (fail-closed: two VMs must never share a port).
                        let port = record
                            .spec
                            .service
                            .as_ref()
                            .and_then(|service| service.host_port);
                        let conflict = matches!(
                            port,
                            Some(port) if !self.ports.allocate_specific(port)
                        );
                        if let Some(record) = self.registry.get_mut(&id) {
                            record.state = VmState::Running;
                            record.stop_reason = None;
                        }
                        if conflict {
                            // The intruder is stopped (background op; the
                            // `Stopped` event arrives via
                            // `poll_completions`).
                            let _ = self.stop_op(&id, StopReason::Failed, false, false);
                        } else {
                            report.readopted.push(id.clone());
                            self.events.push(VmEvent::Readopted { instance_id: id });
                        }
                    }
                }
            }
        }

        // 2. Orphans: running but not in the registry. Quarantined —
        //    reported, left untouched (unrelated host resources included).
        for name in &running {
            if !self.registry.contains_key(name) {
                report.quarantined.push(name.clone());
                self.events.push(VmEvent::Quarantined {
                    instance_id: name.clone(),
                });
            }
        }

        Ok(report)
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    fn require_running(&self, instance_id: &str) -> Result<VmRecord> {
        match self.registry.get(instance_id) {
            None => Err(WorkerError::VmNotFound {
                instance_id: instance_id.to_string(),
            }),
            Some(record) if record.state == VmState::Running => Ok(record.clone()),
            Some(record) => Err(WorkerError::VmUnavailable {
                instance_id: instance_id.to_string(),
                detail: format!("state: {:?}", record.state),
            }),
        }
    }

    /// The non-blocking start core without the registry/guard checks
    /// (used by `start` and `restart`, the latter owning the guard clear).
    /// Admits, allocates the port, records `Starting` (counts toward
    /// capacity, holds the port), and spawns the provisioning thread.
    /// Returns immediately; the `Started`/`Failed` transition arrives via
    /// `poll_completions` (the tick backstop covers a lost thread).
    fn start_pending(&mut self, spec: VmSpec, incarnation: u64) -> Result<VmInfo> {
        // Capacity admission.
        if let Err(error) = self.admit(&spec) {
            self.events.push(VmEvent::CapacityRefused {
                instance_id: spec.instance_id.clone(),
            });
            return Err(error);
        }
        // Port allocation (a declared service needs a host port): an
        // explicit port is claimed if free, a `None` port is allocated from
        // the reserved range.
        let mut spec = spec;
        let instance_id = spec.instance_id.clone();
        if let Some(service) = spec.service.as_mut() {
            let port = match service.host_port {
                Some(port) => {
                    if !self.ports.allocate_specific(port) {
                        return Err(WorkerError::CapacityExceeded {
                            instance_id,
                            detail: format!("host port {port} is already allocated"),
                        });
                    }
                    port
                }
                None => self
                    .ports
                    .allocate()
                    .ok_or_else(|| WorkerError::CapacityExceeded {
                        instance_id: instance_id.clone(),
                        detail: "no free loopback ports in the reserved range".to_string(),
                    })?,
            };
            service.host_port = Some(port);
        }
        // Record `Starting` (counts toward capacity, holds the port).
        let mut record = VmRecord::new_running(spec.clone(), incarnation);
        record.state = VmState::Starting;
        self.registry
            .insert(spec.instance_id.clone(), record.clone());
        // Spawn the provisioning thread. On success the thread detaches
        // nothing — the completion handler decides (a late completion must
        // not adopt the VM). On failure the handle's drop stops any
        // half-booted VM (the error path in `start_with_backend` already
        // cleaned up).
        let backend = Arc::clone(&self.backend);
        let guards = self.guards.clone();
        let tx = self.ops_tx.clone();
        std::thread::spawn(move || {
            let result = ProvisionedVm::start_with_backend(spec, backend, guards);
            let _ = tx.send(Completion::Start {
                instance_id,
                incarnation,
                result,
            });
        });
        Ok(VmInfo {
            alive: false,
            record,
        })
    }

    /// Drain finished op threads and apply their record transitions — the
    /// single point where in-flight starts (`Starting`) and stops
    /// (`Stopping`) resolve. Call from the worker loop (and tests) as
    /// often as convenient; it never blocks.
    pub fn poll_completions(&mut self) -> Vec<VmEvent> {
        let mut events = Vec::new();
        while let Ok(completion) = self.ops_rx.try_recv() {
            match completion {
                Completion::Start {
                    instance_id,
                    incarnation,
                    result,
                } => {
                    if let Some(event) = self.apply_start_resolution(instance_id, incarnation, result) {
                        events.push(event);
                    }
                }
                Completion::Stop { .. } => {
                    if let Some(event) = self.apply_stop_resolution(completion) {
                        events.push(event);
                    }
                }
            }
        }
        events
    }

    fn apply_start_resolution(
        &mut self,
        instance_id: String,
        incarnation: u64,
        result: std::result::Result<ProvisionedVm, WorkerError>,
    ) -> Option<VmEvent> {
        let still_starting = self.registry.get(&instance_id).is_some_and(|record| {
            record.state == VmState::Starting && record.incarnation == incarnation
        });
        // A resolved start clears its backstop entry (if any).
        self.start_backstops.remove(&instance_id);
        match result {
            Ok(vm) => {
                if still_starting {
                    // Normal completion: the VM outlives the handle; the
                    // supervisor tracks it in the registry and re-attaches
                    // by name.
                    vm.detach();
                    if let Some(record) = self.registry.get_mut(&instance_id) {
                        record.state = VmState::Running;
                        record.last_activity = SystemTime::now();
                    }
                    let event = VmEvent::Started {
                        instance_id,
                        incarnation,
                    };
                    self.events.push(event.clone());
                    Some(event)
                } else {
                    // Late completion: the record already resolved (the tick
                    // backstop, or the record was replaced). The VM is
                    // running but untracked — drop the handle WITHOUT
                    // detaching so its Drop stops the VM (fail-closed),
                    // and release the port (a late VM must not collide
                    // with a re-allocated port).
                    drop(vm);
                    self.release_start_port(&instance_id);
                    None
                }
            }
            Err(error) => {
                if still_starting {
                    // The failed start's cleanup already ran inside
                    // `start_with_backend` (no handle to drop).
                    if let Some(record) = self.registry.get_mut(&instance_id) {
                        record.state = VmState::Failed;
                        record.stop_reason = Some(StopReason::Failed);
                    }
                    self.release_start_port(&instance_id);
                    let event = VmEvent::Failed {
                        instance_id,
                        error: error.to_string(),
                    };
                    self.events.push(event.clone());
                    Some(event)
                } else {
                    // Late failure: the record already resolved; nothing to
                    // do.
                    None
                }
            }
        }
    }

    /// Release a start's port if it is still allocated (idempotent).
    fn release_start_port(&mut self, instance_id: &str) {
        if let Some(port) = self
            .registry
            .get(instance_id)
            .and_then(|record| record.host_port())
        {
            self.ports.free(port);
        }
    }

    /// Apply a finished stop thread. The guard is written here (not in
    /// the thread) so "guard written" and "record says stopped" are
    /// established together. A confirmed stop on a record that already
    /// resolved (a late completion after the tick backstop reverted it)
    /// is still applied — the stop is idempotent and the VM is confirmed
    /// gone. A confirmed stop for a *replaced* record (a newer
    /// incarnation is in flight) is dropped: the old VM is dead, the new
    /// run is unrelated. A failed stop reverts the record to its
    /// pre-stop state (capacity and port kept) and emits `StopFailed`.
    fn apply_stop_resolution(&mut self, completion: Completion) -> Option<VmEvent> {
        let Completion::Stop {
            instance_id,
            incarnation,
            from: _from,
            wipe,
            restart,
            reason,
            instance,
            error,
        } = completion
        else {
            // The dispatch in `poll_completions` guarantees `Stop`.
            return None;
        };
        // Applicable when the record is this incarnation and not a fresh
        // start (a late stop for the old incarnation must never clobber
        // a new run).
        let applicable = self.registry.get(&instance_id).is_some_and(|record| {
            record.incarnation == incarnation && record.state != VmState::Starting
        });
        let detach = |instance: &Option<Arc<dyn VmInstance>>| {
            if let Some(instance) = instance {
                instance.detach();
            }
        };
        match error {
            Some(error) => {
                // Failed stop (unconfirmed termination, attach failure, or
                // a guard write failure below is handled in the Ok arm).
                if !applicable {
                    // Late failure for a replaced record: nothing to do
                    // (the VM may still be running — detach so the handle
                    // never re-stops a tracked VM).
                    detach(&instance);
                    return None;
                }
                self.revert_stopping(&instance_id);
                detach(&instance);
                let event = VmEvent::StopFailed {
                    instance_id: instance_id.clone(),
                    error: error.to_string(),
                };
                self.events.push(event.clone());
                Some(event)
            }
            None => {
                // Confirmed termination.
                if !applicable {
                    // Late success for a replaced record: the old VM is
                    // confirmed gone; just release the handle.
                    detach(&instance);
                    return None;
                }
                if restart {
                    // The restart owns the guard clear (a previous stop may
                    // have left a tombstone; a running pre-state has none).
                    if let Err(error) = self.guards.clear(&instance_id) {
                        // Fail-closed: a stale guard would block the fresh
                        // start — treat as a failed stop.
                        self.revert_stopping(&instance_id);
                        detach(&instance);
                        let event = VmEvent::StopFailed {
                            instance_id: instance_id.clone(),
                            error: format!("guard clear failed: {error}"),
                        };
                        self.events.push(event.clone());
                        return Some(event);
                    }
                } else {
                    // Write the tombstone (atomic, fsynced).
                    let guard = StopGuard {
                        instance_id: instance_id.clone(),
                        stopped_at: SystemTime::now(),
                        reason: if wipe {
                            StopGuardReason::Destroyed
                        } else {
                            StopGuardReason::Stopped
                        },
                    };
                    if let Err(error) = self.guards.write(&guard) {
                        // Fail-closed: without the tombstone a delayed start
                        // could race the stopped VM — treat as a failed stop.
                        self.revert_stopping(&instance_id);
                        detach(&instance);
                        let event = VmEvent::StopFailed {
                            instance_id: instance_id.clone(),
                            error: format!("guard write failed: {error}"),
                        };
                        self.events.push(event.clone());
                        return Some(event);
                    }
                }
                // The wipe happens only after the confirmed stop.
                if let Some(instance) = &instance
                    && wipe
                {
                    instance.cleanup_storage();
                }
                detach(&instance);
                let event = if wipe {
                    VmEvent::Destroyed {
                        instance_id: instance_id.clone(),
                        reason,
                    }
                } else {
                    VmEvent::Stopped {
                        instance_id: instance_id.clone(),
                        reason,
                    }
                };
                if let Some(record) = self.registry.get_mut(&instance_id) {
                    record.state = VmState::Stopped;
                    record.stopping = None;
                    record.stop_reason = Some(reason);
                    if wipe {
                        record.cleanup = CleanupState::Removed;
                    }
                    if let Some(port) = record.host_port() {
                        self.ports.free(port);
                    }
                }
                self.events.push(event.clone());
                // The restart chain: a fresh incarnation (the record was
                // `Stopped` for an instant; `start_pending` overwrites it
                // with `Starting` — the `Started` event is the ready
                // signal). A refused fresh start (capacity) leaves the VM
                // stopped and clean; the refusal event was already pushed
                // by `start_pending`.
                if restart {
                    let spec = self
                        .registry
                        .get(&instance_id)
                        .map(|record| record.spec.clone());
                    if let Some(spec) = spec {
                        let _ = self.start_pending(spec, incarnation + 1);
                    }
                }
                Some(event)
            }
        }
    }

    /// Revert a `Stopping` record to its pre-stop state (an unconfirmed
    /// stop or a lost stop thread): capacity and port stay reserved, no
    /// guard is written.
    fn revert_stopping(&mut self, instance_id: &str) {
        if let Some(record) = self.registry.get_mut(instance_id) {
            let from = record
                .stopping
                .map(|stopping| stopping.from)
                .unwrap_or(VmState::Running);
            record.state = from;
            record.stopping = None;
        }
    }

    /// Mark a running VM dead (liveness-confirmed). The record stays in the
    /// registry — kept reserved, counted toward capacity — until a restart
    /// or cleanup; the port slot is released (the dead VM no longer holds
    /// the OS port).
    fn mark_died(&mut self, instance_id: &str) -> VmEvent {
        if let Some(record) = self.registry.get_mut(instance_id) {
            record.state = VmState::Died;
            record.stop_reason = Some(StopReason::Died);
            if let Some(port) = record.host_port() {
                self.ports.free(port);
            }
        }
        VmEvent::Died {
            instance_id: instance_id.to_string(),
        }
    }

    /// A live liveness probe: re-attach by name, ping the agent, and detach
    /// the manager before drop. `None` = probe error (unknown).
    fn probe_alive(&self, spec: &VmSpec) -> Option<bool> {
        let instance = self.backend.attach(spec).ok()?;
        let alive = instance.try_connect_existing();
        instance.detach();
        Some(alive)
    }

    /// Capacity admission: per-VM caps and the aggregate host budget.
    /// Running and dead-but-uncleaned VMs count toward the budget; an
    /// unconfirmed stop keeps its reservation (the record stays `Running`).
    fn admit(&self, spec: &VmSpec) -> Result<()> {
        let budget = &self.config.capacity;
        let reserved: Vec<&VmRecord> = self
            .registry
            .values()
            .filter(|record| record.counts_toward_capacity())
            .collect();
        let refuse = |detail: &str| {
            Err(WorkerError::CapacityExceeded {
                instance_id: spec.instance_id.clone(),
                detail: detail.to_string(),
            })
        };
        if reserved.len() >= budget.max_vms {
            return refuse("VM count at the host ceiling");
        }
        if spec.resources.memory_mib > budget.max_memory_mib {
            return refuse("per-VM memory cap exceeded");
        }
        if spec.resources.cpus > budget.max_cpus {
            return refuse("per-VM CPU cap exceeded");
        }
        if spec.resources.storage_gib > budget.max_storage_gib {
            return refuse("per-VM storage cap exceeded");
        }
        let memory: u64 = reserved
            .iter()
            .fold(0, |sum, record| {
                sum.saturating_add(record.spec.resources.memory_mib as u64)
            });
        if memory + spec.resources.memory_mib as u64 > budget.total_memory_mib as u64 {
            return refuse("aggregate host memory budget exceeded");
        }
        let cpus: u64 = reserved
            .iter()
            .fold(0, |sum, record| {
                sum.saturating_add(record.spec.resources.cpus as u64)
            });
        if cpus + spec.resources.cpus as u64 > budget.total_cpus as u64 {
            return refuse("aggregate host CPU budget exceeded");
        }
        let storage: u64 = reserved
            .iter()
            .fold(0, |sum, record| sum.saturating_add(record.spec.resources.storage_gib));
        if storage + spec.resources.storage_gib > budget.total_storage_gib {
            return refuse("aggregate host storage budget exceeded");
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{ImageRef, ResourceSpec, ServiceSpec, VmSpec};
    use std::collections::HashMap;
    use std::path::PathBuf;
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicBool, Ordering};

    // ------------------------------------------------------------------
    // World-based fake: per-VM state shared across attach (the supervisor
    // re-attaches by name, so the fake must be name-keyed).
    // ------------------------------------------------------------------

    #[derive(Default)]
    struct WorldVm {
        running: bool,
        stop_fails: bool,
        stop_blocks: bool,
        /// `start()` sleeps this long (a hung boot/pull).
        start_hang_secs: u64,
        /// `stop()` sleeps this long (a stuck/lost stop thread).
        stop_hang_secs: u64,
    }

    type World = Arc<Mutex<HashMap<String, WorldVm>>>;
    type Calls = Arc<Mutex<Vec<String>>>;

    struct WorldFakeBackend {
        world: World,
        calls: Calls,
    }

    impl WorldFakeBackend {
        fn new() -> (Arc<Self>, World, Calls) {
            let world = Arc::new(Mutex::new(HashMap::new()));
            let calls = Arc::new(Mutex::new(Vec::new()));
            (
                Arc::new(Self {
                    world: Arc::clone(&world),
                    calls: Arc::clone(&calls),
                }),
                world,
                calls,
            )
        }
    }

    struct WorldFakeInstance {
        name: String,
        world: World,
        calls: Calls,
        detached: Arc<AtomicBool>,
    }

    struct WorldFakeClient {
        calls: Calls,
        name: String,
    }

    impl VmBackend for WorldFakeBackend {
        fn attach(&self, spec: &VmSpec) -> Result<Arc<dyn VmInstance>> {
            let mut world = self.world.lock().unwrap();
            world.entry(spec.instance_id.clone()).or_default();
            drop(world);
            self.calls
                .lock()
                .unwrap()
                .push(format!("attach:{}", spec.instance_id));
            Ok(Arc::new(WorldFakeInstance {
                name: spec.instance_id.clone(),
                world: Arc::clone(&self.world),
                calls: Arc::clone(&self.calls),
                detached: Arc::new(AtomicBool::new(false)),
            }))
        }

        fn enumerate_running(&self) -> Result<Vec<String>> {
            let world = self.world.lock().unwrap();
            let mut names: Vec<String> = world
                .iter()
                .filter(|(_, vm)| vm.running)
                .map(|(name, _)| name.clone())
                .collect();
            names.sort();
            Ok(names)
        }
    }

    use crate::config::ResolvedImage;
    use crate::lifecycle::{VmClient, VmInstance};
    use smolvm::agent::{PortMapping, VmResources};

    impl VmInstance for WorldFakeInstance {
        fn try_connect_existing(&self) -> bool {
            self.calls
                .lock()
                .unwrap()
                .push(format!("probe:{}", self.name));
            self.world
                .lock()
                .unwrap()
                .get(&self.name)
                .map(|vm| vm.running)
                .unwrap_or(false)
        }
        fn resources_match(&self, _resources: &VmResources) -> bool {
            true
        }
        fn mounts_match(&self) -> bool {
            true
        }
        fn ports_match(&self, _ports: &[PortMapping]) -> bool {
            true
        }
        fn start(
            &self,
            _resources: &VmResources,
            _ports: &[PortMapping],
            _image: &ResolvedImage,
        ) -> Result<()> {
            self.world
                .lock()
                .unwrap()
                .entry(self.name.clone())
                .or_default();
            self.calls
                .lock()
                .unwrap()
                .push(format!("start:{}", self.name));
            let hang = self
                .world
                .lock()
                .unwrap()
                .get(&self.name)
                .map(|vm| vm.start_hang_secs)
                .unwrap_or(0);
            if hang > 0 {
                std::thread::sleep(Duration::from_secs(hang));
            }
            self.world
                .lock()
                .unwrap()
                .get_mut(&self.name)
                .unwrap()
                .running = true;
            Ok(())
        }
        fn connect(&self) -> Result<Box<dyn VmClient>> {
            Ok(Box::new(WorldFakeClient {
                calls: Arc::clone(&self.calls),
                name: self.name.clone(),
            }))
        }
        fn stop(&self) -> Result<()> {
            self.calls
                .lock()
                .unwrap()
                .push(format!("stop:{}", self.name));
            let mut world = self.world.lock().unwrap();
            let vm = world.entry(self.name.clone()).or_default();
            if vm.stop_fails {
                return Err(WorkerError::SmolVm(smolvm::Error::agent(
                    "stop (fake)",
                    "simulated: process still alive after stop attempts",
                )));
            }
            let hang = vm.stop_hang_secs;
            drop(world);
            if hang > 0 {
                std::thread::sleep(Duration::from_secs(hang));
            }
            let mut world = self.world.lock().unwrap();
            let vm = world.entry(self.name.clone()).or_default();
            if !vm.stop_blocks {
                vm.running = false;
            }
            Ok(())
        }
        fn cleanup_storage(&self) {
            self.calls
                .lock()
                .unwrap()
                .push(format!("cleanup_storage:{}", self.name));
        }
        fn detach(&self) {
            self.calls
                .lock()
                .unwrap()
                .push(format!("detach:{}", self.name));
            self.detached.store(true, Ordering::SeqCst);
        }
        fn is_detached(&self) -> bool {
            self.detached.load(Ordering::SeqCst)
        }
    }

    impl VmClient for WorldFakeClient {
        fn ping(&mut self) -> Result<()> {
            self.calls
                .lock()
                .unwrap()
                .push(format!("ping:{}", self.name));
            Ok(())
        }
        fn pull(&mut self, _reference: &str) -> Result<()> {
            self.calls
                .lock()
                .unwrap()
                .push(format!("pull:{}", self.name));
            Ok(())
        }
        fn run(&mut self, _reference: &str, _persistent_overlay_id: &str) -> Result<()> {
            self.calls
                .lock()
                .unwrap()
                .push(format!("run:{}", self.name));
            Ok(())
        }
        fn prepare_overlay(
            &mut self,
            _image: &str,
            _workload_id: &str,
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

    fn temp_counter() -> u64 {
        TEMP_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    }


    fn make_spec(id: &str, assignment: &str) -> (VmSpec, PathBuf) {
        let dir = std::env::temp_dir().join(format!("ainigma-sup-rootfs-{}-{}", std::process::id(), temp_counter()));
        std::fs::create_dir_all(&dir).expect("create rootfs dir");
        let spec = VmSpec {
            instance_id: id.to_string(),
            assignment_id: assignment.to_string(),
            image: ImageRef::RootfsDir(dir.clone()),
            resources: ResourceSpec::default(),
            service: None,
            lifetime: Duration::from_secs(3600),
        };
        (spec, dir)
    }

    fn make_service_spec(id: &str, assignment: &str) -> (VmSpec, PathBuf) {
        let (mut spec, dir) = make_spec(id, assignment);
        spec.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: None, // the supervisor allocates it
        });
        (spec, dir)
    }

    fn make_supervisor(
        backend: Arc<WorldFakeBackend>,
        config: Option<SupervisorConfig>,
    ) -> (VmSupervisor, StopGuardStore) {
        let dir = std::env::temp_dir().join(format!("ainigma-sup-guards-{}-{}", std::process::id(), temp_counter()));
        let guards = StopGuardStore::new(dir);
        make_supervisor_with_guards_config(backend, guards, config)
    }

    fn make_supervisor_with_guards(
        backend: Arc<WorldFakeBackend>,
        guards: StopGuardStore,
    ) -> (VmSupervisor, StopGuardStore) {
        make_supervisor_with_guards_config(backend, guards, None)
    }

    fn make_supervisor_with_guards_config(
        backend: Arc<WorldFakeBackend>,
        guards: StopGuardStore,
        config: Option<SupervisorConfig>,
    ) -> (VmSupervisor, StopGuardStore) {
        let config = config.unwrap_or(SupervisorConfig {
            inactivity_timeout: Duration::from_secs(3600),
            provisioning_timeout: Duration::from_millis(500),
            stop_policy: StopPolicy {
                confirm_timeout: Duration::from_millis(300),
                poll_interval: Duration::from_millis(20),
            },
            capacity: CapacityBudget::default(),
        });
        let supervisor = VmSupervisor::new(backend, guards.clone(), config)
            .expect("a valid config");
        (supervisor, guards)
    }

    /// Start and wait for the provisioning thread to resolve (test
    /// convenience; the worker loop calls `poll_completions`). A
    /// reconnect (existing running VM) returns immediately.
    fn start_and_wait(supervisor: &mut VmSupervisor, spec: VmSpec) -> VmInfo {
        let info = supervisor.start(spec).expect("start accepted");
        let id = info.record.instance_id().to_string();
        if info.record.state == VmState::Starting {
            wait_until_resolved(supervisor, &id);
        }
        supervisor.info(&id).expect("record exists")
    }

    /// Restart and wait for the fresh incarnation to resolve (the stop
    /// phase `Stopping` → the start phase `Starting` → `Running`).
    fn restart_and_wait(supervisor: &mut VmSupervisor, instance_id: &str) -> VmInfo {
        supervisor.restart(instance_id).expect("restart accepted");
        wait_until_resolved(supervisor, instance_id)
    }

    /// Stop and wait for the confirmed stop to resolve.
    fn stop_and_wait(supervisor: &mut VmSupervisor, instance_id: &str) {
        supervisor.stop(instance_id).expect("stop accepted");
        wait_until_resolved(supervisor, instance_id);
    }

    /// Destroy and wait for the confirmed destroy to resolve.
    fn destroy_and_wait(supervisor: &mut VmSupervisor, instance_id: &str) {
        supervisor.destroy(instance_id).expect("destroy accepted");
        wait_until_resolved(supervisor, instance_id);
    }

    fn wait_until_resolved(supervisor: &mut VmSupervisor, instance_id: &str) -> VmInfo {
        for _ in 0..1000 {
            supervisor.poll_completions();
            let state = supervisor
                .list()
                .into_iter()
                .find(|record| record.instance_id() == instance_id)
                .expect("record exists")
                .state;
            if state != VmState::Starting && state != VmState::Stopping {
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        supervisor.info(instance_id).expect("record exists")
    }

    // ------------------------------------------------------------------
    // 3.3 — control
    // ------------------------------------------------------------------

    #[test]
    fn start_registers_running_and_allocates_port() {
        let (backend, _world, calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_service_spec("vm-port", "assign-a");

        let info = start_and_wait(&mut supervisor, spec);
        assert!(info.alive);
        assert_eq!(info.record.state, VmState::Running);
        let port = info.record.host_port().expect("a service spec gets a port");
        assert!(
            crate::config::is_in_port_range(port),
            "port {port} in the reserved range"
        );
        assert!(calls.lock().unwrap().contains(&"start:vm-port".to_string()));
        assert!(supervisor.drain_events().contains(&VmEvent::Started {
            instance_id: "vm-port".to_string(),
            incarnation: 1
        }));
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn start_is_non_blocking_and_resolves_via_poll() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-nb", "assign-a");

        // The start returns immediately with `Starting` — the worker can
        // process other work while the provisioning thread runs.
        let info = supervisor.start(spec).expect("start accepted");
        assert_eq!(info.record.state, VmState::Starting);
        assert!(!info.alive, "not alive yet");
        let running = world
            .lock()
            .unwrap()
            .get("vm-nb")
            .map(|vm| vm.running)
            .unwrap_or(false);
        assert!(!running, "the provisioning thread has not finished yet");

        // A start of another VM while the first is in flight (the point
        // of the design).
        let (spec2, dir2) = make_spec("vm-nb2", "assign-a");
        let info2 = supervisor.start(spec2).expect("second start accepted");
        assert_eq!(info2.record.state, VmState::Starting);

        // Both resolve via the completion poll.
        for _ in 0..1000 {
            supervisor.poll_completions();
            let states: Vec<VmState> = supervisor
                .list()
                .into_iter()
                .map(|record| record.state)
                .collect();
            if !states.contains(&VmState::Starting) {
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        let events = supervisor.drain_events();
        assert!(
            events.contains(&VmEvent::Started {
                instance_id: "vm-nb".to_string(),
                incarnation: 1
            }) && events.contains(&VmEvent::Started {
                instance_id: "vm-nb2".to_string(),
                incarnation: 1
            }),
            "both starts resolved: {events:?}"
        );
        let world = world.lock().unwrap();
        assert!(
            world.get("vm-nb").map(|vm| vm.running).unwrap_or(false)
                && world.get("vm-nb2").map(|vm| vm.running).unwrap_or(false)
        );
        drop(world);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(&dir2).ok();
    }

    #[test]
    fn start_is_idempotent_reconnect_never_a_second_vm() {
        let (backend, _world, calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-idem", "assign-a");

        start_and_wait(&mut supervisor, spec.clone());
        start_and_wait(&mut supervisor, spec);
        let starts = calls
            .lock()
            .unwrap()
            .iter()
            .filter(|call| call.as_str() == "start:vm-idem")
            .count();
        assert_eq!(starts, 1, "exactly one VM started");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn start_refuses_a_non_running_record() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-refuse", "assign-a");

        start_and_wait(&mut supervisor, spec.clone());
        stop_and_wait(&mut supervisor, "vm-refuse");
        let error = supervisor
            .start(spec)
            .expect_err("a stopped VM refuses a plain start");
        assert!(
            matches!(error, WorkerError::VmUnavailable { .. }),
            "{error}"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn start_blocked_in_process_and_orphaned_guard_cleared_across_restart() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend.clone(), None);
        let (spec, dir) = make_spec("vm-guard", "assign-a");

        start_and_wait(&mut supervisor, spec.clone());
        stop_and_wait(&mut supervisor, "vm-guard");
        assert!(guards.load("vm-guard").unwrap().is_some(), "guard written");
        // In-process, the registry check blocks first with the more
        // actionable "use restart".
        let error = supervisor
            .start(spec.clone())
            .expect_err("a stopped VM refuses a plain start");
        assert!(
            matches!(error, WorkerError::VmUnavailable { .. }),
            "{error}"
        );

        // Across a supervisor restart (empty registry, same guard store),
        // the guard is orphaned: its protection window ended with the old
        // process, so the start clears it and proceeds as a fresh run.
        let (mut restarted, _guards2) =
            make_supervisor_with_guards(backend.clone(), guards.clone());
        let info = start_and_wait(&mut restarted, spec);
        assert_eq!(
            info.record.state,
            VmState::Running,
            "the fresh VM is running"
        );
        assert_eq!(info.record.incarnation, 1, "a fresh incarnation");
        assert!(
            guards.load("vm-guard").unwrap().is_none(),
            "the orphaned guard is cleared"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn start_rejects_empty_ids() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (mut spec, dir) = make_spec("vm-empty", "assign-a");
        spec.instance_id = String::new();
        let error = supervisor
            .start(spec)
            .expect_err("an empty instance id is rejected");
        assert!(matches!(error, WorkerError::InvalidSpec(_)), "{error}");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn hung_start_fails_at_the_provisioning_timeout() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (mut spec, dir) = make_service_spec("vm-hang", "assign-a");
        spec.service.as_mut().unwrap().host_port = Some(40070);

        // Simulate a hung boot: the fake start sleeps past the 500 ms timeout.
        world
            .lock()
            .unwrap()
            .entry("vm-hang".to_string())
            .or_insert_with(WorldVm::default)
            .start_hang_secs = 2;

        // Non-blocking: the start is accepted and returns `Starting`.
        let info = supervisor.start(spec.clone()).expect("start accepted");
        assert_eq!(info.record.state, VmState::Starting);

        // Before the timeout: still Starting.
        assert!(supervisor.tick().is_empty(), "no backstop before the timeout");

        // Past the provisioning timeout: the tick backstop fails the start
        // (the port stays allocated — a late completion may still arrive).
        std::thread::sleep(Duration::from_millis(700));
        let events = supervisor.tick();
        assert!(
            events.iter().any(|event| matches!(
                event,
                VmEvent::Failed { instance_id, .. } if instance_id == "vm-hang"
            )),
            "the backstop fails the hung start: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-hang")
            .unwrap();
        assert_eq!(record.state, VmState::Failed, "record is Failed");

        // The hung thread eventually completes (late completion): its VM is
        // stopped, not adopted.
        std::thread::sleep(Duration::from_millis(2500));
        supervisor.poll_completions();
        assert!(
            !world.lock().unwrap().get("vm-hang").unwrap().running,
            "the late start's VM is stopped"
        );

        // One more provisioning timeout: the port is released — a new start
        // on the same explicit port is admitted.
        std::thread::sleep(Duration::from_millis(700));
        supervisor.tick();
        let (mut spec2, dir2) = make_service_spec("vm-hang2", "assign-a");
        spec2.service.as_mut().unwrap().host_port = Some(40070);
        start_and_wait(&mut supervisor, spec2);
        std::fs::remove_dir_all(&dir).ok();
        std::fs::remove_dir_all(&dir2).ok();
    }

    #[test]
    fn start_refused_at_the_capacity_ceiling() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let config = SupervisorConfig {
            capacity: CapacityBudget {
                max_vms: 1,
                ..CapacityBudget::default()
            },
            ..SupervisorConfig::default()
        };
        let (mut supervisor, _guards) = make_supervisor(backend, Some(config));
        let (spec_a, dir_a) = make_spec("vm-cap-a", "assign-a");
        let (spec_b, dir_b) = make_spec("vm-cap-b", "assign-a");

        start_and_wait(&mut supervisor, spec_a);
        let error = supervisor
            .start(spec_b)
            .expect_err("the second VM is refused");
        assert!(
            matches!(error, WorkerError::CapacityExceeded { .. }),
            "{error}"
        );
        assert!(
            supervisor
                .drain_events()
                .contains(&VmEvent::CapacityRefused {
                    instance_id: "vm-cap-b".to_string()
                }),
            "a capacity-refused event is emitted"
        );
        std::fs::remove_dir_all(&dir_a).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }

    #[test]
    fn start_refused_when_the_aggregate_memory_budget_is_exhausted() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let config = SupervisorConfig {
            capacity: CapacityBudget {
                max_memory_mib: 512, // one 512 MiB VM fits the per-VM cap
                total_memory_mib: 600, // ...but two do not fit the host total
                ..CapacityBudget::default()
            },
            ..SupervisorConfig::default()
        };
        let (mut supervisor, _guards) = make_supervisor(backend, Some(config));
        let (spec_a, dir_a) = make_spec("vm-mem-a", "assign-a");
        let (spec_b, dir_b) = make_spec("vm-mem-b", "assign-a");

        start_and_wait(&mut supervisor, spec_a);
        let error = supervisor
            .start(spec_b)
            .expect_err("the second VM is refused");
        assert!(
            matches!(error, WorkerError::CapacityExceeded { .. }),
            "{error}"
        );
        std::fs::remove_dir_all(&dir_a).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }

    #[test]
    fn stop_confirms_writes_guard_and_releases_port() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend, None);
        let (spec, dir) = make_service_spec("vm-stop", "assign-a");

        let info = start_and_wait(&mut supervisor, spec);
        let port = info.record.host_port().expect("a service spec gets a port");
        stop_and_wait(&mut supervisor, "vm-stop");

        assert!(
            !world.lock().unwrap().get("vm-stop").unwrap().running,
            "VM is gone"
        );
        assert!(guards.load("vm-stop").unwrap().is_some(), "guard written");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-stop")
            .unwrap();
        assert_eq!(record.state, VmState::Stopped);
        assert_eq!(record.stop_reason, Some(StopReason::Stopped));
        assert!(
            !record.counts_toward_capacity(),
            "a stopped VM releases capacity"
        );
        assert_eq!(
            supervisor
                .list()
                .into_iter()
                .find(|record| record.instance_id() == "vm-stop")
                .unwrap()
                .host_port(),
            Some(port),
            "the record keeps its port for re-attach; the slot is released"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn stop_unconfirmed_keeps_the_resource_reserved() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-uc", "assign-a");

        start_and_wait(&mut supervisor, spec);
        world.lock().unwrap().get_mut("vm-uc").unwrap().stop_blocks = true;

        // Non-blocking: the stop is accepted; the thread's confirmation
        // times out and the record reverts to `Running` (`StopFailed`).
        supervisor.stop("vm-uc").expect("stop accepted");
        wait_until_resolved(&mut supervisor, "vm-uc");
        let events = supervisor.drain_events();
        assert!(
            events.iter().any(|event| matches!(
                event,
                VmEvent::StopFailed { instance_id, .. } if instance_id == "vm-uc"
            )),
            "StopFailed emitted: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-uc")
            .unwrap();
        assert_eq!(record.state, VmState::Running, "reverted, stays reserved");
        assert!(
            record.counts_toward_capacity(),
            "still counted toward capacity"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn stop_refuses_other_ops_while_stopping() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-stop-busy", "assign-a");

        start_and_wait(&mut supervisor, spec.clone());
        supervisor.stop("vm-stop-busy").expect("stop accepted");
        // While the stop is in flight (`Stopping`): a second stop, a
        // plain start, and a restart are all refused.
        let error = supervisor
            .stop("vm-stop-busy")
            .expect_err("a double stop is refused");
        assert!(
            matches!(error, WorkerError::VmUnavailable { .. }),
            "{error}"
        );
        let error = supervisor
            .start(spec.clone())
            .expect_err("a start on a stopping VM is refused");
        assert!(
            matches!(error, WorkerError::VmUnavailable { .. }),
            "{error}"
        );
        let error = supervisor
            .restart("vm-stop-busy")
            .expect_err("a restart on a stopping VM is refused");
        assert!(
            matches!(error, WorkerError::VmUnavailable { .. }),
            "{error}"
        );
        // Wait for the in-flight stop to resolve (no re-issue).
        wait_until_resolved(&mut supervisor, "vm-stop-busy");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn stop_refuses_a_stopped_record() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-stop-done", "assign-a");

        start_and_wait(&mut supervisor, spec);
        stop_and_wait(&mut supervisor, "vm-stop-done");
        let error = supervisor
            .stop("vm-stop-done")
            .expect_err("a stopped VM has nothing to stop");
        assert!(
            matches!(error, WorkerError::VmUnavailable { .. }),
            "{error}"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn stop_on_a_died_record_confirms_absence_and_releases() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-died-stop", "assign-a");

        start_and_wait(&mut supervisor, spec);
        // The VM dies out-of-band; tick marks it `Died` (reserved).
        world
            .lock()
            .unwrap()
            .get_mut("vm-died-stop")
            .unwrap()
            .running = false;
        supervisor.tick();
        // The cleanup path: a dead VM can be stopped (absence
        // confirmation + guard + release) without a restart.
        stop_and_wait(&mut supervisor, "vm-died-stop");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-died-stop")
            .unwrap();
        assert_eq!(record.state, VmState::Stopped);
        assert!(!record.counts_toward_capacity(), "the reservation is released");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn stop_backstop_reverts_a_lost_stop_thread_and_a_late_stop_completes() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-stop-lost", "assign-a");

        start_and_wait(&mut supervisor, spec);
        // Simulate a lost stop thread: the fake stop hangs past the
        // backstop deadline (2 x the 500 ms confirmation timeout).
        world
            .lock()
            .unwrap()
            .get_mut("vm-stop-lost")
            .unwrap()
            .stop_hang_secs = 2;

        supervisor.stop("vm-stop-lost").expect("stop accepted");
        // Before the deadline: still Stopping.
        assert!(
            supervisor.tick().is_empty(),
            "no backstop before the deadline"
        );
        std::thread::sleep(Duration::from_millis(1100));
        let events = supervisor.tick();
        assert!(
            events.iter().any(|event| matches!(
                event,
                VmEvent::StopFailed { instance_id, .. } if instance_id == "vm-stop-lost"
            )),
            "the backstop reverts the stuck stop: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-stop-lost")
            .unwrap();
        assert_eq!(record.state, VmState::Running, "reverted to the pre-stop state");
        assert!(record.counts_toward_capacity(), "still reserved");

        // The (slow) stop thread eventually completes: a confirmed stop
        // is idempotent — the late completion completes the stop
        // (guard + `Stopped`).
        std::thread::sleep(Duration::from_millis(1500));
        supervisor.poll_completions();
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-stop-lost")
            .unwrap();
        assert_eq!(record.state, VmState::Stopped, "the late stop completes");
        assert!(
            guards.load("vm-stop-lost").unwrap().is_some(),
            "guard written by the late stop"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn restart_from_a_stopped_record_starts_a_fresh_incarnation() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-restart-stopped", "assign-a");

        start_and_wait(&mut supervisor, spec);
        stop_and_wait(&mut supervisor, "vm-restart-stopped");
        // A restart from a known-gone record skips the stop phase's
        // kill/confirm and goes straight to the fresh incarnation.
        restart_and_wait(&mut supervisor, "vm-restart-stopped");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-restart-stopped")
            .unwrap();
        assert_eq!(record.state, VmState::Running);
        assert_eq!(record.incarnation, 2, "a fresh incarnation");
        assert!(
            world.lock().unwrap().get("vm-restart-stopped").unwrap().running,
            "the new VM is running"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn destroy_wipes_storage_after_the_confirmed_stop() {
        let (backend, _world, calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-destroy", "assign-a");

        start_and_wait(&mut supervisor, spec);
        destroy_and_wait(&mut supervisor, "vm-destroy");

        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-destroy")
            .unwrap();
        assert_eq!(record.state, VmState::Stopped);
        assert_eq!(record.cleanup, CleanupState::Removed, "storage wiped");
        assert!(
            calls
                .lock()
                .unwrap()
                .contains(&"cleanup_storage:vm-destroy".to_string()),
            "the storage wipe happened"
        );
        let guard = guards.load("vm-destroy").unwrap().unwrap();
        assert_eq!(guard.reason, StopGuardReason::Destroyed);
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn restart_cleans_and_starts_a_fresh_incarnation() {
        let (backend, world, calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-restart", "assign-a");

        start_and_wait(&mut supervisor, spec.clone());
        stop_and_wait(&mut supervisor, "vm-restart");
        assert!(
            guards.load("vm-restart").unwrap().is_some(),
            "guard present"
        );

        restart_and_wait(&mut supervisor, "vm-restart");

        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-restart")
            .unwrap();
        assert_eq!(record.state, VmState::Running);
        assert_eq!(record.incarnation, 2, "a fresh incarnation");
        assert!(
            guards.load("vm-restart").unwrap().is_none(),
            "the restart cleared the guard"
        );
        assert!(
            world.lock().unwrap().get("vm-restart").unwrap().running,
            "the new VM is running"
        );
        let starts = calls
            .lock()
            .unwrap()
            .iter()
            .filter(|call| call.as_str() == "start:vm-restart")
            .count();
        assert_eq!(starts, 2, "one start per incarnation");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn restart_from_running_stops_first() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-restart-run", "assign-a");

        start_and_wait(&mut supervisor, spec);
        restart_and_wait(&mut supervisor, "vm-restart-run");

        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-restart-run")
            .unwrap();
        assert_eq!(record.state, VmState::Running);
        assert_eq!(record.incarnation, 2);
        assert!(world.lock().unwrap().get("vm-restart-run").unwrap().running);
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn note_activity_refreshes_the_inactivity_bound() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-activity", "assign-a");

        start_and_wait(&mut supervisor, spec);
        let created = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-activity")
            .unwrap()
            .created_at;
        std::thread::sleep(Duration::from_millis(30));
        supervisor
            .note_activity("vm-activity")
            .expect("note activity");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-activity")
            .unwrap();
        assert!(
            record.last_activity > created,
            "last_activity was refreshed"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn note_activity_refuses_a_non_running_vm() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-activity2", "assign-a");

        start_and_wait(&mut supervisor, spec);
        stop_and_wait(&mut supervisor, "vm-activity2");
        let error = supervisor
            .note_activity("vm-activity2")
            .expect_err("a stopped VM refuses note_activity");
        assert!(
            matches!(error, WorkerError::VmUnavailable { .. }),
            "{error}"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    // ------------------------------------------------------------------
    // 3.4 — tick()
    // ------------------------------------------------------------------

    #[test]
    fn tick_marks_a_dead_vm_died_and_keeps_it_reserved() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-died", "assign-a");

        start_and_wait(&mut supervisor, spec);
        // Simulate a VMM crash.
        world.lock().unwrap().get_mut("vm-died").unwrap().running = false;

        let events = supervisor.tick();
        assert!(
            events.contains(&VmEvent::Died {
                instance_id: "vm-died".to_string()
            }),
            "a Died event is emitted: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-died")
            .unwrap();
        assert_eq!(record.state, VmState::Died);
        assert_eq!(record.stop_reason, Some(StopReason::Died));
        assert!(record.counts_toward_capacity(), "a dead VM stays reserved");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn tick_destroys_a_lifetime_expired_vm() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (mut spec, dir) = make_spec("vm-lifetime", "assign-a");
        spec.lifetime = Duration::from_secs(1); // the minimum the spec allows

        start_and_wait(&mut supervisor, spec);
        std::thread::sleep(Duration::from_millis(1100));

        // Tick issues the destroy as a background stop op.
        supervisor.tick();
        wait_until_resolved(&mut supervisor, "vm-lifetime");
        let events = supervisor.drain_events();
        assert!(
            events.iter().any(|event| matches!(
                event,
                VmEvent::Destroyed {
                    reason: StopReason::LifetimeExpired,
                    ..
                }
            )),
            "a lifetime-expired destroy is emitted: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-lifetime")
            .unwrap();
        assert_eq!(record.state, VmState::Stopped);
        assert_eq!(
            record.cleanup,
            CleanupState::Removed,
            "tick cleans (destroys)"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn tick_destroys_an_inactive_vm() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let config = SupervisorConfig {
            inactivity_timeout: Duration::from_millis(300),
            ..SupervisorConfig::default()
        };
        let (mut supervisor, _guards) = make_supervisor(backend, Some(config));
        let (spec, dir) = make_spec("vm-inactive", "assign-a");

        start_and_wait(&mut supervisor, spec);
        std::thread::sleep(Duration::from_millis(400));

        // Tick issues the destroy as a background stop op.
        supervisor.tick();
        wait_until_resolved(&mut supervisor, "vm-inactive");
        let events = supervisor.drain_events();
        assert!(
            events.iter().any(|event| matches!(
                event,
                VmEvent::Destroyed {
                    reason: StopReason::Inactive,
                    ..
                }
            )),
            "an inactivity destroy is emitted: {events:?}"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn tick_leaves_healthy_vms_untouched() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-healthy", "assign-a");

        start_and_wait(&mut supervisor, spec);
        let events = supervisor.tick();
        assert!(events.is_empty(), "no events for a healthy VM: {events:?}");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-healthy")
            .unwrap();
        assert_eq!(record.state, VmState::Running);
        std::fs::remove_dir_all(&dir).ok();
    }

    // ------------------------------------------------------------------
    // 3.5 — recover() + shutdown_all()
    // ------------------------------------------------------------------

    #[test]
    fn recover_quarantines_orphans_and_confirms_gone() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec_a, dir_a) = make_spec("vm-recover-a", "assign-a");
        let (spec_b, dir_b) = make_spec("vm-recover-b", "assign-a");

        start_and_wait(&mut supervisor, spec_a);
        start_and_wait(&mut supervisor, spec_b);
        // A stays running; B dies; an orphan runs outside the registry.
        world
            .lock()
            .unwrap()
            .get_mut("vm-recover-b")
            .unwrap()
            .running = false;
        world.lock().unwrap().insert(
            "orphan-vm".to_string(),
            WorldVm {
                running: true,
                ..WorldVm::default()
            },
        );

        let report = supervisor.recover().expect("recover");
        assert!(
            report.readopted.contains(&"vm-recover-a".to_string()),
            "A re-adopted"
        );
        assert!(
            report.confirmed_gone.contains(&"vm-recover-b".to_string()),
            "B confirmed gone"
        );
        assert!(
            report.quarantined.contains(&"orphan-vm".to_string()),
            "the orphan is quarantined"
        );
        // The orphan is left untouched.
        assert!(
            world.lock().unwrap().get("orphan-vm").unwrap().running,
            "the orphan is left running"
        );
        let record_b = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-recover-b")
            .unwrap();
        assert_eq!(record_b.state, VmState::Died, "B is marked dead");
        std::fs::remove_dir_all(&dir_a).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }

    #[test]
    fn recover_skips_in_flight_starts() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-recover-starting", "assign-a");

        // A start in flight: the record is `Starting` and the provisioning
        // thread owns it — recover must not touch it.
        supervisor.start(spec).expect("start accepted");
        let report = supervisor.recover().expect("recover");
        assert!(report.readopted.is_empty(), "no re-adopt: {report:?}");
        assert!(report.quarantined.is_empty(), "no quarantine: {report:?}");
        assert!(report.confirmed_gone.is_empty(), "no confirm-gone: {report:?}");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-recover-starting")
            .unwrap();
        assert_eq!(record.state, VmState::Starting, "in flight, untouched");
        // The in-flight start still resolves normally afterwards.
        for _ in 0..1000 {
            supervisor.poll_completions();
            let state = supervisor
                .list()
                .into_iter()
                .find(|record| record.instance_id() == "vm-recover-starting")
                .unwrap()
                .state;
            if state != VmState::Starting {
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-recover-starting")
            .unwrap();
        assert_eq!(record.state, VmState::Running, "resolved normally");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn shutdown_all_stops_every_running_vm() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend, None);
        let (spec_a, dir_a) = make_spec("vm-shutdown-a", "assign-a");
        let (spec_b, dir_b) = make_spec("vm-shutdown-b", "assign-b");

        start_and_wait(&mut supervisor, spec_a);
        start_and_wait(&mut supervisor, spec_b);

        supervisor.shutdown_all();
        wait_until_resolved(&mut supervisor, "vm-shutdown-a");
        wait_until_resolved(&mut supervisor, "vm-shutdown-b");
        let events = supervisor.drain_events();
        assert_eq!(
            events
                .iter()
                .filter(|event| matches!(event, VmEvent::Stopped { .. }))
                .count(),
            2,
            "one Stopped event per VM: {events:?}"
        );
        assert!(
            !world.lock().unwrap().get("vm-shutdown-a").unwrap().running,
            "A is stopped"
        );
        assert!(
            !world.lock().unwrap().get("vm-shutdown-b").unwrap().running,
            "B is stopped"
        );
        assert!(
            guards.load("vm-shutdown-a").unwrap().is_some(),
            "A's guard written"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-shutdown-a")
            .unwrap();
        assert_eq!(record.cleanup, CleanupState::Intact, "storage kept");
        std::fs::remove_dir_all(&dir_a).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }

    // ------------------------------------------------------------------
    // terminate_assignment
    // ------------------------------------------------------------------

    #[test]
    fn terminate_assignment_destroys_only_its_vms() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec_a1, dir_a1) = make_spec("vm-term-a1", "assign-a");
        let (spec_a2, dir_a2) = make_spec("vm-term-a2", "assign-a");
        let (spec_b, dir_b) = make_spec("vm-term-b", "assign-b");

        start_and_wait(&mut supervisor, spec_a1);
        start_and_wait(&mut supervisor, spec_a2);
        start_and_wait(&mut supervisor, spec_b);

        supervisor.terminate_assignment("assign-a");
        wait_until_resolved(&mut supervisor, "vm-term-a1");
        wait_until_resolved(&mut supervisor, "vm-term-a2");
        let events = supervisor.drain_events();
        assert_eq!(
            events
                .iter()
                .filter(|event| matches!(event, VmEvent::Destroyed { .. }))
                .count(),
            2,
            "only assign-a's VMs: {events:?}"
        );
        assert!(!world.lock().unwrap().get("vm-term-a1").unwrap().running);
        assert!(!world.lock().unwrap().get("vm-term-a2").unwrap().running);
        assert!(
            world.lock().unwrap().get("vm-term-b").unwrap().running,
            "assign-b is untouched"
        );
        let record_b = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-term-b")
            .unwrap();
        assert_eq!(record_b.state, VmState::Running);
        std::fs::remove_dir_all(&dir_a1).ok();
        std::fs::remove_dir_all(&dir_a2).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }

    // ------------------------------------------------------------------
    // reads
    // ------------------------------------------------------------------

    #[test]
    fn info_reports_the_live_state() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-info", "assign-a");

        start_and_wait(&mut supervisor, spec);
        assert!(
            supervisor.info("vm-info").unwrap().alive,
            "alive while running"
        );
        world.lock().unwrap().get_mut("vm-info").unwrap().running = false;
        assert!(
            !supervisor.info("vm-info").unwrap().alive,
            "not alive after a crash"
        );
        assert!(
            supervisor.info("vm-missing").is_none(),
            "unknown id -> None"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn list_and_list_by_assignment() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec_a1, dir_a1) = make_spec("vm-list-a1", "assign-a");
        let (spec_b, dir_b) = make_spec("vm-list-b", "assign-b");

        start_and_wait(&mut supervisor, spec_a1);
        start_and_wait(&mut supervisor, spec_b);

        assert_eq!(supervisor.list().len(), 2);
        let list_a = supervisor.list_by_assignment("assign-a");
        assert_eq!(list_a.len(), 1);
        assert_eq!(list_a[0].instance_id(), "vm-list-a1");
        assert!(supervisor.list_by_assignment("assign-missing").is_empty());
        std::fs::remove_dir_all(&dir_a1).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }

    #[test]
    fn capacity_budget_rejects_a_cap_above_the_total() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let dir = std::env::temp_dir().join(format!("ainigma-sup-guards-bad-{}-{}", std::process::id(), temp_counter()));
        let guards = StopGuardStore::new(dir);
        let config = SupervisorConfig {
            capacity: CapacityBudget {
                max_memory_mib: 8192,
                total_memory_mib: 1024, // below the per-VM cap
                ..CapacityBudget::default()
            },
            ..SupervisorConfig::default()
        };
        match VmSupervisor::new(backend, guards, config) {
            Err(error) => {
                assert!(
                    matches!(error, WorkerError::InvalidSpec(_)),
                    "{error}"
                );
            }
            Ok(_) => panic!("an invalid budget must be rejected at construction"),
        }
    }

    #[test]
    fn destroy_releases_a_died_vm() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-died-destroy", "assign-a");

        start_and_wait(&mut supervisor, spec);
        world
            .lock()
            .unwrap()
            .get_mut("vm-died-destroy")
            .unwrap()
            .running = false;
        supervisor.tick();
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-died-destroy")
            .unwrap();
        assert_eq!(record.state, VmState::Died);
        assert!(record.counts_toward_capacity(), "a died VM stays reserved");

        // The cleanup path: a dead VM can be destroyed (no restart needed).
        destroy_and_wait(&mut supervisor, "vm-died-destroy");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-died-destroy")
            .unwrap();
        assert_eq!(record.state, VmState::Stopped);
        assert_eq!(record.cleanup, CleanupState::Removed);
        assert!(!record.counts_toward_capacity(), "the reservation is released");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn shutdown_all_stops_died_vms_too() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-died-shutdown", "assign-a");

        start_and_wait(&mut supervisor, spec);
        world
            .lock()
            .unwrap()
            .get_mut("vm-died-shutdown")
            .unwrap()
            .running = false;
        supervisor.tick();
        supervisor.shutdown_all();
        wait_until_resolved(&mut supervisor, "vm-died-shutdown");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-died-shutdown")
            .unwrap();
        assert_eq!(record.state, VmState::Stopped);
        assert!(!record.counts_toward_capacity(), "the reservation is released");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn recover_reatopt_reclaims_the_released_port() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (mut spec_a, dir_a) = make_service_spec("vm-reatopt-a", "assign-a");
        spec_a.service.as_mut().unwrap().host_port = Some(40050);
        let (mut spec_b, dir_b) = make_service_spec("vm-reatopt-b", "assign-a");
        spec_b.service.as_mut().unwrap().host_port = Some(40051);

        start_and_wait(&mut supervisor, spec_a);
        stop_and_wait(&mut supervisor, "vm-reatopt-a");
        // An out-of-band start (the guard was cleared out-of-band).
        world
            .lock()
            .unwrap()
            .get_mut("vm-reatopt-a")
            .unwrap()
            .running = true;

        supervisor.recover().expect("recover");
        // The re-adopted VM's port is allocated again: a new VM cannot
        // claim it.
        start_and_wait(&mut supervisor, spec_b);
        let (mut spec_c, dir_c) = make_service_spec("vm-reatopt-c", "assign-a");
        spec_c.service.as_mut().unwrap().host_port = Some(40050);
        let error = supervisor
            .start(spec_c)
            .expect_err("the re-claimed port is not allocatable");
        assert!(matches!(error, WorkerError::CapacityExceeded { .. }), "{error}");
        std::fs::remove_dir_all(&dir_a).ok();
        std::fs::remove_dir_all(&dir_b).ok();
        std::fs::remove_dir_all(&dir_c).ok();
    }

    #[test]
    fn recover_reatopt_conflict_stops_the_intruder() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend, None);
        let (mut spec_a, dir_a) = make_service_spec("vm-conflict-a", "assign-a");
        spec_a.service.as_mut().unwrap().host_port = Some(40060);
        let (mut spec_b, dir_b) = make_service_spec("vm-conflict-b", "assign-a");
        spec_b.service.as_mut().unwrap().host_port = Some(40060);

        start_and_wait(&mut supervisor, spec_a);
        stop_and_wait(&mut supervisor, "vm-conflict-a");
        start_and_wait(&mut supervisor, spec_b);
        // An out-of-band start of A now conflicts with B's port.
        world
            .lock()
            .unwrap()
            .get_mut("vm-conflict-a")
            .unwrap()
            .running = true;

        supervisor.recover().expect("recover");
        // The intruder's stop is a background op: wait for it.
        wait_until_resolved(&mut supervisor, "vm-conflict-a");
        let record_a = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-conflict-a")
            .unwrap();
        assert_eq!(
            record_a.state,
            VmState::Stopped,
            "the conflicting out-of-band VM is stopped"
        );
        assert!(
            guards.load("vm-conflict-a").unwrap().is_some(),
            "the stop guard is written"
        );
        assert!(
            !world.lock().unwrap().get("vm-conflict-a").unwrap().running,
            "the intruder is actually stopped"
        );
        let record_b = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-conflict-b")
            .unwrap();
        assert_eq!(record_b.state, VmState::Running, "B is untouched");
        std::fs::remove_dir_all(&dir_a).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }
}
