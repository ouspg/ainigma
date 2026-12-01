use super::*;
use crate::platform::ExternalPlatform;

/// Covers the stable-ID happy path AND the uncertain external-side-effect
/// window: crash after sending, competing claims, stale acknowledgement,
/// restart/adoption, webhook verification without a snapshot/audit request,
/// and repository creation only after a separate participant request.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn id_enrollment_recovers_an_unrecorded_send_and_requires_a_repository_request() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = fixture_platform(OFFERING_KEY);
    let provider_kind = fixture_provider_kind(OFFERING_KEY);
    let (group_id, group_handle) = fixture_group(OFFERING_KEY);
    let external_user_id = auth_id.to_string();
    fake.add_user(&external_user_id, "lifecycle-student");
    let (first_claim, second_claim) = tokio::join!(
        database::claim_invitation(
            &h.worker,
            &provider_kind,
            Some(offering_id),
            Some(profile_id)
        ),
        database::claim_invitation(
            &h.worker,
            &provider_kind,
            Some(offering_id),
            Some(profile_id)
        ),
    );
    let (first_claim, second_claim) = (first_claim.unwrap(), second_claim.unwrap());
    assert_ne!(
        first_claim.is_some(),
        second_claim.is_some(),
        "only one worker receives the delivery"
    );
    let stale_claim = first_claim.or(second_claim).unwrap();
    let provider_invitation = fake
        .invite_by_user_id(&group_handle, &external_user_id)
        .await
        .unwrap();
    // Provider committed; the process died before recording its result.
    expire_invitation(&h, offering_id, profile_id).await;
    let current_claim = database::claim_invitation(
        &h.worker,
        &provider_kind,
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .unwrap()
    .unwrap();
    assert!(current_claim.receipt > stale_claim.receipt);
    database::complete_invitation(
        &h.worker,
        &stale_claim,
        Some(&provider_invitation.id),
        None,
        None,
    )
    .await
    .unwrap();
    assert_eq!(
        access_state(&h.admin, offering_id, profile_id).await.state,
        "not_started"
    );
    expire_invitation(&h, offering_id, profile_id).await;
    invite_pending(
        &h.worker,
        &fake.restart(),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .unwrap();
    assert_eq!(
        fake.call_count(op::INVITE_BY_USER_ID),
        1,
        "recover by adoption, not another send"
    );
    assert_eq!(fake.call_count(op::INVITE_BY_EMAIL), 0);
    fake.accept_all_invitations();
    fake.fail_always(
        op::ORGANIZATION_SNAPSHOT,
        ProviderError::Transport {
            operation: "snapshot",
        },
    );
    seed_member_webhook(
        &h.admin,
        &provider_kind,
        &Uuid::new_v4().to_string(),
        &group_id,
        &external_user_id,
    )
    .await;
    let result = poll_with_webhooks(&h.worker, &fake, None, None, false)
        .await
        .unwrap();
    assert_eq!(
        (result.webhooks_acknowledged, result.webhooks_leased),
        (1, 0)
    );
    assert_eq!(fake.call_count(op::ORGANIZATION_SNAPSHOT), 0);
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("active")
    );
    let jobs: i64 = sqlx::query_scalar("select count(*) from private.offering_repository_provisioning where offering_id=$1 and profile_id=$2")
        .bind(offering_id).bind(profile_id).fetch_one(&h.admin).await.unwrap();
    assert_eq!(jobs, 0, "acceptance must not enqueue a repository");
    enqueue_repository_job(&h.admin, offering_id, profile_id)
        .await
        .unwrap();
    enqueue_repository_job(&h.admin, offering_id, profile_id)
        .await
        .unwrap();
    let result = provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .unwrap();
    assert_eq!(result.ready, 1);
    assert_eq!(fake.call_count(op::FIND_OR_CREATE_REPOSITORY), 1);
}

