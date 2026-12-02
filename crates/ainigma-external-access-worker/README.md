---
title: Ainigma external access worker
description: Invitations, access reconciliation, and repository provisioning.
sidebar:
  order: 1
---

<!--# Ainigma external access worker-->

The external access worker manages provider access for approved course records.
It sends or adopts invitations, reconciles membership, and creates private
submission repositories only for explicit participant or operator requests.

Offerings using `approval_only` membership verification create local course
membership in the database and produce no GitHub access work. The worker may
still provision their requested repositories when a verified GitHub identity
is linked. Both modes require an approved access request.

The database contract is provider-neutral. GitHub is the only external
platform adapter implemented by this worker. The worker does not create
participant memberships or authenticate participants.

## GitHub webhook ingress

`supabase/functions/github-webhook` is intentionally only an authenticated
durable handoff. It validates `X-Hub-Signature-256`, deduplicates by
`X-GitHub-Delivery`, and stores the verified event payload in the provider-neutral inbox.
The Rust worker claims those hints and performs authoritative GitHub
membership verification by stored stable user ID. Periodic snapshots recover
missed webhooks and detect removals. Webhook payloads never authorize access. This split is important because an Edge Function is a short-lived HTTP
handler, while the worker owns provider rate limits, leases, retries, and
idempotent database transitions.

Deploy the function with `GITHUB_WEBHOOK_SECRET` plus the standard Supabase
`SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` secrets, then point a GitHub
webhook at `/functions/v1/github-webhook` with the required events selected.
The service-role key is server-only and is never sent to GitHub or the browser.
The shared `@supabase/supabase-js` version is declared once in the repository
root `package.json`; the Edge Function's Deno import map resolves that package
without maintaining a second version entry.
For a hosted Supabase project, the usual deployment is:

```sh
vp exec supabase secrets set GITHUB_WEBHOOK_SECRET="$GITHUB_WEBHOOK_SECRET"
vp exec supabase functions deploy github-webhook
```

## Requirements

- A PostgreSQL database with the Ainigma schema and private access RPCs.
- A GitHub App installed in the target organization with only the organization
  and repository permissions this worker needs, including repository
  Administration: write and Contents: read for template generation.
- A public GitHub repository marked as a template. Configure its owner and name
  on each course definition; the template may belong to a different
  organization than the target course organization.
- `DATABASE_URL`, `GITHUB_APP_CLIENT_ID`, `GITHUB_APP_INSTALLATION_ID`, and either
  `GITHUB_APP_PRIVATE_KEY_PATH` or `GITHUB_APP_PRIVATE_KEY`. Set
  `GITHUB_API_URL` only for a GitHub Enterprise API endpoint.
- `GITHUB_APP_ID` is accepted as a fallback issuer when the client ID is not
  available.
- A pre-issued `GITHUB_TOKEN` remains supported for local or legacy setups and
  takes precedence when present.

For deployment, connect with a dedicated `LOGIN` role that is a member of the
schema-provided `ainigma_external_provisioning_worker` role. That role can execute
the external-access, repository-provisioning, and webhook RPCs, and it reads only the
three small configuration tables needed to build an invitation (`public.offerings`,
`private.track_external_groups`, and `private.track_external_email_domains`);
it has no other direct table access. Its `public.offerings` read is RLS-restricted to
courses with a configured external platform. The login role itself should be
`NOSUPERUSER`, `NOCREATEDB`, `NOCREATEROLE`, `NOREPLICATION`, and `NOBYPASSRLS`.

Webhook deliveries are processed by the worker, not by the Edge Function: the function
only validates and stores the delivery, and the worker claims them with a lease,
reconciles the provider state, and acknowledges them only after an authoritative pass.
Failed passes leave the delivery leased for a bounded retry (eight attempts, then
`blocked`). Terminal (`processed`/`blocked`) deliveries are purged nightly by a `pg_cron`
job after a seven-day retention window (`private.purge_external_platform_webhook_events`).

## Commands

From the repository root:

```sh
export DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres'

# Preferred: authenticate as the installed GitHub App.
export GITHUB_APP_CLIENT_ID='Iv23abc123...'
export GITHUB_APP_INSTALLATION_ID='78901234'
export GITHUB_APP_PRIVATE_KEY_PATH='/run/secrets/ainigma-github-app.pem'

# Alternative for local/legacy testing:
# export GITHUB_TOKEN='...'

# Process invitations, reconcile access, and provision requested repositories once.
cargo run -p ainigma-external-access-worker -- poll

# Keep polling. The interval is clamped to at least one second.
cargo run -p ainigma-external-access-worker -- poll --watch --interval-seconds 30

```

The only command is `poll`, with optional `--watch`, `--interval-seconds`,
`--full-sweep-seconds`, `--max-list-pages` (default 50), and
`--max-cached-pages` (default 512).
Every run processes all queued work for the configured providers. Course,
profile, email and invitation method are database values, not CLI overrides.
Normal approval requires a verified external ID and never falls back to email.
Email dispatch requires an explicitly provisioned database row with
`invitation_method = 'email'` and a non-empty `invitation_target`; its trigger
enqueues a `offering_invitations` job. The worker validates the target and allowed
domains before contacting GitHub. A profile's email is never used as a fallback.
Retries adopt pending provider invitations automatically, including invitations
sent outside the worker. There is no separate manual-dispatch command.

