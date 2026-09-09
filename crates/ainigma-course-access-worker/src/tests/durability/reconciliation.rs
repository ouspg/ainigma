use super::*;

// --- Reconciliation safety ---

/// A transient provider outage must not revoke or downgrade active access:
/// the check failure is recorded, the state is preserved, and a recovered
/// provider clears the failure.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn transient_snapshot_failure_preserves_active_access() {
    let h = harness().await;
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-11@fake.example.edu").await;
    refresh_check(&h.admin, course_id, profile_id).await;
    let fake = FakePlatform::new();
    fake.add_member("fake-user-11", "fake-login-11");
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
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-12@fake.example.edu").await;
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
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-13@fake.example.edu").await;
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
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-14@fake.example.edu").await;
    let fake = FakePlatform::new();
    fake.fail_always(op::ORGANIZATION_SNAPSHOT, sso_error());
    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "sso_required");
}

/// A group ID mismatch between the database expectation and the provider
/// is recorded without losing the active state.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn group_id_mismatch_is_recorded_without_state_loss() {
    let h = harness().await;
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-15@fake.example.edu").await;
    refresh_check(&h.admin, course_id, profile_id).await;
    let fake = FakePlatform::new();
    fake.add_member("fake-user-15", "fake-login-15");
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
