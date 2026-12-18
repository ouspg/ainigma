# Worker tests

This document describes the tests for `ainigma-external-access-worker`. It
explains how to run the tests, what the tests prove, and how to add a test.

## 1. Test groups

The crate has three test groups.

| Group              | Location                                                        | Database | Default                |
| ------------------ | --------------------------------------------------------------- | -------- | ---------------------- |
| Unit tests         | `#[cfg(test)]` modules in `src/`, including `src/tests/fake.rs` | No       | Runs with `cargo test` |
| Durability tests   | `src/tests/durability/`                                         | Yes      | Ignored; run manually  |
| SQL contract tests | `supabase/tests/`                                               | Yes      | Run manually           |

The durability tests use the real database, the real PGMQ queues, and the real
SQL functions. Only the external provider is a fake. The fake is
`src/tests/fake.rs`. The fake is test-only code and is not part of the worker
binary.

## 2. Requirements

- A local Supabase instance.
- `psql`.
- Node.js and the project dependencies for `vp exec supabase`.
- Rust and Cargo.

WARNING: The reset procedure in section 4 deletes all local development rows.
The template procedure in section 5 deletes only the disposable test
databases. Do not run either procedure against a hosted or shared database.

## 3. Run the unit tests

Run this command:

```sh
cargo test -p ainigma-external-access-worker
```

All unit tests must pass. The database tests are shown as ignored.

## 4. Run the database tests

Do these steps in this sequence.

1. Reset the local database.

   ```sh
   vp exec supabase db reset --local --yes
   ```

   This command applies the migrations, including PGMQ, and loads the seed
   data. It can restart the local Supabase containers.

2. Apply the durability fixture. Run the command from the repository root.

   ```sh
   psql \
     'postgresql://postgres:postgres@127.0.0.1:54322/postgres' \
     --set=ON_ERROR_STOP=1 \
     --file crates/ainigma-external-access-worker/src/tests/fixtures/platform.sql
   ```

   Use `psql`. Do not use the Supabase CLI. The fixture contains a `\set`
   command with a `cat` call. The Supabase CLI cannot run this command. The
   `cat` path is relative, so you must run the command from the repository
   root.

3. Run the durability tests one at a time.

   ```sh
   DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres' \
     cargo test -p ainigma-external-access-worker -- --ignored --test-threads=1
   ```

4. Optional: run the SQL contract tests.

   ```sh
   vp run supabase:test:db
   ```

Notes:

- The fixture is not idempotent. Reset the database and apply the fixture
  again before each full run. A second run fails because the first run changes
  the fixture rows. For repeated full runs, use the template database in
  section 5 instead.
- Run the durability tests one at a time. The tests share fixture rows and
  queue state.
- You can run one durability test. Add the test name or a name prefix after
  `--`, for example `tests::durability::repositories::login_lookup_failure`.
  Reset the database and apply the fixture first.
- Set `DATABASE_WORKER_URL` to a login role that is a member of
  `ainigma_external_provisioning_worker` to test the production grant
  boundary. If you do not set this variable, the tests use `DATABASE_URL` and
  run the worker operations with `SET ROLE`.
- `DATABASE_URL` supplies the fixture and assertion privileges. The `postgres`
  user has these privileges.
- The SQL contract tests run in transactions and roll back. They do not change
  application data.

## 5. Faster repeated runs with a template database

Section 4 resets the whole local database before each full run. That step is
slow, and it deletes local development data. This section describes a faster
procedure for repeated runs. The durability tests run against a disposable
copy of the fixture. The main database stays untouched.

The copy is a separate database. The main Supabase services always use the
`postgres` database. The base database has no connections, so PostgreSQL can
clone it with `createdb -T`.

### One-time setup, and after each migration or fixture change

Run these commands from the repository root.

1. Dump the migrated database. Leave out pg_cron. PostgreSQL can install
   pg_cron only in the database that `cron.database_name` names, so a copy can
   never have it.

   ```sh
   pg_dump 'postgresql://postgres:postgres@127.0.0.1:54322/postgres' \
     --exclude-schema=cron --exclude-extension=pg_cron \
     -Fc -f /tmp/ainigma-durability.dump
   ```

2. Set the connection values for the commands below. A new shell loses this
   setting.

   ```sh
   export PGHOST=127.0.0.1 PGPORT=54322 PGPASSWORD=postgres
   ```

