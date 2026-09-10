//! Database durability tests for the course access workflow.
//!
//! The tests call the same workflow functions as the worker binary
//! (`invite_pending`, `invite_one_with_email`, `poll_once`,
//! `poll_with_webhooks`, `provision_repositories`, and the durable webhook
//! RPCs). A [`FakePlatform`] replaces the external provider. The tests
//! assert the durable database results: state transitions, bounded retries,
//! lease recovery after a crash, rate-limit pauses, and the idempotency of
//! each recorded transition.
//!
//! The worker functions run on a connection that executes
//! `SET ROLE ainigma_external_provisioning_worker`. Set
//! `DATABASE_WORKER_URL` to a login role that is a member of this role to
//! test the production grant boundary. If `DATABASE_WORKER_URL` is not set,
//! the tests use `DATABASE_URL`. `DATABASE_URL` also supplies the fixture
//! and assertion privileges.
//!
//! Reset the database and apply `src/tests/fixtures/platform.sql` before you
//! run the tests. Run the commands from the repository root:
//!
//! ```sh
//! npx --no-install supabase db reset --local --yes
//!
//! psql 'postgresql://postgres:postgres@127.0.0.1:54322/postgres' \
//!   --set=ON_ERROR_STOP=1 \
//!   --file crates/ainigma-external-access-worker/src/tests/fixtures/platform.sql
//!
//! DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres' \
//!   cargo test -p ainigma-external-access-worker -- --ignored --test-threads=1
//! ```
//!
//! Use `psql` to apply the fixture. The Supabase CLI cannot run the `\set`
//! command in the fixture. The fixture is not idempotent. Reset the database
//! before each full run, and run the tests one at a time. The tests are
//! ignored by default because they change a disposable database; an explicit
//! run fails when `DATABASE_URL` is absent.

use crate::{
    database,
    invitations::{InvitationMethod, invite_one_with_email, invite_pending},
    platform::{ProviderError, SemanticCode},
    reconciliation::{poll_once, poll_with_webhooks},
    repositories::provision_repositories,
    tests::fake::{FakePlatform, op},
};
use serde_json::Value;
use sqlx::postgres::PgPoolOptions;
use sqlx::{PgPool, Row};
use std::env;
use std::error::Error;
use uuid::Uuid;

/// One offering in the fixture JSON: provider metadata and scenarios.
#[derive(Clone, serde::Deserialize)]
struct FixtureOffering {
    provider_kind: String,
    #[serde(default = "fixture_default_issuer")]
    provider_issuer: String,
    group_id: String,
    group_handle: String,
    #[serde(default = "fixture_default_email_domain")]
    email_domain: String,
    scenarios: Vec<FixtureTarget>,
}

fn fixture_default_issuer() -> String {
    "fake-issuer".to_owned()
}

fn fixture_default_email_domain() -> String {
    "fake.example.edu".to_owned()
}

/// One scenario in one fixture offering.
#[derive(Clone, serde::Deserialize)]
struct FixtureTarget {
    scenario: u8,
    target: String,
    external_user_id: Option<String>,
    external_user_handle: Option<String>,
    provider_user_handle: Option<String>,
}

/// Read one offering from the fixture JSON. Panic if the offering is absent.
fn fixture_offering(offering_key: &str) -> FixtureOffering {
    let fixtures: std::collections::BTreeMap<String, FixtureOffering> =
        serde_json::from_str(include_str!("../fixtures/platform.json"))
            .expect("durability fixture JSON is valid");
    fixtures
        .get(offering_key)
        .cloned()
        .unwrap_or_else(|| panic!("missing fixture offering {offering_key}"))
}

/// Read one scenario from one offering. Panic if the scenario is absent.
fn fixture_case(offering_key: &str, scenario: u8) -> FixtureTarget {
    fixture_offering(offering_key)
        .scenarios
        .into_iter()
        .find(|row| row.scenario == scenario)
        .unwrap_or_else(|| panic!("missing fixture scenario {offering_key}:{scenario}"))
}

