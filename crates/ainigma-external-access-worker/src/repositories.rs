use crate::{
    database,
    database::{DatabaseErrorKind, DatabaseRecovery},
    platform::{ExternalPlatform, ProviderError, RepositoryAccess},
};
use sqlx::PgPool;
use std::error::Error;
use uuid::Uuid;

/// The result of one repository provisioning pass.
#[derive(Debug, Default)]
pub(crate) struct ProvisioningSummary {
    pub ready: usize,
    pub failed: usize,
}

/// The failure of one repository job. The type holds a provider failure or a
/// local data failure. The worker selects the durability policy from this
/// type: a bounded retry or a permanent failure.
enum JobError {
    /// The job has no external user handle. The worker cannot grant access.
    MissingExternalUserHandle,
    /// The worker has not generated the repository name for the job.
    MissingRepositoryName,
    /// The provider returned a different repository than the job requested.
    RepositoryNameMismatch,
    /// The provider created the repository, but the worker did not record the
    /// completion.
    CompletionFailed,
    /// An infrastructure failure. The polling loop needs the original cause.
    Database(Box<dyn Error>),
    /// The offering membership is no longer active. The job is blocked.
    AccessRevoked,
    /// The external provider operation failed.
    Provider(ProviderError),
}

impl JobError {
    /// The stable code that the worker records and logs.
    fn code(&self) -> String {
        match self {
            Self::MissingExternalUserHandle => "external_user_handle_not_found".to_owned(),
            Self::MissingRepositoryName => "external_repository_name_not_generated".to_owned(),
            Self::RepositoryNameMismatch => "repository_name_mismatch".to_owned(),
            Self::CompletionFailed => "repository_completion_failed".to_owned(),
            Self::Database(_) => "repository_database_error".to_owned(),
            Self::AccessRevoked => "offering_membership_revoked".to_owned(),
            Self::Provider(error) => error.code(),
        }
    }

    /// Return `true` only when a retry can succeed.
    fn is_retryable(&self) -> bool {
        match self {
            Self::MissingExternalUserHandle
            | Self::MissingRepositoryName
            | Self::RepositoryNameMismatch
            | Self::AccessRevoked => false,
            // A database failure means the provisioning may have succeeded;
            // the lease expires and the retry re-checks idempotently.
            Self::CompletionFailed => true,
            Self::Database(error) => DatabaseErrorKind::classify(error.as_ref())
                .is_some_and(|kind| kind.recovery() == DatabaseRecovery::RetryPass),
            Self::Provider(error) => error.is_retryable(),
        }
    }
}

/// Process a limited number of repository jobs for one provider. Record each
/// result. Return the pass summary.
pub(crate) async fn provision_repositories<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    offering_id: Option<Uuid>,
    profile_id: Option<Uuid>,
) -> Result<ProvisioningSummary, Box<dyn Error>> {
    let mut summary = ProvisioningSummary::default();

    // Bound each pass so reconciliation and invitations get another turn.
    for _ in 0..25 {
        if platform.is_rate_limited() {
            break;
        }
        let Some(job) =
            database::claim_repository_job(database, platform.kind(), offering_id, profile_id)
                .await?
        else {
            break;
        };
        match provision_repository(database, platform, &job).await? {
            true => summary.ready += 1,
            false => summary.failed += 1,
        }
    }

    Ok(summary)
}

/// Provision one claimed repository job and record the result. The durability
/// tests use this function to run one worker step. The tests use a job with an
/// invalid lease or with a local recording failure.
pub(crate) async fn provision_repository<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    job: &database::RepositoryJob,
) -> Result<bool, Box<dyn Error>> {
    if !platform.supports(&job.provider_kind, &job.provider_issuer) {
        let error_code = "unsupported_external_provider";
        database::fail_repository_job(database, job, error_code, false).await?;
        tracing::warn!(
            offering_id = %job.offering_id,
            profile_id = %job.profile_id,
            provider_kind = %job.provider_kind,
            "repository job belongs to another external provider"
        );
        return Ok(false);
    }
    tracing::info!(
        offering = %job.offering_key,
        offering_id = %job.offering_id,
        profile_id = %job.profile_id,
        "repository provisioning started"
    );
    let result = try_provision_repository(database, platform, job).await;

    if let Err(error) = result {
        if let JobError::Database(error) = error {
            // Do not turn a database outage or missing grant into a provider
            // failure. Leave the lease intact for recovery on a later pass.
            return Err(error);
        }
        let code = error.code();
        let retryable = error.is_retryable();
        database::fail_repository_job(database, job, &code, retryable).await?;
        tracing::warn!(
            offering = %job.offering_key,
            offering_id = %job.offering_id,
            profile_id = %job.profile_id,
            %code,
            retryable,
            "repository provisioning failure recorded"
        );
        return Ok(false);
    }

    tracing::info!(
        offering = %job.offering_key,
        offering_id = %job.offering_id,
        profile_id = %job.profile_id,
        "repository provisioning completed"
    );
    Ok(true)
}