3. Create the base database and restore the dump. Restore as
   `supabase_admin`, because the dump contains default privileges of that
   role. Do not use `--no-owner`: the ownership of `SECURITY DEFINER`
   functions must stay correct.

   ```sh
   dropdb --if-exists --force -U postgres ainigma_durability_base
   createdb -U postgres ainigma_durability_base
   pg_restore -U supabase_admin -d ainigma_durability_base /tmp/ainigma-durability.dump
   ```

4. Apply the fixture to the base database.

   ```sh
   psql -U postgres -d ainigma_durability_base --set=ON_ERROR_STOP=1 \
     --file crates/ainigma-external-access-worker/src/tests/fixtures/platform.sql
   ```

### Before each test run

Clone the base database. Then run the tests against the clone.

```sh
dropdb --if-exists --force -U postgres ainigma_durability
createdb -U postgres -T ainigma_durability_base ainigma_durability
DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/ainigma_durability' \
  cargo test -p ainigma-external-access-worker -- --ignored --test-threads=1
```

### Notes

- The clone starts from the fixture every time. A previous test run cannot
  change the next run. No reset of the main database is necessary.
- The main `postgres` database keeps all local development data.
- The SQL contract tests (`vp run supabase:test:db`) still
  use the main database and stay independent.
- The clone has no pg_cron schema. The durability tests do not use scheduled
  jobs.
- Build the dump again after each migration or fixture change. A stale dump
  does not contain the new schema or the new fixture data.
- Do not commit the dump file. It is a local, disposable artifact.
- This procedure is for the local database only.

## 6. What the tests prove

- The worker and the database agree on every recorded state change.
- Every covered provider effect is idempotent. A retry or a restart does not
  send a second invitation and does not create a second repository.
- A failure records a stable code, a state, and a retry decision.
- A job lease, a PGMQ receipt, or a webhook lease fences stale work.
- The worker cannot write a result after a revocation.
- The worker blocks a mismatched repository name before granting access.
  The database also rejects a completion with a different name.
- Rate limits pause the work without data loss.
- Webhook deliveries are deduplicated, acknowledged only after an
  authoritative pass, and blocked after the attempt limit.
- The worker operations run with the restricted role
  `ainigma_external_provisioning_worker`.

## 7. What the tests do not prove

- The GitHub HTTP adapter. The tests use the fake platform. The adapter unit
  tests cover selected JSON and error contracts, and a loopback HTTP server
  covers the cache conditional requests (`If-None-Match`, `304` reuse, page
  isolation). Other live GitHub behavior is out of scope at this time.
- The production provider cooldown and dispatch layer
  (`platform.rs::ProviderCooldown` and `providers.rs::ConfiguredPlatform`).
  The fake has its own rate-limit model.
- Live process startup, credentials and deployment. CLI parsing and the watch
  loop's recovery/backoff policy are covered by fast tests using virtual time.
- Network timing, pagination, live permissions, and a deployed SSO login.
- The SQL tests do not cover every error branch of the worker RPCs.

Section 12 lists the known gaps in more detail.

## 8. Fixture layout

The fixture `src/tests/fixtures/platform.sql` reads
`src/tests/fixtures/platform.json`. The JSON is the single source of the test
data: the SQL fixture and the Rust tests read all values from it. Do not write
fixture values in the SQL file or in a test.

The JSON has a `__defaults__` object and one object per offering. The
defaults object holds `provider_issuer`, `email_domain`, `template_owner`,
`template_name`, `owner_email`, and `owner_auth_user_id`. An offering can
override each default.

The fixture seeds these offerings:

- `fake-durability-test` — the main offering with the provider kind `fake`.
  The scenarios 1 to 23 cover invitations, reconciliation, and repository
  provisioning.
- `fake-durability-orch-1` to `fake-durability-orch-4` — one offering for each
  webhook orchestration test. Each offering has its own provider kind and
  group.
- `fake-durability-multi-1` and `fake-durability-multi-2` — two offerings for
  one student in two courses. One webhook hint can match both access rows.

### Main offering scenarios

