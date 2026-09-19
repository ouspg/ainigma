//! Linux-only `splice(2)` relay prototype.
//!
//! This implementation exists to make the Milestone 3 comparison reproducible.
//! It is deliberately not selected by the production binary: the buffered
//! relay remains authoritative until representative target-host measurements
//! satisfy the documented performance and regression gate.

use std::{
    io,
    net::Shutdown,
    os::fd::{AsFd, AsRawFd, BorrowedFd, OwnedFd, RawFd},
    sync::atomic::{AtomicU64, Ordering},
    time::Duration,
};

use rustix::pipe::{PipeFlags, SpliceFlags, pipe_with, splice};
use tokio::{
    io::{AsyncWriteExt, Interest, unix::AsyncFd},
    net::{TcpStream, UnixStream},
    sync::watch,
    time::Instant,
};

use crate::relay::{
    RelayAuthorization, RelayCloseReason, RelayError, RelayMeter, RelayReport, TRANSFER_BUFFER_SIZE,
};

const SPLICE_FLAGS: SpliceFlags = SpliceFlags::NONBLOCK.union(SpliceFlags::MOVE);

enum Socket {
    Tcp(std::net::TcpStream),
    Unix(std::os::unix::net::UnixStream),
}

impl Socket {
    fn shutdown_write(&self) -> io::Result<()> {
        match self {
            Self::Tcp(stream) => stream.shutdown(Shutdown::Write),
            Self::Unix(stream) => stream.shutdown(Shutdown::Write),
        }
    }
}

impl AsRawFd for Socket {
    fn as_raw_fd(&self) -> RawFd {
        match self {
            Self::Tcp(stream) => stream.as_raw_fd(),
            Self::Unix(stream) => stream.as_raw_fd(),
        }
    }
}

impl AsFd for Socket {
    fn as_fd(&self) -> BorrowedFd<'_> {
        match self {
            Self::Tcp(stream) => stream.as_fd(),
            Self::Unix(stream) => stream.as_fd(),
        }
    }
}

struct Direction {
    pipe_read: AsyncFd<OwnedFd>,
    pipe_write: AsyncFd<OwnedFd>,
    pending: usize,
    source_eof: bool,
}

impl Direction {
    fn new() -> io::Result<Self> {
        let (pipe_read, pipe_write) =
            pipe_with(PipeFlags::CLOEXEC | PipeFlags::NONBLOCK).map_err(io::Error::from)?;
        Ok(Self {
            pipe_read: AsyncFd::new(pipe_read)?,
            pipe_write: AsyncFd::new(pipe_write)?,
            pending: 0,
            source_eof: false,
        })
    }

    async fn advance(
        &mut self,
        source: &AsyncFd<Socket>,
        destination: &AsyncFd<Socket>,
        limit: &AtomicU64,
        count: &AtomicU64,
        last_activity_ms: &AtomicU64,
        started: Instant,
    ) -> io::Result<DirectionProgress> {
        if self.pending != 0 {
            let transferred = destination
                .async_io(Interest::WRITABLE, |destination| {
                    splice_retrying_interrupts(
                        self.pipe_read.get_ref(),
                        destination,
                        self.pending.min(TRANSFER_BUFFER_SIZE),
                    )
                })
                .await?;
            if transferred == 0 {
                return Err(io::Error::from(io::ErrorKind::WriteZero));
            }
            self.pending -= transferred;
            count.fetch_add(transferred as u64, Ordering::Relaxed);
            record_activity(last_activity_ms, started);
            return Ok(DirectionProgress::Pending);
        }

        if self.source_eof {
            destination.get_ref().shutdown_write()?;
            return Ok(DirectionProgress::Eof);
        }

        let remaining = limit
            .load(Ordering::Relaxed)
            .saturating_sub(count.load(Ordering::Relaxed));
        if remaining == 0 {
            destination.get_ref().shutdown_write()?;
            return Ok(DirectionProgress::Limit);
        }
        let transfer_limit = usize::try_from(remaining)
            .unwrap_or(usize::MAX)
            .min(TRANSFER_BUFFER_SIZE);
        let transferred = source
            .async_io(Interest::READABLE, |source| {
                splice_retrying_interrupts(source, self.pipe_write.get_ref(), transfer_limit)
            })
            .await?;
        if transferred == 0 {
            self.source_eof = true;
            return Ok(DirectionProgress::Pending);
        }
        self.pending = transferred;
        Ok(DirectionProgress::Pending)
    }
}

#[derive(Clone, Copy)]
enum DirectionProgress {
    Pending,
    Eof,
    Limit,
}

