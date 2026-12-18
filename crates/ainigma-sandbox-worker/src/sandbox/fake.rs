//! An in-memory engine for tests: sandboxes by name, each with the
//! specification recorded on it and whether it runs. Clones share one engine,
//! so a test can change what the "engine" reports while a worker uses it.

use super::{ListedSandbox, SandboxBackend, SandboxInstance, spec_label};
use crate::{InstanceId, Result, SandboxRuntime, SandboxSpec, WorkerError};
use std::collections::BTreeMap;
use std::sync::{Arc, Mutex, mpsc};
use std::time::Duration;

#[derive(Clone, Default)]
pub(crate) struct FakeEngine(Arc<Mutex<Engine>>);

#[derive(Default)]
struct Engine {
    sandboxes: BTreeMap<String, Sandbox>,
    fail_provisions: bool,
    fail_reconnects: bool,
    fail_stops: bool,
    /// A stop the engine accepts but that leaves the sandbox running.
    ignore_stops: bool,
    fail_releases: bool,
    fail_deletes: bool,
    provision_delay: Duration,
    provision_gate: Option<mpsc::Receiver<()>>,
    stop_delay: Duration,
    stop_gate: Option<mpsc::Receiver<()>>,
    list_fails: bool,
    calls: Vec<String>,
}

struct Sandbox {
    label: Option<String>,
    running: bool,
    /// The engine cannot tell whether it runs.
    liveness_unknown: bool,
}

impl FakeEngine {
    /// A sandbox the engine already holds, as an earlier process created it.
    pub(crate) fn insert(&self, spec: &SandboxSpec, running: bool) {
        self.insert_labelled(
            spec.instance_id().as_str(),
            Some(spec_label(spec).unwrap()),
            running,
        );
    }

    /// A sandbox with an arbitrary (or no) specification label.
    pub(crate) fn insert_labelled(&self, name: &str, label: Option<String>, running: bool) {
        self.lock().sandboxes.insert(
            name.to_string(),
            Sandbox {
                label,
                running,
                liveness_unknown: false,
            },
        );
    }

    pub(crate) fn exists(&self, name: &InstanceId) -> bool {
        self.lock().sandboxes.contains_key(name.as_str())
    }

    pub(crate) fn running(&self, name: &InstanceId) -> bool {
        self.lock()
            .sandboxes
            .get(name.as_str())
            .is_some_and(|sandbox| sandbox.running)
    }

    /// The sandbox's process dies on its own.
    pub(crate) fn kill(&self, name: &InstanceId) {
        if let Some(sandbox) = self.lock().sandboxes.get_mut(name.as_str()) {
            sandbox.running = false;
        }
    }

    /// The engine stops reporting whether the sandbox runs.
    pub(crate) fn hide_liveness(&self, name: &InstanceId) {
        if let Some(sandbox) = self.lock().sandboxes.get_mut(name.as_str()) {
            sandbox.liveness_unknown = true;
        }
    }

    /// Something outside the worker deletes the sandbox.
    pub(crate) fn delete(&self, name: &InstanceId) {
        self.lock().sandboxes.remove(name.as_str());
    }

    pub(crate) fn fail_provisions(&self, fail: bool) {
        self.lock().fail_provisions = fail;
    }

    pub(crate) fn fail_reconnects(&self, fail: bool) {
        self.lock().fail_reconnects = fail;
    }

    pub(crate) fn fail_stops(&self, fail: bool) {
        self.lock().fail_stops = fail;
    }

    pub(crate) fn ignore_stops(&self, ignore: bool) {
        self.lock().ignore_stops = ignore;
    }

    pub(crate) fn fail_releases(&self, fail: bool) {
        self.lock().fail_releases = fail;
    }

    pub(crate) fn fail_deletes(&self, fail: bool) {
        self.lock().fail_deletes = fail;
    }

    pub(crate) fn delay_provisions(&self, delay: Duration) {
        self.lock().provision_delay = delay;
    }

    pub(crate) fn pause_next_provision(&self) -> mpsc::Sender<()> {
        let (resume, gate) = mpsc::channel();
        self.lock().provision_gate = Some(gate);
        resume
    }

    pub(crate) fn delay_stops(&self, delay: Duration) {
        self.lock().stop_delay = delay;
    }

    pub(crate) fn pause_next_stop(&self) -> mpsc::Sender<()> {
        let (resume, gate) = mpsc::channel();
        self.lock().stop_gate = Some(gate);
        resume
    }

    pub(crate) fn fail_lists(&self, fail: bool) {
        self.lock().list_fails = fail;
    }