| Number | Start state                   | Test contract                                |
| ------ | ----------------------------- | -------------------------------------------- |
| 1      | not_started, email            | Invitation idempotency across restarts       |
| 2      | not_started, email            | Manual invitation adoption                   |
| 3      | not_started, email            | Recovery after an unrecorded email send      |
| 4      | not_started, email            | Transient invitation failure                 |
| 5      | not_started, email            | Acceptance, activation, and repository       |
| 6      | not_started, external_user_id | Retryable repository failure                 |
| 7      | not_started, external_user_id | Terminal repository failure                  |
| 8      | active, external_user_id      | Job recovery after lease expiry              |
| 9      | active, external_user_id      | Rate-limit pause                             |
| 10     | active, external_user_id      | Completion idempotency                       |
| 11     | active, external_user_id      | Snapshot failure keeps access                |
| 12     | active, external_user_id      | Membership absence revocation                |
| 13     | active, external_user_id      | SSO check failure                            |
| 14     | invitation_pending, email     | SSO state recording                          |
| 15     | active, external_user_id      | Group ID mismatch                            |
| 16     | active, external_user_id      | Revocation after provider success            |
| 17     | active, external_user_id      | Stale worker after provider success          |
| 18     | active, external_user_id      | Login lookup failure after creation          |
| 19     | active, external_user_id      | Grant failure after creation                 |
| 20     | active, external_user_id      | Provider name mismatch before grant          |
| 21     | active, external_user_id      | Unsupported provider instance                |
| 22     | active, external_user_id      | Identity RPC permission failure and recovery |
| 23     | active, external_user_id      | Eligible job during the scenario 9 cooldown  |

### Add a scenario

1. Add an object to the `scenarios` array of the offering in `platform.json`.
2. Set `scenario` to the next unused number.
3. Set `target`, `method`, `state`, and the external identity fields. Set
   `external_invitation_id` when the scenario starts with a recorded
   invitation.
4. Update the scenario table in this document and the header of
   `platform.sql`.
5. Use each scenario in one test only. The fixture is one-shot, and two tests
   must not change the same row.

An offering object has these fields: `provider_kind`, `group_id`,
`group_handle`, `repository_jobs`, and `scenarios`. The optional
`provider_issuer`, `email_domain`, `template_owner`, and `template_name`
fields override the defaults.

The SQL fixture derives the track key, the release, and the offering
code from the JSON key. For example, the key `fake-durability-orch-1` becomes
the offering `fake-durability-orch-1` with the track
`fake-durability-orch-1-track`.

The tests read fixture values only through the helpers in
`durability/mod.rs`: `fixture_scenario`, `fixture_invitation_target`,
`fixture_external_identity`, `fixture_provider_login`, `fixture_group`,
`fixture_provider_kind`, `fixture_provider_kind_static`, `fixture_issuer`,
`fixture_email_domain`, `fixture_owner_auth_id`, and
`fixture_platform`.

## 9. Test isolation

Each webhook orchestration test has its own offering, provider kind, and
group. An unfiltered `poll_with_webhooks` pass in one test cannot change the
rows of another test.

The other durability tests use dedicated fixture scenarios or fresh participants.
They filter the worker calls by course and profile.

## 10. Add a test

1. Select the file that matches the contract: `lifecycle.rs`, `invitations.rs`,
   `repositories.rs`, `reconciliation.rs`, or `webhooks.rs`.
2. Add the test to that file. Use a name that describes the contract, not the
   implementation.
3. Add `#[ignore = "requires a disposable local Supabase database"]`.
4. Use the `fixture_*` helpers for every fixture value. Do not write provider
   kinds, group names, handles, or domains in the test.
5. Assert the provider effects and the database state:
   - Use `fake.call_count(...)` and `fake.repository_count()` to prove that no
     effect occurred twice.
   - Use `access_state(...)` and `job_state(...)` to prove the recorded state.
6. Use `refresh_check(...)` before you claim a repository job. A job is
   claimable only if the access record was checked in the last five minutes.
7. Use `expire_repository_lease(...)`, `expire_invitation(...)`, and
   `expire_webhook_lease(...)` to simulate a lease timeout. Do not sleep.

The test comment must state the contract in one or two sentences. State the
failure that the test simulates and the result that the worker must record.

## 11. Failure codes

The tests assert these stable codes.

Repository jobs (`private.offering_repository_provisioning.last_error`):

