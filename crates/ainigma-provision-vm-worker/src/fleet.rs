//! The fleet data model: records, states, events, and the recovery report.
//!
//! Execution state (running/stopped/died/failed) is tracked **separately**
//! from cleanup state (storage removed), per the plan: a stopped VM with
//! intact storage can be restarted in place; a destroyed one cannot.

use serde::{Deserialize, Serialize};
use std::time::{Duration, SystemTime};

/// The execution state of a VM resource.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum VmState {
    /// A start is in flight (the provisioning thread is running).
    Starting,
    /// The VM is running and (if a service is declared) was verified ready.
    Running,
    /// A stop is in flight (the stop thread is killing/confirming).
    Stopping,
    /// Stopped by a confirmed `stop` (or `tick`/`shutdown`). Storage intact.
    Stopped,
    /// The VM process died (VMM crash / external kill). Kept reserved.
    Died,
    /// A start failed (provisioning timeout, boot failure, ...).
    Failed,
}

/// What a `Stopping` record is stopping: the pre-stop state (for the
/// revert on an unconfirmed stop / lost thread), when the stop was issued
/// (for the tick backstop), and what the stop was (for completing an
/// orphaned stop in `recover()` — the guard is the tiebreaker).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoppingInfo {
    /// The state the stop was issued from (`Running` or `Died`).
    pub from: VmState,
    /// When the stop op was issued.
    pub issued_at: SystemTime,
    /// Why the stop was issued (the event reason; also decides whether the
    /// storage was wiped).
    pub reason: StopReason,
    /// Whether this stop wipes the storage (a `destroy`).
    pub wipe: bool,
}

/// The cleanup state of a VM resource — tracked separately from the
/// execution state.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CleanupState {
    /// The VM's storage (data directory) is intact.
    Intact,
    /// The VM's storage was wiped by a confirmed `destroy`.
    Removed,
}

/// Why a VM left the running state.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StopReason {
    /// An explicit `stop`.
    Stopped,
    /// An explicit `destroy`.
    Destroyed,
    /// The per-VM lifetime bound expired (`tick`).
    LifetimeExpired,
    /// The inactivity bound expired (`tick`).
    Inactive,
    /// Assignment-wide teardown (`terminate_assignment`).
    AssignmentTerminated,
    /// The VM process died.
    Died,
    /// A start failed.
    Failed,
    /// `shutdown_all`.
    ShutdownAll,
}

/// A fleet-registry entry: one managed VM resource.
///
/// The full `VmSpec` is retained so the supervisor can re-attach by name
/// (stop/destroy/probe) without any other state.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VmRecord {
    /// The spec the VM was started with (identity, image, resources, service,
    /// lifetime).
    pub spec: crate::config::VmSpec,
    /// Resource incarnation: 1 for the first start, incremented by each
    /// `restart`, so old cleanup can never target a replacement.
    pub incarnation: u64,
    pub state: VmState,
    /// Set while a stop op is in flight (the pre-stop state + issue time).
    pub stopping: Option<StoppingInfo>,
    /// Set when the VM left the running state.
    pub stop_reason: Option<StopReason>,
    pub cleanup: CleanupState,
    /// When this incarnation was started.
    pub created_at: SystemTime,
    /// Last `note_activity` (or start) — drives the inactivity bound.
    pub last_activity: SystemTime,
    /// The boot subprocess's pid while a start is in flight (set as soon as
    /// the boot is spawned; cleared when the start resolves). A worker
    /// restart mid-provisioning orphans the boot (it survives the worker's
    /// death, reparented to init, and may still be booting) — `recover()`
    /// kills it so a late boot cannot start an untracked VM on a released
    /// port.
    #[serde(default)]
    pub boot_pid: Option<u32>,
    /// The deadline set by an `extend` (the DB is authoritative for the
    /// amount; the worker caps it at `created_at + max_lifetime`).
    #[serde(default)]
    pub extended_deadline: Option<SystemTime>,
    /// The effective deadline for which the `LifetimeWarning` was already
    /// emitted (once per window; an extension moves the deadline and
    /// re-arms the warning).
    #[serde(default)]
    pub warned_for: Option<SystemTime>,
}

impl VmRecord {
    /// A fresh record for a just-started (ready) VM.
    pub fn new_running(spec: crate::config::VmSpec, incarnation: u64) -> Self {
        let now = SystemTime::now();
        Self {
            spec,
            incarnation,
            state: VmState::Running,
            stopping: None,
            stop_reason: None,
            cleanup: CleanupState::Intact,
            created_at: now,
            last_activity: now,
            boot_pid: None,
            extended_deadline: None,
            warned_for: None,
        }
    }

    pub fn instance_id(&self) -> &crate::config::InstanceId {
        &self.spec.instance_id
    }

    pub fn assignment_id(&self) -> &crate::config::AssignmentId {
        &self.spec.assignment_id
    }

    /// The allocated loopback host port, if a service is declared.
    pub fn host_port(&self) -> Option<u16> {
        self.spec
            .service
            .as_ref()
            .and_then(|service| service.host_port)
    }

    /// The per-VM lifetime bound.
    pub fn lifetime(&self) -> Duration {
        self.spec.lifetime
    }

    /// The effective deadline: the later of the initial lifetime and an
    /// extension.
    pub fn effective_deadline(&self) -> SystemTime {
        let base = self.created_at + self.spec.lifetime;
        self.extended_deadline
            .map(|extended| base.max(extended))
            .unwrap_or(base)
    }

