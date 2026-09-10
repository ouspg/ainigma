//! Database durability tests for the course access workflow and fake external
//! platform.
//!
//! These tests exercise the same workflow functions the binary calls
//! (`invite_pending`, `invite_one_with_email`, `poll_once`,
//! `poll_with_webhooks`, `provision_repositories`, and the durable
//! webhook RPCs) with a [`FakePlatform`] and assert the durable database
//! outcomes: state transitions, bounded retries, lease recovery after
//! crashes, rate-limit pauses, and idempotency of every recorded
//! transition.
//!
//! The workflow functions run on the worker connection. Set
//! `DATABASE_WORKER_URL` to a login role that is a member of the restricted
//! `ainigma_external_provisioning_worker` role to verify the production grant
//! boundary; `DATABASE_URL` is used for fixture rows and assertions.
//!
//! They require a database with the Ainigma schema and the
//! `src/tests/fixtures/platform.sql` fixture applied:
//!
//! ```sh
//! npx --no-install supabase db query --local \
//!   --file crates/ainigma-external-access-worker/src/tests/fixtures/platform.sql
//! DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres' \
//!   cargo test -p ainigma-external-access-worker -- --ignored --test-threads=1
//! ```
//!
//! These tests are ignored by default because they mutate a disposable
//! database; an explicit invocation fails when `DATABASE_URL` is absent.

use crate::{
    database,
    invitations::{InvitationMethod, invite_one_with_email, invite_pending},
    platform::{ProviderError, SemanticCode},
    reconciliation::{poll_once, poll_with_webhooks},
    repositories::provision_repositories,
    tests::fake::{FakePlatform, op},
};
use sqlx::postgres::PgPoolOptions;
use sqlx::{PgPool, Row};
use std::env;
use std::error::Error;
use uuid::Uuid;

const OFFERING_KEY: &str = "fake-durability-test";
const ORCH_OFFERING_KEY: &str = "fake-durability-orch";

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

struct Harness {
    /// Test scaffolding: fixture rows, lease-expiry simulation,
    /// assertions.
    admin: PgPool,
    /// The worker operations. Usually this is the restricted provisioning role.
    worker: PgPool,
}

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

/// The (course_id, profile_id) of a fixture scenario, looked up by its
/// student email.
async fn profile(database: &PgPool, offering_key: &str, student: &str) -> (Uuid, Uuid) {
    let row = sqlx::query(
        "select access.course_id, access.profile_id
         from private.external_course_access as access
         join public.courses as course on course.id = access.course_id
         where course.offering_key = $1
           and access.invitation_target = $2",
    )
    .bind(offering_key)
    .bind(student)
    .fetch_one(database)
    .await
    .expect("the fixture profile is present");
    let course_id = row.try_get::<Uuid, _>("course_id").expect("course id");
    let profile_id = row.try_get::<Uuid, _>("profile_id").expect("profile id");
    (course_id, profile_id)
}

struct AccessState {
    state: String,
    failure_code: Option<String>,
    external_invitation_id: Option<String>,
    consecutive_membership_absences: i32,
}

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

struct JobState {
    state: String,
    last_error: Option<String>,
    attempt_count: i32,
    /// Seconds from now until the job is claimable again (negative: past).
    next_attempt_in: Option<i64>,
    external_repository_id: Option<String>,
}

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

fn repository_name(login: &str) -> String {
    format!("submissions-{OFFERING_KEY}-{login}")
}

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
