# @ainigma/publisher

The `ainigma` course publisher and developer/operator CLI.

The current MVP registers a rolling course offering, its initial owner, and an
optional GitHub organization/template configuration for the course definition.
A new offering has no synthetic compiler release and serves the course
definition from the deployed web app.

`offering archive` is currently a placeholder. It will be implemented only when
the publisher can build the historical artifact and derive release digests and
assignment/runtime mappings from canonical course data and Rust-owned contracts.
Those derived values will not be CLI arguments in the final publisher.

For the MVP, `course publish-bootstrap-assignment` is an intentionally narrow
bridge for one remote-instance assignment. It records the immutable builder source and a
zero-point, non-grading assignment contract. Remote artifact-builder and instance
workers select their hard-coded files, arguments, and runtime settings using the
assignment key. Generated artifact, generation, instance, offering, and learner
IDs still come from the normal database state machine; the command does not
manufacture completed state.

## Offering database authentication

Offering creation uses a direct PostgreSQL connection because its private RPC is
not exposed through PostgREST. Set only the dedicated publisher variable:

```sh
export AINIGMA_DATABASE_URL='postgresql://ainigma_publisher_...@127.0.0.1:15432/postgres?sslmode=disable'
vp run ainigma offering create --help
```

The login must inherit `ainigma_publisher`; the CLI does not accept the generic
`DATABASE_URL`. Generate and rotate the restricted staging login with the
independent Pulumi project described in
[`infra/pulumi/worker-logins/README.md`](../../infra/pulumi/worker-logins/README.md).
Its non-TLS URL is valid only through the documented loopback SSH tunnel. Never
use a database administrator, Supabase service-role token, or user JWT here.

## Getting started (locally)

For local development, the easiest safe workflow is an idempotent local login—not Pulumi and not `postgres`. The local Supabase database runs on port `54322`.

Start/reset the local stack:

```sh
vp run supabase:start

# Optional: recreate the seeded users and courses
vp run supabase:reset
```

Create or rotate a restricted local publisher login:

```sh
export AINIGMA_LOCAL_PUBLISHER_PASSWORD="$(openssl rand -hex 24)"

psql postgresql://postgres:postgres@127.0.0.1:54322/postgres <<'SQL'
\set ON_ERROR_STOP on
\getenv publisher_password AINIGMA_LOCAL_PUBLISHER_PASSWORD

select format(
  'create role ainigma_publisher_local login inherit password %L',
  :'publisher_password'
)
where not exists (
  select 1 from pg_roles where rolname = 'ainigma_publisher_local'
)
\gexec

select format(
  'alter role ainigma_publisher_local
   login inherit connection limit 5 password %L',
  :'publisher_password'
)
\gexec

grant ainigma_publisher to ainigma_publisher_local
  with inherit true, set false, admin false;
SQL
```

Export the CLI connection:

```sh
export AINIGMA_DATABASE_URL="postgresql://ainigma_publisher_local:${AINIGMA_LOCAL_PUBLISHER_PASSWORD}@127.0.0.1:54322/postgres?sslmode=disable"
```

Then create an offering using the seeded owner:

```sh
vp -C packages/publisher run ainigma offering create \
  --offering test-course-a-cli \
  --definition test-course-a \
  --code CLI-A \
  --owner 50000000-0000-0000-0000-000000000001
```

Re-running the same command returns the existing offering.

For a real external-membership offering, admit the GitHub configuration in the
same atomic command:

```sh
vp -C packages/publisher run ainigma offering create \
  --offering software-hardware-security-autumn-2026 \
  --definition software-hardware-security \
  --code IC00AJ74 \
  --owner 50000000-0000-0000-0000-000000000001 \
  --verification external_membership \
  --github-organization-id 320458245 \
  --github-organization ainigma-test \
  --github-template-owner ouspg \
  --github-template-repository SoftwareHardwareSec-template \
  --github-email-domain nicce.dev
```

Offering keys are immutable and definition-prefixed: `<course-definition-key>-<instance>`.
The instance portion may describe a term, cohort, or long-running space, such as `autumn-2026`
or `continuous`.

The four organization/template options must be supplied together. The email
domain is optional and enables that domain for explicit email invitations.
Identical retries are no-ops. Offering creation never retargets an existing
course definition; different target or template configuration is rejected. A
supplied email domain is ensured as an additive invitation allowlist entry.

These values are trusted database configuration, not worker credentials. Keep
the GitHub App client ID, installation ID, and private key in the external
access worker's SOPS file; the running worker combines those credentials with
the organization/template configuration read from the database.

The GitHub adapter fixes the identity issuer to the exact value
`https://api.github.com`, matching the `iss` stored by Supabase Auth for GitHub
identities. It is deliberately not a CLI option. Identifier lookup uses exact
issuer equality, so aliases such as `github` or `https://github.com` are not
equivalent.

Publish a temporary remote-instance assignment whose source bundle is already available to
the remote artifact builder:

```sh
vp -C packages/publisher run ainigma course publish-bootstrap-assignment \
  --offering test-course-a-cli \
  --definition test-course-a \
  --assignment buffer-overflow \
  --deadline 2026-12-31T23:59:59Z \
  --source-commit 0123456789abcdef0123456789abcdef01234567 \
  --source-digest 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef \
  --source-ref artifact://software-hardware-security/source.tar.zst
```

For the first assignment release, omit `--expected-release`. For every later
release, pass the `course_definition_release_id` printed by the previous command
as `--expected-release`; this prevents delayed commands from rolling an offering
back. An immediate retry remains idempotent and may reuse the original expected
release id.

The assignment becomes visible immediately. A learner must still invoke
`request_assignment_generation`; that request binds the generation to their
profile and enqueues artifact building. Artifact completion then enqueues instance
provisioning. Before use, register compatible artifact-builder and instance workers,
advertise the `bootstrap-instance` capability from both workers, bind the instance worker to
the offering, and configure instance capacity. The deadline must still be in the
future when the learner starts the assignment.

The intended archival command surface is reserved without exposing internal
release fields:

```sh
vp -C packages/publisher run ainigma offering archive
```

It currently exits with a not-implemented diagnostic.
