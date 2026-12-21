//! One TLS request, one instance-bound admission, one upstream HTTP exchange.
//! Only ingress can authorize a ticket and select a worker.
use std::{
    env, future::poll_fn, net::Ipv4Addr, num::NonZeroU16, pin::Pin, sync::Arc, time::Duration,
};

use ainigma_range_api::{
    COOKIE, REFRESH_COOKIE, hex_digest, http, serve, single, target_authority,
};
use axum::{
    Router,
    body::Body,
    extract::{Request, State},
    http::{HeaderMap, HeaderName, HeaderValue, Method, StatusCode, header},
    response::Response,
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use hyper::body::Body as _;
use hyper_util::rt::TokioIo;
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    net::{TcpListener, TcpStream},
    sync::watch,
    time::{Instant, sleep_until},
};
use tokio_rustls::{
    TlsAcceptor,
    rustls::{
        ServerConfig,
        pki_types::{CertificateDer, PrivateKeyDer, pem::PemObject},
    },
};
use tower_http::set_header::SetResponseHeaderLayer;
use uuid::Uuid;

fn gateway_lifetime() -> Duration {
    Duration::from_millis(
        ainigma_range_api::policy::EXECUTION
            .target_gateway_ms
            .0
            .get()
            .into(),
    )
}
const MAX_REQUEST: usize = 1024 * 1024;
const MAX_RESPONSE: usize = 4 * 1024 * 1024;
const TICKET_HEADER: &str = "x-ainigma-ticket";
const DENIED: StatusCode = StatusCode::UNAUTHORIZED;
const BAD: StatusCode = StatusCode::BAD_REQUEST;
const UPSTREAM: StatusCode = StatusCode::BAD_GATEWAY;
const UNAVAILABLE: StatusCode = StatusCode::SERVICE_UNAVAILABLE;

#[derive(Clone)]
struct Gateway {
    instance: Uuid,
    ingress_port: u16,
    expires: watch::Sender<Instant>,
}

fn ingress_port(value: Option<&std::ffi::OsStr>) -> Result<u16, &'static str> {
    let Some(value) = value else {
        return Ok(31338);
    };
    value
        .to_str()
        .and_then(|port| port.parse::<NonZeroU16>().ok())
        .map(NonZeroU16::get)
        .ok_or("invalid RANGE_INGRESS_PORT")
}

fn instance_name(name: &str) -> Option<Uuid> {
    let name = name.strip_suffix(".targets.test")?;
    let instance = name.parse::<Uuid>().ok()?;
    (name == instance.to_string()).then_some(instance)
}

// A ticket is a single canonical wire token. Its authority is checked by ingress.
fn ticket(headers: &HeaderMap) -> Result<String, StatusCode> {
    let value = single(headers, TICKET_HEADER)
        .map_err(|_| DENIED)?
        .ok_or(DENIED)?;
    let encoded = value.strip_prefix("ain1_").ok_or(DENIED)?;
    if encoded.len() != 43 || !URL_SAFE_NO_PAD.decode(encoded).is_ok_and(|v| v.len() == 32) {
        return Err(DENIED);
    }
    Ok(value.to_owned())
}

fn platform_secret(value: &[u8]) -> bool {
    value.windows(48).any(|s| {
        s.starts_with(b"ain1_")
            && s[5..]
                .iter()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    }) || value.windows(67).any(|s| {
        matches!(&s[..3], b"ra_" | b"rs_" | b"rc_" | b"rt_")
            && std::str::from_utf8(&s[3..]).is_ok_and(hex_digest)
    })
}

fn private_cookie(pair: &[u8]) -> bool {
    let name = pair.split(|b| *b == b'=').next().unwrap_or_default();
    [COOKIE.as_bytes(), REFRESH_COOKIE.as_bytes()].contains(&name.trim_ascii())
        || platform_secret(pair)
}

