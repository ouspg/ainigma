//! Generic durable artifact-builder worker engine.
//!
//! Claims `build_assignment_artifact` jobs from PostgreSQL as a dedicated
//! worker login and drives each through a pluggable [`AssignmentBuild`]:
//! a fail-closed gate, a lease-renewed blocking build, verifier
//! registration, and a digest-pinned commit — or a best-effort fail.
//!
//! Durability: the DB fences every step (operation lease + process
//! generation). A crash mid-build just expires the lease; the next process
//! generation fences the predecessor and recovers the job. Per-job
//! idempotency (same input → same output; idempotent RPCs for identical
//! input) is the strategy's contract, not the engine's.
//!
//! [`configured::ConfiguredAssignmentBuild`] executes validated TOML
//! assignments through one shell-entrypoint protocol. The worker binary loads
//! that TOML at startup; no track is compiled into it.

pub mod configured;
pub mod contract;
mod download;

pub use download::{
    DownloadOutput, DownloadOutputError, MAX_DOWNLOAD_OUTPUTS, MAX_DOWNLOAD_SIZE_BYTES,
    MAX_TOTAL_DOWNLOAD_SIZE_BYTES,
};

use sha2::{Digest, Sha256};
use sqlx::Row;
use sqlx::postgres::{PgPool, PgPoolOptions};
use std::io::SeekFrom;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use tokio::io::{AsyncReadExt, AsyncSeekExt};
use tokio::time::{Duration, sleep};
use tokio_util::io::ReaderStream;
use uuid::Uuid;

/// Operation lease duration (s); the DB allows 30..=3600.
const LEASE_SECONDS: i32 = 300;
/// Idle claim polling interval.
const POLL_SECONDS: u64 = 15;
/// Lease renewal cadence during a build.
const RENEW_EVERY: Duration = Duration::from_secs(60);
/// Hard bound on one blocking build; a timeout aborts, the DB redelivers.
const JOB_TIMEOUT: Duration = Duration::from_secs(45 * 60);
const STORAGE_REQUEST_TIMEOUT: Duration = Duration::from_secs(2 * 60);
const STORAGE_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const STORAGE_UPLOAD_ATTEMPTS: usize = 3;
const DOWNLOAD_BUCKET: &str = "assignment-downloads";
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
}

impl WorkerConfig {
    /// Construct a worker without downloadable-file storage.
    pub fn new(db_url: String, pepper: Uuid, workdir: PathBuf) -> Self {
        Self {
            db_url,
            pepper,
            workdir,
            storage: None,
        }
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

/// One claimed job: the operation, its lease token, the assignment
/// generation.
#[derive(Clone)]
pub struct Job {
    pub operation_id: Uuid,
    pub lease_token: Uuid,
    pub generation_id: Uuid,
    /// Assignment contract selected by the immutable generation input.
    pub assignment_key: String,
}

/// One generated verifier: subpart key and expected answer (never log the
/// answer).
#[derive(Clone)]
pub struct Verifier {
    pub subpart_key: String,
    pub expected_answer: String,
}

/// An immutable JSON object exposed by the participant output API. Its shape is
/// assignment-specific; the database enforces the same 64 KiB object limit.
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

/// One assignment version a deployed contract builds. The worker declares the
/// list on every claim; the database hands it only published versions with the
/// same major that are not newer (`private.assignment_version_compatible`).
#[derive(Clone, Debug, Eq, PartialEq, serde::Serialize)]
pub struct BuildableVersion {
    pub track_key: String,
    pub assignment_key: String,
    pub version: String,
}

/// A build strategy for the engine.
pub trait AssignmentBuild: Send + Sync {
    /// The assignment versions declared on every claim.
    fn buildable(&self) -> Vec<BuildableVersion>;
    /// Fail-closed gate: `Err(reason)` fails the job without building.
    fn gate<'a>(
        &'a self,
        pool: &'a PgPool,
        job: &'a Job,
    ) -> impl std::future::Future<Output = Result<(), String>> + Send + 'a;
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

/// The worker loop: start the process generation (fencing the predecessor),
/// then claim and process jobs until the process is killed (the DB
/// recovers what it leaves).
pub async fn run_worker<B: AssignmentBuild + 'static>(
    cfg: WorkerConfig,
    build: Arc<B>,
) -> Result<(), Box<dyn std::error::Error>> {
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .connect(&cfg.db_url)
        .await?;
    let process_generation = Uuid::new_v4();
    sqlx::query("select 1 from private.start_worker_process($1)")
        .bind(process_generation)
        .execute(&pool)
        .await?;
    tracing::info!(%process_generation, "artifact builder started");
    let buildable = build.buildable();
    loop {
        match claim_next(&pool, process_generation, &buildable).await {
            Err(e) => {
                tracing::warn!(%e, "claim failed; retrying");
                sleep(Duration::from_secs(POLL_SECONDS)).await;
            }
            Ok(None) => sleep(Duration::from_secs(POLL_SECONDS)).await,
            Ok(Some(job)) => process(&pool, &cfg, &build, job).await,
        }
    }
}

/// Start one fenced worker process, claim at most one job, and return whether
/// work was claimed. Useful for supervised one-shot deployments and end-to-end
/// tests; it uses the same claim/build/upload/commit path as [`run_worker`].
pub async fn run_worker_once<B: AssignmentBuild + 'static>(
    cfg: WorkerConfig,
    build: Arc<B>,
) -> Result<bool, Box<dyn std::error::Error>> {
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .connect(&cfg.db_url)
        .await?;
    let process_generation = Uuid::new_v4();
    sqlx::query("select 1 from private.start_worker_process($1)")
        .bind(process_generation)
        .execute(&pool)
        .await?;
    let Some(job) = claim_next(&pool, process_generation, &build.buildable()).await? else {
        return Ok(false);
    };
    process(&pool, &cfg, &build, job).await;
    Ok(true)
}

