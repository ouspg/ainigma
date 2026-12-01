use sqlx::{PgPool, Row};
use std::error::Error;
use uuid::Uuid;

/// The recovery policy for the database error handlers.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum DatabaseRecovery {
    /// The connection failed, or the server is temporarily unavailable.
    /// Retry the pass after a backoff delay. The queue leases control the
    /// recovery.
    RetryPass,
    /// The server rejected the input or the current domain state. A workflow
    /// can record a bounded job retry. The polling loop must not retry this
    /// error.
    RejectedOperation,
    /// The configuration, the permissions, the schema, or the client is
    /// wrong, or the error is unknown. Keep the cause and stop polling.
    Stop,
}

/// The database conditions that this worker identifies. Unknown server errors
/// and unknown SQLx errors have their own variants. The default policy for
/// those variants is to stop.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum DatabaseErrorKind {
    Transport,
    PoolTimedOut,
    PoolClosed,
    ClientConfiguration,
    ClientError,
    ConnectionException,
    UnableToEstablishConnection,
    ConnectionDoesNotExist,
    ConnectionFailure,
    TransactionResolutionUnknown,
    SerializationFailure,
    StatementCompletionUnknown,
    DeadlockDetected,
    TooManyConnections,
    LockNotAvailable,
    QueryCanceled,
    AdminShutdown,
    CrashShutdown,
    CannotConnectNow,
    IdleSessionTimeout,
    /// The lease, the repository binding, or an authorization precondition is
    /// no longer correct. This condition alone does not show that the database
    /// is unavailable.
    ObjectNotInPrerequisiteState,
    /// The RPC rejected one of its arguments.
    InvalidParameterValue,
    /// The RPC did not find the database record that it needs.
    NoDataFound,
    InvalidPassword,
    InsufficientPrivilege,
    UndefinedTable,
    UndefinedFunction,
    InvalidCatalogName,
    ProtocolViolation,
    UnknownSqlState,
}

