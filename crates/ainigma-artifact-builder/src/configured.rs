//! A reusable assignment builder driven only by the validated TOML contract.
//! Entrypoints are trusted course files; no per-assignment Rust dispatch exists.

use crate::contract::{
    AssignmentBackend, AssignmentBuildContract, AssignmentContract, Builder, FlagKind,
    OutputContract,
};
use crate::{
    AssignmentBuild, BuildOutput, DownloadOutput, InstructionOutput, Job, MAX_DOWNLOAD_SIZE_BYTES,
    MAX_TOTAL_DOWNLOAD_SIZE_BYTES, Verifier, WorkerConfig,
};
use hmac::{Hmac, KeyInit, Mac};
use sha2::{Digest, Sha256};
use sqlx::{Row, postgres::PgPool};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitStatus, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::Duration;

use crate::MAX_INSTRUCTION_OUTPUT_BYTES;

/// Assignment entrypoints are trusted course files, but a failed build is only
/// diagnosable through what the task printed. Standard error is therefore
/// captured, bounded, and cleared of every derived flag before it can reach the
/// worker journal or the recorded terminal reason. Successful builds log
/// nothing.
const ENTRYPOINT_OUTPUT_LIMIT: usize = 8 * 1024;
const ENTRYPOINT_JOURNAL_LINES: usize = 8;
const ENTRYPOINT_REASON_LINES: usize = 3;
const ENTRYPOINT_REASON_LINE_CHARS: usize = 300;

pub struct ConfiguredAssignmentBuild {
    contract: AssignmentBuildContract,
    secret: Vec<u8>,
    project_root: PathBuf,
}

impl ConfiguredAssignmentBuild {
    pub fn new(
        contract: AssignmentBuildContract,
        secret: Vec<u8>,
        project_root: PathBuf,
    ) -> Result<Self, String> {
        if secret.len() < 32 {
            return Err("FLAG_SALT must contain at least 32 bytes".to_owned());
        }
        let project_root = project_root
            .canonicalize()
            .map_err(|error| format!("cannot resolve project root: {error}"))?;
        if !project_root.is_dir() {
            return Err("project root is not a directory".to_owned());
        }
        Ok(Self {
            contract,
            secret,
            project_root,
        })
    }

    fn assignment(&self, job: &Job) -> Result<&AssignmentContract, String> {
        self.contract
            .assignment(&job.assignment_key)
            .ok_or_else(|| {
                format!(
                    "assignment '{}' is not in the worker contract",
                    job.assignment_key
                )
            })
    }

    fn validate_work_input(
        &self,
        job: &Job,
        course_definition_key: &str,
        key: &str,
        version: &str,
        backend: &str,
    ) -> Result<(), String> {
        if course_definition_key != self.contract.course_definition_key() {
            return Err("claimed course definition differs from worker contract".to_owned());
        }
        if key != job.assignment_key {
            return Err("claimed assignment differs from work input".to_owned());
        }
        let assignment = self.assignment(job)?;
        if assignment.backend() == AssignmentBackend::Static
            || backend != assignment.backend().as_str()
            || version != assignment.version()
        {
            return Err(format!(
                "assignment '{}' does not match the published backend and version",
                key
            ));
        }
        Ok(())
    }

    fn scratch(&self, cfg: &WorkerConfig, job: &Job) -> PathBuf {
        let scratch_id = hex(&derive_bytes(
            &self.secret,
            b"assignment-scratch-id-v1",
            &[job.generation_id.as_bytes(), job.lease_token.as_bytes()],
        ));
        cfg.workdir
            .join(job.generation_id.simple().to_string())
            .join(scratch_id)
    }

    fn create_scratch(&self, cfg: &WorkerConfig, job: &Job) -> Result<PathBuf, String> {
        let parent = cfg.workdir.join(job.generation_id.simple().to_string());
        fs::create_dir_all(&parent)
            .map_err(|error| format!("cannot create build directory: {error}"))?;
        fs::set_permissions(&parent, fs::Permissions::from_mode(0o700))
            .map_err(|error| error.to_string())?;
        let scratch = self.scratch(cfg, job);
        fs::create_dir(&scratch)
            .map_err(|error| format!("cannot create fresh build scratch: {error}"))?;
        fs::set_permissions(&scratch, fs::Permissions::from_mode(0o700))
            .map_err(|error| error.to_string())?;
        scratch.canonicalize().map_err(|error| error.to_string())
    }

