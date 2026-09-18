//! Direct-Postgres coordinator for the VM capability worker.
//!
//! PostgreSQL owns durable work, leases, fencing and terminal transitions.
//! `LISTEN`/`NOTIFY` only wakes this process quickly; a missed notification is
//! harmless because startup and a bounded fallback pass always claim from the
//! durable PGMQ-backed RPC.  The synchronous [`VmSupervisor`] remains owned by
//! exactly one thread.  Tokio/SQLx never borrow it.

use crate::{
    AssignmentId, DEFAULT_LIFETIME, ImageRef, JsonFileManifestStore, ResourceSpec, ServiceSpec,
    SupervisorConfig, VmEvent, VmSpec, VmState, VmSupervisor,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use sqlx::{
    PgPool, Row,
    postgres::{PgListener, PgPoolOptions},
};
use std::{
    collections::{BTreeMap, HashMap},
    fs::{self, File, OpenOptions},
    io::Write,
    net::IpAddr,
    os::fd::AsRawFd,
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc as std_mpsc,
    },
    thread,
    time::Duration,
};
use thiserror::Error;
use tokio::sync::{mpsc, oneshot};
use uuid::Uuid;

/// A short, trusted payload is emitted when durable assignment work becomes
/// visible.  It is deliberately not authorization or work data.
pub const ASSIGNMENT_WORK_NOTIFICATION_CHANNEL: &str = "ainigma_assignment_work";

const DEFAULT_LEASE_SECONDS: i32 = 300;
const DEFAULT_IDLE_POLL_SECONDS: u64 = 30;
const DEFAULT_INGRESS_PORT: u16 = 31_337;
const DEFAULT_GUEST_PORT: u16 = 31_337;

/// Configuration for the production database bridge.
///
/// The database URL must authenticate as the dedicated, restricted VM-worker
/// login registered in `private.worker_hosts`.  It must be a direct or
/// session-pooled PostgreSQL connection: transaction pooling cannot retain a
/// `LISTEN` subscription.
#[derive(Debug, Clone)]
pub struct DatabaseWorkerConfig {
    database_url: String,
    artifact_root: Option<PathBuf>,
    ingress_host: String,
    ingress_port: u16,
    guest_port: u16,
    lease_seconds: i32,
    idle_poll_interval: Duration,
    max_inflight_provisions: usize,
    resources: ResourceSpec,
    bindings_path: PathBuf,
    supervisor: SupervisorConfig,
}

