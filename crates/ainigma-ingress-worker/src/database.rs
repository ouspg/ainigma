use std::time::Duration;

use serde::Serialize;
use sqlx::{PgPool, Row, postgres::PgPoolOptions};
use thiserror::Error;
use tokio::time::Instant;
use uuid::Uuid;

use crate::{
    handshake::TicketDigest,
    relay::{RelayAuthorization, RelayReport},
};

#[derive(Debug, Error)]
pub enum DatabaseError {
    #[error("database operation timed out")]
    Timeout,
    #[error("database contract failed: {0}")]
    Sql(#[from] sqlx::Error),
    #[error("database returned an invalid ingress contract: {0}")]
    Contract(&'static str),
}

#[derive(Clone)]
pub struct IngressDatabase {
    admission_pool: PgPool,
    control_pool: PgPool,
    process_generation: Uuid,
    query_timeout: Duration,
}

#[derive(Debug)]
pub enum Admission {
    Admitted(AdmittedSession),
    Denied(DeniedAdmission),
}

#[derive(Debug)]
pub struct DeniedAdmission {
    pub result_code: String,
    pub retry_after: Option<Duration>,
}

#[derive(Debug)]
pub struct AdmittedSession {
    pub session_id: Uuid,
    pub endpoint_id: Uuid,
    pub endpoint_generation: Uuid,
    pub unix_socket_path: String,
    pub expected_peer_uid: u32,
    pub authorization: RelayAuthorization,
    pub policy_revision: i32,
}

#[derive(Debug)]
pub struct Renewal {
    pub authorized: bool,
    pub result_code: String,
    pub authorization: Option<RelayAuthorization>,
}

#[derive(Serialize)]
struct UsageReport<'a> {
    session_id: Uuid,
    input_bytes: u64,
    output_bytes: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    outcome: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    reason: Option<&'a str>,
}

impl IngressDatabase {
    pub fn connect_lazy(
        database_url: &str,
        process_generation: Uuid,
        admission_connections: u32,
        control_connections: u32,
        query_timeout: Duration,
    ) -> Result<Self, DatabaseError> {
        let admission_pool = PgPoolOptions::new()
            .max_connections(admission_connections)
            .acquire_timeout(query_timeout)
            .connect_lazy(database_url)?;
        let control_pool = PgPoolOptions::new()
            .max_connections(control_connections)
            .acquire_timeout(query_timeout)
            .connect_lazy(database_url)?;
        Ok(Self {
            admission_pool,
            control_pool,
            process_generation,
            query_timeout,
        })
    }

    pub fn process_generation(&self) -> Uuid {
        self.process_generation
    }

    pub async fn start_process(&self) -> Result<(), DatabaseError> {
        self.timed(
            sqlx::query("select private.start_ingress_process($1)")
                .bind(self.process_generation)
                .execute(&self.control_pool),
        )
        .await?;
        Ok(())
    }

    pub async fn admit(
        &self,
        digest: TicketDigest,
        session_id: Uuid,
    ) -> Result<Admission, DatabaseError> {
        let request_started = Instant::now();
        let row = self
            .timed(
                sqlx::query(
                    "select admitted, result_code, \
                     greatest(0, floor(extract(epoch from (retry_at - clock_timestamp())) * 1000))::bigint as retry_ms, \
                     session_id, endpoint_id, endpoint_generation, unix_socket_path, expected_peer_uid, \
                     greatest(0, floor(extract(epoch from (hard_deadline_at - clock_timestamp())) * 1000))::bigint as hard_ms, \
                     idle_timeout_seconds, max_input_bytes, max_output_bytes, policy_revision \
                     from private.admit_challenge_connection($1, $2, $3)",
                )
                .bind(digest.as_bytes().as_slice())
                .bind(session_id)
                .bind(self.process_generation)
                .fetch_one(&self.admission_pool),
            )
            .await?;
        let admitted: bool = row.try_get("admitted")?;
        let result_code: String = row.try_get("result_code")?;
        if !admitted {
            let retry_ms: Option<i64> = row.try_get("retry_ms")?;
            return Ok(Admission::Denied(DeniedAdmission {
                result_code,
                retry_after: retry_ms.map(nonnegative_millis),
            }));
        }
        let hard_ms: i64 = required(&row, "hard_ms")?;
        let idle_seconds: i32 = required(&row, "idle_timeout_seconds")?;
        let input: i64 = required(&row, "max_input_bytes")?;
        let output: i64 = required(&row, "max_output_bytes")?;
        let expected_peer_uid: i64 = required(&row, "expected_peer_uid")?;
        let authorization = authorization(
            request_started,
            hard_ms,
            idle_seconds,
            input,
            output,
            Duration::from_secs(30),
        )?;
        Ok(Admission::Admitted(AdmittedSession {
            session_id: required(&row, "session_id")?,
            endpoint_id: required(&row, "endpoint_id")?,
            endpoint_generation: required(&row, "endpoint_generation")?,
            unix_socket_path: required(&row, "unix_socket_path")?,
            expected_peer_uid: u32::try_from(expected_peer_uid)
                .map_err(|_| DatabaseError::Contract("expected_peer_uid"))?,
            authorization,
            policy_revision: required(&row, "policy_revision")?,
        }))
    }

