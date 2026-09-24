I’ll trace the registration resource and its stack dependencies, then give you the exact preview/apply commands and the checks to confirm the rows were created. I’m reading the Supabase and Postgres guidance first because the fix changes database state.

The production stack config already contains the missing host UUIDs and matching DB login names. The fix should go through that owning Pulumi stack; I’m checking how it decides to rerun the registration command so the steps also cover the case where Pulumi thinks the resource is already current.

The production Pulumi config already has the missing host IDs and login names. Use the `worker-logins` stack to run its registration SQL; don’t insert rows manually.

Keep this tunnel open in one terminal:

```sh
ssh -N -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -L 127.0.0.1:15432:127.0.0.1:5432 ainigma-prod-data
```

In another terminal, from the repository root:

```sh
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/production/environment.sh"
cd infra/pulumi/worker-logins

pulumi login --local
pulumi stack select production

sops -d ../../nix/supabase.production.env |
  sed -n 's/^POSTGRES_PASSWORD=//p' |
  pulumi config set --secret postgresql:password --stack production

pulumi preview --refresh --stack production
```

Review the preview. If it shows `challenge-ingress-registration` being created or updated, and no unexpected role changes, apply it:

```sh
pulumi up --refresh --stack production
```

If the preview says the registration resource is unchanged, Pulumi won’t rerun its command just because the database rows are missing. The resource runs its update command when its inputs change, so temporarily toggle the configured endpoint to force that update. The first apply registers it disabled; the second enables it again. ([Pulumi Command resource docs](https://www.pulumi.com/registry/packages/command/api-docs/local/))

```sh
pulumi config set --path 'challengeRouting.workers[0].enabled' false --stack production
pulumi preview --refresh --stack production
pulumi up --refresh --stack production

pulumi config set --path 'challengeRouting.workers[0].enabled' true --stack production
pulumi preview --refresh --stack production
pulumi up --refresh --stack production
```

Verify the registrations through the same tunnel:

```sh
PGPASSWORD="$(sops -d ../../nix/supabase.production.env |
  sed -n 's/^POSTGRES_PASSWORD=//p')" \
psql 'postgresql://postgres.ainigma-v1@127.0.0.1:15432/postgres?sslmode=disable' \
  -X -v ON_ERROR_STOP=1 <<'SQL'
select worker_host_id, database_login_role, status
from private.worker_hosts
where worker_host_id = 'a046adac-d3e4-48b7-843e-425e1b04a411';

select ingress_host_id, database_login_role, status
from private.ingress_hosts
where ingress_host_id = 'a34d1762-f32e-4961-ba5d-8ec54321a287';

select endpoint_id, enabled, unix_socket_path
from private.worker_ingress_endpoints
where endpoint_id = '3ac23a0e-6479-40b6-a2ee-d1f4f170e2d4';
SQL
```

Once both hosts show `active` and the endpoint shows `enabled = true`, restart the services on the worker host:

```sh
ssh ainigma-prod-worker \
  'sudo systemctl reset-failed ainigma-sandbox-worker.service ainigma-ingress-worker.service &&
   sudo systemctl restart ainigma-sandbox-worker.service ainigma-ingress-worker.service &&
   sudo systemctl --no-pager --full status ainigma-sandbox-worker.service ainigma-ingress-worker.service'
```

This addresses the missing registrations. The artifact-builder task failures from the earlier report are separate.
