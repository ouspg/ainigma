//! BE-HTTP-01 / BE-AUTH-01 / BE-AUTH-04 / BE-METRIC-04. These requests must
//! use a loopback Auth fixture. Live Auth and database checks use the range journey.
use std::{fs, os::unix::fs::symlink, sync::Arc};

use axum::{
    Router,
    body::{Body, to_bytes},
    http::{Request, StatusCode, header, request::Builder},
};
use serde_json::{Value, json};
use sqlx::postgres::PgPoolOptions;
use tokio::sync::Semaphore;
use tower::ServiceExt;
use uuid::Uuid;

use crate::{
    App,
    auth::{self, Supabase},
    benchmark::Selection,
    catalog::Catalog,
    error::Error,
    model::{MAX_SAFE_INTEGER, Published, Run, Standing, Start, Status},
    routes,
};

const ORIGIN: &str = "http://localhost:55400";

/// Capture only the current test's events, including across awaits on its local runtime.
pub(crate) struct TestLog {
    bytes: Arc<std::sync::Mutex<Vec<u8>>>,
    _guard: tracing::dispatcher::DefaultGuard,
}

impl TestLog {
    pub fn start() -> Self {
        use tracing_subscriber::fmt::writer::{MakeWriter, MutexGuardWriter};
        struct Buffer(Arc<std::sync::Mutex<Vec<u8>>>);
        impl<'a> MakeWriter<'a> for Buffer {
            type Writer = MutexGuardWriter<'a, Vec<u8>>;

            fn make_writer(&'a self) -> Self::Writer {
                self.0.make_writer()
            }
        }
        let bytes = Arc::default();
        let subscriber = tracing_subscriber::fmt()
            .without_time()
            .with_ansi(false)
            .with_target(false)
            .with_max_level(tracing::Level::TRACE)
            .with_writer(Buffer(Arc::clone(&bytes)))
            .finish();
        let guard = tracing::subscriber::set_default(subscriber);
        Self {
            bytes,
            _guard: guard,
        }
    }

    // Prime the relevant callsites before this point. Concurrent tests may
    // have registered them without a subscriber on a different thread.
    pub fn reset(&self) {
        tracing::callsite::rebuild_interest_cache();
        self.bytes.lock().unwrap().clear();
    }

    pub fn take(&self) -> String {
        String::from_utf8(std::mem::take(&mut *self.bytes.lock().unwrap())).unwrap()
    }
}

const SESSION_ID: &str = "43c1fc69-b941-4400-b58e-5a8e504c9275";
const USER_ID: &str = "8afcca49-cff5-441e-8b05-4e9160215ca4";

fn app(permits: usize) -> App {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let auth = Router::new().route("/auth/v1/user", axum::routing::get(|headers: axum::http::HeaderMap| async move {
        if headers[header::AUTHORIZATION] != format!("Bearer {}", session_token()) {
            return Err(StatusCode::UNAUTHORIZED);
        }
        Ok(axum::Json(json!({
            "id": USER_ID, "factors": [{"id":Uuid::new_v4(),"factor_type":"totp","status":"verified"}]
        })))
    }));
    tokio::spawn(async move {
        axum::serve(tokio::net::TcpListener::from_std(listener).unwrap(), auth)
            .await
            .unwrap();
    });
    let db = PgPoolOptions::new()
        .connect_lazy("postgresql://127.0.0.1:1/unreachable")
        .unwrap();
    App {
        pricing: Arc::default(),
        compatible: crate::compatible::Service::new(db.clone(), true),
        db,
        auth: Supabase::new(origin, "sb_publishable_unused").unwrap(),
        origin: ORIGIN.to_owned(),
        catalog_file: None,
        catalog_access: Default::default(),
        runner_token: None,
        runner_slots: crate::evaluation::runner_slots(None).unwrap(),
        telemetry_warnings: Arc::default(),
        provider_diagnostics: Arc::default(),
        maintenance_file: None,
        requests: Arc::new(Semaphore::new(permits)),
    }
}

fn post(path: &str) -> Builder {
    Request::post(path).header(header::CONTENT_TYPE, "application/json")
}

fn agent_bearer() -> String {
    format!("Bearer ra_{}", "a".repeat(64))
}

fn session_token() -> String {
    use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
    let claims = json!({"aal":"aal2","sub":USER_ID,"session_id":SESSION_ID,"exp":4102444800u64});
    format!(
        "fixture.{}.signed",
        URL_SAFE_NO_PAD.encode(claims.to_string())
    )
}

fn session_cookie() -> String {
    format!(
        "{}={}; {}=fixture",
        ainigma_range_api::COOKIE,
        session_token(),
        ainigma_range_api::REFRESH_COOKIE
    )
}

fn agent(path: &str) -> Builder {
    post(path).header(header::AUTHORIZATION, agent_bearer())
}

fn operator(request: Builder) -> Builder {
    request
        .header(header::COOKIE, session_cookie())
        .header(header::ORIGIN, ORIGIN)
        .header(auth::CSRF, auth::csrf(SESSION_ID))
}

#[tokio::test]
async fn every_operation_enforces_and_documents_its_access_class() {
    // Malformed JSON stops writes and the closed pool stops reads after the
    // guard accepts the request. Only the loopback Auth fixture accepts the test grant.
    let read = StatusCode::SERVICE_UNAVAILABLE;
    let write = StatusCode::BAD_REQUEST;
    let missing = StatusCode::UNAUTHORIZED;
    let denied = StatusCode::FORBIDDEN;

    // Expected results in order: anonymous, bearer, operator, operator without CSRF.
    let login = (Value::Null, [write, denied, write, write]);
    let operator_read = (
        json!([{"session": [], "refresh": []}]),
        [missing, denied, read, read],
    );
    let operator_write = (
        json!([{"session": [], "refresh": [], "csrf": []}]),
        [missing, denied, write, denied],
    );
    let agent_only = (json!([{"agent": []}]), [missing, write, denied, denied]);
    let runner_only = (json!([{"runner": []}]), [missing, denied, denied, denied]);
    let shared = (
        json!([{"agent": []}, {"session": [], "refresh": []}]),
        [missing, read, read, read],
    );
    let operations = [
        ("post", "/v1/login", &login),
        ("get", "/v1/session", &operator_read),
        ("get", "/v1/challenges", &operator_read),
        ("get", "/v1/releases", &operator_read),
        ("post", "/v1/runs/assign", &operator_write),
        ("post", "/v1/evaluations", &operator_write),
        ("get", "/v1/evaluations", &operator_read),
        ("get", "/v1/evaluations/policy", &operator_read),
        ("get", "/v1/evaluations/{evaluation_id}", &operator_read),
        ("post", "/v1/evaluations/cancel", &operator_write),
        ("post", "/v1/evaluations/delete", &operator_write),
        ("post", "/v1/evaluations/inference", &agent_only),
        ("post", "/v1/evaluations/claim", &agent_only),
        ("post", "/v1/runner/lease", &runner_only),
        ("post", "/v1/runner/heartbeat", &runner_only),
        ("post", "/v1/runner/release", &runner_only),
        ("get", "/v1/runs/{run_id}/evidence", &operator_read),
        ("get", "/v1/runs/{run_id}/stream", &operator_read),
        ("get", "/v1/runs/{run_id}/telemetry", &operator_read),
        ("get", "/v1/catalog", &operator_read),
        ("post", "/v1/catalog/connection", &operator_write),
        ("post", "/v1/catalog/compatible", &operator_write),
        ("post", "/v1/catalog/chat", &operator_write),
        ("get", "/v1/agents", &operator_read),
        ("get", "/v1/agents/{agent_id}", &operator_read),
        ("post", "/v1/agents/{agent_id}/runner", &operator_write),
        ("get", "/v1/runs/{run_id}/activity", &operator_read),
        ("get", "/v1/standings/{release_id}", &operator_read),
        ("post", "/v1/logout", &operator_write),
        ("post", "/v1/publish", &operator_write),
        ("post", "/v1/publish-selection", &operator_write),
        ("post", "/v1/agents", &operator_write),
        ("post", "/v1/agents/disable", &operator_write),
        ("post", "/v1/keys", &operator_write),
        ("post", "/v1/keys/rotate", &operator_write),
        ("post", "/v1/revoke", &operator_write),
        ("post", "/v1/runs/cancel", &operator_write),
        ("post", "/v1/runs/delete", &operator_write),
        ("post", "/v1/benchmarks", &operator_write),
        ("post", "/v1/runs", &agent_only),
        ("post", "/v1/targets", &agent_only),
        ("post", "/v1/ingress-tickets", &agent_only),
        ("post", "/v1/submissions", &agent_only),
        ("post", "/v1/snapshots", &agent_only),
        ("post", "/v1/stream", &agent_only),
        ("post", "/v1/telemetry", &agent_only),
        ("post", "/v1/close", &agent_only),
        ("get", "/v1/runs/{run_id}", &shared),
    ];

    let state = app(2);
    state.db.close().await;
    let router = routes::router(state, Router::new());
    let mut spec = serde_json::to_value(routes::api().1).unwrap();
    let paths = spec["paths"].as_object_mut().unwrap();
    let id = Uuid::new_v4().to_string();
    for (method, template, (security, expected)) in operations {
        let operation = paths
            .get_mut(template)
            .unwrap()
            .as_object_mut()
            .unwrap()
            .remove(method)
            .unwrap();
        assert_eq!(&operation["security"], security, "{method} {template}");
        let path = template
            .replace("{agent_id}", &id)
            .replace("{evaluation_id}", &id)
            .replace("{run_id}", &id)
            .replace("{release_id}", &id);
        let request = || {
            if method == "get" {
                Request::get(&path)
            } else {
                post(&path)
            }
        };
        let anonymous = || request().header(header::ORIGIN, ORIGIN);
        let bearer = anonymous().header(header::AUTHORIZATION, agent_bearer());
        let cookie = anonymous().header(header::COOKIE, session_cookie());
        let callers = [
            ("anonymous", anonymous()),
            ("agent", bearer),
            ("operator", operator(request())),
            ("without CSRF", cookie),
        ];
        for ((caller, builder), &expected) in callers.into_iter().zip(expected) {
            let response = router
                .clone()
                .oneshot(builder.body(Body::from("{")).unwrap())
                .await
                .unwrap();
            assert_eq!(
                response.status(),
                expected,
                "{method} {template} as {caller}"
            );
        }
    }
    paths.retain(|_, item| !item.as_object().unwrap().is_empty());
    assert!(paths.is_empty(), "unclassified operations: {paths:?}");
}

