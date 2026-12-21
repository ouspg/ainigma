//! Service readiness on the worker-owned ingress route. Both engines run
//! these checks on bounded provisioning threads, including on reconnect.

use crate::sandbox::POLICY;
use crate::{Result, SandboxSpec, WorkerError};
use ainigma_task_service::{HttpPath, HttpStatus, Readiness};
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::time::{Duration, Instant};

const RETRY_DELAY: Duration = Duration::from_millis(50);

pub(super) fn wait_for_loopback_service(spec: &SandboxSpec, runtime: &'static str) -> Result<()> {
    wait_for_service(spec, runtime, POLICY.ready)
}

fn wait_for_service(spec: &SandboxSpec, runtime: &'static str, timeout: Duration) -> Result<()> {
    let Some(service) = &spec.service else {
        return Ok(());
    };
    let host_port = service.allocated_port()?;
    let timeout = spec.isolation.remaining()?.unwrap_or(timeout).min(timeout);
    let address = SocketAddr::from(([127, 0, 0, 1], host_port));
    let deadline = Instant::now() + timeout;
    let mut last_error = io::ErrorKind::TimedOut;
    while Instant::now() < deadline {
        let attempt = deadline.min(Instant::now() + POLICY.probe);
        match probe(address, &service.readiness, attempt) {
            Ok(()) if Instant::now() < attempt => return Ok(()),
            Ok(()) => last_error = io::ErrorKind::TimedOut,
            Err(error) => last_error = error.kind(),
        }
        std::thread::sleep(RETRY_DELAY.min(deadline.saturating_duration_since(Instant::now())));
    }
    // Never log a request path, response bytes, or a parser diagnostic.
    let protocol = match service.readiness {
        Readiness::Tcp {} => "TCP",
        Readiness::Http { .. } => "HTTP",
        Readiness::Ssh {} => "SSH",
    };
    Err(WorkerError::SandboxRuntime {
        runtime,
        detail: format!("{protocol} readiness failed on {address} after {timeout:?}: {last_error}"),
    })
}

fn probe(address: SocketAddr, readiness: &Readiness, deadline: Instant) -> io::Result<()> {
    let stream = TcpStream::connect_timeout(&address, remaining(deadline)?)?;
    match readiness {
        Readiness::Tcp {} => Ok(()),
        Readiness::Http { path, status } => probe_http(stream, deadline, path, *status),
        Readiness::Ssh {} => probe_ssh(stream, deadline),
    }
}

fn remaining(deadline: Instant) -> io::Result<Duration> {
    deadline
        .checked_duration_since(Instant::now())
        .filter(|duration| !duration.is_zero())
        .ok_or_else(|| io::ErrorKind::TimedOut.into())
}

/// Recompute the timeout for every read so a trickle of bytes cannot extend
/// the attempt. A full buffer without a complete response fails closed.
fn read_more(stream: &mut TcpStream, deadline: Instant, buffer: &mut [u8]) -> io::Result<usize> {
    if buffer.is_empty() {
        return Err(io::ErrorKind::InvalidData.into());
    }
    stream.set_read_timeout(Some(remaining(deadline)?))?;
    match stream.read(buffer)? {
        0 => Err(io::ErrorKind::UnexpectedEof.into()),
        n => Ok(n),
    }
}

/// One origin-form request without redirects, proxying, DNS, or a body read.
fn probe_http(
    mut stream: TcpStream,
    deadline: Instant,
    path: &HttpPath,
    status: HttpStatus,
) -> io::Result<()> {
    let request = format!(
        "GET {} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
        path.as_str()
    );
    stream.set_write_timeout(Some(remaining(deadline)?))?;
    stream.write_all(request.as_bytes())?;
    let mut buffer = [0; 8192];
    let mut used = 0;
    loop {
        used += read_more(&mut stream, deadline, &mut buffer[used..])?;
        let mut headers = [httparse::EMPTY_HEADER; 32];
        let mut response = httparse::Response::new(&mut headers);
        match response.parse(&buffer[..used]) {
            Ok(httparse::Status::Partial) => continue,
            Ok(httparse::Status::Complete(_)) if response.code == Some(status.get()) => {
                return Ok(());
            }
            _ => return Err(io::ErrorKind::InvalidData.into()),
        }
    }
}

