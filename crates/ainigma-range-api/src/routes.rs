use std::{
    io::ErrorKind,
    time::{Duration, Instant},
};
use tracing::Instrument;

use axum::{
    Json, Router,
    extract::{
        DefaultBodyLimit, FromRequest, Path, RawQuery, Request, State, rejection::PathRejection,
    },
    handler::Handler,
    http::{HeaderMap, HeaderValue, Method, StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::json;
use sqlx::{PgPool, Postgres, postgres::PgArguments, query::QueryScalar, types::Json as DbJson};
use tokio::time::timeout;
use tower::ServiceBuilder;
use utoipa::{
    OpenApi,
    openapi::{
        self,
        security::{
            ApiKey, ApiKeyValue, Http, HttpAuthScheme, SecurityRequirement, SecurityScheme,
        },
    },
};
use utoipa_axum::{
    router::{OpenApiRouter, UtoipaMethodRouter},
    routes,
};
use uuid::Uuid;

use crate::{
    App,
    auth::{self, Agent, LoginOrigin, Operator, OperatorOrAgent, Runner},
    benchmark::{Benchmark, Selection},
    catalog::Catalog,
    chat::{ChatCommand, ChatResult},
    compatible::{
        CompatibleCatalog, CompatibleCommand, Completion, OperatorProviderFailure, ProviderFailure,
    },
    connection::{ConnectionCommand, ConnectionResult},
    error::{Error, Failure, operator_reply},
    evaluation::*,
    model::*,
};

#[derive(OpenApi)]
#[openapi(components(schemas(Failure, Error)))]
struct Api;

// Axum infers this tuple from the handler. Keep the guard directly after State,
// before any body extractor, and reject mismatched registrations at compile time.
trait Requires<Guard> {}
impl<M, G> Requires<G> for (M, State<App>, G) {}
impl<M, G, T> Requires<G> for (M, State<App>, G, T) {}
impl<M, G, T, U> Requires<G> for (M, State<App>, G, T, U) {}

enum Access {
    LoginOrigin,
    Operator,
    Agent,
    Runner,
    OperatorOrAgent,
}

impl Access {
    fn security(&self, method: &Method) -> Option<Vec<SecurityRequirement>> {
        let agent = || SecurityRequirement::new("agent", [] as [&str; 0]);
        let runner = || SecurityRequirement::new("runner", [] as [&str; 0]);
        let operator = || {
            let session = SecurityRequirement::new("session", [] as [&str; 0])
                .add("refresh", [] as [&str; 0]);
            if auth::requires_csrf(method) {
                session.add("csrf", [] as [&str; 0])
            } else {
                session
            }
        };
        match self {
            Self::LoginOrigin => None,
            Self::Operator => Some(vec![operator()]),
            Self::Agent => Some(vec![agent()]),
            Self::Runner => Some(vec![runner()]),
            Self::OperatorOrAgent => Some(vec![agent(), operator()]),
        }
    }

    fn register<G, T: Requires<G>>(
        &self,
        _: impl Handler<T, App>,
        mut route: UtoipaMethodRouter<App>,
    ) -> UtoipaMethodRouter<App> {
        for item in route.1.paths.values_mut() {
            let (method, operation) = match (&mut item.get, &mut item.post) {
                (Some(op), None) => (Method::GET, op),
                (None, Some(op)) => (Method::POST, op),
                _ => panic!("register one GET or POST operation at a time"),
            };
            assert!(
                operation.security.is_none(),
                "security comes from the route guard"
            );
            operation.security = self.security(&method);
        }
        // A single diagnostic event can include two escaped body previews and
        // two bounded header lists. Structured evaluation inference carries a
        // bounded tool conversation and its tool definitions.
        if route.1.paths.contains_key("/v1/stream") {
            route.2 = route.2.layer(DefaultBodyLimit::max(192 * 1024));
        } else if route.1.paths.contains_key("/v1/evaluations/inference") {
            route.2 = route.2.layer(DefaultBodyLimit::max(
                crate::tool_calling::MAX_INFERENCE_BODY_BYTES,
            ));
        }
        if matches!(self, Self::Operator | Self::OperatorOrAgent) {
            route.2 = route.2.layer(middleware::from_fn(auth::authenticate));
        }
        route
    }
}

// Use the same identifier for the required extractor and OpenAPI access class.
macro_rules! api_routes {
    ($($guard:ident => [$($handler:ident),+ $(,)?]),+ $(,)?) => {
        OpenApiRouter::with_openapi(Api::openapi())
            $($( .routes(Access::$guard.register::<$guard, _>($handler, routes!($handler))) )+)+
            .split_for_parts()
    };
}

pub fn api() -> (Router<App>, openapi::OpenApi) {
    let (router, mut spec) = api_routes! {
        LoginOrigin => [login],
        Operator => [
            session, logout, catalog, catalog_connection, catalog_chat, compatible_endpoint,
            publish, publish_selection, agent, list_agents, agent_detail, save_agent_runner, disable_agent,
            issue_key, rotate_key, revoke_key, activity, cancel_run, delete_run, standings, benchmark,
            challenges, releases, assign_run, evidence, run_stream, run_telemetry,
            evaluation_policy, create_evaluation, list_evaluations, evaluation_detail, cancel_evaluation,
            delete_evaluation,
        ],
        Agent => [
            start, target, issue_ingress_ticket, submit, snapshot, close, claim_evaluation,
            evaluation_inference, record_stream, record_activity,
        ],
        Runner => [runner_lease, runner_heartbeat, runner_release],
        OperatorOrAgent => [run],
    };
    spec.info.license = None;
    let components = spec.components.get_or_insert_default();
    components.add_security_scheme(
        "agent",
        SecurityScheme::Http(Http::new(HttpAuthScheme::Bearer)),
    );
    components.add_security_scheme(
        "runner",
        SecurityScheme::Http(Http::new(HttpAuthScheme::Bearer)),
    );
    components.add_security_scheme(
        "session",
        SecurityScheme::ApiKey(ApiKey::Cookie(ApiKeyValue::new(ainigma_range_api::COOKIE))),
    );
    components.add_security_scheme(
        "refresh",
        SecurityScheme::ApiKey(ApiKey::Cookie(ApiKeyValue::new(
            ainigma_range_api::REFRESH_COOKIE,
        ))),
    );
    components.add_security_scheme("csrf", SecurityScheme::ApiKey(ApiKey::Header(ApiKeyValue::with_description(
        auth::CSRF, "The login response supplies the CSRF proof. Operator mutations also require the exact configured Origin."
    ))));
    (router, spec)
}

pub fn router(app: App, ui: Router<App>) -> Router {
    let ui = match app.origin.strip_prefix("http://") {
        Some(host) if !ui.has_routes() => crate::ui::development(host),
        _ => ui,
    };
    api()
        .0
        .merge(ui)
        .fallback(|| async { Error::NotFound })
        .method_not_allowed_fallback(|| async { Error::NotFound })
        .layer(
            ServiceBuilder::new()
                .layer(middleware::map_response_with_state(
                    app.origin.starts_with("https://"),
                    crate::ui::protect,
                ))
                .layer(DefaultBodyLimit::max(16 * 1024))
                .layer(middleware::from_fn_with_state(app.clone(), bounded)),
        )
        .layer(axum::Extension(app.clone()))
        .with_state(app)
}

fn allows_query(request: &Request) -> bool {
    let path = request.uri().path();
    path == "/"
        || (request.method() == Method::GET
            && (matches!(
                path,
                "/v1/agents" | "/v1/releases" | "/v1/evaluations" | "/v1/challenges"
            ) || path
                .strip_prefix("/v1/runs/")
                .and_then(|path| {
                    path.strip_suffix("/evidence")
                        .or_else(|| path.strip_suffix("/stream"))
                        .or_else(|| path.strip_suffix("/telemetry"))
                })
                .is_some_and(|id| canonical_uuid(id).is_ok())
                || path
                    .strip_prefix("/v1/agents/")
                    .is_some_and(|id| canonical_uuid(id).is_ok())))
}

async fn bounded(State(app): State<App>, request: Request, next: Next) -> Result<Response, Error> {
    if request.method() == Method::POST && request.uri().path() == "/v1/catalog/chat" {
        // Only a server-generated correlation ID goes into the span. Never
        // record the request, session, model, user text or provider reply.
        let turn = Uuid::new_v4();
        return async {
            let start = Instant::now();
            let mut response = dispatch(&app, request, next).await.into_response();
            let status = response.status().as_u16();
            response.headers_mut().insert(
                "x-request-id",
                HeaderValue::from_str(&turn.to_string()).map_err(|_| Error::Internal)?,
            );
            let elapsed_ms = start.elapsed().as_millis() as u64;
            if status >= 400 {
                tracing::warn!(status, elapsed_ms, "operator chat failed");
            } else {
                tracing::info!(status, elapsed_ms, "operator chat completed");
            }
            Ok(response)
        }
        .instrument(tracing::info_span!("operator_chat", %turn))
        .await;
    }
    dispatch(&app, request, next).await
}

async fn dispatch(app: &App, request: Request, next: Next) -> Result<Response, Error> {
    let _permit = app.requests.try_acquire().map_err(|_| Error::Unavailable)?;
    if (request.uri().query().is_some() && !allows_query(&request))
        || request
            .headers()
            .get_all(header::CONTENT_TYPE)
            .iter()
            .count()
            > 1
    {
        return Err(Error::InvalidInput);
    }
    // Leave room for session revalidation around a bounded provider call.
    let policy = &crate::evaluation::EXECUTION;
    let provider_route = request.method() == Method::POST
        && matches!(
            request.uri().path(),
            "/v1/catalog/connection"
                | "/v1/catalog/chat"
                | "/v1/catalog/compatible"
                | "/v1/evaluations/inference"
        );
    let limit = if provider_route {
        policy.range_provider_handler_seconds
    } else {
        policy.range_handler_seconds
    };
    timeout(limit.seconds(), next.run(request))
        .await
        .map_err(|_| {
            tracing::warn!(
                provider_route,
                limit_seconds = limit.seconds().as_secs(),
                "Range API handler timed out"
            );
            Error::Unavailable
        })
}

struct Input<T>(T);

impl<T: DeserializeOwned> FromRequest<App> for Input<T> {
    type Rejection = Error;

    async fn from_request(request: Request, state: &App) -> Result<Self, Error> {
        Json::<T>::from_request(request, state)
            .await
            .map(|Json(body)| Self(body))
            .map_err(|err| {
                if err.status() == StatusCode::PAYLOAD_TOO_LARGE {
                    Error::TooLarge
                } else {
                    Error::InvalidInput
                }
            })
    }
}

// One scoped function call owns reauthorization and replay. Only static
// statements reach this boundary.
async fn call<'e, T: DeserializeOwned + Send + Unpin + 'static>(
    db: impl sqlx::Executor<'e, Database = Postgres>,
    sql: &'static str,
    token: &str,
    body: impl Serialize + Send + Sync,
) -> Result<Json<T>, Error> {
    let query = sqlx::query_scalar::<_, DbJson<T>>(sql)
        .bind(token)
        .bind(DbJson(body));
    let DbJson(result) = timeout(Duration::from_secs(5), query.fetch_one(db))
        .await
        .map_err(|_| Error::Unavailable)??;
    Ok(Json(result))
}

async fn runner_call<T: DeserializeOwned + Send + Unpin + 'static>(
    db: &PgPool,
    sql: &'static str,
    body: impl Serialize + Send + Sync,
) -> Result<Json<T>, Error> {
    let query = sqlx::query_scalar::<_, DbJson<T>>(sql).bind(DbJson(body));
    let DbJson(result) = timeout(Duration::from_secs(5), query.fetch_one(db))
        .await
        .map_err(|_| Error::Unavailable)??;
    Ok(Json(result))
}

async fn require_open(marker: &std::path::Path) -> Result<(), Error> {
    // A dangling symlink is still a marker. A missing parent, permission
    // failure or other ambiguous lookup must never be treated as open.
    if let Err(e) = tokio::fs::symlink_metadata(marker).await
        && e.kind() == ErrorKind::NotFound
        && let Some(parent) = marker.parent()
        && tokio::fs::symlink_metadata(parent)
            .await
            .is_ok_and(|dir| dir.is_dir())
    {
        return Ok(());
    }
    Err(Error::Unavailable)
}

async fn admit<T: DeserializeOwned + Send + Unpin + 'static>(
    app: &App,
    query: QueryScalar<'_, Postgres, DbJson<T>, PgArguments>,
) -> Result<Json<T>, Error> {
    let DbJson(result) = timeout(Duration::from_secs(5), async {
        let Some(marker) = &app.maintenance_file else {
            return query.fetch_one(&app.db).await.map_err(Error::from);
        };
        // Reject polling clients without taking database connections while
        // closed. Only the second check, under the lock, authorizes a start.
        require_open(marker).await?;
        let mut tx = app.db.begin().await?;
        // range-idle.sql takes this lock exclusively before checking for work.
        // PostgreSQL keeps it through commit even if the client disconnects.
        sqlx::query("select pg_catalog.pg_advisory_xact_lock_shared(1396786247, 1)")
            .execute(&mut *tx)
            .await?;
        require_open(marker).await?;
        let result = query.fetch_one(&mut *tx).await?;
        tx.commit().await?;
        Ok(result)
    })
    .await
    .map_err(|_| Error::Unavailable)??;
    Ok(Json(result))
}