/// Return the invitation target for one fixture scenario.
fn fixture_target(offering_key: &str, scenario: u8) -> String {
    fixture_case(offering_key, scenario).target
}

/// Return the stable external user ID and the provider handle for one
/// scenario.
fn fixture_user(offering_key: &str, scenario: u8) -> (String, String) {
    let row = fixture_case(offering_key, scenario);
    (
        row.external_user_id.expect("fixture external user id"),
        row.provider_user_handle
            .or(row.external_user_handle)
            .expect("fixture provider handle"),
    )
}

/// Return the provider login for one scenario. Email invitations have no
/// handle in the fixture: the fake derives the account login from the email
/// local part, so this function does the same.
fn fixture_login(offering_key: &str, scenario: u8) -> String {
    let row = fixture_case(offering_key, scenario);
    row.provider_user_handle
        .or(row.external_user_handle)
        .unwrap_or_else(|| {
            row.target
                .split('@')
                .next()
                .expect("fixture target email")
                .to_owned()
        })
}

/// Return the stable group ID and the group handle of one offering.
fn fixture_group(offering_key: &str) -> (String, String) {
    let offering = fixture_offering(offering_key);
    (offering.group_id, offering.group_handle)
}

/// Return the provider kind of one offering.
fn fixture_kind(offering_key: &str) -> String {
    fixture_offering(offering_key).provider_kind
}

/// Return the provider kind of one offering as a `'static` string. The fake
/// requires a `'static` kind. The tests leak this small value one time.
fn fixture_kind_static(offering_key: &str) -> &'static str {
    Box::leak(fixture_kind(offering_key).into_boxed_str())
}

/// Return the provider issuer of one offering.
fn fixture_issuer(offering_key: &str) -> String {
    fixture_offering(offering_key).provider_issuer
}

/// Create a fake platform that matches the provider kind and the group of one
/// fixture offering.
fn fixture_platform(offering_key: &str) -> FakePlatform {
    let (group_id, group_handle) = fixture_group(offering_key);
    let fake = FakePlatform::with_kind(fixture_kind_static(offering_key));
    fake.set_group(&group_id, &group_handle);
    fake
}

const OFFERING_KEY: &str = "fake-durability-test";

// Webhook orchestration tests each get their own offering, provider kind, and
// group. An unfiltered `poll_with_webhooks` pass then observes only the rows
// of the test that seeded it. The provider metadata comes from the fixture
// JSON; only the offering key stays in the test code.
const ORCH_TRANSIENT_OFFERING_KEY: &str = "fake-durability-orch-1";
const ORCH_AUTHORITATIVE_OFFERING_KEY: &str = "fake-durability-orch-2";
const ORCH_RATE_LIMITED_OFFERING_KEY: &str = "fake-durability-orch-3";
const ORCH_HINT_FAILURE_OFFERING_KEY: &str = "fake-durability-orch-4";

// One student enrolled in two offerings of the same group: a single webhook
// membership hint matches both access rows.
const MULTI_OFFERING_KEY_A: &str = "fake-durability-multi-1";
const MULTI_OFFERING_KEY_B: &str = "fake-durability-multi-2";

/// Create a learner with a verified stable external ID and an approved
/// request, returning the auth user, course, and profile IDs. Only fixture
/// identity setup is privileged; enrollment and approval run as real roles.
async fn learner(h: &Harness) -> (Uuid, Uuid, Uuid) {
    let offering = fixture_offering(OFFERING_KEY);
    let auth_id = Uuid::new_v4();
    sqlx::query("insert into auth.users(id, email) values ($1, $2)")
        .bind(auth_id)
        .bind(format!("{auth_id}@{}", offering.email_domain))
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
    sqlx::query(
        "select private.upsert_verified_identifier($1, 'external_user_id', $2, 1, $3, clock_timestamp(), null, null)",
    )
    .bind(profile_id)
    .bind(&offering.provider_issuer)
    .bind(auth_id.to_string())
    .execute(&h.admin)
    .await
    .unwrap();
    let course_id = sqlx::query_scalar("select id from public.courses where offering_key = $1")
        .bind(OFFERING_KEY)
        .fetch_one(&h.admin)
        .await
        .unwrap();
    (auth_id, course_id, profile_id)
}