    /// Whether this record counts against the host capacity budget:
    /// running VMs, in-flight starts/stops, and dead-but-not-cleaned-up
    /// VMs (kept reserved).
    pub fn counts_toward_capacity(&self) -> bool {
        matches!(
            self.state,
            VmState::Starting | VmState::Running | VmState::Stopping | VmState::Died
        )
    }
}

/// A registry entry plus a live liveness probe.
#[derive(Debug, Clone)]
pub struct VmInfo {
    pub record: VmRecord,
    /// Whether the VM's process is alive (the pid file's process, after
    /// reaping — even if the guest agent is busy/unreachable).
    pub alive: bool,
}

/// Fleet events, emitted by control operations and `tick()`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VmEvent {
    /// A start completed and the VM is ready.
    Started {
        instance_id: crate::config::InstanceId,
        incarnation: u64,
    },
    /// A confirmed stop.
    Stopped {
        instance_id: crate::config::InstanceId,
        reason: StopReason,
    },
    /// A confirmed destroy (stop + storage wipe).
    Destroyed {
        instance_id: crate::config::InstanceId,
        reason: StopReason,
    },
    /// A dead VM was detected (liveness observation).
    Died {
        instance_id: crate::config::InstanceId,
    },
    /// A start failed.
    Failed {
        instance_id: crate::config::InstanceId,
        error: String,
    },
    /// A start was refused by the capacity budget.
    CapacityRefused {
        instance_id: crate::config::InstanceId,
    },
    /// A stop op failed (unconfirmed termination, guard write failure, or a
    /// lost stop thread — the record was reverted, the resource stays
    /// reserved).
    StopFailed {
        instance_id: crate::config::InstanceId,
        error: String,
    },
    /// A `recover()` re-adopted a running VM that was in the registry.
    Readopted {
        instance_id: crate::config::InstanceId,
    },
    /// A `recover()` found a running VM not in the registry (quarantined:
    /// reported, left untouched).
    Quarantined {
        instance_id: crate::config::InstanceId,
    },
    /// The effective deadline is within `warn_ahead` (once per window;
    /// forwarded to the DB → web app: "extend?").
    LifetimeWarning {
        instance_id: crate::config::InstanceId,
        deadline: SystemTime,
    },
    /// An `extend` moved the effective deadline.
    Extended {
        instance_id: crate::config::InstanceId,
        deadline: SystemTime,
    },
    /// An `extend` was refused: the new deadline would exceed the worker's
    /// `max_lifetime` cap — restart is the only path forward (the worker
    /// does not auto-restart; the DB decides).
    LifetimeExtensionRefused {
        instance_id: crate::config::InstanceId,
        detail: String,
    },
    /// The manifest could not be loaded (fail-open: empty registry +
    /// `recover()` quarantine).
    ManifestLoadFailed { detail: String },
    /// A manifest flush failed (the dirty flag stays set: the next flush
    /// retries).
    ManifestSaveFailed { detail: String },
}

/// The outcome of `recover()`.
#[derive(Debug, Clone, Default)]
pub struct RecoveryReport {
    /// Registry entries whose VM is running (re-adopted).
    pub readopted: Vec<crate::config::InstanceId>,
    /// VMs found running but not in the registry (quarantined — left
    /// untouched, unrelated host resources included).
    pub quarantined: Vec<crate::config::InstanceId>,
    /// Registry entries whose VM process is gone (confirmed, marked `Died`).
    pub confirmed_gone: Vec<crate::config::InstanceId>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{ImageRef, ResourceSpec, VmSpec};
    use std::path::PathBuf;

    fn spec(id: &str, assignment: &str) -> VmSpec {
        VmSpec {
            instance_id: crate::config::InstanceId::from(id),
            assignment_id: crate::config::AssignmentId::from(assignment),
            image: ImageRef::RootfsDir(PathBuf::from("/tmp/rootfs")),
            resources: ResourceSpec::default(),
            service: None,
            lifetime: Duration::from_secs(60),
            warn_ahead: std::time::Duration::from_secs(300),
        }
    }

    #[test]
    fn record_serde_roundtrip() {
        let record = VmRecord::new_running(spec("vm-serde", "assign-serde"), 2);
        let json = serde_json::to_string(&record).expect("serialize");
        let back: VmRecord = serde_json::from_str(&json).expect("deserialize");
        assert_eq!(back.instance_id().as_str(), "vm-serde");
        assert_eq!(back.assignment_id().as_str(), "assign-serde");
        assert_eq!(back.incarnation, 2);
        assert_eq!(back.state, VmState::Running);
        assert_eq!(back.cleanup, CleanupState::Intact);
        assert_eq!(back.stop_reason, None);
        assert_eq!(back.lifetime(), Duration::from_secs(60));
    }

    #[test]
    fn capacity_counting_per_state() {
        let mut record = VmRecord::new_running(spec("vm-cap", "assign-cap"), 1);
        assert!(record.counts_toward_capacity(), "running counts");
        record.state = VmState::Starting;
        assert!(
            record.counts_toward_capacity(),
            "starting counts (resources committed)"
        );
        record.state = VmState::Stopping;
        assert!(
            record.counts_toward_capacity(),
            "stopping counts (still running until confirmed)"
        );
        record.state = VmState::Died;
        assert!(record.counts_toward_capacity(), "died stays reserved");
        record.state = VmState::Stopped;
        assert!(!record.counts_toward_capacity(), "stopped releases");
        record.state = VmState::Failed;
        assert!(!record.counts_toward_capacity(), "failed releases");
    }
}
