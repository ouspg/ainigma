use thiserror::Error;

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

    /// A stop could not be confirmed (the stop call failed, the sandbox is
    /// still reachable, or the loopback port is still open). The resource
    /// stays reserved and its storage is untouched.
    #[error("stop of sandbox {instance_id} could not be confirmed: {detail}")]
    StopNotConfirmed {
        instance_id: crate::config::InstanceId,
        detail: String,
    },

    /// A `start` was refused by the host capacity budget.
    #[error("start of sandbox {instance_id} refused by the capacity budget: {detail}")]
    CapacityExceeded {
        instance_id: crate::config::InstanceId,
        detail: String,
    },

    /// The sandbox is busy with another operation.
    #[error("sandbox {instance_id} is not available: {detail}")]
    SandboxUnavailable {
        instance_id: crate::config::InstanceId,
        detail: String,
    },
}

pub type Result<T> = std::result::Result<T, WorkerError>;
