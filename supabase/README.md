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
vp exec supabase db reset --local --yes
vp exec supabase test db --local
vp exec supabase migration list --local
vp run supabase:types
```

Stop it with `vp exec supabase stop`.

## Local GitHub authentication

Create a GitHub OAuth App for local development with:

```text
Homepage URL:               http://127.0.0.1:8080
Authorization callback URL: http://127.0.0.1:8000/auth/v1/callback
```

The authorization callback belongs to the Supabase API gateway, not the web app. GitHub must use
`http://127.0.0.1:8000/auth/v1/callback`; Supabase then forwards the user to the web callback
`http://127.0.0.1:8080/auth/callback`. The Compose entrypoint is `http://127.0.0.1:8080`.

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
the cookie-backed session.

For the Docker Compose front door, start the local stack with `./infra/local/compose.sh up` and open
`http://127.0.0.1:8080/login/`. In that setup the browser uses Supabase through
`http://127.0.0.1:8000`, but GitHub still must use the provider callback
`http://127.0.0.1:8000/auth/v1/callback`. The local provider configuration does not configure a
linked hosted project; enable GitHub and configure its hosted callback separately in the Supabase
Dashboard.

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

- `emptyLearner` — no membership and no access request
- `pendingLearner` — a pending request for `test-course-a-local`
- `memberCourseA` — active learner membership for `test-course-a-local` only
- `memberCourseB` — active learner membership for `test-course-b-local` only
- `multiCourseLearner` — active learner membership for both test courses and the hardware security course
- `instructor` — instructor membership for `test-course-a-local`
- `owner` — owner of all three seeded courses

The picker does not accept arbitrary user IDs or email addresses. The server maps the fixed persona
key to a seeded user, asks Supabase Auth Admin for a one-time magic-link token, and immediately
redeems it through `/auth/callback`. The Admin key stays server-side. Resetting the local database
recreates all seven personas and their course states:

```sh
vp exec supabase db reset --local --yes
```

Set `PUBLIC_AUTH_MODE=github` or remove it when you want the normal GitHub button again. Local mode
is disabled in production builds. Astro injects the persona endpoint only during `astro dev`, so
the endpoint and Admin client are absent from the production route manifest and bundle; the dev
endpoint also only responds on loopback hosts.

After a first login, `/desk/` verifies the session and should open. Published course MDX routes are
publicly readable. Authenticated pages use `public.get_my_learning_workspace()` for one validated
enrollment/progress/announcement projection and `public.list_my_course_access_requests()` for
pending enrollment state. Narrow challenge endpoints use `public.list_my_courses()` when they need
membership without the full workspace. The returned `course_definition_key` selects the shared MDX
definition and `course_definition_release_id` identifies its exact compiler release for accepted
members. Login by itself intentionally grants no course access.

`db reset` recreates the local database, applies every migration in order, runs `seed.sql`, and
loads the custom roles from `roles.sql`. The generated seed is produced from the schema-aware
`seed.template.sql` and the fixture data in `supabase/dev-personas.json`; regenerate it after
changing either file:

```sh
vp run supabase:fixtures
vp exec supabase db reset --local --yes
```

Use `migration up --local` when you only want to apply pending migrations without resetting local
data.

## Declarative schema workflow

The files in `schemas/` are the source of truth for the application database. Edit those files
when changing tables, functions, policies, privileges, or other database objects, then generate a
versioned migration from the declared state:

```sh
vp exec supabase db schema declarative sync \
  --name describe_the_change \
  --no-apply \
  --strict-coverage
```

Review the generated file in `migrations/`, commit it together with the schema change, and verify
the complete chain with `db reset` and `test db`. The pinned CLI uses `db schema declarative sync`
for this workflow; its legacy `db diff` command does not consume `schema_paths`. Data changes are
not represented by declarative schema diffs. This initial baseline intentionally contains no data
reconciliation because the database is new; add an explicit migration for any future deployment
that must reconcile pre-existing Auth rows.

Review generated ACLs carefully. Schema privileges are not fully diffed by pg-delta, so check them
against the declarations before deploying a migration.

