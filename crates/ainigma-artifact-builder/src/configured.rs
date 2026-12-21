//! A reusable task builder driven only by the validated TOML contract.
//! Entrypoints are trusted track files; no per-task Rust dispatch exists.

use crate::contract::{
    AnswerSource, Builder, OutputContract, TaskBackend, TaskBuildContract, TaskContract,
};
use crate::source::{Catalog, RangeSource};
use crate::{
    BuildOutput, BuildableVersion, DownloadOutput, InstructionOutput, Job, LeasedTask,
    MAX_DOWNLOAD_SIZE_BYTES, MAX_TOTAL_DOWNLOAD_SIZE_BYTES, TaskBuild, Verifier, WorkerCatalog,
    WorkerConfig,
};
use hmac::{Hmac, KeyInit, Mac};
use serde::de::{self, MapAccess, Visitor};
use serde::{Deserialize, Deserializer};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::fd::OwnedFd;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitStatus, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use crate::MAX_INSTRUCTION_OUTPUT_BYTES;

/// Teaching diagnostics have a fixed size. Managed builds suppress private
/// output entirely, since an excerpt can contain part of a seed or flag.
const ENTRYPOINT_OUTPUT_LIMIT: usize = 8 * 1024;
const ENTRYPOINT_JOURNAL_LINES: usize = 8;
const ENTRYPOINT_REASON_LINES: usize = 3;
const ENTRYPOINT_REASON_LINE_CHARS: usize = 300;
const ENTRYPOINT_MISSING_PATH_LIMIT: usize = 3;
const MAX_GENERATED_ANSWERS_BYTES: usize = 16 * 1024;
const MAX_GENERATED_ANSWER_BYTES: usize = 128;

enum StderrPolicy<'a> {
    RedactFlags(&'a [String]),
    Suppress { builder_answers: bool },
    Inherit { builder_answers: bool },
}

impl StderrPolicy<'_> {
    fn builder_answers(&self) -> bool {
        match self {
            Self::RedactFlags(_) => false,
            Self::Suppress { builder_answers } | Self::Inherit { builder_answers } => {
                *builder_answers
            }
        }
    }
}

/// Who may see what an entrypoint prints to standard error.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum EntrypointStderr {
    /// Discard diagnostics for managed jobs and generated answer keys.
    /// Other teaching builds redact their known flags.
    Private,
    /// A local generation from a throwaway secret: passed through unchanged.
    Inherit,
}

/// Reject duplicate JSON keys before any answer can become a verifier.
struct GeneratedAnswers(BTreeMap<String, String>);

impl<'de> Deserialize<'de> for GeneratedAnswers {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct AnswersVisitor;

        impl<'de> Visitor<'de> for AnswersVisitor {
            type Value = GeneratedAnswers;

            fn expecting(&self, formatter: &mut fmt::Formatter) -> fmt::Result {
                formatter.write_str("a JSON object of stage answers")
            }

            fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<Self::Value, M::Error> {
                let mut answers = BTreeMap::new();
                while let Some((key, value)) = map.next_entry::<String, String>()? {
                    if answers.insert(key, value).is_some() {
                        return Err(de::Error::custom("duplicate answer key"));
                    }
                }
                Ok(GeneratedAnswers(answers))
            }
        }

        deserializer.deserialize_map(AnswersVisitor)
    }
}

enum Sources {
    Teaching(PathBuf),
    Range(RangeSource),
}

pub struct ConfiguredTaskBuild {
    contract: TaskBuildContract,
    secret: Arc<[u8]>,
    sources: Sources,
}

impl ConfiguredTaskBuild {
    /// Validate the complete catalog and snapshot its declared inputs before
    /// the worker can fence the current process or publish any inventory.
    pub fn discover(root: &Path, secret: Vec<u8>) -> Result<BTreeMap<String, Self>, String> {
        let secret = Self::secret(secret)?;
        let (tracks, _) = RangeSource::discover(root)?;
        Ok(Self::range_builds(tracks, &secret))
    }

    /// Keep a revision loader only for committed Git catalogs. Plain directories
    /// and explicit contracts serve their original in-memory snapshot.
    pub fn discover_worker(root: &Path, secret: Vec<u8>) -> Result<WorkerCatalog<Self>, String> {
        let secret = Self::secret(secret)?;
        let (tracks, repo) = RangeSource::discover(root)?;
        let mut catalog = WorkerCatalog::from(Self::range_builds(tracks, &secret));
        if let Some(repo) = repo {
            catalog.history = Some(Arc::new(move |track, revision, stop| {
                let (contract, source) = repo
                    .at_revision(revision, stop)?
                    .remove(track)
                    .ok_or("published track is absent from the pinned commit")?;
                Ok(Self {
                    contract,
                    secret: Arc::clone(&secret),
                    sources: Sources::Range(source),
                })
            }));
        }
        Ok(catalog)
    }

    fn range_builds(tracks: Catalog, secret: &Arc<[u8]>) -> BTreeMap<String, Self> {
        tracks
            .into_iter()
            .map(|(key, (contract, source))| {
                let build = Self {
                    contract,
                    secret: Arc::clone(secret),
                    sources: Sources::Range(source),
                };
                (key, build)
            })
            .collect()
    }

    pub fn for_worker(
        contract: TaskBuildContract,
        secret: Vec<u8>,
        project_root: PathBuf,
        contract_path: &Path,
    ) -> Result<Self, String> {
        if !contract.is_range() {
            return Self::new(contract, secret, project_root);
        }
        let source = RangeSource::load(&contract, contract_path, &project_root)?;
        Ok(Self {
            contract,
            secret: Self::secret(secret)?,
            sources: Sources::Range(source),
        })
    }

    pub fn new(
        contract: TaskBuildContract,
        secret: Vec<u8>,
        project_root: PathBuf,
    ) -> Result<Self, String> {
        if contract.is_range() {
            return Err("range tasks require a registered source snapshot".to_owned());
        }
        let root = project_root
            .canonicalize()
            .map_err(|error| format!("cannot resolve project root: {error}"))?;
        if !root.is_dir() {
            return Err("project root is not a directory".to_owned());
        }
        Ok(Self {
            contract,
            secret: Self::secret(secret)?,
            sources: Sources::Teaching(root),
        })
    }

    fn secret(secret: Vec<u8>) -> Result<Arc<[u8]>, String> {
        if secret.len() < 32 {
            return Err("FLAG_SALT must contain at least 32 bytes".to_owned());
        }
        Ok(secret.into())
    }

    fn task(&self, job: &Job) -> Result<&TaskContract, String> {
        self.contract
            .task(&job.task_key)
            .ok_or_else(|| format!("task '{}' is not in the worker contract", job.task_key))
    }

    fn scratch(&self, workdir: &Path, job: &Job) -> PathBuf {
        let scratch_id = hex(&derive_bytes(
            &self.secret,
            b"task-scratch-id-v1",
            &[job.generation_id.as_bytes(), job.lease_token.as_bytes()],
        ));
        workdir
            .join(job.generation_id.simple().to_string())
            .join(scratch_id)
    }

    fn create_scratch(&self, workdir: &Path, job: &Job) -> Result<PathBuf, String> {
        let parent = workdir.join(job.generation_id.simple().to_string());
        fs::create_dir_all(&parent)
            .map_err(|error| format!("cannot create build directory: {error}"))?;
        fs::set_permissions(&parent, fs::Permissions::from_mode(0o700))
            .map_err(|error| error.to_string())?;
        let scratch = self.scratch(workdir, job);
        fs::create_dir(&scratch)
            .map_err(|error| format!("cannot create fresh build scratch: {error}"))?;
        fs::set_permissions(&scratch, fs::Permissions::from_mode(0o700))
            .map_err(|error| error.to_string())?;
        scratch.canonicalize().map_err(|error| error.to_string())
    }

