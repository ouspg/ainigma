---
title: Course compiler
description: The source of truth, workflow, and current implementation plan for course releases.
---

The course compiler is the boundary between authored course code, the learner web application,
Supabase operational state, and runtime workers. Its job is to validate the live course and produce
the reproducible snapshot used when its offering is archived. It must report mismatches before they
become a missing course, a broken task, or an incompatible worker deployment.

This page is the current architecture and working TODO list. Update it when the workflow or an
authority boundary changes. Temporary design notes may explain alternatives, but they do not
override this page.

The `ainigma` CLI currently provides offering bootstrap. Assignment publication remains a manual
database operation; the source compiler described here is not implemented yet. Existing web build
scripts and Rust worker commands are not that compiler. It is one module of the developer/operator tool;
dependency maintenance, runtime inspection, and eventual deployment share the executable without
becoming implicit compilation steps.

The implementation recommendation is **strict TypeScript on Node with Vite Plus**, using Sätteri's
native parser. Rust owns worker implementations, their contracts, and any future custom backend.
See [Implementation choice](course-compiler/implementation.md) for the rationale and correctness
requirements. This is intended as a permanent architecture, not a prototype awaiting a rewrite.

Dependency maintenance is tracked separately in [Dependency updates](course-compiler/dependency-updates.md).
That page is the working specification for repository-wide package-manager updates and its
implementation progress. Read-only npm discovery is the first repository-wide CLI slice; the
phases below track the course-compilation work.

Read-only deployment diagnostics and their TODOs are tracked in
[Runtime inspection](course-compiler/runtime-inspection.md).

## Authored MDX parsing

