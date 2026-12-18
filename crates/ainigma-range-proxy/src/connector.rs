//! Upstream transport routing and certificate verification.
//!
//! The assigned target is resolved to the configured gateway address and its
//! TLS chain is checked only against the pinned target gateway CA. Provider and
//! external routes use public WebPKI roots. The URI authority is preserved so
//! Host/SNI stay the assigned target even when the gateway uses a Unix relay.

use std::{
    future::Future,
    io,
    net::SocketAddr,
    path::PathBuf,
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    task::{Context, Poll},
    time::Instant,
};

use hudsucker::{
    hyper::Uri,
    rustls::{
        ClientConfig, RootCertStore, SignatureScheme,
        client::{
            WebPkiServerVerifier,
            danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
        },
        crypto::{CryptoProvider, aws_lc_rs},
        pki_types::{CertificateDer, ServerName, UnixTime, pem::PemObject},
    },
};
use hyper_rustls::HttpsConnectorBuilder;
use hyper_util::{client::legacy::connect::Connect, rt::TokioIo};
use thiserror::Error;
use tokio::net::{TcpStream, UnixStream};
use tower::{Service, ServiceExt};

use crate::config::{Gateway, ValidatedConfig};

mod observation;
pub(crate) use observation::{ConnectionInfo, UpstreamDetails};
use observation::{ObservedStream, observe_tls};

#[derive(Debug, Error)]
pub enum ConnectorError {
    #[error("target gateway did not resolve")]
    GatewayResolution,
    #[error("cannot read target gateway CA")]
    TargetCaRead,
    #[error("target gateway CA contains no usable certificates")]
    TargetCaEmpty,
    #[error("cannot build TLS verifier")]
    Verifier,
    #[error("cannot build TLS client configuration")]
    Tls,
}

#[derive(Debug)]
struct RoutingVerifier {
    target_host: String,
    pinned: Arc<WebPkiServerVerifier>,
    public: Arc<WebPkiServerVerifier>,
}

impl RoutingVerifier {
    fn verifier_for(&self, server_name: &ServerName<'_>) -> &Arc<WebPkiServerVerifier> {
        if server_name
            .to_str()
            .eq_ignore_ascii_case(self.target_host.as_str())
        {
            &self.pinned
        } else {
            &self.public
        }
    }
}

impl ServerCertVerifier for RoutingVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp_response: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, hudsucker::rustls::Error> {
        self.verifier_for(server_name).verify_server_cert(
            end_entity,
            intermediates,
            server_name,
            ocsp_response,
            now,
        )
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &hudsucker::rustls::DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, hudsucker::rustls::Error> {
        self.public.verify_tls12_signature(message, cert, dss)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &hudsucker::rustls::DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, hudsucker::rustls::Error> {
        self.public.verify_tls13_signature(message, cert, dss)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.public.supported_verify_schemes()
    }
}

enum GatewayAddress {
    Tcp(Vec<SocketAddr>),
    Unix(PathBuf),
}

/// Only the exact target host uses this preconfigured destination. Connecting
/// through a Unix relay must never fall back to resolving the target on DNS.
#[derive(Clone)]
struct RouteConnector {
    target_host: Arc<str>,
    gateway: Arc<GatewayAddress>,
    next_connection: Arc<AtomicU64>,
}

impl Service<Uri> for RouteConnector {
    type Response = TokioIo<ObservedStream>;
    type Error = io::Error;
    type Future = Pin<Box<dyn Future<Output = Result<Self::Response, Self::Error>> + Send>>;

    fn poll_ready(&mut self, _cx: &mut Context<'_>) -> Poll<Result<(), Self::Error>> {
        Poll::Ready(Ok(()))
    }

    fn call(&mut self, dst: Uri) -> Self::Future {
        let target_host = Arc::clone(&self.target_host);
        let gateway = Arc::clone(&self.gateway);
        let next_connection = Arc::clone(&self.next_connection);
        Box::pin(async move {
            let host = dst
                .host()
                .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "missing host"))?;
            let default_port = if dst.scheme_str() == Some("https") {
                443
            } else {
                80
            };
            let port = dst.port_u16().unwrap_or(default_port);
            let host = host.trim_matches(['[', ']']);
            // Pool races can start before this request, even during resolution.
            let started = Instant::now();
            let addrs: Vec<SocketAddr> = if host.eq_ignore_ascii_case(&target_host) {
                match gateway.as_ref() {
                    GatewayAddress::Tcp(addrs) => addrs.clone(),
                    GatewayAddress::Unix(path) => {
                        let stream = UnixStream::connect(path).await?;
                        let id = next_connection.fetch_add(1, Ordering::Relaxed);
                        return Ok(TokioIo::new(ObservedStream::new(stream, id, started, None)));
                    }
                }
            } else {
                tokio::net::lookup_host((host, port)).await?.collect()
            };
            if addrs.is_empty() {
                return Err(io::Error::new(
                    io::ErrorKind::NotFound,
                    "destination did not resolve",
                ));
            }
            let connecting = Instant::now();
            let mut last = None;
            for addr in addrs {
                match TcpStream::connect(addr).await {
                    Ok(stream) => {
                        let id = next_connection.fetch_add(1, Ordering::Relaxed);
                        return Ok(TokioIo::new(ObservedStream::new(
                            stream,
                            id,
                            started,
                            Some(connecting),
                        )));
                    }
                    Err(error) => last = Some(error),
                }
            }
            Err(last.unwrap_or_else(|| {
                io::Error::new(io::ErrorKind::NotFound, "destination unavailable")
            }))
        })
    }
}

