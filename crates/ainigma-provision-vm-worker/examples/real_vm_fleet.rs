//! Manual real-VM verification of the `VmSupervisor` fleet manager.
//!
//! This is a verification tool, **not part of the production build** — it is
//! an example, never shipped, and must be run explicitly. The binary must be
//! codesigned with the Hypervisor entitlement first (see the crate README):
//!
//! ```sh
//! cargo build -p ainigma-provision-vm-worker --example real_vm_fleet
//! codesign --force --sign - --entitlements vendor/smolvm/smolvm.entitlements \
//!     target/debug/real_vm_fleet
//! SMOLVM_LIB_DIR=$PWD/vendor/smolvm/lib \
//!     ./target/debug/real_vm_fleet crates/ainigma-provision-vm-worker/demo-image.tar
//! ```
//!
//! Scenario:
//! 1. start two real VMs (A: 40000, B: 40001) from the demo image
//!    (non-blocking start; the completion is awaited via
//!    `poll_start_completions`)
//! 2. `tick()` → healthy (no events)
//! 3. kill B's VM process out-of-band → `tick()` → `Died` (kept reserved)
//! 4. `destroy(B)` → the reservation is released
//! 5. `restart(A)` → fresh incarnation, reachable
//! 6. `stop(A)` → guard written; a plain `start` is blocked
//! 7. `restart(A)` → the restart owns the guard clear, fresh run
//! 8. `recover()` → re-adopts the running A
//! 9. `shutdown_all()` → confirmed stop, guard written
//! 10. the guard is cleaned up (explicit clear)

use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use ainigma_provision_vm_worker::{
    ImageRef, ResourceSpec, ServiceSpec, SmolVmBackend, StopGuardStore, SupervisorConfig,
    VmSpec, VmState, VmSupervisor,
};

