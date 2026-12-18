//! The two blocking sandbox operations the supervisor runs on its background
//! threads: launch (or adopt) and stop. Both act on the engine by name and
//! redo their work from whatever the engine shows, so either is safe to run
//! again after a crash interrupted it.

use crate::config::{InstanceId, SandboxSpec, ServiceSpec};
use crate::error::{Result, WorkerError};
use crate::sandbox::{SandboxBackend, SandboxInstance};
use std::net::TcpStream;
use std::time::{Duration, Instant};

/// How long a stop waits for termination to be confirmed.
#[derive(Debug, Clone, Copy)]
pub struct StopPolicy {
    /// Upper bound for waiting until the sandbox is gone after `stop()`.
    pub confirm_timeout: Duration,
    /// Poll interval for the "is it gone" check.
    pub poll_interval: Duration,
}

impl Default for StopPolicy {
    fn default() -> Self {
        Self {
            confirm_timeout: Duration::from_secs(10),
            poll_interval: Duration::from_millis(100),
        }
    }
}

/// Start the sandbox for `spec` and verify that its service is ready. A
/// sandbox that already runs from exactly this specification is adopted
/// instead (its workload never starts twice); one that runs from another
/// specification is refused. A fresh launch that fails is stopped before the
/// error returns, while an adopted sandbox that fails its check is left
/// running for its cleanup.
pub fn launch(backend: &dyn SandboxBackend, spec: &SandboxSpec) -> Result<()> {
    spec.validate()?;
    let host_port = spec
        .service
        .as_ref()
        .map(ServiceSpec::allocated_port)
        .transpose()?;
    if backend.runtime() != spec.runtime {
        return Err(WorkerError::InvalidSpec(format!(
            "sandbox specification selects {:?}, but worker backend is {:?}",
            spec.runtime,
            backend.runtime()
        )));
    }
    let name = spec.instance_id();
    let instance = backend.attach(&name)?;
    if instance.try_connect_existing() {
        instance.validate_reuse(spec)?;
        return instance.reconnect(spec);
    }
    // Fail fast if the reserved host port is already bound by another process
    // (e.g. a leftover sandbox), so a collision is a clear up-front error
    // instead of a late boot failure deep in the runtime.
    if let Some(host_port) = host_port {
        check_host_port_free(host_port)?;
    }
    let result = instance.provision(spec);
    if result.is_err()
        && let Err(error) =
            confirm_termination(instance.as_ref(), &name, host_port, StopPolicy::default())
    {
        tracing::warn!(%error, "failed to stop a sandbox after its start failed");
    }
    result
}

/// Stop the sandbox, confirm that it is gone, release its image and, when
/// `remove` is set, delete it with its disk. A sandbox the engine does not
/// hold is already gone, so this is safe to repeat.
pub fn stop(
    backend: &dyn SandboxBackend,
    name: &InstanceId,
    host_port: Option<u16>,
    policy: StopPolicy,
    remove: bool,
) -> Result<()> {
    stop_with_cleanup(backend, name, host_port, policy, || remove).map(|_| ())
}

/// Check the worker's authority to remove storage after the blocking stop.
/// Return whether the disk was actually removed.
pub(crate) fn stop_with_cleanup(
    backend: &dyn SandboxBackend,
    name: &InstanceId,
    host_port: Option<u16>,
    policy: StopPolicy,
    should_remove: impl FnOnce() -> bool,
) -> Result<bool> {
    let instance = backend.attach(name)?;
    confirm_termination(instance.as_ref(), name, host_port, policy)?;
    let remove = should_remove();
    if remove {
        instance.cleanup_storage()?;
    }
    Ok(remove)
}

/// The termination part of a stop: stop the sandbox, wait until it is gone,
/// verify that its loopback port is closed, and release its image.
fn confirm_termination(
    instance: &dyn SandboxInstance,
    instance_id: &InstanceId,
    host_port: Option<u16>,
    policy: StopPolicy,
) -> Result<()> {
    // 1. Ask the selected backend to stop its identity-verified resource;
    //    a still-running sandbox is an error.
    if let Err(error) = instance.stop() {
        return Err(WorkerError::StopNotConfirmed {
            instance_id: instance_id.clone(),
            detail: format!("stop failed: {error}"),
        });
    }
    // The guest agent and the host-side port forward do not necessarily
    // disappear in the same scheduler turn.  Treat the policy as one overall
    // confirmation budget, rather than accepting a dead agent and checking
    // the forward exactly once (which races a real VMM teardown).
    let deadline = Instant::now() + policy.confirm_timeout;

    // 2. Wait for the sandbox to be gone (agent unreachable / process dead).
    wait_for_vm_gone(instance, instance_id, deadline, policy.poll_interval)?;
    // 3. Verify the loopback service port is closed (when a service is
    //    declared). A still-open port means the sandbox's process is not fully
    //    gone.
    if let Some(host_port) = host_port {
        check_host_port_closed(instance_id, host_port, deadline, policy.poll_interval)?;
    }
    instance.release_image()?;
    Ok(())
}

