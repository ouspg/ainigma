//! The real-sandbox worker pass (Phase 5): the worker's main loop with the
//! real backend, in two phases that simulate a worker crash.
//!
//! Phase `provision`: `run_worker` (the real loop) with an
//! `InMemoryCommandSource` provisions two real VMs through the loop
//! (the boot subprocess is a re-exec of this binary — the `_boot-vm`
//! delegation is exercised), then the process exits *without* stopping
//! them (a simulated crash — the VMs survive, the manifest is flushed
//! by the loop's `poll_completions`/`tick`).
//!
//! Phase `recover-drain`: a fresh supervisor (a worker restart) loads the
//! manifest, `recover()` re-adopts both VMs, and `drain_shutdown`
//! (the graceful-shutdown path) stops them with confirmed termination +
//! stop guards.
//!
//! Run:
//!     real_smolvm_worker <image.tar> provision
//!     real_smolvm_worker <image.tar> recover-drain

use ainigma_sandbox_worker::{
    InMemoryCommandSource, IsolationProfile, NoopStateSink, SandboxBackend, SandboxRuntime,
    SandboxSupervisor, SupervisorConfig, WorkerCommand, drain_shutdown, run_worker,
};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    // SmolVM launches the VM in a re-exec of this binary (`_boot-vm
    // <config>`); delegate exactly like the worker (main.rs) does.
    if std::env::args_os().nth(1).as_deref() == Some(std::ffi::OsStr::new("_boot-vm")) {
        let config = std::env::args_os()
            .nth(2)
            .ok_or("missing boot configuration path")?;
        smolvm::internal_boot::run(std::path::PathBuf::from(config))
            .map_err(|error| format!("boot VM: {error}"))?;
        return Ok(());
    }

    let args: Vec<String> = std::env::args().collect();
    let image = std::path::PathBuf::from(
        args.get(1)
            .cloned()
            .unwrap_or_else(|| "crates/ainigma-sandbox-worker/demo-image.tar".to_string()),
    );
    let phase = args
        .get(2)
        .cloned()
        .unwrap_or_else(|| "provision".to_string());
    assert!(image.exists(), "image not found: {}", image.display());

    let spec = |id: &str, port: Option<u16>| ainigma_sandbox_worker::SandboxSpec {
        instance_id: ainigma_sandbox_worker::InstanceId::from(id),
        assignment_id: ainigma_sandbox_worker::AssignmentId::from("worker-pass"),
        runtime: SandboxRuntime::SmolVm,
        isolation: IsolationProfile::Standard,
        image: ainigma_sandbox_worker::ImageRef::Tar(image.clone()),
        resources: Default::default(),
        service: port.map(|host_port| ainigma_sandbox_worker::ServiceSpec {
            guest_port: 31337,
            host_port: Some(host_port),
        }),
        lifetime: Duration::from_secs(1800),
        warn_ahead: Duration::from_secs(300),
    };

    match phase.as_str() {
        "provision" => {
            println!("phase 1: the worker loop provisions two real VMs ...");
            let supervisor = SandboxSupervisor::new(
                Arc::new(ainigma_sandbox_worker::SmolVmBackend),
                ainigma_sandbox_worker::StopGuardStore::default(),
                SupervisorConfig {
                    // A cold boot of the demo image takes ~2 min on this
                    // host; the default 120 s backstop would fail a
                    // healthy (but slow) start and the late completion
                    // would stop the VM (fail-closed). Give it room.
                    provisioning_timeout: Duration::from_secs(300),
                    ..SupervisorConfig::default()
                },
                Box::new(ainigma_sandbox_worker::JsonFileManifestStore::new(
                    ainigma_sandbox_worker::JsonFileManifestStore::default_path(),
                )),
            )
            .expect("supervisor");
            let mut supervisor = supervisor;
            supervisor.recover().expect("recover");

            let source = InMemoryCommandSource::new();
            let config = ainigma_sandbox_worker::WorkerConfig {
                tick_interval: Duration::from_millis(200),
                ..Default::default()
            };
            let shutdown = Arc::new(AtomicBool::new(false));
            source.push(WorkerCommand::Provision {
                spec: spec("worker-a", Some(40000)),
            });
            source.push(WorkerCommand::Provision {
                spec: spec("worker-b", Some(40001)),
            });
            let shutdown_for_thread = Arc::clone(&shutdown);
            let worker = std::thread::spawn(move || {
                let mut supervisor = supervisor;
                let mut source = source;
                let mut sink = NoopStateSink;
                run_worker(
                    &mut supervisor,
                    &mut source,
                    &mut sink,
                    &config,
                    &shutdown_for_thread,
                )
            });

            // Wait for both to be Running (probe the host directly —
            // the host is the source of truth for what is running).
            let backend = ainigma_sandbox_worker::SmolVmBackend;
            let deadline = Instant::now() + Duration::from_secs(300);
            loop {
                let a = vm_alive(&backend, &spec("worker-a", Some(40000)));
                let b = vm_alive(&backend, &spec("worker-b", Some(40001)));
                if a && b {
                    break;
                }
                if Instant::now() >= deadline {
                    panic!("the VMs did not start in time (a: {a}, b: {b})");
                }
                std::thread::sleep(Duration::from_millis(500));
            }
            println!("   both running (ports 40000/40001)");

            // Simulated crash: exit without stopping (the VMs survive —
            // they are detached; the manifest was flushed by the loop).
            shutdown.store(true, Ordering::SeqCst);
            worker.join().expect("worker thread");
            println!("phase 1 done (simulated crash — the VMs are left running)");
        }
        "recover-drain" => {
            println!("phase 2: worker restart — recover() + graceful drain ...");
            let mut supervisor = SandboxSupervisor::new(
                Arc::new(ainigma_sandbox_worker::SmolVmBackend),
                ainigma_sandbox_worker::StopGuardStore::default(),
                SupervisorConfig {
                    provisioning_timeout: Duration::from_secs(300),
                    ..SupervisorConfig::default()
                },
                Box::new(ainigma_sandbox_worker::JsonFileManifestStore::new(
                    ainigma_sandbox_worker::JsonFileManifestStore::default_path(),
                )),
            )
            .expect("supervisor");
            let report = supervisor.recover().expect("recover");
            let id = |s: &str| ainigma_sandbox_worker::InstanceId::from(s);
            assert!(
                report.readopted.contains(&id("worker-a"))
                    && report.readopted.contains(&id("worker-b")),
                "both re-adopted: {report:?}"
            );
            println!("   recover(): both re-adopted, alive");

            drain_shutdown(&mut supervisor, Duration::from_secs(120));
            for event in supervisor.drain_events() {
                println!("   drain event: {event:?}");
            }
            for id in ["worker-a", "worker-b"] {
                let record = supervisor
                    .list()
                    .into_iter()
                    .find(|record| record.instance_id().as_str() == id)
                    .expect("record");
                assert_eq!(
                    record.state,
                    ainigma_sandbox_worker::SandboxState::Stopped,
                    "{id} drained to a confirmed stop"
                );
            }
            println!("   drain: both confirmed stopped (guards written)");
            println!("PASS");
        }
        _ => panic!("unknown phase: {phase}"),
    }
    Ok(())
}

/// Probe the host for a named VM (the host is the source of truth for
/// what is running — not the manifest, which may lag the in-loop state).
fn vm_alive(
    backend: &ainigma_sandbox_worker::SmolVmBackend,
    spec: &ainigma_sandbox_worker::SandboxSpec,
) -> bool {
    match backend.attach(spec) {
        Ok(instance) => {
            let alive = instance.try_connect_existing();
            instance.detach();
            alive
        }
        Err(_) => false,
    }
}
