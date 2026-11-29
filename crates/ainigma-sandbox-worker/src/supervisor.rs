//! The fleet manager: many named microVMs under one supervisor.
//!
//! The registry (records) is the source of truth for state. sandbox handles are
//! transient: `start` detaches the sandbox so it outlives the handle; `stop` /
//! `destroy` / liveness probes re-attach by name. A re-attached manager is
//! always `detach()`ed before drop so no runtime handle can apply implicit
//! cleanup to a sandbox owned by the durable registry.
//!
//! Guarantees (per the plan):
//! - **Idempotent start:** an existing running sandbox is reconnected, never a
//!   second sandbox; a stop guard blocks (fail-closed); the capacity budget
//!   admits.
//! - **Non-blocking start:** `start` returns immediately with `Starting`;
//!   the provisioning thread runs in the background; a start stuck past
//!   the provisioning timeout is `Failed` by the `tick()` backstop, and a
//!   late completion stops the sandbox (fail-closed).
//! - **Non-blocking stop:** `stop`/`destroy` return immediately with
//!   `Stopping`; the stop thread runs the strong stop (kill + bounded
//!   confirmation, no guard write); the confirmed stop is applied in
//!   `poll_completions` (guard written, record `Stopped`, port released);
//!   an unconfirmed stop reverts the record and emits `StopFailed` (the
//!   resource stays reserved).
//! - **`tick()`:** liveness observation (dead sandbox → `Died`, kept reserved —
//!   the probe is the sandbox's *process*, not the guest agent's vsock
//!   reachability: a sandbox with a busy agent is still alive, and a false
//!   `Died` would let a `provision` command restart (kill) a running
//!   sandbox), per-sandbox lifetime (effective deadline) and inactivity bounds
//!   (background destroy ops), the once-per-window lifetime warning,
//!   in-flight start/stop backstops (lost threads). The
//!   assignment-wide deadline is *not* scheduled here.
//! - **`extend()`:** the DB-authoritative lifetime extension, capped by the
//!   worker's per-incarnation `max_lifetime` (refused past the cap —
//!   restart required; the worker never auto-restarts).
//! - **Durable manifest:** the registry is persisted to a JSON manifest
//!   (behind the `ManifestStore` trait); a corrupt/missing manifest
//!   never bricks the worker (fail-open: empty registry + quarantine).
//! - **`recover()`:** re-adopt running sandboxes in the registry, quarantine
//!   running sandboxes not in the registry (left untouched), confirm the
//!   absence of registry sandboxes that are gone, and resolve the in-flight
//!   states a worker death leaves behind: an orphaned `Starting` is
//!   re-adopted (the sandbox came up) or failed (the boot child is killed,
//!   the sandbox confirmed gone); an orphaned `Stopping` uses the stop guard
//!   as the tiebreaker (guard → stopped; no guard + alive → reverted;
//!   no guard + dead → guard written now, stopped).
//!
//! All long-running work (start, stop, destroy, restart, shutdown) runs in
//! one background thread per op invocation; all completions arrive on a
//! single channel applied by `poll_completions` (the single point where
//! in-flight records resolve).

use crate::config::{DEFAULT_MAX_LIFETIME, SandboxRuntime, SandboxSpec};
use crate::error::{Result, WorkerError};
use crate::fleet::{
    CleanupState, RecoveryReport, SandboxEvent, SandboxInfo, SandboxRecord, SandboxState,
    StopReason, StoppingInfo,
};
use crate::lifecycle::{ProvisionedSandbox, StopPolicy, confirm_termination};
use crate::manifest::{JsonFileManifestStore, ManifestStore};
use crate::port_allocator::PortAllocator;
use crate::sandbox::{SandboxBackend, SandboxInstance, backend_for};
use crate::stop_guard::{StopGuard, StopGuardReason, StopGuardStore};
use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// The host capacity budget (3.6).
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
    /// One runtime owns this worker's entire durable manifest.
    pub runtime: SandboxRuntime,
    /// Per-sandbox inactivity bound (no `note_activity` this long → clean).
    pub inactivity_timeout: Duration,
    /// Bounding timeout for a start: the `tick()` backstop fails a start
    /// stuck this long (a hung boot/pull is a failure), and a backstopped
    /// start's port is released one more timeout after the backstop.
    pub provisioning_timeout: Duration,
    /// Confirmation policy for stops.
    pub stop_policy: StopPolicy,
    /// The host capacity budget.
    pub capacity: CapacityBudget,
    /// The per-incarnation extension cap: an `extend` that would push the
    /// effective deadline past `created_at + max_lifetime` is refused (no
    /// clamping) — restart is the only path forward. The DB is
    /// authoritative for the initial lifetime and the extension quantum;
    /// this is the worker's policy.
    pub max_lifetime: Duration,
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
            inactivity_timeout: Duration::from_secs(30 * 60),
            // Include a cold Podman pull and a same-image preparation wait.
            provisioning_timeout: Duration::from_secs(15 * 60),
            stop_policy: StopPolicy::default(),
            capacity: CapacityBudget::default(),
            max_lifetime: DEFAULT_MAX_LIFETIME,
            port_range_start: crate::config::PORT_RANGE_START,
            port_range_size: crate::config::PORT_RANGE_SIZE,
        }
    }
}

/// The fleet manager.
pub struct SandboxSupervisor {
    backend: Arc<dyn SandboxBackend>,
    guards: StopGuardStore,
    config: SupervisorConfig,
    ports: PortAllocator,
    registry: BTreeMap<crate::config::InstanceId, SandboxRecord>,
    events: Vec<SandboxEvent>,
    /// Completions of background op threads (start and stop). All
    /// in-flight `Starting`/`Stopping` transitions are applied in
    /// `poll_completions` — the single point where they resolve.
    ops_tx: std::sync::mpsc::Sender<Completion>,
    ops_rx: std::sync::mpsc::Receiver<Completion>,
    /// `instance_id` → when the tick backstop marked a stuck start
    /// `Failed`; the port is released one more provisioning timeout later
    /// (a late completion may still arrive and must not collide with a
    /// re-allocated port).
    start_backstops: std::collections::HashMap<crate::config::InstanceId, SystemTime>,
    /// The durable manifest (records survive a worker restart; the host is
    /// the source of truth for what is running — `recover()` reconciles).
    store: Box<dyn ManifestStore>,
    /// A record changed since the last successful manifest flush (the flush
    /// is retried on the next `tick()`/`poll_completions()`/`extend()`).
    manifest_dirty: bool,
}

/// The result of a background op thread. One thread per op invocation
/// (each `start`/`stop`/`restart` spawns its own); all completions arrive
/// on the single `ops_rx` channel.
enum Completion {
    /// A provisioning thread finished: the `ProvisionedSandbox` (if the start
    /// succeeded) plus the identity of the start it belongs to.
    Start {
        instance_id: crate::config::InstanceId,
        incarnation: u64,
        result: std::result::Result<ProvisionedSandbox, WorkerError>,
    },
    /// The boot process's pid, reported as soon as the backend has it
    /// (before the service is ready). Persisted to the record so a worker
    /// restart mid-provisioning can kill the orphaned boot in `recover()`
    /// (a late boot must not start an untracked sandbox on a released port).
    BootPid {
        instance_id: crate::config::InstanceId,
        incarnation: u64,
        pid: u32,
    },
    /// A stop thread finished. The attached instance is always returned
    /// (on failure the sandbox may still be running — the supervisor detaches
    /// it so the handle's drop never re-stops a tracked sandbox); `error`
    /// is `None` when the termination was confirmed.
    Stop {
        instance_id: crate::config::InstanceId,
        incarnation: u64,
        /// The pre-stop state (for the revert on failure; also decides
        /// whether the thread killed/confirmed or skipped straight to the
        /// restart chain for a known-gone sandbox).
        from: SandboxState,
        wipe: bool,
        restart: bool,
        reason: StopReason,
        instance: Option<Box<dyn SandboxInstance>>,
        error: Option<WorkerError>,
    },
}

impl SandboxSupervisor {
    /// A supervisor over an explicit backend, guard store, config, and
    /// manifest store. Fails on an invalid capacity budget (a per-sandbox cap
    /// above the aggregate total). The manifest is loaded at construction:
    /// an absent store is a first boot (empty registry); a corrupt store is
    /// fail-open (empty registry + `ManifestLoadFailed` event + `recover()`
    /// quarantine — the manifest must never brick the worker).
    pub fn new(
        backend: Arc<dyn SandboxBackend>,
        guards: StopGuardStore,
        config: SupervisorConfig,
        store: Box<dyn ManifestStore>,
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
        let (ops_tx, ops_rx) = std::sync::mpsc::channel();
        let (registry, events) = match store.load() {
            Ok(records) => {
                if let Some(record) = records
                    .iter()
                    .find(|record| record.spec.runtime != config.runtime)
                {
                    return Err(WorkerError::InvalidSpec(format!(
                        "manifest sandbox {} uses {:?}, but this worker is configured for {:?}",
                        record.spec.instance_id, record.spec.runtime, config.runtime
                    )));
                }
                (
                    records
                        .into_iter()
                        .map(|record| (record.spec.instance_id.clone(), record))
                        .collect(),
                    Vec::new(),
                )
            }
            Err(error) => (
                BTreeMap::new(),
                vec![SandboxEvent::ManifestLoadFailed {
                    detail: error.to_string(),
                }],
            ),
        };
        // Rebuild the port allocator from the loaded records (a port is
        // held by every record that counts toward capacity).
        let mut ports = PortAllocator::with_range(config.port_range_start, config.port_range_size);
        for record in registry.values() {
            if record.counts_toward_capacity()
                && let Some(port) = record.host_port()
            {
                ports.allocate_specific(port);
            }
        }
        Ok(Self {
            backend,
            guards,
            config,
            ports,
            registry,
            events,
            ops_tx,
            ops_rx,
            start_backstops: std::collections::HashMap::new(),
            store,
            manifest_dirty: false,
        })
    }

    /// The production supervisor using the runtime selected by its config.
    pub fn production() -> Result<Self> {
        let mut config = SupervisorConfig::default();
        if let Ok(runtime) = std::env::var("AINIGMA_SANDBOX_RUNTIME") {
            config.runtime = runtime.parse()?;
        }
        Self::new(
            backend_for(config.runtime),
            StopGuardStore::default(),
            config,
            Box::new(JsonFileManifestStore::new(
                JsonFileManifestStore::default_path(),
            )),
        )
    }

    /// The production supervisor with an explicit config.
    pub fn production_with_config(config: SupervisorConfig) -> Result<Self> {
        let backend = backend_for(config.runtime);
        Self::new(
            backend,
            StopGuardStore::default(),
            config,
            Box::new(JsonFileManifestStore::new(
                JsonFileManifestStore::default_path(),
            )),
        )
    }

    /// The production supervisor with explicit worker-local durable state.
    ///
    /// Backend data remains runtime-owned, while the Ainigma manifest and stop
    /// tombstones belong to one worker installation. Keeping them under
    /// the database bridge's local-state directory prevents a second worker
    /// (or a disposable integration test) from recovering unrelated sandboxes.
    pub fn production_with_config_and_local_state(
        config: SupervisorConfig,
        state_dir: impl AsRef<Path>,
    ) -> Result<Self> {
        let state_dir = state_dir.as_ref();
        let backend = backend_for(config.runtime);
        Self::new(
            backend,
            StopGuardStore::new(state_dir.join("stop-guards")),
            config,
            Box::new(JsonFileManifestStore::new(state_dir.join("manifest.json"))),
        )
    }

    // ------------------------------------------------------------------
    // Reads
    // ------------------------------------------------------------------

    /// The records for all managed sandboxes.
    pub fn list(&self) -> Vec<SandboxRecord> {
        self.registry.values().cloned().collect()
    }

    /// The records for one assignment.
    pub fn list_by_assignment(
        &self,
        assignment_id: &crate::config::AssignmentId,
    ) -> Vec<SandboxRecord> {
        self.registry
            .values()
            .filter(|record| record.assignment_id() == assignment_id)
            .cloned()
            .collect()
    }

    /// A record plus a live liveness probe.
    pub fn info(&self, instance_id: &crate::config::InstanceId) -> Option<SandboxInfo> {
        let record = self.registry.get(instance_id)?.clone();
        Some(SandboxInfo {
            alive: self.probe_alive(&record.spec) == Some(true),
            record,
        })
    }

    /// The events produced so far (cleared on read).
    pub fn drain_events(&mut self) -> Vec<SandboxEvent> {
        std::mem::take(&mut self.events)
    }

    // ------------------------------------------------------------------
    // Control
    // ------------------------------------------------------------------

