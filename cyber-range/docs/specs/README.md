# Ainigma cyber range

Operators compare agent runs against the same immutable track release. Each evaluation run pins that release and gives the agent a fresh participant profile and membership in the range offering. Ainigma core records task generations, submissions, score events and task instances. The range records which agent ran, the evaluation limits and the reported cost.

## Where the pieces live

| Owner | Location | Responsibility |
| --- | --- | --- |
| Shared execution core | [Core schema sources](../../../supabase/schemas/core/) and [Rust workers](../../../crates/) | Profiles and memberships, release and task versions, generations, keyed verification, scoring, leases, sandbox lifecycle and ingress admission. |
| Task pack | Dedicated private Git repository for the range track | Owns task sources, build files and pack tests. Reuse the private build repository support used by tracks and courses. [Task pack layout](challenge-pack-implementation-plan.md#21-application-stack-and-packaging) |
| Range Supabase project | [`cyber-range/supabase/`](../../supabase/) | The project reads shared core directly and maintains its own migrations. Range tables and private functions belong in the [range module](../../supabase/schemas/range/). The teaching project loads core and teaching in a separate database. |
| Range API | Proposed Rust workspace crate `crates/ainigma-range-api/` | Owns the versioned HTTP contract used by both clients. Its restricted database login can execute the range’s named operations. |
| Operator web client | Proposed Astro app `apps/range-web/` | Separate workspace package using Astro’s strictest TypeScript preset for catalog editing, run management, audit, scoring and comparison. Ainigma’s teaching client stays in `apps/web/`. |
| Agent harness | Proposed package `packages/range-agent-harness/` | External client for run bookkeeping, reporting cumulative measurements and checking the API contract. It receives ordinary agent credentials and owns no grading or database privileges. |
| Local development | [`infra/dev/`](../../../infra/dev/README.md) | The existing Compose services run Ainigma’s sandbox and ingress workers against the selected local project; the range uses its own project identity, network, ports and worker credentials. Local setup belongs in that directory. |

The API, web client and harness are separate implementation deliverables. Register their packages with the relevant Cargo or npm workspace when implementing them. The range schema directory is scaffolded today. The range API, evaluation tables and operator screens described here are new features.

## Shared core and learner compatibility

Shared core may be refactored and extended to support the range. Existing learner clients must continue to work against the updated core with the same requests, response fields, authorization rules and teaching defaults. For example, a range run can allow several active targets while a teaching offering keeps its existing single-target behavior. Range-specific policies belong in the range project.

All new range screens and workflows belong in `apps/range-web/`. Changes to the learner app (`apps/web/`) are limited to necessary TypeScript type adjustments. When a shared schema change affects generated types, regenerate `packages/supabase-types/` with `vp run supabase:types`. If a range change would require new learner runtime logic or UI, preserve the existing learner contract at the core or range API boundary.

## Local development scope

Develop and test the range against its local database and the Compose workers in [`infra/dev/`](../../../infra/dev/README.md). A fresh range database starts with an empty catalog and no development accounts. Local tests load a pinned release fixture when they need catalog content. Publisher integration (`packages/publisher/`) and Pulumi provisioning (`infra/pulumi/`) are deferred. Operators still need to be able to edit drafts and publish immutable task versions and track releases through the range API and web client.

## What the range adds to Ainigma

| Area | Shared behavior | Range requirement |
| --- | --- | --- |
| Identity and catalog | Core profiles, offering roles, task versions and track releases | Each run receives a fresh participant membership. Range operators sign in with MFA and publish immutable track releases through the catalog editor. |
| Execution | Core reserves host capacity and fences worker claims, readiness and cleanup | Extend the one-open-instance rule and ingress selection for multiple tasks per run. Pin profiles and resources per task, check HTTP readiness, and preserve run flags across instance replacement. |
| Target access | Ingress authorizes a connection and checks that its worker owns the ready instance | Extend admission with TLS, explicit target identity and expiring run credentials tied to the issuing key or session. Preserve the HTTPS interface for ordinary clients. |
| Scoring | Core owns keyed verifiers, submissions and stage progress | Record range verdicts without raw answers. Commit a submission, its telemetry, score effect and operator assistance in one database transaction. |
| Evaluation | Existing worker and scoring records supply execution evidence | Add agent keys, timed runs, cumulative telemetry, revision-bound standings, cross-run comparisons, range audit and status views. |

## Reading order

1. [Backend and API](platform-backend.md) defines identity, transactions, target admission, telemetry, scoring, operations and the public REST contract.
2. [Operator web client](platform-ui.md) defines screens, interactions, accessibility and operator acceptance criteria.
3. [Agent harness](agent-harness.md) defines client ownership, telemetry and compatibility checks.
4. [Task pack](challenge-pack-implementation-plan.md) defines the thirteen versioned web tasks, profile policy, pack milestones and release gates.

A change to a shared wire contract updates the backend, its clients and the corresponding acceptance cases together.

## Shared terminology

The earlier range design called a **track** a *suite* and a **task** a *challenge*. The published units are a **track release** (formerly *suite version*) and a **task version** (formerly *challenge version*). For example, two evaluations of the same track can use different releases. Their scores belong on different leaderboards.

| Core term | Meaning in the range |
| --- | --- |
| Track | Reusable catalog identity named by `track_key`. Its Git-authored content can produce many releases. |
| Track release | Immutable compiler output identified by `track_release_id` and a release digest. Core maps it to exact task versions. The range pins their evaluation order and limits at publication. Runs are compared by `track_release_id`. |
| Offering | Operational delivery of a track in the range database. It owns participant memberships and offering tasks. A run records its `offering_id` and the exact release it started on. |
| Task definition | Reusable catalog task identified by `task_definition_id` and named by `(track_key, task_key)`. The operator catalog calls it a **task**. |
| Task version | Immutable contract of a task definition, with an exact `task_version` (SemVer), stages and points. The range adds the published description, pinned image, HTTP service, resources and flag-delivery settings for that `task_version_id`. |
| Task stage | A named interaction within a task version. A flag submission is scored against the designated automatic stage of the pinned version. |
| Offering task | A task available in a particular offering. Core’s `task_id` identifies this placement. The offering task points to its current version. |
| Task generation | Participant-specific record for an offering task, pinned to its release and task version. The range keeps the generation’s verifier and flag across replacement instances within the run. |
| Task instance | A runtime reservation for a generation, identified by `instance_id` and fenced by its incarnation. **Target** is the range API and UI term for the service exposed by that instance. |

See the core definitions for [tracks](../../../supabase/schemas/core/03_tracks.sql), [releases](../../../supabase/schemas/core/05_track_releases.sql), [task catalog](../../../supabase/schemas/core/06_task_catalog.sql), [offerings](../../../supabase/schemas/core/10_offerings.sql), [offering tasks](../../../supabase/schemas/core/12_tasks.sql), [generations](../../../supabase/schemas/core/23_task_generation_state.sql), [instances](../../../supabase/schemas/core/36_task_instance_orchestration.sql) and [scoring evidence](../../../supabase/schemas/core/31_task_scoring.sql).

### Evaluation terms

| Term | Meaning |
| --- | --- |
| Operator | Human administrator who signs into the UI, publishes task versions and track releases, registers agents and manually provisions API keys |
| Agent | Registered identity for an externally executed agent; may hold multiple operator-issued API keys and own many runs |
| API key | Agent credential for the control-plane REST API; never a target-access credential |
| Evaluation run | One agent's timed attempt at one track release, with its own flags, target instances, submissions and telemetry |
| Run task | One task version selected for an evaluation run, with its ordinal, fixed points and generation. Its target can be replaced while the run continues. |
| Target credential | Short-lived token for gateway access to ready targets in a single run; distinct from an API key and tied to its issuing key/session |
| Submission | A flag attempt recorded as a core task submission. The range associates the actor and, for an agent submission, its telemetry snapshot. |
| Solve | The first correct submission that earns the task’s fixed points in this run. The range attributes the core score event to the run task. |
| Telemetry snapshot | Versioned, cumulative agent-reported metrics ordered by sequence; snapshots are never added together |
| Assisted run | A run with any persisted operator flag submission, excluded from default finalized rankings |
| Provisional result | An active run's current score, displayed separately from finalized ranks |

## Requirement coverage

| Requirement | Backend specification | UI specification | Acceptance coverage |
| --- | --- | --- | --- |
| Scoreboard and flag submission | Sections 5 and 7 | Sections 3.6 and 4.1 | BE-FLAG-01 through 04, BE-SCORE-01; UI-FLAG-01/02, UI-SCORE-01 |
| On-demand target containers | Sections 2, 6 and 9 | Sections 3.4 and 3.5 | BE-TARGET-01 through 04; UI-TARGET-01/02, UI-RUN-02 |
| Agents submit flags to the platform | Sections 4.2, 5.2 and 7 | Sections 3.4 and 5.3 | BE-AUTH-03/04, BE-FLAG-01/02; end-to-end release path |
| Turns, tokens, cache hit rate, models, inference latency, tool time and USD costs | Section 8 | Sections 4.2 and 4.3 | BE-METRIC-01 through 04; UI-METRIC-01/02, UI-COMPARE-01 |
| Agent API-key authentication | Sections 4.2 and 7 | Section 3.2 | BE-AUTH-02 through 04; UI-KEY-01/02 |
| Manual operator key provisioning | Sections 4.1, 4.2 and 7.3 | Sections 3.1 and 3.2 | BE-AUTH-01/02; UI-SESSION-01, UI-KEY-01/02 |
| Internet-based agents with HTTP(S)-only targets | Sections 2, 4.3 and 6 | Section 3.5 | BE-GATEWAY-01 through 04; UI-TARGET-03 |
| Evaluation-run scoring within versioned tracks | Sections 3 and 5 | Sections 3.3, 3.4 and 4 | BE-RUN-01/02, BE-SCORE-01; UI-CATALOG-01, UI-RUN-01/02, UI-SCORE-01 |
| Project isolation, multi-target routing, atomic range submissions and per-task policies | Sections 2, 5 and 6 | Sections 3.3–3.5 | BE-EXT-01 through 04 |
| Learner compatibility after shared-core changes | Sections 1 and 10 | Section 1 | BE-EXT-05 |
| Type-safe operator controls and runtime response validation | Section 7 | Sections 1.1 and 3.5 | UI-TYPE-01 |
| External client identity, replay, metrics and credential handling | Sections 4, 7 and 8 | [Agent harness](agent-harness.md) | HARNESS-01 through 05 |

## Evaluation policy

Rank runs within one track release. Keep scores fixed, ties visible, and active results provisional. Telemetry is agent-reported and descriptive. Operators issue agent keys manually. Agents call their own model providers. The range publishes one HTTP(S) service per task and a unique flag per run and task; replacing a target preserves the flag.

The range defaults are 100 points per task, 60 minutes per run, 30 minutes per target, three active targets per run and ten per host, subject to resource capacity. Standard targets use one CPU, 512 MiB and 128 PIDs. A smaller local worker may enforce a lower host cap. Snapshots expose the effective limits for comparisons.

The [backend acceptance table](platform-backend.md#10-backend-acceptance-criteria), [UI acceptance table](platform-ui.md#52-ui-acceptance-criteria) and [pack acceptance matrix](challenge-pack-implementation-plan.md#62-acceptance-matrix) define the release checks. Keep endpoint shapes, telemetry examples and stable acceptance IDs in sync with them.
