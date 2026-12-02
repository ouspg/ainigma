# ainigma-artifact-builder

The artifact builder consumes PostgreSQL `build_assignment_artifact` work through
the existing lease-fenced queue API. A course contract selects an assignment's
shell entrypoint and declares its outputs. Adding another assignment does not
require a Rust recipe: publish its DB assignment, add a TOML entry and provide
the entrypoint and task files. The entrypoint may call a Nix flake, Podman, a
compiler, or other task-specific tools.

The worker binary is course-agnostic. At startup it reads the contract named by
`AINIGMA_TRACK_CONTRACT` and resolves each assignment's build directory under
`AINIGMA_PROJECT_ROOT`; nothing about a course is compiled into it, so a
contract or task change needs no Rust change. It refuses to start without a
contract.

## Where a course lives

A course has a public part and a private part:

- `courses/<course>/` in this repository holds the instructions and the course
  contract, `track.toml`. The
  [Software and Hardware Security contract](../../courses/software-hardware-security/track.toml)
  covers four shellcoding instances and the week 4 binary and document
  assignments.
- `course-builds/<course>/` holds the build files: entrypoints, generators and
  task flakes. They show how tasks are solved, so each course keeps them in its
  own private repository, cloned into this checkout at that path. This
  repository ignores `course-builds/`.

The contract's `directory` values are relative to the build repository's root,
which the worker receives as `AINIGMA_PROJECT_ROOT`. Task flakes resolve
through Git, so stage or commit new build files before running them.

The six published Software and Hardware Security assignments predate this
split and keep `crates/ainigma-artifact-builder/assignments/...` as their
`directory`, because that string is part of a published content digest. The
course's build repository carries a symlink at that path back to its own root.
New assignments name their task directory directly.

## Contract

The worker contract follows `track.toml`'s category, assignment, stage and
build structure. Its schema version is 2. `id` is the published DB
`assignment_key`; the assignment's `version` defaults to the top-level version.
Names and categories organize the contract, while PostgreSQL owns points,
submission policy, and published subparts.

