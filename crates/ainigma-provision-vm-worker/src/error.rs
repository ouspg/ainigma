use thiserror::Error;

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
}

pub type Result<T> = std::result::Result<T, WorkerError>;