The compiler will parse course MDX through [Sätteri](https://satteri.bruits.org/) using its typed
JavaScript API. Sätteri performs Markdown and MDX parsing in Rust and uses Oxc for expressions; the
learner web application already uses this processor. Share the course extraction logic and parser
configuration with the web integration instead of maintaining a second regex or remark-based
interpretation of course source. This does not require changing the Nimbus documentation processor.

Sätteri recognizes frontmatter blocks but returns their raw contents. Decode supported YAML/TOML
with the corresponding parser, then validate the result; an AST or a parsed object alone is not a
validated course. See [Sätteri frontmatter](https://satteri.bruits.org/docs/features/#frontmatter).

Extract runtime-aware islands from MDAST and resolve them to registered component contracts through
their imports or declared bindings. Tag spelling or a `client:*` directive alone does not identify
a worker contract, and presentation-only islands need no worker. Reject unknown runtime contracts,
unresolvable bindings, spreads, and non-static contract-bearing properties with source locations.
Literal strings, numbers, booleans, arrays, and objects can be validated without executing authored
JavaScript; any additional expression support must be explicit and deterministic.

## Authority boundaries

| Concern                                             | Authority                                | Compiler responsibility                                       |
| --------------------------------------------------- | ---------------------------------------- | ------------------------------------------------------------- |
| Course identity, metadata, ordering, MDX, task keys | Git course source                        | Parse, validate, and compile                                  |
| Exact compiled release and source digests           | Compiler output registered in PostgreSQL | Produce immutable release metadata                            |
| Offering lifecycle, dates, enrollment, memberships  | Supabase                                 | Inspect and archive through constrained operations            |
| Worker implementation and runtime execution         | Rust worker sources and runtime          | Consume versioned worker contracts; serve compatible versions |
| Platform limits, secrets, providers, and egress     | Deployment environment                   | Request admission; the trusted platform grants or rejects it  |

Archived course-definition records in Supabase are a projection of a checked Git snapshot.
Enrollment, offerings, runs, leases, and other operational state remain database-owned; they are not
reconstructed from Git. The compiler must not silently edit authored files to match the database,
and the browser must not be responsible for creating or selecting a release.

## Identity model

These identifiers must remain distinct:

- `courseDefinitionKey` identifies the authored course definition in this instance, for example
  `software-hardware-security`.
- `courseDefinitionSlug` identifies its Git directory and may change only through an explicit
  migration.
- `offeringKey` identifies an operational course space, term, or cohort.
- `courseDefinitionReleaseId` identifies the immutable snapshot pinned when an offering is archived.
- `track_release_digest` identifies the exact safe compiled course artifact.
- `task_release_digest` identifies a task's interaction contract bound to one runtime digest.
- `runtime_digest` identifies the immutable task runtime definition and its declared implementation
  inputs, not merely a worker binary's version.
- Worker build digests identify exact executable artifacts. Capability and component contract
  versions identify supported behavior; they are not substitutes for build identity.

One deployed instance has at most one published offering. It renders the latest deployed definition
by key and may have no release pointer while active. Archiving must calculate and pin the exact
instruction, assignment, and runtime snapshot before changing the status to `archived`.

## Worker capabilities and version consistency

Workers are durable polling processes with declared capabilities and supported contract versions.
For each runtime-aware island, the compiler must verify that the referenced worker release exists
in the trusted contract/artifact inventory and supports the required capability, component contract,
configuration, and declared outputs. An offline check validates locally available pinned inputs;
a target check also inspects deployment support. Neither proves that a worker will remain available
later.

Authorization and compatibility have separate owners. The operator registers which backends a host
may run and which capabilities and labels it satisfies; that registration is the approved
deployment metadata, and it carries no versions. Compatibility belongs to the deployed track
contract: each generation is pinned to one exact published assignment version, and a builder
declares on every claim the version its contract builds for each assignment. The runtime hands it
only published versions with the same major that are not newer. The declaration can narrow what
the registration authorizes but never widen it, and work that no deployed builder declares stays
queued instead of failing. The runtime enforces this when claiming work and accepting results,
together with leases and fencing; inspection reports observed violations but cannot replace it.

Assignment versions are plain `MAJOR.MINOR.PATCH` with one rule: the newest code of a major must
build every older version of that major correctly. A patch changes only task internals, a minor may
change generated content or add outputs, and a major is anything else, such as a changed stage set,
answer format, removed output, or new worker requirement. Patch and minor releases deploy the
builder and then publish; queued and newly requested work of older versions in the same major is
served by the new code, so the two may run side by side. After a major, previous-major work waits
until it is drained or a builder that still declares that major is deployed.

Retain historical artifacts and results for audit. An archived offering keeps its pinned versions;
it can start work only while a deployed builder declares a compatible version, which for an old
major means deploying that contract and its build files alongside the current ones.

## Workflow

The proposed commands separate local validation, artifact creation, testing, and remote changes:

```text
ainigma course check
ainigma course build
ainigma course diff --target <offering-key>
ainigma course test
ainigma offering create
ainigma offering archive --target <offering-key>
```

`--target` identifies an offering, not an environment. Online operations must also resolve an
explicit deployment/profile. Dependency updates, infrastructure changes, and runtime inspection are
separate operations; archiving an offering does not implicitly upgrade or deploy workers.

### `course check`

Checks the local source tree without side effects:

- course metadata, stable keys, ordering, and references;
- MDX structure and generated web manifest inputs;
- task points and challenge identity;
- worker/TOML references and declared files;
- public/private artifact boundaries;
- runtime-aware component bindings, literal properties, capabilities, and pinned worker versions
  once those contracts exist.

With an explicit target, it may also perform a read-only Supabase inspection. It reports missing
external groups, releases, offerings, publication state, and digest mismatches. It never creates,
updates, or deletes database rows.

Without a target, the result makes no claim about database registration or live worker availability.
An unavailable target, insufficient permissions, or stale observation must be reported as unknown
or failed inspection, never as a clean deployment.

### `course build`

Creates a deterministic local artifact from the complete declared source closure. The artifact
contains learner-safe metadata and contracts, but no secrets, expected answers, private repository
paths, or private worker configuration. The build records canonical input bytes and their digests.
Private runtime inputs and any private artifacts must remain separate from this learner artifact.

### `course diff`

Classifies the change before deployment or archival:

- presentation-only;
- interaction-contract or task release;
- worker/runtime;
- resource, permission, or policy;
- operational offering.

The classification determines which review and deployment checks are required.
Local-versus-active differences describe pending changes. Active-versus-observed differences
describe runtime drift; the [inspector](course-compiler/runtime-inspection.md) must keep them distinct.

### `course test`

Runs deterministic representative task tests using production-compatible worker contracts. It
eventually verifies outputs, graders, cleanup, and idempotent retries. It is not part of the first
implementation slice.

### `offering archive`

Archives only the instance's current published offering. The trusted compiler/publisher consumes
canonical course data and Rust-owned interactive contracts, calculates all digests, uploads the
immutable historical artifact, and then atomically pins the complete release and marks the offering
archived. Digests and artifact references are outputs, never command arguments. Repeating a
completed archive is a no-op; failure before the database transition leaves the offering active.

After archival, historical instructions and database state remain readable. Enrollment,
publication, generation, submissions, instances, and other interaction stay locked. The only
user-facing state exception is an authorized, audited manual grading correction; resource cleanup
may still finish. Until canonical compilation exists, active assignment publication remains manual and the
publisher must not introduce a second assignment schema.

## Current implementation plan

### Phase 1 — establish the compiler boundary

- [x] Record the TypeScript/Node implementation recommendation and the `ainigma` executable name.
- [ ] Create one compiler/CLI workspace package with reusable modules, separate from legacy task
      generation commands; verify the pinned TypeScript/Vite Plus toolchain.
- [ ] Read course directories and parse the existing frontmatter contract.
- [ ] Validate unique definition keys, slugs, task keys, ordering, points, and referenced files.
- [ ] Generate one canonical course manifest from the checked source.
- [ ] Add fixtures for the current software/hardware course and both test courses.
- [ ] Make an explicit target check fail with an actionable diagnostic for the missing Supabase
      offering fixture, without requiring a database for offline validation.

### Phase 2 — connect the web manifest

- [ ] Replace the web-only manifest generation path with the compiler artifact or a compiler-owned
      compatible format.
- [ ] Verify that the Astro manifest and compiler manifest cannot silently diverge.
- [ ] Keep presentation content in Git; do not move course prose into Supabase.

### Phase 3 — inspect and build releases

- [ ] Add read-only Supabase target inspection.
- [ ] Define canonical release bytes and `track_release_digest`.
- [ ] Record source commit, compiler version, and input digests.
- [ ] Validate worker/TOML references and public/private artifact boundaries.
- [ ] Keep intended, published, and observed state separate; track live diagnostics in
      [Runtime inspection](course-compiler/runtime-inspection.md).

### Phase 4 — worker contracts and tests

- [ ] Generate versioned worker contracts from Rust worker definitions.
- [ ] Validate runtime-aware MDX components against those contracts.
- [ ] Resolve component bindings and static properties with compiler/web parity fixtures.
- [ ] Validate that a deployed builder declares a compatible version for every published
      assignment; reject unmet capabilities and labels.
- [ ] Specify canonical numeric/serialization rules and test shared contract fixtures with Rust.
- [ ] Add deterministic task builds, output validation, grader self-tests, and idempotent cleanup.

### Phase 5 — archival and synchronization

- [ ] Add constrained, idempotent release registration in Supabase.
- [ ] Add an atomic offering archive transition and enforce one published offering per instance.
- [ ] Admit runtime and platform policy before a release becomes launchable.
- [ ] Enforce the instance-wide worker binding at claim and completion, including draining upgrades
      and rejecting stale workers.
- [ ] Synchronize workers from immutable release/runtime records rather than from live frontend
      content.

## First milestone

The first useful course-compilation milestone is not archival. It is this invariant:

> A clean offline `ainigma course check` validates the supported source contracts needed to produce
> one internally consistent learner manifest. An explicit target check additionally reports the
> missing external registrations required to run it safely and eventually archive it.

Example target-check diagnostic for the missing-registration fixture, not a live deployment report:

```text
software-hardware-security
  Git definition:       OK
  learner manifest:     OK
  published offering:   found
  assignment mapping:   missing
  archive snapshot:     not created (active offering)
```

Until this milestone exists, adding more worker synchronization would make failures harder to
locate rather than safer.

## Documentation rules

- This page documents the current architecture and implementation sequence.
- `docs/src/content/_temporary/` contains exploratory notes and may be stale.
- `notes/` may contain detailed design material, but decisions that affect operation must be
  summarized here.
- Every compiler phase should document its input authority, output artifact, side effects, and
  idempotency behavior before implementation.
- Keep recommendations, implemented behavior, and example observations distinct. Mark a TODO
  complete only when its documented outcome exists and has been verified.
