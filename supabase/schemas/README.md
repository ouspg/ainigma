# Supabase schemas

These ordered files are the declarative source of truth for the application database:

- `00_identity_foundation.sql` — profiles, Auth-account links, and verified external identifiers.
- `01_course_workflow_types.sql` — stable workflow enums and the extensible provider domain.
- `02_worker_queues.sql` — private PGMQ transport helpers; domain RPCs own authorization and outcomes.
- `04_course_definition_external_groups.sql` — trusted external provider group per reusable course definition.
- `05_course_definition_releases.sql` — immutable compiler-built course-definition releases.
- `06_assignment_catalog.sql` — immutable assignment definitions, exact versions, subparts, release mappings, and worker support registration.
- `10_course_offerings.sql` — operational course offerings and their lifecycle fields.
- `11_assignment_groups.sql` — offering-specific assignment groups, deadlines, participant extensions, and deadline audit events.
- `12_assignments.sql` — stable offering assignment identities and current published contract pointers.
- `23_assignment_generation_state.sql` — participant-assignment serialization, durable generations, and bookmark state.
- `24_assignment_operations.sql` — fenced generation operations, worker compatibility matching, artifact provenance, and PGMQ enqueueing.
- `20_course_memberships.sql` — offering memberships, immutable audit events, and membership operations.
- `21_course_access_requests.sql` — participant access requests and trusted roster allowlists.
- `22_external_course_access.sql` — provider invitations, membership reconciliation, and access activation.
- `23_course_repository_provisioning.sql` — durable, explicitly requested repository jobs.
- `24_course_announcements.sql` — append-only, offering-scoped operational announcements.
- `24_course_offering_operations.sql` — compiler-controlled release and offering lifecycle operations.
- `25_course_member_api.sql` — published-course discovery plus authenticated course, roster, access, and repository self-service RPCs.
- `26_course_staff_api.sql` — authenticated access-request administration RPCs.
- `27_external_platform_webhooks.sql` — durable, deduplicated provider webhook inbox.
- `28_assignment_staff_api.sql` — audited offering-scoped assignment deadline extensions.
- `29_assignment_participant_api.sql` — participant generation summaries, generation requests, and bookmark updates.
- `31_assignment_scoring.sql` — Vault-backed verifier references, immutable submissions, scoring evidence, and progress projections.
- `32_assignment_scoring_api.sql` — answer submission plus participant-owned evidence and progress RPCs.
- `33_assignment_staff_api.sql` — offering-scoped staff scoring, feedback, and submission review RPCs.
- `34_assignment_retention.sql` — bounded raw-answer retention purge with durable evidence preservation.
- `35_assignment_artifact_builder.sql` — session-bound artifact-builder leases, generated verifiers, provenance completion, and failure fencing.
- `36_assignment_instance_orchestration.sql` — instance capacity reservations, instance incarnations, and fenced one-time readiness RPCs.
- `37_assignment_instance_lifecycle.sql` — participant stop/restart intent, delayed expiry cleanup events, and fenced cleanup confirmation.
- `39_assignment_worker_delivery.sql` — capability-filtered PGMQ delivery that claims one artifact, provision, or cleanup event at a time.
- `40_assignment_generation_outputs.sql` — immutable participant-visible output metadata for ready generations.
- `40_assignment_storage.sql` — private Storage upload and participant-download authorization.
- `41_participant_activity.sql` — durable assignment and repository readiness history, clear cursor, bounded RPCs, and private Broadcast signals.
- `43_learning_workspace_api.sql` — bounded authenticated enrollment, progress, and announcement projection for the web app.
- `30_cron_jobs.sql` — scheduled terminal-webhook retention.
- `98_permission_defaults.sql` — generated deny-by-default baseline: forced RLS and a
  function-owner policy on every table, no PUBLIC or API-role access to any table, view or
  function, and function ownership. Regenerate with `vp run supabase:permissions` after adding or
  renaming a table, view or function; `vp run supabase:test` fails while it is stale. Mark a
  function that must stay owned by `postgres` with `-- @owner postgres: <reason>` directly above it.
- `99_application_permissions.sql` — the reviewed explicit grants and the policies for roles other
  than the function owner.

`roles.sql` and the first schema file enable `plpgsql.extra_errors = 'all'`. This makes ambiguous
names, mismatched strict assignments, and similar compiler-detectable PL/pgSQL hazards fail both
migration sessions and declarative schema loading.

