/// Defines an opaque string newtype with the standard string conveniences
/// (`new`, `as_str`, `From<&str>`, `From<String>`, `Display`, `AsRef<str>`)
/// and a transparent serde representation (a plain string on the wire, so
/// the manifest/pgmq payload shape is unchanged). The wrapper does not
/// validate; validation stays at the fail-closed point (e.g.
/// `SandboxSpec::validate` → the backend's name check). One macro so every string
/// identity has identical behavior and cannot drift.
macro_rules! string_newtype {
    ($name:ident, $doc:expr) => {
        #[doc = $doc]
        #[derive(
            Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash,
            serde::Serialize, serde::Deserialize,
        )]
        #[serde(transparent)]
        pub struct $name(String);

        impl $name {
            pub fn new(id: impl Into<String>) -> Self {
                Self(id.into())
            }
            pub fn as_str(&self) -> &str {
                &self.0
            }
        }
        impl From<&str> for $name {
            fn from(value: &str) -> Self {
                Self(value.to_string())
            }
        }
        impl From<String> for $name {
            fn from(value: String) -> Self {
                Self(value)
            }
        }
        impl std::fmt::Display for $name {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str(&self.0)
            }
        }
        impl AsRef<str> for $name {
            fn as_ref(&self) -> &str {
                &self.0
            }
        }
    };
}

mod config;
mod database_worker;
mod error;
mod fleet;
mod image;
mod lifecycle;
mod manifest;
mod port_allocator;
pub mod sandbox;
mod stop_guard;
mod supervisor;
mod worker;

pub use config::{
    AssignmentId, DEFAULT_CPUS, DEFAULT_LIFETIME, DEFAULT_MAX_LIFETIME, DEFAULT_MEMORY_MIB,
    DEFAULT_OVERLAY_GIB, DEFAULT_STORAGE_GIB, DEFAULT_WARN_AHEAD, ImageRef, InstanceId,
    IsolationProfile, PORT_RANGE_SIZE, PORT_RANGE_START, ResourceSpec, SandboxRuntime, SandboxSpec,
    ServiceSpec, is_in_port_range,
};
pub use database_worker::{
    ASSIGNMENT_WORK_NOTIFICATION_CHANNEL, DatabaseWorkerConfig, DatabaseWorkerError,
    run_database_worker,
};
pub use error::{Result, WorkerError};
pub use fleet::{
    CleanupState, RecoveryReport, SandboxEvent, SandboxInfo, SandboxRecord, SandboxState,
    StopReason, StoppingInfo,
};
pub use lifecycle::{
    ProvisionedSandbox, StopPolicy, confirm_stop, confirm_termination, is_pid_alive, kill_pid,
};
pub use manifest::{JsonFileManifestStore, ManifestStore};
pub use port_allocator::PortAllocator;
#[cfg(feature = "smolvm")]
pub use sandbox::SmolVmBackend;
pub use sandbox::{PodmanBackend, SandboxBackend, SandboxInstance, backend_for};
pub use stop_guard::{StopGuard, StopGuardReason, StopGuardStore};
pub use supervisor::{CapacityBudget, SandboxSupervisor, SupervisorConfig};
pub use worker::{
    CommandId, CommandOutcome, CommandSource, HostId, InMemoryCommandSource, NoCommandSource,
    NoopStateSink, ReceivedCommand, StateSink, WorkerCommand, WorkerConfig, drain_shutdown,
    run_worker,
};
