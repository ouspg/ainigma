mod config;
mod error;
mod fleet;
mod lifecycle;
mod port_allocator;
mod stop_guard;
mod supervisor;

pub use config::{
    DEFAULT_CPUS, DEFAULT_LIFETIME, DEFAULT_MEMORY_MIB, DEFAULT_OVERLAY_GIB, DEFAULT_STORAGE_GIB,
    MAX_LIFETIME, ResourceSpec, ResolvedImage, ServiceSpec, VmSpec, ImageRef, is_in_port_range,
    PORT_RANGE_SIZE, PORT_RANGE_START,
};
pub use error::{Result, WorkerError};
pub use fleet::{
    CleanupState, RecoveryReport, StopReason, StoppingInfo, VmEvent, VmInfo, VmRecord,
    VmState,
};
pub use lifecycle::{
    confirm_stop, confirm_termination, ProvisionedVm, SmolVmBackend, StopPolicy, VmBackend,
    VmClient, VmInstance,
};
pub use port_allocator::PortAllocator;
pub use stop_guard::{StopGuard, StopGuardReason, StopGuardStore};
pub use supervisor::{CapacityBudget, SupervisorConfig, VmSupervisor};