fn relay_headers(headers: &HeaderMap) -> Result<HeaderMap, StatusCode> {
    if headers.contains_key(header::UPGRADE) {
        return Err(BAD);
    }
    let mut relay = HeaderMap::new();
    for (name, value) in headers {
        // Recreate framing and Host. Neither peer may set routing metadata,
        // nominate a protocol switch, or relay platform credentials.
        // CGI-style backends normalize underscores and dashes to the same key.
        let key = name.as_str().replace('_', "-");
        if matches!(
            key.as_str(),
            "host"
                | "connection"
                | "keep-alive"
                | "te"
                | "trailer"
                | "transfer-encoding"
                | "content-length"
                | "expect"
                | "http2-settings"
                | "forwarded"
                | "via"
                | "x-forwarded"
                | "x-real-ip"
                | "x-client-ip"
                | "true-client-ip"
                | "cf-connecting-ip"
                | "x-rewrite-url"
        ) || key.starts_with("proxy-")
            || key.starts_with("x-forwarded-")
            || key.starts_with("x-original-")
            || key.starts_with("x-ainigma-")
            || key.starts_with("x-range-")
        {
            continue;
        }
        let bytes = value.as_bytes();
        if name == header::COOKIE {
            let pairs = bytes.split(|b| *b == b';');
            if pairs.clone().any(private_cookie) {
                let allowed = pairs
                    .filter(|p| !private_cookie(p))
                    .collect::<Vec<_>>()
                    .join(&b';');
                if !allowed.trim_ascii().is_empty() {
                    relay.append(
                        name,
                        HeaderValue::from_bytes(allowed.trim_ascii()).map_err(|_| BAD)?,
                    );
                }
                continue;
            }
        }
        if (name == header::SET_COOKIE && private_cookie(bytes)) || platform_secret(bytes) {
            continue;
        }
        relay.append(name, value.clone());
    }
    for value in headers.get_all(header::CONNECTION) {
        for token in value.as_bytes().split(|b| *b == b',') {
            let name = HeaderName::from_bytes(token.trim_ascii()).map_err(|_| BAD)?;
            if name == header::UPGRADE {
                return Err(BAD);
            }
            relay.remove(name);
        }
    }
    Ok(relay)
}

// Hyper decodes chunk framing. Relay only the collected bytes with fresh framing,
// never a client-supplied transfer coding or a second message on the connection.
async fn bounded_body(
    headers: &HeaderMap,
    mut body: Body,
    limit: usize,
) -> Result<Vec<u8>, StatusCode> {
    let length = single(headers, "content-length")?
        .map(|s| s.parse::<usize>().map_err(|_| BAD))
        .transpose()?;
    if let Some(encoding) = single(headers, "transfer-encoding")?
        && (!encoding.eq_ignore_ascii_case("chunked") || length.is_some())
    {
        return Err(BAD);
    }
    if length.is_some_and(|len| len > limit) {
        return Err(StatusCode::PAYLOAD_TOO_LARGE);
    }
    // Keep a single buffer even for a stream of one-byte chunks. Drop trailers
    // with the hop-by-hop framing instead of promoting them to headers.
    let mut bytes = Vec::new();
    while let Some(frame) = poll_fn(|cx| Pin::new(&mut body).poll_frame(cx)).await {
        if let Ok(chunk) = frame.map_err(|_| BAD)?.into_data() {
            if chunk.len() > limit - bytes.len() {
                return Err(StatusCode::PAYLOAD_TOO_LARGE);
            }
            bytes.extend_from_slice(&chunk);
        }
    }
    if length.is_some_and(|len| len != bytes.len()) {
        return Err(BAD);
    }
    Ok(bytes)
}

