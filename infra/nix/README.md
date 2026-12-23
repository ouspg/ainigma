# Deploy with NixOS

Run commands from the repository root. The [single-host range](#single-host-range)
and the three-host teaching installation use separate databases and credentials.

## Single-host range

The `ainigma-range` NixOS configuration runs Supabase, Caddy, the operator
console and API, builder, sandbox, ingress, private gateway and evaluation
runner. Only SSH and HTTPS need inbound access. Restrict SSH to administrators.

The local Supabase bridge uses `10.89.241.0/28`. Check for a route conflict
before first boot. The [Range package](packages/range-supabase.nix) defines
the subnet and supplies the database address to the credential units. They
connect to localhost and allow that one forwarded destination.

### Data volume and recovery keys

For guest-managed encryption, provision the confirmed blank Cinder device
once with a LUKS2 label of `ainigma-range-luks` and an ext4 filesystem
labelled `ainigma-range` inside it. Use a random binary key file. Seal the
same bytes with `systemd-creds encrypt --with-key=host --name=volume.key`
at `/etc/credstore.encrypted/ainigma-range-volume`. Back up those bytes
to a separate encrypted recovery location before writing data. The unlock
unit never formats anything. Without this credential the host expects
provider-encrypted ext4. Verify the source and filesystem before continuing.

The host key lives at `/var/lib/systemd/credential.secret`. Anyone with root
or a readable boot-disk snapshot could recover the host-sealed secrets.
Protect boot snapshots and administrator access accordingly. Preserve a
separate copy of the recovery private key and its passphrase offline. Keep
the volume key, Supabase environment, site settings and database backup
together under recovery encryption. The cold backup must include the
Podman `db-config` volume. Take new backups as the data changes.

The encrypted system disk holds the builder and sandbox worker's **shared**
rootless Podman store under `/var/lib/ainigma-sandbox-worker`. It also holds
build scratch and disposable sandbox overlays. The runner caches its own
release images under `/var/lib/ainigma-range-runner`. Keep PostgreSQL,
`db-config`, rootful Supabase storage and the private Git repository on
`/var/lib/ainigma`. A separate database host still requires local Cinder for Git.

**Before upgrading a host with a worker bind mount**, follow the
[offline migration and recovery procedure](range-storage.md). A live bind
mount blocks the switch. Pause automatic deployments until verified.

**First switch to fuse-overlayfs on Range or teaching** — Pause deployments
and admissions. Drain builds and sandboxes, stop the prune timer, builder and
worker, and verify the store has no containers or active mounts. Run
`podman system migrate` as the worker with its old service environment to end
the pause process. Back up the offline store before switching. Verify image
IDs and the teaching setuid exercise where applicable, then restart the prune
timer and resume service. Never reset the store.

Run `./ainigma dev test podman-cache` to check pruning and release image
reuse in disposable rootless storage without reserving any Range ports.
Before rollout, run `./ainigma dev test packaged` on x86_64 Linux with rootless
Podman and free [fixture ports](../../cyber-range/README.md#run-the-local-fixture).
It exercises the Nix API, runner and proxy against a disposable Range database,
a synthetic target and a local model. It makes no paid inference requests.

### Switch an existing NixOS VPS

Use the repository's x86_64 CSC/OpenStack base with an encrypted boot disk
and a separate encrypted ext4 volume labelled `ainigma-range`. The Range
configuration sets GRUB on `/dev/vda`, mounts root by label `nixos` and uses
cloud-init networking. Check those settings before switching another image.
Preserve the provider's boot, filesystem and network configuration if it differs.

Select the OpenStack key pair matching `ainigma_prod` for the first connection.
After activation the [Range host](hosts/ainigma-range.nix) authorizes both
administrator keys for `cloud-user`, which has passwordless sudo. To use
the production key for SSH and remote rebuilds, add this to `~/.ssh/config`.

```sshconfig
Host ainigma-range
    HostName range.ouspg.org
    User cloud-user
    IdentityFile ~/.ssh/id_ainigma_prod
    IdentitiesOnly yes
    IdentityAgent none
```

Verify the SSH host key against the OpenStack console before accepting it.
Check access with `ssh ainigma-range sudo -n true`.

For an active Range, follow [updates and recovery](#updates-and-recovery)
before switching. From the reviewed repository root, build on the VPS and
activate the configuration over SSH.

```sh
host=cloud-user@ainigma-range
nix run --inputs-from . nixpkgs#nixos-rebuild -- switch --flake .#ainigma-range \
  --build-host "$host" --target-host "$host" --elevate=sudo
```

Keep the original session open until a second SSH login succeeds. On a
fresh VPS, continue at step 2 of [first boot](#first-boot) after configuring
DNS and HTTPS access. The switch leaves application services gated on setup.

### First boot

1. Build `./ainigma dev build nix packages.x86_64-linux.range-image` on x86_64
   Linux. Locate the output with `./ainigma dev exec nix path-info .#range-image`.
   Use the resulting QCOW2 as a private image with an encrypted boot
   disk and a separately retained encrypted ext4 volume labelled `ainigma-range`.
   Point DNS at the VPS, allow HTTPS for ACME, verify the SSH host key and
   connect as `cloud-user`. Keep secrets out of cloud-init and Git.
2. Check `findmnt --mountpoint /var/lib/ainigma` against the attached volume.
   Stop if it does not match. Verify [system disk encryption, filesystem and
   capacity](range-storage.md#preflight). Leave the worker home on the system
   disk. On an empty Cinder volume only, run on the VPS

   ```sh
   sudo systemd-tmpfiles --create --prefix=/var/lib/ainigma --prefix=/var/lib/ainigma-sandbox-worker
   sudo ainigma-supabase-init
   sudo systemctl start --no-block supabase.service
   ```

3. On first boot PostgREST waits for the `range_public` schema. Once
   `sudo podman ps` shows healthy `supabase-db`, `supabase-auth` and
   `supabase-storage` containers, apply the baseline while the unit starts.
   Forward localhost port 15432 over SSH to `127.0.0.1:5432` on the VPS.
   Supply the bootstrap database password from the protected host environment
   via a temporary mode-0600 `PGPASSFILE` on tmpfs for both logins. Review the
   dry run before applying the **fresh database** baseline. Never seed production.
   Run the owner policy after every migration, restore or Vault upgrade.

   ```sh
   db='postgresql://postgres@127.0.0.1:15432/postgres?sslmode=disable'
   owner='postgresql://supabase_admin@127.0.0.1:15432/postgres?sslmode=disable'
   ./ainigma dev exec supabase --workdir cyber-range db push --remote="$db" --include-roles --skip-vault --dry-run
   ./ainigma dev exec supabase --workdir cyber-range db push --remote="$db" --include-roles --skip-vault
   ./ainigma dev exec psql -Xw -v ON_ERROR_STOP=1 --dbname="$owner" -f supabase/vault_access.sql
   ```

4. On the database host, confirm `systemctl is-active supabase.service` and
   check all five containers. Run `sudo systemctl start ainigma-range-register.service`
   once to create restricted logins and Vault references. Close the tunnel
   and remove the temporary password file.
5. Install the [private challenge repository](#private-challenge-repository).
   Preserve every [published Git commit](../dev/README.md#run-an-older-release).
6. On a fresh host, install the site configuration. Replace the origin with
   the actual HTTPS origin and run once as root. Preserve the site file when
   restoring a host.

   ```sh
   (
     set -euC
     umask 077
     site=/etc/ainigma-range.env
     test ! -e "$site"
     tmp=$(mktemp /etc/ainigma-range.env.XXXXXXXX)
     trap 'rm -f -- "$tmp"' EXIT
     printf 'RANGE_ORIGIN=https://range.example.org\n' >| "$tmp"
     ln "$tmp" "$site"
   )
   ```

7. For each operator, run `ssh -t ainigma-range sudo ainigma-range-operator`
   from a private terminal. Enter the display name, email and password, then
   enter the code from the operator's authenticator. The command creates a
   confirmed Supabase Auth account and activates Range access after verifying
   TOTP. If interrupted, retry with the same email and password. Existing
   operators can use the same command with their current credentials to set
   their display name. Sign in to the console with a fresh code.

### Recover Supabase settings

The host-encrypted credential is `/etc/credstore.encrypted/ainigma-supabase`.
Root can read the runtime file in memory while the database is running. To
inspect a single value in a private SSH session, for example, use
`sudo grep '^POSTGRES_PASSWORD=' /run/ainigma-range-bootstrap/supabase.env`.
Keep terminal recording off. Never copy the environment to the checkout or CI.

Host encryption alone cannot recover a lost boot disk. From a trusted
workstation, stream a separate backup to an offline recovery recipient.
Keep the recovery key separate from the server and verify the backup before
replacing a host. The bootstrap environment does not include the database or
the Podman `db-config` Vault keys. Back these up together.

```bash
set -euo pipefail
umask 077
ssh -T ainigma-range 'sudo -n systemd-creds decrypt --name=supabase.env /etc/credstore.encrypted/ainigma-supabase -' |
  age -r "$RECOVERY_RECIPIENT" -o "$HOME/range-supabase-$(date -u +%Y%m%dT%H%M%SZ).age"
```

The credential service generates the runner token and a private gateway CA
in tmpfs on activation. The CA signing key is discarded. To keep an existing
`*.targets.test` identity, supply the whole set before activation. Use the
chain in `/etc/ainigma-gateway.crt` and a host-encrypted systemd credential
named `gateway.key` at `/etc/credstore.encrypted/ainigma-gateway`. If the
chain omits its private root, install it as `/etc/ainigma-gateway-ca.crt`
**before upgrading**. Incomplete or untrusted chains block activation.

### Run an evaluation

Check each unit on the VPS. The runner tests the packaged ACP handshake in
rootless Podman, API authentication and gateway TLS before it claims work.

```sh
systemctl is-active supabase ainigma-range-credentials ainigma-range-api caddy \
  ainigma-artifact-builder ainigma-sandbox-worker ainigma-ingress-worker \
  ainigma-range-gateway ainigma-range-runner
sudo journalctl -u ainigma-range-runner -n 50
```

Sign in with TOTP. In **Models & harnesses**, connect an HTTPS OpenAI-compatible
provider or import a Codex login for your account. For **Continue with ChatGPT**, run the
following on the browser machine and leave it open through sign-in.

```sh
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:55411:127.0.0.1:882 cloud-user@ainigma-range
```

Publish a registered challenge in **Releases** and register an agent in
**Agents & keys**. In **Evaluations**, select the release, challenge, agent,
model and `ainigma-acp-v2`. Start one trial and check its run, activity and
final report. The API leases a scoped key automatically.

The runner module defaults to four slots, capped at the host's sandbox capacity.
The supplied `ainigma-range` host configures eight sandboxes and eight runner
slots (`ainigma.rangeRunner.concurrency = 8`). Set
`ainigma.rangeRunner.concurrency` to override the default within the host's
capacity. The [console's parallelism settings](../../cyber-range/README.md#managing-agents-and-reading-results)
limit how each evaluation uses those slots.

### Private challenge repository

The builder reads Git objects directly. On a trusted machine, create a bundle
from the reviewed `main` branch of the private repository. Keep tags for any
published commits outside its history. Check the SHA against the successful
`Challenges` push workflow and transfer the bundle over verified SSH to a
root-only directory on the encrypted volume.

```sh
./ainigma dev exec git -C tracks/ainigma-challenges bundle create /secure/challenges.bundle refs/heads/main --tags
```

On a **new volume**, after verifying the mount, use the following commands
on the VPS. The first command must succeed with a new directory. Keep secrets
out of the Git configuration. Remove the temporary bundle copies after verification.

```sh
sudo mkdir -m 0700 /var/lib/ainigma/challenges &&
  sudo git clone --bare --branch main /var/lib/ainigma/private/challenges.bundle /var/lib/ainigma/challenges/.git &&
  sudo git --git-dir=/var/lib/ainigma/challenges/.git rev-parse HEAD &&
  sudo chown -R root:ainigma-catalog /var/lib/ainigma/challenges &&
  sudo chmod -R u=rwX,g=rX,o= /var/lib/ainigma/challenges
```

For an existing checkout, pause both timers and drain the host first. Stage
the bare repository in a new directory. Verify its `HEAD` matches the running
commit and that every published SHA resolves with `git cat-file -e`. Stop
the builder, retain the original directory as a backup, move the staged
directory into place and start the builder. Check the catalog before enabling
updates. The updater refuses shallow repositories, linked worktrees and
ordinary checkouts.

### Automatic challenge updates

Set `ainigma.rangeDeployment.challengeRepository` if the private GitHub
repository differs from `Nicceboy/ainigma-challenges`. Protect `main`, require
review and the `verify` check, and block force pushes, deletion and bypasses.
Install the private repository's `.github/workflows/challenges.yml` and
`ci/` together. For a separate database, upgrade the
[restricted probe](modules/range-database-probe.nix)
on the database host first.

After first boot, pipe a dedicated repository-only token with Contents and
Actions read access from the secret manager into the first command on the VPS.
If you already encrypted it with the name `github` and the suffix `.pending`,
activate it by renaming that file to the destination below instead.

```sh
sudo systemd-creds encrypt --with-key=host --name=github - /etc/credstore.encrypted/ainigma-challenges-github
sudo systemctl start ainigma-challenges-deploy.service
sudo journalctl -u ainigma-challenges-deploy -n 50
```

Every two minutes the VPS checks the exact `main` SHA for a successful push
run and `verify` job. It fetches Git objects, waits for an idle range, pauses
new admissions and rechecks idleness. It advances `HEAD` only along the current
history, restarts only `ainigma-artifact-builder` and verifies the registered
revision before resuming admissions. **Publish releases in the console.**
Existing releases stay pinned. A challenge update needs no platform build.

On failure the updater restores the prior commit and verifies its registration.
The timer retries interrupted recovery while admission stays closed. Inspect
the journal and repair any failed dependency. Never delete the maintenance
marker to skip recovery. After rollback, the VPS skips the SHA recorded in
`/var/lib/ainigma-deployment/rejected-challenges`. Push a reviewed fix or
revert to `main` to deploy a new SHA.

### Updates and recovery

Drain work before manual updates and credential rotation. Stop both
`ainigma-range-deploy.timer` and `ainigma-challenges-deploy.timer` and wait
for any active deployment. Restart the timers after verification. Back up
the volume, database, `db-config` Vault keys, host credentials and site
settings under encryption. Preserve the builder salt and verifier peppers.
Include the [local generation images](range-storage.md) in a consistent offline backup.
Never initialize a restored volume. Existing databases with older migration
history need a reviewed schema upgrade. NixOS rollback leaves SQL in place.

For the operator ownership upgrade, review the data migration before switching.
Keep the existing Auth accounts and Vault records. After migrating, run
`./ainigma dev exec psql -Xw -v ON_ERROR_STOP=1 --dbname="$owner" -f infra/nix/scripts/range-ownership.sql`
through the same protected database tunnel. Review any returned IDs against
the original audit and enrollment records. A missing or conflicting owner
does not authorize access. Keep unresolved credentials and keys disabled
until their provenance is clear. No secret values are printed.

Remove the former catalog owner UUID from the site file and start the API
and runner together. Operators can use their existing password and authenticator and run
the provisioning command to set their display name.

From a reviewed checkout on the VPS, switch with
`sudo nixos-rebuild switch --flake .#ainigma-range`. Restart
`ainigma-range-credentials.service` after changing credentials or the site
file. This restarts the consumers together. Check the units and HTTPS again.
For planned downtime stop `ainigma-range.path` before `ainigma-range.target`.
Start the path to resume.

### Automatic platform updates

Protect `ouspg/ainigma:range` against force pushes and deletion. Anyone who
can merge or push to this branch can deploy code as root. Restrict write
access accordingly and require reviewed pull requests when collaborating.
The [Rust workflow](../../.github/workflows/rust.yml) marks a successful
protected, non-forced push with the isolated `promote-signed` job. A pull request
run or a push to `main` cannot deploy. The signing job has no VPS credentials or repository write access.

After verifying first boot and [setting up signed releases](#reuse-signed-ci-binaries),
enable updates on the VPS.

```sh
sudo install -m 0600 /dev/null /etc/ainigma-range-auto-deploy
sudo systemctl start ainigma-range-deploy.service
sudo journalctl -u ainigma-range-deploy -u ainigma-range-build -n 50
sudo cat /var/lib/ainigma-deployment/deployment.json
```

Every four minutes the [controller](modules/range-deployment.nix) checks
the protected `range` tip. If it has no approval yet, an idle host with a
known deployed revision can advance to an approved first-parent ancestor.
The controller looks back at most 100 commits and 100 push runs, checks up
to three fallback candidates in Git order, and never goes behind the last
recorded deployment attempt. A failed build still observes its retry delay.
The first deployment requires an approved tip.

The latest push attempt for the selected SHA must pass `build` and
`promote-signed`. A push during a build can advance the branch without
invalidating the selected release. The controller rechecks branch membership
and exact approval before activation. Promotion also requires the parallel
`range-db` job to pass on a disposable Supabase project. Source-only deployments from the public repository use anonymous
HTTPS. A custom source-only repository requires a read-only host credential
named `github` at `/etc/credstore.encrypted/ainigma-range-github`.

The signed-in console compares the deployed SHA with the latest branch tip,
including pushes still in CI. Caddy serves only these two revisions and the
poll timestamp at `/range-version.json`. This public snapshot is informational
and never authorizes a deployment. The console marks the status unavailable
after 15 minutes without a fresh check.

The VPS waits for idle workers, builds with pinned dependencies and tests
the generation before making it bootable. If health
checks fail, it restores the prior generation. To disable platform updates, stop
the timer, wait for the service to finish and remove only the opt-in file.

#### Reuse signed CI binaries

The Range host requires signed CI outputs. For initial setup generate a dedicated
Nix signing key with `nix key generate-secret --key-name ainigma-range-1` on a
trusted machine. Pipe it to a secret manager and derive its public half with
`nix key convert-secret-to-public` on stdin. Protect the private key like root access.

1. Restrict a GitHub environment named `range-cache` to the protected `range`
   branch. Store the private key as its secret `RANGE_CACHE_SIGNING_KEY`.
   Set the repository variable `RANGE_CACHE_ENABLED` to `true`.
   Commit the public key to `infra/nix/range-cache.pub`. The signing job and
   the Range host both verify signatures against this file.
2. Verify a successful protected push produced `range-cache-<sha>-<attempt>`.
   Install a platform token with Actions read and Contents read on the VPS
   even for the public repository. Pipe it to
   `sudo systemd-creds encrypt --with-key=host --name=github - /etc/credstore.encrypted/ainigma-range-release-download-github`.

The controller verifies the exact run, archive digest and Nix signatures before
draining work. Only this import trusts the key. The host still assembles the
NixOS generation. Missing or invalid artifacts stop deployment. After seven
days, rerun the entire workflow for a fresh artifact. Disabling publication stops promotion of new
commits. A source-only host still requires a successful promotion.

#### Automatic database migrations

**One-time upgrade for existing hosts.** Older controllers wait for the former promotion job
and ignore `promote-signed`. This prevents a redundant source build and a
switch using an incompatible migration policy. Pause both deployment timers and wait for active jobs.
Follow the [storage preflight](range-storage.md) before switching a host that
still mounts the worker home. Compare installed migration history with the
reviewed release. If the old controller cannot apply pending changes, drain work,
back up and [apply the database changes manually](#first-boot) before the
[first switch](#switch-an-existing-nixos-vps). Verify service health and the
installed database revision before resuming timers. Subsequent releases use the
new controller and the signed cache.

Generate changes with `./ainigma dev run range:supabase:schema:sync` and run
`./ainigma dev test range-db`. A migration committed to protected `range`
is approved for execution once the release passes CI. Review every migration
for compatibility with existing data and the **currently running** application,
including after a rollback. Stage incompatible changes across releases. Keep
backups current.

On the single host the updater drains work and rechecks the exact push's
`build`, `range-db` and `promote-signed` jobs. It requires the installed migration
filenames and checksums to be an unchanged prefix of the release, unique
timestamps in increasing order and matching live versions and names.
The pinned Supabase CLI applies all newer files before activation. The updater
checks the resulting history and reconciles Vault access. The password file
lives only in the updater's private runtime directory.

Remote databases, changed history, or changes to roles, Vault policy or the
database package require manual review. After an interrupted migration,
admission stays closed until recovery verifies either the full old or full
new history and reapplies Vault policy. Partial history requires operator
repair. Never remove the maintenance marker to bypass recovery. Application
rollback leaves committed SQL in place and records `database-review`.
Check the actual history before completing the upgrade manually.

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
