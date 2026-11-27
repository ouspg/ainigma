use std::time::{SystemTime, UNIX_EPOCH};
use thiserror::Error;

/// Format a `SystemTime` as a local wall-clock string (e.g. for error
/// messages). Uses `libc::localtime_r` — no date crate needed.
fn format_system_time(time: &SystemTime) -> String {
    let secs = time
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0) as i64;
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    unsafe {
        libc::localtime_r(&secs, &mut tm);
    }
    let mut buf = [0u8; 64];
    let pattern = b"%Y-%m-%d %H:%M:%S\0";
    let len = unsafe {
        libc::strftime(
            buf.as_mut_ptr() as *mut libc::c_char,
            buf.len() as libc::size_t,
            pattern.as_ptr() as *const libc::c_char,
            &tm,
        )
    };
    String::from_utf8_lossy(&buf[..len.min(buf.len())]).into_owned()
}

#[derive(Debug, Error)]
pub enum WorkerError {
    #[error("invalid sandbox specification: {0}")]
    InvalidSpec(String),

    #[cfg(feature = "smolvm")]
    #[error("SmolVM operation failed: {0}")]
    SmolVm(#[from] smolmachines::Error),

    #[error("{runtime} sandbox operation failed: {detail}")]
    SandboxRuntime {
        runtime: &'static str,
        detail: String,
    },

    #[error("I/O operation failed: {0}")]
    Io(#[from] std::io::Error),

    #[error("image preparation/cleanup failed: {0}")]
    Image(String),

    #[error("failed to install Ctrl-C handler: {0}")]
    SignalHandler(String),

    #[error("database worker failure: {detail}")]
    DatabaseWorker { detail: String },

    /// A `stop`/`destroy` could not be confirmed (the stop call failed, the sandbox
    /// is still reachable, or the loopback port is still open). The resource
    /// stays reserved: no stop guard is written and storage is untouched.
    #[error("stop of sandbox {instance_id} could not be confirmed: {detail}")]
    StopNotConfirmed {
        instance_id: crate::config::InstanceId,
        detail: String,
    },

    /// `start` was blocked by an existing stop guard (tombstone) for the same
    /// `instance_id`.
    #[error(
        "start of sandbox {instance_id} is blocked by a stop guard written at {}",
        format_system_time(stopped_at)
    )]
    StopGuardActive {
        instance_id: crate::config::InstanceId,
        stopped_at: SystemTime,
    },

    /// A stop guard file exists but could not be read or parsed. Fail-closed:
    /// an unreadable tombstone still blocks a start.
    #[error("stop guard for sandbox {instance_id} exists but could not be read: {detail}")]
    StopGuardUnreadable {
        instance_id: crate::config::InstanceId,
        detail: String,
    },

    /// The stop was confirmed, but the tombstone could not be written; the
    /// delayed-start protection is missing and the outcome must not be treated
    /// as a clean stop.
    #[error(
        "stop of sandbox {instance_id} was confirmed but its stop guard could not be written: {detail}"
    )]
    StopGuardWriteFailed {
        instance_id: crate::config::InstanceId,
        detail: String,
    },

    /// A `start` was refused by the host capacity budget.
    #[error("start of sandbox {instance_id} refused by the capacity budget: {detail}")]
    CapacityExceeded {
        instance_id: crate::config::InstanceId,
        detail: String,
    },

    /// No registry record exists for the `instance_id`.
    #[error("sandbox {instance_id} was not found in the fleet registry")]
    SandboxNotFound {
        instance_id: crate::config::InstanceId,
    },

    /// The `instance_id` exists but is not usable for the requested operation
    /// (wrong state, or a failed liveness probe).
    #[error("sandbox {instance_id} is not available: {detail}")]
    SandboxUnavailable {
        instance_id: crate::config::InstanceId,
        detail: String,
    },

    /// An `extend` would push the effective deadline past the worker's
    /// `max_lifetime` cap; the extension is refused (no clamping) and a
    /// restart is the only path forward.
    #[error("extension of sandbox {instance_id} exceeds the max lifetime cap: {detail}")]
    LifetimeCapExceeded {
        instance_id: crate::config::InstanceId,
        detail: String,
    },

    /// The durable manifest could not be read or parsed. Fail-open: the
    /// supervisor starts with an empty registry and `recover()` reconciles
    /// (the host is the source of truth for what is running).
    #[error("manifest at {path} could not be loaded: {detail}")]
    Manifest { path: String, detail: String },

    /// The `Starting` record could not be durably saved to the manifest
    /// *before* the sandbox was started. The start is refused (rolled back: no
    /// sandbox booted, port released) so a crash cannot orphan a running sandbox
    /// with no durable record. Transient: redelivery retries.
    #[error("the manifest could not be saved before the sandbox was started: {detail}")]
    ManifestSaveFailed { detail: String },
}

pub type Result<T> = std::result::Result<T, WorkerError>;
