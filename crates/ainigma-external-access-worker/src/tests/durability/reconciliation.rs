use super::*;

// --- Reconciliation safety ---

/// A transient provider outage must not revoke or downgrade active access:
/// the check failure is recorded, the state is preserved, and a recovered
/// provider clears the failure.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn transient_snapshot_failure_preserves_active_access() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 11).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 11);
    fake.add_member(&external_user_id, &user_handle);
    fake.fail_next(
        op::ORGANIZATION_SNAPSHOT,
        ProviderError::Http {
            operation: "organization_snapshot",
            status: 500,
        },
    );

    let outcome = poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    assert_eq!(outcome.reconciled, 1);
    assert!(
        !outcome.authoritative,
        "a failed snapshot is not authoritative"
    );
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(
        access.state, "active",
        "the active state is preserved during the outage"
    );
    assert_eq!(
        access.failure_code.as_deref(),
        Some("organization_snapshot_http_500")
    );
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("active"),
        "offering membership is not revoked"
    );

    // The provider recovers: the check failure clears.
    let outcome = poll_once(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("recovery reconciliation pass");
    assert!(
        outcome.authoritative,
        "a successful snapshot is authoritative"
    );
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.failure_code, None, "the check failure is cleared");
}

/// Absence from one snapshot is inconclusive: three consecutive complete
/// snapshots must omit an active member before local access is revoked. A
/// direct membership check confirms each absence.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn member_absence_requires_three_consecutive_snapshots_before_revocation() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 12).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY); // the member is absent from every snapshot
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 12);
    // Register the account without a membership: the direct check reports an
    // absent member, not an unknown account.
    fake.add_user(&external_user_id, &user_handle);

    // First and second consecutive absences: the access is preserved.
    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("first absence pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.consecutive_membership_absences, 1);

    poll_once(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("second absence pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.consecutive_membership_absences, 2);

    // The third consecutive absence: the access is revoked.
    poll_once(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("third absence pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "revoked");
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("revoked"),
        "offering membership is revoked"
    );
    assert_eq!(
        fake.call_count(op::ACTIVE_MEMBER),
        3,
        "each absence uses one direct membership check"
    );
}

/// A snapshot can omit an active member when the member list changes while
/// the worker reads the pages. A direct membership check must prevent a
/// false absence.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn pagination_drift_does_not_count_as_absence() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    request_and_approve(&h, auth_id).await;
    let external_user_id = auth_id.to_string();
    let fake = fixture_platform(OFFERING_KEY);
    fake.add_member(&external_user_id, "drift-student");

    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("activation pass");
    assert_eq!(
        access_state(&h.admin, offering_id, profile_id).await.state,
        "active"
    );

    // The next sweep omits the member, but the direct check confirms it.
    fake.omit_from_snapshot(&external_user_id);
    let active_member_checks_before = fake.call_count(op::ACTIVE_MEMBER);
    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("drift pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(
        access.consecutive_membership_absences, 0,
        "a direct check prevents a false absence"
    );
    assert_eq!(access.failure_code, None);
    assert_eq!(
        fake.call_count(op::ACTIVE_MEMBER),
        active_member_checks_before + 1,
        "the worker confirms one absent member directly"
    );
}

/// An SSO-required provider cannot be listed: an active record keeps its
/// state with a check failure, and a pending record records the
/// sso_required state.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn sso_required_snapshot_is_recorded_without_state_loss() {
    let h = harness().await;
    let sso_error = || ProviderError::Semantic(SemanticCode::SingleSignOnRequired);

    // Active access: the SSO error is a check failure, not a revocation.
    let (active_offering_id, active_profile_id) = profile(&h.admin, OFFERING_KEY, 13).await;
    refresh_check(&h.admin, active_offering_id, active_profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    fake.fail_always(op::ORGANIZATION_SNAPSHOT, sso_error());
    poll_once(
        &h.worker,
        &fake,
        Some(active_offering_id),
        Some(active_profile_id),
    )
    .await
    .expect("reconciliation pass");
    let access = access_state(&h.admin, active_offering_id, active_profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("external_sso_required")
    );

    // A pending invitation: the SSO error records the sso_required state.
    let (pending_offering_id, pending_profile_id) = profile(&h.admin, OFFERING_KEY, 14).await;
    let fake = fixture_platform(OFFERING_KEY);
    fake.fail_always(op::ORGANIZATION_SNAPSHOT, sso_error());
    poll_once(
        &h.worker,
        &fake,
        Some(pending_offering_id),
        Some(pending_profile_id),
    )
    .await
    .expect("reconciliation pass");
    let access = access_state(&h.admin, pending_offering_id, pending_profile_id).await;
    assert_eq!(access.state, "sso_required");
}

/// Turn a freshly approved access row into an email-invitation shape. The
/// stable external ID is kept only when the test needs a bound identity.
async fn make_email_invitation(
    h: &Harness,
    offering_id: Uuid,
    profile_id: Uuid,
    external_user_id: Option<&str>,
    invitation_target: &str,
    invitation_id: &str,
) {
    let (group_id, group_handle) = fixture_group(OFFERING_KEY);
    sqlx::query(
        "update private.external_offering_access
         set external_group_id = $6,
             external_group_handle = $7,
             external_user_id = $3,
             external_user_handle = null,
             external_invitation_id = $4,
             invitation_method = 'email',
             invitation_target = $5,
             state = 'invitation_pending',
             invited_at = clock_timestamp(),
             accepted_at = null,
             failure_code = null,
             consecutive_membership_absences = 0
         where offering_id = $1 and profile_id = $2",
    )
    .bind(offering_id)
    .bind(profile_id)
    .bind(external_user_id)
    .bind(invitation_id)
    .bind(invitation_target)
    .bind(group_id)
    .bind(group_handle)
    .execute(&h.admin)
    .await
    .expect("email invitation setup");
}

/// The accepted provider invitation belongs to a different account than the
/// approved stable identity. That is an identity mismatch, never access.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn accepted_invitation_for_another_identity_fails_the_access() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (_group_id, group_handle) = fixture_group(OFFERING_KEY);
    let approved_external_user_id = auth_id.to_string();
    let invitation_id = fake.seed_pending_invitation(
        &group_handle,
        &format!("someone-else@{}", fixture_email_domain(OFFERING_KEY)),
    );
    fake.accept_all_invitations();
    make_email_invitation(
        &h,
        offering_id,
        profile_id,
        Some(&approved_external_user_id),
        &format!("student@{}", fixture_email_domain(OFFERING_KEY)),
        &invitation_id,
    )
    .await;

    let outcome = poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    assert_eq!(outcome.reconciled, 1);
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "failed");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("external_invitation_identity_mismatch")
    );
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id).await,
        None,
        "a mismatched identity never creates offering membership"
    );
}

