use ainigma_artifact_builder::configured::ConfiguredTaskBuild;
use ainigma_artifact_builder::contract::TaskBuildContract;
use ainigma_artifact_builder::{BuildableVersion, Job, TaskBuild, WorkerConfig};
use serde_json::json;
use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::AtomicBool;
use tempfile::{TempDir, tempdir};
use uuid::Uuid;

const CONTRACT: &str = r#"
schema_version = 3
track_key = "contract-fixture"
name = "Contract fixture"
version = "1.2.0"
duration_seconds = 90

[ingress]
ticket_ttl_seconds = 60
max_concurrent_sessions = 2
bucket_capacity = 5

[[categories]]
number = 1
name = "HTTP"
category_key = "http"

[[categories.tasks]]
id = "status-page"
alias = "status"
name = "Status page"
version = "1.2.1"
backend = "instance"
points = 12
stages = [{ id = "answer", weight = 1, required = true, flag = { kind = "pure_random" } }]

[categories.tasks.build]
directory = "fixture"
builder = { shell = {} }
inputs = ["status.txt"]
parameters = { INPUT = "status.txt" }

[[categories.tasks.build.output]]
kind = { instance = "image-id.txt" }
"#;

fn fixture() -> TempDir {
    let root = tempdir().unwrap();
    let sources = root.path().join("fixture");
    fs::create_dir(&sources).unwrap();
    fs::write(root.path().join("track.toml"), CONTRACT).unwrap();
    fs::write(
        sources.join("entrypoint.sh"),
        ": > \"${0%/*}/ran-entrypoint\"\n",
    )
    .unwrap();
    fs::write(sources.join("status.txt"), "ok\n").unwrap();
    root
}

fn worker(root: &Path) -> Result<ConfiguredTaskBuild, String> {
    ConfiguredTaskBuild::for_worker(
        TaskBuildContract::parse(CONTRACT).unwrap(),
        vec![0x54; 32],
        root.to_path_buf(),
        &root.join("track.toml"),
    )
}

fn challenge(root: &Path, directory: &str, track_key: &str) -> PathBuf {
    let child = root.join(directory);
    fs::create_dir(&child).unwrap();
    fs::write(child.join("entrypoint.sh"), "exit 1\n").unwrap();
    fs::write(child.join("status.txt"), "ok\n").unwrap();
    let contract = child.join("challenge.toml");
    fs::write(
        &contract,
        CONTRACT.replace("contract-fixture", track_key).replace(
            "directory = \"fixture\"",
            &format!("directory = \"{directory}\""),
        ),
    )
    .unwrap();
    contract
}

#[test]
fn worker_discovers_immediate_challenges_by_track_key() {
    let project = tempdir().unwrap();
    let root = project.path();
    fs::write(root.join("challenge.toml"), "invalid TOML").unwrap();
    fs::create_dir_all(root.join("ignored/nested")).unwrap();
    fs::write(root.join("ignored/nested/challenge.toml"), "invalid TOML").unwrap();
    assert!(
        ConfiguredTaskBuild::discover(root, vec![0x54; 32])
            .unwrap()
            .is_empty()
    );

    challenge(root, "first-path", "track-z");
    challenge(root, "last-path", "track-a");
    let builders = ConfiguredTaskBuild::discover(root, vec![0x54; 32]).unwrap();
    assert_eq!(
        builders.keys().map(String::as_str).collect::<Vec<_>>(),
        ["track-a", "track-z"]
    );
    for (track_key, builder) in &builders {
        assert_eq!(
            builder.buildable(),
            [BuildableVersion {
                track_key: track_key.clone(),
                task_key: "status-page".into(),
                version: "1.2.1".into(),
            }]
        );
        assert_eq!(
            builder.range_inventory().unwrap()["track_key"],
            track_key.as_str()
        );
    }
}

#[test]
fn worker_rejects_duplicate_track_keys() {
    let project = tempdir().unwrap();
    let root = project.path();
    challenge(root, "one", "same-track");
    challenge(root, "two", "same-track");
    let error = ConfiguredTaskBuild::discover(root, vec![0x54; 32])
        .err()
        .expect("duplicate track keys must reject discovery");
    assert!(error.contains("same-track"), "{error}");
}

