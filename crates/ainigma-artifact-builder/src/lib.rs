//! Generic durable artifact-builder worker engine.
//!
//! Claims `build_task_artifact` jobs from PostgreSQL as a dedicated
//! worker login and drives each through a pluggable [`TaskBuild`]:
//! a fail-closed gate, a lease-renewed blocking build, verifier
//! registration, and a digest-pinned commit — or a best-effort fail.
//!
//! Durability: the DB fences every step (operation lease + process
//! generation). A crash mid-build just expires the lease; the next process
//! generation fences the predecessor and recovers the job. Per-job
//! idempotency (same input → same output; idempotent RPCs for identical
//! input) is the strategy's contract, not the engine's.
//!
//! [`configured::ConfiguredTaskBuild`] executes validated TOML
//! tasks through one shell-entrypoint protocol. The worker snapshots the
//! current catalog at startup and resolves published Git revisions on demand.

pub mod configured;
pub mod contract;
mod download;
mod history;
mod source;

pub use download::{
    DownloadOutput, DownloadOutputError, MAX_DOWNLOAD_OUTPUTS, MAX_DOWNLOAD_SIZE_BYTES,
    MAX_TOTAL_DOWNLOAD_SIZE_BYTES,
};

use sha2::{Digest, Sha256};
use sqlx::Row;
use sqlx::postgres::{PgPool, PgPoolOptions};
use std::collections::BTreeMap;
use std::io::SeekFrom;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use tokio::io::{AsyncReadExt, AsyncSeekExt};
use tokio::sync::watch;
use tokio::time::{Duration, Instant, sleep, sleep_until, timeout};
use tokio_util::io::ReaderStream;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

/// Operation lease duration (s); the DB allows 30..=3600.
const LEASE_SECONDS: i32 = 300;
/// Idle claim polling interval.
const POLL_SECONDS: u64 = 15;
/// Lease renewal cadence during a build.
const RENEW_EVERY: Duration = Duration::from_secs(60);
/// Leave time for the command supervisor's 25 ms polling loop and child reap.
const STOP_MARGIN: Duration = Duration::from_millis(250);
const HEARTBEAT_EVERY: Duration = Duration::from_secs(10);
const HEARTBEAT_TIMEOUT: Duration = Duration::from_secs(5);
/// Bound the entire registration transaction, including catalogs with many tracks.
const STARTUP_TIMEOUT: Duration = Duration::from_secs(60);
/// Mirrors private.valid_task_buildable. Larger catalogs poll in batches.
const MAX_BUILDABLE_VERSIONS: usize = 256;
/// Hard bound on one blocking build, even with a healthy lease.
static JOB_TIMEOUT: std::sync::LazyLock<Duration> = std::sync::LazyLock::new(|| {
    #[derive(serde::Deserialize)]
    struct BuildPolicy {
        artifact_build_seconds: std::num::NonZeroU32,
    }
    let policy: BuildPolicy = serde_json::from_str(include_str!(
        "../../../cyber-range/client/src/execution-policy.json"
    ))
    .expect("valid artifact build policy");
    Duration::from_secs(policy.artifact_build_seconds.get().into())
});
const STORAGE_REQUEST_TIMEOUT: Duration = Duration::from_secs(2 * 60);
const STORAGE_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const STORAGE_UPLOAD_ATTEMPTS: usize = 3;
const DOWNLOAD_BUCKET: &str = "task-downloads";
pub const MAX_INSTRUCTION_OUTPUT_BYTES: usize = 65_536;

/// Engine configuration; a strategy keeps its own extra settings.
#[derive(Clone)]
pub struct WorkerConfig {
    pub db_url: String,
    /// The active `hmac-sha256-v1` pepper the verifiers register under.
    pub pepper: Uuid,
    /// Scratch root; each claimed lease receives a private generation-scoped
    /// directory with an opaque, non-credential path component.
    pub workdir: PathBuf,
    /// Omitted only when this worker will never emit downloadable files.
    storage: Option<StorageConfig>,
    shutdown: CancellationToken,
}

impl WorkerConfig {
    /// Construct a worker without downloadable-file storage.
    pub fn new(db_url: String, pepper: Uuid, workdir: PathBuf) -> Self {
        Self {
            db_url,
            pepper,
            workdir,
            storage: None,
            shutdown: CancellationToken::new(),
        }
    }

    /// Cancel this token to stop claiming jobs and reap any active build.
    pub fn shutdown_token(&self) -> CancellationToken {
        self.shutdown.clone()
    }

    /// Enable downloadable-file delivery with separately scoped Storage credentials.
    pub fn with_storage(mut self, storage: StorageConfig) -> Self {
        self.storage = Some(storage);
        self
    }

    pub fn from_env() -> Result<Self, String> {
        let storage = StorageConfig::from_env()?;
        let config = Self::new(
            std::env::var("DATABASE_URL").map_err(|_| "DATABASE_URL is required".to_owned())?,
            std::env::var("PEPPER_KEY_ID")
                .map_err(|_| "PEPPER_KEY_ID is required".to_owned())?
                .parse()
                .map_err(|_| "PEPPER_KEY_ID must be a UUID".to_owned())?,
            PathBuf::from(
                std::env::var("WORKDIR")
                    .unwrap_or_else(|_| "/tmp/ainigma-artifact-builder".to_owned()),
            ),
        );
        Ok(match storage {
            Some(storage) => config.with_storage(storage),
            None => config,
        })
    }
}

#[derive(Clone)]
pub struct StorageConfig {
    endpoint: reqwest::Url,
    api_key: String,
    bearer_token: String,
    client: reqwest::Client,
}

impl StorageConfig {
    fn from_env() -> Result<Option<Self>, String> {
        let values = [
            std::env::var("SUPABASE_URL").ok(),
            std::env::var("SUPABASE_PUBLISHABLE_KEY").ok(),
            std::env::var("AINIGMA_ARTIFACT_STORAGE_TOKEN").ok(),
        ];
        if values.iter().all(Option::is_none) {
            return Ok(None);
        }
        let [Some(base_url), Some(api_key), Some(bearer_token)] = values else {
            return Err(
                "SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, and AINIGMA_ARTIFACT_STORAGE_TOKEN must be set together"
                    .to_owned(),
            );
        };
        Self::new(&base_url, api_key, bearer_token).map(Some)
    }

