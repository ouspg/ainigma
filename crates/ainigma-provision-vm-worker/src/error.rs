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
    #[error("invalid VM specification: {0}")]
    InvalidSpec(String),

    #[error("SmolVM operation failed: {0}")]
    SmolVm(#[from] smolvm::Error),

    #[error("I/O operation failed: {0}")]
    Io(#[from] std::io::Error),

    #[error("failed to install Ctrl-C handler: {0}")]
    SignalHandler(String),

    /// A `stop`/`destroy` could not be confirmed (the stop call failed, the VM
    /// is still reachable, or the loopback port is still open). The resource
    /// stays reserved: no stop guard is written and storage is untouched.
    #[error("stop of VM {instance_id} could not be confirmed: {detail}")]
    StopNotConfirmed {
        instance_id: String,
        detail: String,
    },

    /// `start` was blocked by an existing stop guard (tombstone) for the same
    /// `instance_id`.
    #[error("start of VM {instance_id} is blocked by a stop guard written at {}", format_system_time(stopped_at))]
    StopGuardActive {
        instance_id: String,
        stopped_at: SystemTime,
    },

    /// A stop guard file exists but could not be read or parsed. Fail-closed:
    /// an unreadable tombstone still blocks a start.
    #[error("stop guard for VM {instance_id} exists but could not be read: {detail}")]
    StopGuardUnreadable {
        instance_id: String,
        detail: String,
    },

    /// The stop was confirmed, but the tombstone could not be written; the
    /// delayed-start protection is missing and the outcome must not be treated
    /// as a clean stop.
    #[error("stop of VM {instance_id} was confirmed but its stop guard could not be written: {detail}")]
    StopGuardWriteFailed {
        instance_id: String,
        detail: String,
    },

    /// A `start` was refused by the host capacity budget.
    #[error("start of VM {instance_id} refused by the capacity budget: {detail}")]
    CapacityExceeded {
        instance_id: String,
        detail: String,
    },

    /// A `start` exceeded its provisioning timeout (a hung boot/pull is a
    /// failure; the background handle's drop stops any VM it booted).
    #[error("start of VM {instance_id} exceeded its provisioning timeout")]
    ProvisioningTimeout {
        instance_id: String,
    },

    /// No registry record exists for the `instance_id`.
    #[error("VM {instance_id} was not found in the fleet registry")]
    VmNotFound {
        instance_id: String,
    },

    /// The `instance_id` exists but is not usable for the requested operation
    /// (wrong state, or a failed liveness probe).
    #[error("VM {instance_id} is not available: {detail}")]
    VmUnavailable {
        instance_id: String,
        detail: String,
    },
}

pub type Result<T> = std::result::Result<T, WorkerError>;
