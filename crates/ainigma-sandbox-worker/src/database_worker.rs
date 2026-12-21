//! Direct-Postgres coordinator for the sandbox capability worker.
//!
//! PostgreSQL owns durable work, leases, fencing and terminal transitions.
//! `LISTEN`/`NOTIFY` only wakes this process quickly; a missed notification is
//! harmless because startup and a bounded fallback pass always claim from the
//! durable PGMQ-backed RPC.  The synchronous [`SandboxSupervisor`] remains owned by
//! exactly one thread.  Tokio/SQLx never borrow it.

use crate::{
    ImageRef, InstanceId, IsolationProfile, LabId, ResourceSpec, SandboxEvent, SandboxRuntime,
    SandboxSpec, SandboxState, SandboxSupervisor, ServiceSpec, SupervisorConfig, WorkerError,
    backend_for,
};
use ainigma_ingress_worker::relay::{RelayAuthorization, RelayMeter, RelayReport};
use ainigma_ingress_worker::{
    database::process_heartbeats,
    relay::{RelayCloseReason, relay_buffered_metered},
    worker_protocol::{read_session_prelude, write_worker_error, write_worker_ready},
};
use ainigma_task_service::{SandboxLimits, TaskService};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use sqlx::{
    PgPool, Row,
    postgres::{PgListener, PgPoolOptions},
};
use std::{
    collections::{HashMap, HashSet},
    fs::{self, File, OpenOptions},
    net::IpAddr,
    os::fd::AsRawFd,
    os::unix::{
        fs::{FileTypeExt, MetadataExt, PermissionsExt},
        net::UnixListener as StdUnixListener,
    },
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc as std_mpsc,
    },
    thread,
    time::{Duration, Instant},
};
use thiserror::Error;
use tokio::{
    net::{TcpStream, UnixListener, UnixStream},
    sync::{Semaphore, mpsc, oneshot, watch},
};
use uuid::Uuid;

/// A short, trusted payload is emitted when durable task work becomes
/// visible.  It is deliberately not authorization or work data.
pub const TASK_WORK_NOTIFICATION_CHANNEL: &str = "ainigma_assignment_work";

const DEFAULT_LEASE_SECONDS: i32 = 300;
const DEFAULT_IDLE_POLL_SECONDS: u64 = 30;
const DEFAULT_INGRESS_PORT: u16 = 31_337;
const DEFAULT_GUEST_PORT: u16 = 31_337;
const DEFAULT_MAX_INGRESS_SESSIONS: usize = 1_024;
const INGRESS_DATABASE_TIMEOUT: Duration = Duration::from_secs(5);
/// How often the engine is asked which sandboxes still run, to find the ones
/// that died on their own (or did not survive a host restart). One engine list
/// per pass, on a background thread.
const LIVENESS_INTERVAL: Duration = Duration::from_secs(15);

/// Configuration for the production database bridge.
///
/// The database URL must authenticate as the dedicated, restricted sandbox-worker
/// login registered in `private.worker_hosts`.  It must be a direct or
/// session-pooled PostgreSQL connection: transaction pooling cannot retain a
/// `LISTEN` subscription.
#[derive(Debug)]
pub struct DatabaseWorkerConfig {
    database_url: String,
    artifact_root: Option<PathBuf>,
    ingress_host: String,
    ingress_port: u16,
    guest_port: u16,
    lease_seconds: i32,
    idle_poll_interval: Duration,
    max_inflight_provisions: usize,
    ingress_socket_path: Option<PathBuf>,
    expected_ingress_uid: Option<u32>,
    max_ingress_sessions: usize,
    isolation: IsolationProfile,
    resources: ResourceSpec,
    supervisor: SupervisorConfig,
}

impl DatabaseWorkerConfig {
    /// Read strict production configuration.  A missing database identity,
    /// or public ingress endpoint is a startup error rather
    /// than a silently idle worker.
    pub fn from_env(mut supervisor: SupervisorConfig) -> Result<Self, DatabaseWorkerError> {
        let database_url = required_env("AINIGMA_SANDBOX_WORKER_DATABASE_URL")?;
        supervisor.runtime = match std::env::var("AINIGMA_SANDBOX_RUNTIME") {
            Ok(value) => value
                .parse::<SandboxRuntime>()
                .map_err(|error| DatabaseWorkerError::Config(error.to_string()))?,
            Err(_) => SandboxRuntime::default(),
        };
        let isolation = std::env::var("AINIGMA_SANDBOX_ISOLATION_PROFILE")
            .unwrap_or_else(|_| "standard".into())
            .parse::<IsolationProfile>()
            .map_err(|error| DatabaseWorkerError::Config(error.to_string()))?;
        supervisor.capacity.max_sandboxes = env_usize(
            "AINIGMA_SANDBOX_MAX_SANDBOXES",
            supervisor.capacity.max_sandboxes,
        )?;
        supervisor.capacity.max_memory_mib = env_u32(
            "AINIGMA_SANDBOX_MAX_MEMORY_MIB",
            supervisor.capacity.max_memory_mib,
        )?;
        supervisor.capacity.max_cpus =
            env_u8("AINIGMA_SANDBOX_MAX_CPUS", supervisor.capacity.max_cpus)?;
        supervisor.capacity.max_storage_gib = env_u64(
            "AINIGMA_SANDBOX_MAX_STORAGE_GIB",
            supervisor.capacity.max_storage_gib,
        )?;
        supervisor.capacity.total_memory_mib = env_u32(
            "AINIGMA_SANDBOX_TOTAL_MEMORY_MIB",
            supervisor.capacity.total_memory_mib,
        )?;
        supervisor.capacity.total_cpus =
            env_u8("AINIGMA_SANDBOX_TOTAL_CPUS", supervisor.capacity.total_cpus)?;
        supervisor.capacity.total_storage_gib = env_u64(
            "AINIGMA_SANDBOX_TOTAL_STORAGE_GIB",
            supervisor.capacity.total_storage_gib,
        )?;
        supervisor.capacity.validate().map_err(|error| {
            DatabaseWorkerError::Config(format!("invalid sandbox host capacity: {error}"))
        })?;
        let artifact_root = std::env::var("AINIGMA_SANDBOX_ARTIFACT_ROOT")
            .ok()
            .map(|path| {
                let root = fs::canonicalize(path).map_err(|error| {
                    DatabaseWorkerError::Config(format!(
                        "AINIGMA_SANDBOX_ARTIFACT_ROOT must name an existing directory: {error}"
                    ))
                })?;
                if !root.is_dir() {
                    return Err(DatabaseWorkerError::Config(
                        "AINIGMA_SANDBOX_ARTIFACT_ROOT must be a directory".into(),
                    ));
                }
                Ok(root)
            })
            .transpose()?;
        let ingress_host = required_env("AINIGMA_SANDBOX_INGRESS_HOST")?;
        validate_ingress_host(&ingress_host)?;

        let ingress_port = env_u16("AINIGMA_SANDBOX_INGRESS_PORT", DEFAULT_INGRESS_PORT)?;
        let guest_port = env_u16("AINIGMA_SANDBOX_GUEST_PORT", DEFAULT_GUEST_PORT)?;
        let lease_seconds = env_i32("AINIGMA_SANDBOX_LEASE_SECONDS", DEFAULT_LEASE_SECONDS)?;
        if !(30..=3600).contains(&lease_seconds) {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_SANDBOX_LEASE_SECONDS must be between 30 and 3600".to_string(),
            ));
        }
        let idle_poll_seconds = env_u64(
            "AINIGMA_SANDBOX_WORKER_POLL_SECS",
            DEFAULT_IDLE_POLL_SECONDS,
        )?;
        if !(1..=300).contains(&idle_poll_seconds) {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_SANDBOX_WORKER_POLL_SECS must be between 1 and 300".to_string(),
            ));
        }
        let max_inflight_provisions = env_usize(
            "AINIGMA_SANDBOX_MAX_INFLIGHT_PROVISIONS",
            supervisor.capacity.max_sandboxes,
        )?;
        if max_inflight_provisions == 0
            || max_inflight_provisions > supervisor.capacity.max_sandboxes
        {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_SANDBOX_MAX_INFLIGHT_PROVISIONS must be between one and the host sandbox capacity"
                    .to_string(),
            ));
        }

        let ingress_socket_path =
            std::env::var_os("AINIGMA_SANDBOX_CHALLENGE_SOCKET").map(PathBuf::from);
        if let Some(path) = &ingress_socket_path
            && (!path.is_absolute()
                || path.as_os_str().as_encoded_bytes().len() > 100
                || path.as_os_str().as_encoded_bytes().contains(&0))
        {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_SANDBOX_CHALLENGE_SOCKET must be a bounded absolute Unix socket path"
                    .to_string(),
            ));
        }
        let expected_ingress_uid = match std::env::var("AINIGMA_SANDBOX_EXPECTED_INGRESS_UID") {
            Ok(value) => Some(value.parse().map_err(|_| {
                DatabaseWorkerError::Config(
                    "AINIGMA_SANDBOX_EXPECTED_INGRESS_UID must be an unsigned integer".to_string(),
                )
            })?),
            Err(_) if ingress_socket_path.is_some() => {
                return Err(DatabaseWorkerError::Config(
                    "AINIGMA_SANDBOX_EXPECTED_INGRESS_UID is required when the challenge socket is enabled"
                        .to_string(),
                ));
            }
            Err(_) => None,
        };
        let max_ingress_sessions = env_usize(
            "AINIGMA_SANDBOX_MAX_INGRESS_SESSIONS",
            DEFAULT_MAX_INGRESS_SESSIONS,
        )?;
        if !(1..=65_536).contains(&max_ingress_sessions) {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_SANDBOX_MAX_INGRESS_SESSIONS must be between one and 65536".to_string(),
            ));
        }
        supervisor.port_range_start = env_u16(
            "AINIGMA_SANDBOX_PORT_RANGE_START",
            crate::config::PORT_RANGE_START,
        )?;
        supervisor.port_range_size = env_u16(
            "AINIGMA_SANDBOX_PORT_RANGE_SIZE",
            crate::config::PORT_RANGE_SIZE,
        )?;
        if supervisor.port_range_size == 0
            || supervisor
                .port_range_start
                .checked_add(supervisor.port_range_size - 1)
                .is_none()
        {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_SANDBOX_PORT_RANGE_START and AINIGMA_SANDBOX_PORT_RANGE_SIZE must describe a non-empty valid TCP port range".to_string(),
            ));
        }
        if usize::from(supervisor.port_range_size) < supervisor.capacity.max_sandboxes {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_SANDBOX_PORT_RANGE_SIZE must cover AINIGMA_SANDBOX_MAX_SANDBOXES"
                    .to_string(),
            ));
        }

        // This is a worker-host profile, not artifact-controlled input. Until
        // the committed artifact service contract carries resource limits, an
        // operator chooses a fixed, auditable profile for this worker host.
        let defaults = ResourceSpec::default();
        let resources = ResourceSpec {
            cpus: env_u8("AINIGMA_SANDBOX_CPUS", defaults.cpus)?,
            memory_mib: env_u32("AINIGMA_SANDBOX_MEMORY_MIB", defaults.memory_mib)?,
            network: false,
            storage_gib: env_u64("AINIGMA_SANDBOX_STORAGE_GIB", defaults.storage_gib)?,
            overlay_gib: env_u64("AINIGMA_SANDBOX_OVERLAY_GIB", defaults.overlay_gib)?,
        };
        resources.validate().map_err(|error| {
            DatabaseWorkerError::Config(format!("invalid sandbox resource profile: {error}"))
        })?;
        validate_resource_profile(resources, &supervisor)?;

        Ok(Self {
            database_url,
            artifact_root,
            ingress_host,
            ingress_port,
            guest_port,
            lease_seconds,
            idle_poll_interval: Duration::from_secs(idle_poll_seconds),
            max_inflight_provisions,
            ingress_socket_path,
            expected_ingress_uid,
            max_ingress_sessions,
            isolation,
            resources,
            supervisor,
        })
    }

    #[cfg(test)]
    fn for_test(artifact_root: PathBuf) -> Self {
        Self {
            database_url: "postgresql://worker:password@example.invalid/postgres".to_string(),
            artifact_root: Some(artifact_root),
            ingress_host: "tasks.test".to_string(),
            ingress_port: DEFAULT_INGRESS_PORT,
            guest_port: DEFAULT_GUEST_PORT,
            lease_seconds: DEFAULT_LEASE_SECONDS,
            idle_poll_interval: Duration::from_secs(1),
            max_inflight_provisions: 1,
            ingress_socket_path: None,
            expected_ingress_uid: None,
            max_ingress_sessions: 8,
            isolation: IsolationProfile::Standard,
            resources: ResourceSpec::default(),
            supervisor: SupervisorConfig::default(),
        }
    }
}

fn validate_ingress_host(ingress_host: &str) -> Result<(), DatabaseWorkerError> {
    if ingress_host.trim() != ingress_host
        || ingress_host.is_empty()
        || ingress_host.chars().any(char::is_whitespace)
    {
        return Err(DatabaseWorkerError::Config(
            "AINIGMA_SANDBOX_INGRESS_HOST must be a non-empty host name without whitespace"
                .to_string(),
        ));
    }
    let normalized = ingress_host.trim_end_matches('.');
    if normalized.eq_ignore_ascii_case("localhost") {
        return Err(DatabaseWorkerError::Config(
            "AINIGMA_SANDBOX_INGRESS_HOST must be a reachable ingress, not localhost".to_string(),
        ));
    }
    if let Ok(address) = normalized.parse::<IpAddr>()
        && (address.is_loopback() || address.is_unspecified())
    {
        return Err(DatabaseWorkerError::Config(
            "AINIGMA_SANDBOX_INGRESS_HOST must not be a loopback or unspecified address"
                .to_string(),
        ));
    }
    Ok(())
}

fn validate_resource_profile(
    resources: ResourceSpec,
    supervisor: &SupervisorConfig,
) -> Result<(), DatabaseWorkerError> {
    let capacity = &supervisor.capacity;
    if resources.cpus > capacity.max_cpus
        || resources.memory_mib > capacity.max_memory_mib
        || resources.storage_gib.saturating_add(resources.overlay_gib) > capacity.max_storage_gib
    {
        return Err(DatabaseWorkerError::Config(
            "sandbox resource profile exceeds this host's per-sandbox capacity".to_string(),
        ));
    }
    Ok(())
}