    pub fn new(base_url: &str, api_key: String, bearer_token: String) -> Result<Self, String> {
        if api_key.is_empty() || bearer_token.is_empty() {
            return Err("Storage credentials must not be empty".to_owned());
        }
        let mut endpoint = reqwest::Url::parse(base_url)
            .map_err(|_| "SUPABASE_URL must be an absolute HTTP(S) URL".to_owned())?;
        if !matches!(endpoint.scheme(), "http" | "https")
            || endpoint.host_str().is_none()
            || !endpoint.username().is_empty()
            || endpoint.password().is_some()
            || endpoint.query().is_some()
            || endpoint.fragment().is_some()
        {
            return Err(
                "SUPABASE_URL must be an origin without credentials, query, or fragment".to_owned(),
            );
        }
        endpoint.set_path("/storage/v1/object/");
        let client = reqwest::Client::builder()
            .connect_timeout(STORAGE_CONNECT_TIMEOUT)
            .timeout(STORAGE_REQUEST_TIMEOUT)
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|e| format!("cannot create Storage HTTP client: {e}"))?;
        Ok(Self {
            endpoint,
            api_key,
            bearer_token,
            client,
        })
    }

    fn object_name(job: &Job, output: &DownloadOutput) -> String {
        format!(
            "{}/{}/{}",
            job.generation_id,
            output.output_key(),
            output.digest()
        )
    }

    fn object_url(&self, object_name: &str) -> Result<reqwest::Url, String> {
        let mut url = self.endpoint.clone();
        let mut segments = url
            .path_segments_mut()
            .map_err(|_| "SUPABASE_URL cannot be used for Storage object paths".to_owned())?;
        segments.pop_if_empty().push(DOWNLOAD_BUCKET);
        for segment in object_name.split('/') {
            segments.push(segment);
        }
        drop(segments);
        Ok(url)
    }
}

/// One claimed job: the operation, its lease token, the task
/// generation.
#[derive(Clone)]
pub struct Job {
    /// A range profile belongs to one run. Its replacements share the flag scope.
    pub managed_profile_id: Option<Uuid>,
    pub operation_id: Uuid,
    pub lease_token: Uuid,
    pub generation_id: Uuid,
    /// Task contract selected by the immutable generation input.
    pub task_key: String,
}

/// Catalog fields resolved together with `Job::task_key` under the active
/// operation lease. Neither routing nor validation trusts the queue payload.
pub struct LeasedTask {
    pub track_key: String,
    pub version: String,
    pub backend: String,
    pub source_digest: String,
}

struct ClaimedJob {
    task: LeasedTask,
    job: Job,
    deadline: Instant,
}

/// One generated verifier: stage key and expected answer (never log the
/// answer).
#[derive(Clone)]
pub struct Verifier {
    pub stage_key: String,
    pub expected_answer: String,
}

/// An immutable JSON object exposed by the participant output API. Its shape is
/// task-specific; the database enforces the same 64 KiB object limit.
#[derive(Clone, Debug)]
pub struct InstructionOutput {
    output_key: String,
    data: serde_json::Value,
}

impl InstructionOutput {
    pub fn new(output_key: impl Into<String>, data: serde_json::Value) -> Result<Self, String> {
        let output_key = output_key.into();
        if !download::valid_output_key(&output_key) {
            return Err(format!("invalid instruction output key '{output_key}'"));
        }
        if !data.is_object()
            || serde_json::to_vec(&data).map_err(|e| e.to_string())?.len()
                > MAX_INSTRUCTION_OUTPUT_BYTES
        {
            return Err(format!(
                "instruction output '{output_key}' must be a JSON object of at most {MAX_INSTRUCTION_OUTPUT_BYTES} bytes"
            ));
        }
        Ok(Self { output_key, data })
    }

    pub fn output_key(&self) -> &str {
        &self.output_key
    }
    pub fn data(&self) -> &serde_json::Value {
        &self.data
    }
}

/// The result of uploading one [`DownloadOutput`]. The engine records this
/// metadata only after the uploader has put the object in private storage.
#[derive(Clone)]
struct UploadedDownload {
    pub output_key: String,
    pub download_name: String,
    pub media_type: String,
    pub object_ref: String,
    pub object_digest: String,
    pub size_bytes: u64,
}

/// The durable output of one build.
#[derive(Clone)]
pub struct BuildOutput {
    pub artifact_ref: String,
    /// The sha256 digest corresponding to the artifact reference. For the
    /// local Podman MVP this is the image ID without the `sha256:` prefix.
    pub digest: String,
    /// The verifiers to register (in order) before the commit.
    pub verifiers: Vec<Verifier>,
    /// Files to publish through the strategy's private-storage uploader.
    pub downloads: Vec<DownloadOutput>,
    /// JSON instruction outputs registered under the same active build lease.
    pub instructions: Vec<InstructionOutput>,
}

/// One version in a claim. Teaching accepts compatible published versions
/// (`private.task_version_compatible`), range builds require exact versions.
#[derive(Clone, Debug, Eq, PartialEq, Ord, PartialOrd, serde::Serialize)]
pub struct BuildableVersion {
    pub track_key: String,
    pub task_key: String,
    pub version: String,
}

/// A build strategy for the engine.
pub trait TaskBuild: Send + Sync {
    /// One track owns its contract, sources and registration.
    fn track_key(&self) -> &str;
    /// The task versions available for claims.
    fn buildable(&self) -> Vec<BuildableVersion>;
    /// Range contracts publish availability under this process's database identity.
    fn range_inventory(&self) -> Option<&serde_json::Value> {
        None
    }
    /// Fail-closed gate: `Err(reason)` fails the job without building.
    fn gate(&self, job: &Job, task: &LeasedTask, registered: Option<&str>) -> Result<(), String>;
    /// Blocking build; check `abort` (lease lost or timeout) before each
    /// slow step and stop promptly once it is set.
    fn build(
        &self,
        cfg: &WorkerConfig,
        job: &Job,
        abort: &AtomicBool,
    ) -> Result<BuildOutput, String>;
    /// Best-effort cleanup after the job is done (any outcome).
    fn cleanup(&self, _job: &Job, _cfg: &WorkerConfig) {}
}