    /// Runs one task's entrypoint in a fresh scratch directory under
    /// `workdir` and collects its declared outputs. The scratch directory is
    /// left in place; the worker removes it in [`TaskBuild::cleanup`].
    pub fn build_in(
        &self,
        workdir: &Path,
        job: &Job,
        abort: &AtomicBool,
        stderr: EntrypointStderr,
    ) -> Result<BuildOutput, String> {
        let task = self.task(job)?;
        let build = task.build().ok_or("static tasks have no build job")?;
        if abort.load(Ordering::Relaxed) {
            return Err("build lease was lost".to_owned());
        }

        let scratch = self.create_scratch(workdir, job)?;
        let _guard = lock_build_directory(workdir, abort)?;
        let outputs_dir = scratch.join("outputs");
        let flags_dir = scratch.join("flags");
        fs::create_dir(&outputs_dir).map_err(|error| error.to_string())?;
        fs::create_dir(&flags_dir).map_err(|error| error.to_string())?;
        let seed = hex(&derive_bytes(
            &self.secret,
            b"task-build-seed-v1",
            &[job.generation_id.as_bytes(), task.key().as_bytes()],
        ));
        let seed_file = scratch.join("seed");
        write_private_file(&seed_file, seed.as_bytes())?;

        let has_builder_answers = task
            .stages()
            .iter()
            .any(|stage| stage.source() == AnswerSource::Builder);
        let mut derived_flags = BTreeMap::new();
        let mut redactions = Vec::with_capacity(task.stages().len());
        for stage in task.stages() {
            if stage.source() == AnswerSource::PureRandom {
                let (scope, domain, length) = match job.managed_profile_id {
                    Some(profile) => (profile, b"range-flag-v1".as_slice(), 64),
                    None => (job.generation_id, b"task-flag-v1".as_slice(), 32),
                };
                let bytes = derive_bytes(
                    &self.secret,
                    domain,
                    &[
                        scope.as_bytes(),
                        task.key().as_bytes(),
                        stage.key().as_bytes(),
                    ],
                );
                let flag = format!("flag{{{}}}", &hex(&bytes)[..length]);
                write_private_file(&flags_dir.join(stage.key()), flag.as_bytes())?;
                redactions.push(flag.clone());
                derived_flags.insert(stage.key(), flag);
            }
        }

        let directory = match &self.sources {
            Sources::Teaching(root) => root
                .join(build.directory())
                .canonicalize()
                .map_err(|error| format!("cannot resolve task build directory: {error}"))?,
            Sources::Range(source) => {
                let directory = scratch.join("source");
                source.materialize(task.key(), &directory)?;
                directory
            }
        };
        if !directory.is_dir() {
            return Err("task build directory is not a directory".to_owned());
        }
        let Builder::Shell(shell) = build.builder();
        let entrypoint = directory
            .join(shell.entrypoint())
            .canonicalize()
            .map_err(|error| format!("cannot resolve task entrypoint: {error}"))?;
        if !entrypoint.starts_with(&directory) || !entrypoint.is_file() {
            return Err("task entrypoint must be a file inside its build directory".to_owned());
        }
        run_entrypoint(
            &directory,
            &entrypoint,
            &scratch,
            job,
            build.parameters(),
            match stderr {
                _ if job.managed_profile_id.is_some() => StderrPolicy::Suppress {
                    builder_answers: has_builder_answers,
                },
                EntrypointStderr::Inherit => StderrPolicy::Inherit {
                    builder_answers: has_builder_answers,
                },
                EntrypointStderr::Private if has_builder_answers => StderrPolicy::Suppress {
                    builder_answers: true,
                },
                EntrypointStderr::Private => StderrPolicy::RedactFlags(&redactions),
            },
            abort,
        )?;
        if abort.load(Ordering::Relaxed) {
            return Err("build lease was lost".to_owned());
        }

        let generated_answers = if has_builder_answers {
            let path = safe_output_file(&scratch, "answers.json")?;
            let bytes = read_bounded(&path, MAX_GENERATED_ANSWERS_BYTES)?;
            let GeneratedAnswers(answers) = serde_json::from_slice(&bytes).map_err(|_| {
                "generated answers must be a JSON object of string values".to_owned()
            })?;
            let expected = task
                .stages()
                .iter()
                .filter(|stage| stage.source() == AnswerSource::Builder)
                .map(|stage| stage.key())
                .collect::<Vec<_>>();
            if answers.len() != expected.len()
                || expected.iter().any(|key| !answers.contains_key(*key))
                || answers
                    .values()
                    .any(|answer| answer.is_empty() || answer.len() > MAX_GENERATED_ANSWER_BYTES)
            {
                return Err("generated answers do not match the declared stages".to_owned());
            }
            answers
        } else {
            BTreeMap::new()
        };
        let verifiers = task
            .stages()
            .iter()
            .map(|stage| Verifier {
                stage_key: stage.key().to_owned(),
                expected_answer: match stage.source() {
                    AnswerSource::PureRandom => derived_flags[stage.key()].clone(),
                    AnswerSource::Builder => generated_answers[stage.key()].clone(),
                },
            })
            .collect();

        let mut downloads = Vec::new();
        let mut download_bytes = 0_u64;
        let mut instructions = Vec::new();
        let mut image = None;
        for output in build.outputs() {
            let path = safe_output_file(&outputs_dir, output.path())?;
            match output {
                OutputContract::Resource {
                    key,
                    name,
                    media_type,
                    ..
                } => {
                    let size = fs::metadata(&path)
                        .map_err(|error| error.to_string())?
                        .len();
                    if size > MAX_DOWNLOAD_SIZE_BYTES {
                        return Err(format!("download '{key}' exceeds the file size limit"));
                    }
                    download_bytes = download_bytes
                        .checked_add(size)
                        .ok_or("download total size overflow")?;
                    if download_bytes > MAX_TOTAL_DOWNLOAD_SIZE_BYTES {
                        return Err("generation downloads exceed the total size limit".to_owned());
                    }
                    downloads.push(
                        DownloadOutput::new(
                            key,
                            name,
                            media_type,
                            path.clone(),
                            sha256_file(&path, abort)?,
                            size,
                        )
                        .map_err(|error| error.to_string())?,
                    );
                }
                OutputContract::Instance { .. } => {
                    let reference = read_bounded(&path, 72)?;
                    let reference = std::str::from_utf8(&reference)
                        .map_err(|_| "instance image reference must be UTF-8".to_owned())?
                        .trim();
                    let digest = reference
                        .strip_prefix("sha256:")
                        .ok_or("instance output must contain a sha256 Podman image ID")?;
                    if digest.len() != 64
                        || !digest
                            .bytes()
                            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
                    {
                        return Err("instance output has an invalid Podman image ID".to_owned());
                    }
                    if matches!(self.sources, Sources::Range(_)) {
                        verify_generation_image(digest, job, abort)?;
                    }
                    image = Some((reference.to_owned(), digest.to_owned()));
                }
                OutputContract::Readme { key, .. } => {
                    let text =
                        String::from_utf8(read_bounded(&path, MAX_INSTRUCTION_OUTPUT_BYTES)?)
                            .map_err(|_| "readme output must be UTF-8".to_owned())?;
                    instructions.push(InstructionOutput::new(
                        key,
                        serde_json::json!({"text": text}),
                    )?);
                }
                OutputContract::Meta { key, .. } => {
                    let value: serde_json::Value =
                        serde_json::from_slice(&read_bounded(&path, MAX_INSTRUCTION_OUTPUT_BYTES)?)
                            .map_err(|_| "meta output must be a JSON object".to_owned())?;
                    instructions.push(InstructionOutput::new(key, value)?);
                }
                OutputContract::Internal { .. } => {}
            }
        }
        let (artifact_ref, digest) = match task.backend() {
            TaskBackend::Artifact => {
                let digest = manifest_digest(task, &downloads, &instructions)?;
                (format!("generated://{}/{digest}", task.key()), digest)
            }
            TaskBackend::Instance => image.ok_or("instance build produced no image ID")?,
            TaskBackend::Static => {
                return Err("static task was queued for building".to_owned());
            }
        };
        Ok(BuildOutput {
            artifact_ref,
            digest,
            verifiers,
            downloads,
            instructions,
        })
    }
}

