use crate::{
    database,
    platform::{ExternalPlatform, ProviderError},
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

/// Failure of a single repository job. Provider failures are wrapped; the
/// worker adds its own deterministic data failures. The worker decides the
/// durability policy (bounded retry vs. permanent failure) for every
/// provider from this type.
enum JobError {
    /// The job is missing the external user handle to grant access to.
    MissingExternalUserHandle,
    /// The repository name has not been generated for the job yet.
    MissingRepositoryName,
    /// The repository was provisioned but the completion could not be
    /// recorded.
    CompletionFailed,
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
            Self::CompletionFailed => "repository_completion_failed".to_owned(),
            Self::AccessRevoked => "course_membership_revoked".to_owned(),
            Self::Provider(error) => error.code(),
        }
    }

    /// Return `true` only when a retry can plausibly succeed.
    fn is_retryable(&self) -> bool {
        match self {
            Self::MissingExternalUserHandle | Self::MissingRepositoryName | Self::AccessRevoked => {
                false
            }
            // A database failure means the provisioning may have succeeded;
            // the lease expires and the retry re-checks idempotently.
            Self::CompletionFailed => true,
            Self::Provider(error) => error.is_retryable(),
        }
    }
}

/// Process bounded repository jobs for one provider and record each outcome.
/// Return the pass summary.
pub(crate) async fn provision_repositories<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    course_id: Option<Uuid>,
    profile_id: Option<Uuid>,
) -> Result<ProvisioningSummary, Box<dyn Error>> {
    let mut summary = ProvisioningSummary::default();

    // Bound each pass so reconciliation and invitations get another turn.
    for _ in 0..25 {
        if platform.is_rate_limited() {
            break;
        }
        let Some(job) =
            database::claim_repository_job(database, platform.kind(), course_id, profile_id)
                .await?
        else {
            break;
        };
        match provision_repository(database, platform, &job).await {
            Ok(true) => summary.ready += 1,
            Ok(false) => summary.failed += 1,
            Err(error) => {
                summary.failed += 1;
                tracing::error!(
                    offering = %job.offering_key,
                    course_id = %job.course_id,
                    profile_id = %job.profile_id,
                    %error,
                    "repository job could not record its outcome and its lease will expire"
                );
            }
        }
    }

    Ok(summary)
}

/// Provision one claimed repository job and record its outcome. Exposed to
/// the durability tests so they can drive the exact worker step with a job
/// whose lease was invalidated or whose local recording must fail.
pub(crate) async fn provision_repository<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    job: &database::RepositoryJob,
) -> Result<bool, Box<dyn Error>> {
    if !platform.supports(&job.provider_kind, &job.provider_issuer) {
        let error_code = "unsupported_external_provider";
        database::fail_repository_job(database, job, error_code, false).await?;
        tracing::warn!(
            course_id = %job.course_id,
            profile_id = %job.profile_id,
            provider_kind = %job.provider_kind,
            "repository job belongs to another external provider"
        );
        return Ok(false);
    }
    tracing::info!(
        offering = %job.offering_key,
        course_id = %job.course_id,
        profile_id = %job.profile_id,
        "repository provisioning started"
    );
    let result = try_provision_repository(database, platform, job).await;

    if let Err(error) = result {
        let code = error.code();
        let retryable = error.is_retryable();
        database::fail_repository_job(database, job, &code, retryable).await?;
        tracing::warn!(
            offering = %job.offering_key,
            course_id = %job.course_id,
            profile_id = %job.profile_id,
            %code,
            retryable,
            "repository provisioning failure recorded"
        );
        return Ok(false);
    }

    tracing::info!(
        offering = %job.offering_key,
        course_id = %job.course_id,
        profile_id = %job.profile_id,
        "repository provisioning completed"
    );
    Ok(true)
}

/// Run the provider operations for one claimed job and record the result. The
/// provider verifies the repository before this function returns it.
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
    let marker = repository_marker(job.course_id, job.profile_id);

    let repository = platform
        .find_or_create_repository(
            &job.external_group_handle,
            &job.repository_template_owner,
            &job.repository_template_name,
            repository_name,
            &marker,
        )
        .await
        .map_err(JobError::Provider)?;
    let user_id = sqlx::query_scalar::<_, Option<String>>(
        "select private.repository_provisioning_identity($1, $2, $3)",
    )
    .bind(job.course_id)
    .bind(job.profile_id)
    .bind(job.lease_token)
    .fetch_one(database)
    .await
    .map_err(|_| JobError::CompletionFailed)?
    .ok_or(JobError::AccessRevoked)?;
    let username = platform
        .user_login_by_id(&user_id)
        .await
        .map_err(JobError::Provider)?;
    platform
        .grant_maintain(&job.external_group_handle, &repository.name, &username)
        .await
        .map_err(JobError::Provider)?;
    database::complete_repository_job(
        database,
        job,
        &repository.id,
        &repository.name,
        &repository.html_url,
    )
    .await
    .map_err(|error| {
        tracing::error!(
            course_id = %job.course_id,
            profile_id = %job.profile_id,
            %error,
            "Repository completion could not be recorded"
        );
        JobError::CompletionFailed
    })?;
    Ok(())
}

/// Build the repository marker that binds a generated repository to one
/// course and profile.
fn repository_marker(course_id: Uuid, profile_id: Uuid) -> String {
    format!("ainigma:course_id={course_id};profile_id={profile_id}")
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
        assert!(JobError::CompletionFailed.is_retryable());
    }
}
