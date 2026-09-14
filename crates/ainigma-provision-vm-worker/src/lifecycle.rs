use crate::config::{
    MAX_ACTIVE_SHELL_SESSIONS_PER_VM, VmSpec, managed_socket_dir, managed_socket_root,
};
use crate::error::{Result, WorkerError};
use smolvm::agent::{AgentManager, InteractiveInput, InteractiveOutput, LaunchFeatures, RunConfig};
use std::fs;
use std::io::{Read, Write};
use std::os::unix::fs::{FileTypeExt, MetadataExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, AtomicUsize, Ordering},
    mpsc,
};
use std::thread;
use std::time::Duration;

const ACCEPT_POLL_INTERVAL: Duration = Duration::from_millis(50);

/// A running named SmolVM plus the worker-owned host shell endpoint.
///
/// The endpoint deliberately uses SmolVM's channel-driven interactive OCI API
/// instead of exposing a Unix socket created inside an OCI container. The
/// latter lives in the container's mount namespace and is not reachable by the
/// VM-root socket relay.
pub struct ProvisionedVm {
    manager: Arc<AgentManager>,
    endpoint: ShellEndpoint,
    spec: VmSpec,
    reused_existing_vm: bool,
}

impl ProvisionedVm {
    pub fn start(spec: VmSpec) -> Result<Self> {
        spec.validate()?;
        prepare_host_socket_parent(&spec.name, &spec.shell_service.host_socket)?;

        let resources = spec.resources.to_smolvm();
        resources.validate()?;

        let manager = Arc::new(AgentManager::for_vm_with_sizes(
            &spec.name,
            Some(spec.resources.storage_gib),
            Some(spec.resources.overlay_gib),
        )?);
        let reused_existing_vm = manager.try_connect_existing().is_some();

        if reused_existing_vm {
            if !manager.resources_match(resources.clone()) {
                return Err(WorkerError::InvalidSpec(format!(
                    "running VM {} has different resources; stop it before changing cpus, memory, network, or disk sizes",
                    spec.name
                )));
            }
            if !manager.mounts_match(&[]) {
                return Err(WorkerError::InvalidSpec(format!(
                    "running VM {} has host mounts that this worker does not own; stop it before reusing the VM",
                    spec.name
                )));
            }
        } else if let Err(error) = manager.start_with_full_config(
            Vec::new(),
            Vec::new(),
            resources,
            LaunchFeatures::default(),
        ) {
            cleanup_failed_start(&manager, false);
            return Err(error.into());
        }

        if let Err(error) = finish_start(&manager, &spec) {
            cleanup_failed_start(&manager, reused_existing_vm);
            return Err(error);
        }

        let endpoint = match ShellEndpoint::start(Arc::clone(&manager), &spec) {
            Ok(endpoint) => endpoint,
            Err(error) => {
                cleanup_failed_start(&manager, reused_existing_vm);
                return Err(error);
            }
        };

        Ok(Self {
            manager,
            endpoint,
            spec,
            reused_existing_vm,
        })
    }

    pub fn name(&self) -> &str {
        &self.spec.name
    }

    pub fn spec(&self) -> &VmSpec {
        &self.spec
    }

    pub fn host_socket(&self) -> &Path {
        &self.spec.shell_service.host_socket
    }

    pub fn reused_existing_vm(&self) -> bool {
        self.reused_existing_vm
    }

    pub fn stop(&self) -> Result<()> {
        let result = self.manager.stop().map_err(WorkerError::from);
        self.endpoint.shutdown();
        result
    }

    /// Leave the named VM running after this process exits.
    ///
    /// The worker-owned shell endpoint is closed because it is process-local.
    /// A later worker process can reconnect to the VM and create a new endpoint.
    pub fn detach(&self) {
        self.endpoint.stop_accepting();
        self.manager.detach();
    }
}

impl Drop for ProvisionedVm {
    fn drop(&mut self) {
        if !self.manager.is_detached() {
            let _ = self.manager.stop();
            self.endpoint.shutdown();
        } else {
            self.endpoint.stop_accepting();
        }
    }
}

