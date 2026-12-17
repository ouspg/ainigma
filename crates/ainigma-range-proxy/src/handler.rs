//! hudsucker HTTP handler: route policy, ticket isolation, and sanitized
//! lifecycle observations and filtered HTTP previews on inspectable routes.

use std::{
    path::PathBuf,
    sync::{
        Arc, RwLock,
        atomic::{AtomicU64, Ordering},
    },
    time::Instant,
};

use hudsucker::rustls::server::ClientHello;
use hudsucker::{
    Body, HttpContext, HttpHandler, RequestOrResponse,
    hyper::{
        Method, Request, Response, StatusCode,
        body::Body as HttpBody,
        header::{CONTENT_LENGTH, HeaderName, HeaderValue},
    },
};

use crate::{
    capture::{RequestCapture, ResponseObservation},
    config::{normalize_host, valid_ticket},
    duration_ms,
    event::{EVENT_VERSION, EventSink, HttpOutcome, ProxyEvent},
    routes::{RouteClass, RouteMatch, Routes},
};

const TICKET_HEADER: HeaderName = HeaderName::from_static("x-ainigma-ticket");

#[derive(Clone)]
pub struct ScopedHandler {
    state: Arc<HandlerState>,
    pending: Option<PendingRequest>,
    connect: Option<ConnectDecision>,
}

struct HandlerState {
    routes: Routes,
    ticket: RwLock<HeaderValue>,
    ticket_path: Option<PathBuf>,
    sink: EventSink,
    next_attempt: AtomicU64,
}

#[derive(Clone)]
struct PendingRequest {
    attempt_id: String,
    route: RouteClass,
    method: &'static str,
    host: Option<String>,
    request_bytes: Option<u64>,
    capture: Option<RequestCapture>,
    started: Instant,
}

#[derive(Clone)]
struct ConnectDecision {
    mitm: bool,
}

impl ScopedHandler {
    pub fn new(routes: Routes, ticket: &str, sink: EventSink) -> Self {
        let ticket =
            HeaderValue::from_str(ticket).expect("ticket was validated during proxy configuration");
        Self {
            state: Arc::new(HandlerState {
                routes,
                ticket: RwLock::new(ticket),
                ticket_path: None,
                sink,
                next_attempt: AtomicU64::new(1),
            }),
            pending: None,
            connect: None,
        }
    }

    pub fn with_ticket_path(mut self, path: PathBuf) -> Self {
        Arc::get_mut(&mut self.state)
            .expect("handler is not shared yet")
            .ticket_path = Some(path);
        self
    }

    async fn current_ticket(&self) -> HeaderValue {
        if let Some(path) = &self.state.ticket_path {
            if let Ok(value) = tokio::fs::read_to_string(path).await {
                let value = value.trim();
                if valid_ticket(value) {
                    if let Ok(header) = HeaderValue::from_str(value) {
                        if let Ok(mut ticket) = self.state.ticket.write() {
                            *ticket = header.clone();
                        }
                        return header;
                    }
                }
            }
        }
        match self.state.ticket.read() {
            Ok(ticket) => ticket.clone(),
            Err(error) => error.into_inner().clone(),
        }
    }

    fn next_attempt(&self) -> String {
        format!(
            "p{}",
            self.state.next_attempt.fetch_add(1, Ordering::Relaxed)
        )
    }

    async fn emit_denied(&self, method: &'static str, host: Option<String>) {
        let attempt_id = self.next_attempt();
        self.state
            .sink
            .send(ProxyEvent::HttpStart {
                version: EVENT_VERSION,
                attempt_id: attempt_id.clone(),
                route: RouteClass::Denied,
                method,
                host: host.clone(),
                mitm: false,
            })
            .await;
        self.state
            .sink
            .send(ProxyEvent::HttpEnd {
                version: EVENT_VERSION,
                attempt_id,
                route: RouteClass::Denied,
                method,
                host,
                status: Some(StatusCode::FORBIDDEN.as_u16()),
                outcome: HttpOutcome::Denied,
                duration_ms: 0,
                request_bytes: None,
                response_bytes: Some(0),
                http_details: None,
            })
            .await;
    }
}

fn forbidden() -> RequestOrResponse {
    RequestOrResponse::Response(
        Response::builder()
            .status(StatusCode::FORBIDDEN)
            .body(Body::empty())
            .expect("static response"),
    )
}

fn method_name(method: &Method) -> &'static str {
    match *method {
        Method::GET => "GET",
        Method::POST => "POST",
        Method::PUT => "PUT",
        Method::PATCH => "PATCH",
        Method::DELETE => "DELETE",
        Method::HEAD => "HEAD",
        Method::OPTIONS => "OPTIONS",
        _ => "OTHER",
    }
}

