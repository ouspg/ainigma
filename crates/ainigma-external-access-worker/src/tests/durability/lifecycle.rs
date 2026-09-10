use super::*;
use crate::platform::ExternalPlatform;
use serde_json::Value;

/// Only fixture identity setup is privileged. Enrollment and approval below
/// run as authenticated users; provider work runs under the worker capability.
async fn learner(h: &Harness) -> (Uuid, Uuid, Uuid) {
    let auth_id = Uuid::new_v4();
    sqlx::query("insert into auth.users(id, email) values ($1, $2)")
        .bind(auth_id)
        .bind(format!("{auth_id}@fake.example.edu"))
        .execute(&h.admin)
        .await
        .unwrap();
    let profile_id: Uuid = sqlx::query_scalar(
        "select profile_id from private.auth_user_links where auth_user_id = $1",
    )
    .bind(auth_id)
    .fetch_one(&h.admin)
    .await
    .unwrap();
    sqlx::query("select private.upsert_verified_identifier($1, 'external_user_id', 'fake-issuer', 1, $2, clock_timestamp(), null, null)")
        .bind(profile_id).bind(auth_id.to_string()).execute(&h.admin).await.unwrap();
    let course_id = sqlx::query_scalar("select id from public.courses where offering_key = $1")
        .bind(OFFERING_KEY)
        .fetch_one(&h.admin)
        .await
        .unwrap();
    (auth_id, course_id, profile_id)
}

async fn request_and_approve(h: &Harness, auth_id: Uuid) {
    let mut tx = h.admin.begin().await.unwrap();
    sqlx::query("select set_config('request.jwt.claim.sub', $1, true)")
        .bind(auth_id.to_string())
        .execute(&mut *tx)
        .await
        .unwrap();
    sqlx::query("set local role authenticated")
        .execute(&mut *tx)
        .await
        .unwrap();
    let request: Value =
        sqlx::query_scalar("select public.request_course_access($1, 'durability test')")
            .bind(OFFERING_KEY)
            .fetch_one(&mut *tx)
            .await
            .unwrap();
    assert_eq!(request["state"], "pending");
    sqlx::query("select set_config('request.jwt.claim.sub', md5('fake-durability-owner')::uuid::text, true)")
        .execute(&mut *tx).await.unwrap();
    sqlx::query("select public.approve_course_access_requests($1, array[$2::uuid])")
        .bind(OFFERING_KEY)
        .bind(request["request_id"].as_str().unwrap())
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
}

async fn expire_invitation(h: &Harness, course_id: Uuid, profile_id: Uuid) {
    sqlx::query("update pgmq.q_course_invitations set vt = clock_timestamp() - interval '1 second' where msg_id = (select work_message_id from private.external_course_access where course_id = $1 and profile_id = $2)")
        .bind(course_id).bind(profile_id).execute(&h.admin).await.unwrap();
}

/// Covers the stable-ID happy path AND the uncertain external-side-effect
/// window: crash after sending, competing claims, stale acknowledgement,
/// restart/adoption, webhook verification without a snapshot/audit request,
/// and repository creation only after a separate learner request.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn id_enrollment_recovers_an_unrecorded_send_and_requires_a_repository_request() {
    let h = harness().await;
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let fake = FakePlatform::new();
    let user_id = auth_id.to_string();
    fake.add_user(&user_id, "lifecycle-student");
    let (a, b) = tokio::join!(
        database::claim_invitation(&h.worker, "fake", Some(course_id), Some(profile_id)),
        database::claim_invitation(&h.worker, "fake", Some(course_id), Some(profile_id)),
    );
    let (a, b) = (a.unwrap(), b.unwrap());
    assert_ne!(
        a.is_some(),
        b.is_some(),
        "only one worker receives the delivery"
    );
    let stale = a.or(b).unwrap();
    let invitation = fake
        .invite_by_user_id("fake-group", &user_id)
        .await
        .unwrap();
    // Provider committed; the process died before recording its result.
    expire_invitation(&h, course_id, profile_id).await;
    let current = database::claim_invitation(&h.worker, "fake", Some(course_id), Some(profile_id))
        .await
        .unwrap()
        .unwrap();
    assert!(current.receipt > stale.receipt);
    database::complete_invitation(&h.worker, &stale, Some(&invitation.id), None, None)
        .await
        .unwrap();
    assert_eq!(
        access_state(&h.admin, course_id, profile_id).await.state,
        "not_started"
    );
    expire_invitation(&h, course_id, profile_id).await;
    invite_pending(
        &h.worker,
        &fake.restart(),
        Some(course_id),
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
        "fake",
        &Uuid::new_v4().to_string(),
        "fake-group-1",
        &user_id,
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
        membership_status(&h.admin, course_id, profile_id)
            .await
            .as_deref(),
        Some("active")
    );
    let jobs: i64 = sqlx::query_scalar("select count(*) from private.course_repository_provisioning where course_id=$1 and profile_id=$2")
        .bind(course_id).bind(profile_id).fetch_one(&h.admin).await.unwrap();
    assert_eq!(jobs, 0, "acceptance must not enqueue a repository");
    enqueue_repository_job(&h.admin, course_id, profile_id)
        .await
        .unwrap();
    enqueue_repository_job(&h.admin, course_id, profile_id)
        .await
        .unwrap();
    let result = provision_repositories(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .unwrap();
    assert_eq!(result.ready, 1);
    assert_eq!(fake.call_count(op::FIND_OR_CREATE_REPOSITORY), 1);
}