/// One process serves either an explicit contract or a discovered directory.
pub struct WorkerCatalog<B> {
    current: BTreeMap<String, Arc<B>>,
    history: Option<history::Loader<B>>,
}

impl<B: TaskBuild> From<Arc<B>> for WorkerCatalog<B> {
    fn from(build: Arc<B>) -> Self {
        Self {
            current: BTreeMap::from([(build.track_key().to_owned(), build)]),
            history: None,
        }
    }
}

impl<B> From<BTreeMap<String, B>> for WorkerCatalog<B> {
    fn from(builds: BTreeMap<String, B>) -> Self {
        Self {
            current: builds
                .into_iter()
                .map(|(key, build)| (key, Arc::new(build)))
                .collect(),
            history: None,
        }
    }
}

// Source loading and validation happen before this transaction. If registration
// fails, the previous authorized process keeps its epoch and leases.
async fn start(
    cfg: &WorkerConfig,
    builds: &BTreeMap<String, Arc<impl TaskBuild>>,
) -> Result<(PgPool, Uuid, BTreeMap<String, String>), Box<dyn std::error::Error>> {
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .acquire_timeout(Duration::from_secs(5))
        .after_connect(|conn, _| {
            Box::pin(async move {
                sqlx::raw_sql("set statement_timeout = '10s'; set lock_timeout = '3s'")
                    .execute(conn)
                    .await?;
                Ok(())
            })
        })
        .connect(&cfg.db_url)
        .await?;
    let process = Uuid::new_v4();
    let mut transaction = pool.begin().await?;
    sqlx::query("select private.start_worker_process($1)")
        .bind(process)
        .execute(&mut *transaction)
        .await?;
    let mut registered = BTreeMap::new();
    for (track, build) in builds {
        if let Some(inventory) = build.range_inventory() {
            let digest =
                sqlx::query_scalar::<_, String>("select private.register_range_inventory($1, $2)")
                    .bind(process)
                    .bind(sqlx::types::Json(inventory))
                    .fetch_one(&mut *transaction)
                    .await?;
            registered.insert(track.clone(), digest);
        }
    }
    timeout(HEARTBEAT_TIMEOUT, heartbeat(&mut *transaction, process)).await??;
    transaction.commit().await?;
    tracing::info!(%process, tracks = builds.len(), "artifact builder started");
    for (track, manifest) in &registered {
        tracing::info!(%process, %track, %manifest, "range inventory registered");
    }
    Ok((pool, process, registered))
}

async fn heartbeat(db: impl sqlx::PgExecutor<'_>, process: Uuid) -> Result<(), sqlx::Error> {
    sqlx::query("select private.heartbeat_worker_process($1)")
        .bind(process)
        .execute(db)
        .await?;
    Ok(())
}

async fn heartbeats(pool: &PgPool, process: Uuid) -> Result<(), sqlx::Error> {
    let mut ticks = tokio::time::interval_at(Instant::now() + HEARTBEAT_EVERY, HEARTBEAT_EVERY);
    ticks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        ticks.tick().await;
        match timeout(HEARTBEAT_TIMEOUT, heartbeat(pool, process)).await {
            Ok(Ok(())) => {}
            Ok(Err(error)) => {
                let code = error.as_database_error().and_then(|db| db.code());
                match code.as_deref() {
                    // A normal replacement must not trigger a restart that
                    // would immediately fence its successor.
                    Some("PT409") => {
                        tracing::info!(%process, "artifact builder superseded");
                        return Ok(());
                    }
                    Some("PT403") => return Err(error),
                    _ => tracing::warn!(%error, "artifact builder heartbeat failed; retrying"),
                }
            }
            Err(_) => tracing::warn!("artifact builder heartbeat timed out; retrying"),
        }
    }
}

/// Fence the predecessor and process jobs until shutdown or loss of authority.
pub async fn run_worker<B: TaskBuild + 'static>(
    cfg: WorkerConfig,
    builds: impl Into<WorkerCatalog<B>>,
) -> Result<(), Box<dyn std::error::Error>> {
    // Keep failed claims on the normal retry interval even when a short-lived
    // development worker is configured for low-latency generation requests.
    let idle = match std::env::var("AINIGMA_ARTIFACT_IDLE_MS") {
        Ok(value) => Duration::from_millis(
            value
                .parse::<u64>()
                .ok()
                .filter(|ms| (250..=60_000).contains(ms))
                .ok_or("AINIGMA_ARTIFACT_IDLE_MS must be between 250 and 60000")?,
        ),
        Err(std::env::VarError::NotPresent) => Duration::from_secs(POLL_SECONDS),
        Err(error) => return Err(error.into()),
    };
    serve(cfg, builds.into(), Some(idle)).await.map(|_| ())
}

/// Start one fenced worker process, claim at most one job, and return whether
/// work was claimed. Useful for supervised one-shot deployments and end-to-end
/// tests; it uses the same claim/build/upload/commit path as [`run_worker`].
pub async fn run_worker_once<B: TaskBuild + 'static>(
    cfg: WorkerConfig,
    builds: impl Into<WorkerCatalog<B>>,
) -> Result<bool, Box<dyn std::error::Error>> {
    serve(cfg, builds.into(), None).await
}

