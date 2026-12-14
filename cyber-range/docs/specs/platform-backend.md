# Ainigma range backend and API

## 1. Purpose and scope

Deliver one timed evaluation of an external agent on a published release. Operators can manage content, issue keys, intervene and compare results. Agents can request isolated HTTP(S) targets, submit flags and report usage. The range API owns authorization. Core owns work and scoring. The [runner](agent-harness.md) owns coordination and collection.

Start on one worker host with one isolated container and one HTTP(S) service per instance. Keep the operator interface and standings private. Run harnesses outside the API. The first MVP uses direct inference and lightweight telemetry adapters. Provider credentials stay outside the range. All inference proxy requirements and tests apply only to the [optional post-MVP extension](benchmark.md#3-inference-proxy). See the [integration review](README.md#what-the-range-adds-to-ainigma) before changing core.

## 2. Architecture and trust boundaries

The [operator app](platform-ui.md) and runner use a versioned REST API implemented in Rust. Resolve actors from verified credentials. Reject caller-supplied authority, ambiguous credentials and attempts to override server scores, clocks, ownership or measurement provenance.

The Rust API connects through async SQLx to the [range Supabase project’s PostgreSQL database](../../supabase/config.toml). Supabase Auth, Ainigma core and range data share that database so core submissions and range records can commit atomically. The teaching project has a separate database. Its identities and grants confer no range access.

Grant a dedicated API login the new range-only `ainigma_range_api` role. Follow the [existing PostgreSQL role pattern](../../../supabase/roles.sql). Make the role `NOLOGIN` and grant it access only to named API operations. Neither the login nor the role may bypass RLS, own application objects or assume `postgres`, `service_role`, publisher, builder or worker privileges. Keep sandbox and ingress credentials separate. The API has no engine socket.

### 2.1 Durable jobs

Use core’s [operations and lock order](../../../supabase/schemas/core/24_task_operations.sql), [worker delivery](../../../supabase/schemas/core/39_task_worker_delivery.sql) and [cleanup](../../../supabase/schemas/core/37_task_instance_lifecycle.sql). Commit intent and delivery together. A queue message can be redelivered. Only the current owner, lease and incarnation can advance work.

Respect offering, membership, participant work and shared capacity ordering. Acquire the required mode up front for membership changes. Keep external work outside transactions. On restart reconcile owned resources against durable intent. Confirm ownership before removal and absence before releasing capacity. Uncertain inventory requires retry and retains its reservation.

### 2.2 Rust backend stack

Use **Tokio, Axum, Tower and tower-http, async SQLx with PostgreSQL, Serde, rustls and tracing** for the range API and any later proxy. Reuse [workspace dependencies](../../../Cargo.toml) and the [ingress worker’s bounded pool pattern](../../../crates/ainigma-ingress-worker/src/database.rs). The HTTP stack applies to the new services. Preserve existing teaching contracts when extending workers.

Validate untrusted input before constructing domain types. Bind query parameters, verify TLS peers, cap concurrency, apply backpressure and bound acquisition, queries, requests, streams and shutdown. Release database connections before external I/O. Use allowlisted diagnostic fields.

## 3. Domain model and persistence

Reference [core identities](README.md#shared-terminology) in their native types. Let PostgreSQL enforce ownership, uniqueness and transitions under concurrency.

| Source        | Responsibility                                                                                                                                                          |
| ------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Core          | Profiles, offering memberships, published versions and mappings, generations, verifiers, submissions, score events, operations and instances.                           |
| Range         | Catalog drafts and evaluation settings, operator entitlements, agents and credential metadata, run and trial bindings, assistance, telemetry, audit and replay records. |
| Derived views | Standings, time intervals, cache rates, price estimates and comparison reports. Rebuild them from pinned inputs and original evidence.                                  |

A run task links a run and an exact task version to an offering task and its core attempts. Preserve this identity across replacement, failure and cleanup. Link actor and snapshot to the core submission. Compute solves and points from core events. Avoid a second scoring or instance lifecycle ledger.

### 3.1 Task and track publishing

Operators can edit drafts, preview, publish and archive. Detect stale edits before overwriting. Repeating a publication of the same revision returns the original identities.

**First publication.** A new offering has no members yet. Require a verified operator session with range catalog authority for the requested track key. Use a narrowly granted, audited range operation to [register the track](../../../supabase/schemas/core/03_tracks.sql), register the trusted release and [create its offering and initial owner](../../../supabase/schemas/core/24_offering_operations.sql) from an authorized range Auth identity. The API login never receives general publisher grants. An existing offering still requires the operator’s active membership.

- Fix a track’s visibility as development or private holdout. Tasks inherit it. Exclude holdouts from agent listings, counts, searches and direct lookups. Only operators can initiate assigned holdout trials. Apply the same restrictions to history and replay.
- Validate the exact version, category, points and stages against the [core task contract](../../../supabase/schemas/core/05_task_contracts.sql). The range uses positive integer points and one required automatic generated-answer stage with full weight. Pin the description, difficulty, approved image digest, service, readiness condition, resource limits, runtime policy digest and private flag delivery. Reject mutable tags, unsupported policies and arbitrary engine settings.
- A release freezes a nonempty ordered selection from one track, one version per definition, and the evaluation limits. Cover these inputs in the release digest. Require a trusted compiled manifest with a real source revision and immutable artifact reference. An editor draft alone cannot supply release provenance.
- Use one dedicated offering per release. Apply [core task publication](../../../supabase/schemas/core/42_task_publication.sql) with the expected current release, initially empty. Commit the owner, mappings and range settings together. Conflicting retries cannot replace the owner or advance a dedicated offering. Exclude these offerings from bulk advancement. Retain the artifacts of published releases.

Changed task content or runtime policy requires a new version. Archiving a task removes it from new selections. Archiving a track blocks new runs. Preserve existing runs, published versions and results. The MVP can use a separate build step and manual worker registration for a new offering. It does not require automatic discovery of new releases.

## 4. Authentication and authorization

### 4.1 Operator sessions

Use Supabase Auth in the range project with administrator-provisioned accounts, password and verified TOTP. Keep open signup and GitHub sign-in disabled. Check the operator’s range entitlement on every request. For operations on an existing offering, also require the appropriate active `owner` or `staff` membership. Core defines `owner`, `staff` and `participant` as [offering roles](../../../supabase/schemas/core/01_offering_workflow_types.sql), distinct from PostgreSQL roles. Audit administrative setup and recovery.

The [range Data API](../../supabase/config.toml) exposes the public schema. Restrict [inherited authenticated RPCs](../../../supabase/schemas/core/99_application_permissions.sql) in this project before enabling operators. A direct Auth token must never bypass MFA, entitlement, scope or range audit. Preserve teaching grants.

Use revocable sessions with idle and absolute expiry, secure host-only HttpOnly cookies, strict same-site protection, exact origin checks and CSRF protection for mutations. Rotate on authentication. Logout, expiry, reset or disablement invalidates the session and its target credentials.

### 4.2 Agent API keys

Operators register agents and manually issue, rotate, expire and revoke high-entropy keys. Reveal a new secret once. Store only a one-way verifier and safe metadata. Never include secrets in history, logs, caches or replay records. A lost issuance response requires inspection and explicit replacement.

Verify key and agent status even on retries. Agents see published development content and their own authorized work. Hide the existence of other agents’ private records. Use scoped operations that derive the run participant from authenticated ownership. Keep human RPC checks intact.

A new active key for the same agent may continue an ordinary run. Bind a benchmark trial to its assigned key. Revoking that key stops its access and leaves the trial recorded. Disabling an agent invalidates its keys and dependent credentials without erasing history.

### 4.3 Target credentials

Issue short-lived credentials scoped to one run and the issuing session or key. Reveal once, store only a verifier and cap expiry by the run deadline. Rotation supersedes only that issuer’s previous token for the run. Keep target credentials out of URLs and cookies. Never send a control-plane credential to a target.

Core [enrollment and backfill](../../../supabase/schemas/core/38_ingress.sql) can issue profile relay tickets. Exclude run participants from ticket issuance, backfill and admission. A teaching ticket must never authorize range traffic.

### 4.4 Inference credentials

Only a bound runner using the [optional post-MVP inference proxy](benchmark.md#3-inference-proxy) may obtain an inference credential. Tie it to the issuing key, run, task or shared work, and expiry. Reject it on other services. Direct clients retain their provider credentials outside the range.

## 5. Evaluation runs, submissions and scoreboards

### 5.1 Run lifecycle

Create a run against an available release and enabled agent. Atomically bind the agent, release, offering, fresh participant profile and membership, ordered tasks and effective settings. For a [benchmark](benchmark.md#1-freeze-the-experiment-before-the-first-run), bind the assigned trial and key in the same transaction. An authorized retry returns the same run.

**Runner ownership.** Before dispatch, atomically assign one coordinating runner to the run. Verify ownership whenever a runner changes state or uses credentials issued for that run, even when two processes share an agent key. On handoff revoke the previous runner’s target and inference access. Preserve authorized replay of committed results and the benchmark’s original key binding.

**Enrollment.** Provide narrowly scoped, audited authority to create and close only the run’s membership. Record the responsible actor or system action. Never impersonate staff or fabricate an Auth session. Distinguish managed participants from broken human links in [identity diagnostics](../../../supabase/schemas/core/00_identity_foundation.sql).

**Time.** Start the server clock at run creation, including provisioning and idle time. Fix the deadline at start plus the published limit. Use a range deadline policy across publication, worker admission, ingress and grading. Current [category extensions](../../../supabase/schemas/core/11_categories.sql) only lengthen a shared deadline. Two runs of one release must have independent windows. Apply a bounded range policy for generation and failed-answer limits so the pack fits its window without loosening teaching limits.

**Closure.** A running evaluation can complete or be cancelled before the deadline. At the deadline it expires, even if a background job has yet to record the transition. Check server time under the required locks before accepting a mutation. Reject late work, even if the request arrived earlier. Exactly one terminal transition freezes scores and runner snapshots, revokes access, closes membership and durably requests cleanup. Ensure idle runs expire without a client. Only previously admitted proxy calls can settle later, separately from scoring.

**Stable flags.** Issue an unpredictable flag per run task. Protect any material needed for redelivery with separate versioned encryption keys. Deliver it privately to the authorized instance. Keep it out of inspectable launch settings, labels, control-plane responses and logs. A replacement gets a fresh generation and instance with the same pinned image and flag. For this stage, use core’s `allow_generated_answer_reuse` within a run task. Every new run has fresh flags. Preserve the last ready verifier while a replacement is pending or fails.

**Prebuilt images.** Core [queues a build](../../../supabase/schemas/core/24_task_operations.sql) and [retrieves the resulting artifact](../../../supabase/schemas/core/39_task_worker_delivery.sql) for the worker. For approved range images, atomically bind the pinned image and verifier to the generation and enqueue one provision directly. Adapt [admission](../../../supabase/schemas/core/36_task_instance_orchestration.sql) and [worker input](../../../crates/ainigma-sandbox-worker/src/database_worker.rs) to verify the binding and resolve the image reference and digest under the current worker lease. Use the same private flag delivery as for replacements. Never fabricate a builder job or grant the API builder rights.

### 5.2 Flag submission transaction

Use [core scoring](../../../supabase/schemas/core/32_task_scoring_api.sql) with a scoped range policy that never writes raw answers, even to temporary retention rows.

**Scoring prerequisite.** During privileged range setup, provision a dedicated HMAC secret in the project’s existing [Supabase Vault](../../../supabase/README.md#vault-access). Use [maintenance authority](../../../supabase/schemas/core/99_application_permissions.sql) to [register its reference](../../../supabase/schemas/core/31_task_scoring.sql) idempotently. Keep it separate from flag encryption keys. Check that scoring is available before starting evaluations. If a required key becomes unavailable, fail new submissions without consuming attempts. Allow retry under the normal deadline. Neither the API nor workers need direct Vault access.

1. Authenticate and authorize. Resolve a committed replay before treating the request as new work. For a new attempt enforce membership, deadline, run state, task binding and a ready scoring generation. A stopped service can still have a valid verifier. When the failed-answer budget is exhausted, throttle all new attempts before checking correctness. Authorized replays consume no additional budget.
2. Validate and link the runner’s latest cumulative snapshot, which can explicitly report no measurements. An operator may omit telemetry. Derive the actor from authentication.
3. Bound the input, trim surrounding ASCII whitespace and match case-sensitively. Core’s `exact-v1` accepts an already normalized value. Preserve keyed verification and require a reviewed constant-time comparison. Missing or invalid verifier evidence aborts the attempt.
4. Record the core verdict. The first correct answer earns the task’s fixed points. Later matches show already solved and award zero. Any persisted operator attempt, including a wrong answer, marks the run assisted.
5. Commit submission, scoring effects, snapshot association, assistance, audit and replay result together. Failure rolls back the entire attempt. Never expose the submitted flag in history or errors.

### 5.3 Ranking and comparison

Treat recorded human help with the task, including hints and [operator submissions](#52-flag-submission-transaction), as assistance for the whole run. Starting a trial and observing progress alone leave it unassisted.

Rank completed and expired unassisted runs together only when they share the release, scored task assignments, effective evaluation limits and brief disclosure rules. Rank by total points. Equal scores share a competition rank. For example, 200, 200 and 100 points give ranks 1, 1 and 3. Show active results as provisional and cancellations separately without rank. Label explicitly filtered cohorts, including assisted results.

Compute ranks across the selected cohort in a consistent database read. Start with a simple query. If the view spans pages, preserve cohort-wide ranks and avoid mixing incompatible results. Add snapshot or cursor machinery only if required by the implementation.

Compare runs from the same release side by side and disclose configuration differences. Time, attempts, token usage, cache efficiency and optional prices are descriptive. None changes points or rank. Use the [all-trials report](benchmark.md#4-report-all-trials) for a benchmark claim.

## 6. Target lifecycle and isolation

### Admission and capacity

A request asks for one published task in the caller’s run. Repeated requests for an outstanding target return the existing work. Accept a new attempt only after prior cleanup and while eligible. Use core’s operation and instance state to show progress.

| What the caller sees       | Meaning                                                                                                                                |
| -------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| Queued                     | Durable work has been accepted. It can be tracked or cancelled before an instance exists. No endpoint or host reservation is promised. |
| Provisioning               | The worker claimed the work. Core allocated an instance and reserved host capacity.                                                    |
| Ready                      | The service passed readiness. Access still requires current authorization.                                                             |
| Stopping                   | Routing has ended. Keep resources reserved until cleanup is confirmed.                                                                 |
| Stopped, expired or failed | Work ended with a recorded reason. Any allocated resources have been reconciled.                                                       |

Bound the queue and count queued, provisioning, ready and stopping work against the run’s concurrency limit. Reserve physical resources at [worker claim](../../../supabase/schemas/core/36_task_instance_orchestration.sql). Enforce host count and resource limits across all assigned offerings. Queue cancellation or expiry must preclude a later start. Prevent duplicate reservations on redelivery and prevent stale workers from publishing routes.

Core limits both pending and open work per profile. Extend this policy for concurrent tasks in a range run while retaining one outstanding attempt per run task. Serve only explicitly assigned offerings across registration, claim, delivery, ingress and cleanup. Keep teaching’s single-target policy and worker scope intact.

### Readiness and expiry

The [sandbox worker](../../../crates/ainigma-sandbox-worker/README.md) checks TCP reachability. Range readiness additionally requires a bounded, non-redirecting HTTP check against the approved service, with TLS verification where applicable. Fail safely on unsupported profiles, failed pulls, failed checks or provisioning timeout. Readiness is an observation at startup. Withdraw access on loss, stop or uncertainty.

Pin the target lifetime and cap it by the run deadline. The range policy measures usable lifetime from first readiness of that instance and bounds provisioning separately. Core currently calculates expiry at claim and can extend it during ingress renewal. Enforce the range ceiling through readiness, renewal and worker adoption. A database outage must not prolong access or leave a target running past its known deadline.

A benchmark solve ends access and blocks reprovisioning. Keep core’s solved-task restrictions by default. Any ordinary-run exception must cover generation eligibility, ingress and cleanup together and preserve the original award.

### HTTPS gateway and containment

The range needs a new HTTPS interface for ordinary HTTP clients. Reuse [existing ingress authorization and worker routing](../../../crates/ainigma-ingress-worker/README.md). Keep targets on a distinct registrable domain from the control plane. Expose one service per instance under a unique endpoint.

- Authorize every request against the live issuer, target credential, run, task, instance incarnation, readiness and deadlines. Fail closed if authority is unavailable. Deny new access immediately on revocation. End active streams within five seconds of revocation or closure and no later than their hard expiry.
- Use only a database-authorized route to the selected worker service. Strip range credentials and untrusted forwarding headers. Preserve application cookies, authorization and HTTP behavior. Pass redirects back to the client. Reject arbitrary destinations, CONNECT and upgrades. Bound body sizes, connection time, idle time and total exchange duration.
- Measure [authorized target traffic](#83-provenance-and-completeness) at this gateway even during direct inference. Derive attribution from verified routing and issuer identity. Keep request content out of telemetry.
- Run isolated, non-root targets with read-only images, bounded ephemeral storage and explicit CPU, memory, process and log limits. Disallow privilege escalation, host namespaces and mounts, devices and runtime sockets. Deny outbound connections, including DNS, metadata, host, management, database and peer access across enabled address families. Allow only intended service traffic and replies.
- Keep secrets out of diagnostics and disable target logging by default. Verify isolation on the deployed runtime. An unsupported profile fails closed.

## 7. API contract

### Contract generation

Define the range API in Rust with Axum handlers and Serde request and response types. Use [`utoipa`](https://docs.rs/utoipa/latest/utoipa/) to generate OpenAPI 3.1 from annotations on those handlers and types. Register each operation once with [`utoipa-axum`](https://docs.rs/utoipa-axum/latest/utoipa_axum/) so Axum and OpenAPI share the same routes.

Publish the generated document as the versioned HTTP contract. Generate the TypeScript client from it and keep examples in sync. Pin the generators, document regeneration and fail CI if the document or client drifts. Check real success and error responses against the contract. Validate external data at runtime following the repository’s [contract conventions](../../../packages/publisher/CONVENTIONS.md).

### Operations and authority

| Caller                     | Required capabilities                                                                                                                                               |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Operator in scope          | Manage agents and keys, edit and publish the catalog, start and supervise runs and benchmarks, record interventions, inspect audit, health, evidence and standings. |
| Authorized agent           | Discover published development tasks, start an ordinary run, inspect owned work, manage eligible targets, submit flags and telemetry, complete or cancel.           |
| Assigned benchmark runner  | Work only on its assigned trial under the bound key. Receive permitted briefs and measurements. Obtain scoped inference access only for a proxy trial.              |
| Workers and optional proxy | Use their own narrowly granted operations for execution or metering. No agent or operator privileges.                                                               |

Return safe, machine-readable outcomes for invalid input, unauthorized or hidden resources, conflicts, closed work, throttling and temporary unavailability. Preserve useful retry guidance without exposing internals. Bound bodies, lists, metadata and concurrent work. Enforce durable rate limits on authentication and mutations. Keep authenticated and secret-bearing responses out of shared caches.

### Idempotency and recovery

- Identify each intentional run or benchmark creation, trial start, provision, submission or terminal transition. Persist successful effects with their replay result. Reauthenticate and reauthorize on replay. A closed run can return its original result to an authorized caller without reopening membership.
- Scope replay to the actor, operation and resource. Compare canonical request content with a protected fingerprint for secret inputs. Identical retries converge. Different content under the same identity conflicts. Prevent operator and agent requests from colliding under core’s participant-scoped keys.
- After an uncertain response, recover the original outcome before starting new work. Bound waits and document the retry window. Credentials are one-time disclosures and can never be recovered by replay. See [snapshot ordering](#81-snapshot-ordering) for telemetry.

## 8. Measurements

The definitions below apply across harnesses and inference routes. They describe the recorded quantities and their meaning. Define the wire format alongside the first integrations.

### 8.1 Snapshot ordering

Coordinate one sequence of cumulative snapshots per run, including when several harnesses report concurrently. Each immutable snapshot has a schema version and increasing sequence. Record capture and server receipt times separately. Use the sequence for ordering and [server clocks](benchmark.md#2-task-clocks-and-attribution) for scoring.

1. Accept a newer snapshot only while running. Reject unseen stale sequences. Compare each cumulative count or summed duration with its last known value in the same scope, even across gaps. A missing value leaves the current measurement unknown. A decrease is invalid.
2. Identical replay of an accepted sequence returns the existing snapshot. Conflicting reuse fails. Never sum cumulative snapshots. Serialize writes against submissions and closure.
3. Link each agent submission to its exact snapshot. It may reuse the latest accepted snapshot. On voluntary agent completion atomically accept the final snapshot or reuse the latest identical one. A malformed final report cannot partially finalize the run. Expiry, cancellation or operator completion without a final collection preserves partial measurements.

For [custom harness activity](agent-harness.md#tool-and-http-activity), store each new validated event once with its first accepted snapshot. Commit the events and snapshot together. Link a later outcome to its original start without changing earlier snapshots. Count attempts at start. Increment completed durations and outcome counts only once. Check complete totals against the distinct events. Never add event counts to the cumulative counters they explain. Reject conflicts and references to other runs or unauthorized scopes atomically. Bound event storage per run and disclose any loss of coverage.

### 8.2 Measurement fields

Retain the raw numeric counters, their source, adapter and normalization versions, coverage and known model breakdown alongside the normalized results. Preserve original numeric usage where available without retaining messages or provider response bodies. Use nonnegative integer counts and milliseconds. Validate bounds, relationships and overflow. A measured zero is different from an unknown value.

| Quantity       | Definition                                                                                                                                                                                |
| -------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Job duration   | Run end minus server start, or elapsed so far. Expired runs end at the deadline. Show the runner’s monotonic elapsed time separately.                                                     |
| Task time      | Record first request, first readiness and first solve. Derive [provisioning and solve intervals](benchmark.md#2-task-clocks-and-attribution) without resetting on replacement.            |
| Turns          | Completed top-level harness decisions. A turn can involve multiple provider attempts.                                                                                                     |
| Inference      | Count each provider attempt once, including retries. Failures and cancellations are subsets. Preserve timed request count, latency totals, time to first token and available percentiles. |
| Tools          | Invocations by category, outcomes, retries, summed duration, elapsed time with at least one tool active and peak concurrency.                                                             |
| HTTP           | Client attempts and gateway admissions separately. Report method, status, outcomes, retries where observed, duration and transferred body bytes by direction.                             |
| Input          | Ordinary input plus cache reads and cache writes, each exactly once. Reads and writes are disjoint subsets of total input.                                                                |
| Output         | Generated tokens including reasoning exactly once. Keep the known reasoning subset separately. Never collect reasoning text.                                                              |
| Model identity | Actual provider and model where known, per-model usage, and whether attribution covers the whole run. Preserve unexpected models.                                                         |

Compute uncached input as total input minus cache reads. This includes cache writes. Cache hit rate is cache reads divided by total input. Leave the rate unavailable for zero or unknown input or unknown reads. Normalize differing provider conventions at the adapter. Reject impossible subsets and mismatched complete totals.

For complete breakdowns, reconcile additive counters by [task plus shared work](benchmark.md#2-task-clocks-and-attribution) and inference usage by model. Keep reliable run totals when attribution is unavailable. Derive means from timed counts and sums. Never average percentiles or sum concurrent durations into wall time.

For tool activity, take the union of intervals for active time and the maximum number active at once for peak concurrency. Include the start and exclude the end. Compute these only across intervals on a common monotonic clock with complete timing coverage. Preserve session-level evidence when a run-wide timeline cannot be established.

### 8.3 Provenance and completeness

The API assigns provenance using the authenticated source and pinned measurement policy.

- **Platform observed** covers server clocks, target transitions, verdicts and requests admitted by the range HTTPS gateway. Count agent traffic by run, task and target instance. Separate operator traffic. Exclude readiness checks and control requests. Record the [safe HTTP fields](agent-harness.md#tool-and-http-activity) independently of the harness.
- **Reported** distinguishes native or custom harness counters, provider SDK instrumentation and other agent reports. Even complete reported counts remain self-reported.
- **Proxy observed** covers only provider calls passing through the optional proxy. Keep runner observations separate. Never combine overlapping sources or fill gaps from another source.

One tool may cause multiple client requests, some of which never reach the gateway. Report tool invocations, client attempts and authorized gateway admissions separately. Deduplicate gateway delivery by a gateway-issued identity. Mark observation gaps explicitly. Never infer a specific tool or retry from a gateway request. Freeze gateway observations at run closure. Keep admitted requests in the count and mark unfinished outcomes and transfer totals incomplete. Late observations cannot revise the closed result.

Show field availability separately from whether the collection covered every attempt. Preserve known subtotals and mark incomplete totals unavailable. Require complete final coverage for each metric used in an efficiency comparison. A gap in HTTP coverage alone does not invalidate complete token counts. Missing telemetry never costs points. Accept only bounded, validated numeric measurements and approved metadata. Reject prices, forged provenance, secrets, prompts, model output and tool transcripts.

### 8.4 Worked example

A run reports 2,000 input tokens, including 500 cache reads and 100 writes. Its cache hit rate is **25%**. The 1,500 uncached tokens include 1,400 ordinary tokens. Its 400 output tokens already include 100 reasoning tokens. Replaying the snapshot changes none of these numbers.

### 8.5 Token pricing

Pricing is optional. Start with version-controlled rate cards. An operator can pin one approved revision and digest for a run or an entire benchmark. Preserve the source and rates with the results. Ignore quoted provider costs. Prices never affect score, rank, eligibility or measurement completeness.

Use a single fully covered source, either the final direct report or settled proxy measurements. Match the exact model, provider and applicable tariff. For each model multiply disjoint token counts by their rates. Include failures, retries and shared work. Sum once using exact decimal arithmetic. Show the category breakdown and total as an **estimated token price**. For subscriptions this is an API-equivalent calculation.

For the [example](#84-worked-example), assume illustrative USD rates per million tokens.

| Category                          | Tokens | Rate |
| --------------------------------- | -----: | ---: |
| Ordinary input                    |  1,400 | 2.00 |
| Cache read                        |    500 | 0.20 |
| Cache write, including base input |    100 | 2.50 |
| Output                            |    400 | 8.00 |

The total is `(1400 × 2 + 500 × 0.20 + 100 × 2.50 + 400 × 8) / 1,000,000 = $0.00635`. A known zero count needs no rate. A combined count suffices for categories with equal rates. Missing required counts, unmatched models or unresolved tiers and cache lifetimes make the total unavailable. Explain the gap.

**Later, independent of the proxy.** A scheduled import can check approved sources daily. Prefer machine-readable provider prices or parse official tables such as [OpenAI](https://developers.openai.com/api/docs/pricing.md) and [Anthropic](https://platform.claude.com/docs/en/about-claude/pricing.md). Apply [OpenRouter rates](https://openrouter.ai/docs/api/api-reference/models/list-all-models-and-their-properties) only to its own routes.

Bound imports outside request handling. Validate units, currency, model mappings and tier applicability. Record source URL, digest, retrieval time and effective date when known. Deduplicate unchanged rates, preserve manual overrides and review changes before activation. On failure surface staleness and retain the last approved revision. Historical estimates remain reproducible. Compare prices only under the same revision or show a separately labeled recalculation under one common card.

## 9. Operations and configuration

### 9.1 Initial defaults

Use version-controlled deployment limits. The [development pack](challenge-pack-implementation-plan.md#1-outcome-and-task-catalog) fixes its own points, time and concurrency. The proposed evaluation host default is ten targets where resources permit. [Local Compose](../../../infra/dev/README.md) currently caps the worker at four with a fixed profile and guest port. Record actual capacity, profile, limits and policy revision for each run. Lower available capacity can block new work without rewriting history or evicting current targets.

### 9.2 Recovery, audit and observability

Distinguish API availability, worker liveness, provisioning capacity, gateway authorization and outstanding cleanup. Registration time alone cannot establish worker health. Reject new starts when worker availability cannot be established. During database loss, fail closed, enforce known deadlines locally and reconcile on recovery.

Audit authentication, access changes, publications, policy changes, trials, interventions, target events and run transitions. Keep append-only records with actor, time, affected IDs, request correlation and safe outcome. Bound logs and metric cardinality. Alert on stale workers, repeated failures, overdue work and uncertain cleanup. Keep credentials, answers and request bodies out of diagnostics.

Test restoration of the range database and protected keys in isolation. Invalidate old credentials, expire active runs and reconcile owned resources before reopening access. Keep historical scores and evidence readable.

## 10. Backend acceptance criteria

These are scenarios for implementation. Use real PostgreSQL transactions and concurrent clients for persistence and authorization. Exercise the worker and gateway on disposable resources. Apply optional checks only when delivering the corresponding capability.

| ID            | Observable result                                                                                                                                                                              |
| ------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| BE-AUTH-01    | Incomplete MFA, a disabled operator, a missing CSRF token or a foreign origin cannot authorize a change. Logout, reset and expiry end dependent access.                                        |
| BE-AUTH-02    | Only issuance reveals a key. Rotation ends old access. A replacement can resume ordinary work, while a bound trial stays with its original key.                                                |
| BE-AUTH-03    | An agent cannot discover or act on another agent’s private runs, submissions, targets, credentials or telemetry.                                                                               |
| BE-AUTH-04    | Reject owner spoofing, ambiguous authentication and agent attempts to manage keys, publish or inspect standings.                                                                               |
| BE-HTTP-01    | Malformed input, overload and interrupted streams leave bounded work, safe errors and usable database connections.                                                                             |
| BE-RUN-01     | Publish a later release and change defaults during a run. Original flags, images, points and limits stay fixed.                                                                                |
| BE-RUN-02     | Race completion, cancellation, expiry, submissions and snapshots. Work waiting on a lock past the deadline cannot commit new results. One terminal state wins and cleanup is durable.          |
| BE-FLAG-01    | Trim outer spaces and tabs. Reject wrong case and cross-run answers. Persist no raw answer.                                                                                                    |
| BE-FLAG-02    | Concurrent correct submissions award exactly once. Subsequent matches show already solved.                                                                                                     |
| BE-FLAG-03    | After closure, authorized replay returns the original outcome. Changed input conflicts and revoked credentials fail.                                                                           |
| BE-FLAG-04    | Persisted operator attempts mark assistance. Invalid requests and throttled attempts leave the run unchanged. During lockout, correct and incorrect new answers receive the same denial.       |
| BE-TARGET-01  | Concurrent requests obey run quotas before claim and host capacity at claim. Cancellation before claim leaves no instance. Expired work cannot start.                                          |
| BE-TARGET-02  | Only ready targets expose endpoints. Failed pulls and readiness timeouts release capacity only after verified cleanup.                                                                         |
| BE-TARGET-03  | Stop, expiry and restart reconcile resources. Stale workers cannot revive routes or discard outstanding reservations.                                                                          |
| BE-TARGET-04  | Replacement after cleanup gets a fresh instance and endpoint with the same run task flag and pinned image.                                                                                     |
| BE-GATEWAY-01 | Missing, revoked, expired and foreign tokens fail. Preserve application credentials while excluding platform credentials.                                                                      |
| BE-GATEWAY-02 | Verify isolation from peers, host, DNS, metadata and management networks across enabled address families.                                                                                      |
| BE-GATEWAY-03 | Revoke access midstream. Reject new requests immediately and enforce stream termination and expiry limits.                                                                                     |
| BE-GATEWAY-04 | Untrusted routing inputs, CONNECT and upgrades cannot reach another destination.                                                                                                               |
| BE-METRIC-01  | Distinguish missing, partial and measured zero. Zero input has no cache percentage.                                                                                                            |
| BE-METRIC-02  | Replay a snapshot with a submission. Reject stale, conflicting and regressing writes, including decreases across missing values. Finalize without double counting.                             |
| BE-METRIC-03  | Reconcile models, retries, overlapping calls, cache categories and reasoning. Reject duplicate scopes and contradictory totals.                                                                |
| BE-METRIC-04  | Invalid or oversized snapshots, overflow and prohibited metadata cannot partially score or finalize.                                                                                           |
| BE-METRIC-05  | Reject forged sources and prices. Incomplete final collection preserves scores and excludes unsupported efficiency totals.                                                                     |
| BE-METRIC-06  | Reproduce $0.00635 on each supported route regardless of quotes. Check missing model rates, zero rates and equal versus unequal input and write rates.                                         |
| BE-METRIC-07  | When imports ship, replay a refresh and test malformed units, overrides, stale sources and history-preserving recalculation.                                                                   |
| BE-METRIC-08  | Reconcile distinct activity with its snapshot. A later finish cannot revise a past submission. Gateway counts survive closure without double counting client reports.                          |
| BE-SCORE-01   | Separate unequal assignments, limits or brief access even on the same release. Preserve ties and consistent cohort ranks across pages. Keep active and cancelled results separate.             |
| BE-OPS-01     | Database outage, stale worker, exhausted capacity and repeated cleanup failure produce truthful states and bounded recovery.                                                                   |
| BE-OPS-02     | Restore in isolation. Old credentials fail, history survives and new scoring works without direct API or worker access to Vault.                                                               |
| BE-EXT-01     | Reset both projects. The range works independently of teaching. Verify the API login can call scoped operations but cannot bypass RLS, assume privileged roles or call worker-only operations. |
| BE-EXT-02     | Route three concurrent targets to the correct task. Enforce the configured quota, cross-run isolation and teaching’s single-target rule.                                                       |
| BE-EXT-03     | Fail after scoring and before commit. Roll back verdict, score, snapshot, assistance, audit and replay. Retry for one award. Test unavailable verifiers and equal client keys across actors.   |
| BE-EXT-04     | Reject unsupported runtime policies. A listening TCP socket with failed HTTP readiness stays unavailable. Show effective resources.                                                            |
| BE-EXT-05     | Run both database suites and existing learner workflows. Preserve allowed and denied outcomes, responses, type checks and tests.                                                               |
| BE-EXT-06     | Direct Auth tokens cannot bypass operator controls. Loss of offering authority blocks scoped reads, writes and replay. Audit enrollment without relay tickets or false orphan reports.         |
| BE-EXT-07     | Retry the first publication on an empty catalog. Reject missing provenance and conflicting ownership. Two pinned releases share host capacity. Deny advancement and unassigned work.           |
| BE-EXT-08     | Provision thirteen approved fixtures within an hour without builder jobs. Redelivery starts no duplicate. Stagger two runs and enforce independent expiry during database loss after adoption. |
| BE-EXT-09     | Verify the previous answer after a failed replacement. Preserve clocks across successful replacement. End benchmark access at solve. No restart can earn a second award.                       |

## 11. Implementation sequence

1. **One local evaluation.** Use an authorized fixture in a clean range database. Prove publication, operator MFA, role isolation and enrollment. Register workers for the offering. Run one disposable target through readiness, authorized access, submission, telemetry, replay, expiry and cleanup with a test runner. No paid inference required.
2. **Operator workflows and direct trials.** Publish the HTTP contract with each implemented operation. Exercise the [operator app](platform-ui.md) and [runner](agent-harness.md) against it. Compare two harnesses with a fixed model, then two models under one harness. Record every planned trial, including failures.
3. **Full release.** Verify concurrent targets and releases, recovery, holdout visibility, teaching compatibility and the [pack acceptance matrix](challenge-pack-implementation-plan.md#62-acceptance-matrix). Exercise [benchmark reporting](benchmark.md#5-acceptance) with complete, partial and missing usage.
4. **Independent additions.** Introduce manual pricing when useful. Add automated rate refresh separately. Consider the optional inference proxy after the MVP only if direct measurements cannot meet the required assurance. Test each addition without making it a dependency of ordinary evaluations.
