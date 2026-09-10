use super::*;

// --- Reconciliation safety ---

/// A transient provider outage must not revoke or downgrade active access:
/// the check failure is recorded, the state is preserved, and a recovered
/// provider clears the failure.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn transient_snapshot_failure_preserves_active_access() {
    let h = harness().await;
    let (course_id, profile_id) = profile(&h.admin, OFFERING_KEY, 11).await;
    refresh_check(&h.admin, course_id, profile_id).await;
    let fake = FakePlatform::new();
    let (user_id, handle) = fixture_user(OFFERING_KEY, 11);
    fake.add_member(&user_id, &handle);
    fake.fail_next(
        op::ORGANIZATION_SNAPSHOT,
        ProviderError::Http {
            operation: "organization_snapshot",
            status: 500,
        },
    );

    let outcome = poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    assert_eq!(outcome.reconciled, 1);
    assert!(
        !outcome.authoritative,
        "a failed snapshot is not authoritative"
    );
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(
        access.state, "active",
        "the active state is preserved during the outage"
    );
    assert_eq!(
        access.failure_code.as_deref(),
        Some("organization_snapshot_http_500")
    );
    assert_eq!(
        membership_status(&h.admin, course_id, profile_id)
            .await
            .as_deref(),
        Some("active"),
        "course membership is not revoked"
    );

    // The provider recovers: the check failure clears.
    let outcome = poll_once(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("recovery reconciliation pass");
    assert!(
        outcome.authoritative,
        "a successful snapshot is authoritative"
    );
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.failure_code, None, "the check failure is cleared");
}

/// Absence from one snapshot is inconclusive: three consecutive complete
/// snapshots must omit an active member before local access is revoked.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn member_absence_requires_three_consecutive_snapshots_before_revocation() {
    let h = harness().await;
    let (course_id, profile_id) = profile(&h.admin, OFFERING_KEY, 12).await;
    refresh_check(&h.admin, course_id, profile_id).await;
    let fake = FakePlatform::new(); // the member is absent from every snapshot

    // First and second consecutive absences: the access is preserved.
    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("first absence pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.consecutive_membership_absences, 1);

    poll_once(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("second absence pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.consecutive_membership_absences, 2);

    // The third consecutive absence: the access is revoked.
    poll_once(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("third absence pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "revoked");
    assert_eq!(
        membership_status(&h.admin, course_id, profile_id)
            .await
            .as_deref(),
        Some("revoked"),
        "course membership is revoked"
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
    let (course_id, profile_id) = profile(&h.admin, OFFERING_KEY, 13).await;
    refresh_check(&h.admin, course_id, profile_id).await;
    let fake = FakePlatform::new();
    fake.fail_always(op::ORGANIZATION_SNAPSHOT, sso_error());
    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("external_sso_required")
    );

    // A pending invitation: the SSO error records the sso_required state.
    let (course_id, profile_id) = profile(&h.admin, OFFERING_KEY, 14).await;
    let fake = FakePlatform::new();
    fake.fail_always(op::ORGANIZATION_SNAPSHOT, sso_error());
    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "sso_required");
}

/// Turn a freshly approved access row into an email-invitation shape. The
/// stable external ID is kept only when the test needs a bound identity.
async fn make_email_invitation(
    h: &Harness,
    course_id: Uuid,
    profile_id: Uuid,
    external_user_id: Option<&str>,
    invitation_target: &str,
    invitation_id: &str,
) {
    sqlx::query(
        "update private.external_course_access
         set external_group_id = 'fake-group-1',
             external_group_handle = 'fake-group',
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
         where course_id = $1 and profile_id = $2",
    )
    .bind(course_id)
    .bind(profile_id)
    .bind(external_user_id)
    .bind(invitation_id)
    .bind(invitation_target)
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
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = FakePlatform::new();
    let invitation_id = fake.seed_pending_invitation("fake-group", "someone-else@fake.example.edu");
    fake.accept_all_invitations();
    make_email_invitation(
        &h,
        course_id,
        profile_id,
        Some(&auth_id.to_string()),
        "student@fake.example.edu",
        &invitation_id,
    )
    .await;

    let outcome = poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    assert_eq!(outcome.reconciled, 1);
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "failed");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("external_invitation_identity_mismatch")
    );
    assert_eq!(
        membership_status(&h.admin, course_id, profile_id).await,
        None,
        "a mismatched identity never creates course membership"
    );
}

/// The accepted invitation's account is not an active member (for example
/// it accepted the invitation and then left). Access must fail rather than
/// silently activate.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn accepted_invitation_without_active_membership_fails_the_access() {
    let h = harness().await;
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = FakePlatform::new();
    let invitation_id =
        fake.seed_pending_invitation("fake-group", "former-member@fake.example.edu");
    fake.accept_all_invitations();
    fake.remove_all_members();
    make_email_invitation(
        &h,
        course_id,
        profile_id,
        None,
        "student@fake.example.edu",
        &invitation_id,
    )
    .await;

    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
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
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = FakePlatform::new();
    make_email_invitation(
        &h,
        course_id,
        profile_id,
        None,
        "student@fake.example.edu",
        "ghost-invitation-1",
    )
    .await;

    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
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
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = FakePlatform::new();
    fake.add_member(&auth_id.to_string(), "already-a-member");

    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.failure_code, None);
    assert_eq!(
        membership_status(&h.admin, course_id, profile_id)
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

    // Mentioning an active access again is a no-op, not another provider call.
    let calls_after_confirmation = fake.calls().len();
    invite_one_with_email(
        &h.worker,
        &fake,
        course_id,
        profile_id,
        InvitationMethod::ExternalUserId,
        None,
    )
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
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;

    let rejecting = FakePlatform::new();
    rejecting.reject_issuer("fake-issuer");
    poll_once(&h.worker, &rejecting, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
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
    let accepting = FakePlatform::new();
    accepting.add_member(&auth_id.to_string(), "supported-again");
    poll_once(&h.worker, &accepting, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.failure_code, None);

    // Confirmed access is preserved when the instance becomes unsupported.
    let rejecting_again = FakePlatform::new();
    rejecting_again.reject_issuer("fake-issuer");
    poll_once(
        &h.worker,
        &rejecting_again,
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("unsupported_external_provider")
    );
    assert_eq!(
        membership_status(&h.admin, course_id, profile_id)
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
    let (course_id, profile_id) = profile(&h.admin, OFFERING_KEY, 15).await;
    refresh_check(&h.admin, course_id, profile_id).await;
    let fake = FakePlatform::new();
    let (user_id, handle) = fixture_user(OFFERING_KEY, 15);
    fake.add_member(&user_id, &handle);
    fake.set_group_id("other-group-id");

    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("external_group_id_mismatch")
    );
}