fn connect_authority(req: &Request<Body>) -> Option<(String, u16)> {
    let authority = req.uri().authority()?;
    if authority.as_str().contains('@') {
        return None;
    }
    let host = normalize_host(authority.host())?;
    Some((host, authority.port_u16().unwrap_or(443)))
}

fn request_authority(req: &Request<Body>) -> Option<(String, &'static str, u16)> {
    let scheme = req.uri().scheme_str()?.to_ascii_lowercase();
    let scheme = match scheme.as_str() {
        "http" => "http",
        "https" => "https",
        _ => return None,
    };
    let authority = req.uri().authority()?;
    if authority.as_str().contains('@') {
        return None;
    }
    let default_port = if scheme == "https" { 443 } else { 80 };
    let host = normalize_host(authority.host())?;
    let port = authority.port_u16().unwrap_or(default_port);
    Some((host, scheme, port))
}

fn exact_body_bytes(body: &Body) -> Option<u64> {
    body.size_hint().exact()
}

fn response_body_bytes(
    status: StatusCode,
    method: &'static str,
    response: &Response<Body>,
) -> Option<u64> {
    if method == "HEAD" || matches!(status.as_u16(), 204 | 304) {
        return Some(0);
    }
    exact_body_bytes(response.body()).or_else(|| {
        response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.parse::<u64>().ok())
    })
}

impl ScopedHandler {
    async fn on_request(&mut self, mut req: Request<Body>) -> RequestOrResponse {
        self.pending = None;
        self.connect = None;

        if req.method() == Method::CONNECT {
            let Some((host, port)) = connect_authority(&req) else {
                return RequestOrResponse::Response(
                    Response::builder()
                        .status(StatusCode::BAD_REQUEST)
                        .body(Body::empty())
                        .expect("static response"),
                );
            };
            let Some(route) = self.state.routes.classify("https", &host, port) else {
                self.emit_denied("OTHER", Some(host)).await;
                return forbidden();
            };
            self.connect = Some(ConnectDecision { mitm: route.mitm });
            if !route.mitm {
                // Non-MITM tunnels cannot be inspected after CONNECT. Record
                // the accepted tunnel start without inventing an outcome.
                let attempt_id = self.next_attempt();
                self.state
                    .sink
                    .send(ProxyEvent::HttpStart {
                        version: EVENT_VERSION,
                        attempt_id,
                        route: route.class,
                        method: "OTHER",
                        host: Some(route.host),
                        mitm: false,
                    })
                    .await;
            }
            return RequestOrResponse::Request(req);
        }

        let Some((host, scheme, port)) = request_authority(&req) else {
            return RequestOrResponse::Response(
                Response::builder()
                    .status(StatusCode::BAD_REQUEST)
                    .body(Body::empty())
                    .expect("static response"),
            );
        };
        let Some(route) = self.state.routes.classify(scheme, &host, port) else {
            self.emit_denied(method_name(req.method()), Some(host))
                .await;
            return forbidden();
        };
        let method = method_name(req.method());
        let request_bytes = exact_body_bytes(req.body()).or_else(|| {
            if method == "GET" || method == "HEAD" {
                Some(0)
            } else {
                None
            }
        });

        // A client can never supply or carry the ingress ticket to another
        // destination. Only the exact target route receives the run ticket.
        req.headers_mut().remove(&TICKET_HEADER);
        let capture = match route.class {
            RouteClass::Target | RouteClass::External => RequestCapture::start(&mut req),
            RouteClass::Provider | RouteClass::Denied => None,
        };
        if route.class == RouteClass::Target {
            let ticket = self.current_ticket().await;
            req.headers_mut().insert(TICKET_HEADER, ticket);
        }

        let attempt_id = self.next_attempt();
        // The activity and all its phases start on acceptance, after request
        // headers have been parsed and before forwarding upstream.
        self.pending = Some(PendingRequest {
            attempt_id: attempt_id.clone(),
            route: route.class,
            method,
            host: Some(route.host.clone()),
            request_bytes,
            capture,
            started: Instant::now(),
        });
        self.state
            .sink
            .send(ProxyEvent::HttpStart {
                version: EVENT_VERSION,
                attempt_id,
                route: route.class,
                method,
                host: Some(route.host),
                mitm: route.mitm,
            })
            .await;
        RequestOrResponse::Request(req)
    }

