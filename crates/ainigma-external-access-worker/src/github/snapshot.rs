use super::failed_response;
use crate::github::types::{AuditLogEntry, GithubPendingInvitation, Organization, User};
use crate::http::{decode_body, send};
use crate::platform::{
    AcceptedInvitation, OrganizationSnapshot, PendingInvitation, ProviderError, SemanticCode,
};
use reqwest::{Client, StatusCode, header};
use std::collections::{HashMap, HashSet};

/// Look up the current login for a stable user ID. Verify that the response ID
/// matches the request.
pub(crate) async fn user_login_by_id(
    github: &Client,
    api_url: &str,
    github_user_id: &str,
) -> Result<String, ProviderError> {
    let response = send(
        "lookup_github_user",
        github.get(format!("{api_url}/user/{github_user_id}")),
    )
    .await?;
    if !response.status().is_success() {
        return Err(failed_response("lookup_github_user", &response));
    }
    let user = decode_body::<User>("lookup_github_user", response).await?;
    if user.id.to_string() != github_user_id {
        return Err(ProviderError::InvalidResponse {
            operation: "lookup_github_user",
        });
    }
    Ok(user.login)
}

/// Verify the stored stable user ID and group ID. Return the login only for an
/// active membership. A pending membership returns `None`.
pub(super) async fn active_member(
    github: &Client,
    api_url: &str,
    organization: &str,
    group_id: &str,
    user_id: &str,
) -> Result<Option<String>, ProviderError> {
    const OP: &str = "lookup_github_membership";
    // Resolve the stored ID, never a webhook-supplied or cached login.
    let login = user_login_by_id(github, api_url, user_id).await?;
    let response = send(
        OP,
        github.get(format!("{api_url}/orgs/{organization}/memberships/{login}")),
    )
    .await?;
    if response.status() == StatusCode::NOT_FOUND {
        return Ok(None);
    }
    if !response.status().is_success() {
        return Err(failed_response(OP, &response));
    }
    #[derive(serde::Deserialize)]
    struct Membership {
        state: String,
        user: User,
        organization: Organization,
    }
    let membership: Membership = decode_body(OP, response).await?;
    if membership.user.id.to_string() != user_id
        || membership.organization.id.to_string() != group_id
    {
        return Err(ProviderError::InvalidResponse { operation: OP });
    }
    match membership.state.as_str() {
        "active" => Ok(Some(membership.user.login)),
        "pending" => Ok(None),
        _ => Err(ProviderError::InvalidResponse { operation: OP }),
    }
}

/// Collect the member-group snapshot: the organization ID, active members,
/// pending invitations, and the audit-log entries that confirm invitation
/// acceptance.
pub(crate) async fn organization_snapshot(
    github: &Client,
    api_url: &str,
    organization: &str,
    unresolved_invitation_ids: &HashSet<&str>,
) -> Result<OrganizationSnapshot, ProviderError> {
    let organization_id = organization_id(github, api_url, organization).await?;
    let active_members = list_active_members(github, api_url, organization).await?;
    let pending_invitations = if unresolved_invitation_ids.is_empty() {
        Vec::new()
    } else {
        list_pending_invitations(github, api_url, organization).await?
    };
    let pending_invitation_ids: HashSet<&str> = pending_invitations
        .iter()
        .map(|invitation| invitation.id.as_str())
        .collect();
    let accepted_invitation_ids: HashSet<&str> = unresolved_invitation_ids
        .iter()
        .filter(|id| !pending_invitation_ids.contains(*id))
        .copied()
        .collect();
    let audit_log = if accepted_invitation_ids.is_empty() {
        Vec::new()
    } else {
        list_member_additions(github, api_url, organization, &accepted_invitation_ids).await?
    };

    Ok(OrganizationSnapshot {
        organization_id,
        active_members,
        pending_invitations: pending_invitations
            .into_iter()
            .map(|mut invitation| (std::mem::take(&mut invitation.id), invitation))
            .collect(),
        accepted_invitations: audit_log
            .into_iter()
            .filter(|entry| entry.action == "org.add_member")
            .filter_map(|mut entry| {
                Some((
                    entry.invitation_id.take()?.into_string(),
                    AcceptedInvitation {
                        user_id: entry.user_id.take()?.into_string(),
                    },
                ))
            })
            .collect(),
    })
}

/// Read the organization ID. Detect the SSO requirement.
async fn organization_id(
    github: &Client,
    api_url: &str,
    organization: &str,
) -> Result<String, ProviderError> {
    let response = send(
        "lookup_github_organization",
        github.get(format!("{api_url}/orgs/{organization}")),
    )
    .await?;
    if response.status() == StatusCode::FORBIDDEN && sso_required(&response) {
        return Err(ProviderError::Semantic(SemanticCode::SingleSignOnRequired));
    }
    if !response.status().is_success() {
        return Err(failed_response("lookup_github_organization", &response));
    }
    decode_body::<Organization>("lookup_github_organization", response)
        .await
        .map(|organization| organization.id.to_string())
}