#[derive(Debug, Error)]
pub enum DatabaseWorkerError {
    #[error("database worker configuration error: {0}")]
    Config(String),
    #[error("database worker database error: {0}")]
    Database(#[from] sqlx::Error),
    #[error("challenge session database operation timed out")]
    IngressDatabaseTimeout,
    #[error("database worker local state error: {0}")]
    LocalState(String),
    #[error("database worker supervisor error: {0}")]
    Supervisor(String),
    #[error("database worker lost its authorization or lease")]
    Fenced,
}

fn required_env(name: &str) -> Result<String, DatabaseWorkerError> {
    std::env::var(name).map_err(|_| DatabaseWorkerError::Config(format!("{name} is required")))
}

fn env_u16(name: &str, default: u16) -> Result<u16, DatabaseWorkerError> {
    match std::env::var(name) {
        Ok(value) => value
            .parse()
            .map_err(|_| DatabaseWorkerError::Config(format!("{name} must be an integer port"))),
        Err(_) => Ok(default),
    }
}

fn env_i32(name: &str, default: i32) -> Result<i32, DatabaseWorkerError> {
    match std::env::var(name) {
        Ok(value) => value
            .parse()
            .map_err(|_| DatabaseWorkerError::Config(format!("{name} must be an integer"))),
        Err(_) => Ok(default),
    }
}

fn env_u8(name: &str, default: u8) -> Result<u8, DatabaseWorkerError> {
    match std::env::var(name) {
        Ok(value) => value
            .parse()
            .map_err(|_| DatabaseWorkerError::Config(format!("{name} must be an integer"))),
        Err(_) => Ok(default),
    }
}

fn env_u32(name: &str, default: u32) -> Result<u32, DatabaseWorkerError> {
    match std::env::var(name) {
        Ok(value) => value
            .parse()
            .map_err(|_| DatabaseWorkerError::Config(format!("{name} must be an integer"))),
        Err(_) => Ok(default),
    }
}

fn env_u64(name: &str, default: u64) -> Result<u64, DatabaseWorkerError> {
    match std::env::var(name) {
        Ok(value) => value
            .parse()
            .map_err(|_| DatabaseWorkerError::Config(format!("{name} must be an integer"))),
        Err(_) => Ok(default),
    }
}

fn env_usize(name: &str, default: usize) -> Result<usize, DatabaseWorkerError> {
    match std::env::var(name) {
        Ok(value) => value
            .parse()
            .map_err(|_| DatabaseWorkerError::Config(format!("{name} must be an integer"))),
        Err(_) => Ok(default),
    }
}

/// Run the durable, notification-driven sandbox worker until `shutdown` becomes
/// true.  Normal shutdown leaves running sandboxes for the next worker process,
/// which adopts them; only an explicit database fence loss stops local sandboxes.
pub async fn run_database_worker(
    config: DatabaseWorkerConfig,
    shutdown: Arc<AtomicBool>,
) -> Result<(), DatabaseWorkerError> {
    // One worker process per engine: the engine's list is its only local
    // record, so a second process would act on the same sandboxes.
    let _instance_lock =
        WorkerInstanceLock::acquire(crate::sandbox::state_dir().join("worker.lock"))?;
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .acquire_timeout(Duration::from_secs(10))
        .connect_lazy(&config.database_url)?;
    let ingress_pool = PgPoolOptions::new()
        .max_connections(4)
        .acquire_timeout(INGRESS_DATABASE_TIMEOUT)
        .connect_lazy(&config.database_url)?;
    let database = Database::new(pool, ingress_pool, Uuid::new_v4(), config.lease_seconds);

    let Some(supervisor) = recover_supervisor(&database, &config.supervisor, &shutdown).await?
    else {
        return Ok(());
    };
    let mut listener = listener_with_retry(&config.database_url, &shutdown).await?;
    let (supervisor, mut supervisor_events) = SupervisorThread::spawn(supervisor)?;
    let (ingress_failure_tx, mut ingress_failure_rx) = mpsc::channel(1);
    let ingress_task = if let (Some(socket_path), Some(expected_uid)) = (
        config.ingress_socket_path.clone(),
        config.expected_ingress_uid,
    ) {
        let listener = bind_ingress_socket(&socket_path)?;
        let database = database.clone();
        let supervisor = supervisor.clone();
        let shutdown = Arc::clone(&shutdown);
        let max_sessions = config.max_ingress_sessions;
        Some(tokio::spawn(async move {
            let _guard = IngressSocketGuard(socket_path);
            if let Err(error) = run_ingress_socket(
                listener,
                expected_uid,
                max_sessions,
                database,
                supervisor,
                shutdown,
            )
            .await
            {
                let _ = ingress_failure_tx.send(error).await;
            }
        }))
    } else {
        None
    };

    tracing::info!(
        process_generation = %database.process_generation,
        max_inflight_provisions = config.max_inflight_provisions,
        "database sandbox worker is listening for durable task work"
    );

    let mut active = HashMap::<InstanceId, ActiveWork>::new();
    // The immediate first tick routes startup claims through the same retry
    // and fence-loss cleanup as later claims.
    let mut fallback = tokio::time::interval(config.idle_poll_interval);
    let mut renewal = tokio::time::interval(Duration::from_secs(
        (config.lease_seconds as u64 / 3).max(10),
    ));
    renewal.tick().await;
    // `PgListener::recv` has no cancellation handle.  Wake the select loop
    // independently so SIGINT/SIGTERM does not wait for the durable fallback
    // interval before the supervisor thread can be released.
    let mut shutdown_check = tokio::time::interval(Duration::from_secs(1));
    shutdown_check.tick().await;

    let result = loop {
        if shutdown.load(Ordering::SeqCst) {
            break Ok(());
        }
        tokio::select! {
            notification = listener.recv() => {
                match notification {
                    Ok(notification) => {
                        // Payload is intentionally ignored: the durable claim RPC is the
                        // source of truth and also handles missed/coalesced notifications.
                        tracing::debug!(channel = notification.channel(), "task work wake-up received");
                        if let Err(error) = drain_work(&database, &config, &supervisor, &mut active).await {
                            if is_fence_loss(&error) {
                                break Err(DatabaseWorkerError::Fenced);
                            }
                            tracing::warn!(%error, "claim pass after notification failed; durable fallback will retry");
                        }
                    }
                    Err(error) => {
                        tracing::warn!(%error, "database notification listener failed; SQLx will reconnect on the next receive");
                    }
                }
            }
            Some(signal) = supervisor_events.recv() => {
                if let Err(error) = handle_supervisor_signal(&database, &config, &supervisor, &mut active, signal).await {
                    if is_fence_loss(&error) {
                        break Err(DatabaseWorkerError::Fenced);
                    }
                    tracing::warn!(%error, "could not record supervisor event; retaining the fenced work for retry");
                }
            }
            _ = fallback.tick() => {
                if let Err(error) = retry_terminal_commits(&database, &config, &mut active).await {
                    if is_fence_loss(&error) {
                        break Err(DatabaseWorkerError::Fenced);
                    }
                    tracing::warn!(%error, "retrying a terminal sandbox transition failed");
                }
                if let Err(error) = drain_work(&database, &config, &supervisor, &mut active).await {
                    if is_fence_loss(&error) {
                        break Err(DatabaseWorkerError::Fenced);
                    }
                    tracing::warn!(%error, "durable fallback claim pass failed");
                }
            }
            _ = renewal.tick() => {
                if let Err(error) = renew_active_work(&database, &mut active).await {
                    if is_fence_loss(&error) {
                        break Err(DatabaseWorkerError::Fenced);
                    }
                    tracing::warn!(%error, "lease renewal failed; the current visibility window remains authoritative");
                }
                if let Err(error) = retry_terminal_commits(&database, &config, &mut active).await {
                    if is_fence_loss(&error) {
                        break Err(DatabaseWorkerError::Fenced);
                    }
                    tracing::warn!(%error, "retrying a terminal sandbox transition failed");
                }
            }
            _ = shutdown_check.tick() => {
                if shutdown.load(Ordering::SeqCst) {
                    break Ok(());
                }
            }
            Some(error) = ingress_failure_rx.recv(), if ingress_task.is_some() => {
                break Err(error);
            }
        }
    };

    if let Some(task) = ingress_task {
        task.abort();
        let _ = task.await;
    }
    if matches!(result, Err(DatabaseWorkerError::Fenced)) {
        tracing::error!("database fence lost; stopping local sandboxes before this process exits");
        if let Err(error) = supervisor.stop_all().await {
            tracing::error!(%error, "supervisor could not confirm the fenced sandbox stop");
        }
    } else {
        let _ = supervisor.shutdown().await;
    }
    result
}

struct IngressSocketGuard(PathBuf);

impl Drop for IngressSocketGuard {
    fn drop(&mut self) {
        if let Err(error) = fs::remove_file(&self.0)
            && error.kind() != std::io::ErrorKind::NotFound
        {
            tracing::warn!(path = %self.0.display(), %error, "could not remove owned challenge socket");
        }
    }
}

fn bind_ingress_socket(path: &Path) -> Result<UnixListener, DatabaseWorkerError> {
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .ok_or_else(|| {
            DatabaseWorkerError::Config("challenge socket path has no parent directory".to_string())
        })?;
    let expected_uid = unsafe { libc::geteuid() };
    let expected_gid = unsafe { libc::getegid() };
    let inspect_error = |error: std::io::Error| {
        DatabaseWorkerError::LocalState(format!(
            "cannot inspect challenge socket directory {}: {error}",
            parent.display()
        ))
    };
    let metadata = match fs::symlink_metadata(parent) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            fs::create_dir_all(parent).map_err(|error| {
                DatabaseWorkerError::LocalState(format!(
                    "cannot create challenge socket directory {}: {error}",
                    parent.display()
                ))
            })?;
            // A new directory takes its parent's group on macOS and BSD, and
            // under a setgid parent on Linux. The socket contract needs ours.
            std::os::unix::fs::chown(parent, None, Some(expected_gid))
                .and_then(|()| fs::set_permissions(parent, fs::Permissions::from_mode(0o750)))
                .map_err(|error| {
                    DatabaseWorkerError::LocalState(format!(
                        "cannot protect challenge socket directory {}: {error}",
                        parent.display()
                    ))
                })?;
            fs::symlink_metadata(parent).map_err(inspect_error)?
        }
        Err(error) => return Err(inspect_error(error)),
    };
    let mode = metadata.permissions().mode() & 0o777;
    if !metadata.is_dir()
        || metadata.file_type().is_symlink()
        || metadata.uid() != expected_uid
        || metadata.gid() != expected_gid
        || !matches!(mode, 0o700 | 0o750)
    {
        return Err(DatabaseWorkerError::Config(
            "challenge socket parent must be an owned 0700 or 0750 directory".to_string(),
        ));
    }
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            if !metadata.file_type().is_socket() {
                return Err(DatabaseWorkerError::LocalState(format!(
                    "refusing to replace non-socket path {}",
                    path.display()
                )));
            }
            if std::os::unix::net::UnixStream::connect(path).is_ok() {
                return Err(DatabaseWorkerError::LocalState(format!(
                    "challenge socket {} is already serving",
                    path.display()
                )));
            }
            fs::remove_file(path).map_err(|error| {
                DatabaseWorkerError::LocalState(format!(
                    "cannot remove stale challenge socket {}: {error}",
                    path.display()
                ))
            })?;
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => {
            return Err(DatabaseWorkerError::LocalState(format!(
                "cannot inspect challenge socket {}: {error}",
                path.display()
            )));
        }
    }
    let listener = StdUnixListener::bind(path).map_err(|error| {
        DatabaseWorkerError::LocalState(format!(
            "cannot bind challenge socket {}: {error}",
            path.display()
        ))
    })?;
    // The sandbox worker owns the socket while the dedicated challenge group lets
    // the separately-identified ingress user connect. SO_PEERCRED checks on
    // both sides remain authoritative after this filesystem gate.
    fs::set_permissions(path, fs::Permissions::from_mode(0o660)).map_err(|error| {
        DatabaseWorkerError::LocalState(format!(
            "cannot protect challenge socket {}: {error}",
            path.display()
        ))
    })?;
    listener.set_nonblocking(true).map_err(|error| {
        DatabaseWorkerError::LocalState(format!(
            "cannot make challenge socket nonblocking: {error}"
        ))
    })?;
    UnixListener::from_std(listener).map_err(|error| {
        DatabaseWorkerError::LocalState(format!(
            "cannot register challenge socket with Tokio: {error}"
        ))
    })
}

async fn run_ingress_socket(
    listener: UnixListener,
    expected_ingress_uid: u32,
    max_sessions: usize,
    database: Database,
    supervisor: SupervisorThread,
    shutdown: Arc<AtomicBool>,
) -> Result<(), DatabaseWorkerError> {
    let sessions = Arc::new(Semaphore::new(max_sessions));
    let mut shutdown_check = tokio::time::interval(Duration::from_secs(1));
    shutdown_check.tick().await;
    // Managed work requires a serving challenge socket. Tie availability to
    // this listener so a worker without one cannot advertise a usable route.
    let heartbeats = database.heartbeats();
    tokio::pin!(heartbeats);
    loop {
        tokio::select! {
            error = &mut heartbeats => {
                tracing::error!(%error, "database rejected sandbox process heartbeat");
                return Err(DatabaseWorkerError::Fenced);
            }
            accepted = listener.accept() => {
                let (mut stream, _) = accepted.map_err(|error| {
                    DatabaseWorkerError::LocalState(format!("challenge socket accept failed: {error}"))
                })?;
                let Ok(permit) = Arc::clone(&sessions).try_acquire_owned() else {
                    let _ = write_worker_error(&mut stream).await;
                    continue;
                };
                let database = database.clone();
                let supervisor = supervisor.clone();
                tokio::spawn(async move {
                    if let Err(error) = handle_ingress_stream(
                        &mut stream,
                        expected_ingress_uid,
                        &database,
                        &supervisor,
                    ).await {
                        tracing::debug!(%error, "worker challenge stream closed before relay completion");
                    }
                    drop(permit);
                });
            }
            _ = shutdown_check.tick() => {
                if shutdown.load(Ordering::SeqCst) {
                    return Ok(());
                }
            }
        }
    }
}

async fn handle_ingress_stream(
    stream: &mut UnixStream,
    configured_ingress_uid: u32,
    database: &Database,
    supervisor: &SupervisorThread,
) -> Result<(), DatabaseWorkerError> {
    let peer_uid = stream
        .peer_cred()
        .map_err(|error| {
            DatabaseWorkerError::LocalState(format!("cannot authenticate ingress peer: {error}"))
        })?
        .uid();
    if peer_uid != configured_ingress_uid {
        let _ = write_worker_error(stream).await;
        return Err(DatabaseWorkerError::LocalState(
            "challenge socket peer identity mismatch".to_string(),
        ));
    }
    let session_id = read_session_prelude(stream).await.map_err(|error| {
        DatabaseWorkerError::LocalState(format!("invalid worker session prelude: {error}"))
    })?;
    let mut session = match database.claim_ingress_session(session_id).await {
        Ok(session) => session,
        Err(error) => {
            let _ = write_worker_error(stream).await;
            return Err(error);
        }
    };
    if session.expected_ingress_uid != configured_ingress_uid
        || session.expected_ingress_uid != peer_uid
    {
        close_failed_worker_session(database, session_id, "ingress peer binding mismatch").await;
        let _ = write_worker_error(stream).await;
        return Err(DatabaseWorkerError::LocalState(
            "database ingress peer identity did not match the local endpoint".to_string(),
        ));
    }
    let mut pinned = match supervisor
        .pin_ingress_backend(session.lab, session.target)
        .await
    {
        Ok(pinned) => pinned,
        Err(error) => {
            close_failed_worker_session(database, session_id, "local incarnation unavailable")
                .await;
            let _ = write_worker_error(stream).await;
            return Err(error);
        }
    };
    let address = std::net::SocketAddr::from(([127, 0, 0, 1], pinned.local_host_port));
    let mut backend = tokio::select! {
        connected = tokio::time::timeout(Duration::from_secs(5), TcpStream::connect(address)) => {
            match connected {
                Ok(Ok(stream)) => stream,
                _ => {
                    close_failed_worker_session(database, session_id, "loopback service unavailable").await;
                    let _ = write_worker_error(stream).await;
                    return Err(DatabaseWorkerError::LocalState(
                        "authorized loopback service could not be opened".to_string()
                    ));
                }
            }
        }
        changed = pinned.cancellation.changed() => {
            let _ = changed;
            close_failed_worker_session(database, session_id, "sandbox cleanup began during opening").await;
            let _ = write_worker_error(stream).await;
            return Ok(());
        }
    };
    if *pinned.cancellation.borrow() {
        close_failed_worker_session(database, session_id, "sandbox cleanup began during opening")
            .await;
        let _ = write_worker_error(stream).await;
        return Ok(());
    }
    // Renew after opening the real backend: this may extend a lab near expiry
    // and gives the relay its current lease before any participant payload flows.
    session.authorization = match database.renew_ingress_session(session_id, 0, 0).await {
        Ok(Some(authorization)) if authorization.authorized => authorization,
        result => {
            tracing::debug!(?result, "initial worker relay authorization unavailable");
            close_failed_worker_session(database, session_id, "backend authorization unavailable")
                .await;
            let _ = write_worker_error(stream).await;
            return Ok(());
        }
    };
    write_worker_ready(stream).await.map_err(|error| {
        DatabaseWorkerError::LocalState(format!("cannot confirm worker readiness: {error}"))
    })?;
    let (authorization_tx, authorization_rx) = watch::channel(session.authorization);
    let meter = RelayMeter::default();
    let report = {
        let renewal = renew_worker_ingress_session(
            database,
            session.session_id,
            authorization_tx,
            &mut pinned.cancellation,
            &meter,
        );
        let relay = relay_buffered_metered(stream, &mut backend, &[], authorization_rx, &meter);
        tokio::pin!(renewal, relay);
        tokio::select! {
            result = &mut relay => worker_relay_report(result),
            () = &mut renewal => worker_relay_report(relay.as_mut().await),
        }
    };
    if let Err(error) = database
        .close_ingress_session(session.session_id, report, report.reason.outcome())
        .await
    {
        tracing::warn!(%error, "worker challenge session close report failed");
    }
    drop(pinned);
    Ok(())
}