impl TaskBuild for ConfiguredTaskBuild {
    fn track_key(&self) -> &str {
        self.contract.track_key()
    }

    fn range_inventory(&self) -> Option<&serde_json::Value> {
        match &self.sources {
            Sources::Teaching(_) => None,
            Sources::Range(source) => Some(source.inventory()),
        }
    }

    fn buildable(&self) -> Vec<BuildableVersion> {
        self.contract
            .tasks()
            .iter()
            .filter(|task| task.backend() != TaskBackend::Static)
            .map(|task| BuildableVersion {
                track_key: self.contract.track_key().to_owned(),
                task_key: task.key().to_owned(),
                version: task.version().to_owned(),
            })
            .collect()
    }

    fn gate(&self, job: &Job, input: &LeasedTask, registered: Option<&str>) -> Result<(), String> {
        if input.track_key != self.contract.track_key() {
            return Err("claimed track differs from worker contract".into());
        }
        let task = self.task(job)?;
        if task.backend() == TaskBackend::Static || input.backend != task.backend().as_str() {
            return Err(format!(
                "task '{}' does not match the published backend",
                task.key()
            ));
        }
        if job.managed_profile_id.is_some() != self.contract.is_range()
            || self.contract.is_range() != registered.is_some()
        {
            return Err("claimed job has the wrong delivery scope".into());
        }
        if let Some(expected) = registered
            && (task.version() != input.version || expected != input.source_digest)
        {
            return Err("managed task differs from the registered source contract".into());
        }
        Ok(())
    }

    fn build(
        &self,
        cfg: &WorkerConfig,
        job: &Job,
        abort: &AtomicBool,
    ) -> Result<BuildOutput, String> {
        self.build_in(&cfg.workdir, job, abort, EntrypointStderr::Private)
    }

    fn cleanup(&self, job: &Job, cfg: &WorkerConfig) {
        let scratch = self.scratch(&cfg.workdir, job);
        if let Err(error) = fs::remove_dir_all(&scratch)
            && error.kind() != std::io::ErrorKind::NotFound
        {
            tracing::warn!(generation = %job.generation_id, %error, "could not remove build scratch");
        }
        if let Some(parent) = scratch.parent() {
            // Other leases may still have scratch directories here. Remove
            // this parent only when it is empty.
            let _ = fs::remove_dir(parent);
        }
    }
}

// The host's Podman prune takes an exclusive flock on WORKDIR. Cover the
// whole entrypoint, including gaps between Podman calls. The worker cancels
// this wait on shutdown or lease loss. Standalone builds have no lease.
fn lock_build_directory(workdir: &Path, abort: &AtomicBool) -> Result<File, String> {
    let directory = File::open(workdir).map_err(|error| error.to_string())?;
    let deadline = Instant::now() + *crate::JOB_TIMEOUT;
    loop {
        if abort.load(Ordering::Relaxed) {
            return Err("build lease was lost".into());
        }
        match directory.try_lock_shared() {
            Ok(()) => return Ok(directory),
            Err(fs::TryLockError::WouldBlock) if Instant::now() < deadline => {
                thread::sleep(Duration::from_millis(50));
            }
            Err(error) => return Err(format!("cannot lock build directory: {error}")),
        }
    }
}

fn run_entrypoint(
    directory: &Path,
    entrypoint: &Path,
    scratch: &Path,
    job: &Job,
    parameters: &std::collections::BTreeMap<String, String>,
    stderr_policy: StderrPolicy<'_>,
    abort: &AtomicBool,
) -> Result<(), String> {
    let redactions = match stderr_policy {
        StderrPolicy::RedactFlags(flags) => flags,
        StderrPolicy::Suppress { .. } | StderrPolicy::Inherit { .. } => &[],
    };
    let mut command = Command::new("/bin/sh");
    command
        .arg(entrypoint)
        .current_dir(directory)
        .env_clear()
        .env("AINIGMA_OUTPUT_DIR", scratch.join("outputs"))
        .env("AINIGMA_FLAGS_DIR", scratch.join("flags"))
        .env("AINIGMA_SEED_FILE", scratch.join("seed"))
        .env("AINIGMA_GENERATION_ID", job.generation_id.to_string())
        .env("AINIGMA_ASSIGNMENT_KEY", &job.task_key)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        // Generator-produced answers are not known until the entrypoint exits,
        // so its stderr cannot safely be logged or used as a terminal reason.
        .stderr(match stderr_policy {
            StderrPolicy::RedactFlags(_) => Stdio::piped(),
            StderrPolicy::Suppress { .. } => Stdio::null(),
            StderrPolicy::Inherit { .. } => Stdio::inherit(),
        });
    if stderr_policy.builder_answers() {
        command.env("AINIGMA_ANSWERS_FILE", scratch.join("answers.json"));
    }
    for (key, value) in parameters {
        command.env(format!("AINIGMA_PARAM_{key}"), value);
    }
    let (status, captured) = run_build_command(command, abort, *crate::JOB_TIMEOUT)?;
    if status.success() {
        return Ok(());
    }
    let tail = captured_output(&captured, redactions);
    // Managed builds have no public stderr. Keep the failure traceable anyway.
    tracing::error!(
        generation = %job.generation_id,
        task = %job.task_key,
        %status,
        output = %output_excerpt(&tail, ENTRYPOINT_JOURNAL_LINES, false),
        "task entrypoint failed"
    );
    let missing_path = if matches!(status.code(), Some(126 | 127)) {
        missing_path_entries(std::env::var_os("PATH").as_deref())
    } else {
        Vec::new()
    };
    if !missing_path.is_empty() {
        tracing::error!(
            %status,
            missing_path = %missing_path.join(":"),
            "task entrypoint PATH contains missing directories"
        );
    }
    Err(entrypoint_failure_message(status, &tail, &missing_path))
}

