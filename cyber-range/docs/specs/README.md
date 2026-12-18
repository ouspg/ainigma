# Ainigma cyber range plan

Operators publish immutable releases, issue keys and start evaluations. Agents request isolated targets, submit flags and report usage. The server times runs and awards each solve once. Benchmarks repeat assignments under recorded conditions.

## How to use this plan

**Ship small, production-ready behaviors end to end.** An MVP limits scope, never correctness, security or recovery. Extend all affected components together. Keep the system runnable; require [end-to-end acceptance](test-plan.md#end-to-end-acceptance) with real services and [test-only challenges](../../tests/challenges/), never real challenge content.

Preserve observable contracts, ownership, security boundaries, invariants and explicit architectural decisions. Examples and proposed mechanisms are not constraints. Choose the simplest compatible design for open details (URLs, JSON, status mappings, storage, client generator, navigation and refresh). Refactoring must not invalidate functional tests.

Start with [one complete evaluation](test-plan.md#first-complete-evaluation); extend that journey through the [implementation sequence](platform-backend.md#11-implementation-sequence).

See the [single-host deployment guide](../../../infra/nix/README.md#single-host-range) for Supabase hosting, NixOS upgrades, build caching and the option to build releases on the range VPS.

## Where the pieces live

Deploy the range separately, sharing execution core.

| Component                                                                   | Responsibility                                                                                                                                                                                       |
| --------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [Core](../../../supabase/schemas/README.md) and [workers](../../../crates/) | Profiles, membership, publishing, generations, scoring evidence, operations, targets and ingress                                                                                                     |
| [Range Supabase](../../supabase/)                                           | Separate Auth and database loading `supabase/schemas/core/` and the [range module](../../supabase/schemas/range/)                                                                                    |
| [Rust API](platform-backend.md#2-architecture-and-trust-boundaries)         | `crates/ainigma-range-api/`: authorization, dedicated SQLx login, [`utoipa` → OpenAPI 3.1 → TypeScript client](platform-backend.md#7-api-contract)                                                   |
| [Operator console](platform-ui.md)                                          | [Native Astro](platform-ui.md#12-native-astro) in `apps/range-web/`: catalog, keys, runs, evidence and [restricted chat](platform-ui.md#21-restricted-chat-controls)                                 |
| [Independent runner](agent-harness.md)                                      | Proposed [TypeScript](#typescript-standards) CLI in `packages/range-evaluation-runner/`: coordinate trials, collect usage, control harnesses via [ACP v2](agent-harness.md#agent-client-protocol-v2) |
| [Benchmarks](benchmark.md)                                                  | Fair comparisons, holdouts, clocks and reports. Direct inference only for MVP; [proxy](benchmark.md#3-inference-proxy) optional later.                                                               |
| [Challenges](../../README.md#registration-and-execution)                    | Public TOML contract, opaque image. Separate [Web Foundations release criteria](challenge-pack-implementation-plan.md).                                                                              |

## TypeScript standards

Use [Vite+](../../../vite.config.ts) and [repository conventions](../../../packages/publisher/CONVENTIONS.md) throughout, including tests and adapters. Write the runner and custom harness in TypeScript on pinned Node.js with [all publisher checks](../../../packages/publisher/tsconfig.json), `skipLibCheck: false`. Use [Astro’s strictest preset](platform-ui.md#11-type-safety) for the console.

- Check source, tests and compile-time fixtures. Require `strict`, `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`, `noImplicitOverride`, `noImplicitReturns`, `noFallthroughCasesInSwitch`, `noPropertyAccessFromIndexSignature` and remaining safety checks.
- Require exhaustive switches and type-aware linting. Reject explicit `any`, unsafe assignments/calls/member access/returns, non-null assertions, floating or misused promises, unchecked casts and application suppressions. Confine necessary brand assertions to tested validating constructors.
- Parse external `unknown` once per boundary. Derive types from schemas; share the [generated contract](platform-backend.md#contract-generation), never browser and runner credentials. Preserve large counters exactly or reject before rounding.
- Enforce [compiler, lint and runtime checks](test-plan.md#typescript-contracts) in CI, including dependency upgrades. Fix causes, never relax checks.

## Shared terminology

- **Track:** reusable task definitions. A **release** pins exact **task versions**. An **offering** delivers placements (`task_id`), each referencing a version (`task_version_id`).
- **Run:** registered **agent’s** timed attempt at one offering task under fresh participant identity and membership. Flags, clock, points and history persist across attempts. A **generation** is core participant work; a **target** is the ready instance’s opaque container. Queuing may precede allocation.
- **Harness:** controls models and tools. **Runner:** coordinates harnesses and submits results. **Variant:** evaluated configuration. **Trial:** one planned repetition on one task, at most one run.

## What the range adds to Ainigma

| Current core                                                                                                                                                                                      | Range integration to verify                                                                     |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------- |
| [Authenticated RPCs](../../../supabase/schemas/core/99_application_permissions.sql): staff/participants; [membership changes](../../../supabase/schemas/core/20_offering_memberships.sql): staff. | No MFA or authorization bypass. Audit automated enrollment/closure without staff impersonation. |
| [Releases](../../../supabase/schemas/core/05_track_releases.sql) require trusted provenance. [Offerings](../../../supabase/schemas/core/24_offering_operations.sql) may advance in bulk.          | Dedicated offering per release; preserve prior releases and runs.                               |
| [Instance tasks](../../../supabase/schemas/core/12_tasks.sql): category deadline; [participant limit](../../../supabase/schemas/core/28_task_abuse_limits.sql): six generation requests/hour.     | Independent run deadlines and release admission limits; unchanged teaching defaults.            |
| One offering per sandbox worker at [registration](../../../supabase/schemas/core/06_task_catalog.sql) and [delivery](../../../supabase/schemas/core/39_task_worker_delivery.sql).                 | Authorize exactly the offerings served. Share physical capacity across concurrent releases.     |
| [Provisioning](../../../supabase/schemas/core/36_task_instance_orchestration.sql): build evidence, per-profile pending/open limits, one instance per generation.                                  | Concurrent runs use committed images. Replace with fresh generations. Reserve at worker claim.  |
| [Scoring](../../../supabase/schemas/core/32_task_scoring_api.sql) temporarily retains submitted answers and locks completed tasks.                                                                | Core verdicts and awards, no raw answers, one solve across replacements and retries.            |
| [Ingress](../../../crates/ainigma-ingress-worker/README.md) supports a ticket relay and authenticated HTTP CONNECT. [Renewals](../../../supabase/schemas/core/38_ingress.sql) may extend access.  | Ingress alone admits. Generic HTTPS proxy; reusable run- and instance-scoped tickets.           |

## Shared core and learner compatibility

Keep core independent of both products. Extend generic behavior through explicit policy. Preserve teaching requests, responses, errors, access, scores and lifecycle. Limit `apps/web/` changes to required types; regenerate with `vp run supabase:types`.

Teaching and range share the [instance service contract](platform-backend.md#31-task-and-track-publishing). The sandbox worker performs [TCP, HTTP or SSH readiness](platform-backend.md#service-readiness) before ingress can route traffic. Future binary protocols extend that same worker boundary.

Follow the [declarative workflow](../../../supabase/schemas/README.md). Load the range module only in range; generate its API role via the [role generator](../../../supabase/scripts/sync-range-project.mjs) and `vp run supabase:sync-range`. Generate migrations by CLI per affected project. Shared changes require `vp run supabase:test`, `vp run range:supabase:test` and the learner workflow.

## Local development scope

Use the isolated [range stack](../../README.md#run-the-local-fixture), credentials, ports and network. Follow the [test plan](test-plan.md) and [integration setup](test-plan.md#2-integration-through-real-use-cases) with [range configuration](../../supabase/config.toml) and [four-task TOML](../../tests/challenges/http/challenge.toml). Direct runs must work without optional services.
