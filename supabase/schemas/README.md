# Supabase schemas

These files are the declarative source of truth for the application databases. They are grouped
into schema modules, one directory each:

- `core/` — execution shared by every deployment: identity, tracks, tasks, offerings,
  memberships, generations, scoring, instances, ingress and worker delivery.
- `teaching/` — Ainigma's teaching layer: offering access settings, GitHub groups, access requests and rosters, repository
  provisioning, announcements, webhooks, participant activity and the learning workspace.

Ainigma's Supabase project loads `core` and `teaching`. The cyber range's separate project
loads `core` and [range](../../cyber-range/supabase/schemas/range/). Its sync command stages the
two modules under `cyber-range/supabase/.temp/declarative` for the CLI.
Edit shared SQL here and generate a migration for each project. Teaching and range may depend on core.
Core stays independent of both. The range suite exercises it in a database without teaching.
pg-delta orders statements itself; the numeric prefixes only group related files.

Core (`core/`):

- `00_identity_foundation.sql` — profiles, Auth-account links, and verified external identifiers.
- `01_offering_workflow_types.sql` — stable workflow enums and shared domains.
- `02_worker_queues.sql` — private PGMQ transport helpers; domain RPCs own authorization and outcomes.
- `03_tracks.sql` — the registry of reusable tracks that releases, tasks and offerings belong to.
- `05_track_releases.sql` — immutable compiler-built track releases.
- `05_task_contracts.sql` — the reusable publication grammar and stage invariants for JSON task contracts.
- `06_task_catalog.sql` — immutable task definitions, exact versions, stages, release mappings, and worker support registration.
- `10_offerings.sql` — operational offerings and their lifecycle fields.
- `11_categories.sql` — offering-specific categories, deadlines, participant extensions, and deadline audit events.
- `12_tasks.sql` — stable offering task identities and current published contract pointers.
- `20_offering_memberships.sql` — offering memberships, immutable audit events, and membership operations.
- `23_task_generation_state.sql` — participant-task serialization, durable generations, and bookmark state.
- `24_task_operations.sql` — fenced generation operations, worker compatibility matching, artifact provenance, and PGMQ enqueueing.
- `24_offering_operations.sql` — compiler-controlled release and offering lifecycle operations.
- `28_task_abuse_limits.sql` — small rolling request windows for generation requests and non-correct submissions.
- `28_task_staff_api.sql` — audited offering-scoped task deadline extensions.
- `29_task_participant_api.sql` — participant generation summaries, generation requests, and bookmark updates.
- `31_task_scoring.sql` — Vault-backed verifier references, immutable submissions, scoring evidence, and progress projections.
- `32_task_scoring_api.sql` — answer submission plus participant-owned evidence and progress RPCs.
- `33_task_staff_api.sql` — offering-scoped staff scoring, feedback, and submission review RPCs.
- `34_task_retention.sql` — bounded raw-answer retention purge with durable evidence preservation.
- `35_task_artifact_builder.sql` — session-bound artifact-builder leases, generated verifiers, provenance completion, and failure fencing.
- `31_managed_history.sql` — managed participant lifecycle history.
- `31_timed_participants.sql` — managed enrollment and closure.
- `35_managed_generation.sql` — managed task generation and instance inputs.
- `36_task_instance_orchestration.sql` — instance capacity reservations, instance incarnations, and fenced one-time readiness RPCs.
- `37_task_instance_lifecycle.sql` — participant stop/restart intent, delayed expiry cleanup events, and fenced cleanup confirmation.
- `38_ingress.sql` — durable ingress authorization, policy, routing, and session state.
- `39_task_worker_delivery.sql` — capability-filtered PGMQ delivery that claims one artifact, provision, or cleanup event at a time.
- `40_task_generation_outputs.sql` — immutable participant-visible output metadata for ready generations.
- `40_task_storage.sql` — private Storage upload and participant-download authorization.
- `42_task_publication.sql` — one publisher call for a complete task contract and one offering, fenced by the expected release.
- `42_task_workspace_api.sql` — one participant-safe lifecycle for generated downloads and optional remote instances.

Teaching (`teaching/`):

