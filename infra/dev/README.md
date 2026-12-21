# Local development

From the repository root on Linux, use a dedicated rootless Podman account with
cgroup v2, subordinate UIDs/GIDs, user systemd and a working Nix daemon.

```sh
./ainigma dev install
./ainigma dev doctor
```

Use the [repository launcher](../../ainigma) for local builds, checks, tests and services.
It enters the pinned shell automatically or reuses the checkout’s active shell.
One checkout can own each stack's ports at a time.

TODO: derive local development from the production runner and service configuration.

## Teaching

```sh
./ainigma dev start teaching
```

Open [localhost:4323](http://localhost:4323). To change the default offering
(`test-course-a-test-course-a-local`), set `AINIGMA_DEV_OFFERING` to an existing
route key or ID before starting. Ingress listens on loopback port 31337.

## Range

Use a standalone clone at `tracks/ainigma-challenges` or set `AINIGMA_CHALLENGE_ROOT`
to a trusted source directory. Build inputs can control this account's Podman containers.

```sh
./ainigma dev run range:supabase:start
./ainigma dev run range:supabase:vault:local
./ainigma dev run range:supabase:operator
./ainigma dev start range
```

Open **[http://localhost:55410](http://localhost:55410)**. Sign in with
the printed password and authenticator. The command provisions the development
operator with a display name and verifies the TOTP factor. Rerun
`./ainigma dev run range:supabase:operator` to show the cached credentials.
A missing `.ainigma/range-operator.json` causes reissue. Configure provider
connections for the signed-in operator in **Models & harnesses**.

| Local endpoint                     | Port  |
| ---------------------------------- | ----- |
| Rust API                           | 55400 |
| HTTPS gateway for `*.targets.test` | 55401 |
| Range ingress                      | 31338 |

Trust the `gateway-ca.pem` printed at startup for target HTTPS. Define
[ports and readiness](../../crates/ainigma-artifact-builder/README.md#instance-services)
in each track's `challenge.toml`.

### Preview results with two operators

```sh
./ainigma dev start range-preview
./ainigma dev logs range-preview
```

Open `http://127.0.0.1:59410` in the browser. The preview serves a snapshot
of this checkout's built console from the Rust API. Supabase uses a disposable
project on loopback ports 59320–59329. The separate browser hostname keeps
preview sign-ins separate from the console at `http://localhost:55410`.

In a private terminal, run
`./ainigma dev exec node cyber-range/supabase/tests/fixtures/preview-login.mjs`
to display both test logins with current TOTP codes. Rerun it for fresh codes.
The logs also identify the private JSON files containing the authenticator
setup keys. Use separate browser profiles to compare accounts side by side.
Both operators can browse synthetic reports, usage, estimates and telemetry.
Use **All**, **Mine** and the operator filter to compare views. The preview
uses independent sample connections to `preview.invalid`. The accounts and
Vault are disposable. Use test credentials only. You can queue evaluations,
but there is no inference runner or challenge worker in the preview.

Run `./ainigma dev restart range-preview` to rebuild from the checkout and
start fresh fixtures. Run `./ainigma dev stop range-preview` to remove its
database, accounts and temporary files.

### Refresh tracks

Use one unique `track_key` per `*/challenge.toml`. Keep inputs inside that track.
Git checkouts need their own `.git` directory. Commit changes first. Plain
directories and repositories without commits use files on disk.

```sh
./ainigma dev restart range artifact-builder
./ainigma dev logs range artifact-builder
```

To use fixtures instead, start with the range stopped. Keep the directory until shutdown.

```sh
fixture_dir=$(./ainigma dev exec mktemp -d -p /tmp)
./ainigma dev exec sh cyber-range/tests/challenges/prepare.sh "$fixture_dir/sources"
AINIGMA_CHALLENGE_ROOT="$fixture_dir/sources" ./ainigma dev start range
```

### Run an older release

Select the release in **Evaluations**. Keep published commits on branches or tags.
If `source_revision` is missing, fetch the retained ref into the builder's clone.

## Development CLI

| Action                         | Command                                                                                  |
| ------------------------------ | ---------------------------------------------------------------------------------------- |
| Start and follow logs          | `./ainigma dev watch range`                                                              |
| Start docs on port 4324        | `./ainigma dev start docs`                                                               |
| Check all stacks               | `./ainigma dev status`                                                                   |
| Inspect or restart one service | `./ainigma dev logs teaching ingress` or `./ainigma dev restart teaching ingress`        |
| Build all, check, lint or test | `./ainigma dev build`, `./ainigma dev check`, `./ainigma dev lint`, `./ainigma dev test` |
| Check a Rust crate             | `./ainigma dev check rust ainigma-range-api`                                             |
| Run matching Rust tests        | `./ainigma dev test rust ainigma-range-api standings`                                    |
| Lint or format files           | `./ainigma dev lint js apps/range-web`, `./ainigma dev fmt js docs/AGENTS.md`            |
| Build one site                 | `./ainigma dev build range-web`                                                          |
| Run an existing script or tool | `./ainigma dev run range:check-runner`, `./ainigma dev exec node --version`              |
| Regenerate contracts           | `./ainigma dev generate all`                                                             |
| Check generated files          | `./ainigma dev check client`                                                             |
| List targets and options       | `./ainigma dev help`                                                                     |

Astro and Rust reload edits. Save again after a failed Rust build. Restart the
stack after changing manifests, lockfiles, dependencies or toolchains.

### How commands run

The [launcher](bin/ainigma) enters the pinned shell and maps each command to a
[Just recipe](justfile). For example, `./ainigma dev test range` runs the web,
runner and client suites in order. A failure stops the sequence. Run
`./ainigma dev list` to see the recipes and `./ainigma dev help` for CLI syntax.
Just requires UTF-8 arguments, including file names passed through `dev exec`.

Keep workflow dependencies and simple commands in the Justfile. Use
[the shell helpers](operations.sh) for work that needs locks, temporary files,
or careful argument handling. Run `./ainigma dev lint cli` and
`./ainigma dev test cli` after changing the launcher or recipes.

### Nix store diagnostics

The launcher checks the pinned Just and Cargo executables before reusing a
shell. If either is missing or unusable, it tries to load the shell once.

- `./ainigma dev doctor` checks cached direnv links and looks for missing
  dependencies of cached shell profiles. It also reports tool and cache status.
- `./ainigma dev check nix` runs the same link checks, then creates a temporary
  profile for the current flake and asks Nix to verify the contents and trust of
  the shell and its dependencies.
- `./ainigma dev repair nix` asks Nix to restore missing outputs from the cached
  shell profiles, loads the locked shell, checks it for additional missing
  outputs and runs the same verification. Both commands work even if Just
  cannot start. A failure to load the shell can prevent discovery of new paths.

An ordinary symlink can break if its target is collected. A registered
[Nix garbage collection root](https://nix.dev/manual/nix/stable/package-management/garbage-collector-roots)
protects the paths it references and their dependencies in that store. On a
shared store the daemon may deny repairs. In that case, give the listed paths
to the store administrator. On an overlay, the host may need to restore the
shared store or provide a consistent snapshot. Do not run the checkout as root.

## Startup and shutdown

Closing the terminal or stopping log follow leaves the stack running.
`./ainigma dev stop range` and `./ainigma dev stop teaching` keep Supabase and data.
To stop each database separately, run

```sh
./ainigma dev exec supabase --workdir cyber-range stop
./ainigma dev exec supabase stop
```

## Build caches

Use `./ainigma dev doctor` to see paths and disk use. Local Cargo commands and
workers share `~/.cache/ainigma/rust`. Dependencies are shared across worktrees.
Workspace crates have checkout-specific fingerprints. Keep `CARGO_TARGET_DIR`
and `CARGO_HOME` unchanged. The flake’s release builds use crane separately.

The default soft budget is 8 GiB. Set `AINIGMA_DEV_TARGET_LIMIT_GIB` to tune it.
Routine checks reuse the last scan for five minutes. Above budget, cleanup
targets 75% of the limit. Below 2 GiB free, cleanup aims to restore 3 GiB free.
It prefers removing incremental data before evicting dependencies.

Astro outputs go under `~/.cache/ainigma/web/<checkout>/<site>/dist`. Builds of
the same site in one checkout serialize. Different sites can build concurrently.
The runner and client ship TypeScript source, so their build targets type-check it.

`./ainigma dev gc` waits for active builds and forces a cache sweep. It expires
week-old incremental sessions and inactive web builds. It leaves registries,
published binaries, Podman data and Nix stores alone.

### How Cargo reuses builds

Cargo tracks changes to sources, features, profiles and compiler options.
The [development wrapper](bin/cargo) gives each checkout a stable
[`RUSTC_WORKSPACE_WRAPPER`](https://doc.rust-lang.org/cargo/reference/environment-variables.html)
path pointing to `/usr/bin/env`. Cargo includes the path in the fingerprints of
workspace crates. This keeps two checkouts with identical package names and
versions distinct while letting them reuse compatible dependencies. Clippy
uses its own wrapper and tracks the checkout through `CLIPPY_CONF_DIR`.

`./ainigma dev test cli` builds and tests two offline workspaces in a disposable
cache. It verifies the binaries and Cargo's freshness reports across worktrees,
feature switches, release builds, explicit targets, compiler flags and source
edits. It also checks formatting, Clippy, the worker handoff and cache cleanup.
The fixture needs an executable temporary filesystem with over 3 GiB free to
avoid emergency pruning.

### Rust release builds in CI

The [Rust workflow](../../.github/workflows/rust.yml) restores a previous
archive on a source edit. Nix checks each package's inputs and reuses matching
outputs. A successful branch push saves the changed binaries under a new key.
Pull requests can restore these archives. Only pushes save them.

The shared [Crane build](../nix/lib/rust-workspace.nix) prepares workspace
checks and each package's build and test dependencies. A Cargo manifest,
lockfile or toolchain change can rebuild the entire set. For an API-only
edit, expect the API, formatting and Clippy to run. The other workers should
reuse their previous outputs. Check the build log for `Compiling` lines
to distinguish compilation from restoring the archive.

## Worker credentials

For Vault upgrades, stop workers and retain the original database and credential
volumes together. Startup imports credentials. Retry interruptions with the
same project and offering. Restore missing Vault data, including the builder salt.

To register separately or migrate an older file-based subscription, run only
the applicable command.

```sh
AINIGMA_DEV_OFFERING=test-course-a-test-course-a-local ./ainigma dev run dev:workers teaching register
./ainigma dev run dev:workers range register
RANGE_CHATGPT_MIGRATE_OWNER="$operator_uuid" ./ainigma dev run range:provider:migrate
```

## Tests

`./ainigma dev test` runs Rust, CLI, JavaScript and Pulumi tests. Run database
and integration suites explicitly.

- `./ainigma dev test db` creates a disposable teaching project with the standard
  fixtures on ports 57320–57329.
- `./ainigma dev test range-db` creates an unseeded disposable range project on
  ports 58320–58329.
- `./ainigma dev test auth` needs the running, seeded teaching database. It builds
  the app with that project’s public settings and checks sign-in and session handling.

Both disposable database suites can run alongside the live stacks. They check
schema drift and can generate a migration for review if they find changes.

The following worker suites also require the normal range ports to be free.
Run one suite at a time.

```sh
./ainigma dev run range:test:vault
./ainigma dev test e2e
./ainigma dev run range:supabase:test:workers
./ainigma dev run range:test:registration
```

If cleanup fails, use the reported directory as `AINIGMA_DEV_SUPABASE_DIR`
when restarting the disposable workers.
