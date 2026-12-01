use super::*;

// --- Webhook orchestration (claim -> reconciliation -> complete) ---
//
// Each test runs unfiltered passes against its own dedicated offering and
// provider kind, so the claimed deliveries and reconciled records are
// isolated and no test mutates another test's scenarios.

/// A transient snapshot failure makes the pass non-authoritative: the
/// claimed delivery stays leased, and after the lease expires a recovered
/// pass re-claims and completes it.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn webhook_delivery_stays_leased_after_transient_snapshot_failure() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, ORCH_TRANSIENT_OFFERING_KEY, 1).await;
    let (external_user_id, user_handle) = fixture_external_identity(ORCH_TRANSIENT_OFFERING_KEY, 1);
    let provider_kind = fixture_provider_kind(ORCH_TRANSIENT_OFFERING_KEY);
    refresh_check(&h.admin, offering_id, profile_id).await;
    seed_webhook(&h.admin, &provider_kind, "orch-delivery-1").await;

    let fake = fixture_platform(ORCH_TRANSIENT_OFFERING_KEY);
    fake.add_member(&external_user_id, &user_handle);
    fake.fail_next(
        op::ORGANIZATION_SNAPSHOT,
        ProviderError::Http {
            operation: "organization_snapshot",
            status: 500,
        },
    );

    // The pass is not authoritative: the delivery must remain leased.
    let outcome = poll_with_webhooks(&h.worker, &fake, None, None, false)
        .await
        .expect("pass");
    assert!(!outcome.authoritative);
    assert_eq!(outcome.webhooks_leased, 1);
    assert_eq!(outcome.webhooks_acknowledged, 0);
    let (state, _) = webhook_state(&h.admin, &provider_kind, "orch-delivery-1").await;
    assert_eq!(
        state, "processing",
        "the delivery stays leased after a transient failure"
    );

    // The lease expires; the provider has recovered: the retry re-claims
    // and completes the delivery.
    expire_webhook_lease(&h.admin, &provider_kind, "orch-delivery-1").await;
    let outcome = poll_with_webhooks(&h.worker, &fake.restart(), None, None, false)
        .await
        .expect("retry pass");
    assert!(outcome.authoritative);
    assert_eq!(outcome.webhooks_acknowledged, 1);
    let (state, _) = webhook_state(&h.admin, &provider_kind, "orch-delivery-1").await;
    assert_eq!(state, "processed");
}

/// An authoritative pass acknowledges the claimed delivery.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn webhook_delivery_is_completed_after_authoritative_pass() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, ORCH_AUTHORITATIVE_OFFERING_KEY, 1).await;
    let (external_user_id, user_handle) =
        fixture_external_identity(ORCH_AUTHORITATIVE_OFFERING_KEY, 1);
    let provider_kind = fixture_provider_kind(ORCH_AUTHORITATIVE_OFFERING_KEY);
    let (group_id, _) = fixture_group(ORCH_AUTHORITATIVE_OFFERING_KEY);
    refresh_check(&h.admin, offering_id, profile_id).await;
    seed_member_webhook(
        &h.admin,
        &provider_kind,
        "orch-delivery-2",
        &group_id,
        &external_user_id,
    )
    .await;

    let fake = fixture_platform(ORCH_AUTHORITATIVE_OFFERING_KEY);
    fake.add_member(&external_user_id, &user_handle);

    let outcome = poll_with_webhooks(&h.worker, &fake, None, None, false)
        .await
        .expect("pass");
    assert!(outcome.authoritative);
    assert_eq!(outcome.webhooks_acknowledged, 1);
    assert_eq!(outcome.webhooks_leased, 0);
    assert_eq!(fake.call_count(op::ACTIVE_MEMBER), 1);
    assert_eq!(
        fake.call_count(op::ORGANIZATION_SNAPSHOT),
        0,
        "a stable-ID webhook does not need the full snapshot or audit log"
    );
    let (state, _) = webhook_state(&h.admin, &provider_kind, "orch-delivery-2").await;
    assert_eq!(state, "processed");
    assert_eq!(
        access_state(&h.admin, offering_id, profile_id).await.state,
        "active",
        "the stable-ID membership check confirms pending access"
    );
    assert_eq!(
        membership_status(&h.admin, offering_id, profile_id)
            .await
            .as_deref(),
        Some("active")
    );
    let repository_jobs: i64 = sqlx::query_scalar(
        "select count(*) from private.offering_repository_provisioning
         where offering_id = $1 and profile_id = $2",
    )
    .bind(offering_id)
    .bind(profile_id)
    .fetch_one(&h.admin)
    .await
    .expect("repository job count");
    assert_eq!(
        repository_jobs, 0,
        "membership confirmation does not enqueue a repository job"
    );

    // With no new hint, the normal interval remains cheap; the periodic
    // recovery sweep is the only path that runs a full snapshot.
    fake.fail_always(
        op::ORGANIZATION_SNAPSHOT,
        ProviderError::Http {
            operation: "organization_snapshot",
            status: 500,
        },
    );
    let outcome = poll_with_webhooks(&h.worker, &fake, None, None, false)
        .await
        .expect("quiet pass");
    assert!(outcome.authoritative);
    assert_eq!(outcome.reconciled, 0);
    assert_eq!(fake.call_count(op::ORGANIZATION_SNAPSHOT), 0);
}

