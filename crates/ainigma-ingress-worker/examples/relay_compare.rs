#[cfg(all(target_os = "linux", feature = "splice-prototype"))]
mod linux {
    use std::{fs, io, time::Duration};

    use ainigma_ingress_worker::{
        relay::{RelayAuthorization, RelayCloseReason, RelayMeter, relay_buffered_metered},
        splice::relay_splice_tcp_unix,
    };
    use clap::{Parser, ValueEnum};
    use rustix::time::{ClockId, clock_gettime};
    use serde::Serialize;
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::{TcpListener, TcpStream, UnixStream},
        sync::watch,
        task::{JoinHandle, JoinSet},
        time::Instant,
    };

    const BUFFER_SIZE: usize = 16 * 1024;

    #[derive(Clone, Copy, Debug, Serialize, ValueEnum)]
    #[serde(rename_all = "snake_case")]
    enum Backend {
        Direct,
        Buffered,
        Splice,
    }

    #[derive(Clone, Copy, Debug, Serialize, ValueEnum)]
    #[serde(rename_all = "snake_case")]
    enum Workload {
        Bulk,
        Interactive,
        Idle,
        Churn,
    }

    #[derive(Debug, Parser)]
    #[command(about = "Compare direct TCP, buffered Tokio, and Tokio plus splice")]
    struct Args {
        #[arg(long, value_enum)]
        backend: Backend,
        #[arg(long, value_enum)]
        workload: Workload,
        #[arg(long, default_value_t = 5)]
        iterations: usize,
        #[arg(long, default_value_t = 4)]
        concurrency: usize,
        #[arg(long, default_value_t = 64 * 1024 * 1024)]
        bytes: usize,
        #[arg(long, default_value_t = 10_000)]
        exchanges: usize,
        #[arg(long, default_value_t = 1_000)]
        sessions: usize,
        #[arg(long, default_value_t = 1_000)]
        idle_millis: u64,
    }

    #[derive(Serialize)]
    struct ResultRow {
        backend: Backend,
        workload: Workload,
        iterations: usize,
        concurrency: usize,
        operations: usize,
        bytes: u64,
        wall_ms: f64,
        cpu_ms: f64,
        cpu_per_wall: f64,
        throughput_mib_s: Option<f64>,
        p50_us: Option<u64>,
        p99_us: Option<u64>,
        peak_rss_kib: Option<u64>,
        fd_delta: isize,
        kernel: String,
    }

    struct Sample {
        bytes: u64,
        operations: usize,
        latencies_us: Vec<u64>,
    }

    pub async fn run() -> Result<(), Box<dyn std::error::Error>> {
        let args = Args::parse();
        if args.iterations == 0 || args.concurrency == 0 || args.idle_millis == 0 {
            return Err("iterations, concurrency, and idle-millis must be positive".into());
        }

        // One unmeasured pass faults in code and establishes runtime resources.
        let _ = sample(&args, true).await?;
        let fds_before = fd_count()?;
        let cpu_started = process_cpu_seconds();
        let wall_started = Instant::now();
        let mut measured = Sample {
            bytes: 0,
            operations: 0,
            latencies_us: Vec::new(),
        };
        for _ in 0..args.iterations {
            let next = sample(&args, false).await?;
            measured.bytes += next.bytes;
            measured.operations += next.operations;
            measured.latencies_us.extend(next.latencies_us);
        }
        let wall_seconds = wall_started.elapsed().as_secs_f64();
        let cpu_seconds = process_cpu_seconds() - cpu_started;
        measured.latencies_us.sort_unstable();
        let p50_us = percentile(&measured.latencies_us, 50);
        let p99_us = percentile(&measured.latencies_us, 99);
        let fds_after = fd_count()?;
        let row = ResultRow {
            backend: args.backend,
            workload: args.workload,
            iterations: args.iterations,
            concurrency: args.concurrency,
            operations: measured.operations,
            bytes: measured.bytes,
            wall_ms: wall_seconds * 1_000.0,
            cpu_ms: cpu_seconds * 1_000.0,
            cpu_per_wall: cpu_seconds / wall_seconds,
            throughput_mib_s: (measured.bytes != 0)
                .then_some(measured.bytes as f64 / (1024.0 * 1024.0) / wall_seconds),
            p50_us,
            p99_us,
            peak_rss_kib: peak_rss_kib(),
            fd_delta: fds_after as isize - fds_before as isize,
            kernel: fs::read_to_string("/proc/sys/kernel/osrelease")?
                .trim()
                .to_owned(),
        };
        println!("{}", serde_json::to_string(&row)?);
        Ok(())
    }

    async fn sample(args: &Args, warmup: bool) -> io::Result<Sample> {
        match args.workload {
            Workload::Bulk => {
                let bytes = if warmup {
                    args.bytes.min(1024 * 1024)
                } else {
                    args.bytes
                };
                let mut tasks = JoinSet::new();
                for _ in 0..args.concurrency {
                    tasks.spawn(bulk_session(args.backend, bytes));
                }
                while let Some(result) = tasks.join_next().await {
                    result.map_err(io::Error::other)??;
                }
                Ok(Sample {
                    bytes: (bytes as u64) * (args.concurrency as u64),
                    operations: args.concurrency,
                    latencies_us: Vec::new(),
                })
            }
            Workload::Interactive => {
                let exchanges = if warmup { 100 } else { args.exchanges };
                let mut tasks = JoinSet::new();
                for _ in 0..args.concurrency {
                    tasks.spawn(interactive_session(args.backend, exchanges));
                }
                let mut latencies_us = Vec::with_capacity(exchanges * args.concurrency);
                while let Some(result) = tasks.join_next().await {
                    latencies_us.extend(result.map_err(io::Error::other)??);
                }
                Ok(Sample {
                    bytes: (exchanges * args.concurrency * 2 * 32) as u64,
                    operations: exchanges * args.concurrency,
                    latencies_us,
                })
            }
            Workload::Idle => {
                let duration = Duration::from_millis(if warmup {
                    args.idle_millis.min(10)
                } else {
                    args.idle_millis
                });
                let mut tasks = JoinSet::new();
                for _ in 0..args.concurrency {
                    tasks.spawn(idle_session(args.backend, duration));
                }
                while let Some(result) = tasks.join_next().await {
                    result.map_err(io::Error::other)??;
                }
                Ok(Sample {
                    bytes: 0,
                    operations: args.concurrency,
                    latencies_us: Vec::new(),
                })
            }
            Workload::Churn => {
                let sessions = if warmup {
                    args.concurrency
                } else {
                    args.sessions
                };
                let mut tasks = JoinSet::new();
                let mut started = 0;
                let mut finished = 0;
                while finished < sessions {
                    while started < sessions && tasks.len() < args.concurrency {
                        tasks.spawn(churn_session(args.backend));
                        started += 1;
                    }
                    tasks
                        .join_next()
                        .await
                        .expect("active churn task")
                        .map_err(io::Error::other)??;
                    finished += 1;
                }
                Ok(Sample {
                    bytes: sessions as u64,
                    operations: sessions,
                    latencies_us: Vec::new(),
                })
            }
        }
    }

    async fn bulk_session(backend: Backend, bytes: usize) -> io::Result<()> {
        let (participant, relay_client) = tcp_pair().await?;
        if matches!(backend, Backend::Direct) {
            let writer = tokio::spawn(write_pattern(participant, bytes));
            read_pattern(relay_client, bytes).await?;
            return writer.await.map_err(io::Error::other)?;
        }
        let (relay_worker, service) = UnixStream::pair()?;
        let relay = spawn_relay(backend, relay_client, relay_worker);
        let writer = tokio::spawn(write_pattern(participant, bytes));
        read_pattern(service, bytes).await?;
        writer.await.map_err(io::Error::other)??;
        let report = relay.await.map_err(io::Error::other)??;
        if report.reason != RelayCloseReason::Complete || report.input_bytes != bytes as u64 {
            return Err(io::Error::other("relay returned an invalid bulk report"));
        }
        Ok(())
    }

    async fn interactive_session(backend: Backend, exchanges: usize) -> io::Result<Vec<u64>> {
        let (participant, relay_client) = tcp_pair().await?;
        if matches!(backend, Backend::Direct) {
            run_interactive(participant, relay_client, exchanges, None).await
        } else {
            let (relay_worker, service) = UnixStream::pair()?;
            let relay = spawn_relay(backend, relay_client, relay_worker);
            run_interactive(participant, service, exchanges, Some(relay)).await
        }
    }

    async fn run_interactive<S>(
        mut participant: TcpStream,
        server: S,
        exchanges: usize,
        relay: Option<JoinHandle<io::Result<ainigma_ingress_worker::relay::RelayReport>>>,
    ) -> io::Result<Vec<u64>>
    where
        S: AsyncReadExt + AsyncWriteExt + Unpin + Send + 'static,
    {
        let echo = tokio::spawn(echo_fixed(server, exchanges));
        let payload = [0x5A; 32];
        let mut response = [0_u8; 32];
        let mut latencies = Vec::with_capacity(exchanges);
        for _ in 0..exchanges {
            let started = Instant::now();
            participant.write_all(&payload).await?;
            participant.read_exact(&mut response).await?;
            latencies.push(started.elapsed().as_micros().min(u128::from(u64::MAX)) as u64);
            if response != payload {
                return Err(io::Error::other("interactive payload corruption"));
            }
        }
        participant.shutdown().await?;
        echo.await.map_err(io::Error::other)??;
        if let Some(relay) = relay {
            let report = relay.await.map_err(io::Error::other)??;
            if report.reason != RelayCloseReason::Complete {
                return Err(io::Error::other(
                    "relay returned an invalid interactive report",
                ));
            }
        }
        Ok(latencies)
    }

    async fn churn_session(backend: Backend) -> io::Result<()> {
        let (mut participant, relay_client) = tcp_pair().await?;
        if matches!(backend, Backend::Direct) {
            participant.write_all(&[0xC3]).await?;
            participant.shutdown().await?;
            let mut server = relay_client;
            let mut byte = [0];
            server.read_exact(&mut byte).await?;
            return (byte == [0xC3])
                .then_some(())
                .ok_or_else(|| io::Error::other("churn payload corruption"));
        }
        let (relay_worker, mut service) = UnixStream::pair()?;
        let relay = spawn_relay(backend, relay_client, relay_worker);
        participant.write_all(&[0xC3]).await?;
        participant.shutdown().await?;
        let mut byte = [0];
        service.read_exact(&mut byte).await?;
        service.shutdown().await?;
        let report = relay.await.map_err(io::Error::other)??;
        if byte != [0xC3] || report.reason != RelayCloseReason::Complete {
            return Err(io::Error::other("invalid churn relay result"));
        }
        Ok(())
    }

    async fn idle_session(backend: Backend, duration: Duration) -> io::Result<()> {
        let (participant, relay_client) = tcp_pair().await?;
        if matches!(backend, Backend::Direct) {
            tokio::time::sleep(duration).await;
            drop(participant);
            drop(relay_client);
            return Ok(());
        }
        let (relay_worker, service) = UnixStream::pair()?;
        let relay = spawn_relay(backend, relay_client, relay_worker);
        tokio::time::sleep(duration).await;
        drop(participant);
        drop(service);
        let report = relay.await.map_err(io::Error::other)??;
        if report.reason != RelayCloseReason::Complete {
            return Err(io::Error::other("relay returned an invalid idle report"));
        }
        Ok(())
    }

    fn spawn_relay(
        backend: Backend,
        mut client: TcpStream,
        mut worker: UnixStream,
    ) -> JoinHandle<io::Result<ainigma_ingress_worker::relay::RelayReport>> {
        let (_updates, receiver) = watch::channel(authorization());
        tokio::spawn(async move {
            let result = match backend {
                Backend::Buffered => {
                    let meter = RelayMeter::default();
                    relay_buffered_metered(&mut client, &mut worker, &[], receiver, &meter).await
                }
                Backend::Splice => {
                    let meter = RelayMeter::default();
                    relay_splice_tcp_unix(client, worker, &[], receiver, &meter).await
                }
                Backend::Direct => unreachable!(),
            };
            result.map_err(io::Error::other)
        })
    }

    async fn tcp_pair() -> io::Result<(TcpStream, TcpStream)> {
        let listener = TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, 0)).await?;
        let address = listener.local_addr()?;
        let (participant, accepted) = tokio::join!(TcpStream::connect(address), listener.accept());
        Ok((participant?, accepted?.0))
    }

    async fn write_pattern(mut stream: TcpStream, bytes: usize) -> io::Result<()> {
        let chunk = [0xA5; BUFFER_SIZE];
        let mut remaining = bytes;
        while remaining != 0 {
            let size = remaining.min(chunk.len());
            stream.write_all(&chunk[..size]).await?;
            remaining -= size;
        }
        stream.shutdown().await
    }

    async fn read_pattern<R: AsyncReadExt + Unpin>(mut stream: R, bytes: usize) -> io::Result<()> {
        let mut buffer = [0_u8; BUFFER_SIZE];
        let mut remaining = bytes;
        while remaining != 0 {
            let size = remaining.min(buffer.len());
            stream.read_exact(&mut buffer[..size]).await?;
            if buffer[..size].iter().any(|byte| *byte != 0xA5) {
                return Err(io::Error::other("bulk payload corruption"));
            }
            remaining -= size;
        }
        Ok(())
    }

    async fn echo_fixed<S>(mut stream: S, exchanges: usize) -> io::Result<()>
    where
        S: AsyncReadExt + AsyncWriteExt + Unpin,
    {
        let mut buffer = [0_u8; 32];
        for _ in 0..exchanges {
            stream.read_exact(&mut buffer).await?;
            stream.write_all(&buffer).await?;
        }
        stream.shutdown().await
    }

    fn authorization() -> RelayAuthorization {
        RelayAuthorization {
            authorized: true,
            lease_deadline: Instant::now() + Duration::from_secs(300),
            hard_deadline: Instant::now() + Duration::from_secs(300),
            idle_timeout: Duration::from_secs(300),
            max_input_bytes: u64::MAX,
            max_output_bytes: u64::MAX,
        }
    }

    fn process_cpu_seconds() -> f64 {
        let time = clock_gettime(ClockId::ProcessCPUTime);
        time.tv_sec as f64 + time.tv_nsec as f64 / 1_000_000_000.0
    }

    fn fd_count() -> io::Result<usize> {
        Ok(fs::read_dir("/proc/self/fd")?.count())
    }

    fn peak_rss_kib() -> Option<u64> {
        let status = fs::read_to_string("/proc/self/status").ok()?;
        status.lines().find_map(|line| {
            let value = line.strip_prefix("VmHWM:")?;
            value.split_whitespace().next()?.parse().ok()
        })
    }

    fn percentile(values: &[u64], percentile: usize) -> Option<u64> {
        if values.is_empty() {
            return None;
        }
        let index = (values.len() - 1) * percentile / 100;
        values.get(index).copied()
    }
}

#[cfg(all(target_os = "linux", feature = "splice-prototype"))]
#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    linux::run().await
}

#[cfg(not(all(target_os = "linux", feature = "splice-prototype")))]
fn main() {
    eprintln!("relay_compare requires Linux and --features splice-prototype");
    std::process::exit(2);
}
