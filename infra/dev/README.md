# Local workers

The [development stack](compose.yaml) runs the Rust services for either Supabase project.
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
ainigma dev generate all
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

Build, check and test default to the Rust workspace, all three web apps, the
range evaluation runner and the generated range client. Use `rust`, `web`,
`teaching`, `range`, `docs`, `runner` or `client` to narrow them. `range`
includes the range web app, runner and generated client checks; `web` covers
the three Astro apps. Run `ainigma dev test e2e` separately with the range ports
free. `doctor` reports tool versions, cache paths and disk use. `gc` runs the
[Cargo collector](#rust-build-cache), expires CLI-built Astro outputs older
than seven days under `~/.cache/ainigma/web/<checkout>/`, and reports the
private range builder Nix store. It leaves legacy caches, the Nix store, the
active builder cache, container images and database volumes alone.

Regenerate committed contract and generator outputs with `ainigma dev
generate [openapi|client|permissions|all]`. `openapi` builds the range API
binary in the managed Cargo cache and writes `cyber-range/openapi.json`;
`client` regenerates the TypeScript client and validators; `permissions`
regenerates `98_permission_defaults.sql`. `ainigma dev check client` verifies
the OpenAPI document and generated client files against the built API without
leaving build outputs in the checkout. Generated web builds stay under
`~/.cache/ainigma/web/<checkout>/` and Rust outputs stay in the managed Cargo
cache. Use `ainigma dev generate` rather than raw generator or Cargo commands.

## Teaching

Use the main project's local Supabase and an existing offering route key or ID.
The default ingress listens on loopback port 31337. Legacy instances use
guest port 1337. New instances can set the [service and readiness check](../../crates/ainigma-artifact-builder/README.md#instance-services) in TOML.

```sh
AINIGMA_DEV_OFFERING=test-course-a-test-course-a-local ainigma dev start teaching
```

## Range

Start the range Supabase project. Provision the development operator with the
setup command; the account comes from
[Supabase's personas](../../supabase/dev-personas.json), and its credentials are
cached locally and printed on every run. Set `RANGE_CATALOG_OWNER` to the local
operator UUID before starting the range.

```sh
bash infra/dev/podman.sh vp run range:supabase:start
bash infra/dev/podman.sh vp run range:supabase:vault:local
vp run range:supabase:operator
ainigma dev start range
```

The development operator's credentials are cached in `.ainigma/range-operator.json`
(git-ignored, mode 600). Running the setup command again prints the existing
credentials unchanged; if the cache is missing while the operator exists, it
reissues and caches new credentials automatically.

Open [the console](http://localhost:55410) and sign in with the operator's
password and authenticator. Astro serves live edits and forwards `/v1/` to
the Rust API on loopback port 55400. Use the exact `http://localhost:55410`
origin for the browser session. The API also serves agents on port 55400.

The builder reads
`tracks/ainigma-challenges/*/challenge.toml` at startup. Each direct child
directory can hold one track with its own unique `track_key`. Build paths
are relative to the root and must stay inside that track's directory.
When the track repository has a commit, the builder reads contracts and all
declared inputs from its committed `HEAD`. Use a standalone clone with its own
`.git` directory. Compose mounts the source root read-only. A repository with
no commits or a plain source directory uses the files on disk. Run
`ainigma dev restart range artifact-builder` to refresh the current catalog
after advancing `HEAD` or updating directory inputs. Directories without a
contract are ignored. Invalid contracts or duplicate keys fail registration.

To use the test tracks, materialize their declared inputs before starting the
stack.

```sh
fixture_dir=$(mktemp -d)
sh cyber-range/tests/challenges/prepare.sh "$fixture_dir/sources"
AINIGMA_CHALLENGE_ROOT="$fixture_dir/sources" ainigma dev start range
```

Keep the directory until the stack stops. The isolated test suites prepare their own copy.

The local operator, builder and sandbox share the database's `local-range`
catalog scope. Reserve that key for the catalog. Each manifest and published
release carries its actual track key. An existing single-track worker or
operator keeps its original permissions. Provision a catalog identity explicitly
before switching a previously scoped deployment.

The HTTPS gateway accepts `*.targets.test` on
loopback port 55401 and uses ingress on 31338. Trust the temporary development CA
printed at startup (`gateway-ca.pem`); the gateway serves a leaf certificate with
`serverAuth` EKU signed by that CA. Each target declares its guest port and
readiness in TOML. Legacy range tasks use HTTP 200 on `/ready` at port 8080.

### Run an older release

The `source_revision` in `GET /v1/releases` records the commit of a Git-backed
release. Select the published release in **Evaluations**. The running builder
reads the release commit from the configured clone and verifies its inputs.
Current and historical releases can use the same builder, with no checkout
change or restart.

Retain published commits under durable branches or tags in the track
repository. If a release's source is missing locally, fetch its retained ref
into the configured clone. The running builder can serve the release once it
verifies the local inputs. Use
`ainigma dev logs range artifact-builder` to inspect verification failures.

## Startup and shutdown

Compose compiles the service binaries and runs [Supabase's worker registration](../../supabase/scripts/register-dev-workers.sql)
once before starting sandbox and ingress. Range also starts the API, gateway and
artifact builder. The builder registers the TOML inventory. Only a leased job
causes it to invoke a challenge entrypoint and register a private image and verifiers.

Compose runs Astro for the range and watches Rust sources, SQLx metadata and
the shared chat guide in both development stacks. Changes trigger an incremental Cargo
build. A failed compile leaves all services running. Save another edit to retry.
Each successful build atomically replaces only changed binaries and the affected
processes restart automatically. Restart the stack after changing the workspace
manifest, lockfile, toolchain or installed frontend dependencies. Disposable
range suites keep their one-shot build.

The CLI starts a user systemd unit for this checkout. Closing the terminal
keeps it running. Use `ainigma dev logs range` to see startup progress and
`ainigma dev stop range` or `ainigma dev stop teaching` to stop that stack.
Worker state, database volumes and compiler caches persist.
Only the sandbox worker and range builder receive the Podman socket. Both can
control the account's containers. Run only trusted build inputs.

Stop the database separately when you finish with a project. Use
`bash infra/dev/podman.sh supabase --workdir cyber-range stop` for range or
`bash infra/dev/podman.sh supabase stop` for teaching. Both preserve local data.

## Rust build cache

Enter the development shell from the checkout. Both shells put the managed
`cargo` first on `PATH`. All worktrees use `~/.cache/ainigma/rust/`.

| Path     | Contents                                                                              |
| -------- | ------------------------------------------------------------------------------------- |
| `target` | One Cargo target directory for every development build, including both Compose stacks |
| `cargo`  | Cargo home and registry for the managed development shell                             |
| `locks`  | Build and cleanup coordination                                                        |

The range artifact builder uses a private writable Nix store seeded from the
host closures at `~/.cache/ainigma/range-builder-nix` (override with
`AINIGMA_DEV_BUILDER_NIX`). It must stay under `~/.cache/ainigma`; `doctor`
and `gc` report its path and size. Each stack start re-seeds the private store
when the launcher's Nix, jq or Rust C library paths change, and fails startup
if a required tool path is absent. Do not prune it while a range stack is
running; stop the range workers before removing it so the next start can seed
a fresh store.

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

Manage [OpenAI-compatible connections](../../crates/ainigma-range-api/compatible.md)
in **Models & harnesses**. The Rust API saves endpoint metadata in Supabase
and encrypts credentials in Vault.

## Tests

`bash infra/dev/podman.sh bash infra/dev/test-registration.sh` tests both modes
with disposable Supabase databases on port 59322. It checks encrypted storage,
upgrade, restart, missing secrets and revoked access without building workers.

`vp run range:test:vault` checks provider credential storage against a
disposable range database without contacting an external provider.

`ainigma dev test e2e` exercises the HTTP API, gateway, runner sidecar and browser console with a disposable Supabase
project and two public tracks. `vp run range:supabase:test:workers` also exercises
database permissions, image layers, recovery and expiry. `vp run range:test:registration`
is the separate catalog registration check. The range tests reserve the same
ports as the development range workers. Run one range stack at a time.

Tests remove their own project after targets stop. On a failed drain, the error
identifies the retained Supabase directory. Set `AINIGMA_DEV_SUPABASE_DIR` to
that directory when restarting range workers to recover their original state.
