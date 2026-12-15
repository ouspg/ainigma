# Local workers

One [Compose file](compose.yaml) runs the Rust services for either Supabase project.
From the repository root, enter `nix develop .#range` on Linux or use nix-direnv,
then run `vp install --frozen-lockfile`. Use a dedicated rootless Podman account
with cgroup v2, subordinate UIDs and GIDs, and a working Nix daemon.
Each mode has its own database, Compose project, worker lock and sandbox resources.

## Development CLI

Use [`ainigma dev`](bin/ainigma) in the shell or run `infra/dev/bin/ainigma dev`
directly to enter the flake. Other `ainigma` commands still use the publisher.

```sh
ainigma dev build all
ainigma dev check
ainigma dev test
ainigma dev start teaching
ainigma dev status
ainigma dev logs teaching ingress
ainigma dev restart teaching ingress
ainigma dev stop teaching
ainigma dev doctor
ainigma dev gc
```

Use `start teaching` (port 4323), `start range` (55410), `start docs` (4324)
or `start all`. Teaching defaults to `test-course-a-test-course-a-local`.
Override it with `AINIGMA_DEV_OFFERING`. For range, complete the one-time
operator setup below and set `RANGE_CATALOG_OWNER` to that operator's UUID.

The CLI starts Supabase as needed and runs the stack under user systemd.
Closing the terminal leaves it running. Astro reloads source changes and
Rust edits trigger a Compose rebuild. `watch range` starts the stack if
needed and follows its journal. Ctrl+C ends log following. `stop` removes
the managed services and keeps Supabase and volumes. Each checkout owns its
units. Only one checkout at a time can use a product's ports. The foreground
commands below are an alternative to the managed launcher.