/// A rate-limited pass is not authoritative: the claimed delivery stays
/// leased for a later retry.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn webhook_delivery_stays_leased_while_rate_limited() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, ORCH_RATE_LIMITED_OFFERING_KEY, 1).await;
    let (external_user_id, user_handle) =
        fixture_external_identity(ORCH_RATE_LIMITED_OFFERING_KEY, 1);
    let provider_kind = fixture_provider_kind(ORCH_RATE_LIMITED_OFFERING_KEY);
    refresh_check(&h.admin, offering_id, profile_id).await;
    seed_webhook(&h.admin, &provider_kind, "orch-delivery-3").await;

    let fake = fixture_platform(ORCH_RATE_LIMITED_OFFERING_KEY);
    fake.add_member(&external_user_id, &user_handle);
    fake.fail_next(op::ORGANIZATION_SNAPSHOT, ProviderError::rate_limited(None));

    let outcome = poll_with_webhooks(&h.worker, &fake, None, None, false)
        .await
        .expect("pass");
    assert!(!outcome.authoritative);
    assert!(
        fake.is_rate_limited(),
        "the platform is paused until the deadline"
    );
    assert_eq!(outcome.webhooks_leased, 1);
    assert_eq!(outcome.webhooks_acknowledged, 0);
    let (state, _) = webhook_state(&h.admin, &provider_kind, "orch-delivery-3").await;
    assert_eq!(
        state, "processing",
        "the delivery stays leased while the platform is paused"
    );
}

/// A failed targeted membership check must not be lost: the delivery stays
/// leased, the full reconciliation sweep confirms the member, and the
/// delivery is acknowledged by that authoritative pass.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn failed_membership_hint_falls_back_to_full_reconciliation() {
    let h = harness().await;
    let (offering_id, profile_id) = profile(&h.admin, ORCH_HINT_FAILURE_OFFERING_KEY, 1).await;
    let (external_user_id, user_handle) =
        fixture_external_identity(ORCH_HINT_FAILURE_OFFERING_KEY, 1);
    let provider_kind = fixture_provider_kind(ORCH_HINT_FAILURE_OFFERING_KEY);
    let (group_id, _) = fixture_group(ORCH_HINT_FAILURE_OFFERING_KEY);
    refresh_check(&h.admin, offering_id, profile_id).await;
    seed_member_webhook(
        &h.admin,
        &provider_kind,
        "orch-delivery-4",
        &group_id,
        &external_user_id,
    )
    .await;

    let fake = fixture_platform(ORCH_HINT_FAILURE_OFFERING_KEY);
    fake.add_member(&external_user_id, &user_handle);
    fake.fail_next(
        op::ACTIVE_MEMBER,
        ProviderError::Transport {
            operation: "lookup_github_membership",
        },
    );

    let outcome = poll_with_webhooks(&h.worker, &fake, None, None, false)
        .await
        .expect("pass");
    assert!(outcome.authoritative);
    assert_eq!(outcome.reconciled, 1);
    assert_eq!(
        (outcome.webhooks_acknowledged, outcome.webhooks_leased),
        (1, 0)
    );
    assert_eq!(
        fake.call_count(op::ACTIVE_MEMBER),
        1,
        "the targeted check is attempted once"
    );
    assert_eq!(
        fake.call_count(op::ORGANIZATION_SNAPSHOT),
        1,
        "the failed hint falls back to one full snapshot"
    );
    let (state, _) = webhook_state(&h.admin, &provider_kind, "orch-delivery-4").await;
    assert_eq!(state, "processed");
    assert_eq!(
        access_state(&h.admin, offering_id, profile_id).await.state,
        "active"
    );
}