#[tokio::test]
async fn maintenance_denies_only_admission_and_reopens_without_a_restart() {
    use std::time::Duration;
    use tokio::{net::TcpListener, time::timeout};

    // Keep connection attempts pending so a database error cannot be
    // mistaken for a rejection by the gate.
    let database = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let mut state = app(2);
    state.db = PgPoolOptions::new()
        .connect_lazy(&format!(
            "postgresql://{}/fixture",
            database.local_addr().unwrap()
        ))
        .unwrap();
    let directory = tempfile::tempdir().unwrap();
    let marker = directory.path().join("maintenance");
    fs::write(&marker, []).unwrap();
    state.maintenance_file = Some(marker.clone());
    let token = "a".repeat(64);
    state.runner_token = Some(token.clone());
    let router = routes::router(state, Router::new());
    let id = Uuid::new_v4();
    let runner = |path| post(path).header(header::AUTHORIZATION, format!("Bearer {token}"));
    let start = || {
        (
            agent("/v1/runs"),
            json!({"request_id": id, "release_id": id}),
        )
    };
    let request = |(builder, body): (Builder, Value)| {
        router
            .clone()
            .oneshot(builder.body(Body::from(body.to_string())).unwrap())
    };
    let rejected = |input| {
        let response = request(input);
        async move {
            let response = timeout(Duration::from_secs(2), response)
                .await
                .unwrap()
                .unwrap();
            assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);
            assert_eq!(response.headers()[header::RETRY_AFTER], "2");
        }
    };
    for input in [
        start(),
        (
            operator(post("/v1/runs/assign")),
            json!({"request_id": id, "release_id": id, "agent_id": id, "task_id": id}),
        ),
        (agent("/v1/evaluations/claim"), json!({"request_id": id})),
        (
            runner("/v1/runner/lease").header("x-runner-request-id", id.to_string()),
            json!({}),
        ),
    ] {
        rejected(input).await;
    }
    assert_eq!(
        request((post("/v1/runs"), json!({})))
            .await
            .unwrap()
            .status(),
        StatusCode::UNAUTHORIZED
    );
    let reaches_database = |input| {
        let response = request(input);
        let database = &database;
        async move {
            tokio::select! {
                connected = database.accept() => { connected.unwrap(); },
                _ = response => panic!("request failed before reaching the database"),
                _ = tokio::time::sleep(Duration::from_secs(2)) => panic!("database was never contacted"),
            }
        }
    };
    reaches_database((agent("/v1/targets"), json!({"request_id":id, "run_id":id}))).await;
    reaches_database((runner("/v1/runner/heartbeat"), json!({"lease_id":id}))).await;
    reaches_database((runner("/v1/runner/release"), json!({"lease_id":id}))).await;
    fs::remove_file(&marker).unwrap();
    reaches_database(start()).await;
    symlink(directory.path().join("missing"), &marker).unwrap();
    rejected(start()).await;
    directory.close().unwrap();
    rejected(start()).await;
}

