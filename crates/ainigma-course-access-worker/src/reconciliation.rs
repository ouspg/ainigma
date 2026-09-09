use crate::{
    database,
    platform::{ExternalPlatform, OrganizationSnapshot, ProviderError, SemanticCode},
};
use sqlx::PgPool;
use std::{
    collections::{HashMap, HashSet},
    error::Error,
};
use uuid::Uuid;

pub async fn poll_once<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    course_id: Option<Uuid>,
    profile_id: Option<Uuid>,
    auto_request_repository: bool,
) -> Result<usize, Box<dyn Error>> {
    let records = database::access_to_reconcile(database, platform.kind()).await?;
    let mut records_by_organization: HashMap<
        (&str, &str, &str, &str),
        Vec<&database::AccessToReconcile>,
    > = HashMap::new();
    for access in &records {
        if course_id.is_some_and(|id| id != access.course_id)
            || profile_id.is_some_and(|id| id != access.profile_id)
        {
            continue;
        }
        if !platform.supports(&access.provider_kind, &access.provider_issuer) {
            let failure_code = "unsupported_external_provider";
            if access.state == "active" {
                database::record_check_failure(
                    database,
                    access.course_id,
                    access.profile_id,
                    failure_code,
                )
                .await?;
            } else {
                database::record_status(
                    database,
                    access.course_id,
                    access.profile_id,
                    "failed",
                    Some(failure_code),
                )
                .await?;
            }
            continue;
        }
        records_by_organization
            .entry((
                access.provider_kind.as_str(),
                access.provider_issuer.as_str(),
                access.expected_external_group_id.as_str(),
                access.expected_external_group_handle.as_str(),
            ))
            .or_default()
            .push(access);
    }

    let mut reconciled = 0;

    for ((_provider_kind, _provider_issuer, _expected_group_id, organization), accesses) in
        records_by_organization
    {
        if platform.is_rate_limited() {
            break;
        }
        let unresolved_invitation_ids: HashSet<&str> = accesses
            .iter()
            .filter(|access| access.state != "active")
            .filter_map(|access| access.external_invitation_id.as_deref())
            .collect();
        let snapshot = platform
            .organization_snapshot(organization, &unresolved_invitation_ids)
            .await;

        for access in accesses {
            reconcile_one(
                database,
                access,
                access.expected_external_group_id.as_str(),
                &snapshot,
                auto_request_repository,
            )
            .await?;
            reconciled += 1;
        }
    }

    Ok(reconciled)
}

