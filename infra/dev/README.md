# Headless dev stack

One Compose project that runs Ainigma's challenge backend on a single Linux host
for development: the **sandbox worker** (Podman runtime) and the **challenge
ingress**, against the database of Ainigma's Supabase CLI project. No web front
end or edge proxy.

Requires Docker Engine or Podman with Compose v2, cgroup v2, Linux ≥ 5.13, and
Ainigma's Supabase running (`vp exec supabase start`). Not for staging or
production: those use `infra/nix/modules/challenge-workers.nix`.

## Use

```sh
cd infra/dev
echo 'AINIGMA_DEV_OFFERING=test-course-a-test-course-a-local' > .env  # gitignored
docker compose up -d              # build, register, start both workers
docker compose run --rm build     # after a source change; changed workers restart
docker compose run --rm register && docker compose restart ingress  # after supabase db reset
docker compose logs -f
docker compose down               # keeps caches and credentials; `down -v` removes all
```

`up` runs the build and registration first, so a failure in either stops it.

## Settings (`.env` or the environment)

| Variable                                          | Default                                              | Meaning                                                                                                                |
| ------------------------------------------------- | ---------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| `AINIGMA_DEV_OFFERING`                            | required                                             | Route key (survives a reseed) or ID of the offering the worker serves                                                  |
| `AINIGMA_DEV_PUBLIC_HOST`                         | `challenge.local.test`                               | Host participants are told to connect to; never loopback                                                               |
| `AINIGMA_DEV_INGRESS_PORT`                        | `31337`                                              | Published and advertised ingress port                                                                                  |
| `AINIGMA_DEV_GUEST_PORT`                          | `1337`                                               | TCP port the service listens on inside the sandbox image                                                               |
| `AINIGMA_DEV_INGRESS_BIND`                        | `127.0.0.1`                                          | Host address ingress is published on; `0.0.0.0` exposes it                                                             |
| `AINIGMA_DEV_ARTIFACTS`                           | volume `artifacts`                                   | Host directory of `file://` challenge archives, mounted at `/var/lib/ainigma-artifacts` (files must be world-readable) |
| `AINIGMA_DEV_WORKER_CPUS` / `_MEMORY`             | `4` / `4g`                                           | Cap on the whole sandbox-worker container                                                                              |
| `AINIGMA_DEV_TARGET_LIMIT_GIB`                    | `10`                                                 | Build output size that triggers a clean build                                                                          |
| `AINIGMA_DEV_SUPABASE_NETWORK` / `_DATABASE_HOST` | `supabase_network_supabase` / `supabase_db_supabase` | From `project_id` in `supabase/config.toml`                                                                            |
| `AINIGMA_DEV_ADMIN_PASSWORD`                      | `postgres`                                           | Local `supabase_admin` password, used only by `register`                                                               |
| `AINIGMA_DEV_PROJECT`                             | `ainigma-dev`                                        | Compose project, image and volume prefix (one per checkout)                                                            |

The sandbox profile is fixed in `compose.yaml`: four sandboxes of 1 CPU, 512 MiB
and 2 + 2 GiB.

To serve the cyber range's database (`cyber-range/supabase/`, started with
`vp run range:supabase:start`) instead, run a second Compose project with its own
`.env`, beside or instead of Ainigma's:

```sh
AINIGMA_DEV_PROJECT=ainigma-range-dev
AINIGMA_DEV_SUPABASE_NETWORK=supabase_network_ainigma-range
AINIGMA_DEV_DATABASE_HOST=supabase_db_ainigma-range
AINIGMA_DEV_OFFERING=test-course-a-test-course-a-local
AINIGMA_DEV_INGRESS_PORT=31338
```

The range API and its workers use this range database for both core and evaluation
records. The range API, operator web client and agent harness are planned as
[separate workspace packages](../../cyber-range/docs/specs/README.md#where-the-pieces-live).
Compose currently starts the sandbox and ingress workers. Its four-target host
limit is the effective local capacity. The range's ten-target host default is
the evaluation policy for a host with sufficient capacity. For a local image
that listens on port 8080, set `AINIGMA_DEV_GUEST_PORT=8080` on its worker.

## How it works

- **Build** (`build.sh`, builder image `rust:<rust-toolchain.toml>` + mold): the
  source is mounted read-only and built with `--locked`, so nothing is written to
  the checkout. The cargo registry and build output live in volumes. The package
  set is always the same, so dependencies are compiled once in one feature
  combination; a no-op build takes under a second. Each binary that changed is
  copied to the `bin` volume and renamed into place. Bump the image tag together
  with `rust-toolchain.toml`: rustup refuses a mismatch rather than downloading.
- **Reload** (`runtime.sh supervise`): each worker container runs its binary from
  the read-only `bin` volume and restarts only the process when that file is
  replaced or the process exits. The sandbox worker leaves its sandboxes running
  on SIGTERM and adopts them on start. Recreating the container (after a
  `compose.yaml` or Dockerfile change) stops them; the worker then cleans up.
- **Credentials** (`register`, `register.sql`): one-shot as `supabase_admin`.
  It generates each password once into its own volume (mode 0400, readable only
  by that worker's user) and creates or updates the logins
  `ainigma_instance_worker_dev` and `ainigma_ingress_dev`, each with only its
  capability role. It registers the worker host, the ingress host, the socket
  endpoint (peer UIDs 621 and 620) and their binding under fixed IDs. A run with
  changed settings against existing rows fails; reset the database to change them.
- **Podman** runs rootless as UID 621 inside a privileged container. The entry
  point hands the container's cgroup tree to that user, as systemd's
  `Delegate=yes` does, so each sandbox gets its CPU, memory and PID limits.
  Sandboxes map to unprivileged sub-IDs from 1000000. The outer container adds no
  seccomp or AppArmor layer: this is a development trade-off only.
- **Ingress** runs unprivileged as UID 620, read-only, and reaches the worker
  only through the shared socket volume.

## Connecting a client application

- **Database and API:** Ainigma's Supabase CLI ports (API `54321`, Postgres
  `54322`) or its Docker network.
- **Lab access:** a participant's ticket from `public.get_my_ingress_ticket()`;
  connect to the advertised host and port, send `AINIGMA/1 <ticket>\r\n`, expect
  `OK\n`, then the bytes are the lab's.
- **Another Supabase project** needs its own `project_id` and port block.

## Known limits

- **Ingress after a database reset:** ingress does not notice that its process
  registration was removed. It answers `ERR unavailable` until restarted.
- **Ubuntu 23.10 and later** restrict unprivileged user namespaces through
  AppArmor. Nested rootless Podman may need
  `kernel.apparmor_restrict_unprivileged_userns=0` on the host.
- **SmolVM is not included:** it needs `/dev/kvm` and a matching engine binary.

## Extending

- **Another Rust worker of this workspace:** add its package to `packages` in
  `build.sh`, and add a service from the `x-runtime` template with a
  `runtime.sh` role. Shared dependencies recompile once if it enables new
  features. Next planned: the external-access worker (GitHub), which needs no
  Podman and only its own login, credential volume and registration.
- **Projects outside this workspace** (another Cargo workspace, Go, a web app)
  belong in their own Compose project with their own build cache. To share the
  downloaded crates, give `cargo-registry` a fixed `name:` here and mount it as
  `external` there.