/// A webhook hint stores stable IDs only, so one member_added delivery can
/// match and confirm every offering access of that identity under the group.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn member_hint_confirms_multiple_offering_accesses() {
    let h = harness().await;
    let (first_offering_id, first_profile_id) =
        profile(&h.admin, MULTI_OFFERING_KEY_FIRST, 1).await;
    let (second_offering_id, second_profile_id) =
        profile(&h.admin, MULTI_OFFERING_KEY_SECOND, 1).await;
    assert_eq!(
        first_profile_id, second_profile_id,
        "the multi offering fixture is one student in two offerings"
    );
    let (external_user_id, user_handle) = fixture_external_identity(MULTI_OFFERING_KEY_FIRST, 1);
    let provider_kind = fixture_provider_kind(MULTI_OFFERING_KEY_FIRST);
    let (group_id, _) = fixture_group(MULTI_OFFERING_KEY_FIRST);
    refresh_check(&h.admin, first_offering_id, first_profile_id).await;
    refresh_check(&h.admin, second_offering_id, second_profile_id).await;
    seed_member_webhook(
        &h.admin,
        &provider_kind,
        "multi-delivery-1",
        &group_id,
        &external_user_id,
    )
    .await;

    let fake = fixture_platform(MULTI_OFFERING_KEY_FIRST);
    fake.add_member(&external_user_id, &user_handle);

    let outcome = poll_with_webhooks(&h.worker, &fake, None, None, false)
        .await
        .expect("pass");
    assert_eq!(
        outcome.reconciled, 2,
        "both offering accesses are confirmed"
    );
    assert_eq!(
        (outcome.webhooks_acknowledged, outcome.webhooks_leased),
        (1, 0)
    );
    assert_eq!(
        fake.call_count(op::ACTIVE_MEMBER),
        1,
        "one fresh membership check serves both confirmations"
    );
    assert_eq!(
        fake.call_count(op::ORGANIZATION_SNAPSHOT),
        0,
        "a stable-ID hint needs no snapshot"
    );
    for (offering_id, profile_id) in [
        (first_offering_id, first_profile_id),
        (second_offering_id, second_profile_id),
    ] {
        assert_eq!(
            access_state(&h.admin, offering_id, profile_id).await.state,
            "active"
        );
        assert_eq!(
            membership_status(&h.admin, offering_id, profile_id)
                .await
                .as_deref(),
            Some("active")
        );
    }
}

// --- Durable webhook inbox ---

/// A claimed webhook delivery is lease-bound: it is not re-claimable, a
/// stale lease token cannot acknowledge it, and completion is idempotent.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn webhook_delivery_is_lease_bound_and_completion_is_idempotent() {
    let h = harness().await;
    seed_webhook(&h.admin, "fake-webhook-a", "fake-delivery-1").await;

    // Claim: the delivery is leased.
    let event = database::claim_webhook_event(&h.worker, "fake-webhook-a")
        .await
        .expect("claim")
        .expect("the delivery is claimable");
    assert_eq!(event.attempt_count, 1);

    // A leased delivery is not re-claimable.
    assert!(
        database::claim_webhook_event(&h.worker, "fake-webhook-a")
            .await
            .expect("claim")
            .is_none()
    );

    // A stale lease token cannot acknowledge the delivery.
    let mut stale_event = event.clone();
    stale_event.lease_token = Uuid::new_v4();
    database::complete_webhook_event(&h.worker, &stale_event)
        .await
        .expect("a stale completion is a no-op");
    let (state, _) = webhook_state(&h.admin, "fake-webhook-a", "fake-delivery-1").await;
    assert_eq!(
        state, "processing",
        "the stale token did not acknowledge it"
    );

    // The real lease token acknowledges it; a duplicate is a no-op.
    database::complete_webhook_event(&h.worker, &event)
        .await
        .expect("completion");
    database::complete_webhook_event(&h.worker, &event)
        .await
        .expect("a duplicate completion is a no-op");
    let (state, _) = webhook_state(&h.admin, "fake-webhook-a", "fake-delivery-1").await;
    assert_eq!(state, "processed");
}