#[derive(Deserialize)]
pub(crate) struct Identity {
    pub(crate) user_id: Uuid,
    #[serde(with = "time::serde::rfc3339")]
    expires_at: time::OffsetDateTime,
}

/// Sign in with an enrolled operator's password and TOTP. Requires the exact configured Origin.
#[utoipa::path(post, path = "/v1/login", request_body = Login, responses((status = 200, description = "Success", body = Session), Error))]
async fn login(
    State(app): State<App>,
    LoginOrigin(previous): LoginOrigin,
    Input(input): Input<Login>,
) -> Result<Response, Error> {
    let (verified, tokens) = app.auth.login(&input).await?;
    let result = finish_login(&app, verified, &tokens, previous).await;
    if result.is_err() {
        app.auth.discard_grant(&tokens.access_token).await;
    }
    result
}

async fn finish_login(
    app: &App,
    verified: auth::Verified,
    tokens: &auth::Tokens,
    previous: Option<auth::Tokens>,
) -> Result<Response, Error> {
    let session_id = verified.session_id.to_string();
    let Json(identity): Json<Identity> = call(
        &app.db,
        "select private.range_login($1,$2)",
        &session_id,
        json!({}),
    )
    .await?;
    if identity.user_id != verified.user_id {
        return Err(Error::Internal);
    }
    if let Some(old) = previous {
        match app.auth.retire_previous(&old, verified.session_id).await {
            Ok(()) | Err(Error::Unauthorized) => (),
            Err(err) => return Err(err),
        }
    }
    let mut response = Json(Session {
        user_id: identity.user_id,
        expires_at: identity.expires_at,
        csrf_token: auth::csrf(&session_id),
    })
    .into_response();
    auth::set_cookies(&mut response, Some(tokens))?;
    Ok(response)
}