async fn prepare(instance: Uuid, request: Request) -> Result<(String, Request), StatusCode> {
    let (parts, body) = request.into_parts();
    let expected = target_authority(instance);
    if parts.uri.scheme().is_some()
        || parts.uri.authority().is_some()
        || !parts.uri.path().starts_with('/')
        || parts.uri.path().starts_with("//")
        || parts.method.as_str().eq_ignore_ascii_case("CONNECT")
        || single(&parts.headers, "host")? != Some(expected.as_str())
    {
        return Err(BAD);
    }
    let ticket = ticket(&parts.headers)?;
    let mut headers = relay_headers(&parts.headers)?;
    let bytes = bounded_body(&parts.headers, body, MAX_REQUEST).await?;
    headers.insert(
        header::HOST,
        HeaderValue::from_str(&expected).map_err(|_| BAD)?,
    );
    headers.insert(header::CONNECTION, HeaderValue::from_static("close"));
    if !bytes.is_empty()
        || parts.headers.contains_key(header::CONTENT_LENGTH)
        || matches!(parts.method, Method::POST | Method::PUT | Method::PATCH)
    {
        headers.insert(header::CONTENT_LENGTH, HeaderValue::from(bytes.len()));
    }
    // Ingress counts the complete HTTP/1.1 request, including the headers
    // we just rebuilt. Refuse an oversized message before opening a relay.
    let request_line = parts.method.as_str().len()
        + 1
        + parts
            .uri
            .path_and_query()
            .map_or(1, |path| path.as_str().len())
        + b" HTTP/1.1\r\n".len();
    let header_bytes = headers
        .iter()
        .map(|(name, value)| name.as_str().len() + 2 + value.as_bytes().len() + 2)
        .sum::<usize>();
    if request_line + header_bytes + 2 + bytes.len() > MAX_REQUEST {
        return Err(StatusCode::PAYLOAD_TOO_LARGE);
    }
    let mut relay = Request::new(Body::from(bytes));
    *relay.uri_mut() = parts.uri;
    *relay.method_mut() = parts.method;
    *relay.headers_mut() = headers;
    Ok((ticket, relay))
}

async fn relay_response(head: bool, response: Response) -> Result<Response, StatusCode> {
    let (parts, body) = response.into_parts();
    if parts.status.is_informational() {
        return Err(UPSTREAM);
    }
    let mut headers = relay_headers(&parts.headers).map_err(|_| UPSTREAM)?;
    let mut relay = Response::new(Body::empty());
    if head || parts.status == StatusCode::NOT_MODIFIED {
        // For HEAD and 304 this describes the selected representation, not a body.
        if let Some(len) = single(&parts.headers, "content-length").map_err(|_| UPSTREAM)? {
            headers.insert(
                header::CONTENT_LENGTH,
                HeaderValue::from(len.parse::<u64>().map_err(|_| UPSTREAM)?),
            );
        }
    } else if parts.status != StatusCode::NO_CONTENT {
        let bytes = bounded_body(&parts.headers, body, MAX_RESPONSE)
            .await
            .map_err(|_| UPSTREAM)?;
        headers.insert(header::CONTENT_LENGTH, HeaderValue::from(bytes.len()));
        *relay.body_mut() = Body::from(bytes);
    }
    *relay.status_mut() = parts.status;
    *relay.headers_mut() = headers;
    Ok(relay)
}

fn remaining(reply: &[u8]) -> Result<Duration, StatusCode> {
    let reply = reply.strip_suffix(b"\n").ok_or(UPSTREAM)?;
    if reply.starts_with(b"ERR unauthorized ") || reply.starts_with(b"ERR bad_request ") {
        return Err(DENIED);
    }
    if reply.starts_with(b"ERR restricted ") {
        return Err(StatusCode::TOO_MANY_REQUESTS);
    }
    if reply.starts_with(b"ERR busy ") || reply.starts_with(b"ERR unavailable ") {
        return Err(UNAVAILABLE);
    }
    let value = reply.strip_prefix(b"OK ").ok_or(UPSTREAM)?;
    if !value.iter().all(u8::is_ascii_digit) {
        return Err(UPSTREAM);
    }
    let ms = std::str::from_utf8(value)
        .map_err(|_| UPSTREAM)?
        .parse::<u64>()
        .map_err(|_| UPSTREAM)?;
    Ok(Duration::from_millis(ms).min(gateway_lifetime()))
}