fn worker_relay_report(
    result: Result<RelayReport, ainigma_ingress_worker::relay::RelayError>,
) -> RelayReport {
    result.unwrap_or(RelayReport {
        input_bytes: 0,
        output_bytes: 0,
        reason: RelayCloseReason::PeerError,
    })
}

async fn renew_worker_ingress_session(
    database: &Database,
    session_id: Uuid,
    authorization: watch::Sender<RelayAuthorization>,
    cleanup: &mut watch::Receiver<bool>,
    meter: &RelayMeter,
) {
    let mut interval = tokio::time::interval(Duration::from_secs(10));
    interval.tick().await;
    loop {
        tokio::select! {
            changed = cleanup.changed() => {
                if changed.is_err() || *cleanup.borrow() {
                    let mut revoked = *authorization.borrow();
                    revoked.authorized = false;
                    let _ = authorization.send(revoked);
                    return;
                }
            }
            _ = interval.tick() => {
                let (input_bytes, output_bytes) = meter.snapshot();
                match database.renew_ingress_session(session_id, input_bytes, output_bytes).await {
                    Ok(Some(updated)) => {
                        if authorization.send(updated).is_err() {
                            return;
                        }
                    }
                    Ok(None) => {
                        let mut revoked = *authorization.borrow();
                        revoked.authorized = false;
                        let _ = authorization.send(revoked);
                        return;
                    }
                    Err(error) => {
                        tracing::debug!(%error, "worker session renewal failed; retaining current lease");
                    }
                }
            }
        }
    }
}

async fn close_failed_worker_session(database: &Database, session_id: Uuid, reason: &str) {
    if let Err(error) = database
        .close_ingress_session(
            session_id,
            RelayReport {
                input_bytes: 0,
                output_bytes: 0,
                reason: RelayCloseReason::PeerError,
            },
            reason,
        )
        .await
    {
        tracing::warn!(%error, "worker backend failure could not be reported");
    }
}