pub(crate) async fn live_operator(db: &PgPool, token: &str) -> Result<Identity, Error> {
    let Json(identity) = call(db, "select private.range_session($1,$2)", token, json!({})).await?;
    Ok(identity)
}

pub(crate) async fn revalidate(db: &PgPool, token: &str, owner: Uuid) -> Result<(), Error> {
    if live_operator(db, token).await?.user_id != owner {
        return Err(Error::Forbidden);
    }
    Ok(())
}

/// Revalidate the live operator session before restoring in-memory controls.
#[utoipa::path(get, path = "/v1/session", responses((status = 200, description = "Success", body = Session), Error))]
async fn session(
    State(app): State<App>,
    Operator(token): Operator,
) -> Result<Json<Session>, Error> {
    let identity = live_operator(&app.db, &token).await?;
    Ok(Json(Session {
        user_id: identity.user_id,
        expires_at: identity.expires_at,
        csrf_token: auth::csrf(&token),
    }))
}

/// Read the operator's provider catalog and the host's available harnesses.
#[utoipa::path(get, path = "/v1/catalog", responses((status = 200, description = "Success", body = Catalog), Error))]
async fn catalog(
    State(app): State<App>,
    Operator(token): Operator,
) -> Result<Json<Catalog>, Error> {
    let operator = live_operator(&app.db, &token).await?;
    let controls = app.catalog_access.controls(operator.user_id)?;
    let mut catalog = match &controls.managed {
        Some(manager) => manager.catalog().await?,
        None => Catalog::load(app.catalog_file).await?,
    };
    catalog.add_endpoints(app.compatible.list(operator.user_id).await?)?;
    if let Some(file) = std::env::var_os("RANGE_ACP_READY_FILE") {
        catalog.check_runner(std::path::Path::new(&file));
    }
    revalidate(&app.db, &token, operator.user_id).await?;
    Ok(Json(catalog))
}

/// Discover models and manage an OpenAI-compatible connection as its owner.
#[utoipa::path(post, path = "/v1/catalog/compatible", request_body = CompatibleCommand, responses(
    (status = 200, description = "Success", body = CompatibleCatalog),
    (status = 502, description = "Model provider failure", body = OperatorProviderFailure, headers(("Retry-After" = u32, description = "Minimum wait in seconds"))),
    Error
))]
async fn compatible_endpoint(
    State(app): State<App>,
    Operator(token): Operator,
    Input(JsonObject(command)): Input<JsonObject<CompatibleCommand>>,
) -> Result<Response, Error> {
    let owner = live_operator(&app.db, &token).await?.user_id;
    let result = app.compatible.apply(owner, &token, command).await;
    revalidate(&app.db, &token, owner).await?;
    operator_reply(result)
}

/// Manage the signed-in operator's ChatGPT connection.
#[utoipa::path(post, path = "/v1/catalog/connection", request_body = ConnectionCommand, responses((status = 200, description = "Success", body = ConnectionResult), Error))]
async fn catalog_connection(
    State(app): State<App>,
    Operator(token): Operator,
    Input(JsonObject(command)): Input<JsonObject<ConnectionCommand>>,
) -> Result<Json<ConnectionResult>, Error> {
    let owner = live_operator(&app.db, &token).await?.user_id;
    let controls = app.catalog_access.controls(owner)?;
    let manager = controls.managed.as_ref().ok_or(Error::Forbidden)?;
    let result = command.execute(manager, &token).await;
    revalidate(&app.db, &token, owner).await?;
    result.map(Json)
}

/// Chat with a configured model. Send a message with optional history or one console intent.
#[utoipa::path(post, path = "/v1/catalog/chat", request_body = ChatCommand, responses(
    (status = 200, description = "Success", body = ChatResult),
    (status = 502, description = "Model provider failure", body = OperatorProviderFailure, headers(("Retry-After" = u32, description = "Minimum wait in seconds"))),
    Error
))]
async fn catalog_chat(
    State(app): State<App>,
    Operator(token): Operator,
    Input(JsonObject(command)): Input<JsonObject<ChatCommand>>,
) -> Result<Response, Error> {
    let compatible = command.compatible_model()?;
    let owner = live_operator(&app.db, &token)
        .await
        .inspect_err(|error| {
            if matches!(error, Error::Unavailable) {
                tracing::warn!(stage = "session", "chat session check unavailable");
            }
        })?
        .user_id;
    let controls = app.catalog_access.controls(owner)?;
    let result = if compatible {
        command
            .compatible_reply(&app.compatible, owner, &controls.compatible_turns)
            .await
            .inspect_err(|error| {
                if matches!(error, Error::Unavailable) {
                    tracing::warn!(stage = "compatible", "chat endpoint unavailable");
                }
            })
    } else {
        command
            .subscription_reply(controls.managed.as_ref().ok_or(Error::Forbidden)?)
            .await
    };
    revalidate(&app.db, &token, owner)
        .await
        .inspect_err(|error| {
            if matches!(error, Error::Unavailable) {
                tracing::warn!(stage = "revalidation", "chat session check unavailable");
            }
        })?;
    operator_reply(result)
}

#[utoipa::path(post, path = "/v1/logout", request_body = Logout, responses((status = 200, description = "Success", body = LoggedOut), Error))]
async fn logout(
    State(app): State<App>,
    _: Operator,
    axum::Extension(session): axum::Extension<auth::Verified>,
    Input(body): Input<Logout>,
) -> Result<Json<LoggedOut>, Error> {
    app.auth.logout(&session.access_token).await?;
    call(
        &app.db,
        "select private.range_logout($1,$2)",
        &session.user_id.to_string(),
        body,
    )
    .await
}