/// Read only the server identification. No client identification, key
/// exchange or authentication is sent. Limit both the optional introductory
/// lines and the identification itself to 255 bytes each, including CRLF.
fn probe_ssh(mut stream: TcpStream, deadline: Instant) -> io::Result<()> {
    const MAX_PREAMBLE_LINES: usize = 8;
    let mut buffer = [0; 255];
    let mut used = 0;
    for _ in 0..=MAX_PREAMBLE_LINES {
        let end = loop {
            if let Some(end) = buffer[..used].iter().position(|&b| b == b'\n') {
                break end;
            }
            used += read_more(&mut stream, deadline, &mut buffer[used..])?;
        };
        let line = &buffer[..end];
        if line.starts_with(b"SSH-") {
            if let Some(software) = line
                .strip_prefix(b"SSH-2.0-")
                .and_then(|line| line.strip_suffix(b"\r"))
                && software.first().is_some_and(u8::is_ascii_graphic)
                && software.iter().all(|&b| b.is_ascii_graphic() || b == b' ')
            {
                return Ok(());
            }
            return Err(io::ErrorKind::InvalidData.into());
        }
        buffer.copy_within(end + 1..used, 0);
        used -= end + 1;
    }
    Err(io::ErrorKind::InvalidData.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{IsolationProfile, ServiceSpec, lifecycle::tests::lab_spec};
    use std::net::TcpListener;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    fn service(port: u16, readiness: Readiness) -> SandboxSpec {
        let mut spec = lab_spec(1);
        spec.service = Some(ServiceSpec {
            guest_port: 1,
            host_port: Some(port),
            readiness,
        });
        spec
    }

    #[test]
    fn only_a_sandbox_without_a_service_skips_readiness() {
        wait_for_loopback_service(&lab_spec(1), "test").unwrap();
        let mut spec = service(40000, Readiness::Tcp {});
        spec.service.as_mut().unwrap().host_port = None;
        assert!(matches!(
            wait_for_loopback_service(&spec, "test"),
            Err(WorkerError::InvalidSpec(_))
        ));
    }

    #[tokio::test]
    async fn tcp_requires_the_allocated_loopback_port_to_accept_a_connection() {
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
            .await
            .unwrap();
        let spec = service(listener.local_addr().unwrap().port(), Readiness::Tcp {});
        let probe = tokio::task::spawn_blocking(move || {
            wait_for_service(&spec, "test", Duration::from_secs(1))
        });
        // A successful connect can precede both accept readiness and EOF.
        tokio::time::timeout(Duration::from_secs(2), async {
            let (mut client, _) = listener.accept().await.unwrap();
            assert_eq!(
                client.read(&mut [0]).await.unwrap(),
                0,
                "TCP must send no data"
            );
        })
        .await
        .unwrap();
        probe.await.unwrap().unwrap();
        assert_eq!(
            listener.into_std().unwrap().accept().unwrap_err().kind(),
            io::ErrorKind::WouldBlock
        );

        // Reserve a second port without listening so no other test can take it.
        let socket = tokio::net::TcpSocket::new_v4().unwrap();
        socket.bind(SocketAddr::from(([127, 0, 0, 1], 0))).unwrap();
        let spec = service(socket.local_addr().unwrap().port(), Readiness::Tcp {});
        assert!(wait_for_service(&spec, "test", Duration::from_millis(20)).is_err());
    }

    #[test]
    fn a_silent_service_cannot_extend_the_timeout_or_an_expired_range_deadline() {
        for readiness in [Readiness::legacy_http(), Readiness::Ssh {}] {
            let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
            let mut spec = service(listener.local_addr().unwrap().port(), readiness);
            let start = Instant::now();
            assert!(wait_for_service(&spec, "test", Duration::from_millis(50)).is_err());
            assert!(start.elapsed() < Duration::from_secs(2));
            spec.isolation = IsolationProfile::RangeHttp { deadline_epoch: 1 };
            assert!(matches!(
                wait_for_loopback_service(&spec, "test"),
                Err(WorkerError::InvalidSpec(_))
            ));
        }
    }

    /// Serve one reply per connection. The endpoint stays open while the
    /// worker checks the reply so success cannot depend on EOF.
    async fn exchange(readiness: Readiness, request: &str, replies: &[&str]) -> Result<()> {
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
            .await
            .unwrap();
        let spec = service(listener.local_addr().unwrap().port(), readiness);
        let timeout = if replies.len() > 1 {
            Duration::from_secs(2)
        } else {
            POLICY.probe
        };
        let client = tokio::task::spawn_blocking(move || wait_for_service(&spec, "test", timeout));
        let server = async {
            for reply in replies {
                let (mut stream, _) = listener.accept().await.unwrap();
                let mut bytes = vec![0; request.len()];
                stream.read_exact(&mut bytes).await.unwrap();
                assert_eq!(bytes, request.as_bytes());
                // Exercise partial lines, including a split HTTP or SSH prefix.
                let (prefix, rest) = reply.as_bytes().split_at(3);
                stream.write_all(prefix).await.unwrap();
                tokio::task::yield_now().await;
                stream.write_all(rest).await.unwrap();
                // In particular, SSH must never send credentials or even a client banner.
                if reply.len() <= 255 {
                    assert_eq!(stream.read(&mut [0]).await.unwrap(), 0);
                }
            }
        };
        tokio::time::timeout(Duration::from_secs(2), server)
            .await
            .unwrap();
        client.await.unwrap()
    }

    #[tokio::test]
    async fn http_retries_until_the_declared_path_returns_the_exact_status() {
        let readiness = Readiness::Http {
            path: HttpPath::try_from("/health/live".to_owned()).unwrap(),
            status: HttpStatus::try_from(204).unwrap(),
        };
        exchange(
            readiness,
            "GET /health/live HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
            &["HTTP/1.1 200 OK\r\n\r\n", "HTTP/1.1 204 No Content\r\n\r\n"],
        )
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn http_requires_complete_headers_without_redirects_or_response_diagnostics() {
        let other = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        other.set_nonblocking(true).unwrap();
        let redirect = format!(
            "HTTP/1.1 302 Found\r\nLocation: http://{}/ready\r\n\r\n",
            other.local_addr().unwrap()
        );
        let oversized = format!("HTTP/1.1 200 OK\r\nX: {}\r\n\r\n", "a".repeat(8192));
        let request = "GET /ready HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n";
        for reply in [
            "HTTP/1.1 503 marker\r\n\r\nprivate body",
            "HTTP/1.1 200 OK\r\n",
            &redirect,
            &oversized,
        ] {
            let error = exchange(Readiness::legacy_http(), request, &[reply])
                .await
                .unwrap_err();
            assert!(!error.to_string().contains("marker"));
            assert!(!error.to_string().contains("private body"));
        }
        assert_eq!(
            other.accept().unwrap_err().kind(),
            io::ErrorKind::WouldBlock
        );
        exchange(
            Readiness::legacy_http(),
            request,
            &["HTTP/1.0 200 OK\r\nContent-Length: 42\r\n\r\n"],
        )
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn ssh_accepts_only_a_bounded_server_identification_and_never_logs_it() {
        exchange(
            Readiness::Ssh {},
            "",
            &["welcome\r\nSSH-2.0-server_1.2 comment\r\n"],
        )
        .await
        .unwrap();
        let oversized = format!("SSH-2.0-{}\r\n", "x".repeat(246));
        let excess = format!("{}SSH-2.0-example\r\n", "hello\r\n".repeat(9));
        for reply in [
            "SSH-1.99-marker\r\nSSH-2.0-example\r\n",
            "SSH-2.0-\r\n",
            "SSH-2.0- comment\r\n",
            "SSH-2.0-marker\0\r\n",
            "SSH-2.0-marker\n",
            "SSH-2.0-marker",
            "HTTP/1.1 200 OK\r\n\r\n",
            &oversized,
            &excess,
        ] {
            let error = exchange(Readiness::Ssh {}, "", &[reply]).await.unwrap_err();
            assert!(!error.to_string().contains("marker"));
        }
    }
}