- `01_teaching_types.sql` — types for offering access settings, access requests, rosters, external groups and repository templates.
- `04_track_external_groups.sql` — trusted external provider group per track, and `configure_github_track`, which registers the core track first.
- `11_offering_access_settings.sql` — enrollment mode and membership verification per offering, created with each offering, and `provision_teaching_offering`, the publisher's way to create a course offering.
- `21_offering_access_requests.sql` — participant access requests and trusted roster allowlists; it rejects open requests when staff deactivate a membership.
- `22_external_offering_access.sql` — provider invitations, membership reconciliation, and access activation.
- `23_offering_repository_provisioning.sql` — durable, explicitly requested repository jobs.
- `24_offering_announcements.sql` — append-only, offering-scoped operational announcements.
- `25_offering_member_api.sql` — published-offering discovery plus authenticated offering, roster, access, and repository self-service RPCs.
- `26_offering_staff_api.sql` — authenticated access-request administration RPCs.
- `27_external_platform_webhooks.sql` — durable, deduplicated provider webhook inbox.
- `30_cron_jobs.sql` — pg_cron and the scheduled terminal-webhook retention.
- `41_participant_activity.sql` — durable task and repository readiness history, clear cursor, bounded RPCs, and private Broadcast signals.
- `43_learning_workspace_api.sql` — bounded authenticated enrollment, progress, and announcement projection for the web app.

Each module also has:

- `98_permission_defaults.sql` — generated deny-by-default baseline for that module's objects:
  forced RLS and a function-owner policy on every table, no PUBLIC or API-role access to any
  table, view or function, and function ownership. Regenerate with `vp run supabase:permissions`
  after adding or renaming a table, view or function; `vp run supabase:test` fails while it is
  stale. Mark a function that must stay owned by `postgres` with
  `-- @owner postgres: <reason>` directly above it.
- `99_application_permissions.sql` — the reviewed explicit grants and the policies for roles other
  than the function owner, on that module's objects.

`roles.sql` and the first schema file enable `plpgsql.extra_errors = 'all'`. This makes ambiguous
names, mismatched strict tasks, and similar compiler-detectable PL/pgSQL hazards fail both
migration sessions and declarative schema loading.

