# ainigma-artifact-builder

The artifact builder consumes PostgreSQL `build_assignment_artifact` work through
the existing lease-fenced queue API. A course contract selects an assignment's
shell entrypoint and declares its outputs. Adding another assignment does not
require a Rust recipe: publish its DB assignment, add a TOML entry and provide
the entrypoint and task files. The entrypoint may call a Nix flake, Podman, a
compiler, or other task-specific tools.

The bundled [course contract](contract/software_hardware_security.toml) covers
four shellcoding instances and the week 4 C++ download assignment. The example
launcher in `examples/software_hardware_security.rs` only loads that contract
and starts the reusable worker.

## Contract

The worker contract follows `course.toml`'s category, assignment, stage and
build structure. Its schema version is 2. `id` is the published DB
`assignment_key`; the assignment's `version` defaults to the top-level version.
Names and categories organize the contract, while PostgreSQL owns points,
submission policy, and published subparts.

```toml
schema_version = 2
course_definition_key = "example-course"
name = "Example course"
version = "1.0.0"

[[categories]]
number = 1
name = "Labs"

[[categories.assignments]]
id = "example-lab"
name = "Example lab"
backend = "instance" # static, artifact, or instance
stages = [{ id = "answer", flag = { kind = "pure_random" } }]

[categories.assignments.build]
directory = "assignments/example-lab"
builder = { shell = { entrypoint = "build.sh" } }
parameters = { LEVEL = "2" }

[[categories.assignments.build.output]]
kind = { instance = "image-id.txt" }

[[categories.assignments.build.output]]
key = "starter"
kind = { resource = "starter.tar.gz" }
media_type = "application/gzip"
```

`static` has no build or generated stages, and the DB marks it ready without
queue work. `artifact` needs at least one `resource` output. `instance` needs
exactly one `instance` output and permits zero or more resources. Its instance
output is a private local Podman image ID, not a learner download. Up to 16
resources may be declared. Output paths are relative to `AINIGMA_OUTPUT_DIR`.
Resources need stable output keys; their download names default to the file
basename and their media type to `application/octet-stream`.

`course_definition_key` is the reusable Git-authored course identity already
used by PostgreSQL. It is not an offering key: the same contract can be
published to successive offerings. The worker rejects a leased build whose
published course definition differs from this value.

The optional `readme` output reads UTF-8 text and registers
`{"text":"..."}` as DB `instruction_data`. `meta` reads a JSON object and
registers it directly. Both need output keys and are limited to 64 KiB of
encoded JSON. `internal` requires a regular file but does not publish it.
The current web download view does not render instruction data yet.

## Entrypoint protocol

The runner invokes `/bin/sh <entrypoint>` from the declared `directory`.
For `builder = { shell = {} }`, the entrypoint defaults to `entrypoint.sh`.
Entrypoint paths and output paths must be relative and cannot traverse upward.
The build directory may itself be a symlink, as in `course.toml`; the resolved
entrypoint must remain inside that directory. The entrypoint receives only a
small allowlist of host settings and these task inputs:

| Variable                 | Meaning                                                         |
| ------------------------ | --------------------------------------------------------------- |
| `AINIGMA_OUTPUT_DIR`     | Private directory where declared files must be written          |
| `AINIGMA_FLAGS_DIR`      | Private files named by stage ID, each containing its flag       |
| `AINIGMA_SEED_FILE`      | Private 64-hex-character build seed, stable for this generation |
| `AINIGMA_GENERATION_ID`  | Immutable generation UUID for stable image tags                 |
| `AINIGMA_ASSIGNMENT_KEY` | Published assignment key                                        |
| `AINIGMA_PARAM_<NAME>`   | Non-secret values from TOML `parameters`                        |

`TMPDIR` is the shared temporary area and is the only place Podman may be told
to write. Rootless Podman re-executes into a per-user namespace created once by
whichever service calls it first, so it never sees this unit's mounts, private
`/tmp`, or the read-only source bind. In the deployed topology only the sandbox
worker's state and runtime directories, the shared image store, and the Nix
store are visible to it, and its `--iidfile` and `podman cp` destinations must
live under `$TMPDIR` with the declared outputs copied into
`AINIGMA_OUTPUT_DIR` afterwards.

Flags and the build seed are derived with domain-separated HMAC-SHA256 from a
persistent `FLAG_SALT`, generation ID and assignment or stage ID. A queue retry
gets the same values. `pure_random` currently emits `flag{<32 hex>}` and its
stage ID must match a published generated-verifier subpart. Other flag kinds
from the older `course.toml` are not accepted yet: user-derived flags need a
learner identifier that the leased worker input does not expose.

For an instance assignment, the declared instance file must contain a full
lowercase `sha256:<64 hex>` local Podman image ID. The entrypoint builds it in
the same rootless Podman store used by the sandbox. The worker commits this ID
as the singular runtime artifact; the sandbox checks it before provisioning.
No OCI registry or image merge step is involved.
The worker leaves committed images in that store; image retention needs a
separate maintenance policy so live generations remain usable.

The worker checks all declared files are regular files within its scratch
directory, hashes downloads, uploads them to private Storage, registers
downloads and instruction data under the active DB lease, then commits the
artifact. An artifact assignment commits a digest of its output manifest.
An instance assignment queues the separate instance worker after commit; its
downloads become visible when the instance becomes ready. Static assignments
never enter this worker.

Entrypoints are trusted course code. They do not inherit `DATABASE_URL`, the
Storage token or `FLAG_SALT`; sensitive task inputs are private files rather
than command-line arguments. The runner stops the entrypoint's process group
when the lease is lost or the job times out. Task code and its exact versions
must be deployed alongside the matching published assignment version.

## Running and verification

The host needs a dedicated `ainigma_artifact_builder` database login,
`worker_hosts` registration, and `worker_assignment_support` for the published
backend and version. Downloads additionally need the scoped Storage uploader
credential. The runtime image and sandbox must share the local Podman store.

```sh
export DATABASE_URL='postgresql://builder-login:***@127.0.0.1:5432/postgres'
export PEPPER_KEY_ID='<active verifier pepper UUID>'
export FLAG_SALT='<persistent secret of at least 32 bytes>'
export SUPABASE_URL='https://supabase.example.invalid'
export SUPABASE_PUBLISHABLE_KEY='<publishable key>'
export AINIGMA_ARTIFACT_STORAGE_TOKEN='<scoped worker upload JWT>'
nix develop -c cargo run -p ainigma-artifact-builder --example software_hardware_security
```

Set `AINIGMA_COURSE_CONTRACT` to another validated TOML file and
`AINIGMA_PROJECT_ROOT` if task directories are relative to a different root.
`WORKDIR` selects the worker scratch root. `AINIGMA_ARTIFACT_BUILDER_ONCE=1`
claims at most one job for testing. The shellcoding script accepts
`EXTRA_PLATFORMS`; the week 4 script accepts `CXX`. Week 4 produces an x86_64
Linux ELF and therefore needs an x86_64 Linux worker for a full build.

Run `nix develop -c cargo test -p ainigma-artifact-builder --all-targets` for
contract, entrypoint, output and lease-loss tests. The disposable database and
Storage flow is `vp run supabase:test:storage`.