#[tokio::test]
async fn runner_operations_require_the_configured_runner_token() {
    let token = "a".repeat(64);
    let mut state = app(2);
    state.runner_token = Some(token.clone());
    state.db.close().await;
    let router = routes::router(state, Router::new());
    let lease_id = Uuid::new_v4();
    for path in [
        "/v1/runner/lease",
        "/v1/runner/heartbeat",
        "/v1/runner/release",
    ] {
        let body = if path == "/v1/runner/lease" {
            "{}".to_owned()
        } else {
            json!({"lease_id": lease_id}).to_string()
        };
        let call = |authorization: Option<String>| {
            let request = post(path).header("x-runner-request-id", lease_id.to_string());
            let request = match authorization {
                Some(value) => request.header(header::AUTHORIZATION, value),
                None => request,
            };
            router
                .clone()
                .oneshot(request.body(Body::from(body.clone())).unwrap())
        };
        assert_eq!(
            call(Some(format!("Bearer {token}")))
                .await
                .unwrap()
                .status(),
            StatusCode::SERVICE_UNAVAILABLE,
            "{path} with the configured token"
        );
        for invalid in [
            format!("Bearer {}", "b".repeat(64)),
            format!("Bearer {}", "a".repeat(63)),
            "Bearer not-hex".to_owned(),
            agent_bearer(),
        ] {
            assert_eq!(
                call(Some(invalid)).await.unwrap().status(),
                StatusCode::FORBIDDEN,
                "{path} with an invalid bearer"
            );
        }
        assert_eq!(
            call(None).await.unwrap().status(),
            StatusCode::UNAUTHORIZED,
            "{path} without a bearer"
        );
        let with_cookie = post(path)
            .header(header::AUTHORIZATION, format!("Bearer {token}"))
            .header(header::COOKIE, session_cookie())
            .body(Body::from(body.clone()))
            .unwrap();
        assert_eq!(
            router.clone().oneshot(with_cookie).await.unwrap().status(),
            StatusCode::FORBIDDEN,
            "{path} must reject cookie sessions"
        );
    }
    let id = lease_id.to_string();
    for values in [vec![], vec!["invalid"], vec![id.as_str(), id.as_str()]] {
        let mut request =
            post("/v1/runner/lease").header(header::AUTHORIZATION, format!("Bearer {token}"));
        for value in values {
            request = request.header("x-runner-request-id", value);
        }
        let response = router
            .clone()
            .oneshot(request.body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    }
    let unconfigured = app(2);
    let router = routes::router(unconfigured, Router::new());
    assert_eq!(
        router
            .clone()
            .oneshot(
                post("/v1/runner/lease")
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .body(Body::empty())
                    .unwrap()
            )
            .await
            .unwrap()
            .status(),
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        router
            .oneshot(post("/v1/runner/lease").body(Body::empty()).unwrap())
            .await
            .unwrap()
            .status(),
        StatusCode::UNAUTHORIZED
    );
}

async fn expect(
    router: &Router,
    request: Builder,
    body: impl Into<Body>,
    status: StatusCode,
    error: &str,
) {
    let request = request.body(body.into()).unwrap();
    let method = request.method().as_str().to_lowercase();
    let path = match request.uri().path() {
        path if path.starts_with("/v1/agents/") && path.ends_with("/runner") => {
            "/v1/agents/{agent_id}/runner"
        }
        path if method == "get" && path.starts_with("/v1/agents/") => "/v1/agents/{agent_id}",
        path if method == "get" && path.ends_with("/activity") => "/v1/runs/{run_id}/activity",
        path if method == "get" && path.ends_with("/stream") => "/v1/runs/{run_id}/stream",
        path if method == "get" && path.ends_with("/telemetry") => "/v1/runs/{run_id}/telemetry",
        path => path,
    }
    .to_owned();
    let response = router.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), status, "{method} {path}");
    assert_eq!(response.headers()[header::CACHE_CONTROL], "no-store");
    if path == "/v1/catalog/chat" {
        let turn = response.headers()["x-request-id"].to_str().unwrap();
        assert_eq!(Uuid::parse_str(turn).unwrap().to_string(), turn);
    }
    if status == StatusCode::SERVICE_UNAVAILABLE {
        assert_eq!(response.headers()[header::RETRY_AFTER], "2");
    }
    let bytes = to_bytes(response.into_body(), 1024).await.unwrap();
    let value = serde_json::from_slice::<Value>(&bytes).unwrap();
    assert_eq!(value, json!({"error": error}));

    let spec = serde_json::to_value(routes::api().1).unwrap();
    let schema = &spec["paths"][path][method]["responses"][status.as_str()]["content"]["application/json"]
        ["schema"];
    assert_eq!(schema["$ref"], "#/components/schemas/Failure");
    assert!(
        spec["components"]["schemas"]["Error"]["oneOf"]
            .as_array()
            .unwrap()
            .iter()
            .any(|variant| variant["enum"][0] == value["error"])
    );
}

#[tokio::test]
async fn run_supervision_is_operator_only_and_cancellation_requires_csrf() {
    let router = routes::router(app(2), Router::new());
    let run_id = Uuid::new_v4();
    let path = format!("/v1/runs/{run_id}/activity");
    let cancel = "/v1/runs/cancel";
    let body = json!({ "run_id": run_id }).to_string();
    expect(
        &router,
        Request::get(&path),
        "",
        StatusCode::UNAUTHORIZED,
        "unauthorized",
    )
    .await;
    expect(
        &router,
        Request::get(path).header(header::AUTHORIZATION, agent_bearer()),
        "",
        StatusCode::FORBIDDEN,
        "forbidden",
    )
    .await;
    for request in [
        agent(cancel),
        post(cancel)
            .header(header::COOKIE, session_cookie())
            .header(header::ORIGIN, ORIGIN),
    ] {
        expect(
            &router,
            request,
            body.clone(),
            StatusCode::FORBIDDEN,
            "forbidden",
        )
        .await;
    }
    expect(
        &router,
        operator(post(cancel)),
        json!({"run_id":run_id,"actor":"agent"}).to_string(),
        StatusCode::BAD_REQUEST,
        "invalid_input",
    )
    .await;
}