Pure query and update functions use `LANGUAGE SQL` with parsed `BEGIN ATOMIC` bodies. PL/pgSQL is
reserved for triggers, ordered validation, row locking, domain errors, audit sequencing, bounded
retries, and per-row exception isolation. The nullable authorization predicates also remain
PL/pgSQL because their early returns must avoid resolving an authenticated profile. Expressing that
branch with `CASE` in `BEGIN ATOMIC` currently triggers a known
[Supabase CLI migration-parser limitation](https://github.com/supabase/cli/issues/3474).

Course identity has four deliberately separate forms:

- `courses.id` is the internal UUID used by foreign keys.
- `courses.offering_key` identifies one term, cohort, or operational course space. It is stored
  without the definition prefix; the web URL segment joins `course_definition_key` and
  `offering_key` with a hyphen.
- `courses.course_definition_key` identifies the reusable Git/MDX course definition rendered for
  that offering.
- `courses.course_definition_release_id` identifies the latest compiler output reached by that
  rolling offering. It is `NULL` only while a newly registered offering awaits its first real
  release.

Multiple offerings may share one `course_definition_key`; their memberships and operational state
remain separate. The Ainigma compiler registers immutable definition releases and advances every
non-archived offering, including the first transition from `NULL`. Archived offerings retain their
final release. Edit these schema files first, then follow the declarative migration workflow in the
parent `README.md`.

## Assignment publication and scoring continuity

The preferred publisher entry point is
`private.publish_assignment_release(course_route_key, release_id, assignments, expected_release_id)`.
It registers versions/subparts and shared verifiers, seals the complete release mapping,
advances that one non-archived offering, and publishes its assignments in one transaction.
The release artifact must already be registered through the maintenance API. Pass the
offering's previously observed release ID to fence competing updates and delayed retries.
The return value counts newly created offering assignments; an identical retry returns zero.

`assignments` is a nonempty JSON array. Each item requires `assignment_key`,
`assignment_version`, `backend`, `group_key`, exact `points` as
`{"numerator": n, "denominator": d}`, and the complete `subparts` array.
Optional fields are `required_capabilities`, `required_labels`, `content_digest`, and
`submission_deadline`. The point fraction must be nonnegative, reduced, and use bounded
integer components. Each subpart requires `subpart_key`, `subpart_type`, `weight`
(nonnegative integer), and `is_required` (boolean). A positive assignment total requires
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
the immutable subpart identity; changing it requires a new subpart key.

The existing lower-level registration/publication operations remain compatible for
compiler workflows. Register all subparts before sealing a version, and publish a
complete release mapping in one call. Edits use new immutable versions/releases—not
manual database edits. Existing offering assignments omitted from a later release
remain available with their last published contract.
Publication initializes new group deadlines but preserves existing staff-managed deadlines.

Completion and bookmark identity is `(assignment_id, subpart_key)` across versions;
`subpart_id` identifies the immutable version-specific contract in historical evidence.
Assignment points, subpart weights, and required status may change in a new version. A
subpart's maximum is `assignment points × subpart weight / total weight`. Current
participant/staff totals apply stored exact credit ratios to the current version's point and
weight contract; submissions and scoring events retain their original exact point snapshot.
Changing a key's subpart type, scoring mode, normalizer, or verifier kind requires a new
key. Adding an unfinished required answer part unlocks generation without clearing earlier
completion.

`assignment_subpart_scores` is the private shared projection for participant task/course
progress and required-answer completion. Staff grade pages remain evidence-oriented
queries rather than scanning every participant's full scoring projection. All current
automatic scores use current published weights, never the historical award amount. Manual
reviews persist exact credit, so release advancement and rollback reweight them by the same
rule as automatic work. Point and credit values are reduced rational numerator/denominator
pairs; public RPCs expose their components as decimal strings to avoid JavaScript precision
loss. The byte-limit domain,
typed subpart input, subpart contract predicate, and progress-status enum centralize
publication and progress validation.

Manual answers are stored as immutable `submitted_for_review` submissions and do not
complete progress until an active owner or instructor reviews them. A review may also
override an automatically graded submission, including exact fractional points and whether the subpart
is complete. Reviews are append-only; the newest review replaces only the mutable progress
projection. Review writes are restricted to the caller's own non-archived offering, while
read APIs remain available for archived offerings. Participants can list their own submissions
and read one retained answer/review; owners and instructors use the corresponding
offering-scoped APIs. Unreviewed manual answers are not purged, and each review extends the
raw-answer retention window by 90 days.

Only the current successful generation verifies new submissions. Failed/pending replacements
do not displace it. Generated answers cannot reuse any previous answer for the same participant,
assignment, and subpart, including across pepper rotation; historical pepper secrets must
remain available to check this. Missing historical pepper material fails closed.

Every way an instance ends (participant stop or restart, membership revocation, assignment
completion, offering archive, expiry, loss, provisioning failure or deadline) moves it to
`cleanup_pending`, and that one transition owns the rest
(`schedule_assignment_instance_cleanup`). A provision still running ends with the instance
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
`report_assignment_instance_lost` for an instance whose sandbox it confirmed gone. A ready
instance moves to `cleanup_pending`, which releases that same cleanup event at once. The result
says whether an open instance of that host still owns the sandbox; when none does (the lab ended,
or the sandbox names another incarnation) the worker removes the sandbox itself. There is no
lifecycle reconciliation job. PGMQ
visibility timeout/redelivery retries unacknowledged cleanup, and only the owning host may
confirm physical cleanup. Worker mutations and membership changes acquire the course lock
before assignment-domain locks, and authorization is re-read after locking. Cleanup remains
allowed after participant revocation.

## Assignment worker delivery

Builders and instance provisioners use separate restricted LOGIN identities and capabilities.
Call `private.claim_next_assignment_work(process_generation, operation_kind)` for
`build_assignment_artifact`, `provision_instance`, or host-owned `cleanup_instance`. It claims
one compatible PGMQ delivery and returns the existing domain claim/lease result.
Load trusted compiler source or the builder's committed image with
`private.get_assignment_work_input(operation_id, lease_token)`; queue JSON is not
an execution plan. Workers must verify artifact digests before consuming them.

Only builders register generated flags. They may register zero or more immutable
download outputs or participant-visible instruction JSON records with
`private.register_assignment_generation_output`, then complete the build. The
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
`assignment-downloads` bucket. A separate `ainigma_artifact_storage_uploader`
JWT role can insert only while its signed `worker_login` claim identifies the
active builder host holding that generation's unexpired build lease. It has no
object read, update, or delete policy. The builder's database credential and
Storage token remain separate capabilities.

`public.get_my_assignment_outputs` lists the complete sealed output set only for
the caller's current ready generation, without private object locators. Thus, a
combined assignment exposes none of its downloads until its instance is ready.
`public.get_my_assignment_download(assignment_id, output_id)` re-authorizes the
active participant and resolves one downloadable object from that assignment's
generation. Storage independently repeats that authorization for authenticated
object GETs and signed-URL creation, while rejecting bucket listing; therefore a
stale or guessed locator is insufficient. The builder must upload
every object before registration. Instruction JSON is explicitly participant-visible
and must not contain verifier secrets.

`public.get_my_assignment_workspace_status(assignment_id)` is the single
participant-facing lifecycle for both backends. It reports whether the assignment has
a remote instance, exposes stable preparation/provisioning states and a support
reference, and never returns private worker errors. Artifact-only work is ready
when its generated downloads are sealed; instance work is ready only when the instance
is ready, at which point any downloads become visible as well.

Generation requests share six starts per rolling hour per participant. Answer
submissions allow two non-correct results per rolling minute per participant/assignment,
shared across subparts and generations. Correct results still create durable
submissions and advance historical attempt numbers, but never consume or reset
this budget. Matching idempotent retries consume nothing. Admission is checked
before scoring: once the budget is exhausted, all new answers receive `429` until
the window expires, including correct answers. This prevents success-versus-throttled
responses from becoming an unlimited guessing oracle. Manual-review and verifier-error
results retain their existing rate-limit behavior.

Assignment delivery has no cron or reconciliation sweep: every state transition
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

Lifecycle mutations take the course gate first; delivery discovery skips busy courses.
Run `vp run supabase:test:db` and
`vp exec node supabase/tests/assignment_concurrency.mjs` for the SQL and concurrent-session
regressions. The latter creates and removes an isolated database and restricted
test logins in the local database container, without resetting development data.

## Rust database types

The Rust worker uses SQLx query macros. The SQLx metadata in the repository's `.sqlx/` directory is
generated from the local database after the declarative schemas have been applied; it is generated
output, not a second schema. Use `vp run supabase:reset_db` first, then set
`DATABASE_URL=postgres://postgres:postgres@127.0.0.1:54322/postgres` and run
`vp run sqlx:prepare`. Do not edit `.sqlx/` by hand. `vp run sqlx:check` verifies that the checked
queries and metadata still agree.

External provider group identity is configured for the course definition, while an access request and
external access record belong to one concrete offering and profile. The stable group ID is
authoritative; the slug is retained for display and diagnostics. Confirmed external-provider access activates
the offering membership but does not create a repository. An authenticated participant may separately
call `request_my_course_repository(course_route_key)`; only then does
`course_repository_provisioning` store one durable repository job for that offering/profile.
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

Offerings may set `membership_verification` to `approval_only` when first-party SSO or a trusted
allowlist is the access authority. The participant must still create an access request, and owner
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

The `public.list_available_courses()` RPC is the participant discovery endpoint. It returns metadata
for published offerings only, including the `offering_key` needed by
`public.request_course_access()`. It grants no membership and does not expose direct table access;
the small published catalog is also safe for signed-out course discovery.
