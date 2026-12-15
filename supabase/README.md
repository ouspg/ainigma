---
title: "Development with Supabase"
sidebar:
  order: 1
---

# Local Supabase

The concise schema map and course-identity glossary live in [`schemas/README.md`](schemas/README.md).

From the repository root:

```sh
vp exec supabase --version
vp exec supabase start
```

```sh
vp run supabase:reset_db
vp run supabase:test:db
vp exec supabase migration list
vp run supabase:types
```

Stop it with `vp exec supabase stop`.

## Local GitHub authentication

Create a GitHub OAuth App for local development with:

```text
Homepage URL:               http://localhost:4323
Authorization callback URL: http://127.0.0.1:54321/auth/v1/callback
```

The authorization callback belongs to the Supabase API gateway, not the web app. GitHub must use
`http://127.0.0.1:54321/auth/v1/callback`; Supabase then forwards the user to the web callback
`http://localhost:4323/auth/callback`.

Copy the GitHub OAuth credentials from the repository-level `.env.example` into the ignored root
`.env` file:

```sh
SUPABASE_AUTH_EXTERNAL_GITHUB_CLIENT_ID=...
SUPABASE_AUTH_EXTERNAL_GITHUB_SECRET=...
```

The client secret belongs only in the root `.env`; never put it in an `apps/web/PUBLIC_*`
variable. Restart the local stack after changing provider configuration or credentials:

```sh
vp exec supabase stop
vp exec supabase start
vp exec supabase status --output env
```