async fn serve<B: TaskBuild + 'static>(
    mut cfg: WorkerConfig,
    catalog: WorkerCatalog<B>,
    idle: Option<Duration>,
) -> Result<bool, Box<dyn std::error::Error>> {
    let mut buildable = Vec::new();
    for (track, build) in &catalog.current {
        if track != build.track_key()
            || (catalog.current.len() > 1 && build.range_inventory().is_none())
        {
            return Err("invalid worker track catalog".into());
        }
        buildable.extend(build.buildable());
    }
    // A fence stops only this generation, even if its caller reuses the config.
    cfg.shutdown = cfg.shutdown.child_token();
    let (pool, generation, registration) = tokio::select! {
        biased;
        () = cfg.shutdown.cancelled() => return Ok(false),
        result = timeout(STARTUP_TIMEOUT, start(&cfg, &catalog.current)) => result??,
    };
    let (updates, mut available) = watch::channel(history::Availability::new(buildable));
    let work = async {
        // A one-shot worker gets a bounded initial scan. Persistent workers
        // continue claiming current tasks while history is being discovered.
        if idle.is_none()
            && let Some(loader) = &catalog.history
        {
            tokio::select! {
                () = cfg.shutdown.cancelled() => return Ok(false),
                scan = timeout(STARTUP_TIMEOUT, history::scan(&pool, generation, loader, &updates)) => {
                    match scan {
                        Ok(Ok(())) => {}
                        Ok(Err(error)) => tracing::warn!(%error, "historical release scan failed"),
                        Err(_) => tracing::warn!("historical release scan timed out"),
                    }
                }
            }
        }
        let mut next = 0;
        loop {
            let claimed = {
                let versions = Arc::clone(&available.borrow_and_update().versions);
                tokio::select! {
                    biased;
                    () = cfg.shutdown.cancelled() => return Ok(false),
                    result = claim_next(&versions, &mut next, |batch| claim_batch(&pool, generation, batch)) => result,
                }
            };
            let delay = match claimed {
                Err(e) if idle.is_none() => return Err(e.into()),
                Err(e) => {
                    tracing::warn!(%e, "claim failed; retrying");
                    Duration::from_secs(POLL_SECONDS)
                }
                Ok(None) => match idle {
                    Some(delay) => delay,
                    None => return Ok(false),
                },
                Ok(Some(job)) => {
                    let release = available
                        .borrow()
                        .releases
                        .get(&job.task.source_digest)
                        .cloned();
                    process(&pool, &cfg, &catalog, &registration, release, job).await;
                    if idle.is_none() {
                        return Ok(true);
                    }
                    continue;
                }
            };
            tokio::select! {
                () = cfg.shutdown.cancelled() => return Ok(false),
                () = sleep(delay) => {}
                Ok(()) = available.changed() => {}
            }
        }
    };
    let monitor = async {
        let beat = heartbeats(&pool, generation);
        if idle.is_some()
            && let Some(loader) = &catalog.history
        {
            tokio::select! {
                stopped = beat => stopped,
                never = history::refresh(&pool, generation, loader, &updates) => never,
            }
        } else {
            beat.await
        }
    };
    tokio::pin!(work);
    tokio::select! {
        result = &mut work => result,
        stopped = monitor => {
            cfg.shutdown.cancel();
            let claimed = work.await?;
            stopped?;
            Ok(claimed)
        }
    }
}

async fn process<B: TaskBuild + 'static>(
    pool: &PgPool,
    cfg: &WorkerConfig,
    catalog: &WorkerCatalog<B>,
    registrations: &BTreeMap<String, String>,
    release: Option<Arc<history::Release>>,
    ClaimedJob {
        task,
        job,
        deadline,
    }: ClaimedJob,
) {
    // Losing authority leaves the job for recovery, never a terminal failure.
    if cfg.shutdown.is_cancelled() || Instant::now() >= deadline {
        return;
    }
    // Keep the same lease monitor through blocking work and uploads.
    let stop = async {
        tokio::select! {
            () = cfg.shutdown.cancelled() => "worker shutdown".to_owned(),
            reason = watch_lease(deadline, || renew(pool, &job)) => reason,
        }
    };
    tokio::pin!(stop);
    let (build, digest) = if let Some(release) = &release {
        if release.track_key != task.track_key || !release.task_digests.contains_key(&job.task_key)
        {
            fail(
                pool,
                &job,
                "claimed task is absent from the published selection",
            )
            .await;
            return;
        }
        let Some(loader) = &catalog.history else {
            tracing::error!("registered historical source has no loader");
            return;
        };
        let build = tokio::select! {
            biased;
            reason = &mut stop => {
                tracing::warn!(generation = %job.generation_id, %reason, "stopping source read");
                return;
            }
            result = release.load(loader) => match result {
                Ok(build) => build,
                Err(error) => {
                    // A temporarily unavailable local object must not terminally fail work.
                    tracing::warn!(generation = %job.generation_id, %error, "historical source unavailable; leaving lease for recovery");
                    return;
                }
            }
        };
        (Arc::new(build), Some(release.manifest_digest.as_str()))
    } else {
        let Some(build) = catalog.current.get(&task.track_key) else {
            fail(
                pool,
                &job,
                "claimed track is absent from the worker catalog",
            )
            .await;
            return;
        };
        (
            Arc::clone(build),
            registrations.get(&task.track_key).map(String::as_str),
        )
    };
    if let Err(error) = build.gate(&job, &task, digest) {
        fail(pool, &job, &error).await;
        return;
    }
    if let Some(result) = run_build(cfg, &build, &job, &mut stop).await {
        tokio::select! {
            biased;
            reason = stop => tracing::warn!(generation = %job.generation_id, %reason, "stopping publication"),
            result = async { publish(pool, cfg, &job, result?).await } => {
                match result {
                    Ok(()) => tracing::info!(generation = %job.generation_id, "artifact committed"),
                    Err(e) => fail(pool, &job, &e).await,
                }
            }
        }
    }
    build.cleanup(&job, cfg);
}