impl DatabaseErrorKind {
    /// Inspect the error chain at the handling boundary. The function returns
    /// `None` for an error that is not from the database. It maps each SQLx
    /// error to a named condition.
    pub(crate) fn classify(mut error: &(dyn Error + 'static)) -> Option<Self> {
        loop {
            if let Some(error) = error.downcast_ref::<sqlx::Error>() {
                return Some(match error {
                    sqlx::Error::Io(_) => Self::Transport,
                    sqlx::Error::PoolTimedOut => Self::PoolTimedOut,
                    sqlx::Error::PoolClosed => Self::PoolClosed,
                    sqlx::Error::Configuration(_) => Self::ClientConfiguration,
                    sqlx::Error::Database(error) => error
                        .code()
                        .map_or(Self::UnknownSqlState, |code| Self::from_sqlstate(&code)),
                    _ => Self::ClientError,
                });
            }
            error = error.source()?;
        }
    }

    /// The SQLSTATE literals occur only in this decoder and in its contract
    /// tests.
    fn from_sqlstate(code: &str) -> Self {
        match code {
            "08000" => Self::ConnectionException,
            "08001" => Self::UnableToEstablishConnection,
            "08003" => Self::ConnectionDoesNotExist,
            "08006" => Self::ConnectionFailure,
            "08007" => Self::TransactionResolutionUnknown,
            "40001" => Self::SerializationFailure,
            "40003" => Self::StatementCompletionUnknown,
            "40P01" => Self::DeadlockDetected,
            "53300" => Self::TooManyConnections,
            "55P03" => Self::LockNotAvailable,
            "57014" => Self::QueryCanceled,
            "57P01" => Self::AdminShutdown,
            "57P02" => Self::CrashShutdown,
            "57P03" => Self::CannotConnectNow,
            "57P05" => Self::IdleSessionTimeout,
            "55000" => Self::ObjectNotInPrerequisiteState,
            "22023" => Self::InvalidParameterValue,
            "P0002" => Self::NoDataFound,
            "28P01" => Self::InvalidPassword,
            "42501" => Self::InsufficientPrivilege,
            "42P01" => Self::UndefinedTable,
            "42883" => Self::UndefinedFunction,
            "3D000" => Self::InvalidCatalogName,
            "08P01" => Self::ProtocolViolation,
            _ => Self::UnknownSqlState,
        }
    }

    /// Match every condition. A new condition needs an explicit policy.
    pub(crate) fn recovery(self) -> DatabaseRecovery {
        match self {
            Self::Transport
            | Self::PoolTimedOut
            | Self::ConnectionException
            | Self::UnableToEstablishConnection
            | Self::ConnectionDoesNotExist
            | Self::ConnectionFailure
            | Self::TransactionResolutionUnknown
            | Self::SerializationFailure
            | Self::StatementCompletionUnknown
            | Self::DeadlockDetected
            | Self::TooManyConnections
            | Self::LockNotAvailable
            | Self::QueryCanceled
            | Self::AdminShutdown
            | Self::CrashShutdown
            | Self::CannotConnectNow
            | Self::IdleSessionTimeout => DatabaseRecovery::RetryPass,

            Self::ObjectNotInPrerequisiteState
            | Self::InvalidParameterValue
            | Self::NoDataFound => DatabaseRecovery::RejectedOperation,

            Self::PoolClosed
            | Self::ClientConfiguration
            | Self::ClientError
            | Self::InvalidPassword
            | Self::InsufficientPrivilege
            | Self::UndefinedTable
            | Self::UndefinedFunction
            | Self::InvalidCatalogName
            | Self::ProtocolViolation
            | Self::UnknownSqlState => DatabaseRecovery::Stop,
        }
    }
}

/// The invitation fields for one approved external access record.
#[derive(Debug, sqlx::FromRow)]
pub(crate) struct InvitationData {
    pub provider_kind: String,
    pub provider_issuer: String,
    /// The configured group handle, for example a GitHub organization login.
    pub external_group_handle: String,
    /// The configured stable group ID. The worker must verify this ID.
    pub external_group_id: String,
    /// The approved stable external user ID, if the request has one.
    pub external_user_id: Option<String>,
    /// An email job needs an explicit target. An ID job uses the
    /// `external_user_id` value.
    pub invitation_target: Option<String>,
    pub email_domain_enforced: bool,
    pub email_domain_suffixes: Vec<String>,
}

/// One approved external access record that the worker can reconcile.
#[derive(Debug, sqlx::FromRow)]
pub(crate) struct AccessToReconcile {
    /// The recorded invitation retention result. The database sets the flag
    /// when the retention window has passed.
    pub invitation_expired: bool,
    pub offering_id: Uuid,
    pub profile_id: Uuid,
    pub offering_key: String,
    pub provider_kind: String,
    pub provider_issuer: String,
    pub expected_external_group_id: String,
    pub expected_external_group_handle: String,
    /// The invitation delivery method of the queued job.
    pub invitation_method: String,
    pub external_user_id: Option<String>,
    /// The cached provider handle. The handle can change.
    pub external_user_handle: Option<String>,
    pub external_invitation_id: Option<String>,
    pub state: String,
}

/// A claimed invitation delivery from the PGMQ queue.
#[derive(Debug, sqlx::FromRow)]
pub(crate) struct InvitationJob {
    pub offering_id: Uuid,
    pub profile_id: Uuid,
    pub invitation_method: String,
    /// The queue message ID. The worker sends it back with the result.
    pub message_id: i64,
    /// The PGMQ read count. It fences a stale result from an older claim.
    pub receipt: i32,
}

/// A claimed repository provisioning job with its lease.
#[derive(Clone, Debug)]
pub(crate) struct RepositoryJob {
    pub offering_id: Uuid,
    pub profile_id: Uuid,
    pub offering_key: String,
    pub provider_kind: String,
    pub provider_issuer: String,
    pub external_group_handle: String,
    pub repository_template_owner: String,
    pub repository_template_name: String,
    pub repository_name: Option<String>,
    pub external_user_handle: Option<String>,
    pub external_user_id: String,
    /// The lease token. The database accepts a result only for this lease.
    pub lease_token: Uuid,
}

/// A claimed webhook delivery. The payload is a hint, not authorization.
#[derive(Clone, Debug)]
pub(crate) struct WebhookEvent {
    pub provider_kind: String,
    pub delivery_id: String,
    pub event_name: String,
    pub action: Option<String>,
    pub lease_token: Uuid,
    pub attempt_count: i32,
    pub payload: serde_json::Value,
}

/// Read the invitation fields for one approved access record. Return an error
/// when no approved record exists.
pub(crate) async fn invitation_data(
    database: &PgPool,
    offering_id: Uuid,
    profile_id: Uuid,
) -> Result<InvitationData, Box<dyn Error>> {
    Ok(sqlx::query_as::<_, InvitationData>(
        r#"select a.provider_kind, a.provider_issuer,
                  a.expected_external_group_handle as external_group_handle,
                  a.expected_external_group_id as external_group_id,
                  a.external_user_id, a.invitation_target,
                  g.email_domain_enforced,
                  array(select d.domain_suffix from private.track_external_email_domains d
                    where d.track_key = g.track_key) as email_domain_suffixes
           from private.list_external_offering_access_to_reconcile() a
           join public.offerings c on c.id = a.offering_id
           join private.track_external_groups g on g.track_key = c.track_key
           where a.offering_id = $1 and a.profile_id = $2"#,
    )
    .bind(offering_id)
    .bind(profile_id)
    .fetch_optional(database)
    .await?
    .ok_or("approved external access record not found")?)
}

/// List the access records for one provider kind. Revoked records are
/// excluded.
pub(crate) async fn access_to_reconcile(
    database: &PgPool,
    provider_kind: &str,
) -> Result<Vec<AccessToReconcile>, Box<dyn Error>> {
    Ok(sqlx::query_as::<_, AccessToReconcile>(
        r#"select offering_id, profile_id, offering_key, provider_kind, provider_issuer,
                  expected_external_group_id, expected_external_group_handle,
                  external_user_id, external_user_handle, external_invitation_id,
                  invitation_method::text, state::text, invitation_expired
           from private.list_external_offering_access_to_reconcile()
           where state <> 'revoked' and provider_kind = $1"#,
    )
    .bind(provider_kind)
    .fetch_all(database)
    .await?)
}

/// Claim the next invitation delivery for this provider. Return `None` when
/// no delivery is ready.
pub(crate) async fn claim_invitation(
    database: &PgPool,
    provider_kind: &str,
    offering_id: Option<Uuid>,
    profile_id: Option<Uuid>,
) -> Result<Option<InvitationJob>, Box<dyn Error>> {
    Ok(sqlx::query_as::<_, InvitationJob>(
        "select * from private.claim_external_invitation($1, $2, $3)",
    )
    .bind(provider_kind)
    .bind(offering_id)
    .bind(profile_id)
    .fetch_optional(database)
    .await?)
}

/// Record the invitation result and acknowledge or defer the delivery. A
/// retryable error keeps the delivery with a bounded delay.
pub(crate) async fn complete_invitation(
    database: &PgPool,
    job: &InvitationJob,
    invitation_id: Option<&str>,
    member_login: Option<&str>,
    error: Option<&crate::platform::ProviderError>,
) -> Result<(), Box<dyn Error>> {
    sqlx::query("select private.complete_external_invitation($1, $2, $3, $4, $5, $6, $7, $8)")
        .bind(job.offering_id)
        .bind(job.profile_id)
        .bind(job.message_id)
        .bind(job.receipt)
        .bind(invitation_id)
        .bind(member_login)
        .bind(error.map(|error| error.code()))
        .bind(error.is_some_and(|error| error.is_retryable()))
        .execute(database)
        .await?;
    Ok(())
}

/// Record a non-active access state and an optional failure code.
pub(crate) async fn record_status(
    database: &PgPool,
    offering_id: Uuid,
    profile_id: Uuid,
    state: &str,
    failure_code: Option<&str>,
) -> Result<(), Box<dyn Error>> {
    sqlx::query!(
        "select private.record_external_offering_access_status($1, $2, $3::text::private.external_offering_access_state, $4)",
        offering_id,
        profile_id,
        state,
        failure_code
    )
    .execute(database)
    .await?;
    Ok(())
}

/// Record a check failure without a state change. The confirmed access state
/// is preserved.
pub(crate) async fn record_check_failure(
    database: &PgPool,
    offering_id: Uuid,
    profile_id: Uuid,
    failure_code: &str,
) -> Result<(), Box<dyn Error>> {
    sqlx::query!(
        "select private.record_external_offering_access_check_failure($1, $2, $3)",
        offering_id,
        profile_id,
        failure_code
    )
    .execute(database)
    .await?;
    Ok(())
}

/// Count one membership absence. Return `true` when the absence count reached
/// the revocation threshold.
pub(crate) async fn record_membership_absence(
    database: &PgPool,
    offering_id: Uuid,
    profile_id: Uuid,
) -> Result<bool, Box<dyn Error>> {
    let row = sqlx::query!(
        "select private.record_external_offering_access_membership_absence($1, $2) as revoked",
        offering_id,
        profile_id
    )
    .fetch_one(database)
    .await?;
    Ok(row.revoked.unwrap_or(false))
}

/// Record a confirmed active membership and activate the offering membership.
/// The database fences the group ID and the identity values.
#[allow(clippy::too_many_arguments)]
pub(crate) async fn confirm_access(
    database: &PgPool,
    offering_id: Uuid,
    profile_id: Uuid,
    external_group_id: &str,
    external_group_handle: &str,
    external_invitation_id: Option<&str>,
    external_user_id: &str,
    external_user_handle: &str,
) -> Result<(), Box<dyn Error>> {
    sqlx::query!(
        "select private.confirm_external_offering_access($1, $2, $3, $4, $5, $6, $7)",
        offering_id,
        profile_id,
        external_group_id,
        external_group_handle,
        external_invitation_id,
        external_user_id,
        external_user_handle
    )
    .execute(database)
    .await?;
    Ok(())
}

/// Claim the next repository job for this provider. Return `None` when no job
/// is ready. A job is claimable only if the access record is active and was
/// checked recently.
pub(crate) async fn claim_repository_job(
    database: &PgPool,
    provider_kind: &str,
    offering_id: Option<Uuid>,
    profile_id: Option<Uuid>,
) -> Result<Option<RepositoryJob>, Box<dyn Error>> {
    let row = sqlx::query!(
        r#"select offering_id, profile_id, offering_key, provider_kind, provider_issuer,
                  external_group_handle,
                  repository_template_owner, repository_template_name,
                  repository_name, external_user_handle, external_user_id, lease_token
           from private.claim_offering_repository_provisioning($1, $2, $3, $4)"#,
        1_i32,
        offering_id,
        profile_id,
        provider_kind
    )
    .fetch_optional(database)
    .await?;

    row.map(|row| {
        Ok(RepositoryJob {
            offering_id: row
                .offering_id
                .ok_or("database returned no repository offering ID")?,
            profile_id: row
                .profile_id
                .ok_or("database returned no repository profile ID")?,
            offering_key: row
                .offering_key
                .ok_or("database returned no repository offering key")?,
            provider_kind: row
                .provider_kind
                .ok_or("database returned no repository provider kind")?,
            provider_issuer: row
                .provider_issuer
                .ok_or("database returned no repository provider issuer")?,
            external_group_handle: row
                .external_group_handle
                .ok_or("database returned no repository external provider group slug")?,
            repository_template_owner: row
                .repository_template_owner
                .ok_or("database returned no repository template owner")?,
            repository_template_name: row
                .repository_template_name
                .ok_or("database returned no repository template name")?,
            repository_name: row.repository_name,
            external_user_handle: row.external_user_handle,
            external_user_id: row
                .external_user_id
                .ok_or("database returned no repository external user ID")?,
            lease_token: row
                .lease_token
                .ok_or("database returned no repository lease token")?,
        })
    })
    .transpose()
}

/// Record a completed repository job for the given lease. The database rejects
/// a stale lease and a different repository binding.
pub(crate) async fn complete_repository_job(
    database: &PgPool,
    job: &RepositoryJob,
    repository_id: &str,
    repository_name: &str,
    repository_url: &str,
) -> Result<(), Box<dyn Error>> {
    sqlx::query!(
        "select private.complete_offering_repository_provisioning($1, $2, $3, $4, $5, $6)",
        job.offering_id,
        job.profile_id,
        job.lease_token,
        repository_id,
        repository_name,
        repository_url
    )
    .execute(database)
    .await?;
    Ok(())
}

/// Record a job failure code and the retry decision for the given lease.
pub(crate) async fn fail_repository_job(
    database: &PgPool,
    job: &RepositoryJob,
    error_code: &str,
    retryable: bool,
) -> Result<(), Box<dyn Error>> {
    sqlx::query!(
        "select private.record_offering_repository_provisioning_failure($1, $2, $3, $4, $5)",
        job.offering_id,
        job.profile_id,
        job.lease_token,
        error_code,
        retryable
    )
    .execute(database)
    .await?;
    Ok(())
}

/// Claim a durable hint; its payload is never authorization.
pub(crate) async fn claim_webhook_event(
    database: &PgPool,
    provider_kind: &str,
) -> Result<Option<WebhookEvent>, Box<dyn Error>> {
    let row = sqlx::query(
        r#"select provider_kind, delivery_id, event_name, action, lease_token, attempt_count, payload
           from private.claim_external_platform_webhook($1::private.external_provider_kind)"#,
    )
    .bind(provider_kind)
    .fetch_optional(database)
    .await?;

    row.map(|row| {
        Ok(WebhookEvent {
            provider_kind: row.try_get("provider_kind")?,
            delivery_id: row.try_get("delivery_id")?,
            event_name: row.try_get("event_name")?,
            action: row.try_get("action")?,
            lease_token: row.try_get("lease_token")?,
            attempt_count: row.try_get("attempt_count")?,
            payload: row.try_get("payload")?,
        })
    })
    .transpose()
}

/// Acknowledge a webhook delivery for the given lease. A stale token or a
/// duplicate call has no effect.
pub(crate) async fn complete_webhook_event(
    database: &PgPool,
    event: &WebhookEvent,
) -> Result<(), Box<dyn Error>> {
    sqlx::query(
        r#"select private.complete_external_platform_webhook(
                  $1::private.external_provider_kind,
                  $2::private.external_webhook_delivery_id,
                  $3)"#,
    )
    .bind(&event.provider_kind)
    .bind(&event.delivery_id)
    .bind(event.lease_token)
    .execute(database)
    .await?;
    Ok(())
}