async fn exchange(
    gateway: Gateway,
    mut stream: impl AsyncRead + AsyncWrite + Unpin + Send + 'static,
    ticket: String,
    request: Request,
) -> Result<Response, StatusCode> {
    let started = Instant::now();
    stream
        .write_all(format!("AINIGMA/1 MANAGED {} {ticket}\r\n", gateway.instance).as_bytes())
        .await
        .map_err(|_| UNAVAILABLE)?;
    let mut stream = BufReader::new(stream);
    let mut reply = Vec::new();
    (&mut stream)
        .take(128)
        .read_until(b'\n', &mut reply)
        .await
        .map_err(|_| UNAVAILABLE)?;
    // Subtract the entire round trip conservatively. Never extend the local cap.
    let expires = started + remaining(&reply)?;
    if expires <= Instant::now() {
        return Err(DENIED);
    }
    gateway.expires.send_replace(expires);

    let (mut client, connection) = hyper::client::conn::http1::Builder::new()
        .max_headers(64)
        .max_buf_size(32 * 1024)
        .handshake(TokioIo::new(stream))
        .await
        .map_err(|_| UPSTREAM)?;
    let receive = async move {
        let head = request.method() == Method::HEAD;
        let response = client.send_request(request).await.map_err(|_| UPSTREAM)?;
        relay_response(head, response.map(Body::new)).await
    };
    // Drive both futures here so a limit, disconnect or deadline drops the socket.
    tokio::pin!(receive);
    let result = tokio::select! {
        result = &mut receive => result,
        transport = connection => {
            transport.map_err(|_| UPSTREAM)?;
            receive.await
        },
    };
    if expires <= Instant::now() {
        return Err(DENIED);
    }
    result
}

async fn proxy(State(gateway): State<Gateway>, request: Request) -> Result<Response, StatusCode> {
    let (ticket, request) = prepare(gateway.instance, request).await?;
    let stream = TcpStream::connect((Ipv4Addr::LOCALHOST, gateway.ingress_port))
        .await
        .map_err(|_| UNAVAILABLE)?;
    exchange(gateway, stream, ticket, request).await
}

fn router(gateway: Gateway) -> Router {
    Router::new()
        .fallback(proxy)
        .with_state(gateway)
        .layer(SetResponseHeaderLayer::overriding(
            header::CACHE_CONTROL,
            HeaderValue::from_static("no-store"),
        ))
}

async fn connection(stream: TcpStream, acceptor: TlsAcceptor, ingress_port: u16) {
    let Ok(stream) = acceptor.accept(stream).await else {
        return;
    };
    let Some(instance) = stream.get_ref().1.server_name().and_then(instance_name) else {
        return;
    };
    let (expires, deadline) = watch::channel(Instant::now() + gateway_lifetime());
    let router = router(Gateway {
        instance,
        ingress_port,
        expires,
    });
    serve_until_expiry(stream, router, deadline).await;
}

async fn serve_until_expiry(
    stream: impl AsyncRead + AsyncWrite + Unpin,
    router: Router,
    mut deadline: watch::Receiver<Instant>,
) {
    // The limit applies through the last write, including a stalled TLS peer.
    tokio::select! {
        biased;
        _ = async {
            if deadline.changed().await.is_ok() {
                let deadline = *deadline.borrow();
                sleep_until(deadline).await;
            }
        } => (),
        _ = http(stream, router) => (),
    }
}