fn finish_start(manager: &AgentManager, spec: &VmSpec) -> Result<()> {
    let mut client = manager.connect()?;
    client.ping()?;
    // Pull through the SmolVM agent rather than treating an OCI reference as a
    // VM rootfs path. This is the important distinction from the low-level
    // VmConfig API: Alpine is prepared as an OCI workload on the agent's
    // storage disk and can then be run with RunConfig.
    client.pull_with_registry_config(&spec.image)?;
    Ok(())
}

fn cleanup_failed_start(manager: &AgentManager, reused_existing_vm: bool) {
    if reused_existing_vm {
        return;
    }
    let Err(error) = manager.stop() else { return };
    tracing::warn!(%error, "failed to clean up VM after startup failure");
}

struct ShellEndpoint {
    inner: Arc<ShellEndpointInner>,
}

struct ShellEndpointInner {
    stop: AtomicBool,
    active_sessions: Arc<AtomicUsize>,
    host_socket: PathBuf,
    accept_thread: Mutex<Option<thread::JoinHandle<()>>>,
    session_threads: Mutex<Vec<thread::JoinHandle<()>>>,
    manager: Arc<AgentManager>,
    image: String,
    shell_path: PathBuf,
    tty: bool,
}

impl ShellEndpoint {
    fn start(manager: Arc<AgentManager>, spec: &VmSpec) -> Result<Self> {
        prepare_host_socket_path(&spec.shell_service.host_socket)?;
        let listener = UnixListener::bind(&spec.shell_service.host_socket)?;
        if let Err(error) = fs::set_permissions(
            &spec.shell_service.host_socket,
            fs::Permissions::from_mode(0o600),
        ) {
            remove_socket_if_owned(&spec.shell_service.host_socket);
            return Err(error.into());
        }
        if let Err(error) = listener.set_nonblocking(true) {
            remove_socket_if_owned(&spec.shell_service.host_socket);
            return Err(error.into());
        }

        let inner = Arc::new(ShellEndpointInner {
            stop: AtomicBool::new(false),
            active_sessions: Arc::new(AtomicUsize::new(0)),
            host_socket: spec.shell_service.host_socket.clone(),
            accept_thread: Mutex::new(None),
            session_threads: Mutex::new(Vec::new()),
            manager,
            image: spec.image.clone(),
            shell_path: spec.shell_service.shell_path.clone(),
            tty: spec.shell_service.tty,
        });

        let thread_inner = Arc::clone(&inner);
        let accept_thread = thread::Builder::new()
            .name("ainigma-shell-endpoint".to_string())
            .spawn(move || accept_connections(listener, thread_inner))
            .map_err(|error| {
                remove_socket_if_owned(&spec.shell_service.host_socket);
                WorkerError::from(error)
            })?;
        *inner
            .accept_thread
            .lock()
            .expect("accept thread lock poisoned") = Some(accept_thread);

        Ok(Self { inner })
    }

    fn stop_accepting(&self) {
        if self.inner.stop.swap(true, Ordering::SeqCst) {
            return;
        }

        // Wake a non-blocking accept loop promptly. The connection is dropped
        // immediately and is never treated as a shell session.
        let _ = UnixStream::connect(&self.inner.host_socket);

        if let Some(thread) = self
            .inner
            .accept_thread
            .lock()
            .expect("accept thread lock poisoned")
            .take()
        {
            let _ = thread.join();
        }
        remove_socket_if_owned(&self.inner.host_socket);
    }

    fn shutdown(&self) {
        self.stop_accepting();
        let sessions = self
            .inner
            .session_threads
            .lock()
            .expect("session thread lock poisoned")
            .drain(..)
            .collect::<Vec<_>>();
        for session in sessions {
            let _ = session.join();
        }
    }
}

