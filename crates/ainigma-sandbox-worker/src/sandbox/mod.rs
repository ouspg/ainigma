//! Runtime-neutral sandbox boundary.
//!
//! The engine (SmolVM or Podman) is the only local record of what exists:
//! every sandbox a worker creates carries [`MANAGED_LABEL`] and its full
//! [`SandboxSpec`] under [`SPEC_LABEL`], so [`SandboxBackend::list`] tells a
//! restarted worker everything it needs. Backends own only runtime-specific
//! image preparation, launch, observation, and cleanup.

#[cfg(test)]
pub(crate) mod fake;
mod podman;
mod podman_cli;
#[cfg(feature = "smolvm")]
pub mod smolvm;

use crate::{InstanceId, IsolationProfile, Result, SandboxRuntime, SandboxSpec, WorkerError};
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

pub use podman::PodmanBackend;
#[cfg(feature = "smolvm")]
pub use smolvm::SmolVmBackend;

// Only the Podman-only infra/dev build can use the development socket.
// Builds that include SmolVM (including --all-features) stay local.
const DEV_PODMAN: bool = cfg!(all(feature = "dev-podman", not(feature = "smolvm")));

/// Keep development inventory separate even when the host runs both workers.
pub(crate) const MANAGED_LABEL: (&str, &str) = (
    "io.ainigma.sandbox.managed",
    if DEV_PODMAN { "dev-v1" } else { "v1" },
);
/// The label that records a sandbox's [`SandboxSpec`] as JSON.
pub(crate) const SPEC_LABEL: &str = "io.ainigma.sandbox.spec";

/// One worker-owned sandbox, as the engine records it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ListedSandbox {
    pub name: InstanceId,
    /// The specification recorded on it. `None` when the label is missing,
    /// unreadable, or names a different sandbox (one an older worker made):
    /// such a sandbox is never adopted, only removed by name.
    pub spec: Option<SandboxSpec>,
    /// Whether its process runs; `None` when the engine cannot tell.
    pub running: Option<bool>,
}

impl ListedSandbox {
    pub(crate) fn new(
        name: impl Into<String>,
        spec_label: Option<&str>,
        running: Option<bool>,
    ) -> Self {
        let name = InstanceId::from(name.into());
        let spec = spec_label
            .and_then(|label| serde_json::from_str::<SandboxSpec>(label).ok())
            .filter(|spec| spec.instance_id() == name);
        Self {
            name,
            spec,
            running,
        }
    }
}

/// The [`SPEC_LABEL`] value that records `spec`.
pub(crate) fn spec_label(spec: &SandboxSpec) -> Result<String> {
    serde_json::to_string(spec)
        .map_err(|error| WorkerError::InvalidSpec(format!("record sandbox specification: {error}")))
}

/// A process-wide sandbox runtime.
pub trait SandboxBackend: Send + Sync {
    fn runtime(&self) -> SandboxRuntime;
    /// A handle to the worker-owned sandbox of that name; it need not exist.
    fn attach(&self, name: &InstanceId) -> Result<Box<dyn SandboxInstance>>;
    /// Every sandbox carrying [`MANAGED_LABEL`], from the engine's own record,
    /// in one engine call.
    fn list(&self) -> Result<Vec<ListedSandbox>>;
}

/// A stable-name handle to one sandbox.
pub trait SandboxInstance: Send {
    /// True only when this exact worker-owned sandbox is running.
    fn try_connect_existing(&self) -> bool;

    /// Fail closed if the existing sandbox was created from another
    /// specification.
    fn validate_reuse(&self, spec: &SandboxSpec) -> Result<()>;

    /// Create the sandbox from `spec`, recording `spec` on it, start it, and
    /// verify that it is ready. A stopped sandbox of the same name is removed
    /// first: labs are disposable, so a sandbox never boots from an old disk.
    fn provision(&self, spec: &SandboxSpec) -> Result<()>;

    /// Re-establish any runtime-owned image resources of a running sandbox
    /// and verify readiness without running the workload a second time.
    fn reconnect(&self, spec: &SandboxSpec) -> Result<()>;

    fn stop(&self) -> Result<()>;

    /// Release image resources after confirmed termination. Idempotent.
    fn release_image(&self) -> Result<()> {
        Ok(())
    }

    /// Remove the sandbox and its writable state after confirmed
    /// termination. Idempotent: a missing sandbox is already removed.
    fn cleanup_storage(&self) -> Result<()>;
}