/// Approve the learner's request through the real public RPCs.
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

/// Revoke a localized course membership through the real transition RPC.
async fn revoke_membership(database: &PgPool, course_id: Uuid, profile_id: Uuid) {
    sqlx::query(
        "select private.transition_course_membership($1, $2, 'learner', 'revoked', (select profile_id from private.auth_user_links where auth_user_id = md5('fake-durability-owner')::uuid), 'durability test revocation')",
    )
    .bind(course_id)
    .bind(profile_id)
    .execute(database)
    .await
    .expect("membership revocation");
}

/// Simulate a crashed worker's invitation lease expiring.
async fn expire_invitation(h: &Harness, course_id: Uuid, profile_id: Uuid) {
    sqlx::query("update pgmq.q_course_invitations set vt = clock_timestamp() - interval '1 second' where msg_id = (select work_message_id from private.external_course_access where course_id = $1 and profile_id = $2)")
        .bind(course_id).bind(profile_id).execute(&h.admin).await.unwrap();
}

/// Seconds until the invitation message becomes claimable again, or `None`
/// when the delivery was acknowledged and removed.
async fn invitation_backoff_seconds(
    database: &PgPool,
    course_id: Uuid,
    profile_id: Uuid,
) -> Option<i64> {
    sqlx::query_scalar(
        "select extract(epoch from (message.vt - clock_timestamp()))::bigint
         from pgmq.q_course_invitations as message
         where message.msg_id = (
           select work_message_id from private.external_course_access
           where course_id = $1 and profile_id = $2)",
    )
    .bind(course_id)
    .bind(profile_id)
    .fetch_optional(database)
    .await
    .expect("invitation backoff lookup")
}

/// Request a repository for the fixture learner through the real public RPC.
/// The worker role cannot request a repository for a learner.
async fn enqueue_repository_job(
    database: &PgPool,
    course_id: Uuid,
    profile_id: Uuid,
) -> Result<bool, Box<dyn Error>> {
    // Authenticate as the fixture learner through the real public RPC. The
    // worker role deliberately cannot request repositories on a learner's behalf.
    let mut tx = database.begin().await?;
    sqlx::query("select set_config('request.jwt.claim.sub', auth_user_id::text, true) from private.auth_user_links where profile_id = $1")
        .bind(profile_id).execute(&mut *tx).await?;
    let offering: String =
        sqlx::query_scalar("select offering_key from public.courses where id = $1")
            .bind(course_id)
            .fetch_one(&mut *tx)
            .await?;
    sqlx::query("set local role authenticated")
        .execute(&mut *tx)
        .await?;
    sqlx::query("select public.request_my_course_repository($1)")
        .bind(offering)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(true)
}

/// The test scaffolding and the worker connection.
struct Harness {
    /// Test scaffolding: fixture rows, lease-expiry simulation,
    /// assertions.
    admin: PgPool,
    /// The worker operations. Usually this is the restricted provisioning role.
    worker: PgPool,
}

/// Connect the admin pool and the worker pool. Read `DATABASE_URL` and the
/// optional `DATABASE_WORKER_URL`.
async fn harness() -> Harness {
    let url = env::var("DATABASE_URL").expect(
        "DATABASE_URL is required; start Supabase and run the ignored durability tests explicitly",
    );
    let admin = PgPoolOptions::new()
        .max_connections(5)
        .connect(&url)
        .await
        .expect("DATABASE_URL must point to a reachable Supabase database");
    let worker_url = env::var("DATABASE_WORKER_URL").unwrap_or(url);
    let worker = PgPoolOptions::new()
        .max_connections(5)
        .after_connect(|connection, _| {
            Box::pin(async move {
                sqlx::query("set role ainigma_external_provisioning_worker")
                    .execute(connection)
                    .await?;
                Ok(())
            })
        })
        .connect(&worker_url)
        .await
        .expect("DATABASE_WORKER_URL must point to a reachable Supabase database");
    Harness { admin, worker }
}

