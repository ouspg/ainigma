//! The sandbox worker production entry.
//!
//! Service mode (the default): boot → direct PostgreSQL coordinator → one
//! synchronous `SandboxSupervisor` thread.  PostgreSQL notifications wake the
//! coordinator, while fenced RPCs and PGMQ remain the durable authority.
//!
//! Read-only subcommands: `list`, `info <instance-id>`, which read the
//! engine's own record (the production mutation path is the database
//! coordinator; the CLI never mutates).

use ainigma_sandbox_worker::{
    DatabaseWorkerConfig, ListedSandbox, Result, SandboxRuntime, SupervisorConfig, WorkerError,
    backend_for, run_database_worker,
};
use clap::Parser;
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

const ABOUT: &str = "The sandbox capability worker (service mode)";

#[derive(Debug, clap::Subcommand)]
enum Command {
    /// List the worker-owned sandboxes, as the engine records them.
    List,
    /// Show one worker-owned sandbox, as the engine records it.
    Info {
        /// The instance id.
        instance_id: String,
    },
}

#[derive(Debug, clap::Parser)]
#[command(name = "ainigma-sandbox-worker", about = ABOUT)]
struct Arguments {
    #[command(subcommand)]
    command: Option<Command>,
}

fn main() {
    // A missing or incompatible SmolVM engine stops the worker here, before it
    // claims work. This runs before Tokio starts: a first-use fetch blocks.
    #[cfg(feature = "smolvm")]
    if std::env::var("AINIGMA_SANDBOX_RUNTIME").as_deref() == Ok("smolvm") {
        match ainigma_sandbox_worker::sandbox::smolvm::engine() {
            Ok(engine) => println!("SmolVM engine: {}", engine.display()),
            Err(error) => {
                eprintln!("error: {error}");
                std::process::exit(1);
            }
        }
    }
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .expect("create Tokio runtime for the sandbox worker service");
    if let Err(error) = runtime.block_on(run()) {
        eprintln!("error: {error}");
        std::process::exit(1);
    }
}

async fn run() -> Result<()> {
    init_logging();
    let arguments = Arguments::parse();
    match arguments.command {
        Some(Command::List) => list(),
        Some(Command::Info { instance_id }) => info(&instance_id),
        None => service().await,
    }
}

/// Service mode: the worker's main loop.
async fn service() -> Result<()> {
    let database =
        DatabaseWorkerConfig::from_env(SupervisorConfig::default()).map_err(|error| {
            WorkerError::DatabaseWorker {
                detail: error.to_string(),
            }
        })?;

    let shutdown = Arc::new(AtomicBool::new(false));
    let shutdown_for_handler = Arc::clone(&shutdown);
    ctrlc::set_handler(move || {
        shutdown_for_handler.store(true, Ordering::SeqCst);
    })
    .map_err(|error| ainigma_sandbox_worker::WorkerError::SignalHandler(error.to_string()))?;
    println!(
        "worker up; PostgreSQL LISTEN is the primary wake-up, with a durable fallback claim pass; SIGINT/SIGTERM leaves running sandboxes for the next worker process"
    );
    run_database_worker(database, shutdown)
        .await
        .map_err(|error| WorkerError::DatabaseWorker {
            detail: error.to_string(),
        })?;
    println!("worker stopped; the next worker process adopts the running sandboxes");
    Ok(())
}

/// The engine's record of every worker-owned sandbox.
fn listed() -> Result<Vec<ListedSandbox>> {
    let runtime = match std::env::var("AINIGMA_SANDBOX_RUNTIME") {
        Ok(runtime) => runtime.parse()?,
        Err(_) => SandboxRuntime::default(),
    };
    backend_for(runtime).list()
}

/// Read-only: every worker-owned sandbox.
fn list() -> Result<()> {
    let sandboxes = listed()?;
    if sandboxes.is_empty() {
        println!("no managed sandboxes");
        return Ok(());
    }
    for sandbox in &sandboxes {
        println!(
            "{:<41} {:<8} port {:<6} lab {}",
            sandbox.name,
            running_label(sandbox.running),
            sandbox
                .spec
                .as_ref()
                .and_then(|spec| spec.host_port())
                .map(|port| port.to_string())
                .unwrap_or_else(|| "-".to_string()),
            sandbox
                .spec
                .as_ref()
                .map(|spec| format!("{} ({})", spec.lab.instance, spec.lab.incarnation))
                .unwrap_or_else(|| "unreadable".to_string()),
        );
    }
    Ok(())
}

/// Read-only: one worker-owned sandbox.
fn info(instance_id: &str) -> Result<()> {
    let Some(sandbox) = listed()?
        .into_iter()
        .find(|sandbox| sandbox.name.as_str() == instance_id)
    else {
        eprintln!("sandbox {instance_id} is not a worker-owned sandbox of this engine");
        std::process::exit(1);
    };
    println!("sandbox:     {}", sandbox.name);
    println!("running:     {}", running_label(sandbox.running));
    match &sandbox.spec {
        Some(spec) => {
            println!("lab:         {}", spec.lab.instance);
            println!("incarnation: {}", spec.lab.incarnation);
            if let Some(port) = spec.host_port() {
                println!("host port:   {port}");
            }
        }
        None => println!("spec:        unreadable (made by an older worker)"),
    }
    Ok(())
}

fn running_label(running: Option<bool>) -> &'static str {
    match running {
        Some(true) => "running",
        Some(false) => "stopped",
        None => "unknown",
    }
}

fn init_logging() {
    let _ = tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .try_init();
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::Parser;

    #[test]
    fn no_arguments_is_service_mode() {
        let arguments = Arguments::try_parse_from(["worker"]).expect("parse");
        assert!(arguments.command.is_none());
    }

    #[test]
    fn list_subcommand_parses() {
        let arguments = Arguments::try_parse_from(["worker", "list"]).expect("parse");
        assert!(matches!(arguments.command, Some(Command::List)));
    }

    #[test]
    fn info_subcommand_parses() {
        let arguments = Arguments::try_parse_from(["worker", "info", "vm-1"]).expect("parse");
        assert!(matches!(
            arguments.command,
            Some(Command::Info { instance_id }) if instance_id == "vm-1"
        ));
    }

    #[test]
    fn an_unknown_subcommand_fails() {
        let arguments = Arguments::try_parse_from(["worker", "stop", "vm-1"]);
        assert!(
            arguments.is_err(),
            "the CLI is read-only: no mutation subcommands"
        );
    }
}