async fn recover_supervisor(
    database: &Database,
    config: &SupervisorConfig,
    shutdown: &AtomicBool,
) -> Result<Option<SandboxSupervisor>, DatabaseWorkerError> {
    let ready = loop {
        if shutdown.load(Ordering::SeqCst) {
            return Ok(None);
        }
        match database.start_process().await {
            Ok(ready) => break ready,
            Err(error) if is_fence_loss(&error) => return Err(DatabaseWorkerError::Fenced),
            Err(error) => {
                tracing::warn!(%error, "could not register the worker process; retrying");
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        }
    };
    // Retry an unavailable engine without registering a new fencing epoch.
    let backend = backend_for(config.runtime);
    while !shutdown.load(Ordering::SeqCst) {
        match SandboxSupervisor::recover(Arc::clone(&backend), config.clone(), &ready) {
            Ok(supervisor) => return Ok(Some(supervisor)),
            Err(error @ WorkerError::InvalidSpec(_)) => {
                return Err(DatabaseWorkerError::Config(error.to_string()));
            }
            Err(error) => {
                tracing::warn!(%error, "could not read the startup engine inventory; retrying");
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        }
    }
    Ok(None)
}

async fn listener_with_retry(
    database_url: &str,
    shutdown: &AtomicBool,
) -> Result<PgListener, DatabaseWorkerError> {
    loop {
        if shutdown.load(Ordering::SeqCst) {
            return Err(DatabaseWorkerError::LocalState(
                "shutdown requested before the notification listener connected".to_string(),
            ));
        }
        match PgListener::connect(database_url).await {
            Ok(mut listener) => match listener.listen(TASK_WORK_NOTIFICATION_CHANNEL).await {
                Ok(()) => return Ok(listener),
                Err(error) => {
                    tracing::warn!(%error, "could not subscribe to PostgreSQL task-work notifications; retrying");
                    tokio::time::sleep(Duration::from_secs(2)).await;
                }
            },
            Err(error) => {
                tracing::warn!(%error, "could not open direct PostgreSQL notification session; retrying");
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        }
    }
}

#[derive(Clone)]
struct Database {
    pool: PgPool,
    ingress_pool: PgPool,
    process_generation: Uuid,
    lease_seconds: i32,
}

impl Database {
    fn new(
        pool: PgPool,
        ingress_pool: PgPool,
        process_generation: Uuid,
        lease_seconds: i32,
    ) -> Self {
        Self {
            pool,
            ingress_pool,
            process_generation,
            lease_seconds,
        }
    }

    async fn start_process(&self) -> Result<Vec<LabId>, DatabaseWorkerError> {
        // Establish ownership and snapshot this host's ready labs before engine
        // inspection. No database lock is held while the engine is contacted.
        let mut tx = self.pool.begin().await?;
        sqlx::query("select private.start_worker_process($1)")
            .bind(self.process_generation)
            .execute(&mut *tx)
            .await?;
        let ready = sqlx::query_as::<_, (Uuid, Uuid)>(
            "select instance_id, instance_incarnation from private.list_ready_task_instances($1)",
        )
        .bind(self.process_generation)
        .fetch_all(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(ready
            .into_iter()
            .map(|(instance, incarnation)| LabId {
                instance,
                incarnation,
            })
            .collect())
    }

    async fn heartbeats(&self) -> sqlx::Error {
        process_heartbeats(INGRESS_DATABASE_TIMEOUT, || {
            sqlx::query("select private.heartbeat_worker_process($1)")
                .bind(self.process_generation)
                .execute(&self.pool)
        })
        .await
    }

    async fn claim_provision(&self) -> Result<Option<ProvisionClaim>, DatabaseWorkerError> {
        let row = sqlx::query(
            "select operation_id, claim from private.claim_next_task_work($1, 'provision_instance', $2)",
        )
        .bind(self.process_generation)
        .bind(self.lease_seconds)
        .fetch_optional(&self.pool)
        .await?;
        let claim = row.map(ProvisionClaim::from_row).transpose();
        if let Err(error) = &claim {
            tracing::warn!(%error, "received an unparseable provision claim from the durable RPC");
        }
        claim
    }

    async fn claim_cleanup(&self) -> Result<Option<CleanupClaim>, DatabaseWorkerError> {
        let row = sqlx::query(
            "select operation_id, claim from private.claim_next_task_work($1, 'cleanup_instance', $2)",
        )
        .bind(self.process_generation)
        .bind(self.lease_seconds)
        .fetch_optional(&self.pool)
        .await?;
        let claim = row.map(CleanupClaim::from_row).transpose();
        if let Err(error) = &claim {
            tracing::warn!(%error, "received an unparseable cleanup claim from the durable RPC");
        }
        claim
    }

    async fn work_input(&self, claim: &ProvisionClaim) -> Result<WorkInput, DatabaseWorkerError> {
        // Resolve the committed image and any managed deadline under one lease.
        let row = sqlx::query(
            "select image_ref, image_digest, deadline_epoch \
             from private.get_task_instance_input($1, $2)",
        )
        .bind(claim.operation_id)
        .bind(claim.lease_token)
        .fetch_optional(&self.pool)
        .await?
        .ok_or_else(|| {
            DatabaseWorkerError::LocalState(
                "claimed provision has no committed artifact input".to_string(),
            )
        })?;
        let image_ref = row
            .try_get::<Option<String>, _>("image_ref")?
            .ok_or_else(|| {
                DatabaseWorkerError::LocalState("sandbox work input omitted image_ref".to_string())
            })?;
        let image_digest = row
            .try_get::<Option<String>, _>("image_digest")?
            .ok_or_else(|| {
                DatabaseWorkerError::LocalState(
                    "sandbox work input omitted image_digest".to_string(),
                )
            })?;
        Ok(WorkInput {
            image_ref,
            image_digest,
            deadline_epoch: row.try_get("deadline_epoch")?,
        })
    }

    async fn renew_provision(&self, claim: &ProvisionClaim) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select private.renew_task_instance_provision($1, $2, $3)")
            .bind(claim.operation_id)
            .bind(claim.lease_token)
            .bind(self.lease_seconds)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }

    async fn renew_cleanup(&self, claim: &CleanupClaim) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select private.renew_task_instance_cleanup($1, $2, $3)")
            .bind(claim.control_operation_id)
            .bind(claim.lease_token)
            .bind(self.lease_seconds)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }

    async fn complete_provision(
        &self,
        claim: &ProvisionClaim,
        config: &DatabaseWorkerConfig,
    ) -> Result<(), DatabaseWorkerError> {
        let provider_ref = match config.supervisor.runtime {
            SandboxRuntime::Podman => format!("podman:{}", claim.name()),
            #[cfg(feature = "smolvm")]
            SandboxRuntime::SmolVm => format!("smolvm:{}", claim.instance_id),
        };
        sqlx::query(
            "select 1 from private.complete_task_instance_provision($1, $2, $3, $4, $5, 'tcp', $6, $7)",
        )
        .bind(claim.operation_id)
        .bind(claim.lease_token)
        .bind(claim.instance_id)
        .bind(claim.instance_incarnation)
        .bind(provider_ref)
        .bind(&config.ingress_host)
        .bind(i32::from(config.ingress_port))
        .fetch_optional(&self.pool)
        .await?;
        Ok(())
    }

    async fn fail_provision(
        &self,
        claim: &ProvisionClaim,
        reason: &str,
    ) -> Result<(), DatabaseWorkerError> {
        let result =
            sqlx::query("select 1 from private.fail_task_instance_provision($1, $2, $3, $4, $5)")
                .bind(claim.operation_id)
                .bind(claim.lease_token)
                .bind(claim.instance_id)
                .bind(claim.instance_incarnation)
                .bind(reason)
                .fetch_optional(&self.pool)
                .await
                .map_err(DatabaseWorkerError::from);
        match result {
            // The lab already ended, so there is no provision left to fail.
            Err(error) if is_provision_superseded(&error) => Ok(()),
            result => result.map(drop),
        }
    }

    /// Report a lab whose sandbox is dead. Returns whether the lab still
    /// needs that sandbox's slot: `false` means no open lab owns it, so the
    /// worker removes it itself.
    async fn report_lost(&self, lab: LabId) -> Result<bool, DatabaseWorkerError> {
        Ok(
            sqlx::query_scalar("select private.report_task_instance_lost($1, $2, $3)")
                .bind(self.process_generation)
                .bind(lab.instance)
                .bind(lab.incarnation)
                .fetch_one(&self.pool)
                .await?,
        )
    }

    async fn complete_cleanup(&self, claim: &CleanupClaim) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select 1 from private.complete_task_instance_cleanup($1, $2, $3, $4)")
            .bind(claim.control_operation_id)
            .bind(claim.lease_token)
            .bind(claim.instance_id)
            .bind(claim.instance_incarnation)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }

    async fn claim_ingress_session(
        &self,
        session_id: Uuid,
    ) -> Result<WorkerIngressSession, DatabaseWorkerError> {
        let request_started = tokio::time::Instant::now();
        let row = self
            .ingress_timed(
                sqlx::query(
                    "select claimed, result_code, instance_id, instance_incarnation, service_name, \
             greatest(0, floor(extract(epoch from (hard_deadline_at - clock_timestamp())) * 1000))::bigint as hard_ms, \
             idle_timeout_seconds, max_input_bytes, max_output_bytes, \
             greatest(0, floor(extract(epoch from (worker_lease_expires_at - clock_timestamp())) * 1000))::bigint as lease_ms, \
             expected_ingress_peer_uid, managed_image_digest, managed_deadline_epoch \
             from private.claim_worker_ingress_session($1, $2)",
                )
                .bind(session_id)
                .bind(self.process_generation)
                .fetch_one(&self.ingress_pool),
            )
            .await?;
        if !row.try_get::<bool, _>("claimed")? {
            return Err(DatabaseWorkerError::LocalState(format!(
                "challenge claim denied: {}",
                row.try_get::<String, _>("result_code")?
            )));
        }
        let target = match IngressTarget::from_claim(
            row.try_get("managed_image_digest")?,
            row.try_get("managed_deadline_epoch")?,
        ) {
            Ok(target) => target,
            Err(error) => {
                close_failed_worker_session(self, session_id, "invalid managed target").await;
                return Err(error);
            }
        };
        let service_name: String = required_row(&row, "service_name")?;
        if service_name != "main" {
            return Err(DatabaseWorkerError::LocalState(
                "challenge claim selected an unsupported service".to_string(),
            ));
        }
        let hard_ms: i64 = required_row(&row, "hard_ms")?;
        let lease_ms: i64 = required_row(&row, "lease_ms")?;
        let idle_seconds: i32 = required_row(&row, "idle_timeout_seconds")?;
        let max_input: i64 = required_row(&row, "max_input_bytes")?;
        let max_output: i64 = required_row(&row, "max_output_bytes")?;
        let expected_uid: i64 = required_row(&row, "expected_ingress_peer_uid")?;
        let hard_duration = duration_from_millis(hard_ms)?;
        let hard_deadline = request_started + hard_duration;
        Ok(WorkerIngressSession {
            session_id,
            lab: LabId {
                instance: required_row(&row, "instance_id")?,
                incarnation: required_row(&row, "instance_incarnation")?,
            },
            target,
            expected_ingress_uid: u32::try_from(expected_uid).map_err(|_| {
                DatabaseWorkerError::LocalState(
                    "challenge claim contained an invalid ingress peer UID".to_string(),
                )
            })?,
            authorization: RelayAuthorization {
                authorized: hard_deadline > tokio::time::Instant::now(),
                lease_deadline: request_started
                    + duration_from_millis(lease_ms)?.min(hard_duration),
                hard_deadline,
                idle_timeout: Duration::from_secs(u64::try_from(idle_seconds).map_err(|_| {
                    DatabaseWorkerError::LocalState(
                        "challenge claim contained an invalid idle timeout".to_string(),
                    )
                })?),
                max_input_bytes: u64::try_from(max_input).map_err(|_| {
                    DatabaseWorkerError::LocalState(
                        "challenge claim contained an invalid input limit".to_string(),
                    )
                })?,
                max_output_bytes: u64::try_from(max_output).map_err(|_| {
                    DatabaseWorkerError::LocalState(
                        "challenge claim contained an invalid output limit".to_string(),
                    )
                })?,
            },
        })
    }

    async fn renew_ingress_session(
        &self,
        session_id: Uuid,
        input_bytes: u64,
        output_bytes: u64,
    ) -> Result<Option<RelayAuthorization>, DatabaseWorkerError> {
        let request_started = tokio::time::Instant::now();
        let reports = serde_json::json!([{
            "session_id": session_id,
            "input_bytes": input_bytes,
            "output_bytes": output_bytes
        }]);
        let row = self
            .ingress_timed(
                sqlx::query(
                    "select renewed, \
             greatest(0, floor(extract(epoch from (lease_expires_at - clock_timestamp())) * 1000))::bigint as lease_ms, \
             greatest(0, floor(extract(epoch from (hard_deadline_at - clock_timestamp())) * 1000))::bigint as hard_ms, \
             idle_timeout_seconds, max_input_bytes, max_output_bytes \
             from private.renew_ingress_sessions($1, $2)",
                )
                .bind(self.process_generation)
                .bind(reports)
                .fetch_one(&self.ingress_pool),
            )
            .await?;
        if !row.try_get::<bool, _>("renewed")? {
            return Ok(None);
        }
        let hard_duration = duration_from_millis(required_row(&row, "hard_ms")?)?;
        let hard_deadline = request_started + hard_duration;
        Ok(Some(RelayAuthorization {
            authorized: hard_deadline > tokio::time::Instant::now(),
            lease_deadline: request_started
                + duration_from_millis(required_row(&row, "lease_ms")?)?.min(hard_duration),
            hard_deadline,
            idle_timeout: Duration::from_secs(
                u64::try_from(required_row::<i32>(&row, "idle_timeout_seconds")?).map_err(
                    |_| {
                        DatabaseWorkerError::LocalState(
                            "challenge renewal contained an invalid idle timeout".to_string(),
                        )
                    },
                )?,
            ),
            max_input_bytes: u64::try_from(required_row::<i64>(&row, "max_input_bytes")?).map_err(
                |_| {
                    DatabaseWorkerError::LocalState(
                        "challenge renewal contained an invalid input limit".to_string(),
                    )
                },
            )?,
            max_output_bytes: u64::try_from(required_row::<i64>(&row, "max_output_bytes")?)
                .map_err(|_| {
                    DatabaseWorkerError::LocalState(
                        "challenge renewal contained an invalid output limit".to_string(),
                    )
                })?,
        }))
    }

    async fn close_ingress_session(
        &self,
        session_id: Uuid,
        report: RelayReport,
        reason: &str,
    ) -> Result<(), DatabaseWorkerError> {
        let reason = bounded_utf8(reason, 255);
        let reports = serde_json::json!([{
            "session_id": session_id,
            "input_bytes": report.input_bytes,
            "output_bytes": report.output_bytes,
            "outcome": report.reason.outcome(),
            "reason": reason
        }]);
        self.ingress_timed(
            sqlx::query("select * from private.close_ingress_sessions($1, $2)")
                .bind(self.process_generation)
                .bind(reports)
                .execute(&self.ingress_pool),
        )
        .await?;
        Ok(())
    }

    async fn ingress_timed<F, T>(&self, future: F) -> Result<T, DatabaseWorkerError>
    where
        F: std::future::Future<Output = Result<T, sqlx::Error>>,
    {
        tokio::time::timeout(INGRESS_DATABASE_TIMEOUT, future)
            .await
            .map_err(|_| DatabaseWorkerError::IngressDatabaseTimeout)?
            .map_err(DatabaseWorkerError::Database)
    }
}

fn required_row<T>(
    row: &sqlx::postgres::PgRow,
    name: &'static str,
) -> Result<T, DatabaseWorkerError>
where
    T: for<'r> sqlx::Decode<'r, sqlx::Postgres> + sqlx::Type<sqlx::Postgres>,
{
    row.try_get::<Option<T>, _>(name)?.ok_or_else(|| {
        DatabaseWorkerError::LocalState(format!("challenge database result omitted {name}"))
    })
}

fn duration_from_millis(value: i64) -> Result<Duration, DatabaseWorkerError> {
    Ok(Duration::from_millis(u64::try_from(value).map_err(
        |_| {
            DatabaseWorkerError::LocalState(
                "challenge database result contained a negative deadline".to_string(),
            )
        },
    )?))
}

fn bounded_utf8(value: &str, maximum: usize) -> &str {
    let mut boundary = maximum.min(value.len());
    while !value.is_char_boundary(boundary) {
        boundary -= 1;
    }
    &value[..boundary]
}

#[derive(Debug)]
struct WorkerIngressSession {
    session_id: Uuid,
    lab: LabId,
    target: IngressTarget,
    expected_ingress_uid: u32,
    authorization: RelayAuthorization,
}

/// The database authorizes the target independently of the engine's labels.
#[derive(Debug)]
enum IngressTarget {
    Teaching,
    Managed {
        image_id: String,
        deadline_epoch: u64,
    },
}

impl IngressTarget {
    fn from_claim(
        digest: Option<String>,
        deadline: Option<i64>,
    ) -> Result<Self, DatabaseWorkerError> {
        let invalid = || {
            DatabaseWorkerError::LocalState(
                "challenge claim contained an invalid managed target".into(),
            )
        };
        match (digest, deadline) {
            (None, None) => Ok(Self::Teaching),
            (Some(digest), Some(deadline)) => {
                let image_id = format!("sha256:{digest}");
                crate::image::validate_local_image_id(&image_id).map_err(|_| invalid())?;
                let deadline_epoch = u64::try_from(deadline).map_err(|_| invalid())?;
                IsolationProfile::RangeHttp { deadline_epoch }
                    .remaining()
                    .map_err(|_| invalid())?;
                Ok(Self::Managed {
                    image_id,
                    deadline_epoch,
                })
            }
            _ => Err(invalid()),
        }
    }

    fn allows(&self, spec: &SandboxSpec) -> bool {
        match (self, spec.isolation) {
            (Self::Teaching, IsolationProfile::Standard | IsolationProfile::SetuidExercise) => true,
            (
                Self::Managed {
                    image_id,
                    deadline_epoch,
                },
                IsolationProfile::RangeHttp {
                    deadline_epoch: actual,
                },
            ) => {
                *deadline_epoch == actual
                    && matches!(&spec.image, ImageRef::Local(id) if id == image_id)
            }
            _ => false,
        }
    }
}

#[derive(Clone, Debug)]
struct ProvisionClaim {
    operation_id: Uuid,
    instance_id: Uuid,
    instance_incarnation: Uuid,
    lease_token: Uuid,
    service: Option<TaskService>,
    sandbox_limits: Option<SandboxLimits>,
}

impl ProvisionClaim {
    fn from_row(row: sqlx::postgres::PgRow) -> Result<Self, DatabaseWorkerError> {
        Self::from_json(row.try_get("operation_id")?, row.try_get("claim")?)
    }

    fn from_json(
        operation_id: Uuid,
        claim: serde_json::Value,
    ) -> Result<Self, DatabaseWorkerError> {
        Ok(Self {
            operation_id,
            instance_id: json_uuid(&claim, "instance_id")?,
            instance_incarnation: json_uuid(&claim, "instance_incarnation")?,
            lease_token: json_uuid(&claim, "provision_lease_token")?,
            sandbox_limits: claim
                .get("sandbox_limits")
                .map(SandboxLimits::deserialize)
                .transpose()
                .map_err(|_| {
                    DatabaseWorkerError::LocalState("claim contained invalid sandbox limits".into())
                })?,
            // Only an absent field denotes a legacy release. A malformed
            // declaration must never silently select a weaker probe.
            service: claim
                .get("service")
                .map(|value| {
                    // The publisher has already resolved defaults. Never accept
                    // a positional array or a missing probe as implicit TCP.
                    let invalid = || {
                        DatabaseWorkerError::LocalState("claim contained invalid service".into())
                    };
                    let probe = value.get("readiness").ok_or_else(invalid)?;
                    if probe.get("type").and_then(|kind| kind.as_str()) == Some("http")
                        && probe.get("status").is_none()
                    {
                        return Err(invalid());
                    }
                    TaskService::deserialize(value).map_err(|_| invalid())
                })
                .transpose()?,
        })
    }

    fn name(&self) -> InstanceId {
        InstanceId::for_lab(self.instance_id)
    }
}

#[derive(Clone, Debug)]
struct CleanupClaim {
    control_operation_id: Uuid,
    instance_id: Uuid,
    instance_incarnation: Uuid,
    lease_token: Uuid,
}

impl CleanupClaim {
    fn from_row(row: sqlx::postgres::PgRow) -> Result<Self, DatabaseWorkerError> {
        let control_operation_id = row.try_get("operation_id")?;
        let claim: serde_json::Value = row.try_get("claim")?;
        Ok(Self {
            control_operation_id,
            instance_id: json_uuid(&claim, "instance_id")?,
            instance_incarnation: json_uuid(&claim, "instance_incarnation")?,
            lease_token: json_uuid(&claim, "lease_token")?,
        })
    }

    fn name(&self) -> InstanceId {
        InstanceId::for_lab(self.instance_id)
    }
}

struct WorkInput {
    image_ref: String,
    image_digest: String,
    deadline_epoch: Option<i64>,
}

fn json_string(value: &serde_json::Value, key: &str) -> Result<String, DatabaseWorkerError> {
    value
        .get(key)
        .and_then(serde_json::Value::as_str)
        .map(ToOwned::to_owned)
        .ok_or_else(|| DatabaseWorkerError::LocalState(format!("claim omitted required {key}")))
}

fn json_uuid(value: &serde_json::Value, key: &str) -> Result<Uuid, DatabaseWorkerError> {
    let value = json_string(value, key)?;
    Uuid::parse_str(&value)
        .map_err(|_| DatabaseWorkerError::LocalState(format!("claim contained invalid UUID {key}")))
}

/// OCI is the default channel. Local `sha256:<image-id>` values are accepted
/// only for the colocated Podman store and are never pulled.
fn artifact_image(input: &WorkInput, artifact_root: Option<&Path>) -> Result<ImageRef, String> {
    if input.image_ref.starts_with("sha256:") {
        crate::image::validate_local_image_id(&input.image_ref).map_err(|e| e.to_string())?;
        let expected = format!("sha256:{}", input.image_digest);
        if input.image_ref != expected {
            return Err("local image ID does not match its committed SHA-256 digest".to_string());
        }
        return Ok(ImageRef::Local(input.image_ref.clone()));
    }
    // Reject managed archives before resolving or hashing a local file.
    if input.deadline_epoch.is_some() {
        return Err("managed instances require a local generation image ID".into());
    }
    let Some(path) = input.image_ref.strip_prefix("file://") else {
        return crate::image::committed_oci_reference(&input.image_ref, &input.image_digest)
            .map(ImageRef::Oci)
            .map_err(|e| e.to_string());
    };
    let artifact_root =
        artifact_root.ok_or("local tar inputs require AINIGMA_SANDBOX_ARTIFACT_ROOT")?;
    if path.contains('%') {
        return Err("artifact_ref must not use percent-encoded file paths".to_string());
    }
    let path = PathBuf::from(path);
    if !path.is_absolute() {
        return Err("artifact_ref must contain an absolute file path".to_string());
    }
    let path = fs::canonicalize(&path)
        .map_err(|error| format!("artifact file cannot be resolved: {error}"))?;
    if !path.starts_with(artifact_root) {
        return Err("artifact file is outside AINIGMA_SANDBOX_ARTIFACT_ROOT".to_string());
    }
    if !path.is_file() {
        return Err("artifact_ref must name a file, not a directory".to_string());
    }
    let digest =
        sha256_file(&path).map_err(|error| format!("cannot hash artifact file: {error}"))?;
    if !constant_time_eq(digest.as_bytes(), input.image_digest.as_bytes()) {
        return Err("artifact content does not match its committed SHA-256 digest".to_string());
    }
    Ok(ImageRef::Tar(path))
}

fn sha256_file(path: &Path) -> std::io::Result<String> {
    use std::io::Read;
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buffer = [0_u8; 64 * 1024];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    Ok(base16ct::lower::encode_string(&hasher.finalize()))
}

/// Comparing a public SHA-256 digest in constant time is inexpensive and
/// avoids accidentally turning future digest choices into an oracle.
fn constant_time_eq(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    left.iter()
        .zip(right)
        .fold(0_u8, |difference, (a, b)| difference | (a ^ b))
        == 0
}

fn spec_from_claim(
    claim: &ProvisionClaim,
    input: &WorkInput,
    config: &DatabaseWorkerConfig,
) -> Result<SandboxSpec, String> {
    let image = artifact_image(input, config.artifact_root.as_deref())?;
    let isolation = match input.deadline_epoch {
        None => config.isolation,
        Some(deadline) if config.isolation == IsolationProfile::Standard => {
            IsolationProfile::RangeHttp {
                deadline_epoch: u64::try_from(deadline).map_err(|_| "invalid range deadline")?,
            }
        }
        Some(_) => return Err("unsupported range isolation profile".into()),
    };
    let mut spec = SandboxSpec {
        lab: LabId {
            instance: claim.instance_id,
            incarnation: claim.instance_incarnation,
        },
        runtime: config.supervisor.runtime,
        isolation,
        image,
        resources: config.resources,
        service: Some(match &claim.service {
            Some(service) => ServiceSpec {
                guest_port: service.port.get(),
                host_port: None,
                readiness: service.readiness.clone(),
            },
            None => ServiceSpec::legacy(isolation, config.guest_port),
        }),
    };
    // Validate the host profile first. A restrictive task must never make an
    // invalid host profile acceptable. Only CPU and RAM can be reduced.
    spec.validate().map_err(|error| error.to_string())?;
    if let Some(limits) = claim.sandbox_limits {
        let r = &mut spec.resources;
        (r.cpus, r.memory_mib) = limits.constrain(r.cpus, r.memory_mib);
    }
    Ok(spec)
}

async fn drain_work(
    database: &Database,
    config: &DatabaseWorkerConfig,
    supervisor: &SupervisorThread,
    active: &mut HashMap<InstanceId, ActiveWork>,
) -> Result<(), DatabaseWorkerError> {
    loop {
        let mut made_progress = false;

        if active_provision_count(active) < config.max_inflight_provisions
            && let Some(claim) = database.claim_provision().await?
        {
            made_progress = true;
            start_provision(database, config, supervisor, active, claim).await?;
        }
        // Cleanup has independent capacity.  A full provision semaphore must
        // never prevent an expiry/revocation from releasing a real sandbox.
        if let Some(claim) = database.claim_cleanup().await? {
            made_progress = true;
            start_cleanup(supervisor, active, claim).await?;
        }
        if !made_progress {
            return Ok(());
        }
    }
}

fn active_provision_count(active: &HashMap<InstanceId, ActiveWork>) -> usize {
    active
        .values()
        .filter(|work| matches!(work, ActiveWork::Provision { .. }))
        .count()
}

async fn start_provision(
    database: &Database,
    config: &DatabaseWorkerConfig,
    supervisor: &SupervisorThread,
    active: &mut HashMap<InstanceId, ActiveWork>,
    claim: ProvisionClaim,
) -> Result<(), DatabaseWorkerError> {
    tracing::debug!(
        operation_id = %claim.operation_id,
        instance_id = %claim.instance_id,
        "starting claimed sandbox provision"
    );
    let input = match database.work_input(&claim).await {
        Ok(input) => input,
        Err(error) if is_fence_loss(&error) => return Err(error),
        Err(error) if database_message(&error) == Some("invalid_managed_image") => {
            return database
                .fail_provision(&claim, "invalid_managed_image")
                .await;
        }
        Err(error) => {
            tracing::warn!(%error, operation_id = %claim.operation_id, "could not load claimed sandbox artifact; leaving delivery for retry");
            return Ok(());
        }
    };
    let spec = match spec_from_claim(&claim, &input, config) {
        Ok(spec) => spec,
        Err(reason) => {
            // This is a committed input/content error, not a temporary sandbox or
            // database outage.  Its terminal DB outcome atomically archives
            // the provision delivery and creates any necessary cleanup event.
            database.fail_provision(&claim, &reason).await?;
            return Ok(());
        }
    };
    match supervisor.provision(spec).await? {
        SupervisorReply::Pending => {
            active.insert(
                claim.name(),
                ActiveWork::Provision {
                    claim,
                    stage: ProvisionStage::Starting,
                },
            );
            Ok(())
        }
        SupervisorReply::Terminal(reason) => database.fail_provision(&claim, &reason).await,
        SupervisorReply::Transient(reason) => {
            tracing::warn!(operation_id = %claim.operation_id, %reason, "local provision was not accepted; allowing durable redelivery");
            Ok(())
        }
        other => Err(DatabaseWorkerError::LocalState(format!(
            "unexpected provision supervisor reply: {other:?}"
        ))),
    }
}

/// Hand a cleanup to the supervisor. It always removes the sandbox by name,
/// whether or not this process ever tracked it, so its outcome is the
/// sandbox's `Removed` or `StopFailed` event.
async fn start_cleanup(
    supervisor: &SupervisorThread,
    active: &mut HashMap<InstanceId, ActiveWork>,
    claim: CleanupClaim,
) -> Result<(), DatabaseWorkerError> {
    tracing::debug!(
        control_operation_id = %claim.control_operation_id,
        instance_id = %claim.instance_id,
        "starting claimed sandbox cleanup"
    );
    match supervisor.cleanup(claim.name()).await? {
        SupervisorReply::Pending => {
            active.insert(
                claim.name(),
                ActiveWork::Cleanup {
                    claim,
                    stage: CleanupStage::Stopping,
                },
            );
            Ok(())
        }
        other => Err(DatabaseWorkerError::LocalState(format!(
            "unexpected cleanup supervisor reply: {other:?}"
        ))),
    }
}

#[derive(Clone, Debug)]
enum ActiveWork {
    Provision {
        claim: ProvisionClaim,
        stage: ProvisionStage,
    },
    Cleanup {
        claim: CleanupClaim,
        stage: CleanupStage,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ProvisionStage {
    Starting,
    ReadyToCommit,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum CleanupStage {
    Stopping,
    StoppedToCommit,
}

async fn handle_supervisor_signal(
    database: &Database,
    config: &DatabaseWorkerConfig,
    supervisor: &SupervisorThread,
    active: &mut HashMap<InstanceId, ActiveWork>,
    signal: SupervisorSignal,
) -> Result<(), DatabaseWorkerError> {
    let event = match signal {
        SupervisorSignal::Event(event) => event,
        SupervisorSignal::Lost(lab) => {
            if database.report_lost(lab).await? {
                tracing::warn!(instance_id = %lab.instance, "lab sandbox is gone; reported it for cleanup");
            } else {
                supervisor.discard(lab)?;
            }
            return Ok(());
        }
    };
    tracing::debug!(event = ?event, "received local sandbox supervisor event");
    match event {
        SandboxEvent::Started { instance_id } => {
            if let Some(ActiveWork::Provision { stage, .. }) = active.get_mut(&instance_id) {
                *stage = ProvisionStage::ReadyToCommit;
                commit_provision(database, config, active, &instance_id).await?;
            }
        }
        SandboxEvent::StartFailed { instance_id, error } => {
            // Boot/provider failures are not blindly terminal.  Leave the
            // delivery uncompleted and stop renewing it; PGMQ redelivery
            // retries, replacing the dead sandbox.
            if matches!(active.get(&instance_id), Some(ActiveWork::Provision { .. })) {
                tracing::warn!(%instance_id, %error, "sandbox start failed; allowing durable redelivery");
                active.remove(&instance_id);
            }
        }
        SandboxEvent::Removed { instance_id } => {
            if let Some(ActiveWork::Cleanup { stage, .. }) = active.get_mut(&instance_id) {
                *stage = CleanupStage::StoppedToCommit;
                commit_cleanup(database, active, &instance_id).await?;
            }
        }
        SandboxEvent::StopFailed { instance_id, error } => {
            // A failed local stop is not a terminal database result: the sandbox
            // may still exist and a later idempotent cleanup attempt is the
            // only safe outcome.  Do not renew this claim forever, though.
            // Releasing it lets the domain lease and PGMQ visibility timeout
            // drive the next durable delivery.
            if release_cleanup_for_redelivery(active, &instance_id) {
                tracing::warn!(%instance_id, %error, "sandbox cleanup stop was not confirmed; allowing durable redelivery");
            }
        }
        SandboxEvent::Stopped { .. } => {}
    }
    Ok(())
}

fn release_cleanup_for_redelivery(
    active: &mut HashMap<InstanceId, ActiveWork>,
    name: &InstanceId,
) -> bool {
    if matches!(active.get(name), Some(ActiveWork::Cleanup { .. })) {
        active.remove(name);
        true
    } else {
        false
    }
}

async fn commit_provision(
    database: &Database,
    config: &DatabaseWorkerConfig,
    active: &mut HashMap<InstanceId, ActiveWork>,
    name: &InstanceId,
) -> Result<(), DatabaseWorkerError> {
    let claim = match active.get(name) {
        Some(ActiveWork::Provision {
            claim,
            stage: ProvisionStage::ReadyToCommit,
        }) => claim.clone(),
        _ => return Ok(()),
    };
    if let Err(error) = database.complete_provision(&claim, config).await {
        if is_provision_superseded(&error) {
            drop_superseded_provision(active, name);
            return Ok(());
        }
        if is_provision_deadline(&error) {
            database
                .fail_provision(&claim, "instance_provisioning_deadline_expired")
                .await?;
            active.remove(name);
            tracing::warn!(instance_id = %claim.instance_id, "sandbox provision exceeded its deadline; cleanup queued");
            return Ok(());
        }
        return Err(error);
    }
    active.remove(name);
    tracing::info!(
        instance_id = %claim.instance_id,
        ingress_host = %config.ingress_host,
        ingress_port = config.ingress_port,
        "sandbox readiness committed"
    );
    Ok(())
}

async fn commit_cleanup(
    database: &Database,
    active: &mut HashMap<InstanceId, ActiveWork>,
    name: &InstanceId,
) -> Result<(), DatabaseWorkerError> {
    let claim = match active.get(name) {
        Some(ActiveWork::Cleanup {
            claim,
            stage: CleanupStage::StoppedToCommit,
        }) => claim.clone(),
        _ => return Ok(()),
    };
    tracing::debug!(
        control_operation_id = %claim.control_operation_id,
        instance_id = %claim.instance_id,
        "committing confirmed sandbox cleanup"
    );
    database.complete_cleanup(&claim).await?;
    active.remove(name);
    tracing::info!(instance_id = %claim.instance_id, "sandbox cleanup committed");
    Ok(())
}

async fn retry_terminal_commits(
    database: &Database,
    config: &DatabaseWorkerConfig,
    active: &mut HashMap<InstanceId, ActiveWork>,
) -> Result<(), DatabaseWorkerError> {
    let ready: Vec<(InstanceId, bool)> = active
        .iter()
        .filter_map(|(name, work)| match work {
            ActiveWork::Provision {
                stage: ProvisionStage::ReadyToCommit,
                ..
            } => Some((name.clone(), true)),
            ActiveWork::Cleanup {
                stage: CleanupStage::StoppedToCommit,
                ..
            } => Some((name.clone(), false)),
            _ => None,
        })
        .collect();
    for (name, provision) in ready {
        if provision {
            commit_provision(database, config, active, &name).await?;
        } else {
            commit_cleanup(database, active, &name).await?;
        }
    }
    Ok(())
}

/// Renew every held lease. One lease that fails to renew must not starve the
/// others: only a fence loss ends the pass early, since it ends the process.
async fn renew_active_work(
    database: &Database,
    active: &mut HashMap<InstanceId, ActiveWork>,
) -> Result<(), DatabaseWorkerError> {
    let work: Vec<(InstanceId, ActiveWork)> = active
        .iter()
        .map(|(name, work)| (name.clone(), work.clone()))
        .collect();
    for (name, work) in work {
        let result = match &work {
            ActiveWork::Provision { claim, .. } => database.renew_provision(claim).await,
            ActiveWork::Cleanup { claim, .. } => database.renew_cleanup(claim).await,
        };
        match result {
            Ok(()) => {}
            Err(error) if is_fence_loss(&error) => return Err(error),
            Err(error) if is_provision_superseded(&error) => {
                drop_superseded_provision(active, &name);
            }
            Err(error) => {
                tracing::warn!(%error, sandbox = %name, "lease renewal failed; the current lease stays authoritative until the next pass");
            }
        }
    }
    Ok(())
}

/// The message of an error the database raised, which names its outcome.
fn database_message(error: &DatabaseWorkerError) -> Option<&str> {
    let DatabaseWorkerError::Database(error) = error else {
        return None;
    };
    error
        .as_database_error()
        .map(|database_error| database_error.message())
}

fn is_fence_loss(error: &DatabaseWorkerError) -> bool {
    matches!(
        database_message(error),
        Some(
            "worker_process_fenced"
                | "task_operation_lease_conflict"
                | "task_operation_not_claimed"
                | "instance_cleanup_lease_conflict"
                | "instance_cleanup_lease_expired"
        )
    )
}

fn is_provision_deadline(error: &DatabaseWorkerError) -> bool {
    database_message(error) == Some("instance_provisioning_deadline_expired")
}

/// The provision's lab ended while this worker held it (a stop, revocation,
/// completion or archive). This is not a lost lease: the database queued the
/// lab's cleanup, which removes the sandbox.
fn is_provision_superseded(error: &DatabaseWorkerError) -> bool {
    database_message(error) == Some("instance_provision_superseded")
}

/// Drop a superseded provision; the lab's cleanup takes over its sandbox.
fn drop_superseded_provision(active: &mut HashMap<InstanceId, ActiveWork>, name: &InstanceId) {
    if matches!(active.get(name), Some(ActiveWork::Provision { .. })) {
        active.remove(name);
        tracing::info!(instance_id = %name, "the lab ended during its provision; its cleanup removes the sandbox");
    }
}

// -------------------------------------------------------------------------
// Single-owner synchronous supervisor thread
// -------------------------------------------------------------------------

#[derive(Clone)]
struct SupervisorThread {
    commands: std_mpsc::Sender<SupervisorCommand>,
}

impl SupervisorThread {
    /// Run the recovered supervisor on its own thread.
    fn spawn(
        supervisor: SandboxSupervisor,
    ) -> Result<(Self, mpsc::UnboundedReceiver<SupervisorSignal>), DatabaseWorkerError> {
        let (commands, command_rx) = std_mpsc::channel();
        let (events, event_rx) = mpsc::unbounded_channel();
        thread::Builder::new()
            .name("ainigma-sandbox-supervisor".to_string())
            .spawn(move || supervisor_thread_loop(supervisor, command_rx, events))
            .map_err(|error| DatabaseWorkerError::Supervisor(error.to_string()))?;
        Ok((Self { commands }, event_rx))
    }

    async fn provision(&self, spec: SandboxSpec) -> Result<SupervisorReply, DatabaseWorkerError> {
        self.request(|reply| SupervisorCommand::Provision { spec, reply })
            .await
    }

    async fn cleanup(&self, name: InstanceId) -> Result<SupervisorReply, DatabaseWorkerError> {
        self.request(|reply| SupervisorCommand::Cleanup { name, reply })
            .await
    }

    /// Remove a sandbox no lab needs; no database work waits on it.
    fn discard(&self, lab: LabId) -> Result<(), DatabaseWorkerError> {
        self.commands
            .send(SupervisorCommand::Discard { lab })
            .map_err(|_| DatabaseWorkerError::Supervisor("supervisor thread stopped".to_string()))
    }

    async fn pin_ingress_backend(
        &self,
        lab: LabId,
        target: IngressTarget,
    ) -> Result<PinnedBackend, DatabaseWorkerError> {
        let reply = self
            .request(|reply| SupervisorCommand::PinIngressBackend { lab, target, reply })
            .await?;
        match reply {
            SupervisorReply::Pinned {
                pin_id,
                local_host_port,
                cancellation,
            } => Ok(PinnedBackend {
                pin_id,
                local_host_port,
                cancellation,
                commands: self.commands.clone(),
            }),
            SupervisorReply::Transient(detail) | SupervisorReply::Terminal(detail) => {
                Err(DatabaseWorkerError::LocalState(detail))
            }
            other => Err(DatabaseWorkerError::LocalState(format!(
                "unexpected challenge pin response: {other:?}"
            ))),
        }
    }

    async fn stop_all(&self) -> Result<(), DatabaseWorkerError> {
        self.request(|reply| SupervisorCommand::StopAll { reply })
            .await?
            .into_ack()
    }

    async fn shutdown(&self) -> Result<(), DatabaseWorkerError> {
        self.request(|reply| SupervisorCommand::Shutdown { reply })
            .await?
            .into_ack()
    }

    async fn request(
        &self,
        make_command: impl FnOnce(oneshot::Sender<SupervisorReply>) -> SupervisorCommand,
    ) -> Result<SupervisorReply, DatabaseWorkerError> {
        let (reply, response) = oneshot::channel();
        self.commands.send(make_command(reply)).map_err(|_| {
            DatabaseWorkerError::Supervisor("supervisor thread stopped".to_string())
        })?;
        response
            .await
            .map_err(|_| DatabaseWorkerError::Supervisor("supervisor thread stopped".to_string()))
    }
}

enum SupervisorCommand {
    Provision {
        spec: SandboxSpec,
        reply: oneshot::Sender<SupervisorReply>,
    },
    Cleanup {
        name: InstanceId,
        reply: oneshot::Sender<SupervisorReply>,
    },
    Discard {
        lab: LabId,
    },
    PinIngressBackend {
        lab: LabId,
        target: IngressTarget,
        reply: oneshot::Sender<SupervisorReply>,
    },
    UnpinIngressBackend {
        pin_id: Uuid,
    },
    StopAll {
        reply: oneshot::Sender<SupervisorReply>,
    },
    Shutdown {
        reply: oneshot::Sender<SupervisorReply>,
    },
}

#[derive(Debug)]
enum SupervisorReply {
    Pending,
    Terminal(String),
    Transient(String),
    Ack,
    Pinned {
        pin_id: Uuid,
        local_host_port: u16,
        cancellation: watch::Receiver<bool>,
    },
}

impl SupervisorReply {
    fn into_ack(self) -> Result<(), DatabaseWorkerError> {
        match self {
            Self::Ack => Ok(()),
            Self::Transient(detail) | Self::Terminal(detail) => {
                Err(DatabaseWorkerError::LocalState(detail))
            }
            other => Err(DatabaseWorkerError::LocalState(format!(
                "unexpected supervisor acknowledgement: {other:?}"
            ))),
        }
    }
}

enum SupervisorSignal {
    Event(SandboxEvent),
    /// A lab whose sandbox is dead and not yet removed. Sent on every
    /// liveness pass until the sandbox is removed, so a failed report is
    /// retried.
    Lost(LabId),
}

struct IngressPin {
    name: InstanceId,
    cancellation: watch::Sender<bool>,
}

#[derive(Default)]
struct IngressPins {
    pins: HashMap<Uuid, IngressPin>,
    /// Sandboxes whose lab no longer needs them. Their relays are cancelled
    /// and no new ones are pinned; each is removed once its relays have
    /// drained and it is not starting.
    closing: HashSet<InstanceId>,
}

impl IngressPins {
    fn close(&mut self, name: &InstanceId) {
        self.closing.insert(name.clone());
        for pin in self.pins.values().filter(|pin| &pin.name == name) {
            let _ = pin.cancellation.send(true);
        }
    }

    fn pinned(&self, name: &InstanceId) -> bool {
        self.pins.values().any(|pin| &pin.name == name)
    }

    fn cancel_all(&mut self) {
        for pin in self.pins.values() {
            let _ = pin.cancellation.send(true);
        }
    }
}

struct PinnedBackend {
    pin_id: Uuid,
    local_host_port: u16,
    cancellation: watch::Receiver<bool>,
    commands: std_mpsc::Sender<SupervisorCommand>,
}

impl Drop for PinnedBackend {
    fn drop(&mut self) {
        let _ = self.commands.send(SupervisorCommand::UnpinIngressBackend {
            pin_id: self.pin_id,
        });
    }
}

fn supervisor_thread_loop(
    mut supervisor: SandboxSupervisor,
    commands: std_mpsc::Receiver<SupervisorCommand>,
    events: mpsc::UnboundedSender<SupervisorSignal>,
) {
    let mut pins = IngressPins::default();
    let mut observe_at = Instant::now();
    while pump_supervisor_thread(&mut supervisor, &mut pins, &commands, &events) {
        if Instant::now() >= observe_at {
            observe_at = Instant::now() + LIVENESS_INTERVAL;
            supervisor.observe();
        }
    }
}

/// One supervisor iteration: apply at most one command, remove the closing
/// sandboxes that are free to go, and publish finished background work.
/// Both shutdown commands end the loop before any queued cleanup can run.
fn pump_supervisor_thread(
    supervisor: &mut SandboxSupervisor,
    pins: &mut IngressPins,
    commands: &std_mpsc::Receiver<SupervisorCommand>,
    events: &mpsc::UnboundedSender<SupervisorSignal>,
) -> bool {
    match commands.recv_timeout(Duration::from_millis(100)) {
        Ok(command) => {
            if !handle_supervisor_command(supervisor, pins, command) {
                return false;
            }
        }
        Err(std_mpsc::RecvTimeoutError::Timeout) => {}
        Err(std_mpsc::RecvTimeoutError::Disconnected) => return false,
    }
    remove_closed(supervisor, pins);
    let completed = supervisor.poll_with_loss_reports(|lab| {
        let _ = events.send(SupervisorSignal::Lost(lab));
    });
    for event in completed {
        if let SandboxEvent::Removed { instance_id }
        | SandboxEvent::StopFailed { instance_id, .. } = &event
        {
            pins.closing.remove(instance_id);
        }
        let _ = events.send(SupervisorSignal::Event(event));
    }
    true
}

/// Remove every closing sandbox whose relays have drained and that is not
/// starting: one that arrives while relays are pinned lets each relay close
/// cleanly first, and one that arrives while its sandbox boots waits for the
/// boot to resolve. A removal the supervisor cannot take yet is retried on
/// the next iteration; none of this asks the engine anything.
fn remove_closed(supervisor: &mut SandboxSupervisor, pins: &IngressPins) {
    for name in &pins.closing {
        if !pins.pinned(name)
            && matches!(
                supervisor.state(name),
                None | Some(SandboxState::Running | SandboxState::Unready | SandboxState::Died)
            )
            && let Err(error) = supervisor.remove(name)
        {
            tracing::debug!(%error, sandbox = %name, "sandbox removal waits for its last operation");
        }
    }
}

fn handle_supervisor_command(
    supervisor: &mut SandboxSupervisor,
    pins: &mut IngressPins,
    command: SupervisorCommand,
) -> bool {
    match command {
        SupervisorCommand::Provision { spec, reply } => {
            let _ = reply.send(provision_on_supervisor(supervisor, spec));
        }
        SupervisorCommand::Cleanup { name, reply } => {
            pins.close(&name);
            let _ = reply.send(SupervisorReply::Pending);
        }
        SupervisorCommand::Discard { lab } => {
            if let Some(name) = supervisor.forget_ended_lab(lab) {
                pins.close(&name);
            }
        }
        SupervisorCommand::PinIngressBackend { lab, target, reply } => {
            let _ = reply.send(pin_on_supervisor(supervisor, pins, lab, target));
        }
        SupervisorCommand::UnpinIngressBackend { pin_id } => {
            pins.pins.remove(&pin_id);
        }
        SupervisorCommand::StopAll { reply } => {
            pins.cancel_all();
            let _ = reply.send(stop_for_fence(supervisor, Duration::from_secs(30)));
            return false;
        }
        SupervisorCommand::Shutdown { reply } => {
            pins.cancel_all();
            let _ = reply.send(SupervisorReply::Ack);
            return false;
        }
    }
    true
}

fn stop_for_fence(supervisor: &mut SandboxSupervisor, timeout: Duration) -> SupervisorReply {
    let deadline = Instant::now() + timeout;
    supervisor.stop_all();
    let mut failure = None;
    while supervisor.stopping() && Instant::now() < deadline {
        for event in supervisor.poll() {
            if let SandboxEvent::StopFailed { instance_id, error } = event {
                // Continue draining unrelated sandboxes even after a failure.
                tracing::warn!(%instance_id, %error, "unconfirmed sandbox stop after fence loss");
                failure.get_or_insert_with(|| format!("could not stop {instance_id}: {error}"));
            }
        }
        if supervisor.stopping() {
            thread::sleep(
                deadline
                    .saturating_duration_since(Instant::now())
                    .min(Duration::from_millis(100)),
            );
        }
    }
    if Instant::now() >= deadline {
        return SupervisorReply::Transient("fenced sandbox shutdown timed out".into());
    }
    if let Some(error) = failure {
        return SupervisorReply::Transient(error);
    }
    match supervisor.confirm_stopped(deadline) {
        Ok(()) => SupervisorReply::Ack,
        Err(error) => SupervisorReply::Transient(error),
    }
}

fn provision_on_supervisor(
    supervisor: &mut SandboxSupervisor,
    spec: SandboxSpec,
) -> SupervisorReply {
    let name = spec.instance_id();
    match supervisor.state(&name) {
        // A redelivery can share an in-flight start only for this exact image,
        // incarnation and policy. The supervisor has already allocated its port.
        Some(SandboxState::Starting) => {
            if supervisor
                .spec(&name)
                .is_some_and(|existing| crate::supervisor::same_immutable_spec(existing, &spec))
            {
                SupervisorReply::Pending
            } else {
                SupervisorReply::Terminal(
                    "the starting sandbox has a different immutable specification".into(),
                )
            }
        }
        Some(SandboxState::Stopping) => {
            SupervisorReply::Transient("a local sandbox stop is in flight".to_string())
        }
        _ => match supervisor.start(spec) {
            Ok(()) => SupervisorReply::Pending,
            Err(crate::WorkerError::InvalidSpec(detail)) => {
                SupervisorReply::Terminal(format!("invalid sandbox specification: {detail}"))
            }
            Err(error) => SupervisorReply::Transient(error.to_string()),
        },
    }
}

fn pin_on_supervisor(
    supervisor: &SandboxSupervisor,
    pins: &mut IngressPins,
    lab: LabId,
    target: IngressTarget,
) -> SupervisorReply {
    let name = InstanceId::for_lab(lab.instance);
    if pins.closing.contains(&name) {
        return SupervisorReply::Transient("local sandbox is draining".to_string());
    }
    // On restart the supervisor tracks older containers for cleanup. Only
    // specifications that still pass the launch policy can receive traffic.
    let Some(local_host_port) = supervisor
        .spec(&name)
        .filter(|spec| {
            supervisor.state(&name) == Some(SandboxState::Running)
                && spec.lab == lab
                && target.allows(spec)
                && spec.validate().is_ok()
        })
        .and_then(SandboxSpec::host_port)
    else {
        return SupervisorReply::Transient(
            "authorized sandbox incarnation is not locally ready".to_string(),
        );
    };
    let pin_id = Uuid::new_v4();
    let (cancellation, receiver) = watch::channel(false);
    pins.pins.insert(pin_id, IngressPin { name, cancellation });
    SupervisorReply::Pinned {
        pin_id,
        local_host_port,
        cancellation: receiver,
    }
}

// -------------------------------------------------------------------------
// Local process lock
// -------------------------------------------------------------------------

struct WorkerInstanceLock {
    #[allow(dead_code)]
    file: File,
}

impl WorkerInstanceLock {
    fn acquire(path: PathBuf) -> Result<Self, DatabaseWorkerError> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|error| {
                DatabaseWorkerError::LocalState(format!(
                    "cannot create worker lock directory {}: {error}",
                    parent.display()
                ))
            })?;
        }
        let file = OpenOptions::new()
            .create(true)
            .read(true)
            .write(true)
            .truncate(false)
            .open(&path)
            .map_err(|error| {
                DatabaseWorkerError::LocalState(format!(
                    "cannot open worker lock {}: {error}",
                    path.display()
                ))
            })?;
        let result = unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) };
        if result != 0 {
            return Err(DatabaseWorkerError::LocalState(format!(
                "another sandbox worker already owns this engine's sandboxes ({})",
                path.display()
            )));
        }
        Ok(Self { file })
    }
}