impl DatabaseWorkerConfig {
    /// Read strict production configuration.  A missing database identity,
    /// or public ingress endpoint is a startup error rather
    /// than a silently idle worker.
    pub fn from_env(supervisor: SupervisorConfig) -> Result<Self, DatabaseWorkerError> {
        let database_url = required_env("AINIGMA_VM_WORKER_DATABASE_URL")?;
        let artifact_root = std::env::var("AINIGMA_VM_ARTIFACT_ROOT")
            .ok()
            .map(|path| {
                let root = fs::canonicalize(path).map_err(|error| {
                    DatabaseWorkerError::Config(format!(
                        "AINIGMA_VM_ARTIFACT_ROOT must name an existing directory: {error}"
                    ))
                })?;
                if !root.is_dir() {
                    return Err(DatabaseWorkerError::Config(
                        "AINIGMA_VM_ARTIFACT_ROOT must be a directory".into(),
                    ));
                }
                Ok(root)
            })
            .transpose()?;
        let ingress_host = required_env("AINIGMA_VM_INGRESS_HOST")?;
        validate_ingress_host(&ingress_host)?;

        let ingress_port = env_u16("AINIGMA_VM_INGRESS_PORT", DEFAULT_INGRESS_PORT)?;
        let guest_port = env_u16("AINIGMA_VM_GUEST_PORT", DEFAULT_GUEST_PORT)?;
        let lease_seconds = env_i32("AINIGMA_VM_LEASE_SECONDS", DEFAULT_LEASE_SECONDS)?;
        if !(30..=3600).contains(&lease_seconds) {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_VM_LEASE_SECONDS must be between 30 and 3600".to_string(),
            ));
        }
        let idle_poll_seconds = env_u64("AINIGMA_VM_WORKER_POLL_SECS", DEFAULT_IDLE_POLL_SECONDS)?;
        if !(1..=300).contains(&idle_poll_seconds) {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_VM_WORKER_POLL_SECS must be between 1 and 300".to_string(),
            ));
        }
        let max_inflight_provisions = env_usize(
            "AINIGMA_VM_MAX_INFLIGHT_PROVISIONS",
            supervisor.capacity.max_vms,
        )?;
        if max_inflight_provisions == 0 || max_inflight_provisions > supervisor.capacity.max_vms {
            return Err(DatabaseWorkerError::Config(
                "AINIGMA_VM_MAX_INFLIGHT_PROVISIONS must be between one and the host VM capacity"
                    .to_string(),
            ));
        }

        // This is a worker-host profile, not artifact-controlled input. Until
        // the committed artifact service contract carries resource limits, an
        // operator chooses a fixed, auditable profile for this worker host.
        let defaults = ResourceSpec::default();
        let resources = ResourceSpec {
            cpus: env_u8("AINIGMA_VM_CPUS", defaults.cpus)?,
            memory_mib: env_u32("AINIGMA_VM_MEMORY_MIB", defaults.memory_mib)?,
            network: false,
            storage_gib: env_u64("AINIGMA_VM_STORAGE_GIB", defaults.storage_gib)?,
            overlay_gib: env_u64("AINIGMA_VM_OVERLAY_GIB", defaults.overlay_gib)?,
        };
        resources.validate().map_err(|error| {
            DatabaseWorkerError::Config(format!("invalid VM resource profile: {error}"))
        })?;
        validate_resource_profile(resources, &supervisor)?;

        let default_bindings =
            JsonFileManifestStore::default_path().with_file_name("bindings.json");
        let bindings_path = std::env::var_os("AINIGMA_VM_WORKER_BINDINGS_PATH")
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
            "AINIGMA_VM_INGRESS_HOST must be a non-empty host name without whitespace".to_string(),
        ));
    }
    let normalized = ingress_host.trim_end_matches('.');
    if normalized.eq_ignore_ascii_case("localhost") {
        return Err(DatabaseWorkerError::Config(
            "AINIGMA_VM_INGRESS_HOST must be a reachable ingress, not localhost".to_string(),
        ));
    }
    if let Ok(address) = normalized.parse::<IpAddr>()
        && (address.is_loopback() || address.is_unspecified())
    {
        return Err(DatabaseWorkerError::Config(
            "AINIGMA_VM_INGRESS_HOST must not be a loopback or unspecified address".to_string(),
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
        || resources.storage_gib > capacity.max_storage_gib
    {
        return Err(DatabaseWorkerError::Config(
            "VM resource profile exceeds this host's per-VM capacity".to_string(),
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

/// Run the durable, notification-driven VM worker until `shutdown` becomes
/// true.  Normal shutdown leaves detached VMs running so a replacement worker
/// can recover them; only an explicit database fence loss stops local VMs.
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
    let database = Database::new(pool, Uuid::new_v4(), config.lease_seconds);

    start_process_with_retry(&database, &shutdown).await?;
    let mut listener = listener_with_retry(&config.database_url, &shutdown).await?;

    tracing::info!(
        process_generation = %database.process_generation,
        max_inflight_provisions = config.max_inflight_provisions,
        "database VM worker is listening for durable assignment work"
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
                    tracing::warn!(%error, "retrying a terminal VM transition failed");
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
                    tracing::warn!(%error, "retrying a terminal VM transition failed");
                }
            }
            _ = shutdown_check.tick() => {
                if shutdown.load(Ordering::SeqCst) {
                    break Ok(());
                }
            }
        }
    };

    if matches!(result, Err(DatabaseWorkerError::Fenced)) {
        tracing::error!("database fence lost; stopping local VMs before this process exits");
        let _ = supervisor.stop_all().await;
    }
    let _ = supervisor.shutdown().await;
    result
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
    process_generation: Uuid,
    lease_seconds: i32,
}

impl Database {
    fn new(pool: PgPool, process_generation: Uuid, lease_seconds: i32) -> Self {
        Self {
            pool,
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
            "select operation_id, claim from private.claim_next_assignment_work($1, 'provision_vm', $2)",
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
            "select operation_id, claim from private.claim_next_assignment_work($1, 'cleanup_vm', $2)",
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
                DatabaseWorkerError::LocalState("VM work input omitted image_ref".to_string())
            })?;
        let image_digest = row
            .try_get::<Option<String>, _>("image_digest")?
            .ok_or_else(|| {
                DatabaseWorkerError::LocalState("VM work input omitted image_digest".to_string())
            })?;
        Ok(WorkInput {
            image_ref,
            image_digest,
        })
    }

    async fn renew_provision(&self, claim: &ProvisionClaim) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select private.renew_assignment_vm_provision($1, $2, $3)")
            .bind(claim.operation_id)
            .bind(claim.lease_token)
            .bind(self.lease_seconds)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }

    async fn renew_cleanup(&self, claim: &CleanupClaim) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select private.renew_assignment_vm_cleanup($1, $2, $3)")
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
            "select 1 from private.complete_assignment_vm_provision($1, $2, $3, $4, $5, 'tcp', $6, $7)",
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
        sqlx::query("select 1 from private.fail_assignment_vm_provision($1, $2, $3, $4, $5)")
            .bind(claim.operation_id)
            .bind(claim.lease_token)
            .bind(claim.instance_id)
            .bind(claim.instance_incarnation)
            .bind(reason)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }

    async fn complete_cleanup(&self, claim: &CleanupClaim) -> Result<(), DatabaseWorkerError> {
        sqlx::query("select 1 from private.complete_assignment_vm_cleanup($1, $2, $3, $4)")
            .bind(claim.control_operation_id)
            .bind(claim.lease_token)
            .bind(claim.instance_id)
            .bind(claim.instance_incarnation)
            .fetch_optional(&self.pool)
            .await?;
        Ok(())
    }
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
        format!("vm-{}", self.instance_id.simple())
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
        format!("vm-{}", self.instance_id.simple())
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

