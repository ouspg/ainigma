use super::*;
use crate::invitations::mark_invited_with_email;

// --- Invitation durability ---

/// A sent invitation is persistent provider state: a restarted worker must
/// adopt the recorded invitation instead of sending a second one.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn invitation_is_idempotent_across_worker_restarts() {
    let h = harness().await;
    let (course_id, profile_id) = profile(&h.admin, OFFERING_KEY, 1).await;
    let fake = fixture_platform(OFFERING_KEY);

    // First worker pass: the invitation is sent once.
    let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("invitation pass");
    assert_eq!(summary.started, 1, "the invitation is started");
    assert_eq!(fake.call_count(op::INVITE_BY_EMAIL), 1, "one provider send");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "invitation_pending");
    let invitation_id = access
        .external_invitation_id
        .clone()
        .expect("the provider invitation is recorded");

    // A restarted worker, retried manually by an operator: the recorded
    // invitation is adopted, not re-sent.
    invite_one_with_email(
        &h.worker,
        &fake.restart(),
        course_id,
        profile_id,
        InvitationMethod::Email,
        None,
    )
    .await
    .expect("manual retry");
    assert_eq!(
        fake.call_count(op::INVITE_BY_EMAIL),
        1,
        "the restart does not send a second invitation"
    );
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "invitation_pending");
    assert_eq!(
        access.external_invitation_id.as_deref(),
        Some(invitation_id.as_str()),
        "the recorded invitation is unchanged"
    );
}

/// An invitation sent outside the worker (e.g. manually in the provider
/// UI) is adopted without a provider send.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn manual_invitation_is_adopted_without_sending() {
    let h = harness().await;
    let (course_id, profile_id) = profile(&h.admin, OFFERING_KEY, 2).await;
    let fake = fixture_platform(OFFERING_KEY);
    let invitation_email = fixture_invitation_target(OFFERING_KEY, 2);
    let (_group_id, group_handle) = fixture_group(OFFERING_KEY);
    let invitation_id = fake.seed_pending_invitation(&group_handle, &invitation_email);

    let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("invitation pass");
    assert_eq!(summary.started, 1, "the manual invitation is adopted");
    assert_eq!(
        fake.call_count(op::INVITE_BY_EMAIL),
        0,
        "no provider send happens"
    );
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "invitation_pending");
    assert_eq!(
        access.external_invitation_id.as_deref(),
        Some(invitation_id.as_str()),
        "the seeded invitation ID is recorded"
    );
}

/// The `invite` command on a record the worker believes is not started:
/// the provider rejects the duplicate, and the worker adopts the existing
/// pending invitation instead of failing the record.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn duplicate_provider_invitation_is_adopted_not_failed() {
    let h = harness().await;
    let (course_id, profile_id) = profile(&h.admin, OFFERING_KEY, 3).await;
    let fake = fixture_platform(OFFERING_KEY);
    let invitation_email = fixture_invitation_target(OFFERING_KEY, 3);
    let (_group_id, group_handle) = fixture_group(OFFERING_KEY);
    let invitation_id = fake.seed_pending_invitation(&group_handle, &invitation_email);

    invite_one_with_email(
        &h.worker,
        &fake,
        course_id,
        profile_id,
        InvitationMethod::Email,
        None,
    )
    .await
    .expect("the duplicate is adopted, not failed");
    assert_eq!(
        fake.call_count(op::INVITE_BY_EMAIL),
        0,
        "existing invitation is adopted before sending"
    );
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "invitation_pending");
    assert_eq!(access.failure_code, None, "no failure is recorded");
    assert_eq!(
        access.external_invitation_id.as_deref(),
        Some(invitation_id.as_str()),
        "the existing invitation is adopted"
    );
}

/// A transient send failure is retried only after PGMQ backoff. Restarting
/// during that delay does not duplicate work; the later attempt succeeds.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn transient_invitation_failure_retries_after_backoff() {
    let h = harness().await;
    let (course_id, profile_id) = profile(&h.admin, OFFERING_KEY, 4).await;
    let fake = fixture_platform(OFFERING_KEY);
    fake.fail_next(
        op::INVITE_BY_EMAIL,
        ProviderError::Transport {
            operation: "invite",
        },
    );

    let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("invitation pass");
    assert_eq!(summary.failed, 1, "the failed send is recorded");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "failed");
    assert_eq!(access.failure_code.as_deref(), Some("invite_transport"));

    // A second pass starts before the retry delay ends. PGMQ still holds the
    // delivery lease, so the worker must not claim the record again.
    let summary = invite_pending(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("second invitation pass");
    assert_eq!(summary.started + summary.failed, 0, "no automatic retry");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "failed");
    assert_eq!(access.failure_code.as_deref(), Some("invite_transport"));
    sqlx::query("update pgmq.q_course_invitations set vt = clock_timestamp() - interval '1 second' where msg_id =
        (select work_message_id from private.external_course_access where course_id = $1 and profile_id = $2)")
        .bind(course_id).bind(profile_id).execute(&h.admin).await.unwrap();
    let summary = invite_pending(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .unwrap();
    assert_eq!(summary.started, 1);
    assert_eq!(
        access_state(&h.admin, course_id, profile_id).await.state,
        "invitation_pending"
    );
}

/// Failed sends receive bounded delayed retries with growing backoff. After
/// eight attempts the delivery is exhausted and the record stays terminally
/// failed instead of being retried forever.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn invitation_failures_exhaust_after_bounded_attempts_with_growing_backoff() {
    let h = harness().await;
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let external_user_id = auth_id.to_string();
    fake.add_user(&external_user_id, "exhaustion-student");
    fake.fail_always(
        op::INVITE_BY_USER_ID,
        ProviderError::Transport {
            operation: "invite",
        },
    );

    // Attempts 1..=7 are retryable: the delivery is deferred with an
    // exponentially growing deadline (30 * 2^(attempt - 1) seconds).
    for (attempt_index, expected_seconds) in
        [30_i64, 60, 120, 240, 480, 960, 1920].iter().enumerate()
    {
        let attempt = attempt_index + 1;
        let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
            .await
            .expect("invitation pass");
        assert_eq!(summary.failed, 1, "attempt {attempt} is recorded failed");
        let access = access_state(&h.admin, course_id, profile_id).await;
        assert_eq!(access.state, "failed");
        assert_eq!(access.failure_code.as_deref(), Some("invite_transport"));
        assert_eq!(access.external_invitation_id, None);
        let delay = invitation_backoff_seconds(&h.admin, course_id, profile_id)
            .await
            .expect("a retry is scheduled");
        assert!(
            (delay - expected_seconds).abs() <= 10,
            "attempt {attempt}: backoff {delay}s does not match {expected_seconds}s"
        );
        expire_invitation(&h, course_id, profile_id).await;
    }

    // The eighth failure exhausts the delivery; the record stays failed.
    let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("exhaustion pass");
    assert_eq!(summary.failed, 1);
    assert_eq!(
        invitation_backoff_seconds(&h.admin, course_id, profile_id).await,
        None,
        "the exhausted delivery is acknowledged"
    );
    let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("post-exhaustion pass");
    assert_eq!(summary.started + summary.failed, 0);
    assert_eq!(
        access_state(&h.admin, course_id, profile_id).await.state,
        "failed"
    );
}