```toml
schema_version = 2
track_key = "example-course"
name = "Example course"
version = "1.0.0"

[[categories]]
number = 1
name = "Labs"

[[categories.assignments]]
id = "example-lab"
name = "Example lab"
backend = "instance" # static, artifact, or instance
stages = [{ id = "answer", answer = { kind = "builder" } }]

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

`track_key` is the reusable Git-authored course identity already
used by PostgreSQL. It is not an offering key: the same contract can be
published to successive offerings. The worker rejects a leased build whose
published course definition differs from this value.

The optional `readme` output reads UTF-8 text and registers
`{"text":"..."}` as DB `instruction_data`. `meta` reads a JSON object and
registers it directly. Both need output keys and are limited to 64 KiB of
encoded JSON. `internal` requires a regular file but does not publish it.
The current web download view does not render instruction data yet.

## Entrypoint protocol

The runner invokes `/bin/sh <entrypoint>` from the declared `directory`,
relative to `AINIGMA_PROJECT_ROOT`. The directory strings are part of each
assignment's content digest, so changing one requires a republish.
For `builder = { shell = {} }`, the entrypoint defaults to `entrypoint.sh`.
Entrypoint paths and output paths must be relative and cannot traverse upward.
The build directory may itself be a symlink, as in `track.toml`; the resolved
entrypoint must remain inside that directory. The entrypoint receives only a
small allowlist of host settings and these task inputs:

| Variable                 | Meaning                                                         |
| ------------------------ | --------------------------------------------------------------- |
| `AINIGMA_OUTPUT_DIR`     | Private directory where declared files must be written          |
| `AINIGMA_FLAGS_DIR`      | Private flag files for legacy `pure_random` stages              |
| `AINIGMA_SEED_FILE`      | Private 64-hex-character build seed, stable for this generation |
| `AINIGMA_ANSWERS_FILE`   | Private JSON answer-key destination for `builder` stages        |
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

The build seed is derived with domain-separated HMAC-SHA256 from persistent
`FLAG_SALT`, generation ID and assignment ID. A queue retry gets the same seed.
For `answer = { kind = "builder" }` stages, the entrypoint uses this seed and
writes a UTF-8 JSON object to `AINIGMA_ANSWERS_FILE`: exactly one string value
per declared builder stage, keyed by stage ID. The file is capped at 16 KiB;
each answer must be nonempty and at most 128 UTF-8 bytes. The worker registers
the answers as private generated verifiers before committing; it never uploads
the key or includes it in build logs. Entrypoint stderr is suppressed for such
builds because answers are not known early enough to redact safely.

Legacy `flag = { kind = "pure_random" }` stages remain supported. The worker
derives their `flag{<32 hex>}` values and writes them under `AINIGMA_FLAGS_DIR`.
For a bounded indicator pool that may repeat across generations, a builder
stage can set `allow_generated_answer_reuse = true`; it defaults to false so
generated flags remain reuse-protected. This policy becomes part of the
published immutable subpart identity.

Task 1 patches the one reviewed key literal in its pinned x86_64 ELF
example and computes its matching ciphertext from the seed. It never executes
the ELF, so an artifact-only build can run on macOS while still distributing a
Linux challenge. The assignment source tree includes a pinned copy of the
public course example; the adapter rejects unexpected template changes.
`week4_task1.cpp` remains a readable reference for the XOR transformation.

The Task 2 adapter uses the reviewed generator in its own `source/` folder with the
private seed, publishes a deterministic four-document ZIP, and keeps its 12-field
answer key outside the student bundle. The PDF questions include recovering the
decoded alert message; the Office questions trace the macro through its encoded
command and written script to the launched program. The per-generation PDF
message remains reuse-protected, unlike the bounded indicator pools.
Its Python with `olefile` and `oletools` comes from the task's own `flake.nix`,
which `build.sh` runs with `nix run`; neither the worker host nor the dev shell
provides those packages. The ZIP is unencrypted because it is delivered through
private Storage, not an antivirus-sensitive email gateway.
The deployed worker reads two immutable Nix store paths: the contract and the
course's private build repository, pinned as a `flake = false` flake input.
The NixOS module points `AINIGMA_TRACK_CONTRACT` and `AINIGMA_PROJECT_ROOT`
at them; there is no per-file packaging list.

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

The host supplies only general tools: a shell, coreutils, Nix and Podman.
Anything an assignment needs beyond those, including any interpreter, belongs
in a flake inside its own build directory, pinned by that directory's
`flake.lock`, so adding a dependency never touches the worker's NixOS module.

Entrypoints are trusted course code. They do not inherit `DATABASE_URL`, the
Storage token or `FLAG_SALT`; sensitive task inputs are private files rather
than command-line arguments. The runner stops the entrypoint's process group
when the lease is lost or the job times out.

## Versions

Assignment versions are plain `MAJOR.MINOR.PATCH`. On every claim the worker
declares each contract assignment with its version, and the database hands it
a job only when the published version has the same major and is not newer.
Operator-registered `worker_assignment_support` carries no versions: it
authorizes a host for a backend and the capabilities and labels it satisfies.

- Patch: task internals only (toolchain, refactor); the same seed produces
  the same answers and files.
- Minor: generated content or added outputs may change; stage IDs, answer
  format, scoring and worker requirements stay the same.
- Major: anything the newest code cannot build correctly for an older version
  of the same major, such as an added, removed or renamed stage, a changed
  answer format, a removed or renamed output, or new required capabilities or
  labels.

Release a patch or minor by deploying the worker, then publishing. Published
work that no deployed worker declares stays queued rather than failing, so the
order is safe to get wrong. After a major, queued work of the previous major
waits for a worker that still declares it: drain it first, or keep the old
contract and build files deployed until the queue is empty. An archived
offering that must keep building an old major needs the same.

## Generating one assignment locally

`generate` builds a single assignment through the same entrypoint protocol and
output checks as the worker, without a database, Storage or a registered host:

```sh
export AINIGMA_TRACK_CONTRACT="$PWD/courses/software-hardware-security/track.toml"
export AINIGMA_PROJECT_ROOT="$PWD/course-builds/software-hardware-security"
nix develop -c cargo run -p ainigma-artifact-builder -- \
  generate week4-malware-task-2 /tmp/ainigma-generated