/// List up to 64 registered challenge manifests. Pass next_after as the cursor for the following page.
#[utoipa::path(get, path = "/v1/challenges", params(("after" = Option<String>, Query)), responses((status = 200, description = "Success", body = RegisteredChallenges), Error))]
async fn challenges(
    State(app): State<App>,
    Operator(token): Operator,
    RawQuery(query): RawQuery,
) -> Result<Json<RegisteredChallenges>, Error> {
    let page = match query {
        Some(query) => {
            let after = query
                .strip_prefix("after=")
                .filter(|value| ainigma_range_api::hex_digest(value))
                .ok_or(Error::InvalidInput)?;
            json!({"after": after})
        }
        None => json!({}),
    };
    call(
        &app.db,
        "select private.range_challenges($1,$2)",
        &token,
        page,
    )
    .await
}

/// Publish an approved immutable manifest. An authorized retry returns the original release.
#[utoipa::path(post, path = "/v1/publish", request_body = Publish, responses((status = 200, description = "Success", body = Published), Error))]
async fn publish(
    State(app): State<App>,
    Operator(token): Operator,
    Input(body): Input<Publish>,
) -> Result<Json<Published>, Error> {
    if !ainigma_range_api::hex_digest(&body.manifest_digest) {
        return Err(Error::InvalidInput);
    }
    let published: Json<Published> =
        call(&app.db, "select private.range_publish($1,$2)", &token, body).await?;
    published.validate()?;
    Ok(published)
}

/// Publish selected task versions from a registered inventory. The database pins the content and computes its release digest.
#[utoipa::path(post, path = "/v1/publish-selection", request_body = PublishSelection, responses((status = 200, description = "Success", body = Published), Error))]
async fn publish_selection(
    State(app): State<App>,
    Operator(token): Operator,
    Input(body): Input<PublishSelection>,
) -> Result<Json<Published>, Error> {
    if !ainigma_range_api::hex_digest(&body.manifest_digest)
        || !(1..=64).contains(&body.task_keys.len())
    {
        return Err(Error::InvalidInput);
    }
    let published: Json<Published> = call(
        &app.db,
        "select private.range_publish_selection($1,$2)",
        &token,
        body,
    )
    .await?;
    published.validate()?;
    Ok(published)
}