fn spec(id: &str, image: &Path, host_port: u16) -> VmSpec {
    VmSpec {
        instance_id: id.to_string(),
        assignment_id: "fleet-demo".to_string(),
        image: ImageRef::Tar(image.to_path_buf()),
        resources: ResourceSpec::default(),
        service: Some(ServiceSpec {
            guest_port: 31337,
            host_port: Some(host_port),
        }),
        lifetime: Duration::from_secs(30 * 60),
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
    supervisor: &mut VmSupervisor,
    ids: &[&str],
) -> Result<(), Box<dyn std::error::Error>> {
    for _ in 0..600 {
        supervisor.poll_completions();
        let all_resolved = ids.iter().all(|id| {
            supervisor
                .list()
                .into_iter()
                .find(|record| record.instance_id() == *id)
                .map(|record| {
                    record.state != VmState::Starting
                        && record.state != ainigma_provision_vm_worker::VmState::Stopping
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
    if std::env::args_os().nth(1).as_deref()
        == Some(std::ffi::OsStr::new("_boot-vm"))
    {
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
            .unwrap_or_else(|| "crates/ainigma-provision-vm-worker/demo-image.tar".to_string()),
    );
    assert!(image.exists(), "image not found: {}", image.display());

    let guards = StopGuardStore::default();
    let mut supervisor = VmSupervisor::new(
        Arc::new(SmolVmBackend),
        guards.clone(),
        SupervisorConfig::default(),
    )?;

    // 1. Start two real VMs (non-blocking; wait for the completions).
    println!("1. starting two real VMs ...");
    supervisor.start(spec("fleet-a", &image, 40000))?;
    supervisor.start(spec("fleet-b", &image, 40001))?;
    wait_until_resolved(&mut supervisor, &["fleet-a", "fleet-b"])?;
    assert!(supervisor.info("fleet-a").expect("A exists").alive, "A alive");
    assert!(supervisor.info("fleet-b").expect("B exists").alive, "B alive");
    println!("   both alive (ports 40000/40001)");

    // 2. Healthy tick.
    let events = supervisor.tick();
    assert!(events.is_empty(), "healthy tick: {events:?}");
    println!("2. tick(): healthy");

    // 3. Kill B out-of-band; tick detects it.
    println!("3. killing B out-of-band ...");
    kill_vm_process("fleet-b")?;
    std::thread::sleep(Duration::from_millis(500));
    let events = supervisor.tick();
    assert!(
        events
            .iter()
            .any(|event| matches!(
                event,
                ainigma_provision_vm_worker::VmEvent::Died { instance_id }
                    if instance_id == "fleet-b"
            )),
        "tick reports B dead: {events:?}"
    );
    let record = supervisor
        .list()
        .into_iter()
        .find(|record| record.instance_id() == "fleet-b")
        .unwrap();
    assert_eq!(record.state, VmState::Died);
    assert!(record.counts_toward_capacity(), "Died stays reserved");
    println!("   tick(): B = Died, kept reserved");

    // 4. Destroy the dead B: the cleanup path releases the reservation
    //    (non-blocking; wait for the completion).
    supervisor.destroy("fleet-b")?;
    wait_until_resolved(&mut supervisor, &["fleet-b"])?;
    let record = supervisor
        .list()
        .into_iter()
        .find(|record| record.instance_id() == "fleet-b")
        .unwrap();
    assert!(!record.counts_toward_capacity(), "destroy releases B");
    println!("4. destroy(B): reservation released");

    // 5. Restart A: fresh incarnation, reachable.
    println!("5. restarting A ...");
    supervisor.restart("fleet-a")?;
    wait_until_resolved(&mut supervisor, &["fleet-a"])?;
    let info = supervisor.info("fleet-a").expect("A exists");
    assert!(info.alive, "restarted A alive");
    assert_eq!(info.record.incarnation, 2, "fresh incarnation");
    println!("   A restarted (incarnation 2), alive");

    // 6. Stop A: non-blocking; wait for the confirmed stop (guard
    //    written); a plain start is blocked.
    supervisor.stop("fleet-a")?;
    wait_until_resolved(&mut supervisor, &["fleet-a"])?;
    assert!(guards.load("fleet-a")?.is_some(), "guard written");
    let error = supervisor
        .start(spec("fleet-a", &image, 40000))
        .expect_err("a stopped VM refuses a plain start");
    assert!(
        matches!(error, ainigma_provision_vm_worker::WorkerError::VmUnavailable { .. }),
        "{error}"
    );
    println!("6. stop(A): guard written, plain start blocked ({error})");

    // 7. Restart A: owns the guard clear, fresh run.
    supervisor.restart("fleet-a")?;
    wait_until_resolved(&mut supervisor, &["fleet-a"])?;
    let info = supervisor.info("fleet-a").expect("A exists");
    assert!(info.alive, "restarted A alive");
    assert_eq!(info.record.incarnation, 3, "fresh incarnation");
    println!("7. restart(A): guard cleared, incarnation 3, alive");

    // 8. Recover: re-adopts the running A.
    let report = supervisor.recover()?;
    assert!(
        report.readopted.contains(&"fleet-a".to_string()),
        "A re-adopted: {report:?}"
    );
    assert!(report.quarantined.is_empty(), "no orphans: {report:?}");
    println!("8. recover(): A re-adopted, no orphans");

    // 9. Shutdown all: background stop ops; wait for the completion.
    supervisor.shutdown_all();
    wait_until_resolved(&mut supervisor, &["fleet-a"])?;
    let events = supervisor.drain_events();
    assert!(
        events.iter().any(|event| matches!(
            event,
            ainigma_provision_vm_worker::VmEvent::Stopped { instance_id, .. }
                if instance_id == "fleet-a"
        )),
        "shutdown_all stops A: {events:?}"
    );
    assert!(guards.load("fleet-a")?.is_some(), "guard written by shutdown_all");
    println!("9. shutdown_all(): A confirmed stopped, guard written");

    // 10. Clean up the guard (explicit clear).
    guards.clear("fleet-a")?;
    println!("10. guard cleared — PASS");
    Ok(())
}
