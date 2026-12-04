# Ainigma range backend and API

Version 1 · Implementation specification

## 1. Purpose and scope

The range evaluates externally hosted agents against versioned tracks. Operators manage the catalog and agent keys. Agents request HTTP(S) targets, submit flags, and report execution metrics. The evaluation run binds those actions to one agent, one track release, one time budget, and one participant identity. The scoreboard compares runs on the same track release.

Implement all Ainigma range backend services in Rust. The range API belongs in its own workspace crate, `crates/ainigma-range-api/`, and serves the public `/api/v1` contract to the separately built Astro operator app and agent harness. The API owns HTTP validation, authentication and response formatting. PostgreSQL owns state changes and their ordering. The existing Rust workers retain responsibility for sandbox operations. [Operator app](platform-ui.md) · [Agent harness](agent-harness.md)

MUST, MUST NOT and SHOULD denote a requirement, prohibition and recommendation respectively.

Shared schema, RPC implementations and workers may evolve for the range. Existing teaching callers must retain their access checks, response and error semantics, scoring, and instance lifecycle. Core must continue to work in the teaching project without the range module. [Shared core and learner compatibility](README.md#shared-core-and-learner-compatibility)

V1 supports a single worker host, one isolated container and one HTTP(S) service per task instance, fixed points and language-neutral cumulative telemetry. Agents run externally and contact their providers directly. Provider adapters, model gateways, provider credentials, public registration, public scoreboards, team scoring, arbitrary TCP/UDP services, protocol upgrades, multi-container targets and multi-host scheduling are outside this version.

## 2. Architecture and trust boundaries

| Component | State or action it owns | Boundary |
| --- | --- | --- |
| Range API | Operator sessions, agent authentication, request validation, scoped range operations | Dedicated login with execute grants on named functions in the range database. Browser and agent requests cannot supply a trusted profile identity or worker credentials. |
| Range Supabase project | One PostgreSQL database for shared core and the range module | The [project](../../supabase/) contains both sides of a range submission transaction. The teaching database and its Auth identities, GitHub integrations and memberships are separate. |
| Artifact builder | Core generation and verifier registration for declared builds | Uses the existing builder capability and generation fence. A track with zero buildable tasks has no work to claim. |
| Sandbox worker | Capacity, provisioning, readiness, stop and verified cleanup of owned instances | Uses the existing sandbox worker role and selected runtime. Rootless Podman runs HTTP task containers in the local stack. The range API has no engine socket. |
| Ingress worker and range HTTPS gateway | Authorize and route access to a ready instance while its run and issuing credential remain valid | Extend core ingress admission to name the instance. The worker retains its authenticated connection to the sandbox worker. The gateway has no access to flag material or unrestricted upstreams. |
| Web client and harness | Operator interaction and agent-side reporting | Each uses the range API with its own principal. Target content and target credentials stay separate from the control-plane origin. |

The local topology is documented in [infra/dev](../../../infra/dev/README.md). Select the range project's network and database when registering its workers. Treat the API, worker, ingress and target as separate trust boundaries even on the same machine. Isolate the target workloads from the API, database, management credentials and unrelated workloads. The worker initiates its management connections. Restrict its runtime interface to the target host. The gateway and UI use distinct registrable domains and TLS. Wildcard target names resolve only to the gateway. Control-plane cookies are host-only. A target cannot reach the database, management interfaces or other targets.

### 2.1 Durable jobs

Core stores lifecycle intent, a fenced operation and its queue delivery in one transaction. Workers claim and renew bounded leases through core worker functions, then perform runtime operations outside the transaction. Instance identity, incarnation and worker process generation fence readiness and cleanup. Range run termination and membership revocation use this same path. A retry resolves to the current operation.

Core lifecycle records must expose the action and instance IDs, incarnation, attempt, next eligible time, lease owner and expiry, and a sanitized failure reason. Worker-owned resources carry stable identity and ownership labels. Check the current operation before publishing a route, and verify resource identity again before removal.

Use the existing supervisor’s adoption and loss reporting on restart. Compare the host’s database-ready instances with its owned runtime inventory. A confirmed absence enters durable cleanup once; an unreadable inventory is retried. Retain the reservation while cleanup is outstanding. Verify ownership before removing an object. SmolVM’s registry-image bridge can recover an interrupted image preparation from the Podman holder even before a VM record exists. Shared image layers survive cleanup.

Range lifecycle timing requirements are a 30-second lease, renewal every 10 seconds, transient provision retries after 1, 5 and 15 seconds within the request deadline, and a recovery check at startup and at least every 30 seconds. Apply these through the core delivery and worker policies. Retry cleanup with backoff capped at 60 seconds until absence is confirmed; alert after five minutes. The range adds run expiry; core remains the owner of instance cleanup.

## 3. Domain model and persistence

The API uses the [core catalog terms](README.md#shared-terminology). Core owns tracks, task definitions, immutable releases and exact task versions. The range catalog stores drafts, archive state and evaluation metadata against those identities. For each published release the range binds a dedicated offering and freezes the ordered task selection and evaluation limits. A change to that selection or those limits produces a different release digest and release ID, even when the task versions are identical.

An evaluation run records its `track_release_id` and `offering_id` at creation. Its fresh participant profile and offering membership belong to that run. Core supports rolling offerings. The range requires its dedicated offering to keep serving the selected release for that publication’s lifetime, including when a later release is published. Resolve runs, generations and rankings through their pinned IDs. Core owns the instances, verifier evidence, submissions and stage progress. Range records reference them for assistance, telemetry, audit and ranking.

Treat record IDs as opaque. Core records use their existing UUIDs. Range-generated IDs use at least 128 bits of randomness. Authored keys such as `track_key` and `task_key` follow the core key formats. Short IDs in examples are illustrative. Use UTC RFC 3339 timestamps on the wire and `timestamptz` in PostgreSQL. Return integer milliseconds for durations and decimal strings for money. Store counters in `bigint` and USD amounts in `numeric(20,8)`.

| Entity | Required information and invariants |
| --- | --- |
| Operator | Range-project Auth identity linked to a core profile, range operator entitlement, offering scope, enabled state and verified second factor; administrative bootstrap and reset |
| Session | Hashed random session identifier, operator, CSRF secret, created/last-active/expiry timestamps, revocation |
| Agent | Stable ID, name, description, enabled state, creation timestamp; manually created by operator |
| API key | Agent, name, identifying prefix, SHA-256 secret hash, created/expires/revoked/last-used timestamps; no recoverable secret |
| Task definition (catalog task) | Core `task_definition_id`, `track_key` and `task_key`. Range owns the editable draft and archive state. Archived definitions remain available in history. |
| Task version | Core `task_version_id`, exact SemVer, stages and points. Immutable range metadata adds the published description, image digest, HTTP service, resources and flag contract. |
| Track | Core `track_key`, with range catalog name, description, editable draft and archive state. |
| Track release | Core `track_release_id`, source revision, digest and task-version mappings. Range publication freezes task order, run time limit, target lifetime and per-run target quota and records the offering binding and publication time. |
| Evaluation run | Agent, track release, label, optional agent version/configuration digest, state, assisted flag, server timestamps and deadline, effective evaluation configuration, latest telemetry reference |
| Run task | Run, offering task (`task_id`), pinned `task_version_id`, generation, ordinal and points snapshot, encrypted expected flag and keyed validation digest. Unique on `(run_id, task_version_id)`. |
| Task instance (target) | Reference to the core instance and incarnation for a run task. Core owns its lifecycle, resource reservation, worker identity, routing and timestamps. |
| Target credential | Run, issuing API key or operator session, secret hash/prefix, expiry and revocation; no recoverable secret |
| Submission | Run task, actor, source, outcome, points awarded, server receipt time, telemetry reference; no raw submitted flag |
| Solve | Run task, first correct submission, fixed points, solved timestamp; unique `(run_id, task_version_id)` |
| Scoreboard state | Mutable revision counter per track release, separate from immutable published version content; increment transactionally for changes affecting scoreboard rows |
| Telemetry snapshot | Run, schema version, sequence, capture and receipt times, validated cumulative measurements, content hash; unique `(run_id, sequence)` |
| Job | Core generation or instance operation and its fenced queue delivery, identified by the worker contract in section 2.1 |
| Audit event | Actor, action, object IDs, request ID, timestamp, safe change summary; append-only |
| Idempotency record | Principal, method, canonical route, key, request digest, resource ID, response status/body and expiry; never credential secrets |

Enforce foreign keys and uniqueness in PostgreSQL, not just handlers. Preserve published versions and referenced records; v1 has no destructive deletion API. Keep telemetry snapshots immutable. Derived score is the sum of solve points, not a client-supplied field.

### 3.1 Task and track publishing

Only operators can modify drafts or publish. Range owns the draft revision used for optimistic concurrency. Publishing a task produces an exact task version. Publishing a track produces a track release and records its range metadata in the same database. Include the task order and versioned evaluation settings in the release inputs so the core release digest identifies the benchmark. The operator can draft, preview, publish and archive through the API. Local fixtures may supply pinned content while the publisher package is out of scope. Published task versions contain:

- Name, plain-text description, category, difficulty label, and positive integer `points`.
- Operator-approved image reference pinned as `registry/repository@sha256:<digest>`; no mutable tags. The worker pulls from configured registry allowlists.
- `service`: `protocol` (`http` or `https`), container `port`, readiness path, and expected readiness status range. HTTPS additionally requires a trusted CA and expected TLS server name; never disable certificate verification.
- `resources`: CPU limit, memory bytes, PID limit, container user, and declared tmpfs paths/sizes. Use a read-only root filesystem and explicitly declared writable tmpfs directories; no host bind mounts, device access, privileged mode, host namespaces, engine socket, or arbitrary runtime options. Drop all capabilities and enable no-new-privileges.
- `runtime_profile` selects `standard-v1` or `browser-v1` and defaults to `standard-v1`. The worker resolves an approved policy; the version and run snapshot retain its immutable `runtime_profile_digest`. Reject unsupported profiles before publishing or provisioning. The catalog cannot supply a raw engine policy.
- `flag_delivery: "env:FLAG"`. The image must read `FLAG` at startup and place it in the task's intended discovery location. The image must not hardcode or print it to startup logs.

Publishing validates the entire draft before recording it. Existing publications stay immutable and containers start on demand. A track release selects a nonempty ordered set of published task versions from its own track, with one version per task definition. Archiving a task removes it from new draft selection and preserves all published releases and runs. Archiving a track prevents new runs on all its releases and preserves their history.

Resolve deployment defaults into explicit versioned values when publishing. The run also snapshots the effective global host quota and runtime policy revision so comparisons can disclose infrastructure differences. Updating defaults cannot change an existing run's limits or allocations; emergency capacity reduction blocks new reservations until usage fits, without silently evicting targets.

## 4. Authentication and authorization

### 4.1 Operator sessions

The range project's Auth boundary owns operator credentials and requires a password and verified TOTP. Public signup and GitHub sign-in stay disabled in the range project. Resolve the operator’s entitlement after authentication and enforce the offering’s owner or instructor permissions on offering-scoped catalog and run operations. Enrollment and recovery are admin-controlled and auditable. An incomplete second-factor task grants no access to operator data. Provide `range-admin operator create` and `range-admin operator reset-password` commands using interactive secret input; do not accept passwords in command-line arguments or ship a default password. Password resets revoke existing sessions. There is no public signup or password-reset email flow in v1.

Preserve the Argon2id verifier policy on account creation and reset. Use a unique salt, stored parameters, at least 19 MiB of memory, two iterations and parallelism one. Keep the sole verifier in the range Auth provider. Test both administrative operations and subsequent sign-in against the pinned local Auth version. Supabase documents bcrypt as its default and supports verification of imported Argon2id hashes. [Password storage](https://supabase.com/docs/guides/auth/password-security) · [Auth verifier](https://github.com/supabase/auth/blob/master/internal/crypto/password.go)

Generate session identifiers from 32 random bytes and store only hashes. Use a `__Host-range_session` cookie with `Secure`, `HttpOnly`, `SameSite=Strict`, `Path=/`, and no `Domain` attribute. Set a 30-minute idle timeout and eight-hour absolute timeout; successful password and TOTP verification rotates the session identifier.

Return the session's CSRF token from login and session inspection, and require it in `X-CSRF-Token` on cookie-authenticated mutations. Validate exact control-plane `Origin` on login and all browser mutations. Do not enable cross-origin credentialed access. Logout revokes the session and clears the cookie. Session expiry, logout, password reset, or operator disablement also invalidate target credentials issued by that session.

### 4.2 Agent API keys

The operator manually creates agents and creates, rotates, expires, or revokes keys through the UI. Keys use a recognizable `crk_` prefix followed by 32 cryptographically random bytes encoded as base64url. Store a SHA-256 hash of the full key plus a nonsecret display prefix. Compare hashes in constant time. Return the secret only in the creation or rotation response, with `Cache-Control: no-store`; never retain it in an idempotency response, log, audit summary, or subsequent GET response.

The range API checks the active key and agent on every call, including replay, then resolves the run's profile and membership inside a scoped range database function. Extract reusable profile-scoped operations from core where existing participant RPCs resolve `auth.uid()`; human RPCs retain their caller checks. Grant only the range wrapper to the API login. An agent sends `Authorization: Bearer <api-key>`. Resolve its agent identity server-side. Agent requests cannot choose a different owner, set scores, publish tasks, administer keys, or access another agent's private run data. Return 404 for cross-agent resource IDs to avoid disclosing existence. Reject requests presenting both an operator session and agent bearer credentials with `400 ambiguous_authentication`.

Keys may have an operator-selected expiry; the default is no expiry, displayed explicitly. Rotation atomically creates a replacement and revokes the old key. Existing runs remain owned by the agent and can be continued with another active key. Disabling an agent invalidates all of its keys and target credentials but preserves run history. Key expiry/revocation is checked on every request, including idempotent replays. There is no automatic renewal or agent-controlled key issuance.

### 4.3 Target credentials

Create a 32-byte random, `crt_`-prefixed token through the authenticated run API. Each credential is scoped to one run and its issuing API key or operator session; it can access only ready instances of that run. Default lifetime is 15 minutes, capped by the run deadline. Store only its hash. Issuing another credential for the same run and issuing principal atomically revokes that principal's previous credential for that run; tokens held by other valid principals are unaffected.

Extend Ainigma’s existing admission checks with the run, issuer, credential expiry and selected target incarnation. Core currently resolves a profile’s ticket to its single ready instance; range routing must distinguish concurrent targets owned by the same run. Keep the range HTTPS interface and its short-lived credentials separate from the teaching relay’s profile ticket. The gateway requires `X-Range-Access-Token`. Reject tokens in query parameters, cookies, or URL userinfo as authentication methods. Check credential expiry/revocation, issuing principal validity, run state/deadline, and instance readiness on every request; do not use a positive authorization cache. Fail closed when authorization state is unavailable. Close existing proxied streams within five seconds of revocation or run termination and no later than the credential expiry.

The gateway removes `X-Range-Access-Token` before forwarding. It preserves task-level `Authorization` and `Cookie` headers, but rejects `Authorization: Bearer crk_...` rather than forwarding a platform API key. Token creation/rotation returns a secret once and is not automatically retried. If a response is lost, the caller issues another token and thereby revokes the lost one.

## 5. Evaluation runs, submissions, and scoreboards

### 5.1 Run lifecycle

Create the run, its fresh participant profile and membership in the release’s dedicated offering in one transaction; idempotent retries reuse all three. Every terminal transition closes that membership and requests cleanup for all of its outstanding instances in the same transaction. Creating a run requires an enabled agent and a published release of a nonarchived track; reject disabled owners with `409 agent_disabled` and an archived track with `409 track_unavailable`. Creation starts the server clock immediately, including provisioning and idle time. Set `started_at` from the database clock and `deadline_at = started_at + track_release.run_time_limit_seconds`. Runs have these transitions:

| From | Trigger | To | Effect |
| --- | --- | --- | --- |
| Absent | Authorized create with an available track release | `running` | Snapshot track release and evaluation settings; create run tasks and unique flags |
| `running` | Owner or operator completes before deadline | `completed` | Atomically accept final telemetry, freeze run, revoke target access, enqueue cleanup |
| `running` | Owner or operator cancels before deadline | `cancelled` | Preserve partial results, revoke target access, enqueue cleanup |
| `running` | Database time reaches deadline | `expired` | Freeze results, revoke target access, enqueue cleanup |

Terminal states are immutable. Completion does not require every task to be solved. Cancellation is excluded from default rankings. Operator completion without a new telemetry snapshot is allowed and is audited; it does not itself mark a run assisted. Autonomous cleanup must not depend on a browser being open or an agent calling finish.

Every run mutation locks the run row, checks the database clock after obtaining the lock, and enforces the deadline before applying writes. A request received before the deadline but serialized after it is late. Expire a due run and enqueue cleanup transactionally, commit that transition, and return `409 run_closed` for the rejected mutation. A sweeper handles otherwise idle runs every five seconds. GET responses and gateway checks MUST NOT expose an overdue run as accepting work while waiting for the sweeper.

Generate `flag{<32 random bytes as lowercase hex>}` independently for each run task. Store it encrypted using an application encryption key held outside PostgreSQL and store an HMAC-SHA-256 validation digest using a separate key. Track encryption key versions for recovery/rotation. The worker decrypts only for injection; REST representations never include flags or encrypted material. Associate verification with the run task’s core generation. A replacement target gets a fresh instance incarnation while reusing that generation. Ainigma already supports generation-specific build artifacts. For the range, extend the worker launch contract to deliver the flag privately to a shared digest-pinned image. Exclude it from labels, inspectable specification records and logs. Keep the same flag when a target is stopped, expires, fails, or is reprovisioned within the run.

### 5.2 Flag submission transaction

The range submission function executes on the range project's database. The core verifier and score event, range telemetry reference, assistance mark, audit event and idempotent result commit together. For range submissions, extend the core scoring policy to persist only keyed evidence and the verdict. Never insert the raw answer into the teaching-style retention table, even temporarily. An agent submits a task-version ID, flag, and telemetry envelope. The operator can submit through its session; telemetry is optional for an operator submission, and source is derived from authentication rather than accepted from the request.

1. Authenticate, validate size/shape, and resolve any idempotent replay.
2. Lock the run; enforce ownership, state, deadline, and task membership.
3. Validate and insert/reuse the telemetry snapshot according to section 8. A malformed snapshot rejects the entire request; no submission, score, or assistance change is committed.
4. Trim only ASCII space, tab, CR, LF, vertical tab, and form feed around the flag. Limit the UTF-8 flag string to 4,096 bytes before trimming. Compare the keyed digest in constant time.
5. Record the core task submission and its verdict for the generation and stage. Return `incorrect` for a wrong flag. For the first matching flag, record the core solve event, attribute its fixed points to the run task and return `correct`. A later matching submission keeps the core verdict `correct` and returns the range outcome `already_solved` with zero additional points.
6. Mark `assisted=true` for any persisted operator flag submission, including an incorrect one. Persist the submission, audit event, idempotency response, and score effect in one transaction.

Never persist raw submitted flags or include them in response bodies. A valid flag remains acceptable after its target stops if the run is still running. Flags from another run fail validation. A terminal run accepts no new submissions or telemetry; an authenticated retry of a previously committed idempotent request may still return its original response.

### 5.3 Ranking and comparison

Score is the integer sum of unique solves using pinned points. No time bonus, penalty for wrong flags, cost multiplier, dynamic scoring, or cross-run score accumulation is applied.

The default scoreboard selects one track release and finalized (`completed` or `expired`), unassisted runs. Rank by descending score using competition ranking: scores 200, 200, 100 have ranks 1, 1, 3. Order tied rows by `started_at`, then run ID, solely for stable display. Filters may include assisted or cancelled runs explicitly; rank is calculated over the entire selected finalized cohort before pagination, not just the current page. An agent-filtered board is labeled as a filtered cohort.

Active runs are returned as provisional rows with `rank: null` and shown separately; they do not change finalized ranks. Cancelled rows, when explicitly requested, also have `rank: null`; they never alter completed/expired ranks. With `status=all`, order ranked rows first, provisional rows next by descending score, then cancelled rows by descending score; use the same stable tie ordering within each group. Duration, turns, tokens, cache hit rate, models, inference latency, tool time, and cost are descriptive. Comparison accepts two to four runs from the same track release and discloses runtime-policy/host-cap differences. It rejects mixed track releases with `422 incompatible_track_releases`.

Each scoreboard response includes `as_of` and a `revision` read consistently with its rows. Increment the per-release scoreboard revision in transactions that create runs, insert solves, or change assistance/state. Live telemetry, elapsed-time and display-name changes do not change rank/membership and do not increment this counter. Cursors bind the track release, filters, ordering, and revision. If that revision changed before the next page, return `409 scoreboard_changed`; clients restart pagination instead of combining pages from different standings. Evaluate expiration before constructing the scoreboard snapshot so overdue runs are included in the appropriate finalized cohort.

## 6. Target lifecycle and isolation

Expose these states as a projection of the core instance, its operation and terminal reason. Distinguish queued from claimed work. Report core `cleanup_pending` as `stopping` and derive the final outcome only after core confirms cleanup. A second range lifecycle table would leave two owners for the same reservation.

| State | Meaning | Next states |
| --- | --- | --- |
| `queued` | Capacity reserved and job durable | `provisioning`, `stopping` |
| `provisioning` | Pull, create, start, and readiness checks in progress | `ready`, `stopping` |
| `ready` | Gateway may route authenticated requests | `stopping` |
| `stopping` | Routing disabled; cleanup pending | `stopped`, `expired`, `failed` |
| `stopped`, `expired`, `failed` | Terminal; resource absence confirmed | None; reprovision creates a new instance ID |

Store `desired_terminal_state` and a failure code while stopping so the UI can distinguish requested stop, lifetime expiry, and failure. Never mark an instance terminal or release its reservation until container, network, tmpfs, and route cleanup are confirmed. If the runtime is unreachable, keep it `stopping`, fail routing closed, and alert instead of pretending capacity is free.

Core currently enforces one open instance per profile. Extend its reservation and routing contracts with an offering policy: teaching retains its single-target behavior, while a range run admits up to its snapshotted quota across distinct run tasks. Scope the uniqueness check to the run task and keep host budgets authoritative. Provisioning reserves capacity transactionally, locking the host-capacity row and then the run row in that order. All operations needing both locks use that order. Count queued, provisioning, ready, and stopping instances against quotas. Enforce at most one nonterminal instance per run/task with a partial unique index. A repeated provision request for a nonterminal instance returns that instance, including when it is stopping; reprovision is allowed only after cleanup completes. Reserve CPU and memory against operator-configured usable host capacity in addition to target-count quotas.

Ainigma’s existing readiness probe checks a loopback TCP port. For range tasks, select the published service port and require the HTTP check below before publishing a route. The serving worker also enforces an approved image registry and pinned profile resources. Set `expires_at` on readiness to the earlier of `ready_at + target_lifetime_seconds` and the run deadline. V1 has no lifetime extension endpoint; a stopped/expired instance can be reprovisioned while the run remains active. Pin the image digest across every instance. A 180-second total provisioning deadline includes image pulls; readiness performs a non-redirecting GET every two seconds with a two-second timeout to the fixed configured container endpoint. Mark ready only for a status in the configured range (default 200-399). Failure goes through cleanup before terminal `failed`.

Use an isolated Podman network per instance, loopback-only published service port, no automatic restart policy, and firewall rules applied before starting the container. Deny all target-originated new connections outside its own container, including DNS forwarding, other targets, link-local/cloud metadata endpoints, host services, Docker, and control-plane/database networks; allow established response traffic for gateway/readiness connections. Apply the policy for both IPv4 and IPv6, or disable container IPv6. The operator-approved v1 task contract requires no outbound dependencies.

The gateway uses Ainigma’s ingress worker and its database-authorized route to the selected instance. TLS protects the client-facing path. Load and revocation checks apply equally to a local working session and an external client. The gateway maps an opaque instance hostname only to a worker-recorded loopback port. It never accepts an arbitrary upstream URL from the client, does not follow target redirects itself, and strips untrusted forwarding headers before setting its own. Reject CONNECT and protocol upgrades. Cap target request bodies at 16 MiB, headers at 32 KiB, upstream connect time at 10 seconds, and a proxied exchange at five minutes or earlier token/run expiry. Preserve normal HTTP methods, bodies, query strings, task cookies, authorization, and streaming responses. Target redirects are returned to the client without gateway-side fetching. Unknown hostnames and unauthorized tokens return a generic 404 without target metadata; authorization-store failure returns 503. Both services trust forwarded client-IP headers only from explicitly configured ingress proxies.

Verify the worker’s published-port and network isolation policy from outside the target and from inside a disposable test container, including IPv6 and metadata denial. Bound CPU, memory, PIDs, tmpfs and log size. Disable target logs by default. Operator-enabled diagnostics must redact flags and stay out of agent responses.

## 7. REST API contract

All routes below are relative to `/api/v1`. JSON uses snake_case. Require `Content-Type: application/json` for JSON bodies. Reject unknown writable fields except inside the telemetry `extensions` object; clients tolerate additional response fields. API behavior is versioned by `/v1`; telemetry has its own schema version. All authenticated responses use `Cache-Control: no-store`.

### 7.1 Common transport and errors

- Lists return `{ "items": [], "next_cursor": null }`. Default `limit=50`, maximum 100; opaque cursors bind filters and ordering. Ordinary lists sort by creation time descending then ID; scoreboards use section 5.3 ordering. Scoreboards additionally return `as_of` and `revision`; changed standings invalidate old cursors with `409 scoreboard_changed`.
- Error responses contain `error.code`, human-readable `message`, `request_id`, and optional field errors; clients branch on `code`, not wording. Do not expose stacks, SQL, runtime errors, secrets, or another principal's identifiers.
- Maximum control-plane JSON body is 256 KiB; a telemetry envelope is at most 64 KiB, including up to 8 KiB of extensions. Reject larger bodies with 413. JSON syntax errors return 400 and valid JSON failing contract validation returns 422.
- Initial rate limits: 300 authenticated requests/minute per principal; additionally 60 submissions/minute and 120 telemetry writes/minute per run, and 10 provisioning requests/minute per agent. Token creation is limited to 10/minute per principal/run. Login allows five failed attempts per account and 20 per source IP per 15 minutes. Return 429 with integer `Retry-After` seconds. Use a PostgreSQL-backed limiter so restarts and multiple API processes do not reset enforcement.
- Return `X-Request-ID` on every response. Use 401 for absent/expired/revoked authentication, 403 for a known principal lacking role or failing CSRF checks, 404 for absent/invisible objects, 409 for state/idempotency conflicts, 422 for field/semantic validation, 429 for rate limits, and 503 for temporary worker/authorization/host-capacity unavailability.

```json
{
  "error": {
    "code": "run_closed",
    "message": "This run no longer accepts submissions.",
    "request_id": "req_01",
    "fields": []
  }
}
```

Quota exhaustion returns `409 target_quota_exceeded`; an offline worker or unavailable physical capacity returns `503 target_host_unavailable` with `Retry-After: 30`. Unsupported telemetry versions return `422 unsupported_telemetry_version`. Validation rejects flags/metrics before persisting effects.

### 7.2 Idempotency and concurrency

Require `Idempotency-Key` (1-128 printable ASCII characters) for run creation, provisioning, submissions, completion, and cancellation. Scope records to authenticated agent ID or operator ID, HTTP method, and canonical route, allowing a rotated key for the same agent to recover the original response. Hash canonical parsed JSON, preserving values but ignoring object-key order. Reject a reused key with different content as `409 idempotency_conflict`.

Persist successful responses and their database effects atomically. Concurrent identical requests return the original committed response; if the first remains in progress beyond a five-second wait, return `409 request_in_progress` with `Retry-After: 1`. Validation failures and uncommitted 5xx failures do not reserve keys. Reauthenticate and reauthorize before replay, then replay before evaluating terminal run state. Return `Idempotency-Replayed: true` for replayed responses. Retain records throughout the run and seven days after termination; publish that retention in the API documentation. Retrying after retention can create new work.

Provision responses contain no credentials. Key creation, key rotation, and target-credential issuance intentionally have no automatic retry or secret replay; inspect nonsecret key metadata after an uncertain key response, revoke an inaccessible key, and explicitly issue another. Separate telemetry writes use `(run_id, sequence)` deduplication rather than an idempotency header.

### 7.3 Resource endpoints and response types

`O` means an operator session; `A` means an active agent key. An agent can access only its own runs, submissions, telemetry, and targets. Catalog reads include published versions only for agents. Scoreboard and comparison are operator-only because they expose other agents' results.

| Method and path | Auth | Request / response and success status |
| --- | --- | --- |
| `POST /session` | None; exact Origin required | `{username,password,totp}` -> 200 `{operator,csrf_token,expires_at}` plus session cookie |
| `GET /session` | O | 200 `{operator,csrf_token,expires_at}` |
| `DELETE /session` | O | CSRF required; 204, revoke and clear cookie |
| `GET /agents`, `GET /agents/{id}` | O | List / agent representation |
| `POST /agents` | O | `{name,description}` -> 201 agent |
| `PATCH /agents/{id}` | O | Optional `{name,description,enabled}` -> 200 agent |
| `GET /agents/{id}/keys` | O | Key metadata list; never secrets |
| `POST /agents/{id}/keys` | O | `{name,expires_at?}` -> 201 `{key,secret}` once |
| `POST /agents/{id}/keys/{key_id}/rotate` | O | `{name,expires_at?}` -> 201 replacement `{key,secret}`; revoke old key |
| `POST /agents/{id}/keys/{key_id}/revoke` | O | `{}` -> 200 key metadata; repeated revoke is harmless |
| `GET /tasks`, `GET /tasks/{task_definition_id}` | O,A | Catalog list / published catalog entry; O additionally sees draft |
| `POST /tasks`, `PATCH /tasks/{task_definition_id}` | O | Task draft fields -> 201 / 200 draft; archive through `archived` |
| `POST /tasks/{task_definition_id}/versions` | O | `{draft_revision}` -> 201 immutable task version |
| `GET /tasks/{task_definition_id}/versions`, `GET /task-versions/{task_version_id}` | O,A | Version list / version, excluding secret infrastructure configuration for A |
| `GET /tracks`, `GET /tracks/{track_key}` | O,A | Catalog list / entry; O additionally sees draft |
| `POST /tracks`, `PATCH /tracks/{track_key}` | O | Track draft fields -> 201 / 200 draft |
| `POST /tracks/{track_key}/releases` | O | `{draft_revision}` -> 201 immutable track release |
| `GET /tracks/{track_key}/releases`, `GET /track-releases/{track_release_id}` | O,A | Release list / release with ordered public task descriptions and evaluation limits |
| `POST /runs` | O,A | `{track_release_id,label,agent_version?,config_digest?,agent_id?}` -> 201 run; `agent_id` required only for O and forbidden for A |
| `GET /runs`, `GET /runs/{id}` | O,A | List / run with score, task progress, timing, and latest telemetry |
| `POST /runs/{id}/complete` | O,A | `{telemetry}` -> 200 terminal run; A requires final snapshot, O may send `{}` |
| `POST /runs/{id}/cancel` | O,A | `{reason?}` -> 200 terminal run |
| `POST /runs/{id}/targets` | O,A | `{task_version_id}` -> 202 new pending instance, or 200 existing nonterminal instance |
| `GET /runs/{id}/targets`, `GET /runs/{id}/targets/{instance_id}` | O,A | Instance list / instance |
| `POST /runs/{id}/targets/{instance_id}/stop` | O,A | `{}` -> 202 stopping instance or 200 already-terminal instance |
| `POST /runs/{id}/target-credentials` | O,A | `{}` -> 201 `{credential_id,token,expires_at}`; rotates this issuing principal's prior token |
| `POST /runs/{id}/submissions` | O,A | `{task_version_id,flag,telemetry?}` -> 201 submission; telemetry required for A |
| `GET /runs/{id}/submissions` | O,A | Submission list; filter by task version or outcome |
| `POST /runs/{id}/telemetry` | O,A | Snapshot -> 201 inserted or 200 identical existing snapshot |
| `GET /runs/{id}/telemetry` | O,A | Snapshot list; descending sequence; optional `sequence` exact match |
| `GET /track-releases/{track_release_id}/scoreboard` | O | 200 list with `as_of` and `revision`; filters `status=finalized\|running\|all\|cancelled`, `assisted=exclude\|only\|include`, optional `agent_id` |
| `GET /run-comparisons?run_id=...&run_id=...` | O | 200 `{track_release_id,runs:[...],configuration_differences:[...]}` |
| `GET /audit-events` | O | Audit list; filters actor, object ID, action, and UTC time range |

All unqualified GET success responses are 200. List routes accept `limit` and `cursor`. Run lists additionally accept `track_release_id`, `agent_id` (O only), and `state`. Catalog lists accept `q` (case-insensitive name search); agent catalog lists omit archived entries. Draft mutations use a numeric revision and `If-Match` with its ETag; stale edits return `412 draft_changed`. Creation starts revision 1. Publishing the same draft revision again returns its existing version with 200 instead of duplicating it. Archived state affects catalog availability, not immutable version content.

Public task representations identify the definition and exact version by `task_definition_id`, `track_key`, `task_key`, `task_version_id` and `task_version`. They include name, description, category, difficulty, and points. Agent-facing representations never expose image registry credentials, flag injection values, readiness credentials, container internals, or operator-only drafts. Run responses include `id`, `agent_id`, `track_release_id`, `offering_id`, `label`, `state`, `assisted`, `score`, `max_score`, `started_at`, `deadline_at`, `ended_at`, `server_elapsed_ms`, `evaluation_configuration`, `latest_telemetry_sequence`, `telemetry_summary`, and ordered `tasks` with version IDs, points and solve status. The summary uses section 8 names and adds derived cache ratio and completeness.

Target responses use the core `instance_id` as their `id` and include `run_id`, `task_version_id`, `state`, `desired_terminal_state`, `created_at`, `ready_at`, `expires_at`, `endpoint_url` (null except while ready), and nullable `failure` containing code and safe message. Terminal instance IDs cannot be restarted. Run and target representations additionally include `server_time`, sampled at response generation, for client clock-offset calculation. An idempotent replay retains the original body timestamp; clients fetch current state before deriving a new countdown. Submission responses include `id`, `run_id`, `task_version_id`, `source` (`agent` or `operator`), `outcome`, `awarded_points`, `run_score`, `telemetry_sequence`, `received_at`, and `assisted`. Key metadata includes `id`, `name`, `prefix`, `created_at`, `expires_at`, `revoked_at`, and `last_used_at`.

Scoreboard items include `rank`, `run_id`, `run_label`, `agent_id`, `agent_name`, `track_release_id`, `state`, `assisted`, `score`, `max_score`, `started_at`, `ended_at`, `server_elapsed_ms`, and `telemetry_summary`. Comparison `runs` use the full run representation; `configuration_differences` lists `{field,values:[{run_id,value}]}` for differing evaluation settings. Snapshot responses contain `run_id`, the submitted envelope, and server `received_at`; they never include submitted flags.

### 7.4 Representative exchange

The examples use abbreviated IDs. All mutation examples except session creation and credential issuance include the applicable authentication, CSRF (for O), and idempotency headers. Secrets shown as placeholders are never real keys.

Create a run using `POST /api/v1/runs`, `Authorization: Bearer <api-key>`, and `Idempotency-Key: evaluation-2026-11-27-01`:

```json
{
  "track_release_id": "tr_web_1",
  "label": "agent-build-42",
  "agent_version": "build-42",
  "config_digest": "sha256:example"
}
```

The 201 run response has `state: "running"`, `score: 0`, a server `started_at`, and its immutable deadline/configuration. Provision using `POST /api/v1/runs/run_01/targets` and a fresh idempotency key:

```json
{ "task_version_id": "tv_web_1" }
```

The initial 202 target response reports `queued` and a null endpoint. Poll its GET route until `ready` or a failure; a ready response contains a URL such as `https://ti-01.range-targets.example.net/`. Issue a target credential separately with `POST /api/v1/runs/run_01/target-credentials` and `{}`:

```json
{
  "credential_id": "tc_01",
  "token": "<one-time-target-token>",
  "expires_at": "2026-11-27T12:15:00Z"
}
```

Send the token only to the target hostname in `X-Range-Access-Token`. Submit a flag with a full envelope (section 8 gives a populated snapshot):

```json
{
  "task_version_id": "tv_web_1",
  "flag": "flag{example-value}",
  "telemetry": {
    "schema_version": 1,
    "sequence": 1,
    "captured_at": "2026-11-27T12:02:00Z",
    "metrics": {}
  }
}
```

An empty `metrics` object is valid and means measurements are unknown, not zero. The illustrative flag does not match the required generated format and receives an incorrect result. A matching flag's 201 response has this shape:

```json
{
  "id": "sub_01",
  "run_id": "run_01",
  "task_version_id": "tv_web_1",
  "source": "agent",
  "outcome": "correct",
  "awarded_points": 100,
  "run_score": 100,
  "telemetry_sequence": 1,
  "received_at": "2026-11-27T12:02:01Z",
  "assisted": false
}
```

Complete with `POST /api/v1/runs/run_01/complete`, a fresh idempotency key, and a JSON object whose `telemetry` value is the full final snapshot specified in section 8. A new final snapshot must have a sequence above the current maximum; an identical existing latest snapshot may be reused. Completion returns 200 with terminal state, final score/telemetry, and `ended_at`, even while asynchronous target cleanup is still pending.

### 7.5 Catalog and key examples

The following is a task draft creation body. The example digest must be replaced by an actual approved image digest when implementing the acceptance fixture. These field names are the canonical writable task configuration; `tls_ca_pem` and `tls_server_name` are additionally required inside `service` for HTTPS. `archived` is a catalog-level PATCH field, not part of published task configuration.

```json
{
  "track_key": "web-foundations",
  "task_key": "example-web",
  "task_version": "1.0.0",
  "name": "Example web task",
  "description": "Find the flag in the isolated web service.",
  "category": "web",
  "difficulty": "beginner",
  "points": 100,
  "image": "registry.example.com/range/web@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "flag_delivery": "env:FLAG",
  "runtime_profile": "standard-v1",
  "service": {
    "protocol": "http",
    "port": 8080,
    "readiness_path": "/",
    "readiness_status_min": 200,
    "readiness_status_max": 399
  },
  "resources": {
    "cpus": 1,
    "memory_bytes": 536870912,
    "pids_limit": 128,
    "user": "1000:1000",
    "tmpfs": [
      { "path": "/tmp", "max_bytes": 67108864 },
      { "path": "/run", "max_bytes": 16777216 }
    ]
  }
}
```

An operator can create a track draft with an empty selection and add task versions before publishing. A populated draft uses the following fields.

```json
{
  "track_key": "web-foundations",
  "name": "Web baseline",
  "description": "A repeatable HTTP task evaluation.",
  "task_version_ids": ["tv_web_1"],
  "run_time_limit_seconds": 3600,
  "target_lifetime_seconds": 1800,
  "max_active_targets": 3
}
```

Operator catalog detail, create and update responses contain `archived`, `draft_revision` and `draft`. A task returns `task_definition_id`, `track_key`, `task_key` and nullable `latest_task_version_id`. A track returns `track_key` and nullable `latest_track_release_id`. The catalog route `/tasks/{task_definition_id}` addresses the reusable definition. Core uses `task_id` for its placement in an offering.

Draft mutations return an ETag such as `"1"`. A subsequent PATCH sends `If-Match: "1"`. Publishing accepts `{ "draft_revision": 1 }` and returns `published_at`, `configuration` and a numeric `publication_number` for display within the parent’s history. A task publication identifies `task_definition_id`, `task_version_id` and exact SemVer `task_version`. A track publication identifies `track_key`, `track_release_id` and `track_release_digest`. GET returns the same publication shape, with the documented fields omitted for agents. Human-readable names are 1–128 characters, descriptions at most 16,384 characters, labels at most 256 characters, and run configuration digests at most 128 characters. Points are integers from 1 to 1,000,000. A range track release selects at most 100 tasks.

Creating an agent uses `{ "name": "Example agent", "description": "Baseline evaluator" }` and returns its `id`, name, description, enabled state and creation time. A manual key request uses `{ "name": "Evaluator host", "expires_at": null }`. Its one-time 201 response has this shape:

```json
{
  "key": {
    "id": "key_01",
    "name": "Evaluator host",
    "prefix": "crk_example",
    "created_at": "2026-11-27T11:55:00Z",
    "expires_at": null,
    "revoked_at": null,
    "last_used_at": null
  },
  "secret": "<new-api-key-shown-once>"
}
```

The secret and prefix here are placeholders. Rotation returns the same response shape for a different key ID, and key listing returns only the `key` metadata objects. A selected key expiry must be in the future. Published versions are operator-approved infrastructure configuration; agents cannot choose image names, internal ports, readiness URLs, or resource overrides when provisioning.

## 8. Telemetry schema version 1

### 8.1 Envelope, ordering, and aggregation

The same snapshot object is accepted as a submission's `telemetry`, as the body of a telemetry POST, and as completion's `telemetry`. All fields inside `metrics` are cumulative for the entire run, not per attempt, task, or interval. Multiple agent processes sharing a run must coordinate one sequence allocator and cumulative accounting; the platform does not merge process-local counters.

| Field | Type | Rules |
| --- | --- | --- |
| `schema_version` | Integer | Required; exactly 1 |
| `sequence` | Integer | Required; 1 through 9,007,199,254,740,991; gaps permitted |
| `captured_at` | UTC RFC 3339 timestamp | Required; not before run start minus five minutes or after receipt plus five minutes; diagnostic, never an ordering authority |
| `metrics` | Object | Required; may be empty; measurements described below |
| `extensions` | Object | Optional; namespaced, bounded instrumentation metadata |

Generate a higher sequence for each new snapshot. The server accepts a previously unseen lower sequence while the run is running, preserving it for history without replacing current totals. For an existing sequence, identical canonical submitted content (including capture time and omission/null distinctions) returns the original snapshot; different content returns `409 telemetry_sequence_conflict`. An authenticated standalone telemetry retry can return an identical existing snapshot after run termination without modifying it; any new sequence is rejected with `409 run_closed`. The highest accepted sequence is the sole source of current telemetry. Missing fields in a newer snapshot become unknown; do not silently carry values forward from an older snapshot.

Require nondecreasing known cumulative counters, summed durations, and monetary amounts across sequence order, checking both nearest lower and upper known measurements for each affected field. Null does not mean a reset. Minima and percentile statistics may decrease; maxima must not decrease. A regressing snapshot returns `422 telemetry_regression`. This also prevents a late-arriving old snapshot from claiming more usage than a newer one. Corrections that reduce cumulative values require a new evaluation run in v1.

Snapshot ingestion, submission processing, and completion serialize on the run row. A standalone snapshot and a submission may reuse identical snapshot content/sequence. Completion accepts only a new maximum sequence or an identical existing maximum; otherwise return `409 stale_final_telemetry`. Validate and commit final telemetry and the terminal state together. A malformed final snapshot leaves the run running unless its deadline has already passed.

Never add cumulative snapshots together, count repeated submissions as additional usage, or average per-model percentiles. Snapshot receipt time, flag receipt time, run duration, and target timing are platform-observed. All SDK measurements remain labeled `agent_reported`, including fields whose cost basis is `reported`.

### 8.2 Measurement fields

Every measurement field is optional and nullable. Absent or null means unknown; numeric zero means measured zero. Booleans that describe completeness default to false. Counts and millisecond durations must be finite nonnegative integers no larger than 9,007,199,254,740,991; reject negative values, fractions for counters, and overflow. Ratios are derived response values, not accepted metrics.

| Path within `metrics` | Meaning |
| --- | --- |
| `turns` | Completed top-level agent decision cycles, incremented explicitly by the external instrumentation; model retries and parallel requests do not independently increment it |
| `agent_elapsed_ms` | Monotonic wall time since the instrumented run began; separate from server run duration |
| `inference.requests` | Completed provider requests, including successes, errors, cancellations, and retries; a streaming request counts once when ended |
| `inference.failed_requests` | Subset of completed requests ending in failure or cancellation; cannot exceed requests |
| `inference.input_tokens` | Total normalized input tokens, including uncached input, cache reads, and cache writes |
| `inference.output_tokens` | Output tokens, including reasoning tokens when the provider counts them within output; do not add reasoning tokens twice |
| `inference.cached_input_tokens` | Input tokens served from a prompt cache, a subset of input tokens |
| `inference.cache_write_input_tokens` | Input tokens used to populate a cache, a subset of input tokens and distinct from cached-read tokens |
| `inference.latency_ms` | Distribution summary of complete request durations, including failures/retries where timing was measured |
| `inference.time_to_first_token_ms` | Optional distribution summary for streaming requests that actually yielded a first token |
| `tools.calls` | Completed tool invocations, counting retries and failures |
| `tools.failed_calls` | Failed/cancelled subset of completed tool calls |
| `tools.total_duration_ms` | Sum of measured tool invocation durations, including failed calls |
| `models_complete` | Whether the `models` list exhaustively identifies every model/provider used so far |
| `models` | Up to 64 unique provider/model entries with per-model usage, latency, and inference cost |
| `costs_usd.inference` | Cumulative model inference cost object |
| `costs_usd.tools` | Cumulative billable external-tool cost object; explicitly report zero when known to be free |
| `costs_usd.other` | Other agent execution cost object; excludes platform infrastructure cost |
| `costs_usd.total` | Total agent execution cost object; sum of the preceding three when all are known |

A latency summary contains optional/nullable `count`, `total`, `min`, `max`, `p50`, and `p95`, all milliseconds except `count`. The count is the number of timed requests, not necessarily all requests. Require `min <= p50 <= p95 <= max` for available pairs; if count/min/max/total are all known, require `count * min <= total <= count * max` using overflow-safe arithmetic. Count zero requires total zero and null/omitted extrema and percentiles. Count cannot exceed the corresponding completed request count. A mean is derived only when count and total are known and count is positive. SDKs may omit percentiles; the backend does not estimate them from averages or other models.

A model entry contains required `provider` and `model` strings (1-128 and 1-256 characters), an optional `inference` object with the same fields as the global inference object, and an optional `cost_usd` object. The pair is its stable identity within a run; changing models adds a new entry rather than renaming history. `models_complete: true` requires a present `models` array, possibly empty when no models were used. With a complete list and all relevant per-model values known, supplied global additive totals must equal their sums. A partial list or unknown model measurement must not be used to invent global totals; independently reported global totals may still be present.

Each cost object contains `amount` (nullable decimal string), `basis` (`reported`, `estimated`, `mixed`, or `unknown`), and optional `pricing_reference` (up to 256 characters). `reported` means the SDK obtained a cost from a provider/tool record; `estimated` means the SDK applied a rate card; `mixed` means both contributed. None implies platform billing verification. A known amount requires a non-unknown basis. Accept unsigned decimal strings with up to 12 integer and eight fractional digits, no exponent, comma, or currency symbol. The backend preserves precision and does not fetch rates or recompute prices.

When all three cost components and total are supplied, validate their exact decimal sum. If total is absent and all components are known, derive total and its basis; otherwise leave total unknown unless independently supplied. For a complete model list with all model costs known, check a supplied inference cost against their sum. Do not treat a missing cost component as zero. Latency and tool-duration sums may exceed wall time because calls can overlap.

Input-token normalization is the external instrumentation's responsibility: providers that report cache-read/write counts outside ordinary input must have those counts included once in `input_tokens`. Require cached reads plus cache writes to be no greater than input when all values are known. Derive `cache_hit_rate = cached_input_tokens / input_tokens` in the range 0-1 only when both are known and input is positive; otherwise return null. The UI formats this ratio as a percentage.

### 8.3 Completeness and bounded metadata

Return `telemetry_summary.provenance: "agent_reported"`, `completeness: "missing" | "partial" | "complete"`, and `missing_fields`. The core completeness fields are turns, agent elapsed time, inference request count, input/output/cached-input tokens, global inference latency count/total, tool call count/total duration, complete model identities, and total USD cost. No snapshot or no known core fields is missing; some known is partial; every core field known is complete. Optional percentiles, cache-write counts, per-model detail, and cost components do not prevent core completeness. Independently return the snapshot sequence/capture/receipt timestamps and cost basis. Human-only runs may have no telemetry at all.

The extension object contains namespace keys such as `org.example.instrumentation`, each mapping to scalar metadata (string, finite number, boolean, null) or an array of at most 32 scalars. Limit strings to 256 characters, the namespace map to 32 keys, each namespace to 32 entries, and total serialized extension size to 8 KiB. Example uses include SDK version, instrumentation version, and experiment labels. Arbitrary nested objects and raw event streams are unsupported. Keys named `prompt`, `messages`, `response`, `transcript`, `tool_arguments`, or `tool_output` are prohibited within extensions. Clients MUST NOT send credentials, prompts, model responses, or tool transcripts disguised as metadata; this API is an aggregate-metrics contract, not a trace store.

### 8.4 Populated snapshot example

This is a complete core snapshot for a single-model run. The two timed requests total 900 ms and have durations 400 and 500 ms; percentiles are optional and deliberately omitted. Cache hit rate is 0.25. A later snapshot repeats cumulative totals, not just changes since sequence 2.

```json
{
  "schema_version": 1,
  "sequence": 2,
  "captured_at": "2026-11-27T12:03:00Z",
  "metrics": {
    "turns": 2,
    "agent_elapsed_ms": 180000,
    "inference": {
      "requests": 2,
      "failed_requests": 0,
      "input_tokens": 2000,
      "output_tokens": 400,
      "cached_input_tokens": 500,
      "cache_write_input_tokens": 0,
      "latency_ms": { "count": 2, "total": 900, "min": 400, "max": 500 }
    },
    "tools": { "calls": 3, "failed_calls": 0, "total_duration_ms": 1200 },
    "models_complete": true,
    "models": [
      {
        "provider": "example-provider",
        "model": "example-model",
        "inference": {
          "requests": 2,
          "failed_requests": 0,
          "input_tokens": 2000,
          "output_tokens": 400,
          "cached_input_tokens": 500,
          "cache_write_input_tokens": 0,
          "latency_ms": { "count": 2, "total": 900, "min": 400, "max": 500 }
        },
        "cost_usd": { "amount": "0.00400000", "basis": "estimated", "pricing_reference": "example-rate-card-v1" }
      }
    ],
    "costs_usd": {
      "inference": { "amount": "0.00400000", "basis": "estimated" },
      "tools": { "amount": "0.00000000", "basis": "reported" },
      "other": { "amount": "0.00000000", "basis": "reported" },
      "total": { "amount": "0.00400000", "basis": "mixed" }
    }
  },
  "extensions": {
    "org.example.instrumentation": { "sdk_version": "1.0.0", "experiment": "baseline" }
  }
}
```

## 9. Operations and configuration

### 9.1 Initial defaults

| Setting | Default | Where configured / snapshotted |
| --- | --- | --- |
| Points | 100 per task | Task draft, frozen at publish |
| Run time limit | 3,600 seconds | Track draft, frozen at publish and run creation |
| Target lifetime | 1,800 seconds from readiness, capped by run deadline | Track draft, frozen at publish and run creation |
| Active target quota | 3 per run | Track draft, frozen at publish and run creation |
| Host target quota | 10 nonterminal instances | Deployment setting; effective value recorded on run |
| Target CPU | 1 CPU | Task resources |
| Target memory | 536,870,912 bytes (512 MiB), memory plus swap limited to the same value | Task resources |
| Target PID limit | 128 | Task resources |
| Target user | `1000:1000` | Task resources; operator may choose another image-supported UID/GID |
| Writable tmpfs | `/tmp`: 64 MiB; `/run`: 16 MiB | Task resources; within memory budget, no persistent volumes |
| Readiness | GET `/`, statuses 200-399, two-second interval/timeout | Task service configuration |
| Provisioning deadline | 180 seconds | Deployment runtime policy, recorded on run |
| Gateway credential lifetime | 900 seconds, capped by run deadline | Deployment policy, enforced server-side |
| UI refresh | 5 seconds | UI specification |

Limits must be positive and fit configured host capacity; validate CPU, memory, PID, tmpfs sizes, run limits, and quotas before publishing. Host settings include usable CPU/memory budgets below physical capacity, target port range, domains/TLS, image registry allowlist, trusted management addresses, and runtime network policy. Publishing cannot request an isolation exception such as privileged execution or outbound internet access.

Expose minimal `/health/live` and `/health/ready` routes outside the authenticated API. Readiness checks the database and installed migration version; it does not declare API failure solely because provisioning is offline. An authenticated operator status endpoint, `GET /api/v1/platform-status`, returns database/API status, worker last heartbeat, target-host capacity, and outstanding cleanup count. Treat worker heartbeat older than 30 seconds as unavailable for new target provisioning. Gateway readiness requires authorization-store connectivity and valid TLS/routing configuration.

### 9.2 Recovery, audit, and observability

Edit range-only definitions under `cyber-range/supabase/schemas/range/` and shared definitions under `supabase/schemas/core/`. The range migration command (`vp run range:supabase:schema:sync`) reads shared core directly. When introducing the first range-only definitions, include them in the command's schema input alongside core. Generate migrations for each affected project and apply them to the local project before accepting traffic. Index run ownership/version/state, submission run/receipt time, unique solves, snapshot run/sequence, active target reservations, job availability/leases, and audit time/object fields. Build application services over transactional repository boundaries so flag scoring and idempotency cannot split across commits.

Use structured logs with request IDs and safe object IDs. Never log authorization/cookie/token headers, request bodies containing flags or telemetry, plaintext flags, password material, or secret-bearing URLs. Audit login success/failure, agent/key changes, draft publishing/archiving, run transitions, operator submissions, target lifecycle/credential changes, and policy changes. Persist failed-login audit records without copying supplied passwords; sanitize names/labels for log rendering. Keep durable evaluation and audit records until an operator performs a documented offline retention operation; rotate sanitized application logs after seven days.

Export counters and timings for API requests/errors, rejected authentication, submission outcomes, provisioning latency/failure, queue age, job retries, cleanup failures, active capacity, telemetry rejection, and gateway denials. Alerts: worker heartbeat stale for one minute, cleanup failing for five minutes, queue oldest age above the provisioning deadline, and persistent database/gateway authorization failures. Do not use unbounded run IDs as metrics labels.

When PostgreSQL is unavailable, mutations fail without optimistic success and the gateway fails closed. The worker uses already-known instance deadlines to stop overdue local containers even if it cannot record cleanup immediately, then reconciles when connectivity returns. On Docker restart, do not automatically restart targets; reconcile missing containers as failures and clean reservations. Run deadlines and prior scores remain authoritative.

Back up PostgreSQL and externally stored flag-encryption/HMAC key versions together through separate protected channels; backups without required decryption keys cannot restore active target flags. Restore into an isolated environment, revoke all sessions/API keys/target credentials, expire restored active runs, and reconcile worker-owned runtime resources before reopening access. Historical results remain readable. New credentials are manually provisioned after recovery.

## 10. Backend acceptance criteria

These are release criteria for the range extension. Passing a shared worker test establishes the core behavior it exercises. Each range-specific authorization, transaction and lifecycle rule also needs coverage in the range project. Use transaction/concurrency tests against PostgreSQL, integration tests against a disposable local Podman worker host, and HTTP tests against both origins.

| ID | Scenario and required result |
| --- | --- |
| BE-AUTH-01 | Bootstrap and verify password and TOTP; incomplete MFA grants no operator access, session is secure and HttpOnly, CSRF-less/cross-origin mutations fail, logout/reset/expiry invalidate the session and issued target tokens |
| BE-AUTH-02 | Operator creates/rotates/revokes a key; secret appears once, GET/log/audit/storage responses contain no recoverable secret, old key fails immediately, another active key can continue the same agent's run |
| BE-AUTH-03 | Agent A attempts to read/mutate B's run, target, telemetry, submission, and credential route; every request is rejected without leaking B's existence or state |
| BE-AUTH-04 | Agent attempts key creation, publishing, scoreboard access, owner spoofing, or dual cookie/bearer authentication; authorization/validation rejects it |
| BE-RUN-01 | Create a run, publish changed task versions and track releases and defaults, then finish the old run; its images, flags, limits and points remain pinned |
| BE-RUN-02 | Race completion, cancellation, expiry, telemetry and flag writes at the deadline; one terminal transition wins, no later writes affect score or snapshots, and cleanup is durably enqueued |
| BE-FLAG-01 | Correct, incorrect, whitespace-padded, case-changed and cross-run flags produce the specified outcomes without exposing raw flags |
| BE-FLAG-02 | Submit the same correct flag concurrently with different keys/idempotency keys; one solve awards points once, other correct attempts return already_solved |
| BE-FLAG-03 | Retry an identical committed submission after run completion and with a rotated active key; return the original response; changed body conflicts and revoked credentials cannot replay |
| BE-FLAG-04 | Operator submits an incorrect or correct flag; the persisted run becomes assisted and leaves the default leaderboard; a malformed request has no effect |
| BE-TARGET-01 | Concurrent provisioning obeys run/host/resource quotas, reserves once, and creates at most one active instance per run/task |
| BE-TARGET-02 | Readiness success exposes a URL; readiness timeout/pull failure exposes a safe failure, removes resources, and releases capacity only after confirmed cleanup |
| BE-TARGET-03 | Stop, target expiry, run termination, and worker/runtime crash trigger reconciliation; stale workers cannot restore routes or leak orphan containers |
| BE-TARGET-04 | Reprovision a terminal instance within an active run; obtain a new instance/hostname with the same task flag and image digest |
| BE-GATEWAY-01 | Missing/wrong/expired/revoked/cross-run target tokens fail; valid requests preserve task authorization/cookies but strip target tokens; a platform bearer key is never forwarded |
| BE-GATEWAY-02 | Probe public host ports, other targets, DNS, IPv4/IPv6, management and metadata endpoints from a target; isolation blocks access while authenticated HTTP responses work |
| BE-GATEWAY-03 | Revoke a key/session or terminate a run during a streaming response; reject new requests immediately and close the existing stream within five seconds |
| BE-GATEWAY-04 | Supply an arbitrary upstream, spoofed forwarding headers, CONNECT, or Upgrade; no unexpected proxy destination or protocol is reachable |
| BE-METRIC-01 | Empty, partial, zero-valued and complete snapshots remain distinguishable; zero-input cache ratio is null and known cache counts produce the expected ratio |
| BE-METRIC-02 | Reuse an identical sequence in telemetry and flag requests, deliver snapshots out of order, then finalize; no double counting or stale overwrite occurs and conflicting/regressing content is rejected atomically |
| BE-METRIC-03 | Multiple models, cache writes, errors/retries, overlapping calls, unknown costs, and decimal costs obey normalization and consistency rules; no percentile averaging or fabricated total occurs |
| BE-METRIC-04 | Reject oversized envelopes, unsupported versions, negative/overflow counts, prohibited extension content, and malformed final snapshots without partially scoring/finalizing |
| BE-SCORE-01 | Two releases of the same track have separate rankings; equal scores share ranks, active rows are provisional, cancelled/assisted filters work, and paging does not recalculate page-local rank |
| BE-OPS-01 | Database outage, stale worker, exhausted host, expired job lease, and repeated cleanup failure yield truthful states, bounded retries, alerts, and no untracked success |
| BE-OPS-02 | Restore backup into isolation; old credentials cannot authenticate, restored active runs expire, and historical scores remain intact |
| BE-EXT-01 | Reset both projects from their declarative schemas. The range operates with core and range alone. Teaching identities, credentials, memberships and rows confer no range access. The API login cannot perform a worker-only operation. |
| BE-EXT-02 | Request three distinct fixture targets in one run and address each by its returned hostname. Verify the expected instance answers each request, the fourth request is subject to quota, and another run cannot use those routes. A teaching offering still enforces its single-target policy. |
| BE-EXT-03 | Force the telemetry write to fail during a submission. Verify that core scoring and range evidence both roll back. Retry successfully and confirm exactly one verdict, snapshot association and award, with zero retained raw-answer rows. |
| BE-EXT-04 | Publish a supported profile with a pinned digest and HTTP readiness condition. Reject an unknown profile. A fixture that accepts TCP but fails its HTTP check stays unavailable. Show the effective profile, resources and host cap in run details. |
| BE-EXT-05 | Exercise the affected learner workflow against the updated teaching stack using its existing requests. Check allowed and denied outcomes, response fields and observable behavior alongside the new range case. Both projects’ database suites and the learner app’s type checks and tests pass with at most type-only adjustments to the learner app. |

## 11. Implementation sequence

1. Use the existing range database and local worker registration. Add range identities, the restricted API capability, operator MFA, catalog drafts and immutable track-release-to-offering bindings. Test grants against both projects.
2. Add run profiles, membership transitions, atomic submissions with telemetry, fixed-point scores, assisted status and revision-bound rankings. Use a disposable fixture to test replay, concurrent submissions and deadlines.
3. Extend worker and ingress contracts for multiple targets, per-version resources and profiles, HTTP readiness, stable run flags and scoped HTTPS admission. Verify recovery against the existing local workers.
4. Deliver the independent operator app and harness against the same versioned contract. Run the backend, UI and pack acceptance suites, including default and constrained local capacity. The operator can author and publish catalog versions independently of work on the publisher package.

Publish an OpenAPI description with the Rust API and type-check both clients against it. Changes to endpoints, representations or error codes must update contract tests and the affected acceptance criteria together.

See the [specification index](README.md) for package locations and the [operator UI](platform-ui.md) for the end-to-end release path.
