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
//! - **Bounded start:** a hung boot/pull fails at the provisioning timeout;
//!   the background handle's drop stops any VM it booted, so a timed-out
//!   start never leaves an untracked VM.
//! - **Strong stop/destroy:** Phase 2 confirmation + stop guard; an
//!   unconfirmed stop keeps the resource reserved (record stays `Running`,
//!   port kept).
//! - **`tick()`:** liveness observation (dead VM → `Died`, kept reserved),
//!   per-VM lifetime and inactivity bounds (confirmed destroy). The
//!   assignment-wide deadline is *not* scheduled here.
//! - **`recover()`:** re-adopt running VMs in the registry, quarantine
//!   running VMs not in the registry (left untouched), confirm the absence
//!   of registry VMs that are gone.

use crate::config::VmSpec;
use crate::error::{Result, WorkerError};
use crate::fleet::{CleanupState, RecoveryReport, StopReason, VmEvent, VmInfo, VmRecord, VmState};
use crate::lifecycle::{ProvisionedVm, SmolVmBackend, StopPolicy, VmBackend, confirm_stop};
use crate::port_allocator::PortAllocator;
use crate::stop_guard::{StopGuardReason, StopGuardStore};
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
    /// Bounding timeout for a start (a hung boot/pull is a failure).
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
}

impl VmSupervisor {
    /// A supervisor over an explicit backend, guard store, and config.
    pub fn new(
        backend: Arc<dyn VmBackend>,
        guards: StopGuardStore,
        config: SupervisorConfig,
    ) -> Self {
        Self {
            backend,
            guards,
            config,
            ports: PortAllocator::default(),
            registry: BTreeMap::new(),
            events: Vec::new(),
        }
    }

