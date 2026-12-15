use std::{sync::Arc, time::Duration};

use ainigma_ingress_worker::{
    config::IngressConfig,
    database::{Admission, IngressDatabase, Renewal},
    handshake::{AdmissionTicket, ClientProtocol, ErrorStatus, read_handshake},
    relay::{
        RelayAuthorization, RelayCloseReason, RelayMeter, RelayReport, relay_buffered_metered,
    },
    worker_protocol::{read_worker_ready, write_session_prelude},
};
use thiserror::Error;
use tokio::{
    io::AsyncWriteExt,
    net::{TcpListener, TcpStream, UnixStream},
    sync::{Semaphore, watch},
    time::{Instant, timeout_at},
};
use tracing_subscriber::EnvFilter;
use uuid::Uuid;

#[derive(Debug, Error)]
enum IngressError {
    #[error("configuration failed: {0}")]
    Config(#[from] ainigma_ingress_worker::config::ConfigError),
    #[error("database failed: {0}")]
    Database(#[from] ainigma_ingress_worker::database::DatabaseError),
    #[error("listener failed: {0}")]
    Io(#[from] std::io::Error),
}

struct Limits {
    handshakes: Arc<Semaphore>,
    admissions: Semaphore,
    backend_opens: Semaphore,
    sessions: Semaphore,
}

struct Runtime {
    config: IngressConfig,
    database: IngressDatabase,
    limits: Limits,
}

#[tokio::main]
async fn main() -> Result<(), IngressError> {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .init();
    let config = IngressConfig::from_env()?;
    let database = IngressDatabase::connect_lazy(
        &config.database_url,
        config.process_generation,
        config.database_connections,
        config.control_database_connections,
        config.database_timeout,
    )?;
    let listener = TcpListener::bind(config.listen).await?;
    database.start_process().await?;
    let runtime = Arc::new(Runtime {
        limits: Limits {
            handshakes: Arc::new(Semaphore::new(config.max_handshakes)),
            admissions: Semaphore::new(config.max_admissions),
            backend_opens: Semaphore::new(config.max_backend_opens),
            sessions: Semaphore::new(config.max_sessions),
        },
        config,
        database,
    });
    tracing::info!(
        listen = %runtime.config.listen,
        process_generation = %runtime.config.process_generation,
        "ingress ready"
    );

    let heartbeats = runtime.database.heartbeats();
    tokio::pin!(heartbeats);
    loop {
        tokio::select! {
            error = &mut heartbeats => return Err(error.into()),
            accepted = listener.accept() => {
                let (mut stream, peer) = accepted?;
                let Ok(handshake_permit) = Arc::clone(&runtime.limits.handshakes).try_acquire_owned() else {
                    let _ = stream
                        .write_all(ClientProtocol::Raw.error_response(ErrorStatus::Busy))
                        .await;
                    continue;
                };
                let runtime = Arc::clone(&runtime);
                tokio::spawn(async move {
                    let result = handle_connection(
                        &mut stream,
                        &runtime,
                        handshake_permit,
                    ).await;
                    if let Err(error) = result {
                        tracing::debug!(%peer, error = %error, "challenge connection closed before relay completion");
                    }
                });
            }
            signal = tokio::signal::ctrl_c() => {
                signal?;
                tracing::info!("ingress shutdown requested");
                break;
            }
        }
    }
    Ok(())
}

async fn handle_connection(
    stream: &mut TcpStream,
    runtime: &Runtime,
    handshake_permit: tokio::sync::OwnedSemaphorePermit,
) -> Result<(), String> {
    let Runtime {
        config,
        database,
        limits,
    } = runtime;
    let handshake = match read_handshake(stream, &config.public_authority).await {
        Ok(handshake) => handshake,
        Err(error) => {
            if let Some(protocol) = error.protocol_hint() {
                let _ = stream
                    .write_all(protocol.error_response(ErrorStatus::BadRequest))
                    .await;
            }
            return Err(error.to_string());
        }
    };
    drop(handshake_permit);
    let protocol = handshake.protocol();
    let managed = matches!(handshake.ticket(), AdmissionTicket::Managed { .. });
    let session_permit = match limits.sessions.try_acquire() {
        Ok(permit) => permit,
        Err(_) => {
            write_error(stream, protocol, ErrorStatus::Busy).await;
            return Ok(());
        }
    };
    let admission_permit = match limits.admissions.try_acquire() {
        Ok(permit) => permit,
        Err(_) => {
            write_error(stream, protocol, ErrorStatus::Busy).await;
            return Ok(());
        }
    };
    let session_id = Uuid::new_v4();
    let admission = match database.admit(handshake.ticket(), session_id).await {
        Ok(admission) => admission,
        Err(error) => {
            tracing::debug!(%error, "challenge admission query failed");
            write_error(stream, protocol, ErrorStatus::Unavailable).await;
            return Ok(());
        }
    };
    drop(admission_permit);
    let mut admitted = match admission {
        Admission::Admitted(session) => session,
        Admission::Denied(denied) => {
            let status = match denied.result_code.as_str() {
                "invalid_ticket" => ErrorStatus::Unauthorized,
                "access_closed" if managed => ErrorStatus::Unauthorized,
                "admission_restricted" => ErrorStatus::Restricted,
                "session_limit" => ErrorStatus::Busy,
                _ => ErrorStatus::Unavailable,
            };
            if let Some(retry_after) = denied.retry_after {
                tracing::debug!(
                    result_code = denied.result_code,
                    retry_after_ms = retry_after.as_millis(),
                    "challenge admission denied"
                );
            }
            if status == ErrorStatus::Restricted {
                write_restricted_error(stream, protocol, denied.retry_after).await;
            } else {
                write_error(stream, protocol, status).await;
            }
            return Ok(());
        }
    };

    let backend_permit = match limits.backend_opens.try_acquire() {
        Ok(permit) => permit,
        Err(_) => {
            close_failed_open(
                database,
                admitted.session_id,
                "backend opening capacity exhausted",
            )
            .await;
            write_error(stream, protocol, ErrorStatus::Busy).await;
            return Ok(());
        }
    };
    let mut worker = match tokio::time::timeout(
        config.backend_open_timeout,
        UnixStream::connect(&admitted.unix_socket_path),
    )
    .await
    {
        Ok(Ok(worker)) => worker,
        _ => {
            close_failed_open(database, admitted.session_id, "worker socket unavailable").await;
            write_error(stream, protocol, ErrorStatus::Unavailable).await;
            return Ok(());
        }
    };
    if !peer_uid_matches(&worker, admitted.expected_peer_uid) {
        close_failed_open(
            database,
            admitted.session_id,
            "worker peer identity mismatch",
        )
        .await;
        write_error(stream, protocol, ErrorStatus::Unavailable).await;
        return Ok(());
    }
    if write_session_prelude(&mut worker, admitted.session_id)
        .await
        .is_err()
        || read_worker_ready(&mut worker).await.is_err()
    {
        close_failed_open(
            database,
            admitted.session_id,
            "worker rejected backend opening",
        )
        .await;
        write_error(stream, protocol, ErrorStatus::Unavailable).await;
        return Ok(());
    }
    drop(backend_permit);
    // Admission reserved the route; the worker has now claimed it. Fetch the
    // actual lease, capped by the lab expiry, before forwarding early payloads.
    admitted.authorization = match database.renew(admitted.session_id, 0, 0).await {
        Ok(Renewal {
            authorization: Some(authorization),
            ..
        }) if authorization.authorized => authorization,
        result => {
            tracing::debug!(?result, "initial ingress relay authorization unavailable");
            let status = match result {
                Ok(renewal) if managed && renewal.result_code == "authorization_expired" => {
                    ErrorStatus::Unauthorized
                }
                _ => ErrorStatus::Unavailable,
            };
            close_failed_open(
                database,
                admitted.session_id,
                "backend authorization unavailable",
            )
            .await;
            write_error(stream, protocol, status).await;
            return Ok(());
        }
    };
    // Managed gateways must also stop writing buffered HTTP responses at expiry.
    let deadline = admitted
        .authorization
        .hard_deadline
        .min(admitted.authorization.lease_deadline);
    let remaining = deadline.saturating_duration_since(Instant::now());
    if remaining.is_zero()
        || !matches!(
            timeout_at(
                deadline,
                stream.write_all(&handshake.success_response(remaining))
            )
            .await,
            Ok(Ok(()))
        )
    {
        close_failed_open(database, admitted.session_id, "admission reply failed").await;
        return Ok(());
    }

    let (authorization_tx, authorization_rx) = watch::channel(admitted.authorization);
    let meter = RelayMeter::default();
    let renewal = renew_ingress_lease(database, admitted.session_id, authorization_tx, &meter);
    let relay = relay_buffered_metered(
        stream,
        &mut worker,
        handshake.early_payload(),
        authorization_rx,
        &meter,
    );
    tokio::pin!(renewal, relay);
    let report = tokio::select! {
        result = &mut relay => relay_report(result),
        () = &mut renewal => relay_report(relay.await),
    };
    if let Err(error) = database
        .close(admitted.session_id, report, report.reason.outcome())
        .await
    {
        // The database lease still bounds recovery, but losing a close report
        // affects slot release and telemetry and must remain observable.
        tracing::warn!(%error, "challenge session close report failed");
    }
    drop(session_permit);
    Ok(())
}

fn peer_uid_matches(worker: &UnixStream, expected: u32) -> bool {
    worker
        .peer_cred()
        .map(|credential| credential.uid() == expected)
        .unwrap_or(false)
}

async fn renew_ingress_lease(
    database: &IngressDatabase,
    session_id: Uuid,
    authorization: watch::Sender<RelayAuthorization>,
    meter: &RelayMeter,
) {
    let mut interval = tokio::time::interval(Duration::from_secs(10));
    interval.tick().await;
    loop {
        interval.tick().await;
        let (input_bytes, output_bytes) = meter.snapshot();
        match database.renew(session_id, input_bytes, output_bytes).await {
            Ok(renewal) if renewal.authorized => {
                if let Some(updated) = renewal.authorization
                    && authorization.send(updated).is_err()
                {
                    return;
                }
            }
            Ok(renewal) => {
                tracing::debug!(
                    result_code = renewal.result_code,
                    "ingress session renewal denied"
                );
                let mut revoked = *authorization.borrow();
                revoked.authorized = false;
                let _ = authorization.send(revoked);
                return;
            }
            Err(error) => {
                // The current lease remains authoritative. Repeated failures
                // naturally close the stream at its deadline.
                tracing::debug!(%error, "ingress session renewal failed");
            }
        }
    }
}

fn relay_report(
    result: Result<RelayReport, ainigma_ingress_worker::relay::RelayError>,
) -> RelayReport {
    result.unwrap_or(RelayReport {
        input_bytes: 0,
        output_bytes: 0,
        reason: RelayCloseReason::PeerError,
    })
}

async fn close_failed_open(database: &IngressDatabase, session_id: Uuid, reason: &str) {
    if let Err(error) = database
        .close(
            session_id,
            RelayReport {
                input_bytes: 0,
                output_bytes: 0,
                reason: RelayCloseReason::PeerError,
            },
            reason,
        )
        .await
    {
        tracing::warn!(%error, "failed backend opening could not be reported");
    }
}

async fn write_error(stream: &mut TcpStream, protocol: ClientProtocol, status: ErrorStatus) {
    let _ = stream.write_all(protocol.error_response(status)).await;
    let _ = stream.shutdown().await;
}

async fn write_restricted_error(
    stream: &mut TcpStream,
    protocol: ClientProtocol,
    retry_after: Option<Duration>,
) {
    if let Some(retry_after) = retry_after {
        let _ = stream
            .write_all(&protocol.restricted_response(retry_after))
            .await;
    } else {
        let _ = stream
            .write_all(protocol.error_response(ErrorStatus::Restricted))
            .await;
    }
    let _ = stream.shutdown().await;
}