The web login requests GitHub's read-only `user:email` scope because a public GitHub profile may
not expose an email. GitHub can return the account's private and verified addresses under that
scope; see [GitHub's email API](https://docs.github.com/en/rest/users/emails). Ainigma stores only
the verified address present in the Auth identity payload. A profile may therefore start without
the university email. Updating the GitHub identity later re-syncs its verified email without
creating a second profile.

Copy the reported API URL and publishable key (or legacy anon key) into the ignored
`apps/web/.env.local`, using the names documented in `apps/web/.env.example`. Then run the web app
directly:

```sh
vp run dev
```

Open `http://localhost:4323/login/`. GitHub redirects to local Supabase Auth first, and Supabase
then redirects to `http://localhost:4323/auth/callback`. The callback exchanges the PKCE code for
the cookie-backed session. The local provider configuration does not configure a linked hosted
project; enable GitHub and configure its hosted callback separately in the Supabase Dashboard.

### Seeded local personas

Real GitHub OAuth is useful for provider testing, but it is slow for developing each application
state. To use the seeded users instead, copy the local secret/service-role key reported by
`vp exec supabase status --output env` into the server-only `SUPABASE_SECRET_KEY` variable in
`apps/web/.env.local`, and set:

```env
PUBLIC_AUTH_MODE=local
```

Restart the web app and open `http://localhost:4323/login/`. The login page offers these fixed
personas:

- `emptyParticipant` — no membership and no access request
- `pendingParticipant` — a pending request for `test-course-a-local`
- `memberCourseA` — active participant membership for `test-course-a-local` only
- `memberCourseB` — active participant membership for `test-course-b-local` only
- `multiCourseParticipant` — active participant membership for both test courses; the course-specific seed adds hardware security access
- `staff` — staff membership for `test-course-a-local`; the course-specific seed adds the hardware security offering
- `owner` — owner of the two base test courses and, after its course seed, the hardware security offering

The picker does not accept arbitrary user IDs or email addresses. The server maps the fixed persona
key to a seeded user, asks Supabase Auth Admin for a one-time magic-link token, and immediately
redeems it in that development-only route; the production `/auth/callback` accepts only the OAuth
code flow. The Admin key stays server-side. Resetting the local database
recreates all seven personas and the two base test courses:

```sh
vp run supabase:reset_db
```

Set `PUBLIC_AUTH_MODE=github` or remove it when you want the normal GitHub button again. Local mode
is disabled in production builds. Astro injects the persona endpoint only during `astro dev`, so
the endpoint and Admin client are absent from the production route manifest and bundle; the dev
endpoint also only responds on loopback hosts.

After a first login, `/desk/` verifies the session and should open. Published course MDX routes are
publicly readable. Authenticated pages use `public.get_my_learning_workspace()` for one validated
enrollment/progress/announcement projection and `public.list_my_offering_access_requests()` for
pending enrollment state. Narrow challenge endpoints use `public.list_my_offerings()` when they need
membership without the full workspace. The returned `track_key` selects the shared MDX
definition and `track_release_id` identifies its exact compiler release for accepted
members. Login by itself intentionally grants no course access.

`vp run supabase:reset_db` regenerates the development fixtures, recreates the local database, applies
every migration in order, runs `tests/fixtures/core.sql` and `seeds/teaching.sql`, loads the custom roles from `roles.sql`, and reapplies
the owner-only Vault policy. Course specific local data lives in `track-seeds/` and can be applied
independently after a reset. Seed the hardware security course and grant the multi-course participant
access with:

```sh
vp run supabase:seed:software-hardware-security
```

The course seed creates the local offering, owner, standalone staff member, multi-course participant, and
the six runnable tasks from the worker contract. Its Week 4-only release preserves existing
Week 3 task rows and generations. Run the course seed on an existing local database without
resetting it. Its fake release provenance is for local sample data only. The generated base seeds
come from `seeds/core.template.sql` (personas, tracks, releases, offerings and memberships),
`seeds/teaching.template.sql` (GitHub groups, announcements, access
requests) and the fixture data in `supabase/dev-personas.json`; regenerate them after changing
any of those files:

```sh
vp run supabase:reset_db
```

Use `migration up` when you only want to apply pending migrations without resetting local
data.

## Declarative schema workflow

The module directories in `schemas/` are the source of truth for the application database (see
[`schemas/README.md`](schemas/README.md) for the modules and the range project). Edit those files
when changing tables, functions, policies, privileges, or other database objects, then generate a
versioned migration from the declared state:

```sh
vp exec supabase db schema declarative sync \
  --name describe_the_change \
  --no-apply \
  --strict-coverage
```

Review the generated file in `migrations/`, commit it together with the schema change, and verify
the complete chain with `db reset` and `test db`. The project's `db schema declarative sync`
command reads the directory configured by `experimental.pgdelta.declarative_schema_path`. Data changes are
not represented by declarative schema diffs. This initial baseline intentionally contains no data
reconciliation because the database is new; add an explicit migration for any future deployment
that must reconcile pre-existing Auth rows.

Review generated ACLs carefully. Schema privileges are not fully diffed by pg-delta, so check them
against the declarations before deploying a migration.

The custom database roles are managed in `roles.sql`. Include them when pushing to a remote
project:

```sh
vp exec supabase db push --remote --include-roles
```

## Future schema changes

1. Edit the desired state in `schemas/core/` or `schemas/teaching/`. A shared core change also
   needs a range migration. Use the range command below to generate it.
2. Generate a migration with the command above.
3. Review both the schema diff and generated migration, especially grants, RLS, policies, and
   `security definer` functions.
4. Verify the complete chain and regenerate the web client's database types:

```sh
vp run supabase:reset_db
vp run supabase:test:db
vp run supabase:test:storage
vp exec supabase db lint --fail-on error
vp exec supabase db advisors --type security --level info
vp exec supabase db schema declarative sync \
  --no-apply --no-cache --strict-coverage
vp run supabase:types
```

`vp run supabase:reset_db` also reapplies the Vault narrowing, because rebuilding the database restores
the platform's grants to the Data API roles. The security advisors report one accepted false
positive: `private.rational_sum` is an aggregate, which cannot carry `search_path`, while its
transition function `private.add_rational` is hardened.

The final sync should report `No schema changes found`. Keep migrations that have been deployed;
future production changes must be forward migrations. Only squash/delete migration history before
the first remote deployment, as was done for this initial baseline.

`vp run supabase:types` reads the running local database and mechanically replaces
`packages/supabase-types/src/database.public.types.ts` and
`packages/supabase-types/src/database.private.types.ts`. Commit those generated files with the schema
and migration that produced them; never hand-edit them.

Data changes (`insert`, `update`, `delete`) are not generated by declarative schema diffs. The
development personas above belong in `seeds/`; create a separate reviewed migration for any
required production data transformation or one-time reconciliation.

## Cyber range project

`cyber-range/supabase/` runs its own database on ports 55320–55329. Its schema command stages
`supabase/schemas/core/` and `cyber-range/supabase/schemas/range/` together and writes migrations
to `cyber-range/supabase/migrations/`. Run the repository command so staging is refreshed.
The range project's `roles.sql` is generated from this project. Range seeding is disabled.
A fresh range database starts with an empty catalog and no development accounts or offerings.
Use the [shared development stack](../infra/dev/README.md) to start workers.
Its [registration script](scripts/register-dev-workers.sql) provisions local logins, worker
permissions and routing. The range operator fixture uses the [shared personas](dev-personas.json)
and Supabase Auth. The artifact builder registers the authorized contract at startup.

```sh
vp run range:supabase:start
vp run range:supabase:reset_db
vp run range:supabase:test
```

Generate the range migration after a shared core or range change.

```sh
vp run range:supabase:schema:sync
```

`range:supabase:test` uses the same schema command and checks migrations, roles, permissions and PL/pgSQL,
then runs the shared core suites and the range project's own tests. The range boundary test
checks that core is installed and that teaching tables and the teaching worker role are absent.

## Data API deny-by-default

The application exposes authenticated RPCs, not direct table access. The declarative schema
revokes table, sequence, and function defaults from `anon`, `authenticated`, and `service_role`.
The declarative schema is the source of truth; generate and review the corresponding migration
through the repository's declarative workflow before deploying it. New access must be granted
explicitly alongside its RLS policies.

For local Supabase, `config.toml` sets `auto_expose_new_tables = false`. This is a CLI/local
setting, not a Cloud project setting. For a hosted project, disable **Automatically expose new
tables and functions** in Dashboard → Integrations → Data API, then push the migration:

```sh
vp exec supabase link --project-ref <PROJECT_REF>
vp exec supabase db push --remote --include-roles
```

Do not use `--include-seed` for Cloud or production. For the NixOS self-host, apply the same
migrations through a protected PostgreSQL connection after `supabase.service` is running. The
self-hosted PostgREST configuration is narrowed to `PGRST_DB_SCHEMAS=public` in
`infra/nix/supabase.staging.env`; deploy the NixOS configuration and restart `supabase.service` after
changing it. Keep ports 5432/6543 restricted to an administrator CIDR or use an SSH tunnel.

## Remote deployment

Run these once for a new checkout/project, then use `db push` for releases:

```sh
vp exec supabase login
vp exec supabase link --project-ref "$SUPABASE_PROJECT_REF"
vp exec supabase migration list --remote
vp exec supabase db push --remote --include-roles --dry-run
vp exec supabase db push --remote --include-roles
vp exec supabase migration list --remote
```

Do not pass `--include-seed` for production. `seeds/` is for local/test data.

## Register a rolling staging offering

The staging path can publish a rolling offering that follows the authored content bundled in the
latest web deployment. A new offering has no synthetic compiler release. When a real release is
registered, `private.advance_open_offerings_to_release` advances it from `NULL`; later
releases continue advancing it until it is archived. Task publication and scoring remain
unavailable before that first release.

Supabase Auth must create the owner identity first. Have the owner sign in to the staging web app
once through the configured provider, then copy the user's UUID from **Authentication → Users** in
the Supabase Dashboard. Do not insert a hosted user directly into `auth.users`: the Auth service
owns credentials and provider identities, and a database-only placeholder would not be a usable
login.

After the schema migration has been deployed, use the publisher CLI through a protected
PostgreSQL connection. The same command can admit the course definition's GitHub target:

```sh
export AINIGMA_DATABASE_URL='postgresql://<publisher-login>@127.0.0.1:15432/postgres?sslmode=disable'
vp -C packages/publisher run ainigma offering create \
  --offering software-hardware-security-staging \
  --track software-hardware-security \
  --code IC00AJ74 \
  --owner 00000000-0000-0000-0000-000000000000 \
  --verification external_membership \
  --github-organization-id 320458245 \
  --github-organization ainigma-test \
  --github-template-owner ouspg \
  --github-template-repository SoftwareHardwareSec-template \
  --github-email-domain nicce.dev
```

The operation records the GitHub target, creates the published offering, resolves or creates the
owner's application profile from the real Auth user, and records the active owner membership and
audit event in one transaction. Re-running it with the same offering, definition, owner, and GitHub
configuration returns the same offering even after release advancement. Offering creation never
retargets an existing definition; different target or template configuration is rejected. A
supplied email domain is ensured as an additive invitation allowlist entry. The GitHub App
credentials stay in the worker's SOPS configuration and are never passed to the publisher.

Once provisioned, the owner can use `@ainigma/offering-admin` with their normal user access token to
set enrollment mode, manage the allowlist, and approve or reject participant requests. The publisher
function is private and is not callable through the public Data API.

## Access and RLS audit

The read-only [audit_access.sql](./audit_access.sql) query discovers every non-system schema and
every `ainigma_*` capability role from PostgreSQL's catalogs. It reports effective schema,
relation, column, sequence, and function privileges for those roles and the Supabase API
roles. It also reports RLS status, policies, role attributes, role memberships, and default
privileges. Effective privileges include access inherited through `PUBLIC`; column-only grants are
reported even when there is no table-level grant.

```sh
# Local database
vp exec supabase db query --file supabase/audit_access.sql

# Linked remote database
vp exec supabase db query --remote --file supabase/audit_access.sql

# Supabase security advisors
vp exec supabase db advisors --type security --level info
vp exec supabase db advisors --remote --type security --level info

# Role definitions and API-exposed schemas
vp exec supabase db dump --role-only
rg -n '^\[api\]|^schemas\s*=' supabase/config.toml
```

The inventory is intentionally comprehensive and does not decide whether a grant is expected.
`tests/core_21_database_security_invariants.test.sql` is the enforcing counterpart: it discovers
application tables and roles from the catalogs and fails `vp run supabase:test:db` when the
deny-by-default, RLS, role-attribute, function-hardening, or capability-role invariants drift.

Authorization tests load `tests/fixtures/toolkit.sql` and name the actor of every statement;
they never set the role or JWT claims themselves. See [tests/README.md](tests/README.md).

The current API exposure is configured in `config.toml`: `public` and `graphql_public` are
exposed; `private` is not. Public functions with effective `EXECUTE` access are candidates for
PostgREST `/rest/v1/rpc/<function>` routes. The built-in `graphql_public.graphql` function belongs
to the separate GraphQL endpoint, not PostgREST.

## Vault access

Vault is provisioned and owned by Supabase. Its default ACL intentionally lets `service_role` read
and delete Vault rows and execute its management helpers. Ainigma does not use that path, so
self-hosted deployments narrow it: PostgreSQL removes only entries granted by the revoking role
and the platform grants were issued by the Vault owner, which makes the same statements from the
migration role silent no-ops. `vault_access.sql` runs atomically as that owner and aborts the reset
or deployment unless the complete least-privilege policy is present. Both package scripts are thin
aliases for `supabase db query --remote=<url> --file supabase/vault_access.sql`:

```sh
# Local database; `vp run supabase:reset_db` invokes this loopback-only form
vp run supabase:vault:local

# Remote self-hosted database, after `db push --include-roles`
SUPABASE_VAULT_DATABASE_URL='postgresql://supabase_admin@db.example:5432/postgres?sslmode=verify-full' \
PGPASSFILE='<owner-pgpass-file>' \
vp run supabase:vault
```

Keep passwords out of `SUPABASE_VAULT_DATABASE_URL`; use `PGPASSFILE` or `PGPASSWORD`. The remote
URL must identify the database and its Vault-owner login. The local alias uses the standard local
Supabase owner URL and development password. `--local` cannot be used for this operation because
it connects as `postgres`, which cannot assume the `supabase_admin` Vault-owner role. A project ref
is neither needed nor portable to arbitrary self-hosted installations.

`roles.sql` remains the authority for the function owner's two-column read path and decrypt-helper
execution grant. The owner policy discovers all Vault relations, columns, sequences, routines, and
`ainigma_*` capability roles from the catalogs, while keeping that positive application contract
explicit so extension drift needs review. `tests/core_21_database_security_invariants.test.sql`
independently enforces the same effective access boundary.

These commands target local development and self-hosted Supabase, where the operator controls the
Vault-owner credential. They do not use the hosted-project Management API path.