/// The `mark-invited` command is adoption-only: it records an invitation a
/// human already sent and never sends one itself.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn mark_invited_adopts_a_pending_invitation_and_fails_without_one() {
    let h = harness().await;
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let invitation_email = format!(
        "adopt-{}@{}",
        auth_id.simple(),
        fixture_email_domain(OFFERING_KEY)
    );

    // No provider invitation exists: adoption fails without sending.
    let error = mark_invited_with_email(
        &h.worker,
        &fake,
        course_id,
        profile_id,
        InvitationMethod::Email,
        Some(&invitation_email),
    )
    .await
    .expect_err("there is nothing to adopt");
    assert!(
        error.to_string().contains("pending_invitation_not_found"),
        "unexpected error: {error}"
    );
    assert_eq!(
        access_state(&h.admin, course_id, profile_id).await.state,
        "not_started"
    );
    assert_eq!(fake.call_count(op::INVITE_BY_EMAIL), 0);

    // A manually sent invitation is adopted verbatim.
    let (_group_id, group_handle) = fixture_group(OFFERING_KEY);
    let invitation_id = fake.seed_pending_invitation(&group_handle, &invitation_email);
    mark_invited_with_email(
        &h.worker,
        &fake,
        course_id,
        profile_id,
        InvitationMethod::Email,
        Some(&invitation_email),
    )
    .await
    .expect("the manual invitation is adopted");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "invitation_pending");
    assert_eq!(access.failure_code, None);
    assert_eq!(
        access.external_invitation_id.as_deref(),
        Some(invitation_id.as_str())
    );
    assert_eq!(
        fake.call_count(op::INVITE_BY_EMAIL),
        0,
        "adoption never sends"
    );
}

/// A competing operator can send an invitation between the worker's pending
/// lookup and its send. The worker must adopt the existing invitation instead
/// of failing the record or creating a duplicate.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn a_raced_duplicate_invitation_is_adopted_without_sending_again() {
    let h = harness().await;
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let external_user_id = auth_id.to_string();
    fake.add_user(&external_user_id, "race-student");
    fake.race_next_invitation("race-student");

    let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("invitation pass");
    assert_eq!(
        summary.started, 1,
        "the raced invitation is adopted, not failed"
    );
    assert_eq!(
        fake.call_count(op::INVITE_BY_USER_ID),
        1,
        "one send attempt observed the duplicate"
    );
    assert_eq!(
        fake.invitation_count(),
        1,
        "no second provider invitation is created"
    );
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "invitation_pending");
    assert_eq!(access.failure_code, None);
    assert_eq!(
        access.external_invitation_id.as_deref(),
        Some(fake.invitation_ids()[0].as_str()),
        "the raced invitation ID is recorded"
    );
}

/// A provider instance the worker does not support fails the invitation
/// record instead of sending, and the manual command refuses the same
/// configuration without changing any record.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn unsupported_provider_instance_is_recorded_and_never_sent() {
    let h = harness().await;
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    fake.reject_issuer(&fixture_issuer(OFFERING_KEY));

    let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("invitation pass");
    assert_eq!(summary.failed, 1);
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "failed");
    assert_eq!(
        access.failure_code.as_deref(),
        Some("unsupported_external_provider")
    );
    assert_eq!(fake.call_count(op::INVITE_BY_USER_ID), 0);
    assert_eq!(fake.call_count(op::ACTIVE_MEMBER), 0);

    // The manual command refuses the unsupported instance before any call.
    let error = invite_one_with_email(
        &h.worker,
        &fake,
        course_id,
        profile_id,
        InvitationMethod::ExternalUserId,
        None,
    )
    .await
    .expect_err("unsupported provider");
    assert!(error.to_string().contains("unsupported_external_provider"));
}
