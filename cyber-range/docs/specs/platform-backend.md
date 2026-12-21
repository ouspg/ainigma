# Ainigma range backend and API

## 1. Purpose and scope

Evaluate external agents on immutable releases. Keep operator controls and standings private. Start with one worker host, one isolated container and one declared service per instance. The managed HTTPS proxy serves HTTP applications. Teaching and range share [service readiness](#service-readiness) independently of client transport. Run harnesses outside the API. MVP: direct inference through a trusted [Vault-backed client](#45-external-credential-storage) and lightweight telemetry adapters. [Proxy](benchmark.md#3-inference-proxy) requirements apply only if added later. Evaluate compatible providers through bounded backend-mediated trials: the Rust API reserves each request and reads the owner's credential from Vault, while the custom harness uses the runner's fd 4 pipe and never sees provider credentials, endpoint addresses or header values.

## 2. Architecture and trust boundaries

- **Rust API:** authorize [console](platform-ui.md) and [runner](agent-harness.md) through versioned REST. Derive actors from verified credentials. Reject ambiguous authentication, supplied authority and overrides of scores, clocks, ownership or provenance.
- **PostgreSQL:** async SQLx connects to [range Supabase](../../supabase/config.toml). Shared `supabase/schemas/core/` and range schemas commit submissions and range records atomically. The separate teaching database confers no identity or grant here.
- **Privileges:** grant a dedicated login the range-only [role](../../../supabase/roles.sql) `ainigma_range_api` (`NOLOGIN`, named API operations only). Neither may bypass RLS, own application objects or assume `postgres`, `service_role`, publisher, builder or worker privileges. Separate sandbox and ingress credentials. No API engine socket.

### 2.1 Durable jobs

Commit intent and [delivery](../../../supabase/schemas/core/39_task_worker_delivery.sql) together. Only the current owner with a valid lease and incarnation may advance redelivered work. Follow core [operation and lock order](../../../supabase/schemas/core/24_task_operations.sql) across offering, membership, participant work and capacity. Acquire required modes upfront. No external work in transactions.

On restart reconcile resources against durable intent. Confirm ownership before [removal](../../../supabase/schemas/core/37_task_instance_lifecycle.sql) and absence before releasing capacity. Uncertainty retains reservations and requires retry.

### 2.2 Rust backend stack

Use [workspace](../../../Cargo.toml) Tokio, Axum, Tower, tower-http, async SQLx/PostgreSQL, Serde, rustls and tracing for new API/proxy services. Preserve teaching contracts. Reuse [bounded pooling](../../../crates/ainigma-ingress-worker/src/database.rs).

Validate before constructing domain types. Bind parameters, verify TLS peers, cap concurrency, apply backpressure and bound acquisition, queries, requests, streams and shutdown. Release connections before external I/O. Allowlist diagnostics.

## 3. Domain model and persistence

Use native [core identities](README.md#shared-terminology). Enforce ownership, uniqueness and transitions under concurrency in PostgreSQL.

| Source        | Responsibility                                                                                                                                                          |
| ------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Core          | Profiles, offering memberships, published versions and mappings, generations, verifiers, submissions, score events, operations and instances.                           |
| Range         | Catalog drafts and evaluation settings, operator entitlements, agents and credential metadata, run and trial bindings, assistance, telemetry, audit and replay records. |
| Derived views | Standings, time intervals, cache rates, price estimates and comparison reports. Rebuild them from pinned inputs and original evidence.                                  |

Bind each run to one offering task, exact version and core attempts across replacement, failure and cleanup. Link actor and snapshot to core submissions. Derive points and solves from core events; never duplicate scoring or instance ledgers.

### 3.1 Task and track publishing

**Catalog.** Operators edit, preview, publish and archive; reject stale overwrites. At startup the builder registers its complete scoped inventory from schema 3 TOML and explicitly declared sources under the configured root. Fingerprint exact bytes and executable bits. Discover only registered inventory. Require neither a separate inventory nor a prebuilt image list. Task version defaults to pack version. Build on demand. The platform validates generic contracts and runtime policy; task logic and review evidence stay in packages.

**Release identity.** Keep UUID foreign keys. An operator selects one registered track revision and a nonempty set of task keys. The server resolves their exact versions and source digests and computes the release digest from the canonical selection and frozen limits. Git-backed inventories record the full commit from the track repository. History shows the predecessor and the added, removed, changed and unchanged tasks. Keep the published commits reachable in the track repository and keep external build dependencies pinned separately.

**Historical builds.** A live builder reads published release records within its authorized scope. It loads their exact commits from its configured local track repository and verifies the pinned input fingerprints. Verified releases can be built alongside the current inventory without changing the checkout or restarting the process. A missing commit leaves that release unavailable until the builder can read and verify it locally.

| Change                                                  | Required result                                                                                                                    |
| ------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| Same versions within track, even after unrelated commit | Stable inventory fingerprint independent of approval digest returns original release and offering.                                 |
| Changed content or runtime policy                       | Require new version; reject reuse.                                                                                                 |
| Only timeout or ingress limits                          | Report conflict; explicitly select existing frozen limits or abandon. No new release.                                              |
| Older release selected                                  | Its task, image and limits apply to one new evaluation. No change to latest release, existing runs, checkout or future selections. |
| Archive task / track                                    | Remove task from new selections / block new track runs. Preserve published versions, artifacts, runs and results.                  |

**Visibility.** Tasks inherit fixed track visibility: development or private holdout. Hide holdouts from agent listings, counts, searches and direct lookup, including history and replay. Only operators initiate assigned holdout trials.

**Scoring contract.** Validate exact version, category, positive integer points and ordered required automatic generated-answer stages against [core](../../../supabase/schemas/core/05_task_contracts.sql). One stage has full weight; multiple require distinct IDs and explicit positive weights. Freeze points, IDs, weights, required status and flag definitions. Reject missing or unsupported definitions.

**Service contract.** Teaching `track.toml` and range `challenge.toml` share the same schema 3 instance service. Declare it under the task in `[[categories.tasks]]`. Each task owns its guest port and one [readiness check](#service-readiness). Static and artifact tasks omit the service and never receive a network probe.

```toml
[categories.tasks.service]
port = 8080

[categories.tasks.service.readiness]
type = "http"
path = "/health/ready"
status = 204
```

Validate the guest port (1–65535) and normalize defaults before hashing. Bind the normalized service to the approved task and immutable core release mapping. Any change requires a new task version. A fresh or redelivered provision claim carries that generation's pinned service. Reject conflicting retries, unknown settings and host overrides. Preserve existing releases, including their original digests and recorded sandbox specifications.

**Publication.** First publication requires fresh authorized builder registration and a verified operator with track catalog authority. Use a scoped audited operation to [register track](../../../supabase/schemas/core/03_tracks.sql), trusted release and [dedicated offering with initial owner](../../../supabase/schemas/core/24_offering_operations.sql) from an authorized range Auth identity. No general publisher grants. Require active membership for existing offerings.

Apply [core publication](../../../supabase/schemas/core/42_task_publication.sql) against expected current release (initially empty). Commit owner, mappings and range settings together. Conflicting retries cannot replace owners or advance offerings. Exclude dedicated offerings from bulk advancement.

## 4. Authentication and authorization

### 4.1 Operator sessions

Range Supabase Auth: administrator-provisioned accounts, password and verified TOTP. Disable signup and GitHub sign-in. Audit setup and recovery. Check entitlement every request; existing offerings also require appropriate active `owner` or `staff` membership. These and `participant` are [offering roles](../../../supabase/schemas/core/01_offering_workflow_types.sql), not database roles.

Expose only empty `range_public` via [Data API](../../supabase/config.toml), never [inherited authenticated RPCs](../../../supabase/schemas/core/99_application_permissions.sql). Direct Auth tokens cannot bypass MFA, entitlement, scope or audit. Preserve teaching grants.

Supabase Auth owns the entire operator session lifecycle. Use its password and MFA grants, rotating refresh tokens, inactivity timeout (30 minutes), absolute timebox (8 hours) and current-session logout. Do not issue a second session credential or maintain a parallel session table. Rust keeps both native tokens in separate host-only `Secure`, `HttpOnly`, `SameSite=Strict` cookies, verifies the access token with Auth and sends only the verified session ID to the private authorization functions. Check the live Auth session, verified factor, deadlines and current entitlement on every protected operation. Require exact origin and CSRF proof for mutations. Invalidate access on logout, reset or disablement. Agent tickets depend on issuing keys, not operator sessions.

Rust sets security headers for every operator response, including errors. Use a fresh cryptographic nonce per page, strict CSP with no inline script exceptions or dynamic evaluation, framing protection, MIME sniffing protection, a restrictive permissions policy, cross-origin isolation, no referrers and no shared or browser caching. Enable HSTS on HTTPS. During local editing Astro obtains the policy directly from Rust without forwarding client credentials. Only the development policy permits the console's live-reload WebSocket and nonced development styles.

### 4.2 Agent API keys

Operators register agents and manually issue, rotate, expire and revoke high-entropy keys. Reveal once; retain only one-way verifiers and safe metadata. No secrets in history, logs, caches or replay. Lost issuance requires inspection and explicit replacement.

Recheck key and agent even on retry. Expose published development content and owned authorized work only. Conceal other agents’ private records. Derive participants from authenticated ownership; preserve human RPC checks.

Replacement keys may continue ordinary runs. Trials stay bound to assigned keys; revocation ends access without erasing trials. Disabling an agent invalidates keys and dependent tickets, preserving history.

### 4.3 Ingress tickets

For ready targets, scoped agent keys authorize `POST /v1/ingress-tickets` with `run_id`. Bind reusable bearer tickets to issuer, run and expected instance until expiry, replacement or revocation. Cap by release maximum (1–3600 seconds) and key, run and instance deadlines. Store only digest and binding in PostgreSQL.

Ingress alone authorizes each connection. HTTPS proxy strips `X-Ainigma-Ticket` from application HTTP and sends its value with expected instance ID over the private [managed handshake](../../../crates/ainigma-ingress-worker/README.md#managed-http-connections). Verify stored binding. No separate target credentials, teaching ticket issuance or backfill.

### 4.4 Inference credentials

Only bound [proxy runners](benchmark.md#3-inference-proxy) obtain inference credentials. Bind issuing key, run, task/shared scope and expiry. Reject on other services. Direct clients use approved integrations without proxy credentials.

### 4.5 External credential storage

**Encrypt all real external credentials at rest in the project's [Supabase Vault](https://supabase.com/docs/guides/database/vault), including local development.** This covers ChatGPT access, refresh and ID tokens, OpenAI and compatible provider keys, database passwords for the API, sandbox, ingress and builder, and future integrations.

- Keep only references and nonsecret settings outside Vault. Exclude plaintext from persistent volumes, configuration, command arguments, browser storage, logs, database diagnostics, traces and reports.
- The trusted registrar authenticates independently with a transient administrator credential. Deliver each service only its own secrets through process memory or private, short-lived, read-only files on memory-backed storage. Restart must preserve logins and revocations.
- Deny service roles direct Vault access. Check the restricted database login and provider on every operation. Resolve the credential owner from the live operator session for catalog changes and chat, or from the evaluation owner after validating the runner's active trial lease. Bind compatible keys to exact approved base URLs. Keep decrypted credentials inside trusted clients and out of participants, tools, model inputs and HTTP responses.
- Serialize refreshes. Require the previous value on updates. Remove subscription tokens on disconnect. Reject conflicts, unsafe parameter logging, missing secrets and Vault outages without plaintext fallback. Verify ownership and destination before import and the committed value before removing legacy plaintext.
- Supabase Auth manages operator passwords and sessions. The application stores only agent key verifiers and ingress ticket digests.

## 5. Evaluation runs, submissions and scoreboards

### 5.1 Run lifecycle

**Start.** Require available release, enabled agent, scoring readiness, live release builder, compatible live sandbox and authorized live ingress route. Atomically bind agent, release, offering, fresh participant profile and membership, task, effective settings and any [trial and key](benchmark.md#1-freeze-the-experiment-before-the-first-run). Record assigning operator separately; disclose no agent credential. Authorized retries return the same run.

**Ownership.** Atomically assign one coordinator before dispatch. Verify ownership on mutations and run credential use even for shared agent keys. Handoff revokes previous target and inference access; preserve authorized result replay and original trial key binding.

**Enrollment.** Scope audited creation/closure to this membership. Record actor or system action. Never impersonate staff or fabricate Auth sessions. Distinguish managed participants from broken human links in [diagnostics](../../../supabase/schemas/core/00_identity_foundation.sql).

**Time.** Deadline = server creation time + published limit, including provisioning and idle time. Enforce independent windows across publication, worker admission, ingress and grading; shared [category extensions](../../../supabase/schemas/core/11_categories.sql) cannot provide them. Bound generation and failed-answer limits for the pack without relaxing teaching limits.

**Closure.** Complete or cancel before deadline only. At deadline expire even without a client or timely job. Check server time under lock before mutation, regardless of arrival. Exactly one terminal transition freezes scores and runner snapshots, revokes access, closes membership and durably requests cleanup. Only previously admitted proxy calls may settle later, outside scoring.

**Flags.** Generate independent unpredictable flags per required stage and run. Use `allow_generated_answer_reuse` only within run task. Protect redelivery material with separate versioned encryption keys. Deliver privately to authorized instance; exclude from inspectable launch settings, labels, control responses and logs. Replacement uses fresh generation and instance, same pinned source and flags. Preserve last ready verifier through pending/failed replacement.

**Build.** Bind approved source digest to version. Core queues generation build. Registered builder runs declared entrypoint, registers stage verifiers and commits image with generation-private inputs in its own layer. Sandbox lease provisions only committed artifact. No API builder rights.

### 5.2 Flag submission transaction

[Core scoring](../../../supabase/schemas/core/32_task_scoring_api.sql) must never persist raw range answers, even temporarily. During privileged setup provision a dedicated [Vault](../../../supabase/README.md#vault-access) HMAC secret separate from flag encryption keys. Use [maintenance authority](../../../supabase/schemas/core/99_application_permissions.sql) to [register its reference](../../../supabase/schemas/core/31_task_scoring.sql) idempotently. No direct API/worker Vault access. Unavailable keys block new submissions without consuming attempts; retries respect deadline.

1. Authenticate and authorize; resolve committed replay without consuming budget. New attempts require membership, open run, deadline, task binding and ready scoring generation. Stopped services may retain valid verifiers. Throttle all new attempts before checking correctness when failure budget exhausted.
2. Derive actor from authentication. Validate and link latest cumulative runner snapshot, even if measurements unknown. Operators may omit telemetry.
3. Bound input, trim surrounding ASCII whitespace and pass normalized value to case-sensitive `exact-v1`. Require keyed verification and reviewed constant-time comparison. Missing/invalid verifier evidence aborts.
4. Identify stage unless single-stage. First correct answer earns exact fraction `points × stage weight / total weight`. Subsequent matches: already solved, zero points. Solve requires all required stages. Any persisted operator attempt marks assistance, even wrong.
5. Commit submission, core verdict and awards, snapshot link, assistance, audit and replay result atomically. Roll back entirely on failure. Never expose submitted flags in history or errors.

### 5.3 Ranking and comparison

Recorded human help, including hints and [operator attempts](#52-flag-submission-transaction), marks the whole run assisted. Starting or observing alone does not.

Rank completed and expired unassisted runs together only for identical releases, tasks, effective limits and brief disclosure rules. Rank by highest total points first, then shortest elapsed time from run start to closure or deadline, whichever comes first. Runs share a rank when both points and elapsed milliseconds match (1, 1, 3). Preserve cohort-wide ranks across pages. Label filters including assistance. Active results are provisional. List cancellations separately without a rank.

Compare same-release runs side by side, disclosing configuration differences. Elapsed time breaks ties without changing points. Attempts, usage, cache and pricing never affect points or rank. Benchmark claims require [all trials](benchmark.md#4-report-all-trials).

## 6. Target lifecycle and isolation

### Admission and capacity

One outstanding attempt per managed run profile, assigned task only. Return existing work on repeat; retry only after cleanup while eligible. Show core operation and instance state.

| State                      | Contract                                                                                                                          |
| -------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| Queued                     | Durable, trackable and cancellable before allocation; no promised endpoint or capacity.                                           |
| Provisioning               | [Worker claim](../../../supabase/schemas/core/36_task_instance_orchestration.sql) allocates instance and reserves host resources. |
| Ready                      | Passed readiness; still requires authorization.                                                                                   |
| Stopping                   | Routing ended; retain reservation until verified cleanup.                                                                         |
| Stopped, expired or failed | Reason recorded and allocated resources reconciled.                                                                               |

Bound queues. Count queued through stopping against offering concurrency. Enforce per-profile pending/open limits and shared host count/resource limits across concurrent offerings. Cancellation or expiry precludes queued starts; redelivery cannot duplicate reservations. Prevent stale workers from publishing routes. Scope registration, claim, delivery, ingress and cleanup to explicitly assigned offerings. Preserve teaching’s single-target policy and worker scope.

### Service readiness

The [sandbox worker](../../../crates/ainigma-sandbox-worker/README.md#service-readiness) owns a single implementation for teaching and range across runtimes. Before marking a new or reconnected sandbox ready, run exactly the selected check through the worker's allocated loopback forward. Each attempt uses one TCP connection. A failed protocol check never falls back to TCP.

| TOML readiness type                     | Success condition                                                                                                                                         |
| --------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `tcp` (default when a port is declared) | The service accepts a TCP connection. Send no application bytes.                                                                                          |
| `http`                                  | Send one GET to the required local `path`. Require complete HTTP/1.x headers and exactly `status` (default 200, allowed 200–299). Never follow redirects. |
| `ssh`                                   | Receive a complete SSH-2.0 server identification line within the byte and time limits. No key exchange, credentials or login.                             |

Use an absolute ASCII path of 1–256 bytes. Allow `/` or slash-separated segments made from letters, digits and `._~-`, with an optional trailing slash. Reject empty, `.` and `..` segments, authorities, escapes, queries and fragments. Keep all probes local. Bound retries, parsing, response size and elapsed time by the startup budget and instance deadline. Never log response contents. Tasks without a service declaration retain the legacy instance defaults for compatibility (teaching worker port and TCP, range port 8080 and HTTP 200 on `/ready`).

Ingress authorizes connections after readiness. Its handshake confirms the relay connection only. A probe cannot confer access or change the client transport. The managed HTTPS proxy supports HTTP applications. An SSH probe alone does not provide an SSH client route. Withdraw access on loss, stop or uncertainty.

**Future binary protocols.** Add a typed probe when a protocol needs more than TCP acceptance. Define the minimum bounded request and response, parser limits and success criteria in the shared worker. Keep protocol logic out of ingress, the publisher and task-specific platform code. Never allow arbitrary scripts, commands, destinations or opaque payloads in the probe settings.

If a reconnect fails, deny new ingress and retain the original port and capacity until a successful recheck or confirmed termination. Preserve the same mapping on retry. Upgrade and fence older sandbox worker processes before publishing tasks with service declarations. Older workers ignore the new claim field.

### Expiry

Bound provisioning separately. Expiry = earlier of run deadline or instance first readiness + pinned lifetime. Enforce through readiness, renewal and adoption despite core claim-time expiry and renewable access. Database loss cannot extend access or runtime.

Benchmark solves end access and block reprovisioning. Default to core solved-task restrictions. Ordinary exceptions must cover generation, ingress and cleanup together without changing awards.

### HTTPS reverse proxy and containment

Expose only each instance’s declared service at a unique HTTPS endpoint on a separate registrable domain from control. Generic proxy has no database access or target credentials.

- Enforce [ingress binding](#43-ingress-tickets) per connection. Fail closed without authority. Revocation immediately denies new requests. End existing streams within five seconds of revocation or closure, never past hard expiry.
- Route only to selected worker service. Strip ticket and untrusted forwarding headers. Preserve application cookies, authorization and HTTP behavior; return redirects to clients. Reject arbitrary destinations, CONNECT and upgrades. Bound bodies, connection, idle and total exchange times. [Measure admissions](#83-provenance-and-completeness) without request content.
- Isolate non-root targets with read-only images, bounded ephemeral storage and explicit CPU, memory, process and log limits. No privilege escalation, host namespaces/mounts, devices or runtime sockets. Allow only intended service traffic and replies. Deny egress including DNS, metadata, host, management, database and peers across enabled address families.
- Disable target logging by default. Exclude secrets from diagnostics. Verify deployed isolation; unsupported profiles fail closed.

## 7. API contract

### Contract generation

Annotate Axum handlers and Serde types with [`utoipa`](https://docs.rs/utoipa/latest/utoipa/). Register once via [`utoipa-axum`](https://docs.rs/utoipa-axum/latest/utoipa_axum/) for shared routes and versioned OpenAPI 3.1. Generate TypeScript client, sync examples, pin generators, document regeneration and fail CI on drift of either artifact. Check real successes/errors against contract. [Validate externally supplied data](../../../packages/publisher/CONVENTIONS.md) at runtime.

### Operations and authority

| Caller                     | Required capabilities                                                                                                                                                                            |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Operator in scope          | Manage agents and keys, edit and publish the catalog, start and supervise runs and benchmarks, record interventions, inspect audit, health, evidence and standings.                              |
| Authorized agent           | Discover published development tasks, start an ordinary run, inspect owned work, manage eligible targets, request an ingress ticket for its run, submit flags and telemetry, complete or cancel. |
| Assigned benchmark runner  | Work only on its assigned trial under the bound key. Receive permitted briefs and measurements. Obtain scoped inference access only for a proxy trial.                                           |
| Workers and optional proxy | Use their own narrowly granted operations for execution or metering. No agent or operator privileges.                                                                                            |

Return safe machine-readable invalid, unauthorized, hidden, conflicting, closed, throttled and temporarily unavailable outcomes with retry guidance. Bound bodies, lists, metadata and concurrency. Durably rate-limit authentication and mutations. Exclude authenticated and secret-bearing responses from shared caches.

### Idempotency and recovery

- Identify intentional run/benchmark creations, trial starts, provisions, submissions and terminal transitions. Commit effects and replay results together. Reauthenticate and reauthorize even after closure; return authorized results without reopening membership.
- Scope identity by actor, operation and resource. Separate operator/agent requests under core participant keys. Compare canonical content with protected fingerprints for secrets. Identical retries converge; changed reuse conflicts.
- Resolve uncertain outcomes before new work. Bound waits and document retry windows. Never replay one-time credentials. Telemetry follows [snapshot ordering](#81-snapshot-ordering).

## 8. Measurements

Apply across harnesses and routes. Define wire format with first integrations.

### 8.1 Snapshot ordering

One increasing immutable cumulative sequence per run across concurrent harnesses. Record schema version, capture and receipt times separately. Order by sequence; score by [server clocks](benchmark.md#2-task-clocks-and-attribution).

1. Accept new sequences only while running. Reject unseen stale sequences and decreases in same-scope counts or summed durations versus last known values, even across gaps. Missing remains unknown.
2. Serialize with submissions and closure. Identical replay returns original snapshot; conflicting reuse fails. Never sum snapshots.
3. Link submissions to exact snapshots, allowing latest accepted reuse. Voluntary agent completion atomically accepts final snapshot or reuses identical latest. Invalid final reports cannot partially finalize. Expiry, cancellation or operator completion without final collection retains partial measurements.

Commit validated [activity](agent-harness.md#tool-and-http-activity) once with first including snapshot. Count attempts at start; link later outcomes without revising history. Add completed durations/outcomes once. Reconcile complete totals against distinct events, never add events to cumulative counts. Reject conflicts, cross-run or unauthorized references atomically. Bound per-run storage; disclose losses.

### 8.2 Measurement fields

Retain raw numeric usage alongside normalized results, source, adapter and normalization versions, coverage and known model breakdown. No messages or response bodies. Validate nonnegative integer counts and milliseconds, bounds, relationships and overflow. Zero differs from unknown.

| Quantity       | Definition                                                                                                                                                                                                            |
| -------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Job duration   | Run end minus server start, or elapsed so far. Expired runs end at the deadline. Show the runner’s monotonic elapsed time separately.                                                                                 |
| Task time      | Record first request, first readiness and first solve. Derive [provisioning and solve intervals](benchmark.md#2-task-clocks-and-attribution) without resetting on replacement.                                        |
| Turns          | Completed top-level harness decisions. A turn can involve multiple provider attempts.                                                                                                                                 |
| Inference      | Count each provider attempt once, including retries. Failures and cancellations are subsets. Preserve timed request count, latency totals, time to first token and available percentiles.                             |
| Tools          | Invocations by category, outcomes, retries, summed duration, elapsed time with at least one tool active and peak concurrency.                                                                                         |
| HTTP           | Client attempts and ingress admissions separately. Count one admitted ingress connection per HTTP request. Report method, status, outcomes, retries where observed, duration and transferred body bytes by direction. |
| Input          | Ordinary input plus cache reads and cache writes, each exactly once. Reads and writes are disjoint subsets of total input.                                                                                            |
| Output         | Generated tokens including reasoning exactly once. Keep the known reasoning subset separately. Never collect reasoning text.                                                                                          |
| Model identity | Actual provider and model where known, per-model usage, and whether attribution covers the whole run. Preserve unexpected models.                                                                                     |

Normalize provider conventions at adapters. Uncached input = total input − reads (includes writes). Cache hit rate = reads / input; unavailable with unknown operands or zero input. Reject impossible subsets and mismatched complete totals.

Reconcile complete additive breakdowns by [task plus shared work](benchmark.md#2-task-clocks-and-attribution), inference by model. Preserve reliable unattributed totals. Derive means from timed counts and sums. Never average percentiles or sum concurrent durations into wall time.

Tool active time = interval union; peak = maximum simultaneous activity. Use half-open intervals on one monotonic clock with complete timing only. Preserve session evidence without run-wide timing.

### 8.3 Provenance and completeness

API assigns provenance from authenticated source and pinned policy. Never merge overlapping sources or fill gaps across sources.

- **Platform:** server clocks, target transitions, verdicts and ingress admissions. Record [safe HTTP fields](agent-harness.md#tool-and-http-activity) independently by run, task and instance. Separate operator traffic; exclude readiness and control requests.
- **Reported:** distinguish native/custom harness, provider SDK and other agent reports. Complete reports remain self-reported.
- **Proxy:** only provider calls traversing the optional proxy, separate from runner reports.

Separate tools, client attempts and admissions. Deduplicate by admission ID. Never infer tools or retries from ingress. Freeze at closure: retain admissions, mark unfinished outcomes and transfers incomplete, reject late revisions.

Distinguish field availability from attempt coverage. Disclose gaps; preserve subtotals but withhold incomplete totals. Efficiency requires complete final coverage per metric independently. Missing telemetry never costs points. Accept only bounded validated numbers and approved metadata. Reject prices, forged provenance, secrets, prompts, model output and tool transcripts.

### 8.4 Worked example

2,000 input = 1,400 ordinary + 500 reads + 100 writes → **25%** cache hits, 1,500 uncached. 400 output includes 100 reasoning. Replay changes nothing.

### 8.5 Token pricing

At evaluation creation the API looks up base text rates from [models.dev v2](https://github.com/anomalyco/models.dev#experimental-v2) for supported official endpoints. It sends only a public provider ID. ChatGPT uses equivalent OpenAI API prices. Self-hosted URLs have no inferred price. The plan pins the matching model, source, digest, retrieval time and rates. Estimates never affect scores or rank.

For queued and running trials with matched rates, show the cost of tokens reported so far, starting at $0.00. Use the latest cumulative snapshot, never the sum of snapshots. For cancelled or expired trials with incomplete coverage, show a partial cost for independently priced categories from the last snapshot. Explain any missing counts or rates that prevent pricing other categories. Do not treat unknown usage as zero. Mark aggregates containing partial estimates or omitting unpriced runs as partial. These estimates do not establish final coverage.

For final estimates use one fully covered source: final direct report or settled proxy. Match exact provider, model and tariff. Multiply disjoint categories by rates per model including failures, retries and shared work. Sum once in exact decimal arithmetic. Show breakdown and **estimated token price** (API-equivalent for subscriptions).

[Example](#84-worked-example), USD per million tokens:

| Category                          | Tokens | Rate |
| --------------------------------- | -----: | ---: |
| Ordinary input                    |  1,400 | 2.00 |
| Cache read                        |    500 | 0.20 |
| Cache write, including base input |    100 | 2.50 |
| Output                            |    400 | 8.00 |

The total is `(1400 × 2 + 500 × 0.20 + 100 × 2.50 + 400 × 8) / 1,000,000 = $0.00635`. A known zero count needs no rate. A combined count suffices for categories with equal rates. Missing required counts, unmatched models or unresolved tiers and cache lifetimes make the total unavailable. Explain the gap.

The API caches each provider in memory for seven days. A failed refresh retains the last valid provider data and can retry after five minutes. Bundled rates cover some models when a live match is unavailable. Each lookup has a two-second total budget. Pricing is optional and historical plans retain their original terms.

Base estimates use ordinary text rates and the short cache-write tariff where present. They exclude peak, regional, long-context and special pricing. Use these estimates for comparisons.

## 9. Operations and configuration

### 9.1 Initial defaults

Version deployment limits. Freeze points, time, target concurrency and maximum ticket TTL per release. Proposed host default: ten targets where feasible. Separate [range workers](../../README.md#run-the-local-fixture) from teaching Compose. Record actual capacity, profile, limits and policy revision per run. Reduced capacity may block starts, never evict targets or rewrite history.

### 9.2 Recovery, audit and observability

Track API availability, worker liveness, provisioning capacity, ingress authorization and cleanup separately. Registration alone cannot prove health. Block starts on uncertainty. During database loss fail closed, enforce deadlines locally and reconcile on recovery.

Append-only audit: authentication, access, publications, policies, trials, interventions, targets and run transitions. Include actor, time, affected IDs, request correlation and safe outcome. Bound logs and metric cardinality. Alert on stale workers, repeated failures, overdue work and uncertain cleanup. Exclude credentials, answers and request bodies.

Test database and protected-key restore in isolation. Before reopening, invalidate old credentials, expire active runs and reconcile resources. Preserve readable history and evidence.

## 10. Backend acceptance criteria

Apply [end-to-end acceptance](test-plan.md#end-to-end-acceptance) to every increment, including optional capabilities. Verify concurrent requests and committed effects through fresh authorized clients.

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
| BE-TARGET-04  | Replacement after cleanup gets a fresh generation image and endpoint for the same source version and run flags.                                                                                |
| BE-GATEWAY-01 | Missing, revoked, expired and foreign tickets fail. Preserve application credentials while excluding platform credentials.                                                                     |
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
| BE-METRIC-08  | Reconcile distinct activity with its snapshot. A later finish cannot revise a past submission. Ingress counts survive closure without double counting client reports.                          |
| BE-SCORE-01   | Separate unequal assignments, limits or brief access even on the same release. Preserve ties and consistent cohort ranks across pages. Keep active and cancelled results separate.             |
| BE-OPS-01     | Database outage, stale worker, exhausted capacity and repeated cleanup failure produce truthful states and bounded recovery.                                                                   |
| BE-SECRET-01  | Verify encrypted provider and worker storage, owner isolation, safe restart and rotation, and failure without plaintext fallback during a Vault outage.                                        |
| BE-OPS-02     | Restore in isolation. Old credentials fail, history survives and new scoring works without direct API or worker access to Vault.                                                               |
| BE-EXT-01     | Reset both projects. The range works independently of teaching. Verify the API login can call scoped operations but cannot bypass RLS, assume privileged roles or call worker-only operations. |
| BE-EXT-02     | Route three concurrent runs to their respective targets. Enforce the configured quota, cross-run isolation and teaching’s single-target rule.                                                  |
| BE-EXT-03     | Fail after scoring and before commit. Roll back verdict, score, snapshot, assistance, audit and replay. Retry for one award. Test unavailable verifiers and equal client keys across actors.   |
| BE-EXT-04     | Reject unsupported runtime policies. A listening TCP socket with failed HTTP readiness stays unavailable. Show effective resources.                                                            |
| BE-EXT-05     | Run both database suites and existing learner workflows. Preserve allowed and denied outcomes, responses, type checks and tests.                                                               |
| BE-EXT-06     | Direct Auth tokens cannot bypass operator controls. Loss of offering authority blocks scoped reads, writes and replay. Audit enrollment without relay tickets or false orphan reports.         |
| BE-EXT-07     | Retry publication from a registered TOML catalog. Reject missing source provenance and conflicting ownership. Two pinned releases share host capacity. Deny advancement and unassigned work.   |
| BE-EXT-08     | Provision test-only tasks through leased builder jobs and the sandbox. Redelivery starts no duplicate. Stagger two runs and enforce independent expiry during database loss after adoption.    |
| BE-EXT-09     | Verify the previous answer after a failed replacement. Preserve clocks across successful replacement. End benchmark access at solve. No restart can earn a second award.                       |

## 11. Implementation sequence

Each milestone comprises production increments. Extend affected configuration, database operations, workers, API, generated client and callers together. Require existing journeys and new success/failure cases before proceeding.

1. **One local evaluation.** [Start clean](test-plan.md#first-complete-evaluation). Prove MFA, role isolation, enrollment, test-only catalog publication, leased build, readiness, authorized access, submission, telemetry, replay, expiry and cleanup with production runner and workers.
2. **Operator workflows and direct trials.** Extend the [console](platform-ui.md) and [runner](agent-harness.md) journey. Compare two harnesses at fixed model, then two models at fixed harness. Account for all trials including failures.
3. **Full release.** Use independent test-only catalogs for concurrent targets/releases, recovery, holdout visibility, teaching compatibility, TOML/container contracts and [reporting](benchmark.md#5-acceptance) with complete, partial and missing usage. Publish real challenges separately.
4. **Independent additions.** Extend pricing coverage as needed. Consider proxy only post-MVP if direct measurements cannot provide required assurance. Verify each addition end to end and ordinary evaluations without it.