The custom database roles are managed in `roles.sql`. Include them when pushing to a remote
project:

```sh
vp exec supabase db push --linked --include-roles
```

## Future schema changes

1. Edit the desired state in `schemas/*.sql`.
2. Generate a migration with the command above.
3. Review both the schema diff and generated migration, especially grants, RLS, policies, and
   `security definer` functions.
4. Verify the complete chain and regenerate the web client's database types:

```sh
vp run supabase:reset
vp exec supabase test db --local
vp run supabase:test:storage
vp exec supabase db lint --local --fail-on error
vp exec supabase db advisors --local --type security --level info
vp exec supabase db schema declarative sync \
  --no-apply --no-cache --strict-coverage
vp run supabase:types
```

`vp run supabase:reset` also reapplies the Vault narrowing, because rebuilding the database restores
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
development personas above belong in `seed.sql`; create a separate reviewed migration for any
required production data transformation or one-time reconciliation.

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
vp exec supabase db push --linked --include-roles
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
vp exec supabase migration list --linked
vp exec supabase db push --linked --include-roles --dry-run
vp exec supabase db push --linked --include-roles
vp exec supabase migration list --linked
```

Do not pass `--include-seed` for production. `seed.sql` is for local/test data.

## Register a rolling staging offering

The staging path can publish a rolling offering that follows the authored content bundled in the
latest web deployment. A new offering has no synthetic compiler release. When a real release is
registered, `private.advance_open_course_offerings_to_release` advances it from `NULL`; later
releases continue advancing it until it is archived. Assignment publication and grading remain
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
  --definition software-hardware-security \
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

Once provisioned, the owner can use `@ainigma/course-admin` with their normal user access token to
set enrollment mode, manage the allowlist, and approve or reject learner requests. The publisher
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
vp exec supabase db query --local --file supabase/audit_access.sql

# Linked remote database
vp exec supabase db query --linked --file supabase/audit_access.sql

# Supabase security advisors
vp exec supabase db advisors --local --type security --level info
vp exec supabase db advisors --linked --type security --level info

# Role definitions and API-exposed schemas
vp exec supabase db dump --local --role-only
rg -n '^\[api\]|^schemas\s*=' supabase/config.toml
```

The inventory is intentionally comprehensive and does not decide whether a grant is expected.
`tests/21_database_security_invariants.test.sql` is the enforcing counterpart: it discovers
application tables and roles from the catalogs and fails `vp run supabase:test:db` when the
deny-by-default, RLS, role-attribute, function-hardening, or capability-role invariants drift.

Authorization tests load `tests/fixtures/auth_context.inc` directly or through
`tests/fixtures/seed_identities.inc`. Use `pg_temp.test_authenticate_as(uuid)` instead of setting
the `authenticated` role and JWT claims separately, and call
`pg_temp.test_reset_authentication()` before privileged fixture setup. The helpers validate normal
identities and keep the database role and both Supabase JWT claim forms synchronized.

The current API exposure is configured in `config.toml`: `public` and `graphql_public` are
exposed; `private` is not. Public functions with effective `EXECUTE` access are candidates for
PostgREST `/rest/v1/rpc/<function>` routes. The built-in `graphql_public.graphql` function belongs
to the separate GraphQL endpoint, not PostgREST.

## Vault access

Vault is provisioned and owned by Supabase, so its grants to `service_role` cannot be narrowed by
the migration role: PostgreSQL removes only entries granted by the revoking role (or by the object
owner), which makes the same statements in `roles.sql` silent no-ops. `vault_access.sql` performs
the narrowing as the Vault owner and fails closed when it did not take effect:

```sh
# Local database, applied through the database container
vp run supabase:vault

# Self-hosted database, after `db push --include-roles`
psql -U supabase_admin -f supabase/vault_access.sql
```

`vp run supabase:reset` applies it after every reset. `roles.sql` keeps the function-owner read path
and warns when `service_role` still holds Vault access, because a hosted project cannot remove a
platform-owned grant and must treat Vault secrets as readable with the service credential.
`tests/21_database_security_invariants.test.sql` fails the suite while any Data API role holds
schema, relation, column, or function access in `vault`.
