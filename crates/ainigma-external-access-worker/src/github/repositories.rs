use super::{failed_response, github_diagnostics, log_failed_status};
use crate::github::types::{
    CollaboratorPermission, GithubErrorBody, GithubRepository, GithubRepositoryPermission,
    GithubTemplateRepository, validate_public_template,
};
use crate::http::{decode_body, send};
use crate::platform::{ProviderError, RepositoryAccess, RepositoryProvisioning, SemanticCode};
use reqwest::{Client, StatusCode};
use serde_json::json;

/// The result of a repository lookup.
enum RepositoryLookup {
    Found(GithubRepository),
    NotFound,
}

/// A repository returned by the lookup/generation phase and whether it was
/// already present before this provisioning attempt.
enum RepositoryCandidate {
    Existing(GithubRepository),
    Generated(GithubRepository),
}

impl RepositoryLookup {
    /// Return the repository, or the given error when the lookup found nothing.
    fn found_or(self, missing: ProviderError) -> Result<GithubRepository, ProviderError> {
        match self {
            Self::Found(repository) => Ok(repository),
            Self::NotFound => Err(missing),
        }
    }
}

/// Idempotently ensure the participant repository exists: adopt an existing
/// private repository when the course user already maintains it, otherwise
/// generate it from the template when absent and verify that it is one this
/// worker generated and that it has content before the job is recorded
/// complete.
pub(crate) async fn find_or_create_repository(
    github: &Client,
    api_url: &str,
    organization: &str,
    template_owner: &str,
    template_name: &str,
    repository_name: &str,
    expected_description: &str,
    maintainer_user_id: &str,
) -> Result<RepositoryProvisioning, ProviderError> {
    let candidate = match lookup_repository(github, api_url, organization, repository_name).await? {
        RepositoryLookup::Found(repository) => RepositoryCandidate::Existing(repository),
        RepositoryLookup::NotFound => {
            generate_from_template(
                github,
                api_url,
                organization,
                template_owner,
                template_name,
                repository_name,
                expected_description,
            )
            .await?
        }
    };

    let (repository, access) = match candidate {
        RepositoryCandidate::Existing(repository) => {
            if repository.is_private()
                && repository_has_maintainer(
                    github,
                    api_url,
                    organization,
                    repository_name,
                    maintainer_user_id,
                )
                .await?
            {
                tracing::info!(
                    "Adopting an existing private repository already maintained by the course user"
                );
                return Ok(RepositoryProvisioning {
                    repository: repository.into_platform(),
                    access: RepositoryAccess::AlreadyMaintained,
                });
            }
            (repository, RepositoryAccess::GrantRequired)
        }
        RepositoryCandidate::Generated(repository) => (repository, RepositoryAccess::GrantRequired),
    };

    repository.validate(template_owner, template_name, expected_description)?;
    verify_repository_has_content(github, api_url, organization, &repository.name).await?;
    Ok(RepositoryProvisioning {
        repository: repository.into_platform(),
        access,
    })
}

/// Look up one repository. A 404 result is `NotFound`, not an error.
async fn lookup_repository(
    github: &Client,
    api_url: &str,
    organization: &str,
    repository_name: &str,
) -> Result<RepositoryLookup, ProviderError> {
    let response = send(
        "repository_lookup",
        github.get(format!("{api_url}/repos/{organization}/{repository_name}")),
    )
    .await?;
    if response.status() == StatusCode::NOT_FOUND {
        return Ok(RepositoryLookup::NotFound);
    }
    if !response.status().is_success() {
        return Err(failed_response("repository_lookup", &response));
    }
    decode_body("repository_lookup", response)
        .await
        .map(RepositoryLookup::Found)
}

/// Generate the repository from the template. Verify the template first.
async fn generate_from_template(
    github: &Client,
    api_url: &str,
    organization: &str,
    template_owner: &str,
    template_name: &str,
    repository_name: &str,
    expected_description: &str,
) -> Result<RepositoryCandidate, ProviderError> {
    // The template must exist, be public, and be enabled as a template.
    let template = lookup_template(github, api_url, template_owner, template_name).await?;
    validate_public_template(&template)?;

    let response = send(
        "repository_template_generate",
        github
            .post(format!(
                "{api_url}/repos/{template_owner}/{template_name}/generate"
            ))
            .json(&json!({
                "owner": organization,
                "name": repository_name,
                "description": expected_description,
                "private": true,
                "include_all_branches": false
            })),
    )
    .await?;

    let conflict = ProviderError::Semantic(SemanticCode::RepositoryCreateConflict);
    match response.status() {
        StatusCode::CREATED => {
            tracing::info!(
                github_request_id = response
                    .headers()
                    .get("x-github-request-id")
                    .and_then(|value| value.to_str().ok())
                    .unwrap_or("unknown"),
                "GitHub repository generated from template"
            );
            lookup_repository(github, api_url, organization, repository_name)
                .await?
                .found_or(conflict)
                .map(RepositoryCandidate::Generated)
        }
        // A 422 with a name-conflict message means a concurrent creation
        // may have won; re-look up before declaring a conflict. Other
        // 422s are reported as-is so they do not burn retries under a
        // misleading code. An undecodable body stays on the safe,
        // idempotent re-lookup path.
        StatusCode::UNPROCESSABLE_ENTITY => {
            let status = response.status().as_u16();
            // Captured before the body is consumed by the check below.
            let diagnostics = github_diagnostics(&response);
            let name_conflict = match response.json::<GithubErrorBody>().await {
                Ok(body) => body.is_name_conflict(),
                Err(_) => true,
            };
            log_failed_status("repository_template_generate", status, diagnostics);
            if name_conflict {
                lookup_repository(github, api_url, organization, repository_name)
                    .await?
                    .found_or(conflict)
                    .map(RepositoryCandidate::Existing)
            } else {
                Err(ProviderError::Http {
                    operation: "repository_template_generate",
                    status,
                })
            }
        }
        _ => Err(failed_response("repository_template_generate", &response)),
    }
}