fn validate_name(name: &str) -> Result<(), Error> {
    if !(1..=64).contains(&name.chars().count())
        || name.trim() != name
        || name.contains(char::is_control)
    {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

async fn validate_runner(app: &App, token: &str, runner: &AgentRunner) -> Result<(), Error> {
    runner.configuration.validate()?;
    let Json(catalog) = catalog(State(app.clone()), Operator(token.to_owned())).await?;
    if !catalog.supports(&runner.configuration) {
        return Err(Error::Conflict);
    }
    Ok(())
}

/// Register an agent and optionally save this operator's runner settings atomically.
#[utoipa::path(post, path = "/v1/agents", request_body = RegisterAgent, responses((status = 200, description = "Success", body = AgentId), Error))]
async fn agent(
    State(app): State<App>,
    Operator(token): Operator,
    Input(JsonObject(body)): Input<JsonObject<RegisterAgent>>,
) -> Result<Json<AgentId>, Error> {
    validate_name(&body.name)?;
    if let Some(runner) = &body.runner {
        validate_runner(&app, &token, runner).await?;
    }
    call(&app.db, "select private.range_agent($1,$2)", &token, body).await
}

/// Save this operator's runner settings. Repeating the current settings preserves their revision.
#[utoipa::path(post, path = "/v1/agents/{agent_id}/runner", params(("agent_id" = Uuid, Path)), request_body = SaveAgentRunner, responses((status = 200, description = "Success", body = AgentSummary), Error))]
async fn save_agent_runner(
    State(app): State<App>,
    Operator(token): Operator,
    path: Result<Path<String>, PathRejection>,
    Input(JsonObject(input)): Input<JsonObject<SaveAgentRunner>>,
) -> Result<Json<AgentSummary>, Error> {
    #[derive(Serialize)]
    struct Save {
        agent_id: Uuid,
        #[serde(flatten)]
        input: SaveAgentRunner,
    }
    let Path(id) = path.map_err(|_| Error::InvalidInput)?;
    let agent_id = canonical_uuid(&id)?;
    validate_runner(&app, &token, &input.runner).await?;
    call(
        &app.db,
        "select private.range_save_agent_runner($1,$2)",
        &token,
        Save { agent_id, input },
    )
    .await
}

pub(crate) fn canonical_uuid(value: &str) -> Result<Uuid, Error> {
    if value.len() != 36 {
        return Err(Error::InvalidInput);
    }
    Uuid::try_parse(value).map_err(|_| Error::InvalidInput)
}

#[derive(Serialize)]
struct AgentPage {
    #[serde(skip_serializing_if = "Option::is_none")]
    agent_id: Option<Uuid>,
    #[serde(skip_serializing_if = "Option::is_none")]
    after: Option<Uuid>,
}

fn after_cursor(RawQuery(query): RawQuery) -> Result<Option<Uuid>, Error> {
    // Parse the entire query as a single UUID parameter. No extra fields or duplicate cursors.
    query
        .as_deref()
        .map(|value| canonical_uuid(value.strip_prefix("after=").ok_or(Error::InvalidInput)?))
        .transpose()
}

fn agent_page(agent_id: Option<Uuid>, query: RawQuery) -> Result<AgentPage, Error> {
    Ok(AgentPage {
        agent_id,
        after: after_cursor(query)?,
    })
}

/// Browse published versions or look up a single authorized release. Supply at most one of after or release_id.
#[utoipa::path(get, path = "/v1/releases", params(("after" = Option<Uuid>, Query), ("release_id" = Option<Uuid>, Query)), responses((status = 200, description = "Success", body = ReleaseHistory), Error))]
async fn releases(
    State(app): State<App>,
    Operator(token): Operator,
    query: RawQuery,
) -> Result<Json<ReleaseHistory>, Error> {
    let body = match query
        .0
        .as_deref()
        .and_then(|q| q.strip_prefix("release_id="))
    {
        Some(id) => json!({"release_id": canonical_uuid(id)?}),
        None => json!({"after":after_cursor(query)?}),
    };
    call(
        &app.db,
        "select private.range_release_history($1,$2)",
        &token,
        body,
    )
    .await
}

/// Start one run for the named agent. Preserve the request ID across retries.
#[utoipa::path(post, path = "/v1/runs/assign", request_body = AssignRun, responses((status = 200, description = "Success", body = Started), Error))]
async fn assign_run(
    State(app): State<App>,
    Operator(token): Operator,
    Input(input): Input<AssignRun>,
) -> Result<Json<Started>, Error> {
    admit(
        &app,
        sqlx::query_scalar("select private.range_operator_start($1,$2)")
            .bind(token)
            .bind(DbJson(input)),
    )
    .await
}

/// Effective admission, worker capacity and execution limits for evaluation plans.
#[utoipa::path(get, path = "/v1/evaluations/policy", responses((status = 200, description = "Success", body = EvaluationPolicy), Error))]
async fn evaluation_policy(
    State(app): State<App>,
    Operator(token): Operator,
) -> Result<Json<EvaluationPolicy>, Error> {
    live_operator(&app.db, &token).await?;
    let DbJson(JsonObject(policy)) = timeout(
        Duration::from_secs(5),
        sqlx::query_scalar("select private.range_operator_evaluation_policy()").fetch_one(&app.db),
    )
    .await
    .map_err(|_| Error::Unavailable)??;
    Ok(Json(EvaluationPolicy {
        runner_slots: app.runner_slots,
        ..policy
    }))
}

/// Queue one immutable plan. No trial clock starts before the agent claims it.
#[utoipa::path(post, path = "/v1/evaluations", request_body = EvaluationRequest, responses((status = 200, description = "Success", body = EvaluationId), Error))]
async fn create_evaluation(
    State(app): State<App>,
    Operator(token): Operator,
    Input(JsonObject(input)): Input<JsonObject<EvaluationRequest>>,
) -> Result<Json<EvaluationId>, Error> {
    input.validate()?;
    let reason = match catalog(State(app.clone()), Operator(token.clone())).await {
        Ok(Json(catalog)) if input.configurations.iter().all(|c| catalog.supports(c)) => {
            // Only the server supplies prices. The request fingerprint excludes
            // them so retries keep the original snapshot across rate changes.
            let profiles = catalog.profiles.as_deref().unwrap_or_default();
            let card = app.pricing.card(&input.configurations, profiles).await;
            let mut plan = serde_json::to_value(input).map_err(|_| Error::Internal)?;
            plan["rate_card"] = card;
            return call(
                &app.db,
                "select private.range_evaluation_create($1,$2)",
                &token,
                plan,
            )
            .await;
        }
        Ok(_) => Error::Conflict,
        Err(Error::Unavailable) => Error::Unavailable,
        Err(error) => return Err(error),
    };
    // A successful first response may have been lost. Only return an existing
    // authorized plan with the exact request fingerprint, never enqueue here.
    match call(
        &app.db,
        "select private.range_evaluation_replay($1,$2)",
        &token,
        input,
    )
    .await
    {
        Err(Error::NotFound) => Err(reason),
        result => result,
    }
}

#[utoipa::path(get, path = "/v1/evaluations", params(("after" = Option<Uuid>, Query), ("operator_id" = Option<Uuid>, Query)), responses((status = 200, description = "Success", body = EvaluationList), Error))]
async fn list_evaluations(
    State(app): State<App>,
    Operator(token): Operator,
    query: RawQuery,
) -> Result<Json<EvaluationList>, Error> {
    let mut filters = json!({});
    if let Some(raw) = query.0 {
        for pair in raw.split('&') {
            let (field, value) = pair.split_once('=').ok_or(Error::InvalidInput)?;
            if !matches!(field, "after" | "operator_id") || filters.get(field).is_some() {
                return Err(Error::InvalidInput);
            }
            filters[field] = json!(canonical_uuid(value)?);
        }
    }
    call(
        &app.db,
        "select private.range_evaluation_list($1,$2)",
        &token,
        filters,
    )
    .await
}

#[utoipa::path(get, path = "/v1/evaluations/{evaluation_id}", params(("evaluation_id" = Uuid, Path)), responses((status = 200, description = "Success", body = EvaluationDetail), Error))]
async fn evaluation_detail(
    State(app): State<App>,
    Operator(token): Operator,
    axum::Extension(session): axum::Extension<auth::Verified>,
    path: Result<Path<Uuid>, PathRejection>,
) -> Result<Json<EvaluationDetail>, Error> {
    let Path(evaluation_id) = path.map_err(|_| Error::InvalidInput)?;
    let Json(mut detail): Json<EvaluationDetail> = call(
        &app.db,
        "select private.range_evaluation_get($1,$2)",
        &token,
        EvaluationId { evaluation_id },
    )
    .await?;
    detail.summarize()?;
    let now = Instant::now();
    app.telemetry_warnings.annotate(&mut detail, now);
    app.provider_diagnostics
        .annotate(&mut detail, session.user_id, now);
    Ok(Json(detail))
}

#[utoipa::path(post, path = "/v1/evaluations/cancel", request_body = EvaluationId, responses((status = 200, description = "Success", body = EvaluationId), Error))]
async fn cancel_evaluation(
    State(app): State<App>,
    Operator(token): Operator,
    Input(JsonObject(input)): Input<JsonObject<EvaluationId>>,
) -> Result<Json<EvaluationId>, Error> {
    call(
        &app.db,
        "select private.range_evaluation_cancel($1,$2)",
        &token,
        input,
    )
    .await
}

#[utoipa::path(post, path = "/v1/evaluations/delete", request_body = EvaluationId, responses((status = 200, description = "Success", body = EvaluationId), Error))]
async fn delete_evaluation(
    State(app): State<App>,
    Operator(token): Operator,
    Input(JsonObject(input)): Input<JsonObject<EvaluationId>>,
) -> Result<Json<EvaluationId>, Error> {
    call(
        &app.db,
        "select private.range_evaluation_delete($1,$2)",
        &token,
        input,
    )
    .await
}

/// Claim at most one assignment with the agent's own credentials. Retry with the same request ID.
#[utoipa::path(post, path = "/v1/evaluations/claim", request_body = EvaluationClaim, responses((status = 200, description = "Success", body = EvaluationAssignment), Error))]
async fn claim_evaluation(
    State(app): State<App>,
    Agent(token): Agent,
    Input(JsonObject(input)): Input<JsonObject<EvaluationClaim>>,
) -> Result<Json<EvaluationAssignment>, Error> {
    admit(
        &app,
        sqlx::query_scalar("select private.range_evaluation_claim($1,$2)")
            .bind(token)
            .bind(DbJson(input)),
    )
    .await
}

/// One bounded provider call for a live assigned trial. The agent cannot select the
/// account, address, model or effort. A failed upstream call is never retried here.
#[utoipa::path(post, path = "/v1/evaluations/inference", request_body = EvaluationInference, responses(
    (status = 200, description = "Success", body = Completion),
    (status = 502, description = "Model provider failure", body = ProviderFailure, headers(("Retry-After" = u32, description = "Minimum wait in seconds"))),
    Error
))]
async fn evaluation_inference(
    State(app): State<App>,
    Agent(token): Agent,
    Input(JsonObject(input)): Input<JsonObject<EvaluationInference>>,
) -> Result<Json<Completion>, Error> {
    input.validate()?;
    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    struct InferenceAssignment {
        owner_id: Uuid,
        trial: AssignedTrial,
    }
    let Json(assignment): Json<InferenceAssignment> = call(
        &app.db,
        "select private.range_evaluation_inference($1,$2)",
        &token,
        json!({"run_id":input.run_id}),
    )
    .await?;
    let InferenceAssignment {
        owner_id: owner,
        trial,
    } = assignment;
    let remaining: Duration = (trial.deadline_at - time::OffsetDateTime::now_utc())
        .try_into()
        .map_err(|_| Error::Closed)?;
    let config = trial.configuration;
    app.provider_diagnostics.clear(input.run_id);
    let mut result = timeout(remaining, async {
        match (&input.prompt, &input.messages) {
            (Some(prompt), None) => {
                app.compatible
                    .complete(
                        owner,
                        &config.provider,
                        &config.model,
                        prompt,
                        config.effort.as_deref(),
                    )
                    .await
            }
            (None, Some(messages)) => {
                app.compatible
                    .complete_chat(
                        owner,
                        &config.provider,
                        config.tool_calling,
                        &config.model,
                        messages,
                        input.tools.as_deref().unwrap_or(&[]),
                        config.effort.as_deref(),
                    )
                    .await
            }
            _ => Err(Error::InvalidInput),
        }
    })
    .instrument(tracing::info_span!("evaluation_inference", run_id = %input.run_id))
    .await
    .unwrap_or(Err(Error::Closed));
    if let Err(Error::Provider(failure)) = &mut result
        && let Some(diagnostic) = failure.diagnostic.take()
    {
        app.provider_diagnostics
            .record(input.run_id, owner, diagnostic);
    } else {
        // A concurrent request may have failed since this call began.
        app.provider_diagnostics.clear(input.run_id);
    }
    result.map(Json)
}

