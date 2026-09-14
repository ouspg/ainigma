use ainigma_provision_vm_worker::{
    DEFAULT_CPUS, DEFAULT_LIFETIME, DEFAULT_MEMORY_MIB, DEFAULT_OVERLAY_GIB, DEFAULT_STORAGE_GIB,
    ProvisionedVm, ResourceSpec, Result, ShellServiceSpec, VmSpec, default_socket_path,
};
use clap::Parser;
use std::path::PathBuf;
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::thread;
use std::time::{Duration, Instant};
use tracing_subscriber::EnvFilter;

#[derive(Debug, Parser)]
#[command(
    name = "ainigma-provision-vm-worker",
    about = "Start a named Alpine SmolVM and expose a shell over a Unix socket"
)]
struct Arguments {
    #[arg(long, default_value = "ainigma-shell-demo")]
    name: String,

    #[arg(long, default_value = "alpine:3.22")]
    image: String,

    #[arg(long, default_value_t = DEFAULT_CPUS)]
    cpus: u8,

    #[arg(long, default_value_t = DEFAULT_MEMORY_MIB)]
    memory_mib: u32,

    #[arg(long, default_value_t = DEFAULT_STORAGE_GIB)]
    storage_gib: u64,

    #[arg(long, default_value_t = DEFAULT_OVERLAY_GIB)]
    overlay_gib: u64,

    #[arg(long, help = "Give the Alpine workload outbound network access")]
    net: bool,

    #[arg(long, help = "Host Unix socket path")]
    socket: Option<PathBuf>,

    #[arg(long, default_value = "/bin/sh")]
    shell: PathBuf,

    #[arg(long, help = "Allocate a PTY for each shell connection")]
    tty: bool,

    #[arg(long, default_value_t = DEFAULT_LIFETIME.as_secs())]
    lifetime_seconds: u64,

    #[arg(long, help = "Leave the VM running and exit after provisioning")]
    detach: bool,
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
    let lifetime = Duration::from_secs(arguments.lifetime_seconds);
    let host_socket = arguments
        .socket
        .unwrap_or_else(|| default_socket_path(&arguments.name));

    let spec = VmSpec {
        name: arguments.name,
        image: arguments.image,
        resources: ResourceSpec {
            cpus: arguments.cpus,
            memory_mib: arguments.memory_mib,
            network: arguments.net,
            storage_gib: arguments.storage_gib,
            overlay_gib: arguments.overlay_gib,
        },
        shell_service: ShellServiceSpec {
            host_socket,
            shell_path: arguments.shell,
            tty: arguments.tty,
        },
        lifetime,
    };

    let vm = ProvisionedVm::start(spec)?;
    println!("VM {} is ready.", vm.name());
    println!("Host shell socket: {}", vm.host_socket().display());
    println!("Connect with: nc -U {}", vm.host_socket().display());
    if vm.reused_existing_vm() {
        println!("The existing named VM was reused.");
    }

    if arguments.detach {
        vm.detach();
        println!("VM detached; reconnect with the same name and resource settings.");
        return Ok(());
    }

    let interrupted = Arc::new(AtomicBool::new(false));
    let interrupted_for_handler = Arc::clone(&interrupted);
    ctrlc::set_handler(move || {
        interrupted_for_handler.store(true, Ordering::SeqCst);
    })
    .map_err(|error| ainigma_provision_vm_worker::WorkerError::SignalHandler(error.to_string()))?;

    let deadline = Instant::now() + lifetime;
    while !interrupted.load(Ordering::SeqCst) && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(250));
    }

    if interrupted.load(Ordering::SeqCst) {
        println!("Stopping VM after Ctrl-C.");
    } else {
        println!("Stopping VM after its lifetime expired.");
    }
    vm.stop()?;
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
        .with_env_filter(EnvFilter::from_default_env())
        .try_init();
}
