use super::*;
use crate::repositories::provision_repository;
use crate::tests::fake::{fake_repository_id, fake_repository_url};

// --- Reconciliation and provisioning durability ---

/// The full happy path: email invitation, acceptance, confirmation,
/// membership activation, and repository provisioning where the
/// collaborator grant stays pending until the recipient accepts the
/// repository invitation.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn invitation_acceptance_activates_access_and_provisions_repository() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 5).await;
    let fake = fixture_platform(OFFERING_KEY);
    let expected_repository_name = repository_name(&fixture_provider_login(OFFERING_KEY, 5));

    // 1. The invitation is sent.
    let summary = invite_pending(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("invitation pass");
    assert_eq!(summary.started, 1);

    // 2. The recipient accepts; reconciliation confirms the access.
    fake.accept_all_invitations();
    let outcome = poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    enqueue_repository_job(&h.admin, offering_id, profile_id)
        .await
        .expect("explicit repository request");
    assert_eq!(outcome.reconciled, 1);
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("active"),
        "offering membership is activated"
    );

    // 3. Provisioning: the collaborator grant stays pending (the
    // repository invitation is not accepted yet).
    fake.remove_all_members();
    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(summary.failed, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "retry_wait");
    assert_eq!(
        job.last_error.as_deref(),
        Some("repository_collaborator_invitation_pending")
    );
    assert!(
        fake.has_repository(&expected_repository_name),
        "the repository exists in the provider"
    );

    // 4. The backoff elapses; the recipient accepts the repository
    // invitation; the retry completes without recreating the repository.
    expire_repository_lease(&h.admin, offering_id, profile_id).await;
    fake.accept_repository_invitation(
        &expected_repository_name,
        &fixture_provider_login(OFFERING_KEY, 5),
    );
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("retry provisioning pass");
    assert_eq!(summary.ready, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "ready");
    assert_eq!(
        job.external_repository_id.as_deref(),
        Some(fake_repository_id(&expected_repository_name).as_str())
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
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 6).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 6);
    fake.add_user(&external_user_id, &user_handle);

    // Invitation by stable user ID, acceptance, confirmation.
    let summary = invite_pending(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("invitation pass");
    assert_eq!(summary.started, 1);
    assert_eq!(fake.call_count(op::INVITE_BY_USER_ID), 1);
    fake.accept_all_invitations();
    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    enqueue_repository_job(&h.admin, offering_id, profile_id)
        .await
        .expect("explicit repository request");
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");

    // The provider is down during provisioning.
    fake.fail_next(
        op::FIND_OR_CREATE_REPOSITORY,
        ProviderError::Http {
            operation: "repository_generate",
            status: 500,
        },
    );
    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(summary.failed, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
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
    expire_repository_lease(&h.admin, offering_id, profile_id).await;
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("retry provisioning pass");
    assert_eq!(summary.ready, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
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
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 7).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 7);
    fake.add_user(&external_user_id, &user_handle);

    invite_pending(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("invitation pass");
    fake.accept_all_invitations();
    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("reconciliation pass");
    enqueue_repository_job(&h.admin, offering_id, profile_id)
        .await
        .expect("explicit repository request");

    fake.fail_next(
        op::FIND_OR_CREATE_REPOSITORY,
        ProviderError::Semantic(SemanticCode::RepositoryNameCollision),
    );
    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(summary.failed, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "blocked");
    assert_eq!(job.last_error.as_deref(), Some("repository_name_collision"));
    assert_eq!(
        job.next_attempt_in, None,
        "a blocked job has no retry deadline"
    );

    // A later pass: a blocked job is not claimable, so nothing happens.
    let provider_calls_before = fake.call_count(op::FIND_OR_CREATE_REPOSITORY);
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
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
        provider_calls_before,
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
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 8).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 8);
    fake.add_member(&external_user_id, &user_handle);

    // A worker claims the job and crashes: no completion or failure is
    // recorded.
    let claimed_job = database::claim_repository_job(
        &h.worker,
        &fixture_provider_kind(OFFERING_KEY),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("claim");
    assert!(claimed_job.is_some(), "the job is claimable");

    // The crash outlives the five-minute lease.
    expire_repository_lease(&h.admin, offering_id, profile_id).await;
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "provisioning");
    assert_eq!(job.attempt_count, 1);

    // A new worker pass re-claims the job and completes it.
    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("recovery provisioning pass");
    assert_eq!(summary.ready, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "ready");
    assert_eq!(job.attempt_count, 2, "the crash costs one attempt");
    assert_eq!(
        job.external_repository_id.as_deref(),
        Some(fake_repository_id(&repository_name(&user_handle)).as_str())
    );
}

