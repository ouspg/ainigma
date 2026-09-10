use super::{failed_response, github_diagnostics, log_failed_status};
use crate::github::snapshot;
use crate::github::types::{GithubErrorBody, GithubPendingInvitation};
use crate::http::{decode_body, send};
use crate::platform::{PendingInvitation, ProviderError, SemanticCode};
use reqwest::{Client, StatusCode};
use serde_json::json;

/// Send a direct-member organization invitation by email.
pub(crate) async fn email_invitation(
    github: &Client,
    api_url: &str,
    organization: &str,
    email: &str,
) -> Result<PendingInvitation, ProviderError> {
    let response = send(
        "create_organization_invitation",
        github
            .post(format!("{api_url}/orgs/{organization}/invitations"))
            .json(&json!({
                "email": email,
                "role": "direct_member"
            })),
    )
    .await?;
    invitation_response(response).await
}

/// Send a direct-member organization invitation by GitHub user ID.
pub(crate) async fn user_id_invitation(
    github: &Client,
    api_url: &str,
    organization: &str,
    github_user_id: &str,
) -> Result<PendingInvitation, ProviderError> {
    let invitee_id = github_user_id
        .parse::<i64>()
        .map_err(|_| ProviderError::Semantic(SemanticCode::InvalidExternalUserId))?;
    let response = send(
        "create_organization_invitation",
        github
            .post(format!("{api_url}/orgs/{organization}/invitations"))
            .json(&json!({
                "role": "direct_member",
                "invitee_id": invitee_id
            })),
    )
    .await?;
    invitation_response(response).await
}

/// Classify an invitation response. A 422 `already_exists` result means that an
/// invitation for this identity is already pending.
async fn invitation_response(
    response: reqwest::Response,
) -> Result<PendingInvitation, ProviderError> {
    let status = response.status();
    if status == StatusCode::UNPROCESSABLE_ENTITY {
        // GitHub 422s for several validation reasons (invalid invitee ID,
        // invalid email, ...); only the `already_exists` outcome means an
        // invitation for this identity is already pending. The body is
        // consumed by the check, so the diagnostics are captured before
        // it and the failure is logged without the body.
        let diagnostics = github_diagnostics(&response);
        let already_exists = response
            .json::<GithubErrorBody>()
            .await
            .ok()
            .is_some_and(|body| body.is_already_exists());
        if already_exists {
            return Err(ProviderError::Semantic(
                SemanticCode::InvitationAlreadyExists,
            ));
        }
        log_failed_status(
            "create_organization_invitation",
            status.as_u16(),
            diagnostics,
        );
        return Err(ProviderError::Http {
            operation: "create_organization_invitation",
            status: status.as_u16(),
        });
    }
    if !status.is_success() {
        return Err(failed_response("create_organization_invitation", &response));
    }
    decode_body::<GithubPendingInvitation>("create_organization_invitation", response)
        .await
        .map(GithubPendingInvitation::into_platform)
}

/// Find a pending organization invitation for a username or email. The
/// conditional cache supplies the invitation pages.
pub(crate) async fn find_pending_invitation(
    github: &Client,
    cache: &snapshot::ConditionalCache,
    max_list_pages: u32,
    api_url: &str,
    organization: &str,
    github_username: Option<&str>,
    github_email: Option<&str>,
) -> Result<Option<PendingInvitation>, ProviderError> {
    let invitations =
        snapshot::list_pending_invitations(github, cache, max_list_pages, api_url, organization)
            .await?;
    Ok(invitations.into_iter().find(|invitation| {
        github_username.is_some_and(|username| invitation.login.as_deref() == Some(username))
            || invitation
                .email
                .as_deref()
                .is_some_and(|email| github_email == Some(email))
    }))
}