    async fn on_response(&mut self, mut response: Response<Body>) -> Response<Body> {
        let Some(pending) = self.pending.take() else {
            return response;
        };
        let observation = ResponseObservation::new(&response, pending.started);
        let status = response.status();
        let response_bytes = response_body_bytes(status, pending.method, &response);
        let request_bytes = pending
            .capture
            .as_ref()
            .and_then(RequestCapture::observed_bytes)
            .or(pending.request_bytes);
        let outcome = if status.as_u16() >= 400 {
            HttpOutcome::HttpError
        } else {
            HttpOutcome::Success
        };
        let mut event = ProxyEvent::HttpEnd {
            version: EVENT_VERSION,
            attempt_id: pending.attempt_id,
            route: pending.route,
            method: pending.method,
            host: pending.host,
            status: Some(status.as_u16()),
            outcome,
            duration_ms: observation.response_headers_ms,
            request_bytes,
            response_bytes,
            http_details: None,
        };
        if let Some(capture) = pending.capture {
            if let Some(permit) = self.state.sink.try_reserve() {
                let already_complete = response.body().is_end_stream();
                capture.response(&mut response, observation, move |details, bytes, ended| {
                    if let ProxyEvent::HttpEnd {
                        http_details,
                        response_bytes,
                        duration_ms: total_ms,
                        ..
                    } = &mut event
                    {
                        *http_details = details;
                        *response_bytes = Some(bytes);
                        if !already_complete {
                            *total_ms = duration_ms(ended - pending.started);
                        }
                    }
                    permit.send(event);
                });
                return response;
            }
            if let ProxyEvent::HttpEnd { http_details, .. } = &mut event {
                *http_details = capture.incomplete(&response, observation);
            }
        }
        self.state.sink.send(event).await;
        response
    }

    async fn on_error(&mut self) -> Response<Body> {
        if let Some(pending) = self.pending.take() {
            self.state
                .sink
                .send(ProxyEvent::HttpEnd {
                    version: EVENT_VERSION,
                    attempt_id: pending.attempt_id,
                    route: pending.route,
                    method: pending.method,
                    host: pending.host,
                    status: None,
                    outcome: HttpOutcome::TransportFailure,
                    duration_ms: duration_ms(pending.started.elapsed()),
                    request_bytes: pending
                        .capture
                        .as_ref()
                        .and_then(RequestCapture::observed_bytes)
                        .or(pending.request_bytes),
                    response_bytes: None,
                    http_details: pending.capture.and_then(RequestCapture::failed),
                })
                .await;
        }
        Response::builder()
            .status(StatusCode::BAD_GATEWAY)
            .body(Body::empty())
            .expect("static response")
    }

    fn intercept_connect(&self, req: &Request<Body>) -> bool {
        if let Some(connect) = &self.connect {
            return connect.mitm;
        }
        connect_authority(req)
            .and_then(|(host, port)| self.state.routes.classify("https", &host, port))
            .is_some_and(|route: RouteMatch| route.mitm)
    }

    fn intercept_tls(&self, server_name: Option<&str>) -> bool {
        if let Some(connect) = &self.connect {
            return connect.mitm;
        }
        server_name
            .and_then(normalize_host)
            .and_then(|host| self.state.routes.classify("https", &host, 443))
            .is_some_and(|route| route.mitm)
    }
}

impl HttpHandler for ScopedHandler {
    async fn handle_request(
        &mut self,
        _ctx: &HttpContext,
        req: Request<Body>,
    ) -> RequestOrResponse {
        self.on_request(req).await
    }

    async fn handle_response(
        &mut self,
        _ctx: &HttpContext,
        response: Response<Body>,
    ) -> Response<Body> {
        self.on_response(response).await
    }

    async fn handle_error(
        &mut self,
        _ctx: &HttpContext,
        _err: hyper_util::client::legacy::Error,
    ) -> Response<Body> {
        self.on_error().await
    }

    async fn should_intercept_connect(&mut self, _ctx: &HttpContext, req: &Request<Body>) -> bool {
        self.intercept_connect(req)
    }

    async fn should_intercept_tls(&mut self, _ctx: &HttpContext, hello: ClientHello<'_>) -> bool {
        self.intercept_tls(hello.server_name())
    }
}

#[cfg(test)]
mod tests {
    use hudsucker::hyper::{Request, Response, StatusCode, Version, header::HeaderValue};
    use tokio::sync::mpsc;

    use super::*;
    use crate::{
        config::{ProxyConfig, RouteRule, TargetConfig},
        routes::Routes,
    };

    fn ticket() -> String {
        use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
        format!("ain1_{}", URL_SAFE_NO_PAD.encode([3u8; 32]))
    }

