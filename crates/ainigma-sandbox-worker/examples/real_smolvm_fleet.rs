//! Manual real-VM verification of the `SandboxSupervisor` fleet manager.
//!
//! This is a verification tool, **not part of the production build** — it is
//! an example, never shipped, and must be run explicitly. The binary must be
//! codesigned with the Hypervisor entitlement first (see the crate README):
//!
//! ```sh
//! cargo build -p ainigma-sandbox-worker --example real_smolvm_fleet
//! codesign --force --sign - --entitlements vendor/smolvm/smolvm.entitlements \
//!     target/debug/real_smolvm_fleet
//! SMOLVM_LIB_DIR=$PWD/vendor/smolvm/lib \
//!     ./target/debug/real_smolvm_fleet crates/ainigma-sandbox-worker/demo-image.tar
//! ```
//!
//! Scenario:
//! 1. start two real VMs (A: 40000, B: 40001) from the demo image
//!    (non-blocking start; the completion is awaited via
//!    `poll_completions`)
//! 2. `tick()` → healthy (no events)
//! 3. **worker restart**: the supervisor ("worker") dies; the VMs survive
//!    (their boot subprocesses are reparented to init); a fresh
//!    supervisor loads the manifest and `recover()` re-adopts both with
//!    full fidelity
//! 4. kill B's VM process out-of-band → `tick()` → `Died` (kept reserved)
//! 5. `destroy(B)` → the reservation is released
//! 6. `restart(A)` → fresh incarnation, reachable
//! 7. `stop(A)` → guard written; a plain `start` is blocked
//! 8. `restart(A)` → the restart owns the guard clear, fresh run
//! 9. `recover()` → re-adopts the running A
//! 10. `shutdown_all()` → confirmed stop, guard written
//! 11. the guard is cleaned up (explicit clear)

use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use ainigma_sandbox_worker::{
    AssignmentId, ImageRef, InstanceId, IsolationProfile, JsonFileManifestStore, ResourceSpec,
    SandboxRuntime, SandboxSpec, SandboxState, SandboxSupervisor, ServiceSpec, SmolVmBackend,
    StopGuardStore, SupervisorConfig,
};

fn spec(id: &str, image: &Path, host_port: u16) -> SandboxSpec {
    SandboxSpec {
        instance_id: InstanceId::from(id),
        assignment_id: AssignmentId::from("fleet-demo"),
        runtime: SandboxRuntime::SmolVm,
        isolation: IsolationProfile::Standard,
        image: ImageRef::Tar(image.to_path_buf()),
        resources: ResourceSpec::default(),
        service: Some(ServiceSpec {
            guest_port: 31337,
            host_port: Some(host_port),
        }),
        lifetime: Duration::from_secs(30 * 60),
        warn_ahead: std::time::Duration::from_secs(300),
    }
}

/// Kill a VM's process out-of-band (crash simulation): find the VM's data
/// dir by its `name` file and SIGKILL the recorded agent PID.
fn kill_vm_process(name: &str) -> Result<(), Box<dyn std::error::Error>> {
    let vms = smolvm::agent::vm_cache_root();
    for entry in std::fs::read_dir(&vms)? {
        let entry = entry?;
        let name_file = entry.path().join("name");
        let is_target = std::fs::read_to_string(&name_file)
            .map(|n| n.trim() == name)
            .unwrap_or(false);
        if is_target {
            let pid: i32 = std::fs::read_to_string(entry.path().join("agent.pid"))?
                .lines()
                .next()
                .unwrap_or("")
                .trim()
                .parse()?;
            unsafe {
                libc::kill(pid, 9);
            }
            println!("  killed {name} (pid {pid})");
            return Ok(());
        }
    }
    Err(format!("VM data dir for {name} not found under {}", vms.display()).into())
}

