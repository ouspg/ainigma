use std::{fs::OpenOptions, io::Write, os::unix::fs::OpenOptionsExt, path::PathBuf};

use ainigma_range_proxy::{
    ca::ProxyAuthority,
    config::ProxyConfig,
    connector::build_connector,
    event::{EventSink, spawn_writer, write_ready},
    handler::ScopedHandler,
    routes::Routes,
};
use clap::Parser;
use hudsucker::Proxy;
use tokio::{net::TcpListener, sync::mpsc};
use tracing_subscriber::EnvFilter;

// Completion events can each carry a bounded HTTP exchange.
const EVENT_QUEUE: usize = 256;

#[derive(Parser)]
#[command(name = "ainigma-range-proxy")]
struct Arguments {
    /// Private JSON configuration written by the runner.
    #[arg(long)]
    config: PathBuf,
}

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt()
        .with_writer(std::io::stderr)
        // Dependency spans can contain raw request URIs. Keep their logs off:
        // proxy observations leave only through the sanitized event protocol.
        .with_env_filter(EnvFilter::new(
            "ainigma_range_proxy=info,hudsucker=off,hyper=off,hyper_util=off,rustls=off,tokio=off",
        ))
        .init();
    if let Err(error) = run().await {
        eprintln!("ainigma-range-proxy: {error}");
        std::process::exit(1);
    }
}

async fn run() -> Result<(), Box<dyn std::error::Error>> {
    let arguments = Arguments::parse();
    let raw = std::fs::read(&arguments.config)?;
    let config: ProxyConfig = serde_json::from_slice(&raw)?;
    let config = config.validate()?;

    let upstream = tokio::net::lookup_host((
        config.target_upstream_host.as_str(),
        config.target_upstream_port,
    ))
    .await?
    .collect::<Vec<_>>();
    if upstream.is_empty() {
        return Err("target upstream did not resolve".into());
    }

    let generated = ProxyAuthority::generate()?;
    write_private(&config.ca_cert_path, generated.cert_pem.as_bytes())?;

    let (tx, rx) = mpsc::channel(EVENT_QUEUE);
    let sink = EventSink::new(tx);
    let handler = ScopedHandler::new(Routes::from_config(&config), &config.ticket, sink)
        .with_ticket_path(arguments.config.with_file_name("ticket"));
    let connector = build_connector(&config, upstream)?;
    let listener = TcpListener::bind(config.listen).await?;
    let listen = listener.local_addr()?.to_string();

    // The runner waits for this exact record before starting the harness.
    write_ready(&listen).await?;
    let writer = spawn_writer(rx);

    let (shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel();
    tokio::spawn(async move {
        #[cfg(unix)]
        {
            use tokio::signal::unix::{SignalKind, signal};
            let mut interrupt =
                signal(SignalKind::interrupt()).expect("can install SIGINT handler");
            let mut terminate =
                signal(SignalKind::terminate()).expect("can install SIGTERM handler");
            tokio::select! {
                _ = interrupt.recv() => {}
                _ = terminate.recv() => {}
            }
        }
        #[cfg(not(unix))]
        {
            let _ = tokio::signal::ctrl_c().await;
        }
        let _ = shutdown_tx.send(());
    });

    let proxy = Proxy::builder()
        .with_listener(listener)
        .with_ca(generated.authority)
        .with_http_connector(connector)
        .with_http_handler(handler)
        .with_graceful_shutdown(async {
            let _ = shutdown_rx.await;
        })
        .build()?;
    let result = proxy.start().await;

    // Dropping the proxy releases all handler clones and closes the event
    // channel, allowing the writer to drain before exit.
    let written = writer.await;
    result?;
    written??;
    Ok(())
}

fn write_private(path: &PathBuf, contents: &[u8]) -> std::io::Result<()> {
    let mut file = OpenOptions::new()
        .create(true)
        .truncate(true)
        .write(true)
        .mode(0o600)
        .open(path)?;
    file.write_all(contents)?;
    file.sync_all()
}