/// None means interruption, which must not terminally fail the job.
async fn run_build<B: TaskBuild + 'static>(
    cfg: &WorkerConfig,
    build: &Arc<B>,
    job: &Job,
    stop: impl Future<Output = String>,
) -> Option<Result<BuildOutput, String>> {
    let abort = Arc::new(AtomicBool::new(false));
    let mut task = {
        let (cfg, strategy, job, abort) = (
            cfg.clone(),
            Arc::clone(build),
            job.clone(),
            Arc::clone(&abort),
        );
        tokio::task::spawn_blocking(move || strategy.build(&cfg, &job, &abort))
    };
    let outcome = tokio::select! {
        biased;
        reason = stop => {
            tracing::warn!(generation = %job.generation_id, %reason, "stopping build");
            None
        }
        result = &mut task => return Some(result.unwrap_or_else(|error| Err(error.to_string()))),
        () = sleep(*JOB_TIMEOUT) => Some(Err("build timeout".to_owned())),
    };
    // A dropped spawn_blocking handle does not stop the subprocess. Wait for
    // its group to be killed and reaped before removing scratch or moving on.
    abort.store(true, Ordering::Relaxed);
    if let Err(error) = task.await {
        tracing::error!(%error, "interrupted build task failed to stop cleanly");
    }
    outcome
}

async fn publish(
    pool: &PgPool,
    cfg: &WorkerConfig,
    job: &Job,
    output: BuildOutput,
) -> Result<(), String> {
    for verifier in &output.verifiers {
        register_verifier(
            pool,
            job,
            &verifier.stage_key,
            &verifier.expected_answer,
            cfg.pepper,
        )
        .await?;
    }
    for download in upload_downloads(cfg, job, &output.downloads).await? {
        register_download_output(pool, job, &download).await?;
    }
    for instruction in &output.instructions {
        register_instruction_output(pool, job, instruction).await?;
    }
    complete(pool, job, &output.artifact_ref, &output.digest).await
}

async fn upload_downloads(
    cfg: &WorkerConfig,
    job: &Job,
    downloads: &[DownloadOutput],
) -> Result<Vec<UploadedDownload>, String> {
    download::validate_download_outputs(downloads).map_err(|error| error.to_string())?;
    if downloads.is_empty() {
        return Ok(Vec::new());
    }
    let storage = cfg
        .storage
        .as_ref()
        .ok_or_else(|| "download uploader is not configured".to_owned())?;
    let mut uploaded = Vec::with_capacity(downloads.len());
    for download in downloads {
        let object_ref = StorageConfig::object_name(job, download);
        upload_download(storage, download, &object_ref).await?;
        uploaded.push(UploadedDownload {
            output_key: download.output_key().to_owned(),
            download_name: download.download_name().to_owned(),
            media_type: download.media_type().to_owned(),
            object_ref,
            object_digest: download.digest().to_owned(),
            size_bytes: download.size_bytes(),
        });
    }
    Ok(uploaded)
}

async fn upload_download(
    storage: &StorageConfig,
    download: &DownloadOutput,
    object_name: &str,
) -> Result<(), String> {
    let url = storage.object_url(object_name)?;
    for attempt in 1..=STORAGE_UPLOAD_ATTEMPTS {
        let mut file = tokio::fs::File::open(download.path())
            .await
            .map_err(|e| format!("cannot open download '{}': {e}", download.output_key()))?;
        let metadata = file
            .metadata()
            .await
            .map_err(|e| format!("cannot stat download '{}': {e}", download.output_key()))?;
        if !metadata.is_file() || metadata.len() != download.size_bytes() {
            return Err(format!(
                "download '{}' changed after it was built",
                download.output_key()
            ));
        }
        let mut hasher = Sha256::new();
        let mut buffer = [0_u8; 64 * 1024];
        let mut hashed_bytes = 0_u64;
        loop {
            let read = file
                .read(&mut buffer)
                .await
                .map_err(|e| format!("cannot hash download '{}': {e}", download.output_key()))?;
            if read == 0 {
                break;
            }
            hashed_bytes += read as u64;
            if hashed_bytes > download.size_bytes() {
                return Err(format!(
                    "download '{}' changed after it was built",
                    download.output_key()
                ));
            }
            hasher.update(&buffer[..read]);
        }
        if hashed_bytes != download.size_bytes() {
            return Err(format!(
                "download '{}' changed after it was built",
                download.output_key()
            ));
        }
        let observed_digest = hasher
            .finalize()
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>();
        if observed_digest != download.digest() {
            return Err(format!(
                "download '{}' digest changed after it was built",
                download.output_key()
            ));
        }
        file.seek(SeekFrom::Start(0))
            .await
            .map_err(|e| format!("cannot rewind download '{}': {e}", download.output_key()))?;

        let response = storage
            .client
            .post(url.clone())
            .header("apikey", &storage.api_key)
            .bearer_auth(&storage.bearer_token)
            .header("x-upsert", "false")
            .header("cache-control", "max-age=31536000, immutable")
            .header(reqwest::header::CONTENT_TYPE, download.media_type())
            .header(reqwest::header::CONTENT_LENGTH, metadata.len())
            .body(reqwest::Body::wrap_stream(ReaderStream::new(file)))
            .send()
            .await;

        match response {
            Ok(response) if response.status().is_success() => return Ok(()),
            Ok(response) => {
                let status = response.status();
                let body = response.text().await.unwrap_or_default();
                if is_duplicate_upload(status, &body) {
                    // The key includes the expected content digest and objects
                    // are immutable. This is the normal retry after upload
                    // succeeded but output registration did not.
                    return Ok(());
                }
                if attempt < STORAGE_UPLOAD_ATTEMPTS
                    && (status.is_server_error() || matches!(status.as_u16(), 408 | 425 | 429))
                {
                    sleep(Duration::from_millis(250 * attempt as u64)).await;
                    continue;
                }
                return Err(format!(
                    "Storage upload '{}' failed with HTTP {}: {}",
                    download.output_key(),
                    status.as_u16(),
                    body.chars().take(300).collect::<String>()
                ));
            }
            Err(error) if attempt < STORAGE_UPLOAD_ATTEMPTS => {
                tracing::warn!(
                    output = %download.output_key(),
                    attempt,
                    error = %error,
                    "retrying Storage upload"
                );
                sleep(Duration::from_millis(250 * attempt as u64)).await;
            }
            Err(error) => {
                return Err(format!(
                    "Storage upload '{}' failed: {error}",
                    download.output_key()
                ));
            }
        }
    }
    Err(format!(
        "Storage upload '{}' exhausted retries",
        download.output_key()
    ))
}

