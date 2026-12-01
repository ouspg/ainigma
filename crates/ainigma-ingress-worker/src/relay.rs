use std::{
    sync::atomic::{AtomicU64, Ordering},
    time::Duration,
};

use thiserror::Error;
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt},
    sync::watch,
    time::Instant,
};

pub const TRANSFER_BUFFER_SIZE: usize = 16 * 1024;

#[derive(Debug, Default)]
pub struct RelayMeter(RelayCounters);

#[derive(Debug, Default)]
struct RelayCounters {
    input_bytes: AtomicU64,
    output_bytes: AtomicU64,
}

impl RelayMeter {
    #[must_use]
    pub fn snapshot(&self) -> (u64, u64) {
        (
            self.0.input_bytes.load(Ordering::Relaxed),
            self.0.output_bytes.load(Ordering::Relaxed),
        )
    }

    #[cfg(all(target_os = "linux", feature = "splice-prototype"))]
    pub(crate) fn input_counter(&self) -> &AtomicU64 {
        &self.0.input_bytes
    }

    #[cfg(all(target_os = "linux", feature = "splice-prototype"))]
    pub(crate) fn output_counter(&self) -> &AtomicU64 {
        &self.0.output_bytes
    }
}

#[derive(Debug, Clone, Copy)]
pub struct RelayAuthorization {
    pub authorized: bool,
    pub lease_deadline: Instant,
    pub hard_deadline: Instant,
    pub idle_timeout: Duration,
    pub max_input_bytes: u64,
    pub max_output_bytes: u64,
}

