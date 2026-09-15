# Supabase schemas

These ordered files are the declarative source of truth for the application database:

- `00_identity_foundation.sql` — profiles, Auth-account links, and verified external identifiers.
- `01_course_workflow_types.sql` — stable workflow enums and the extensible provider domain.
- `02_worker_queues.sql` — private PGMQ transport helpers; domain RPCs own authorization and outcomes.
- `04_course_definition_external_groups.sql` — trusted external provider group per reusable course definition.
- `05_course_definition_releases.sql` — immutable compiler-built course-definition releases.
- `06_assignment_catalog.sql` — immutable assignment definitions, exact versions, subparts, release mappings, and worker support registration.
- `10_course_offerings.sql` — operational course offerings and their lifecycle fields.
- `11_assignment_groups.sql` — offering-specific assignment groups, deadlines, learner extensions, and deadline audit events.
- `12_assignments.sql` — offering-specific assignment identities and release-pinned publication.
- `23_assignment_generation_state.sql` — learner-assignment serialization, durable generations, and bookmark state.
- `24_assignment_operations.sql` — fenced generation operations, worker compatibility matching, artifact provenance, and PGMQ enqueueing.
- `20_course_memberships.sql` — offering memberships, immutable audit events, and membership operations.
- `21_course_access_requests.sql` — learner access requests and trusted roster allowlists.
- `22_external_course_access.sql` — provider invitations, membership reconciliation, and access activation.
- `23_course_repository_provisioning.sql` — durable, explicitly requested repository jobs.
- `24_course_offering_operations.sql` — compiler-controlled release and offering lifecycle operations.
- `25_course_member_api.sql` — published-course discovery plus authenticated course, roster, access, and repository self-service RPCs.
- `26_course_staff_api.sql` — authenticated access-request administration RPCs.
- `27_external_platform_webhooks.sql` — durable, deduplicated provider webhook inbox.
- `28_assignment_staff_api.sql` — audited offering-scoped assignment deadline extensions.
- `29_assignment_learner_api.sql` — learner generation summaries, generation requests, and bookmark updates.
- `31_assignment_grading.sql` — Vault-backed verifier references, immutable submissions, grading evidence, and progress projections.
- `32_assignment_grading_api.sql` — current-generation answer submission and learner progress RPCs.
- `33_assignment_staff_api.sql` — offering-scoped grade and submission review RPCs.
- `34_assignment_retention.sql` — bounded raw-answer retention purge with durable evidence preservation.
- `35_assignment_artifact_builder.sql` — session-bound artifact-builder leases, generated verifiers, provenance completion, and failure fencing.
- `36_assignment_vm_orchestration.sql` — VM capacity reservations, instance incarnations, and fenced VM-worker readiness RPCs.
- `37_assignment_vm_lifecycle.sql` — learner stop/restart intent, VM cleanup leases, and cleanup confirmation fencing.
- `38_assignment_vm_reconciliation.sql` — bounded maintenance reconciliation for expired, stale, and incompletely cleaned VM reservations.
- `30_cron_jobs.sql` — scheduled terminal-webhook retention.
- `99_application_permissions.sql` — final ownership, grants, RLS policies, and table restrictions.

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
- `courses.offering_key` identifies one term, cohort, or operational course space.
- `courses.course_definition_key` identifies the reusable Git/MDX course definition rendered for
  that offering.
- `courses.course_definition_release_id` identifies the exact compiler output currently used by
  that offering.

Multiple offerings may share one `course_definition_key`; their memberships and operational state
remain separate. The Ainigma compiler registers immutable definition releases, advances only
non-archived offerings, and branches a new offering from an explicitly selected release. Edit these
schema files first, then follow the declarative migration workflow in the parent `README.md`.

## Rust database types

The Rust worker uses SQLx query macros. The SQLx metadata in the repository's `.sqlx/` directory is
generated from the local database after the declarative schemas have been applied; it is generated
output, not a second schema. Use `npm run supabase:reset` first, then set
`DATABASE_URL=postgres://postgres:postgres@127.0.0.1:54322/postgres` and run
`npm run sqlx:prepare`. Do not edit `.sqlx/` by hand. `npm run sqlx:check` verifies that the checked
queries and metadata still agree.

External provider group identity is configured for the course definition, while an access request and
external access record belong to one concrete offering and profile. The stable group ID is
authoritative; the slug is retained for display and diagnostics. Confirmed external-provider access activates
the offering membership but does not create a repository. An authenticated learner may separately
call `request_my_course_repository(offering_key)`; only then does
`course_repository_provisioning` store one durable repository job for that offering/profile.
Trusted workers claim PGMQ deliveries with visibility leases, create a private repository from the configured public
repository template (or reuse the marked repository), grant the user `maintain` permission, and
complete or retry the job through private RPCs. The template owner and name are snapshotted on the
job, so the source may differ from the access group and queued jobs remain deterministic. The
provider user ID is the authoritative identity; the current username is retained only as a provider API handle and
repository-name input. The access row also stores the exact provider invitation ID. Email invitations
may bind the provider user ID only after that invitation is accepted; user-ID invitations still require
the pre-linked identity. Browser clients
cannot read or write these tables directly.

Offerings may set `membership_verification` to `approval_only` when first-party SSO or a trusted
allowlist is the access authority. The learner must still create an access request, and owner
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

The `public.list_available_courses()` RPC is the learner discovery endpoint. It returns metadata
for published offerings only, including the `offering_key` needed by
`public.request_course_access()`. It grants no membership and does not expose direct table access;
the small published catalog is also safe for signed-out course discovery.
