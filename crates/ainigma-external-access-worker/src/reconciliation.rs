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

#[derive(Default)]
pub(crate) struct ReconciliationOutcome {
    /// The access records reconciled in this pass.
    pub reconciled: usize,
    /// Whether every snapshot in this pass was authoritative. A failed
    /// or skipped snapshot (including SSO-required, where the member
    /// state is not observable) means the provider's current state was
    /// not fully observed, so webhook deliveries must remain leased for
    /// a later retry.
    pub authoritative: bool,
    /// Webhook deliveries acknowledged after an authoritative pass.
    pub webhooks_acknowledged: usize,
    /// Webhook deliveries left leased for a later retry.
    pub webhooks_leased: usize,
}

/// Process bounded durable hints, then run one recovery sweep if necessary.
/// Delivery accounting is based on final disposition, never intermediate errors.
pub(crate) async fn poll_with_webhooks<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    offering_id: Option<Uuid>,
    profile_id: Option<Uuid>,
    force_full_reconciliation: bool,
) -> Result<ReconciliationOutcome, Box<dyn Error>> {
    let mut outcome = ReconciliationOutcome {
        authoritative: !platform.is_rate_limited(),
        ..Default::default()
    };
    let mut remaining = Vec::new();
    if offering_id.is_none() && profile_id.is_none() && !platform.is_rate_limited() {
        let accesses = database::access_to_reconcile(database, platform.kind()).await?;
        for _ in 0..25 {
            if platform.is_rate_limited() {
                break;
            }
            let Some(event) = database::claim_webhook_event(database, platform.kind()).await?
            else {
                break;
            };
            if let Some(count) =
                confirm_membership_hint(database, platform, &event, &accesses).await?
            {
                database::complete_webhook_event(database, &event).await?;
                outcome.reconciled += count;
                outcome.webhooks_acknowledged += 1;
            } else {
                remaining.push(event);
            }
        }
    }
    if force_full_reconciliation || !remaining.is_empty() {
        let full = poll_once(database, platform, offering_id, profile_id).await?;
        outcome.reconciled += full.reconciled;
        outcome.authoritative = full.authoritative && !platform.is_rate_limited();
        if outcome.authoritative {
            for event in &remaining {
                database::complete_webhook_event(database, event).await?;
            }
            outcome.webhooks_acknowledged += remaining.len();
        } else {
            outcome.webhooks_leased = remaining.len();
        }
    }
    Ok(outcome)
}

/// Webhook values select candidates only. Authorization comes from fresh
/// provider membership plus the database's approved request and identity checks.
async fn confirm_membership_hint<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    event: &database::WebhookEvent,
    accesses: &[database::AccessToReconcile],
) -> Result<Option<usize>, Box<dyn Error>> {
    let Some((group_id, user_id)) =
        platform.membership_hint(&event.event_name, event.action.as_deref(), &event.payload)
    else {
        return Ok(None);
    };
    let matches: Vec<_> = accesses
        .iter()
        .filter(|access| {
            access.invitation_method == "external_user_id"
                && access.expected_external_group_id == group_id
                && access.external_user_id.as_deref() == Some(user_id.as_str())
                && platform.supports(&access.provider_kind, &access.provider_issuer)
        })
        .collect();
    let Some(first) = matches.first() else {
        return Ok(None);
    };
    let login = match platform
        .active_member(&first.expected_external_group_handle, &group_id, &user_id)
        .await
    {
        Ok(Some(login)) => login,
        result => {
            tracing::debug!(?result, delivery = %event.delivery_id, attempt = event.attempt_count, "membership hint needs reconciliation");
            return Ok(None);
        }
    };
    for access in &matches {
        database::confirm_access(
            database,
            access.offering_id,
            access.profile_id,
            &group_id,
            &access.expected_external_group_handle,
            access.external_invitation_id.as_deref(),
            &user_id,
            &login,
        )
        .await?;
    }
    Ok(Some(matches.len()))
}