// Inspect the exact local image before registering a verifier. A shared base,
// another generation's output, and a made-up ID must all fail here.
fn verify_generation_image(digest: &str, job: &Job, abort: &AtomicBool) -> Result<(), String> {
    let mut command = Command::new("podman");
    command
        .env_clear()
        .args([
            "image",
            "inspect",
            "--format",
            r#"{{.Id}} {{index .Labels "io.ainigma.generation"}} {{len .RootFS.Layers}}"#,
            &format!("sha256:{digest}"),
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    let (status, captured) = run_build_command(command, abort, Duration::from_secs(15))?;
    if !status.success() {
        tracing::error!(generation = %job.generation_id, %status, "Podman image inspection failed");
        return Err(format!("Podman image inspection failed with {status}"));
    }
    if captured.len() > ENTRYPOINT_OUTPUT_LIMIT || !generation_image_matches(&captured, digest, job)
    {
        return Err("instance image does not match the leased generation".into());
    }
    Ok(())
}

fn generation_image_matches(output: &[u8], digest: &str, job: &Job) -> bool {
    let Ok(value) = std::str::from_utf8(output) else {
        return false;
    };
    let mut fields = value.split_ascii_whitespace();
    let (Some(id), Some(generation), Some(layers)) = (fields.next(), fields.next(), fields.next())
    else {
        return false;
    };
    fields.next().is_none()
        && id.strip_prefix("sha256:").unwrap_or(id) == digest
        && generation == job.generation_id.to_string()
        && layers.parse::<u32>().is_ok_and(|count| count > 0)
}

/// Run one child with at most one captured stream. Read a bounded tail in
/// nonblocking mode so even an inherited pipe cannot keep a lease alive.
fn run_build_command(
    mut command: Command,
    abort: &AtomicBool,
    timeout: Duration,
) -> Result<(ExitStatus, Vec<u8>), String> {
    // Pass only the host settings needed by Podman, Nix and the compiler. The
    // database URL, Storage token and flag salt never enter task processes.
    // CONTAINERS_CONF carries the deployment's container engine settings;
    // without it Podman uses the default systemd cgroup manager, which cannot
    // reach a user session from a system unit, and crun then fails every
    // container start with "sd-bus call: Permission denied".
    // Both builds and image inspection need the sandbox worker's storage driver.
    for key in [
        "PATH",
        "HOME",
        "USER",
        "LOGNAME",
        "TMPDIR",
        "XDG_RUNTIME_DIR",
        "XDG_DATA_HOME",
        "XDG_CONFIG_HOME",
        "CONTAINERS_CONF",
        "CONTAINERS_STORAGE_CONF",
        "NIX_CONFIG",
        "EXTRA_PLATFORMS",
    ] {
        if let Some(value) = std::env::var_os(key) {
            command.env(key, value);
        }
    }
    command.process_group(0);
    // Materializing sources or reading outputs may have consumed the lease.
    if abort.load(Ordering::Relaxed) {
        return Err("build lease was lost".to_owned());
    }
    let mut child = command
        .spawn()
        .map_err(|error| format!("cannot start build command: {error}"))?;
    let result = supervise_command(&mut child, abort, timeout);
    if result.is_err() {
        stop_process_group(&mut child)?;
    }
    result
}

fn supervise_command(
    child: &mut std::process::Child,
    abort: &AtomicBool,
    timeout: Duration,
) -> Result<(ExitStatus, Vec<u8>), String> {
    use rustix::fs::{OFlags, fcntl_getfl, fcntl_setfl};
    let mut output = child
        .stderr
        .take()
        .map(OwnedFd::from)
        .or_else(|| child.stdout.take().map(OwnedFd::from))
        .map(File::from);
    if let Some(pipe) = &output {
        fcntl_getfl(pipe)
            .and_then(|flags| fcntl_setfl(pipe, flags | OFlags::NONBLOCK))
            .map_err(|error| format!("cannot configure build output: {error}"))?;
    }
    let mut captured = Vec::new();
    let started = Instant::now();
    loop {
        if abort.load(Ordering::Relaxed) || started.elapsed() >= timeout {
            return Err("build aborted after lease loss or timeout".to_owned());
        }
        let status = child
            .try_wait()
            .map_err(|error| format!("cannot inspect build process: {error}"))?;
        if status.is_some() {
            // A successful shell exit cannot leave writers in the scratch tree.
            kill_process_group(child.id())?;
        }
        let mut busy = false;
        if let Some(pipe) = &mut output {
            let mut buffer = [0_u8; ENTRYPOINT_OUTPUT_LIMIT];
            // Check cancellation even if a subprocess writes continuously.
            for _ in 0..16 {
                let read = match pipe.read(&mut buffer) {
                    Ok(0) => break,
                    Ok(read) => read,
                    Err(error) if error.kind() == io::ErrorKind::WouldBlock => break,
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                    Err(error) => return Err(format!("cannot read build output: {error}")),
                };
                busy = true;
                captured.extend_from_slice(&buffer[..read]);
                // Keep one byte of context to distinguish a complete first line
                // from a truncated line, including an exact-size capture.
                if captured.len() > ENTRYPOINT_OUTPUT_LIMIT + 1 {
                    captured.drain(..captured.len() - (ENTRYPOINT_OUTPUT_LIMIT + 1));
                }
            }
        }
        if let Some(status) = status {
            return Ok((status, captured));
        }
        if !busy {
            thread::sleep(Duration::from_millis(25));
        }
    }
}

/// Redact every derived flag before output reaches the journal or database.
fn captured_output(captured: &[u8], redactions: &[String]) -> String {
    // A clipped flag can no longer match the exact redaction. Only emit
    // complete lines from the start of the retained tail.
    let captured = if captured.len() > ENTRYPOINT_OUTPUT_LIMIT {
        captured
            .splitn(2, |&byte| byte == b'\n')
            .nth(1)
            .unwrap_or_default()
    } else {
        captured
    };
    let mut text = String::from_utf8_lossy(captured).into_owned();
    for flag in redactions {
        if !flag.is_empty() {
            text = text.replace(flag.as_str(), "flag{redacted}");
        }
    }
    text
}

fn missing_path_entries(path: Option<&std::ffi::OsStr>) -> Vec<String> {
    let Some(path) = path else {
        return Vec::new();
    };
    let mut entries = Vec::new();
    for entry in std::env::split_paths(path) {
        if entry.as_os_str().is_empty() || entry.is_dir() {
            continue;
        }
        entries.push(entry.to_string_lossy().into_owned());
        if entries.len() > ENTRYPOINT_MISSING_PATH_LIMIT {
            break;
        }
    }
    entries
}

/// The recorded terminal reason is bounded and may be surfaced by the
/// application, so it carries only the end of the output with buildah's
/// per-instruction progress lines removed: they hide the error and name build
/// internals such as the derived buffer size.
fn entrypoint_failure_message(status: ExitStatus, output: &str, missing_path: &[String]) -> String {
    let mut summary = format!("task entrypoint exited with {status}");
    let excerpt = output_excerpt(output, ENTRYPOINT_REASON_LINES, true);
    if matches!(status.code(), Some(126 | 127)) {
        if missing_path.is_empty() {
            if excerpt.is_empty() {
                summary.push_str(match status.code() {
                    Some(127) => ": command not found or not executable",
                    _ => ": command not executable",
                });
            }
        } else {
            let mut detail = missing_path
                .iter()
                .take(ENTRYPOINT_MISSING_PATH_LIMIT)
                .map(String::as_str)
                .collect::<Vec<_>>()
                .join(", ");
            if missing_path.len() > ENTRYPOINT_MISSING_PATH_LIMIT {
                detail.push_str(", …");
            }
            summary.push_str(&format!(
                "; PATH directories missing: {}",
                head_chars(&detail, ENTRYPOINT_REASON_LINE_CHARS)
            ));
        }
    }
    if excerpt.is_empty() {
        return summary;
    }
    format!("{summary}: {excerpt}")
}

fn output_excerpt(output: &str, limit: usize, skip_progress: bool) -> String {
    let mut selected: Vec<&str> = output
        .lines()
        .filter(|line| !line.trim().is_empty())
        .filter(|line| !skip_progress || !is_build_progress(line))
        .collect();
    if selected.len() > limit {
        selected.drain(..selected.len() - limit);
    }
    selected
        .into_iter()
        .map(|line| head_chars(line.trim_end(), ENTRYPOINT_REASON_LINE_CHARS))
        .collect::<Vec<_>>()
        .join("\n")
}

fn is_build_progress(line: &str) -> bool {
    [
        "STEP ",
        "--> ",
        "COMMIT ",
        "Using cache",
        "Successfully tagged",
    ]
    .iter()
    .any(|marker| line.starts_with(marker))
}

/// Keeps a line's beginning, where build tools put the error's own words, and
/// marks that the rest was dropped.
fn head_chars(text: &str, limit: usize) -> String {
    match text.char_indices().nth(limit) {
        Some((index, _)) => format!("{}…", &text[..index]),
        None => text.to_owned(),
    }
}

fn stop_process_group(child: &mut std::process::Child) -> Result<(), String> {
    kill_process_group(child.id())?;
    child
        .wait()
        .map_err(|error| format!("cannot reap task entrypoint: {error}"))?;
    Ok(())
}

fn kill_process_group(child_id: u32) -> Result<(), String> {
    let pid = i32::try_from(child_id).map_err(|_| "entrypoint process ID overflow".to_owned())?;
    // The shell and its Podman/Nix/compiler descendants share this process
    // group. A build may not continue changing files after its lease is lost.
    let result = unsafe { libc::kill(-pid, libc::SIGKILL) };
    if result != 0 {
        let error = std::io::Error::last_os_error();
        if error.raw_os_error() != Some(libc::ESRCH) {
            return Err(format!("cannot stop task process group: {error}"));
        }
    }
    Ok(())
}

fn safe_output_file(root: &Path, relative: &str) -> Result<PathBuf, String> {
    let path = root.join(relative);
    let metadata = fs::symlink_metadata(&path)
        .map_err(|error| format!("missing output '{relative}': {error}"))?;
    if !metadata.file_type().is_file() {
        return Err(format!("output '{relative}' is not a regular file"));
    }
    let resolved = path.canonicalize().map_err(|error| error.to_string())?;
    if !resolved.starts_with(root) {
        return Err(format!("output '{relative}' escapes the build directory"));
    }
    Ok(resolved)
}

fn read_bounded(path: &Path, limit: usize) -> Result<Vec<u8>, String> {
    let size = fs::metadata(path).map_err(|error| error.to_string())?.len();
    if size > limit as u64 {
        return Err(format!("output exceeds {limit} bytes"));
    }
    let mut bytes = Vec::with_capacity(size as usize);
    File::open(path)
        .map_err(|error| error.to_string())?
        .take(limit as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|error| error.to_string())?;
    if bytes.len() > limit {
        return Err(format!("output exceeds {limit} bytes"));
    }
    Ok(bytes)
}

fn write_private_file(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(|error| error.to_string())?;
    file.write_all(bytes).map_err(|error| error.to_string())?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600)).map_err(|error| error.to_string())
}

