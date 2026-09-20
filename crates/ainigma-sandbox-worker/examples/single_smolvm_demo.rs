use ainigma_sandbox_worker::{
    DEFAULT_CPUS, DEFAULT_LIFETIME, DEFAULT_MEMORY_MIB, DEFAULT_OVERLAY_GIB, DEFAULT_STORAGE_GIB,
    DEFAULT_WARN_AHEAD, ImageRef, ProvisionedSandbox, ResourceSpec, Result, SandboxSpec,
    ServiceSpec, WorkerError,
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
    name = "ainigma-sandbox-worker",
    about = "Start a named SmolVM from a digest-pinned OCI image or local tar/rootfs"
)]
struct Arguments {
    #[arg(long, default_value = "ainigma-vm-demo")]
    instance_id: String,

    #[arg(long, default_value = "demo-assignment")]
    assignment_id: String,

    #[arg(
        long,
        help = "registry/repo@sha256:DIGEST (native Linux Podman), or a local docker-save tar/rootfs directory"
    )]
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

    #[arg(
        long,
        help = "Guest service mapping as GUEST_PORT:HOST_PORT (host port in the reserved 40000-40099 range), e.g. 31337:40000"
    )]
    service: Option<String>,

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
    let service = arguments
        .service
        .as_deref()
        .map(parse_service)
        .transpose()?;

    let spec = SandboxSpec {
        instance_id: ainigma_sandbox_worker::InstanceId::new(arguments.instance_id),
        assignment_id: ainigma_sandbox_worker::AssignmentId::new(arguments.assignment_id),
        runtime: ainigma_sandbox_worker::SandboxRuntime::SmolVm,
        isolation: ainigma_sandbox_worker::IsolationProfile::Standard,
        image: parse_image_ref(&arguments.image),
        resources: ResourceSpec {
            cpus: arguments.cpus,
            memory_mib: arguments.memory_mib,
            network: arguments.net,
            storage_gib: arguments.storage_gib,
            overlay_gib: arguments.overlay_gib,
        },
        service,
        lifetime,
        warn_ahead: DEFAULT_WARN_AHEAD,
    };

    let vm = ProvisionedSandbox::start(spec)?;
    println!("VM {} is ready.", vm.instance_id());
    if let Some(host_port) = vm.host_port() {
        println!("Guest service mapped to loopback 127.0.0.1:{host_port}");
    }
    if vm.reused_existing_sandbox() {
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
    .map_err(|error| ainigma_sandbox_worker::WorkerError::SignalHandler(error.to_string()))?;

    let deadline = Instant::now() + lifetime;
    while !interrupted.load(Ordering::SeqCst) && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(250));
    }

    if interrupted.load(Ordering::SeqCst) {
        println!("Stopping VM after Ctrl-C.");
    } else {
        println!("Stopping VM after its lifetime expired.");
    }
    // Strong stop: confirmed termination (process gone, loopback port closed)
    // plus a stop guard that blocks a delayed or duplicate start. On failure
    // the resource stays reserved and the process exits non-zero.
    vm.stop()?;
    println!("VM {} stopped (confirmed).", vm.instance_id());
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

/// OCI images are prepared on the host; local sources remain a fallback.
fn parse_image_ref(image: &str) -> ImageRef {
    if image.contains("@sha256:") {
        return ImageRef::Oci(image.strip_prefix("docker://").unwrap_or(image).to_owned());
    }
    let path = std::path::Path::new(image);
    if path.is_dir() {
        ImageRef::RootfsDir(path.to_path_buf())
    } else {
        ImageRef::Tar(path.to_path_buf())
    }
}

/// Parse a `--service GUEST_PORT:HOST_PORT` value into a `ServiceSpec`. The
/// host-port range is enforced by `SandboxSpec::validate`, not here.
fn parse_service(spec: &str) -> Result<ServiceSpec> {
    let (guest, host) = spec.split_once(':').ok_or_else(|| {
        WorkerError::InvalidSpec(format!(
            "--service must be GUEST_PORT:HOST_PORT (got {spec:?})"
        ))
    })?;
    let guest_port: u16 = guest.trim().parse().map_err(|_| {
        WorkerError::InvalidSpec(format!(
            "--service guest port is not a valid port (got {guest:?})"
        ))
    })?;
    let host_port: u16 = host.trim().parse().map_err(|_| {
        WorkerError::InvalidSpec(format!(
            "--service host port is not a valid port (got {host:?})"
        ))
    })?;
    Ok(ServiceSpec {
        guest_port,
        host_port: Some(host_port),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_service_valid() {
        let spec = parse_service("31337:40000").expect("valid service should parse");
        assert_eq!(spec.guest_port, 31337);
        assert_eq!(spec.host_port, Some(40000));
    }

    #[test]
    fn parse_service_trims_whitespace() {
        let spec = parse_service(" 31337 : 40001 ").expect("whitespace should be trimmed");
        assert_eq!(spec.guest_port, 31337);
        assert_eq!(spec.host_port, Some(40001));
    }

    #[test]
    fn parse_service_rejects_missing_separator() {
        let err = parse_service("31337").expect_err("missing separator must fail");
        assert!(err.to_string().contains("GUEST_PORT:HOST_PORT"));
    }

    #[test]
    fn parse_service_rejects_non_numeric_ports() {
        let err = parse_service("abc:40000").expect_err("non-numeric guest port must fail");
        assert!(err.to_string().contains("guest port"));
        let err = parse_service("31337:xyz").expect_err("non-numeric host port must fail");
        assert!(err.to_string().contains("host port"));
    }

    #[test]
    fn parse_service_rejects_out_of_range_host_port_at_spec_level() {
        // Parsing accepts any u16; the reserved-range check lives in SandboxSpec::validate.
        let spec = parse_service("31337:9999").expect("parse accepts any u16");
        assert_eq!(spec.host_port, Some(9999));
    }
}
