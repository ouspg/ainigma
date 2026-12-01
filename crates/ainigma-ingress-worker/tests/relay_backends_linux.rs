#![cfg(all(target_os = "linux", feature = "splice-prototype"))]

use std::time::Duration;

use ainigma_ingress_worker::{
    relay::{
        RelayAuthorization, RelayCloseReason, RelayMeter, RelayReport, relay_buffered_metered,
    },
    splice::relay_splice_tcp_unix,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream, UnixStream},
    sync::watch,
    time::Instant,
};

#[derive(Clone, Copy, Debug)]
enum Backend {
    Buffered,
    Splice,
}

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

async fn tcp_pair() -> (TcpStream, TcpStream) {
    let listener = TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, 0))
        .await
        .unwrap();
    let address = listener.local_addr().unwrap();
    let (participant, accepted) = tokio::join!(TcpStream::connect(address), listener.accept());
    (participant.unwrap(), accepted.unwrap().0)
}

fn spawn_relay(
    backend: Backend,
    mut client: TcpStream,
    mut worker: UnixStream,
    early: &'static [u8],
    updates: watch::Receiver<RelayAuthorization>,
) -> tokio::task::JoinHandle<RelayReport> {
    tokio::spawn(async move {
        let meter = RelayMeter::default();
        match backend {
            Backend::Buffered => {
                relay_buffered_metered(&mut client, &mut worker, early, updates, &meter)
                    .await
                    .unwrap()
            }
            Backend::Splice => relay_splice_tcp_unix(client, worker, early, updates, &meter)
                .await
                .unwrap(),
        }
    })
}

async fn binary_half_close_case(backend: Backend) {
    let (mut participant, ingress_client) = tcp_pair().await;
    let (ingress_worker, mut service) = UnixStream::pair().unwrap();
    let (_updates, receiver) = watch::channel(authorization(4 * 1024 * 1024, 1024));
    let relay = spawn_relay(
        backend,
        ingress_client,
        ingress_worker,
        &[0, 1, 255],
        receiver,
    );

    let payload = vec![0xA5; 2 * 1024 * 1024];
    participant.write_all(&payload).await.unwrap();
    participant.shutdown().await.unwrap();
    tokio::time::sleep(Duration::from_millis(20)).await;
    let mut received = Vec::new();
    service.read_to_end(&mut received).await.unwrap();
    assert_eq!(&received[..3], &[0, 1, 255]);
    assert_eq!(&received[3..], payload);

    service.write_all(&[4, 0, 5, 255]).await.unwrap();
    service.shutdown().await.unwrap();
    let mut response = Vec::new();
    participant.read_to_end(&mut response).await.unwrap();
    assert_eq!(response, [4, 0, 5, 255]);

    let report = relay.await.unwrap();
    assert_eq!(report.reason, RelayCloseReason::Complete, "{backend:?}");
    assert_eq!(report.input_bytes, 2 * 1024 * 1024 + 3);
    assert_eq!(report.output_bytes, 4);
}

async fn exact_cap_case(backend: Backend) {
    let (mut participant, ingress_client) = tcp_pair().await;
    let (ingress_worker, mut service) = UnixStream::pair().unwrap();
    let (_updates, receiver) = watch::channel(authorization(4, 1024));
    let relay = spawn_relay(backend, ingress_client, ingress_worker, b"abc", receiver);

    participant.write_all(b"defgh").await.unwrap();
    let mut received = Vec::new();
    service.read_to_end(&mut received).await.unwrap();
    assert_eq!(received, b"abcd", "{backend:?}");
    let report = relay.await.unwrap();
    assert_eq!(report.reason, RelayCloseReason::InputLimit, "{backend:?}");
    assert_eq!(report.input_bytes, 4);
}

async fn cancellation_with_backpressure_case(backend: Backend) {
    let (mut participant, ingress_client) = tcp_pair().await;
    let (ingress_worker, _service) = UnixStream::pair().unwrap();
    let (updates, receiver) = watch::channel(authorization(u64::MAX, u64::MAX));
    let relay = spawn_relay(backend, ingress_client, ingress_worker, &[], receiver);
    let writer = tokio::spawn(async move {
        let chunk = [7_u8; 64 * 1024];
        loop {
            if participant.write_all(&chunk).await.is_err() {
                break;
            }
        }
    });
    tokio::time::sleep(Duration::from_millis(20)).await;
    let mut revoked = authorization(u64::MAX, u64::MAX);
    revoked.authorized = false;
    updates.send(revoked).unwrap();
    let report = tokio::time::timeout(Duration::from_secs(1), relay)
        .await
        .expect("relay did not observe revocation")
        .unwrap();
    assert_eq!(report.reason, RelayCloseReason::Revoked, "{backend:?}");
    writer.abort();
}

#[tokio::test]
async fn buffered_and_splice_share_transport_invariants() {
    for backend in [Backend::Buffered, Backend::Splice] {
        binary_half_close_case(backend).await;
        exact_cap_case(backend).await;
        cancellation_with_backpressure_case(backend).await;
    }
}