fn derive_bytes(secret: &[u8], domain: &[u8], fields: &[&[u8]]) -> [u8; 32] {
    let mut mac = Hmac::<Sha256>::new_from_slice(secret).expect("HMAC accepts any key length");
    mac_field(&mut mac, domain);
    for field in fields {
        mac_field(&mut mac, field);
    }
    mac.finalize().into_bytes().into()
}

fn mac_field(mac: &mut Hmac<Sha256>, value: &[u8]) {
    mac.update(&(value.len() as u64).to_be_bytes());
    mac.update(value);
}

fn sha256_file(path: &Path, abort: &AtomicBool) -> Result<String, String> {
    let mut file = File::open(path).map_err(|error| error.to_string())?;
    let mut hasher = Sha256::new();
    let mut buffer = [0_u8; 64 * 1024];
    let mut total = 0_u64;
    loop {
        if abort.load(Ordering::Relaxed) {
            return Err("build aborted while hashing a download".to_owned());
        }
        let read = file.read(&mut buffer).map_err(|error| error.to_string())?;
        if read == 0 {
            break;
        }
        total += read as u64;
        if total > MAX_DOWNLOAD_SIZE_BYTES {
            return Err("download grew beyond the file size limit".to_owned());
        }
        hasher.update(&buffer[..read]);
    }
    Ok(hex(&hasher.finalize()))
}

fn manifest_digest(
    task: &TaskContract,
    downloads: &[DownloadOutput],
    instructions: &[InstructionOutput],
) -> Result<String, String> {
    let mut hasher = Sha256::new();
    hasher.update(b"ainigma-generated-output-manifest-v2\0");
    hash_field(&mut hasher, task.key().as_bytes());
    hash_field(&mut hasher, task.version().as_bytes());
    for output in downloads {
        hash_field(&mut hasher, output.output_key().as_bytes());
        hash_field(&mut hasher, output.download_name().as_bytes());
        hash_field(&mut hasher, output.media_type().as_bytes());
        hash_field(&mut hasher, output.digest().as_bytes());
        hash_field(&mut hasher, &output.size_bytes().to_be_bytes());
    }
    for output in instructions {
        hash_field(&mut hasher, output.output_key().as_bytes());
        hash_field(
            &mut hasher,
            &serde_json::to_vec(output.data()).map_err(|error| error.to_string())?,
        );
    }
    Ok(hex(&hasher.finalize()))
}