/// Fail fast if the reserved host port is already bound by another process.
/// The probe is released immediately, so a concurrent bind in the tiny window
/// before the sandbox starts would still surface as the runtime's own
/// `Address in use` error (a rare race, acceptable).
fn check_host_port_free(host_port: u16) -> Result<()> {
    match std::net::TcpListener::bind(("127.0.0.1", host_port)) {
        Ok(_probe) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::AddrInUse => {
            Err(WorkerError::InvalidSpec(format!(
                "host port {host_port} is already in use by another process"
            )))
        }
        Err(error) => Err(WorkerError::Io(error)),
    }
}

/// Wait until the sandbox is gone (agent unreachable / process dead), bounded by
/// the overall stop-confirmation deadline.
fn wait_for_vm_gone(
    instance: &dyn SandboxInstance,
    instance_id: &InstanceId,
    deadline: Instant,
    poll_interval: Duration,
) -> Result<()> {
    loop {
        if !instance.try_connect_existing() {
            return Ok(());
        }
        if Instant::now() >= deadline {
            return Err(WorkerError::StopNotConfirmed {
                instance_id: instance_id.clone(),
                detail: "sandbox is still reachable when its confirmation deadline elapsed"
                    .to_string(),
            });
        }
        sleep_until_next_probe(deadline, poll_interval);
    }
}

/// Verify the loopback service port is closed: a connection attempt must be
/// refused. The VMM may release the agent socket before releasing its host
/// forward, so retry within the same overall confirmation budget.  It remains
/// fail-closed if the forward never closes or if probes keep failing.
fn check_host_port_closed(
    instance_id: &InstanceId,
    host_port: u16,
    deadline: Instant,
    poll_interval: Duration,
) -> Result<()> {
    let address = std::net::SocketAddr::from(([127, 0, 0, 1], host_port));
    let detail = loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        let probe_timeout = remaining.min(poll_interval).max(Duration::from_millis(1));
        let detail = match TcpStream::connect_timeout(&address, probe_timeout) {
            Err(error) if error.kind() == std::io::ErrorKind::ConnectionRefused => return Ok(()),
            Ok(_still_listening) => format!("host port {host_port} is still open"),
            Err(error) => format!("host port {host_port} probe failed: {error}"),
        };
        if Instant::now() >= deadline {
            break detail;
        }
        sleep_until_next_probe(deadline, poll_interval);
    };
    Err(WorkerError::StopNotConfirmed {
        instance_id: instance_id.clone(),
        detail,
    })
}

