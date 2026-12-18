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
the printed password and authenticator. Rerun `./ainigma dev run range:supabase:operator`
to show credentials. A missing `.ainigma/range-operator.json` causes reissue.

The CLI reads the default operator UUID from the local staff fixture. To use
another enabled operator, set `RANGE_CATALOG_OWNER` to their UUID. Reserve `local-range` for the shared catalog.

| Local endpoint                     | Port  |
| ---------------------------------- | ----- |
| Rust API                           | 55400 |
| HTTPS gateway for `*.targets.test` | 55401 |
| Range ingress                      | 31338 |

Trust the `gateway-ca.pem` printed at startup for target HTTPS. Define
[ports and readiness](../../crates/ainigma-artifact-builder/README.md#instance-services)
in each track's `challenge.toml`.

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

## Worker credentials

For Vault upgrades, stop workers and retain the original database and credential
volumes together. Startup imports credentials. Retry interruptions with the
same project and offering. Restore missing Vault data, including the builder salt.

To register separately or migrate an older file-based subscription, run only
the applicable command.

```sh
AINIGMA_DEV_OFFERING=test-course-a-test-course-a-local ./ainigma dev run dev:workers teaching register
./ainigma dev run dev:workers range register
RANGE_CHATGPT_MIGRATE_OWNER="$RANGE_CATALOG_OWNER" ./ainigma dev run range:provider:migrate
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