/// Resolve the fixture identity without querying the database for test data.
async fn profile(database: &PgPool, offering_key: &str, scenario: u8) -> (Uuid, Uuid) {
    let target = fixture_target(offering_key, scenario);
    let row = sqlx::query(
        "select access.course_id, access.profile_id
         from private.external_course_access as access
         join public.courses as course on course.id = access.course_id
         where course.offering_key = $1
           and access.invitation_target = $2",
    )
    .bind(offering_key)
    .bind(target)
    .fetch_one(database)
    .await
    .expect("the fixture profile is present");
    let course_id = row.try_get::<Uuid, _>("course_id").expect("course id");
    let profile_id = row.try_get::<Uuid, _>("profile_id").expect("profile id");
    (course_id, profile_id)
}

/// Read the provider target from the canonical raw fixture.
fn invitation_target(offering_key: &str, scenario: u8) -> String {
    fixture_target(offering_key, scenario)
}

/// The access record fields that the tests assert.
struct AccessState {
    state: String,
    failure_code: Option<String>,
    external_invitation_id: Option<String>,
    consecutive_membership_absences: i32,
}

/// Read the access record fields that the tests assert.
async fn access_state(database: &PgPool, course_id: Uuid, profile_id: Uuid) -> AccessState {
    let row = sqlx::query(
        "select state::text as state, failure_code, external_invitation_id,
                consecutive_membership_absences
         from private.external_course_access
         where course_id = $1 and profile_id = $2",
    )
    .bind(course_id)
    .bind(profile_id)
    .fetch_one(database)
    .await
    .expect("the access record is present");
    AccessState {
        state: row.try_get("state").expect("state"),
        failure_code: row.try_get("failure_code").expect("failure code"),
        external_invitation_id: row
            .try_get("external_invitation_id")
            .expect("invitation id"),
        consecutive_membership_absences: row
            .try_get("consecutive_membership_absences")
            .expect("absence count"),
    }
}

/// The repository job fields that the tests assert.
struct JobState {
    state: String,
    last_error: Option<String>,
    attempt_count: i32,
    /// Seconds from now until the job is claimable again (negative: past).
    next_attempt_in: Option<i64>,
    external_repository_id: Option<String>,
}

/// Read the repository job fields that the tests assert.
async fn job_state(database: &PgPool, course_id: Uuid, profile_id: Uuid) -> JobState {
    let row = sqlx::query(
        "select state, last_error, attempt_count,
                extract(epoch from ((select vt from pgmq.q_course_repositories where msg_id = work_message_id) - clock_timestamp()))::bigint as next_attempt_in,
                external_repository_id
         from private.course_repository_provisioning
         where course_id = $1 and profile_id = $2",
    )
    .bind(course_id)
    .bind(profile_id)
    .fetch_one(database)
    .await
    .expect("the repository job is present");
    JobState {
        state: row.try_get("state").expect("state"),
        last_error: row.try_get("last_error").expect("last error"),
        attempt_count: row.try_get("attempt_count").expect("attempt count"),
        next_attempt_in: row.try_get("next_attempt_in").expect("next attempt"),
        external_repository_id: row
            .try_get("external_repository_id")
            .expect("repository id"),
    }
}

/// Read the local course membership status. Return `None` if no membership
/// exists.
async fn membership_status(database: &PgPool, course_id: Uuid, profile_id: Uuid) -> Option<String> {
    sqlx::query(
        "select status::text as status
         from public.course_memberships
         where course_id = $1 and profile_id = $2",
    )
    .bind(course_id)
    .bind(profile_id)
    .fetch_optional(database)
    .await
    .expect("membership lookup")
    .and_then(|row| row.try_get::<String, _>("status").ok())
}

