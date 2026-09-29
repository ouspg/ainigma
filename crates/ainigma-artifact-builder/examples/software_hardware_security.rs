//! Course worker launcher. Assignment kinds and output paths are declared in
//! TOML; each assignment's shell entrypoint owns its build implementation.

use ainigma_artifact_builder::configured::ConfiguredAssignmentBuild;
use ainigma_artifact_builder::contract::AssignmentBuildContract;
use ainigma_artifact_builder::{WorkerConfig, run_worker, run_worker_once};
use std::path::PathBuf;
use std::sync::Arc;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_default())
        .init();
    let contract_source = match std::env::var_os("AINIGMA_COURSE_CONTRACT") {
        Some(path) => std::fs::read_to_string(path)?,
        None => include_str!("../contract/software_hardware_security.toml").to_owned(),
    };
    let contract = AssignmentBuildContract::parse(&contract_source)?;
    let secret = std::env::var("FLAG_SALT")?.into_bytes();
    let project_root = std::env::var_os("AINIGMA_PROJECT_ROOT")
        .map(PathBuf::from)
        .unwrap_or(std::env::current_dir()?);
    let build = Arc::new(ConfiguredAssignmentBuild::new(
        contract,
        secret,
        project_root,
    )?);
    let cfg = WorkerConfig::from_env()?;
    if std::env::var_os("AINIGMA_ARTIFACT_BUILDER_ONCE").is_some() {
        run_worker_once(cfg, build).await?;
    } else {
        run_worker(cfg, build).await?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use ainigma_artifact_builder::contract::{AnswerSource, AssignmentBackend};

    #[test]
    fn bundled_contract_covers_shellcoding_and_week_four() {
        let contract = AssignmentBuildContract::parse(include_str!(
            "../contract/software_hardware_security.toml"
        ))
        .unwrap();
        assert_eq!(
            contract.course_definition_key(),
            "software-hardware-security"
        );
        for key in [
            "shellcoding-lab3-task-1",
            "shellcoding-lab3-task-2",
            "shellcoding-lab3-task-3a",
            "shellcoding-lab3-task-3b",
        ] {
            let assignment = contract.assignment(key).unwrap();
            assert_eq!(assignment.backend(), AssignmentBackend::Instance);
            assert_eq!(assignment.version(), "1.0.1");
            assert_eq!(assignment.stages().len(), 1);
            assert_eq!(assignment.stages()[0].source(), AnswerSource::PureRandom);
        }
        let week4 = contract.assignment("week4-malware-task-1").unwrap();
        assert_eq!(week4.backend(), AssignmentBackend::Artifact);
        assert_eq!(week4.version(), "1.0.2");
        assert_eq!(week4.stages()[0].source(), AnswerSource::Builder);
        assert_eq!(week4.build().unwrap().outputs().len(), 3);
        let task2 = contract.assignment("week4-malware-task-2").unwrap();
        assert_eq!(task2.backend(), AssignmentBackend::Artifact);
        assert_eq!(task2.version(), "1.0.2");
        assert_eq!(task2.stages().len(), 12);
    }
}