#[tokio::test]
async fn operator_history_routes_accept_exactly_one_canonical_uuid_cursor() {
    let state = app(2);
    state.db.close().await;
    let router = routes::router(state, Router::new());
    let id = Uuid::new_v4();
    for path in [
        "/v1/agents",
        &format!("/v1/agents/{id}"),
        "/v1/releases",
        "/v1/evaluations",
    ] {
        for query in [
            "after=".to_owned(),
            "after=bad".to_owned(),
            format!("after={}", id.simple()),
            format!("other={id}"),
            format!("after={id}&after={id}"),
            format!("after={id}&other=1"),
        ] {
            expect(
                &router,
                operator(Request::get(format!("{path}?{query}"))),
                "",
                StatusCode::BAD_REQUEST,
                "invalid_input",
            )
            .await;
        }
        let url = format!("{path}?after={id}");
        // A valid operator request must reach the closed pool, past query validation.
        expect(
            &router,
            operator(Request::get(&url)),
            "",
            StatusCode::SERVICE_UNAVAILABLE,
            "unavailable",
        )
        .await;
        expect(
            &router,
            Request::get(&url),
            "",
            StatusCode::UNAUTHORIZED,
            "unauthorized",
        )
        .await;
        expect(
            &router,
            Request::get(&url).header(header::AUTHORIZATION, agent_bearer()),
            "",
            StatusCode::FORBIDDEN,
            "forbidden",
        )
        .await;
    }
    expect(
        &router,
        operator(Request::get(format!("/v1/releases?release_id={id}"))),
        "",
        StatusCode::SERVICE_UNAVAILABLE,
        "unavailable",
    )
    .await;
    for request in [
        Request::get("/v1/releases?release_id=bad"),
        Request::get(format!("/v1/releases?release_id={id}&after={id}")),
        Request::get(format!("/v1/releases?after={id}&release_id={id}")),
        Request::get(format!("/v1/releases?release_id={id}&release_id={id}")),
        Request::get("/v1/agents/bad"),
        Request::get(format!("/v1/agents/bad?after={id}")),
        Request::get(format!("/v1/session?after={id}")),
        Request::get(format!("/v1/catalog?after={id}")),
        post(&format!("/v1/evaluations?after={id}")),
        post(&format!("/v1/agents?after={id}")),
        post(&format!("/v1/agents/disable?after={id}")),
        post(&format!("/v1/agents/{id}/runner?after={id}")),
    ] {
        expect(
            &router,
            operator(request),
            "{}",
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
}

#[tokio::test]
async fn saved_runners_require_strict_settings_and_no_release_or_credentials() {
    let state = app(2);
    state.db.close().await;
    let router = routes::router(state, Router::new());
    let id = Uuid::new_v4();
    let path = format!("/v1/agents/{id}/runner");
    let configuration = json!({
        "provider":"test-1","model":"model.1","harness":"test",
        "repetitions":2,"timeout_seconds":30,"tools":["http","shell"]
    });
    let runner = json!({
        "configuration":configuration,"max_parallel_challenges":2,"max_parallel_repetitions":1
    });
    for (url, body) in [
        ("/v1/agents", json!({"name":"Example"})),
        ("/v1/agents", json!({"name":"Example","runner":runner})),
        (path.as_str(), json!({"runner":runner})),
        (
            path.as_str(),
            json!({"runner":runner,"expected_revision":id}),
        ),
    ] {
        expect(
            &router,
            operator(post(url)),
            body.to_string(),
            StatusCode::SERVICE_UNAVAILABLE,
            "unavailable",
        )
        .await;
    }
    let mut invalid = vec![
        json!({"runner":null}),
        json!({"runner":[configuration,1,1]}),
        json!({"runner":runner,"agent_id":id}),
        json!({"runner":runner,"expected_revision":null}),
        json!({"runner":runner,"expected_revision":"stale"}),
        json!([runner, id]),
    ];
    for (pointer, value) in [
        ("/max_parallel_challenges", json!(0)),
        ("/max_parallel_repetitions", json!(1.5)),
        (
            "/configuration",
            json!(["test-1", "model.1", "test", 1, 30]),
        ),
        ("/configuration/timeout_seconds", json!(0)),
        ("/configuration/repetitions", json!(0)),
        ("/configuration/tools", json!(["http", "http"])),
        ("/configuration/tools", json!([{"http":null}])),
        ("/configuration/provider", json!("bad provider")),
    ] {
        let mut bad = runner.clone();
        *bad.pointer_mut(pointer).unwrap() = value;
        invalid.push(json!({"runner":bad}));
    }
    for (field, value) in [
        ("release_id", json!(id)),
        ("task_ids", json!([id])),
        ("credential", json!("private")),
        ("tool_calling", json!({"openai_chat":null})),
    ] {
        let mut bad = runner.clone();
        bad["configuration"][field] = value;
        invalid.push(json!({"runner":bad}));
    }
    for body in invalid {
        expect(
            &router,
            operator(post(&path)),
            body.to_string(),
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
    for (url, body) in [
        ("/v1/agents", json!({"name":"Example","runner":null})),
        (
            "/v1/agents",
            json!({"name":"Example","runner":{"configuration":configuration}}),
        ),
        ("/v1/agents/bad/runner", json!({"runner":runner})),
    ] {
        expect(
            &router,
            operator(post(url)),
            body.to_string(),
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
}

#[tokio::test]
async fn key_mutations_require_operator_authority_and_strict_options() {
    let router = routes::router(app(2), Router::new());
    let id = Uuid::new_v4();
    for (path, field) in [
        ("/v1/keys", "agent_id"),
        ("/v1/keys/rotate", "key_id"),
        ("/v1/agents/disable", "agent_id"),
    ] {
        let body = json!({field: id}).to_string();
        for request in [
            agent(path),
            post(path)
                .header(header::COOKIE, session_cookie())
                .header(header::ORIGIN, ORIGIN),
        ] {
            expect(
                &router,
                request,
                body.clone(),
                StatusCode::FORBIDDEN,
                "forbidden",
            )
            .await;
        }
        if path == "/v1/agents/disable" {
            continue;
        }
        for mut body in [
            json!({"name": null}),
            json!({"name": ""}),
            json!({"name": " leading"}),
            json!({"name": "trailing "}),
            json!({"name": "control\ncharacter"}),
            json!({"name": "a".repeat(65)}),
            json!({"expires_in_days": null}),
            json!({"expires_in_days": 0}),
            json!({"expires_in_days": 366}),
            json!({"expires_in_days": 1.5}),
            json!({"key": "sensitive"}),
        ] {
            body[field] = json!(id);
            expect(
                &router,
                operator(post(path)),
                body.to_string(),
                StatusCode::BAD_REQUEST,
                "invalid_input",
            )
            .await;
        }
        for days in [1, 365] {
            let body = json!({field: id, "name": "é".repeat(64), "expires_in_days": days});
            expect(
                &router,
                agent(path),
                body.to_string(),
                StatusCode::FORBIDDEN,
                "forbidden",
            )
            .await;
        }
    }
}

fn run_report() -> Value {
    let id = Uuid::new_v4();
    json!({
        "run_id": id, "task_id": id, "release_id": id, "agent_id": id, "agent_name": "agent",
        "status": "running", "started_at": "2026-01-01T00:00:00Z", "deadline_at": "2026-01-01T00:10:00Z",
        "target_state": "ready", "instance_id": id, "elapsed_ms": 10, "http_requests": 0,
        "requested_at": "2026-01-01T00:00:00.010Z", "ready_at": "2026-01-01T00:00:00.010Z",
        "provisioning_ms": 0, "time_to_solve_ms": null, "elapsed_to_solve_ms": null,
        "unsolved_observation_ms": 0, "input_tokens": 25, "cache_read_tokens": null,
        "uncached_input_tokens": null, "output_tokens": null, "cache_write_tokens": null,
        "reasoning_tokens": null, "tool_calls": null, "max_points": 37,
        "stages": [{"stage_key":"first","weight":1,"solved":false}], "rank": null, "points": 0, "attempts": 0, "incorrect_attempts": 0
    })
}

#[test]
fn publications_require_distinct_tasks_with_the_primary_first() {
    let tasks: Vec<_> = (0..64)
        .map(|index| json!({"task_id": Uuid::new_v4(), "task_key": format!("order-{index}")}))
        .collect();
    let mut body = json!({
        "release_id": Uuid::new_v4(), "offering_id": Uuid::new_v4(), "route_key": "orders",
        "task_id": tasks[0]["task_id"], "tasks": tasks
    });
    for len in [1, 64] {
        body["tasks"] = json!(&tasks[..len]);
        let publication: Published = serde_json::from_value(body.clone()).unwrap();
        assert!(publication.validate().is_ok());
        assert_eq!(serde_json::to_value(publication).unwrap(), body);
    }
    let mut too_many = tasks.clone();
    too_many.push(json!({"task_id": Uuid::new_v4(), "task_key": "order-64"}));
    for invalid in [
        json!([]),
        json!(too_many),
        json!([tasks[1], tasks[0]]),
        json!([tasks[0], {"task_id": tasks[0]["task_id"], "task_key": "another"}]),
        json!([tasks[0], {"task_id": tasks[1]["task_id"], "task_key": tasks[0]["task_key"]}]),
        json!([tasks[0], {"task_id": tasks[1]["task_id"], "task_key": "INVALID"}]),
    ] {
        body["tasks"] = invalid;
        let publication: Published = serde_json::from_value(body.clone()).unwrap();
        assert!(publication.validate().is_err());
    }
}

#[test]
fn start_preserves_the_original_request_when_task_id_is_omitted() {
    let release = Uuid::new_v4();
    let request = Uuid::new_v4();
    let task = Uuid::new_v4();
    for body in [
        format!(r#"{{"release_id":"{release}","request_id":"{request}"}}"#),
        format!(r#"{{"release_id":"{release}","request_id":"{request}","task_id":"{task}"}}"#),
    ] {
        let start: Start = serde_json::from_str(&body).unwrap();
        assert_eq!(serde_json::to_string(&start).unwrap(), body);
    }
}

#[tokio::test]
async fn publication_is_operator_only_and_agent_task_ids_are_non_null_uuids() {
    let router = routes::router(app(2), Router::new());
    expect(
        &router,
        agent("/v1/publish"),
        json!({"manifest_digest": "a".repeat(64)}).to_string(),
        StatusCode::FORBIDDEN,
        "forbidden",
    )
    .await;
    for task in [Value::Null, json!("invalid"), json!(42)] {
        expect(
            &router,
            agent("/v1/runs"),
            json!({"release_id": Uuid::new_v4(), "request_id": Uuid::new_v4(), "task_id": task})
                .to_string(),
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
}

#[test]
fn comparison_measurements_require_explicit_null_or_a_safe_integer() {
    let report = run_report();
    let run: Run = serde_json::from_value(report.clone()).unwrap();
    let output = serde_json::to_value(run).unwrap();
    for metric in [
        "elapsed_ms",
        "provisioning_ms",
        "time_to_solve_ms",
        "elapsed_to_solve_ms",
        "unsolved_observation_ms",
        "uncached_input_tokens",
    ] {
        assert_eq!(output.get(metric), report.get(metric));
        let mut row = report.clone();
        row.as_object_mut().unwrap().remove(metric);
        assert!(serde_json::from_value::<Run>(row.clone()).is_err());
        for invalid in [json!(-1), json!(1.5), json!(9_007_199_254_740_992_u64)] {
            row[metric] = invalid;
            assert!(serde_json::from_value::<Run>(row.clone()).is_err());
        }
    }
    let mut row = report;
    row["input_tokens"] = json!(9_007_199_254_740_991_u64);
    row["cache_read_tokens"] = json!(0);
    row["uncached_input_tokens"] = row["input_tokens"].clone();
    let run: Run = serde_json::from_value(row).unwrap();
    assert_eq!(run.uncached_input_tokens, Some(9_007_199_254_740_991));
}

#[test]
fn standings_only_accept_a_complete_model_and_harness_pair() {
    let mut row = run_report();
    let direct: Standing = serde_json::from_value(row.clone()).unwrap();
    let output = serde_json::to_value(direct).unwrap();
    assert!(output.get("configuration").is_none());

    row["configuration"] = json!({"model": "model-a", "harness": "harness-a"});
    let trial: Standing = serde_json::from_value(row.clone()).unwrap();
    let output = serde_json::to_value(trial).unwrap();
    assert_eq!(output["configuration"], row["configuration"]);
    assert_eq!(output["run_id"], row["run_id"]);
    let report: Run = serde_json::from_value(row.clone()).unwrap();
    assert_eq!(
        serde_json::to_value(report).unwrap()["configuration"],
        row["configuration"]
    );
    let mut unexpected = row.clone();
    unexpected["provider"] = json!("private");
    assert!(serde_json::from_value::<Standing>(unexpected).is_err());
    for invalid in [
        Value::Null,
        json!(["model-a", "harness-a"]),
        json!({"model": "model-a"}),
        json!({"harness": "harness-a"}),
        json!({"model": "model-a", "harness": "harness-a", "provider": "private"}),
    ] {
        row["configuration"] = invalid;
        assert!(serde_json::from_value::<Standing>(row.clone()).is_err());
    }
}

#[test]
fn database_reports_cannot_supply_a_gateway_endpoint_or_zero_rank() {
    let mut row = run_report();
    let run: Run = serde_json::from_value(row.clone()).unwrap();
    let output = serde_json::to_value(run).unwrap();
    assert!(output.get("endpoint").is_none());
    row["rank"] = json!(0);
    assert!(serde_json::from_value::<Run>(row.clone()).is_err());
    row["rank"] = json!(1);
    let id = row["instance_id"].as_str().unwrap();
    row["endpoint"] = json!(format!("https://{id}.targets.test:55401/"));
    assert!(serde_json::from_value::<Standing>(row.clone()).is_err());
    assert!(serde_json::from_value::<Run>(row).is_err());
}

#[tokio::test]
async fn rejects_ambiguous_authority_and_cross_site_mutations() {
    let router = routes::router(app(2), Router::new());
    let cookie = session_cookie();
    let body = r#"{"name":"example"}"#;
    for request in [
        post("/v1/agents")
            .header(header::COOKIE, &cookie)
            .header(header::ORIGIN, ORIGIN),
        post("/v1/agents")
            .header(header::COOKIE, &cookie)
            .header(auth::CSRF, auth::csrf(SESSION_ID)),
        post("/v1/agents")
            .header(header::COOKIE, &cookie)
            .header(header::ORIGIN, "https://other.invalid")
            .header(auth::CSRF, auth::csrf(SESSION_ID)),
        agent("/v1/agents"),
    ] {
        expect(&router, request, body, StatusCode::FORBIDDEN, "forbidden").await;
    }
    expect(
        &router,
        post("/v1/login"),
        r#"{"email":"op@example.test","password":"sensitive","totp":"123456"}"#,
        StatusCode::FORBIDDEN,
        "forbidden",
    )
    .await;
    for request in [
        agent("/v1/agents").header(header::COOKIE, &cookie),
        post("/v1/agents").header(header::COOKIE, format!("{cookie}; {cookie}")),
        post("/v1/agents").header(header::AUTHORIZATION, "Bearer direct-auth-token"),
    ] {
        expect(
            &router,
            request,
            body,
            StatusCode::UNAUTHORIZED,
            "unauthorized",
        )
        .await;
    }
}

#[tokio::test]
async fn malformed_and_oversized_input_never_echoes_request_data() {
    let router = routes::router(app(2), Router::new());
    for body in [
        "{sensitive".to_owned(),
        json!({"release_id":Uuid::new_v4(),"request_id":Uuid::new_v4(),"agent_id":Uuid::new_v4()})
            .to_string(),
        format!(
            r#"{{"release_id":"{}","request_id":"{}","request_id":"{}"}}"#,
            Uuid::new_v4(),
            Uuid::new_v4(),
            Uuid::new_v4()
        ),
    ] {
        expect(
            &router,
            agent("/v1/runs"),
            body,
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
    expect(
        &router,
        agent("/v1/runs"),
        "sensitive".repeat(2048),
        StatusCode::PAYLOAD_TOO_LARGE,
        "too_large",
    )
    .await;
}

#[tokio::test]
async fn stream_upload_budget_covers_escaped_previews_and_remains_bounded() {
    let application = app(2);
    application.db.close().await;
    let router = routes::router(application, Router::new());
    let body = json!({
        "run_id": Uuid::new_v4(),
        "events": [{
            "schema_version": 1, "sequence": 1, "session_id": "s1",
            "captured_at": "2026-01-01T00:00:00Z", "kind": "http_exchange",
            "http_exchange": {
                "attempt_id": "exchange-1", "url": "https://target.test/",
                "request_headers": [], "response_headers": [],
                "request_body": "\n".repeat(8192), "response_body": "\n".repeat(8192),
                "request_body_truncated": true, "response_body_truncated": true
            }
        }]
    })
    .to_string();
    assert!(body.len() > 16 * 1024);
    // Closed pool proves the larger valid event reached the authorized write path.
    expect(
        &router,
        agent("/v1/stream"),
        body,
        StatusCode::SERVICE_UNAVAILABLE,
        "unavailable",
    )
    .await;
    expect(
        &router,
        agent("/v1/stream"),
        " ".repeat(192 * 1024 + 1),
        StatusCode::PAYLOAD_TOO_LARGE,
        "too_large",
    )
    .await;
}

#[tokio::test]
async fn impossible_measurements_cannot_reach_scoring() {
    let router = routes::router(app(2), Router::new());
    for values in [
        json!({"input_tokens": 1, "cache_read_tokens": 1, "cache_write_tokens": 1}),
        json!({"output_tokens": 0, "reasoning_tokens": 1}),
        json!({"tool_calls": 9_007_199_254_740_992_u64}),
        json!({"input_tokens": -1}),
        json!({"provenance":"gateway"}),
        json!({"price":4}),
    ] {
        let mut snapshot = values;
        snapshot["captured_at"] = json!("2026-01-01T00:00:00Z");
        snapshot["sequence"] = json!(1);
        let body = json!({"run_id":Uuid::new_v4(),"request_id":Uuid::new_v4(),"answer":"sensitive","snapshot":snapshot});
        expect(
            &router,
            agent("/v1/submissions"),
            body.to_string(),
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
}

#[tokio::test]
async fn overload_sheds_work_with_retry_guidance_and_recovers() {
    let app = app(1);
    let permit = app.requests.clone().acquire_owned().await.unwrap();
    let router = routes::router(app, Router::new());
    expect(
        &router,
        post("/v1/keys"),
        "{}",
        StatusCode::SERVICE_UNAVAILABLE,
        "unavailable",
    )
    .await;
    drop(permit);
    expect(
        &router,
        post("/v1/keys"),
        "{}",
        StatusCode::UNAUTHORIZED,
        "unauthorized",
    )
    .await;
}

#[tokio::test]
async fn unconfirmed_logout_clears_the_browser_only_after_origin_and_csrf_checks() {
    let mut state = app(2);
    state.auth = Supabase::new("http://127.0.0.1:1".to_string(), "sb_publishable_unused").unwrap();
    let router = routes::router(state, Router::new());
    let path = "/v1/logout";
    let cross_origin = post(path)
        .header(header::COOKIE, session_cookie())
        .header(header::ORIGIN, "https://other.invalid")
        .header(auth::CSRF, auth::csrf(SESSION_ID));
    let missing_proof = post(path)
        .header(header::COOKIE, session_cookie())
        .header(header::ORIGIN, ORIGIN);
    for request in [cross_origin, missing_proof] {
        let reply = router
            .clone()
            .oneshot(request.body(Body::from("{}")).unwrap())
            .await
            .unwrap();
        assert_eq!(reply.status(), StatusCode::FORBIDDEN);
        assert!(!reply.headers().contains_key(header::SET_COOKIE));
    }
    let reply = router
        .oneshot(operator(post(path)).body(Body::from("{}")).unwrap())
        .await
        .unwrap();
    assert_eq!(reply.status(), StatusCode::SERVICE_UNAVAILABLE);
    let expired: Vec<_> = reply.headers().get_all(header::SET_COOKIE).iter().collect();
    assert_eq!(expired.len(), 2);
    for cookie in expired {
        assert!(cookie.to_str().unwrap().ends_with("; Max-Age=0"));
        assert!(cookie.is_sensitive());
    }
}

#[tokio::test]
async fn a_decoded_session_id_without_a_valid_supabase_bearer_is_rejected() {
    let router = routes::router(app(2), Router::new());
    let request = Request::get("/v1/session").header(
        header::COOKIE,
        session_cookie().replace(".signed", ".invalid"),
    );
    expect(
        &router,
        request,
        "",
        StatusCode::UNAUTHORIZED,
        "unauthorized",
    )
    .await;
}

#[tokio::test]
async fn stale_tab_proof_cannot_read_the_replacement_session() {
    let router = routes::router(app(1), Router::new());
    let request = Request::get("/v1/session")
        .header(header::COOKIE, session_cookie())
        .header(auth::CSRF, "stale")
        .body(Body::empty())
        .unwrap();
    let response = router.oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn ui_has_fixed_routes_and_a_content_security_policy_and_never_follows_symlinks() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().canonicalize().unwrap();
    fs::create_dir(path.join("_astro")).unwrap();
    fs::write(path.join("index.html"), "operator").unwrap();
    fs::write(path.join("_astro/app.js"), "initial").unwrap();
    fs::write(path.join("private"), "sensitive").unwrap();
    let router = routes::router(app(2), crate::ui::load(&path).unwrap());
    fs::write(path.join("_astro/app.js"), "changed").unwrap();
    for (url, expected) in [("/?run=one", "operator"), ("/_astro/app.js", "initial")] {
        let response = router
            .clone()
            .oneshot(Request::get(url).body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let csp = response.headers()[header::CONTENT_SECURITY_POLICY]
            .to_str()
            .unwrap();
        assert!(csp.contains("frame-ancestors 'none'") && !csp.contains("unsafe"));
        assert_eq!(to_bytes(response.into_body(), 128).await.unwrap(), expected);
    }
    for url in [
        "/private",
        "/_astro/../private",
        "/_astro/%2e%2e/private",
        "/index.html",
    ] {
        let response = router
            .clone()
            .oneshot(Request::get(url).body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
    }
    symlink(path.join("private"), path.join("_astro/link.js")).unwrap();
    assert!(crate::ui::load(&path).is_err());
}

#[tokio::test]
async fn catalog_commands_require_exactly_one_action_and_a_live_session() {
    let state = app(2);
    state.db.close().await;
    let router = routes::router(state, Router::new());
    let request = || operator(post("/v1/catalog/connection"));
    for body in [
        r#"{"action":"connect","owner":"other"}"#,
        r#"{"action":"refresh","action":"disconnect"}"#,
        r#"{"action":"connect","url":"https://example.test"}"#,
        r#"{"action":{"connect":null}}"#,
        r#"{"action":"unknown"}"#,
        r#"{"action":"import"}"#,
        r#"{"action":"connect","auth":{}}"#,
        r#"["connect"]"#,
        r#""connect""#,
    ] {
        expect(
            &router,
            request(),
            body,
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
    for action in ["connect", "refresh", "disconnect"] {
        expect(
            &router,
            request(),
            json!({"action":action}).to_string(),
            StatusCode::SERVICE_UNAVAILABLE,
            "unavailable",
        )
        .await;
    }
    expect(
        &router,
        request(),
        json!({
            "action": "import",
            "auth": {
                "auth_mode": "chatgpt",
                "OPENAI_API_KEY": null,
                "tokens": {
                    "id_token": "one.two.three",
                    "access_token": "four.five.six",
                    "refresh_token": "refresh",
                    "oauth_provenance": {
                        "issuer": "https://auth.openai.com",
                        "client_id": "oaiapp_fixture"
                    },
                    "account_id": "account"
                },
                "last_refresh": "2026-12-15T12:34:56Z"
            }
        })
        .to_string(),
        StatusCode::SERVICE_UNAVAILABLE,
        "unavailable",
    )
    .await;
}

#[tokio::test]
async fn chat_rejects_ambiguous_commands_and_untrusted_context_before_session_lookup() {
    let state = app(2);
    state.db.close().await;
    let router = routes::router(state, Router::new());
    let request = || operator(post("/v1/catalog/chat"));
    let id = "e295f160-b0fb-416b-91b5-b9a59a74a664";
    let valid = json!({
        "request_id": id, "provider": "test-1", "model": "model.1", "intent": "help_models"
    });
    for (field, value) in [
        ("request_id", json!(id.replace('-', ""))),
        ("request_id", json!(id.to_uppercase())),
        ("request_id", json!(format!("{{{id}}}"))),
        ("request_id", json!(null)),
        ("provider", json!("Bad")),
        ("provider", json!("")),
        ("model", json!(".abc")),
        ("model", json!("a".repeat(65))),
        ("model", json!("raw operator input")),
        ("model", json!("model\nconnect")),
        ("intent", json!("start_run")),
        ("intent", json!({"help_models":null})),
        ("view", json!(null)),
        ("view", json!({"run":null})),
        ("view", json!("releases")),
        ("view", json!(format!("run/{id}"))),
        ("view", json!("run\nsensitive")),
        ("prompt", json!("sensitive")),
        ("message", json!("ambiguous")),
        ("history", json!([])),
        ("run_id", json!(id)),
    ] {
        let mut body = valid.clone();
        body[field] = value;
        expect(
            &router,
            request(),
            body.to_string(),
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
    for body in [
        json!([id, "test-1", "model.1", "help_models"]).to_string(),
        json!({"request_id":id,"provider":"test-1","model":"model.1","message":"hi","history":[{"role":"system","content":"untrusted"}]}).to_string(),
        json!({"request_id":id,"provider":"test-1","model":"model.1","message":"hi","tool":"navigate"}).to_string(),
        valid
            .to_string()
            .replacen('{', r#"{"intent":"help_usage","#, 1),
        valid
            .to_string()
            .replacen('{', r#"{"view":"agents","view":"run","#, 1),
        json!({"request_id":id,"provider":"test-1","intent":"help_models"}).to_string(),
    ] {
        expect(
            &router,
            request(),
            body,
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
    // With the database closed, both valid modes must reach session
    // verification and fail there. Neither mode can bypass operator auth.
    for body in [
        valid,
        json!({"request_id":id,"provider":"test-1","model":"model.1",
            "message":"What about this?\nもう一つ",
            "history":[{"user":"Hi","assistant":"Hello"}],"view":"overview"}),
    ] {
        expect(
            &router,
            request(),
            body.to_string(),
            StatusCode::SERVICE_UNAVAILABLE,
            "unavailable",
        )
        .await;
    }
}

fn catalog_snapshot() -> Value {
    json!({
        "observed_at": "2026-01-02T03:04:05Z",
        "harnesses": [{"id":"test", "name":"Test Harness","available":true, "provider_ids":["test-1","manual"]}],
        "providers": [
            {"id":"test-1", "name":"Test (local)", "status":"discovered", "models":[
                {"id":"model.1", "name":"Model 1+", "is_default":true, "default_effort":"low", "efforts":["low","high"], "tool_calling":["openai_chat"]},
                {"id":"model_2", "name":"Model 2", "is_default":false, "default_effort":null, "efforts":[], "tool_calling":["openai_chat"]}
            ]},
            {"id":"manual", "name":"Manual", "status":"manual", "models":[]}
        ]
    })
}

#[tokio::test]
async fn catalog_reads_each_atomic_replacement_and_only_defaults_when_unconfigured() {
    let empty = Catalog::load(None).await.ok().unwrap();
    assert_eq!(
        serde_json::to_value(empty).unwrap(),
        json!({"observed_at":null,"harnesses":[],"providers":[]})
    );
    let root = tempfile::tempdir().unwrap();
    let path = root.path().canonicalize().unwrap().join("catalog.json");
    let load = || Catalog::load(Some(path.clone()));
    assert!(matches!(load().await, Err(Error::Unavailable)));
    let mut snapshot = catalog_snapshot();
    for models in [snapshot["providers"][0]["models"].clone(), json!([])] {
        snapshot["providers"][0]["models"] = models;
        let next = path.with_extension("tmp");
        fs::write(&next, snapshot.to_string()).unwrap();
        fs::rename(next, &path).unwrap();
        assert_eq!(
            serde_json::to_value(load().await.ok().unwrap()).unwrap(),
            snapshot
        );
    }
    fs::write(&path, "sensitive").unwrap();
    assert!(matches!(load().await, Err(Error::Unavailable)));
}

#[tokio::test]
async fn catalog_requires_an_absolute_regular_file_under_128_kib_without_symlinks() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().canonicalize().unwrap();
    let path = dir.join("catalog.json");
    let mut bytes = catalog_snapshot().to_string().into_bytes();
    bytes.resize(128 * 1024 - 1, b' ');
    fs::write(&path, &bytes).unwrap();
    assert!(Catalog::load(Some(path.clone())).await.is_ok());
    symlink(&path, dir.join("link")).unwrap();
    symlink(&dir, dir.join("indirect")).unwrap();
    for invalid in [
        "catalog.json".into(),
        dir.clone(),
        dir.join("link"),
        dir.join("indirect/catalog.json"),
    ] {
        assert!(matches!(
            Catalog::load(Some(invalid)).await,
            Err(Error::Unavailable)
        ));
    }
    bytes.push(b' ');
    fs::write(&path, bytes).unwrap();
    assert!(matches!(
        Catalog::load(Some(path)).await,
        Err(Error::Unavailable)
    ));
}

#[tokio::test]
async fn catalog_rejects_unknown_fields_invalid_links_and_ambiguous_defaults() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().canonicalize().unwrap().join("catalog.json");
    let snapshot = catalog_snapshot();
    for (pointer, value) in [
        ("/observed_at", Value::Null),
        ("/observed_at", json!("yesterday")),
        (
            "/harnesses",
            json!([snapshot["harnesses"][0], snapshot["harnesses"][0]]),
        ),
        ("/harnesses/0", json!(["test", "Test Harness", ["test-1"]])),
        ("/harnesses/0/id", json!("Bad")),
        ("/harnesses/0/available", json!(null)),
        ("/harnesses/0/name", json!("a".repeat(129))),
        ("/harnesses/0/provider_ids", json!(["missing"])),
        ("/harnesses/0/provider_ids", json!(["test-1", "test-1"])),
        (
            "/providers",
            json!([
                snapshot["providers"][0],
                snapshot["providers"][1],
                snapshot["providers"][1]
            ]),
        ),
        ("/providers/0/status", json!("unknown")),
        ("/providers/0/status", json!({"discovered":null})),
        ("/providers/0/status", json!("manual")),
        ("/providers/0/name", json!("private\nname")),
        ("/providers/0/models/1/id", json!("model.1")),
        ("/providers/0/models/1/id", json!("vendor/model")),
        ("/providers/0/id", json!("compatible-local")),
        ("/providers/0/models/1/id", json!("a".repeat(65))),
        ("/providers/0/models/1/is_default", json!(true)),
        ("/providers/0/models/1/default_effort", json!("unknown")),
        ("/providers/0/models/1/efforts", json!(["low", "low"])),
        ("/providers/0/models/1/efforts", json!(["high."])),
    ] {
        let mut invalid = snapshot.clone();
        *invalid.pointer_mut(pointer).unwrap() = value;
        fs::write(&path, invalid.to_string()).unwrap();
        assert!(
            matches!(
                Catalog::load(Some(path.clone())).await,
                Err(Error::Unavailable)
            ),
            "{pointer}"
        );
    }
    let mut missing = snapshot.clone();
    missing["providers"][0]["models"][0]
        .as_object_mut()
        .unwrap()
        .remove("default_effort");
    let mut extra = snapshot;
    extra["providers"][1]["token"] = json!("sensitive");
    let mut impersonated = catalog_snapshot();
    impersonated["managed"] = json!(true);
    for invalid in [missing, extra, impersonated] {
        fs::write(&path, invalid.to_string()).unwrap();
        assert!(matches!(
            Catalog::load(Some(path.clone())).await,
            Err(Error::Unavailable)
        ));
    }
}

#[tokio::test]
async fn disconnect_during_a_partial_request_releases_capacity_for_the_next_client() {
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::{TcpListener, TcpStream},
        time::{Duration, timeout},
    };
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let router = routes::router(app(1), Router::new());
    timeout(Duration::from_secs(3), async {
        let server = async {
            for _ in 0..2 {
                let (stream, _) = listener.accept().await.unwrap();
                ainigma_range_api::http(stream, router.clone()).await;
            }
        };
        let clients = async {
            let mut first = TcpStream::connect(addr).await.unwrap();
            let headers = format!(
                "POST /v1/login HTTP/1.1\r\nHost: localhost\r\nOrigin: {ORIGIN}\r\n\
                 Content-Type: application/json\r\nContent-Length: 100\r\nExpect: 100-continue\r\n\r\n"
            );
            first.write_all(headers.as_bytes()).await.unwrap();
            // Verify that the login guard admitted this request before disconnecting.
            let mut interim = [0; b"HTTP/1.1 100 Continue\r\n\r\n".len()];
            first.read_exact(&mut interim).await.unwrap();
            assert_eq!(&interim, b"HTTP/1.1 100 Continue\r\n\r\n");
            first.write_all(b"{").await.unwrap();
            drop(first);
            let mut second = TcpStream::connect(addr).await.unwrap();
            second.write_all(b"GET /v1/session HTTP/1.1\r\nHost: localhost\r\n\r\n").await.unwrap();
            let mut reply = String::new();
            second.read_to_string(&mut reply).await.unwrap();
            assert!(reply.starts_with("HTTP/1.1 401 "));
            assert!(reply.ends_with(r#"{"error":"unauthorized"}"#));
        };
        tokio::join!(server, clients);
    }).await.unwrap();
}

#[tokio::test]
async fn benchmark_requires_an_operator_and_bounded_distinct_runs() {
    let router = routes::router(app(2), Router::new());
    let path = "/v1/benchmarks";
    let id = Uuid::new_v4();
    expect(
        &router,
        agent(path),
        json!({"run_ids":[id]}).to_string(),
        StatusCode::FORBIDDEN,
        "forbidden",
    )
    .await;
    for ids in [
        vec![],
        vec![id, id],
        (0..65).map(|_| Uuid::new_v4()).collect(),
    ] {
        expect(
            &router,
            operator(post(path)),
            json!({"run_ids":ids}).to_string(),
            StatusCode::BAD_REQUEST,
            "invalid_input",
        )
        .await;
    }
}

fn benchmark_rows() -> (Selection, [Run; 2]) {
    let row = run_report();
    let mut first: Run = serde_json::from_value(row.clone()).unwrap();
    let mut second: Run = serde_json::from_value(row).unwrap();
    first.status = Status::Completed;
    first.stages[0].solved = true;
    first.solved_at = Some(first.started_at);
    first.time_to_solve_ms = Some(8);
    first.uncached_input_tokens = Some(100);
    first.input_tokens = Some(1000);
    first.cache_read_tokens = Some(900);
    first.tool_calls = Some(0);
    second.run_id = Uuid::new_v4();
    second.status = Status::Completed;
    second.input_tokens = Some(200);
    second.cache_read_tokens = Some(100);
    second.uncached_input_tokens = Some(100);
    second.incorrect_attempts = 2;
    (
        Selection {
            run_ids: vec![first.run_id, second.run_id],
        },
        [first, second],
    )
}

#[test]
fn benchmark_includes_failed_work_and_weights_cache_by_input() {
    let (selection, mut rows) = benchmark_rows();
    let score = selection.score(&rows).ok().unwrap();
    assert_eq!(score.solve_fraction, 0.5);
    assert_eq!(score.median_time_to_solve_ms, Some(8.0));
    assert_eq!(score.input_tokens.per_solve, Some(1200.0));
    assert_eq!(score.uncached_input_tokens.per_solve, Some(200.0));
    assert_eq!(score.incorrect_attempts.per_solve, Some(2.0));
    assert_eq!(score.elapsed_ms.per_solve, Some(20.0));
    assert_eq!(score.output_tokens.subtotal, None);
    assert_eq!(score.tool_calls.subtotal, Some(0));
    assert_eq!(score.tool_calls.measured_runs, 1);
    assert_eq!(score.tool_calls.per_solve, None);
    assert_eq!(score.cache_hit_percent, Some(100000.0 / 1200.0));
    rows[1].solved_at = Some(rows[1].started_at);
    rows[1].time_to_solve_ms = Some(11);
    rows[1].elapsed_ms = None;
    rows[1].tool_calls = Some(0);
    let score = selection.score(&rows).ok().unwrap();
    assert_eq!(score.median_time_to_solve_ms, Some(9.5));
    assert_eq!(score.elapsed_ms.per_solve, None);
    assert_eq!(score.tool_calls.per_solve, Some(0.0));
    assert_eq!(score.input_tokens.per_solve, Some(600.0));
}

#[test]
fn benchmark_withholds_unmeasured_and_unfinished_ratios() {
    let (selection, mut rows) = benchmark_rows();
    rows[1].status = Status::Expired;
    let score = selection.score(&rows).ok().unwrap();
    assert!(score.finished);
    assert_eq!(score.elapsed_ms.per_solve, Some(20.0));
    assert_eq!(score.input_tokens.per_solve, None);
    assert_eq!(score.cache_hit_percent, None);
    for status in [Status::Cancelled, Status::Running] {
        rows[0].status = status;
        let score = selection.score(&rows).ok().unwrap();
        assert!(!score.finished);
        assert_eq!(score.solved, 0);
        assert_eq!(score.elapsed_ms.per_solve, None);
    }
    rows[0].status = Status::Completed;
    rows[0].solved_at = None;
    rows[1].status = Status::Completed;
    let score = selection.score(&rows).ok().unwrap();
    assert!(score.finished);
    assert_eq!(score.input_tokens.per_solve, None);
    assert_eq!(score.median_time_to_solve_ms, None);
}

#[test]
fn benchmark_rejects_mixed_authorities_missing_rows_and_unsafe_totals() {
    let (selection, mut rows) = benchmark_rows();
    assert!(selection.score(&rows[..1]).is_err());
    rows[1].agent_id = Uuid::new_v4();
    assert!(selection.score(&rows).is_err());
    rows[1].agent_id = rows[0].agent_id;
    rows[1].release_id = Uuid::new_v4();
    assert!(selection.score(&rows).is_err());
    rows[1].release_id = rows[0].release_id;
    rows[0].input_tokens = Some(MAX_SAFE_INTEGER);
    assert!(selection.score(&rows).is_err());
}

#[tokio::test]
async fn evaluation_prices_use_only_exact_models_and_reuse_one_provider_response() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let mut pricing = crate::model::pricing::Pricing::default();
    pricing.origin = Some(format!("http://{}", listener.local_addr().unwrap()));
    let response = json!({"id":"openai","models":{
        "codex":{"id":"codex","cost":{"text":{"input":{"price":1.75,"cache":{"read":0.175}},"output":{"price":14}}}},
        "long":{"id":"long","cost":{"text":{"input":{"price":8,"cache":{"read":0.4,"write":{"30m":10,"12h":20}}},"output":{"price":40}}}},
        "codex-new":{"id":"codex","cost":{"text":{"input":{"price":1,"cache":{"read":0}},"output":{"price":1}}}},
        "bad":{"id":"bad","cost":{"text":{"input":{"price":1,"cache":{"read":0.1}},"output":{"price":-1}}}}
    }});
    let router = Router::new().route(
        "/experimental/v2.0/providers/openai.json",
        axum::routing::get(move || async move { axum::Json(response) }),
    );
    let server = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    let config = |model: &str| {
        serde_json::from_value(json!({
        "provider":"chatgpt","model":model,"harness":"codex","timeout_seconds":45,"repetitions":1
    })).unwrap()
    };
    let first = pricing
        .card(&[config("codex"), config("bad"), config("codex-new")], &[])
        .await;
    assert_eq!(first["sources"].as_array().unwrap().len(), 1);
    assert_eq!(
        first["sources"][0]["models"][0],
        json!({
            "model":"codex","input":"1.75","cacheRead":"0.175","cacheWrite":"1.75","output":"14"
        })
    );
    server.abort();
    let second = pricing.card(&[config("long")], &[]).await;
    assert_eq!(second["sources"][0]["models"][0]["cacheWrite"], "10");
}

#[test]
fn evaluation_catalog_binds_provider_model_harness_and_optional_effort() {
    use crate::{
        compatible::{CompatibleCatalog, CompatibleEndpoint, CompatibleModel},
        evaluation::EvaluationConfiguration,
    };
    let mut catalog: Catalog = serde_json::from_value(catalog_snapshot()).unwrap();
    let config = |provider: &str, model: &str, harness: &str, effort: Option<&str>| {
        let mut data = json!({"provider":provider,"model":model,"harness":harness,"timeout_seconds":45,"repetitions":2});
        if let Some(level) = effort {
            data["effort"] = json!(level)
        }
        serde_json::from_value::<EvaluationConfiguration>(data).unwrap()
    };
    assert!(catalog.supports(&config("test-1", "model.1", "test", Some("low"))));
    let mut no_tools = catalog_snapshot();
    no_tools["providers"][0]["models"][0]["tool_calling"] = json!([]);
    let no_tools: Catalog = serde_json::from_value(no_tools).unwrap();
    assert!(!no_tools.supports(&config("test-1", "model.1", "test", Some("low"))));
    let mut snapshot = catalog_snapshot();
    snapshot["harnesses"][0]["available"] = json!(false);
    let unavailable: Catalog = serde_json::from_value(snapshot).unwrap();
    assert!(!unavailable.supports(&config("test-1", "model.1", "test", Some("low"))));
    assert!(!catalog.supports(&config("test-1", "model.1", "test", Some("medium"))));
    assert!(!catalog.supports(&config("manual", "model.1", "test", None)));
    catalog
        .add_endpoints(CompatibleCatalog {
            profiles: vec![],
            endpoints: vec![CompatibleEndpoint {
                id: "compatible-local".into(),
                name: "Local".into(),
                profile: "local".into(),
                models: vec![CompatibleModel {
                    id: "lab/Model-1".into(),
                    name: "lab/Model-1".into(),
                    efforts: vec!["high".into()],
                    defaults: Default::default(),
                }],
            }],
        })
        .ok()
        .unwrap();
    let endpoint = |harness, effort| config("compatible-local", "lab/Model-1", harness, effort);
    assert!(catalog.supports(&endpoint("ainigma-acp-v2", Some("high"))));
    assert!(catalog.supports(&endpoint("ainigma-acp-v2", None)));
    assert!(!catalog.supports(&endpoint("test", None)));
    assert!(!catalog.supports(&endpoint("ainigma-acp-v2", Some("low"))));
    assert!(!catalog.supports(&config(
        "compatible-local",
        "model.1",
        "ainigma-acp-v2",
        None
    )));
}