/// Run one recovery sweep over the access records of one provider. Return the
/// result of the sweep and whether every snapshot was authoritative.
pub(crate) async fn poll_once<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    offering_id: Option<Uuid>,
    profile_id: Option<Uuid>,
) -> Result<ReconciliationOutcome, Box<dyn Error>> {
    let records = database::access_to_reconcile(database, platform.kind()).await?;
    // Keep email invitation/audit work in its own batch. A failed audit-log
    // request must not prevent stable-ID membership checks in the same group.
    let mut records_by_organization: HashMap<
        (&str, &str, &str, &str, bool),
        Vec<&database::AccessToReconcile>,
    > = HashMap::new();
    for access in &records {
        if offering_id.is_some_and(|id| id != access.offering_id)
            || profile_id.is_some_and(|id| id != access.profile_id)
        {
            continue;
        }
        if !platform.supports(&access.provider_kind, &access.provider_issuer) {
            let failure_code = "unsupported_external_provider";
            if access.state == "active" {
                database::record_check_failure(
                    database,
                    access.offering_id,
                    access.profile_id,
                    failure_code,
                )
                .await?;
            } else {
                database::record_status(
                    database,
                    access.offering_id,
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
                access.invitation_method == "email"
                    && access.state != "active"
                    && access.external_invitation_id.is_some(),
            ))
            .or_default()
            .push(access);
    }

    let mut reconciled = 0;
    // The pass is authoritative only while every snapshot it owes
    // succeeds: a failed or skipped snapshot means the provider's current
    // state was not fully observed.
    let mut authoritative = true;

    // Run ID-only batches first; optional email audit rate limits must not
    // consume the pass before ordinary membership recovery gets a turn.
    let mut batches: Vec<_> = records_by_organization.into_iter().collect();
    batches.sort_by_key(|(key, _)| key.4);
    for (
        (_provider_kind, _provider_issuer, _expected_group_id, organization, _audit_required),
        accesses,
    ) in batches
    {
        if platform.is_rate_limited() {
            authoritative = false;
            break;
        }
        let unresolved_invitation_ids: HashSet<&str> = accesses
            .iter()
            .filter(|access| access.state != "active")
            .filter(|access| access.invitation_method == "email")
            .filter_map(|access| access.external_invitation_id.as_deref())
            .collect();
        let snapshot = platform
            .organization_snapshot(organization, &unresolved_invitation_ids)
            .await;
        if snapshot.is_err() {
            authoritative = false;
        }

        for access in accesses {
            // An inconclusive provider check makes the pass non-authoritative,
            // so webhook deliveries stay leased for a later attempt.
            authoritative &= reconcile_one(database, platform, access, &snapshot).await?;
            reconciled += 1;
        }
    }

    Ok(ReconciliationOutcome {
        reconciled,
        authoritative,
        webhooks_acknowledged: 0,
        webhooks_leased: 0,
    })
}

/// Reconcile one access record against the provider snapshot. Record the
/// result. Never change the local state from a failed check. Return `true`
/// when every provider check was conclusive. An inconclusive check makes the
/// pass non-authoritative, so webhook deliveries stay leased for a later
/// attempt.
async fn reconcile_one<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    access: &database::AccessToReconcile,
    snapshot: &Result<OrganizationSnapshot, ProviderError>,
) -> Result<bool, Box<dyn Error>> {
    let snapshot = match snapshot {
        Ok(snapshot) => snapshot,
        Err(ProviderError::Semantic(SemanticCode::SingleSignOnRequired)) => {
            if access.state == "active" {
                record_check_failure(database, access, "external_sso_required").await?;
            } else if access.external_invitation_id.is_some() {
                record_status(database, access, "sso_required", None).await?;
            }
            return Ok(true);
        }
        Err(error) => {
            if access.state == "active" || access.external_invitation_id.is_some() {
                let code = error.code();
                record_check_failure(database, access, code.as_str()).await?;
            }
            return Ok(true);
        }
    };

    if snapshot.organization_id() != access.expected_external_group_id {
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
        return Ok(true);
    }

    let active_username = access
        .external_user_id
        .as_deref()
        .and_then(|external_user_id| snapshot.active_member_username(external_user_id));

    if access.state == "active" {
        return reconcile_active_membership(database, platform, access, active_username).await;
    }
    if access.external_invitation_id.is_none() {
        reconcile_existing_member(database, access, active_username).await?;
        return Ok(true);
    }
    reconcile_invitation(database, access, snapshot).await?;
    Ok(true)
}

/// Record a confirmed active membership for one access record. The database
/// fences the group ID and the identity values.
async fn confirm_membership(
    database: &PgPool,
    access: &database::AccessToReconcile,
    invitation_id: Option<&str>,
    external_user_id: &str,
    username: &str,
) -> Result<(), Box<dyn Error>> {
    database::confirm_access(
        database,
        access.offering_id,
        access.profile_id,
        &access.expected_external_group_id,
        &access.expected_external_group_handle,
        invitation_id,
        external_user_id,
        username,
    )
    .await?;
    Ok(())
}

/// Reconcile one active access record. A snapshot omission is confirmed with a
/// direct provider check before an absence. Return `false` when that check
/// fails.
async fn reconcile_active_membership<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    access: &database::AccessToReconcile,
    active_username: Option<&str>,
) -> Result<bool, Box<dyn Error>> {
    let Some(external_user_id) = access.external_user_id.as_deref() else {
        record_check_failure(database, access, "external_identity_missing").await?;
        return Ok(true);
    };
    let Some(username) = active_username else {
        return confirm_absent_member(database, platform, access, external_user_id).await;
    };
    confirm_membership(
        database,
        access,
        access.external_invitation_id.as_deref(),
        external_user_id,
        username,
    )
    .await?;
    if access.external_user_handle.as_deref() != Some(username) {
        tracing::info!(offering = %access.offering_key, "external username cache refreshed");
    } else {
        tracing::debug!(offering = %access.offering_key, "external provider membership remains active");
    }
    Ok(true)
}

