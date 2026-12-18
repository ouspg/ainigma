use std::{
    future::{Future, ready},
    pin::Pin,
    time::Duration,
};

use ainigma_ingress_worker::relay::{
    RelayAuthorization, RelayCloseReason, RelayMeter, RelayReport, relay_buffered_metered,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt, duplex},
    sync::watch,
    time::{Instant, timeout},
};

#[derive(Clone, Copy, Debug)]
enum Direction {
    Input,
    Output,
}

impl Direction {
    fn input_output(self, active: u64, inactive: u64) -> (u64, u64) {
        match self {
            Self::Input => (active, inactive),
            Self::Output => (inactive, active),
        }
    }
}

#[derive(Clone, Copy, Debug)]
enum Drain {
    AfterPollingUpdate,
    BeforePollingUpdate,
    AfterRelayCloses,
}

async fn assert_pending(mut relay: Pin<&mut impl Future>) {
    tokio::select! {
        biased;
        _ = &mut relay => panic!("relay closed before reaching the byte cap"),
        () = ready(()) => {}
    }
}

async fn assert_live_cap(
    initial_cap: u64,
    new_cap: u64,
    drain: Drain,
    sent: &[u8],
    expected: &[u8],
) {
    for direction in [Direction::Input, Direction::Output] {
        let (mut sender, source) = duplex(64);
        let (destination, mut receiver) = duplex(2);
        let (mut client, mut backend, close_reason) = match direction {
            Direction::Input => (source, destination, RelayCloseReason::InputLimit),
            Direction::Output => (destination, source, RelayCloseReason::OutputLimit),
        };
        let authorization = |cap| {
            let (max_input_bytes, max_output_bytes) = direction.input_output(cap, 64);
            let deadline = Instant::now() + Duration::from_secs(30);
            RelayAuthorization {
                authorized: true,
                lease_deadline: deadline,
                hard_deadline: deadline,
                idle_timeout: Duration::from_secs(30),
                max_input_bytes,
                max_output_bytes,
            }
        };
        let (updates, policy) = watch::channel(authorization(initial_cap));
        let meter = RelayMeter::default();
        let (report, received) = timeout(Duration::from_secs(2), async {
            sender.write_all(sent).await.unwrap();
            let mut received = Vec::new();
            let report = {
                let relay = relay_buffered_metered(&mut client, &mut backend, &[], policy, &meter);
                tokio::pin!(relay);

                // Fill the destination before sending the policy update.
                assert_pending(relay.as_mut()).await;
                assert_eq!(
                    meter.snapshot(),
                    direction.input_output(2, 0),
                    "{direction:?}"
                );
                updates.send(authorization(new_cap)).unwrap();

                if matches!(drain, Drain::AfterPollingUpdate) {
                    // Give the relay the update while the destination is still full.
                    assert_pending(relay.as_mut()).await;
                }
                if !matches!(drain, Drain::AfterRelayCloses) {
                    let mut first = [0; 2];
                    receiver.read_exact(&mut first).await.unwrap();
                    received.extend_from_slice(&first);
                }
                relay.await.unwrap()
            };
            drop((client, backend));
            receiver.read_to_end(&mut received).await.unwrap();
            (report, received)
        })
        .await
        .unwrap_or_else(|_| {
            panic!("relay did not close at its byte cap for {direction:?}, {drain:?}")
        });

        let (input_bytes, output_bytes) = direction.input_output(expected.len() as u64, 0);
        assert_eq!(received, expected, "{direction:?}, {drain:?}");
        assert_eq!(
            meter.snapshot(),
            (input_bytes, output_bytes),
            "{direction:?}"
        );
        assert_eq!(
            report,
            RelayReport {
                input_bytes,
                output_bytes,
                reason: close_reason,
            },
            "{direction:?}"
        );
    }
}

#[tokio::test(start_paused = true)]
async fn a_pending_write_obeys_a_tightened_cap() {
    assert_live_cap(8, 3, Drain::AfterPollingUpdate, b"abcdefgh", b"abc").await;
}

#[tokio::test(start_paused = true)]
async fn a_cap_update_applies_when_a_pending_write_becomes_ready() {
    assert_live_cap(8, 3, Drain::BeforePollingUpdate, b"abcdefgh", b"abc").await;
}

#[tokio::test(start_paused = true)]
async fn a_policy_update_cannot_increase_a_live_cap() {
    assert_live_cap(3, 8, Drain::AfterPollingUpdate, b"abcdefgh", b"abc").await;
}

#[tokio::test(start_paused = true)]
async fn an_exhausted_cap_ends_a_blocked_write_or_an_idle_read() {
    assert_live_cap(8, 2, Drain::AfterRelayCloses, b"abcdefgh", b"ab").await;
    assert_live_cap(8, 2, Drain::AfterRelayCloses, b"ab", b"ab").await;
}

#[tokio::test(start_paused = true)]
async fn invalid_initial_authorization_blocks_early_and_buffered_input() {
    let now = Instant::now();
    let later = now + Duration::from_secs(30);
    for (authorized, lease_deadline, hard_deadline, reason) in [
        (false, later, later, RelayCloseReason::Revoked),
        (true, now, later, RelayCloseReason::LeaseExpired),
        (true, later, now, RelayCloseReason::HardDeadline),
    ] {
        let (mut participant, mut client) = duplex(64);
        let (mut backend, mut service) = duplex(64);
        participant.write_all(b"buffered").await.unwrap();
        let (_updates, policy) = watch::channel(RelayAuthorization {
            authorized,
            lease_deadline,
            hard_deadline,
            idle_timeout: Duration::from_secs(30),
            max_input_bytes: 64,
            max_output_bytes: 64,
        });
        let meter = RelayMeter::default();
        let report = relay_buffered_metered(&mut client, &mut backend, b"early", policy, &meter)
            .await
            .unwrap();
        drop(backend);
        let mut received = Vec::new();
        service.read_to_end(&mut received).await.unwrap();

        assert!(received.is_empty());
        assert_eq!(meter.snapshot(), (0, 0));
        assert_eq!(
            report,
            RelayReport {
                input_bytes: 0,
                output_bytes: 0,
                reason,
            }
        );
    }
}
