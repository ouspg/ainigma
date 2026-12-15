//! What the supervisor reports about its sandboxes.

use crate::config::InstanceId;
use crate::sandbox::ListedSandbox;

/// Where a sandbox is in its life, as this worker process tracks it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SandboxState {
    /// A start, or the readiness check of an adopted sandbox, is in flight.
    Starting,
    /// Running, and ready when it was last started or checked.
    Running,
    /// A reconnect failed. Keep its reservation but deny traffic until a
    /// successful check, confirmed loss or cleanup.
    Unready,
    /// Its process is gone but the sandbox is not removed yet. It stays
    /// reserved until a removal or a new start replaces it.
    Died,
    /// A stop is in flight.
    Stopping,
}

/// The outcome of an operation the supervisor ran in the background.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SandboxEvent {
    /// The sandbox runs and its service accepted a connection.
    Started { instance_id: InstanceId },
    /// A start failed or ran past its deadline. An adopted sandbox stays
    /// `Unready` because a failed check does not prove that it stopped.
    StartFailed {
        instance_id: InstanceId,
        error: String,
    },
    /// The sandbox is confirmed gone and removed from the engine.
    Removed { instance_id: InstanceId },
    /// A stop that keeps the sandbox's disk was confirmed (a fence-loss
    /// shutdown); the engine still lists the stopped sandbox.
    Stopped { instance_id: InstanceId },
    /// A stop could not be confirmed or ran past its deadline. The sandbox
    /// keeps its previous state and stays reserved.
    StopFailed {
        instance_id: InstanceId,
        error: String,
    },
}

/// One sandbox's live status: what this process is doing with it, beside
/// what the engine reports at the moment of the call.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SandboxInfo {
    pub name: InstanceId,
    /// What this process is doing with it; `None` when it does not track it
    /// (it never saw it, or the engine record is unreadable).
    pub tracked: Option<SandboxState>,
    /// The engine's record now; `None` when the engine does not hold it.
    pub engine: Option<ListedSandbox>,
}