Build, check and test default to the Rust workspace and all three web apps.
Use `rust`, `web`, `teaching`, `range` or `docs` to narrow them. Run
`ainigma dev test e2e` separately with the range ports free.
`doctor` reports tool versions, cache paths and disk use. `gc` runs the
[Cargo collector](#rust-build-cache) and expires CLI-built Astro outputs
older than seven days under `~/.cache/ainigma/web/<checkout>/`. It leaves
legacy caches, the Nix store, container images and database volumes alone.

## Teaching

Use the main project's local Supabase and an existing offering route key or ID.
The default ingress listens on loopback port 31337. The guest port is 1337.

```sh
bash infra/dev/podman.sh vp run supabase:start
bash infra/dev/podman.sh vp run supabase:vault:local
AINIGMA_DEV_OFFERING=test-course-a-test-course-a-local vp run dev:workers teaching
```

## Range

Start the range Supabase project. On a new database, create the development
operator once in a private terminal and save the password and authenticator key.
The account comes from [Supabase's personas](../../supabase/dev-personas.json).

```sh
bash infra/dev/podman.sh vp run range:supabase:start
bash infra/dev/podman.sh vp run range:supabase:vault:local
vp run range:supabase:operator
vp run range:start
```

`vp run range:start` runs `vp run dev:workers range`. The builder reads
`tracks/ainigma-challenges/*/challenge.toml` at startup. Each direct child
directory can hold one track with its own unique `track_key`. Build paths
are relative to the root and must stay inside that track's directory.
Restart the builder to pick up additions, removals or changed inputs.
Directories without a contract are ignored. Invalid contracts and duplicate
keys fail the whole registration. To use only the test tracks, materialize
their declared build inputs before starting the stack:

```sh
fixture_dir=$(mktemp -d)
sh cyber-range/tests/challenges/prepare.sh "$fixture_dir/sources"
AINIGMA_CHALLENGE_ROOT="$fixture_dir/sources" vp run range:start
```

Keep the directory until the stack stops. The isolated test suites prepare their own copy.

The local operator, builder and sandbox share the database's `local-range`
catalog scope. Reserve that key for the catalog. Each manifest and published
release carries its actual track key. An existing single-track worker or
operator keeps its original permissions. Provision a catalog identity explicitly
before switching a previously scoped deployment.

The API listens at
`http://localhost:55400`. The HTTPS gateway accepts `*.targets.test` on
loopback port 55401 and uses ingress on 31338. Pin the temporary public
certificate printed at startup. The target's guest HTTP port is 8080.

## Startup and shutdown

Compose compiles the service binaries and runs [Supabase's worker registration](../../supabase/scripts/register-dev-workers.sql)
once before starting sandbox and ingress. Range also starts the API, gateway and
artifact builder. The builder registers the TOML inventory. Only a leased job
causes it to invoke a challenge entrypoint and register a private image and verifiers.

Keep the command in the foreground. Ctrl+C stops the workers and closes the
temporary Podman socket. Run `vp run dev:workers range down` or
`vp run dev:workers teaching down` to remove stopped services. Worker state
and compiler caches persist. Restart with the same project and scope.
Only the sandbox worker and range builder receive the Podman socket. Both can
control the account's containers. Run only trusted build inputs.

Stop the database separately when you finish with a project. Use
`bash infra/dev/podman.sh supabase --workdir cyber-range stop` for range or
`bash infra/dev/podman.sh supabase stop` for teaching. Both preserve local data.

## Rust build cache

Enter the development shell from the checkout. Both shells put the managed
`cargo` first on `PATH`. All worktrees use `~/.cache/ainigma/rust/`.

| Path | Contents |
|---|---|
| `target` | One Cargo target directory for every development build, including both Compose stacks |
| `cargo` | Cargo home and registry for the managed development shell |
| `locks` | Build and cleanup coordination |

Use the exported `CARGO_TARGET_DIR` to locate native binaries. The wrapper
rejects conflicting environment, command-line and Cargo config overrides.
Cargo distinguishes workspace crates by checkout. Compatible dependencies
are shared across checkouts. Shell and Compose use the same Rust compiler,
linker, target path and line-table debug information. Different feature
sets, profiles and compiler flags can still require different artifacts.

The launcher fetches the locked crates for the current host. Nix generates
the Compose overlay for the compiler and its dependencies. The builder runs
offline with read-only mounts for those tools, the registry and the source.
Its temporary Cargo home excludes host credentials and configuration. It
locks the target through publication so a concurrent build cannot overwrite
a binary being copied. The two stacks keep their own published binaries.

Before a build, the wrapper prunes incremental sessions older than seven
days when no build is active. Warm builds skip full scans for five minutes
unless free space is low or the budget changes. Run `cargo ainigma-cache`
to request an immediate sweep. The default **8 GiB** budget covers the
target and Cargo home. Set `AINIGMA_DEV_TARGET_LIMIT_GIB` to change it.
Above budget the collector aims for 75% of the limit. It also tries to keep
5 GiB free. It removes incremental data first, then the least recently used
dependency artifacts. It preserves registries and published binaries. This
is a soft limit. Builds can grow past it and cleanup skips busy caches.

Re-enter the shell after upgrading. Existing `~/.cache/ainigma/cargo-target`
and Podman Cargo volumes stay untouched. Older checkouts may still use them.
Crane continues to share its own dependency derivation for Nix builds and
checks. Run the isolated wrapper tests with
`nix develop .#range -c python3 infra/dev/test-cargo-cache.py`.
Once the runtime image is built, run
`nix develop .#range -c bash infra/dev/test-cargo-compose.sh` to verify
that a native build, a Compose build and another native build reuse the
same artifacts. This uses the shared cache and a disposable output volume.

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

For the [local catalog](../../apps/range-web/README.md#local-catalog-and-api),
set `RANGE_CATALOG_OWNER` to the enabled operator's UUID.
`vp run range:console:api` and `vp run range:provider:key` retrieve the API
login from the local range Vault. The host uses this login for the owner's
[subscription](../../packages/range-evaluation-runner/README.md#connect-the-subscription)
and [approved provider profiles](../../crates/ainigma-range-api/compatible.md).
The API login can manage one operator's provider entries through private
database functions. It cannot read Vault directly.

## Tests

`bash infra/dev/podman.sh bash infra/dev/test-registration.sh` tests both modes
with disposable Supabase databases on port 59322. It checks encrypted storage,
upgrade, restart, missing secrets and revoked access without building workers.

`vp run range:test:vault` verifies the TypeScript host and Rust credential
commands against a disposable range database. It uses synthetic tokens and
keys without contacting an external provider.

`vp run range:e2e` exercises the HTTP API and gateway with a disposable Supabase
project and two public tracks. `vp run range:supabase:test:workers` also exercises
database permissions, image layers, recovery and expiry. `vp run range:test:registration`
is the separate catalog registration check. The range tests reserve the same
ports as the development range workers. Run one range stack at a time.

Tests remove their own project after targets stop. On a failed drain, the error
identifies the retained Supabase directory. Set `AINIGMA_DEV_SUPABASE_DIR` to
that directory when restarting range workers to recover their original state.