/// A rate-limited platform pauses the worker: the claimed job is recorded
/// as retryable, and no further work is claimed or sent while the pause
/// is active.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn rate_limited_platform_stops_claiming_work() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 9).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 9);
    fake.add_member(&external_user_id, &user_handle);
    fake.fail_next(
        op::FIND_OR_CREATE_REPOSITORY,
        ProviderError::rate_limited(None),
    );

    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(
        summary.failed, 1,
        "the claimed job is recorded as retryable"
    );
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "retry_wait");
    assert_eq!(job.last_error.as_deref(), Some("rate_limited"));
    assert!(
        fake.is_rate_limited(),
        "the platform is paused until the deadline"
    );

    // The failed job is already in backoff. A different job is eligible now.
    let (_, queued_profile_id) = profile(&h.admin, OFFERING_KEY, 23).await;
    refresh_check(&h.admin, offering_id, queued_profile_id).await;
    let provider_calls_before = fake.calls().len();
    let summary =
        provision_repositories(&h.worker, &fake, Some(offering_id), Some(queued_profile_id))
            .await
            .expect("paused provisioning pass");
    assert_eq!(
        summary.ready + summary.failed,
        0,
        "no work is claimed while paused"
    );
    assert_eq!(
        fake.calls().len(),
        provider_calls_before,
        "no provider call happens while paused"
    );
    let queued = job_state(&h.admin, offering_id, queued_profile_id).await;
    assert_eq!(queued.state, "queued");
    assert_eq!(queued.attempt_count, 0);

    // An unpaused worker can provision that job immediately.
    let recovered = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 23);
    recovered.add_member(&external_user_id, &user_handle);
    let summary = provision_repositories(
        &h.worker,
        &recovered,
        Some(offering_id),
        Some(queued_profile_id),
    )
    .await
    .expect("unpaused provisioning pass");
    assert_eq!(summary.ready, 1);
}

/// Completing a repository job is idempotent for the same binding,
/// rejected for a different one, and a ready job is never claimed again.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn repository_completion_is_idempotent_and_lease_bound() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 10).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 10);
    fake.add_member(&external_user_id, &user_handle);
    let expected_repository_name = repository_name(&user_handle);
    let provider_repository_id = fake_repository_id(&expected_repository_name);
    let (_group_id, group_handle) = fixture_group(OFFERING_KEY);
    let provider_repository_url = fake_repository_url(&group_handle, &expected_repository_name);

    // The database independently rejects a wrong name under a valid lease.
    let completion = database::claim_repository_job(
        &h.worker,
        &fixture_provider_kind(OFFERING_KEY),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("claim")
    .expect("the fixture job is claimable");
    let error = database::complete_repository_job(
        &h.worker,
        &completion,
        &provider_repository_id,
        &format!("{expected_repository_name}-renamed"),
        &provider_repository_url,
    )
    .await
    .expect_err("a different name is rejected");
    assert!(error.to_string().contains("repository_name_mismatch"));

    assert!(
        provision_repository(&h.worker, &fake, &completion)
            .await
            .expect("the correct binding completes under the same lease")
    );

    // A duplicate completion with the same binding is a no-op.
    database::complete_repository_job(
        &h.worker,
        &completion,
        &provider_repository_id,
        &expected_repository_name,
        &provider_repository_url,
    )
    .await
    .expect("a duplicate completion is a no-op");

    // A completion bound to a different repository is rejected.
    let error = database::complete_repository_job(
        &h.worker,
        &completion,
        "different-repository-id",
        &expected_repository_name,
        &provider_repository_url,
    )
    .await
    .expect_err("a different binding is rejected");
    assert!(
        error.to_string().contains("repository_already_bound"),
        "the rejection names the already-bound repository: {error}"
    );

    // A later pass: a ready job is not claimable, so nothing happens.
    let provider_calls_before = fake.call_count(op::FIND_OR_CREATE_REPOSITORY);
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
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
        provider_calls_before,
        "no provider call happens"
    );
}