/// A stable-ID participant may become an organization member through another
/// route while the worker's invitation is still pending. Current membership
/// for the approved external ID is authoritative; the provider does not need
/// to prove that this particular invitation caused the membership.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn independent_id_membership_confirms_without_invitation_audit() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    request_and_approve(&h, auth_id).await;
    let external_user_id = auth_id.to_string();
    let fake = fixture_platform(OFFERING_KEY);
    let provider_kind = fixture_provider_kind(OFFERING_KEY);
    let (group_id, _group_handle) = fixture_group(OFFERING_KEY);
    fake.add_user(&external_user_id, "independently-joined-student");

    // The worker sends and records one invitation, but the student joins by
    // another route. This leaves no provider-side acceptance for that ID.
    invite_pending(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .unwrap();
    let active_member_checks_before_webhook = fake.call_count(op::ACTIVE_MEMBER);
    fake.add_member(&external_user_id, "independently-joined-student");
    sqlx::query(
        "update private.external_offering_access
         set invited_at = clock_timestamp() - interval '8 days'
         where offering_id = $1 and profile_id = $2",
    )
    .bind(offering_id)
    .bind(profile_id)
    .execute(&h.admin)
    .await
    .unwrap();

    seed_member_webhook(
        &h.admin,
        &provider_kind,
        &Uuid::new_v4().to_string(),
        &group_id,
        &external_user_id,
    )
    .await;
    let outcome = poll_with_webhooks(&h.worker, &fake, None, None, false)
        .await
        .unwrap();

    assert_eq!(
        (outcome.webhooks_acknowledged, outcome.webhooks_leased),
        (1, 0)
    );
    assert_eq!(
        fake.call_count(op::ACTIVE_MEMBER),
        active_member_checks_before_webhook + 1,
        "the webhook path revalidates current membership by stable ID"
    );
    assert_eq!(
        fake.call_count(op::ORGANIZATION_SNAPSHOT),
        0,
        "stable-ID membership confirmation does not require invitation audit correlation"
    );
    let access = access_state(&h.admin, offering_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.failure_code, None);
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("active")
    );
}

/// Existing organization membership skips invitation delivery. A staff
/// revocation defeats stale confirmations and an in-flight repository job, and
/// the participant cannot ask again; only staff restore access. No GitHub removal
/// is required.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn existing_member_revocation_and_staff_restore() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    let external_user_id = auth_id.to_string();
    let fake = fixture_platform(OFFERING_KEY);
    fake.add_member(&external_user_id, "existing-student");
    request_and_approve(&h, auth_id).await;
    invite_pending(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .unwrap();
    assert_eq!(fake.call_count(op::INVITE_BY_USER_ID), 0);
    enqueue_repository_job(&h.admin, offering_id, profile_id)
        .await
        .unwrap();
    let job = database::claim_repository_job(
        &h.worker,
        &fixture_provider_kind(OFFERING_KEY),
        Some(offering_id),
        Some(profile_id),
    )
    .await
    .unwrap()
    .unwrap();
    transition_membership(&h.admin, offering_id, profile_id, "revoked").await;
    let (group_id, group_handle) = fixture_group(OFFERING_KEY);
    database::confirm_access(
        &h.worker,
        offering_id,
        profile_id,
        &group_id,
        &group_handle,
        None,
        &external_user_id,
        "existing-student",
    )
    .await
    .unwrap();
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("revoked")
    );
    assert!(
        database::complete_repository_job(
            &h.worker,
            &job,
            "repo",
            job.repository_name.as_deref().unwrap(),
            "https://example.com/repo"
        )
        .await
        .is_err()
    );
    assert_eq!(
        request_refusal(&h, auth_id).await,
        "offering_membership_revoked"
    );
    transition_membership(&h.admin, offering_id, profile_id, "active").await;
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("active")
    );
    // The job whose completion the revocation refused is retried once its
    // lease expires, now for an active membership.
    expire_repository_lease(&h.admin, offering_id, profile_id).await;
    assert_eq!(
        provision_repositories(&h.worker, &fake, Some(offering_id), Some(profile_id))
            .await
            .unwrap()
            .ready,
        1
    );
    assert_eq!(fake.call_count(op::INVITE_BY_USER_ID), 0);
}

/// Disappeared ID invitations remain recoverable until the configured deadline,
/// then become terminal locally without requesting audit-log correlation.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn cancelled_id_invitation_expires_after_configured_days() {
    let h = harness().await;
    let (auth_id, offering_id, profile_id) = participant(&h).await;
    request_and_approve(&h, auth_id).await;
    let sender = fixture_platform(OFFERING_KEY);
    sender.add_user(&auth_id.to_string(), "expiry-student");
    invite_pending(&h.worker, &sender, Some(offering_id), Some(profile_id))
        .await
        .unwrap();
    // A fresh provider snapshot with no invitation simulates cancellation.
    let fake = fixture_platform(OFFERING_KEY);
    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .unwrap();
    assert_eq!(
        access_state(&h.admin, offering_id, profile_id).await.state,
        "invitation_pending"
    );
    sqlx::query("update private.external_offering_access set invited_at = clock_timestamp() - interval '8 days' where offering_id=$1 and profile_id=$2")
        .bind(offering_id).bind(profile_id).execute(&h.admin).await.unwrap();
    poll_once(&h.worker, &fake, Some(offering_id), Some(profile_id))
        .await
        .unwrap();
    assert_eq!(
        access_state(&h.admin, offering_id, profile_id)
            .await
            .failure_code
            .as_deref(),
        Some("invitation_expired")
    );
    assert!(
        database::access_to_reconcile(&h.worker, &fixture_provider_kind(OFFERING_KEY))
            .await
            .unwrap()
            .iter()
            .all(|a| a.profile_id != profile_id)
    );
}