    /// The engine operations run so far, as `operation:name`.
    pub(crate) fn calls(&self) -> Vec<String> {
        self.lock().calls.clone()
    }

    /// How often `operation` ran on the sandbox of that name.
    pub(crate) fn count(&self, operation: &str, name: &InstanceId) -> usize {
        let call = format!("{operation}:{name}");
        self.lock()
            .calls
            .iter()
            .filter(|made| **made == call)
            .count()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Engine> {
        self.0.lock().unwrap()
    }
}

fn simulated(detail: &str) -> WorkerError {
    WorkerError::SandboxRuntime {
        runtime: "fake",
        detail: detail.into(),
    }
}

impl SandboxBackend for FakeEngine {
    fn runtime(&self) -> SandboxRuntime {
        SandboxRuntime::Podman
    }

    fn attach(&self, name: &InstanceId) -> Result<Box<dyn SandboxInstance>> {
        Ok(Box::new(FakeSandbox {
            engine: self.clone(),
            name: name.clone(),
        }))
    }

    fn list(&self) -> Result<Vec<ListedSandbox>> {
        let mut engine = self.lock();
        engine.calls.push("list".into());
        if engine.list_fails {
            return Err(simulated("simulated list failure"));
        }
        Ok(engine
            .sandboxes
            .iter()
            .map(|(name, sandbox)| {
                let running = (!sandbox.liveness_unknown).then_some(sandbox.running);
                ListedSandbox::new(name.clone(), sandbox.label.as_deref(), running)
            })
            .collect())
    }
}

struct FakeSandbox {
    engine: FakeEngine,
    name: InstanceId,
}

impl FakeSandbox {
    fn record(&self, operation: &str) {
        self.engine
            .lock()
            .calls
            .push(format!("{operation}:{}", self.name));
    }
}

impl SandboxInstance for FakeSandbox {
    fn try_connect_existing(&self) -> bool {
        self.engine.running(&self.name)
    }

    fn validate_reuse(&self, spec: &SandboxSpec) -> Result<()> {
        let recorded = self
            .engine
            .lock()
            .sandboxes
            .get(self.name.as_str())
            .and_then(|sandbox| sandbox.label.as_deref())
            .and_then(super::parse_spec_label);
        if recorded.as_ref() != Some(spec) {
            return Err(WorkerError::InvalidSpec(
                "the sandbox was created from another specification".into(),
            ));
        }
        Ok(())
    }

    fn provision(&self, spec: &SandboxSpec) -> Result<()> {
        self.record("provision");
        let gate = self.engine.lock().provision_gate.take();
        if let Some(gate) = gate {
            gate.recv_timeout(Duration::from_secs(5))
                .map_err(|_| simulated("test did not resume the provision"))?;
        }
        let delay = self.engine.lock().provision_delay;
        std::thread::sleep(delay);
        let mut engine = self.engine.lock();
        let running = !engine.fail_provisions;
        // A failed boot leaves a stopped sandbox behind.
        engine.sandboxes.insert(
            self.name.to_string(),
            Sandbox {
                label: Some(spec_label(spec)?),
                running,
                liveness_unknown: false,
            },
        );
        if !running {
            return Err(simulated("simulated boot failure"));
        }
        Ok(())
    }

    fn reconnect(&self, _spec: &SandboxSpec) -> Result<()> {
        self.record("reconnect");
        if self.engine.lock().fail_reconnects {
            return Err(simulated("simulated readiness failure"));
        }
        Ok(())
    }

    fn stop(&self) -> Result<()> {
        self.record("stop");
        let gate = self.engine.lock().stop_gate.take();
        if let Some(gate) = gate {
            gate.recv_timeout(Duration::from_secs(5))
                .map_err(|_| simulated("test did not resume the stop"))?;
        }
        let delay = self.engine.lock().stop_delay;
        std::thread::sleep(delay);
        let mut engine = self.engine.lock();
        if engine.fail_stops {
            return Err(simulated("simulated stop failure"));
        }
        if !engine.ignore_stops
            && let Some(sandbox) = engine.sandboxes.get_mut(self.name.as_str())
        {
            sandbox.running = false;
        }
        Ok(())
    }

    fn release_image(&self) -> Result<()> {
        self.record("release");
        if self.engine.lock().fail_releases {
            return Err(simulated("simulated image release failure"));
        }
        Ok(())
    }

    fn cleanup_storage(&self) -> Result<()> {
        self.record("delete");
        let mut engine = self.engine.lock();
        if engine.fail_deletes {
            return Err(simulated("simulated delete failure"));
        }
        engine.sandboxes.remove(self.name.as_str());
        Ok(())
    }
}