fn accept_connections(listener: UnixListener, endpoint: Arc<ShellEndpointInner>) {
    while !endpoint.stop.load(Ordering::Acquire) {
        reap_finished_sessions(&endpoint);
        match listener.accept() {
            Ok((stream, _)) => {
                if endpoint.stop.load(Ordering::Acquire) {
                    break;
                }
                let Some(permit) =
                    SessionPermit::try_acquire(Arc::clone(&endpoint.active_sessions))
                else {
                    reject_busy_connection(stream);
                    continue;
                };
                let session_endpoint = Arc::clone(&endpoint);
                match thread::Builder::new()
                    .name("ainigma-shell-session".to_string())
                    .spawn(move || serve_connection(stream, session_endpoint, permit))
                {
                    Ok(session) => endpoint
                        .session_threads
                        .lock()
                        .expect("session thread lock poisoned")
                        .push(session),
                    Err(error) => tracing::warn!(%error, "failed to spawn shell session"),
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                thread::sleep(ACCEPT_POLL_INTERVAL);
            }
            Err(error) => {
                if !endpoint.stop.load(Ordering::Acquire) {
                    tracing::warn!(%error, "shell endpoint accept failed");
                }
                break;
            }
        }
    }
}

fn reap_finished_sessions(endpoint: &ShellEndpointInner) {
    let mut sessions = endpoint
        .session_threads
        .lock()
        .expect("session thread lock poisoned");
    let mut running = Vec::with_capacity(sessions.len());
    for session in sessions.drain(..) {
        if session.is_finished() {
            let _ = session.join();
        } else {
            running.push(session);
        }
    }
    *sessions = running;
}

fn reject_busy_connection(mut stream: UnixStream) {
    let _ = stream.write_all(b"AINIGMA_BUSY\n");
    let _ = stream.shutdown(std::net::Shutdown::Both);
}

struct SessionPermit {
    active_sessions: Arc<AtomicUsize>,
}

impl SessionPermit {
    fn try_acquire(active_sessions: Arc<AtomicUsize>) -> Option<Self> {
        let mut current = active_sessions.load(Ordering::Acquire);
        loop {
            if current >= MAX_ACTIVE_SHELL_SESSIONS_PER_VM {
                return None;
            }
            match active_sessions.compare_exchange_weak(
                current,
                current + 1,
                Ordering::AcqRel,
                Ordering::Acquire,
            ) {
                Ok(_) => return Some(Self { active_sessions }),
                Err(observed) => current = observed,
            }
        }
    }
}

impl Drop for SessionPermit {
    fn drop(&mut self) {
        self.active_sessions.fetch_sub(1, Ordering::AcqRel);
    }
}

fn serve_connection(stream: UnixStream, endpoint: Arc<ShellEndpointInner>, _permit: SessionPermit) {
    let mut output_stream = stream;
    let input_stream = match output_stream.try_clone() {
        Ok(stream) => stream,
        Err(error) => {
            tracing::debug!(%error, "failed to clone shell connection");
            return;
        }
    };
    let (input_sender, input_receiver) = mpsc::channel();
    // Keep the channel connected after the host half-closes. SmolVM's
    // interactive I/O loop treats a disconnected input channel as an
    // abandoned session, while an explicit Eof event is allowed to drain the
    // command's final output.
    let input_channel_guard = input_sender.clone();
    let input_thread = match thread::Builder::new()
        .name("ainigma-shell-input".to_string())
        .spawn(move || read_connection_input(input_stream, input_sender))
    {
        Ok(thread) => thread,
        Err(error) => {
            let _ = output_stream.shutdown(std::net::Shutdown::Both);
            tracing::debug!(%error, "failed to spawn shell input reader");
            return;
        }
    };

    let result = (|| -> Result<()> {
        let mut client = endpoint.manager.connect()?;
        let command = vec![endpoint.shell_path.display().to_string()];
        let config = RunConfig::new(endpoint.image.clone(), command).with_tty(endpoint.tty);

        let mut output_error = None;
        client
            .run_interactive_io(config, input_receiver, |output| {
                let bytes = match output {
                    InteractiveOutput::Stdout(bytes) | InteractiveOutput::Stderr(bytes) => bytes,
                };
                if output_error.is_none()
                    && let Err(error) = output_stream.write_all(&bytes)
                {
                    output_error = Some(error);
                }
            })
            .map_err(WorkerError::from)?;

        drop(input_channel_guard);
        if let Some(error) = output_error {
            return Err(WorkerError::Io(error));
        }
        Ok(())
    })();

    // Ensure a reader blocked on the host connection wakes after the OCI
    // session exits. The input thread is best-effort; the shell session has
    // already completed from the endpoint's perspective.
    let _ = output_stream.shutdown(std::net::Shutdown::Both);
    let _ = input_thread.join();

    if let Err(error) = result {
        tracing::debug!(%error, "shell session ended with an error");
    }
}

fn read_connection_input(mut stream: UnixStream, sender: mpsc::Sender<InteractiveInput>) {
    let mut buffer = [0u8; 16 * 1024];
    loop {
        match stream.read(&mut buffer) {
            Ok(0) => {
                let _ = sender.send(InteractiveInput::Eof);
                return;
            }
            Ok(read) => {
                if sender
                    .send(InteractiveInput::Stdin(buffer[..read].to_vec()))
                    .is_err()
                {
                    return;
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => {}
            Err(error) => {
                tracing::debug!(%error, "shell input read failed");
                let _ = sender.send(InteractiveInput::Eof);
                return;
            }
        }
    }
}

fn prepare_host_socket_parent(name: &str, host_socket: &Path) -> Result<()> {
    let expected_parent = managed_socket_dir(name);
    if host_socket.parent() != Some(expected_parent.as_path()) {
        return Err(WorkerError::InvalidSpec(format!(
            "host socket must be inside {}",
            expected_parent.display()
        )));
    }
    ensure_private_directory(&managed_socket_root())?;
    ensure_private_directory(&expected_parent)?;
    Ok(())
}

fn ensure_private_directory(path: &Path) -> Result<()> {
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            if !metadata.file_type().is_dir() {
                return Err(WorkerError::InvalidSpec(format!(
                    "managed socket path {} is not a directory",
                    path.display()
                )));
            }
            if metadata.uid() != unsafe { libc::geteuid() } {
                return Err(WorkerError::InvalidSpec(format!(
                    "managed socket directory {} is not owned by the worker user",
                    path.display()
                )));
            }
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            fs::create_dir(path)?;
        }
        Err(error) => return Err(error.into()),
    }

    fs::set_permissions(path, fs::Permissions::from_mode(0o700))?;
    Ok(())
}

fn prepare_host_socket_path(host_socket: &Path) -> Result<()> {
    match fs::symlink_metadata(host_socket) {
        Ok(metadata) if metadata.file_type().is_socket() => {
            if UnixStream::connect(host_socket).is_ok() {
                return Err(WorkerError::InvalidSpec(format!(
                    "host socket path {} is already in use",
                    host_socket.display()
                )));
            }
            fs::remove_file(host_socket)?;
        }
        Ok(_) => {
            return Err(WorkerError::InvalidSpec(format!(
                "host socket path {} already exists and is not a Unix socket",
                host_socket.display()
            )));
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    Ok(())
}

fn remove_socket_if_owned(host_socket: &Path) {
    match fs::symlink_metadata(host_socket) {
        Ok(metadata) if metadata.file_type().is_socket() => {
            if let Err(error) = fs::remove_file(host_socket) {
                tracing::debug!(%error, path = %host_socket.display(), "failed to remove shell socket");
            }
        }
        Ok(_) | Err(_) => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_one_shell_session_can_hold_a_vm_permit() {
        let active_sessions = Arc::new(AtomicUsize::new(0));
        let permit = SessionPermit::try_acquire(Arc::clone(&active_sessions))
            .expect("the first shell session should be admitted");

        assert!(SessionPermit::try_acquire(Arc::clone(&active_sessions)).is_none());

        drop(permit);
        assert!(SessionPermit::try_acquire(active_sessions).is_some());
    }
}
