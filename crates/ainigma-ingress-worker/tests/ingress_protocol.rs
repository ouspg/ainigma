use ainigma_ingress_worker::handshake::{
    AdmissionTicket, ClientProtocol, HANDSHAKE_TIMEOUT, HandshakeError, read_handshake,
};
use ainigma_ingress_worker::worker_protocol::{
    WORKER_PRELUDE_LIMIT, WorkerProtocolError, read_session_prelude, read_worker_ready,
    write_session_prelude, write_worker_error, write_worker_ready,
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use sha2::{Digest as _, Sha256};
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt, duplex};
use tokio::net::UnixStream;
use tokio::time::Instant;
use uuid::Uuid;

const AUTHORITY: &str = "range.example:31337";

#[tokio::test]
async fn the_ticket_digest_and_the_managed_instance_scope_are_distinct() {
    let secret = [0x9d; 32];
    let expected_digest: [u8; 32] = Sha256::digest(secret).into();
    let ticket = format!("ain1_{}", URL_SAFE_NO_PAD.encode(secret));
    let first = Uuid::from_u128(1);
    let second = Uuid::from_u128(2);
    let mut seen = Vec::new();
    for instance in [first, second] {
        let mut request = format!("AINIGMA/1 MANAGED {instance} {ticket}\r\n").into_bytes();
        request.extend_from_slice(b"\0payload\xff");
        let parsed = read_handshake(&mut request.as_slice(), AUTHORITY)
            .await
            .unwrap();
        let AdmissionTicket::Managed {
            digest,
            expected_instance,
        } = parsed.ticket()
        else {
            panic!("managed wire request lost its admission scope");
        };
        assert_eq!(expected_instance, instance);
        assert_eq!(digest.as_bytes(), &expected_digest);
        assert_eq!(parsed.protocol(), ClientProtocol::Raw);
        assert_eq!(parsed.early_payload(), b"\0payload\xff");
        assert_eq!(
            parsed.success_response(Duration::from_micros(1_234_999)),
            b"OK 1234\n".as_slice()
        );
        seen.push(parsed.ticket());
    }
    assert_ne!(seen[0], seen[1]);

    let request =
        format!("CONNECT {AUTHORITY} HTTP/1.1\r\nProxy-Authorization: Bearer {ticket}\r\n\r\n");
    assert_eq!(
        read_handshake(&mut request.as_bytes(), "another.example:31337")
            .await
            .unwrap_err(),
        HandshakeError::WrongAuthority
    );
    let teaching = read_handshake(&mut request.as_bytes(), AUTHORITY)
        .await
        .unwrap();
    let AdmissionTicket::Teaching(digest) = teaching.ticket() else {
        panic!("HTTP CONNECT must use teaching admission");
    };
    assert_eq!(digest.as_bytes(), &expected_digest);
    assert_eq!(
        teaching.success_response(Duration::from_secs(1)),
        b"HTTP/1.1 200 Connection Established\r\n\r\n".as_slice()
    );
}

#[tokio::test(start_paused = true)]
async fn an_open_incomplete_public_request_times_out() {
    let (mut client, mut server) = duplex(128);
    client.write_all(b"AINIGMA/1 MANAGED ").await.unwrap();
    let start = Instant::now();
    assert_eq!(
        read_handshake(&mut server, AUTHORITY).await.unwrap_err(),
        HandshakeError::Timeout
    );
    assert_eq!(start.elapsed(), HANDSHAKE_TIMEOUT);
}

#[tokio::test]
async fn worker_frames_preserve_the_first_relay_bytes_on_the_unix_transport() {
    let (mut ingress, mut worker) = UnixStream::pair().unwrap();
    let session = Uuid::from_u128(0x1234);
    write_session_prelude(&mut ingress, session).await.unwrap();
    ingress.write_all(b"request\0").await.unwrap();
    ingress.shutdown().await.unwrap();

    assert_eq!(read_session_prelude(&mut worker).await.unwrap(), session);
    let mut request = Vec::new();
    worker.read_to_end(&mut request).await.unwrap();
    assert_eq!(request, b"request\0");

    write_worker_ready(&mut worker).await.unwrap();
    worker.write_all(b"response\xff").await.unwrap();
    worker.shutdown().await.unwrap();
    read_worker_ready(&mut ingress).await.unwrap();
    let mut response = Vec::new();
    ingress.read_to_end(&mut response).await.unwrap();
    assert_eq!(response, b"response\xff");
}

#[tokio::test]
async fn worker_rejection_and_overlong_readiness_have_distinct_errors() {
    let mut rejection = Vec::new();
    write_worker_error(&mut rejection).await.unwrap();
    assert_eq!(
        read_worker_ready(&mut rejection.as_slice()).await,
        Err(WorkerProtocolError::Rejected)
    );
    let oversized = format!("ERR {}\n", "x".repeat(WORKER_PRELUDE_LIMIT));
    assert_eq!(
        read_worker_ready(&mut oversized.as_bytes()).await,
        Err(WorkerProtocolError::Malformed)
    );
}