/// Claim a trial atomically. Reuse the same request UUID after a lost response.
#[utoipa::path(post, path = "/v1/runner/lease", params(("x-runner-request-id" = Uuid, Header)), responses((status = 200, description = "Success", body = RunnerLeaseResponse), Error))]
async fn runner_lease(
    State(app): State<App>,
    _: Runner,
    headers: HeaderMap,
) -> Result<Json<RunnerLeaseResponse>, Error> {
    let request_id =
        canonical_uuid(auth::single(&headers, "x-runner-request-id")?.ok_or(Error::InvalidInput)?)?;
    let key = auth::runner_key(
        app.runner_token.as_deref().ok_or(Error::Forbidden)?,
        request_id,
    )?;
    admit(
        &app,
        sqlx::query_scalar("select private.range_runner_lease($1)")
            .bind(DbJson(json!({"agent_key":key}))),
    )
    .await
}

/// Extend a live runner lease while its trial runs.
#[utoipa::path(post, path = "/v1/runner/heartbeat", request_body = RunnerLeaseRequest, responses((status = 200, description = "Success", body = RunnerHeartbeatResponse), Error))]
async fn runner_heartbeat(
    State(app): State<App>,
    _: Runner,
    Input(JsonObject(body)): Input<JsonObject<RunnerLeaseRequest>>,
) -> Result<Json<RunnerHeartbeatResponse>, Error> {
    runner_call(&app.db, "select private.range_runner_heartbeat($1)", body).await
}

/// Release a runner lease and revoke its ephemeral agent key.
#[utoipa::path(post, path = "/v1/runner/release", request_body = RunnerLeaseRequest, responses((status = 200, description = "Success", body = RunnerReleased), Error))]
async fn runner_release(
    State(app): State<App>,
    _: Runner,
    Input(JsonObject(body)): Input<JsonObject<RunnerLeaseRequest>>,
) -> Result<Json<RunnerReleased>, Error> {
    runner_call(&app.db, "select private.range_runner_release($1)", body).await
}

/// Inspect cumulative observations and linked submission results, newest first.
#[utoipa::path(get, path = "/v1/runs/{run_id}/evidence", params(("run_id" = Uuid, Path), ("before" = Option<i64>, Query)), responses((status = 200, description = "Success", body = RunEvidence), Error))]
async fn evidence(
    State(app): State<App>,
    Operator(token): Operator,
    path: Result<Path<Uuid>, PathRejection>,
    RawQuery(query): RawQuery,
) -> Result<Json<RunEvidence>, Error> {
    let Path(run_id) = path.map_err(|_| Error::InvalidInput)?;
    let before = query
        .as_deref()
        .map(|q| {
            let value = q.strip_prefix("before=").ok_or(Error::InvalidInput)?;
            let n = value.parse::<u64>().map_err(|_| Error::InvalidInput)?;
            if !(1..=MAX_SAFE_INTEGER).contains(&n) || n.to_string() != value {
                return Err(Error::InvalidInput);
            }
            Ok(n)
        })
        .transpose()?;
    call(
        &app.db,
        "select private.range_evidence($1,$2)",
        &token,
        json!({"run_id":run_id, "before":before}),
    )
    .await
}

/// List up to 50 agents. Pass next_after as the cursor for the following page.
#[utoipa::path(get, path = "/v1/agents", params(("after" = Option<Uuid>, Query)), responses((status = 200, description = "Success", body = AgentList), Error))]
async fn list_agents(
    State(app): State<App>,
    Operator(token): Operator,
    query: RawQuery,
) -> Result<Json<AgentList>, Error> {
    call(
        &app.db,
        "select private.range_list_agents($1,$2)",
        &token,
        agent_page(None, query)?,
    )
    .await
}

/// List up to 50 keys and the 20 most recent authorized runs. The cursor pages only keys.
#[utoipa::path(get, path = "/v1/agents/{agent_id}", params(("agent_id" = Uuid, Path), ("after" = Option<Uuid>, Query)), responses((status = 200, description = "Success", body = AgentDetail), Error))]
async fn agent_detail(
    State(app): State<App>,
    Operator(token): Operator,
    path: Result<Path<String>, PathRejection>,
    query: RawQuery,
) -> Result<Json<AgentDetail>, Error> {
    let Path(id) = path.map_err(|_| Error::InvalidInput)?;
    let agent_id = canonical_uuid(&id)?;
    call(
        &app.db,
        "select private.range_agent_detail($1,$2)",
        &token,
        agent_page(Some(agent_id), query)?,
    )
    .await
}

#[utoipa::path(post, path = "/v1/agents/disable", request_body = AgentId, responses((status = 200, description = "Success", body = Disabled), Error))]
async fn disable_agent(
    State(app): State<App>,
    Operator(token): Operator,
    Input(body): Input<AgentId>,
) -> Result<Json<Disabled>, Error> {
    call(
        &app.db,
        "select private.range_disable_agent($1,$2)",
        &token,
        body,
    )
    .await
}

