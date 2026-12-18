# Deploy with NixOS

Run commands from the repository root. For the **cyber range**, use
[OpenStack setup](range.md), [database credentials](range-credentials.md) and
[automatic releases](range-releases.md).
The three-host deployment below is for **teaching**.

## Update a teaching host

Choose the matching flake target and SSH alias. Unqualified targets deploy **production**.

| Host   | Production target / SSH alias            | Staging target and SSH alias |
| ------ | ---------------------------------------- | ---------------------------- |
| Data   | `ainigma-data` / `ainigma-prod-data`     | `ainigma-staging-data`       |
| Worker | `ainigma-worker` / `ainigma-prod-worker` | `ainigma-staging-worker`     |
| Front  | `ainigma-front` / `ainigma-prod-front`   | `ainigma-staging-front`      |

```sh
target=ainigma-staging-front
host=ainigma-staging-front
nix run nixpkgs#nixos-rebuild -- switch --flake ".#$target" \
  --build-host "$host" --target-host "$host" --elevate=sudo
```

Include new inventory and encrypted files in Git before building. Front and data
auto-upgrades use the default branch. [Worker upgrades](hosts/ainigma-worker.nix)
are manual. Database migrations are separate.

## Provision teaching hosts

1. For a new base image, build on x86_64 Linux. Replacing the base image can
   replace VMs. Use the host update above for ordinary changes.

   ```sh
   nix build .#packages.x86_64-linux.openstack-image --out-link infra/nix/result
   ```

   On another architecture, add `--builders 'ssh-ng://nixos x86_64-linux'` with a trusted
   x86_64 Linux builder configured as `nixos`.

2. Follow [Pulumi provisioning](../pulumi/README.md). Only after the entire
   update succeeds, review and commit `infra/nix/deployments/<stack>.json`.
   A failed update can leave stale or partial inventory. Never edit it by hand.

3. Configure SSH from that inventory. Verify host keys. For staging use
   `ainigma-staging-*` aliases and the staging key.

   ```sshconfig
   Host ainigma-prod-front
     HostName <frontPublicIpv4>
   Host ainigma-prod-data
     HostName <dataPrivateIpv4>
     ProxyJump ainigma-prod-front
   Host ainigma-prod-worker
     HostName <workerPrivateIpv4>
     ProxyJump ainigma-prod-front
   Host ainigma-prod-*
     User cloud-user
     IdentityFile ~/.ssh/id_ainigma_prod
     IdentitiesOnly yes
   ```

4. Verify the attached Cinder volume **before activating data**. The host can
   format a blank `/dev/vdb` or relabel ext4 `vdb` as `ainigma-data`.
   [Bootstrap or restore secrets](#supabase-secrets-and-host-replacement),
   then activate the regular data target.

5. With `supabase.service` running, apply [migrations, roles and Vault policy](../pulumi/worker-logins/README.md#connect-and-configure)
   before provisioning logins. Never seed production. Keep ports 8000 and 5432 private.

6. Sync [worker and staging front secrets](../pulumi/README.md), review the
   encrypted changes, then activate worker and front. If builder secrets exist,
   set `ainigma.artifactBuilder.source` on the [worker](hosts/ainigma-worker.nix)
   to the private course checkout before building.

7. Point the site, `api` and `challenge` DNS records at `frontPublicIpv4`.
   Use `ainigma.ouspg.org` or `staging.ainigma.ouspg.org` as the site domain.
   Check HTTPS and [challenge ingress](#challenge-ingress-rollout).

## Supabase secrets and host replacement

**New production database only.** Bootstrap the [age keys](../pulumi/README.md#host-secrets-and-deployment).
Use the host update command with `target=ainigma-data-bootstrap` and
`host=ainigma-prod-data`. Verify the mount, initialize once and set the real
`CERTBOT_EMAIL` in the generated file.

```sh
ssh ainigma-prod-data 'findmnt --mountpoint /var/lib/ainigma && sudo ainigma-supabase-init'
ssh -t ainigma-prod-data sudoedit /var/lib/ainigma/supabase/.env
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/production/environment.sh"
./infra/nix/scripts/import-supabase-env.sh production
sops -d infra/nix/supabase.production.env >/dev/null
```

Review and commit `infra/.sops.production.yaml`, the encrypted environment and
the data worker's encrypted file before switching to `ainigma-data`.

**Edit or replace a host.** Keep the original volume, keys and passwords.
Do not rerun initialization or import a stale host file. Verify the replacement
host key and update recipients using the matching [age bootstrap](../pulumi/README.md).
Keep the recovery key outside Git. With the old recovery identity available, run
`sops updatekeys` on affected files and verify decryption before deployment.

```sh
stack=staging
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/$stack/environment.sh"
sops edit "infra/nix/supabase.$stack.env"
sops -d "infra/nix/supabase.$stack.env" >/dev/null
```

Keep `CERTBOT_EMAIL` and `SUPABASE_PUBLISHABLE_KEY` unquoted and public.
Rebuild front after a publishable-key change. Never put decrypted files in Git
or the Nix store.

## Challenge ingress rollout

[Front](hosts/ainigma-front.nix) and [worker](hosts/ainigma-worker.nix) enable
ingress in production and disable it in staging. For a new rollout, keep public
TCP 31337 closed until private checks and transport security are complete.

1. Verify [worker bindings](../pulumi/worker-logins/README.md), Podman, cgroup v2,
   UID mappings, socket permissions and denial with the endpoint disabled.
2. Enable the endpoint, worker `admissionEnabled` and Pulumi
   `challengeWorkerIngressEnabled`. Test from front, then enable the front
   listener before opening Pulumi `challengeIngressEnabled`.
3. To roll back, close both Pulumi rules and disable the endpoint. Drain sessions
   before disabling admission. Keep the sandbox worker and credentials intact.

## Rust worker builds

```sh
nix build .#ingress-worker .#sandbox-worker .#external-access-worker .#artifact-builder
nix build .#range-api .#range-gateway .#range-proxy
nix build .#checks.x86_64-linux.{clippy,fmt,rust-toolchain}
```

After `nix flake update nixpkgs-unstable`, match `rust-toolchain.toml` to the new compiler.

## Updating Supabase

Run `./infra/nix/scripts/check-supabase-version.sh`. Review the release notes
and back up the database. Change the coordinated release tag and all matching
`pins.containerImages.supabase` digests in [flake.nix](../../flake.nix).

```sh
nix flake update supabase
nix build .#supabase-docker .#range-supabase
```