async fn reconcile_one(
    database: &PgPool,
    access: &database::AccessToReconcile,
    expected_group_id: &str,
    snapshot: &Result<OrganizationSnapshot, ProviderError>,
    auto_request_repository: bool,
) -> Result<(), Box<dyn Error>> {
    let snapshot = match snapshot {
        Ok(snapshot) => snapshot,
        Err(ProviderError::Semantic(SemanticCode::SingleSignOnRequired)) => {
            if access.state == "active" {
                record_check_failure(database, access, "external_sso_required").await?;
            } else if access.external_invitation_id.is_some() {
                record_status(database, access, "sso_required", None).await?;
            }
            return Ok(());
        }
        Err(error) => {
            if access.state == "active" || access.external_invitation_id.is_some() {
                let code = error.code();
                record_check_failure(database, access, code.as_str()).await?;
            }
            return Ok(());
        }
    };

    if snapshot.organization_id() != expected_group_id {
        if access.state == "active" {
            record_check_failure(database, access, "external_group_id_mismatch").await?;
        } else if access.external_invitation_id.is_some() {
            record_status(
                database,
                access,
                "failed",
                Some("external_group_id_mismatch"),
            )
            .await?;
        }
    } else {
        let active_username = access
            .external_user_id
            .as_deref()
            .and_then(|external_user_id| snapshot.active_member_username(external_user_id));

        if access.state == "active" {
            let Some(external_user_id) = access.external_user_id.as_deref() else {
                record_check_failure(database, access, "external_identity_missing").await?;
                return Ok(());
            };
            if let Some(username) = active_username {
                database::confirm_access(
                    database,
                    access.course_id,
                    access.profile_id,
                    &access.expected_external_group_id,
                    &access.expected_external_group_handle,
                    access.external_invitation_id.as_deref(),
                    external_user_id,
                    username,
                )
                .await?;
                enqueue_repository_if_enabled(database, access, auto_request_repository).await?;
                if access.external_user_handle.as_deref() != Some(username) {
                    tracing::info!(offering = %access.offering_key, "external username cache refreshed");
                } else {
                    tracing::debug!(offering = %access.offering_key, "external provider membership remains active");
                }
            } else {
                let revoked = database::record_membership_absence(
                    database,
                    access.course_id,
                    access.profile_id,
                )
                .await?;
                if revoked {
                    tracing::info!(offering = %access.offering_key, "external provider membership absence confirmed; offering access revoked");
                } else {
                    tracing::warn!(offering = %access.offering_key, "external provider member absent from snapshot; waiting for confirmation");
                }
            }
        } else if access.external_invitation_id.is_none() {
            // A student may already belong to the organization, so there is
            // no invitation audit record to match in that case.
            if let Some(username) = active_username {
                database::confirm_access(
                    database,
                    access.course_id,
                    access.profile_id,
                    &access.expected_external_group_id,
                    &access.expected_external_group_handle,
                    None,
                    access
                        .external_user_id
                        .as_deref()
                        .ok_or("external identity missing")?,
                    username,
                )
                .await?;
                enqueue_repository_if_enabled(database, access, auto_request_repository).await?;
                tracing::info!(offering = %access.offering_key, "existing external membership confirmed");
            }
        } else {
            let invitation_id = access.external_invitation_id.as_deref().unwrap();

            if let Some(invitation) = snapshot.accepted_invitation(invitation_id) {
                if access
                    .external_user_id
                    .as_deref()
                    .is_some_and(|external_user_id| invitation.user_id != external_user_id)
                {
                    record_status(
                        database,
                        access,
                        "failed",
                        Some("external_invitation_identity_mismatch"),
                    )
                    .await?;
                } else if let Some(username) = snapshot.active_member_username(&invitation.user_id)
                {
                    database::confirm_access(
                        database,
                        access.course_id,
                        access.profile_id,
                        &access.expected_external_group_id,
                        &access.expected_external_group_handle,
                        Some(invitation_id),
                        &invitation.user_id,
                        username,
                    )
                    .await?;
                    enqueue_repository_if_enabled(database, access, auto_request_repository)
                        .await?;
                    tracing::info!(offering = %access.offering_key, "external invitation and membership confirmed");
                } else {
                    record_status(
                        database,
                        access,
                        "failed",
                        Some("external_membership_not_found"),
                    )
                    .await?;
                }
            } else if let Some((external_user_id, username)) =
                invited_identity_is_active_member(snapshot, access)
            {
                // Provider-neutral fallback for providers that do not
                // expose invitation acceptance by invitation ID (e.g.
                // Forgejo): the invited identity being an active member
                // under its stable external user ID confirms the access,
                // even when a redundant invitation is still pending.
                database::confirm_access(
                    database,
                    access.course_id,
                    access.profile_id,
                    &access.expected_external_group_id,
                    &access.expected_external_group_handle,
                    Some(invitation_id),
                    external_user_id,
                    username,
                )
                .await?;
                enqueue_repository_if_enabled(database, access, auto_request_repository).await?;
                tracing::info!(offering = %access.offering_key, "external invitation confirmed by active membership");
            } else if snapshot.pending_invitation(invitation_id).is_some() {
                record_status(database, access, "invitation_pending", None).await?;
            } else {
                record_status(
                    database,
                    access,
                    "failed",
                    Some("external_invitation_acceptance_not_confirmed"),
                )
                .await?;
            }
        }
    }

    Ok(())
}