#[tokio::main]
async fn main() -> Result<(), &'static str> {
    tracing_subscriber::fmt()
        .with_env_filter("ainigma_range_gateway=info,ainigma_range_api=info")
        .with_target(false)
        .init();
    let port = ingress_port(env::var_os("RANGE_INGRESS_PORT").as_deref())?;
    let certs = CertificateDer::pem_file_iter(
        env::var("RANGE_GATEWAY_CERT").map_err(|_| "missing RANGE_GATEWAY_CERT")?,
    )
    .map_err(|_| "cannot read gateway certificate")?
    .collect::<Result<Vec<_>, _>>()
    .map_err(|_| "invalid gateway certificate")?;
    let key = PrivateKeyDer::from_pem_file(
        env::var("RANGE_GATEWAY_KEY").map_err(|_| "missing RANGE_GATEWAY_KEY")?,
    )
    .map_err(|_| "invalid gateway key")?;
    let tls = ServerConfig::builder_with_provider(Arc::new(
        tokio_rustls::rustls::crypto::aws_lc_rs::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .map_err(|_| "cannot configure TLS")?
    .with_no_client_auth()
    .with_single_cert(certs, key)
    .map_err(|_| "invalid gateway certificate/key pair")?;
    let acceptor = TlsAcceptor::from(Arc::new(tls));
    let listener = TcpListener::bind("127.0.0.1:55401")
        .await
        .map_err(|_| "cannot bind gateway")?;
    tracing::info!("range HTTPS gateway listening");
    serve(listener, gateway_lifetime(), |stream| {
        connection(stream, acceptor.clone(), port)
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::to_bytes;
    use axum::http::{Request as HttpRequest, request::Builder};
    use tokio::{io::duplex, time::timeout};
    use tower::ServiceExt;

    #[test]
    fn ingress_only_accepts_a_loopback_port() {
        assert_eq!(ingress_port(None), Ok(31338));
        assert_eq!(ingress_port(Some("883".as_ref())), Ok(883));
        for value in ["", "0", "65536", "example.org:443"] {
            assert!(ingress_port(Some(value.as_ref())).is_err());
        }
    }

    fn credential() -> String {
        format!("ain1_{}", URL_SAFE_NO_PAD.encode([7; 32]))
    }

    fn request(id: Uuid) -> Builder {
        HttpRequest::get("/")
            .header("host", target_authority(id))
            .header(TICKET_HEADER, credential())
    }

    fn gateway(instance: Uuid) -> Gateway {
        Gateway {
            instance,
            ingress_port: 31338,
            expires: watch::channel(Instant::now() + gateway_lifetime()).0,
        }
    }

    #[tokio::test]
    async fn canonical_sni_and_matching_host_are_required_for_every_request() {
        let id = Uuid::from_bytes([0xab; 16]);
        assert_eq!(instance_name(&format!("{id}.targets.test")), Some(id));
        for name in [
            format!("{id}.targets.test.other"),
            format!("{}.targets.test", id.simple()),
            format!("{}.targets.test", id.to_string().to_uppercase()),
            target_authority(id),
        ] {
            assert_eq!(instance_name(&name), None);
        }
        for builder in [
            request(Uuid::new_v4()),
            request(id).header("host", target_authority(id)),
            request(id).uri("http://other.example/"),
            request(id).uri(format!("https://{}/", target_authority(id))),
            request(id).uri("//other.example/"),
            request(id).method("CONNECT"),
            request(id).method("connect"),
            request(id).header("upgrade", "websocket"),
            request(id).header("connection", "keep-alive, Upgrade"),
            request(id).header("connection", "bad name"),
            request(id).header("transfer-encoding", "gzip, chunked"),
            request(id)
                .header("transfer-encoding", "chunked")
                .header("content-length", "0"),
        ] {
            assert!(matches!(
                prepare(id, builder.body(Body::empty()).unwrap()).await,
                Err(BAD)
            ));
        }
    }

    #[tokio::test]
    async fn only_one_canonical_ticket_is_accepted() {
        let id = Uuid::new_v4();
        let anonymous = || HttpRequest::get("/any").header("host", target_authority(id));
        for builder in [
            anonymous(),
            anonymous().header("proxy-authorization", credential()),
            anonymous().header(TICKET_HEADER, "ain1_bad"),
            anonymous().header(TICKET_HEADER, format!("{}, {}", credential(), credential())),
            anonymous().header(TICKET_HEADER, format!("ain1_{}B", "A".repeat(42))),
            request(id).header(TICKET_HEADER, credential()),
        ] {
            let response = router(gateway(id))
                .oneshot(builder.body(Body::empty()).unwrap())
                .await
                .unwrap();
            assert_eq!(response.status(), DENIED);
            assert_eq!(response.headers()["cache-control"], "no-store");
        }
    }

    #[tokio::test]
    async fn platform_credentials_and_routing_headers_never_reach_the_application() {
        let id = Uuid::new_v4();
        let mut builder = request(id)
            .header("authorization", format!("Bearer ra_{}", "a".repeat(64)))
            .header("x-csrf-token", format!("rc_{}", "a".repeat(64)))
            .header(
                "cookie",
                format!(
                    "a=1; {COOKIE}=private; {REFRESH_COOKIE}=private; b=2; c=\"rs_{}\"",
                    "0".repeat(64)
                ),
            )
            .header("x-copy", credential())
            .header("connection", "Keep-Alive, Internal")
            .header("internal", "private");
        for name in [
            "proxy-authorization",
            "proxy-connection",
            "keep-alive",
            "te",
            "forwarded",
            "x-range-token",
            "x-ainigma-other",
            "x-forwarded-host",
            "x-forwarded-for",
            "x-forwarded-proto",
            "x-original-url",
            "x-real-ip",
            "x_forwarded_for",
            "x_ainigma_ticket",
            "content_length",
            "via",
        ] {
            builder = builder.header(name, "private");
        }
        let (_, relay) = prepare(id, builder.body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(relay.headers().len(), 3);
        assert_eq!(relay.headers()["host"], target_authority(id));
        assert_eq!(relay.headers()["connection"], "close");
        assert_eq!(relay.headers()["cookie"], "a=1; b=2");
    }

    #[tokio::test]
    async fn ingress_admission_precedes_one_binary_http_exchange_and_redirects_pass_through() {
        let id = Uuid::new_v4();
        let gateway = gateway(id);
        let deadline = gateway.expires.subscribe();
        let input = request(id)
            .method("PATCH")
            .uri("/arbitrary/%2Fpart?x=1&x=2&data=%ff")
            .header("authorization", "Bearer application")
            .header("x-csrf-token", "application-proof")
            .header("cookie", "a=1; b=2")
            .header("content-type", "application/octet-stream")
            .header("transfer-encoding", "chunked")
            .body(Body::from(vec![0, 0xff, 1]))
            .unwrap();
        let (ticket, relay) = prepare(id, input).await.unwrap();
        let (proxy, ingress) = duplex(4096);
        let upstream = async move {
            let mut reader = BufReader::new(ingress);
            let mut line = String::new();
            reader.read_line(&mut line).await.unwrap();
            assert_eq!(line, format!("AINIGMA/1 MANAGED {id} {}\r\n", credential()));
            assert!(reader.buffer().is_empty());
            reader.write_all(b"OK 2000\n").await.unwrap();
            let mut headers = String::new();
            while !headers.ends_with("\r\n\r\n") {
                assert!(reader.read_line(&mut headers).await.unwrap() > 0);
            }
            assert!(headers.starts_with("PATCH /arbitrary/%2Fpart?x=1&x=2&data=%ff HTTP/1.1\r\n"));
            assert!(headers.contains("authorization: Bearer application\r\n"));
            assert!(headers.contains("x-csrf-token: application-proof\r\n"));
            assert!(headers.contains("cookie: a=1; b=2\r\n"));
            assert!(headers.contains("connection: close\r\n"));
            assert!(headers.contains("content-length: 3\r\n"));
            assert!(!headers.contains("transfer-encoding"));
            assert!(!headers.contains(&credential()));
            let mut payload = [0; 3];
            reader.read_exact(&mut payload).await.unwrap();
            assert_eq!(payload, [0, 0xff, 1]);
            reader
                .write_all(
                    b"HTTP/1.1 307 Temporary Redirect\r\n\
                  Location: https://other.example/next?q=1\r\n\
                  Set-Cookie: first=1; HttpOnly\r\n\
                  Set-Cookie: second=2\r\n\
                  Set-Cookie: __Host-range_session=private\r\n\
                  Content-Type: application/octet-stream\r\n\
                  Connection: close, x-hidden\r\n\
                  X-Hidden: private\r\n\
                  X-CSRF-Token: next-proof\r\n\
                  X-Ainigma-Ticket: private\r\n\
                  Transfer-Encoding: chunked\r\n\r\n\
                  2\r\n\xff\x00\r\n1\r\n\xfe\r\n0\r\n\r\n",
                )
                .await
                .unwrap();
            assert_eq!(reader.read(&mut payload).await.unwrap(), 0);
        };
        let (response, ()) = timeout(Duration::from_secs(2), async {
            tokio::join!(exchange(gateway, proxy, ticket, relay), upstream)
        })
        .await
        .unwrap();
        let response = response.unwrap();
        assert!(*deadline.borrow() <= Instant::now() + Duration::from_secs(2));
        assert_eq!(response.status(), StatusCode::TEMPORARY_REDIRECT);
        let headers = response.headers();
        assert_eq!(headers["location"], "https://other.example/next?q=1");
        assert_eq!(headers["x-csrf-token"], "next-proof");
        assert_eq!(headers["content-type"], "application/octet-stream");
        assert_eq!(headers["content-length"], "3");
        assert_eq!(
            headers.get_all("set-cookie").iter().collect::<Vec<_>>(),
            ["first=1; HttpOnly", "second=2"]
        );
        for key in ["connection", "transfer-encoding", "x-hidden", TICKET_HEADER] {
            assert!(!headers.contains_key(key));
        }
        assert_eq!(
            &to_bytes(response.into_body(), 3).await.unwrap()[..],
            &[0xff, 0, 0xfe]
        );
    }

    #[tokio::test]
    async fn denial_expiry_and_malformed_replies_never_send_http() {
        let id = Uuid::new_v4();
        for (reply, status) in [
            ("ERR unauthorized - invalid or revoked\n", DENIED),
            ("ERR bad_request - invalid\n", DENIED),
            ("ERR restricted - retry\n", StatusCode::TOO_MANY_REQUESTS),
            ("ERR unavailable - maintenance\n", UNAVAILABLE),
            ("OK 0\n", DENIED),
            ("OK\n", UPSTREAM),
            ("OK 1000", UPSTREAM),
            ("OK invalid\n", UPSTREAM),
            ("OK +1\n", UPSTREAM),
        ] {
            let (proxy, ingress) = duplex(4096);
            let upstream = async {
                let mut reader = BufReader::new(ingress);
                reader.read_line(&mut String::new()).await.unwrap();
                reader.write_all(reply.as_bytes()).await.unwrap();
                reader.shutdown().await.unwrap();
                assert_eq!(reader.read_to_end(&mut Vec::new()).await.unwrap(), 0);
            };
            let (ticket, relay) = prepare(id, request(id).body(Body::empty()).unwrap())
                .await
                .unwrap();
            let (result, ()) = timeout(Duration::from_secs(1), async {
                tokio::join!(exchange(gateway(id), proxy, ticket, relay), upstream)
            })
            .await
            .unwrap();
            assert_eq!(result.unwrap_err(), status);
        }
    }

    #[tokio::test]
    async fn expiry_closes_a_stalled_client_during_the_final_response() {
        let (expires, deadline) = watch::channel(Instant::now() + gateway_lifetime());
        let router = Router::new().fallback(move || async move {
            expires.send_replace(Instant::now() + Duration::from_millis(25));
            vec![1_u8; 4096]
        });
        let (mut client, server) = duplex(256);
        client
            .write_all(b"GET / HTTP/1.1\r\nHost: local\r\n\r\n")
            .await
            .unwrap();
        // The unread response blocks the server well before its final byte.
        timeout(
            Duration::from_secs(1),
            serve_until_expiry(server, router, deadline),
        )
        .await
        .unwrap();
        let mut partial = Vec::new();
        client.read_to_end(&mut partial).await.unwrap();
        assert!(partial.starts_with(b"HTTP/1.1 200"));
        assert!(partial.len() < 4096);
    }

    #[tokio::test]
    async fn lengths_are_bounded_with_and_without_declared_framing() {
        let id = Uuid::new_v4();
        for input in [
            request(id)
                .header("content-length", MAX_REQUEST + 1)
                .body(Body::empty()),
            request(id).body(Body::from(vec![0; MAX_REQUEST + 1])),
            request(id)
                .header("x-extra", "a".repeat(256))
                .body(Body::from(vec![0; MAX_REQUEST - 256])),
        ] {
            assert!(matches!(
                prepare(id, input.unwrap()).await,
                Err(StatusCode::PAYLOAD_TOO_LARGE)
            ));
        }
        for response in [
            Response::builder()
                .header("content-length", MAX_RESPONSE + 1)
                .body(Body::empty()),
            Response::builder().body(Body::from(vec![0; MAX_RESPONSE + 1])),
            Response::builder()
                .header("content-length", 1)
                .body(Body::empty()),
            Response::builder().status(101).body(Body::empty()),
            Response::builder()
                .header("upgrade", "websocket")
                .body(Body::empty()),
        ] {
            assert!(matches!(
                relay_response(false, response.unwrap()).await,
                Err(UPSTREAM)
            ));
        }
        for (head, status) in [(true, 200), (false, 304)] {
            let upstream = Response::builder()
                .status(status)
                .header("content-length", 100)
                .body(Body::empty())
                .unwrap();
            let response = relay_response(head, upstream).await.unwrap();
            assert_eq!(response.headers()["content-length"], "100");
            assert!(to_bytes(response.into_body(), 0).await.unwrap().is_empty());
        }
    }
}