#[cfg(test)]
mod error_tests {
    use super::{DatabaseErrorKind as Kind, DatabaseRecovery as Recovery};

    /// Keep the server contract stable. A connection failure and a contention
    /// failure are retryable. An RPC rejection is a workflow decision. An
    /// unknown code stops the work.
    #[test]
    fn sqlstates_have_named_conditions_and_explicit_recovery() {
        let cases = [
            ("08000", Kind::ConnectionException, Recovery::RetryPass),
            (
                "08001",
                Kind::UnableToEstablishConnection,
                Recovery::RetryPass,
            ),
            ("08003", Kind::ConnectionDoesNotExist, Recovery::RetryPass),
            ("08006", Kind::ConnectionFailure, Recovery::RetryPass),
            (
                "08007",
                Kind::TransactionResolutionUnknown,
                Recovery::RetryPass,
            ),
            ("40001", Kind::SerializationFailure, Recovery::RetryPass),
            (
                "40003",
                Kind::StatementCompletionUnknown,
                Recovery::RetryPass,
            ),
            ("40P01", Kind::DeadlockDetected, Recovery::RetryPass),
            ("53300", Kind::TooManyConnections, Recovery::RetryPass),
            ("55P03", Kind::LockNotAvailable, Recovery::RetryPass),
            ("57014", Kind::QueryCanceled, Recovery::RetryPass),
            ("57P01", Kind::AdminShutdown, Recovery::RetryPass),
            ("57P02", Kind::CrashShutdown, Recovery::RetryPass),
            ("57P03", Kind::CannotConnectNow, Recovery::RetryPass),
            ("57P05", Kind::IdleSessionTimeout, Recovery::RetryPass),
            (
                "55000",
                Kind::ObjectNotInPrerequisiteState,
                Recovery::RejectedOperation,
            ),
            (
                "22023",
                Kind::InvalidParameterValue,
                Recovery::RejectedOperation,
            ),
            ("P0002", Kind::NoDataFound, Recovery::RejectedOperation),
            ("28P01", Kind::InvalidPassword, Recovery::Stop),
            ("42501", Kind::InsufficientPrivilege, Recovery::Stop),
            ("42P01", Kind::UndefinedTable, Recovery::Stop),
            ("42883", Kind::UndefinedFunction, Recovery::Stop),
            ("3D000", Kind::InvalidCatalogName, Recovery::Stop),
            ("08P01", Kind::ProtocolViolation, Recovery::Stop),
            ("XX000", Kind::UnknownSqlState, Recovery::Stop),
            ("ZZ999", Kind::UnknownSqlState, Recovery::Stop),
        ];
        for (code, kind, recovery) in cases {
            assert_eq!(Kind::from_sqlstate(code), kind, "{code}");
            assert_eq!(kind.recovery(), recovery, "{code}");
        }
    }

    /// Check that SQLx transport errors and pool errors use the same policy as
    /// server errors. Check also that an unrelated error does not look like a
    /// database outage.
    #[test]
    fn classifies_client_errors_without_losing_the_source() {
        let cases = [
            (
                sqlx::Error::Io(std::io::ErrorKind::ConnectionReset.into()),
                Kind::Transport,
                Recovery::RetryPass,
            ),
            (
                sqlx::Error::PoolTimedOut,
                Kind::PoolTimedOut,
                Recovery::RetryPass,
            ),
            (sqlx::Error::PoolClosed, Kind::PoolClosed, Recovery::Stop),
            (
                sqlx::Error::Configuration("bad URL".into()),
                Kind::ClientConfiguration,
                Recovery::Stop,
            ),
            (
                sqlx::Error::ColumnNotFound("missing".into()),
                Kind::ClientError,
                Recovery::Stop,
            ),
        ];
        for (error, kind, recovery) in cases {
            assert_eq!(Kind::classify(&error), Some(kind));
            assert_eq!(kind.recovery(), recovery);
        }
        assert_eq!(
            Kind::classify(&std::io::Error::from(std::io::ErrorKind::TimedOut)),
            None
        );
    }
}
