//! Direct-Postgres coordinator for the sandbox capability worker.
//!
//! PostgreSQL owns durable work, leases, fencing and terminal transitions.
//! `LISTEN`/`NOTIFY` only wakes this process quickly; a missed notification is
//! harmless because startup and a bounded fallback pass always claim from the
//! durable PGMQ-backed RPC.  The synchronous [`SandboxSupervisor`] remains owned by
//! exactly one thread.  Tokio/SQLx never borrow it.

use crate::{
    AssignmentId, DEFAULT_LIFETIME, ImageRef, IsolationProfile, JsonFileManifestStore,
    ResourceSpec, SandboxEvent, SandboxRuntime, SandboxSpec, SandboxState, SandboxSupervisor,
    ServiceSpec, StopReason, SupervisorConfig,
};
use ainigma_ingress_worker::relay::{RelayAuthorization, RelayMeter, RelayReport};
use ainigma_ingress_worker::{
    relay::{RelayCloseReason, relay_buffered_metered},
    worker_protocol::{read_session_prelude, write_worker_error, write_worker_ready},
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use sqlx::{
    PgPool, Row,
    postgres::{PgListener, PgPoolOptions},
};
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    fs::{self, File, OpenOptions},
    io::Write,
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

/// A short, trusted payload is emitted when durable assignment work becomes
/// visible.  It is deliberately not authorization or work data.
pub const ASSIGNMENT_WORK_NOTIFICATION_CHANNEL: &str = "ainigma_assignment_work";

const DEFAULT_LEASE_SECONDS: i32 = 300;
const DEFAULT_IDLE_POLL_SECONDS: u64 = 30;
const DEFAULT_INGRESS_PORT: u16 = 31_337;
const DEFAULT_GUEST_PORT: u16 = 31_337;
const DEFAULT_MAX_INGRESS_SESSIONS: usize = 1_024;
const CHALLENGE_DATABASE_TIMEOUT: Duration = Duration::from_secs(5);
/// The retry interval for a deferred cleanup that could not resume: the
/// attempt observes the local sandbox through the backend, so it must not run
/// on every 100 ms supervisor-thread iteration.
const DEFERRED_CLEANUP_RETRY_INTERVAL: Duration = Duration::from_secs(1);
/// How often ready labs are probed for a sandbox that died on its own (or did
/// not survive a host restart). Each probe asks the backend, so it is not
/// part of every supervisor-thread iteration.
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
    challenge_socket_path: Option<PathBuf>,
    expected_ingress_uid: Option<u32>,
    max_ingress_sessions: usize,
    isolation: IsolationProfile,
    resources: ResourceSpec,
    bindings_path: PathBuf,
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

        let challenge_socket_path =
            std::env::var_os("AINIGMA_SANDBOX_CHALLENGE_SOCKET").map(PathBuf::from);
        if let Some(path) = &challenge_socket_path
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
            Err(_) if challenge_socket_path.is_some() => {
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

        let default_bindings =
            JsonFileManifestStore::default_path().with_file_name("bindings.json");
        let bindings_path = std::env::var_os("AINIGMA_SANDBOX_WORKER_BINDINGS_PATH")
            .map(PathBuf::from)
            .unwrap_or(default_bindings);

        Ok(Self {
            database_url,
            artifact_root,
            ingress_host,
            ingress_port,
            guest_port,
            lease_seconds,
            idle_poll_interval: Duration::from_secs(idle_poll_seconds),
            max_inflight_provisions,
            challenge_socket_path,
            expected_ingress_uid,
            max_ingress_sessions,
            isolation,
            resources,
            bindings_path,
            supervisor,
        })
    }

    #[cfg(test)]
    fn for_test(artifact_root: PathBuf, bindings_path: PathBuf) -> Self {
        Self {
            database_url: "postgresql://worker:password@example.invalid/postgres".to_string(),
            artifact_root: Some(artifact_root),
            ingress_host: "tasks.test".to_string(),
            ingress_port: DEFAULT_INGRESS_PORT,
            guest_port: DEFAULT_GUEST_PORT,
            lease_seconds: DEFAULT_LEASE_SECONDS,
            idle_poll_interval: Duration::from_secs(1),
            max_inflight_provisions: 1,
            challenge_socket_path: None,
            expected_ingress_uid: None,
            max_ingress_sessions: 8,
            isolation: IsolationProfile::Standard,
            resources: ResourceSpec::default(),
            bindings_path,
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
    ChallengeDatabaseTimeout,
    #[error("database worker local state error: {0}")]
    LocalState(String),
    #[error("database worker supervisor error: {0}")]
    Supervisor(String),
    #[error("database worker was fenced by a newer process")]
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
/// true.  Normal shutdown leaves detached sandboxes running so a replacement worker
/// can recover them; only an explicit database fence loss stops local sandboxes.
pub async fn run_database_worker(
    config: DatabaseWorkerConfig,
    shutdown: Arc<AtomicBool>,
) -> Result<(), DatabaseWorkerError> {
    let _instance_lock =
        WorkerInstanceLock::acquire(config.bindings_path.with_file_name("worker.lock"))?;
    let bindings = BindingStore::load(config.bindings_path.clone())?;
    let supervisor_state_dir = config
        .bindings_path
        .parent()
        .unwrap_or_else(|| Path::new("."))
        .to_path_buf();
    let (supervisor, mut supervisor_events) = SupervisorThread::spawn(
        config.supervisor.clone(),
        bindings,
        supervisor_state_dir,
        Arc::clone(&shutdown),
    )?;

    let pool = PgPoolOptions::new()
        .max_connections(4)
        .acquire_timeout(Duration::from_secs(10))
        .connect_lazy(&config.database_url)?;
    let challenge_pool = PgPoolOptions::new()
        .max_connections(4)
        .acquire_timeout(CHALLENGE_DATABASE_TIMEOUT)
        .connect_lazy(&config.database_url)?;
    let database = Database::new(pool, challenge_pool, Uuid::new_v4(), config.lease_seconds);

    start_process_with_retry(&database, &shutdown).await?;
    let mut listener = listener_with_retry(&config.database_url, &shutdown).await?;
    let (challenge_failure_tx, mut challenge_failure_rx) = mpsc::channel(1);
    let challenge_task = if let (Some(socket_path), Some(expected_uid)) = (
        config.challenge_socket_path.clone(),
        config.expected_ingress_uid,
    ) {
        let listener = bind_challenge_socket(&socket_path)?;
        let database = database.clone();
        let supervisor = supervisor.clone();
        let shutdown = Arc::clone(&shutdown);
        let max_sessions = config.max_ingress_sessions;
        Some(tokio::spawn(async move {
            let _guard = ChallengeSocketGuard(socket_path);
            if let Err(error) = run_challenge_socket(
                listener,
                expected_uid,
                max_sessions,
                database,
                supervisor,
                shutdown,
            )
            .await
            {
                let _ = challenge_failure_tx.send(error).await;
            }
        }))
    } else {
        None
    };

    tracing::info!(
        process_generation = %database.process_generation,
        max_inflight_provisions = config.max_inflight_provisions,
        "database sandbox worker is listening for durable assignment work"
    );

    let mut active = HashMap::<String, ActiveWork>::new();
    drain_work(&database, &config, &supervisor, &mut active).await?;

    let mut fallback = tokio::time::interval(config.idle_poll_interval);
    // The first tick is immediate; the explicit drain above makes this cheap.
    fallback.tick().await;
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
                        tracing::debug!(channel = notification.channel(), "assignment work wake-up received");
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
                if let Err(error) = retry_terminal_commits(&database, &config, &supervisor, &mut active).await {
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
                if let Err(error) = retry_terminal_commits(&database, &config, &supervisor, &mut active).await {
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
            Some(error) = challenge_failure_rx.recv(), if challenge_task.is_some() => {
                break Err(error);
            }
        }
    };

    if matches!(result, Err(DatabaseWorkerError::Fenced)) {
        tracing::error!("database fence lost; stopping local sandboxes before this process exits");
        let _ = supervisor.stop_all().await;
    }
    let _ = supervisor.shutdown().await;
    if let Some(task) = challenge_task {
        task.abort();
        let _ = task.await;
    }
    result
}

struct ChallengeSocketGuard(PathBuf);

impl Drop for ChallengeSocketGuard {
    fn drop(&mut self) {
        if let Err(error) = fs::remove_file(&self.0)
            && error.kind() != std::io::ErrorKind::NotFound
        {
            tracing::warn!(path = %self.0.display(), %error, "could not remove owned challenge socket");
        }
    }
}

fn bind_challenge_socket(path: &Path) -> Result<UnixListener, DatabaseWorkerError> {
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .ok_or_else(|| {
            DatabaseWorkerError::Config("challenge socket path has no parent directory".to_string())
        })?;
    match fs::symlink_metadata(parent) {
        Ok(metadata) => {
            let mode = metadata.permissions().mode() & 0o777;
            let expected_uid = unsafe { libc::geteuid() };
            let expected_gid = unsafe { libc::getegid() };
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
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            fs::create_dir_all(parent).map_err(|error| {
                DatabaseWorkerError::LocalState(format!(
                    "cannot create challenge socket directory {}: {error}",
                    parent.display()
                ))
            })?;
            fs::set_permissions(parent, fs::Permissions::from_mode(0o750)).map_err(|error| {
                DatabaseWorkerError::LocalState(format!(
                    "cannot protect challenge socket directory {}: {error}",
                    parent.display()
                ))
            })?;
        }
        Err(error) => {
            return Err(DatabaseWorkerError::LocalState(format!(
                "cannot inspect challenge socket directory {}: {error}",
                parent.display()
            )));
        }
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

async fn run_challenge_socket(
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
    loop {
        tokio::select! {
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
                    if let Err(error) = handle_challenge_stream(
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

async fn handle_challenge_stream(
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
    let mut session = match database.claim_challenge_session(session_id).await {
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
        .pin_challenge_backend(session.instance_id, session.instance_incarnation)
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
    // and gives the relay its current lease before any learner payload flows.
    session.authorization = match database.renew_challenge_session(session_id, 0, 0).await {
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
        let renewal = renew_worker_challenge_session(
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
        .close_challenge_session(session.session_id, report, report.reason.outcome())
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

async fn renew_worker_challenge_session(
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
                match database.renew_challenge_session(session_id, input_bytes, output_bytes).await {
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
        .close_challenge_session(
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

async fn start_process_with_retry(
    database: &Database,
    shutdown: &AtomicBool,
) -> Result<(), DatabaseWorkerError> {
    loop {
        if shutdown.load(Ordering::SeqCst) {
            return Ok(());
        }
        match database.start_process().await {
            Ok(()) => return Ok(()),
            Err(error) if is_fence_loss(&error) => return Err(DatabaseWorkerError::Fenced),
            Err(error) => {
                tracing::warn!(%error, "could not register the worker process; retrying");
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        }
    }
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
            Ok(mut listener) => match listener.listen(ASSIGNMENT_WORK_NOTIFICATION_CHANNEL).await {
                Ok(()) => return Ok(listener),
                Err(error) => {
                    tracing::warn!(%error, "could not subscribe to PostgreSQL assignment-work notifications; retrying");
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
    challenge_pool: PgPool,
    process_generation: Uuid,
    lease_seconds: i32,
}

impl Database {
    fn new(
        pool: PgPool,
        challenge_pool: PgPool,
        process_generation: Uuid,
        lease_seconds: i32,
    ) -> Self {
        Self {
            pool,
            challenge_pool,
            process_generation,
            lease_seconds,
        }
    }

    async fn start_process(&self) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select private.start_worker_process($1)")
            .bind(self.process_generation)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }

    async fn claim_provision(&self) -> Result<Option<ProvisionClaim>, DatabaseWorkerError> {
        let row = sqlx::query(
            "select operation_id, claim from private.claim_next_assignment_work($1, 'provision_instance', $2)",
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
            "select operation_id, claim from private.claim_next_assignment_work($1, 'cleanup_instance', $2)",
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
        let row = sqlx::query(
            "select image_ref, image_digest from private.get_assignment_work_input($1, $2)",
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
        })
    }

    async fn renew_provision(&self, claim: &ProvisionClaim) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select private.renew_assignment_instance_provision($1, $2, $3)")
            .bind(claim.operation_id)
            .bind(claim.lease_token)
            .bind(self.lease_seconds)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }

    async fn renew_cleanup(&self, claim: &CleanupClaim) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select private.renew_assignment_instance_cleanup($1, $2, $3)")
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
        ingress_host: &str,
        ingress_port: u16,
    ) -> Result<(), DatabaseWorkerError> {
        let provider_ref = format!("smolvm:{}", claim.instance_id);
        sqlx::query(
            "select 1 from private.complete_assignment_instance_provision($1, $2, $3, $4, $5, 'tcp', $6, $7)",
        )
        .bind(claim.operation_id)
        .bind(claim.lease_token)
        .bind(claim.instance_id)
        .bind(claim.instance_incarnation)
        .bind(provider_ref)
        .bind(ingress_host)
        .bind(i32::from(ingress_port))
        .fetch_optional(&self.pool)
        .await?;
        Ok(())
    }

    async fn fail_provision(
        &self,
        claim: &ProvisionClaim,
        reason: &str,
    ) -> Result<(), DatabaseWorkerError> {
        let result = sqlx::query(
            "select 1 from private.fail_assignment_instance_provision($1, $2, $3, $4, $5)",
        )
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

    async fn report_lost(
        &self,
        instance_id: Uuid,
        instance_incarnation: Uuid,
    ) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select 1 from private.report_assignment_instance_lost($1, $2, $3)")
            .bind(self.process_generation)
            .bind(instance_id)
            .bind(instance_incarnation)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }

    async fn complete_cleanup(&self, claim: &CleanupClaim) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select 1 from private.complete_assignment_instance_cleanup($1, $2, $3, $4)")
            .bind(claim.control_operation_id)
            .bind(claim.lease_token)
            .bind(claim.instance_id)
            .bind(claim.instance_incarnation)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }

    async fn claim_challenge_session(
        &self,
        session_id: Uuid,
    ) -> Result<WorkerChallengeSession, DatabaseWorkerError> {
        let request_started = tokio::time::Instant::now();
        let row = self
            .challenge_timed(
                sqlx::query(
                    "select claimed, result_code, instance_id, instance_incarnation, service_name, \
             greatest(0, floor(extract(epoch from (hard_deadline_at - clock_timestamp())) * 1000))::bigint as hard_ms, \
             idle_timeout_seconds, max_input_bytes, max_output_bytes, \
             greatest(0, floor(extract(epoch from (worker_lease_expires_at - clock_timestamp())) * 1000))::bigint as lease_ms, \
             expected_ingress_peer_uid \
             from private.claim_worker_challenge_session($1, $2)",
                )
                .bind(session_id)
                .bind(self.process_generation)
                .fetch_one(&self.challenge_pool),
            )
            .await?;
        if !row.try_get::<bool, _>("claimed")? {
            return Err(DatabaseWorkerError::LocalState(format!(
                "challenge claim denied: {}",
                row.try_get::<String, _>("result_code")?
            )));
        }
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
        Ok(WorkerChallengeSession {
            session_id,
            instance_id: required_row(&row, "instance_id")?,
            instance_incarnation: required_row(&row, "instance_incarnation")?,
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

    async fn renew_challenge_session(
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
            .challenge_timed(
                sqlx::query(
                    "select renewed, \
             greatest(0, floor(extract(epoch from (lease_expires_at - clock_timestamp())) * 1000))::bigint as lease_ms, \
             greatest(0, floor(extract(epoch from (hard_deadline_at - clock_timestamp())) * 1000))::bigint as hard_ms, \
             idle_timeout_seconds, max_input_bytes, max_output_bytes \
             from private.renew_challenge_sessions($1, $2)",
                )
                .bind(self.process_generation)
                .bind(reports)
                .fetch_one(&self.challenge_pool),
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

    async fn close_challenge_session(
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
        self.challenge_timed(
            sqlx::query("select * from private.close_challenge_sessions($1, $2)")
                .bind(self.process_generation)
                .bind(reports)
                .execute(&self.challenge_pool),
        )
        .await?;
        Ok(())
    }

    async fn challenge_timed<F, T>(&self, future: F) -> Result<T, DatabaseWorkerError>
    where
        F: std::future::Future<Output = Result<T, sqlx::Error>>,
    {
        tokio::time::timeout(CHALLENGE_DATABASE_TIMEOUT, future)
            .await
            .map_err(|_| DatabaseWorkerError::ChallengeDatabaseTimeout)?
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
struct WorkerChallengeSession {
    session_id: Uuid,
    instance_id: Uuid,
    instance_incarnation: Uuid,
    expected_ingress_uid: u32,
    authorization: RelayAuthorization,
}

#[derive(Clone, Debug)]
struct ProvisionClaim {
    operation_id: Uuid,
    instance_id: Uuid,
    instance_incarnation: Uuid,
    lease_token: Uuid,
    assignment_id: Uuid,
    expires_at: String,
}

impl ProvisionClaim {
    fn from_row(row: sqlx::postgres::PgRow) -> Result<Self, DatabaseWorkerError> {
        let operation_id = row.try_get("operation_id")?;
        let claim: serde_json::Value = row.try_get("claim")?;
        Ok(Self {
            operation_id,
            instance_id: json_uuid(&claim, "instance_id")?,
            instance_incarnation: json_uuid(&claim, "instance_incarnation")?,
            lease_token: json_uuid(&claim, "provision_lease_token")?,
            assignment_id: json_uuid(&claim, "assignment_id")?,
            expires_at: json_string(&claim, "expires_at")?,
        })
    }

    fn local_instance_id(&self) -> String {
        format!("sandbox-{}", self.instance_id.simple())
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

    fn local_instance_id(&self) -> String {
        format!("sandbox-{}", self.instance_id.simple())
    }
}

#[derive(Debug)]
struct WorkInput {
    image_ref: String,
    image_digest: String,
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
    Ok(SandboxSpec {
        instance_id: claim.local_instance_id().into(),
        assignment_id: AssignmentId::new(format!("assignment-{}", claim.assignment_id.simple())),
        runtime: config.supervisor.runtime,
        isolation: config.isolation,
        image,
        // `ctf-tcp-v1` is intentionally a single fixed workload profile for
        // this bridge.  The committed artifact contract will replace this with
        // artifact-declared resources and named services before general use.
        resources: config.resources,
        service: Some(ServiceSpec {
            guest_port: config.guest_port,
            host_port: None,
        }),
        // Database expiry controls cleanup.  The supervisor never runs its
        // health/lifetime tick in this coordinator, so this is manifest data
        // and an upper validation bound only.
        lifetime: DEFAULT_LIFETIME.min(config.supervisor.max_lifetime),
        warn_ahead: Duration::ZERO,
    })
}

async fn drain_work(
    database: &Database,
    config: &DatabaseWorkerConfig,
    supervisor: &SupervisorThread,
    active: &mut HashMap<String, ActiveWork>,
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
            start_cleanup(database, supervisor, active, claim).await?;
        }
        if !made_progress {
            return Ok(());
        }
    }
}

fn active_provision_count(active: &HashMap<String, ActiveWork>) -> usize {
    active
        .values()
        .filter(|work| matches!(work, ActiveWork::Provision { .. }))
        .count()
}

async fn start_provision(
    database: &Database,
    config: &DatabaseWorkerConfig,
    supervisor: &SupervisorThread,
    active: &mut HashMap<String, ActiveWork>,
    claim: ProvisionClaim,
) -> Result<(), DatabaseWorkerError> {
    let local_instance_id = claim.local_instance_id();
    tracing::debug!(
        operation_id = %claim.operation_id,
        instance_id = %claim.instance_id,
        "starting claimed sandbox provision"
    );
    // Record the lab before anything can fail, so a cleanup that arrives at any
    // later point finds it; one that was never launched cleans up at once.
    supervisor
        .record_unlaunched_binding(SandboxBinding::from_provision(&claim))
        .await?;
    let input = match database.work_input(&claim).await {
        Ok(input) => input,
        Err(error) if is_fence_loss(&error) => return Err(error),
        Err(error) => {
            tracing::warn!(%error, operation_id = %claim.operation_id, "could not load claimed sandbox artifact; leaving delivery for retry");
            return Ok(());
        }
    };
    tracing::debug!(
        operation_id = %claim.operation_id,
        instance_id = %claim.instance_id,
        "loaded committed sandbox artifact input"
    );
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
    let binding = SandboxBinding::from_provision(&claim);
    tracing::debug!(
        operation_id = %claim.operation_id,
        instance_id = %claim.instance_id,
        "handing sandbox provision to the single-owner supervisor"
    );
    match supervisor.provision(binding, spec).await? {
        SupervisorReply::Ready => {
            active.insert(
                local_instance_id.clone(),
                ActiveWork::Provision {
                    claim,
                    stage: ProvisionStage::ReadyToCommit,
                },
            );
            commit_provision(database, config, supervisor, active, &local_instance_id).await
        }
        SupervisorReply::Pending => {
            active.insert(
                local_instance_id,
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

async fn start_cleanup(
    database: &Database,
    supervisor: &SupervisorThread,
    active: &mut HashMap<String, ActiveWork>,
    claim: CleanupClaim,
) -> Result<(), DatabaseWorkerError> {
    let local_instance_id = claim.local_instance_id();
    tracing::debug!(
        control_operation_id = %claim.control_operation_id,
        instance_id = %claim.instance_id,
        "starting claimed sandbox cleanup"
    );
    let reply = supervisor.cleanup(claim.clone()).await?;
    tracing::debug!(
        control_operation_id = %claim.control_operation_id,
        instance_id = %claim.instance_id,
        reply = ?reply,
        "supervisor accepted sandbox cleanup"
    );
    match reply {
        SupervisorReply::Gone => {
            active.insert(
                local_instance_id.clone(),
                ActiveWork::Cleanup {
                    claim,
                    stage: CleanupStage::StoppedToCommit,
                },
            );
            commit_cleanup(database, supervisor, active, &local_instance_id).await
        }
        SupervisorReply::Pending => {
            active.insert(
                local_instance_id,
                ActiveWork::Cleanup {
                    claim,
                    stage: CleanupStage::Stopping,
                },
            );
            Ok(())
        }
        SupervisorReply::Transient(reason) => {
            tracing::warn!(control_operation_id = %claim.control_operation_id, %reason, "local cleanup was not accepted; allowing durable redelivery");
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
    active: &mut HashMap<String, ActiveWork>,
    signal: SupervisorSignal,
) -> Result<(), DatabaseWorkerError> {
    let event = match signal {
        SupervisorSignal::Event(event) => event,
        SupervisorSignal::Lost {
            instance_id,
            instance_incarnation,
        } => {
            database
                .report_lost(instance_id, instance_incarnation)
                .await?;
            tracing::warn!(%instance_id, "lab sandbox is gone; reported it for cleanup");
            return Ok(());
        }
    };
    tracing::debug!(event = ?event, "received local sandbox supervisor event");
    let local_instance_id = match &event {
        SandboxEvent::Started { instance_id, .. }
        | SandboxEvent::Stopped { instance_id, .. }
        | SandboxEvent::Destroyed { instance_id, .. }
        | SandboxEvent::Failed { instance_id, .. }
        | SandboxEvent::StopFailed { instance_id, .. } => instance_id.as_str().to_string(),
        // A dead lab reaches the database as `SupervisorSignal::Lost`; other
        // recovery and liveness events need no database result.
        _ => return Ok(()),
    };

    let cleanup_stop_failed = matches!(&event, SandboxEvent::StopFailed { .. })
        && release_cleanup_for_redelivery(active, &local_instance_id);

    match event {
        SandboxEvent::Started { .. } => {
            let provision_active = if let Some(ActiveWork::Provision { stage, .. }) =
                active.get_mut(&local_instance_id)
            {
                *stage = ProvisionStage::ReadyToCommit;
                true
            } else {
                false
            };
            if provision_active {
                commit_provision(database, config, supervisor, active, &local_instance_id).await?;
            }
        }
        SandboxEvent::Destroyed { .. } | SandboxEvent::Stopped { .. } => {
            let cleanup_active = if let Some(ActiveWork::Cleanup { stage, .. }) =
                active.get_mut(&local_instance_id)
            {
                *stage = CleanupStage::StoppedToCommit;
                true
            } else {
                false
            };
            if cleanup_active {
                commit_cleanup(database, supervisor, active, &local_instance_id).await?;
            }
        }
        SandboxEvent::Failed { error, .. } => {
            // Boot/provider failures are not blindly terminal.  Leave the
            // delivery uncompleted and stop renewing it; PGMQ redelivery
            // retries the content-addressed, idempotent operation.
            if matches!(
                active.get(&local_instance_id),
                Some(ActiveWork::Provision { .. })
            ) {
                tracing::warn!(instance_id = %local_instance_id, %error, "sandbox start failed; allowing durable redelivery");
                active.remove(&local_instance_id);
            }
        }
        SandboxEvent::StopFailed { error, .. } if cleanup_stop_failed => {
            // A failed local stop is not a terminal database result: the sandbox
            // may still exist and a later idempotent cleanup attempt is the
            // only safe outcome.  Do not renew this claim forever, though.
            // Releasing it lets the domain lease and PGMQ visibility timeout
            // drive the next durable delivery.
            tracing::warn!(instance_id = %local_instance_id, %error, "sandbox cleanup stop was not confirmed; allowing durable redelivery");
        }
        _ => {}
    }
    Ok(())
}

fn release_cleanup_for_redelivery(
    active: &mut HashMap<String, ActiveWork>,
    local_instance_id: &str,
) -> bool {
    if matches!(
        active.get(local_instance_id),
        Some(ActiveWork::Cleanup { .. })
    ) {
        active.remove(local_instance_id);
        true
    } else {
        false
    }
}

async fn commit_provision(
    database: &Database,
    config: &DatabaseWorkerConfig,
    supervisor: &SupervisorThread,
    active: &mut HashMap<String, ActiveWork>,
    local_instance_id: &str,
) -> Result<(), DatabaseWorkerError> {
    let claim = match active.get(local_instance_id) {
        Some(ActiveWork::Provision {
            claim,
            stage: ProvisionStage::ReadyToCommit,
        }) => claim.clone(),
        _ => return Ok(()),
    };
    supervisor.mark_ready(local_instance_id.to_string()).await?;
    if let Err(error) = database
        .complete_provision(&claim, &config.ingress_host, config.ingress_port)
        .await
    {
        if is_provision_superseded(&error) {
            drop_superseded_provision(active, local_instance_id);
            return Ok(());
        }
        if is_provision_deadline(&error) {
            database
                .fail_provision(&claim, "instance_provisioning_deadline_expired")
                .await?;
            active.remove(local_instance_id);
            tracing::warn!(instance_id = %claim.instance_id, "sandbox provision exceeded its deadline; cleanup queued");
            return Ok(());
        }
        return Err(error);
    }
    active.remove(local_instance_id);
    tracing::info!(
        instance_id = %claim.instance_id,
        provider_instance_ref = %format!("smolvm:{}", claim.instance_id),
        ingress_host = %config.ingress_host,
        ingress_port = config.ingress_port,
        "sandbox readiness committed"
    );
    Ok(())
}

async fn commit_cleanup(
    database: &Database,
    supervisor: &SupervisorThread,
    active: &mut HashMap<String, ActiveWork>,
    local_instance_id: &str,
) -> Result<(), DatabaseWorkerError> {
    let claim = match active.get(local_instance_id) {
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
    supervisor
        .clear_binding(local_instance_id.to_string())
        .await?;
    active.remove(local_instance_id);
    tracing::info!(instance_id = %claim.instance_id, "sandbox cleanup committed");
    Ok(())
}

async fn retry_terminal_commits(
    database: &Database,
    config: &DatabaseWorkerConfig,
    supervisor: &SupervisorThread,
    active: &mut HashMap<String, ActiveWork>,
) -> Result<(), DatabaseWorkerError> {
    let provisions: Vec<String> = active
        .iter()
        .filter(|(_, work)| {
            matches!(
                work,
                ActiveWork::Provision {
                    stage: ProvisionStage::ReadyToCommit,
                    ..
                }
            )
        })
        .map(|(id, _)| id.clone())
        .collect();
    for local_instance_id in provisions {
        commit_provision(database, config, supervisor, active, &local_instance_id).await?;
    }
    let cleanups: Vec<String> = active
        .iter()
        .filter(|(_, work)| {
            matches!(
                work,
                ActiveWork::Cleanup {
                    stage: CleanupStage::StoppedToCommit,
                    ..
                }
            )
        })
        .map(|(id, _)| id.clone())
        .collect();
    for local_instance_id in cleanups {
        commit_cleanup(database, supervisor, active, &local_instance_id).await?;
    }
    Ok(())
}

async fn renew_active_work(
    database: &Database,
    active: &mut HashMap<String, ActiveWork>,
) -> Result<(), DatabaseWorkerError> {
    let work: Vec<(String, ActiveWork)> = active
        .iter()
        .map(|(id, work)| (id.clone(), work.clone()))
        .collect();
    for (local_instance_id, work) in work {
        match work {
            ActiveWork::Provision { claim, .. } => match database.renew_provision(&claim).await {
                Err(error) if is_provision_superseded(&error) => {
                    drop_superseded_provision(active, &local_instance_id);
                }
                result => result?,
            },
            ActiveWork::Cleanup { claim, .. } => database.renew_cleanup(&claim).await?,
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
                | "assignment_operation_lease_conflict"
                | "assignment_operation_not_claimed"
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
fn drop_superseded_provision(active: &mut HashMap<String, ActiveWork>, local_instance_id: &str) {
    if matches!(
        active.get(local_instance_id),
        Some(ActiveWork::Provision { .. })
    ) {
        active.remove(local_instance_id);
        tracing::info!(instance_id = %local_instance_id, "the lab ended during its provision; its cleanup removes the sandbox");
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
    fn spawn(
        config: SupervisorConfig,
        bindings: BindingStore,
        local_state_dir: PathBuf,
        shutdown: Arc<AtomicBool>,
    ) -> Result<(Self, mpsc::UnboundedReceiver<SupervisorSignal>), DatabaseWorkerError> {
        let mut supervisor =
            SandboxSupervisor::production_with_config_and_local_state(config, local_state_dir)
                .map_err(|error| DatabaseWorkerError::Supervisor(error.to_string()))?;
        let report = supervisor
            .recover()
            .map_err(|error| DatabaseWorkerError::Supervisor(error.to_string()))?;
        if !report.readopted.is_empty()
            || !report.quarantined.is_empty()
            || !report.confirmed_gone.is_empty()
        {
            tracing::info!(
                readopted = report.readopted.len(),
                quarantined = report.quarantined.len(),
                confirmed_gone = report.confirmed_gone.len(),
                "recovered local sandbox supervisor state"
            );
        }
        let (commands, command_rx) = std_mpsc::channel();
        let (events, event_rx) = mpsc::unbounded_channel();
        thread::Builder::new()
            .name("ainigma-sandbox-supervisor".to_string())
            .spawn(move || {
                supervisor_thread_loop(supervisor, bindings, command_rx, events, shutdown)
            })
            .map_err(|error| DatabaseWorkerError::Supervisor(error.to_string()))?;
        Ok((Self { commands }, event_rx))
    }

    async fn provision(
        &self,
        binding: SandboxBinding,
        spec: SandboxSpec,
    ) -> Result<SupervisorReply, DatabaseWorkerError> {
        self.request(|reply| SupervisorCommand::Provision {
            binding,
            spec,
            reply,
        })
        .await
    }

    async fn cleanup(&self, claim: CleanupClaim) -> Result<SupervisorReply, DatabaseWorkerError> {
        self.request(|reply| SupervisorCommand::Cleanup { claim, reply })
            .await
    }

    async fn record_unlaunched_binding(
        &self,
        binding: SandboxBinding,
    ) -> Result<(), DatabaseWorkerError> {
        self.request(|reply| SupervisorCommand::RecordUnlaunched { binding, reply })
            .await?
            .into_ack()
    }

    async fn mark_ready(&self, local_instance_id: String) -> Result<(), DatabaseWorkerError> {
        self.request(|reply| SupervisorCommand::MarkReady {
            local_instance_id,
            reply,
        })
        .await?
        .into_ack()
    }

    async fn clear_binding(&self, local_instance_id: String) -> Result<(), DatabaseWorkerError> {
        self.request(|reply| SupervisorCommand::ClearBinding {
            local_instance_id,
            reply,
        })
        .await?
        .into_ack()
    }

    async fn pin_challenge_backend(
        &self,
        instance_id: Uuid,
        instance_incarnation: Uuid,
    ) -> Result<PinnedBackend, DatabaseWorkerError> {
        let reply = self
            .request(|reply| SupervisorCommand::PinChallengeBackend {
                instance_id,
                instance_incarnation,
                reply,
            })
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
        binding: SandboxBinding,
        spec: SandboxSpec,
        reply: oneshot::Sender<SupervisorReply>,
    },
    Cleanup {
        claim: CleanupClaim,
        reply: oneshot::Sender<SupervisorReply>,
    },
    RecordUnlaunched {
        binding: SandboxBinding,
        reply: oneshot::Sender<SupervisorReply>,
    },
    MarkReady {
        local_instance_id: String,
        reply: oneshot::Sender<SupervisorReply>,
    },
    ClearBinding {
        local_instance_id: String,
        reply: oneshot::Sender<SupervisorReply>,
    },
    PinChallengeBackend {
        instance_id: Uuid,
        instance_incarnation: Uuid,
        reply: oneshot::Sender<SupervisorReply>,
    },
    UnpinChallengeBackend {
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
    Ready,
    Pending,
    Gone,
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
    /// A ready lab whose sandbox is gone. Sent on every liveness pass until a
    /// cleanup claims it, so a failed report is retried.
    Lost {
        instance_id: Uuid,
        instance_incarnation: Uuid,
    },
}

struct ChallengePin {
    local_instance_id: String,
    cancellation: watch::Sender<bool>,
}

#[derive(Default)]
struct ChallengePins {
    pins: HashMap<Uuid, ChallengePin>,
    draining: HashSet<String>,
    /// Instances whose cleanup handoff has already happened.
    /// The terminal event or durable redelivery owns the rest.
    resumed: HashSet<String>,
}

impl ChallengePins {
    fn cancel_instance(&mut self, local_instance_id: &str) -> usize {
        self.draining.insert(local_instance_id.to_string());
        // A redelivered cleanup supersedes an earlier handoff.
        self.resumed.remove(local_instance_id);
        let mut count = 0;
        for pin in self.pins.values() {
            if pin.local_instance_id == local_instance_id {
                let _ = pin.cancellation.send(true);
                count += 1;
            }
        }
        count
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
        let _ = self
            .commands
            .send(SupervisorCommand::UnpinChallengeBackend {
                pin_id: self.pin_id,
            });
    }
}

fn supervisor_thread_loop(
    mut supervisor: SandboxSupervisor,
    mut bindings: BindingStore,
    commands: std_mpsc::Receiver<SupervisorCommand>,
    events: mpsc::UnboundedSender<SupervisorSignal>,
    shutdown: Arc<AtomicBool>,
) {
    let mut challenge_pins = ChallengePins::default();
    let mut retry_deferred_cleanups_at: Option<Instant> = None;
    let mut observe_liveness_at = Instant::now();
    while pump_supervisor_thread(
        &mut supervisor,
        &mut bindings,
        &mut challenge_pins,
        &mut retry_deferred_cleanups_at,
        &commands,
        &events,
    ) {
        if shutdown.load(Ordering::SeqCst) {
            // A normal restart must preserve detached sandboxes for recovery.
            break;
        }
        if Instant::now() >= observe_liveness_at {
            observe_liveness_at = Instant::now() + LIVENESS_INTERVAL;
            for (instance_id, instance_incarnation) in lost_labs(&mut supervisor, &bindings) {
                let _ = events.send(SupervisorSignal::Lost {
                    instance_id,
                    instance_incarnation,
                });
            }
        }
    }
}

/// The ready labs whose sandbox is confirmed dead, either now or by startup
/// recovery, and that no cleanup has claimed yet.
fn lost_labs(supervisor: &mut SandboxSupervisor, bindings: &BindingStore) -> Vec<(Uuid, Uuid)> {
    supervisor
        .observe_deaths()
        .iter()
        .filter_map(|id| bindings.get(id.as_str()))
        .filter(|binding| matches!(binding.state, BindingState::Ready) && binding.cleanup.is_none())
        .map(|binding| (binding.instance_id, binding.instance_incarnation))
        .collect()
}

/// One supervisor iteration: apply at most one command, resolve the cleanups
/// whose pinned relays have drained, and publish completion events. Returns
/// `false` when the loop must stop (`Shutdown`, or a disconnected channel).
fn pump_supervisor_thread(
    supervisor: &mut SandboxSupervisor,
    bindings: &mut BindingStore,
    challenge_pins: &mut ChallengePins,
    retry_deferred_cleanups_at: &mut Option<Instant>,
    commands: &std_mpsc::Receiver<SupervisorCommand>,
    events: &mpsc::UnboundedSender<SupervisorSignal>,
) -> bool {
    let mut running = true;
    match commands.recv_timeout(Duration::from_millis(100)) {
        Ok(command) => {
            running = handle_supervisor_command(supervisor, bindings, challenge_pins, command);
        }
        Err(std_mpsc::RecvTimeoutError::Timeout) => {}
        Err(std_mpsc::RecvTimeoutError::Disconnected) => return false,
    }
    // A cleanup deferred behind pinned relays resumes as soon as the last
    // relay of that instance has dropped (the unpin command above, or a
    // timeout when it arrived earlier). A resume that cannot proceed yet is
    // retried on a bounded interval.
    let ready_to_resume = match *retry_deferred_cleanups_at {
        Some(retry_at) => Instant::now() >= retry_at,
        None => true,
    };
    if ready_to_resume {
        let retry_pending = resume_deferred_cleanups(supervisor, bindings, challenge_pins, events);
        *retry_deferred_cleanups_at =
            retry_pending.then(|| Instant::now() + DEFERRED_CLEANUP_RETRY_INTERVAL);
    }
    for event in supervisor.poll_completions() {
        let _ = events.send(SupervisorSignal::Event(event));
    }
    running
}

fn handle_supervisor_command(
    supervisor: &mut SandboxSupervisor,
    bindings: &mut BindingStore,
    challenge_pins: &mut ChallengePins,
    command: SupervisorCommand,
) -> bool {
    match command {
        SupervisorCommand::Provision {
            binding,
            spec,
            reply,
        } => {
            let response = provision_on_supervisor(supervisor, bindings, binding, spec);
            let _ = reply.send(response);
            true
        }
        SupervisorCommand::Cleanup { claim, reply } => {
            let local_instance_id = claim.local_instance_id();
            let response = match bindings.get(&local_instance_id) {
                Some(binding)
                    if binding.instance_id == claim.instance_id
                        && binding.instance_incarnation == claim.instance_incarnation =>
                {
                    if challenge_pins.cancel_instance(&local_instance_id) > 0 {
                        match bindings.set_cleanup(&local_instance_id, &claim) {
                            Ok(()) => SupervisorReply::Pending,
                            Err(error) => SupervisorReply::Transient(error.to_string()),
                        }
                    } else {
                        let response = cleanup_on_supervisor(supervisor, bindings, claim);
                        // The claim was handed over directly: no resume is owed.
                        // Only a transient refusal leaves it to the resume pass
                        // or to durable redelivery.
                        if matches!(response, SupervisorReply::Pending | SupervisorReply::Gone) {
                            challenge_pins.resumed.insert(local_instance_id);
                            response
                        } else if supervisor
                            .info(&local_instance_id.into())
                            .is_some_and(|info| info.record.state == SandboxState::Starting)
                        {
                            // A booting sandbox cannot stop yet, but its claim is stored:
                            // the resume pass stops it once the start resolves.
                            SupervisorReply::Pending
                        } else {
                            response
                        }
                    }
                }
                _ => SupervisorReply::Transient(
                    "cleanup targets a different local incarnation".to_string(),
                ),
            };
            let _ = reply.send(response);
            true
        }
        SupervisorCommand::RecordUnlaunched { binding, reply } => {
            let response = match bindings.upsert_provision(binding) {
                Ok(()) => SupervisorReply::Ack,
                Err(error) => SupervisorReply::Transient(error.to_string()),
            };
            let _ = reply.send(response);
            true
        }
        SupervisorCommand::MarkReady {
            local_instance_id,
            reply,
        } => {
            let instance_id = crate::InstanceId::from(local_instance_id.clone());
            let local_host_port = supervisor
                .info(&instance_id)
                .and_then(|info| info.record.host_port());
            let response = match bindings.mark_ready(&local_instance_id, local_host_port) {
                Ok(()) => SupervisorReply::Ack,
                Err(error) => SupervisorReply::Transient(error.to_string()),
            };
            let _ = reply.send(response);
            true
        }
        SupervisorCommand::ClearBinding {
            local_instance_id,
            reply,
        } => {
            challenge_pins.draining.remove(&local_instance_id);
            challenge_pins.resumed.remove(&local_instance_id);
            let response = match bindings.remove(&local_instance_id) {
                Ok(()) => SupervisorReply::Ack,
                Err(error) => SupervisorReply::Transient(error.to_string()),
            };
            let _ = reply.send(response);
            true
        }
        SupervisorCommand::PinChallengeBackend {
            instance_id,
            instance_incarnation,
            reply,
        } => {
            let local_instance_id = format!("sandbox-{}", instance_id.simple());
            let response = if challenge_pins.draining.contains(&local_instance_id) {
                SupervisorReply::Transient("local sandbox is draining".to_string())
            } else {
                let binding = bindings.get(&local_instance_id);
                let info = supervisor.info(&local_instance_id.clone().into());
                match (binding, info) {
                    (Some(binding), Some(info))
                        if binding.instance_id == instance_id
                            && binding.instance_incarnation == instance_incarnation
                            && matches!(binding.state, BindingState::Ready)
                            && info.alive
                            && matches!(info.record.state, SandboxState::Running) =>
                    {
                        match binding.local_host_port {
                            Some(local_host_port) => {
                                let pin_id = Uuid::new_v4();
                                let (cancellation, receiver) = watch::channel(false);
                                challenge_pins.pins.insert(
                                    pin_id,
                                    ChallengePin {
                                        local_instance_id,
                                        cancellation,
                                    },
                                );
                                SupervisorReply::Pinned {
                                    pin_id,
                                    local_host_port,
                                    cancellation: receiver,
                                }
                            }
                            None => SupervisorReply::Transient(
                                "ready local sandbox has no loopback service".to_string(),
                            ),
                        }
                    }
                    _ => SupervisorReply::Transient(
                        "authorized sandbox incarnation is not locally ready".to_string(),
                    ),
                }
            };
            let _ = reply.send(response);
            true
        }
        SupervisorCommand::UnpinChallengeBackend { pin_id } => {
            challenge_pins.pins.remove(&pin_id);
            true
        }
        SupervisorCommand::StopAll { reply } => {
            challenge_pins.cancel_all();
            supervisor.shutdown_all();
            let deadline = std::time::Instant::now() + Duration::from_secs(30);
            while std::time::Instant::now() < deadline {
                supervisor.poll_completions();
                if supervisor.list().iter().all(|record| {
                    !matches!(
                        record.state,
                        SandboxState::Running | SandboxState::Died | SandboxState::Stopping
                    )
                }) {
                    break;
                }
                thread::sleep(Duration::from_millis(100));
            }
            let _ = reply.send(SupervisorReply::Ack);
            true
        }
        SupervisorCommand::Shutdown { reply } => {
            challenge_pins.cancel_all();
            let _ = reply.send(SupervisorReply::Ack);
            false
        }
    }
}

// The host port is assigned by the local supervisor after admission. It is
// runtime state, so a redelivered claim must not treat it as a spec change.
fn same_immutable_spec(existing: &SandboxSpec, requested: &SandboxSpec) -> bool {
    let mut existing = existing.clone();
    let mut requested = requested.clone();
    if let Some(service) = existing.service.as_mut() {
        service.host_port = None;
    }
    if let Some(service) = requested.service.as_mut() {
        service.host_port = None;
    }
    existing == requested
}

fn provision_on_supervisor(
    supervisor: &mut SandboxSupervisor,
    bindings: &mut BindingStore,
    binding: SandboxBinding,
    spec: SandboxSpec,
) -> SupervisorReply {
    let local_instance_id = binding.local_instance_id.clone();
    let existing = supervisor.info(&spec.instance_id);
    if existing
        .as_ref()
        .is_some_and(|info| !same_immutable_spec(&info.record.spec, &spec))
    {
        return SupervisorReply::Terminal(
            "existing local sandbox has a different immutable specification".to_string(),
        );
    }
    if let Err(error) = bindings.upsert_provision(binding) {
        return SupervisorReply::Transient(error.to_string());
    }
    match existing.as_ref().map(|info| info.record.state) {
        Some(SandboxState::Running) if existing.is_some_and(|info| info.alive) => {
            if let Err(error) = bindings.set_launch_intent(&local_instance_id, true) {
                return SupervisorReply::Transient(error.to_string());
            }
            SupervisorReply::Ready
        }
        Some(SandboxState::Starting) => SupervisorReply::Pending,
        Some(SandboxState::Stopping) => {
            SupervisorReply::Transient("a local sandbox stop is already in flight".to_string())
        }
        Some(SandboxState::Stopped | SandboxState::Failed | SandboxState::Died) => {
            if let Err(error) = bindings.set_launch_intent(&local_instance_id, true) {
                return SupervisorReply::Transient(error.to_string());
            }
            match supervisor.restart(&spec.instance_id) {
                Ok(_) => SupervisorReply::Pending,
                Err(error) => SupervisorReply::Transient(error.to_string()),
            }
        }
        None => {
            if let Err(error) = bindings.set_launch_intent(&local_instance_id, true) {
                return SupervisorReply::Transient(error.to_string());
            }
            match supervisor.start(spec) {
                Ok(info) if info.record.state == SandboxState::Running && info.alive => {
                    SupervisorReply::Ready
                }
                Ok(_) => SupervisorReply::Pending,
                Err(crate::WorkerError::InvalidSpec(detail)) => {
                    let _ = bindings.set_launch_intent(&local_instance_id, false);
                    SupervisorReply::Terminal(format!("invalid sandbox specification: {detail}"))
                }
                Err(error) => {
                    let _ = bindings.set_launch_intent(&local_instance_id, false);
                    SupervisorReply::Transient(error.to_string())
                }
            }
        }
        Some(SandboxState::Running) => {
            SupervisorReply::Transient("local sandbox liveness could not be confirmed".to_string())
        }
    }
}

fn cleanup_on_supervisor(
    supervisor: &mut SandboxSupervisor,
    bindings: &mut BindingStore,
    claim: CleanupClaim,
) -> SupervisorReply {
    let local_instance_id = claim.local_instance_id();
    let Some(binding) = bindings.get(&local_instance_id).cloned() else {
        // A missing DB binding is not proof that a sandbox disappeared.  Do not
        // complete cleanup and risk leaking a real microVM after manifest loss.
        return SupervisorReply::Transient("local DB binding is missing".to_string());
    };
    if binding.instance_id != claim.instance_id
        || binding.instance_incarnation != claim.instance_incarnation
    {
        return SupervisorReply::Transient(
            "cleanup targets a different local incarnation".to_string(),
        );
    }
    if let Err(error) = bindings.set_cleanup(&local_instance_id, &claim) {
        return SupervisorReply::Transient(error.to_string());
    }
    let info = supervisor.info(&local_instance_id.clone().into());
    if let Some(info) = &info {
        tracing::debug!(
            instance_id = %local_instance_id,
            state = ?info.record.state,
            alive = info.alive,
            "resolving local sandbox for cleanup"
        );
    }
    let image_cleanup_pending = info.as_ref().is_some_and(|info| {
        matches!(info.record.spec.image, ImageRef::Oci(_))
            && info.record.cleanup != crate::CleanupState::Removed
    });
    match info.map(|info| info.record.state) {
        Some(SandboxState::Running | SandboxState::Died) => {
            match supervisor.destroy(&local_instance_id.clone().into()) {
                Ok(()) => SupervisorReply::Pending,
                Err(error) => SupervisorReply::Transient(error.to_string()),
            }
        }
        Some(SandboxState::Starting | SandboxState::Stopping) => {
            SupervisorReply::Transient("a local sandbox operation is already in flight".to_string())
        }
        Some(SandboxState::Stopped | SandboxState::Failed) if image_cleanup_pending => {
            match supervisor.destroy(&local_instance_id.clone().into()) {
                Ok(()) => SupervisorReply::Pending,
                Err(error) => SupervisorReply::Transient(error.to_string()),
            }
        }
        Some(SandboxState::Stopped | SandboxState::Failed) => SupervisorReply::Gone,
        None if !binding.launch_intent => SupervisorReply::Gone,
        None => SupervisorReply::Transient(
            "local sandbox record is absent after a launch intent; refusing unsafe cleanup completion"
                .to_string(),
        ),
    }
}

/// The deferred cleanups whose pinned challenge relays have drained and whose
/// stop has not yet been handed to the supervisor.
fn resumable_deferred_cleanups(
    challenge_pins: &ChallengePins,
    bindings: &BindingStore,
) -> Vec<CleanupClaim> {
    let mut claims = Vec::new();
    for local_instance_id in &challenge_pins.draining {
        if challenge_pins.resumed.contains(local_instance_id)
            || challenge_pins
                .pins
                .values()
                .any(|pin| &pin.local_instance_id == local_instance_id)
        {
            continue;
        }
        let Some(binding) = bindings.get(local_instance_id) else {
            continue;
        };
        let Some(stored) = binding.cleanup.as_ref() else {
            continue;
        };
        claims.push(CleanupClaim {
            control_operation_id: stored.control_operation_id,
            instance_id: binding.instance_id,
            instance_incarnation: binding.instance_incarnation,
            lease_token: stored.lease_token,
        });
    }
    claims
}

/// Resume a cleanup whose stop was deferred behind pinned challenge relays.
///
/// A cleanup that arrives while relays are pinned cancels them and defers the
/// stop (`SupervisorReply::Pending`) so each relay closes cleanly before the
/// loopback service disappears; one that arrives while its sandbox is still
/// starting is deferred the same way.  Nothing else re-issues that stop: the durable
/// claim stays renewed, so its PGMQ delivery never retries.  The handoff
/// therefore happens here, once the last relay has dropped.  What follows is
/// the ordinary path: a real stop's terminal event (or durable redelivery, if
/// the stop fails) owns the outcome, exactly as if the cleanup had been
/// accepted directly.
///
/// Returns whether a deferred cleanup is still waiting to resume (the caller
/// bounds how often it is retried).
fn resume_deferred_cleanups(
    supervisor: &mut SandboxSupervisor,
    bindings: &mut BindingStore,
    challenge_pins: &mut ChallengePins,
    events: &mpsc::UnboundedSender<SupervisorSignal>,
) -> bool {
    let mut retry_pending = false;
    for claim in resumable_deferred_cleanups(challenge_pins, bindings) {
        let local_instance_id = claim.local_instance_id();
        match cleanup_on_supervisor(supervisor, bindings, claim) {
            SupervisorReply::Pending => {
                tracing::debug!(
                    instance_id = %local_instance_id,
                    "resumed a deferred sandbox cleanup after the challenge relays drained"
                );
                challenge_pins.resumed.insert(local_instance_id);
            }
            SupervisorReply::Gone => {
                // The local sandbox is already gone, so no stop event will
                // arrive.  The database worker is parked in `Stopping` waiting
                // for a terminal event, so emit the destroy it would have
                // observed from the stop that is no longer needed.
                challenge_pins.resumed.insert(local_instance_id.clone());
                let _ = events.send(SupervisorSignal::Event(SandboxEvent::Destroyed {
                    instance_id: crate::InstanceId::from(local_instance_id),
                    reason: StopReason::Destroyed,
                }));
            }
            SupervisorReply::Transient(reason) => {
                retry_pending = true;
                tracing::debug!(
                    instance_id = %local_instance_id,
                    %reason,
                    "deferred sandbox cleanup cannot resume yet"
                );
            }
            other => {
                tracing::warn!(
                    instance_id = %local_instance_id,
                    reply = ?other,
                    "unexpected deferred cleanup reply"
                );
                challenge_pins.resumed.insert(local_instance_id);
            }
        }
    }
    retry_pending
}

// -------------------------------------------------------------------------
// Local DB binding store and local process lock
// -------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
struct SandboxBinding {
    local_instance_id: String,
    instance_id: Uuid,
    instance_incarnation: Uuid,
    assignment_id: Uuid,
    provision_operation_id: Uuid,
    provision_lease_token: Uuid,
    expires_at: String,
    #[serde(default)]
    state: BindingState,
    /// The worker-private loopback forward. It is deliberately local-only:
    /// database completion returns the public ingress descriptor instead.
    #[serde(default)]
    local_host_port: Option<u16>,
    #[serde(default)]
    launch_intent: bool,
    #[serde(default)]
    cleanup: Option<StoredCleanupBinding>,
}

impl SandboxBinding {
    fn from_provision(claim: &ProvisionClaim) -> Self {
        Self {
            local_instance_id: claim.local_instance_id(),
            instance_id: claim.instance_id,
            instance_incarnation: claim.instance_incarnation,
            assignment_id: claim.assignment_id,
            provision_operation_id: claim.operation_id,
            provision_lease_token: claim.lease_token,
            expires_at: claim.expires_at.clone(),
            state: BindingState::Provisioning,
            local_host_port: None,
            launch_intent: false,
            cleanup: None,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum BindingState {
    #[default]
    Provisioning,
    Ready,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct StoredCleanupBinding {
    control_operation_id: Uuid,
    lease_token: Uuid,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct BindingFile {
    #[serde(default = "binding_file_version")]
    version: u32,
    #[serde(default)]
    bindings: BTreeMap<String, SandboxBinding>,
}

fn binding_file_version() -> u32 {
    1
}

struct BindingStore {
    path: PathBuf,
    file: BindingFile,
}

impl BindingStore {
    fn load(path: PathBuf) -> Result<Self, DatabaseWorkerError> {
        let file = match fs::read_to_string(&path) {
            Ok(content) => serde_json::from_str(&content).map_err(|error| {
                DatabaseWorkerError::LocalState(format!(
                    "DB binding file {} is corrupt: {error}",
                    path.display()
                ))
            })?,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => BindingFile {
                version: binding_file_version(),
                bindings: BTreeMap::new(),
            },
            Err(error) => {
                return Err(DatabaseWorkerError::LocalState(format!(
                    "cannot read DB binding file {}: {error}",
                    path.display()
                )));
            }
        };
        if file.version != binding_file_version() {
            return Err(DatabaseWorkerError::LocalState(format!(
                "unsupported DB binding file version {}",
                file.version
            )));
        }
        Ok(Self { path, file })
    }

    fn get(&self, local_instance_id: &str) -> Option<&SandboxBinding> {
        self.file.bindings.get(local_instance_id)
    }

    fn upsert_provision(&mut self, mut binding: SandboxBinding) -> Result<(), DatabaseWorkerError> {
        if let Some(previous) = self.file.bindings.get(&binding.local_instance_id) {
            binding.launch_intent = previous.launch_intent;
        }
        self.file
            .bindings
            .insert(binding.local_instance_id.clone(), binding);
        self.save()
    }

    fn set_launch_intent(
        &mut self,
        local_instance_id: &str,
        launch_intent: bool,
    ) -> Result<(), DatabaseWorkerError> {
        let binding = self
            .file
            .bindings
            .get_mut(local_instance_id)
            .ok_or_else(|| {
                DatabaseWorkerError::LocalState("DB binding vanished before launch".to_string())
            })?;
        binding.launch_intent = launch_intent;
        self.save()
    }

    fn mark_ready(
        &mut self,
        local_instance_id: &str,
        local_host_port: Option<u16>,
    ) -> Result<(), DatabaseWorkerError> {
        let binding = self
            .file
            .bindings
            .get_mut(local_instance_id)
            .ok_or_else(|| {
                DatabaseWorkerError::LocalState("DB binding vanished before readiness".to_string())
            })?;
        binding.state = BindingState::Ready;
        binding.local_host_port = local_host_port;
        self.save()
    }

    fn set_cleanup(
        &mut self,
        local_instance_id: &str,
        claim: &CleanupClaim,
    ) -> Result<(), DatabaseWorkerError> {
        let stored = StoredCleanupBinding {
            control_operation_id: claim.control_operation_id,
            lease_token: claim.lease_token,
        };
        let binding = self
            .file
            .bindings
            .get_mut(local_instance_id)
            .ok_or_else(|| {
                DatabaseWorkerError::LocalState("DB binding vanished before cleanup".to_string())
            })?;
        if binding.cleanup.as_ref() == Some(&stored) {
            // The deferred-cleaning pass re-issues the same claim until the
            // stop is handed off; an unchanged record needs no rewrite.
            return Ok(());
        }
        binding.cleanup = Some(stored);
        self.save()
    }

    fn remove(&mut self, local_instance_id: &str) -> Result<(), DatabaseWorkerError> {
        self.file.bindings.remove(local_instance_id);
        self.save()
    }

    fn save(&self) -> Result<(), DatabaseWorkerError> {
        let parent = self.path.parent().ok_or_else(|| {
            DatabaseWorkerError::LocalState("DB binding file has no parent directory".to_string())
        })?;
        fs::create_dir_all(parent).map_err(|error| {
            DatabaseWorkerError::LocalState(format!(
                "cannot create DB binding directory {}: {error}",
                parent.display()
            ))
        })?;
        let encoded = serde_json::to_vec_pretty(&self.file).map_err(|error| {
            DatabaseWorkerError::LocalState(format!("cannot encode DB bindings: {error}"))
        })?;
        let temporary = self.path.with_extension("json.tmp");
        let mut file = File::create(&temporary).map_err(|error| {
            DatabaseWorkerError::LocalState(format!("cannot create DB binding temp file: {error}"))
        })?;
        file.write_all(&encoded).map_err(|error| {
            DatabaseWorkerError::LocalState(format!("cannot write DB binding temp file: {error}"))
        })?;
        file.sync_all().map_err(|error| {
            DatabaseWorkerError::LocalState(format!("cannot sync DB binding temp file: {error}"))
        })?;
        fs::rename(&temporary, &self.path).map_err(|error| {
            DatabaseWorkerError::LocalState(format!("cannot replace DB binding file: {error}"))
        })?;
        if let Ok(directory) = File::open(parent) {
            let _ = directory.sync_all();
        }
        Ok(())
    }
}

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
                "another sandbox worker already owns local state ({})",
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
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicU64, Ordering as AtomicOrdering};

    use crate::{
        CapacityBudget, ManifestStore, PORT_RANGE_SIZE, PORT_RANGE_START, SandboxBackend,
        SandboxInstance, SandboxRecord, StopGuardStore, StopPolicy,
    };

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

    #[test]
    fn allocated_host_port_does_not_change_the_claim_spec() {
        let requested = SandboxSpec {
            instance_id: crate::InstanceId::from("sandbox-retry"),
            assignment_id: AssignmentId::new("assignment-retry"),
            runtime: SandboxRuntime::Podman,
            isolation: IsolationProfile::SetuidExercise,
            image: ImageRef::Local(format!("sha256:{}", "a".repeat(64))),
            resources: ResourceSpec::default(),
            service: Some(ServiceSpec {
                guest_port: 1337,
                host_port: None,
            }),
            lifetime: Duration::from_secs(60),
            warn_ahead: Duration::ZERO,
        };
        let mut saved = requested.clone();
        saved.service.as_mut().unwrap().host_port = Some(40000);
        assert!(same_immutable_spec(&saved, &requested));
        saved.service.as_mut().unwrap().guest_port = 1338;
        assert!(!same_immutable_spec(&saved, &requested));
    }

    #[test]
    fn committed_oci_input_needs_no_local_artifact_directory() {
        let input = WorkInput {
            image_ref: "registry.example:5000/course/task:latest".into(),
            image_digest: "a".repeat(64),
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
        };
        assert!(artifact_image(&input, None).is_err());
    }

    #[test]
    fn only_a_digest_checked_file_uri_under_the_artifact_root_is_accepted() {
        let root = fs::canonicalize(temporary_dir("artifact")).expect("canonical artifact root");
        let artifact = root.join("echo.tar");
        fs::write(&artifact, b"test artifact").expect("artifact");
        let input = WorkInput {
            image_ref: format!("file://{}", artifact.display()),
            image_digest: sha256_file(&artifact).expect("digest"),
        };
        assert!(matches!(
            artifact_image(&input, Some(&root)),
            Ok(ImageRef::Tar(path)) if path == artifact
        ));

        let wrong_digest = WorkInput {
            image_digest: "0".repeat(64),
            ..input
        };
        assert!(artifact_image(&wrong_digest, Some(&root)).is_err());
        assert!(artifact_image(&wrong_digest, None).is_err());
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn binding_is_durable_before_a_launch_intent_and_survives_reload() {
        let root = temporary_dir("binding");
        let path = root.join("bindings.json");
        let claim = ProvisionClaim {
            operation_id: Uuid::new_v4(),
            instance_id: Uuid::new_v4(),
            instance_incarnation: Uuid::new_v4(),
            lease_token: Uuid::new_v4(),
            assignment_id: Uuid::new_v4(),
            expires_at: "2099-01-01T00:00:00Z".to_string(),
        };
        let local_id = claim.local_instance_id();
        let mut store = BindingStore::load(path.clone()).expect("load");
        store
            .upsert_provision(SandboxBinding::from_provision(&claim))
            .expect("persist binding");
        store
            .set_launch_intent(&local_id, true)
            .expect("persist intent");
        drop(store);
        let store = BindingStore::load(path).expect("reload");
        assert!(store.get(&local_id).expect("binding").launch_intent);
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn public_descriptor_never_uses_the_worker_loopback_port() {
        let root = temporary_dir("descriptor");
        let config = DatabaseWorkerConfig::for_test(root.clone(), root.join("bindings.json"));
        assert_eq!(config.ingress_host, "tasks.test");
        assert_eq!(config.ingress_port, DEFAULT_INGRESS_PORT);
        assert_ne!(config.ingress_port, 40_000);
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn unconfirmed_cleanup_releases_its_active_lease_for_durable_redelivery() {
        let claim = CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id: Uuid::new_v4(),
            instance_incarnation: Uuid::new_v4(),
            lease_token: Uuid::new_v4(),
        };
        let local_instance_id = claim.local_instance_id();
        let mut active = HashMap::new();
        active.insert(
            local_instance_id.clone(),
            ActiveWork::Cleanup {
                claim,
                stage: CleanupStage::Stopping,
            },
        );

        assert!(release_cleanup_for_redelivery(
            &mut active,
            &local_instance_id
        ));
        assert!(active.is_empty(), "the failed cleanup is no longer renewed");
        assert!(
            !release_cleanup_for_redelivery(&mut active, &local_instance_id),
            "a duplicate failure cannot remove unrelated work"
        );
    }

    fn deferred_cleanup_store(
        label: &str,
    ) -> (PathBuf, BindingStore, ProvisionClaim, CleanupClaim) {
        let root = temporary_dir(label);
        let mut store = BindingStore::load(root.join("bindings.json")).expect("load");
        let provision = ProvisionClaim {
            operation_id: Uuid::new_v4(),
            instance_id: Uuid::new_v4(),
            instance_incarnation: Uuid::new_v4(),
            lease_token: Uuid::new_v4(),
            assignment_id: Uuid::new_v4(),
            expires_at: "2099-01-01T00:00:00Z".to_string(),
        };
        store
            .upsert_provision(SandboxBinding::from_provision(&provision))
            .expect("persist binding");
        let claim = CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id: provision.instance_id,
            instance_incarnation: provision.instance_incarnation,
            lease_token: Uuid::new_v4(),
        };
        store
            .set_cleanup(&provision.local_instance_id(), &claim)
            .expect("persist deferred cleanup");
        (root, store, provision, claim)
    }

    fn pin_relay(pins: &mut ChallengePins, local_instance_id: &str) {
        let (cancellation, _receiver) = watch::channel(false);
        pins.pins.insert(
            Uuid::new_v4(),
            ChallengePin {
                local_instance_id: local_instance_id.to_string(),
                cancellation,
            },
        );
    }

    #[test]
    fn a_directly_accepted_cleanup_is_not_resumed_again() {
        let dir = temporary_dir("resume-direct");
        let instance_id = Uuid::new_v4();
        let instance_incarnation = Uuid::new_v4();
        let local_instance_id = format!("sandbox-{}", instance_id.simple());
        let claim = CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id,
            instance_incarnation,
            lease_token: Uuid::new_v4(),
        };
        let (backend, state) = resume_backend();
        state
            .lock()
            .unwrap()
            .running
            .insert(local_instance_id.clone(), true);
        let mut supervisor = resume_supervisor(
            Arc::clone(&backend),
            &dir,
            vec![SandboxRecord::new_running(
                resume_spec(&local_instance_id),
                1,
            )],
        );
        let mut bindings = resume_binding(&dir, &claim, true);
        let mut pins = ChallengePins::default();

        // No relay is pinned, so the stop is issued in the command itself.
        let (reply, mut reply_rx) = oneshot::channel();
        assert!(handle_supervisor_command(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            SupervisorCommand::Cleanup {
                claim: claim.clone(),
                reply,
            },
        ));
        assert!(matches!(
            reply_rx.try_recv().expect("cleanup reply"),
            SupervisorReply::Pending
        ));
        assert!(
            pins.resumed.contains(&local_instance_id),
            "the direct handoff is recorded"
        );
        assert!(
            resumable_deferred_cleanups(&pins, &bindings).is_empty(),
            "an accepted cleanup is not handed over twice"
        );
        wait_for_state(&mut supervisor, &local_instance_id, SandboxState::Stopped);
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn a_cleanup_of_a_starting_sandbox_is_deferred_to_the_resume_pass() {
        let dir = temporary_dir("resume-transient");
        let instance_id = Uuid::new_v4();
        let instance_incarnation = Uuid::new_v4();
        let local_instance_id = format!("sandbox-{}", instance_id.simple());
        let claim = CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id,
            instance_incarnation,
            lease_token: Uuid::new_v4(),
        };
        let (backend, _state) = resume_backend();
        // An in-flight local start cannot stop yet, so the cleanup waits.
        let mut record = SandboxRecord::new_running(resume_spec(&local_instance_id), 1);
        record.state = SandboxState::Starting;
        let mut supervisor = resume_supervisor(Arc::clone(&backend), &dir, vec![record]);
        let mut bindings = resume_binding(&dir, &claim, true);
        let mut pins = ChallengePins::default();

        let (reply, mut reply_rx) = oneshot::channel();
        assert!(handle_supervisor_command(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            SupervisorCommand::Cleanup {
                claim: claim.clone(),
                reply,
            },
        ));
        assert!(matches!(
            reply_rx.try_recv().expect("cleanup reply"),
            SupervisorReply::Pending
        ));
        assert!(
            !pins.resumed.contains(&local_instance_id),
            "a deferral is not a handoff"
        );
        assert_eq!(
            resumable_deferred_cleanups(&pins, &bindings).len(),
            1,
            "the resume pass owns the refused claim"
        );
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn a_superseded_provision_drops_only_provision_work() {
        let (root, _store, provision, claim) = deferred_cleanup_store("superseded-provision");
        let local_instance_id = provision.local_instance_id();
        let mut active = HashMap::from([(
            local_instance_id.clone(),
            ActiveWork::Cleanup {
                claim,
                stage: CleanupStage::Stopping,
            },
        )]);
        drop_superseded_provision(&mut active, &local_instance_id);
        assert!(
            active.contains_key(&local_instance_id),
            "a cleanup that took the lab over keeps running"
        );
        active.insert(
            local_instance_id.clone(),
            ActiveWork::Provision {
                claim: provision,
                stage: ProvisionStage::Starting,
            },
        );
        drop_superseded_provision(&mut active, &local_instance_id);
        assert!(active.is_empty(), "the superseded provision is dropped");
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn storing_the_same_cleanup_claim_twice_is_idempotent() {
        let (root, mut store, provision, claim) = deferred_cleanup_store("cleanup-idempotent");
        let local_instance_id = provision.local_instance_id();

        store
            .set_cleanup(&local_instance_id, &claim)
            .expect("repeat the stored cleanup");
        assert_eq!(
            store.get(&local_instance_id).unwrap().cleanup,
            Some(StoredCleanupBinding {
                control_operation_id: claim.control_operation_id,
                lease_token: claim.lease_token,
            })
        );

        let successor = CleanupClaim {
            lease_token: Uuid::new_v4(),
            ..claim
        };
        store
            .set_cleanup(&local_instance_id, &successor)
            .expect("replace the stored cleanup");
        assert_eq!(
            store.get(&local_instance_id).unwrap().cleanup,
            Some(StoredCleanupBinding {
                control_operation_id: successor.control_operation_id,
                lease_token: successor.lease_token,
            })
        );
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn a_deferred_cleanup_resumes_once_its_relays_drain() {
        let (root, store, provision, claim) = deferred_cleanup_store("resume-cleanup");
        let local_instance_id = provision.local_instance_id();
        let mut pins = ChallengePins::default();

        assert_eq!(pins.cancel_instance(&local_instance_id), 0);
        pin_relay(&mut pins, &local_instance_id);
        assert!(
            resumable_deferred_cleanups(&pins, &store).is_empty(),
            "a live pinned relay keeps the stop deferred"
        );

        pins.pins.clear();
        let resumable = resumable_deferred_cleanups(&pins, &store);
        assert_eq!(resumable.len(), 1, "the drained cleanup resumes");
        assert_eq!(
            resumable[0].control_operation_id,
            claim.control_operation_id
        );
        assert_eq!(resumable[0].instance_id, claim.instance_id);
        assert_eq!(
            resumable[0].instance_incarnation,
            claim.instance_incarnation
        );
        assert_eq!(resumable[0].lease_token, claim.lease_token);
        assert_eq!(resumable[0].local_instance_id(), local_instance_id);

        // The handoff happens once per claim; a redelivery starts a new one.
        pins.resumed.insert(local_instance_id.clone());
        assert!(resumable_deferred_cleanups(&pins, &store).is_empty());
        pins.cancel_instance(&local_instance_id);
        assert_eq!(resumable_deferred_cleanups(&pins, &store).len(), 1);
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn a_cleanup_without_a_stored_claim_never_resumes() {
        let root = temporary_dir("resume-none");
        let mut store = BindingStore::load(root.join("bindings.json")).expect("load");
        let provision = ProvisionClaim {
            operation_id: Uuid::new_v4(),
            instance_id: Uuid::new_v4(),
            instance_incarnation: Uuid::new_v4(),
            lease_token: Uuid::new_v4(),
            assignment_id: Uuid::new_v4(),
            expires_at: "2099-01-01T00:00:00Z".to_string(),
        };
        store
            .upsert_provision(SandboxBinding::from_provision(&provision))
            .expect("persist binding");
        let mut pins = ChallengePins::default();
        pins.cancel_instance(&provision.local_instance_id());
        assert!(resumable_deferred_cleanups(&pins, &store).is_empty());
        fs::remove_dir_all(root).ok();
    }

    /// The minimal backend the resume path needs: one observable sandbox whose
    /// stop the test can assert.
    struct ResumeFakeBackend {
        state: Arc<Mutex<ResumeState>>,
    }

    #[derive(Default)]
    struct ResumeState {
        running: HashMap<String, bool>,
        calls: Vec<String>,
        /// Backend liveness observations (`SandboxSupervisor::info`).
        probes: usize,
    }

    struct ResumeFakeInstance {
        local_instance_id: String,
        state: Arc<Mutex<ResumeState>>,
    }

    fn resume_backend() -> (Arc<ResumeFakeBackend>, Arc<Mutex<ResumeState>>) {
        let state = Arc::new(Mutex::new(ResumeState::default()));
        (
            Arc::new(ResumeFakeBackend {
                state: Arc::clone(&state),
            }),
            state,
        )
    }

    impl ResumeFakeInstance {
        fn record(&self, call: &str) {
            self.state
                .lock()
                .unwrap()
                .calls
                .push(format!("{call}:{}", self.local_instance_id));
        }

        fn set_running(&self, running: bool) {
            self.state
                .lock()
                .unwrap()
                .running
                .insert(self.local_instance_id.clone(), running);
        }
    }

    impl SandboxBackend for ResumeFakeBackend {
        fn runtime(&self) -> SandboxRuntime {
            SandboxRuntime::default()
        }

        fn attach(&self, spec: &SandboxSpec) -> crate::Result<Box<dyn SandboxInstance>> {
            let local_instance_id = spec.instance_id.as_str().to_string();
            self.state
                .lock()
                .unwrap()
                .running
                .entry(local_instance_id.clone())
                .or_insert(true);
            Ok(Box::new(ResumeFakeInstance {
                local_instance_id,
                state: Arc::clone(&self.state),
            }))
        }

        fn enumerate_running(&self) -> crate::Result<Vec<crate::InstanceId>> {
            let state = self.state.lock().unwrap();
            let mut names: Vec<crate::InstanceId> = state
                .running
                .iter()
                .filter(|(_, running)| **running)
                .map(|(name, _)| crate::InstanceId::from(name.clone()))
                .collect();
            names.sort();
            Ok(names)
        }

        fn process_alive(&self, instance_id: &crate::InstanceId) -> Option<bool> {
            let mut state = self.state.lock().unwrap();
            state.probes += 1;
            state.running.get(instance_id.as_str()).copied()
        }
    }

    impl SandboxInstance for ResumeFakeInstance {
        fn try_connect_existing(&self) -> bool {
            self.state
                .lock()
                .unwrap()
                .running
                .get(&self.local_instance_id)
                .copied()
                .unwrap_or(false)
        }

        fn validate_reuse(&self, _spec: &SandboxSpec) -> crate::Result<()> {
            Ok(())
        }

        fn provision(
            &self,
            _spec: &SandboxSpec,
            _on_boot: Option<Box<dyn FnOnce(Option<u32>) + Send>>,
        ) -> crate::Result<()> {
            self.set_running(true);
            Ok(())
        }

        fn reconnect(&self, _spec: &SandboxSpec) -> crate::Result<()> {
            Ok(())
        }

        fn stop(&self) -> crate::Result<()> {
            self.record("stop");
            self.set_running(false);
            Ok(())
        }

        fn cleanup_storage(&self) -> crate::Result<()> {
            self.record("cleanup_storage");
            Ok(())
        }
    }

    fn resume_spec(local_instance_id: &str) -> SandboxSpec {
        SandboxSpec {
            instance_id: crate::InstanceId::from(local_instance_id.to_string()),
            assignment_id: AssignmentId::from("assignment-a"),
            runtime: SandboxRuntime::default(),
            isolation: IsolationProfile::default(),
            image: ImageRef::Local(format!("sha256:{}", "a".repeat(64))),
            resources: ResourceSpec::default(),
            service: None,
            lifetime: Duration::from_secs(60),
            warn_ahead: Duration::ZERO,
        }
    }

    fn resume_supervisor(
        backend: Arc<ResumeFakeBackend>,
        dir: &Path,
        records: Vec<SandboxRecord>,
    ) -> SandboxSupervisor {
        let store = JsonFileManifestStore::new(dir.join("manifest.json"));
        ManifestStore::save(&store, &records).expect("seed the local manifest");
        SandboxSupervisor::new(
            backend,
            StopGuardStore::new(dir.join("stop-guards")),
            SupervisorConfig {
                runtime: SandboxRuntime::default(),
                inactivity_timeout: Duration::from_secs(3600),
                provisioning_timeout: Duration::from_millis(500),
                stop_policy: StopPolicy {
                    confirm_timeout: Duration::from_millis(300),
                    poll_interval: Duration::from_millis(20),
                },
                capacity: CapacityBudget::default(),
                max_lifetime: Duration::from_secs(3 * 3600),
                port_range_start: PORT_RANGE_START,
                port_range_size: PORT_RANGE_SIZE,
            },
            Box::new(store),
        )
        .expect("a valid supervisor config")
    }

    fn resume_binding(dir: &Path, claim: &CleanupClaim, launch_intent: bool) -> BindingStore {
        let mut bindings = BindingStore::load(dir.join("bindings.json")).expect("load bindings");
        let provision = ProvisionClaim {
            operation_id: Uuid::new_v4(),
            instance_id: claim.instance_id,
            instance_incarnation: claim.instance_incarnation,
            lease_token: Uuid::new_v4(),
            assignment_id: Uuid::new_v4(),
            expires_at: "2099-01-01T00:00:00Z".to_string(),
        };
        bindings
            .upsert_provision(SandboxBinding::from_provision(&provision))
            .expect("persist binding");
        if launch_intent {
            bindings
                .set_launch_intent(&claim.local_instance_id(), true)
                .expect("persist launch intent");
        }
        bindings
    }

    fn pin_live_relay(pins: &mut ChallengePins, local_instance_id: &str) -> watch::Receiver<bool> {
        let (cancellation, relay) = watch::channel(false);
        pins.pins.insert(
            Uuid::new_v4(),
            ChallengePin {
                local_instance_id: local_instance_id.to_string(),
                cancellation,
            },
        );
        relay
    }

    /// Poll the supervisor like the worker loop does, and return the events it
    /// published on the way to `expected`.
    fn wait_for_state(
        supervisor: &mut SandboxSupervisor,
        local_instance_id: &str,
        expected: SandboxState,
    ) -> Vec<SandboxEvent> {
        let id = crate::InstanceId::from(local_instance_id.to_string());
        let mut events = Vec::new();
        for _ in 0..1000 {
            events.extend(supervisor.poll_completions());
            if supervisor
                .info(&id)
                .is_some_and(|info| info.record.state == expected)
            {
                return events;
            }
            thread::sleep(Duration::from_millis(5));
        }
        panic!("sandbox {local_instance_id} did not reach {expected:?}");
    }

    #[test]
    fn a_deferred_cleanup_stops_the_sandbox_once_its_relay_drops() {
        let dir = temporary_dir("resume-stop");
        let instance_id = Uuid::new_v4();
        let instance_incarnation = Uuid::new_v4();
        let local_instance_id = format!("sandbox-{}", instance_id.simple());
        let claim = CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id,
            instance_incarnation,
            lease_token: Uuid::new_v4(),
        };
        let (backend, state) = resume_backend();
        state
            .lock()
            .unwrap()
            .running
            .insert(local_instance_id.clone(), true);
        let mut supervisor = resume_supervisor(
            Arc::clone(&backend),
            &dir,
            vec![SandboxRecord::new_running(
                resume_spec(&local_instance_id),
                1,
            )],
        );
        let mut bindings = resume_binding(&dir, &claim, true);

        // The learner is connected: one relay is pinned to that instance.
        let mut pins = ChallengePins::default();
        let relay = pin_live_relay(&mut pins, &local_instance_id);

        // The completion cleanup is claimed while the relay is live, so the
        // worker defers the stop and cancels the relay.
        let (reply, mut reply_rx) = oneshot::channel();
        assert!(handle_supervisor_command(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            SupervisorCommand::Cleanup {
                claim: claim.clone(),
                reply,
            },
        ));
        assert!(matches!(
            reply_rx.try_recv().expect("cleanup reply"),
            SupervisorReply::Pending
        ));
        assert!(*relay.borrow(), "the pinned relay was cancelled");

        let (events, mut events_rx) = mpsc::unbounded_channel();
        // Still draining: the stop must not be issued yet.
        resume_deferred_cleanups(&mut supervisor, &mut bindings, &mut pins, &events);
        assert!(
            state.lock().unwrap().calls.is_empty(),
            "the stop waits for the drain"
        );

        // The relay drops, and the deferred stop resumes.
        pins.pins.clear();
        resume_deferred_cleanups(&mut supervisor, &mut bindings, &mut pins, &events);
        let drained = wait_for_state(&mut supervisor, &local_instance_id, SandboxState::Stopped);

        let calls = state.lock().unwrap().calls.clone();
        assert_eq!(
            calls
                .first()
                .expect("the resumed cleanup issues the stop")
                .as_str(),
            format!("stop:{local_instance_id}")
        );
        assert!(!state.lock().unwrap().running[&local_instance_id]);
        assert!(
            drained.iter().any(|event| matches!(
                event,
                SandboxEvent::Destroyed { instance_id, .. }
                    if instance_id.as_str() == local_instance_id
            )),
            "the worker receives the terminal destroy event: {drained:?}"
        );
        assert!(
            events_rx.try_recv().is_err(),
            "a real stop owns the outcome; the resume path emits nothing extra"
        );
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn a_deferred_cleanup_for_an_already_gone_sandbox_emits_the_terminal_event() {
        let dir = temporary_dir("resume-gone");
        let instance_id = Uuid::new_v4();
        let instance_incarnation = Uuid::new_v4();
        let local_instance_id = format!("sandbox-{}", instance_id.simple());
        let claim = CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id,
            instance_incarnation,
            lease_token: Uuid::new_v4(),
        };
        let (backend, state) = resume_backend();
        // No local manifest record and no launch intent: the sandbox is gone.
        let mut supervisor = resume_supervisor(Arc::clone(&backend), &dir, Vec::new());
        let mut bindings = resume_binding(&dir, &claim, false);

        let mut pins = ChallengePins::default();
        let _relay = pin_live_relay(&mut pins, &local_instance_id);
        let (reply, mut reply_rx) = oneshot::channel();
        assert!(handle_supervisor_command(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            SupervisorCommand::Cleanup { claim, reply },
        ));
        assert!(matches!(
            reply_rx.try_recv().expect("cleanup reply"),
            SupervisorReply::Pending
        ));

        let (events, mut events_rx) = mpsc::unbounded_channel();
        pins.pins.clear();
        resume_deferred_cleanups(&mut supervisor, &mut bindings, &mut pins, &events);

        match events_rx
            .try_recv()
            .expect("a terminal event drives the parked commit")
        {
            SupervisorSignal::Event(SandboxEvent::Destroyed {
                instance_id,
                reason,
            }) => {
                assert_eq!(instance_id.as_str(), local_instance_id);
                assert_eq!(reason, StopReason::Destroyed);
            }
            _ => panic!("expected the terminal destroy event"),
        }
        assert!(
            state.lock().unwrap().calls.is_empty(),
            "no stop is issued for a sandbox that is already gone"
        );
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn only_a_confirmed_dead_ready_lab_without_cleanup_is_lost() {
        let dir = temporary_dir("lost-labs");
        let lab = || CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id: Uuid::new_v4(),
            instance_incarnation: Uuid::new_v4(),
            lease_token: Uuid::new_v4(),
        };
        let (alive, unknown, dead, cleaning) = (lab(), lab(), lab(), lab());
        let labs = [&alive, &unknown, &dead, &cleaning];
        let (backend, state) = resume_backend();
        {
            let running = &mut state.lock().unwrap().running;
            running.insert(alive.local_instance_id(), true);
            running.insert(dead.local_instance_id(), false);
            running.insert(cleaning.local_instance_id(), false);
        }
        let records = labs
            .iter()
            .map(|lab| SandboxRecord::new_running(resume_spec(&lab.local_instance_id()), 1))
            .collect();
        let mut supervisor = resume_supervisor(backend, &dir, records);
        let mut bindings = BindingStore::load(dir.join("bindings.json")).expect("load bindings");
        for lab in labs {
            let mut binding = SandboxBinding::from_provision(&ProvisionClaim {
                operation_id: Uuid::new_v4(),
                instance_id: lab.instance_id,
                instance_incarnation: lab.instance_incarnation,
                lease_token: Uuid::new_v4(),
                assignment_id: Uuid::new_v4(),
                expires_at: "2099-01-01T00:00:00Z".to_string(),
            });
            binding.state = BindingState::Ready;
            bindings.upsert_provision(binding).expect("persist binding");
        }
        bindings
            .set_cleanup(&cleaning.local_instance_id(), &cleaning)
            .expect("record cleanup");

        let expected = vec![(dead.instance_id, dead.instance_incarnation)];
        assert_eq!(lost_labs(&mut supervisor, &bindings), expected);
        // Repeated until a cleanup claims it, so a failed report is retried.
        assert_eq!(lost_labs(&mut supervisor, &bindings), expected);
        bindings
            .set_cleanup(&dead.local_instance_id(), &dead)
            .expect("record cleanup");
        assert!(lost_labs(&mut supervisor, &bindings).is_empty());
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn the_supervisor_loop_resumes_a_deferred_cleanup_when_the_relay_unpins() {
        let dir = temporary_dir("resume-loop");
        let instance_id = Uuid::new_v4();
        let instance_incarnation = Uuid::new_v4();
        let local_instance_id = format!("sandbox-{}", instance_id.simple());
        let claim = CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id,
            instance_incarnation,
            lease_token: Uuid::new_v4(),
        };
        let (backend, state) = resume_backend();
        state
            .lock()
            .unwrap()
            .running
            .insert(local_instance_id.clone(), true);
        let mut supervisor = resume_supervisor(
            Arc::clone(&backend),
            &dir,
            vec![SandboxRecord::new_running(
                resume_spec(&local_instance_id),
                1,
            )],
        );
        let mut bindings = resume_binding(&dir, &claim, true);
        bindings
            .mark_ready(&local_instance_id, Some(40_000))
            .expect("mark ready");

        let (commands, command_rx) = std_mpsc::channel();
        let (events, _events_rx) = mpsc::unbounded_channel();
        let mut pins = ChallengePins::default();
        let mut retry_at = None;

        // A relay pins the running sandbox through the loop itself.
        let (reply, mut reply_rx) = oneshot::channel();
        commands
            .send(SupervisorCommand::PinChallengeBackend {
                instance_id,
                instance_incarnation,
                reply,
            })
            .expect("send pin");
        assert!(pump_supervisor_thread(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            &mut retry_at,
            &command_rx,
            &events,
        ));
        let SupervisorReply::Pinned {
            pin_id,
            cancellation,
            ..
        } = reply_rx.try_recv().expect("pin reply")
        else {
            panic!("expected a pinned backend");
        };

        // The completion cleanup is deferred, and the relay is cancelled.
        let (reply, mut reply_rx) = oneshot::channel();
        commands
            .send(SupervisorCommand::Cleanup {
                claim: claim.clone(),
                reply,
            })
            .expect("send cleanup");
        assert!(pump_supervisor_thread(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            &mut retry_at,
            &command_rx,
            &events,
        ));
        assert!(matches!(
            reply_rx.try_recv().expect("cleanup reply"),
            SupervisorReply::Pending
        ));
        assert!(*cancellation.borrow(), "the pinned relay was cancelled");
        assert!(
            state.lock().unwrap().calls.is_empty(),
            "the stop waits for the relay to drain"
        );

        // The relay drops (`PinnedBackend::drop` sends exactly this command),
        // and the same loop iteration resumes the deferred stop.
        commands
            .send(SupervisorCommand::UnpinChallengeBackend { pin_id })
            .expect("send unpin");
        assert!(pump_supervisor_thread(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            &mut retry_at,
            &command_rx,
            &events,
        ));
        let stop = format!("stop:{local_instance_id}");
        for _ in 0..1000 {
            if state.lock().unwrap().calls.iter().any(|call| call == &stop) {
                break;
            }
            thread::sleep(Duration::from_millis(5));
        }
        assert!(
            state.lock().unwrap().calls.iter().any(|call| call == &stop),
            "the loop resumes the deferred cleanup without any further work"
        );

        let drained = wait_for_state(&mut supervisor, &local_instance_id, SandboxState::Stopped);
        assert!(
            drained.iter().any(|event| matches!(
                event,
                SandboxEvent::Destroyed { instance_id, .. }
                    if instance_id.as_str() == local_instance_id
            )),
            "the worker receives the terminal destroy event: {drained:?}"
        );
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn a_deferred_cleanup_that_cannot_resume_is_retried_on_a_bounded_interval() {
        let dir = temporary_dir("resume-retry");
        let instance_id = Uuid::new_v4();
        let instance_incarnation = Uuid::new_v4();
        let local_instance_id = format!("sandbox-{}", instance_id.simple());
        let claim = CleanupClaim {
            control_operation_id: Uuid::new_v4(),
            instance_id,
            instance_incarnation,
            lease_token: Uuid::new_v4(),
        };
        let (backend, state) = resume_backend();
        // An in-flight local start cannot be cleaned up yet, so every attempt
        // resolves as transient after a backend observation.
        let mut record = SandboxRecord::new_running(resume_spec(&local_instance_id), 1);
        record.state = SandboxState::Starting;
        let mut supervisor = resume_supervisor(Arc::clone(&backend), &dir, vec![record]);
        let mut bindings = resume_binding(&dir, &claim, true);
        bindings
            .set_cleanup(&local_instance_id, &claim)
            .expect("store the deferred cleanup");
        let mut pins = ChallengePins::default();
        pins.cancel_instance(&local_instance_id);

        let (commands, command_rx) = std_mpsc::channel();
        // Keeping the sender alive makes an idle iteration block on the
        // timeout instead of observing a disconnected channel.
        let _commands = commands;
        let (events, _events_rx) = mpsc::unbounded_channel();
        let mut retry_at = None;

        assert!(pump_supervisor_thread(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            &mut retry_at,
            &command_rx,
            &events,
        ));
        assert_eq!(
            state.lock().unwrap().probes,
            1,
            "the first attempt observes"
        );
        assert!(retry_at.is_some(), "a failed resume is scheduled for retry");

        assert!(pump_supervisor_thread(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            &mut retry_at,
            &command_rx,
            &events,
        ));
        assert_eq!(
            state.lock().unwrap().probes,
            1,
            "a failing resume is not retried on the next loop iteration"
        );

        thread::sleep(DEFERRED_CLEANUP_RETRY_INTERVAL + Duration::from_millis(100));
        assert!(pump_supervisor_thread(
            &mut supervisor,
            &mut bindings,
            &mut pins,
            &mut retry_at,
            &command_rx,
            &events,
        ));
        assert_eq!(
            state.lock().unwrap().probes,
            2,
            "the retry happens after the bounded interval"
        );
        fs::remove_dir_all(dir).ok();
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
    async fn challenge_socket_matches_the_shared_group_permission_contract() {
        let root = temporary_dir("challenge-socket");
        fs::set_permissions(&root, fs::Permissions::from_mode(0o750))
            .expect("protect shared socket directory");
        let socket = root.join("worker.sock");
        let listener = bind_challenge_socket(&socket).expect("bind challenge socket");
        let metadata = fs::symlink_metadata(&socket).expect("socket metadata");
        assert!(metadata.file_type().is_socket());
        assert_eq!(metadata.permissions().mode() & 0o777, 0o660);
        drop(listener);
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn challenge_socket_rejects_an_overexposed_parent() {
        let root = temporary_dir("challenge-socket-open");
        fs::set_permissions(&root, fs::Permissions::from_mode(0o770))
            .expect("set unsafe directory mode");
        let error = bind_challenge_socket(&root.join("worker.sock"))
            .expect_err("group-writable socket directory must fail closed");
        assert!(error.to_string().contains("owned 0700 or 0750"));
        fs::remove_dir_all(root).ok();
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn challenge_socket_permission_client_helper() {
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
    async fn challenge_socket_allows_only_the_shared_group_identity() {
        if unsafe { libc::geteuid() } != 0 {
            // The Linux container verification runs this as root so it can
            // exercise two real UIDs. Ordinary developer tests still cover
            // the exact directory and socket modes above.
            return;
        }
        let root = temporary_dir("challenge-socket-identities");
        fs::set_permissions(&root, fs::Permissions::from_mode(0o750))
            .expect("protect shared socket directory");
        let socket = root.join("worker.sock");
        let listener = bind_challenge_socket(&socket).expect("bind challenge socket");
        let test_binary = std::env::current_exe().expect("current test binary");
        let worker_gid = unsafe { libc::getegid() };

        let allowed = Command::new(&test_binary)
            .args([
                "--exact",
                "database_worker::tests::challenge_socket_permission_client_helper",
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
                "database_worker::tests::challenge_socket_permission_client_helper",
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