// --- Provider success with a failed local recording ---
//
// These tests cover the uncertain window after the provider has committed a
// side effect: the durable job outcome cannot rely on the provider call
// alone, and every failure must leave a recorded, recoverable state.

/// The provider succeeded, but the participant's membership was revoked before
/// the result was recorded. The job must be blocked, never ready, and the
/// existing repository is not deleted by the worker.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn revoked_membership_after_provider_success_blocks_the_job() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 16).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 16);
    fake.add_member(&external_user_id, &user_handle);
    let expected_repository_name = repository_name(&user_handle);

    // The job is claimed while access is active; then local access is revoked.
    let claimed_job = database::claim_repository_job(
        &h.worker,
        &fixture_provider_kind(OFFERING_KEY),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("claim")
    .expect("the fixture job is claimable");
    transition_membership(&h.admin, offering_id, profile_id, "revoked").await;

    let recorded = provision_repository(&h.worker, &fake, &claimed_job)
        .await
        .expect("the failure must be recorded");
    assert!(!recorded, "the job is recorded as failed");
    assert!(
        fake.has_repository(&expected_repository_name),
        "the provider side effect happened before the local check failed"
    );
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "blocked");
    assert_eq!(
        job.last_error.as_deref(),
        Some("offering_membership_revoked"),
        "revocation is a terminal job failure"
    );
    assert_eq!(
        job.next_attempt_in, None,
        "a blocked job has no retry deadline"
    );
    assert_eq!(
        job.external_repository_id, None,
        "nothing is recorded as ready"
    );

    // A later pass cannot claim the blocked job.
    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("later provisioning pass");
    assert_eq!(summary.ready + summary.failed, 0);

    // Staff restoring the membership lets the participant's next request revive
    // the job the revocation blocked; it completes with the existing repository.
    transition_membership(&h.admin, offering_id, profile_id, "active").await;
    enqueue_repository_job(&h.admin, offering_id, profile_id)
        .await
        .expect("the participant requests the repository again");
    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("provisioning after restore");
    assert_eq!(summary.ready, 1);
}

/// A worker whose lease was reclaimed finishes its provider work late. It
/// must not record the result, and the worker holding the current lease must
/// complete with the same repository: the provider effect is never doubled.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn stale_worker_after_provider_success_cannot_corrupt_or_duplicate_the_job() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 17).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 17);
    fake.add_member(&external_user_id, &user_handle);
    let expected_repository_name = repository_name(&user_handle);

    let stale_claim = database::claim_repository_job(
        &h.worker,
        &fixture_provider_kind(OFFERING_KEY),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("claim")
    .expect("first claim");
    expire_repository_lease(&h.admin, offering_id, profile_id).await;
    let current_claim = database::claim_repository_job(
        &h.worker,
        &fixture_provider_kind(OFFERING_KEY),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("reclaim")
    .expect("the reclaimed job is claimable");
    assert_ne!(stale_claim.lease_token, current_claim.lease_token);

    // The stale worker completes its provider call and tries to record it.
    let error = provision_repository(&h.worker, &fake, &stale_claim)
        .await
        .expect_err("a stale lease must not record an outcome");
    assert!(
        error.to_string().contains("repository_lease_invalid"),
        "the current lease fences the stale worker: {error}"
    );
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "provisioning");
    assert_eq!(
        job.external_repository_id, None,
        "nothing is recorded as ready"
    );

    // The current lease completes; the repository is created exactly once.
    let recorded = provision_repository(&h.worker, &fake, &current_claim)
        .await
        .expect("the current lease completes");
    assert!(recorded);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "ready");
    assert_eq!(
        job.external_repository_id.as_deref(),
        Some(fake_repository_id(&expected_repository_name).as_str())
    );
    assert_eq!(
        fake.call_count(op::FIND_OR_CREATE_REPOSITORY),
        2,
        "the provider was asked twice"
    );
    assert_eq!(fake.repository_count(), 1, "but only one repository exists");
}

