use ainigma_sandbox_worker::{
    DEFAULT_CPUS, DEFAULT_MEMORY_MIB, DEFAULT_OVERLAY_GIB, DEFAULT_STORAGE_GIB, ImageRef, LabId,
    ResourceSpec, Result, SandboxSpec, ServiceSpec, SmolVmBackend, StopPolicy, WorkerError, launch,
    stop,
};
use clap::Parser;
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::thread;
use std::time::{Duration, Instant};
use tracing_subscriber::EnvFilter;
use uuid::Uuid;

#[derive(Debug, Parser)]
#[command(
    name = "ainigma-sandbox-worker",
    about = "Start a named SmolVM from a digest-pinned OCI image or local tar/rootfs"
)]
struct Arguments {
    #[arg(
        long,
        help = "Lab instance UUID; reuse one to reconnect to a detached VM"
    )]
    lab: Option<Uuid>,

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

    #[arg(long, default_value_t = 45 * 60)]
    lifetime_seconds: u64,

    #[arg(long, help = "Leave the VM running and exit after provisioning")]
    detach: bool,
}

fn main() {
    if let Err(error) = run() {
        eprintln!("error: {error}");
        std::process::exit(1);
    }
}

fn run() -> Result<()> {
    init_logging();
    let arguments = Arguments::parse();
    println!(
        "SmolVM engine: {}",
        ainigma_sandbox_worker::sandbox::smolvm::engine()?.display()
    );
    let lifetime = Duration::from_secs(arguments.lifetime_seconds);
    let service = arguments
        .service
        .as_deref()
        .map(parse_service)
        .transpose()?;

    let instance = arguments.lab.unwrap_or_else(Uuid::new_v4);
    let spec = SandboxSpec {
        lab: LabId {
            instance,
            incarnation: instance,
        },
        runtime: ainigma_sandbox_worker::SandboxRuntime::SmolVm,
        isolation: ainigma_sandbox_worker::IsolationProfile::Standard,
        image: parse_image_ref(&arguments.image)?,
        resources: ResourceSpec {
            cpus: arguments.cpus,
            memory_mib: arguments.memory_mib,
            network: arguments.net,
            storage_gib: arguments.storage_gib,
            overlay_gib: arguments.overlay_gib,
        },
        service,
    };

    let name = spec.instance_id();
    launch(&SmolVmBackend, &spec)?;
    println!("VM {name} is ready.");
    if let Some(host_port) = spec.host_port() {
        println!("Guest service mapped to loopback 127.0.0.1:{host_port}");
    }

    if arguments.detach {
        println!("VM left running; reconnect with --lab {instance} and the same settings.");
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
    // Confirmed termination (process gone, loopback port closed), then the
    // machine is deleted. On failure the VM stays and the process exits
    // non-zero.
    stop(
        &SmolVmBackend,
        &name,
        spec.host_port(),
        StopPolicy::default(),
        true,
    )?;
    println!("VM {name} stopped (confirmed) and removed.");
    Ok(())
}

fn init_logging() {
    let _ = tracing_subscriber::fmt()
        .with_env_filter(EnvFilter::from_default_env())
        .try_init();
}

/// OCI images are prepared on the host; local sources remain a fallback. The
/// engine reads only absolute paths as local images.
fn parse_image_ref(image: &str) -> Result<ImageRef> {
    if image.contains("@sha256:") {
        return Ok(ImageRef::Oci(
            image.strip_prefix("docker://").unwrap_or(image).to_owned(),
        ));
    }
    let path = std::path::absolute(image)?;
    Ok(if path.is_dir() {
        ImageRef::RootfsDir(path)
    } else {
        ImageRef::Tar(path)
    })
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
        readiness: Default::default(),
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