```

It derives the seed and flags from a throwaway secret created for that run, so
its answers verify nothing. For that reason it prints them, along with each
download's path and digest, and shows the entrypoint's standard error. The
output directory is created if needed and each run adds a new generation
directory to it. Shellcoding instances still need a Linux Podman host.

## Running and verification

For the local software/hardware-security offering, start Supabase CLI first,
then run this from the repository root on macOS or Linux:

```sh
vp run local:artifact-builder
```

This is the registered Rust worker, not a direct task adapter. The command
creates or reuses a dedicated local database login, an artifact-builder host,
`artifact` backend support, and persistent login/salt/pepper
secrets in local Supabase Vault. It signs the same scoped Storage upload token
as the deployed worker from the local CLI key, then runs the Rust binary
through `nix develop`.
Leave it running while a local learner starts either Week 4 assignment in the
web workspace; it polls the queue and stores the generated files in private
Storage. Deactivating the host revokes its Storage upload authority.
`vp run local:artifact-builder --once` claims at most one job and exits;
`--setup-only` registers the worker without starting it. This local host
advertises no instance support, so queued Week 3 shellcoding work is untouched.
The command refuses non-loopback Supabase endpoints and never resets the DB.

The host needs a dedicated `ainigma_artifact_builder` database login,
`worker_hosts` registration, and `worker_assignment_support` for each backend
it builds. Downloads additionally need the scoped Storage uploader credential.
The runtime image and sandbox must share the local Podman store. Week 3
shellcoding assignments use worker-supplied `pure_random` flags; the Week 4
artifact assignments use builder-supplied answers.

```sh
export DATABASE_URL='postgresql://builder-login:***@127.0.0.1:5432/postgres'
export PEPPER_KEY_ID='<active verifier pepper UUID>'
export FLAG_SALT='<persistent secret of at least 32 bytes>'
export SUPABASE_URL='https://supabase.example.invalid'
export SUPABASE_PUBLISHABLE_KEY='<publishable key>'
export AINIGMA_ARTIFACT_STORAGE_TOKEN='<scoped worker upload JWT>'
export AINIGMA_TRACK_CONTRACT="$PWD/courses/software-hardware-security/track.toml"
export AINIGMA_PROJECT_ROOT="$PWD/course-builds/software-hardware-security"
nix develop -c cargo run -p ainigma-artifact-builder
```

`AINIGMA_TRACK_CONTRACT` is required. `AINIGMA_PROJECT_ROOT` is the course's
build repository and defaults to the current directory.
`WORKDIR` selects the worker scratch root. `AINIGMA_ARTIFACT_BUILDER_ONCE=1`
claims at most one job for testing. The shellcoding script accepts
`EXTRA_PLATFORMS`; shellcoding instance builds still need a Linux Podman host.
Both Week 4 artifact builds can run as host processes on macOS.

Run `nix develop -c cargo test -p ainigma-artifact-builder --all-targets` for
contract, entrypoint, output and lease-loss tests. Run each Week 4 task's
Python unittests with its own toolchain, from its build directory:
`nix run path:.#python -- -m unittest`. The shared `seeded_flag.py` tests run
from the course root with Task 1's:
`nix run path:week-04-reverse-engineering#python -- -m unittest`. The disposable database
and Storage flow is `vp run supabase:test:storage`; it runs the Rust worker on
the host, analyzes the learner downloads, and grades every Task 2 subpart.
Correct submissions do not consume the failed-attempt budget, so all 12 Task 2
answers are checked consecutively without sleeps or rate-limit bypasses.