fn is_duplicate_upload(status: reqwest::StatusCode, body: &str) -> bool {
    matches!(status.as_u16(), 400 | 409)
        && serde_json::from_str::<serde_json::Value>(body)
            .ok()
            .is_some_and(|value| {
                ["code", "error", "message"]
                    .iter()
                    .filter_map(|key| value.get(key).and_then(serde_json::Value::as_str))
                    .any(|value| {
                        value.eq_ignore_ascii_case("duplicate") || value.contains("exists")
                    })
            })
}

// PostgreSQL caps the lease at the managed run's deadline. Measure the budget
// on that same clock and anchor it before sending the request, so network and
// pool delays can only shorten our local, monotonic authorization.
fn lease_deadline(request_started: Instant, lease_ms: i64) -> Result<Instant, String> {
    if !(0..=i64::from(LEASE_SECONDS) * 1000).contains(&lease_ms) {
        return Err("invalid artifact build lease duration".into());
    }
    Ok(request_started + Duration::from_millis(lease_ms as u64).saturating_sub(STOP_MARGIN))
}

async fn watch_lease<F: Future<Output = Result<Instant, String>>>(
    mut deadline: Instant,
    mut renew: impl FnMut() -> F,
) -> String {
    while Instant::now() < deadline {
        // The last confirmed deadline also bounds an in-flight renewal.
        tokio::select! {
            biased;
            () = sleep_until(deadline) => break,
            result = async { sleep(RENEW_EVERY).await; renew().await } => {
                match result {
                    Ok(next) => deadline = next,
                    Err(error) => return format!("artifact lease renewal failed: {error}"),
                }
            }
        }
    }
    "artifact build lease expired".to_owned()
}

// Poll each batch at most once before sleeping. Resume after the last attempt
// so continuously busy tracks cannot starve tracks in other batches.
async fn claim_next<'a, T, F: Future<Output = Result<Option<T>, String>>>(
    versions: &'a [BuildableVersion],
    next: &mut usize,
    mut claim: impl FnMut(&'a [BuildableVersion]) -> F,
) -> Result<Option<T>, String> {
    let count = versions.len().div_ceil(MAX_BUILDABLE_VERSIONS);
    for _ in 0..count {
        let start = *next * MAX_BUILDABLE_VERSIONS;
        *next = (*next + 1) % count;
        let batch = &versions[start..versions.len().min(start + MAX_BUILDABLE_VERSIONS)];
        if let Some(job) = claim(batch).await? {
            return Ok(Some(job));
        }
    }
    Ok(None)
}

async fn claim_batch(
    pool: &PgPool,
    process: Uuid,
    buildable: &[BuildableVersion],
) -> Result<Option<ClaimedJob>, String> {
    let started = Instant::now();
    let row = sqlx::query(
        "select operation_id, claim,
            floor(extract(epoch from ((claim->>'lease_expires_at')::timestamptz - clock_timestamp())) * 1000)::bigint as lease_ms
         from private.claim_next_task_work($1, 'build_task_artifact', $2, $3)",
    )
    .bind(process)
    .bind(LEASE_SECONDS)
    .bind(sqlx::types::Json(buildable))
    .fetch_optional(pool)
    .await
    .map_err(|e| e.to_string())?;
    let Some(row) = row else {
        return Ok(None);
    };
    let deadline = lease_deadline(started, row.try_get("lease_ms").map_err(|e| e.to_string())?)?;
    let operation_id: Uuid = row.try_get("operation_id").map_err(|e| e.to_string())?;
    let claim: serde_json::Value = row.try_get("claim").map_err(|e| e.to_string())?;
    let lease_token = parse_claim_uuid(&claim, "lease_token")?;
    let generation_id = parse_claim_uuid(&claim, "generation_id")?;
    let input = sqlx::query(
        "select track_key, task_key, task_version, backend, source_digest
         from private.get_task_work_input($1, $2)
         where input_schema_version = 1 and generation_id = $3",
    )
    .bind(operation_id)
    .bind(lease_token)
    .bind(generation_id)
    .fetch_one(pool)
    .await
    .map_err(|e| e.to_string())?;
    let field = |key| input.try_get(key).map_err(|error| error.to_string());
    let task = LeasedTask {
        track_key: field("track_key")?,
        version: field("task_version")?,
        backend: field("backend")?,
        source_digest: field("source_digest")?,
    };
    let job = Job {
        managed_profile_id: claim
            .get("managed_profile_id")
            .map(|_| parse_claim_uuid(&claim, "managed_profile_id"))
            .transpose()?,
        operation_id,
        lease_token,
        generation_id,
        task_key: field("task_key")?,
    };
    Ok(Some(ClaimedJob {
        task,
        job,
        deadline,
    }))
}

fn parse_claim_uuid(claim: &serde_json::Value, key: &str) -> Result<Uuid, String> {
    let value = claim
        .get(key)
        .and_then(serde_json::Value::as_str)
        .ok_or_else(|| format!("claim omitted {key}"))?;
    value
        .parse()
        .map_err(|_| format!("claim contained an invalid {key}"))
}

async fn renew(pool: &PgPool, job: &Job) -> Result<Instant, String> {
    let started = Instant::now();
    let lease_ms: i64 = sqlx::query_scalar(
        "select floor(extract(epoch from (expires_at - clock_timestamp())) * 1000)::bigint
         from private.renew_task_artifact_build($1, $2, $3) as lease(expires_at)",
    )
    .bind(job.operation_id)
    .bind(job.lease_token)
    .bind(LEASE_SECONDS)
    .fetch_one(pool)
    .await
    .map_err(|e| e.to_string())?;
    lease_deadline(started, lease_ms)
}

