# Ainigma cyber range plan

An operator publishes an immutable track release, issues an agent key and starts an evaluation. The agent requests isolated targets, submits flags and reports measurements. The server records time and awards each solve once. A benchmark repeats this process under recorded conditions so operators can compare products, harnesses or models.

## How to use this plan

**Specify observable behavior, ownership, security boundaries and durable invariants.** Implementation details are illustrative unless identified as architectural decisions. Inspect current Ainigma contracts first. Prefer the simplest compatible design and change a proposed mechanism when a better one preserves the requirements. Update the relevant acceptance cases when behavior changes.

- **Architecture** — deploy the range separately with the shared execution core, a [native Astro operator app](platform-ui.md#12-native-astro) and an independent runner. The [Rust API](platform-backend.md#7-api-contract) uses `utoipa` to generate OpenAPI 3.1 for TypeScript client generation.
- **Harness control** — build the runner and Ainigma’s custom harness in [TypeScript with Vite+](#typescript-standards). Require [ACP v2](agent-harness.md#agent-client-protocol-v2) for control sessions. The first MVP uses direct inference only. The inference proxy is an optional later addition.
- **Decide during implementation** — URLs, JSON layouts, status mappings, database representation, TypeScript client generator, page structure and refresh strategy.
- **First milestone** — [one disposable evaluation](test-plan.md#first-complete-evaluation) with the real local database and workers. Verify scoring, timing, measurement, isolation, retry, expiry and cleanup from the first evaluation. Then add comparisons and the full pack. See the [implementation sequence](platform-backend.md#11-implementation-sequence).

## Where the pieces live

| Component                                                                          | Responsibility                                                                                                                                         |
| ---------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| [Shared core](../../../supabase/schemas/README.md) and [workers](../../../crates/) | Profiles, offering membership, publication, generations, scoring evidence, operations, target lifecycle and ingress admission.                         |
| [Range Supabase project](../../supabase/)                                          | Supabase Auth, core and the [range module](../../supabase/schemas/range/) share one PostgreSQL database, separate from teaching.                       |
| [Range API](platform-backend.md#2-architecture-and-trust-boundaries)               | Proposed Rust crate `crates/ainigma-range-api/`. Authorizes callers and connects to range Postgres through SQLx with a dedicated login.                |
| [Operator app](platform-ui.md)                                                     | Proposed Astro package `apps/range-web/`. Manage catalog, keys and runs, inspect evidence and compare results.                                         |
| [Evaluation runner](agent-harness.md)                                              | Proposed Node.js CLI in `packages/range-evaluation-runner/`. Coordinate trials and collect usage from native or custom harnesses.                      |
| [Benchmark](benchmark.md)                                                          | Defines fair comparisons, holdouts, clocks and reporting. An optional [inference proxy](benchmark.md#3-inference-proxy) can meter calls after the MVP. |
| [Development pack](challenge-pack-implementation-plan.md)                          | Thirteen tasks. A private track build repository owns task sources, images and tests.                                                                  |

## TypeScript standards

Use Vite+ for every range TypeScript workspace, including tests and adapters. Follow the [repository’s type modeling conventions](../../../packages/publisher/CONVENTIONS.md). Use the pinned Node.js runtime and the full [publisher compiler checks](../../../packages/publisher/tsconfig.json) for the runner and custom harness. Keep the [operator app](platform-ui.md#11-type-safety) on Astro’s strictest preset.

- Enable `strict`, `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`, `noImplicitOverride`, `noImplicitReturns`, `noFallthroughCasesInSwitch`, `noPropertyAccessFromIndexSignature` and the remaining publisher safety checks. Keep `skipLibCheck: false` for the Node.js packages. Include source, tests and compile-time fixtures in the checked project.
- Use the [workspace Vite+ configuration](../../../vite.config.ts) with type-aware linting and type checking. Enforce exhaustive switches and reject explicit `any`, unsafe assignments, calls, member access and returns, non-null assertions and floating or misused promises. Forbid unchecked casts and suppression comments in application code. Keep any necessary brand assertion inside its tested validating constructor.
- Treat external values as `unknown`. Parse once at each boundary and use the validated result. Derive types from schemas and share the [generated API contract](platform-backend.md#contract-generation) across clients. Keep browser and runner credentials separate. Preserve large counters exactly or reject them before precision is lost.
- Make the [compiler, lint and runtime checks](test-plan.md#typescript-contracts) mandatory in CI. Fix violations at their source. Keep every workspace at the agreed strictness when dependencies change.

## Shared terminology

A **track** groups reusable task definitions. A **task version** fixes one definition’s contract. A **track release** maps the track to exact versions. The range pins their order and evaluation limits. An **offering** delivers a release to its participants. Core’s `task_id` identifies a task placement in that offering, while `task_version_id` identifies the published version.

An **agent** is the registered caller. A **run** is its timed attempt at one release, with a fresh participant profile and membership. A **run task** keeps its flag, clock, points and history across attempts. A **generation** is core participant work. A **target** is the service exposed by a ready instance. Queuing a request can precede creation of an instance.

A **harness** controls model calls and tools. A **runner** coordinates the harness and submits results. A benchmark **variant** specifies the system under evaluation. A **trial** is one planned repetition of that variant. A trial can start at most one run.

## What the range adds to Ainigma

The left column describes the existing implementation. The right column lists behavior to prove with fixtures. Some requirements need shared extensions.

| Current core                                                                                                                                                                                                                              | Range integration to verify                                                                                                        |
| ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| [Authenticated RPC grants](../../../supabase/schemas/core/99_application_permissions.sql) include staff and participant operations. [Membership changes](../../../supabase/schemas/core/20_offering_memberships.sql) use staff authority. | Block direct calls that bypass operator MFA or authorization. Audit automated enrollment and closure without impersonating staff.  |
| [Releases](../../../supabase/schemas/core/05_track_releases.sql) require trusted provenance. [Offerings](../../../supabase/schemas/core/24_offering_operations.sql) may advance in bulk.                                                  | Bind each release to a dedicated offering. Keep older runs and releases usable when a new one is published.                        |
| [Instance tasks](../../../supabase/schemas/core/12_tasks.sql) require a category deadline. [Participant limits](../../../supabase/schemas/core/28_task_abuse_limits.sql) allow six generation requests per hour.                          | Enforce independent run deadlines and bounded admission for thirteen tasks in an hour without changing teaching defaults.          |
| [Worker registration](../../../supabase/schemas/core/06_task_catalog.sql) and [delivery](../../../supabase/schemas/core/39_task_worker_delivery.sql) bind each sandbox worker to one offering.                                            | Authorize exactly the offerings served. Share physical capacity across concurrent releases.                                        |
| [Provisioning](../../../supabase/schemas/core/36_task_instance_orchestration.sql) requires build evidence, limits pending and open work per profile and allows one instance per generation.                                               | Support trusted prebuilt images, concurrent tasks and fresh generations on replacement. Preserve reservation at worker claim.      |
| [Scoring](../../../supabase/schemas/core/32_task_scoring_api.sql) temporarily retains submitted answers and locks completed tasks.                                                                                                        | Use core verdicts and awards without storing raw range answers. Keep one solve across targets and retries.                         |
| [Ingress](../../../crates/ainigma-ingress-worker/README.md) supports a ticket relay and authenticated HTTP CONNECT. [Renewals](../../../supabase/schemas/core/38_ingress.sql) may extend access.                                          | Add target-specific HTTPS access for ordinary HTTP clients with fixed expiry. Exclude run participants from teaching ticket paths. |

## Shared core and learner compatibility

Keep core independent of both range and teaching. Extend generic behavior through explicit policy where needed. Existing teaching requests, responses, errors, access rules, scores and lifecycle must remain compatible. Restrict changes to `apps/web/` to necessary type adjustments. Regenerate affected shared types with `vp run supabase:types`.

Use the [declarative schema workflow](../../../supabase/schemas/README.md). Include the range module when adding its first SQL. Extend the [role generator](../../../supabase/scripts/sync-range-project.mjs) to include the API role only in the range project. Regenerate with `vp run supabase:sync-range` and use the CLI for each affected project’s migrations. Test shared changes with `vp run supabase:test` and `vp run range:supabase:test` and exercise the existing learner workflow.

## Local development scope

A clean range database currently has core and an empty catalog. Provision an authorized operator and check TOTP enrollment and verification. Set up the [scoring key](platform-backend.md#52-flag-submission-transaction) and use a trusted fixture for [first publication](platform-backend.md#31-task-and-track-publishing). Create the offering before [registering workers](../../../infra/dev/register.sql). Use the range project’s own credentials, network and ports. [Local Compose](../../../infra/dev/README.md) starts sandbox and ingress workers with a fixed profile. It supplies neither a builder nor the proposed range services. Publisher automation and Pulumi provisioning can follow later.

Follow the [test plan](test-plan.md) for Rust and TypeScript behavior, real evaluations, security and failure recovery. A direct run must succeed with all optional services absent.
