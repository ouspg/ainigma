# Teaching worker logins

Use the [infrastructure stack's backend](../README.md#deploy) and matching
environment. Examples use staging. For production see [prod.md](prod.md).
Requires Pulumi, Node 24+, repository dependencies, `jq` and PostgreSQL 17+ with `psql`.

## Connect and configure

Verify both [SSH host keys](../../nix/README.md#provision-teaching-hosts).
Keep this tunnel open for all database operations. Use Supavisor session port
5432. Allow `sslmode=disable` only on loopback.

```sh
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:15432:127.0.0.1:5432 ainigma-staging-data
```

From the repository root, apply migrations and roles before creating logins.
Use a private mode-0600 `PGPASSFILE` with the environment's `POSTGRES_PASSWORD`
from SOPS. Replace `ainigma-v1` if `POOLER_TENANT_ID` differs.

```sh
db='postgresql://postgres.ainigma-v1@127.0.0.1:15432/postgres?sslmode=disable'
vp exec supabase db push --remote="$db" --include-roles --dry-run
vp exec supabase db push --remote="$db" --include-roles
```

Apply [Vault policy](../../../supabase/README.md#vault-access) with direct
`psql` as `supabase_admin`. The CLI can switch the effective role to `postgres`.

```sh
owner='postgresql://supabase_admin.ainigma-v1@127.0.0.1:15432/postgres?sslmode=disable'
psql -Xw -v ON_ERROR_STOP=1 --dbname="$owner" -f supabase/vault_access.sql
```

Remove the temporary passfile and clear ambient `PG*` variables before Pulumi.

```sh
cd infra/pulumi/worker-logins
pulumi stack select staging
```

For a **new stack only**, use `pulumi stack init staging` instead and configure
the connection. Enter the database password at the secret prompt.

```sh
pulumi config set postgresql:host 127.0.0.1
pulumi config set postgresql:port 15432
pulumi config set postgresql:username postgres.ainigma-v1
pulumi config set postgresql:sslmode disable
pulumi config set --secret postgresql:password
```

## Apply and distribute

Review [worker definitions](Pulumi.staging.yaml). Each host needs unique
`ainigma_` logins. Set a profile (`github`, `instance_worker`, `ingress`,
`artifact_builder` or `publisher`) and a positive `passwordVersion` for each.
Never reset existing versions.

```sh
pulumi preview --refresh
pulumi up --refresh
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/staging/environment.sh"
AINIGMA_VERIFIER_PEPPER_KEY_ID='<active-pepper-uuid>' vp -C .. run worker-secrets:sync staging
```

Use the registered pepper ID for the first builder sync. Preserve it and the
builder salt on rotation. Review and commit the encrypted files under
`infra/nix/secrets/workers/staging/`, then [redeploy affected hosts](../../nix/README.md#update-a-teaching-host).

## Challenge host and endpoint registration

Use the `challengeRouting` and `artifactBuilder` structure in
[Pulumi.production.yaml](Pulumi.production.yaml) with the target environment's
own logins, course ID and stable host, endpoint and generation UUIDs.

- Match ingress UID 620, sandbox UID 621 and `/run/ainigma-challenge/worker.sock`
  to the [worker configuration](../../nix/modules/challenge-workers.nix).
- Set `support` in YAML to preserve typed `capabilities: []` and `labels: {}`.
- Register new endpoints with `enabled: false`. Verify bindings before
  [enabling ingress](../../nix/README.md#challenge-ingress-rollout).

## Publisher credential

Keep the tunnel open. From `infra/pulumi/worker-logins`, load only the publisher URL
into the current shell with tracing off. Unset it when finished.

```sh
AINIGMA_DATABASE_URL=$(pulumi stack output publisherCredentials --show-secrets --json |
  jq -er 'if length == 1 then .[0].databaseUrl else error("expected one publisher credential") end')
export AINIGMA_DATABASE_URL
vp -C ../../../packages/publisher run ainigma offering create --help
```

## Ownership and safeguards

- **Rotate** by incrementing only the affected login's `passwordVersion`.
  Apply, sync and restart the worker. Terminate old sessions for immediate revocation.
- **After a failed update**, preserve Pulumi state and decryption keys. A password or
  role may already exist. Repair missing or unsafe capability roles and retry
  with the same versions. Avoid concurrent DBA changes.
- **Retire** a login explicitly. Removing Pulumi configuration retains the DB role.
  Review existing roles before importing or revoking them.

## Verify locally

From the repository root with local teaching Supabase running, use

```sh
vp run infra:typecheck
WORKER_LOGIN_TEST_DATABASE_URL=postgresql://postgres:postgres@127.0.0.1:54322/postgres \
  vp -C infra/pulumi run test:worker-logins
```