/// Repository jobs are only claimable while the access record was checked
/// within the last five minutes; the fixture timestamp may be stale when
/// the suite runs long after the fixture was applied.
async fn refresh_check(database: &PgPool, course_id: Uuid, profile_id: Uuid) {
    sqlx::query(
        "update private.external_course_access
         set last_checked_at = clock_timestamp()
         where course_id = $1 and profile_id = $2",
    )
    .bind(course_id)
    .bind(profile_id)
    .execute(database)
    .await
    .expect("check timestamp refresh");
}

/// Simulate a crashed worker's lease expiring (the lease is five minutes;
/// the test does not sleep).
async fn expire_repository_lease(database: &PgPool, course_id: Uuid, profile_id: Uuid) {
    sqlx::query(
        "update pgmq.q_course_repositories set vt = clock_timestamp() - interval '1 minute'
         where msg_id = (select work_message_id from private.course_repository_provisioning where course_id = $1 and profile_id = $2)",
    )
    .bind(course_id)
    .bind(profile_id)
    .execute(database)
    .await
    .expect("lease expiry");
}

/// Build the repository name that the worker must generate for this offering
/// and login.
fn repository_name(login: &str) -> String {
    format!("submissions-{OFFERING_KEY}-{login}")
}

/// Insert a webhook delivery that has no membership hint.
async fn seed_webhook(database: &PgPool, provider_kind: &str, delivery_id: &str) {
    sqlx::query(
        "select public.receive_external_platform_webhook($1::private.external_provider_kind, $2::private.external_webhook_delivery_id, 'member_invitation', null, '{}'::jsonb)",
    )
    .bind(provider_kind)
    .bind(delivery_id)
    .execute(database)
    .await
    .expect("webhook seed");
}

/// Insert an organization `member_added` delivery for one stable identity.
/// The webhook hint phase can match this event.
async fn seed_member_webhook(
    database: &PgPool,
    provider_kind: &str,
    delivery_id: &str,
    group_id: &str,
    user_id: &str,
) {
    sqlx::query(
        "select public.receive_external_platform_webhook($1::private.external_provider_kind, $2::private.external_webhook_delivery_id, 'organization', 'member_added',
           jsonb_build_object(
             'organization', jsonb_build_object('id', $3),
             'membership', jsonb_build_object('user', jsonb_build_object('id', $4))
           ))",
    )
    .bind(provider_kind)
    .bind(delivery_id)
    .bind(group_id)
    .bind(user_id)
    .execute(database)
    .await
    .expect("member webhook seed");
}

/// Read the webhook state and the last error.
async fn webhook_state(
    database: &PgPool,
    provider_kind: &str,
    delivery_id: &str,
) -> (String, Option<String>) {
    let row = sqlx::query(
        "select state::text as state, last_error
         from private.external_platform_webhook_events
         where provider_kind = $1 and delivery_id = $2",
    )
    .bind(provider_kind)
    .bind(delivery_id)
    .fetch_one(database)
    .await
    .expect("the webhook delivery is present");
    (
        row.try_get("state").expect("state"),
        row.try_get("last_error").expect("last error"),
    )
}

/// Simulate a crashed worker's webhook lease expiring.
async fn expire_webhook_lease(database: &PgPool, provider_kind: &str, delivery_id: &str) {
    sqlx::query(
        "update pgmq.q_external_webhooks set vt = clock_timestamp() - interval '1 minute'
         where msg_id = (select work_message_id from private.external_platform_webhook_events where provider_kind = $1 and delivery_id = $2)",
    )
    .bind(provider_kind)
    .bind(delivery_id)
    .execute(database)
    .await
    .expect("webhook lease expiry");
}

mod invitations;
mod lifecycle;
mod reconciliation;
mod repositories;
mod webhooks;
