use super::*;

// --- Reconciliation and provisioning durability ---

/// The full happy path: email invitation, acceptance, confirmation,
/// membership activation, and repository provisioning where the
/// collaborator grant stays pending until the recipient accepts the
/// repository invitation.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn invitation_acceptance_activates_access_and_provisions_repository() {
    let h = harness().await;
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-05@fake.example.edu").await;
    let fake = FakePlatform::new();
    let name = repository_name("student-05");

    // 1. The invitation is sent.
    let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("invitation pass");
    assert_eq!(summary.started, 1);

    // 2. The recipient accepts; reconciliation confirms the access.
    fake.accept_all_invitations();
    let outcome = poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    enqueue_repository_job(&h.admin, course_id, profile_id)
        .await
        .expect("explicit repository request");
    assert_eq!(outcome.reconciled, 1);
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(
        membership_status(&h.admin, course_id, profile_id)
            .await
            .as_deref(),
        Some("active"),
        "course membership is activated"
    );

    // 3. Provisioning: the collaborator grant stays pending (the
    // repository invitation is not accepted yet).
    fake.remove_all_members();
    let summary = provision_repositories(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(summary.failed, 1);
    let job = job_state(&h.admin, course_id, profile_id).await;
    assert_eq!(job.state, "retry_wait");
    assert_eq!(
        job.last_error.as_deref(),
        Some("repository_collaborator_invitation_pending")
    );
    assert!(
        fake.has_repository(&name),
        "the repository exists in the provider"
    );

    // 4. The backoff elapses; the recipient accepts the repository
    // invitation; the retry completes without recreating the repository.
    expire_repository_lease(&h.admin, course_id, profile_id).await;
    fake.accept_repository_invitation(&name, "student-05");
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("retry provisioning pass");
    assert_eq!(summary.ready, 1);
    let job = job_state(&h.admin, course_id, profile_id).await;
    assert_eq!(job.state, "ready");
    assert_eq!(
        job.external_repository_id.as_deref(),
        Some(format!("fake-repository-{name}").as_str())
    );
    assert_eq!(
        fake.call_count(op::FIND_OR_CREATE_REPOSITORY),
        2,
        "the repository is created exactly once"
    );
}

/// A retryable repository failure enters bounded retry with backoff; after
/// the backoff elapses and the provider recovers, the retry succeeds and
/// the repository is created exactly once.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn retryable_repository_failure_uses_bounded_retry_then_succeeds() {
    let h = harness().await;
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-06@fake.example.edu").await;
    let fake = FakePlatform::new();
    fake.add_user("fake-user-6", "fake-login-6");

    // Invitation by stable user ID, acceptance, confirmation.
    let summary = invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("invitation pass");
    assert_eq!(summary.started, 1);
    assert_eq!(fake.call_count(op::INVITE_BY_USER_ID), 1);
    fake.accept_all_invitations();
    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    enqueue_repository_job(&h.admin, course_id, profile_id)
        .await
        .expect("explicit repository request");
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");

    // The provider is down during provisioning.
    fake.fail_next(
        op::FIND_OR_CREATE_REPOSITORY,
        ProviderError::Http {
            operation: "repository_generate",
            status: 500,
        },
    );
    let summary = provision_repositories(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(summary.failed, 1);
    let job = job_state(&h.admin, course_id, profile_id).await;
    assert_eq!(job.state, "retry_wait");
    assert_eq!(
        job.last_error.as_deref(),
        Some("repository_generate_http_500")
    );
    assert_eq!(job.attempt_count, 1);
    assert!(
        job.next_attempt_in.expect("backoff deadline") >= 0,
        "the job is not immediately re-claimable"
    );

    // The backoff elapses; the provider has recovered.
    expire_repository_lease(&h.admin, course_id, profile_id).await;
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("retry provisioning pass");
    assert_eq!(summary.ready, 1);
    let job = job_state(&h.admin, course_id, profile_id).await;
    assert_eq!(job.state, "ready");
    assert_eq!(job.attempt_count, 2);
    assert_eq!(
        fake.call_count(op::FIND_OR_CREATE_REPOSITORY),
        2,
        "the repository is created exactly once"
    );
}

/// A non-retryable repository failure blocks the job: it is recorded once
/// and never claimed again.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn non_retryable_repository_failure_blocks_the_job() {
    let h = harness().await;
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-07@fake.example.edu").await;
    let fake = FakePlatform::new();
    fake.add_user("fake-user-7", "fake-login-7");

    invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("invitation pass");
    fake.accept_all_invitations();
    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    enqueue_repository_job(&h.admin, course_id, profile_id)
        .await
        .expect("explicit repository request");

    fake.fail_next(
        op::FIND_OR_CREATE_REPOSITORY,
        ProviderError::Semantic(SemanticCode::RepositoryNameCollision),
    );
    let summary = provision_repositories(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(summary.failed, 1);
    let job = job_state(&h.admin, course_id, profile_id).await;
    assert_eq!(job.state, "blocked");
    assert_eq!(job.last_error.as_deref(), Some("repository_name_collision"));
    assert_eq!(
        job.next_attempt_in, None,
        "a blocked job has no retry deadline"
    );

    // A later pass: a blocked job is not claimable, so nothing happens.
    let calls = fake.call_count(op::FIND_OR_CREATE_REPOSITORY);
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("later provisioning pass");
    assert_eq!(
        summary.ready + summary.failed,
        0,
        "the blocked job is not re-claimed"
    );
    assert_eq!(
        fake.call_count(op::FIND_OR_CREATE_REPOSITORY),
        calls,
        "no provider call happens"
    );
}

