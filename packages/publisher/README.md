# @ainigma/publisher

The `ainigma` track publisher and developer/operator CLI.

The current MVP registers a rolling offering, its initial owner, and an
optional GitHub organization/template configuration for the track.
A new offering has no synthetic compiler release and serves the track
definition from the deployed web app.

`offering archive` is currently a placeholder. It will be implemented only when
the publisher can build the historical artifact and derive release digests and
task/runtime mappings from canonical track data and Rust-owned contracts.
Those derived values will not be CLI arguments in the final publisher.

For the MVP, `track publish-bootstrap-task` is an intentionally narrow
bridge for one remote-instance task. It records the immutable builder source and a
zero-point, non-grading task contract. Remote artifact-builder and instance
workers select their hard-coded files, arguments, and runtime settings using the
task key. Generated artifact, generation, instance, offering, and participant
IDs still come from the normal database state machine; the command does not
manufacture completed state.

`track publish-tasks` is the TOML-driven path for the local artifact
builder. It reads the same schema-version-2 contract as the worker, registers
the generated-verifier stages and exact points, and atomically publishes all
tasks into one offering. The bundled contract has four Week 3 instance
tasks and both Week 4 download tasks. A new task needs a TOML
entry and its build assets, not a publisher code branch. Scored stages can use
legacy `pure_random` flags or private answers returned by a seeded builder;
repeatable generated indicators must opt into `allow_generated_answer_reuse`.
Static and unscored read-only tasks may omit stages. Instance tasks can
declare [CPU and memory limits](../../crates/ainigma-artifact-builder/README.md#task-resource-limits)
in `track.toml`. The worker allocation remains the ceiling.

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
vp run supabase:reset_db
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
  --offering cli \
  --track test-course-a \
  --code CLI-A \
  --owner 50000000-0000-0000-0000-000000000001
```

Re-running the same command returns the existing offering. A re-run with a different
owner or `--verification` is rejected; offering creation never changes either.

For a real external-membership offering, admit the GitHub configuration in the
same atomic command:

```sh
vp -C packages/publisher run ainigma offering create \
  --offering autumn-2026 \
  --track software-hardware-security \
  --code IC00AJ74 \
  --owner fab35edb-c88b-4208-9828-8ff0ffd4ccdb \
  --verification external_membership \
  --github-organization-id 318966819 \
  --github-organization IC00AJ74 \
  --github-template-owner ouspg \
  --github-template-repository SoftwareHardwareSec-template \
  --github-email-domain oulu.fi
```

Offering keys are immutable and track-prefixed: `<track-key>-<instance>`.
The instance portion may describe a term, cohort, or long-running space, such as `autumn-2026`
or `continuous`.

The four organization/template options must be supplied together. The email
domain is optional and enables that domain for explicit email invitations.
Identical retries are no-ops. Offering creation never retargets an existing
track; different target or template configuration is rejected. A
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

Publish the bundled Week 3 and Week 4 task definitions after the offering
exists and its matching source bundle is deployed to the worker:

```sh
vp -C packages/publisher run ainigma track publish-tasks \
  --contract tracks/software-hardware-security/track.toml \
  --offering autumn-2026 \
  --source-commit 0123456789abcdef0123456789abcdef01234567 \
  --source-digest 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef \
  --source-ref artifact://software-hardware-security/source.tar.zst
```

Use the actual immutable commit, source-bundle digest and reference; this
command records provenance but does not package or upload the source. Deploy
the builder with the new TOML and assets first; it builds every published
version of the same major up to the one its contract declares. The TOML content
digest does not hash task files, so change a task's `version` when its
entrypoint or assets change, following the patch, minor and major rules in the
artifact builder README. For later releases, pass the previous
`track_release_id` as `--expected-release`; an identical retry is
safe. `--deadline` optionally initializes new categories' deadlines.
Existing group deadlines are staff-managed and are not overwritten by a retry.

For an existing local sample database with the current schema, seed the track
independently; no database reset is needed:

```sh
vp run supabase:seed:software-hardware-security
```

This creates the `local` offering, whose participant route is
`software-hardware-security-local`, adds the seeded participant and staff member to
their track roles under the seeded owner, and publishes the six task
records from the worker contract against fake local release metadata. The
Week 4 release leaves existing Week 3 task rows on their original
`1.0.1` release. To replace the sample release with a worker-compatible release,
use the publisher command above with the actual immutable track source commit
and bundle that the local workers will run.

Worker-host registration and task support remain separate operator
steps. Both the artifact-builder and instance worker must advertise the
`isolation.profile=setuid-exercise` label for Week 3 Task 3B, and the sandbox
host must actually use the matching isolation profile. The publisher does not
register hosts, provision instances, or enable ingress. The local artifact-builder
prototype is still excluded from the root Cargo workspace, so publication alone
does not make the build/instance flow runnable yet. The Week 4 track
instructions are unchanged; this command publishes its database task,
but those instructions do not yet include a web workspace or download buttons.

Publish a temporary remote-instance task whose source bundle is already available to
the remote artifact builder:

```sh
vp -C packages/publisher run ainigma track publish-bootstrap-task \
  --offering cli \
  --track test-course-a \
  --task buffer-overflow \
  --deadline 2026-12-31T23:59:59Z \
  --source-commit 0123456789abcdef0123456789abcdef01234567 \
  --source-digest 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef \
  --source-ref artifact://software-hardware-security/source.tar.zst
```

For the first task release, omit `--expected-release`. For every later
release, pass the `track_release_id` printed by the previous command
as `--expected-release`; this prevents delayed commands from rolling an offering
back. An immediate retry remains idempotent and may reuse the original expected
release id.

The task becomes visible immediately. A participant must still invoke
`request_task_generation`; that request binds the generation to their
profile and enqueues artifact building. Artifact completion then enqueues instance
provisioning. Before use, register compatible artifact-builder and instance workers,
advertise the `bootstrap-instance` capability from both workers, bind the instance worker to
the offering, and configure instance capacity. The deadline must still be in the
future when the participant starts the task.

The intended archival command surface is reserved without exposing internal
release fields:

```sh
vp -C packages/publisher run ainigma offering archive
```

It currently exits with a not-implemented diagnostic.