async fn register_verifier(
    pool: &PgPool,
    job: &Job,
    stage_key: &str,
    expected_answer: &str,
    pepper: Uuid,
) -> Result<(), String> {
    sqlx::query("select 1 from private.register_generated_task_verifier($1, $2, $3, $4, $5)")
        .bind(job.operation_id)
        .bind(job.lease_token)
        .bind(stage_key)
        .bind(expected_answer)
        .bind(pepper)
        .execute(pool)
        .await
        .map(|_| ())
        .map_err(|e| e.to_string())
}

async fn register_download_output(
    pool: &PgPool,
    job: &Job,
    download: &UploadedDownload,
) -> Result<(), String> {
    let size_bytes = i64::try_from(download.size_bytes)
        .map_err(|_| format!("download '{}' is too large", download.output_key))?;
    sqlx::query(
        "select private.register_task_generation_output(
            $1, $2, $3, 'download', $4, $5, $6, $7, $8, null::jsonb
        )",
    )
    .bind(job.operation_id)
    .bind(job.lease_token)
    .bind(&download.output_key)
    .bind(&download.download_name)
    .bind(&download.media_type)
    .bind(&download.object_ref)
    .bind(&download.object_digest)
    .bind(size_bytes)
    .execute(pool)
    .await
    .map(|_| ())
    .map_err(|e| e.to_string())
}

async fn register_instruction_output(
    pool: &PgPool,
    job: &Job,
    instruction: &InstructionOutput,
) -> Result<(), String> {
    sqlx::query(
        "select private.register_task_generation_output(
            $1, $2, $3, 'instruction_data', null, null, null, null, null, $4
        )",
    )
    .bind(job.operation_id)
    .bind(job.lease_token)
    .bind(instruction.output_key())
    .bind(instruction.data())
    .execute(pool)
    .await
    .map(|_| ())
    .map_err(|e| e.to_string())
}

async fn complete(
    pool: &PgPool,
    job: &Job,
    artifact_ref: &str,
    digest: &str,
) -> Result<(), String> {
    sqlx::query("select 1 from private.complete_task_artifact_build($1, $2, $3, $4)")
        .bind(job.operation_id)
        .bind(job.lease_token)
        .bind(artifact_ref)
        .bind(digest)
        .execute(pool)
        .await
        .map(|_| ())
        .map_err(|e| e.to_string())
}