async fn enqueue_repository_if_enabled(
    database: &PgPool,
    access: &database::AccessToReconcile,
    enabled: bool,
) -> Result<(), Box<dyn Error>> {
    if enabled {
        let eligible =
            database::enqueue_repository_job(database, access.course_id, access.profile_id).await?;
        if !eligible {
            tracing::debug!(
                offering = %access.offering_key,
                "external access was not eligible for automatic repository provisioning"
            );
        }
    }
    Ok(())
}

/// The fallback for providers that do not expose invitation acceptance by
/// invitation ID (e.g. Forgejo): the invited identity being an active
/// member under its stable external user ID confirms the access. The
/// fallback needs the stable ID; without it, only the provider's
/// invitation records can confirm the access.
fn invited_identity_is_active_member<'a>(
    snapshot: &'a OrganizationSnapshot,
    access: &'a database::AccessToReconcile,
) -> Option<(&'a str, &'a str)> {
    let external_user_id = access.external_user_id.as_deref()?;
    let username = snapshot.active_member_username(external_user_id)?;
    Some((external_user_id, username))
}

async fn record_check_failure(
    database: &PgPool,
    access: &database::AccessToReconcile,
    failure_code: &str,
) -> Result<(), Box<dyn Error>> {
    database::record_check_failure(database, access.course_id, access.profile_id, failure_code)
        .await?;
    tracing::warn!(
        offering = %access.offering_key,
        failure_code,
        "external provider reconciliation check failed; confirmed access state was preserved"
    );
    Ok(())
}

async fn record_status(
    database: &PgPool,
    access: &database::AccessToReconcile,
    state: &str,
    failure_code: Option<&str>,
) -> Result<(), Box<dyn Error>> {
    database::record_status(
        database,
        access.course_id,
        access.profile_id,
        state,
        failure_code,
    )
    .await?;
    tracing::info!(
        course_id = %access.course_id,
        profile_id = %access.profile_id,
        offering = %access.offering_key,
        state,
        failure_code = failure_code.unwrap_or("none"),
        "recorded external access state"
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::invited_identity_is_active_member;
    use crate::database::AccessToReconcile;
    use crate::platform::OrganizationSnapshot;
    use std::collections::HashMap;
    use uuid::Uuid;

    fn access(external_user_id: Option<&str>) -> AccessToReconcile {
        AccessToReconcile {
            course_id: Uuid::nil(),
            profile_id: Uuid::nil(),
            offering_key: "offering".to_owned(),
            provider_kind: "forgejo".to_owned(),
            provider_issuer: "issuer".to_owned(),
            expected_external_group_id: "group-1".to_owned(),
            expected_external_group_handle: "group".to_owned(),
            external_user_id: external_user_id.map(str::to_owned),
            external_user_handle: None,
            external_invitation_id: Some("invitation-1".to_owned()),
            state: "invitation_pending".to_owned(),
        }
    }

    fn snapshot_with_member(member_id: &str) -> OrganizationSnapshot {
        OrganizationSnapshot {
            organization_id: "group-1".to_owned(),
            active_members: HashMap::from([(member_id.to_owned(), "student".to_owned())]),
            pending_invitations: HashMap::new(),
            accepted_invitations: HashMap::new(),
        }
    }

    #[test]
    fn confirms_invitation_by_active_membership_under_stable_id() {
        let snapshot = snapshot_with_member("42");
        assert_eq!(
            invited_identity_is_active_member(&snapshot, &access(Some("42"))),
            Some(("42", "student"))
        );

        // A member under a different ID is not the invited identity.
        assert_eq!(
            invited_identity_is_active_member(&snapshot, &access(Some("43"))),
            None
        );

        // Without the stable ID there is no confirmation source.
        assert_eq!(
            invited_identity_is_active_member(&snapshot, &access(None)),
            None
        );
    }
}
