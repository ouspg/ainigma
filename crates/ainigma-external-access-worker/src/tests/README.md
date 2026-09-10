# Worker tests

Run fast unit tests with:

```sh
cargo test -p ainigma-external-access-worker
```

Database tests use the normal local Supabase `postgres` database after a full
local reset. This is the original development workflow and is intentionally
destructive to local development data.

```sh
npx --no-install supabase db reset --local --yes

npx --no-install supabase db query --local \
  --file crates/ainigma-external-access-worker/src/tests/fixtures/platform.sql

DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres' \
  cargo test -p ainigma-external-access-worker -- --ignored --test-threads=1

npx --no-install supabase test db --local
```

`supabase db reset --local --yes` reapplies the repository migrations, including
PGMQ, and may restart local Supabase containers. It also removes all local
development rows in `postgres`. Do not use this workflow against a hosted or
shared database.

For non-destructive testing, use a separately initialized database or a safe
template clone instead; those are different workflows and are not covered by
the commands above.

`DATABASE_URL` supplies fixture/assertion privileges. Worker operations always
`SET ROLE ainigma_external_provisioning_worker`, including when
`DATABASE_WORKER_URL` is omitted. Authenticated test sessions are confined to
the test module; there is no production authentication bypass or public test
library.

Tests are grouped by contract:

- `durability/lifecycle.rs`: request/approval, ID invitations, existing
  members, concurrent claims, uncertain-send recovery, stale receipts,
  explicit repository requests, revocation/reapproval, and expiry.
- `durability/invitations.rs`: explicit email adoption, duplicate sends,
  restart idempotency, and delayed retries.
- `durability/repositories.rs`: crash recovery, completion fencing, retries,
  terminal failures, and rate limits.
- `durability/reconciliation.rs`: provider errors, membership absence,
  SSO errors, and organization mismatch.
- `durability/webhooks.rs`: hint verification, acknowledgement accounting,
  deduplication, visibility expiry, attempt limits, and retention.
- `supabase/tests/`: authorization/RLS, approvals, allowlists, `approval_only`
  access, explicit repository requests, and queue permissions.

The database/PGMQ and production orchestration are real. Only external
provider state is fake. These tests do not prove live GitHub HTTP behavior,
permissions, pagination, actual webhook delivery, network timing, or a
deployed SSO login. Adapter unit tests cover selected JSON/error contracts;
live smoke tests remain optional. No test needs GitHub accounts or a new CI
service.