async fn process<B: AssignmentBuild + 'static>(
    pool: &PgPool,
    cfg: &WorkerConfig,
    build: &Arc<B>,
    job: Job,
) {
    if let Err(e) = build.gate(pool, &job).await {
        fail(pool, &job, &e).await;
        return;
    }
    // Renew the lease while the long blocking build runs; a lost lease
    // aborts the build before any commit.
    let aborted = Arc::new(AtomicBool::new(false));
    let renewer = {
        let (pool, abort, renew_job) = (pool.clone(), Arc::clone(&aborted), job.clone());
        tokio::spawn(async move {
            loop {
                sleep(RENEW_EVERY).await;
                if abort.load(Ordering::Relaxed) {
                    break;
                }
                if renew(&pool, &renew_job).await.is_err() {
                    abort.store(true, Ordering::Relaxed);
                }
            }
        })
    };
    let built: Result<BuildOutput, String> = {
        let (cfg, strategy, abort, build_job) = (
            cfg.clone(),
            Arc::clone(build),
            Arc::clone(&aborted),
            job.clone(),
        );
        let mut future =
            tokio::task::spawn_blocking(move || strategy.build(&cfg, &build_job, &abort));
        match tokio::time::timeout(JOB_TIMEOUT, &mut future).await {
            Ok(Ok(Ok(output))) => Ok(output),
            Ok(Ok(Err(join_error))) => Err(join_error.to_string()),
            Ok(Err(join_error)) => Err(join_error.to_string()),
            Err(_) => {
                aborted.store(true, Ordering::Relaxed);
                // spawn_blocking cannot be cancelled by dropping its handle.
                // Wait for the strategy to stop its process group before
                // cleaning scratch or claiming another job.
                if let Err(error) = future.await {
                    tracing::error!(%error, "timed-out build task failed to stop cleanly");
                }
                Err("build timeout".to_owned())
            }
        }
    };
    match built {
        Err(reason) => fail(pool, &job, &reason).await,
        Ok(_) if aborted.load(Ordering::Relaxed) => {
            fail(pool, &job, "lease lost or build timeout").await;
        }
        Ok(output) => {
            let mut error = String::new();
            for verifier in &output.verifiers {
                if let Err(e) = register_verifier(
                    pool,
                    &job,
                    &verifier.subpart_key,
                    &verifier.expected_answer,
                    cfg.pepper,
                )
                .await
                {
                    error = e;
                    break;
                }
            }
            if error.is_empty() {
                match upload_downloads(cfg, &job, &output.downloads).await {
                    Ok(uploaded) => {
                        for download in uploaded {
                            if let Err(e) = register_download_output(pool, &job, &download).await {
                                error = e;
                                break;
                            }
                        }
                    }
                    Err(e) => error = e,
                }
            }
            if error.is_empty() {
                for instruction in &output.instructions {
                    if let Err(e) = register_instruction_output(pool, &job, instruction).await {
                        error = e;
                        break;
                    }
                }
            }
            if error.is_empty() {
                match complete(pool, &job, &output.artifact_ref, &output.digest).await {
                    Ok(()) => tracing::info!(generation = %job.generation_id, "artifact committed"),
                    Err(e) => error = e,
                }
            }
            if !error.is_empty() {
                fail(pool, &job, &error).await;
            }
        }
    }
    // Keep the lease renewal task alive through private-file upload and output
    // registration; those steps are network-bound.
    renewer.abort();
    build.cleanup(&job, cfg);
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

async fn claim_next(
    pool: &PgPool,
    process: Uuid,
    buildable: &[BuildableVersion],
) -> Result<Option<Job>, String> {
    let row = sqlx::query(
        "select operation_id, claim from private.claim_next_assignment_work($1, 'build_assignment_artifact', $2, $3)",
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
    let operation_id: Uuid = row.try_get("operation_id").map_err(|e| e.to_string())?;
    let claim: serde_json::Value = row.try_get("claim").map_err(|e| e.to_string())?;
    let lease_token = parse_claim_uuid(&claim, "lease_token")?;
    let generation_id = parse_claim_uuid(&claim, "generation_id")?;
    let assignment =
        sqlx::query("select assignment_key from private.get_assignment_work_input($1, $2)")
            .bind(operation_id)
            .bind(lease_token)
            .fetch_one(pool)
            .await
            .map_err(|e| e.to_string())?;
    let assignment_key: String = assignment
        .try_get("assignment_key")
        .map_err(|e| e.to_string())?;
    Ok(Some(Job {
        operation_id,
        lease_token,
        generation_id,
        assignment_key,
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

async fn renew(pool: &PgPool, job: &Job) -> Result<(), String> {
    sqlx::query("select 1 from private.renew_assignment_artifact_build($1, $2, $3)")
        .bind(job.operation_id)
        .bind(job.lease_token)
        .bind(LEASE_SECONDS)
        .execute(pool)
        .await
        .map(|_| ())
        .map_err(|e| e.to_string())
}

async fn register_verifier(
    pool: &PgPool,
    job: &Job,
    subpart_key: &str,
    expected_answer: &str,
    pepper: Uuid,
) -> Result<(), String> {
    sqlx::query("select 1 from private.register_generated_assignment_verifier($1, $2, $3, $4, $5)")
        .bind(job.operation_id)
        .bind(job.lease_token)
        .bind(subpart_key)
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
        "select private.register_assignment_generation_output(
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
        "select private.register_assignment_generation_output(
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
    sqlx::query("select 1 from private.complete_assignment_artifact_build($1, $2, $3, $4)")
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
    if let Err(e) = sqlx::query("select 1 from private.fail_assignment_artifact_build($1, $2, $3)")
        .bind(job.operation_id)
        .bind(job.lease_token)
        .bind(&reason)
        .execute(pool)
        .await
    {
        tracing::error!(%e, "fail_assignment_artifact_build failed; the DB will redeliver");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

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
            operation_id: Uuid::nil(),
            lease_token: Uuid::nil(),
            generation_id: Uuid::parse_str("11111111-2222-3333-4444-555555555555").unwrap(),
            assignment_key: "assignment".to_owned(),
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
        let expected_body = b"immutable assignment artifact".to_vec();
        let server_body = expected_body.clone();
        let server = tokio::spawn(async move {
            for attempt in 0..2 {
                let (mut stream, _) = listener.accept().await.unwrap();
                let (headers, body) = read_request(&mut stream).await;
                assert!(headers.starts_with("POST /storage/v1/object/assignment-downloads/"));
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
            operation_id: Uuid::nil(),
            lease_token: Uuid::nil(),
            generation_id: Uuid::new_v4(),
            assignment_key: "assignment".to_owned(),
        };
        let result = upload_downloads(
            &cfg,
            &job,
            &[DownloadOutput::new(
                "archive",
                "assignment-files.zip",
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
