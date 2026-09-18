# Worker logins

Separate Pulumi project: role/password changes never deploy OpenStack resources.
Requires Node 24+, Pulumi CLI, `psql` 17+, and the repository's npm dependencies.
Postgres must be 17+ with the Ainigma capability roles already installed.

## Connect and configure

For production, open SSH to the **DB VM** via your existing front-host ProxyJump
in another terminal. Replace the placeholder with a direct Postgres port bound
on the DB host's loopback interface; host port 5432 in our infrastructure is the
Supavisor session pooler, not necessarily direct Postgres.

```sh
ssh -N -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -L '127.0.0.1:15432:127.0.0.1:<DIRECT_POSTGRES_PORT>' ainigma-data
```

Keep both hosts' SSH keys verified. The front relays the inner encrypted SSH
session; database traffic is decrypted on the DB VM, not the front host.
No public database port or SSH-agent forwarding is required.

```sh
cd infra/pulumi/worker-logins
pulumi stack init staging
pulumi config set postgresql:host 127.0.0.1
pulumi config set postgresql:port 15432
pulumi config set postgresql:username postgres
pulumi config set postgresql:sslmode disable
pulumi config set --secret postgresql:password
pulumi config set infrastructureStack ainigma-infrastructure/staging
pulumi config set --path 'workers.ainigma_vm_worker_staging_host01.profile' vm_worker
pulumi config set --path 'workers.ainigma_vm_worker_staging_host01.passwordVersion' 1
pulumi preview --refresh
pulumi up --refresh
npm --prefix .. run worker-secrets:sync -- staging
```

Omitting the administrator password argument prompts without echoing. Pulumi
generates 48-character worker passwords with stable `RandomPassword` resources;
unchanged updates reuse the value. Increment only that login's `passwordVersion`
to request rotation. Configure the Pulumi secrets provider/backend first and keep
state plus its decryption keys protected. Losing state generates new passwords on
the next update. Do not use `--show-secrets` or verbose provider logging manually.
The provider receives plaintext passwords over the protected connection; unlike
the former Python tool, this does not perform client-side SCRAM hashing.

Other profiles: `github` → `ainigma_external_provisioning_worker`,
`vm_worker` → `ainigma_vm_worker`, `artifact_builder` → `ainigma_artifact_builder`.
Every entry has an explicit, unique `ainigma_` login name, profile and positive
`passwordVersion`. Optional `connectionLimit` defaults to 10 (1–100).
For local Supabase use port 54322 instead of the SSH-forwarded port.

The tunnel must exist for every operation needing DB access; Pulumi does not
manage its lifetime. `ExitOnForwardFailure` checks the listener, not DB readiness.
Without SSH, use `postgresql:sslmode=verify-full` and `postgresql:sslrootcert` as
needed. `disable` is accepted only for loopback connections. Unset ambient `PG*`
variables: both providers use the explicit stack connection configuration.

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

Application grants, queues and RPCs remain in Supabase declarative schemas. Host
registration/support remains a separate maintenance operation. Do not register
the same login for multiple hosts. The secret stack output combines each password
with the OpenStack stack's data-host address. The explicit synchronization command
constructs Supavisor session URLs using `POOLER_TENANT_ID` and `POSTGRES_DB` from
the environment's Supabase file. It updates one host-recipient SOPS file per login
without printing plaintext. VM workers use private port 5432 because LISTEN/NOTIFY
cannot use transaction port 6543; the external worker uses the same pooler over
data-host loopback. The SSH-forwarded administration URL is never deployed.

Generated files live below `infra/nix/secrets/workers/<environment>/<host>/`.
The SOPS policy gives data-host files only to `ainigma-data` and worker-host files
only to `ainigma-worker`, plus the recovery recipient. Re-running synchronization
uses `sops set --idempotent`, so unchanged credentials do not rewrite files.

## Verify locally

```sh
npm run infra:typecheck
WORKER_LOGIN_TEST_DATABASE_URL=postgresql://postgres:postgres@127.0.0.1:54322/postgres \
  npm --workspace infra/pulumi run test:worker-logins
```

Run those commands from the repository root. The integration test uses isolated
temporary Pulumi state and generated `ainigma_pulumi_*` roles, exercises real
provisioning/rotation/RPCs and removes its DB fixtures. It never selects or applies
your OpenStack stack. It does not exercise a remote SSH connection or remote TLS.