/// Confirm one member that the snapshot omitted with a direct provider check.
/// A confirmed member keeps access. A failed check is inconclusive: keep the
/// state and do not count an absence.
async fn confirm_absent_member<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    access: &database::AccessToReconcile,
    external_user_id: &str,
) -> Result<bool, Box<dyn Error>> {
    // Page-number pagination can omit a member when the member list changes
    // during the sweep. Confirm one absent member with a direct check before
    // an absence.
    match platform
        .active_member(
            &access.expected_external_group_handle,
            &access.expected_external_group_id,
            external_user_id,
        )
        .await
    {
        Ok(Some(username)) => {
            confirm_membership(
                database,
                access,
                access.external_invitation_id.as_deref(),
                external_user_id,
                &username,
            )
            .await?;
            tracing::info!(offering = %access.offering_key, "snapshot omitted an active member; direct check confirmed access");
            Ok(true)
        }
        Ok(None) => {
            let revoked = database::record_membership_absence(
                database,
                access.offering_id,
                access.profile_id,
            )
            .await?;
            if revoked {
                tracing::info!(offering = %access.offering_key, "external provider membership absence confirmed; offering access revoked");
            } else {
                tracing::warn!(offering = %access.offering_key, "external provider member absent from snapshot; waiting for confirmation");
            }
            Ok(true)
        }
        Err(error) => {
            // A failed check is inconclusive. Keep the state and do not count
            // an absence.
            let code = error.code();
            record_check_failure(database, access, code.as_str()).await?;
            Ok(false)
        }
    }
}

/// Confirm an access record without an invitation. A participant can already be an
/// organization member.
async fn reconcile_existing_member(
    database: &PgPool,
    access: &database::AccessToReconcile,
    active_username: Option<&str>,
) -> Result<(), Box<dyn Error>> {
    let Some(username) = active_username else {
        return Ok(());
    };
    let external_user_id = access
        .external_user_id
        .as_deref()
        .ok_or("external identity missing")?;
    confirm_membership(database, access, None, external_user_id, username).await?;
    tracing::info!(offering = %access.offering_key, "existing external membership confirmed");
    Ok(())
}

/// Reconcile an access record with a recorded invitation.
async fn reconcile_invitation(
    database: &PgPool,
    access: &database::AccessToReconcile,
    snapshot: &OrganizationSnapshot,
) -> Result<(), Box<dyn Error>> {
    let invitation_id = access
        .external_invitation_id
        .as_deref()
        .expect("the invitation branch has an invitation ID");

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
        } else if let Some(username) = snapshot.active_member_username(&invitation.user_id) {
            confirm_membership(
                database,
                access,
                Some(invitation_id),
                &invitation.user_id,
                username,
            )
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
        // Provider-neutral fallback for providers that do not expose
        // invitation acceptance by invitation ID (e.g. Forgejo): the invited
        // identity being an active member under its stable external user ID
        // confirms the access, even when a redundant invitation is still
        // pending. The database still fences the recorded invitation ID
        // against this access row; it is not a provider-side audit match.
        confirm_membership(
            database,
            access,
            Some(invitation_id),
            external_user_id,
            username,
        )
        .await?;
        tracing::info!(offering = %access.offering_key, "external invitation confirmed by active membership");
    } else if access.invitation_expired {
        record_status(database, access, "failed", Some("invitation_expired")).await?;
    } else if access.invitation_method == "external_user_id"
        || snapshot.pending_invitation(invitation_id).is_some()
    {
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
    if access.invitation_method != "external_user_id" {
        return None;
    }
    let external_user_id = access.external_user_id.as_deref()?;
    let username = snapshot.active_member_username(external_user_id)?;
    Some((external_user_id, username))
}

/// Record a check failure and keep the confirmed access state.
async fn record_check_failure(
    database: &PgPool,
    access: &database::AccessToReconcile,
    failure_code: &str,
) -> Result<(), Box<dyn Error>> {
    database::record_check_failure(
        database,
        access.offering_id,
        access.profile_id,
        failure_code,
    )
    .await?;
    tracing::warn!(
        offering = %access.offering_key,
        failure_code,
        "external provider reconciliation check failed; confirmed access state was preserved"
    );
    Ok(())
}

/// Record an access state with an optional failure code.
async fn record_status(
    database: &PgPool,
    access: &database::AccessToReconcile,
    state: &str,
    failure_code: Option<&str>,
) -> Result<(), Box<dyn Error>> {
    database::record_status(
        database,
        access.offering_id,
        access.profile_id,
        state,
        failure_code,
    )
    .await?;
    tracing::info!(
        offering_id = %access.offering_id,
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

    /// Build an access record for the unit tests.
    fn access(external_user_id: Option<&str>) -> AccessToReconcile {
        AccessToReconcile {
            offering_id: Uuid::nil(),
            profile_id: Uuid::nil(),
            offering_key: "offering".to_owned(),
            provider_kind: "forgejo".to_owned(),
            provider_issuer: "issuer".to_owned(),
            expected_external_group_id: "group-1".to_owned(),
            expected_external_group_handle: "group".to_owned(),
            invitation_method: "external_user_id".to_owned(),
            invitation_expired: false,
            external_user_id: external_user_id.map(str::to_owned),
            external_user_handle: None,
            external_invitation_id: Some("invitation-1".to_owned()),
            state: "invitation_pending".to_owned(),
        }
    }

    /// Build a snapshot with one active member.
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