/// Best-effort: an expired lease already leaves the job to redelivery.
async fn fail(pool: &PgPool, job: &Job, reason: &str) {
    let reason: String = reason.chars().take(2000).collect();
    if let Err(e) = sqlx::query("select 1 from private.fail_task_artifact_build($1, $2, $3)")
        .bind(job.operation_id)
        .bind(job.lease_token)
        .bind(&reason)
        .execute(pool)
        .await
    {
        tracing::error!(%e, "fail_task_artifact_build failed; the DB will redeliver");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[tokio::test]
    async fn claims_rotate_between_busy_batches_and_check_all_before_idling() {
        let versions: Vec<_> = (0..513)
            .map(|index| BuildableVersion {
                track_key: format!("track-{index}"),
                task_key: "shared-task".into(),
                version: "1.0.0".into(),
            })
            .collect();
        let mut next = 0;
        for expected in [0, 256, 512, 0] {
            let claimed = claim_next(&versions, &mut next, |batch| {
                std::future::ready(Ok(Some(&batch[0])))
            })
            .await
            .unwrap();
            assert_eq!(claimed, Some(&versions[expected]));
        }
        let mut checked = Vec::new();
        let empty = claim_next(&versions, &mut next, |batch| {
            checked.push(batch.len());
            std::future::ready(Ok(None::<()>))
        })
        .await
        .unwrap();
        assert_eq!(empty, None);
        assert_eq!(checked, [256, 1, 256]);
        let claimed = claim_next(&[], &mut 0, |_| async {
            panic!("empty catalog must never claim a job");
        })
        .await
        .unwrap();
        assert_eq!(claimed, None::<()>);
    }

    #[tokio::test(start_paused = true)]
    async fn a_short_lease_includes_claim_latency_and_time_to_reap() {
        let started = Instant::now();
        let deadline = lease_deadline(started, 2_000).unwrap();
        tokio::time::advance(Duration::from_secs(1)).await;
        watch_lease(deadline, || async { panic!("no renewal before expiry") }).await;
        assert_eq!(started.elapsed(), Duration::from_secs(2) - STOP_MARGIN);
        assert!(lease_deadline(started, -1).is_err());
        assert!(lease_deadline(started, i64::MAX).is_err());
    }

    #[tokio::test(start_paused = true)]
    async fn a_renewal_can_extend_or_shorten_the_build_budget() {
        let started = Instant::now();
        let mut renewals = 0;
        watch_lease(started + RENEW_EVERY + Duration::from_secs(1), || {
            renewals += 1;
            let budget = if renewals == 1 { 300_000 } else { 1_000 };
            std::future::ready(lease_deadline(Instant::now(), budget))
        })
        .await;
        assert_eq!(renewals, 2);
        assert_eq!(
            started.elapsed(),
            2 * RENEW_EVERY + Duration::from_secs(1) - STOP_MARGIN
        );
    }

    #[tokio::test(start_paused = true)]
    async fn a_stalled_renewal_cannot_outlive_the_previous_lease() {
        let deadline = Instant::now() + RENEW_EVERY + Duration::from_secs(1);
        watch_lease(deadline, std::future::pending).await;
        assert_eq!(Instant::now(), deadline);
    }

    #[tokio::test(start_paused = true)]
    async fn a_failed_renewal_stops_the_build_immediately() {
        let started = Instant::now();
        let error = watch_lease(started + 2 * RENEW_EVERY, || async {
            Err("worker fenced".into())
        })
        .await;
        assert!(error.contains("worker fenced"));
        assert_eq!(started.elapsed(), RENEW_EVERY);
    }

    #[test]
    fn instruction_output_accepts_only_bounded_objects() {
        assert!(InstructionOutput::new("parameters", serde_json::json!({"port": 1337})).is_ok());
        assert!(InstructionOutput::new("parameters", serde_json::json!([1337])).is_err());
        assert!(InstructionOutput::new("../parameters", serde_json::json!({})).is_err());
        assert!(
            InstructionOutput::new(
                "parameters",
                serde_json::json!({"text": "x".repeat(MAX_INSTRUCTION_OUTPUT_BYTES)})
            )
            .is_err()
        );
    }

    async fn read_request(stream: &mut tokio::net::TcpStream) -> (String, Vec<u8>) {
        let mut received = Vec::new();
        let header_end = loop {
            let mut chunk = [0_u8; 4096];
            let read = stream.read(&mut chunk).await.unwrap();
            assert!(read > 0, "client closed before sending HTTP headers");
            received.extend_from_slice(&chunk[..read]);
            if let Some(position) = received.windows(4).position(|window| window == b"\r\n\r\n") {
                break position + 4;
            }
        };
        let headers = String::from_utf8(received[..header_end].to_vec()).unwrap();
        let content_length = headers
            .lines()
            .find_map(|line| {
                line.to_ascii_lowercase()
                    .strip_prefix("content-length: ")
                    .map(str::parse::<usize>)
            })
            .unwrap()
            .unwrap();
        while received.len() - header_end < content_length {
            let mut chunk = [0_u8; 4096];
            let read = stream.read(&mut chunk).await.unwrap();
            assert!(read > 0, "client closed before sending the request body");
            received.extend_from_slice(&chunk[..read]);
        }
        (
            headers,
            received[header_end..header_end + content_length].to_vec(),
        )
    }

    #[test]
    fn storage_object_names_are_canonical_and_strict() {
        let job = Job {
            managed_profile_id: None,
            operation_id: Uuid::nil(),
            lease_token: Uuid::nil(),
            generation_id: Uuid::parse_str("11111111-2222-3333-4444-555555555555").unwrap(),
            task_key: "task".to_owned(),
        };
        let output = DownloadOutput::new(
            "starter-files",
            "starter-files.tar.gz",
            "application/gzip",
            PathBuf::new(),
            "a".repeat(64),
            0,
        )
        .unwrap();
        assert_eq!(
            StorageConfig::object_name(&job, &output),
            format!("{}/starter-files/{}", job.generation_id, "a".repeat(64))
        );
        assert!(
            DownloadOutput::new(
                "../escape",
                "starter.tar.gz",
                "application/gzip",
                PathBuf::new(),
                "a".repeat(64),
                0,
            )
            .is_err()
        );
        assert!(
            DownloadOutput::new(
                "valid",
                "starter.tar.gz",
                "application/gzip",
                PathBuf::new(),
                "A".repeat(64),
                0,
            )
            .is_err()
        );
    }

    #[test]
    fn duplicate_detection_is_narrow() {
        assert!(is_duplicate_upload(
            reqwest::StatusCode::CONFLICT,
            r#"{"code":"Duplicate","message":"The resource already exists"}"#,
        ));
        assert!(is_duplicate_upload(
            reqwest::StatusCode::BAD_REQUEST,
            r#"{"message":"The resource already exists"}"#,
        ));
        assert!(!is_duplicate_upload(
            reqwest::StatusCode::BAD_REQUEST,
            r#"{"message":"invalid object name"}"#,
        ));
        assert!(!is_duplicate_upload(
            reqwest::StatusCode::INTERNAL_SERVER_ERROR,
            r#"{"code":"Duplicate"}"#,
        ));
    }

    #[tokio::test]
    async fn upload_retries_transient_failure_and_sends_scoped_headers() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let expected_body = b"immutable task artifact".to_vec();
        let server_body = expected_body.clone();
        let server = tokio::spawn(async move {
            for attempt in 0..2 {
                let (mut stream, _) = listener.accept().await.unwrap();
                let (headers, body) = read_request(&mut stream).await;
                assert!(headers.starts_with("POST /storage/v1/object/task-downloads/"));
                assert!(
                    headers
                        .to_ascii_lowercase()
                        .contains("apikey: public-key\r\n")
                );
                assert!(
                    headers
                        .to_ascii_lowercase()
                        .contains("authorization: bearer scoped-token\r\n")
                );
                assert!(headers.to_ascii_lowercase().contains("x-upsert: false\r\n"));
                assert!(
                    headers
                        .to_ascii_lowercase()
                        .contains("content-type: application/zip\r\n")
                );
                assert_eq!(body, server_body);
                let response = if attempt == 0 {
                    "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 5\r\nConnection: close\r\n\r\nretry"
                } else {
                    "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
                };
                stream.write_all(response.as_bytes()).await.unwrap();
            }
        });

        let path = std::env::temp_dir().join(format!("ainigma-upload-test-{}", Uuid::new_v4()));
        fs::write(&path, &expected_body).unwrap();
        let digest = Sha256::digest(&expected_body)
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>();
        let cfg = WorkerConfig {
            shutdown: CancellationToken::new(),
            db_url: "postgresql://unused".to_owned(),
            pepper: Uuid::nil(),
            workdir: std::env::temp_dir(),
            storage: Some(
                StorageConfig::new(
                    &format!("http://{address}"),
                    "public-key".to_owned(),
                    "scoped-token".to_owned(),
                )
                .unwrap(),
            ),
        };
        let job = Job {
            managed_profile_id: None,
            operation_id: Uuid::nil(),
            lease_token: Uuid::nil(),
            generation_id: Uuid::new_v4(),
            task_key: "task".to_owned(),
        };
        let result = upload_downloads(
            &cfg,
            &job,
            &[DownloadOutput::new(
                "archive",
                "task-files.zip",
                "application/zip",
                path.clone(),
                digest.clone(),
                expected_body.len() as u64,
            )
            .unwrap()],
        )
        .await
        .unwrap();
        server.await.unwrap();
        fs::remove_file(path).unwrap();
        assert_eq!(result.len(), 1);
        assert_eq!(
            result[0].object_ref,
            format!("{}/archive/{digest}", job.generation_id)
        );
    }
}