pub fn backend_for(runtime: SandboxRuntime) -> Arc<dyn SandboxBackend> {
    match runtime {
        #[cfg(feature = "smolvm")]
        SandboxRuntime::SmolVm => Arc::new(SmolVmBackend),
        SandboxRuntime::Podman => Arc::new(PodmanBackend),
    }
}

pub(crate) fn state_dir() -> PathBuf {
    std::env::var_os("AINIGMA_SANDBOX_STATE_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/var/lib/ainigma-sandbox-worker"))
}

/// Verify the declared service through the exact loopback route handed to
/// ingress. This runs on a bounded provisioning thread, never the async
/// coordinator. Only the range profile requires HTTP above TCP.
pub(crate) fn wait_for_loopback_service(spec: &SandboxSpec, runtime: &'static str) -> Result<()> {
    const READY_TIMEOUT: Duration = Duration::from_secs(30);
    wait_for_loopback_service_with_timeout(spec, runtime, READY_TIMEOUT)
}

fn wait_for_loopback_service_with_timeout(
    spec: &SandboxSpec,
    runtime: &'static str,
    ready_timeout: Duration,
) -> Result<()> {
    const PROBE_TIMEOUT: Duration = Duration::from_millis(200);
    const RETRY_DELAY: Duration = Duration::from_millis(50);

    let http = matches!(spec.isolation, IsolationProfile::RangeHttp { .. });
    let Some(host_port) = spec.host_port() else {
        return if http {
            Err(WorkerError::InvalidSpec(
                "range service port missing".into(),
            ))
        } else {
            Ok(())
        };
    };
    let ready_timeout = spec
        .isolation
        .remaining()?
        .unwrap_or(ready_timeout)
        .min(ready_timeout);
    let address = SocketAddr::from(([127, 0, 0, 1], host_port));
    let deadline = Instant::now() + ready_timeout;
    let mut last_error = None;
    while Instant::now() < deadline {
        let probe_deadline = deadline.min(Instant::now() + PROBE_TIMEOUT);
        let remaining = probe_deadline.saturating_duration_since(Instant::now());
        match TcpStream::connect_timeout(&address, remaining).and_then(|stream| {
            if http {
                probe_http(stream, probe_deadline)
            } else {
                Ok(())
            }
        }) {
            Ok(()) if Instant::now() < deadline => return Ok(()),
            Ok(()) => break,
            Err(error) => last_error = Some(error),
        }
        std::thread::sleep(RETRY_DELAY.min(deadline.saturating_duration_since(Instant::now())));
    }
    Err(crate::WorkerError::SandboxRuntime {
        runtime,
        detail: format!(
            "service on {address} did not accept {} within {}s: {}",
            if http {
                "the HTTP readiness probe"
            } else {
                "a connection"
            },
            ready_timeout.as_secs_f64(),
            last_error
                .map(|error| error.to_string())
                .unwrap_or_else(|| "no probe completed".into())
        ),
    })
}

