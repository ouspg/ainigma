# Worker logins

Separate Pulumi project: role/password changes never deploy OpenStack resources.
Requires Node 24+, Pulumi CLI, `psql` 17+, `jq`, and the repository's npm dependencies.
Postgres must be 17+ with the Ainigma capability roles already installed.
Apply the Supabase schema and custom roles before this Pulumi stack. Set
`DATABASE_URL` to this complete tunneled Supavisor session URL, replacing the
placeholder with the URL-encoded `POSTGRES_PASSWORD` from the encrypted
`infra/nix/supabase.staging.env`:

```text
postgresql://postgres.ainigma-v1:<URL-ENCODED-POSTGRES_PASSWORD>@127.0.0.1:15432/postgres?sslmode=disable
```

Then run this from the repository root:

```sh
vp exec supabase db push --db-url "$DATABASE_URL" --include-roles
```

This applies pending migrations and `supabase/roles.sql`; it does not include
local seed data because `--include-seed` is omitted. URL-encode the database
credentials in `DATABASE_URL`, as required by `--db-url`. See the
[self-host deployment instructions](../../nix/README.md#updating-supabase). The
Pulumi preflight rejects missing or unsafe capability roles with
`worker_capability_not_eligible`, before creating any worker login. These roles
must be non-login, non-inheriting roles with no memberships, database settings,
or owned objects.

## Connect and configure

Open an SSH tunnel to the **DB VM** via your existing front-host ProxyJump in
another terminal. The self-hosted Supabase Compose setup does not publish a
separate direct Postgres port: Postgres listens on port 5432 inside its
container, while host port 5432 is Supavisor session mode. Use that session
pooler for this stack. Session mode keeps a dedicated Postgres connection for
the client session; do not use transaction mode on port 6543 for role
provisioning. See [Supabase's Postgres access guide](https://supabase.com/docs/guides/self-hosting/accessing-postgres).

```sh
ssh -N -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -L '127.0.0.1:15432:127.0.0.1:5432' ainigma-data
```

Keep both hosts' SSH keys verified. The front relays the inner encrypted SSH
session; database traffic is decrypted on the DB VM, not the front host.
No public database port or SSH-agent forwarding is required.

```sh
cd infra/pulumi/worker-logins
# First-time setup: use the same backend as ainigma-infrastructure, then
# initialize this separate project's stack. The repo's local-backend workflow
# starts with `pulumi login --local` (run once, before initializing stacks).
pulumi login --local
pulumi stack init staging
# On later sessions, select the already-created stack instead:
# pulumi stack select staging
pulumi config set postgresql:host 127.0.0.1
pulumi config set postgresql:port 15432
pulumi config set postgresql:username postgres.ainigma-v1
pulumi config set postgresql:sslmode disable
pulumi config set --secret postgresql:password
pulumi config set --path 'workers.ainigma_instance_worker_staging_host01.profile' instance_worker
pulumi config set --path 'workers.ainigma_instance_worker_staging_host01.passwordVersion' 1
pulumi config set --path 'workers.ainigma_ingress_staging_host01.profile' ingress
pulumi config set --path 'workers.ainigma_ingress_staging_host01.passwordVersion' 1
pulumi config set --path 'workers.ainigma_artifact_builder_staging_host01.profile' artifact_builder
pulumi config set --path 'workers.ainigma_artifact_builder_staging_host01.passwordVersion' 1
pulumi config set --path 'workers.ainigma_publisher_staging.profile' publisher
pulumi config set --path 'workers.ainigma_publisher_staging.passwordVersion' 1
pulumi preview --refresh
pulumi up --refresh
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/staging/environment.sh"
export AINIGMA_VERIFIER_PEPPER_KEY_ID='<ACTIVE_PEPPER_UUID>'
vp -C .. run worker-secrets:sync staging
unset AINIGMA_VERIFIER_PEPPER_KEY_ID
```

For staging, take the database password from `POSTGRES_PASSWORD` in the
encrypted `infra/nix/supabase.staging.env` file using the configured SOPS access.
Do not generate a new database password or use the Pulumi passphrase here.

`postgres.ainigma-v1` is the Supavisor login: `postgres` plus the staging
`POOLER_TENANT_ID` from `infra/nix/supabase.staging.env`. Use the matching
tenant-qualified username for another environment. The worker-login project
automatically reads the matching infrastructure stack: `staging` references
`organization/ainigma-infrastructure/staging`, and `production` references
`organization/ainigma-infrastructure/production`. The `organization` segment is
required by the repository's local DIY Pulumi backend.
If Pulumi offers to create a missing stack while setting config and you accept,
it creates the stack; don't run `pulumi stack init staging` afterward. The
passphrase prompt protects Pulumi's encrypted stack secrets. The later `value:`
prompt from `config set --secret postgresql:password` asks for the database
password described above.

Source the generated `environment.sh` in every shell where you run a secret
sync; `vp` does not load it automatically. It sets `SOPS_AGE_KEY_FILE` to the
local recovery identity and `SOPS_CONFIG` to this repository's recipient
policy. Without it, SOPS cannot decrypt an existing file before updating it.

The publisher is an operator credential, so it is deliberately excluded from
worker-host SOPS synchronization. With the SSH tunnel above still running,
decrypt only this Pulumi output directly into the current shell; do not commit
it or print it into terminal scrollback:

```sh
export AINIGMA_DATABASE_URL="$(pulumi stack output publisherCredentials \
  --show-secrets --json | jq -er \
  'if length == 1 then .[0].databaseUrl else error("expected one publisher credential") end')"
vp -C ../../../packages/publisher run ainigma offering create --help
```

The generated URL uses the restricted publisher login and the configured
loopback tunnel (`127.0.0.1:15432` in this example) with `sslmode=disable`.
Plaintext database transport is accepted only on loopback because SSH provides
the encrypted and authenticated outer transport. Tailscale access can use the
same restricted login, but must terminate in a local tunnel before using this
non-TLS URL.

After selecting the pilot offering, manage the database-owned host and local
endpoint identities in this same stack. Generate and commit stable UUIDs in the
encrypted/protected Pulumi state configuration; never derive them from an IP,
hostname, process start, or VM incarnation:

```sh
pulumi config set --path challengeRouting.ingress.hostId '<INGRESS_HOST_UUID>'
pulumi config set --path challengeRouting.ingress.login ainigma_ingress_staging_host01
pulumi config set --path challengeRouting.ingress.label 'staging ingress host 01'
pulumi config set --path challengeRouting.ingress.uid 620
pulumi config set --path 'challengeRouting.workers[0].hostId' '<VM_WORKER_HOST_UUID>'
pulumi config set --path 'challengeRouting.workers[0].login' ainigma_instance_worker_staging_host01
pulumi config set --path 'challengeRouting.workers[0].label' 'staging sandbox worker host 01'
pulumi config set --path 'challengeRouting.workers[0].courseId' '<PUBLIC_COURSE_UUID>'
pulumi config set --path 'challengeRouting.workers[0].endpointId' '<ENDPOINT_UUID>'
pulumi config set --path 'challengeRouting.workers[0].endpointGeneration' '<ENDPOINT_GENERATION_UUID>'
pulumi config set --path 'challengeRouting.workers[0].enabled' false
pulumi config set --path 'challengeRouting.workers[0].socketPath' /run/ainigma-challenge/worker.sock
pulumi config set --path 'challengeRouting.workers[0].uid' 621
```

Add the worker's supported version to `Pulumi.staging.yaml` under that worker
entry. Pulumi's `config set --path` treats `'[]'` and `'{}'` as strings, so use
YAML for these structured values:

```yaml
support:
  - backend: instance
    versionRange: 1.0.1
    capabilities: []
    labels: {}
```

Registration runs only after the login resources and permission audits. The
database functions are idempotent for an exact retry and reject identity drift.
They are protected and retained in Pulumi: deletion, reassignment, and endpoint
replacement require an explicit reviewed operation. Endpoint enablement is a
separate expected-generation maintenance RPC, so setting a worker's `enabled=true`
or returning it to `false` is idempotent without replacing the endpoint identity.
For the pilot, register it disabled, validate the host/socket identities, then
apply the reviewed enablement. Public reachability remains independently gated
by the OpenStack, front Nginx, and worker NixOS flags.

Omitting the administrator password argument prompts without echoing. Pulumi
generates 48-character worker passwords with stable `RandomPassword` resources;
unchanged updates reuse the value. Increment only that login's `passwordVersion`
to request rotation. Configure the Pulumi secrets provider/backend first and keep
state plus its decryption keys protected. Losing state generates new passwords on
the next update. Use `--show-secrets` only in the scoped command above (or when
placing the URL directly in the team password manager), and avoid verbose provider
logging.
The provider receives plaintext passwords over the protected connection; unlike
the former Python tool, this does not perform client-side SCRAM hashing.

Other profiles: `github` → `ainigma_external_provisioning_worker`,
`instance_worker` → `ainigma_instance_worker`, `ingress` → `ainigma_ingress`,
`artifact_builder` → `ainigma_artifact_builder`, and `publisher` →
`ainigma_publisher`.
Every entry has an explicit, unique `ainigma_` login name, profile and positive
`passwordVersion`. Optional `connectionLimit` defaults to 10 (1–100).
For local Supabase use port 54322 instead of the SSH-forwarded port.

The tunnel must exist for every operation needing DB access; Pulumi does not
manage its lifetime. `ExitOnForwardFailure` checks the listener, not DB readiness.
Without SSH, use `postgresql:sslmode=verify-full` and `postgresql:sslrootcert` as
needed. `disable` is accepted only for loopback connections. Unset ambient `PG*`
variables: both providers use the explicit stack connection configuration.

If preflight fails, Pulumi may still save generated password resources, but it
has not created the affected login. Keep the stack state, repair or deploy the
capability roles, then rerun the update; unchanged `passwordVersion` values
reuse the saved passwords.

## Ownership and safeguards

- Native PostgreSQL Role resources own login attributes, passwords and membership.
  Preflight SQL rejects unexpected attributes, direct grants, ownership, settings,
  memberships, NOLOGIN and finite credential expiry. Fresh names are recommended;
  existing roles need explicit reviewed import, not silent adoption.
- The small SQL guard runs on **every update**, including otherwise unchanged
  deployments. Expect two command updates per login. The final transaction sets
  `INHERIT TRUE`, `SET FALSE`, `ADMIN FALSE` on the sole capability membership.
  Checks do not run during preview/refresh alone and are not continuous monitoring.
- Roles have `protect` and `retainOnDelete`: accidental removal is blocked, and
  deliberately unprotecting/removing a resource leaves its DB role intact.
  Revocation/drop is a separate reviewed operation. Role ownership is never
  reassigned or dropped by this configuration.
- Increment a login's `passwordVersion`, then apply and synchronize SOPS to
  rotate. Reapplying unchanged config does not rotate credentials.
  Existing connections remain alive; distribute the secret and restart/drain the
  worker separately. DB accounts use infinite password validity; finite expiry
  needs a deliberate policy change, not an implicit reset during import.
- This is **not one cross-resource transaction**. A role/password change can
  commit before a later guard fails. Repair the cause and reapply the same config;
  passwords remain available in encrypted Pulumi config/state. Neither stack
  locking nor these checks fence arbitrary concurrent DBA changes or other stacks.

Application grants, queues and RPCs remain in Supabase declarative schemas. Do
not register the same login for multiple hosts. The secret stack output combines each password
with the OpenStack stack's data-host address. The explicit synchronization command
constructs Supavisor session URLs using `POOLER_TENANT_ID` and `POSTGRES_DB` from
the environment's Supabase file. It updates one host-recipient SOPS file per login
without printing plaintext. sandbox workers use private port 5432 because LISTEN/NOTIFY
cannot use transaction port 6543; the external worker uses the same pooler over
data-host loopback. The SSH-forwarded administration URL is never deployed.

Generated files live below `infra/nix/secrets/workers/<environment>/<host>/`.
The SOPS policy gives data-host files only to `ainigma-data` and worker-host files
only to `ainigma-worker`, plus the recovery recipient. Re-running synchronization
uses `sops set --idempotent`, so unchanged credentials do not rewrite files.

For an `artifact_builder` login, synchronization also decrypts `JWT_SECRET` only
inside the operator process long enough to sign a deterministic, per-login
`ainigma_artifact_storage_uploader` token. The signing key and service-role key
are never written to the worker file. That file receives only `SUPABASE_URL`,
the public `SUPABASE_PUBLISHABLE_KEY`, and the encrypted
`AINIGMA_ARTIFACT_STORAGE_TOKEN`. Storage RLS matches the token's signed
`worker_login` claim to the active database build lease, so disabling the host
revokes uploads even though this machine credential is long-lived.

## Verify locally

```sh
vp run infra:typecheck
WORKER_LOGIN_TEST_DATABASE_URL=postgresql://postgres:postgres@127.0.0.1:54322/postgres \
  vp -C infra/pulumi run test:worker-logins
```

Run those commands from the repository root. The integration test uses isolated
temporary Pulumi state and generated `ainigma_pulumi_*` roles, exercises real
provisioning/rotation/RPCs and removes its DB fixtures. It never selects or applies
your OpenStack stack. It does not exercise a remote SSH connection or remote TLS.