/// A stable-ID learner may become an organization member through another
/// route while the worker's invitation is still pending. Current membership
/// for the approved external ID is authoritative; the provider does not need
/// to prove that this particular invitation caused the membership.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn independent_id_membership_confirms_without_invitation_audit() {
    let h = harness().await;
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    let user_id = auth_id.to_string();
    let fake = FakePlatform::new();
    fake.add_user(&user_id, "independently-joined-student");

    // The worker sends and records one invitation, but the student joins by
    // another route. This leaves no provider-side acceptance for that ID.
    invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .unwrap();
    let active_member_checks_before_webhook = fake.call_count(op::ACTIVE_MEMBER);
    fake.add_member(&user_id, "independently-joined-student");
    sqlx::query(
        "update private.external_course_access
         set invited_at = clock_timestamp() - interval '8 days'
         where course_id = $1 and profile_id = $2",
    )
    .bind(course_id)
    .bind(profile_id)
    .execute(&h.admin)
    .await
    .unwrap();

    seed_member_webhook(
        &h.admin,
        "fake",
        &Uuid::new_v4().to_string(),
        "fake-group-1",
        &user_id,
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
    let access = access_state(&h.admin, course_id, profile_id).await;
    assert_eq!(access.state, "active");
    assert_eq!(access.failure_code, None);
    assert_eq!(
        membership_status(&h.admin, course_id, profile_id)
            .await
            .as_deref(),
        Some("active")
    );
}

/// Existing organization membership skips invitation delivery. Local revocation
/// defeats stale confirmations and an in-flight repository job; only a NEW
/// owner-approved request restores access. No GitHub removal is required.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn existing_member_revocation_and_fresh_reapproval() {
    let h = harness().await;
    let (auth_id, course_id, profile_id) = learner(&h).await;
    let user_id = auth_id.to_string();
    let fake = FakePlatform::new();
    fake.add_member(&user_id, "existing-student");
    request_and_approve(&h, auth_id).await;
    invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .unwrap();
    assert_eq!(fake.call_count(op::INVITE_BY_USER_ID), 0);
    enqueue_repository_job(&h.admin, course_id, profile_id)
        .await
        .unwrap();
    let job = database::claim_repository_job(&h.worker, "fake", Some(course_id), Some(profile_id))
        .await
        .unwrap()
        .unwrap();
    sqlx::query("select private.transition_course_membership($1, $2, 'learner', 'revoked', (select profile_id from private.auth_user_links where auth_user_id = md5('fake-durability-owner')::uuid), 'local revocation test')")
        .bind(course_id).bind(profile_id).execute(&h.admin).await.unwrap();
    database::confirm_access(
        &h.worker,
        course_id,
        profile_id,
        "fake-group-1",
        "fake-group",
        None,
        &user_id,
        "existing-student",
    )
    .await
    .unwrap();
    assert_eq!(
        membership_status(&h.admin, course_id, profile_id)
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
    request_and_approve(&h, auth_id).await;
    invite_pending(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .unwrap();
    assert_eq!(
        membership_status(&h.admin, course_id, profile_id)
            .await
            .as_deref(),
        Some("active")
    );
    enqueue_repository_job(&h.admin, course_id, profile_id)
        .await
        .unwrap();
    assert_eq!(
        provision_repositories(&h.worker, &fake, Some(course_id), Some(profile_id))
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
    let (auth_id, course_id, profile_id) = learner(&h).await;
    request_and_approve(&h, auth_id).await;
    database::record_invitation(
        &h.worker,
        course_id,
        profile_id,
        "external_user_id",
        &auth_id.to_string(),
        "cancelled-invitation",
    )
    .await
    .unwrap();
    let fake = FakePlatform::new();
    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .unwrap();
    assert_eq!(
        access_state(&h.admin, course_id, profile_id).await.state,
        "invitation_pending"
    );
    sqlx::query("update private.external_course_access set invited_at = clock_timestamp() - interval '8 days' where course_id=$1 and profile_id=$2")
        .bind(course_id).bind(profile_id).execute(&h.admin).await.unwrap();
    poll_once(&h.worker, &fake, Some(course_id), Some(profile_id))
        .await
        .unwrap();
    assert_eq!(
        access_state(&h.admin, course_id, profile_id)
            .await
            .failure_code
            .as_deref(),
        Some("invitation_expired")
    );
    assert!(
        database::access_to_reconcile(&h.worker, "fake")
            .await
            .unwrap()
            .iter()
            .all(|a| a.profile_id != profile_id)
    );
}