    fn test_handler() -> (ScopedHandler, mpsc::Receiver<ProxyEvent>) {
        let config = ProxyConfig {
            listen: "127.0.0.1:0".parse().unwrap(),
            ca_cert_path: "/tmp/ca.pem".into(),
            target: TargetConfig {
                origin: "https://target.test:55401/".into(),
                ticket: ticket(),
                upstream_host: "127.0.0.1".into(),
                upstream_port: 55401,
                upstream_ca_path: "/tmp/gateway.pem".into(),
            },
            providers: vec![RouteRule {
                host: "api.provider.test".into(),
                port: 443,
                mitm: true,
            }],
            external: vec![RouteRule {
                host: "allowed.test".into(),
                port: 443,
                mitm: false,
            }],
        }
        .validate()
        .unwrap();
        let (tx, rx) = mpsc::channel(32);
        let handler =
            ScopedHandler::new(Routes::from_config(&config), &ticket(), EventSink::new(tx));
        (handler, rx)
    }

    #[tokio::test]
    async fn target_request_injects_ticket_and_records_sanitized_lifecycle() {
        let (mut handler, mut rx) = test_handler();
        let req = Request::builder()
            .method("GET")
            .version(Version::HTTP_2)
            .uri("https://target.test:55401/secret/path?q=1")
            .header("x-ainigma-ticket", "client-forged")
            .body(Body::empty())
            .unwrap();
        let result = handler.on_request(req).await;
        let RequestOrResponse::Request(forwarded) = result else {
            panic!("expected forwarded request");
        };
        assert_eq!(
            forwarded.headers().get("x-ainigma-ticket"),
            Some(&HeaderValue::from_str(&ticket()).unwrap())
        );

        let response = Response::builder()
            .status(StatusCode::OK)
            .version(Version::HTTP_10)
            .header("content-length", "12")
            .body(Body::empty())
            .unwrap();
        let _ = handler.on_response(response).await;
        let start = rx.recv().await.unwrap();
        let end = rx.recv().await.unwrap();
        let start = serde_json::to_string(&start).unwrap();
        let end = serde_json::to_string(&end).unwrap();
        assert!(start.contains("\"route\":\"target\""));
        assert!(end.contains("\"status\":200"));
        assert!(!start.contains("/secret/path"));
        assert!(end.contains("https://target.test:55401/secret/path?q=1"));
        let value: serde_json::Value = serde_json::from_str(&end).unwrap();
        assert_eq!(value["http_details"]["request_http_version"], "HTTP/2");
        assert_eq!(value["http_details"]["response_http_version"], "HTTP/1.0");
        assert_eq!(
            value["http_details"]["response_headers_ms"],
            value["duration_ms"]
        );
        assert!(!end.contains("client-forged"));
        assert!(!start.contains(&ticket()) && !end.contains(&ticket()));
    }

    #[tokio::test]
    async fn target_ticket_refreshes_from_private_ticket_file() {
        use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("ticket");
        let first = ticket();
        let second = format!("ain1_{}", URL_SAFE_NO_PAD.encode([5u8; 32]));
        std::fs::write(&path, &first).unwrap();
        let (handler, _rx) = test_handler();
        let mut handler = handler.with_ticket_path(path.clone());
        let request = || {
            Request::builder()
                .uri("https://target.test:55401/")
                .body(Body::empty())
                .unwrap()
        };
        let RequestOrResponse::Request(forwarded) = handler.on_request(request()).await else {
            panic!("expected forwarded request");
        };
        assert_eq!(
            forwarded.headers().get("x-ainigma-ticket"),
            Some(&HeaderValue::from_str(&first).unwrap())
        );
        std::fs::write(&path, &second).unwrap();
        let RequestOrResponse::Request(forwarded) = handler.on_request(request()).await else {
            panic!("expected forwarded request");
        };
        assert_eq!(
            forwarded.headers().get("x-ainigma-ticket"),
            Some(&HeaderValue::from_str(&second).unwrap())
        );
        std::fs::write(&path, "invalid").unwrap();
        let RequestOrResponse::Request(forwarded) = handler.on_request(request()).await else {
            panic!("expected forwarded request");
        };
        assert_eq!(
            forwarded.headers().get("x-ainigma-ticket"),
            Some(&HeaderValue::from_str(&second).unwrap())
        );
    }

