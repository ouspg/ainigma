# ainigma-artifact-builder

The artifact builder consumes leased `build_task_artifact` work from PostgreSQL. Schema 3 TOML contracts select the task recipes and entrypoints. Choose one source configuration.

- Set `AINIGMA_CHALLENGE_ROOT` to the root of the local track repository. The worker discovers each immediate subdirectory containing `challenge.toml`, ordered by directory name. An ordinary directory or an unborn repository can supply development inputs.
- For a single contract, set `AINIGMA_TRACK_CONTRACT` and the corresponding `AINIGMA_PROJECT_ROOT`. Teaching deployments use this mode.

In range directory mode with a committed Git repository, the builder reads
contracts and declared build inputs from `HEAD` at startup. It records that
commit as `source_revision` in the inventory and the published release. Use
a standalone checkout with a self-contained `.git` directory. A plain
directory or unborn repository uses the files present at startup and retains
a content fingerprint for provenance.

Restart the worker to refresh the current catalog after changing its directory
or advancing `HEAD`. The builder registers the current inventory under the new
process identity. Missing tracks disappear from live discovery, and historical
releases remain available for reporting. An empty directory advertises no
tracks. A malformed contract, duplicate track key or symlink in the root fails
startup. Directory discovery permits 4,096 immediate entries and up to 32,768
declared source files totaling 512 MiB. Per-track limits are 4,096 files and
64 MiB.

## Serve published Git releases

The running builder reads the published commits in its authorized range scope
from PostgreSQL. It loads each available commit directly from the configured
repository and verifies the pinned tasks and settings against the release's
fingerprints. The same worker can serve verified historical releases alongside
its current inventory. A Git-backed release becomes eligible once a live
builder verifies its inputs and a compatible sandbox route is available.

