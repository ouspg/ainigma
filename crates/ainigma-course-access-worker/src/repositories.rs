use crate::{database, platform::ExternalPlatform};
use sqlx::PgPool;
use std::error::Error;
use uuid::Uuid;

#[derive(Debug, Default)]
pub struct ProvisioningSummary {
    pub ready: usize,
    pub failed: usize,
}

pub async fn provision_repositories<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    course_id: Option<Uuid>,
    profile_id: Option<Uuid>,
) -> Result<ProvisioningSummary, Box<dyn Error>> {
    let jobs =
        database::claim_repository_jobs(database, platform.kind(), course_id, profile_id).await?;
    let mut summary = ProvisioningSummary::default();

    for job in jobs {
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

async fn provision_repository<P: ExternalPlatform>(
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

    if let Err(error_code) = result {
        let retryable = is_retryable_error(&error_code);
        database::fail_repository_job(database, job, &error_code, retryable).await?;
        tracing::warn!(
            offering = %job.offering_key,
            course_id = %job.course_id,
            profile_id = %job.profile_id,
            error_code,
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

async fn try_provision_repository<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    job: &database::RepositoryJob,
) -> Result<(), String> {
    let username = job
        .external_user_handle
        .as_deref()
        .ok_or_else(|| "external_user_handle_not_found".to_owned())?;
    let repository_name = job
        .repository_name
        .as_deref()
        .ok_or_else(|| "external_repository_name_not_generated".to_owned())?;
    let marker = repository_marker(job.course_id, job.profile_id);

    let repository = platform
        .find_or_create_repository(
            &job.external_group_handle,
            &job.repository_template_owner,
            &job.repository_template_name,
            repository_name,
            &marker,
        )
        .await?;
    platform
        .grant_maintain(&job.external_group_handle, &repository.name, username)
        .await?;
    database::complete_repository_job(
        database,
        job,
        &repository.id,
        &repository.name,
        &repository.html_url,
    )
    .await
    .map_err(|_| "repository_completion_failed".to_owned())?;
    Ok(())
}

// TODO must make customizable description - currently the description is hardcoded and goes to the repository description.
fn repository_marker(_course_id: Uuid, _profile_id: Uuid) -> String {
    // format!("ainigma:course_id={course_id};profile_id={profile_id}")
    r#"A place for your private work in IC00AJ74"#.to_string()
}

fn is_retryable_error(error_code: &str) -> bool {
    !matches!(
        error_code,
        "external_user_handle_not_found"
            | "external_repository_name_not_generated"
            | "repository_name_collision"
            | "repository_template_mismatch"
            | "repository_content_lookup_http_401"
            | "repository_content_lookup_http_403"
            | "repository_collaborator_http_401"
            | "repository_collaborator_http_403"
            | "repository_lookup_http_401"
            | "repository_lookup_http_403"
            | "repository_template_not_found"
            | "repository_template_not_public"
            | "repository_template_not_enabled"
            | "repository_template_response_invalid"
            | "repository_template_lookup_http_401"
            | "repository_template_lookup_http_403"
            | "repository_template_generate_http_401"
            | "repository_template_generate_http_403"
    )
}

#[cfg(test)]
mod tests {
    use super::is_retryable_error;

    #[test]
    fn classifies_repository_failures_for_bounded_retry() {
        assert!(is_retryable_error("repository_template_generate_http_500"));
        assert!(is_retryable_error("repository_template_generate_failed"));
        assert!(!is_retryable_error("repository_name_collision"));
        assert!(!is_retryable_error("repository_template_mismatch"));
        assert!(is_retryable_error(
            "repository_template_provenance_unavailable"
        ));
        assert!(is_retryable_error("repository_content_missing"));
        assert!(!is_retryable_error("repository_template_not_public"));
        assert!(!is_retryable_error("repository_collaborator_http_403"));
    }
}