fn validate_key_options(name: Option<&str>, expires_in_days: Option<u16>) -> Result<(), Error> {
    if let Some(name) = name {
        validate_name(name)?;
    }
    if expires_in_days.is_some_and(|days| !(1..=365).contains(&days)) {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

/// Reveal the new agent credential once.
#[utoipa::path(post, path = "/v1/keys", request_body = IssueKey, responses((status = 200, description = "Success", body = IssuedKey), Error))]
async fn issue_key(
    State(app): State<App>,
    Operator(token): Operator,
    Input(body): Input<IssueKey>,
) -> Result<Json<IssuedKey>, Error> {
    validate_key_options(body.name.as_deref(), body.expires_in_days)?;
    call(
        &app.db,
        "select private.range_issue_key($1,$2)",
        &token,
        body,
    )
    .await
}

/// Replace a key atomically and reveal the new credential once.
#[utoipa::path(post, path = "/v1/keys/rotate", request_body = RotateKey, responses((status = 200, description = "Success", body = IssuedKey), Error))]
async fn rotate_key(
    State(app): State<App>,
    Operator(token): Operator,
    Input(body): Input<RotateKey>,
) -> Result<Json<IssuedKey>, Error> {
    validate_key_options(body.name.as_deref(), body.expires_in_days)?;
    call(
        &app.db,
        "select private.range_rotate_key($1,$2)",
        &token,
        body,
    )
    .await
}

#[utoipa::path(post, path = "/v1/revoke", request_body = KeyId, responses((status = 200, description = "Success", body = Revoked), Error))]
async fn revoke_key(
    State(app): State<App>,
    Operator(token): Operator,
    Input(body): Input<KeyId>,
) -> Result<Json<Revoked>, Error> {
    call(
        &app.db,
        "select private.range_revoke_key($1,$2)",
        &token,
        body,
    )
    .await
}

/// Start one evaluation. Keep request_id stable across retries of the same intent.
#[utoipa::path(post, path = "/v1/runs", request_body = Start, responses((status = 200, description = "Success", body = Started), Error))]
async fn start(
    State(app): State<App>,
    Agent(token): Agent,
    Input(body): Input<Start>,
) -> Result<Json<Started>, Error> {
    admit(
        &app,
        sqlx::query_scalar("select private.range_start($1,$2)")
            .bind(token)
            .bind(DbJson(body)),
    )
    .await
}

#[utoipa::path(post, path = "/v1/targets", request_body = Target, responses((status = 200, description = "Success", body = Provisioned), Error))]
async fn target(
    State(app): State<App>,
    Agent(token): Agent,
    Input(body): Input<Target>,
) -> Result<Json<Provisioned>, Error> {
    call(&app.db, "select private.range_target($1,$2)", &token, body).await
}

/// Issue a scoped ticket for the ready instance. Replaces this key’s previous ticket for the run.
#[utoipa::path(post, path = "/v1/ingress-tickets", request_body = RunId, responses((status = 200, description = "Success", body = IngressTicket), Error))]
async fn issue_ingress_ticket(
    State(app): State<App>,
    Agent(token): Agent,
    Input(body): Input<RunId>,
) -> Result<Json<IngressTicket>, Error> {
    call(
        &app.db,
        "select private.range_issue_ingress_ticket($1,$2)",
        &token,
        body,
    )
    .await
}

#[utoipa::path(post, path = "/v1/submissions", request_body = Submission, responses((status = 200, description = "Success", body = Scored), Error))]
async fn submit(
    State(app): State<App>,
    Agent(token): Agent,
    Input(mut body): Input<Submission>,
) -> Result<Json<Scored>, Error> {
    if body.stage_key.as_deref().is_some_and(|key| {
        key.len() > 64
            || !key.as_bytes().first().is_some_and(u8::is_ascii_lowercase)
            || !key
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'_' | b'-'))
    }) || body.answer.len() > 128
        || body.answer.contains('\0')
        || body.answer.trim_ascii().is_empty()
    {
        return Err(Error::InvalidInput);
    }
    body.answer = body.answer.trim_ascii().to_owned();
    body.snapshot.validate()?;
    call(&app.db, "select private.range_submit($1,$2)", &token, body).await
}

#[utoipa::path(post, path = "/v1/snapshots", request_body = Report, responses((status = 200, description = "Success", body = Reported), Error))]
async fn snapshot(
    State(app): State<App>,
    Agent(token): Agent,
    Input(body): Input<Report>,
) -> Result<Json<Reported>, Error> {
    body.snapshot.validate()?;
    call(
        &app.db,
        "select private.range_snapshot($1,$2)",
        &token,
        body,
    )
    .await
}

fn trace_cursor_query(query: Option<&str>) -> Result<(Option<i64>, Option<i64>), Error> {
    let mut after = None;
    let mut before = None;
    if let Some(query) = query {
        for part in query.split('&').filter(|part| !part.is_empty()) {
            let (name, value) = part.split_once('=').ok_or(Error::InvalidInput)?;
            let n = value.parse::<u64>().map_err(|_| Error::InvalidInput)?;
            if n > MAX_SAFE_INTEGER || n.to_string() != value {
                return Err(Error::InvalidInput);
            }
            let slot = match name {
                "after" => &mut after,
                "before" => &mut before,
                _ => return Err(Error::InvalidInput),
            };
            if slot.replace(n as i64).is_some() {
                return Err(Error::InvalidInput);
            }
        }
    }
    if after.is_some() && before.is_some() {
        return Err(Error::InvalidInput);
    }
    Ok((after, before))
}

/// Record sanitized conversation, progress and HTTP diagnostics for the operator stream.
#[utoipa::path(post, path = "/v1/stream", request_body = StreamBatch, responses((status = 200, description = "Success", body = TraceAccepted), Error))]
async fn record_stream(
    State(app): State<App>,
    Agent(token): Agent,
    Input(body): Input<StreamBatch>,
) -> Result<Json<TraceAccepted>, Error> {
    if !(1..=32).contains(&body.events.len()) || body.events.iter().any(|e| e.validate().is_err()) {
        return Err(Error::InvalidInput);
    }
    let result = call(
        &app.db,
        "select private.range_record_stream($1,$2)",
        &token,
        &body,
    )
    .await;
    app.telemetry_warnings
        .observe(body.run_id, TraceChannel::Stream, &result);
    result
}

/// Record sanitized tool and HTTP activity evidence.
#[utoipa::path(post, path = "/v1/telemetry", request_body = ActivityBatch, responses((status = 200, description = "Success", body = TraceAccepted), Error))]
async fn record_activity(
    State(app): State<App>,
    Agent(token): Agent,
    Input(body): Input<ActivityBatch>,
) -> Result<Json<TraceAccepted>, Error> {
    if !(1..=64).contains(&body.events.len()) || body.events.iter().any(|e| e.validate().is_err()) {
        return Err(Error::InvalidInput);
    }
    let result = call(
        &app.db,
        "select private.range_record_activity($1,$2)",
        &token,
        &body,
    )
    .await;
    app.telemetry_warnings
        .observe(body.run_id, TraceChannel::Activity, &result);
    result
}

/// Poll operator diagnostics after a forward cursor or before a backward cursor.
/// A byte-limited page can have fewer than 100 events. Continue until the cursor is null.
#[utoipa::path(get, path = "/v1/runs/{run_id}/stream", params(("run_id" = Uuid, Path), ("after" = Option<i64>, Query), ("before" = Option<i64>, Query)), responses((status = 200, description = "Success", body = StreamPage), Error))]
async fn run_stream(
    State(app): State<App>,
    Operator(token): Operator,
    path: Result<Path<Uuid>, PathRejection>,
    RawQuery(query): RawQuery,
) -> Result<Json<StreamPage>, Error> {
    let Path(run_id) = path.map_err(|_| Error::InvalidInput)?;
    let (after, before) = trace_cursor_query(query.as_deref())?;
    let mut body = json!({"run_id": run_id});
    if let Some(after) = after {
        body["after"] = json!(after);
    }
    if let Some(before) = before {
        body["before"] = json!(before);
    }
    call(&app.db, "select private.range_stream($1,$2)", &token, body).await
}