Keep published commits reachable in the track repository. If a commit is
missing from the configured clone, fetch its retained ref using Git. The
running builder reads local Git objects and picks up newly available commits
without changing the checkout. Directory-based releases can be restored by
registering the original inputs again. See the [local stack instructions](../../infra/dev/README.md#run-an-older-release).

On NixOS, set `ainigma.artifactBuilder.contract = null` for range directory
mode. Set `ainigma.artifactBuilder.source` to an absolute path string for a
self-contained Git checkout readable by the service account outside its
protected home directories. Ordinary Git flake inputs omit the Git metadata
the builder needs to resolve commits.

## Task resource limits

Most tasks inherit the worker's resource allocation. To lower a limit, put
the optional fields directly under the affected `[[categories.tasks]]` entry,
before any nested tables. Each field takes the smaller of the deployment
ceiling and the task value. Omitted fields inherit the ceiling. There is no
track-wide override.

In teaching `track.toml` and Range `challenge.toml`, an instance task can
limit its target sandbox to 1–16 whole CPUs and 64–65,536 MiB of memory.
Declare one or both fields. Changing these limits requires a new task version.

```toml
sandbox_limits = { cpus = 1, memory_mib = 256 }
```

Range also accepts a separate budget for each of the evaluation harness
and proxy containers. It applies to each container individually. CPU is
measured in percent of one CPU. Temporary storage is per temporary mount.
Changing only these limits requires a new release. Existing releases stay pinned.

```toml
runner_limits = { cpu_percent = 50, memory_mib = 384, tmp_mib = 32, pids = 128 }
```

Use positive integers and at least 6 MiB for runner memory. An empty table,
an unknown field or a limit on a resource the task cannot control is invalid.
Choose values that leave enough room for startup. A very small memory budget
can terminate the process before the task is ready.

Upgrade both projects' database schemas and all relevant workers, runners and
APIs before publishing tasks with limits. Older workers can ignore the new
claim fields. Drain old workers before permitting these publications.

## Instance services

Use the same schema 3 service declaration in a teaching `track.toml` or a
range `challenge.toml`. Choose one of these examples under `[[categories.tasks]]`
before the build table.

```toml
# TCP is the default when only the guest port is given.
service = { port = 1337 }
```

```toml
service = { port = 22, readiness = { type = "ssh" } }
```

```toml
[categories.tasks.service]
port = 8080

[categories.tasks.service.readiness]
type = "http"
path = "/health/ready"
status = 204
```

Ports range from 1 to 65535. HTTP requires a local path and defaults to
status 200. See the [path and protocol rules](../../cyber-range/docs/specs/platform-backend.md#service-readiness).
Only instance tasks can declare a service. A change to the port, protocol,
path or expected status requires a new task version. A service declaration
never selects a host port, isolation policy or ingress credentials.

## Range contract and publication

A range contract declares `[ingress]`, task metadata and explicit build inputs. Its optional `duration_seconds` defaults to 120. Resolve `build.directory` from the configured root and keep it inside the directory containing the TOML. Both the entrypoint and `inputs` paths are relative to that build directory. The builder fingerprints and snapshots file bytes and executable bits when it loads an inventory. Builds use the verified snapshot.

```toml
schema_version = 3
track_key = "example-course"
name = "Example course"
version = "1.0.0"
duration_seconds = 1800

[ingress]
ticket_ttl_seconds = 300
max_concurrent_sessions = 4
bucket_capacity = 20

[[categories]]
number = 1
name = "Web"
category_key = "http"

[[categories.tasks]]
id = "example-task"
name = "Example task"
backend = "instance"
service = { port = 8080, readiness = { type = "http", path = "/ready", status = 200 } }
points = 10
alias = "example"
stages = [{ id = "answer", weight = 1, required = true, flag = { kind = "pure_random" } }]

[categories.tasks.build]
directory = "tasks/example"
inputs = ["src/server.py", "Containerfile"]
builder = { shell = { entrypoint = "build.sh" } }

[[categories.tasks.build.output]]
kind = { instance = "image-id.txt" }
```

The builder includes the entrypoint automatically. Listing it again in `inputs` is a duplicate and fails validation. The worker validates and snapshots the complete declared catalog at startup, then registers it atomically under its current process generation. Catalog registration does not queue builds. Operators publish with `POST /v1/publish` and `{"manifest_digest":"<digest>"}`. A target request creates leased generation work on demand. The builder commits its output and verifier set before the sandbox provisions that generation.

Maintenance provisions a dedicated builder role and host with instance support. The `source_track` label authorizes exactly one track. The `source_catalog` label delegates registration of new tracks to a trusted directory builder. Register the managed sandbox with that same catalog key first. Existing independent tracks and tracks belonging to another catalog cannot be adopted by a directory scan. The operator and its agents share the catalog scope. Build admission still requires a live registration for the exact release digest and task version.

## Entrypoint and output

For range jobs the builder invokes `/bin/sh <entrypoint>` in a private copy of the declared build files. The following variables describe the job.

| Variable                 | Meaning                                                           |
| ------------------------ | ----------------------------------------------------------------- |
| `AINIGMA_OUTPUT_DIR`     | Private directory for declared output files.                      |
| `AINIGMA_FLAGS_DIR`      | Private flag files for `pure_random` stages.                      |
| `AINIGMA_SEED_FILE`      | Private build seed, stable for a generation and retries.          |
| `AINIGMA_ANSWERS_FILE`   | Private JSON answer-key destination for builder-generated stages. |
| `AINIGMA_GENERATION_ID`  | Generation UUID, also used to identify the private image layer.   |
| `AINIGMA_ASSIGNMENT_KEY` | Published task key.                                               |
| `AINIGMA_PARAM_<NAME>`   | Non-secret TOML parameters.                                       |

For `instance` tasks the shell entrypoint writes the local Podman image ID (`sha256:` followed by 64 lowercase hexadecimal digits) to the declared output. The sandbox must share this private image store. A Dockerfile, Containerfile or Nix flake can be an input to the entrypoint. Keep the base and task layers reusable. Supply private files only to the last layer, outside the Nix store and shared build context. Include a generation marker even when a replacement reuses the same answers. Set the image label `io.ainigma.generation` to `AINIGMA_GENERATION_ID`. The builder verifies the local image ID, layer presence and label before accepting a managed output. The entrypoint owns the contents of the layers. When an entrypoint exits with status 126 or 127, the recorded reason names any PATH directories missing inside the worker, so a missing toolchain path is diagnosable even when entrypoint output is private.

The builder derives flags for managed stages from a stable secret and run-specific identity, writes them to the private flags directory and registers private verifiers under its lease. Replacement generations of a run retain the same answers. Keep the salt stable across restarts and replicas.

Set `PEPPER_KEY_ID` to the registration UUID returned by `register_task_verifier_pepper`. Keep the pepper and its Vault secret UUID in Supabase. Entrypoints do not inherit database credentials, Storage tokens or the builder salt.

Entrypoints are trusted deployment code. The worker stops the process group on lease loss, shutdown or timeout. The local `generate` command rejects range contracts. Keep committed images available through provisioning and any permitted retries, even when no container references them.

## Teaching contracts

Teaching uses the same worker. The public contract under `tracks/<track>/track.toml` can select build directories in a separate private checkout under `track-builds/<track>/`. Point `AINIGMA_PROJECT_ROOT` at that checkout. Teaching jobs must match the track key and major version. The worker accepts published versions up to its declared version within that major. Drain older majors or retain a compatible worker. Range jobs also require a matching source registration.

For `answer = { kind = "builder" }` stages, the entrypoint gets a seed derived from the persistent salt, generation ID and task ID. Retries reuse it. Write one JSON object to `AINIGMA_ANSWERS_FILE` with exactly one nonempty string per builder stage ID. The worker limits each answer to 128 UTF-8 bytes and the file to 16 KiB. It registers private verifiers and suppresses entrypoint diagnostics for these stages.

The worker hashes downloads before uploading them to private Storage. The `readme` and `meta` outputs supply instruction data. An `internal` output stays private. Static tasks use no generation worker.

## Worker configuration and local checks

Set `DATABASE_URL`, `PEPPER_KEY_ID`, `FLAG_SALT` and one of the source configurations above. For downloads set `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY` and a scoped `AINIGMA_ARTIFACT_STORAGE_TOKEN` together. Omit all three for an instance-only host. Keep service credentials in a secret manager.

Run local checks in the range development shell.

```sh
nix develop .#range -c cargo test --locked -p ainigma-artifact-builder --all-targets
nix develop .#range -c cargo clippy --locked -p ainigma-artifact-builder --all-targets -- -D warnings
```

The end-to-end tests use a disposable Supabase project and the same Compose services as local development. See [range fixture instructions](../../cyber-range/README.md#run-the-local-fixture) and the [shared development stack](../../infra/dev/README.md). Tests do not require private challenge content or an LLM. A new run requires a current builder registration and an authorized, live sandbox and ingress route.