fn sleep_until_next_probe(deadline: Instant, poll_interval: Duration) {
    let sleep_for = deadline
        .saturating_duration_since(Instant::now())
        .min(poll_interval);
    if !sleep_for.is_zero() {
        std::thread::sleep(sleep_for);
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::config::{ImageRef, IsolationProfile, LabId, ResourceSpec, SandboxRuntime};
    use crate::sandbox::fake::FakeEngine;
    use std::path::PathBuf;
    use uuid::Uuid;

    /// A lab sandbox without a service: no test binds a real loopback port.
    pub(crate) fn lab_spec(instance: u128) -> SandboxSpec {
        SandboxSpec {
            lab: LabId {
                instance: Uuid::from_u128(instance),
                incarnation: Uuid::from_u128(instance + 1_000),
            },
            runtime: SandboxRuntime::Podman,
            isolation: IsolationProfile::Standard,
            image: ImageRef::Tar(PathBuf::from("/artifacts/task.tar")),
            resources: ResourceSpec::default(),
            service: None,
        }
    }

    fn quick() -> StopPolicy {
        StopPolicy {
            confirm_timeout: Duration::from_millis(200),
            poll_interval: Duration::from_millis(10),
        }
    }

    #[test]
    fn a_launch_creates_a_sandbox_that_records_its_spec() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        launch(&engine, &spec).unwrap();
        assert!(engine.running(&spec.instance_id()));
        let listed = engine.list().unwrap();
        assert_eq!(listed[0].spec.as_ref(), Some(&spec));
    }

    #[test]
    fn an_unallocated_service_cannot_start_a_sandbox() {
        let engine = FakeEngine::default();
        let mut spec = lab_spec(1);
        spec.service = Some(ServiceSpec {
            guest_port: 31337,
            host_port: None,
            readiness: Default::default(),
        });
        assert!(matches!(
            launch(&engine, &spec),
            Err(WorkerError::InvalidSpec(_))
        ));
        assert!(engine.calls().is_empty());
    }

    #[test]
    fn a_running_sandbox_of_the_same_spec_is_adopted_not_started_again() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        launch(&engine, &spec).unwrap();
        let name = spec.instance_id();
        assert_eq!(engine.calls(), [format!("reconnect:{name}")]);
    }

    #[test]
    fn a_running_sandbox_of_another_spec_is_refused_and_kept() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        let mut other = spec.clone();
        other.resources.memory_mib += 1;
        engine.insert(&other, true);
        assert!(matches!(
            launch(&engine, &spec),
            Err(WorkerError::InvalidSpec(_))
        ));
        assert!(engine.running(&spec.instance_id()));
    }

    #[test]
    fn a_stopped_sandbox_is_replaced_by_a_fresh_launch() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        engine.insert(&spec, false);
        launch(&engine, &spec).unwrap();
        let name = spec.instance_id();
        assert!(engine.calls().contains(&format!("provision:{name}")));
        assert!(engine.running(&name));
    }

    #[test]
    fn a_failed_launch_leaves_no_running_sandbox() {
        let engine = FakeEngine::default();
        engine.fail_provisions(true);
        let spec = lab_spec(1);
        assert!(launch(&engine, &spec).is_err());
        assert!(!engine.running(&spec.instance_id()));
    }

    #[test]
    fn a_launch_refuses_a_spec_for_another_runtime() {
        let engine = FakeEngine::default();
        let mut spec = lab_spec(1);
        #[cfg(feature = "smolvm")]
        {
            spec.runtime = SandboxRuntime::SmolVm;
            assert!(launch(&engine, &spec).is_err());
        }
        spec.resources.cpus = 0;
        assert!(
            launch(&engine, &spec).is_err(),
            "an invalid spec is refused"
        );
        assert!(engine.calls().is_empty());
    }

    #[test]
    fn a_removing_stop_deletes_the_sandbox_and_repeats_safely() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let name = spec.instance_id();
        stop(&engine, &name, None, quick(), true).unwrap();
        assert!(!engine.exists(&name));
        stop(&engine, &name, None, quick(), true).unwrap();
    }

    #[test]
    fn a_keeping_stop_leaves_the_stopped_sandbox_listed() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let name = spec.instance_id();
        stop(&engine, &name, None, quick(), false).unwrap();
        assert!(engine.exists(&name) && !engine.running(&name));
    }

    #[test]
    fn a_failed_stop_keeps_the_sandbox() {
        let engine = FakeEngine::default();
        engine.fail_stops(true);
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let name = spec.instance_id();
        assert!(matches!(
            stop(&engine, &name, None, quick(), true),
            Err(WorkerError::StopNotConfirmed { .. })
        ));
        assert!(engine.running(&name));
    }

    #[test]
    fn a_launch_fails_fast_on_a_port_another_process_holds() {
        // Keep the OS-assigned listener open while obtaining its port, so no
        // other test process can take it in between.
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        let error = check_host_port_free(port).expect_err("a bound port is in use");
        assert!(error.to_string().contains("already in use"), "{error}");
        drop(listener);
        for _ in 0..20 {
            if check_host_port_free(port).is_ok() {
                return;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        check_host_port_free(port).expect("the port is free once its listener is gone");
    }

    #[test]
    fn a_stop_tolerates_a_port_forward_that_closes_a_moment_late() {
        // A real VMM can stop answering shortly before it releases its TCP
        // forward; the confirmation budget covers that window.
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        let closer = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(50));
            drop(listener);
        });
        check_host_port_closed(
            &InstanceId::from("late-forward"),
            port,
            Instant::now() + Duration::from_millis(250),
            Duration::from_millis(10),
        )
        .expect("a shortly delayed forward teardown is confirmed");
        closer.join().unwrap();
    }

    #[test]
    fn a_stop_is_unconfirmed_while_the_sandbox_stays_reachable() {
        let engine = FakeEngine::default();
        engine.ignore_stops(true);
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let name = spec.instance_id();
        assert!(matches!(
            stop(&engine, &name, None, quick(), true),
            Err(WorkerError::StopNotConfirmed { .. })
        ));
        assert!(engine.running(&name));
        assert_eq!(engine.count("delete", &name), 0, "nothing is deleted");
    }

    #[test]
    fn a_failed_image_release_or_delete_fails_the_stop_and_stays_retryable() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let name = spec.instance_id();
        engine.fail_releases(true);
        assert!(stop(&engine, &name, None, quick(), true).is_err());
        assert_eq!(
            engine.count("delete", &name),
            0,
            "the disk outlives an unreleased image"
        );
        engine.fail_releases(false);
        engine.fail_deletes(true);
        assert!(stop(&engine, &name, None, quick(), true).is_err());
        assert!(engine.exists(&name));
        engine.fail_deletes(false);
        stop(&engine, &name, None, quick(), true).unwrap();
        assert!(!engine.exists(&name));
        let calls = engine.calls();
        let released = calls.iter().rposition(|call| call.starts_with("release:"));
        let deleted = calls.iter().rposition(|call| call.starts_with("delete:"));
        assert!(
            released < deleted,
            "the image is released before the delete"
        );
    }

    #[test]
    fn a_stop_is_unconfirmed_while_the_loopback_port_stays_open() {
        let engine = FakeEngine::default();
        let spec = lab_spec(1);
        engine.insert(&spec, true);
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        let name = spec.instance_id();
        let error = stop(&engine, &name, Some(port), quick(), true).unwrap_err();
        assert!(error.to_string().contains("still open"), "{error}");
        assert!(engine.exists(&name), "an unconfirmed stop removes nothing");
        drop(listener);
        stop(&engine, &name, Some(port), quick(), true).unwrap();
        assert!(!engine.exists(&name));
    }
}