impl Drop for WorkerInstanceLock {
    fn drop(&mut self) {
        let _ = unsafe { libc::flock(self.file.as_raw_fd(), libc::LOCK_UN) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::StopPolicy;
    use crate::sandbox::fake::FakeEngine;
    use std::sync::atomic::{AtomicU64, Ordering as AtomicOrdering};

    #[cfg(target_os = "linux")]
    use std::{os::unix::process::CommandExt, process::Command};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temporary_dir(label: &str) -> PathBuf {
        let path = std::env::temp_dir().join(format!(
            "ainigma-db-worker-{label}-{}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, AtomicOrdering::Relaxed)
        ));
        fs::create_dir_all(&path).expect("temporary directory");
        path
    }

    /// A socket directory as production provisions it (systemd-tmpfiles
    /// `d <dir> <mode> <worker> <worker group>`). The group is set explicitly:
    /// macOS gives a new directory its parent's group, and the development
    /// shell's temporary directory belongs to `wheel`.
    fn socket_directory(label: &str, mode: u32) -> PathBuf {
        let path = temporary_dir(label);
        std::os::unix::fs::chown(&path, None, Some(unsafe { libc::getegid() }))
            .expect("give the socket directory the worker's group");
        fs::set_permissions(&path, fs::Permissions::from_mode(mode))
            .expect("set socket directory mode");
        path
    }

    #[test]
    fn committed_oci_input_needs_no_local_artifact_directory() {
        let input = WorkInput {
            image_ref: "registry.example:5000/course/task:latest".into(),
            image_digest: "a".repeat(64),
            deadline_epoch: None,
        };
        assert_eq!(
            artifact_image(&input, None).unwrap(),
            ImageRef::Oci(format!(
                "registry.example:5000/course/task@sha256:{}",
                input.image_digest
            ))
        );
    }

    #[test]
    fn committed_local_image_id_is_run_without_a_pull() {
        let digest = "a".repeat(64);
        let input = WorkInput {
            image_ref: format!("sha256:{digest}"),
            image_digest: digest,
            deadline_epoch: None,
        };
        assert_eq!(
            artifact_image(&input, None).unwrap(),
            ImageRef::Local(input.image_ref)
        );
    }

    #[test]
    fn local_image_id_must_match_the_committed_digest() {
        let input = WorkInput {
            image_ref: format!("sha256:{}", "a".repeat(64)),
            image_digest: "b".repeat(64),
            deadline_epoch: None,
        };
        assert!(artifact_image(&input, None).is_err());
    }

    #[test]
    fn only_a_digest_checked_file_uri_under_the_artifact_root_is_accepted() {
        let root = fs::canonicalize(temporary_dir("artifact")).expect("canonical artifact root");
        let artifact = root.join("echo.tar");
        fs::write(&artifact, b"test artifact").expect("artifact");
        let mut input = WorkInput {
            image_ref: format!("file://{}", artifact.display()),
            image_digest: sha256_file(&artifact).expect("digest"),
            deadline_epoch: None,
        };
        assert!(matches!(
            artifact_image(&input, Some(&root)),
            Ok(ImageRef::Tar(path)) if path == artifact
        ));

        // A managed lease must reject even a correctly pinned teaching archive.
        input.deadline_epoch = Some(4_000_000_000);
        assert!(artifact_image(&input, Some(&root)).is_err());

        input.deadline_epoch = None;
        input.image_digest = "0".repeat(64);
        assert!(artifact_image(&input, Some(&root)).is_err());
        assert!(artifact_image(&input, None).is_err());
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn explicit_claim_services_override_both_profiles_without_changing_isolation() {
        use ainigma_task_service::Readiness;
        use serde_json::json;

        let mut row = json!({
            "instance_id": lab(1).instance,
            "instance_incarnation": lab(1).incarnation,
            "provision_lease_token": Uuid::new_v4(),
        });
        let parse = |row| ProvisionClaim::from_json(Uuid::new_v4(), row);
        assert!(parse(row.clone()).unwrap().service.is_none());
        for invalid in [
            json!(null),
            json!([22]),
            json!({"port":22}),
            json!({"port":22,"readiness":{"type":"http","path":"/"}}),
            json!({"port":0}),
            json!({"port":22,"host_port":40000}),
            json!({"port":22,"readiness":{"type":"ssh","user":"root"}}),
        ] {
            row["service"] = invalid;
            assert!(parse(row.clone()).is_err());
        }
        let config = DatabaseWorkerConfig::for_test(PathBuf::new());
        let deadline_epoch = 4_000_000_000;
        for (deadline, profile) in [
            (None, IsolationProfile::Standard),
            (
                Some(deadline_epoch as i64),
                IsolationProfile::RangeHttp { deadline_epoch },
            ),
        ] {
            let input = WorkInput {
                image_ref: format!("sha256:{}", "a".repeat(64)),
                image_digest: "a".repeat(64),
                deadline_epoch: deadline,
            };
            for (declaration, readiness) in [
                (
                    json!({"port":22,"readiness":{"type":"tcp"}}),
                    Readiness::Tcp {},
                ),
                (
                    json!({"port":22,"readiness":{"type":"ssh"}}),
                    Readiness::Ssh {},
                ),
                (
                    json!({"port":22,"readiness":{"type":"http","path":"/ready","status":200}}),
                    Readiness::legacy_http(),
                ),
            ] {
                row["service"] = declaration;
                let claim = parse(row.clone()).unwrap();
                let spec = spec_from_claim(&claim, &input, &config).unwrap();
                assert_eq!(spec.isolation, profile);
                assert_eq!(
                    spec.service,
                    Some(ServiceSpec {
                        guest_port: 22,
                        host_port: None,
                        readiness,
                    })
                );
            }
        }
    }

    #[test]
    fn task_limits_only_tighten_the_worker_profile_on_both_delivery_paths() {
        use serde_json::json;
        let mut row = json!({
            "instance_id": lab(1).instance,
            "instance_incarnation": lab(1).incarnation,
            "provision_lease_token": Uuid::new_v4(),
        });
        let parse = |row| ProvisionClaim::from_json(Uuid::new_v4(), row);
        assert!(parse(row.clone()).unwrap().sandbox_limits.is_none());
        for invalid in [
            json!(null),
            json!({}),
            json!([1, 128]),
            json!({"cpus":0}),
            json!({"cpus":1,"network":1}),
            json!({"memory_mib":63}),
            json!({"memory_mib":null}),
        ] {
            row["sandbox_limits"] = invalid;
            assert!(parse(row.clone()).is_err());
        }
        for deadline_epoch in [None, Some(4_000_000_000)] {
            let input = WorkInput {
                image_ref: format!("sha256:{}", "a".repeat(64)),
                image_digest: "a".repeat(64),
                deadline_epoch,
            };
            let mut config = DatabaseWorkerConfig::for_test(PathBuf::new());
            if deadline_epoch.is_none() {
                config.resources.cpus = 4;
            }
            row["sandbox_limits"] = json!({"cpus":2, "memory_mib":256});
            let limited = spec_from_claim(&parse(row.clone()).unwrap(), &input, &config).unwrap();
            assert_eq!(
                limited.resources,
                ResourceSpec {
                    cpus: config.resources.cpus.min(2),
                    memory_mib: 256,
                    ..config.resources
                }
            );
            limited.validate().unwrap();
            row["sandbox_limits"] = json!({"memory_mib":65536});
            let capped = spec_from_claim(&parse(row.clone()).unwrap(), &input, &config).unwrap();
            assert_eq!(capped.resources, config.resources);
        }
    }

    #[test]
    fn generation_image_needs_a_matching_local_digest_and_live_range_policy() {
        use std::time::{SystemTime, UNIX_EPOCH};

        let claim = ProvisionClaim {
            sandbox_limits: None,
            operation_id: Uuid::new_v4(),
            instance_id: lab(1).instance,
            instance_incarnation: lab(1).incarnation,
            lease_token: Uuid::new_v4(),
            service: None,
        };
        let deadline = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_secs()
            + 60;
        let image = format!("sha256:{}", "a".repeat(64));
        let input = || WorkInput {
            image_ref: image.clone(),
            image_digest: "a".repeat(64),
            deadline_epoch: Some(deadline as i64),
        };
        let mut config = DatabaseWorkerConfig::for_test(PathBuf::new());
        config.artifact_root = None;
        let spec = spec_from_claim(&claim, &input(), &config).unwrap();
        let service = spec.service.unwrap();
        assert_eq!(service.guest_port, 8080);
        assert_eq!(
            service.readiness,
            ainigma_task_service::Readiness::legacy_http()
        );
        assert_eq!(spec.image, ImageRef::Local(image.clone()));
        assert_eq!(
            spec.isolation,
            IsolationProfile::RangeHttp {
                deadline_epoch: deadline
            }
        );

        for invalid in [
            WorkInput {
                image_digest: "b".repeat(64),
                ..input()
            },
            WorkInput {
                image_ref: "registry.example/course/task:latest".into(),
                ..input()
            },
            WorkInput {
                image_ref: format!("sha256:{}", "A".repeat(64)),
                image_digest: "A".repeat(64),
                ..input()
            },
            WorkInput {
                deadline_epoch: Some(0),
                ..input()
            },
            WorkInput {
                deadline_epoch: Some(-1),
                ..input()
            },
        ] {
            assert!(spec_from_claim(&claim, &invalid, &config).is_err());
        }
        config.resources.cpus = 2;
        assert!(spec_from_claim(&claim, &input(), &config).is_err());
        config.resources = ResourceSpec::default();
        config.isolation = IsolationProfile::SetuidExercise;
        assert!(spec_from_claim(&claim, &input(), &config).is_err());
        let teaching = WorkInput {
            deadline_epoch: None,
            ..input()
        };
        let spec = spec_from_claim(&claim, &teaching, &config).unwrap();
        assert_eq!(spec.isolation, IsolationProfile::SetuidExercise);
        let service = spec.service.unwrap();
        assert_eq!(service.guest_port, config.guest_port);
        assert_eq!(service.readiness, ainigma_task_service::Readiness::Tcp {});
    }

    #[test]
    fn public_descriptor_never_uses_the_worker_loopback_port() {
        let root = temporary_dir("descriptor");
        let config = DatabaseWorkerConfig::for_test(root.clone());
        assert_eq!(config.ingress_host, "tasks.test");
        assert_eq!(config.ingress_port, DEFAULT_INGRESS_PORT);
        assert_ne!(config.ingress_port, 40_000);
        fs::remove_dir_all(root).ok();
    }

    fn lab(instance: u128) -> LabId {
        LabId {
            instance: Uuid::from_u128(instance),
            incarnation: Uuid::from_u128(instance + 1_000),
        }
    }

    fn cleanup_claim(lab: LabId) -> CleanupClaim {
        CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id: lab.instance,
            instance_incarnation: lab.incarnation,
            lease_token: Uuid::new_v4(),
        }
    }

    #[test]
    fn unconfirmed_cleanup_releases_its_active_lease_for_durable_redelivery() {
        let claim = cleanup_claim(lab(1));
        let name = claim.name();
        let mut active = HashMap::new();
        active.insert(
            name.clone(),
            ActiveWork::Cleanup {
                claim,
                stage: CleanupStage::Stopping,
            },
        );

        assert!(release_cleanup_for_redelivery(&mut active, &name));
        assert!(active.is_empty(), "the failed cleanup is no longer renewed");
        assert!(
            !release_cleanup_for_redelivery(&mut active, &name),
            "a duplicate failure cannot remove unrelated work"
        );
    }

    #[test]
    fn a_superseded_provision_drops_only_provision_work() {
        let provision = ProvisionClaim {
            sandbox_limits: None,
            operation_id: Uuid::new_v4(),
            instance_id: lab(1).instance,
            instance_incarnation: lab(1).incarnation,
            lease_token: Uuid::new_v4(),
            service: None,
        };
        let cleanup = cleanup_claim(lab(2));
        let mut active = HashMap::new();
        active.insert(
            cleanup.name(),
            ActiveWork::Cleanup {
                claim: cleanup.clone(),
                stage: CleanupStage::Stopping,
            },
        );
        drop_superseded_provision(&mut active, &cleanup.name());
        assert!(active.contains_key(&cleanup.name()), "cleanup work is kept");
        active.insert(
            provision.name(),
            ActiveWork::Provision {
                claim: provision.clone(),
                stage: ProvisionStage::Starting,
            },
        );
        drop_superseded_provision(&mut active, &provision.name());
        assert!(!active.contains_key(&provision.name()));
    }

    /// One supervisor thread, driven iteration by iteration.
    struct Thread {
        supervisor: SandboxSupervisor,
        pins: IngressPins,
        commands: std_mpsc::Receiver<SupervisorCommand>,
        commands_tx: std_mpsc::Sender<SupervisorCommand>,
        events: mpsc::UnboundedSender<SupervisorSignal>,
        published: mpsc::UnboundedReceiver<SupervisorSignal>,
    }

    impl Thread {
        fn new(engine: &FakeEngine) -> Self {
            Self::with(
                engine,
                SupervisorConfig {
                    stop_policy: StopPolicy {
                        confirm_timeout: Duration::from_millis(500),
                        poll_interval: Duration::from_millis(10),
                    },
                    ..SupervisorConfig::default()
                },
            )
        }

        fn with(engine: &FakeEngine, config: SupervisorConfig) -> Self {
            let (commands_tx, commands) = std_mpsc::channel();
            let (events, published) = mpsc::unbounded_channel();
            Self {
                supervisor: SandboxSupervisor::new(Arc::new(engine.clone()), config).unwrap(),
                pins: IngressPins::default(),
                commands,
                commands_tx,
                events,
                published,
            }
        }

        fn request(
            &mut self,
            make: impl FnOnce(oneshot::Sender<SupervisorReply>) -> SupervisorCommand,
        ) -> SupervisorReply {
            let (reply, mut response) = oneshot::channel();
            assert!(handle_supervisor_command(
                &mut self.supervisor,
                &mut self.pins,
                make(reply)
            ));
            response.try_recv().expect("the supervisor replies at once")
        }

        fn provision(&mut self, spec: SandboxSpec) -> SupervisorReply {
            self.request(|reply| SupervisorCommand::Provision { spec, reply })
        }

        fn cleanup(&mut self, name: InstanceId) -> SupervisorReply {
            self.request(|reply| SupervisorCommand::Cleanup { name, reply })
        }

        fn stop_all(&mut self) -> SupervisorReply {
            let (reply, mut response) = oneshot::channel();
            self.commands_tx
                .send(SupervisorCommand::StopAll { reply })
                .unwrap();
            assert!(
                !self.pump(),
                "a fenced supervisor must stop accepting commands"
            );
            response.try_recv().unwrap()
        }

        fn pin(&mut self, lab: LabId) -> SupervisorReply {
            self.pin_target(lab, IngressTarget::Teaching)
        }

        fn pin_target(&mut self, lab: LabId, target: IngressTarget) -> SupervisorReply {
            self.request(|reply| SupervisorCommand::PinIngressBackend { lab, target, reply })
        }

        fn pump(&mut self) -> bool {
            pump_supervisor_thread(
                &mut self.supervisor,
                &mut self.pins,
                &self.commands,
                &self.events,
            )
        }

        /// Run iterations until the thread publishes an event, or two
        /// seconds pass.
        fn next_event(&mut self) -> Option<SandboxEvent> {
            let deadline = Instant::now() + Duration::from_secs(2);
            while Instant::now() < deadline {
                if let Ok(SupervisorSignal::Event(event)) = self.published.try_recv() {
                    return Some(event);
                }
                assert!(pump_supervisor_thread(
                    &mut self.supervisor,
                    &mut self.pins,
                    &self.commands,
                    &self.events
                ));
            }
            None
        }
    }

    fn spec_for(lab: LabId) -> SandboxSpec {
        let mut spec = crate::lifecycle::tests::lab_spec(0);
        spec.lab = lab;
        spec
    }

    fn with_service(mut spec: SandboxSpec, host_port: u16) -> SandboxSpec {
        spec.service = Some(ServiceSpec {
            guest_port: DEFAULT_GUEST_PORT,
            host_port: Some(host_port),
            readiness: Default::default(),
        });
        spec
    }

    #[test]
    fn a_completed_liveness_check_reports_loss_without_waiting_for_the_next_check() {
        let engine = FakeEngine::default();
        let spec = spec_for(lab(1));
        engine.insert(&spec, true);
        let mut thread = Thread::new(&engine);
        engine.kill(&spec.instance_id());

        // An unacknowledged loss must also be reported again on the next pass.
        for _ in 0..2 {
            thread.supervisor.observe();
            let deadline = Instant::now() + Duration::from_secs(2);
            loop {
                assert!(thread.pump());
                if let Ok(SupervisorSignal::Lost(lost)) = thread.published.try_recv() {
                    assert_eq!(lost, spec.lab);
                    break;
                }
                assert!(Instant::now() < deadline, "missing loss report");
            }
        }
    }

    #[test]
    fn a_cleanup_removes_a_sandbox_this_process_never_tracked() {
        // An older worker's sandbox, or one whose worker crashed before it
        // could note anything: the engine name is all a cleanup needs.
        let engine = FakeEngine::default();
        let crashed = spec_for(lab(1)).instance_id();
        engine.insert_labelled(crashed.as_str(), Some("digest".into()), true);
        let mut thread = Thread::new(&engine);
        assert!(matches!(
            thread.cleanup(crashed.clone()),
            SupervisorReply::Pending
        ));
        assert_eq!(
            thread.next_event(),
            Some(SandboxEvent::Removed {
                instance_id: crashed.clone()
            })
        );
        assert!(!engine.exists(&crashed));
        // A lab whose sandbox never existed is cleaned up the same way.
        let never_created = spec_for(lab(2)).instance_id();
        thread.cleanup(never_created.clone());
        assert_eq!(
            thread.next_event(),
            Some(SandboxEvent::Removed {
                instance_id: never_created
            })
        );
    }

    #[test]
    fn a_cleanup_waits_for_pinned_relays_then_removes() {
        let engine = FakeEngine::default();
        let spec = with_service(spec_for(lab(1)), 40091);
        engine.insert(&spec, true);
        let mut thread = Thread::new(&engine);
        let SupervisorReply::Pinned {
            pin_id,
            local_host_port,
            cancellation,
        } = thread.pin(spec.lab)
        else {
            panic!("a running lab is pinned");
        };
        assert_eq!(local_host_port, 40091);
        thread.cleanup(spec.instance_id());
        assert!(*cancellation.borrow(), "the relay is told to close");
        assert!(
            matches!(thread.pin(spec.lab), SupervisorReply::Transient(_)),
            "a closing sandbox takes no new relay"
        );
        for _ in 0..3 {
            assert!(pump_supervisor_thread(
                &mut thread.supervisor,
                &mut thread.pins,
                &thread.commands,
                &thread.events
            ));
        }
        assert_eq!(
            thread.supervisor.state(&spec.instance_id()),
            Some(SandboxState::Running),
            "the sandbox stays while its relay is pinned"
        );
        thread
            .commands_tx
            .send(SupervisorCommand::UnpinIngressBackend { pin_id })
            .unwrap();
        assert_eq!(
            thread.next_event(),
            Some(SandboxEvent::Removed {
                instance_id: spec.instance_id()
            })
        );
        assert!(!engine.exists(&spec.instance_id()));
    }

    #[test]
    fn a_cleanup_of_a_starting_sandbox_waits_for_the_start() {
        let engine = FakeEngine::default();
        engine.delay_provisions(Duration::from_millis(200));
        let mut thread = Thread::new(&engine);
        let spec = spec_for(lab(1));
        assert!(matches!(
            thread.provision(spec.clone()),
            SupervisorReply::Pending
        ));
        assert!(matches!(
            thread.cleanup(spec.instance_id()),
            SupervisorReply::Pending
        ));
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::Started { .. })
        ));
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::Removed { .. })
        ));
        assert!(!engine.exists(&spec.instance_id()));
    }

    #[test]
    fn a_relay_is_pinned_only_to_the_running_incarnation() {
        let engine = FakeEngine::default();
        let running = with_service(spec_for(lab(1)), 40092);
        let dead = with_service(spec_for(lab(2)), 40093);
        engine.insert(&running, true);
        engine.insert(&dead, false);
        let mut thread = Thread::new(&engine);
        let stale = LabId {
            incarnation: Uuid::from_u128(7),
            ..running.lab
        };
        assert!(matches!(thread.pin(stale), SupervisorReply::Transient(_)));
        assert!(matches!(
            thread.pin(dead.lab),
            SupervisorReply::Transient(_)
        ));
        assert!(matches!(
            thread.pin(running.lab),
            SupervisorReply::Pinned { .. }
        ));
    }

    #[test]
    fn ingress_claims_require_both_managed_fields_or_neither() {
        let digest = "a".repeat(64);
        let future = 4_000_000_000;
        assert!(matches!(
            IngressTarget::from_claim(None, None),
            Ok(IngressTarget::Teaching)
        ));
        for (image, deadline) in [
            (None, Some(future)),
            (Some(digest.clone()), None),
            (Some(digest.clone()), Some(-1)),
            (Some(digest.clone()), Some(0)),
            (Some("A".repeat(64)), Some(future)),
            (Some("a".repeat(63)), Some(future)),
            (Some(format!("sha256:{digest}")), Some(future)),
        ] {
            assert!(IngressTarget::from_claim(image, deadline).is_err());
        }
    }

    #[test]
    fn a_recovered_instance_requires_the_claimed_profile_image_and_deadline() {
        use std::time::{SystemTime, UNIX_EPOCH};

        let future = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_secs()
            + 60;
        let managed = |id, port, deadline_epoch| {
            let mut spec = spec_for(lab(id));
            spec.isolation = IsolationProfile::RangeHttp { deadline_epoch };
            spec.image = ImageRef::Local(format!("sha256:{}", "a".repeat(64)));
            spec.service = Some(ServiceSpec {
                guest_port: 8080,
                host_port: Some(port),
                readiness: ainigma_task_service::Readiness::legacy_http(),
            });
            spec
        };
        let mut archive = managed(1, 40091, future);
        archive.image = ImageRef::Tar("/artifacts/task.tar".into());
        let expired = managed(2, 40092, 0);
        let valid = managed(3, 40093, future);
        let mut teaching = managed(4, 40094, future);
        teaching.isolation = IsolationProfile::Standard;
        let target = |digest: &str, deadline: u64| {
            IngressTarget::from_claim(Some(digest.repeat(64)), Some(deadline as i64)).unwrap()
        };
        let engine = FakeEngine::default();
        for spec in [&archive, &expired, &valid, &teaching] {
            engine.insert(spec, true);
        }
        let mut thread = Thread::new(&engine);
        for spec in [archive, expired] {
            assert!(matches!(
                thread.pin_target(spec.lab, target("a", future)),
                SupervisorReply::Transient(_)
            ));
            thread.cleanup(spec.instance_id());
            assert_eq!(
                thread.next_event(),
                Some(SandboxEvent::Removed {
                    instance_id: spec.instance_id()
                })
            );
            assert!(!engine.exists(&spec.instance_id()));
        }
        for (lab, denied) in [
            (teaching.lab, target("a", future)),
            (valid.lab, IngressTarget::Teaching),
            (valid.lab, target("b", future)),
            (valid.lab, target("a", future - 1)),
            (valid.lab, target("a", future + 1)),
        ] {
            assert!(matches!(
                thread.pin_target(lab, denied),
                SupervisorReply::Transient(_)
            ));
        }
        assert!(thread.pins.pins.is_empty());
        assert!(matches!(
            thread.pin(teaching.lab),
            SupervisorReply::Pinned { .. }
        ));
        assert!(matches!(
            thread.pin_target(valid.lab, target("a", future)),
            SupervisorReply::Pinned { .. }
        ));
    }

    #[test]
    fn an_inflight_start_cannot_satisfy_another_image() {
        let engine = FakeEngine::default();
        let mut thread = Thread::new(&engine);
        let mut spec = spec_for(lab(1));
        spec.image = ImageRef::Local(format!("sha256:{}", "a".repeat(64)));
        assert!(matches!(
            thread.provision(spec.clone()),
            SupervisorReply::Pending
        ));
        assert!(matches!(
            thread.provision(spec.clone()),
            SupervisorReply::Pending
        ));
        spec.image = ImageRef::Local(format!("sha256:{}", "b".repeat(64)));
        assert!(matches!(
            thread.provision(spec),
            SupervisorReply::Terminal(_)
        ));
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::Started { .. })
        ));
    }

    #[test]
    fn a_provision_of_an_adopted_running_sandbox_checks_it_without_restarting() {
        let engine = FakeEngine::default();
        let spec = spec_for(lab(1));
        engine.insert(&spec, true);
        let mut thread = Thread::new(&engine);
        assert!(matches!(
            thread.provision(spec.clone()),
            SupervisorReply::Pending
        ));
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::Started { .. })
        ));
        let name = spec.instance_id();
        assert!(engine.calls().contains(&format!("reconnect:{name}")));
        assert!(!engine.calls().contains(&format!("provision:{name}")));
    }

    #[test]
    fn a_failed_reconnect_denies_ingress_and_reserves_its_port_for_a_retry() {
        let engine = FakeEngine::default();
        let adopted = with_service(spec_for(lab(1)), 40067);
        engine.insert(&adopted, true);
        let mut thread = Thread::new(&engine);
        let mut retry = adopted.clone();
        retry.service.as_mut().unwrap().host_port = None;
        engine.fail_reconnects(true);
        assert!(matches!(
            thread.provision(retry.clone()),
            SupervisorReply::Pending
        ));
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::StartFailed { .. })
        ));
        assert!(engine.running(&adopted.instance_id()));
        assert!(thread.supervisor.dead_labs().is_empty());
        assert!(matches!(
            thread.pin(adopted.lab),
            SupervisorReply::Transient(_)
        ));
        assert!(matches!(
            thread.provision(with_service(spec_for(lab(2)), 40067)),
            SupervisorReply::Transient(_)
        ));

        engine.fail_reconnects(false);
        assert!(matches!(thread.provision(retry), SupervisorReply::Pending));
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::Started { .. })
        ));
        assert!(matches!(
            thread.pin(adopted.lab),
            SupervisorReply::Pinned {
                local_host_port: 40067,
                ..
            }
        ));
        assert_eq!(engine.count("reconnect", &adopted.instance_id()), 2);
        assert_eq!(engine.count("provision", &adopted.instance_id()), 0);
    }

    #[test]
    fn cleanup_of_an_unready_sandbox_releases_its_port_only_after_confirmation() {
        let engine = FakeEngine::default();
        let adopted = with_service(spec_for(lab(1)), 40068);
        engine.insert(&adopted, true);
        engine.fail_reconnects(true);
        let mut thread = Thread::new(&engine);
        thread.provision(adopted.clone());
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::StartFailed { .. })
        ));
        engine.fail_stops(true);
        thread.cleanup(adopted.instance_id());
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::StopFailed { .. })
        ));
        assert!(matches!(
            thread.pin(adopted.lab),
            SupervisorReply::Transient(_)
        ));
        let next = with_service(spec_for(lab(2)), 40068);
        assert!(matches!(
            thread.provision(next.clone()),
            SupervisorReply::Transient(_)
        ));

        engine.fail_stops(false);
        thread.cleanup(adopted.instance_id());
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::Removed { .. })
        ));
        assert!(matches!(thread.provision(next), SupervisorReply::Pending));
    }

    #[test]
    fn a_provision_for_another_specification_is_terminal() {
        let engine = FakeEngine::default();
        let spec = spec_for(lab(1));
        engine.insert(&spec, true);
        let mut thread = Thread::new(&engine);
        let mut other = spec.clone();
        other.resources.memory_mib += 1;
        assert!(matches!(
            thread.provision(other),
            SupervisorReply::Terminal(_)
        ));
    }

    #[test]
    fn a_discarded_sandbox_is_removed_without_database_work() {
        let engine = FakeEngine::default();
        let spec = spec_for(lab(1));
        engine.insert(&spec, false);
        let mut thread = Thread::new(&engine);
        assert_eq!(thread.supervisor.dead_labs(), [spec.lab]);
        assert!(handle_supervisor_command(
            &mut thread.supervisor,
            &mut thread.pins,
            SupervisorCommand::Discard { lab: spec.lab }
        ));
        assert!(matches!(
            thread.next_event(),
            Some(SandboxEvent::Removed { .. })
        ));
        assert!(thread.supervisor.dead_labs().is_empty());
        assert!(!engine.exists(&spec.instance_id()));
    }

    #[test]
    fn a_sandbox_whose_lab_did_not_end_is_never_removed() {
        let engine = FakeEngine::default();
        let spec = spec_for(lab(1));
        engine.insert(&spec, true);
        let mut thread = Thread::new(&engine);
        for _ in 0..3 {
            assert!(thread.pump());
        }
        assert_eq!(
            thread.supervisor.state(&spec.instance_id()),
            Some(SandboxState::Running)
        );
        assert_eq!(engine.count("stop", &spec.instance_id()), 0);
    }

    #[test]
    fn a_cleanup_delivered_again_removes_the_sandbox_once() {
        let engine = FakeEngine::default();
        let spec = spec_for(lab(1));
        engine.insert(&spec, true);
        let mut thread = Thread::new(&engine);
        let name = spec.instance_id();
        thread.cleanup(name.clone());
        thread.cleanup(name.clone());
        assert!(thread.pump());
        thread.cleanup(name.clone());
        assert_eq!(
            thread.next_event(),
            Some(SandboxEvent::Removed {
                instance_id: name.clone()
            })
        );
        for _ in 0..3 {
            assert!(thread.pump());
        }
        assert!(thread.published.try_recv().is_err(), "no second removal");
        assert_eq!(engine.count("stop", &name), 1);
        assert_eq!(engine.count("delete", &name), 1);
    }

    #[test]
    fn a_cleanup_the_supervisor_cannot_take_yet_is_retried_until_it_lands() {
        // A start past its deadline keeps the name until its thread returns;
        // the cleanup waits for it rather than being dropped.
        let engine = FakeEngine::default();
        engine.delay_provisions(Duration::from_millis(400));
        let mut thread = Thread::with(
            &engine,
            SupervisorConfig {
                provisioning_timeout: Duration::from_millis(50),
                ..SupervisorConfig::default()
            },
        );
        let spec = spec_for(lab(1));
        thread.provision(spec.clone());
        thread.cleanup(spec.instance_id());
        let mut events = Vec::new();
        let deadline = Instant::now() + Duration::from_secs(3);
        while !events
            .iter()
            .any(|event| matches!(event, SandboxEvent::Removed { .. }))
            && Instant::now() < deadline
        {
            events.extend(thread.next_event());
        }
        assert!(
            matches!(events.first(), Some(SandboxEvent::StartFailed { .. })),
            "{events:?}"
        );
        assert!(matches!(events.last(), Some(SandboxEvent::Removed { .. })));
        assert!(!engine.exists(&spec.instance_id()));
    }

    #[test]
    fn a_provision_during_a_stop_is_transient_and_an_invalid_one_terminal() {
        let engine = FakeEngine::default();
        engine.delay_stops(Duration::from_millis(300));
        let spec = spec_for(lab(1));
        engine.insert(&spec, true);
        let mut thread = Thread::new(&engine);
        thread.cleanup(spec.instance_id());
        assert!(thread.pump());
        assert_eq!(
            thread.supervisor.state(&spec.instance_id()),
            Some(SandboxState::Stopping)
        );
        assert!(matches!(
            thread.provision(spec.clone()),
            SupervisorReply::Transient(_)
        ));
        let mut invalid = spec_for(lab(2));
        invalid.resources.cpus = 0;
        assert!(matches!(
            thread.provision(invalid),
            SupervisorReply::Terminal(_)
        ));
    }

    #[test]
    fn a_shutdown_keeps_sandboxes_and_a_fence_loss_stops_them_first() {
        let engine = FakeEngine::default();
        let spec = spec_for(lab(1));
        engine.insert(&spec, true);
        let mut thread = Thread::new(&engine);
        assert!(matches!(
            thread.cleanup(spec.instance_id()),
            SupervisorReply::Pending
        ));
        assert!(matches!(thread.stop_all(), SupervisorReply::Ack));
        let name = spec.instance_id();
        assert_eq!(
            thread.supervisor.state(&name),
            None,
            "no queued removal started after the fence"
        );
        assert!(
            engine.exists(&name) && !engine.running(&name),
            "stopped before the reply, with its disk kept"
        );

        let kept = spec_for(lab(2));
        engine.insert(&kept, true);
        let mut thread = Thread::new(&engine);
        let (reply, _response) = oneshot::channel();
        assert!(
            !handle_supervisor_command(
                &mut thread.supervisor,
                &mut thread.pins,
                SupervisorCommand::Shutdown { reply }
            ),
            "a shutdown ends the loop"
        );
        assert!(
            engine.running(&kept.instance_id()),
            "and leaves the lab running"
        );
    }

    #[test]
    fn fencing_needs_a_complete_inventory_with_no_unadopted_running_sandbox() {
        let engine = FakeEngine::default();
        let name = spec_for(lab(1)).instance_id();
        engine.insert_labelled(name.as_str(), None, true);
        let mut thread = Thread::new(&engine);
        let error = thread.stop_all().into_ack().unwrap_err().to_string();
        assert!(error.contains(name.as_str()), "{error}");
        assert_eq!(engine.count("stop", &name), 0, "identity is unverified");

        let engine = FakeEngine::default();
        let mut thread = Thread::new(&engine);
        engine.fail_lists(true);
        assert!(thread.stop_all().into_ack().is_err());
    }

    #[test]
    fn a_fenced_worker_cannot_confirm_a_failed_stop() {
        let engine = FakeEngine::default();
        let spec = spec_for(lab(1));
        let name = spec.instance_id();
        engine.insert(&spec, true);
        let mut thread = Thread::new(&engine);
        engine.fail_stops(true);

        let error = thread.stop_all().into_ack().unwrap_err().to_string();
        assert!(error.contains(name.as_str()), "{error}");
        assert!(error.contains("simulated stop failure"), "{error}");
        assert!(engine.running(&name));
        assert_eq!(engine.count("delete", &name), 0);
    }

    #[test]
    fn a_stop_that_leaves_the_sandbox_reachable_cannot_confirm_fencing() {
        let engine = FakeEngine::default();
        let spec = spec_for(lab(1));
        let name = spec.instance_id();
        engine.insert(&spec, true);
        engine.ignore_stops(true);
        let mut thread = Thread::with(
            &engine,
            SupervisorConfig {
                stop_policy: StopPolicy {
                    confirm_timeout: Duration::from_millis(10),
                    ..StopPolicy::default()
                },
                ..SupervisorConfig::default()
            },
        );
        let reply = thread.stop_all();
        assert!(reply.into_ack().is_err());
        assert!(engine.running(&name));
        assert_eq!(thread.supervisor.state(&name), Some(SandboxState::Running));
    }

    #[tokio::test]
    async fn fencing_cancels_ingress_and_confirms_a_delayed_start_has_stopped() {
        let engine = FakeEngine::default();
        let running = with_service(spec_for(lab(1)), 40092);
        let starting = spec_for(lab(2));
        engine.insert(&running, true);
        let resume = engine.pause_next_provision();
        let supervisor =
            SandboxSupervisor::new(Arc::new(engine.clone()), SupervisorConfig::default()).unwrap();
        let (worker, _events) = SupervisorThread::spawn(supervisor).unwrap();
        let mut pin = worker
            .pin_ingress_backend(running.lab, IngressTarget::Teaching)
            .await
            .unwrap();
        assert!(matches!(
            worker.provision(starting.clone()).await.unwrap(),
            SupervisorReply::Pending
        ));
        let stop = worker.stop_all();
        tokio::pin!(stop);
        tokio::select! {
            result = &mut stop => panic!("shutdown finished during a blocked launch: {result:?}"),
            changed = tokio::time::timeout(Duration::from_secs(2), pin.cancellation.changed()) => changed.unwrap().unwrap(),
        }
        assert!(*pin.cancellation.borrow());
        resume.send(()).unwrap();
        tokio::time::timeout(Duration::from_secs(2), stop)
            .await
            .unwrap()
            .unwrap();

        for spec in [&running, &starting] {
            let name = spec.instance_id();
            assert_eq!(engine.count("stop", &name), 1);
            assert!(engine.exists(&name) && !engine.running(&name));
        }
        assert!(
            worker
                .pin_ingress_backend(running.lab, IngressTarget::Teaching)
                .await
                .is_err()
        );
    }

    #[test]
    fn a_timed_out_launch_still_blocks_confirmation_until_its_late_boot_is_stopped() {
        let engine = FakeEngine::default();
        let resume = engine.pause_next_provision();
        let spec = spec_for(lab(1));
        let name = spec.instance_id();
        let mut thread = Thread::with(
            &engine,
            SupervisorConfig {
                provisioning_timeout: Duration::ZERO,
                ..SupervisorConfig::default()
            },
        );
        assert!(matches!(thread.provision(spec), SupervisorReply::Pending));
        assert!(matches!(
            thread.supervisor.poll().as_slice(),
            [SandboxEvent::StartFailed { .. }]
        ));

        let reply = stop_for_fence(&mut thread.supervisor, Duration::from_millis(10));
        assert!(
            reply
                .into_ack()
                .unwrap_err()
                .to_string()
                .contains("timed out")
        );
        assert_eq!(engine.count("stop", &name), 0);
        resume.send(()).unwrap();
        assert!(matches!(thread.stop_all(), SupervisorReply::Ack));
        assert!(engine.exists(&name) && !engine.running(&name));
    }

    #[test]
    fn ingress_descriptor_must_not_point_back_at_the_worker() {
        for host in [
            "localhost",
            "LOCALHOST.",
            "127.0.0.1",
            "::1",
            "0.0.0.0",
            "::",
        ] {
            assert!(validate_ingress_host(host).is_err(), "reject {host}");
        }
        assert!(validate_ingress_host("tasks.example.test").is_ok());
        assert!(validate_ingress_host("192.0.2.10").is_ok());
    }

    #[tokio::test]
    async fn ingress_socket_matches_the_shared_group_permission_contract() {
        let root = socket_directory("ingress-socket", 0o750);
        let socket = root.join("worker.sock");
        let listener = bind_ingress_socket(&socket).expect("bind challenge socket");
        let metadata = fs::symlink_metadata(&socket).expect("socket metadata");
        assert!(metadata.file_type().is_socket());
        assert_eq!(metadata.permissions().mode() & 0o777, 0o660);
        drop(listener);
        fs::remove_dir_all(root).ok();
    }

    #[tokio::test]
    async fn ingress_socket_creates_a_missing_parent_with_the_worker_group() {
        // The temporary root keeps the platform's inherited group, which on
        // macOS is not the worker's; the created directory must still match.
        let root = temporary_dir("ingress-socket-created");
        let socket = root.join("missing").join("worker.sock");
        let listener = bind_ingress_socket(&socket).expect("bind into a created directory");
        let parent = fs::symlink_metadata(socket.parent().expect("socket parent"))
            .expect("created directory metadata");
        assert_eq!(parent.gid(), unsafe { libc::getegid() });
        assert_eq!(parent.permissions().mode() & 0o777, 0o750);
        drop(listener);
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn ingress_socket_rejects_an_overexposed_parent() {
        let root = socket_directory("ingress-socket-open", 0o770);
        let error = bind_ingress_socket(&root.join("worker.sock"))
            .expect_err("group-writable socket directory must fail closed");
        assert!(error.to_string().contains("owned 0700 or 0750"));
        fs::remove_dir_all(root).ok();
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn ingress_socket_permission_client_helper() {
        let Some(path) = std::env::var_os("AINIGMA_SOCKET_PERMISSION_TEST_PATH") else {
            return;
        };
        let result = std::os::unix::net::UnixStream::connect(path);
        if std::env::var_os("AINIGMA_SOCKET_PERMISSION_TEST_DENIED").is_some() {
            assert_eq!(
                result
                    .expect_err("unrelated identity must be denied")
                    .kind(),
                std::io::ErrorKind::PermissionDenied
            );
        } else {
            result.expect("shared-group ingress identity must connect");
        }
    }

    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn ingress_socket_allows_only_the_shared_group_identity() {
        if unsafe { libc::geteuid() } != 0 {
            // The Linux container verification runs this as root so it can
            // exercise two real UIDs. Ordinary developer tests still cover
            // the exact directory and socket modes above.
            return;
        }
        let root = socket_directory("ingress-socket-identities", 0o750);
        let socket = root.join("worker.sock");
        let listener = bind_ingress_socket(&socket).expect("bind challenge socket");
        let test_binary = std::env::current_exe().expect("current test binary");
        let worker_gid = unsafe { libc::getegid() };

        let allowed = Command::new(&test_binary)
            .args([
                "--exact",
                "database_worker::tests::ingress_socket_permission_client_helper",
                "--nocapture",
            ])
            .env("AINIGMA_SOCKET_PERMISSION_TEST_PATH", &socket)
            .uid(620)
            .gid(worker_gid)
            .status()
            .expect("run shared-group client");
        assert!(allowed.success());
        tokio::time::timeout(Duration::from_secs(2), listener.accept())
            .await
            .expect("shared-group client was not accepted")
            .expect("accept shared-group client");

        let unrelated_gid = if worker_gid == 65_534 { 65_533 } else { 65_534 };
        let denied = Command::new(test_binary)
            .args([
                "--exact",
                "database_worker::tests::ingress_socket_permission_client_helper",
                "--nocapture",
            ])
            .env("AINIGMA_SOCKET_PERMISSION_TEST_PATH", &socket)
            .env("AINIGMA_SOCKET_PERMISSION_TEST_DENIED", "1")
            .uid(621)
            .gid(unrelated_gid)
            .status()
            .expect("run unrelated client");
        assert!(denied.success());

        drop(listener);
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn resource_profile_must_fit_the_host_per_instance_capacity() {
        let supervisor = SupervisorConfig::default();
        assert!(validate_resource_profile(ResourceSpec::default(), &supervisor).is_ok());

        let oversized = ResourceSpec {
            cpus: supervisor.capacity.max_cpus.saturating_add(1),
            ..ResourceSpec::default()
        };
        assert!(validate_resource_profile(oversized, &supervisor).is_err());

        let overlay_oversized = ResourceSpec {
            storage_gib: supervisor.capacity.max_storage_gib,
            overlay_gib: 1,
            ..ResourceSpec::default()
        };
        assert!(validate_resource_profile(overlay_oversized, &supervisor).is_err());
    }
}
