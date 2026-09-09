use super::*;

// --- Invitation durability ---

/// A sent invitation is persistent provider state: a restarted worker must
/// adopt the recorded invitation instead of sending a second one.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn invitation_is_idempotent_across_worker_restarts() {
    let h = harness().await;
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-01@fake.example.edu").await;
    let fake = FakePlatform::new();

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
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-02@fake.example.edu").await;
    let fake = FakePlatform::new();
    let invitation_id = fake.seed_pending_invitation("fake-group", "student-02@fake.example.edu");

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
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-03@fake.example.edu").await;
    let fake = FakePlatform::new();
    let invitation_id = fake.seed_pending_invitation("fake-group", "student-03@fake.example.edu");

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
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-04@fake.example.edu").await;
    let fake = FakePlatform::new();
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

    // A later pass: the failed record is not an invitation candidate.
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