/// Forward an eligible plaintext TCP-to-Unix pair through two kernel pipes.
///
/// The streams are consumed so their registrations can move from Tokio's
/// socket types into `AsyncFd` exactly once. Callers must select this path
/// before any payload forwarding; errors never fall back or replay data.
pub async fn relay_splice_tcp_unix(
    client: TcpStream,
    mut backend: UnixStream,
    early_input: &[u8],
    mut authorization_updates: watch::Receiver<RelayAuthorization>,
    meter: &RelayMeter,
) -> Result<RelayReport, RelayError> {
    let started = Instant::now();
    let last_activity_ms = AtomicU64::new(0);
    let input_limit = AtomicU64::new(authorization_updates.borrow().max_input_bytes);
    let output_limit = AtomicU64::new(authorization_updates.borrow().max_output_bytes);

    if !write_early_input(
        &mut backend,
        early_input,
        &input_limit,
        meter.input_counter(),
        &last_activity_ms,
        started,
    )
    .await?
    {
        backend.shutdown().await?;
        let (input_bytes, output_bytes) = meter.snapshot();
        return Ok(RelayReport {
            input_bytes,
            output_bytes,
            reason: RelayCloseReason::InputLimit,
        });
    }

    let client = AsyncFd::new(Socket::Tcp(client.into_std()?))?;
    let backend = AsyncFd::new(Socket::Unix(backend.into_std()?))?;
    let mut input = Direction::new()?;
    let mut output = Direction::new()?;
    let mut input_done = false;
    let mut output_done = false;
    let mut updates_open = true;
    let mut authorization = *authorization_updates.borrow_and_update();

    let reason = loop {
        if !authorization.authorized {
            break RelayCloseReason::Revoked;
        }
        if input_done && output_done {
            break RelayCloseReason::Complete;
        }
        let elapsed_ms = elapsed_millis(started);
        let idle_elapsed = Duration::from_millis(
            elapsed_ms.saturating_sub(last_activity_ms.load(Ordering::Relaxed)),
        );
        let idle_remaining = authorization.idle_timeout.saturating_sub(idle_elapsed);
        let next_deadline = authorization
            .lease_deadline
            .min(authorization.hard_deadline)
            .min(Instant::now() + idle_remaining);

        tokio::select! {
            result = input.advance(
                &client,
                &backend,
                &input_limit,
                meter.input_counter(),
                &last_activity_ms,
                started,
            ), if !input_done => {
                match result {
                    Ok(DirectionProgress::Pending) => {}
                    Ok(DirectionProgress::Eof) => input_done = true,
                    Ok(DirectionProgress::Limit) => break RelayCloseReason::InputLimit,
                    Err(_) => break RelayCloseReason::PeerError,
                }
            }
            result = output.advance(
                &backend,
                &client,
                &output_limit,
                meter.output_counter(),
                &last_activity_ms,
                started,
            ), if !output_done => {
                match result {
                    Ok(DirectionProgress::Pending) => {}
                    Ok(DirectionProgress::Eof) => output_done = true,
                    Ok(DirectionProgress::Limit) => break RelayCloseReason::OutputLimit,
                    Err(_) => break RelayCloseReason::PeerError,
                }
            }
            changed = authorization_updates.changed(), if updates_open => {
                if changed.is_ok() {
                    if Instant::now() >= authorization.lease_deadline {
                        break RelayCloseReason::LeaseExpired;
                    }
                    authorization.tighten_with(*authorization_updates.borrow_and_update());
                    input_limit.fetch_min(authorization.max_input_bytes, Ordering::Relaxed);
                    output_limit.fetch_min(authorization.max_output_bytes, Ordering::Relaxed);
                    if !authorization.authorized {
                        break RelayCloseReason::Revoked;
                    }
                } else {
                    updates_open = false;
                }
            }
            _ = tokio::time::sleep_until(next_deadline) => {
                let now = Instant::now();
                if now >= authorization.hard_deadline {
                    break RelayCloseReason::HardDeadline;
                }
                if now >= authorization.lease_deadline {
                    break RelayCloseReason::LeaseExpired;
                }
                let now_ms = elapsed_millis(started);
                if Duration::from_millis(
                    now_ms.saturating_sub(last_activity_ms.load(Ordering::Relaxed))
                ) >= authorization.idle_timeout {
                    break RelayCloseReason::IdleTimeout;
                }
            }
        }
    };

    let (input_bytes, output_bytes) = meter.snapshot();
    Ok(RelayReport {
        input_bytes,
        output_bytes,
        reason,
    })
}

fn splice_retrying_interrupts<FdIn: AsFd, FdOut: AsFd>(
    source: FdIn,
    destination: FdOut,
    limit: usize,
) -> io::Result<usize> {
    loop {
        match splice(
            source.as_fd(),
            None,
            destination.as_fd(),
            None,
            limit,
            SPLICE_FLAGS,
        ) {
            Ok(transferred) => return Ok(transferred),
            Err(rustix::io::Errno::INTR) => {}
            Err(error) => return Err(io::Error::from(error)),
        }
    }
}

async fn write_early_input(
    destination: &mut UnixStream,
    bytes: &[u8],
    limit: &AtomicU64,
    count: &AtomicU64,
    last_activity_ms: &AtomicU64,
    started: Instant,
) -> io::Result<bool> {
    let mut offset = 0;
    while offset < bytes.len() {
        let remaining = limit
            .load(Ordering::Relaxed)
            .saturating_sub(count.load(Ordering::Relaxed));
        if remaining == 0 {
            return Ok(false);
        }
        let allowed = usize::try_from(remaining)
            .unwrap_or(usize::MAX)
            .min(bytes.len() - offset);
        let written = destination.write(&bytes[offset..offset + allowed]).await?;
        if written == 0 {
            return Err(io::Error::from(io::ErrorKind::WriteZero));
        }
        offset += written;
        count.fetch_add(written as u64, Ordering::Relaxed);
        record_activity(last_activity_ms, started);
    }
    Ok(true)
}

fn record_activity(last_activity_ms: &AtomicU64, started: Instant) {
    last_activity_ms.store(elapsed_millis(started), Ordering::Relaxed);
}

fn elapsed_millis(started: Instant) -> u64 {
    started.elapsed().as_millis().min(u128::from(u64::MAX)) as u64
}