    #[tokio::test]
    async fn provider_request_strips_ticket_and_denied_request_is_blocked() {
        let (mut handler, mut rx) = test_handler();
        let provider = Request::builder()
            .uri("https://api.provider.test/v1/chat")
            .header("x-ainigma-ticket", "forged")
            .body(Body::empty())
            .unwrap();
        let forwarded = handler.on_request(provider).await;
        let RequestOrResponse::Request(forwarded) = forwarded else {
            panic!("expected forwarded request");
        };
        assert!(forwarded.headers().get("x-ainigma-ticket").is_none());
        let _ = rx.try_recv().unwrap();
        let _ = handler
            .on_response(Response::new(Body::from("provider-secret")))
            .await;
        let provider_end = serde_json::to_value(rx.try_recv().unwrap()).unwrap();
        assert!(provider_end.get("http_details").is_none());

        let denied = Request::builder()
            .uri("https://evil.test/exfil")
            .body(Body::empty())
            .unwrap();
        let result = handler.on_request(denied).await;
        let RequestOrResponse::Response(response) = result else {
            panic!("expected denial response");
        };
        assert_eq!(response.status(), StatusCode::FORBIDDEN);
        let start = serde_json::to_string(&rx.try_recv().unwrap()).unwrap();
        let end = serde_json::to_string(&rx.try_recv().unwrap()).unwrap();
        assert!(start.contains("\"route\":\"denied\""));
        assert!(end.contains("\"outcome\":\"denied\""));
        assert!(!start.contains("/exfil"));
    }

    #[tokio::test]
    async fn visible_external_exchange_and_transport_failure_are_distinct_from_tunnels() {
        let (mut handler, mut rx) = test_handler();
        let request = Request::builder()
            .uri("http://allowed.test:443/a?tag=b")
            .body(Body::empty())
            .unwrap();
        assert!(matches!(
            handler.on_request(request).await,
            RequestOrResponse::Request(_)
        ));
        let _ = rx.try_recv().unwrap();
        let response = handler.on_error().await;
        assert_eq!(response.status(), StatusCode::BAD_GATEWAY);
        let event = serde_json::to_value(rx.try_recv().unwrap()).unwrap();
        assert_eq!(event["route"], "external");
        let details = &event["http_details"];
        assert_eq!(details["request_http_version"], "HTTP/1.1");
        assert!(details.get("response_http_version").is_none());
        assert!(details.get("response_headers_ms").is_none());
        assert!(details.get("upstream_connection_id").is_none());
        assert_eq!(
            event["http_details"]["url"],
            "http://allowed.test:443/a?tag=b"
        );
        assert_eq!(
            event["http_details"]["response_body_unavailable"],
            "incomplete"
        );
    }

    #[tokio::test]
    async fn full_observer_budget_and_closed_receiver_do_not_hold_the_response() {
        use http_body_util::BodyExt;

        for closed in [false, true] {
            let (mut handler, mut rx) = test_handler();
            if closed {
                rx.close();
            }
            let request = Request::builder()
                .uri("https://target.test:55401/")
                .body(Body::empty())
                .unwrap();
            let _ = handler.on_request(request).await;
            let permits = (0..32)
                .filter_map(|_| handler.state.sink.try_reserve())
                .collect::<Vec<_>>();
            let response = tokio::time::timeout(
                std::time::Duration::from_secs(1),
                handler.on_response(Response::new(Body::from("still visible"))),
            )
            .await
            .unwrap();
            assert_eq!(
                response.into_body().collect().await.unwrap().to_bytes(),
                "still visible"
            );
            if !closed {
                let _ = rx.try_recv().unwrap();
                let event = serde_json::to_value(rx.try_recv().unwrap()).unwrap();
                assert_eq!(event["status"], 200);
                assert_eq!(
                    event["http_details"]["response_headers_ms"],
                    event["duration_ms"]
                );
                assert_eq!(
                    event["http_details"]["response_body_unavailable"],
                    "incomplete"
                );
            }
            drop(permits);
        }
    }

    #[tokio::test]
    async fn connect_interception_is_opt_in_for_external_routes() {
        let connect = |uri: &str| {
            Request::builder()
                .method("CONNECT")
                .uri(uri)
                .body(Body::empty())
                .unwrap()
        };

        let (mut handler, _rx) = test_handler();
        assert!(matches!(
            handler
                .on_request(connect("https://target.test:55401"))
                .await,
            RequestOrResponse::Request(_)
        ));
        assert!(handler.intercept_connect(&connect("https://target.test:55401")));

        let (mut handler, _rx) = test_handler();
        assert!(matches!(
            handler
                .on_request(connect("https://allowed.test:443"))
                .await,
            RequestOrResponse::Request(_)
        ));
        assert!(!handler.intercept_connect(&connect("https://allowed.test:443")));

        let (mut handler, _rx) = test_handler();
        assert!(matches!(
            handler
                .on_request(connect("https://api.provider.test:443"))
                .await,
            RequestOrResponse::Request(_)
        ));
        assert!(handler.intercept_connect(&connect("https://api.provider.test:443")));
    }
}