Pure query and update functions use `LANGUAGE SQL` with parsed `BEGIN ATOMIC` bodies. PL/pgSQL is
reserved for triggers, ordered validation, row locking, domain errors, audit sequencing, bounded
retries, and per-row exception isolation. The nullable authorization predicates also remain
PL/pgSQL because their early returns must avoid resolving an authenticated profile. Expressing that
branch with `CASE` in `BEGIN ATOMIC` currently triggers a known
[Supabase CLI migration-parser limitation](https://github.com/supabase/cli/issues/3474).

Offering identity has four deliberately separate forms:

- `offerings.id` is the internal UUID used by foreign keys.
- `offerings.offering_key` identifies one term, cohort, or other operational space. It is stored
  without the track prefix; the web URL segment and `offerings.route_key` join `track_key` and
  `offering_key` with a hyphen.
- `offerings.track_key` identifies the reusable Git/MDX track rendered for that offering.
- `offerings.track_release_id` identifies the latest compiler output reached by that
  rolling offering. It is `NULL` only while a newly registered offering awaits its first real
  release.

Multiple offerings may share one `track_key`; their memberships and operational state
remain separate. The Ainigma compiler registers immutable definition releases and advances every
non-archived rolling offering, including the first transition from `NULL`. Managed offerings stay
pinned to their first release. Archived offerings retain their
final release. Edit these schema files first, then follow the declarative migration workflow in the
parent `README.md`.

## Task publication and scoring continuity

The preferred publisher entry point is
`private.publish_task_release(offering_route_key, release_id, tasks, expected_release_id)`.
It registers versions/stages and shared verifiers, seals the complete release mapping,
advances that one non-archived offering, and publishes its tasks in one transaction.
The release artifact must already be registered through the maintenance API. Pass the
offering's previously observed release ID to fence competing updates and delayed retries.
The return value counts newly created offering tasks; an identical retry returns zero.

`tasks` is a nonempty JSON array. Each item requires `task_key`,
`task_version`, `backend`, `category_key`, exact `points` as
`{"numerator": n, "denominator": d}`, and the complete `stages` array.
Optional fields are `required_capabilities`, `required_labels`, `content_digest`, and
`submission_deadline`. The point fraction must be nonnegative, reduced, and use bounded
integer components. Each stage requires `stage_key`, `stage_type`, `weight`
(nonnegative integer), and `is_required` (boolean). A positive task total requires
at least one positive weight. `scoring_mode` is optional and defaults
to `automatic`. Automatic answer parts require `normalizer`, `verifier_kind`, and
`max_answer_bytes` (1–65536). Shared verifiers require `shared_answer` and `pepper_id`;
generated verifiers must not include them. A `manual` part must be a `generated_answer`,
requires `max_answer_bytes`, and must omit all verifier and normalizer fields. Bookmarks
have zero weight, use automatic mode, and have no verifier fields. Shared-answer parts also
have zero weight but retain their automatic verifier contract. Unknown fields,
duplicate keys, wrong JSON types, and incomplete contracts fail closed. Do not log
payloads containing answers.

Automatic generated `generated_answer` parts may set `allow_generated_answer_reuse: true`
when a bounded indicator pool can repeat across generations. The default is `false`,
which preserves the historical answer-reuse check for flags. This policy is part of
the immutable stage identity; changing it requires a new stage key.

The existing lower-level registration/publication operations remain compatible for
compiler workflows. Register all stages before sealing a version, and publish a
complete release mapping in one call. Edits use new immutable versions/releases—not
manual database edits. Existing offering tasks omitted from a later release
remain available with their last published contract.
Publication initializes new group deadlines but preserves existing staff-managed deadlines.

Completion and bookmark identity is `(task_id, stage_key)` across versions;
`stage_id` identifies the immutable version-specific contract in historical evidence.
Task points, stage weights, and required status may change in a new version. A
stage's maximum is `task points × stage weight / total weight`. Current
participant/staff totals apply stored exact credit ratios to the current version's point and
weight contract; submissions and scoring events retain their original exact point snapshot.
Changing a key's stage type, scoring mode, normalizer, or verifier kind requires a new
key. Adding an unfinished required answer part unlocks generation without clearing earlier
completion.

`task_stage_scores` is the private shared projection for participant task/offering
progress and required-answer completion. Staff score pages remain evidence-oriented
queries rather than scanning every participant's full scoring projection. All current
automatic scores use current published weights, never the historical award amount. Manual
reviews persist exact credit, so release advancement and rollback reweight them by the same
rule as automatic work. Point and credit values are reduced rational numerator/denominator
pairs; public RPCs expose their components as decimal strings to avoid JavaScript precision
loss. The byte-limit domain,
typed stage input, stage contract predicate, and progress-status enum centralize
publication and progress validation.

Manual answers are stored as immutable `submitted_for_review` submissions and do not
complete progress until an active owner or staff member reviews them. A review may also
override an automatically graded submission, including exact fractional points and whether the stage
is complete. Reviews are append-only; the newest review replaces only the mutable progress
projection. Review writes are restricted to the caller's own non-archived offering, while
read APIs remain available for archived offerings. Participants can list their own submissions
and read one retained answer/review; owners and staff use the corresponding
offering-scoped APIs. Unreviewed manual answers are not purged, and each review extends the
raw-answer retention window by 90 days.

Only the current successful generation verifies new submissions. Failed/pending replacements
do not displace it. Generated answers cannot reuse any previous answer for the same participant,
task, and stage, including across pepper rotation; historical pepper secrets must
remain available to check this. Missing historical pepper material fails closed.

Every way an instance ends (participant stop or restart, membership revocation, task
completion, offering archive, expiry, loss, provisioning failure or deadline) moves it to
`cleanup_pending`, and that one transition owns the rest
(`schedule_task_instance_cleanup`). A provision still running ends with the instance
(cancelled, or failed by a path that fails it first), and the instance's one durable cleanup
becomes due now. Nothing cancels or replaces that cleanup: a stop or restart joins it, so a
worker holding it always finishes it, and a stop during a restart cancels the successor and
turns the cleanup into a plain stop. The worker holding an ended provision gets
`instance_provision_superseded` from renew, complete or fail, which is not a lost lease: it
drops the provision and the cleanup removes the sandbox.

Membership revocation cancels pending work and immediately releases the instance's one durable
cleanup event. A ready instance gets exactly one delayed PGMQ cleanup event at `expires_at`; when
the owning worker claims that due event, the instance changes to `cleanup_pending` in the
same transaction. The only health report is loss: the owning host's current process may call
`report_task_instance_lost` for an instance whose sandbox it confirmed gone. A ready
instance moves to `cleanup_pending`, which releases that same cleanup event at once. The result
says whether an open instance of that host still owns the sandbox; when none does (the lab ended,
or the sandbox names another incarnation) the worker removes the sandbox itself. There is no
lifecycle reconciliation job. PGMQ
visibility timeout/redelivery retries unacknowledged cleanup, and only the owning host may
confirm physical cleanup. Worker mutations and membership changes acquire the offering lock
before task-domain locks, and authorization is re-read after locking. Cleanup remains
allowed after participant revocation.

## Task worker delivery

Builders and instance provisioners use separate restricted LOGIN identities and capabilities.
Call `private.claim_next_task_work(process_generation, operation_kind)` for
`build_task_artifact`, `provision_instance`, or host-owned `cleanup_instance`. It claims
one compatible PGMQ delivery and returns the existing domain claim/lease result.
Load trusted compiler source or the builder's committed image with
`private.get_task_work_input(operation_id, lease_token)`; queue JSON is not
an execution plan. Workers must verify artifact digests before consuming them.

Managed tasks derive a stable flag using the participant's pinned Vault key and task identity.
The instance worker obtains its private input under a provision lease through
`private.get_task_instance_input(operation_id, lease_token)`. The worker passes the flag through
stdin. This path does not create a builder job.

On the build path, builders register generated flags. They may register zero or more immutable
download outputs or participant-visible instruction JSON records with
`private.register_task_generation_output`, then complete the build. The
legacy `artifact` backend is download-only and requires at least one download;
the `instance` backend represents a remotely provisioned environment and permits zero or many downloads.
Each download has a safe participant-visible filename and media type. A generation
may publish at most 16 downloads, 50 MiB per object and 200 MiB in total.
Completing the build seals that worker-declared output set. For an instance it
also commits the runtime image reference and atomically enqueues the dependent
`provision_instance` event; the generation remains pending until the sandbox reports
the instance ready. Provisioning and cleanup leases extend queue visibility;
terminal completion/cancellation archives the delivery in the same transaction.
There is no independent acknowledgement RPC.

Download objects use the canonical immutable name
`<generation UUID>/<output key>/<lowercase SHA-256>` in the private
`task-downloads` bucket. A separate `ainigma_artifact_storage_uploader`
JWT role can insert only while its signed `worker_login` claim identifies the
active builder host holding that generation's unexpired build lease. It has no
object read, update, or delete policy. The builder's database credential and
Storage token remain separate capabilities.

`public.get_my_task_outputs` lists the complete sealed output set only for
the caller's current ready generation, without private object locators. Thus, a
combined task exposes none of its downloads until its instance is ready.
`public.get_my_task_download(task_id, output_id)` re-authorizes the
active participant and resolves one downloadable object from that task's
generation. Storage independently repeats that authorization for authenticated
object GETs and signed-URL creation, while rejecting bucket listing; therefore a
stale or guessed locator is insufficient. The builder must upload
every object before registration. Instruction JSON is explicitly participant-visible
and must not contain verifier secrets.

`public.get_my_task_workspace_status(task_id)` is the single
participant-facing lifecycle for both backends. It reports whether the task has
a remote instance, exposes stable preparation/provisioning states and a support
reference, and never returns private worker errors. Artifact-only work is ready
when its generated downloads are sealed; instance work is ready only when the instance
is ready, at which point any downloads become visible as well.

Generation requests share six starts per rolling hour per participant. Answer
submissions allow two non-correct results per rolling minute per participant/task,
shared across stages and generations. Correct results still create durable
submissions and advance historical attempt numbers, but never consume or reset
this budget. Matching idempotent retries consume nothing. Admission is checked
before scoring: once the budget is exhausted, all new answers receive `429` until
the window expires, including correct answers. This prevents success-versus-throttled
responses from becoming an unlimited guessing oracle. Manual-review and verifier-error
results retain their existing rate-limit behavior.

Task delivery has no cron or reconciliation sweep: every state transition
emits, releases, renews, or archives its exact PGMQ message, and visibility timeout
handles redelivery.

An active challenge connection's sandbox-worker authorization renewal adds 15
minutes to the lab expiry when less than five minutes remain. Extensions are
bounded by the original authorization time plus `max_absolute_lifetime_seconds`
and the participant's effective submission deadline. Expired labs and labs already
in cleanup cannot be extended. The existing delayed cleanup delivery rechecks
the expiry before claiming cleanup, so no additional scheduler is needed.
Connection duration and submission deadlines only tighten; renewable relay
leases separately enforce the current lab expiry. Both relays obtain a fresh
lease after the backend opens, before forwarding participant payloads.

Lifecycle mutations take the offering gate first; delivery discovery skips busy offerings.
Run `vp run supabase:test:db` and
`vp exec node supabase/tests/task_concurrency.mjs` for the SQL and concurrent-session
regressions. The latter creates and removes an isolated database and restricted
test logins in the local database container, without resetting development data.

## Rust database types

The Rust worker uses SQLx query macros. The SQLx metadata in the repository's `.sqlx/` directory is
generated from the local database after the declarative schemas have been applied; it is generated
output, not a second schema. Use `vp run supabase:reset_db` first, then set
`DATABASE_URL=postgres://postgres:postgres@127.0.0.1:54322/postgres` and run
`vp run sqlx:prepare`. Do not edit `.sqlx/` by hand. `vp run sqlx:check` verifies that the checked
queries and metadata still agree.

External provider group identity is configured for the track, while an access request and
external access record belong to one concrete offering and profile. The stable group ID is
authoritative; the slug is retained for display and diagnostics. Confirmed external-provider access activates
the offering membership but does not create a repository. An authenticated participant may separately
call `request_my_offering_repository(offering_route_key)`; only then does
`offering_repository_provisioning` store one durable repository job for that offering/profile.
Trusted workers claim PGMQ deliveries with visibility leases, create a private repository from the configured public
repository template, or adopt an existing private repository already maintained by the user without changing it;
otherwise they reuse a marked repository and grant the user `maintain` permission, and
complete or retry the job through private RPCs. The template owner and name are snapshotted on the
job, so the source may differ from the access group and queued jobs remain deterministic. The
provider user ID is the authoritative identity; the current username is retained only as a provider API handle and
repository-name input. The access row also stores the exact provider invitation ID. Email invitations
may bind the provider user ID only after that invitation is accepted; user-ID invitations still require
the pre-linked identity. Browser clients
cannot read or write these tables directly.

An offering's access settings may set `membership_verification` to `approval_only` when first-party SSO or a trusted
allowlist is the access authority. It is chosen when the publisher creates the offering, and a retry cannot change it. The participant must still create an access request, and owner
approval or allowlist auto-approval creates the local membership without an external invitation or
membership snapshot. The configured provider group remains available as the repository target; a
repository job still requires a verified identity for that provider.

Only published offerings are returned to the external-provider reconciliation worker. Transient provider
failures preserve confirmed access, and three consecutive complete snapshots must omit a member
before the database revokes offering membership. Repository names become immutable when first
claimed, retries use bounded exponential backoff, and permanent or exhausted failures become
`blocked` for operator review.

Approval, webhook receipt, and explicit repository requests enqueue work in the
same transaction as their domain rows. Outcome recording acknowledges or delays
that delivery atomically. The worker has no arbitrary queue access and cannot
enqueue repositories. New worker capabilities should use separate queues and
role-scoped RPCs, not a shared unrestricted task dispatcher.

The `public.list_available_offerings()` RPC is the participant discovery endpoint. It returns metadata
for published offerings only, including the `offering_key` needed by
`public.request_offering_access()`. It grants no membership and does not expose direct table access;
the small published catalog is also safe for signed-out offering discovery.