/// Run the provider operations for one claimed job. Record the result. The
/// provider checks the repository before this function returns it.
async fn try_provision_repository<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    job: &database::RepositoryJob,
) -> Result<(), JobError> {
    let _cached_username = job
        .external_user_handle
        .as_deref()
        .ok_or(JobError::MissingExternalUserHandle)?;
    let repository_name = job
        .repository_name
        .as_deref()
        .ok_or(JobError::MissingRepositoryName)?;
    let marker = repository_marker(job.offering_id, job.profile_id);

    let provisioning = platform
        .find_or_create_repository(
            &job.external_group_handle,
            &job.repository_template_owner,
            &job.repository_template_name,
            repository_name,
            &marker,
            &job.external_user_id,
        )
        .await
        .map_err(JobError::Provider)?;

    // The database also checks the name at completion, after a grant would
    // already have taken effect. Reject a redirect or rename before either.
    if provisioning.repository.name != repository_name {
        return Err(JobError::RepositoryNameMismatch);
    }

    // Re-check the lease and authorization immediately before any grant or
    // completion. The provider adapter already checked this stable ID when it
    // considered adopting an existing repository.
    let user_id = sqlx::query_scalar::<_, Option<String>>(
        "select private.repository_provisioning_identity($1, $2, $3)",
    )
    .bind(job.offering_id)
    .bind(job.profile_id)
    .bind(job.lease_token)
    .fetch_one(database)
    .await
    .map_err(|error| JobError::Database(error.into()))?
    .ok_or(JobError::AccessRevoked)?;
    if provisioning.access == RepositoryAccess::GrantRequired {
        let username = platform
            .user_login_by_id(&user_id)
            .await
            .map_err(JobError::Provider)?;
        platform
            .grant_maintain(&job.external_group_handle, repository_name, &username)
            .await
            .map_err(JobError::Provider)?;
    }
    database::complete_repository_job(
        database,
        job,
        &provisioning.repository.id,
        &provisioning.repository.name,
        &provisioning.repository.html_url,
    )
    .await
    .map_err(|error| {
        let database_error = DatabaseErrorKind::classify(error.as_ref());
        tracing::error!(
            offering_id = %job.offering_id,
            profile_id = %job.profile_id,
            %error,
            ?database_error,
            "Repository completion could not be recorded"
        );
        // Binding/lease validation is a job outcome. Infrastructure failures
        // retain their SQLSTATE so the watch loop can retry or stop correctly.
        if database_error.is_some_and(|kind| kind.recovery() == DatabaseRecovery::RejectedOperation)
        {
            JobError::CompletionFailed
        } else {
            JobError::Database(error)
        }
    })?;
    Ok(())
}

/// Build the repository marker for one offering and one profile. The marker
/// binds a generated repository to them.
fn repository_marker(offering_id: Uuid, profile_id: Uuid) -> String {
    format!("ainigma:offering_id={offering_id};profile_id={profile_id}")
}

#[cfg(test)]
mod tests {
    use super::JobError;
    use crate::platform::{ProviderError, SemanticCode};

    #[test]
    fn classifies_repository_failures_for_bounded_retry() {
        assert!(
            ProviderError::Http {
                operation: "repository_template_generate",
                status: 500
            }
            .is_retryable()
        );
        assert!(
            ProviderError::Http {
                operation: "repository_template_generate",
                status: 429
            }
            .is_retryable()
        );
        assert!(
            !ProviderError::Http {
                operation: "repository_collaborator",
                status: 403
            }
            .is_retryable()
        );
        assert!(ProviderError::Semantic(SemanticCode::RepositoryContentMissing).is_retryable());
        assert!(
            ProviderError::Semantic(SemanticCode::RepositoryTemplateProvenanceUnavailable)
                .is_retryable()
        );
        assert!(!ProviderError::Semantic(SemanticCode::RepositoryNameCollision).is_retryable());
        assert!(!ProviderError::Semantic(SemanticCode::RepositoryTemplateMismatch).is_retryable());
        assert!(!ProviderError::Semantic(SemanticCode::RepositoryTemplateNotPublic).is_retryable());
        assert!(!JobError::MissingExternalUserHandle.is_retryable());
        assert!(!JobError::MissingRepositoryName.is_retryable());
        assert!(!JobError::RepositoryNameMismatch.is_retryable());
        assert!(JobError::CompletionFailed.is_retryable());
    }
}
