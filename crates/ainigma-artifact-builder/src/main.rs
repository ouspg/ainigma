//! Task artifact builder.
//!
//! Load one explicit contract or discover range tracks under
//! `AINIGMA_CHALLENGE_ROOT`. No track is compiled into this executable.
//!
//! Without arguments it runs the durable worker. `generate` builds one
//! teaching task locally from a throwaway secret, without a database or Storage.

use ainigma_artifact_builder::configured::{ConfiguredTaskBuild, EntrypointStderr};
use ainigma_artifact_builder::contract::TaskBuildContract;
use ainigma_artifact_builder::{Job, WorkerCatalog, WorkerConfig, run_worker, run_worker_once};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::Arc;
use std::sync::atomic::AtomicBool;
use tokio::signal::unix::{SignalKind, signal};
use uuid::Uuid;

const USAGE: &str = "usage: ainigma-artifact-builder [generate <task-id> <output-directory>]";

enum Command {
    Worker,
    Generate {
        task_key: String,
        output_directory: PathBuf,
    },
}

impl Command {
    fn parse(mut arguments: impl Iterator<Item = String>) -> Result<Self, String> {
        let Some(name) = arguments.next() else {
            return Ok(Self::Worker);
        };
        match (
            name.as_str(),
            arguments.next(),
            arguments.next(),
            arguments.next(),
        ) {
            ("generate", Some(task_key), Some(output_directory), None) => Ok(Self::Generate {
                task_key,
                output_directory: PathBuf::from(output_directory),
            }),
            _ => Err(USAGE.to_owned()),
        }
    }
}

fn main() -> ExitCode {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_default())
        .init();
    // Report through `Display`: a contract error then shows the offending TOML
    // line instead of the parser's debug representation.
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("ainigma-artifact-builder: {error}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let command = Command::parse(std::env::args().skip(1))?;
    let contract_path = std::env::var_os("AINIGMA_TRACK_CONTRACT").map(PathBuf::from);
    let project_root = std::env::var_os("AINIGMA_PROJECT_ROOT").map(PathBuf::from);
    let secret = || {
        std::env::var("FLAG_SALT")
            .map(String::into_bytes)
            .map_err(|_| "FLAG_SALT is required")
    };
    let builds: WorkerCatalog<ConfiguredTaskBuild> = if let Some(root) =
        std::env::var_os("AINIGMA_CHALLENGE_ROOT")
    {
        if contract_path.is_some() || project_root.is_some() {
            return Err("AINIGMA_CHALLENGE_ROOT cannot be combined with AINIGMA_TRACK_CONTRACT or AINIGMA_PROJECT_ROOT".into());
        }
        if root.is_empty() {
            return Err("AINIGMA_CHALLENGE_ROOT must not be empty".into());
        }
        if matches!(command, Command::Generate { .. }) {
            return Err("range images require a leased artifact-builder job".into());
        }
        ConfiguredTaskBuild::discover(Path::new(&root), secret()?)?.into()
    } else {
        let path =
            contract_path.ok_or("AINIGMA_TRACK_CONTRACT or AINIGMA_CHALLENGE_ROOT is required")?;
        let contract = TaskBuildContract::read(&path)?;
        let root = match project_root {
            Some(root) => root,
            None => std::env::current_dir()?,
        };
        if let Command::Generate {
            task_key,
            output_directory,
        } = command
        {
            return generate(contract, root, task_key, &output_directory);
        }
        Arc::new(ConfiguredTaskBuild::for_worker(
            contract,
            secret()?,
            root,
            &path,
        )?)
        .into()
    };
    let cfg = WorkerConfig::from_env()?;
    tokio::runtime::Runtime::new()?.block_on(async {
        let mut terminate = signal(SignalKind::terminate())?;
        let mut interrupt = signal(SignalKind::interrupt())?;
        let shutdown = cfg.shutdown_token();
        let worker = async {
            if std::env::var_os("AINIGMA_ARTIFACT_BUILDER_ONCE").is_some() {
                run_worker_once(cfg, builds).await.map(|_| ())
            } else {
                run_worker(cfg, builds).await
            }
        };
        tokio::pin!(worker);
        tokio::select! {
            result = &mut worker => return result,
            _ = terminate.recv() => {}
            _ = interrupt.recv() => {}
        }
        shutdown.cancel();
        worker.await
    })
}

/// Builds one task exactly as the worker would, but from a secret that
/// exists only for this run. Its flags and answers verify nothing, so they are
/// printed and the entrypoint's standard error is shown.
fn generate(
    contract: TaskBuildContract,
    project_root: PathBuf,
    task_key: String,
    output_directory: &Path,
) -> Result<(), Box<dyn std::error::Error>> {
    if contract.is_range() {
        return Err("range images require a leased artifact-builder job".into());
    }
    if contract.task(&task_key).is_none() {
        let known = contract
            .tasks()
            .iter()
            .map(|task| task.key())
            .collect::<Vec<_>>()
            .join(", ");
        return Err(
            format!("task '{task_key}' is not in the contract; it declares: {known}").into(),
        );
    }
    std::fs::create_dir_all(output_directory).map_err(|error| {
        format!(
            "cannot create output directory '{}': {error}",
            output_directory.display()
        )
    })?;
    let throwaway_secret = [Uuid::new_v4().into_bytes(), Uuid::new_v4().into_bytes()].concat();
    let build = ConfiguredTaskBuild::new(contract, throwaway_secret, project_root)?;
    let job = Job {
        managed_profile_id: None,
        operation_id: Uuid::nil(),
        lease_token: Uuid::new_v4(),
        generation_id: Uuid::new_v4(),
        task_key,
    };
    let output = build.build_in(
        output_directory,
        &job,
        &AtomicBool::new(false),
        EntrypointStderr::Inherit,
    )?;

    println!("task: {}", job.task_key);
    println!("generation: {}", job.generation_id);
    println!("artifact:   {}", output.artifact_ref);
    for verifier in &output.verifiers {
        println!(
            "answer:     {} = {}",
            verifier.stage_key, verifier.expected_answer
        );
    }
    for download in &output.downloads {
        println!(
            "download:   {} ({}, {} bytes, sha256 {}) {}",
            download.output_key(),
            download.media_type(),
            download.size_bytes(),
            download.digest(),
            download.path().display()
        );
    }
    for instruction in &output.instructions {
        println!(
            "instruction: {} = {}",
            instruction.output_key(),
            instruction.data()
        );
    }
    Ok(())
}