/// OCI is the default channel. This only validates/pins the reference: Podman
/// runs later on the per-VM start thread. Local archives remain opt-in.
fn artifact_image(input: &WorkInput, artifact_root: Option<&Path>) -> Result<ImageRef, String> {
    let Some(path) = input.image_ref.strip_prefix("file://") else {
        return crate::image::committed_oci_reference(&input.image_ref, &input.image_digest)
            .map(ImageRef::Oci)
            .map_err(|e| e.to_string());
    };
    let artifact_root = artifact_root.ok_or("local tar inputs require AINIGMA_VM_ARTIFACT_ROOT")?;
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
        return Err("artifact file is outside AINIGMA_VM_ARTIFACT_ROOT".to_string());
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
    Ok(format!("{:x}", hasher.finalize()))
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
) -> Result<VmSpec, String> {
    let image = artifact_image(input, config.artifact_root.as_deref())?;
    Ok(VmSpec {
        instance_id: claim.local_instance_id().into(),
        assignment_id: AssignmentId::new(format!("assignment-{}", claim.assignment_id.simple())),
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
        // never prevent an expiry/revocation from releasing a real VM.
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
        "starting claimed VM provision"
    );
    let input = match database.work_input(&claim).await {
        Ok(input) => input,
        Err(error) if is_fence_loss(&error) => return Err(error),
        Err(error) => {
            tracing::warn!(%error, operation_id = %claim.operation_id, "could not load claimed VM artifact; leaving delivery for retry");
            return Ok(());
        }
    };
    tracing::debug!(
        operation_id = %claim.operation_id,
        instance_id = %claim.instance_id,
        "loaded committed VM artifact input"
    );
    let spec = match spec_from_claim(&claim, &input, config) {
        Ok(spec) => spec,
        Err(reason) => {
            // This is a committed input/content error, not a temporary VM or
            // database outage.  Its terminal DB outcome atomically archives
            // the provision delivery and creates any necessary cleanup event.
            supervisor
                .record_unlaunched_binding(VmBinding::from_provision(&claim))
                .await?;
            database.fail_provision(&claim, &reason).await?;
            return Ok(());
        }
    };
    let binding = VmBinding::from_provision(&claim);
    tracing::debug!(
        operation_id = %claim.operation_id,
        instance_id = %claim.instance_id,
        "handing VM provision to the single-owner supervisor"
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
        "starting claimed VM cleanup"
    );
    let reply = supervisor.cleanup(claim.clone()).await?;
    tracing::debug!(
        control_operation_id = %claim.control_operation_id,
        instance_id = %claim.instance_id,
        reply = ?reply,
        "supervisor accepted VM cleanup"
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
    let SupervisorSignal::Event(event) = signal;
    tracing::debug!(event = ?event, "received local VM supervisor event");
    let local_instance_id = match &event {
        VmEvent::Started { instance_id, .. }
        | VmEvent::Stopped { instance_id, .. }
        | VmEvent::Destroyed { instance_id, .. }
        | VmEvent::Failed { instance_id, .. }
        | VmEvent::StopFailed { instance_id, .. } => instance_id.as_str().to_string(),
        // Recovery/liveness events are intentionally not continuous DB health
        // reporting.  The startup/recovery binding will be claimed again if a
        // durable operation still needs a terminal result.
        _ => return Ok(()),
    };

    let cleanup_stop_failed = matches!(&event, VmEvent::StopFailed { .. })
        && release_cleanup_for_redelivery(active, &local_instance_id);

    match event {
        VmEvent::Started { .. } => {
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
        VmEvent::Destroyed { .. } | VmEvent::Stopped { .. } => {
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
        VmEvent::Failed { error, .. } => {
            // Boot/provider failures are not blindly terminal.  Leave the
            // delivery uncompleted and stop renewing it; PGMQ redelivery
            // retries the content-addressed, idempotent operation.
            if matches!(
                active.get(&local_instance_id),
                Some(ActiveWork::Provision { .. })
            ) {
                tracing::warn!(instance_id = %local_instance_id, %error, "VM start failed; allowing durable redelivery");
                active.remove(&local_instance_id);
            }
        }
        VmEvent::StopFailed { error, .. } if cleanup_stop_failed => {
            // A failed local stop is not a terminal database result: the VM
            // may still exist and a later idempotent cleanup attempt is the
            // only safe outcome.  Do not renew this claim forever, though.
            // Releasing it lets the domain lease and PGMQ visibility timeout
            // drive the next durable delivery.
            tracing::warn!(instance_id = %local_instance_id, %error, "VM cleanup stop was not confirmed; allowing durable redelivery");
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
    database
        .complete_provision(&claim, &config.ingress_host, config.ingress_port)
        .await?;
    active.remove(local_instance_id);
    tracing::info!(
        instance_id = %claim.instance_id,
        provider_instance_ref = %format!("smolvm:{}", claim.instance_id),
        ingress_host = %config.ingress_host,
        ingress_port = config.ingress_port,
        "VM readiness committed"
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
        "committing confirmed VM cleanup"
    );
    database.complete_cleanup(&claim).await?;
    supervisor
        .clear_binding(local_instance_id.to_string())
        .await?;
    active.remove(local_instance_id);
    tracing::info!(instance_id = %claim.instance_id, "VM cleanup committed");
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
    let work: Vec<ActiveWork> = active.values().cloned().collect();
    for work in work {
        match work {
            ActiveWork::Provision { claim, .. } => database.renew_provision(&claim).await?,
            ActiveWork::Cleanup { claim, .. } => database.renew_cleanup(&claim).await?,
        }
    }
    Ok(())
}

fn is_fence_loss(error: &DatabaseWorkerError) -> bool {
    let DatabaseWorkerError::Database(error) = error else {
        return false;
    };
    let Some(database_error) = error.as_database_error() else {
        return false;
    };
    matches!(
        database_error.message(),
        "worker_process_fenced"
            | "assignment_operation_lease_conflict"
            | "assignment_operation_not_claimed"
            | "vm_cleanup_lease_conflict"
            | "vm_cleanup_lease_expired"
    )
}

// -------------------------------------------------------------------------
// Single-owner synchronous supervisor thread
// -------------------------------------------------------------------------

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
            VmSupervisor::production_with_config_and_local_state(config, local_state_dir)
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
                "recovered local VM supervisor state"
            );
        }
        let (commands, command_rx) = std_mpsc::channel();
        let (events, event_rx) = mpsc::unbounded_channel();
        thread::Builder::new()
            .name("ainigma-vm-supervisor".to_string())
            .spawn(move || {
                supervisor_thread_loop(supervisor, bindings, command_rx, events, shutdown)
            })
            .map_err(|error| DatabaseWorkerError::Supervisor(error.to_string()))?;
        Ok((Self { commands }, event_rx))
    }

    async fn provision(
        &self,
        binding: VmBinding,
        spec: VmSpec,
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
        binding: VmBinding,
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
        binding: VmBinding,
        spec: VmSpec,
        reply: oneshot::Sender<SupervisorReply>,
    },
    Cleanup {
        claim: CleanupClaim,
        reply: oneshot::Sender<SupervisorReply>,
    },
    RecordUnlaunched {
        binding: VmBinding,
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
    Event(VmEvent),
}

fn supervisor_thread_loop(
    mut supervisor: VmSupervisor,
    mut bindings: BindingStore,
    commands: std_mpsc::Receiver<SupervisorCommand>,
    events: mpsc::UnboundedSender<SupervisorSignal>,
    shutdown: Arc<AtomicBool>,
) {
    let mut running = true;
    while running {
        match commands.recv_timeout(Duration::from_millis(100)) {
            Ok(command) => {
                running = handle_supervisor_command(&mut supervisor, &mut bindings, command);
            }
            Err(std_mpsc::RecvTimeoutError::Timeout) => {}
            Err(std_mpsc::RecvTimeoutError::Disconnected) => break,
        }
        for event in supervisor.poll_completions() {
            let _ = events.send(SupervisorSignal::Event(event));
        }
        if shutdown.load(Ordering::SeqCst) {
            // A normal restart must preserve detached VMs for recovery.
            break;
        }
    }
}

fn handle_supervisor_command(
    supervisor: &mut VmSupervisor,
    bindings: &mut BindingStore,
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
            let response = cleanup_on_supervisor(supervisor, bindings, claim);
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
            let response = match bindings.remove(&local_instance_id) {
                Ok(()) => SupervisorReply::Ack,
                Err(error) => SupervisorReply::Transient(error.to_string()),
            };
            let _ = reply.send(response);
            true
        }
        SupervisorCommand::StopAll { reply } => {
            supervisor.shutdown_all();
            let deadline = std::time::Instant::now() + Duration::from_secs(30);
            while std::time::Instant::now() < deadline {
                supervisor.poll_completions();
                if supervisor.list().iter().all(|record| {
                    !matches!(
                        record.state,
                        VmState::Running | VmState::Died | VmState::Stopping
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
            let _ = reply.send(SupervisorReply::Ack);
            false
        }
    }
}

fn provision_on_supervisor(
    supervisor: &mut VmSupervisor,
    bindings: &mut BindingStore,
    binding: VmBinding,
    spec: VmSpec,
) -> SupervisorReply {
    let local_instance_id = binding.local_instance_id.clone();
    let existing = supervisor.info(&spec.instance_id);
    if existing
        .as_ref()
        .is_some_and(|info| info.record.spec != spec)
    {
        return SupervisorReply::Terminal(
            "existing local VM has a different immutable specification".to_string(),
        );
    }
    if let Err(error) = bindings.upsert_provision(binding) {
        return SupervisorReply::Transient(error.to_string());
    }
    match existing.as_ref().map(|info| info.record.state) {
        Some(VmState::Running) if existing.is_some_and(|info| info.alive) => {
            if let Err(error) = bindings.set_launch_intent(&local_instance_id, true) {
                return SupervisorReply::Transient(error.to_string());
            }
            SupervisorReply::Ready
        }
        Some(VmState::Starting) => SupervisorReply::Pending,
        Some(VmState::Stopping) => {
            SupervisorReply::Transient("a local VM stop is already in flight".to_string())
        }
        Some(VmState::Stopped | VmState::Failed | VmState::Died) => {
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
                Ok(info) if info.record.state == VmState::Running && info.alive => {
                    SupervisorReply::Ready
                }
                Ok(_) => SupervisorReply::Pending,
                Err(crate::WorkerError::InvalidSpec(detail)) => {
                    let _ = bindings.set_launch_intent(&local_instance_id, false);
                    SupervisorReply::Terminal(format!("invalid VM specification: {detail}"))
                }
                Err(error) => {
                    let _ = bindings.set_launch_intent(&local_instance_id, false);
                    SupervisorReply::Transient(error.to_string())
                }
            }
        }
        Some(VmState::Running) => {
            SupervisorReply::Transient("local VM liveness could not be confirmed".to_string())
        }
    }
}

fn cleanup_on_supervisor(
    supervisor: &mut VmSupervisor,
    bindings: &mut BindingStore,
    claim: CleanupClaim,
) -> SupervisorReply {
    let local_instance_id = claim.local_instance_id();
    let Some(binding) = bindings.get(&local_instance_id).cloned() else {
        // A missing DB binding is not proof that a VM disappeared.  Do not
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
            "resolving local VM for cleanup"
        );
    }
    let image_cleanup_pending = info.as_ref().is_some_and(|info| {
        matches!(info.record.spec.image, ImageRef::Oci(_))
            && info.record.cleanup != crate::CleanupState::Removed
    });
    match info.map(|info| info.record.state) {
        Some(VmState::Running | VmState::Died) => {
            match supervisor.destroy(&local_instance_id.clone().into()) {
                Ok(()) => SupervisorReply::Pending,
                Err(error) => SupervisorReply::Transient(error.to_string()),
            }
        }
        Some(VmState::Starting | VmState::Stopping) => {
            SupervisorReply::Transient("a local VM operation is already in flight".to_string())
        }
        Some(VmState::Stopped | VmState::Failed) if image_cleanup_pending => {
            match supervisor.destroy(&local_instance_id.clone().into()) {
                Ok(()) => SupervisorReply::Pending,
                Err(error) => SupervisorReply::Transient(error.to_string()),
            }
        }
        Some(VmState::Stopped | VmState::Failed) => SupervisorReply::Gone,
        None if !binding.launch_intent => SupervisorReply::Gone,
        None => SupervisorReply::Transient(
            "local VM record is absent after a launch intent; refusing unsafe cleanup completion"
                .to_string(),
        ),
    }
}

// -------------------------------------------------------------------------
// Local DB binding store and local process lock
// -------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
struct VmBinding {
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

impl VmBinding {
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

#[derive(Debug, Clone, Serialize, Deserialize)]
struct StoredCleanupBinding {
    control_operation_id: Uuid,
    lease_token: Uuid,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct BindingFile {
    #[serde(default = "binding_file_version")]
    version: u32,
    #[serde(default)]
    bindings: BTreeMap<String, VmBinding>,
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

    fn get(&self, local_instance_id: &str) -> Option<&VmBinding> {
        self.file.bindings.get(local_instance_id)
    }

    fn upsert_provision(&mut self, mut binding: VmBinding) -> Result<(), DatabaseWorkerError> {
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
        let binding = self
            .file
            .bindings
            .get_mut(local_instance_id)
            .ok_or_else(|| {
                DatabaseWorkerError::LocalState("DB binding vanished before cleanup".to_string())
            })?;
        binding.cleanup = Some(StoredCleanupBinding {
            control_operation_id: claim.control_operation_id,
            lease_token: claim.lease_token,
        });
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
                "another VM worker already owns local state ({})",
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
    use std::sync::atomic::{AtomicU64, Ordering as AtomicOrdering};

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
            .upsert_provision(VmBinding::from_provision(&claim))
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

    #[test]
    fn resource_profile_must_fit_the_host_per_vm_capacity() {
        let supervisor = SupervisorConfig::default();
        assert!(validate_resource_profile(ResourceSpec::default(), &supervisor).is_ok());

        let oversized = ResourceSpec {
            cpus: supervisor.capacity.max_cpus.saturating_add(1),
            ..ResourceSpec::default()
        };
        assert!(validate_resource_profile(oversized, &supervisor).is_err());
    }
}