/// The repository is created, then the login lookup for the collaborator
/// fails. The job retries with backoff and the retry reuses the existing
/// repository instead of creating a second one.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn login_lookup_failure_after_repository_creation_retries_without_recreating() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 18).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 18);
    fake.add_member(&external_user_id, &user_handle);
    let expected_repository_name = repository_name(&user_handle);
    fake.fail_next(
        op::USER_LOGIN_BY_ID,
        ProviderError::Transport {
            operation: "lookup_github_user",
        },
    );

    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(summary.failed, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "retry_wait");
    assert_eq!(
        job.last_error.as_deref(),
        Some("lookup_github_user_transport")
    );
    assert_eq!(job.attempt_count, 1);
    assert!(
        job.next_attempt_in.expect("backoff deadline") >= 0,
        "the job is not immediately re-claimable"
    );
    assert!(fake.has_repository(&expected_repository_name));
    assert_eq!(fake.call_count(op::GRANT_MAINTAIN), 0);

    // The backoff elapses; the retry reuses the repository and completes.
    expire_repository_lease(&h.admin, offering_id, profile_id).await;
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("retry provisioning pass");
    assert_eq!(summary.ready, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "ready");
    assert_eq!(job.attempt_count, 2);
    assert_eq!(fake.call_count(op::FIND_OR_CREATE_REPOSITORY), 2);
    assert_eq!(fake.repository_count(), 1);
}

/// The repository is created, then the collaborator grant fails. The failure
/// is classified as retryable and the retry does not recreate the repository.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn collaborator_grant_failure_after_repository_creation_is_retried() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 19).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 19);
    fake.add_member(&external_user_id, &user_handle);
    let expected_repository_name = repository_name(&user_handle);
    fake.fail_next(
        op::GRANT_MAINTAIN,
        ProviderError::Transport {
            operation: "repository_collaborator",
        },
    );

    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("provisioning pass");
    assert_eq!(summary.failed, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "retry_wait");
    assert_eq!(
        job.last_error.as_deref(),
        Some("repository_collaborator_transport")
    );
    assert!(fake.has_repository(&expected_repository_name));

    expire_repository_lease(&h.admin, offering_id, profile_id).await;
    let summary = provision_repositories(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("retry provisioning pass");
    assert_eq!(summary.ready, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "ready");
    assert_eq!(job.attempt_count, 2);
    assert_eq!(fake.call_count(op::FIND_OR_CREATE_REPOSITORY), 2);
    assert_eq!(fake.repository_count(), 1);
}

/// A provider redirect to a different repository must block the job before
/// the worker grants access or records a binding.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn provider_name_mismatch_blocks_the_job_before_grant_or_binding() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 20).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 20);
    fake.add_member(&external_user_id, &user_handle);
    let claimed_job = database::claim_repository_job(
        &h.worker,
        &fixture_provider_kind(OFFERING_KEY),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("claim")
    .expect("the fixture job is claimable");
    let requested = claimed_job
        .repository_name
        .as_deref()
        .expect("claimed name");
    let redirected = format!("{requested}-renamed");
    fake.redirect_next_repository(&redirected);

    let recorded = provision_repository(&h.worker, &fake, &claimed_job)
        .await
        .expect("the name mismatch must be recorded");
    assert!(!recorded);
    assert!(fake.has_repository(&redirected));
    assert_eq!(fake.call_count(op::GRANT_MAINTAIN), 0);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "blocked");
    assert_eq!(job.last_error.as_deref(), Some("repository_name_mismatch"));
    assert_eq!(job.external_repository_id, None);
    assert_eq!(job.external_repository_url, None);
    assert_eq!(job.next_attempt_in, None);
}