/// List every active organization member, page by page.
async fn list_active_members(
    github: &Client,
    api_url: &str,
    organization: &str,
) -> Result<HashMap<String, String>, ProviderError> {
    let mut members_by_id = HashMap::new();
    let mut page = 1;

    loop {
        let response = send(
            "list_github_members",
            github.get(format!(
                "{api_url}/orgs/{organization}/members?filter=all&per_page=100&page={page}"
            )),
        )
        .await?;
        if response.status() == StatusCode::FORBIDDEN && sso_required(&response) {
            return Err(ProviderError::Semantic(SemanticCode::SingleSignOnRequired));
        }
        if !response.status().is_success() {
            return Err(failed_response("list_github_members", &response));
        }

        let members: Vec<User> = decode_body("list_github_members", response).await?;
        let member_count = members.len();
        members_by_id.extend(
            members
                .into_iter()
                .map(|member| (member.id.to_string(), member.login)),
        );
        if member_count < 100 {
            break;
        }
        page += 1;
    }

    Ok(members_by_id)
}

/// Find the audit-log entries for the given invitation IDs.
async fn list_member_additions(
    github: &Client,
    api_url: &str,
    organization: &str,
    invitation_ids: &HashSet<&str>,
) -> Result<Vec<AuditLogEntry>, ProviderError> {
    let mut entries = Vec::new();
    let mut remaining_invitation_ids: HashSet<&str> = invitation_ids.iter().copied().collect();
    let mut next_url = Some(format!(
        "{api_url}/orgs/{organization}/audit-log?phrase=action%3Aorg.add_member&order=desc&per_page=100"
    ));

    while let Some(url) = next_url.take() {
        let response = send("list_github_audit_log", github.get(url)).await?;
        if response.status() == StatusCode::FORBIDDEN && sso_required(&response) {
            return Err(ProviderError::Semantic(SemanticCode::SingleSignOnRequired));
        }
        if !response.status().is_success() {
            return Err(failed_response("list_github_audit_log", &response));
        }

        let next = response
            .headers()
            .get(header::LINK)
            .and_then(|value| value.to_str().ok())
            .and_then(next_link);
        let page_entries: Vec<AuditLogEntry> =
            decode_body("list_github_audit_log", response).await?;
        let entry_count = page_entries.len();
        for entry in page_entries {
            if entry
                .invitation_id
                .as_ref()
                .is_some_and(|id| remaining_invitation_ids.remove(id.as_cow().as_ref()))
            {
                entries.push(entry);
            }
        }
        if remaining_invitation_ids.is_empty() {
            break;
        }
        next_url = next;
        if entry_count == 0 {
            break;
        }
    }

    Ok(entries)
}

/// Extract the `rel="next"` URL from a Link header.
fn next_link(link_header: &str) -> Option<String> {
    link_header.split(',').find_map(|link| {
        let mut parts = link.split(';');
        let url = parts
            .next()?
            .trim()
            .trim_start_matches('<')
            .trim_end_matches('>');
        let relation = parts.next()?.trim();
        (relation == "rel=\"next\"").then(|| url.to_owned())
    })
}

/// List every pending organization invitation, page by page.
pub(crate) async fn list_pending_invitations(
    github: &Client,
    api_url: &str,
    organization: &str,
) -> Result<Vec<PendingInvitation>, ProviderError> {
    let mut invitations = Vec::new();
    let mut page = 1;

    loop {
        let response = send(
            "list_github_invitations",
            github.get(format!(
                "{api_url}/orgs/{organization}/invitations?per_page=100&page={page}"
            )),
        )
        .await?;
        if response.status() == StatusCode::FORBIDDEN && sso_required(&response) {
            return Err(ProviderError::Semantic(SemanticCode::SingleSignOnRequired));
        }
        if !response.status().is_success() {
            return Err(failed_response("list_github_invitations", &response));
        }

        let page_invitations: Vec<GithubPendingInvitation> =
            decode_body("list_github_invitations", response).await?;
        let invitation_count = page_invitations.len();
        invitations.extend(
            page_invitations
                .into_iter()
                .map(GithubPendingInvitation::into_platform),
        );
        if invitation_count < 100 {
            break;
        }
        page += 1;
    }

    Ok(invitations)
}

/// Return `true` when the response says that the organization requires SSO.
fn sso_required(response: &reqwest::Response) -> bool {
    response
        .headers()
        .get("x-github-sso")
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| value.contains("required"))
}

#[cfg(test)]
mod tests {
    use super::next_link;

    #[test]
    fn extracts_next_audit_log_link() {
        assert_eq!(
            next_link(
                r#"<https://api.github.com/orgs/example/audit-log?after=abc>; rel="next", <https://api.github.com/orgs/example/audit-log?before=xyz>; rel="prev""#
            ),
            Some("https://api.github.com/orgs/example/audit-log?after=abc".to_owned())
        );
    }
}