pub async fn build_connector(
    config: &ValidatedConfig,
) -> Result<impl Connect + Clone + Send + Sync + 'static, ConnectorError> {
    let gateway = match &config.gateway {
        Gateway::Tcp(endpoint) => {
            let addrs: Vec<_> = tokio::net::lookup_host((endpoint.host.as_str(), endpoint.port))
                .await
                .map_err(|_| ConnectorError::GatewayResolution)?
                .collect();
            if addrs.is_empty() {
                return Err(ConnectorError::GatewayResolution);
            }
            GatewayAddress::Tcp(addrs)
        }
        Gateway::Unix(path) => GatewayAddress::Unix(path.clone()),
    };
    let pem =
        std::fs::read(&config.target_upstream_ca_path).map_err(|_| ConnectorError::TargetCaRead)?;
    let certs = <CertificateDer<'static> as PemObject>::pem_slice_iter(&pem)
        .collect::<Result<Vec<_>, _>>()
        .map_err(|_| ConnectorError::TargetCaRead)?;
    let mut pinned_store = RootCertStore::empty();
    let (added, _) = pinned_store.add_parsable_certificates(certs);
    if added == 0 {
        return Err(ConnectorError::TargetCaEmpty);
    }

    let public_store = RootCertStore {
        roots: webpki_roots::TLS_SERVER_ROOTS.to_vec(),
    };
    let provider = aws_lc_rs::default_provider();
    let provider = Arc::new(provider);
    let pinned = WebPkiServerVerifier::builder_with_provider(
        Arc::new(pinned_store),
        Arc::clone(&provider) as Arc<CryptoProvider>,
    )
    .build()
    .map_err(|_| ConnectorError::Verifier)?;
    let public =
        WebPkiServerVerifier::builder_with_provider(Arc::new(public_store), Arc::clone(&provider))
            .build()
            .map_err(|_| ConnectorError::Verifier)?;

    let verifier = Arc::new(RoutingVerifier {
        target_host: config.target.host.clone(),
        pinned,
        public,
    });
    let tls_config = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|_| ConnectorError::Tls)?
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_no_client_auth();

    let connector = RouteConnector {
        target_host: Arc::from(config.target.host.as_str()),
        gateway: Arc::new(gateway),
        next_connection: Arc::new(AtomicU64::new(1)),
    };
    // hyper-rustls requires the caller to leave ALPN empty and configure it
    // through enable_http1.
    Ok(HttpsConnectorBuilder::new()
        .with_tls_config(tls_config)
        .https_or_http()
        .enable_http1()
        .wrap_connector(connector)
        .map_response(observe_tls))
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use http_body_util::BodyExt;
    use hudsucker::hyper::body::Bytes;
    use hyper_util::{client::legacy::Client, rt::TokioExecutor};
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::TcpListener,
        time::timeout,
    };

    use super::*;

    async fn read_request(socket: &mut TcpStream) {
        let mut bytes = Vec::new();
        while !bytes.ends_with(b"\r\n\r\n") {
            assert!(bytes.len() < 4096);
            bytes.push(socket.read_u8().await.unwrap());
        }
    }

    #[tokio::test]
    async fn concurrent_pooled_responses_keep_their_own_connection_and_tcp_timing() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let uri = format!(
            "http://localhost:{}/",
            listener.local_addr().unwrap().port()
        )
        .parse::<Uri>()
        .unwrap();
        let client = Client::builder(TokioExecutor::new())
            .build::<_, http_body_util::Empty<Bytes>>(RouteConnector {
                target_host: Arc::from("target.test"),
                gateway: Arc::new(GatewayAddress::Tcp(Vec::new())),
                next_connection: Arc::new(AtomicU64::new(1)),
            });
        let server = async {
            let (mut first, _) = listener.accept().await.unwrap();
            let (mut second, _) = listener.accept().await.unwrap();
            for _ in 0..2 {
                // Both requests must be in flight before either socket can be reused.
                tokio::join!(read_request(&mut first), read_request(&mut second));
                for (id, stream) in [(1, &mut first), (2, &mut second)] {
                    let head =
                        format!("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nX-Socket: {id}\r\n\r\n");
                    stream.write_all(head.as_bytes()).await.unwrap();
                }
            }
        };
        let request = || async {
            let started = Instant::now();
            let response = client.get(uri.clone()).await.unwrap();
            let socket = response.headers()["x-socket"]
                .to_str()
                .unwrap()
                .parse::<usize>()
                .unwrap();
            let info = response.extensions().get::<ConnectionInfo>().unwrap();
            let observation =
                serde_json::to_value(info.observe(started, response.version())).unwrap();
            response.into_body().collect().await.unwrap();
            (socket, observation)
        };
        let requests = async {
            let mut ids = [0; 2];
            for reuse in [false, true] {
                let (left, right) = tokio::join!(request(), request());
                assert_ne!(left.0, right.0);
                for (socket, details) in [left, right] {
                    let id = details["upstream_connection_id"].as_u64().unwrap();
                    assert!(id > 0);
                    assert_eq!(details["upstream_connection_reused"], reuse);
                    assert!(details.get("dns_ms").is_none());
                    assert_eq!(details.get("tcp_connect_ms").is_none(), reuse);
                    assert!(details.get("tls_handshake_ms").is_none());
                    assert!(details.get("upstream_tls_version").is_none());
                    if reuse {
                        assert_eq!(id, ids[socket - 1]);
                    } else {
                        ids[socket - 1] = id;
                    }
                }
                assert_ne!(ids[0], ids[1]);
            }
        };
        timeout(Duration::from_secs(5), async {
            tokio::join!(server, requests)
        })
        .await
        .unwrap();
    }
}