impl RelayAuthorization {
    pub fn tighten_with(&mut self, newer: Self) {
        self.authorized &= newer.authorized;
        self.lease_deadline = self.lease_deadline.max(newer.lease_deadline);
        self.hard_deadline = self.hard_deadline.min(newer.hard_deadline);
        self.idle_timeout = self.idle_timeout.min(newer.idle_timeout);
        self.max_input_bytes = self.max_input_bytes.min(newer.max_input_bytes);
        self.max_output_bytes = self.max_output_bytes.min(newer.max_output_bytes);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RelayCloseReason {
    Complete,
    InputLimit,
    OutputLimit,
    IdleTimeout,
    HardDeadline,
    LeaseExpired,
    Revoked,
    PeerError,
}

impl RelayCloseReason {
    pub fn outcome(self) -> &'static str {
        match self {
            Self::Complete => "complete",
            Self::InputLimit => "input_limit",
            Self::OutputLimit => "output_limit",
            Self::IdleTimeout => "idle_timeout",
            Self::HardDeadline => "hard_deadline",
            Self::LeaseExpired => "lease_expired",
            Self::Revoked => "authorization_revoked",
            Self::PeerError => "peer_error",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RelayReport {
    pub input_bytes: u64,
    pub output_bytes: u64,
    pub reason: RelayCloseReason,
}

#[derive(Debug, Error)]
pub enum RelayError {
    #[error("relay I/O failed: {0}")]
    Io(#[from] std::io::Error),
}

enum DirectionEnd {
    Eof,
    Limit,
}

/// Forward one plaintext duplex stream with exact directional caps.
///
/// The only allocations are the two fixed buffers created at setup. Each
/// direction counts successful destination writes, supports partial writes,
/// drains on normal EOF, and half-closes the opposite write half. Revocation
/// and deadline paths drop both direction futures immediately.
pub async fn relay_buffered<A, B>(
    client: &mut A,
    backend: &mut B,
    early_input: &[u8],
    authorization_updates: watch::Receiver<RelayAuthorization>,
) -> Result<RelayReport, RelayError>
where
    A: AsyncRead + AsyncWrite + Unpin,
    B: AsyncRead + AsyncWrite + Unpin,
{
    let meter = RelayMeter::default();
    relay_buffered_metered(client, backend, early_input, authorization_updates, &meter).await
}

/// Forward a duplex stream while publishing monotonic byte counters for lease
/// renewals. Callers borrow the meter across both futures, so publishing does
/// not require a reference-counted allocation.
pub async fn relay_buffered_metered<A, B>(
    client: &mut A,
    backend: &mut B,
    early_input: &[u8],
    mut authorization_updates: watch::Receiver<RelayAuthorization>,
    meter: &RelayMeter,
) -> Result<RelayReport, RelayError>
where
    A: AsyncRead + AsyncWrite + Unpin,
    B: AsyncRead + AsyncWrite + Unpin,
{
    let started = Instant::now();
    let last_activity_ms = AtomicU64::new(0);
    let input_limit = AtomicU64::new(authorization_updates.borrow().max_input_bytes);
    let output_limit = AtomicU64::new(authorization_updates.borrow().max_output_bytes);
    let (client_read, client_write) = tokio::io::split(client);
    let (backend_read, backend_write) = tokio::io::split(backend);

    let input_future = copy_direction(
        client_read,
        backend_write,
        early_input,
        &input_limit,
        &meter.0.input_bytes,
        &last_activity_ms,
        started,
    );
    let output_future = copy_direction(
        backend_read,
        client_write,
        &[],
        &output_limit,
        &meter.0.output_bytes,
        &last_activity_ms,
        started,
    );
    tokio::pin!(input_future, output_future);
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
        let elapsed_ms = started.elapsed().as_millis().min(u128::from(u64::MAX)) as u64;
        let idle_elapsed = Duration::from_millis(
            elapsed_ms.saturating_sub(last_activity_ms.load(Ordering::Relaxed)),
        );
        let idle_remaining = authorization.idle_timeout.saturating_sub(idle_elapsed);
        let next_deadline = authorization
            .lease_deadline
            .min(authorization.hard_deadline)
            .min(Instant::now() + idle_remaining);

        tokio::select! {
            result = &mut input_future, if !input_done => {
                match result {
                    Ok(DirectionEnd::Eof) => input_done = true,
                    Ok(DirectionEnd::Limit) => break RelayCloseReason::InputLimit,
                    Err(_) => break RelayCloseReason::PeerError,
                }
            }
            result = &mut output_future, if !output_done => {
                match result {
                    Ok(DirectionEnd::Eof) => output_done = true,
                    Ok(DirectionEnd::Limit) => break RelayCloseReason::OutputLimit,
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
                let now_ms = started.elapsed().as_millis().min(u128::from(u64::MAX)) as u64;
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

async fn copy_direction<R, W>(
    mut reader: R,
    mut writer: W,
    early: &[u8],
    limit: &AtomicU64,
    count: &AtomicU64,
    last_activity_ms: &AtomicU64,
    started: Instant,
) -> Result<DirectionEnd, std::io::Error>
where
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin,
{
    let mut buffer = [0_u8; TRANSFER_BUFFER_SIZE];
    if !early.is_empty()
        && !write_clamped(&mut writer, early, limit, count, last_activity_ms, started).await?
    {
        writer.shutdown().await?;
        return Ok(DirectionEnd::Limit);
    }

    loop {
        let forwarded = count.load(Ordering::Relaxed);
        let remaining = limit.load(Ordering::Relaxed).saturating_sub(forwarded);
        if remaining == 0 {
            writer.shutdown().await?;
            return Ok(DirectionEnd::Limit);
        }
        let read_limit = usize::try_from(remaining)
            .unwrap_or(usize::MAX)
            .min(buffer.len());
        let read = reader.read(&mut buffer[..read_limit]).await?;
        if read == 0 {
            writer.shutdown().await?;
            return Ok(DirectionEnd::Eof);
        }
        if !write_clamped(
            &mut writer,
            &buffer[..read],
            limit,
            count,
            last_activity_ms,
            started,
        )
        .await?
        {
            writer.shutdown().await?;
            return Ok(DirectionEnd::Limit);
        }
    }
}

async fn write_clamped<W>(
    writer: &mut W,
    bytes: &[u8],
    limit: &AtomicU64,
    count: &AtomicU64,
    last_activity_ms: &AtomicU64,
    started: Instant,
) -> Result<bool, std::io::Error>
where
    W: AsyncWrite + Unpin,
{
    let mut offset = 0_usize;
    while offset < bytes.len() {
        let forwarded = count.load(Ordering::Relaxed);
        let remaining = limit.load(Ordering::Relaxed).saturating_sub(forwarded);
        if remaining == 0 {
            return Ok(false);
        }
        let allowed = usize::try_from(remaining)
            .unwrap_or(usize::MAX)
            .min(bytes.len() - offset);
        let written = writer.write(&bytes[offset..offset + allowed]).await?;
        if written == 0 {
            return Err(std::io::ErrorKind::WriteZero.into());
        }
        offset += written;
        count.fetch_add(written as u64, Ordering::Relaxed);
        let elapsed = started.elapsed().as_millis().min(u128::from(u64::MAX)) as u64;
        last_activity_ms.store(elapsed, Ordering::Relaxed);
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use tokio::io::{AsyncReadExt, AsyncWriteExt, duplex};

    use super::*;

    fn authorization(input: u64, output: u64) -> RelayAuthorization {
        RelayAuthorization {
            authorized: true,
            lease_deadline: Instant::now() + Duration::from_secs(30),
            hard_deadline: Instant::now() + Duration::from_secs(30),
            idle_timeout: Duration::from_secs(30),
            max_input_bytes: input,
            max_output_bytes: output,
        }
    }

    #[tokio::test]
    async fn preserves_binary_data_and_half_close_output() {
        let (mut participant, mut ingress_client) = duplex(1024);
        let (mut ingress_backend, mut service) = duplex(1024);
        let (_updates, receiver) = watch::channel(authorization(1024, 1024));
        let relay = tokio::spawn(async move {
            relay_buffered(&mut ingress_client, &mut ingress_backend, &[0, 1], receiver)
                .await
                .unwrap()
        });
        participant.write_all(&[2, 3, 255]).await.unwrap();
        participant.shutdown().await.unwrap();
        let mut received = Vec::new();
        service.read_to_end(&mut received).await.unwrap();
        assert_eq!(received, [0, 1, 2, 3, 255]);
        service.write_all(b"after-eof").await.unwrap();
        service.shutdown().await.unwrap();
        let mut output = Vec::new();
        participant.read_to_end(&mut output).await.unwrap();
        assert_eq!(output, b"after-eof");
        let report = relay.await.unwrap();
        assert_eq!(report.reason, RelayCloseReason::Complete);
        assert_eq!(report.input_bytes, 5);
        assert_eq!(report.output_bytes, 9);
    }

    #[tokio::test]
    async fn directional_cap_is_exact_including_early_payload() {
        let (mut participant, mut ingress_client) = duplex(1024);
        let (mut ingress_backend, mut service) = duplex(1024);
        let (_updates, receiver) = watch::channel(authorization(4, 1024));
        let relay = tokio::spawn(async move {
            relay_buffered(&mut ingress_client, &mut ingress_backend, b"abc", receiver)
                .await
                .unwrap()
        });
        participant.write_all(b"defgh").await.unwrap();
        let mut received = Vec::new();
        service.read_to_end(&mut received).await.unwrap();
        assert_eq!(received, b"abcd");
        let report = relay.await.unwrap();
        assert_eq!(report.reason, RelayCloseReason::InputLimit);
        assert_eq!(report.input_bytes, 4);
    }

    #[tokio::test]
    async fn meter_publishes_successful_writes() {
        let (mut participant, mut ingress_client) = duplex(1024);
        let (mut ingress_backend, mut service) = duplex(1024);
        let (_updates, receiver) = watch::channel(authorization(1024, 1024));
        let meter = RelayMeter::default();
        let relay = relay_buffered_metered(
            &mut ingress_client,
            &mut ingress_backend,
            b"ab",
            receiver,
            &meter,
        );
        let interaction = async {
            participant.write_all(b"cd").await.unwrap();
            participant.shutdown().await.unwrap();
            let mut received = Vec::new();
            service.read_to_end(&mut received).await.unwrap();
            service.shutdown().await.unwrap();
            received
        };
        let (report, received) = tokio::join!(relay, interaction);
        report.unwrap();
        assert_eq!(received, b"abcd");
        assert_eq!(meter.snapshot().0, 4);
    }

    #[tokio::test(start_paused = true)]
    async fn lease_expiry_cancels_an_idle_stream() {
        let (_participant, mut ingress_client) = duplex(64);
        let (mut ingress_backend, _service) = duplex(64);
        let mut initial = authorization(64, 64);
        initial.lease_deadline = Instant::now() + Duration::from_secs(3);
        let (_updates, receiver) = watch::channel(initial);
        let relay = tokio::spawn(async move {
            relay_buffered(&mut ingress_client, &mut ingress_backend, &[], receiver)
                .await
                .unwrap()
        });
        tokio::time::advance(Duration::from_secs(4)).await;
        assert_eq!(relay.await.unwrap().reason, RelayCloseReason::LeaseExpired);
    }

    #[tokio::test(start_paused = true)]
    async fn renewed_lab_lease_preserves_the_session_hard_deadline() {
        let (mut participant, mut ingress_client) = duplex(64);
        let (mut ingress_backend, mut service) = duplex(64);
        let mut initial = authorization(64, 64);
        initial.lease_deadline = Instant::now() + Duration::from_secs(3);
        initial.hard_deadline = Instant::now() + Duration::from_secs(6);
        let (updates, receiver) = watch::channel(initial);
        let relay = tokio::spawn(async move {
            relay_buffered(&mut ingress_client, &mut ingress_backend, &[], receiver)
                .await
                .unwrap()
        });
        participant.write_all(b"a").await.unwrap();
        let mut byte = [0];
        service.read_exact(&mut byte).await.unwrap();

        tokio::time::advance(Duration::from_secs(2)).await;
        let mut renewed = initial;
        renewed.lease_deadline = Instant::now() + Duration::from_secs(10);
        updates.send(renewed).unwrap();
        participant.write_all(b"b").await.unwrap();
        service.read_exact(&mut byte).await.unwrap();
        tokio::time::advance(Duration::from_secs(2)).await;
        participant.write_all(b"c").await.unwrap();
        service.read_exact(&mut byte).await.unwrap();
        assert_eq!(byte, *b"c", "traffic continues past the previous lab lease");

        tokio::time::advance(Duration::from_secs(3)).await;
        let report = relay.await.unwrap();
        assert_eq!(report.reason, RelayCloseReason::HardDeadline);
        assert_eq!(report.input_bytes, 3);
    }

    #[tokio::test]
    async fn initially_revoked_stream_forwards_nothing() {
        let (mut participant, mut ingress_client) = duplex(64);
        let (mut ingress_backend, mut service) = duplex(64);
        let mut initial = authorization(64, 64);
        initial.authorized = false;
        let (_updates, receiver) = watch::channel(initial);
        participant.write_all(b"never-forward").await.unwrap();
        let report = relay_buffered(&mut ingress_client, &mut ingress_backend, &[], receiver)
            .await
            .unwrap();
        assert_eq!(report.reason, RelayCloseReason::Revoked);
        assert_eq!(report.input_bytes, 0);
        let mut byte = [0];
        assert!(
            tokio::time::timeout(Duration::from_millis(10), service.read(&mut byte))
                .await
                .is_err()
        );
    }

    #[tokio::test]
    async fn tightening_never_enlarges_a_live_session() {
        let (mut participant, mut ingress_client) = duplex(1024);
        let (mut ingress_backend, mut service) = duplex(1024);
        let (updates, receiver) = watch::channel(authorization(100, 100));
        let relay = tokio::spawn(async move {
            relay_buffered(&mut ingress_client, &mut ingress_backend, &[], receiver)
                .await
                .unwrap()
        });
        let mut tightened = authorization(3, 200);
        tightened.lease_deadline = Instant::now() + Duration::from_secs(60);
        updates.send(tightened).unwrap();
        participant.write_all(b"abcdef").await.unwrap();
        let mut received = Vec::new();
        service.read_to_end(&mut received).await.unwrap();
        assert_eq!(received, b"abc");
        assert_eq!(relay.await.unwrap().reason, RelayCloseReason::InputLimit);
    }
}