    /// Non-blocking, idempotent start: an existing running sandbox is
    /// reconnected (never a second sandbox); an in-flight start is refused
    /// ("starting; retry"); an existing non-running sandbox is refused (use
    /// `restart`); an orphaned stop guard (no registry record) is cleared
    /// — its protection window ended with the previous worker process,
    /// and the guard is proof the sandbox was confirmed absent; the capacity
    /// budget admits. Returns immediately with the record in `Starting`;
    /// the ready signal is the `Started` event from
    /// [`poll_completions`](Self::poll_completions) (a start
    /// stuck past the provisioning timeout is `Failed` by the `tick()`
    /// backstop). (The standalone CLI path still blocks on any guard.)
    pub fn start(&mut self, spec: SandboxSpec) -> Result<SandboxInfo> {
        spec.validate()?;
        if spec.runtime != self.config.runtime {
            return Err(WorkerError::InvalidSpec(format!(
                "sandbox specification selects {:?}, but this worker owns {:?}",
                spec.runtime, self.config.runtime
            )));
        }
        if spec.lifetime > self.config.max_lifetime {
            return Err(WorkerError::InvalidSpec(format!(
                "lifetime {}s exceeds the worker's max lifetime cap {}s",
                spec.lifetime.as_secs(),
                self.config.max_lifetime.as_secs()
            )));
        }
        let id = spec.instance_id.clone();

        // 1. Idempotency.
        if let Some(record) = self.registry.get(&id) {
            match record.state {
                SandboxState::Running => match self.probe_alive(&record.spec) {
                    Some(true) => {
                        return Ok(SandboxInfo {
                            alive: true,
                            record: record.clone(),
                        });
                    }
                    Some(false) => {
                        let event = self.mark_died(&id);
                        self.events.push(event);
                        return Err(WorkerError::SandboxUnavailable {
                            instance_id: id,
                            detail: "the sandbox process is gone; use restart".to_string(),
                        });
                    }
                    None => {
                        return Err(WorkerError::SandboxUnavailable {
                            instance_id: id,
                            detail: "liveness probe failed; retry".to_string(),
                        });
                    }
                },
                SandboxState::Starting => {
                    return Err(WorkerError::SandboxUnavailable {
                        instance_id: id,
                        detail: "starting; retry".to_string(),
                    });
                }
                SandboxState::Stopping => {
                    return Err(WorkerError::SandboxUnavailable {
                        instance_id: id,
                        detail: "stopping; retry".to_string(),
                    });
                }
                other => {
                    return Err(WorkerError::SandboxUnavailable {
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
        // the sandbox was confirmed absent — clear it and proceed, so a
        // delayed queue start fulfils as a fresh sandbox. An unreadable guard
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
    pub fn restart(&mut self, instance_id: &crate::config::InstanceId) -> Result<SandboxInfo> {
        let record = self
            .registry
            .get(instance_id)
            .ok_or_else(|| WorkerError::SandboxNotFound {
                instance_id: instance_id.clone(),
            })?
            .clone();
        match record.state {
            SandboxState::Starting => {
                return Err(WorkerError::SandboxUnavailable {
                    instance_id: instance_id.clone(),
                    detail: "starting; retry".to_string(),
                });
            }
            SandboxState::Stopping => {
                return Err(WorkerError::SandboxUnavailable {
                    instance_id: instance_id.clone(),
                    detail: "stopping; retry".to_string(),
                });
            }
            // Running / Died / Stopped / Failed: accepted. The stop phase
            // kills + confirms for Running/Died; a known-gone sandbox
            // (Stopped/Failed) skips straight to the restart chain.
            _ => {}
        }
        // The stop phase (with the restart flag); the apply of the
        // confirmed stop does the guard clear, the wipe, and the fresh
        // incarnation (`start_pending` with `incarnation + 1`).
        self.stop_op(instance_id, StopReason::Stopped, true, true)?;
        // The record is `Stopping`; the fresh incarnation arrives via
        // `poll_completions`. Report the in-flight state.
        Ok(self
            .registry
            .get(instance_id)
            .map(|record| SandboxInfo {
                alive: false,
                record: record.clone(),
            })
            .expect("record exists"))
    }

    /// A non-blocking stop: the record goes `Stopping` (counts toward
    /// capacity, holds the port) and a stop thread runs the strong stop
    /// (kill + bounded confirmation, no guard write). The confirmed stop
    /// is applied in `poll_completions` (guard written, record `Stopped`,
    /// port released, `Stopped` event); an unconfirmed stop reverts the
    /// record to its pre-stop state and emits `StopFailed` (the resource
    /// stays reserved). Accepted from `Running` and `Died`.
    pub fn stop(&mut self, instance_id: &crate::config::InstanceId) -> Result<()> {
        self.stop_op(instance_id, StopReason::Stopped, false, false)
    }

    /// A non-blocking destroy: a confirmed stop + storage wipe (the wipe
    /// happens only after the termination is confirmed; an unconfirmed
    /// stop reverts and leaves storage intact).
    pub fn destroy(&mut self, instance_id: &crate::config::InstanceId) -> Result<()> {
        self.stop_op(instance_id, StopReason::Destroyed, true, false)
    }

    /// The non-blocking stop core: record `Stopping` (pre-stop state +
    /// issue time for the revert/backstop) and spawn the stop thread.
    /// `restart` marks the op as the stop phase of a `restart` (the
    /// apply clears the guard and starts a fresh incarnation instead of
    /// writing the tombstone).
    fn stop_op(
        &mut self,
        instance_id: &crate::config::InstanceId,
        reason: StopReason,
        wipe: bool,
        restart: bool,
    ) -> Result<()> {
        let record = self
            .registry
            .get(instance_id)
            .ok_or_else(|| WorkerError::SandboxNotFound {
                instance_id: instance_id.clone(),
            })?
            .clone();
        let from = match record.state {
            SandboxState::Running | SandboxState::Died => record.state,
            // A `restart` from a known-gone record skips the stop phase's
            // kill/confirm (the record already proves the absence).
            SandboxState::Stopped | SandboxState::Failed if restart || wipe => record.state,
            SandboxState::Starting => {
                return Err(WorkerError::SandboxUnavailable {
                    instance_id: instance_id.clone(),
                    detail: "starting; retry".to_string(),
                });
            }
            SandboxState::Stopping => {
                return Err(WorkerError::SandboxUnavailable {
                    instance_id: instance_id.clone(),
                    detail: "stopping; retry".to_string(),
                });
            }
            other => {
                return Err(WorkerError::SandboxUnavailable {
                    instance_id: instance_id.clone(),
                    detail: format!("state: {other:?}; use restart"),
                });
            }
        };
        if self.start_backstops.contains_key(instance_id) {
            return Err(WorkerError::SandboxUnavailable {
                instance_id: instance_id.clone(),
                detail: "a timed-out start is still settling; retry".into(),
            });
        }
        let spec = record.spec.clone();
        let incarnation = record.incarnation;
        let host_port = record.host_port();
        let policy = self.config.stop_policy;
        if let Some(record) = self.registry.get_mut(instance_id) {
            record.state = SandboxState::Stopping;
            record.stopping = Some(StoppingInfo {
                from,
                issued_at: SystemTime::now(),
                reason,
                wipe,
            });
        }
        self.mark_dirty();
        // Spawn the stop thread (one per op). It does only the blocking
        // backend work (attach + kill + confirmation); the guard write,
        // record transition, port release, and events happen in
        // `apply_stop_resolution` (single writer). A known-gone sandbox
        // (`Stopped`/`Failed` pre-state — the `restart` chain) skips the
        // kill/confirm: the record already proves the absence.
        let backend = Arc::clone(&self.backend);
        let tx = self.ops_tx.clone();
        let instance_id = instance_id.clone();
        std::thread::spawn(move || {
            let (instance, error) = match backend.attach(&spec) {
                Ok(instance) => {
                    let error = match from {
                        SandboxState::Running | SandboxState::Died => {
                            confirm_termination(instance.as_ref(), &instance_id, host_port, policy)
                                .err()
                        }
                        _ => instance.release_image().err(),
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

    /// Refresh the inactivity bound for a running sandbox.
    pub fn note_activity(&mut self, instance_id: &crate::config::InstanceId) -> Result<()> {
        self.require_running(instance_id)?;
        if let Some(record) = self.registry.get_mut(instance_id) {
            record.last_activity = SystemTime::now();
        }
        self.mark_dirty();
        Ok(())
    }

    /// Extend a sandbox's lifetime by `duration` (the DB is authoritative for
    /// the amount — it sends the quantum). The new effective deadline is
    /// `effective_deadline + duration`; a push past
    /// `created_at + max_lifetime` is **refused** (no clamping — the
    /// worker must not silently hide a misconfigured command), emits
    /// `LifetimeExtensionRefused`, and restart is the only path forward
    /// (the worker does not auto-restart; the DB decides). Accepted on
    /// `Running`/`Died` (reserved states); refused otherwise.
    pub fn extend(
        &mut self,
        instance_id: &crate::config::InstanceId,
        duration: Duration,
    ) -> Result<()> {
        let record = self.registry.get(instance_id).cloned().ok_or_else(|| {
            WorkerError::SandboxNotFound {
                instance_id: instance_id.clone(),
            }
        })?;
        if !matches!(record.state, SandboxState::Running | SandboxState::Died) {
            return Err(WorkerError::SandboxUnavailable {
                instance_id: instance_id.clone(),
                detail: format!("state: {:?}; extend only on reserved states", record.state),
            });
        }
        let effective = record.effective_deadline();
        let new_deadline = effective + duration;
        let cap = record.created_at + self.config.max_lifetime;
        if new_deadline > cap {
            let detail = format!(
                "new deadline is {}s past the max lifetime cap (cap at {}s after incarnation start)",
                new_deadline
                    .duration_since(cap)
                    .map(|d| d.as_secs())
                    .unwrap_or(0),
                self.config.max_lifetime.as_secs()
            );
            let event = SandboxEvent::LifetimeExtensionRefused {
                instance_id: instance_id.clone(),
                detail: detail.clone(),
            };
            self.events.push(event);
            return Err(WorkerError::LifetimeCapExceeded {
                instance_id: instance_id.clone(),
                detail,
            });
        }
        if let Some(record) = self.registry.get_mut(instance_id) {
            record.extended_deadline = Some(new_deadline);
            // The warning re-arms automatically: `warned_for` holds the
            // old deadline, which no longer matches the new one.
        }
        let event = SandboxEvent::Extended {
            instance_id: instance_id.clone(),
            deadline: new_deadline,
        };
        self.events.push(event);
        self.mark_dirty();
        self.flush_manifest();
        Ok(())
    }

    /// Assignment-wide teardown: destroy every resource-holding sandbox
    /// (running or dead-but-uncleaned) labeled with `assignment_id`. The
    /// deadline *triggering* is external (assignment config / DB); this is
    /// the public entry point that executes it. Non-blocking: each sandbox
    /// gets a background destroy op; the `Destroyed` events arrive via
    /// `poll_completions`, unconfirmed stops revert (reserved, `StopFailed`).
    pub fn terminate_assignment(&mut self, assignment_id: &crate::config::AssignmentId) {
        let ids: Vec<crate::config::InstanceId> = self
            .registry
            .values()
            .filter(|record| {
                record.assignment_id() == assignment_id
                    && matches!(record.state, SandboxState::Running | SandboxState::Died)
            })
            .map(|record| record.spec.instance_id.clone())
            .collect();
        for id in ids {
            // A sandbox already `Stopping` (a stop in flight) is skipped:
            // the in-flight op owns it.
            let _ = self.stop_op(&id, StopReason::AssignmentTerminated, true, false);
        }
    }

    /// Stop every existing sandbox (background; storage kept, guards written
    /// on confirmation). Non-blocking: the `Stopped` events arrive via
    /// `poll_completions`; the records are the source of truth for
    /// "shutdown complete" (nothing left `Running`/`Died`/`Stopping`).
    /// In-flight starts are not stopped here — the provisioning thread
    /// dies with the process, and a sandbox it still boots is an orphan
    /// that the durable-manifest recovery (Phase 4) confirms stopped.
    pub fn shutdown_all(&mut self) {
        let ids: Vec<crate::config::InstanceId> = self
            .registry
            .values()
            .filter(|record| matches!(record.state, SandboxState::Running | SandboxState::Died))
            .map(|record| record.spec.instance_id.clone())
            .collect();
        for id in ids {
            let _ = self.stop_op(&id, StopReason::ShutdownAll, false, false);
        }
    }

    /// Liveness only, for an owner that enforces lifetimes itself (the
    /// database worker); `tick` adds the local bounds. A definite "not
    /// running" marks a running sandbox `Died`, as in `tick`; an unknown
    /// answer keeps it. Returns every dead sandbox that is not cleaned up yet.
    pub fn observe_deaths(&mut self) -> Vec<crate::config::InstanceId> {
        let gone: Vec<crate::config::InstanceId> = self
            .registry
            .values()
            .filter(|record| {
                record.state == SandboxState::Running
                    && self.probe_alive(&record.spec) == Some(false)
            })
            .map(|record| record.spec.instance_id.clone())
            .collect();
        for id in &gone {
            self.mark_died(id);
        }
        // A failed save stays dirty and is reported through `drain_events`.
        let _ = self.flush_manifest();
        self.registry
            .values()
            .filter(|record| record.state == SandboxState::Died)
            .map(|record| record.spec.instance_id.clone())
            .collect()
    }

    /// Periodic liveness observation + bound enforcement. For every running
    /// sandbox: detect a dead sandbox (`Died`, kept reserved), enforce the per-sandbox
    /// lifetime and inactivity bounds (background destroy op). For every
    /// in-flight start: a start stuck past the provisioning timeout (a
    /// lost thread) is `Failed`; its port is kept until a late completion
    /// or one more provisioning timeout. For every in-flight stop: a stop
    /// stuck past twice the confirmation timeout (a lost thread) reverts
    /// to its pre-stop state (`StopFailed`). The assignment-wide deadline
    /// is *not* scheduled here.
    pub fn tick(&mut self) -> Vec<SandboxEvent> {
        let mut events = Vec::new();
        let now = SystemTime::now();

        // 0. In-flight start backstop (a lost thread).
        let starting_ids: Vec<crate::config::InstanceId> = self
            .registry
            .values()
            .filter(|record| record.state == SandboxState::Starting)
            .map(|record| record.spec.instance_id.clone())
            .collect();
        for id in starting_ids {
            let Some(record) = self.registry.get(&id).cloned() else {
                continue;
            };
            if now <= record.created_at + self.config.provisioning_timeout {
                continue;
            }
            if let Some(record) = self.registry.get_mut(&id) {
                record.state = SandboxState::Failed;
                record.stop_reason = Some(StopReason::Failed);
            }
            self.mark_dirty();
            // The port stays allocated: a late completion may still
            // arrive (its sandbox must not collide with a re-allocated port).
            self.start_backstops.insert(id.clone(), now);
            events.push(SandboxEvent::Failed {
                instance_id: id,
                error: "provisioning timeout".to_string(),
            });
        }
        // 0b. Release backstopped starts' ports one more provisioning
        // timeout after the backstop (no late completion by then).
        let to_release: Vec<crate::config::InstanceId> = self
            .start_backstops
            .iter()
            .filter(|(_, failed_at)| now > **failed_at + self.config.provisioning_timeout)
            .map(|(id, _)| id.clone())
            .collect();
        for id in to_release {
            self.release_start_port(&id);
        }
        self.start_backstops
            .retain(|_, failed_at| now <= *failed_at + self.config.provisioning_timeout);
        // 0c. In-flight stop backstop (a lost thread): the stop thread is
        // self-bounded (kill + the confirmation timeout), so this fires
        // only for a dead thread — twice the confirmation timeout after
        // the issue. Reverts to the pre-stop state (reserved) and emits
        // `StopFailed`; a late completion may still arrive and complete
        // the stop (it is idempotent).
        let stopping_ids: Vec<crate::config::InstanceId> = self
            .registry
            .values()
            .filter(|record| record.state == SandboxState::Stopping)
            .map(|record| record.spec.instance_id.clone())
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
            events.push(SandboxEvent::StopFailed {
                instance_id: id,
                error: "stop thread lost (confirmation timeout exceeded)".to_string(),
            });
        }

        let ids: Vec<crate::config::InstanceId> = self
            .registry
            .values()
            .filter(|record| matches!(record.state, SandboxState::Running | SandboxState::Died))
            .map(|record| record.spec.instance_id.clone())
            .collect();
        for id in ids {
            let Some(record) = self.registry.get(&id).cloned() else {
                continue;
            };
            let running = record.state == SandboxState::Running;
            // 1. Liveness (running records only). A probe error is
            //    "unknown": keep running.
            if running {
                match self.probe_alive(&record.spec) {
                    Some(true) => {}
                    Some(false) => {
                        let event = self.mark_died(&id);
                        events.push(event);
                        continue;
                    }
                    None => continue,
                }
            }
            // 2. Lifetime warning (once per window; an extension moves
            //    the effective deadline and re-arms it automatically).
            let deadline = record.effective_deadline();
            let warn_at = deadline
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .saturating_sub(record.spec.warn_ahead);
            let warn_at = UNIX_EPOCH + warn_at;
            if now >= warn_at && record.warned_for != Some(deadline) {
                if let Some(record) = self.registry.get_mut(&id) {
                    record.warned_for = Some(deadline);
                }
                self.mark_dirty();
                events.push(SandboxEvent::LifetimeWarning {
                    instance_id: id.clone(),
                    deadline,
                });
            }
            // 3. Lifetime bound at the *effective* deadline (background
            //    destroy op; the `Destroyed` event arrives via
            //    `poll_completions`).
            if now > deadline {
                let _ = self.stop_op(&id, StopReason::LifetimeExpired, true, false);
                continue;
            }
            // 4. Inactivity bound (running records only; a dead sandbox is
            //    cleaned by the lifetime bound).
            if !running || now <= record.last_activity + self.config.inactivity_timeout {
                continue;
            }
            let _ = self.stop_op(&id, StopReason::Inactive, true, false);
        }
        if let Some(event) = self.flush_manifest() {
            events.push(event);
        }
        events
    }

    /// Reconcile the registry with the host: re-adopt running sandboxes that are
    /// in the registry, quarantine running sandboxes that are not (left
    /// untouched), and confirm the absence of registry sandboxes that are gone.
    pub fn recover(&mut self) -> Result<RecoveryReport> {
        let running = self.backend.enumerate_running()?;
        let mut report = RecoveryReport::default();

        // 1. Registry entries.
        let ids: Vec<crate::config::InstanceId> = self.registry.keys().cloned().collect();
        for id in ids {
            let Some(record) = self.registry.get(&id).cloned() else {
                continue;
            };
            if record.state == SandboxState::Starting {
                // Orphaned: the start thread died with the previous
                // process. The boot process survives the worker's
                // death (detached from it) and may still be booting —
                // resolve it (adopt the running sandbox, or kill the boot +
                // `Failed`).
                self.resolve_orphaned_starting(&id, &mut report);
                continue;
            }
            if record.state == SandboxState::Stopping {
                // Orphaned: the stop thread died with the previous
                // process. The guard is the tiebreaker (the write order
                // guard → record → manifest means the manifest can only
                // be *behind* reality).
                self.resolve_orphaned_stopping(&id, &mut report);
                continue;
            }
            let in_enumeration = running.contains(&id);
            match record.state {
                SandboxState::Running => {
                    if in_enumeration {
                        report.readopted.push(id.clone());
                        self.events.push(SandboxEvent::Readopted {
                            instance_id: id.clone(),
                        });
                    } else {
                        // Confirm the absence with a per-sandbox probe (the
                        // enumeration may miss a sandbox transiently).
                        match self.probe_alive(&record.spec) {
                            Some(true) => {
                                report.readopted.push(id.clone());
                                self.events.push(SandboxEvent::Readopted {
                                    instance_id: id.clone(),
                                });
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
                    // A non-running record but the sandbox is running: an
                    // out-of-band start (the guard should have blocked it).
                    // Re-adopt: a running sandbox must be tracked.
                    if in_enumeration {
                        // The port was released when the record stopped:
                        // re-claim it. If another tracked sandbox now holds it,
                        // the out-of-band sandbox is a conflict — stop it
                        // (fail-closed: two sandboxes must never share a port).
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
                            record.state = SandboxState::Running;
                            record.stop_reason = None;
                        }
                        if conflict {
                            // The intruder is stopped (background op; the
                            // `Stopped` event arrives via
                            // `poll_completions`).
                            let _ = self.stop_op(&id, StopReason::Failed, false, false);
                        } else {
                            report.readopted.push(id.clone());
                            self.events.push(SandboxEvent::Readopted {
                                instance_id: id.clone(),
                            });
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
                self.events.push(SandboxEvent::Quarantined {
                    instance_id: name.clone(),
                });
            }
        }

        self.flush_manifest();

        Ok(report)
    }

    /// Resolve an orphaned `Starting` record (the provisioning thread died
    /// with the previous process). The boot process survives the
    /// worker's death (detached from it) and may still be booting: a
    /// running sandbox is adopted with full fidelity; a dead one has its boot
    /// killed (a late boot must not start an untracked sandbox on a released
    /// port) and the record is `Failed`.
    fn resolve_orphaned_starting(
        &mut self,
        instance_id: &crate::config::InstanceId,
        report: &mut RecoveryReport,
    ) {
        let record = match self.registry.get(instance_id).cloned() {
            Some(record) => record,
            None => return,
        };
        // 1. The boot completed: adopt with full fidelity. The boot
        //    parent is now the sandbox's parent — it must not be killed.
        if self.probe_alive(&record.spec) == Some(true) {
            if let Some(record) = self.registry.get_mut(instance_id) {
                record.state = SandboxState::Running;
                record.boot_pid = None;
            }
            self.mark_dirty();
            report.readopted.push(instance_id.clone());
            self.events.push(SandboxEvent::Readopted {
                instance_id: instance_id.clone(),
            });
            return;
        }
        // 2. Dead (or unknown — the agent is not reachable: the sandbox is
        //    dead or still booting, and killing the boot is correct in
        //    both cases): kill the boot process (the record's pid,
        //    falling back to the pid in the backend's own record, which
        //    exists as soon as the boot does, before the agent is ready).
        let boot_pid = record
            .boot_pid
            .or_else(|| self.backend.boot_pid(&record.spec));
        if let Some(pid) = boot_pid
            && crate::lifecycle::is_pid_alive(pid)
        {
            crate::lifecycle::kill_pid(pid);
        }
        // 3. `Failed`, port released; a fresh start/restart re-provisions.
        if let Some(record) = self.registry.get_mut(instance_id) {
            record.state = SandboxState::Failed;
            record.stop_reason = Some(StopReason::Failed);
            record.boot_pid = None;
            if let Some(port) = record.host_port() {
                self.ports.free(port);
            }
        }
        self.mark_dirty();
        report.confirmed_gone.push(instance_id.clone());
        self.events.push(SandboxEvent::Failed {
            instance_id: instance_id.clone(),
            error: "orphaned start (worker restart mid-provisioning)".to_string(),
        });
    }

    /// Resolve an orphaned `Stopping` record (the stop thread died with
    /// the previous process). The guard is the tiebreaker: the write
    /// order (guard → record transition → manifest) means the manifest
    /// can only be *behind* reality — a present guard proves the stop
    /// was confirmed (complete it, doing the wipe the apply never got to);
    /// an absent one means the stop was not confirmed (probe: alive →
    /// revert to `Running`; dead → write the guard now + complete).
    fn resolve_orphaned_stopping(
        &mut self,
        instance_id: &crate::config::InstanceId,
        report: &mut RecoveryReport,
    ) {
        let record = match self.registry.get(instance_id).cloned() {
            Some(record) => record,
            None => return,
        };
        let Some(stopping) = record.stopping else {
            return; // corrupt: leave as-is
        };
        let guard_present = match self.guards.load(instance_id) {
            Ok(state) => state.is_some(),
            // Fail-closed: an unreadable guard file means a guard exists.
            Err(_) => true,
        };
        let complete = |supervisor: &mut Self, report: &mut RecoveryReport| {
            // A previous process may have died after sandbox termination but before
            // releasing its Podman mounts. Do not report cleanup complete on
            // failure; reverting lets the durable cleanup operation retry.
            if matches!(record.spec.image, crate::ImageRef::Oci(_)) {
                let release = supervisor
                    .backend
                    .attach(&record.spec)
                    .and_then(|instance| {
                        let result = instance.release_image();
                        instance.detach();
                        result
                    });
                if let Err(error) = release {
                    supervisor.revert_stopping(instance_id);
                    supervisor.events.push(SandboxEvent::StopFailed {
                        instance_id: instance_id.clone(),
                        error: error.to_string(),
                    });
                    return;
                }
            }
            // The wipe, if any, did not happen (the apply died before
            // it) — do it now, after the confirmed absence.
            if stopping.wipe
                && let Ok(instance) = supervisor.backend.attach(&record.spec)
            {
                if let Err(error) = instance.cleanup_storage() {
                    instance.detach();
                    supervisor.events.push(SandboxEvent::StopFailed {
                        instance_id: instance_id.clone(),
                        error: error.to_string(),
                    });
                    return;
                }
                instance.detach();
            }
            let event = if stopping.wipe {
                SandboxEvent::Destroyed {
                    instance_id: instance_id.clone(),
                    reason: stopping.reason,
                }
            } else {
                SandboxEvent::Stopped {
                    instance_id: instance_id.clone(),
                    reason: stopping.reason,
                }
            };
            if let Some(record) = supervisor.registry.get_mut(instance_id) {
                record.state = SandboxState::Stopped;
                record.stopping = None;
                record.stop_reason = Some(stopping.reason);
                if stopping.wipe {
                    record.cleanup = CleanupState::Removed;
                }
                if let Some(port) = record.host_port() {
                    supervisor.ports.free(port);
                }
            }
            supervisor.mark_dirty();
            report.confirmed_gone.push(instance_id.clone());
            supervisor.events.push(event);
        };
        if guard_present {
            // The stop was confirmed before the crash: complete it.
            complete(self, report);
            return;
        }
        // No guard: the stop was not confirmed. Probe.
        if self.probe_alive(&record.spec) == Some(true) {
            // The sandbox is alive: the stop is lost — the record goes back
            // to `Running` (the caller can re-issue the stop).
            if let Some(record) = self.registry.get_mut(instance_id) {
                record.state = SandboxState::Running;
                record.stopping = None;
            }
            self.mark_dirty();
            self.events.push(SandboxEvent::StopFailed {
                instance_id: instance_id.clone(),
                error: "worker died mid-stop (the sandbox is still running)".to_string(),
            });
            return;
        }
        // Dead: the stop effectively completed — write the guard now
        // (the absence is confirmed) and complete the stop.
        let guard = StopGuard {
            instance_id: instance_id.clone(),
            stopped_at: SystemTime::now(),
            reason: if stopping.wipe {
                StopGuardReason::Destroyed
            } else {
                StopGuardReason::Stopped
            },
        };
        if let Err(error) = self.guards.write(&guard) {
            // Fail-closed: without the tombstone the stop is not clean —
            // revert (the sandbox is dead; the record goes back to its
            // pre-stop state, which stays reserved).
            self.revert_stopping(instance_id);
            self.events.push(SandboxEvent::StopFailed {
                instance_id: instance_id.clone(),
                error: format!("guard write failed: {error}"),
            });
            return;
        }
        complete(self, report);
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    fn require_running(&self, instance_id: &crate::config::InstanceId) -> Result<SandboxRecord> {
        match self.registry.get(instance_id) {
            None => Err(WorkerError::SandboxNotFound {
                instance_id: instance_id.clone(),
            }),
            Some(record) if record.state == SandboxState::Running => Ok(record.clone()),
            Some(record) => Err(WorkerError::SandboxUnavailable {
                instance_id: instance_id.clone(),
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
    fn start_pending(&mut self, spec: SandboxSpec, incarnation: u64) -> Result<SandboxInfo> {
        // Capacity admission.
        if let Err(error) = self.admit(&spec) {
            self.events.push(SandboxEvent::CapacityRefused {
                instance_id: spec.instance_id.clone(),
            });
            return Err(error);
        }
        // Port allocation (a declared service needs a host port): an
        // explicit port is claimed if free, a `None` port is allocated from
        // the reserved range.
        let mut spec = spec;
        let instance_id = spec.instance_id.clone();
        let allocated_port = if let Some(service) = spec.service.as_mut() {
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
            Some(port)
        } else {
            None
        };
        // Record `Starting` (counts toward capacity, holds the port).
        let was_dirty_before = self.manifest_dirty;
        let mut record = SandboxRecord::new_running(spec.clone(), incarnation);
        record.state = SandboxState::Starting;
        self.registry
            .insert(spec.instance_id.clone(), record.clone());
        self.mark_dirty();
        // Flush the manifest *before* the sandbox boots: the `Starting` record
        // must be durable before the boot child is spawned, so a crash
        // mid-provisioning is recoverable (`recover()` re-adopts the
        // `Starting` record, or kills the boot + `Failed`). A failed flush
        // rolls back (no sandbox booted, port released, record removed, dirty
        // flag restored) and fails the op — a running sandbox with no durable
        // record would be quarantined (orphaned) on a crash.
        if let Some(event) = self.flush_manifest() {
            self.registry.remove(&spec.instance_id);
            if let Some(port) = allocated_port {
                self.ports.free(port);
            }
            self.manifest_dirty = was_dirty_before;
            let detail = match &event {
                SandboxEvent::ManifestSaveFailed { detail } => detail.clone(),
                _ => "manifest save failed".to_string(),
            };
            return Err(WorkerError::ManifestSaveFailed { detail });
        }
        // Spawn the provisioning thread. On success the thread detaches
        // nothing — the completion handler decides (a late completion must
        // not adopt the sandbox). On failure the handle's drop stops any
        // half-booted sandbox (the error path in `start_with_backend` already
        // cleaned up). The boot pid is reported as soon as the boot is
        // spawned (before the pull/ready phase) so the manifest has it
        // even if the process dies mid-provisioning.
        let backend = Arc::clone(&self.backend);
        let guards = self.guards.clone();
        let tx = self.ops_tx.clone();
        std::thread::spawn(move || {
            let boot_tx = tx.clone();
            let boot_id = instance_id.clone();
            let on_boot = move |pid: Option<u32>| {
                if let Some(pid) = pid {
                    let _ = boot_tx.send(Completion::BootPid {
                        instance_id: boot_id,
                        incarnation,
                        pid,
                    });
                }
            };
            let result = ProvisionedSandbox::start_with_backend(
                spec,
                backend,
                guards,
                Some(Box::new(on_boot)),
            );
            let _ = tx.send(Completion::Start {
                instance_id,
                incarnation,
                result,
            });
        });
        Ok(SandboxInfo {
            alive: false,
            record,
        })
    }

    /// Drain finished op threads and apply their record transitions — the
    /// single point where in-flight starts (`Starting`) and stops
    /// (`Stopping`) resolve. Call from the worker loop (and tests) as
    /// often as convenient; it never blocks.
    pub fn poll_completions(&mut self) -> Vec<SandboxEvent> {
        let mut events = Vec::new();
        while let Ok(completion) = self.ops_rx.try_recv() {
            match completion {
                Completion::Start {
                    instance_id,
                    incarnation,
                    result,
                } => {
                    if let Some(event) =
                        self.apply_start_resolution(instance_id, incarnation, result)
                    {
                        events.push(event);
                    }
                }
                Completion::BootPid {
                    instance_id,
                    incarnation,
                    pid,
                } => {
                    self.apply_boot_pid(instance_id, incarnation, pid);
                }
                Completion::Stop { .. } => {
                    if let Some(event) = self.apply_stop_resolution(completion) {
                        events.push(event);
                    }
                }
            }
        }
        if let Some(event) = self.flush_manifest() {
            events.push(event);
        }
        events
    }

    /// Apply a boot-pid report to the in-flight start's record (the
    /// single-writer point for the `boot_pid` field).
    fn apply_boot_pid(
        &mut self,
        instance_id: crate::config::InstanceId,
        incarnation: u64,
        pid: u32,
    ) {
        let applicable = self.registry.get(&instance_id).is_some_and(|record| {
            record.state == SandboxState::Starting && record.incarnation == incarnation
        });
        if applicable {
            if let Some(record) = self.registry.get_mut(&instance_id) {
                record.boot_pid = Some(pid);
            }
            self.mark_dirty();
        }
    }

    fn apply_start_resolution(
        &mut self,
        instance_id: crate::config::InstanceId,
        incarnation: u64,
        result: std::result::Result<ProvisionedSandbox, WorkerError>,
    ) -> Option<SandboxEvent> {
        let still_starting = self.registry.get(&instance_id).is_some_and(|record| {
            record.state == SandboxState::Starting && record.incarnation == incarnation
        });
        // A resolved start clears its backstop entry (if any).
        self.start_backstops.remove(&instance_id);
        match result {
            Ok(vm) => {
                if still_starting {
                    // Normal completion: the sandbox outlives the handle; the
                    // supervisor tracks it in the registry and re-attaches
                    // by name.
                    vm.detach();
                    if let Some(record) = self.registry.get_mut(&instance_id) {
                        record.state = SandboxState::Running;
                        record.last_activity = SystemTime::now();
                        // The boot parent is now the sandbox's parent: it must
                        // not be killed by a later recovery.
                        record.boot_pid = None;
                    }
                    self.mark_dirty();
                    let event = SandboxEvent::Started {
                        instance_id,
                        incarnation,
                    };
                    self.events.push(event.clone());
                    Some(event)
                } else {
                    // Late completion: the record already resolved (the tick
                    // backstop, or the record was replaced). The sandbox is
                    // running but untracked — stop it explicitly
                    // (fail-closed; the handle's drop no longer kills, so
                    // the kill is here), and release the port (a late sandbox
                    // must not collide with a re-allocated port).
                    if let Err(error) = vm.stop() {
                        tracing::warn!(
                            %error,
                            "failed to stop the late start's sandbox; it may be running untracked"
                        );
                    }
                    self.release_start_port(&instance_id);
                    None
                }
            }
            Err(error) => {
                if still_starting {
                    // The failed start's cleanup already ran inside
                    // `start_with_backend` (no handle to drop).
                    if let Some(record) = self.registry.get_mut(&instance_id) {
                        record.state = SandboxState::Failed;
                        record.stop_reason = Some(StopReason::Failed);
                        record.boot_pid = None;
                    }
                    self.release_start_port(&instance_id);
                    self.mark_dirty();
                    let event = SandboxEvent::Failed {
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
    fn release_start_port(&mut self, instance_id: &crate::config::InstanceId) {
        if let Some(port) = self
            .registry
            .get(instance_id)
            .and_then(|record| record.host_port())
        {
            self.ports.free(port);
        }
    }

    /// Mark the manifest dirty (a record changed since the last flush).
    fn mark_dirty(&mut self) {
        self.manifest_dirty = true;
    }

    /// Flush the manifest if dirty. A failed flush keeps the flag (the next
    /// flush retries) and emits `ManifestSaveFailed` (a disk problem is a
    /// loud, observable condition — the DB snapshot sees it).
    fn flush_manifest(&mut self) -> Option<SandboxEvent> {
        if !self.manifest_dirty {
            return None;
        }
        let records: Vec<SandboxRecord> = self.registry.values().cloned().collect();
        match self.store.save(&records) {
            Ok(()) => {
                self.manifest_dirty = false;
                None
            }
            Err(error) => {
                let event = SandboxEvent::ManifestSaveFailed {
                    detail: error.to_string(),
                };
                self.events.push(event.clone());
                Some(event)
            }
        }
    }

    /// Apply a finished stop thread. The guard is written here (not in
    /// the thread) so "guard written" and "record says stopped" are
    /// established together. A confirmed stop on a record that already
    /// resolved (a late completion after the tick backstop reverted it)
    /// is still applied — the stop is idempotent and the sandbox is confirmed
    /// gone. A confirmed stop for a *replaced* record (a newer
    /// incarnation is in flight) is dropped: the old sandbox is dead, the new
    /// run is unrelated. A failed stop reverts the record to its
    /// pre-stop state (capacity and port kept) and emits `StopFailed`.
    fn apply_stop_resolution(&mut self, completion: Completion) -> Option<SandboxEvent> {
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
            record.incarnation == incarnation && record.state != SandboxState::Starting
        });
        let detach = |instance: &Option<Box<dyn SandboxInstance>>| {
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
                    // (the sandbox may still be running — detach so the handle
                    // never re-stops a tracked sandbox).
                    detach(&instance);
                    return None;
                }
                self.revert_stopping(&instance_id);
                detach(&instance);
                let event = SandboxEvent::StopFailed {
                    instance_id: instance_id.clone(),
                    error: error.to_string(),
                };
                self.events.push(event.clone());
                Some(event)
            }
            None => {
                // Confirmed termination.
                if !applicable {
                    // Late success for a replaced record: the old sandbox is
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
                        let event = SandboxEvent::StopFailed {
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
                        // could race the stopped sandbox — treat as a failed stop.
                        self.revert_stopping(&instance_id);
                        detach(&instance);
                        let event = SandboxEvent::StopFailed {
                            instance_id: instance_id.clone(),
                            error: format!("guard write failed: {error}"),
                        };
                        self.events.push(event.clone());
                        return Some(event);
                    }
                }
                // The wipe happens only after the confirmed stop.
                if let Some(sandbox) = &instance
                    && wipe
                    && let Err(error) = sandbox.cleanup_storage()
                {
                    // Termination and its guard are durable, but storage is
                    // not gone. Record a retryable stopped state rather than
                    // claiming destruction or reverting to Running.
                    if let Some(record) = self.registry.get_mut(&instance_id) {
                        record.state = SandboxState::Stopped;
                        record.stopping = None;
                        record.stop_reason = Some(reason);
                        record.cleanup = CleanupState::Intact;
                        if let Some(port) = record.host_port() {
                            self.ports.free(port);
                        }
                    }
                    self.mark_dirty();
                    detach(&instance);
                    let event = SandboxEvent::StopFailed {
                        instance_id,
                        error: format!("sandbox stopped but storage cleanup failed: {error}"),
                    };
                    self.events.push(event.clone());
                    return Some(event);
                }
                detach(&instance);
                let event = if wipe {
                    SandboxEvent::Destroyed {
                        instance_id: instance_id.clone(),
                        reason,
                    }
                } else {
                    SandboxEvent::Stopped {
                        instance_id: instance_id.clone(),
                        reason,
                    }
                };
                if let Some(record) = self.registry.get_mut(&instance_id) {
                    record.state = SandboxState::Stopped;
                    record.stopping = None;
                    record.stop_reason = Some(reason);
                    if wipe {
                        record.cleanup = CleanupState::Removed;
                    }
                    if let Some(port) = record.host_port() {
                        self.ports.free(port);
                    }
                }
                self.mark_dirty();
                self.events.push(event.clone());
                // The restart chain: a fresh incarnation (the record was
                // `Stopped` for an instant; `start_pending` overwrites it
                // with `Starting` — the `Started` event is the ready
                // signal). A refused fresh start (capacity) leaves the sandbox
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
    fn revert_stopping(&mut self, instance_id: &crate::config::InstanceId) {
        if let Some(record) = self.registry.get_mut(instance_id) {
            let from = record
                .stopping
                .map(|stopping| stopping.from)
                .unwrap_or(SandboxState::Running);
            record.state = from;
            record.stopping = None;
        }
        self.mark_dirty();
    }

    /// Mark a running sandbox dead (liveness-confirmed). The record stays in the
    /// registry — kept reserved, counted toward capacity — until a restart
    /// or cleanup; the port slot is released (the dead sandbox no longer holds
    /// the OS port).
    fn mark_died(&mut self, instance_id: &crate::config::InstanceId) -> SandboxEvent {
        if let Some(record) = self.registry.get_mut(instance_id) {
            record.state = SandboxState::Died;
            record.stop_reason = Some(StopReason::Died);
            if let Some(port) = record.host_port() {
                self.ports.free(port);
            }
        }
        self.mark_dirty();
        SandboxEvent::Died {
            instance_id: instance_id.clone(),
        }
    }

    /// Liveness probe: whether the sandbox's process is alive, as its backend
    /// observes the process itself. `None` = unknown. A vsock reachability
    /// probe would mark a sandbox with a busy agent as dead — and a false
    /// `Died` would let a `provision` command restart (kill) a running sandbox.
    fn probe_alive(&self, spec: &SandboxSpec) -> Option<bool> {
        self.backend.process_alive(&spec.instance_id)
    }

    /// Capacity admission: per-sandbox caps and the aggregate host budget.
    /// Running and dead-but-uncleaned sandboxes count toward the budget; an
    /// unconfirmed stop keeps its reservation (the record stays `Running`).
    fn admit(&self, spec: &SandboxSpec) -> Result<()> {
        let budget = &self.config.capacity;
        let reserved: Vec<&SandboxRecord> = self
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
        if reserved.len() >= budget.max_sandboxes {
            return refuse("sandbox count at the host ceiling");
        }
        if spec.resources.memory_mib > budget.max_memory_mib {
            return refuse("per-sandbox memory cap exceeded");
        }
        if spec.resources.cpus > budget.max_cpus {
            return refuse("per-sandbox CPU cap exceeded");
        }
        let requested_storage = spec
            .resources
            .storage_gib
            .saturating_add(spec.resources.overlay_gib);
        if requested_storage > budget.max_storage_gib {
            return refuse("per-sandbox storage cap exceeded");
        }
        let memory: u64 = reserved.iter().fold(0, |sum, record| {
            sum.saturating_add(record.spec.resources.memory_mib as u64)
        });
        if memory + spec.resources.memory_mib as u64 > budget.total_memory_mib as u64 {
            return refuse("aggregate host memory budget exceeded");
        }
        let cpus: u64 = reserved.iter().fold(0, |sum, record| {
            sum.saturating_add(record.spec.resources.cpus as u64)
        });
        if cpus + spec.resources.cpus as u64 > budget.total_cpus as u64 {
            return refuse("aggregate host CPU budget exceeded");
        }
        let storage: u64 = reserved.iter().fold(0, |sum, record| {
            sum.saturating_add(
                record
                    .spec
                    .resources
                    .storage_gib
                    .saturating_add(record.spec.resources.overlay_gib),
            )
        });
        if storage.saturating_add(requested_storage) > budget.total_storage_gib {
            return refuse("aggregate host storage budget exceeded");
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{ImageRef, ResourceSpec, SandboxSpec, ServiceSpec};
    use std::collections::HashMap;
    use std::path::PathBuf;
    use std::sync::Mutex;

    // ------------------------------------------------------------------
    // World-based fake: per-sandbox state shared across attach (the supervisor
    // re-attaches by name, so the fake must be name-keyed).
    // ------------------------------------------------------------------

    #[derive(Default)]
    struct WorldVm {
        running: bool,
        preparation_gate: Option<Arc<(Mutex<bool>, std::sync::Condvar)>>,
        image_release_fails: bool,
        stop_fails: bool,
        stop_blocks: bool,
        /// `start()` sleeps this long (a hung boot/pull).
        start_hang_secs: u64,
        /// `stop()` sleeps this long (a stuck/lost stop thread).
        stop_hang_secs: u64,
        /// The fake boot subprocess's pid (reported by `start()` and by
        /// `boot_pid()` — for the orphaned-`Starting` recovery tests).
        boot_pid: Option<u32>,
        /// The guest agent is busy/unreachable (the vsock probe fails
        /// although the sandbox's process is alive).
        agent_unreachable: bool,
    }

    type World = Arc<Mutex<HashMap<crate::config::InstanceId, WorldVm>>>;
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
        name: crate::config::InstanceId,
        world: World,
        calls: Calls,
    }

    impl SandboxBackend for WorldFakeBackend {
        fn runtime(&self) -> SandboxRuntime {
            SandboxRuntime::default()
        }

        fn attach(&self, spec: &SandboxSpec) -> Result<Box<dyn SandboxInstance>> {
            let mut world = self.world.lock().unwrap();
            world.entry(spec.instance_id.clone()).or_default();
            drop(world);
            self.calls
                .lock()
                .unwrap()
                .push(format!("attach:{}", spec.instance_id));
            Ok(Box::new(WorldFakeInstance {
                name: spec.instance_id.clone(),
                world: Arc::clone(&self.world),
                calls: Arc::clone(&self.calls),
            }))
        }

        fn enumerate_running(&self) -> Result<Vec<crate::config::InstanceId>> {
            let world = self.world.lock().unwrap();
            let mut names: Vec<crate::config::InstanceId> = world
                .iter()
                .filter(|(_, vm)| vm.running)
                .map(|(name, _)| name.clone())
                .collect();
            names.sort();
            Ok(names)
        }

        fn boot_pid(&self, spec: &SandboxSpec) -> Option<u32> {
            self.world
                .lock()
                .unwrap()
                .get(&spec.instance_id)
                .and_then(|vm| vm.boot_pid)
        }

        fn process_alive(&self, instance_id: &crate::config::InstanceId) -> Option<bool> {
            self.world
                .lock()
                .unwrap()
                .get(instance_id)
                .map(|vm| vm.running)
        }
    }

    impl WorldFakeInstance {
        fn prepare(&self) -> Result<()> {
            self.calls
                .lock()
                .unwrap()
                .push(format!("prepare:{}", self.name));
            let gate = self
                .world
                .lock()
                .unwrap()
                .get(&self.name)
                .and_then(|vm| vm.preparation_gate.clone());
            if let Some(gate) = gate {
                let (lock, wake) = &*gate;
                let (released, timeout) = wake
                    .wait_timeout_while(lock.lock().unwrap(), Duration::from_secs(5), |released| {
                        !*released
                    })
                    .unwrap();
                if timeout.timed_out() && !*released {
                    return Err(WorkerError::Image("test preparation gate timed out".into()));
                }
            }
            Ok(())
        }
    }

    impl SandboxInstance for WorldFakeInstance {
        fn release_image(&self) -> Result<()> {
            self.calls
                .lock()
                .unwrap()
                .push(format!("release_image:{}", self.name));
            let world = self.world.lock().unwrap();
            let vm = &world[&self.name];
            assert!(
                !vm.running,
                "image release must follow confirmed termination"
            );
            if vm.image_release_fails {
                return Err(WorkerError::Image("test mount is still busy".into()));
            }
            Ok(())
        }

        fn try_connect_existing(&self) -> bool {
            self.calls
                .lock()
                .unwrap()
                .push(format!("probe:{}", self.name));
            self.world
                .lock()
                .unwrap()
                .get(&self.name)
                .map(|vm| vm.running && !vm.agent_unreachable)
                .unwrap_or(false)
        }

        fn validate_reuse(&self, _spec: &SandboxSpec) -> Result<()> {
            Ok(())
        }

        fn provision(
            &self,
            _spec: &SandboxSpec,
            on_boot: Option<Box<dyn FnOnce(Option<u32>) + Send>>,
        ) -> Result<()> {
            self.prepare()?;
            self.world
                .lock()
                .unwrap()
                .entry(self.name.clone())
                .or_default();
            self.calls
                .lock()
                .unwrap()
                .push(format!("start:{}", self.name));
            let (hang, boot_pid) = self
                .world
                .lock()
                .unwrap()
                .get(&self.name)
                .map(|vm| (vm.start_hang_secs, vm.boot_pid))
                .unwrap_or((0, None));
            if let Some(on_boot) = on_boot {
                on_boot(boot_pid);
            }
            if hang > 0 {
                std::thread::sleep(Duration::from_secs(hang));
            }
            self.world
                .lock()
                .unwrap()
                .get_mut(&self.name)
                .unwrap()
                .running = true;
            self.calls
                .lock()
                .unwrap()
                .push(format!("ready:{}", self.name));
            Ok(())
        }

        fn reconnect(&self, _spec: &SandboxSpec) -> Result<()> {
            self.prepare()?;
            self.calls
                .lock()
                .unwrap()
                .push(format!("ready:{}", self.name));
            Ok(())
        }

        fn stop(&self) -> Result<()> {
            self.calls
                .lock()
                .unwrap()
                .push(format!("stop:{}", self.name));
            let mut world = self.world.lock().unwrap();
            let vm = world.entry(self.name.clone()).or_default();
            if vm.stop_fails {
                return Err(WorkerError::SandboxRuntime {
                    runtime: "fake",
                    detail: "simulated stop failure".into(),
                });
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

        fn cleanup_storage(&self) -> Result<()> {
            self.calls
                .lock()
                .unwrap()
                .push(format!("cleanup_storage:{}", self.name));
            Ok(())
        }

        fn detach(&self) {
            self.calls
                .lock()
                .unwrap()
                .push(format!("detach:{}", self.name));
        }
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    static TEMP_COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

    fn temp_counter() -> u64 {
        TEMP_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    }

    fn make_spec(id: &str, assignment: &str) -> (SandboxSpec, PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-rootfs-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        std::fs::create_dir_all(&dir).expect("create rootfs dir");
        let spec = SandboxSpec {
            instance_id: crate::config::InstanceId::from(id),
            assignment_id: crate::config::AssignmentId::from(assignment),
            runtime: SandboxRuntime::default(),
            isolation: crate::IsolationProfile::Standard,
            image: ImageRef::RootfsDir(dir.clone()),
            resources: ResourceSpec::default(),
            service: None,
            lifetime: Duration::from_secs(3600),
            warn_ahead: std::time::Duration::from_secs(300),
        };
        (spec, dir)
    }

    fn make_service_spec(id: &str, assignment: &str) -> (SandboxSpec, PathBuf) {
        let (mut spec, dir) = make_spec(id, assignment);
        spec.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: None, // the supervisor allocates it
        });
        (spec, dir)
    }

    /// A manifest store that succeeds for the first `ok_saves` saves, then
    /// fails — to separate the start-flush *gate* (a failed flush before the
    /// sandbox boots refuses the start) from the tick-flush *retry* (a failed
    /// flush after the fact keeps the dirty flag and retries next tick).
    struct FlakyManifestStore {
        remaining_ok: Mutex<usize>,
    }
    impl FlakyManifestStore {
        fn new(ok_saves: usize) -> Self {
            Self {
                remaining_ok: Mutex::new(ok_saves),
            }
        }
    }
    impl ManifestStore for FlakyManifestStore {
        fn load(&self) -> Result<Vec<SandboxRecord>> {
            Ok(vec![])
        }
        fn save(&self, _records: &[SandboxRecord]) -> Result<()> {
            let mut remaining = self.remaining_ok.lock().unwrap();
            if *remaining > 0 {
                *remaining -= 1;
                Ok(())
            } else {
                Err(WorkerError::Manifest {
                    path: "flaky".to_string(),
                    detail: "simulated save failure".to_string(),
                })
            }
        }
    }

    /// Hands the supervisor a preloaded manifest; only the runtime-mismatch
    /// guards need it.
    #[cfg(feature = "smolvm")]
    struct LoadedManifestStore(Vec<SandboxRecord>);

    #[cfg(feature = "smolvm")]
    impl ManifestStore for LoadedManifestStore {
        fn load(&self) -> Result<Vec<SandboxRecord>> {
            Ok(self.0.clone())
        }

        fn save(&self, _records: &[SandboxRecord]) -> Result<()> {
            Ok(())
        }
    }

    fn make_supervisor(
        backend: Arc<WorldFakeBackend>,
        config: Option<SupervisorConfig>,
    ) -> (SandboxSupervisor, StopGuardStore) {
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-guards-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let guards = StopGuardStore::new(dir);
        make_supervisor_with_guards_config(backend, guards, config)
    }

    fn make_supervisor_with_guards(
        backend: Arc<WorldFakeBackend>,
        guards: StopGuardStore,
    ) -> (SandboxSupervisor, StopGuardStore) {
        make_supervisor_with_guards_config(backend, guards, None)
    }

    fn make_supervisor_with_guards_config(
        backend: Arc<WorldFakeBackend>,
        guards: StopGuardStore,
        config: Option<SupervisorConfig>,
    ) -> (SandboxSupervisor, StopGuardStore) {
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-manifest-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let store = crate::manifest::JsonFileManifestStore::new(dir.join("manifest.json"));
        let config = config.unwrap_or(SupervisorConfig {
            runtime: SandboxRuntime::default(),
            inactivity_timeout: Duration::from_secs(3600),
            provisioning_timeout: Duration::from_millis(500),
            stop_policy: StopPolicy {
                confirm_timeout: Duration::from_millis(300),
                poll_interval: Duration::from_millis(20),
            },
            capacity: CapacityBudget::default(),
            max_lifetime: Duration::from_secs(3 * 3600),
            port_range_start: crate::config::PORT_RANGE_START,
            port_range_size: crate::config::PORT_RANGE_SIZE,
        });
        let supervisor = SandboxSupervisor::new(backend, guards.clone(), config, Box::new(store))
            .expect("a valid config");
        (supervisor, guards)
    }

    /// Start and wait for the provisioning thread to resolve (test
    /// convenience; the worker loop calls `poll_completions`). A
    /// reconnect (existing running sandbox) returns immediately.
    fn start_and_wait(supervisor: &mut SandboxSupervisor, spec: SandboxSpec) -> SandboxInfo {
        let info = supervisor.start(spec).expect("start accepted");
        let id = info.record.spec.instance_id.clone();
        if info.record.state == SandboxState::Starting {
            wait_until_resolved(supervisor, &id);
        }
        supervisor.info(&id).expect("record exists")
    }

    /// Restart and wait for the fresh incarnation to resolve (the stop
    /// phase `Stopping` → the start phase `Starting` → `Running`).
    fn restart_and_wait(supervisor: &mut SandboxSupervisor, instance_id: &str) -> SandboxInfo {
        let id = crate::config::InstanceId::from(instance_id);
        supervisor.restart(&id).expect("restart accepted");
        wait_until_resolved(supervisor, &id)
    }

    /// Stop and wait for the confirmed stop to resolve.
    fn stop_and_wait(supervisor: &mut SandboxSupervisor, instance_id: &str) {
        let id = crate::config::InstanceId::from(instance_id);
        supervisor.stop(&id).expect("stop accepted");
        wait_until_resolved(supervisor, &id);
    }

    /// Destroy and wait for the confirmed destroy to resolve.
    fn destroy_and_wait(supervisor: &mut SandboxSupervisor, instance_id: &str) {
        let id = crate::config::InstanceId::from(instance_id);
        supervisor.destroy(&id).expect("destroy accepted");
        wait_until_resolved(supervisor, &id);
    }

    fn wait_until_resolved(
        supervisor: &mut SandboxSupervisor,
        instance_id: &crate::config::InstanceId,
    ) -> SandboxInfo {
        for _ in 0..1000 {
            supervisor.poll_completions();
            let state = supervisor
                .list()
                .into_iter()
                .find(|record| record.instance_id() == instance_id)
                .expect("record exists")
                .state;
            if state != SandboxState::Starting && state != SandboxState::Stopping {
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
    fn blocked_image_preparation_does_not_block_other_starts_or_stops() {
        let (backend, world, calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let gate = Arc::new((Mutex::new(false), std::sync::Condvar::new()));
        world.lock().unwrap().insert(
            "slow-image".into(),
            WorldVm {
                preparation_gate: Some(Arc::clone(&gate)),
                ..WorldVm::default()
            },
        );
        let (slow, slow_dir) = make_spec("slow-image", "assignment");
        let (fast, fast_dir) = make_spec("cached-image", "assignment");
        supervisor.start(slow).unwrap();
        for _ in 0..200 {
            if calls
                .lock()
                .unwrap()
                .iter()
                .any(|c| c == "prepare:slow-image")
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(
            calls
                .lock()
                .unwrap()
                .iter()
                .any(|c| c == "prepare:slow-image")
        );
        let fast_state = start_and_wait(&mut supervisor, fast).record.state;
        stop_and_wait(&mut supervisor, "cached-image");
        let stopped_state = supervisor
            .info(&"cached-image".into())
            .unwrap()
            .record
            .state;
        let slow_state = supervisor.info(&"slow-image".into()).unwrap().record.state;
        *gate.0.lock().unwrap() = true;
        gate.1.notify_all();
        let completed = wait_until_resolved(&mut supervisor, &"slow-image".into());
        assert_eq!(fast_state, SandboxState::Running);
        assert_eq!(stopped_state, SandboxState::Stopped);
        assert_eq!(slow_state, SandboxState::Starting);
        assert_eq!(completed.record.state, SandboxState::Running);
        destroy_and_wait(&mut supervisor, "slow-image");
        std::fs::remove_dir_all(slow_dir).unwrap();
        std::fs::remove_dir_all(fast_dir).unwrap();
    }

    #[test]
    fn start_registers_running_and_allocates_port() {
        let (backend, _world, calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_service_spec("vm-port", "assign-a");

        let info = start_and_wait(&mut supervisor, spec);
        assert!(info.alive);
        assert_eq!(info.record.state, SandboxState::Running);
        let port = info.record.host_port().expect("a service spec gets a port");
        assert!(
            crate::config::is_in_port_range(port),
            "port {port} in the reserved range"
        );
        assert!(calls.lock().unwrap().contains(&"start:vm-port".to_string()));
        assert!(supervisor.drain_events().contains(&SandboxEvent::Started {
            instance_id: crate::config::InstanceId::from("vm-port"),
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
        // process other work while the provisioning thread runs. (The
        // thread's completion is a scheduling matter — not asserted;
        // the non-blocking contract is the `Starting` state returned
        // here, plus the second start below being accepted while the
        // first is in flight.)
        let info = supervisor.start(spec).expect("start accepted");
        assert_eq!(info.record.state, SandboxState::Starting);
        assert!(!info.alive, "not alive yet");

        // A start of another sandbox while the first is in flight (the point
        // of the design).
        let (spec2, dir2) = make_spec("vm-nb2", "assign-a");
        let info2 = supervisor.start(spec2).expect("second start accepted");
        assert_eq!(info2.record.state, SandboxState::Starting);

        // Both resolve via the completion poll.
        for _ in 0..1000 {
            supervisor.poll_completions();
            let states: Vec<SandboxState> = supervisor
                .list()
                .into_iter()
                .map(|record| record.state)
                .collect();
            if !states.contains(&SandboxState::Starting) {
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        let events = supervisor.drain_events();
        assert!(
            events.contains(&SandboxEvent::Started {
                instance_id: crate::config::InstanceId::from("vm-nb"),
                incarnation: 1
            }) && events.contains(&SandboxEvent::Started {
                instance_id: crate::config::InstanceId::from("vm-nb2"),
                incarnation: 1
            }),
            "both starts resolved: {events:?}"
        );
        let world = world.lock().unwrap();
        assert!(
            world
                .get(&crate::config::InstanceId::from("vm-nb"))
                .map(|vm| vm.running)
                .unwrap_or(false)
                && world
                    .get(&crate::config::InstanceId::from("vm-nb2"))
                    .map(|vm| vm.running)
                    .unwrap_or(false)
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
        assert_eq!(starts, 1, "exactly one sandbox started");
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
            .expect_err("a stopped sandbox refuses a plain start");
        assert!(
            matches!(error, WorkerError::SandboxUnavailable { .. }),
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
        assert!(
            guards
                .load(&crate::config::InstanceId::from("vm-guard"))
                .unwrap()
                .is_some(),
            "guard written"
        );
        // In-process, the registry check blocks first with the more
        // actionable "use restart".
        let error = supervisor
            .start(spec.clone())
            .expect_err("a stopped sandbox refuses a plain start");
        assert!(
            matches!(error, WorkerError::SandboxUnavailable { .. }),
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
            SandboxState::Running,
            "the fresh sandbox is running"
        );
        assert_eq!(info.record.incarnation, 1, "a fresh incarnation");
        assert!(
            guards
                .load(&crate::config::InstanceId::from("vm-guard"))
                .unwrap()
                .is_none(),
            "the orphaned guard is cleared"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn start_rejects_empty_ids() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (mut spec, dir) = make_spec("vm-empty", "assign-a");
        spec.instance_id = crate::config::InstanceId::new("");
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
            .entry(crate::config::InstanceId::from("vm-hang"))
            .or_insert_with(WorldVm::default)
            .start_hang_secs = 2;

        // Non-blocking: the start is accepted and returns `Starting`.
        let info = supervisor.start(spec.clone()).expect("start accepted");
        assert_eq!(info.record.state, SandboxState::Starting);

        // Before the timeout: still Starting.
        assert!(
            supervisor.tick().is_empty(),
            "no backstop before the timeout"
        );

        // Past the provisioning timeout: the tick backstop fails the start
        // (the port stays allocated — a late completion may still arrive).
        std::thread::sleep(Duration::from_millis(700));
        let events = supervisor.tick();
        assert!(
            events.iter().any(|event| matches!(
                event,
                SandboxEvent::Failed { instance_id, .. } if instance_id.as_str() == "vm-hang"
            )),
            "the backstop fails the hung start: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-hang")
            .unwrap();
        assert_eq!(record.state, SandboxState::Failed, "record is Failed");

        // The hung thread eventually completes (late completion): its sandbox is
        // stopped, not adopted.
        std::thread::sleep(Duration::from_millis(2500));
        supervisor.poll_completions();
        assert!(
            !world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-hang"))
                .unwrap()
                .running,
            "the late start's sandbox is stopped"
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
                max_sandboxes: 1,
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
            .expect_err("the second sandbox is refused");
        assert!(
            matches!(error, WorkerError::CapacityExceeded { .. }),
            "{error}"
        );
        assert!(
            supervisor
                .drain_events()
                .contains(&SandboxEvent::CapacityRefused {
                    instance_id: crate::config::InstanceId::from("vm-cap-b")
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
                max_memory_mib: 512,   // one 512 MiB sandbox fits the per-sandbox cap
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
            .expect_err("the second sandbox is refused");
        assert!(
            matches!(error, WorkerError::CapacityExceeded { .. }),
            "{error}"
        );
        std::fs::remove_dir_all(&dir_a).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }

    #[test]
    fn storage_capacity_includes_the_writable_overlay() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let config = SupervisorConfig {
            capacity: CapacityBudget {
                max_storage_gib: 3,
                total_storage_gib: 3,
                ..CapacityBudget::default()
            },
            ..SupervisorConfig::default()
        };
        let (mut supervisor, _guards) = make_supervisor(backend, Some(config));
        let (spec, dir) = make_spec("vm-storage-overlay", "assign-a");

        let error = supervisor
            .start(spec)
            .expect_err("the 2 GiB disk plus 2 GiB overlay exceed a 3 GiB cap");
        assert!(
            matches!(error, WorkerError::CapacityExceeded { .. }),
            "{error}"
        );
        std::fs::remove_dir_all(&dir).ok();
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
            !world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-stop"))
                .unwrap()
                .running,
            "sandbox is gone"
        );
        assert!(
            guards
                .load(&crate::config::InstanceId::from("vm-stop"))
                .unwrap()
                .is_some(),
            "guard written"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-stop")
            .unwrap();
        assert_eq!(record.state, SandboxState::Stopped);
        assert_eq!(record.stop_reason, Some(StopReason::Stopped));
        assert!(
            !record.counts_toward_capacity(),
            "a stopped sandbox releases capacity"
        );
        assert_eq!(
            supervisor
                .list()
                .into_iter()
                .find(|record| record.instance_id().as_str() == "vm-stop")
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
        world
            .lock()
            .unwrap()
            .get_mut(&crate::config::InstanceId::from("vm-uc"))
            .unwrap()
            .stop_blocks = true;

        // Non-blocking: the stop is accepted; the thread's confirmation
        // times out and the record reverts to `Running` (`StopFailed`).
        supervisor
            .stop(&crate::config::InstanceId::from("vm-uc"))
            .expect("stop accepted");
        wait_until_resolved(&mut supervisor, &crate::config::InstanceId::from("vm-uc"));
        let events = supervisor.drain_events();
        assert!(
            events.iter().any(|event| matches!(
                event,
                SandboxEvent::StopFailed { instance_id, .. } if instance_id.as_str() == "vm-uc"
            )),
            "StopFailed emitted: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-uc")
            .unwrap();
        assert_eq!(
            record.state,
            SandboxState::Running,
            "reverted, stays reserved"
        );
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
        supervisor
            .stop(&crate::config::InstanceId::from("vm-stop-busy"))
            .expect("stop accepted");
        // While the stop is in flight (`Stopping`): a second stop, a
        // plain start, and a restart are all refused.
        let error = supervisor
            .stop(&crate::config::InstanceId::from("vm-stop-busy"))
            .expect_err("a double stop is refused");
        assert!(
            matches!(error, WorkerError::SandboxUnavailable { .. }),
            "{error}"
        );
        let error = supervisor
            .start(spec.clone())
            .expect_err("a start on a stopping sandbox is refused");
        assert!(
            matches!(error, WorkerError::SandboxUnavailable { .. }),
            "{error}"
        );
        let error = supervisor
            .restart(&crate::config::InstanceId::from("vm-stop-busy"))
            .expect_err("a restart on a stopping sandbox is refused");
        assert!(
            matches!(error, WorkerError::SandboxUnavailable { .. }),
            "{error}"
        );
        // Wait for the in-flight stop to resolve (no re-issue).
        wait_until_resolved(
            &mut supervisor,
            &crate::config::InstanceId::from("vm-stop-busy"),
        );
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
            .stop(&crate::config::InstanceId::from("vm-stop-done"))
            .expect_err("a stopped sandbox has nothing to stop");
        assert!(
            matches!(error, WorkerError::SandboxUnavailable { .. }),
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
        // The sandbox dies out-of-band; tick marks it `Died` (reserved).
        world
            .lock()
            .unwrap()
            .get_mut(&crate::config::InstanceId::from("vm-died-stop"))
            .unwrap()
            .running = false;
        supervisor.tick();
        // The cleanup path: a dead sandbox can be stopped (absence
        // confirmation + guard + release) without a restart.
        stop_and_wait(&mut supervisor, "vm-died-stop");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-died-stop")
            .unwrap();
        assert_eq!(record.state, SandboxState::Stopped);
        assert!(
            !record.counts_toward_capacity(),
            "the reservation is released"
        );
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
            .get_mut(&crate::config::InstanceId::from("vm-stop-lost"))
            .unwrap()
            .stop_hang_secs = 2;

        supervisor
            .stop(&crate::config::InstanceId::from("vm-stop-lost"))
            .expect("stop accepted");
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
                SandboxEvent::StopFailed { instance_id, .. } if instance_id.as_str() == "vm-stop-lost"
            )),
            "the backstop reverts the stuck stop: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-stop-lost")
            .unwrap();
        assert_eq!(
            record.state,
            SandboxState::Running,
            "reverted to the pre-stop state"
        );
        assert!(record.counts_toward_capacity(), "still reserved");

        // The (slow) stop thread eventually completes: a confirmed stop
        // is idempotent — the late completion completes the stop
        // (guard + `Stopped`).
        std::thread::sleep(Duration::from_millis(1500));
        supervisor.poll_completions();
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-stop-lost")
            .unwrap();
        assert_eq!(
            record.state,
            SandboxState::Stopped,
            "the late stop completes"
        );
        assert!(
            guards
                .load(&crate::config::InstanceId::from("vm-stop-lost"))
                .unwrap()
                .is_some(),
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
            .find(|record| record.instance_id().as_str() == "vm-restart-stopped")
            .unwrap();
        assert_eq!(record.state, SandboxState::Running);
        assert_eq!(record.incarnation, 2, "a fresh incarnation");
        assert!(
            world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-restart-stopped"))
                .unwrap()
                .running,
            "the new sandbox is running"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn image_cleanup_failure_retains_storage_and_destroy_is_retryable() {
        let (backend, world, calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("busy-image", "assignment");
        start_and_wait(&mut supervisor, spec);
        let id = crate::InstanceId::from("busy-image");
        world
            .lock()
            .unwrap()
            .get_mut(&id)
            .unwrap()
            .image_release_fails = true;
        destroy_and_wait(&mut supervisor, id.as_str());
        let record = supervisor.info(&id).unwrap().record;
        assert_eq!(record.cleanup, CleanupState::Intact);
        assert!(record.counts_toward_capacity());
        assert!(
            !calls
                .lock()
                .unwrap()
                .iter()
                .any(|c| c == "cleanup_storage:busy-image")
        );
        world
            .lock()
            .unwrap()
            .get_mut(&id)
            .unwrap()
            .image_release_fails = false;
        destroy_and_wait(&mut supervisor, id.as_str());
        assert_eq!(
            supervisor.info(&id).unwrap().record.cleanup,
            CleanupState::Removed
        );
        let calls = calls.lock().unwrap();
        let released = calls
            .iter()
            .rposition(|c| c == "release_image:busy-image")
            .unwrap();
        let wiped = calls
            .iter()
            .position(|c| c == "cleanup_storage:busy-image")
            .unwrap();
        assert!(released < wiped);
        std::fs::remove_dir_all(dir).unwrap();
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
            .find(|record| record.instance_id().as_str() == "vm-destroy")
            .unwrap();
        assert_eq!(record.state, SandboxState::Stopped);
        assert_eq!(record.cleanup, CleanupState::Removed, "storage wiped");
        assert!(
            calls
                .lock()
                .unwrap()
                .contains(&"cleanup_storage:vm-destroy".to_string()),
            "the storage wipe happened"
        );
        let guard = guards
            .load(&crate::config::InstanceId::from("vm-destroy"))
            .unwrap()
            .unwrap();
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
            guards
                .load(&crate::config::InstanceId::from("vm-restart"))
                .unwrap()
                .is_some(),
            "guard present"
        );

        restart_and_wait(&mut supervisor, "vm-restart");

        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-restart")
            .unwrap();
        assert_eq!(record.state, SandboxState::Running);
        assert_eq!(record.incarnation, 2, "a fresh incarnation");
        assert!(
            guards
                .load(&crate::config::InstanceId::from("vm-restart"))
                .unwrap()
                .is_none(),
            "the restart cleared the guard"
        );
        assert!(
            world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-restart"))
                .unwrap()
                .running,
            "the new sandbox is running"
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
            .find(|record| record.instance_id().as_str() == "vm-restart-run")
            .unwrap();
        assert_eq!(record.state, SandboxState::Running);
        assert_eq!(record.incarnation, 2);
        assert!(
            world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-restart-run"))
                .unwrap()
                .running
        );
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
            .find(|record| record.instance_id().as_str() == "vm-activity")
            .unwrap()
            .created_at;
        std::thread::sleep(Duration::from_millis(30));
        supervisor
            .note_activity(&crate::config::InstanceId::from("vm-activity"))
            .expect("note activity");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-activity")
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
            .note_activity(&crate::config::InstanceId::from("vm-activity2"))
            .expect_err("a stopped sandbox refuses note_activity");
        assert!(
            matches!(error, WorkerError::SandboxUnavailable { .. }),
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
        world
            .lock()
            .unwrap()
            .get_mut(&crate::config::InstanceId::from("vm-died"))
            .unwrap()
            .running = false;

        let events = supervisor.tick();
        assert!(
            events.contains(&SandboxEvent::Died {
                instance_id: crate::config::InstanceId::from("vm-died")
            }),
            "a Died event is emitted: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-died")
            .unwrap();
        assert_eq!(record.state, SandboxState::Died);
        assert_eq!(record.stop_reason, Some(StopReason::Died));
        assert!(
            record.counts_toward_capacity(),
            "a dead sandbox stays reserved"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn tick_keeps_a_running_vm_with_a_busy_agent_running() {
        // Regression: the liveness probe is the sandbox's *process* (the pid
        // file), not the guest agent's vsock reachability. A sandbox whose
        // agent is busy/unreachable is still alive — marking it `Died`
        // would let a `provision` command restart (kill) a running sandbox.
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-busy", "assign-a");

        start_and_wait(&mut supervisor, spec.clone());
        // The agent goes unreachable (busy); the sandbox's process is alive.
        world
            .lock()
            .unwrap()
            .get_mut(&crate::config::InstanceId::from("vm-busy"))
            .unwrap()
            .agent_unreachable = true;

        supervisor.tick();
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-busy")
            .unwrap();
        assert_eq!(
            record.state,
            SandboxState::Running,
            "a busy agent is not a dead sandbox"
        );
        // An idempotent provision reconnects — it does not restart (kill)
        // the running sandbox.
        let info = supervisor
            .start(spec)
            .expect("an idempotent start reconnects");
        assert_eq!(info.record.state, SandboxState::Running, "no false restart");
        assert_eq!(info.record.incarnation, 1, "the same incarnation");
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
        wait_until_resolved(
            &mut supervisor,
            &crate::config::InstanceId::from("vm-lifetime"),
        );
        let events = supervisor.drain_events();
        assert!(
            events.iter().any(|event| matches!(
                event,
                SandboxEvent::Destroyed {
                    reason: StopReason::LifetimeExpired,
                    ..
                }
            )),
            "a lifetime-expired destroy is emitted: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-lifetime")
            .unwrap();
        assert_eq!(record.state, SandboxState::Stopped);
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
        wait_until_resolved(
            &mut supervisor,
            &crate::config::InstanceId::from("vm-inactive"),
        );
        let events = supervisor.drain_events();
        assert!(
            events.iter().any(|event| matches!(
                event,
                SandboxEvent::Destroyed {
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
        assert!(
            events.is_empty(),
            "no events for a healthy sandbox: {events:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-healthy")
            .unwrap();
        assert_eq!(record.state, SandboxState::Running);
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
            .get_mut(&crate::config::InstanceId::from("vm-recover-b"))
            .unwrap()
            .running = false;
        world.lock().unwrap().insert(
            crate::config::InstanceId::from("orphan-vm"),
            WorldVm {
                running: true,
                ..WorldVm::default()
            },
        );

        let report = supervisor.recover().expect("recover");
        assert!(
            report
                .readopted
                .contains(&crate::config::InstanceId::from("vm-recover-a")),
            "A re-adopted"
        );
        assert!(
            report
                .confirmed_gone
                .contains(&crate::config::InstanceId::from("vm-recover-b")),
            "B confirmed gone"
        );
        assert!(
            report
                .quarantined
                .contains(&crate::config::InstanceId::from("orphan-vm")),
            "the orphan is quarantined"
        );
        // The orphan is left untouched.
        assert!(
            world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("orphan-vm"))
                .unwrap()
                .running,
            "the orphan is left running"
        );
        let record_b = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-recover-b")
            .unwrap();
        assert_eq!(record_b.state, SandboxState::Died, "B is marked dead");
        std::fs::remove_dir_all(&dir_a).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }

    #[test]
    fn recover_resolves_an_orphaned_starting_record() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-recover-starting", "assign-a");

        // Simulate a worker restart mid-provisioning: the start is in
        // flight (the thread hangs), the boot subprocess is alive (a real
        // `sleep` process stands in for it), and the sandbox is not running.
        let mut boot = std::process::Command::new("sleep")
            .arg("30")
            .spawn()
            .expect("spawn the fake boot process");
        let boot_pid = boot.id();
        world
            .lock()
            .unwrap()
            .entry(crate::config::InstanceId::from("vm-recover-starting"))
            .or_default()
            .boot_pid = Some(boot_pid);
        world
            .lock()
            .unwrap()
            .get_mut(&crate::config::InstanceId::from("vm-recover-starting"))
            .unwrap()
            .start_hang_secs = 1;
        supervisor.start(spec).expect("start accepted");
        // Let the boot-pid report land in the record (it is also in the
        // fake's world, so `boot_pid()` works even without it).
        std::thread::sleep(Duration::from_millis(50));

        let report = supervisor.recover().expect("recover");
        assert!(
            report
                .confirmed_gone
                .iter()
                .any(|id| id.as_str() == "vm-recover-starting"),
            "the orphaned start is resolved: {report:?}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-recover-starting")
            .unwrap();
        assert_eq!(
            record.state,
            SandboxState::Failed,
            "orphaned start is Failed"
        );
        assert!(
            !record.counts_toward_capacity(),
            "the reservation is released"
        );
        // The orphaned boot was killed (a late boot must not start an
        // untracked sandbox on a released port). Reap it first — a zombie
        // still passes `kill(pid, 0)`.
        let _ = boot.wait();
        assert!(
            !crate::is_pid_alive(boot_pid),
            "the orphaned boot is killed"
        );

        // The (hung) provisioning thread eventually completes: a late
        // completion must not adopt the sandbox — its drop stops it
        // (fail-closed).
        for _ in 0..1000 {
            supervisor.poll_completions();
            let state = supervisor
                .list()
                .into_iter()
                .find(|record| record.instance_id().as_str() == "vm-recover-starting")
                .unwrap()
                .state;
            if state != SandboxState::Starting {
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(
            !world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-recover-starting"))
                .unwrap()
                .running,
            "the late completion's drop stopped the sandbox (fail-closed)"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn recover_adopts_a_running_vm_with_full_fidelity() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-manifest-fidelity-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let config = || SupervisorConfig {
            runtime: SandboxRuntime::default(),
            inactivity_timeout: Duration::from_secs(3600),
            provisioning_timeout: Duration::from_millis(500),
            stop_policy: StopPolicy {
                confirm_timeout: Duration::from_millis(300),
                poll_interval: Duration::from_millis(20),
            },
            capacity: CapacityBudget::default(),
            max_lifetime: Duration::from_secs(3 * 3600),
            port_range_start: crate::config::PORT_RANGE_START,
            port_range_size: crate::config::PORT_RANGE_SIZE,
        };

        // The "previous worker": start a sandbox, extend it, note activity.
        let mut previous = SandboxSupervisor::new(
            backend.clone(),
            StopGuardStore::new(dir.join("stop-guards")),
            config(),
            Box::new(crate::manifest::JsonFileManifestStore::new(
                dir.join("manifest.json"),
            )),
        )
        .expect("previous worker");
        let (spec, vm_dir) = make_spec("vm-fidelity", "assign-a");
        start_and_wait(&mut previous, spec);
        previous
            .extend(
                &crate::config::InstanceId::from("vm-fidelity"),
                Duration::from_secs(600),
            )
            .expect("extend");
        previous
            .note_activity(&crate::config::InstanceId::from("vm-fidelity"))
            .expect("note activity");
        previous.poll_completions();
        // The "worker crash": the supervisor (and its threads) die; the
        // manifest + the running sandbox survive.
        drop(previous);

        // The "restarted worker": load the manifest, recover.
        let mut restarted = SandboxSupervisor::new(
            backend.clone(),
            StopGuardStore::new(dir.join("stop-guards")),
            config(),
            Box::new(crate::manifest::JsonFileManifestStore::new(
                dir.join("manifest.json"),
            )),
        )
        .expect("restarted worker");
        let report = restarted.recover().expect("recover");
        assert!(
            report
                .readopted
                .iter()
                .any(|id| id.as_str() == "vm-fidelity"),
            "re-adopted with full fidelity: {report:?}"
        );
        let record = restarted
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-fidelity")
            .unwrap();
        assert_eq!(record.state, SandboxState::Running);
        assert!(record.extended_deadline.is_some(), "the extension survived");
        assert!(record.counts_toward_capacity(), "the reservation survived");
        std::fs::remove_dir_all(&vm_dir).ok();
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn extend_moves_the_deadline_and_refuses_past_the_cap() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-extend", "assign-a");

        start_and_wait(&mut supervisor, spec);
        // Within the cap: accepted, the deadline moves, the warning
        // re-arms for the new window.
        supervisor
            .extend(
                &crate::config::InstanceId::from("vm-extend"),
                Duration::from_secs(600),
            )
            .expect("within the cap");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-extend")
            .unwrap();
        assert!(
            record.extended_deadline.is_some(),
            "the extension is recorded"
        );
        assert!(
            supervisor
                .drain_events()
                .iter()
                .any(|event| matches!(event, SandboxEvent::Extended { .. })),
            "Extended event"
        );
        // Past the cap (3 h test cap; 1 h lifetime + 9 h push): refused,
        // no clamping, the event signals restart is the only path.
        let error = supervisor
            .extend(
                &crate::config::InstanceId::from("vm-extend"),
                Duration::from_secs(9 * 3600),
            )
            .expect_err("past the cap is refused");
        assert!(
            matches!(error, WorkerError::LifetimeCapExceeded { .. }),
            "{error}"
        );
        assert!(
            supervisor
                .drain_events()
                .iter()
                .any(|event| matches!(event, SandboxEvent::LifetimeExtensionRefused { .. })),
            "LifetimeExtensionRefused event"
        );
        // The refused extension did not move the deadline.
        let before = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-extend")
            .unwrap()
            .extended_deadline
            .unwrap();
        assert_eq!(
            before,
            record.extended_deadline.unwrap(),
            "deadline unchanged"
        );
        // A non-reserved state refuses an extension.
        stop_and_wait(&mut supervisor, "vm-extend");
        let error = supervisor
            .extend(
                &crate::config::InstanceId::from("vm-extend"),
                Duration::from_secs(60),
            )
            .expect_err("a stopped sandbox refuses an extension");
        assert!(
            matches!(error, WorkerError::SandboxUnavailable { .. }),
            "{error}"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn tick_warns_once_per_window_and_an_extension_rearms_it() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (mut spec, dir) = make_spec("vm-warn", "assign-a");
        spec.lifetime = Duration::from_secs(3); // dies soon
        spec.warn_ahead = Duration::from_secs(60); // warn window: the whole life

        start_and_wait(&mut supervisor, spec);
        // Within the warn window: the warning fires — once.
        let events = supervisor.tick();
        assert!(
            events.iter().any(|event| matches!(
                event,
                SandboxEvent::LifetimeWarning { instance_id, .. } if instance_id.as_str() == "vm-warn"
            )),
            "warns within the window: {events:?}"
        );
        let events = supervisor.tick();
        assert!(
            !events
                .iter()
                .any(|event| matches!(event, SandboxEvent::LifetimeWarning { .. })),
            "once per window: {events:?}"
        );
        // An extension moves the deadline: the warning re-arms (a 50 s
        // push keeps the new deadline inside the 60 s warn window).
        supervisor
            .extend(
                &crate::config::InstanceId::from("vm-warn"),
                Duration::from_secs(50),
            )
            .expect("extend");
        let events = supervisor.tick();
        assert!(
            events
                .iter()
                .any(|event| matches!(event, SandboxEvent::LifetimeWarning { .. })),
            "re-armed after the extension: {events:?}"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn an_extension_moves_the_deadline_destroy() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (mut spec, dir) = make_spec("vm-extend-deadline", "assign-a");
        spec.lifetime = Duration::from_secs(1); // expires at once
        spec.warn_ahead = Duration::from_secs(0);

        start_and_wait(&mut supervisor, spec);
        // The extension moves the deadline past now: no destroy yet.
        supervisor
            .extend(
                &crate::config::InstanceId::from("vm-extend-deadline"),
                Duration::from_secs(3600),
            )
            .expect("extend");
        let events = supervisor.tick();
        assert!(
            !events
                .iter()
                .any(|event| matches!(event, SandboxEvent::Destroyed { .. })),
            "the extended deadline holds: {events:?}"
        );
        assert_eq!(
            supervisor
                .list()
                .into_iter()
                .find(|record| record.instance_id().as_str() == "vm-extend-deadline")
                .unwrap()
                .state,
            SandboxState::Running,
            "still running after the extension"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn a_start_refuses_a_lifetime_above_the_worker_cap() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (mut spec, dir) = make_spec("vm-cap-start", "assign-a");
        spec.lifetime = Duration::from_secs(4 * 3600); // above the 3 h test cap
        let error = supervisor
            .start(spec)
            .expect_err("above the worker cap is refused");
        assert!(matches!(error, WorkerError::InvalidSpec(_)), "{error}");
        assert!(supervisor.list().is_empty(), "nothing was admitted");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn a_corrupt_manifest_fails_open_with_an_event() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-manifest-corrupt-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        std::fs::create_dir_all(&dir).expect("dir");
        std::fs::write(dir.join("manifest.json"), "{ not json").expect("write");
        let store = crate::manifest::JsonFileManifestStore::new(dir.join("manifest.json"));
        let supervisor = SandboxSupervisor::new(
            backend,
            StopGuardStore::new(dir.join("stop-guards")),
            SupervisorConfig {
                runtime: SandboxRuntime::default(),
                inactivity_timeout: Duration::from_secs(3600),
                provisioning_timeout: Duration::from_millis(500),
                stop_policy: StopPolicy {
                    confirm_timeout: Duration::from_millis(300),
                    poll_interval: Duration::from_millis(20),
                },
                capacity: CapacityBudget::default(),
                max_lifetime: Duration::from_secs(3 * 3600),
                port_range_start: crate::config::PORT_RANGE_START,
                port_range_size: crate::config::PORT_RANGE_SIZE,
            },
            Box::new(store),
        )
        .expect("fail-open: construction succeeds");
        let mut supervisor = supervisor;
        assert!(
            supervisor
                .drain_events()
                .iter()
                .any(|event| matches!(event, SandboxEvent::ManifestLoadFailed { .. })),
            "the corruption is reported"
        );
        assert!(supervisor.list().is_empty(), "empty registry");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn a_manifest_save_failure_keeps_the_dirty_flag_and_reports() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-manifest-savefail-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        std::fs::create_dir_all(&dir).expect("dir");
        // Succeeds for the first two saves (the start-flush gate + the
        // `poll_completions` flush), then fails — so the start succeeds and
        // the *tick* flush is what fails (the retry-under-test).
        let supervisor = SandboxSupervisor::new(
            backend,
            StopGuardStore::new(dir.join("stop-guards")),
            SupervisorConfig {
                runtime: SandboxRuntime::default(),
                inactivity_timeout: Duration::from_secs(3600),
                provisioning_timeout: Duration::from_millis(500),
                stop_policy: StopPolicy {
                    confirm_timeout: Duration::from_millis(300),
                    poll_interval: Duration::from_millis(20),
                },
                capacity: CapacityBudget::default(),
                max_lifetime: Duration::from_secs(3 * 3600),
                port_range_start: crate::config::PORT_RANGE_START,
                port_range_size: crate::config::PORT_RANGE_SIZE,
            },
            Box::new(FlakyManifestStore::new(2)),
        )
        .expect("construction");
        let mut supervisor = supervisor;
        let (spec, vm_dir) = make_spec("vm-save-fail", "assign-a");
        start_and_wait(&mut supervisor, spec);
        // Mark the manifest dirty (a `tick` only marks dirty on specific
        // events), so the tick's flush is a real save — which fails (the
        // retry-under-test). The flag stays set: the next tick retries
        // (reported again — a disk problem stays loud).
        let id = crate::config::InstanceId::from("vm-save-fail");
        supervisor.note_activity(&id).expect("note activity");
        let events = supervisor.tick();
        assert!(
            events
                .iter()
                .any(|event| matches!(event, SandboxEvent::ManifestSaveFailed { .. })),
            "the failed flush is reported: {events:?}"
        );
        let events = supervisor.tick();
        assert!(
            events
                .iter()
                .any(|event| matches!(event, SandboxEvent::ManifestSaveFailed { .. })),
            "the dirty flag survives the failed flush (retry): {events:?}"
        );
        std::fs::remove_dir_all(&vm_dir).ok();
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn a_start_is_refused_when_the_manifest_cannot_be_saved() {
        // The start-flush gate: if the `Starting` record can't be durably
        // saved before the sandbox boots, the start is refused (rolled back: no
        // sandbox booted, port released, record removed) — a running sandbox with no
        // durable record would be orphaned (quarantined) on a crash.
        let (backend, world, _calls) = WorldFakeBackend::new();
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-manifest-gate-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        std::fs::create_dir_all(&dir).expect("dir");
        let supervisor = SandboxSupervisor::new(
            backend,
            StopGuardStore::new(dir.join("stop-guards")),
            SupervisorConfig {
                runtime: SandboxRuntime::default(),
                inactivity_timeout: Duration::from_secs(3600),
                provisioning_timeout: Duration::from_millis(500),
                stop_policy: StopPolicy {
                    confirm_timeout: Duration::from_millis(300),
                    poll_interval: Duration::from_millis(20),
                },
                capacity: CapacityBudget::default(),
                max_lifetime: Duration::from_secs(3 * 3600),
                port_range_start: crate::config::PORT_RANGE_START,
                port_range_size: crate::config::PORT_RANGE_SIZE,
            },
            Box::new(FlakyManifestStore::new(0)),
        )
        .expect("construction");
        let mut supervisor = supervisor;
        let (spec, vm_dir) = make_spec("vm-gate", "assign-a");
        let error = supervisor
            .start(spec)
            .expect_err("the start must be refused");
        assert!(
            matches!(error, WorkerError::ManifestSaveFailed { .. }),
            "the error is a manifest save failure: {error}"
        );
        // No sandbox booted, no record (rolled back), port released.
        assert!(supervisor.list().is_empty(), "the record was rolled back");
        assert!(
            world.lock().unwrap().values().all(|vm| !vm.running),
            "no sandbox was started"
        );
        std::fs::remove_dir_all(&vm_dir).ok();
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn recover_completes_an_orphaned_stopping_with_a_guard() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-manifest-stop-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let store = crate::manifest::JsonFileManifestStore::new(dir.join("manifest.json"));
        let guards = StopGuardStore::new(dir.join("stop-guards"));
        let config = || SupervisorConfig {
            runtime: SandboxRuntime::default(),
            inactivity_timeout: Duration::from_secs(3600),
            provisioning_timeout: Duration::from_millis(500),
            stop_policy: StopPolicy {
                confirm_timeout: Duration::from_millis(300),
                poll_interval: Duration::from_millis(20),
            },
            capacity: CapacityBudget::default(),
            max_lifetime: Duration::from_secs(3 * 3600),
            port_range_start: crate::config::PORT_RANGE_START,
            port_range_size: crate::config::PORT_RANGE_SIZE,
        };

        // The "previous worker": start, then issue a stop and die before
        // the apply (simulate: write the guard + leave the record
        // `Stopping` in the manifest).
        let mut previous = SandboxSupervisor::new(
            backend.clone(),
            guards.clone(),
            config(),
            Box::new(crate::manifest::JsonFileManifestStore::new(
                dir.join("manifest.json"),
            )),
        )
        .expect("previous worker");
        let (spec, vm_dir) = make_spec("vm-orphan-stop", "assign-a");
        start_and_wait(&mut previous, spec);
        previous
            .stop(&crate::config::InstanceId::from("vm-orphan-stop"))
            .expect("stop accepted");
        // "Die" while the stop is in flight: the guard is written by the
        // apply — to simulate a death *before* the apply, clear the
        // guard, then write it back manually (the stop thread's confirm
        // did happen; the supervisor's apply did not).
        std::thread::sleep(Duration::from_millis(200)); // let the stop thread confirm
        previous.poll_completions(); // apply: guard written, record Stopped
        // Now forge the crash state: the guard exists, the record is
        // `Stopping` (the apply's record/manifest writes never happened).
        let record = previous
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-orphan-stop")
            .unwrap();
        let mut forged = record;
        forged.state = SandboxState::Stopping;
        forged.stopping = Some(crate::StoppingInfo {
            from: SandboxState::Running,
            issued_at: SystemTime::now(),
            reason: StopReason::Stopped,
            wipe: false,
        });
        store.save(&[forged]).expect("forge the crashed manifest");
        drop(previous);

        // The "restarted worker": the guard is the tiebreaker — the stop
        // was confirmed; complete it.
        let mut restarted =
            SandboxSupervisor::new(backend.clone(), guards.clone(), config(), Box::new(store))
                .expect("restarted worker");
        restarted.recover().expect("recover");
        let record = restarted
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-orphan-stop")
            .unwrap();
        assert_eq!(record.state, SandboxState::Stopped, "the stop is completed");
        assert!(
            !record.counts_toward_capacity(),
            "the reservation is released"
        );
        assert!(
            guards
                .load(&crate::config::InstanceId::from("vm-orphan-stop"))
                .unwrap()
                .is_some(),
            "guard intact"
        );
        std::fs::remove_dir_all(&vm_dir).ok();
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
        wait_until_resolved(
            &mut supervisor,
            &crate::config::InstanceId::from("vm-shutdown-a"),
        );
        wait_until_resolved(
            &mut supervisor,
            &crate::config::InstanceId::from("vm-shutdown-b"),
        );
        let events = supervisor.drain_events();
        assert_eq!(
            events
                .iter()
                .filter(|event| matches!(event, SandboxEvent::Stopped { .. }))
                .count(),
            2,
            "one Stopped event per sandbox: {events:?}"
        );
        assert!(
            !world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-shutdown-a"))
                .unwrap()
                .running,
            "A is stopped"
        );
        assert!(
            !world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-shutdown-b"))
                .unwrap()
                .running,
            "B is stopped"
        );
        assert!(
            guards
                .load(&crate::config::InstanceId::from("vm-shutdown-a"))
                .unwrap()
                .is_some(),
            "A's guard written"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-shutdown-a")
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

        supervisor.terminate_assignment(&crate::config::AssignmentId::from("assign-a"));
        wait_until_resolved(
            &mut supervisor,
            &crate::config::InstanceId::from("vm-term-a1"),
        );
        wait_until_resolved(
            &mut supervisor,
            &crate::config::InstanceId::from("vm-term-a2"),
        );
        let events = supervisor.drain_events();
        assert_eq!(
            events
                .iter()
                .filter(|event| matches!(event, SandboxEvent::Destroyed { .. }))
                .count(),
            2,
            "only assign-a's sandboxes: {events:?}"
        );
        assert!(
            !world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-term-a1"))
                .unwrap()
                .running
        );
        assert!(
            !world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-term-a2"))
                .unwrap()
                .running
        );
        assert!(
            world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-term-b"))
                .unwrap()
                .running,
            "assign-b is untouched"
        );
        let record_b = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-term-b")
            .unwrap();
        assert_eq!(record_b.state, SandboxState::Running);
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
            supervisor
                .info(&crate::config::InstanceId::from("vm-info"))
                .unwrap()
                .alive,
            "alive while running"
        );
        world
            .lock()
            .unwrap()
            .get_mut(&crate::config::InstanceId::from("vm-info"))
            .unwrap()
            .running = false;
        assert!(
            !supervisor
                .info(&crate::config::InstanceId::from("vm-info"))
                .unwrap()
                .alive,
            "not alive after a crash"
        );
        assert!(
            supervisor
                .info(&crate::config::InstanceId::from("vm-missing"))
                .is_none(),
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
        let list_a = supervisor.list_by_assignment(&crate::config::AssignmentId::from("assign-a"));
        assert_eq!(list_a.len(), 1);
        assert_eq!(list_a[0].instance_id().as_str(), "vm-list-a1");
        assert!(
            supervisor
                .list_by_assignment(&crate::config::AssignmentId::from("assign-missing"))
                .is_empty()
        );
        std::fs::remove_dir_all(&dir_a1).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }

    #[test]
    fn capacity_budget_rejects_a_cap_above_the_total() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-guards-bad-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let guards = StopGuardStore::new(dir);
        let store_dir = std::env::temp_dir().join(format!(
            "ainigma-sup-manifest-bad-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let store = crate::manifest::JsonFileManifestStore::new(store_dir.join("manifest.json"));
        let config = SupervisorConfig {
            capacity: CapacityBudget {
                max_memory_mib: 8192,
                total_memory_mib: 1024, // below the per-sandbox cap
                ..CapacityBudget::default()
            },
            ..SupervisorConfig::default()
        };
        match SandboxSupervisor::new(backend, guards, config, Box::new(store)) {
            Err(error) => {
                assert!(matches!(error, WorkerError::InvalidSpec(_)), "{error}");
            }
            Ok(_) => panic!("an invalid budget must be rejected at construction"),
        }
    }

    /// Needs two distinct runtimes: a build without the VM runtime cannot express
    /// the mismatch this guard rejects.
    #[cfg(feature = "smolvm")]
    #[test]
    fn supervisor_rejects_a_backend_for_another_runtime() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-runtime-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let guards = StopGuardStore::new(dir.join("guards"));
        let config = SupervisorConfig {
            runtime: SandboxRuntime::SmolVm,
            ..SupervisorConfig::default()
        };
        let result = SandboxSupervisor::new(
            backend,
            guards,
            config,
            Box::new(LoadedManifestStore(Vec::new())),
        );
        assert!(matches!(result, Err(WorkerError::InvalidSpec(_))));
    }

    /// Needs two distinct runtimes: a build without the VM runtime cannot express
    /// the mismatch this guard rejects.
    #[cfg(feature = "smolvm")]
    #[test]
    fn supervisor_rejects_a_manifest_from_another_runtime() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut spec, rootfs) = make_spec("runtime-mismatch", "assignment");
        spec.runtime = SandboxRuntime::SmolVm;
        let record = SandboxRecord::new_running(spec, 1);
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-manifest-runtime-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let result = SandboxSupervisor::new(
            backend,
            StopGuardStore::new(dir.join("guards")),
            SupervisorConfig::default(),
            Box::new(LoadedManifestStore(vec![record])),
        );
        assert!(matches!(result, Err(WorkerError::InvalidSpec(_))));
        std::fs::remove_dir_all(rootfs).ok();
    }

    /// Needs two distinct runtimes: a build without the VM runtime cannot express
    /// the mismatch this guard rejects.
    #[cfg(feature = "smolvm")]
    #[test]
    fn start_rejects_a_specification_for_another_runtime() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (mut spec, rootfs) = make_spec("wrong-runtime", "assignment");
        spec.runtime = SandboxRuntime::SmolVm;
        let result = supervisor.start(spec);
        assert!(matches!(result, Err(WorkerError::InvalidSpec(_))));
        assert!(supervisor.list().is_empty());
        std::fs::remove_dir_all(rootfs).ok();
    }

    #[test]
    fn capacity_budget_rejects_zero_capacity() {
        for capacity in [
            CapacityBudget {
                max_sandboxes: 0,
                ..CapacityBudget::default()
            },
            CapacityBudget {
                total_memory_mib: 0,
                ..CapacityBudget::default()
            },
            CapacityBudget {
                max_sandboxes: u16::MAX as usize + 1,
                ..CapacityBudget::default()
            },
        ] {
            let error = capacity
                .validate()
                .expect_err("zero capacity must fail closed");
            assert!(matches!(error, WorkerError::InvalidSpec(_)), "{error}");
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
            .get_mut(&crate::config::InstanceId::from("vm-died-destroy"))
            .unwrap()
            .running = false;
        supervisor.tick();
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-died-destroy")
            .unwrap();
        assert_eq!(record.state, SandboxState::Died);
        assert!(
            record.counts_toward_capacity(),
            "a died sandbox stays reserved"
        );

        // The cleanup path: a dead sandbox can be destroyed (no restart needed).
        destroy_and_wait(&mut supervisor, "vm-died-destroy");
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-died-destroy")
            .unwrap();
        assert_eq!(record.state, SandboxState::Stopped);
        assert_eq!(record.cleanup, CleanupState::Removed);
        assert!(
            !record.counts_toward_capacity(),
            "the reservation is released"
        );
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
            .get_mut(&crate::config::InstanceId::from("vm-died-shutdown"))
            .unwrap()
            .running = false;
        supervisor.tick();
        supervisor.shutdown_all();
        wait_until_resolved(
            &mut supervisor,
            &crate::config::InstanceId::from("vm-died-shutdown"),
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-died-shutdown")
            .unwrap();
        assert_eq!(record.state, SandboxState::Stopped);
        assert!(
            !record.counts_toward_capacity(),
            "the reservation is released"
        );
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
            .get_mut(&crate::config::InstanceId::from("vm-reatopt-a"))
            .unwrap()
            .running = true;

        supervisor.recover().expect("recover");
        // The re-adopted sandbox's port is allocated again: a new sandbox cannot
        // claim it.
        start_and_wait(&mut supervisor, spec_b);
        let (mut spec_c, dir_c) = make_service_spec("vm-reatopt-c", "assign-a");
        spec_c.service.as_mut().unwrap().host_port = Some(40050);
        let error = supervisor
            .start(spec_c)
            .expect_err("the re-claimed port is not allocatable");
        assert!(
            matches!(error, WorkerError::CapacityExceeded { .. }),
            "{error}"
        );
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
            .get_mut(&crate::config::InstanceId::from("vm-conflict-a"))
            .unwrap()
            .running = true;

        supervisor.recover().expect("recover");
        // The intruder's stop is a background op: wait for it.
        wait_until_resolved(
            &mut supervisor,
            &crate::config::InstanceId::from("vm-conflict-a"),
        );
        let record_a = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-conflict-a")
            .unwrap();
        assert_eq!(
            record_a.state,
            SandboxState::Stopped,
            "the conflicting out-of-band sandbox is stopped"
        );
        assert!(
            guards
                .load(&crate::config::InstanceId::from("vm-conflict-a"))
                .unwrap()
                .is_some(),
            "the stop guard is written"
        );
        assert!(
            !world
                .lock()
                .unwrap()
                .get(&crate::config::InstanceId::from("vm-conflict-a"))
                .unwrap()
                .running,
            "the intruder is actually stopped"
        );
        let record_b = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == "vm-conflict-b")
            .unwrap();
        assert_eq!(record_b.state, SandboxState::Running, "B is untouched");
        std::fs::remove_dir_all(&dir_a).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }
}