pub(crate) fn hash_field(hasher: &mut Sha256, value: &[u8]) {
    hasher.update((value.len() as u64).to_be_bytes());
    hasher.update(value);
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;
    use std::time::Instant;
    use uuid::Uuid;

    fn fixture(
        source: &str,
        script: &str,
    ) -> (tempfile::TempDir, ConfiguredTaskBuild, WorkerConfig, Job) {
        let root = tempfile::tempdir().unwrap();
        let task = root.path().join("task");
        fs::create_dir(&task).unwrap();
        fs::write(task.join("build.sh"), script).unwrap();
        let contract = TaskBuildContract::parse(source).unwrap();
        let builder = ConfiguredTaskBuild::new(
            contract,
            b"a persistent secret with at least thirty two bytes".to_vec(),
            root.path().to_path_buf(),
        )
        .unwrap();
        let config = WorkerConfig::new(
            "unused".to_owned(),
            Uuid::nil(),
            root.path().join("scratch"),
        );
        let job = Job {
            managed_profile_id: None,
            operation_id: Uuid::new_v4(),
            lease_token: Uuid::new_v4(),
            generation_id: Uuid::new_v4(),
            task_key: "new-task".to_owned(),
        };
        (root, builder, config, job)
    }

    const ARTIFACT: &str = r#"
schema_version = 3
track_key = "test-course"
name = "Test track"
version = "1.0.0"
[[categories]]
number = 1
name = "New tasks"
[[categories.tasks]]
id = "new-task"
name = "New task"
backend = "artifact"
stages = [
  { id = "first", flag = { kind = "pure_random" } },
  { id = "second", flag = { kind = "pure_random" } },
]
[categories.tasks.build]
directory = "task"
builder = { shell = { entrypoint = "build.sh" } }
[[categories.tasks.build.output]]
key = "first-flag"
kind = { resource = "first.txt" }
media_type = "text/plain"
[[categories.tasks.build.output]]
key = "instructions"
kind = { readme = "readme.txt" }
[[categories.tasks.build.output]]
key = "parameters"
kind = { meta = "meta.json" }
"#;

    const BUILDER_ARTIFACT: &str = r#"
schema_version = 3
track_key = "test-course"
name = "Test track"
version = "1.0.0"
[[categories]]
number = 1
name = "New tasks"
[[categories.tasks]]
id = "new-task"
name = "New task"
backend = "artifact"
stages = [
  { id = "indicator", answer = { kind = "builder" }, allow_generated_answer_reuse = true },
  { id = "flag", flag = { kind = "pure_random" } },
]
[categories.tasks.build]
directory = "task"
builder = { shell = { entrypoint = "build.sh" } }
[[categories.tasks.build.output]]
key = "starter"
kind = { resource = "starter.txt" }
"#;

    #[test]
    fn published_work_must_belong_to_the_configured_track() {
        let (_root, builder, _cfg, job) = fixture(ARTIFACT, "exit 0\n");
        let mut input = LeasedTask {
            track_key: "test-course".into(),
            version: "1.0.0".into(),
            backend: "artifact".into(),
            source_digest: "a".repeat(64),
        };
        assert!(builder.gate(&job, &input, None).is_ok());
        input.track_key = "other-course".into();
        assert_eq!(
            builder.gate(&job, &input, None).unwrap_err(),
            "claimed track differs from worker contract"
        );
    }

    #[test]
    fn overlapping_range_tasks_require_the_exact_registered_release() {
        use crate::contract::tests::{INSTANCE, RANGE};

        let project = tempfile::tempdir().unwrap();
        for track in ["range-one", "range-two"] {
            let directory = project.path().join(track);
            fs::create_dir(&directory).unwrap();
            fs::write(directory.join("entrypoint.sh"), "exit 1").unwrap();
            fs::write(
                directory.join("challenge.toml"),
                format!("{RANGE}{INSTANCE}")
                    .replace("test-range", track)
                    .replace("private/tasks", track),
            )
            .unwrap();
        }
        let builds = ConfiguredTaskBuild::discover(project.path(), vec![1; 32]).unwrap();
        let builder = &builds["range-one"];
        let mut job = Job {
            managed_profile_id: Some(Uuid::new_v4()),
            operation_id: Uuid::new_v4(),
            lease_token: Uuid::new_v4(),
            generation_id: Uuid::new_v4(),
            task_key: "task-one".into(),
        };
        let digest = "a".repeat(64);
        let mut input = LeasedTask {
            track_key: "range-one".into(),
            version: "1.2.3".into(),
            backend: "instance".into(),
            source_digest: digest.clone(),
        };
        let registered = Some(digest.as_str());
        assert!(builder.gate(&job, &input, registered).is_ok());
        assert!(builds["range-two"].gate(&job, &input, registered).is_err());
        assert!(builder.gate(&job, &input, None).is_err());
        assert!(builder.gate(&job, &input, Some(&"b".repeat(64))).is_err());
        input.version = "1.2.2".into();
        assert!(builder.gate(&job, &input, registered).is_err());
        input.version = "1.2.3".into();
        input.backend = "artifact".into();
        assert!(builder.gate(&job, &input, registered).is_err());
        input.backend = "instance".into();
        job.managed_profile_id = None;
        assert!(builder.gate(&job, &input, registered).is_err());
        job.managed_profile_id = Some(Uuid::new_v4());
        job.task_key = "first".into();
        assert!(builder.gate(&job, &input, registered).is_err());
    }

    #[test]
    fn repository_contract_declares_every_built_task_version() {
        let (root, _fixture_builder, _cfg, _job) = fixture(ARTIFACT, "exit 0\n");
        let contract = crate::contract::tests::repository_track_contract();
        let expected: Vec<BuildableVersion> = contract
            .tasks()
            .iter()
            .filter(|task| task.build().is_some())
            .map(|task| BuildableVersion {
                track_key: contract.track_key().to_owned(),
                task_key: task.key().to_owned(),
                version: task.version().to_owned(),
            })
            .collect();
        let builder = ConfiguredTaskBuild::new(
            contract,
            b"a persistent secret with at least thirty two bytes".to_vec(),
            root.path().to_path_buf(),
        )
        .unwrap();
        assert_eq!(builder.buildable(), expected);
    }

    #[test]
    fn flag_derivation_is_stable_and_stage_specific() {
        let secret = b"a persistent secret with at least thirty two bytes";
        let generation = uuid::Uuid::new_v4();
        let first = derive_bytes(
            secret,
            b"task-flag-v1",
            &[generation.as_bytes(), b"task", b"a"],
        );
        assert_eq!(
            first,
            derive_bytes(
                secret,
                b"task-flag-v1",
                &[generation.as_bytes(), b"task", b"a"]
            )
        );
        assert_ne!(
            first,
            derive_bytes(
                secret,
                b"task-flag-v1",
                &[generation.as_bytes(), b"task", b"b"]
            )
        );
    }

    const ARTIFACT_SCRIPT: &str = r#"
set -eu
cp "$AINIGMA_FLAGS_DIR/first" "$AINIGMA_OUTPUT_DIR/first.txt"
printf 'Read this first' > "$AINIGMA_OUTPUT_DIR/readme.txt"
printf '{"port":1337}' > "$AINIGMA_OUTPUT_DIR/meta.json"
"#;

    #[test]
    fn managed_flags_survive_replacement_but_change_between_runs() {
        let (_root, builder, cfg, mut job) = fixture(ARTIFACT, ARTIFACT_SCRIPT);
        let answers = |job: &Job| {
            builder
                .build(&cfg, job, &AtomicBool::new(false))
                .unwrap()
                .verifiers
                .into_iter()
                .map(|v| v.expected_answer)
                .collect::<Vec<_>>()
        };
        job.managed_profile_id = Some(Uuid::new_v4());
        let first = answers(&job);
        assert_eq!(first[0].len(), 70);
        assert_ne!(first[0], first[1]);
        job.generation_id = Uuid::new_v4();
        assert_eq!(first, answers(&job));
        job.generation_id = Uuid::new_v4();
        job.managed_profile_id = Some(Uuid::new_v4());
        assert!(first.iter().zip(answers(&job)).all(|(a, b)| a != &b));
    }

    #[test]
    fn new_shell_task_receives_flags_and_publishes_declared_outputs() {
        let (_root, builder, cfg, job) = fixture(ARTIFACT, ARTIFACT_SCRIPT);
        assert!(
            !builder
                .scratch(&cfg.workdir, &job)
                .to_string_lossy()
                .contains(&job.lease_token.simple().to_string())
        );
        let result = builder.build(&cfg, &job, &AtomicBool::new(false)).unwrap();
        assert_eq!(result.verifiers.len(), 2);
        assert_ne!(
            result.verifiers[0].expected_answer,
            result.verifiers[1].expected_answer
        );
        assert_eq!(result.downloads.len(), 1);
        assert_eq!(
            fs::read_to_string(result.downloads[0].path()).unwrap(),
            result.verifiers[0].expected_answer
        );
        assert_eq!(result.instructions.len(), 2);
        assert_eq!(
            result.instructions[0].data(),
            &serde_json::json!({"text":"Read this first"})
        );
        assert_eq!(
            result.instructions[1].data(),
            &serde_json::json!({"port":1337})
        );
        assert!(result.artifact_ref.starts_with("generated://new-task/"));
        assert_eq!(result.digest.len(), 64);
    }

    #[test]
    fn seed_generated_answers_register_each_declared_stage_without_publishing_the_key() {
        let (root, builder, cfg, job) = fixture(
            BUILDER_ARTIFACT,
            r#"
set -eu
seed=$(cat "$AINIGMA_SEED_FILE")
printf '{"indicator":"%s"}' "$seed" > "$AINIGMA_ANSWERS_FILE"
printf 'student download' > "$AINIGMA_OUTPUT_DIR/starter.txt"
"#,
        );
        let first = builder.build(&cfg, &job, &AtomicBool::new(false)).unwrap();
        assert_eq!(first.verifiers.len(), 2);
        assert_eq!(first.verifiers[0].stage_key, "indicator");
        assert_eq!(first.verifiers[0].expected_answer.len(), 64);
        assert_eq!(first.verifiers[1].stage_key, "flag");
        assert!(first.verifiers[1].expected_answer.starts_with("flag{"));
        assert_eq!(first.downloads.len(), 1);
        assert!(
            !fs::read(first.downloads[0].path())
                .unwrap()
                .windows(first.verifiers[0].expected_answer.len())
                .any(|bytes| bytes == first.verifiers[0].expected_answer.as_bytes())
        );
        let first_answer = first.verifiers[0].expected_answer.clone();
        let mut retry = job.clone();
        retry.lease_token = Uuid::new_v4();
        let second = builder
            .build(&cfg, &retry, &AtomicBool::new(false))
            .unwrap();
        assert_eq!(second.verifiers[0].expected_answer, first_answer);
        assert!(root.path().join("scratch").exists());
    }

    #[test]
    fn local_generation_shows_stderr_and_still_collects_builder_answers() {
        let (_root, builder, cfg, job) = fixture(
            BUILDER_ARTIFACT,
            r#"
set -eu
echo 'visible to the local operator' >&2
printf '{"indicator":"local"}' > "$AINIGMA_ANSWERS_FILE"
printf 'student download' > "$AINIGMA_OUTPUT_DIR/starter.txt"
"#,
        );
        let output = builder
            .build_in(
                &cfg.workdir,
                &job,
                &AtomicBool::new(false),
                EntrypointStderr::Inherit,
            )
            .unwrap();
        assert_eq!(output.verifiers[0].stage_key, "indicator");
        assert_eq!(output.verifiers[0].expected_answer, "local");
        assert!(output.verifiers[1].expected_answer.starts_with("flag{"));
        assert_eq!(output.downloads.len(), 1);
    }

    #[test]
    fn generated_answers_reject_missing_extra_duplicate_and_non_string_keys() {
        for value in [
            "{}",
            r#"{"indicator":"a","extra":"b"}"#,
            r#"{"indicator":"a","indicator":"b"}"#,
            r#"{"indicator":42}"#,
        ] {
            let script = format!(
                "printf '%s' '{}' > \"$AINIGMA_ANSWERS_FILE\"\nprintf starter > \"$AINIGMA_OUTPUT_DIR/starter.txt\"\n",
                value
            );
            let (_root, builder, cfg, job) = fixture(BUILDER_ARTIFACT, &script);
            assert!(builder.build(&cfg, &job, &AtomicBool::new(false)).is_err());
        }
    }

    #[test]
    fn generated_answer_failure_never_echoes_unknown_answers() {
        let (_root, builder, cfg, job) =
            fixture(BUILDER_ARTIFACT, "printf 'secret-answer' >&2\nexit 3\n");
        let error = builder
            .build(&cfg, &job, &AtomicBool::new(false))
            .err()
            .unwrap();
        assert!(error.contains("entrypoint exited"));
        assert!(!error.contains("secret-answer"));
    }

    #[test]
    fn generated_answers_cannot_escape_private_scratch() {
        let (_root, builder, cfg, job) = fixture(
            BUILDER_ARTIFACT,
            "ln -s /etc/hosts \"$AINIGMA_ANSWERS_FILE\"\nprintf starter > \"$AINIGMA_OUTPUT_DIR/starter.txt\"\n",
        );
        let error = builder
            .build(&cfg, &job, &AtomicBool::new(false))
            .err()
            .unwrap();
        assert!(error.contains("not a regular file"));
    }

    #[test]
    fn instance_task_can_have_no_downloads() {
        let source = r#"
schema_version = 3
track_key = "test-course"
name = "Test track"
version = "1.0.0"
[[categories]]
number = 1
name = "Instances"
[[categories.tasks]]
id = "new-task"
name = "New instance"
backend = "instance"
[categories.tasks.build]
directory = "task"
builder = { shell = { entrypoint = "build.sh" } }
[[categories.tasks.build.output]]
kind = { instance = "image.txt" }
"#;
        let (_root, builder, cfg, job) = fixture(
            source,
            "printf 'sha256:%064d\\n' 0 > \"$AINIGMA_OUTPUT_DIR/image.txt\"\n",
        );
        let result = builder.build(&cfg, &job, &AtomicBool::new(false)).unwrap();
        assert_eq!(result.downloads.len(), 0);
        assert_eq!(result.verifiers.len(), 0);
        assert_eq!(result.artifact_ref, format!("sha256:{}", "0".repeat(64)));
    }

    #[test]
    fn instance_task_can_publish_downloads_with_its_image() {
        let source = r#"
schema_version = 3
track_key = "test-course"
name = "Test track"
version = "1.0.0"
[[categories]]
number = 1
name = "Instances"
[[categories.tasks]]
id = "new-task"
name = "New instance"
backend = "instance"
[categories.tasks.build]
directory = "task"
builder = { shell = { entrypoint = "build.sh" } }
[[categories.tasks.build.output]]
kind = { instance = "image.txt" }
[[categories.tasks.build.output]]
key = "starter"
kind = { resource = "starter.txt" }
"#;
        let (_root, builder, cfg, job) = fixture(
            source,
            r#"
printf 'sha256:%064d\n' 0 > "$AINIGMA_OUTPUT_DIR/image.txt"
printf 'starter' > "$AINIGMA_OUTPUT_DIR/starter.txt"
"#,
        );
        let result = builder.build(&cfg, &job, &AtomicBool::new(false)).unwrap();
        assert_eq!(result.downloads.len(), 1);
        assert_eq!(result.downloads[0].output_key(), "starter");
        assert_eq!(result.artifact_ref, format!("sha256:{}", "0".repeat(64)));
    }

    #[test]
    fn symlinked_output_cannot_publish_a_file_outside_scratch() {
        let (_root, builder, cfg, job) = fixture(
            ARTIFACT,
            r#"
ln -s /etc/hosts "$AINIGMA_OUTPUT_DIR/first.txt"
"#,
        );
        let error = builder
            .build(&cfg, &job, &AtomicBool::new(false))
            .err()
            .unwrap();
        assert!(error.contains("not a regular file"));
    }

    #[test]
    fn managed_image_must_belong_to_the_leased_generation() {
        let (_root, _builder, _cfg, job) = fixture(ARTIFACT, "exit 1");
        let digest = "a".repeat(64);
        let matches = |id: &str, generation: Uuid, layers: u32| {
            let output = format!("{id} {generation} {layers}\n");
            generation_image_matches(output.as_bytes(), &digest, &job)
        };
        assert!(matches(&digest, job.generation_id, 2));
        assert!(matches(&format!("sha256:{digest}"), job.generation_id, 1));
        assert!(!matches(&digest, Uuid::new_v4(), 2));
        assert!(!matches(&"b".repeat(64), job.generation_id, 2));
        assert!(!matches(&digest, job.generation_id, 0));
        assert!(!generation_image_matches(b"not an image", &digest, &job));
    }

    #[test]
    fn a_descendant_inheriting_stderr_cannot_stall_the_worker() {
        let (_root, builder, cfg, job) =
            fixture(ARTIFACT, "sleep 15 &\necho stopped >&2\nexit 3\n");
        let started = Instant::now();
        let error = builder
            .build(&cfg, &job, &AtomicBool::new(false))
            .err()
            .unwrap();
        assert!(error.contains("stopped"));
        assert!(started.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn lease_loss_stops_entrypoint_and_its_children() {
        let (_root, builder, cfg, job) = fixture(ARTIFACT, "sleep 30\n");
        let abort = Arc::new(AtomicBool::new(false));
        let signal = Arc::clone(&abort);
        let handle = thread::spawn(move || {
            thread::sleep(Duration::from_millis(250));
            signal.store(true, Ordering::Relaxed);
        });
        let started = Instant::now();
        let result = builder.build(&cfg, &job, &abort);
        handle.join().unwrap();
        assert!(result.err().unwrap().contains("aborted"));
        assert!(started.elapsed() < Duration::from_secs(5));
    }

    #[tokio::test]
    async fn cancelled_worker_skips_startup_and_claims() {
        let (_root, builder, cfg, _) = fixture(ARTIFACT, "exit 1\n");
        cfg.shutdown_token().cancel();
        assert!(
            !crate::run_worker_once(cfg, Arc::new(builder))
                .await
                .unwrap()
        );
    }

    #[tokio::test]
    async fn prune_blocks_new_builds_without_preventing_shutdown() {
        let (root, builder, cfg, job) = fixture(ARTIFACT, "touch started\n");
        fs::create_dir(&cfg.workdir).unwrap();
        let prune = File::open(&cfg.workdir).unwrap();
        prune.try_lock().unwrap();
        let interrupted = async {
            tokio::time::sleep(Duration::from_millis(150)).await;
            "worker shutdown".to_owned()
        };
        let outcome = tokio::time::timeout(
            Duration::from_secs(5),
            crate::run_build(&cfg, &Arc::new(builder), &job, interrupted),
        )
        .await
        .expect("worker did not cancel its wait for prune");
        assert!(outcome.is_none());
        assert!(!root.path().join("task/started").exists());
    }

    #[tokio::test]
    async fn worker_interruption_reaps_the_entrypoint_before_returning() {
        let (root, builder, cfg, job) = fixture(ARTIFACT, "echo $$ > pid\nexec sleep 30\n");
        let pid = root.path().join("task/pid");
        let interrupted = async {
            while !fs::read_to_string(&pid).is_ok_and(|value| !value.is_empty()) {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
            let prune = File::open(&cfg.workdir).unwrap();
            assert!(matches!(
                prune.try_lock(),
                Err(fs::TryLockError::WouldBlock)
            ));
            "worker shutdown".to_owned()
        };
        let outcome = tokio::time::timeout(
            Duration::from_secs(5),
            crate::run_build(&cfg, &Arc::new(builder), &job, interrupted),
        )
        .await
        .expect("worker did not stop the entrypoint");
        assert!(outcome.is_none(), "interrupted jobs must be recoverable");
        let child = fs::read_to_string(pid)
            .unwrap()
            .trim()
            .parse::<i32>()
            .unwrap();
        // A zombie would still answer signal zero.
        assert_eq!(unsafe { libc::kill(child, 0) }, -1);
        assert_eq!(io::Error::last_os_error().raw_os_error(), Some(libc::ESRCH));
    }

    #[test]
    fn failed_entrypoint_redacts_intact_and_clipped_flags_in_logs_and_failure_reason() {
        // With just one scoped subscriber, tracing can cache "never" for the
        // whole process if a different test logs this error first. Keep both
        // dispatchers registered so tracing checks the active one per thread.
        let _disabled = tracing::Dispatch::new(
            tracing_subscriber::fmt()
                .with_max_level(tracing::level_filters::LevelFilter::OFF)
                .finish(),
        );

        // Move the capture boundary through the flag prefix and into the answer.
        for clipped in [0, 1, 5, 6] {
            let suffix = "\nbuild failed\n";
            let script = format!(
                r#"flag=$(cat "$AINIGMA_FLAGS_DIR/first")
printf '%s%*s{suffix}' "$flag" "$(({width} - ${{#flag}}))" '' >&2
exit 3
"#,
                width = ENTRYPOINT_OUTPUT_LIMIT + clipped - suffix.len(),
            );
            let (root, builder, cfg, job) = fixture(ARTIFACT, &script);
            let log = root.path().join("journal");
            let subscriber = tracing_subscriber::fmt()
                .with_ansi(false)
                .with_writer(File::create(&log).unwrap())
                .finish();
            let error = tracing::subscriber::with_default(subscriber, || {
                builder
                    .build(&cfg, &job, &AtomicBool::new(false))
                    .err()
                    .unwrap()
            });
            let flag = fs::read_to_string(builder.scratch(&cfg.workdir, &job).join("flags/first"))
                .unwrap();
            let journal = fs::read_to_string(log).unwrap();
            assert!(error.contains("task entrypoint exited with"));
            assert!(error.len() <= ENTRYPOINT_REASON_LINES * ENTRYPOINT_REASON_LINE_CHARS + 64);
            for (sink, output) in [("failure reason", &error), ("journal", &journal)] {
                assert!(
                    output.contains("build failed"),
                    "lost diagnostic in {sink} with {clipped} bytes clipped ({} bytes)",
                    output.len()
                );
                assert!(!output.contains(&flag[clipped..]));
                assert_eq!(output.contains("flag{redacted}"), clipped == 0);
            }
        }
    }

    #[test]
    fn failure_excerpt_keeps_the_error_and_drops_build_progress() {
        let output = "\nSTEP 1/2: RUN nix build .#task1-b94-rootfs\n--> Using cache abc\n\nreal error\nError: cannot build\n";
        assert_eq!(
            output_excerpt(output, 3, true),
            "real error\nError: cannot build"
        );
        assert_eq!(output_excerpt(output, 1, false), "Error: cannot build");
        assert_eq!(
            output_excerpt(output, 4, false),
            "STEP 1/2: RUN nix build .#task1-b94-rootfs\n--> Using cache abc\nreal error\nError: cannot build"
        );
    }

    #[test]
    fn exit_127_reports_missing_path_directories() {
        use std::os::unix::process::ExitStatusExt;
        let status = ExitStatus::from_raw(127 << 8);
        let message = entrypoint_failure_message(
            status,
            "",
            &["/nix/store/missing-toolchain/bin".to_owned()],
        );
        assert_eq!(
            message,
            "task entrypoint exited with exit status: 127; PATH directories missing: /nix/store/missing-toolchain/bin"
        );
        assert_eq!(
            entrypoint_failure_message(status, "", &[]),
            "task entrypoint exited with exit status: 127: command not found or not executable"
        );
    }

    #[test]
    fn missing_path_entries_ignore_existing_directories_and_bound_the_list() {
        let root = tempfile::tempdir().unwrap();
        let missing = root.path().join("missing");
        let joined = std::env::join_paths([root.path(), missing.as_path()]).unwrap();
        assert_eq!(
            missing_path_entries(Some(joined.as_os_str())),
            vec![missing.to_string_lossy().into_owned()]
        );
        let many = (0..ENTRYPOINT_MISSING_PATH_LIMIT + 2)
            .map(|index| root.path().join(format!("missing-{index}")))
            .collect::<Vec<_>>();
        let joined = std::env::join_paths(&many).unwrap();
        assert_eq!(
            missing_path_entries(Some(joined.as_os_str())).len(),
            ENTRYPOINT_MISSING_PATH_LIMIT + 1
        );
    }
}