    fn build_assignment(
        &self,
        cfg: &WorkerConfig,
        job: &Job,
        abort: &AtomicBool,
    ) -> Result<BuildOutput, String> {
        let assignment = self.assignment(job)?;
        let build = assignment
            .build()
            .ok_or("static assignments have no build job")?;
        if abort.load(Ordering::Relaxed) {
            return Err("build lease was lost".to_owned());
        }

        let scratch = self.create_scratch(cfg, job)?;
        let outputs_dir = scratch.join("outputs");
        let flags_dir = scratch.join("flags");
        fs::create_dir(&outputs_dir).map_err(|error| error.to_string())?;
        fs::create_dir(&flags_dir).map_err(|error| error.to_string())?;
        let seed = hex(&derive_bytes(
            &self.secret,
            b"assignment-build-seed-v1",
            &[job.generation_id.as_bytes(), assignment.key().as_bytes()],
        ));
        let seed_file = scratch.join("seed");
        write_private_file(&seed_file, seed.as_bytes())?;

        let mut verifiers = Vec::with_capacity(assignment.stages().len());
        let mut redactions = Vec::with_capacity(assignment.stages().len());
        for stage in assignment.stages() {
            let flag = match stage.flag().kind() {
                FlagKind::PureRandom => format!(
                    "flag{{{}}}",
                    &hex(&derive_bytes(
                        &self.secret,
                        b"assignment-flag-v1",
                        &[
                            job.generation_id.as_bytes(),
                            assignment.key().as_bytes(),
                            stage.key().as_bytes(),
                        ]
                    ))[..32]
                ),
            };
            write_private_file(&flags_dir.join(stage.key()), flag.as_bytes())?;
            redactions.push(flag.clone());
            verifiers.push(Verifier {
                subpart_key: stage.key().to_owned(),
                expected_answer: flag,
            });
        }

        let directory = self
            .project_root
            .join(build.directory())
            .canonicalize()
            .map_err(|error| format!("cannot resolve assignment build directory: {error}"))?;
        if !directory.is_dir() {
            return Err("assignment build directory is not a directory".to_owned());
        }
        let Builder::Shell(shell) = build.builder();
        let entrypoint = directory
            .join(shell.entrypoint())
            .canonicalize()
            .map_err(|error| format!("cannot resolve assignment entrypoint: {error}"))?;
        if !entrypoint.starts_with(&directory) || !entrypoint.is_file() {
            return Err(
                "assignment entrypoint must be a file inside its build directory".to_owned(),
            );
        }
        run_entrypoint(
            &directory,
            &entrypoint,
            &scratch,
            job,
            build.parameters(),
            &redactions,
            abort,
        )?;
        if abort.load(Ordering::Relaxed) {
            return Err("build lease was lost".to_owned());
        }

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
        let (artifact_ref, digest) = match assignment.backend() {
            AssignmentBackend::Artifact => {
                let digest = manifest_digest(assignment, &downloads, &instructions)?;
                (format!("generated://{}/{digest}", assignment.key()), digest)
            }
            AssignmentBackend::Instance => image.ok_or("instance build produced no image ID")?,
            AssignmentBackend::Static => {
                return Err("static assignment was queued for building".to_owned());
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

impl AssignmentBuild for ConfiguredAssignmentBuild {
    async fn gate(&self, pool: &PgPool, job: &Job) -> Result<(), String> {
        let row = sqlx::query("select course_definition_key, assignment_key, assignment_version, backend from private.get_assignment_work_input($1, $2)")
            .bind(job.operation_id).bind(job.lease_token).fetch_one(pool).await.map_err(|error| error.to_string())?;
        let course_definition_key: String = row
            .try_get("course_definition_key")
            .map_err(|error| error.to_string())?;
        let key: String = row
            .try_get("assignment_key")
            .map_err(|error| error.to_string())?;
        let version: String = row
            .try_get("assignment_version")
            .map_err(|error| error.to_string())?;
        let backend: String = row.try_get("backend").map_err(|error| error.to_string())?;
        self.validate_work_input(job, &course_definition_key, &key, &version, &backend)
    }

    fn build(
        &self,
        cfg: &WorkerConfig,
        job: &Job,
        abort: &AtomicBool,
    ) -> Result<BuildOutput, String> {
        self.build_assignment(cfg, job, abort)
    }

    fn cleanup(&self, job: &Job, cfg: &WorkerConfig) {
        let scratch = self.scratch(cfg, job);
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

fn run_entrypoint(
    directory: &Path,
    entrypoint: &Path,
    scratch: &Path,
    job: &Job,
    parameters: &std::collections::BTreeMap<String, String>,
    redactions: &[String],
    abort: &AtomicBool,
) -> Result<(), String> {
    let mut command = Command::new("/bin/sh");
    command
        .arg(entrypoint)
        .current_dir(directory)
        .env_clear()
        .env("AINIGMA_OUTPUT_DIR", scratch.join("outputs"))
        .env("AINIGMA_FLAGS_DIR", scratch.join("flags"))
        .env("AINIGMA_SEED_FILE", scratch.join("seed"))
        .env("AINIGMA_GENERATION_ID", job.generation_id.to_string())
        .env("AINIGMA_ASSIGNMENT_KEY", &job.assignment_key)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        // Only standard error is captured: task progress on standard output is
        // noise, while every build tool reports failures there.
        .stderr(Stdio::piped());
    // Pass only the host settings needed by Podman, Nix and the compiler. The
    // database URL, Storage token and flag salt never enter task processes.
    // CONTAINERS_CONF carries the deployment's container engine settings;
    // without it Podman uses the default systemd cgroup manager, which cannot
    // reach a user session from a system unit, and crun then fails every
    // container start with "sd-bus call: Permission denied".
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
        "NIX_CONFIG",
        "CXX",
        "EXTRA_PLATFORMS",
    ] {
        if let Some(value) = std::env::var_os(key) {
            command.env(key, value);
        }
    }
    for (key, value) in parameters {
        command.env(format!("AINIGMA_PARAM_{key}"), value);
    }
    command.process_group(0);
    let mut child = command
        .spawn()
        .map_err(|error| format!("cannot start assignment entrypoint: {error}"))?;
    let output = child.stderr.take().map(|mut pipe| {
        thread::spawn(move || {
            let mut captured = Vec::new();
            let mut buffer = [0_u8; 4096];
            while let Ok(read) = pipe.read(&mut buffer) {
                if read == 0 {
                    break;
                }
                captured.extend_from_slice(&buffer[..read]);
                if captured.len() > ENTRYPOINT_OUTPUT_LIMIT {
                    captured.drain(..captured.len() - ENTRYPOINT_OUTPUT_LIMIT);
                }
            }
            captured
        })
    });
    loop {
        if abort.load(Ordering::Relaxed) {
            stop_process_group(&mut child)?;
            return Err("build aborted after lease loss or timeout".to_owned());
        }
        match child
            .try_wait()
            .map_err(|error| format!("cannot inspect assignment entrypoint: {error}"))?
        {
            Some(status) if status.success() => {
                let _ = captured_output(output, redactions);
                return Ok(());
            }
            Some(status) => {
                let tail = captured_output(output, redactions);
                if !tail.is_empty() {
                    tracing::error!(
                        %status,
                        output = %output_excerpt(&tail, ENTRYPOINT_JOURNAL_LINES, false),
                        "assignment entrypoint failed"
                    );
                }
                return Err(entrypoint_failure_message(status, &tail));
            }
            None => thread::sleep(Duration::from_millis(100)),
        }
    }
}

/// Reads the captured tail and replaces every derived flag before the output can
/// reach the journal or the database.
fn captured_output(reader: Option<thread::JoinHandle<Vec<u8>>>, redactions: &[String]) -> String {
    let Some(handle) = reader else {
        return String::new();
    };
    let Ok(captured) = handle.join() else {
        return String::new();
    };
    if captured.is_empty() {
        return String::new();
    }
    let mut text = String::from_utf8_lossy(&captured).into_owned();
    for flag in redactions {
        if !flag.is_empty() {
            text = text.replace(flag.as_str(), "flag{redacted}");
        }
    }
    text
}

/// The recorded terminal reason is bounded and may be surfaced by the
/// application, so it carries only the end of the output with buildah's
/// per-instruction progress lines removed: they hide the error and name build
/// internals such as the derived buffer size.
fn entrypoint_failure_message(status: ExitStatus, output: &str) -> String {
    let summary = format!("assignment entrypoint exited with {status}");
    let excerpt = output_excerpt(output, ENTRYPOINT_REASON_LINES, true);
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
        .map_err(|error| format!("cannot reap assignment entrypoint: {error}"))?;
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
            return Err(format!("cannot stop assignment process group: {error}"));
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
    assignment: &AssignmentContract,
    downloads: &[DownloadOutput],
    instructions: &[InstructionOutput],
) -> Result<String, String> {
    let mut hasher = Sha256::new();
    hasher.update(b"ainigma-generated-output-manifest-v2\0");
    hash_field(&mut hasher, assignment.key().as_bytes());
    hash_field(&mut hasher, assignment.version().as_bytes());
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

fn hash_field(hasher: &mut Sha256, value: &[u8]) {
    hasher.update((value.len() as u64).to_be_bytes());
    hasher.update(value);
}

fn hex(bytes: &[u8]) -> String {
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
    ) -> (
        tempfile::TempDir,
        ConfiguredAssignmentBuild,
        WorkerConfig,
        Job,
    ) {
        let root = tempfile::tempdir().unwrap();
        let task = root.path().join("task");
        fs::create_dir(&task).unwrap();
        fs::write(task.join("build.sh"), script).unwrap();
        let contract = AssignmentBuildContract::parse(source).unwrap();
        let builder = ConfiguredAssignmentBuild::new(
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
            operation_id: Uuid::new_v4(),
            lease_token: Uuid::new_v4(),
            generation_id: Uuid::new_v4(),
            assignment_key: "new-assignment".to_owned(),
        };
        (root, builder, config, job)
    }

    const ARTIFACT: &str = r#"
schema_version = 2
course_definition_key = "test-course"
name = "Test course"
version = "1.0.0"
[[categories]]
number = 1
name = "New assignments"
[[categories.assignments]]
id = "new-assignment"
name = "New assignment"
backend = "artifact"
stages = [
  { id = "first", flag = { kind = "pure_random" } },
  { id = "second", flag = { kind = "pure_random" } },
]
[categories.assignments.build]
directory = "task"
builder = { shell = { entrypoint = "build.sh" } }
[[categories.assignments.build.output]]
key = "first-flag"
kind = { resource = "first.txt" }
media_type = "text/plain"
[[categories.assignments.build.output]]
key = "instructions"
kind = { readme = "readme.txt" }
[[categories.assignments.build.output]]
key = "parameters"
kind = { meta = "meta.json" }
"#;

    #[test]
    fn published_work_must_belong_to_the_configured_course_definition() {
        let (_root, builder, _cfg, job) = fixture(ARTIFACT, "exit 0\n");
        assert!(
            builder
                .validate_work_input(&job, "test-course", "new-assignment", "1.0.0", "artifact")
                .is_ok()
        );
        assert_eq!(
            builder
                .validate_work_input(&job, "other-course", "new-assignment", "1.0.0", "artifact")
                .unwrap_err(),
            "claimed course definition differs from worker contract"
        );
    }

    #[test]
    fn flag_derivation_is_stable_and_stage_specific() {
        let secret = b"a persistent secret with at least thirty two bytes";
        let generation = uuid::Uuid::new_v4();
        let first = derive_bytes(
            secret,
            b"assignment-flag-v1",
            &[generation.as_bytes(), b"task", b"a"],
        );
        assert_eq!(
            first,
            derive_bytes(
                secret,
                b"assignment-flag-v1",
                &[generation.as_bytes(), b"task", b"a"]
            )
        );
        assert_ne!(
            first,
            derive_bytes(
                secret,
                b"assignment-flag-v1",
                &[generation.as_bytes(), b"task", b"b"]
            )
        );
    }

    #[test]
    fn new_shell_assignment_receives_flags_and_publishes_declared_outputs() {
        let (_root, builder, cfg, job) = fixture(
            ARTIFACT,
            r#"
set -eu
cp "$AINIGMA_FLAGS_DIR/first" "$AINIGMA_OUTPUT_DIR/first.txt"
printf 'Read this first' > "$AINIGMA_OUTPUT_DIR/readme.txt"
printf '{"port":1337}' > "$AINIGMA_OUTPUT_DIR/meta.json"
"#,
        );
        assert!(
            !builder
                .scratch(&cfg, &job)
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
        assert!(
            result
                .artifact_ref
                .starts_with("generated://new-assignment/")
        );
        assert_eq!(result.digest.len(), 64);
    }

    #[test]
    fn instance_assignment_can_have_no_downloads() {
        let source = r#"
schema_version = 2
course_definition_key = "test-course"
name = "Test course"
version = "1.0.0"
[[categories]]
number = 1
name = "Instances"
[[categories.assignments]]
id = "new-assignment"
name = "New instance"
backend = "instance"
[categories.assignments.build]
directory = "task"
builder = { shell = { entrypoint = "build.sh" } }
[[categories.assignments.build.output]]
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
    fn instance_assignment_can_publish_downloads_with_its_image() {
        let source = r#"
schema_version = 2
course_definition_key = "test-course"
name = "Test course"
version = "1.0.0"
[[categories]]
number = 1
name = "Instances"
[[categories.assignments]]
id = "new-assignment"
name = "New instance"
backend = "instance"
[categories.assignments.build]
directory = "task"
builder = { shell = { entrypoint = "build.sh" } }
[[categories.assignments.build.output]]
kind = { instance = "image.txt" }
[[categories.assignments.build.output]]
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

    #[test]
    fn failed_entrypoint_output_is_captured_and_flags_are_redacted() {
        let (_root, builder, cfg, job) =
            fixture(ARTIFACT, "cat \"$AINIGMA_FLAGS_DIR/first\" >&2\nexit 3\n");
        let error = builder
            .build(&cfg, &job, &AtomicBool::new(false))
            .err()
            .unwrap();
        assert!(error.contains("assignment entrypoint exited with"));
        assert!(error.contains("flag{redacted}"), "{error}");
        assert_eq!(
            error.matches("flag{").count(),
            error.matches("flag{redacted}").count(),
            "a captured flag reached the terminal reason: {error}"
        );
        assert!(error.len() <= ENTRYPOINT_REASON_LINES * ENTRYPOINT_REASON_LINE_CHARS + 64);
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
}