### Polling failures and logs

Watch mode retries temporary database failures, including an unavailable
database on startup, with exponential backoff and 20% jitter: initially 4–5
seconds, capped at 48–60 seconds. A successful pass resets this backoff.
Interrupted jobs retain their leases and recover through the normal queue
claim/adoption path. Invalid configuration, credentials, permissions and schema
errors terminate the process; one-shot polling returns an error without retrying.
Provider failures keep their existing per-job retry and cooldown policies.

SQLx and PostgreSQL errors are classified centrally in `src/database.rs`.
`DatabaseErrorKind` names each recognized condition, and `DatabaseRecovery`
defines its handling policy. Rejected RPC operations are handled by repository
completion as job outcomes; they are not blindly retried by the polling loop.
Unknown database errors stop polling, with their original diagnostic cause intact.

Only an authoritative full reconciliation schedules the next sweep after
`--full-sweep-seconds` (default 300). Failed sweeps use the same capped backoff
and are retried on a subsequent poll once due. Provider cooldowns still apply.

Member, invitation and audit-log listings use ETag conditional requests. A
`304 Not Modified` response does not consume the GitHub rate limit. A listing
stops at `--max-list-pages` pages, and the process keeps at most
`--max-cached-pages` pages in memory. List requests use 100 items per page, the
GitHub maximum.

### Log fields and privacy

Logs contain offering keys, course and profile IDs, job states, failure codes
and provider error classes. They never contain email addresses, provider
logins or handles, invitation targets, webhook payloads, tokens or private
keys. A submission repository name never appears in a log line because it
contains the provider handle. Keep `RUST_LOG` at `info` in deployment: a
dependency at `trace` level can log request paths that contain a provider
login.

Both modes emit structured pass summaries with duration, invitation/repository
outcomes, reconciled records, webhook dispositions and reconciliation authority.
Active passes and recovery are logged at `info`; idle passes use `debug` with an
`info` heartbeat at least every five minutes while passes keep completing.

## GitHub App authentication

When `GITHUB_TOKEN` is absent, startup signs a short-lived JWT with the App's
private key and exchanges it for an installation token. The installation token
is kept in memory and refreshed before GitHub's one-hour expiry.

`GITHUB_APP_CLIENT_ID` is the client ID shown in the GitHub App settings. The
numeric `GITHUB_APP_ID` is accepted as a fallback. Resolve the installation ID
from the organization where the App is installed. Keep the PEM key in a secret
mount or secret manager; do not commit it.

To find the installation ID without an API call, open the organization on
GitHub, choose **Settings → Third-party Access → GitHub Apps**, and click
**Configure** next to the installed App. The final number in the browser URL is
the installation ID:

```text
https://github.com/organizations/ORG/settings/installations/12345678
```

The worker requires all App settings when `GITHUB_TOKEN` is absent: a non-empty
client ID (or numeric App ID), a positive installation ID, and a readable PEM
private key. If a non-empty `GITHUB_TOKEN` is set, the App settings are not
needed and the pre-issued-token flow takes precedence.

## Delivery and recovery

PGMQ (1.5 or newer) owns delivery and visibility for three separate queues:
`offering_invitations`, `external_webhooks`, and `offering_repositories`.
Enqueueing and domain changes commit together. Outcome writes and queue
acknowledgements also commit together. A five-minute visibility window and
receipt fencing reject stale workers; retryable invitations and repository
jobs use bounded exponential backoff (eight attempts). Terminal domain rows
retain the result after the queue message is deleted.

This is a pre-deployment, breaking queue migration. Recreate disposable
development data after migrating; old custom-queue rows are not backfilled
into PGMQ.

Delivery is **at least once**, not exactly-once external execution. Retries adopt
existing invitations and verify deterministic repository ownership/template
provenance. HTTP side effects cannot be atomic with Postgres. Repository grants
recheck local authorization and resolve the current login by stable ID, and
completion rechecks authorization. A revocation racing an already-issued HTTP
request cannot undo that remote side effect.

Existing organization members are confirmed without sending invitations.
Three consecutive complete snapshots missing an active member revoke local
course access; provider errors do not count as absence. Local revocation does
not delete GitHub membership. A participant the snapshots revoked may request
access again, and only a new approved request restores it. A revocation by
offering staff is final for the participant: their requests are refused and only
staff restore the membership. The participant's next repository request then
revives a job the revocation blocked. Repository creation is never implicitly
coupled to confirmation.

`invitation_retention_days` on the external-group configuration defaults to 7.
Unaccepted invitations become locally terminal after that deadline. This does
not cancel an invitation or remove a user on GitHub; a fresh approved request
or explicitly queued email attempt is needed to retry one after local expiry.
Email is an optional database-driven flow; only its unresolved acceptance uses
audit-log correlation.
The separate real-GitHub email fixture under `tests/` is for manual checks, not
required durability testing.

Future task/provisioning workers should get separate capability queues and
least-privilege domain RPCs. PGMQ is transport, not the source of authorization
or the record of provisioned resources. Long-running task workers will need
visibility renewal and durable resource lifecycle state; those are deliberately
not built into this course-access worker.

## Tests

See [the test guide](src/tests/README.md) for setup and the coverage boundary.
The fake is test-only and implements the provider contract; it is not a mock
GitHub HTTP server and is not shipped in the binary.