| Code                                         | Meaning                                   | Retry |
| -------------------------------------------- | ----------------------------------------- | ----- |
| `repository_generate_http_500`               | Provider HTTP failure                     | Yes   |
| `repository_collaborator_invitation_pending` | The grant waits for acceptance            | Yes   |
| `lookup_github_user_transport`               | Login lookup transport failure            | Yes   |
| `repository_collaborator_transport`          | Grant transport failure                   | Yes   |
| `repository_name_mismatch`                   | Provider returned a different name        | No    |
| `repository_name_collision`                  | The repository exists but is not ours     | No    |
| `offering_membership_revoked`                | Local access was revoked before recording | No¹   |
| `unsupported_external_provider`              | No adapter supports the provider instance | No    |
| `rate_limited`                               | Provider rate limit                       | Yes   |

¹ Not retried automatically. After staff restore the membership, the
participant's next repository request revives the job.

Access records (`private.external_offering_access.failure_code`):

| Code                                           | Meaning                                                            |
| ---------------------------------------------- | ------------------------------------------------------------------ |
| `invite_transport`                             | The invitation send failed. The worker retries up to 8 times.      |
| `invitation_expired`                           | The retention window passed. The record is terminal.               |
| `external_sso_required`                        | The provider requires SSO. Active access keeps its state.          |
| `external_group_id_mismatch`                   | The provider group ID differs from the database value.             |
| `external_invitation_identity_mismatch`        | The accepted invitation belongs to another account.                |
| `external_membership_not_found`                | The invitation was accepted, but the user is not an active member. |
| `external_invitation_acceptance_not_confirmed` | The provider has no pending or accepted record.                    |
| `unsupported_external_provider`                | No adapter supports the provider instance.                         |
| `external_membership_temporarily_missing`      | The absence count is below the revocation threshold.               |

Webhook deliveries (`private.external_platform_webhook_events.last_error`):

| Code                         | Meaning                                           |
| ---------------------------- | ------------------------------------------------- |
| `webhook_attempts_exhausted` | All 8 attempts are used. The delivery is blocked. |

The database functions also produce codes that the tests do not assert. The
important codes are `invitation_attempts_exhausted`,
`repository_access_or_attempts_exhausted`, and `external_identity_conflict`.
The tests currently do not reach these branches.

## 12. Known gaps

- GitHub HTTP behavior is mostly not tested. Adapter unit tests cover the JSON
  contracts and the cache conditional requests; the remaining live behavior is
  out of scope at this time.
- `ProviderCooldown` and `ConfiguredPlatform` have no tests. The fake
  implements its own rate-limit pause. A defect in the production cooldown
  logic will not fail these tests.
- Live process startup and database reconnection timing have no end-to-end
  tests. Fast tests cover CLI parsing, transient/permanent error classification,
  watch-loop recovery, backoff/reset, and failed-sweep scheduling. The removed
  manual invitation commands have been replaced by queued-email tests.
- The durability tests and the SQL contract tests do not run in CI. The CI
  workflow runs `cargo test` only, and that command skips the ignored tests.
- The SQL contract tests do not cover every error branch of the worker RPCs.
  Examples: the invalid-state checks in `record_external_offering_access_status`
  and the error branches in `record_external_offering_access_check_failure` and
  `record_external_offering_access_membership_absence`.
- The unit tests for `validate_email` do not cover the length limits, the
  control characters, and the empty local part.
- The fake models provider state. If the GitHub adapter changes, you must
  check the fake and update it.

## 13. Troubleshoot

| Symptom                                               | Cause                                                  | Action                                                                          |
| ----------------------------------------------------- | ------------------------------------------------------ | ------------------------------------------------------------------------------- |
| `DATABASE_URL is required`                            | The ignored run has no `DATABASE_URL`                  | Use the command in section 4.                                                   |
| A test fails with an unexpected state                 | The fixture was not applied, or a previous run used it | Reset the database and apply the fixture again.                                 |
| `relation "pgmq.q_course_invitations" does not exist` | The migrations are not applied                         | Reset the database.                                                             |
| `permission denied for function ...`                  | The grants are out of date                             | Reset the database. Check the role membership if you use `DATABASE_WORKER_URL`. |
| `psql` cannot read `platform.json`                    | `psql` does not run from the repository root           | Run the command from the repository root.                                       |
| A test passes alone but fails in a full run           | The fixture is one-shot, or the runs were parallel     | Reset, apply the fixture, and use `--test-threads=1`.                           |
