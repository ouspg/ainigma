mod auth;
mod benchmark;
mod catalog;
mod chat;
mod compatible;
mod connection;
mod error;
mod evaluation;
mod files;
mod model;
mod plan;
mod routes;
mod subscription;
mod tool_calling;
mod ui;
mod vault;

use std::{
    env, net::SocketAddr, os::unix::fs::MetadataExt, path::PathBuf, sync::Arc, time::Duration,
};

use ainigma_range_api::{database, http, serve};
use reqwest::Url;
use sqlx::PgPool;
use tokio::{
    net::TcpListener,
    sync::Semaphore,
    time::{MissedTickBehavior, timeout},
};

#[derive(Clone)]
struct App {
    db: PgPool,
    auth: auth::Supabase,
    origin: String,
    catalog_file: Option<PathBuf>,
    catalog_access: connection::Access,
    compatible: compatible::Service,
    pricing: Arc<model::pricing::Pricing>,
    runner_token: Option<String>,
    runner_slots: evaluation::PolicyLimit,
    telemetry_warnings: Arc<evaluation::TelemetryWarnings>,
    provider_diagnostics: Arc<evaluation::ProviderDiagnostics>,
    maintenance_file: Option<PathBuf>,
    requests: Arc<Semaphore>,
}

fn maintenance_file() -> Result<Option<PathBuf>, &'static str> {
    let Some(path) = env::var_os("RANGE_MAINTENANCE_FILE").map(PathBuf::from) else {
        return Ok(None);
    };
    // The deployment service owns this directory. The API can only inspect it.
    if !path.is_absolute()
        || path.file_name().is_none()
        || !path
            .parent()
            .and_then(|dir| dir.symlink_metadata().ok())
            .is_some_and(|dir| dir.is_dir() && dir.uid() == 0 && dir.mode() & 0o022 == 0)
    {
        return Err("invalid RANGE_MAINTENANCE_FILE or unsafe parent directory");
    }
    Ok(Some(path))
}

fn origin(name: &str, default: &str) -> Result<String, &'static str> {
    let value = env::var(name).unwrap_or_else(|_| default.to_owned());
    let url = Url::parse(&value).map_err(|_| "invalid origin")?;
    let local = matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]"));
    if url.origin().ascii_serialization() != value
        || !(url.scheme() == "https" || (url.scheme() == "http" && local))
    {
        return Err("use a canonical HTTPS origin or a loopback HTTP origin");
    }
    Ok(value)
}

// One bounded batch at a time. Rechecking deadlines on every mutation makes
// this loop responsible only for eventual cleanup.
async fn expiry(app: &App) {
    let mut timer = tokio::time::interval(Duration::from_secs(2));
    timer.set_missed_tick_behavior(MissedTickBehavior::Skip);
    loop {
        timer.tick().await;
        app.provider_diagnostics.expire(std::time::Instant::now());
        let batch = sqlx::query_scalar::<_, i32>(
            "select private.range_expire() + private.range_runner_cleanup()",
        )
        .fetch_one(&app.db);
        if !matches!(timeout(Duration::from_secs(5), batch).await, Ok(Ok(_))) {
            tracing::warn!("range cleanup batch failed, retrying on next tick");
        }
    }
}

#[tokio::main]
async fn main() -> Result<(), &'static str> {
    let args: Vec<_> = env::args().skip(1).collect();
    if args == ["openapi"] {
        println!(
            "{}",
            routes::api()
                .1
                .to_pretty_json()
                .map_err(|_| "cannot serialize contract")?
        );
        return Ok(());
    }
    if args
        .first()
        .is_some_and(|arg| matches!(arg.as_str(), "plan" | "migrate-chatgpt"))
    {
        return vault::command(&args).await;
    }
    if !args.is_empty() {
        return Err("usage: ainigma-range-api [openapi | plan | migrate-chatgpt]");
    }
    tracing_subscriber::fmt()
        .with_env_filter("ainigma_range_api=info")
        .with_target(false)
        .init();
    let listen = env::var("RANGE_LISTEN")
        .unwrap_or_else(|_| "127.0.0.1:55400".into())
        .parse::<SocketAddr>()
        .map_err(|_| "invalid RANGE_LISTEN")?;
    if !listen.ip().is_loopback() {
        return Err("RANGE_LISTEN must be a loopback address");
    }
    let runner_slots = evaluation::runner_slots(env::var_os("RANGE_RUNNER_SLOTS").as_deref())?;
    let db = database().await?;
    let ui_origin = origin("RANGE_ORIGIN", "http://localhost:55400")?;
    let catalog_file = env::var_os("RANGE_CATALOG_FILE").map(PathBuf::from);
    let catalog_access = connection::Access::new(&db, &ui_origin, catalog_file.is_some())?;
    let allow_dev_endpoints = ui_origin.starts_with("http://");
    let runner_token = match env::var("RANGE_RUNNER_TOKEN") {
        Ok(value) if value.is_empty() => None,
        Ok(value) if ainigma_range_api::hex_digest(&value) => Some(value),
        Ok(_) => return Err("invalid RANGE_RUNNER_TOKEN"),
        Err(_) => None,
    };
    let app = App {
        auth: auth::Supabase::new(
            origin("RANGE_SUPABASE_URL", "http://127.0.0.1:55321")?,
            &env::var("RANGE_PUBLISHABLE_KEY").map_err(|_| "RANGE_PUBLISHABLE_KEY is required")?,
        )?,
        origin: ui_origin,
        catalog_file,
        compatible: compatible::Service::new(db.clone(), allow_dev_endpoints),
        pricing: Arc::default(),
        catalog_access,
        db,
        runner_token,
        runner_slots,
        telemetry_warnings: Arc::default(),
        provider_diagnostics: Arc::default(),
        maintenance_file: maintenance_file()?,
        requests: Arc::new(Semaphore::new(32)),
    };
    let listener = TcpListener::bind(listen)
        .await
        .map_err(|_| "cannot bind RANGE_LISTEN")?;
    tracing::info!(%listen, "range API listening");
    let ui = match env::var_os("RANGE_UI_DIR") {
        Some(dir) => {
            ui::load(std::path::Path::new(&dir)).map_err(|_| "invalid RANGE_UI_DIR build")?
        }
        None => axum::Router::new(),
    };
    let router = routes::router(app.clone(), ui);
    let result = tokio::select! {
        result = serve(listener, evaluation::EXECUTION.range_request_seconds.seconds(), |stream| http(stream, router.clone())) => result,
        _ = expiry(&app) => Err("expiry loop ended"),
    };
    app.catalog_access.drain().await?;
    result
}

#[cfg(test)]
mod tests;