/// One fixed request to the owned loopback service. There is no redirect,
/// proxy, DNS resolution, body collection, or target-controlled diagnostic.
fn probe_http(mut stream: TcpStream, deadline: Instant) -> io::Result<()> {
    let remaining = || {
        deadline
            .checked_duration_since(Instant::now())
            .filter(|duration| !duration.is_zero())
            .ok_or_else(|| io::Error::from(io::ErrorKind::TimedOut))
    };
    stream.set_write_timeout(Some(remaining()?))?;
    stream.write_all(b"GET /ready HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")?;
    let mut buffer = [0; 8192];
    let mut used = 0;
    while used < buffer.len() {
        stream.set_read_timeout(Some(remaining()?))?;
        let n = stream.read(&mut buffer[used..])?;
        if n == 0 {
            break;
        }
        used += n;
        let mut headers = [httparse::EMPTY_HEADER; 32];
        let mut response = httparse::Response::new(&mut headers);
        match response.parse(&buffer[..used]) {
            Ok(httparse::Status::Partial) => continue,
            Ok(httparse::Status::Complete(_)) if response.code == Some(200) => return Ok(()),
            _ => break,
        }
    }
    Err(io::Error::other("expected HTTP 200 on /ready"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{ImageRef, IsolationProfile, ResourceSpec, ServiceSpec};

    fn service_spec(host_port: Option<u16>) -> SandboxSpec {
        SandboxSpec {
            lab: crate::LabId {
                instance: uuid::Uuid::from_u128(1),
                incarnation: uuid::Uuid::from_u128(2),
            },
            runtime: SandboxRuntime::Podman,
            isolation: IsolationProfile::Standard,
            image: ImageRef::RootfsDir(PathBuf::from("/unused")),
            resources: ResourceSpec::default(),
            service: Some(ServiceSpec {
                guest_port: 31337,
                host_port,
            }),
        }
    }

    #[test]
    fn a_listed_sandbox_is_adoptable_only_with_its_own_recorded_spec() {
        let spec = service_spec(Some(40000));
        let label = spec_label(&spec).unwrap();
        let listed = ListedSandbox::new(spec.instance_id().as_str(), Some(&label), Some(true));
        assert_eq!(listed.spec.as_ref(), Some(&spec));
        // A label naming another sandbox, an unreadable one, or none at all
        // leaves the sandbox removable by name but never adoptable.
        assert_eq!(
            ListedSandbox::new("sandbox-other", Some(&label), None).spec,
            None
        );
        assert_eq!(
            ListedSandbox::new(spec.instance_id().as_str(), Some("digest"), None).spec,
            None
        );
        assert_eq!(
            ListedSandbox::new(spec.instance_id().as_str(), None, None).spec,
            None
        );
    }

    #[cfg(feature = "smolvm")]
    #[test]
    fn the_vm_runtime_selects_the_vm_backend() {
        assert_eq!(
            backend_for(SandboxRuntime::SmolVm).runtime(),
            SandboxRuntime::SmolVm
        );
    }

    #[test]
    fn the_container_runtime_selects_the_podman_backend() {
        assert_eq!(
            backend_for(SandboxRuntime::Podman).runtime(),
            SandboxRuntime::Podman
        );
    }

    #[test]
    fn readiness_uses_the_worker_owned_loopback_port() {
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        wait_for_loopback_service_with_timeout(
            &service_spec(Some(port)),
            "test",
            Duration::from_millis(100),
        )
        .unwrap();
    }

    fn range_spec(listener: &std::net::TcpListener) -> SandboxSpec {
        let mut spec = service_spec(Some(listener.local_addr().unwrap().port()));
        spec.isolation = IsolationProfile::RangeHttp {
            deadline_epoch: std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_secs()
                + 60,
        };
        spec
    }

    // BE-EXT-04. A TCP accept is insufficient for the HTTP fixture.
    #[test]
    fn range_readiness_requires_a_complete_http_200_and_never_redirects() {
        let other = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        other.set_nonblocking(true).unwrap();
        let redirect = format!(
            "HTTP/1.1 302 Found\r\nLocation: http://{}/ready\r\n\r\n",
            other.local_addr().unwrap()
        );
        for (response, ready) in [
            ("HTTP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n", true),
            ("HTTP/1.1 503 marker\r\n\r\n", false),
            ("HTTP/1.1 200 OK\r\n", false),
            (&redirect, false),
        ] {
            let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
            let spec = range_spec(&listener);
            let result = std::thread::scope(|scope| {
                scope.spawn(move || {
                    let (mut stream, _) = listener.accept().unwrap();
                    stream
                        .set_read_timeout(Some(Duration::from_secs(1)))
                        .unwrap();
                    use std::io::BufRead;
                    let mut request = io::BufReader::new(&stream).lines();
                    assert_eq!(request.next().unwrap().unwrap(), "GET /ready HTTP/1.1");
                    assert!(request.any(|line| line.unwrap().is_empty()));
                    stream.write_all(response.as_bytes()).unwrap();
                });
                wait_for_loopback_service_with_timeout(&spec, "test", Duration::from_millis(150))
            });
            assert_eq!(result.is_ok(), ready);
            if let Err(error) = result {
                assert!(!error.to_string().contains("marker"));
            }
        }
        assert_eq!(
            other.accept().unwrap_err().kind(),
            io::ErrorKind::WouldBlock
        );
    }

    #[test]
    fn a_silent_http_service_cannot_hold_up_the_worker() {
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let start = Instant::now();
        assert!(
            wait_for_loopback_service_with_timeout(
                &range_spec(&listener),
                "test",
                Duration::from_millis(50)
            )
            .is_err()
        );
        assert!(start.elapsed() < Duration::from_secs(2));
    }

    #[test]
    fn readiness_fails_closed_when_the_service_is_absent() {
        // Reserve the port without listening so a concurrent test cannot claim it.
        let socket = tokio::net::TcpSocket::new_v4().unwrap();
        socket.bind(SocketAddr::from(([127, 0, 0, 1], 0))).unwrap();
        let port = socket.local_addr().unwrap().port();
        let error = wait_for_loopback_service_with_timeout(
            &service_spec(Some(port)),
            "test",
            Duration::from_millis(20),
        )
        .expect_err("an absent service must not become ready");
        assert!(error.to_string().contains("did not accept"));
    }
}