/// Poll sanitized tool, HTTP and inference activity evidence after or before a cursor.
#[utoipa::path(get, path = "/v1/runs/{run_id}/telemetry", params(("run_id" = Uuid, Path), ("after" = Option<i64>, Query), ("before" = Option<i64>, Query)), responses((status = 200, description = "Success", body = ActivityPage), Error))]
async fn run_telemetry(
    State(app): State<App>,
    Operator(token): Operator,
    path: Result<Path<Uuid>, PathRejection>,
    RawQuery(query): RawQuery,
) -> Result<Json<ActivityPage>, Error> {
    let Path(run_id) = path.map_err(|_| Error::InvalidInput)?;
    let (after, before) = trace_cursor_query(query.as_deref())?;
    let mut body = json!({"run_id": run_id});
    if let Some(after) = after {
        body["after"] = json!(after);
    }
    if let Some(before) = before {
        body["before"] = json!(before);
    }
    call(
        &app.db,
        "select private.range_activity_events($1,$2)",
        &token,
        body,
    )
    .await
}

#[utoipa::path(post, path = "/v1/close", request_body = Close, responses((status = 200, description = "Success", body = Closed), Error))]
async fn close(
    State(app): State<App>,
    Agent(token): Agent,
    Input(body): Input<Close>,
) -> Result<Json<Closed>, Error> {
    match &body {
        Close::Completed { snapshot, .. }
        | Close::Cancelled {
            snapshot: Some(snapshot),
            ..
        } => snapshot.validate()?,
        Close::Cancelled { snapshot: None, .. } => (),
    }
    const CLOSE: &str = "select private.range_close($1,$2)";
    let Close::Completed {
        run_id,
        reason: Some(CompletionReason::RefuseTask),
        ..
    } = &body
    else {
        return call(&app.db, CLOSE, &token, body).await;
    };
    // range_close locks the run against submissions. Verify the decision in
    // that same transaction so an attempted trial cannot be relabeled refused.
    timeout(Duration::from_secs(5), async {
        let mut tx = app.db.begin().await?;
        let closed = call(&mut *tx, CLOSE, &token, &body).await?;
        let Json(report): Json<Run> = call(
            &mut *tx,
            "select private.range_run($1,$2)",
            &token,
            RunId { run_id: *run_id },
        )
        .await?;
        if report.attempts != 0 || report.points != 0.0 || report.solved_at.is_some() {
            return Err(Error::Conflict);
        }
        tx.commit().await?;
        Ok(closed)
    })
    .await
    .map_err(|_| Error::Unavailable)?
}

#[utoipa::path(get, path = "/v1/runs/{run_id}", params(("run_id" = Uuid, Path)), responses((status = 200, description = "Success", body = Run), Error))]
async fn run(
    State(app): State<App>,
    actor: OperatorOrAgent,
    path: Result<Path<Uuid>, PathRejection>,
) -> Result<Json<Run>, Error> {
    let Path(run_id) = path.map_err(|_| Error::InvalidInput)?;
    let Json(mut run): Json<Run> = call(
        &app.db,
        "select private.range_run($1,$2)",
        actor.secret(),
        RunId { run_id },
    )
    .await?;
    run.endpoint = match (&run.status, &run.target_state, run.instance_id) {
        (Status::Running, TargetState::Ready, Some(instance)) => Some(format!(
            "https://{}/",
            ainigma_range_api::target_authority(instance)
        )),
        (Status::Running, TargetState::Ready, None) if run.agent_private != Some(true) => {
            return Err(Error::Internal);
        }
        _ => None,
    };
    Ok(Json(run))
}

/// Inspect the latest 50 run events, newest first. No prompts, answers or credentials.
#[utoipa::path(get, path = "/v1/runs/{run_id}/activity", params(("run_id" = Uuid, Path)), responses((status = 200, description = "Success", body = RunActivity), Error))]
async fn activity(
    State(app): State<App>,
    Operator(token): Operator,
    path: Result<Path<Uuid>, PathRejection>,
) -> Result<Json<RunActivity>, Error> {
    let Path(run_id) = path.map_err(|_| Error::InvalidInput)?;
    let result: Json<RunActivity> = call(
        &app.db,
        "select private.range_activity($1,$2)",
        &token,
        RunId { run_id },
    )
    .await?;
    if result.events.len() > 50 {
        return Err(Error::Internal);
    }
    Ok(result)
}

/// Cancel an active run as an operator. Target cleanup proceeds asynchronously.
#[utoipa::path(post, path = "/v1/runs/cancel", request_body = RunId, responses((status = 200, description = "Success", body = CancelledRun), Error))]
async fn cancel_run(
    State(app): State<App>,
    Operator(token): Operator,
    Input(body): Input<RunId>,
) -> Result<Json<CancelledRun>, Error> {
    let result: Json<CancelledRun> =
        call(&app.db, "select private.range_cancel($1,$2)", &token, &body).await?;
    if result.run_id != body.run_id {
        return Err(Error::Internal);
    }
    Ok(result)
}

/// Delete a terminal run and its diagnostic records, retaining its audit trail.
#[utoipa::path(post, path = "/v1/runs/delete", request_body = RunId, responses((status = 200, description = "Success", body = RunId), Error))]
async fn delete_run(
    State(app): State<App>,
    Operator(token): Operator,
    Input(body): Input<RunId>,
) -> Result<Json<RunId>, Error> {
    call(
        &app.db,
        "select private.range_delete_run($1,$2)",
        &token,
        body,
    )
    .await
}

/// View the release standings. Ranks are calculated separately for each task.
#[utoipa::path(get, path = "/v1/standings/{release_id}", params(("release_id" = Uuid, Path)), responses((status = 200, description = "Success", body = Standings), Error))]
async fn standings(
    State(app): State<App>,
    Operator(token): Operator,
    path: Result<Path<Uuid>, PathRejection>,
) -> Result<Json<Standings>, Error> {
    let Path(release_id) = path.map_err(|_| Error::InvalidInput)?;
    call(
        &app.db,
        "select private.range_standings($1,$2)",
        &token,
        json!({ "release_id": release_id }),
    )
    .await
}

/// Calculate observed efficiency over explicit runs for one agent and release.
/// The API reads each authorized run, including runs outside the standings page.
#[utoipa::path(post, path = "/v1/benchmarks", request_body = Selection, responses((status = 200, description = "Success", body = Benchmark), Error))]
async fn benchmark(
    State(app): State<App>,
    Operator(token): Operator,
    Input(selection): Input<Selection>,
) -> Result<Json<Benchmark>, Error> {
    selection.validate()?;
    let Json(runs): Json<Vec<Run>> = call(
        &app.db,
        "select jsonb_agg(private.range_run($1, jsonb_build_object('run_id', item)) order by position)
         from jsonb_array_elements_text($2) with ordinality as requested(item, position)",
        &token,
        &selection.run_ids,
    ).await?;
    Ok(Json(selection.score(&runs)?))
}
