# Local workers

The [development stack](compose.yaml) runs the Rust services for either Supabase project.
From the repository root, enter `nix develop .#range` on Linux or use nix-direnv,
then run `vp install --frozen-lockfile`. Use a dedicated rootless Podman account
with cgroup v2, subordinate UIDs and GIDs, and a working Nix daemon.
Use [`ainigma dev`](bin/ainigma) for local development. From outside the
shell, `infra/dev/bin/ainigma dev` enters the flake automatically. Each mode
has its own database, Compose project, worker lock and sandbox resources.

```sh
ainigma dev doctor
ainigma dev check rust
ainigma dev test rust
ainigma dev status
```

## Teaching

Use the main project's local Supabase and an existing offering route key or ID.
The default ingress listens on loopback port 31337. Legacy instances use
guest port 1337. New instances can set the [service and readiness check](../../crates/ainigma-artifact-builder/README.md#instance-services) in TOML.

```sh
AINIGMA_DEV_OFFERING=test-course-a-test-course-a-local ainigma dev start teaching
```

## Range

Start the range Supabase project. On a new database, create the development
operator once in a private terminal and save the password and authenticator key.
The account comes from [Supabase's personas](../../supabase/dev-personas.json).
Set `RANGE_CATALOG_OWNER` to the local operator UUID before starting the range.

```sh
bash infra/dev/podman.sh vp run range:supabase:start
bash infra/dev/podman.sh vp run range:supabase:vault:local
vp run range:supabase:operator
ainigma dev start range
```

Open [the console](http://localhost:55410) and sign in with the operator's
password and authenticator. Astro serves live edits and forwards `/v1/` to
the Rust API on loopback port 55400. Use the exact `http://localhost:55410`
origin for the browser session. The API also serves agents on port 55400.

The builder reads
`tracks/ainigma-challenges/*/challenge.toml` at startup. Each direct child
directory can hold one track with its own unique `track_key`. Build paths
are relative to the root and must stay inside that track's directory.
Run `ainigma dev restart range artifact-builder` to pick up additions, removals or changed inputs.
Directories without a contract are ignored. Invalid contracts and duplicate
keys fail the whole registration. To use the public tracks in place of a
private checkout, run `AINIGMA_CHALLENGE_ROOT="$PWD/cyber-range/tests/challenges" ainigma dev start range`.

The local operator, builder and sandbox share the database's `local-range`
catalog scope. Reserve that key for the catalog. Each manifest and published
release carries its actual track key. An existing single-track worker or
operator keeps its original permissions. Provision a catalog identity explicitly
before switching a previously scoped deployment.

The HTTPS gateway accepts `*.targets.test` on
loopback port 55401 and uses ingress on 31338. Pin the temporary public
certificate printed at startup. Each target declares its guest port and
readiness in TOML. Legacy range tasks use HTTP 200 on `/ready` at port 8080.

## Startup and shutdown

Compose compiles the service binaries and runs [Supabase's worker registration](../../supabase/scripts/register-dev-workers.sql)
once before starting sandbox and ingress. Range also starts the API, gateway and
artifact builder. The builder registers the TOML inventory. Only a leased job
causes it to invoke a challenge entrypoint and register a private image and verifiers.

For local range development, Compose also runs Astro and watches Rust sources,
SQLx metadata and the shared chat guide. Changes trigger an incremental Cargo
build. A failed compile leaves all services running. Save another edit to retry.
Each successful build atomically replaces only changed binaries and the affected
processes restart automatically. Restart the stack after changing the workspace
manifest, lockfile, toolchain or installed frontend dependencies. Disposable
range suites and teaching workers keep their one-shot build.

The CLI starts a user systemd unit for this checkout. Closing the terminal
keeps it running. Use `ainigma dev logs range` to see startup progress and
`ainigma dev stop range` or `ainigma dev stop teaching` to stop that stack.
Worker state, database volumes and compiler caches persist.
Only the sandbox worker and range builder receive the Podman socket. Both can
control the account's containers. Run only trusted build inputs.

Stop the database separately when you finish with a project. Use
`bash infra/dev/podman.sh supabase --workdir cyber-range stop` for range or
`bash infra/dev/podman.sh supabase stop` for teaching. Both preserve local data.

## Worker credentials

Each project's Supabase Vault stores its worker database passwords. Range also
stores its API password and builder salt there. The one-shot registrar receives
the local administrator password on stdin and checks each service login. Each
service gets a private read-only mount under a tmpfs-backed `XDG_RUNTIME_DIR`.
The wrapper removes these files when it exits. No service needs Vault access.

On the first upgrade, stop the old workers and keep the original database and
credential volumes together. Normal startup imports the old passwords and
builder salt. To run registration alone, use the command for your project
with the same offering as before.

```sh
AINIGMA_DEV_OFFERING=test-course-a-test-course-a-local vp run dev:workers teaching register
vp run dev:workers range register
```

Registration authenticates old passwords before import. It removes matching
files only after the Vault transaction commits and the recovered logins work.
Retry an interrupted upgrade with the same project. A disabled login, missing
secret or conflicting file stops startup. Restore the original database and
Vault data, or the original volumes for an unfinished import. Changing the
builder salt changes the answers generated for replacement targets.

The [local catalog](../../apps/range-web/README.md#local-catalog-and-api)
uses the enabled operator identified by `RANGE_CATALOG_OWNER`. Use the same
UUID for startup and provider provisioning.
Selecting an owner never creates an account or grants access.
The API serves subscription management and the catalog directly. It discovers
the Codex harness from the invoking host's PATH when the stack starts.

If upgrading from a file-based Ainigma installation, run
`RANGE_CHATGPT_MIGRATE_OWNER="$RANGE_CATALOG_OWNER" vp run range:provider:migrate`
after explicitly exporting the enabled owner's UUID as `RANGE_CATALOG_OWNER`
and registering the workers. This one-time command handles only the old
`~/.local/state/ainigma/chatgpt/connection.json`. It verifies ownership and
permissions and removes the old file only after Vault confirms the same
contents. A conflicting registration stops the migration. The running API
does not mount or read the operator's home directory.

For [approved provider profiles](../../crates/ainigma-range-api/compatible.md),
set `RANGE_COMPATIBLE_FILE` to the absolute path of the profile metadata.
Use a dedicated directory owned by your account with mode `0700` and a regular
file with mode `0600`. Only the API mounts this directory. It writes the
endpoint list there and uses private database functions for the owner's keys.
`vp run range:provider:key` retrieves the restricted API login from the local
range Vault. The API login cannot read Vault directly.

## Tests

`bash infra/dev/podman.sh bash infra/dev/test-registration.sh` tests both modes
with disposable Supabase databases on port 59322. It checks encrypted storage,
upgrade, restart, missing secrets and revoked access without building workers.

`vp run range:test:vault` checks provider credential storage against a
disposable range database without contacting an external provider.

`ainigma dev test e2e` exercises the HTTP API and gateway with a disposable Supabase
project and two public tracks. `vp run range:supabase:test:workers` also exercises
database permissions, image layers, recovery and expiry. `vp run range:test:registration`
is the separate catalog registration check. The range tests reserve the same
ports as the development range workers. Run one range stack at a time.

Tests remove their own project after targets stop. On a failed drain, the error
identifies the retained Supabase directory. Set `AINIGMA_DEV_SUPABASE_DIR` to
that directory when restarting range workers to recover their original state.