    /// The production supervisor: SmolVM backend, default guard store,
    /// default config.
    pub fn production() -> Self {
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

    /// Idempotent start: an existing running VM is reconnected (never a
    /// second VM); an existing non-running VM is refused (use `restart`); a
    /// stop guard blocks (fail-closed); the capacity budget admits.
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
                other => {
                    return Err(WorkerError::VmUnavailable {
                        instance_id: id,
                        detail: format!("state: {other:?}; use restart"),
                    });
                }
            }
        }

        // 2. Stop guard (fail-closed).
        match self.guards.load(&id) {
            Ok(None) => {}
            Ok(Some(guard)) => {
                return Err(WorkerError::StopGuardActive {
                    instance_id: id,
                    stopped_at: guard.stopped_at,
                });
            }
            Err(error) => {
                return Err(WorkerError::StopGuardUnreadable {
                    instance_id: id,
                    detail: error.to_string(),
                });
            }
        }

        // 3. Capacity + port + bounded start.
        self.start_internal(spec, 1)
    }

    /// A durable idempotent restart: clean the old resource (confirmed stop
    /// if running, storage wipe), clear its stop guard (the restart owns
    /// the clear — the CTF "restart = new run" flow), then start a fresh
    /// incarnation.
    pub fn restart(&mut self, instance_id: &str) -> Result<VmInfo> {
        let record = self
            .registry
            .get(instance_id)
            .ok_or_else(|| WorkerError::VmNotFound {
                instance_id: instance_id.to_string(),
            })?
            .clone();
        let spec = record.spec.clone();

        // 1. Clean the old resource: a confirmed stop first if it is running.
        if record.state == VmState::Running {
            self.stop_record(instance_id, StopReason::Stopped, false)?;
        }
        // 2. The restart owns the guard clear. A confirmed stop wrote it; a
        //    died/failed record has none (clear is idempotent).
        self.guards.clear(instance_id)?;
        // 3. Wipe the old storage — only after the confirmed stop (step 1)
        //    or a known-dead record; a destroyed record is already clean.
        if record.cleanup == CleanupState::Intact {
            let instance = self.backend.attach(&spec)?;
            instance.cleanup_storage();
            instance.detach();
        }
        // 4. A fresh incarnation.
        self.start_internal(spec, record.incarnation + 1)
    }

    /// A confirmed stop of a running VM (Phase 2 strong stop + guard).
    /// An unconfirmed stop is an error: the resource stays reserved.
    pub fn stop(&mut self, instance_id: &str) -> Result<()> {
        let event = self.stop_record(instance_id, StopReason::Stopped, false)?;
        self.events.push(event);
        Ok(())
    }

    /// A confirmed destroy (strong stop + storage wipe).
    pub fn destroy(&mut self, instance_id: &str) -> Result<()> {
        let event = self.stop_record(instance_id, StopReason::Destroyed, true)?;
        self.events.push(event);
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

    /// Assignment-wide teardown: destroy every running VM labeled with
    /// `assignment_id`. The deadline *triggering* is external (assignment
    /// config / DB); this is the public entry point that executes it.
    /// Unconfirmed stops stay reserved (no event, record stays `Running`).
    pub fn terminate_assignment(&mut self, assignment_id: &str) -> Vec<VmEvent> {
        let ids: Vec<String> = self
            .registry
            .values()
            .filter(|record| {
                record.assignment_id() == assignment_id && record.state == VmState::Running
            })
            .map(|record| record.instance_id().to_string())
            .collect();
        let mut events = Vec::new();
        for id in ids {
            if let Ok(event) = self.stop_record(&id, StopReason::AssignmentTerminated, true) {
                events.push(event);
            }
        }
        events
    }

    /// Stop every running VM (confirmed; storage kept, guards written).
    pub fn shutdown_all(&mut self) -> Vec<VmEvent> {
        let ids: Vec<String> = self
            .registry
            .values()
            .filter(|record| record.state == VmState::Running)
            .map(|record| record.instance_id().to_string())
            .collect();
        let mut events = Vec::new();
        for id in ids {
            if let Ok(event) = self.stop_record(&id, StopReason::ShutdownAll, false) {
                events.push(event);
            }
        }
        events
    }

    /// Periodic liveness observation + bound enforcement. For every running
    /// VM: detect a dead VM (`Died`, kept reserved), enforce the per-VM
    /// lifetime and inactivity bounds (confirmed destroy). The
    /// assignment-wide deadline is *not* scheduled here.
    pub fn tick(&mut self) -> Vec<VmEvent> {
        let mut events = Vec::new();
        let now = SystemTime::now();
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
            // 2. Per-VM lifetime bound.
            if now > record.created_at + record.lifetime() {
                if let Ok(event) = self.stop_record(&id, StopReason::LifetimeExpired, true) {
                    events.push(event);
                }
                continue;
            }
            // 3. Inactivity bound.
            if now <= record.last_activity + self.config.inactivity_timeout {
                continue;
            }
            if let Ok(event) = self.stop_record(&id, StopReason::Inactive, true) {
                events.push(event);
            }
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
                        if let Some(record) = self.registry.get_mut(&id) {
                            record.state = VmState::Running;
                            record.stop_reason = None;
                        }
                        report.readopted.push(id.clone());
                        self.events.push(VmEvent::Readopted { instance_id: id });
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

    /// The start core without the registry/guard checks (used by `restart`,
    /// which owns the guard clear).
    fn start_internal(&mut self, spec: VmSpec, incarnation: u64) -> Result<VmInfo> {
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
        // Bounded start.
        match self.bounded_start(spec.clone()) {
            Ok(()) => {
                let record = VmRecord::new_running(spec.clone(), incarnation);
                self.registry
                    .insert(spec.instance_id.clone(), record.clone());
                self.events.push(VmEvent::Started {
                    instance_id: spec.instance_id.clone(),
                    incarnation,
                });
                Ok(VmInfo {
                    alive: true,
                    record,
                })
            }
            Err(error) => {
                if let Some(port) = spec.service.as_ref().and_then(|service| service.host_port) {
                    self.ports.free(port);
                }
                let mut record = VmRecord::new_running(spec.clone(), incarnation);
                record.state = VmState::Failed;
                record.stop_reason = Some(StopReason::Failed);
                self.registry
                    .insert(spec.instance_id.clone(), record.clone());
                self.events.push(VmEvent::Failed {
                    instance_id: spec.instance_id.clone(),
                    error: error.to_string(),
                });
                Err(error)
            }
        }
    }

    /// Run the start flow in a worker thread bounded by the provisioning
    /// timeout. On success the VM is detached (it outlives the handle; the
    /// supervisor tracks it in the registry and re-attaches by name). On
    /// timeout the background handle's drop stops any VM it booted, so a
    /// timed-out start never leaves an untracked VM.
    fn bounded_start(&self, spec: VmSpec) -> Result<()> {
        let spec_id = spec.instance_id.clone();
        let backend = Arc::clone(&self.backend);
        let guards = self.guards.clone();
        let (tx, rx) =
            std::sync::mpsc::channel::<std::result::Result<ProvisionedVm, WorkerError>>();
        std::thread::spawn(move || {
            let result = ProvisionedVm::start_with_backend(spec, backend, guards);
            let _ = tx.send(result);
        });
        match rx.recv_timeout(self.config.provisioning_timeout) {
            Ok(Ok(vm)) => {
                vm.detach();
                Ok(())
            }
            Ok(Err(error)) => Err(error),
            Err(_) => Err(WorkerError::ProvisioningTimeout {
                instance_id: spec_id,
            }),
        }
    }

    /// Re-attach by name, run the strong-stop sequence (plus an optional
    /// post-confirmation storage wipe), update the record, and return the
    /// event. An unconfirmed stop is an error: the record stays `Running`
    /// and reserved, the port is kept, and no event is produced. The
    /// manager is detached before drop so it can never stop a VM it did
    /// not start (especially on an unconfirmed stop, where the VM stays
    /// reserved).
    fn stop_record(
        &mut self,
        instance_id: &str,
        reason: StopReason,
        wipe: bool,
    ) -> Result<VmEvent> {
        let record = self.require_running(instance_id)?;
        let spec = record.spec.clone();
        let guard_reason = if wipe {
            StopGuardReason::Destroyed
        } else {
            StopGuardReason::Stopped
        };
        let instance = self.backend.attach(&spec)?;
        let result = confirm_stop(
            instance.as_ref(),
            instance_id,
            record.host_port(),
            self.config.stop_policy,
            &self.guards,
            guard_reason,
        );
        if result.is_ok() && wipe {
            instance.cleanup_storage();
        }
        instance.detach();
        result?;
        let event = if wipe {
            VmEvent::Destroyed {
                instance_id: instance_id.to_string(),
                reason,
            }
        } else {
            VmEvent::Stopped {
                instance_id: instance_id.to_string(),
                reason,
            }
        };
        if let Some(record) = self.registry.get_mut(instance_id) {
            record.state = VmState::Stopped;
            record.stop_reason = Some(reason);
            if wipe {
                record.cleanup = CleanupState::Removed;
            }
            if let Some(port) = record.host_port() {
                self.ports.free(port);
            }
        }
        Ok(event)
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
            .map(|record| record.spec.resources.memory_mib as u64)
            .sum();
        if memory + spec.resources.memory_mib as u64 > budget.total_memory_mib as u64 {
            return refuse("aggregate host memory budget exceeded");
        }
        let cpus: u64 = reserved
            .iter()
            .map(|record| record.spec.resources.cpus as u64)
            .sum();
        if cpus + spec.resources.cpus as u64 > budget.total_cpus as u64 {
            return refuse("aggregate host CPU budget exceeded");
        }
        let storage: u64 = reserved
            .iter()
            .map(|record| record.spec.resources.storage_gib)
            .sum();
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

    fn make_spec(id: &str, assignment: &str) -> (VmSpec, PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-rootfs-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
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
        let dir = std::env::temp_dir().join(format!(
            "ainigma-sup-guards-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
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
        (VmSupervisor::new(backend, guards.clone(), config), guards)
    }

    // ------------------------------------------------------------------
    // 3.3 — control
    // ------------------------------------------------------------------

    #[test]
    fn start_registers_running_and_allocates_port() {
        let (backend, _world, calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_service_spec("vm-port", "assign-a");

        let info = supervisor.start(spec).expect("start should succeed");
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
    fn start_is_idempotent_reconnect_never_a_second_vm() {
        let (backend, _world, calls) = WorldFakeBackend::new();
        let (mut supervisor, _guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-idem", "assign-a");

        supervisor.start(spec.clone()).expect("first start");
        supervisor.start(spec).expect("second start reconnects");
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

        supervisor.start(spec.clone()).expect("start");
        supervisor.stop("vm-refuse").expect("stop");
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
    fn start_blocked_by_a_stop_guard() {
        let (backend, _world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend.clone(), None);
        let (spec, dir) = make_spec("vm-guard", "assign-a");

        supervisor.start(spec.clone()).expect("start");
        supervisor.stop("vm-guard").expect("stop writes the guard");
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
        // the guard is the blocking backstop.
        let (mut restarted, _guards2) =
            make_supervisor_with_guards(backend.clone(), guards.clone());
        let error = restarted
            .start(spec)
            .expect_err("a guarded start is blocked");
        assert!(
            matches!(error, WorkerError::StopGuardActive { .. }),
            "{error}"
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
        let (spec, dir) = make_spec("vm-hang", "assign-a");

        // Simulate a hung boot: the fake start sleeps past the 500 ms timeout.
        world
            .lock()
            .unwrap()
            .entry("vm-hang".to_string())
            .or_insert_with(WorldVm::default)
            .start_hang_secs = 2;

        let error = supervisor
            .start(spec)
            .expect_err("a hung start fails at the timeout");
        assert!(
            matches!(error, WorkerError::ProvisioningTimeout { .. }),
            "{error}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-hang")
            .expect("a failed record is kept");
        assert_eq!(record.state, VmState::Failed, "record is Failed");
        std::fs::remove_dir_all(&dir).ok();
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

        supervisor.start(spec_a).expect("first VM admitted");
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
                total_memory_mib: 600, // one 512 MiB VM fits, two do not
                ..CapacityBudget::default()
            },
            ..SupervisorConfig::default()
        };
        let (mut supervisor, _guards) = make_supervisor(backend, Some(config));
        let (spec_a, dir_a) = make_spec("vm-mem-a", "assign-a");
        let (spec_b, dir_b) = make_spec("vm-mem-b", "assign-a");

        supervisor.start(spec_a).expect("first VM admitted");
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

        let port = supervisor
            .start(spec)
            .expect("start")
            .record
            .host_port()
            .unwrap();
        supervisor.stop("vm-stop").expect("stop");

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

        supervisor.start(spec).expect("start");
        world.lock().unwrap().get_mut("vm-uc").unwrap().stop_blocks = true;

        let error = supervisor
            .stop("vm-uc")
            .expect_err("an unconfirmed stop fails");
        assert!(
            matches!(error, WorkerError::StopNotConfirmed { .. }),
            "{error}"
        );
        let record = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id() == "vm-uc")
            .unwrap();
        assert_eq!(record.state, VmState::Running, "stays reserved");
        assert!(
            record.counts_toward_capacity(),
            "still counted toward capacity"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn destroy_wipes_storage_after_the_confirmed_stop() {
        let (backend, _world, calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend, None);
        let (spec, dir) = make_spec("vm-destroy", "assign-a");

        supervisor.start(spec).expect("start");
        supervisor.destroy("vm-destroy").expect("destroy");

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

        supervisor.start(spec.clone()).expect("first start");
        supervisor
            .stop("vm-restart")
            .expect("stop writes the guard");
        assert!(
            guards.load("vm-restart").unwrap().is_some(),
            "guard present"
        );

        supervisor.restart("vm-restart").expect("restart");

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

        supervisor.start(spec).expect("start");
        supervisor
            .restart("vm-restart-run")
            .expect("restart from running");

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

        supervisor.start(spec).expect("start");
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

        supervisor.start(spec).expect("start");
        supervisor.stop("vm-activity2").expect("stop");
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

        supervisor.start(spec).expect("start");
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

        supervisor.start(spec).expect("start");
        std::thread::sleep(Duration::from_millis(1100));

        let events = supervisor.tick();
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

        supervisor.start(spec).expect("start");
        std::thread::sleep(Duration::from_millis(400));

        let events = supervisor.tick();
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

        supervisor.start(spec).expect("start");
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

        supervisor.start(spec_a).expect("start A");
        supervisor.start(spec_b).expect("start B");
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
    fn shutdown_all_stops_every_running_vm() {
        let (backend, world, _calls) = WorldFakeBackend::new();
        let (mut supervisor, guards) = make_supervisor(backend, None);
        let (spec_a, dir_a) = make_spec("vm-shutdown-a", "assign-a");
        let (spec_b, dir_b) = make_spec("vm-shutdown-b", "assign-b");

        supervisor.start(spec_a).expect("start A");
        supervisor.start(spec_b).expect("start B");

        let events = supervisor.shutdown_all();
        assert_eq!(events.len(), 2, "one event per VM: {events:?}");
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

        supervisor.start(spec_a1).expect("start A1");
        supervisor.start(spec_a2).expect("start A2");
        supervisor.start(spec_b).expect("start B");

        let events = supervisor.terminate_assignment("assign-a");
        assert_eq!(events.len(), 2, "only assign-a's VMs: {events:?}");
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

        supervisor.start(spec).expect("start");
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

        supervisor.start(spec_a1).expect("start A1");
        supervisor.start(spec_b).expect("start B");

        assert_eq!(supervisor.list().len(), 2);
        let list_a = supervisor.list_by_assignment("assign-a");
        assert_eq!(list_a.len(), 1);
        assert_eq!(list_a[0].instance_id(), "vm-list-a1");
        assert!(supervisor.list_by_assignment("assign-missing").is_empty());
        std::fs::remove_dir_all(&dir_a1).ok();
        std::fs::remove_dir_all(&dir_b).ok();
    }
}