/// A repository job for a provider instance the worker does not support is
/// blocked without contacting the provider, and cannot be claimed later.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn unsupported_provider_instance_blocks_repository_jobs() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 21).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 21);
    let fake = fixture_platform(OFFERING_KEY);
    fake.add_member(&external_user_id, &user_handle);
    fake.reject_issuer(&fixture_issuer(OFFERING_KEY));
    let claimed_job = database::claim_repository_job(
        &h.worker,
        &fixture_provider_kind(OFFERING_KEY),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("claim")
    .expect("the fixture job is claimable");

    let recorded = provision_repository(&h.worker, &fake, &claimed_job)
        .await
        .expect("the unsupported provider is recorded");
    assert!(!recorded);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "blocked");
    assert_eq!(
        job.last_error.as_deref(),
        Some("unsupported_external_provider")
    );
    assert_eq!(
        fake.call_count(op::FIND_OR_CREATE_REPOSITORY),
        0,
        "an unsupported provider is never contacted"
    );
    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("later provisioning pass");
    assert_eq!(summary.ready + summary.failed, 0);
}

/// A missing identity RPC grant must stop the polling loop with the original
/// database error. The provider step already succeeded. After the grant is
/// restored, the worker must reclaim the lease and reuse the existing
/// repository. It must not create a second repository.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn identity_rpc_permission_failure_stops_polling_without_losing_provider_work() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, OFFERING_KEY, 22).await;
    refresh_check(&h.admin, offering_id, profile_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let (external_user_id, user_handle) = fixture_external_identity(OFFERING_KEY, 22);
    fake.add_member(&external_user_id, &user_handle);
    let expected_repository_name = repository_name(&user_handle);
    let claimed_job = database::claim_repository_job(
        &h.worker,
        &fixture_provider_kind(OFFERING_KEY),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .expect("claim")
    .expect("the fixture job is claimable");

    // Fault injection at the database boundary: the RPC the worker depends on
    // is temporarily not executable for the worker role. The grant is restored
    // before any assertion so a failed assertion cannot cascade.
    sqlx::query(
        "revoke execute on function private.repository_provisioning_identity(uuid, uuid, uuid) from ainigma_external_provisioning_worker",
    )
    .execute(&h.admin)
    .await
    .expect("revoke identity RPC");
    let recorded = provision_repository(&h.worker, &fake, &claimed_job).await;
    sqlx::query(
        "grant execute on function private.repository_provisioning_identity(uuid, uuid, uuid) to ainigma_external_provisioning_worker",
    )
    .execute(&h.admin)
    .await
    .expect("restore identity RPC grant");

    let error = recorded.expect_err("the missing grant must reach the polling loop");
    let kind = database::DatabaseErrorKind::classify(error.as_ref()).unwrap();
    assert_eq!(kind, database::DatabaseErrorKind::InsufficientPrivilege);
    assert_eq!(kind.recovery(), database::DatabaseRecovery::Stop);
    assert!(
        fake.has_repository(&expected_repository_name),
        "the provider side effect still happened"
    );
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "provisioning");
    assert_eq!(
        job.last_error, None,
        "a permission error is not a provider failure"
    );

    // The database works again: the retry reuses the repository and completes.
    expire_repository_lease(&h.admin, offering_id, profile_id).await;
    let summary = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .expect("recovery provisioning pass");
    assert_eq!(summary.ready, 1);
    let job = job_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(job.state, "ready");
    assert_eq!(fake.repository_count(), 1);
}