    pub async fn renew(
        &self,
        session_id: Uuid,
        input_bytes: u64,
        output_bytes: u64,
    ) -> Result<Renewal, DatabaseError> {
        let request_started = Instant::now();
        let reports = serde_json::to_value([UsageReport {
            session_id,
            input_bytes,
            output_bytes,
            outcome: None,
            reason: None,
        }])
        .map_err(|_| DatabaseError::Contract("renewal report"))?;
        let row = self
            .timed(
                sqlx::query(
                    "select renewed, result_code, \
                     greatest(0, floor(extract(epoch from (lease_expires_at - clock_timestamp())) * 1000))::bigint as lease_ms, \
                     greatest(0, floor(extract(epoch from (hard_deadline_at - clock_timestamp())) * 1000))::bigint as hard_ms, \
                     idle_timeout_seconds, max_input_bytes, max_output_bytes \
                     from private.renew_challenge_sessions($1, $2)",
                )
                .bind(self.process_generation)
                .bind(reports)
                .fetch_one(&self.control_pool),
            )
            .await?;
        let authorized: bool = row.try_get("renewed")?;
        let result_code = row.try_get("result_code")?;
        let authorization = if authorized {
            Some(authorization(
                request_started,
                required(&row, "hard_ms")?,
                required(&row, "idle_timeout_seconds")?,
                required(&row, "max_input_bytes")?,
                required(&row, "max_output_bytes")?,
                nonnegative_millis(required(&row, "lease_ms")?),
            )?)
        } else {
            None
        };
        Ok(Renewal {
            authorized,
            result_code,
            authorization,
        })
    }

    pub async fn close(
        &self,
        session_id: Uuid,
        report: RelayReport,
        detail: &str,
    ) -> Result<(), DatabaseError> {
        let detail = bounded_reason(detail);
        let reports = serde_json::to_value([UsageReport {
            session_id,
            input_bytes: report.input_bytes,
            output_bytes: report.output_bytes,
            outcome: Some(report.reason.outcome()),
            reason: Some(detail),
        }])
        .map_err(|_| DatabaseError::Contract("closure report"))?;
        self.timed(
            sqlx::query("select * from private.close_challenge_sessions($1, $2)")
                .bind(self.process_generation)
                .bind(reports)
                .execute(&self.control_pool),
        )
        .await?;
        Ok(())
    }

    async fn timed<F, T>(&self, future: F) -> Result<T, DatabaseError>
    where
        F: std::future::Future<Output = Result<T, sqlx::Error>>,
    {
        tokio::time::timeout(self.query_timeout, future)
            .await
            .map_err(|_| DatabaseError::Timeout)?
            .map_err(DatabaseError::Sql)
    }
}

fn required<T>(row: &sqlx::postgres::PgRow, name: &'static str) -> Result<T, DatabaseError>
where
    T: for<'r> sqlx::Decode<'r, sqlx::Postgres> + sqlx::Type<sqlx::Postgres>,
{
    row.try_get::<Option<T>, _>(name)?
        .ok_or(DatabaseError::Contract(name))
}

fn authorization(
    request_started: Instant,
    hard_ms: i64,
    idle_seconds: i32,
    input: i64,
    output: i64,
    lease_duration: Duration,
) -> Result<RelayAuthorization, DatabaseError> {
    let idle_seconds =
        u64::try_from(idle_seconds).map_err(|_| DatabaseError::Contract("idle_timeout_seconds"))?;
    let input = u64::try_from(input).map_err(|_| DatabaseError::Contract("max_input_bytes"))?;
    let output = u64::try_from(output).map_err(|_| DatabaseError::Contract("max_output_bytes"))?;
    let hard_duration = nonnegative_millis(hard_ms);
    let hard_deadline = request_started + hard_duration;
    Ok(RelayAuthorization {
        authorized: hard_deadline > Instant::now(),
        lease_deadline: request_started + lease_duration.min(hard_duration),
        hard_deadline,
        idle_timeout: Duration::from_secs(idle_seconds),
        max_input_bytes: input,
        max_output_bytes: output,
    })
}

fn nonnegative_millis(value: i64) -> Duration {
    Duration::from_millis(u64::try_from(value).unwrap_or(0))
}

fn bounded_reason(reason: &str) -> &str {
    let maximum = 255.min(reason.len());
    let mut boundary = maximum;
    while !reason.is_char_boundary(boundary) {
        boundary -= 1;
    }
    &reason[..boundary]
}

#[cfg(test)]
mod tests {
    use super::{authorization, bounded_reason};
    use std::time::Duration;
    use tokio::time::Instant;

    #[test]
    fn closure_reasons_are_utf8_safe_and_bounded() {
        let reason = "é".repeat(200);
        assert!(bounded_reason(&reason).len() <= 255);
        assert!(bounded_reason(&reason).is_char_boundary(bounded_reason(&reason).len()));
    }

    #[test]
    fn database_round_trip_time_never_extends_a_deadline() {
        let request_started = Instant::now() - Duration::from_secs(2);
        let authorization = authorization(
            request_started,
            1_000,
            30,
            1_024,
            1_024,
            Duration::from_secs(30),
        )
        .unwrap();
        assert!(!authorization.authorized);
        assert!(authorization.hard_deadline <= Instant::now());
    }
}