/// A crashed worker leaves a webhook lease that can be reclaimed; after
/// eight failed attempts the delivery is blocked instead of retried
/// forever.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn webhook_delivery_is_reclaimed_after_lease_expiry_and_blocked_after_exhaustion() {
    let h = harness().await;
    seed_webhook(&h.admin, "fake-webhook-b", "fake-delivery-2").await;

    // Eight crashed workers: each claim is followed by a lease expiry
    // without a completion.
    for attempt in 1..=8 {
        let event = database::claim_webhook_event(&h.worker, "fake-webhook-b")
            .await
            .expect("claim")
            .unwrap_or_else(|| panic!("the delivery is claimable on attempt {attempt}"));
        assert_eq!(event.attempt_count, attempt);
        expire_webhook_lease(&h.admin, "fake-webhook-b", "fake-delivery-2").await;
    }

    // After the attempts are exhausted, the delivery is blocked, not
    // re-claimed.
    assert!(
        database::claim_webhook_event(&h.worker, "fake-webhook-b")
            .await
            .expect("claim")
            .is_none()
    );
    let (state, last_error) = webhook_state(&h.admin, "fake-webhook-b", "fake-delivery-2").await;
    assert_eq!(state, "blocked");
    assert_eq!(last_error.as_deref(), Some("webhook_attempts_exhausted"));
}

// --- Webhook ingress and retention ---

/// The Edge Function's ingress boundary: a duplicate delivery (same
/// provider kind and delivery ID) is deduplicated, not stored twice.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn duplicate_inbound_webhook_deliveries_are_deduplicated() {
    let h = harness().await;
    let receive = "select public.receive_external_platform_webhook(\n                     'fake-ingress'::private.external_provider_kind,\n                     'ingress-delivery-1'::private.external_webhook_delivery_id,\n                     'member_invitation'::private.external_webhook_event_name,\n                     null,\n                     '{}'::jsonb)";

    let first: bool = sqlx::query_scalar(receive)
        .fetch_one(&h.admin)
        .await
        .expect("ingress RPC");
    assert!(first, "the first delivery is stored");

    let duplicate: bool = sqlx::query_scalar(receive)
        .fetch_one(&h.admin)
        .await
        .expect("ingress RPC");
    assert!(!duplicate, "a duplicate delivery is deduplicated");
    let count: i64 = sqlx::query_scalar(
        "select count(*)
         from private.external_platform_webhook_events
         where provider_kind = 'fake-ingress' and delivery_id = 'ingress-delivery-1'",
    )
    .fetch_one(&h.admin)
    .await
    .expect("row count");
    assert_eq!(count, 1, "exactly one row is stored");
}

/// Terminal webhook events are purged after the retention window; recent
/// and active events are kept.
#[tokio::test]
#[ignore = "requires a disposable local Supabase database"]
async fn terminal_webhook_events_are_purged_after_retention() {
    let h = harness().await;
    sqlx::query(
        "insert into private.external_platform_webhook_events
             (provider_kind, delivery_id, event_name, payload, state,
              processed_at, last_error, updated_at)
         values
           ('fake-retention', 'old-processed', 'member_invitation', '{}'::jsonb, 'processed',
            clock_timestamp() - interval '30 days', null,
            clock_timestamp() - interval '30 days'),
           ('fake-retention', 'old-blocked', 'member_invitation', '{}'::jsonb, 'blocked',
            null, 'webhook_attempts_exhausted',
            clock_timestamp() - interval '30 days'),
           ('fake-retention', 'recent-processed', 'member_invitation', '{}'::jsonb, 'processed',
            clock_timestamp() - interval '1 day', null,
            clock_timestamp() - interval '1 day'),
           ('fake-retention', 'active-queued', 'member_invitation', '{}'::jsonb, 'queued',
            null, null,
            clock_timestamp() - interval '30 days')
         on conflict (provider_kind, delivery_id) do nothing",
    )
    .execute(&h.admin)
    .await
    .expect("retention seed");

    let purged: i32 = sqlx::query_scalar("select private.purge_external_platform_webhook_events()")
        .fetch_one(&h.admin)
        .await
        .expect("purge");
    assert_eq!(purged, 2, "the two stale terminal events are purged");

    let remaining: Vec<String> = sqlx::query_scalar(
        "select delivery_id
         from private.external_platform_webhook_events
         where provider_kind = 'fake-retention'
         order by delivery_id",
    )
    .fetch_all(&h.admin)
    .await
    .expect("remaining rows");
    assert_eq!(
        remaining,
        vec!["active-queued".to_owned(), "recent-processed".to_owned()],
        "recent and active events are kept"
    );
}