/// A worker that crashes after claiming a job leaves a lease. When the
/// lease expires, another worker pass re-claims the job and completes it;
/// the job is not lost.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn crashed_job_is_reclaimed_after_lease_expiry() {
    let h = harness().await;
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-08@fake.example.edu").await;
    refresh_check(&h.admin, course_id, profile_id).await;
    let fake = FakePlatform::new();
    fake.add_member("fake-user-8", "fake-login-8");

    // A worker claims the job and crashes: no completion or failure is
    // recorded.
    let claimed =
        database::claim_repository_job(&h.worker, "fake", Some(course_id), Some(profile_id))
            .await
            .expect("claim");
    assert!(claimed.is_some(), "the job is claimable");

    // The crash outlives the five-minute lease.
    expire_repository_lease(&h.admin, course_id, profile_id).await;
    let job = job_state(&h.admin, course_id, profile_id).await;
    assert_eq!(job.state, "provisioning");
    assert_eq!(job.attempt_count, 1);

    // A new worker pass re-claims the job and completes it.
    let summary = provision_repositories(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("recovery provisioning pass");
    assert_eq!(summary.ready, 1);
    let job = job_state(&h.admin, course_id, profile_id).await;
    assert_eq!(job.state, "ready");
    assert_eq!(job.attempt_count, 2, "the crash costs one attempt");
    assert_eq!(
        job.external_repository_id.as_deref(),
        Some(format!("fake-repository-{}", repository_name("fake-login-8")).as_str())
    );
}

/// A rate-limited platform pauses the worker: the claimed job is recorded
/// as retryable, and no further work is claimed or sent while the pause
/// is active.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn rate_limited_platform_stops_claiming_work() {
    let h = harness().await;
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-09@fake.example.edu").await;
    refresh_check(&h.admin, course_id, profile_id).await;
    let fake = FakePlatform::new();
    fake.add_member("fake-user-9", "fake-login-9");
    fake.fail_next(
        op::FIND_OR_CREATE_REPOSITORY,
        ProviderError::rate_limited(None),
    );

    let summary = provision_repositories(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(
        summary.failed, 1,
        "the claimed job is recorded as retryable"
    );
    let job = job_state(&h.admin, course_id, profile_id).await;
    assert_eq!(job.state, "retry_wait");
    assert_eq!(job.last_error.as_deref(), Some("rate_limited"));
    assert!(
        fake.is_rate_limited(),
        "the platform is paused until the deadline"
    );

    // While the pause is active: no claims, no provider calls.
    let calls = fake.calls().len();
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("paused provisioning pass");
    assert_eq!(
        summary.ready + summary.failed,
        0,
        "no work is claimed while paused"
    );
    assert_eq!(
        fake.calls().len(),
        calls,
        "no provider call happens while paused"
    );
}

/// Completing a repository job is idempotent for the same binding,
/// rejected for a different one, and a ready job is never claimed again.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn repository_completion_is_idempotent_and_lease_bound() {
    let h = harness().await;
    let (course_id, profile_id) =
        profile(&h.admin, OFFERING_KEY, "student-10@fake.example.edu").await;
    refresh_check(&h.admin, course_id, profile_id).await;
    let fake = FakePlatform::new();
    fake.add_member("fake-user-10", "fake-login-10");
    let name = repository_name("fake-login-10");
    let repository_id = format!("fake-repository-{name}");
    let repository_url = format!("https://fake.example/repos/fake-group/{name}");

    // Provision to ready.
    let summary = provision_repositories(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(summary.ready, 1);

    // A duplicate completion with the same binding is a no-op.
    let completion = database::RepositoryJob {
        course_id,
        profile_id,
        offering_key: OFFERING_KEY.to_owned(),
        provider_kind: "fake".to_owned(),
        provider_issuer: "fake-issuer".to_owned(),
        external_group_handle: "fake-group".to_owned(),
        repository_template_owner: "fake-templates".to_owned(),
        repository_template_name: "fake-submission-template".to_owned(),
        repository_name: Some(name.clone()),
        external_user_handle: Some("fake-login-10".to_owned()),
        lease_token: Uuid::new_v4(),
    };
    database::complete_repository_job(
        &h.worker,
        &completion,
        &repository_id,
        &name,
        &repository_url,
    )
    .await
    .expect("a duplicate completion is a no-op");

    // A completion bound to a different repository is rejected.
    let error = database::complete_repository_job(
        &h.worker,
        &completion,
        "different-repository-id",
        &name,
        &repository_url,
    )
    .await
    .expect_err("a different binding is rejected");
    assert!(
        error.to_string().contains("repository_already_bound"),
        "the rejection names the already-bound repository: {error}"
    );

    // A later pass: a ready job is not claimable, so nothing happens.
    let calls = fake.call_count(op::FIND_OR_CREATE_REPOSITORY);
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(course_id),
        Some(profile_id),
    )
    .await
    .expect("later provisioning pass");
    assert_eq!(
        summary.ready + summary.failed,
        0,
        "the ready job is not re-claimed"
    );
    assert_eq!(
        fake.call_count(op::FIND_OR_CREATE_REPOSITORY),
        calls,
        "no provider call happens"
    );
}