/// Wait until the given records are no longer `Starting` (the real-VM
/// equivalent of the test helper; the worker loop would call
/// `poll_start_completions` continuously).
fn wait_until_resolved(
    supervisor: &mut SandboxSupervisor,
    ids: &[&str],
) -> Result<(), Box<dyn std::error::Error>> {
    for _ in 0..600 {
        supervisor.poll_completions();
        let all_resolved = ids.iter().all(|id| {
            supervisor
                .list()
                .into_iter()
                .find(|record| record.instance_id().as_str() == *id)
                .map(|record| {
                    record.state != SandboxState::Starting
                        && record.state != ainigma_sandbox_worker::SandboxState::Stopping
                })
                .unwrap_or(false)
        });
        if all_resolved {
            return Ok(());
        }
        std::thread::sleep(Duration::from_millis(500));
    }
    Err("start did not resolve within 5 minutes".into())
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    // SmolVM launches the VM in a re-exec of this binary (`_boot-vm
    // <config>`); delegate exactly like the CLI (main.rs) does.
    if std::env::args_os().nth(1).as_deref() == Some(std::ffi::OsStr::new("_boot-vm")) {
        let config = std::env::args_os()
            .nth(2)
            .ok_or("missing boot configuration path")?;
        smolvm::internal_boot::run(std::path::PathBuf::from(config))
            .map_err(|error| format!("boot VM: {error}"))?;
        return Ok(());
    }

    let image = std::path::PathBuf::from(
        std::env::args()
            .nth(1)
            .unwrap_or_else(|| "crates/ainigma-sandbox-worker/demo-image.tar".to_string()),
    );
    assert!(image.exists(), "image not found: {}", image.display());

    let guards = StopGuardStore::default();
    let make_supervisor = || -> Result<SandboxSupervisor, ainigma_sandbox_worker::WorkerError> {
        SandboxSupervisor::new(
            Arc::new(SmolVmBackend),
            guards.clone(),
            SupervisorConfig::default(),
            Box::new(JsonFileManifestStore::new(
                JsonFileManifestStore::default_path(),
            )),
        )
    };
    let mut supervisor = make_supervisor()?;
    supervisor.recover()?;

    // 1. Start two real VMs (non-blocking; wait for the completions). A
    //    recorded non-running VM (e.g. from a previous run's manifest) is
    //    restarted instead of plain-started (the record refuses it).
    println!("1. starting two real VMs ...");
    for (id, port) in [("fleet-a", 40000u16), ("fleet-b", 40001u16)] {
        let recorded = supervisor
            .list()
            .into_iter()
            .find(|record| record.instance_id().as_str() == id)
            .map(|record| record.state);
        if matches!(
            recorded,
            Some(SandboxState::Stopped | SandboxState::Failed | SandboxState::Died)
        ) {
            let id = InstanceId::from(id);
            supervisor.restart(&id)?;
        } else {
            supervisor.start(spec(id, &image, port))?;
        }
    }
    wait_until_resolved(&mut supervisor, &["fleet-a", "fleet-b"])?;
    let id = |s: &str| InstanceId::from(s);
    assert!(
        supervisor.info(&id("fleet-a")).expect("A exists").alive,
        "A alive"
    );
    assert!(
        supervisor.info(&id("fleet-b")).expect("B exists").alive,
        "B alive"
    );
    println!("   both alive (ports 40000/40001)");

    // 2. Healthy tick.
    let events = supervisor.tick();
    assert!(events.is_empty(), "healthy tick: {events:?}");
    println!("2. tick(): healthy");

    // 3. Worker restart: the supervisor dies (the VMs survive — their boot
    //    subprocesses are reparented to init); a fresh supervisor loads
    //    the manifest and re-adopts both VMs with full fidelity.
    println!("3. worker restart (the supervisor dies; the VMs survive) ...");
    drop(supervisor);
    let mut supervisor = make_supervisor()?;
    let report = supervisor.recover()?;
    assert!(
        report.readopted.iter().any(|id| id.as_str() == "fleet-a")
            && report.readopted.iter().any(|id| id.as_str() == "fleet-b"),
        "both VMs re-adopted: {report:?}"
    );
    assert!(
        supervisor.info(&id("fleet-a")).expect("A exists").alive,
        "A alive after the restart"
    );
    assert!(
        supervisor.info(&id("fleet-b")).expect("B exists").alive,
        "B alive after the restart"
    );
    println!("   recover(): both re-adopted, alive");

    // 4. Kill B out-of-band; tick detects it.
    println!("4. killing B out-of-band ...");
    kill_vm_process("fleet-b")?;
    std::thread::sleep(Duration::from_millis(500));
    let events = supervisor.tick();
    assert!(
        events.iter().any(|event| matches!(
            event,
            ainigma_sandbox_worker::SandboxEvent::Died { instance_id }
                if instance_id.as_str() == "fleet-b"
        )),
        "tick reports B dead: {events:?}"
    );
    let record = supervisor
        .list()
        .into_iter()
        .find(|record| record.instance_id().as_str() == "fleet-b")
        .unwrap();
    assert_eq!(record.state, SandboxState::Died);
    assert!(record.counts_toward_capacity(), "Died stays reserved");
    println!("   tick(): B = Died, kept reserved");

    // 5. Destroy the dead B: the cleanup path releases the reservation
    //    (non-blocking; wait for the completion).
    supervisor.destroy(&InstanceId::from("fleet-b"))?;
    wait_until_resolved(&mut supervisor, &["fleet-b"])?;
    let record = supervisor
        .list()
        .into_iter()
        .find(|record| record.instance_id().as_str() == "fleet-b")
        .unwrap();
    assert!(!record.counts_toward_capacity(), "destroy releases B");
    println!("5. destroy(B): reservation released");

    // 6. Restart A: fresh incarnation (one higher than before — the
    //    manifest persists between runs, so the absolute number
    //    accumulates), reachable.
    println!("6. restarting A ...");
    let incarnation_before = supervisor
        .list()
        .into_iter()
        .find(|record| record.instance_id().as_str() == "fleet-a")
        .unwrap()
        .incarnation;
    supervisor.restart(&InstanceId::from("fleet-a"))?;
    wait_until_resolved(&mut supervisor, &["fleet-a"])?;
    let info = supervisor
        .info(&InstanceId::from("fleet-a"))
        .expect("A exists");
    assert!(info.alive, "restarted A alive");
    assert_eq!(
        info.record.incarnation,
        incarnation_before + 1,
        "fresh incarnation"
    );
    println!(
        "   A restarted (incarnation {}), alive",
        info.record.incarnation
    );

    // 7. Stop A: non-blocking; wait for the confirmed stop (guard
    //    written); a plain start is blocked.
    supervisor.stop(&InstanceId::from("fleet-a"))?;
    wait_until_resolved(&mut supervisor, &["fleet-a"])?;
    assert!(
        guards.load(&InstanceId::from("fleet-a"))?.is_some(),
        "guard written"
    );
    let error = supervisor
        .start(spec("fleet-a", &image, 40000))
        .expect_err("a stopped VM refuses a plain start");
    assert!(
        matches!(
            error,
            ainigma_sandbox_worker::WorkerError::SandboxUnavailable { .. }
        ),
        "{error}"
    );
    println!("7. stop(A): guard written, plain start blocked ({error})");

    // 8. Restart A: owns the guard clear, fresh run.
    let incarnation_before = supervisor
        .list()
        .into_iter()
        .find(|record| record.instance_id().as_str() == "fleet-a")
        .unwrap()
        .incarnation;
    supervisor.restart(&InstanceId::from("fleet-a"))?;
    wait_until_resolved(&mut supervisor, &["fleet-a"])?;
    let info = supervisor
        .info(&InstanceId::from("fleet-a"))
        .expect("A exists");
    assert!(info.alive, "restarted A alive");
    assert_eq!(
        info.record.incarnation,
        incarnation_before + 1,
        "fresh incarnation"
    );
    println!(
        "8. restart(A): guard cleared, incarnation {}, alive",
        info.record.incarnation
    );

    // 9. Recover: re-adopts the running A.
    let report = supervisor.recover()?;
    assert!(
        report.readopted.contains(&InstanceId::from("fleet-a")),
        "A re-adopted: {report:?}"
    );
    assert!(report.quarantined.is_empty(), "no orphans: {report:?}");
    println!("9. recover(): A re-adopted, no orphans");

    // 10. Shutdown all: background stop ops; wait for the completion.
    supervisor.shutdown_all();
    wait_until_resolved(&mut supervisor, &["fleet-a"])?;
    let events = supervisor.drain_events();
    assert!(
        events.iter().any(|event| matches!(
            event,
            ainigma_sandbox_worker::SandboxEvent::Stopped { instance_id, .. }
                if instance_id.as_str() == "fleet-a"
        )),
        "shutdown_all stops A: {events:?}"
    );
    assert!(
        guards.load(&InstanceId::from("fleet-a"))?.is_some(),
        "guard written by shutdown_all"
    );
    println!("10. shutdown_all(): A confirmed stopped, guard written");

    // 11. Clean up the guard (explicit clear).
    guards.clear(&InstanceId::from("fleet-a"))?;
    println!("11. guard cleared — PASS");
    Ok(())
}
