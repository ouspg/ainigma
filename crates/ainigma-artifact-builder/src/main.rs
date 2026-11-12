//! Assignment artifact builder.
//!
//! The course contract TOML named by `AINIGMA_COURSE_CONTRACT` declares every
//! assignment, and each assignment's shell entrypoint owns its build. No course
//! is compiled into this executable.
//!
//! Without arguments it runs the durable worker. `generate` builds one
//! assignment locally from a throwaway secret, without a database or Storage.

use ainigma_artifact_builder::configured::{ConfiguredAssignmentBuild, EntrypointStderr};
use ainigma_artifact_builder::contract::AssignmentBuildContract;
use ainigma_artifact_builder::{Job, WorkerConfig, run_worker, run_worker_once};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::Arc;
use std::sync::atomic::AtomicBool;
use uuid::Uuid;

const USAGE: &str = "usage: ainigma-artifact-builder [generate <assignment-id> <output-directory>]";

enum Command {
    Worker,
    Generate {
        assignment_key: String,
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
            ("generate", Some(assignment_key), Some(output_directory), None) => {
                Ok(Self::Generate {
                    assignment_key,
                    output_directory: PathBuf::from(output_directory),
                })
            }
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
    let contract_path = std::env::var_os("AINIGMA_COURSE_CONTRACT")
        .map(PathBuf::from)
        .ok_or("AINIGMA_COURSE_CONTRACT is required")?;
    let contract_source = std::fs::read_to_string(&contract_path).map_err(|error| {
        format!(
            "cannot read course contract '{}': {error}",
            contract_path.display()
        )
    })?;
    let contract = AssignmentBuildContract::parse(&contract_source)?;
    let project_root = match std::env::var_os("AINIGMA_PROJECT_ROOT") {
        Some(root) => PathBuf::from(root),
        None => std::env::current_dir()?,
    };
    match command {
        Command::Worker => {
            tracing::info!(
                contract = %contract_path.display(),
                course = contract.course_definition_key(),
                assignments = contract.assignments().len(),
                "course contract loaded"
            );
            let secret = std::env::var("FLAG_SALT")
                .map_err(|_| "FLAG_SALT is required")?
                .into_bytes();
            let build = Arc::new(ConfiguredAssignmentBuild::new(
                contract,
                secret,
                project_root,
            )?);
            let cfg = WorkerConfig::from_env()?;
            tokio::runtime::Runtime::new()?.block_on(async {
                if std::env::var_os("AINIGMA_ARTIFACT_BUILDER_ONCE").is_some() {
                    run_worker_once(cfg, build).await.map(|_| ())
                } else {
                    run_worker(cfg, build).await
                }
            })
        }
        Command::Generate {
            assignment_key,
            output_directory,
        } => generate(contract, project_root, assignment_key, &output_directory),
    }
}

/// Builds one assignment exactly as the worker would, but from a secret that
/// exists only for this run. Its flags and answers verify nothing, so they are
/// printed and the entrypoint's standard error is shown.
fn generate(
    contract: AssignmentBuildContract,
    project_root: PathBuf,
    assignment_key: String,
    output_directory: &Path,
) -> Result<(), Box<dyn std::error::Error>> {
    if contract.assignment(&assignment_key).is_none() {
        let known = contract
            .assignments()
            .iter()
            .map(|assignment| assignment.key())
            .collect::<Vec<_>>()
            .join(", ");
        return Err(format!(
            "assignment '{assignment_key}' is not in the contract; it declares: {known}"
        )
        .into());
    }
    std::fs::create_dir_all(output_directory).map_err(|error| {
        format!(
            "cannot create output directory '{}': {error}",
            output_directory.display()
        )
    })?;
    let throwaway_secret = [Uuid::new_v4().into_bytes(), Uuid::new_v4().into_bytes()].concat();
    let build = ConfiguredAssignmentBuild::new(contract, throwaway_secret, project_root)?;
    let job = Job {
        operation_id: Uuid::nil(),
        lease_token: Uuid::new_v4(),
        generation_id: Uuid::new_v4(),
        assignment_key,
    };
    let output = build.build_in(
        output_directory,
        &job,
        &AtomicBool::new(false),
        EntrypointStderr::Inherit,
    )?;

    println!("assignment: {}", job.assignment_key);
    println!("generation: {}", job.generation_id);
    println!("artifact:   {}", output.artifact_ref);
    for verifier in &output.verifiers {
        println!(
            "answer:     {} = {}",
            verifier.subpart_key, verifier.expected_answer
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
