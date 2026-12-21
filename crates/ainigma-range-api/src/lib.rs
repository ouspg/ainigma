pub mod policy;

use std::{env, time::Duration};

use axum::{
    Router,
    http::{HeaderMap, StatusCode},
};
use hyper::server::conn::http1;
use hyper_util::{
    rt::{TokioIo, TokioTimer},
    service::TowerToHyperService,
};
use sqlx::{
    ConnectOptions, PgPool,
    postgres::{PgConnectOptions, PgPoolOptions, PgSslMode},
};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    net::{TcpListener, TcpStream},
    task::JoinSet,
    time::timeout,
};

pub const COOKIE: &str = "__Host-range_session";
pub const REFRESH_COOKIE: &str = "__Host-range_refresh";

pub fn target_authority(instance: uuid::Uuid) -> String {
    format!("{instance}.targets.test:55401")
}

pub fn single<'a>(headers: &'a HeaderMap, name: &str) -> Result<Option<&'a str>, StatusCode> {
    let mut values = headers.get_all(name).iter();
    let value = values
        .next()
        .map(|value| value.to_str().map_err(|_| StatusCode::BAD_REQUEST))
        .transpose()?;
    if values.next().is_some() {
        return Err(StatusCode::BAD_REQUEST);
    }
    Ok(value)
}

pub fn hex_digest(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

pub async fn database() -> Result<PgPool, &'static str> {
    let mut options = env::var("RANGE_DATABASE_URL")
        .map_err(|_| "missing database URL")?
        .parse::<PgConnectOptions>()
        .map_err(|_| "invalid database URL")?
        .disable_statement_logging();
    if !matches!(options.get_host(), "127.0.0.1" | "::1" | "localhost") {
        options = options.ssl_mode(PgSslMode::VerifyFull);
    }
    PgPoolOptions::new()
        .max_connections(8)
        .acquire_timeout(Duration::from_secs(2))
        .after_connect(move |conn, _| Box::pin(async move {
            let restricted = sqlx::query_scalar::<_, bool>(
                "select not (rolsuper or rolcreaterole or rolcreatedb or rolreplication or rolbypassrls)
                    and not exists (
                      select from pg_roles other
                      where other.rolname <> session_user and other.rolname <> $1
                      and pg_has_role(session_user, other.oid, 'MEMBER')
                    )
                 from pg_roles where rolname = session_user"
            ).bind("ainigma_range_api").fetch_one(&mut *conn).await?;
            if !restricted {
                return Err(sqlx::Error::Protocol("unsafe database login".into()));
            }
            sqlx::query("set role ainigma_range_api").execute(&mut *conn).await?;
            sqlx::raw_sql("set statement_timeout = '3s'; set lock_timeout = '2s'; set log_parameter_max_length_on_error = 0")
                .execute(conn).await?;
            Ok(())
        }))
        .connect_with(options).await.map_err(|_| "range database unavailable or unsafe login")
}

pub async fn http(stream: impl AsyncRead + AsyncWrite + Unpin, router: Router) {
    let result = http1::Builder::new()
        .timer(TokioTimer::new())
        .header_read_timeout(Duration::from_secs(3))
        .max_buf_size(32 * 1024)
        .max_headers(64)
        .keep_alive(false)
        .serve_connection(TokioIo::new(stream), TowerToHyperService::new(router))
        .await;
    if result.is_err() {
        tracing::debug!("HTTP connection did not finish");
    }
}

pub async fn serve<F, Fut>(
    listener: TcpListener,
    lifetime: Duration,
    handler: F,
) -> Result<(), &'static str>
where
    F: Fn(TcpStream) -> Fut,
    Fut: Future<Output = ()> + Send + 'static,
{
    let mut tasks = JoinSet::new();
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        .map_err(|_| "cannot register termination handler")?;
    loop {
        tokio::select! {
            _ = tokio::signal::ctrl_c() => break,
            _ = term.recv() => break,
            done = tasks.join_next(), if !tasks.is_empty() => {
                if matches!(done, Some(Err(_))) {
                    tracing::error!("HTTP task failed");
                }
            }
            accepted = listener.accept(), if tasks.len() < 64 => {
                let (stream, _) = accepted.map_err(|_| "cannot accept connection")?;
                let connection = handler(stream);
                tasks.spawn(async move {
                    if timeout(lifetime, connection).await.is_err() {
                        tracing::debug!("HTTP connection timed out");
                    }
                });
            }
        }
    }
    drop(listener);
    if timeout(lifetime, async {
        while let Some(done) = tasks.join_next().await {
            if done.is_err() {
                tracing::error!("HTTP task failed during shutdown");
            }
        }
    })
    .await
    .is_err()
    {
        tracing::warn!("shutdown deadline reached");
    }
    Ok(())
}
