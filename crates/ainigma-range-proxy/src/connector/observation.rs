//! Keep observations on the actual upstream socket. Hyper copies Connection
//! extras to every response, including when a pooled connection wins a race.

use std::{
    io,
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    task::{Context, Poll},
    time::Instant,
};

use hudsucker::{hyper::Version, rustls::ProtocolVersion};
use hyper_rustls::MaybeHttpsStream;
use hyper_util::{
    client::legacy::connect::{Connected, Connection},
    rt::TokioIo,
};
use serde::Serialize;
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

use crate::duration_ms;

#[derive(Clone, Copy, Debug, Serialize)]
pub(crate) struct UpstreamDetails {
    upstream_connection_id: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    upstream_connection_reused: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    upstream_tls_version: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    tcp_connect_ms: Option<u64>,
}

#[derive(Clone)]
pub(crate) struct ConnectionInfo {
    started: Instant,
    responded: Arc<AtomicBool>,
    details: UpstreamDetails,
}

impl ConnectionInfo {
    pub fn observe(&self, request_start: Instant, protocol: Version) -> UpstreamDetails {
        let mut details = self.details;
        // Response order is meaningful only on a non-multiplexed connection.
        // An earlier connect without an observed response could be a pool race.
        if matches!(protocol, Version::HTTP_10 | Version::HTTP_11) {
            if self.responded.swap(true, Ordering::Relaxed) {
                details.upstream_connection_reused = Some(true);
            } else if self.started >= request_start {
                details.upstream_connection_reused = Some(false);
            }
        }
        if details.upstream_connection_reused != Some(false) {
            details.tcp_connect_ms = None;
        }
        details
    }
}

pub(super) trait Transport:
    AsyncRead + AsyncWrite + Connection + Unpin + Send + Sync
{
}
impl Transport for tokio::net::TcpStream {}
impl Transport for tokio::net::UnixStream {}

pub(super) struct ObservedStream {
    stream: Box<dyn Transport>,
    info: ConnectionInfo,
}

impl ObservedStream {
    pub(super) fn new(
        stream: impl Transport + 'static,
        id: u64,
        started: Instant,
        tcp_started: Option<Instant>,
    ) -> Self {
        // A Unix relay cannot measure the runner's gateway TCP connect time.
        let tcp_connect_ms = tcp_started.map(|instant| duration_ms(instant.elapsed()));
        Self {
            stream: Box::new(stream),
            info: ConnectionInfo {
                started,
                responded: Arc::new(AtomicBool::new(false)),
                details: UpstreamDetails {
                    upstream_connection_id: id,
                    upstream_connection_reused: None,
                    upstream_tls_version: None,
                    tcp_connect_ms,
                },
            },
        }
    }
}

pub(super) fn observe_tls(
    mut stream: MaybeHttpsStream<TokioIo<ObservedStream>>,
) -> MaybeHttpsStream<TokioIo<ObservedStream>> {
    if let MaybeHttpsStream::Https(tls) = &mut stream {
        let (transport, session) = tls.inner_mut().get_mut();
        let info = &mut transport.inner_mut().inner_mut().info;
        info.details.upstream_tls_version = match session.protocol_version() {
            Some(ProtocolVersion::TLSv1_2) => Some("TLS 1.2"),
            Some(ProtocolVersion::TLSv1_3) => Some("TLS 1.3"),
            _ => None,
        };
    }
    stream
}

impl Connection for ObservedStream {
    fn connected(&self) -> Connected {
        self.stream.connected().extra(self.info.clone())
    }
}

impl AsyncRead for ObservedStream {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        Pin::new(&mut self.stream).poll_read(cx, buf)
    }
}

impl AsyncWrite for ObservedStream {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.stream).poll_write(cx, buf)
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.stream).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.stream).poll_shutdown(cx)
    }

    fn is_write_vectored(&self) -> bool {
        self.stream.is_write_vectored()
    }

    fn poll_write_vectored(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[io::IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.stream).poll_write_vectored(cx, bufs)
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::*;

    #[test]
    fn ambiguous_pool_races_and_multiplexed_responses_do_not_claim_tcp_timing() {
        let started = Instant::now();
        let info = ConnectionInfo {
            started,
            responded: Arc::new(AtomicBool::new(false)),
            details: UpstreamDetails {
                upstream_connection_id: 7,
                upstream_connection_reused: None,
                upstream_tls_version: Some("TLS 1.3"),
                tcp_connect_ms: Some(1),
            },
        };
        for observed in [
            info.observe(started + Duration::from_secs(1), Version::HTTP_11),
            info.observe(started, Version::HTTP_2),
        ] {
            assert_eq!(observed.upstream_connection_id, 7);
            assert_eq!(observed.upstream_tls_version, Some("TLS 1.3"));
            assert_eq!(observed.upstream_connection_reused, None);
            assert_eq!(observed.tcp_connect_ms, None);
        }
    }
}