/// Check whether the stable user identity already has maintain-level or
/// stronger access to a repository. GitHub returns 404 when the user is not a
/// collaborator; that is an ordinary negative result for the adoption check.
async fn repository_has_maintainer(
    github: &Client,
    api_url: &str,
    organization: &str,
    repository_name: &str,
    user_id: &str,
) -> Result<bool, ProviderError> {
    let username = super::snapshot::user_login_by_id(github, api_url, user_id).await?;
    let response = send(
        "repository_collaborator_permission",
        github.get(format!(
            "{api_url}/repos/{organization}/{repository_name}/collaborators/{username}/permission"
        )),
    )
    .await?;
    if response.status() == StatusCode::NOT_FOUND {
        return Ok(false);
    }
    if !response.status().is_success() {
        return Err(failed_response(
            "repository_collaborator_permission",
            &response,
        ));
    }
    let permission: GithubRepositoryPermission =
        decode_body("repository_collaborator_permission", response).await?;
    Ok(permission.has_maintain_access())
}

/// Look up the template repository. A 404 result is
/// `RepositoryTemplateNotFound`.
async fn lookup_template(
    github: &Client,
    api_url: &str,
    template_owner: &str,
    template_name: &str,
) -> Result<GithubTemplateRepository, ProviderError> {
    let response = send(
        "repository_template_lookup",
        github.get(format!("{api_url}/repos/{template_owner}/{template_name}")),
    )
    .await?;
    if response.status() == StatusCode::NOT_FOUND {
        return Err(ProviderError::Semantic(
            SemanticCode::RepositoryTemplateNotFound,
        ));
    }
    if !response.status().is_success() {
        return Err(failed_response("repository_template_lookup", &response));
    }
    decode_body("repository_template_lookup", response).await
}

/// Verify that the repository has at least one commit.
async fn verify_repository_has_content(
    github: &Client,
    api_url: &str,
    organization: &str,
    repository: &str,
) -> Result<(), ProviderError> {
    let response = send(
        "repository_content_lookup",
        github.get(format!(
            "{api_url}/repos/{organization}/{repository}/commits?per_page=1"
        )),
    )
    .await?;

    if response.status() == StatusCode::CONFLICT {
        return Err(ProviderError::Semantic(
            SemanticCode::RepositoryContentMissing,
        ));
    }
    if !response.status().is_success() {
        return Err(failed_response("repository_content_lookup", &response));
    }

    let commits: Vec<serde_json::Value> =
        decode_body("repository_content_lookup", response).await?;
    if commits.is_empty() {
        return Err(ProviderError::Semantic(
            SemanticCode::RepositoryContentMissing,
        ));
    }

    Ok(())
}

/// Grant maintain permission on the repository to a user.
pub(crate) async fn grant_maintain(
    github: &Client,
    api_url: &str,
    organization: &str,
    repository: &str,
    username: &str,
) -> Result<(), ProviderError> {
    let response = send(
        "repository_collaborator",
        github
            .put(format!(
                "{api_url}/repos/{organization}/{repository}/collaborators/{username}"
            ))
            .json(&CollaboratorPermission {
                permission: "maintain",
            }),
    )
    .await?;
    let status = response.status();
    match collaborator_grant_result(status) {
        Ok(()) => Ok(()),
        Err(error) if status == StatusCode::CREATED => {
            // GitHub returns 201 when it has only created a repository
            // invitation. The person does not have access until that
            // invitation is accepted.
            tracing::warn!(
                http_status = status.as_u16(),
                github_request_id = response
                    .headers()
                    .get("x-github-request-id")
                    .and_then(|value| value.to_str().ok())
                    .unwrap_or("unknown"),
                "GitHub repository collaborator invitation is pending acceptance"
            );
            Err(error)
        }
        // A success status other than 204/201 is not documented by
        // GitHub; log it as unexpected rather than as a failed request.
        Err(error) if status.is_success() => {
            tracing::error!(
                http_status = status.as_u16(),
                unexpected_status = true,
                "GitHub collaborator grant returned an undocumented success status"
            );
            Err(error)
        }
        Err(_) => Err(failed_response("repository_collaborator", &response)),
    }
}

/// Classify the collaborator grant status: 204 grants access now, and 201
/// creates an invitation that still needs acceptance.
fn collaborator_grant_result(status: StatusCode) -> Result<(), ProviderError> {
    match status {
        StatusCode::NO_CONTENT => Ok(()),
        StatusCode::CREATED => Err(ProviderError::Semantic(
            SemanticCode::RepositoryCollaboratorInvitationPending,
        )),
        _ => Err(ProviderError::Http {
            operation: "repository_collaborator",
            status: status.as_u16(),
        }),
    }
}

#[cfg(test)]
mod tests {
    use super::collaborator_grant_result;
    use crate::platform::{ProviderError, SemanticCode};
    use reqwest::StatusCode;

    #[test]
    fn distinguishes_active_collaborators_from_pending_invitations() {
        assert_eq!(collaborator_grant_result(StatusCode::NO_CONTENT), Ok(()));
        assert_eq!(
            collaborator_grant_result(StatusCode::CREATED),
            Err(ProviderError::Semantic(
                SemanticCode::RepositoryCollaboratorInvitationPending
            ))
        );
    }
}
