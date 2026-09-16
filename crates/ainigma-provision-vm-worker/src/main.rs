//! The provision-vm worker: the production entry (Phase 5).
//!
//! Service mode (the default): boot → `VmSupervisor` (loads the manifest)
//! → `recover()` → the main loop (Phase 5: no queue — the control loop
//! only; Phase 6: the pgmq long-poll is the wait, PostgREST the sink)
//! → graceful shutdown on SIGINT/SIGTERM/SIGHUP (`shutdown_all()` →
//! bounded drain → manifest flush).
//!
//! Read-only subcommands: `list`, `info <instance-id>` (the production
//! mutation path is the command source; the CLI never mutates).
//!
//! The first check in `main` is the `_boot-vm` re-exec delegation — the
//! boot subprocess is a re-exec of this binary; without it every VM boot
//! breaks.

use ainigma_provision_vm_worker::{
    Result, VmSupervisor, WorkerConfig, drain_shutdown, run_worker,
};
use clap::Parser;
use std::path::PathBuf;
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

const ABOUT: &str = "The provision-vm capability worker (service mode)";

#[derive(Debug, clap::Subcommand)]
enum Command {
    /// List the managed VMs (manifest state + a bounded liveness probe).
    List,
    /// Show one managed VM (record + a bounded liveness probe).
    Info {
        /// The instance id.
        instance_id: String,
    },
}

#[derive(Debug, clap::Parser)]
#[command(name = "ainigma-provision-vm-worker", about = ABOUT)]
struct Arguments {
    #[command(subcommand)]
    command: Option<Command>,
}

fn main() {
    if is_boot_subprocess() {
        init_logging();
        if let Err(error) = run_boot_subprocess() {
            eprintln!("Error: {error}");
            std::process::exit(1);
        }
        return;
    }

    if let Err(error) = run() {
        eprintln!("error: {error}");
        std::process::exit(1);
    }
}

fn run() -> Result<()> {
    smolvm::process::apply_system_data_root(false);
    init_logging();
    let arguments = Arguments::parse();
    match arguments.command {
        Some(Command::List) => list(),
        Some(Command::Info { instance_id }) => info(&instance_id),
        None => service(),
    }
}

/// Service mode: the worker's main loop.
fn service() -> Result<()> {
    let config = WorkerConfig::from_env();
    let mut supervisor = VmSupervisor::production_with_config(config.supervisor.clone())?;

    // Reconcile with the host: re-adopt running VMs, resolve the
    // in-flight states a previous worker death left behind.
    let report = supervisor.recover()?;
    if !report.readopted.is_empty()
        || !report.quarantined.is_empty()
        || !report.confirmed_gone.is_empty()
    {
        println!(
            "recover: re-adopted {}, quarantined {}, confirmed gone {}",
            report.readopted.len(),
            report.quarantined.len(),
            report.confirmed_gone.len()
        );
    }

    let shutdown = Arc::new(AtomicBool::new(false));
    let shutdown_for_handler = Arc::clone(&shutdown);
    ctrlc::set_handler(move || {
        shutdown_for_handler.store(true, Ordering::SeqCst);
    })
    .map_err(|error| ainigma_provision_vm_worker::WorkerError::SignalHandler(error.to_string()))?;
    println!("worker {id} up (tick {tick}s); SIGINT/SIGTERM for a graceful shutdown",
        id = config.host_id,
        tick = config.tick_interval.as_secs()
    );

    // Phase 5: no command source (the control loop only) and no state
    // sink (the local manifest is the durable state). Phase 6: the pgmq
    // `CommandSource` and the PostgREST `StateSink` drop in here.
    let mut source = ainigma_provision_vm_worker::NoCommandSource;
    let mut sink = ainigma_provision_vm_worker::NoopStateSink;
    run_worker(&mut supervisor, &mut source, &mut sink, &config, &shutdown);

    // Graceful shutdown: stop everything, drain the in-flight stop ops
    // (bounded), the manifest is flushed by the last poll_completions.
    println!("shutting down (drain bounded to {}s)", config.shutdown_drain_timeout.as_secs());
    drain_shutdown(&mut supervisor, config.shutdown_drain_timeout);
    println!("worker stopped");
    Ok(())
}

/// Read-only: the manifest state + a bounded liveness probe per record.
fn list() -> Result<()> {
    let supervisor = VmSupervisor::production()?;
    let records = supervisor.list();
    if records.is_empty() {
        println!("no managed VMs");
        return Ok(());
    }
    for record in &records {
        let alive = supervisor
            .info(record.instance_id())
            .map(|info| info.alive)
            .unwrap_or(false);
        println!(
            "{:<24} {:<10} inc {:>3}  port {:<6} alive: {}",
            record.instance_id(),
            format!("{:?}", record.state).to_lowercase(),
            record.incarnation,
            record
                .host_port()
                .map(|port| port.to_string())
                .unwrap_or_else(|| "-".to_string()),
            alive
        );
    }
    Ok(())
}

/// Read-only: one record + a bounded liveness probe.
fn info(instance_id: &str) -> Result<()> {
    let supervisor = VmSupervisor::production()?;
    let id = ainigma_provision_vm_worker::InstanceId::from(instance_id);
    let Some(info) = supervisor.info(&id) else {
        eprintln!("VM {id} was not found in the fleet registry");
        std::process::exit(1);
    };
    let record = &info.record;
    println!("instance:   {}", record.instance_id());
    println!("assignment: {}", record.spec.assignment_id);
    println!("state:      {:?}", record.state);
    println!("incarnation: {}", record.incarnation);
    println!("alive:      {}", info.alive);
    if let Some(port) = record.host_port() {
        println!("host port:  {port}");
    }
    let deadline = record.effective_deadline();
    let remaining = deadline
        .duration_since(std::time::SystemTime::now())
        .map(|remaining| format!("in {}s", remaining.as_secs()))
        .unwrap_or_else(|_| "passed".to_string());
    println!("deadline:   {remaining}");
    Ok(())
}

fn is_boot_subprocess() -> bool {
    std::env::args_os().nth(1).as_deref() == Some(std::ffi::OsStr::new("_boot-vm"))
}

fn run_boot_subprocess() -> smolvm::Result<()> {
    let config = std::env::args_os()
        .nth(2)
        .ok_or_else(|| smolvm::Error::config("boot VM", "missing boot configuration path"))?;
    smolvm::internal_boot::run(PathBuf::from(config))
}

fn init_logging() {
    let _ = tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .try_init();
}

#[cfg(test)]
mod tests {
    use clap::Parser;
    use super::*;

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
        let arguments =
            Arguments::try_parse_from(["worker", "info", "vm-1"]).expect("parse");
        assert!(matches!(
            arguments.command,
            Some(Command::Info { instance_id }) if instance_id == "vm-1"
        ));
    }

    #[test]
    fn an_unknown_subcommand_fails() {
        let arguments = Arguments::try_parse_from(["worker", "stop", "vm-1"]);
        assert!(arguments.is_err(), "the CLI is read-only: no mutation subcommands");
    }
}