#[test]
fn worker_rejects_linked_challenges_and_cross_track_sources() {
    let project = tempdir().unwrap();
    let root = project.path();
    let contract = challenge(root, "one", "track-one");
    challenge(root, "two", "track-two");

    let alias = root.join("linked-track");
    symlink("one", &alias).unwrap();
    assert!(ConfiguredTaskBuild::discover(root, vec![0x54; 32]).is_err());
    fs::remove_file(alias).unwrap();

    let original = contract.with_file_name("original.toml");
    fs::rename(&contract, &original).unwrap();
    symlink("original.toml", &contract).unwrap();
    assert!(ConfiguredTaskBuild::discover(root, vec![0x54; 32]).is_err());
    fs::remove_file(&contract).unwrap();

    let source = fs::read_to_string(original).unwrap();
    fs::write(
        &contract,
        source.replace("directory = \"one\"", "directory = \"two\""),
    )
    .unwrap();
    let error = ConfiguredTaskBuild::discover(root, vec![0x54; 32])
        .err()
        .expect("a track must snapshot only its own sources");
    assert!(error.contains("build directory"), "{error}");
}

#[test]
fn service_is_validated_and_bound_to_the_source_digest() {
    let project = fixture();
    let root = project.path();
    let inventory = |service: &str| {
        let source = CONTRACT.replace("points = 12", &format!("points = 12\nservice = {service}"));
        let contract = TaskBuildContract::parse(&source).unwrap();
        let builder = ConfiguredTaskBuild::for_worker(
            contract,
            vec![0x54; 32],
            root.to_path_buf(),
            &root.join("track.toml"),
        )
        .unwrap();
        builder.range_inventory().unwrap()["tasks"][0].clone()
    };
    let tcp = inventory("{ port = 2222 }");
    let ssh = inventory(r#"{ port = 2222, readiness = { type = "ssh" } }"#);
    let http = inventory(r#"{ port = 2222, readiness = { type = "http", path = "/health" } }"#);
    assert_eq!(
        tcp["service"],
        json!({"port":2222,"readiness":{"type":"tcp"}})
    );
    assert_eq!(ssh["service"]["readiness"], json!({"type":"ssh"}));
    assert_eq!(
        http["service"]["readiness"],
        json!({"type":"http","path":"/health","status":200})
    );
    assert_ne!(tcp["digest"], ssh["digest"]);
    assert_ne!(ssh["digest"], http["digest"]);
    assert_ne!(
        http["digest"],
        inventory(
            r#"{ port = 2222, readiness = { type = "http", path = "/health", status = 204 } }"#
        )["digest"]
    );
    for service in [
        "[22]",
        "{ port = 0 }",
        "{ port = 22.0 }",
        r#"{ port = 80, readiness = { type = "http", path = "/", status = 2e2 } }"#,
    ] {
        let bad = CONTRACT.replace("points = 12", &format!("points = 12\nservice = {service}"));
        assert!(TaskBuildContract::parse(&bad).is_err(), "{service}");
    }
}

#[test]
fn worker_publishes_inventory_from_the_declared_source_snapshot() {
    let project = fixture();
    let root = project.path();
    let builder = worker(root).unwrap();
    assert_eq!(
        builder.buildable(),
        [BuildableVersion {
            track_key: "contract-fixture".into(),
            task_key: "status-page".into(),
            version: "1.2.1".into(),
        }]
    );

    let inventory = builder.range_inventory().unwrap();
    let digest = inventory["tasks"][0]["digest"].as_str().unwrap();
    assert_eq!(digest.len(), 64);
    assert!(
        digest
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
    );
    assert_eq!(
        *inventory,
        json!({
            "track_key": "contract-fixture",
            "version": "1.2.0",
            "duration_seconds": 90,
            "ingress": {
                "ticket_ttl_seconds": 60,
                "rate_limit_enabled": true,
                "max_concurrent_sessions": 2,
                "bucket_capacity": 5,
                "refill_tokens": 60,
                "refill_period_seconds": 60,
                "rolling_hour_limit": 1000,
                "cooldown_initial_seconds": 5,
                "cooldown_second_seconds": 15,
                "cooldown_max_seconds": 60,
                "strike_decay_seconds": 300
            },
            "tasks": [{
                "key": "status-page",
                "version": "1.2.1",
                "alias": "status",
                "points": 12,
                "stages": [{
                    "id": "answer", "weight": 1, "required": true,
                    "flag": { "kind": "pure_random" }
                }],
                "digest": digest
            }]
        })
    );

    fs::write(root.join("fixture/notes.txt"), "undeclared\n").unwrap();
    assert_eq!(worker(root).unwrap().range_inventory(), Some(inventory));
    fs::write(root.join("fixture/status.txt"), "changed\n").unwrap();
    let updated = worker(root).unwrap();
    assert_ne!(
        updated.range_inventory().unwrap()["tasks"][0]["digest"],
        digest
    );
    assert_eq!(
        builder.range_inventory().unwrap()["tasks"][0]["digest"],
        digest
    );
    assert!(!root.join("fixture/ran-entrypoint").exists());
}

#[test]
fn worker_rejects_missing_sources_and_an_aborted_build_creates_no_scratch() {
    let project = fixture();
    let root = project.path();
    let builder = worker(root).unwrap();
    fs::remove_file(root.join("fixture/status.txt")).unwrap();
    let error = worker(root).err().expect("a declared source is required");
    assert!(error.contains("status.txt"), "{error}");

    let workdir = root.join("work");
    let config = WorkerConfig::new(String::new(), Uuid::nil(), workdir.clone());
    let job = Job {
        managed_profile_id: Some(Uuid::new_v4()),
        operation_id: Uuid::new_v4(),
        lease_token: Uuid::new_v4(),
        generation_id: Uuid::new_v4(),
        task_key: "status-page".into(),
    };
    let error = builder
        .build(&config, &job, &AtomicBool::new(true))
        .err()
        .expect("an aborted lease cannot build");
    assert!(error.contains("lease was lost"), "{error}");
    assert!(!workdir.exists());
    assert!(!root.join("fixture/ran-entrypoint").exists());
}

#[test]
fn private_entrypoint_diagnostics_never_reach_the_build_failure() {
    let project = fixture();
    let root = project.path();
    fs::write(
        root.join("fixture/entrypoint.sh"),
        r#"test -z "${AINIGMA_ANSWERS_FILE+x}" || exit 6
printf 'private diagnostic' >&2
cat "$AINIGMA_SEED_FILE" >&2
exit 7
"#,
    )
    .unwrap();
    let builder = worker(root).unwrap();
    let config = WorkerConfig::new(String::new(), Uuid::nil(), root.join("work"));
    let job = Job {
        managed_profile_id: Some(Uuid::new_v4()),
        operation_id: Uuid::new_v4(),
        lease_token: Uuid::new_v4(),
        generation_id: Uuid::new_v4(),
        task_key: "status-page".into(),
    };
    let error = builder
        .build(&config, &job, &AtomicBool::new(false))
        .err()
        .expect("fixture entrypoint should fail");
    builder.cleanup(&job, &config);
    assert!(
        error.ends_with("exit status: 7"),
        "expected only a safe exit status"
    );
    assert!(!error.contains("private diagnostic"));
}

#[test]
fn generate_rejects_range_tasks_before_creating_output() {
    let project = fixture();
    let root = project.path();
    let output_dir = root.join("generated");
    let output = Command::new(env!("CARGO_BIN_EXE_ainigma-artifact-builder"))
        .env_clear()
        .env("AINIGMA_TRACK_CONTRACT", root.join("track.toml"))
        .env("AINIGMA_PROJECT_ROOT", root)
        .args(["generate", "status-page"])
        .arg(&output_dir)
        .output()
        .unwrap();
    let error = String::from_utf8_lossy(&output.stderr);
    assert!(!output.status.success());
    assert!(
        error.contains("range images require a leased artifact-builder job"),
        "{error}"
    );
    assert!(output.stdout.is_empty());
    assert!(!output_dir.exists());
    assert!(!root.join("fixture/ran-entrypoint").exists());
}

#[test]
fn directory_configuration_only_accepts_worker_mode() {
    let project = tempdir().unwrap();
    let root = project.path();
    let contract = challenge(root, "first", "track-first");
    let output_dir = root.join("generated");
    let command = || {
        let mut command = Command::new(env!("CARGO_BIN_EXE_ainigma-artifact-builder"));
        command.env_clear().env("AINIGMA_CHALLENGE_ROOT", root);
        command
    };

    let output = command()
        .args(["generate", "status-page"])
        .arg(&output_dir)
        .output()
        .unwrap();
    let error = String::from_utf8_lossy(&output.stderr);
    assert!(!output.status.success());
    assert!(
        error.contains("range images require a leased artifact-builder job"),
        "{error}"
    );
    assert!(!output_dir.exists());

    for (variable, path) in [
        ("AINIGMA_TRACK_CONTRACT", contract.as_path()),
        ("AINIGMA_PROJECT_ROOT", root),
    ] {
        let output = command().env(variable, path).output().unwrap();
        let error = String::from_utf8_lossy(&output.stderr);
        assert!(!output.status.success());
        assert!(
            error.contains("AINIGMA_CHALLENGE_ROOT cannot be combined") && error.contains(variable),
            "{error}"
        );
    }
}