/// The accepted invitation's account is not an active member (for example
/// it accepted the invitation and then left). Access must fail rather than
/// silently activate.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn accepted_invitation_without_active_membership_fails_the_access() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (_group_id, group_handle) = fixture_group(OFFERING_KEY);
    let invitation_id = fake.seed_pending_invitation(
        &group_handle,
        &format!("former-member@{}", fixture_email_domain(OFFERING_KEY)),
    );
    fake.accept_all_invitations();
    fake.remove_all_members();
    make_email_invitation(
        &h,
        offering_id,
        profile_id,
        None,
        &format!("student@{}", fixture_email_domain(OFFERING_KEY)),
        &invitation_id,
    )
    .await;

    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "failed");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("external_membership_not_found")
    );
}

/// An email invitation the provider no longer lists as pending and has no
/// acceptance record for is terminal, not endlessly pending.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn unconfirmed_email_invitation_is_recorded_failed() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    make_email_invitation(
        &h,
        offering_id,
        profile_id,
        None,
        &format!("student@{}", fixture_email_domain(OFFERING_KEY)),
        "ghost-invitation-1",
    )
    .await;

    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "failed");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("external_invitation_acceptance_not_confirmed")
    );
}

/// A student who is already an active organization member needs no
/// invitation: a full reconciliation sweep confirms the stable identity.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn existing_membership_confirms_without_an_invitation() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let external_user_id = auth_id.to_string();
    fake.add_member(&external_user_id, "already-a-member");

    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.failure_code, None);
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("active")
    );
    assert_eq!(
        fake.call_count(op::ORGANIZATION_SNAPSHOT),
        1,
        "membership comes from the full snapshot"
    );
    assert_eq!(fake.call_count(op::INVITE_BY_USER_ID), 0);
    assert_eq!(fake.call_count(op::INVITE_BY_EMAIL), 0);

    // Polling the queued invitation after confirmation makes no provider call.
    let calls_after_confirmation = fake.calls().len();
    invite_pending(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("active access invite is a no-op");
    assert_eq!(fake.calls().len(), calls_after_confirmation);
}

/// A provider instance the worker does not support is recorded without
/// losing confirmed access: a pending record fails, an active record keeps
/// its state with a check failure.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn unsupported_provider_instance_is_recorded_without_losing_state() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    request_and_approve(&h, auth_id).await;

    let rejecting = fixture_platform(OFFERING_KEY);
    rejecting.reject_issuer(&fixture_issuer(OFFERING_KEY));
    poll_once(&h.worker, &rejecting, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "failed");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("unsupported_external_provider")
    );
    assert_eq!(
        rejecting.call_count(op::ORGANIZATION_SNAPSHOT),
        0,
        "an unsupported provider is never contacted"
    );

    // The configured instance becomes available: the member confirms.
    let external_user_id = auth_id.to_string();
    let accepting = fixture_platform(OFFERING_KEY);
    accepting.add_member(&external_user_id, "supported-again");
    poll_once(&h.worker, &accepting, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.failure_code, None);

    // Confirmed access is preserved when the instance becomes unsupported.
    let rejecting_again = fixture_platform(OFFERING_KEY);
    rejecting_again.reject_issuer(&fixture_issuer(OFFERING_KEY));
    poll_once(
        &h.worker,
        &rejecting_again,
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("reconciliation pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("unsupported_external_provider")
    );
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("active"),
        "an unsupported provider never revokes confirmed access"
    );
}

/// A group ID mismatch between the database expectation and the provider
/// is recorded without losing the active state.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn group_id_mismatch_is_recorded_without_state_loss() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 15).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 15);
    fake.add_member(&external_user_id, &user_handle);
    fake.set_group_id("other-group-id");

    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("external_group_id_mismatch")
    );
}
