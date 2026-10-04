-- Final application-wide security policy.
-- Keep this file grouped by responsibility: RLS, function ownership, relation
-- access, and role-specific function execution.

-- ============================================================================
-- INTERNAL TABLE RLS
-- Internal tables are never directly exposed. These policies let trusted
-- database functions access them without granting browser roles any access.

-- pg-delta requires explicit declarations for deterministic migrations. The
-- catalog-driven security-invariant test fails if a future table is omitted.
alter table public.profiles enable row level security;
alter table public.profiles force row level security;
alter table public.courses enable row level security;
alter table public.courses force row level security;
alter table public.course_memberships enable row level security;
alter table public.course_memberships force row level security;

alter table private.auth_user_links enable row level security;
alter table private.auth_user_links force row level security;
alter table private.profile_identifiers enable row level security;
alter table private.profile_identifiers force row level security;
alter table private.course_definition_releases enable row level security;
alter table private.course_definition_releases force row level security;
alter table private.course_definition_external_groups enable row level security;
alter table private.course_definition_external_groups force row level security;
alter table private.course_definition_external_email_domains enable row level security;
alter table private.course_definition_external_email_domains force row level security;
alter table private.course_membership_events enable row level security;
alter table private.course_membership_events force row level security;
alter table private.course_access_requests enable row level security;
alter table private.course_access_requests force row level security;
alter table private.course_roster_allowlist enable row level security;
alter table private.course_roster_allowlist force row level security;
alter table private.external_course_access enable row level security;
alter table private.external_course_access force row level security;
alter table private.course_repository_provisioning enable row level security;
alter table private.course_repository_provisioning force row level security;
alter table private.course_announcements enable row level security;
alter table private.course_announcements force row level security;
alter table private.external_platform_webhook_events enable row level security;
alter table private.external_platform_webhook_events force row level security;
alter table private.assignment_definitions enable row level security;
alter table private.assignment_definitions force row level security;
alter table private.assignment_versions enable row level security;
alter table private.assignment_versions force row level security;
alter table private.assignment_version_subparts enable row level security;
alter table private.assignment_version_subparts force row level security;
alter table private.course_release_assignments enable row level security;
alter table private.course_release_assignments force row level security;
alter table private.assignment_groups enable row level security;
alter table private.assignment_groups force row level security;
alter table private.assignment_group_learner_extensions enable row level security;
alter table private.assignment_group_learner_extensions force row level security;
alter table private.assignment_group_deadline_events enable row level security;
alter table private.assignment_group_deadline_events force row level security;
alter table private.assignments enable row level security;
alter table private.assignments force row level security;
alter table private.worker_hosts enable row level security;
alter table private.worker_hosts force row level security;
alter table private.worker_assignment_support enable row level security;
alter table private.worker_assignment_support force row level security;
alter table private.assignment_learner_states enable row level security;
alter table private.assignment_learner_states force row level security;
alter table private.assignment_generations enable row level security;
alter table private.assignment_generations force row level security;
alter table private.assignment_generation_operations enable row level security;
alter table private.assignment_generation_operations force row level security;
alter table private.assignment_generation_artifacts enable row level security;
alter table private.assignment_generation_artifacts force row level security;
alter table private.assignment_generation_outputs enable row level security;
alter table private.assignment_generation_outputs force row level security;
alter table private.learner_activity_events enable row level security;
alter table private.learner_activity_events force row level security;
alter table private.learner_activity_inbox_states enable row level security;
alter table private.learner_activity_inbox_states force row level security;
alter table private.assignment_request_limits enable row level security;
alter table private.assignment_request_limits force row level security;
alter table private.assignment_instance_capacity enable row level security;
alter table private.assignment_instance_capacity force row level security;
alter table private.assignment_instances enable row level security;
alter table private.assignment_instances force row level security;
alter table private.assignment_instance_control_operations enable row level security;
alter table private.assignment_instance_control_operations force row level security;
alter table private.learner_challenge_credentials enable row level security;
alter table private.learner_challenge_credentials force row level security;
alter table private.assignment_ingress_policies enable row level security;
alter table private.assignment_ingress_policies force row level security;
alter table private.assignment_ingress_accounting enable row level security;
alter table private.assignment_ingress_accounting force row level security;
alter table private.ingress_hosts enable row level security;
alter table private.ingress_hosts force row level security;
alter table private.worker_ingress_endpoints enable row level security;
alter table private.worker_ingress_endpoints force row level security;
alter table private.ingress_allowed_worker_endpoints enable row level security;
alter table private.ingress_allowed_worker_endpoints force row level security;
alter table private.challenge_ingress_sessions enable row level security;
alter table private.challenge_ingress_sessions force row level security;
alter table private.assignment_bookmarks enable row level security;
alter table private.assignment_bookmarks force row level security;
alter table private.assignment_verifier_peppers enable row level security;
alter table private.assignment_verifier_peppers force row level security;
alter table private.assignment_verifiers enable row level security;
alter table private.assignment_verifiers force row level security;
alter table private.assignment_submissions enable row level security;
alter table private.assignment_submissions force row level security;
alter table private.assignment_submission_answers enable row level security;
alter table private.assignment_submission_answers force row level security;
alter table private.assignment_grading_events enable row level security;
alter table private.assignment_grading_events force row level security;
alter table private.assignment_subpart_progress enable row level security;
alter table private.assignment_subpart_progress force row level security;

create policy auth_user_links_function_access
on private.auth_user_links
for all to ainigma_function_owner
using (true) with check (true);

create policy profile_identifiers_function_access
on private.profile_identifiers
for all to ainigma_function_owner
using (true) with check (true);

create policy course_definition_releases_function_access
on private.course_definition_releases
for all to ainigma_function_owner
using (true) with check (true);

create policy course_definition_external_groups_function_access
on private.course_definition_external_groups
for all to ainigma_function_owner
using (true) with check (true);

create policy course_definition_external_email_domains_function_access
on private.course_definition_external_email_domains
for all to ainigma_function_owner
using (true) with check (true);

create policy course_definition_external_groups_worker_read
on private.course_definition_external_groups
for select to ainigma_external_provisioning_worker
using (true);

create policy course_definition_external_email_domains_worker_read
on private.course_definition_external_email_domains
for select to ainigma_external_provisioning_worker
using (true);

create policy course_membership_events_function_access
on private.course_membership_events
for all to ainigma_function_owner
using (true) with check (true);

create policy course_access_requests_function_access
on private.course_access_requests
for all to ainigma_function_owner, ainigma_maintenance
using (true) with check (true);

create policy course_roster_allowlist_function_access
on private.course_roster_allowlist
for all to ainigma_function_owner, ainigma_maintenance
using (true) with check (true);

create policy external_course_access_function_access
on private.external_course_access
for all to ainigma_function_owner, ainigma_maintenance
using (true) with check (true);
create policy course_repository_provisioning_function_access
on private.course_repository_provisioning
for all to ainigma_function_owner, ainigma_maintenance
using (true) with check (true);
create policy course_announcements_function_access
on private.course_announcements
for select to ainigma_function_owner
using (true);
create policy external_platform_webhook_function_access
on private.external_platform_webhook_events
for all to ainigma_function_owner, ainigma_maintenance
using (true) with check (true);

create policy assignment_definitions_function_access
on private.assignment_definitions
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_versions_function_access
on private.assignment_versions
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_version_subparts_function_access
on private.assignment_version_subparts
for all to ainigma_function_owner
using (true) with check (true);

create policy course_release_assignments_function_access
on private.course_release_assignments
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_groups_function_access
on private.assignment_groups
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_group_learner_extensions_function_access
on private.assignment_group_learner_extensions
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_group_deadline_events_function_access
on private.assignment_group_deadline_events
for all to ainigma_function_owner
using (true) with check (true);

create policy assignments_function_access
on private.assignments
for all to ainigma_function_owner
using (true) with check (true);

create policy worker_hosts_function_access
on private.worker_hosts
for all to ainigma_function_owner
using (true) with check (true);

create policy worker_assignment_support_function_access
on private.worker_assignment_support
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_learner_states_function_access
on private.assignment_learner_states
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_generations_function_access
on private.assignment_generations
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_generation_operations_function_access
on private.assignment_generation_operations
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_generation_artifacts_function_access
on private.assignment_generation_artifacts
for all to ainigma_function_owner
using (true) with check (true);

create policy learner_activity_events_function_access
on private.learner_activity_events
for all to ainigma_function_owner
using (true) with check (true);

create policy learner_activity_inbox_states_function_access
on private.learner_activity_inbox_states
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_instance_capacity_function_access
on private.assignment_instance_capacity
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_instances_function_access
on private.assignment_instances
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_instance_control_operations_function_access
on private.assignment_instance_control_operations
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_bookmarks_function_access
on private.assignment_bookmarks
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_verifier_peppers_function_access
on private.assignment_verifier_peppers
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_verifiers_function_access
on private.assignment_verifiers
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_submissions_function_access
on private.assignment_submissions
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_submission_answers_function_access
on private.assignment_submission_answers
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_grading_events_function_access
on private.assignment_grading_events
for all to ainigma_function_owner
using (true) with check (true);

create policy assignment_subpart_progress_function_access
on private.assignment_subpart_progress
for all to ainigma_function_owner
using (true) with check (true);

-- Clients may receive only database-originated Broadcast messages on their
-- own Auth-user topic. No INSERT policy is granted, so browser clients cannot
-- publish on these channels.
create policy learner_activity_broadcast_receive
on realtime.messages
for select
to authenticated
using (
  extension = 'broadcast'
  and (select realtime.topic()) = 'user:' || (select auth.uid())::text
);


-- ============================================================================
-- FUNCTION OWNER RELATION ACCESS
-- This NOLOGIN role receives only the relation privileges required by the SECURITY DEFINER functions it owns.
grant select on private.auth_users, private.auth_identities to ainigma_function_owner;
grant select, insert, update on public.profiles to ainigma_function_owner;
grant select, insert on private.auth_user_links to ainigma_function_owner;
grant select, insert, update on private.profile_identifiers to ainigma_function_owner;
grant select, insert on private.course_definition_releases to ainigma_function_owner;
grant select, insert on private.course_definition_external_groups to ainigma_function_owner;
grant select, insert on private.course_definition_external_email_domains to ainigma_function_owner;
grant select, insert, update on public.courses to ainigma_function_owner;
grant select, insert, update on public.course_memberships to ainigma_function_owner;
grant select, insert on private.course_membership_events to ainigma_function_owner;
grant usage, select on sequence private.course_membership_events_id_seq to ainigma_function_owner;
grant select, insert, update on private.course_access_requests to ainigma_function_owner, ainigma_maintenance;
grant select, insert, update on private.course_roster_allowlist to ainigma_function_owner, ainigma_maintenance;
grant select, insert, update on private.external_course_access to ainigma_function_owner, ainigma_maintenance;
grant select, insert, update on private.course_repository_provisioning to ainigma_function_owner;
grant select on private.course_announcements to ainigma_function_owner;
grant select, insert, update, delete on private.external_platform_webhook_events to ainigma_function_owner;
grant select, insert, update on private.external_platform_webhook_events to ainigma_maintenance;
grant select, insert on private.assignment_definitions to ainigma_function_owner;
grant select, insert on private.assignment_versions to ainigma_function_owner;
grant select, insert on private.assignment_version_subparts to ainigma_function_owner;
grant select, insert on private.course_release_assignments to ainigma_function_owner;
grant select, insert, update on private.assignment_groups to ainigma_function_owner;
grant select, insert, update on private.assignment_group_learner_extensions to ainigma_function_owner;
grant select, insert on private.assignment_group_deadline_events to ainigma_function_owner;
grant select, insert, update on private.assignments to ainigma_function_owner;
grant select, insert, update on private.worker_hosts to ainigma_function_owner;
grant select, insert, update on private.worker_assignment_support to ainigma_function_owner;
grant select, insert, update on private.assignment_learner_states to ainigma_function_owner;
grant select, insert, update on private.assignment_generations to ainigma_function_owner;
grant select, insert, update on private.assignment_generation_operations to ainigma_function_owner;
grant select, insert on private.assignment_generation_artifacts to ainigma_function_owner;
grant select, insert on private.learner_activity_events to ainigma_function_owner;
grant select, insert, update on private.learner_activity_inbox_states to ainigma_function_owner;
grant select, insert, update on private.assignment_instance_capacity to ainigma_function_owner;
grant select, insert, update on private.assignment_instances to ainigma_function_owner;
grant select, insert, update on private.assignment_instance_control_operations to ainigma_function_owner;
grant select, insert, update on private.assignment_bookmarks to ainigma_function_owner;
grant select, insert on private.assignment_verifier_peppers to ainigma_function_owner;
grant select, insert on private.assignment_verifiers to ainigma_function_owner;
grant select, insert on private.assignment_submissions to ainigma_function_owner;
grant select, insert on private.assignment_submission_answers to ainigma_function_owner;
grant delete on private.assignment_submission_answers to ainigma_function_owner;
grant select, insert on private.assignment_grading_events to ainigma_function_owner;
grant select, insert, update, delete on private.assignment_subpart_progress to ainigma_function_owner;
grant usage, select on sequence private.assignment_group_deadline_events_id_seq to ainigma_function_owner;
grant usage, select on sequence private.assignment_grading_events_grading_event_id_seq to ainigma_function_owner;
grant usage, select on sequence private.learner_activity_events_event_id_seq to ainigma_function_owner;

-- Vault ACLs are applied outside the declarative schema, which pg-delta does not
-- diff for Supabase-managed objects: `roles.sql` grants the function-owner read
-- path, and `vault_access.sql` narrows the platform's API-role grants as the
-- Vault owner.

-- ============================================================================
-- SECURITY DEFINER FUNCTION OWNERSHIP
alter function private.ensure_auth_user_profile(uuid) owner to ainigma_function_owner;
alter function private.handle_auth_user_created() owner to ainigma_function_owner;
alter function private.handle_auth_identity_changed() owner to ainigma_function_owner;
alter function private.upsert_verified_identifier(uuid, private.profile_identifier_kind, text, integer, text, timestamptz, uuid, text) owner to ainigma_function_owner;
alter function private.unique_active_profile_identifier(uuid, private.profile_identifier_kind, text) owner to ainigma_function_owner;
alter function private.sync_auth_identity(uuid) owner to ainigma_function_owner;
alter function private.reconcile_auth_users() owner to ainigma_function_owner;
alter function private.reconcile_auth_identities() owner to ainigma_function_owner;
alter function private.report_identity_anomalies() owner to ainigma_function_owner;
alter function private.current_profile_id() owner to ainigma_function_owner;
alter function public.get_my_profile() owner to ainigma_function_owner;
alter function public.update_my_profile(text) owner to ainigma_function_owner;
alter function private.start_external_course_access(uuid) owner to ainigma_function_owner;
alter function private.schedule_course_repository() owner to ainigma_function_owner;
revoke all on function private.schedule_course_repository() from public, anon, authenticated, service_role, ainigma_maintenance;
alter function private.schedule_external_invitation() owner to ainigma_function_owner;
alter function private.claim_external_invitation(text, uuid, uuid) owner to ainigma_function_owner;
alter function private.complete_external_invitation(uuid, uuid, bigint, integer, text, text, text, boolean) owner to ainigma_function_owner;
revoke all on function private.start_external_course_access(uuid), private.schedule_external_invitation(),
  private.claim_external_invitation(text, uuid, uuid),
  private.complete_external_invitation(uuid, uuid, bigint, integer, text, text, text, boolean)
  from public, anon, authenticated, service_role, ainigma_maintenance;
grant execute on function private.claim_external_invitation(text, uuid, uuid),
  private.complete_external_invitation(uuid, uuid, bigint, integer, text, text, text, boolean)
  to ainigma_external_provisioning_worker;
-- Ownership is separate from application login roles and is never a runtime connection identity.
alter function private.has_course_role(uuid, private.course_membership_role[]) owner to ainigma_function_owner;
alter function private.can_view_profile(uuid) owner to ainigma_function_owner;
alter function private.register_course_definition_release(text, text, text, text) owner to ainigma_function_owner;
alter function private.advance_open_course_offerings_to_release(uuid) owner to ainigma_function_owner;
alter function private.branch_course_offering(text, uuid, text, uuid, timestamptz, timestamptz, text, private.course_membership_verification) owner to ainigma_function_owner;
alter function private.configure_github_course_definition(text, text, text, text, text, text) owner to ainigma_function_owner;
alter function private.provision_live_course_offering(text, text, text, uuid, timestamptz, timestamptz, text, private.course_membership_verification, private.course_offering_status) owner to ainigma_function_owner;
alter function private.add_course_membership(uuid, uuid, private.course_membership_role, uuid, text) owner to ainigma_function_owner;
alter function private.transition_course_membership(uuid, uuid, private.course_membership_role, private.course_membership_status, uuid, text) owner to ainigma_function_owner;
alter function private.transfer_course_ownership(uuid, uuid, uuid, text) owner to ainigma_function_owner;
alter function private.activate_course_membership_from_request(uuid, text) owner to ainigma_function_owner;
alter function private.enqueue_course_repository_provisioning(uuid, uuid) owner to ainigma_function_owner;
alter function private.build_course_repository_name(text, text) owner to ainigma_function_owner;
alter function private.repository_provisioning_identity(uuid, uuid, uuid) owner to ainigma_function_owner;
revoke all on function private.repository_provisioning_identity(uuid, uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function private.repository_provisioning_identity(uuid, uuid, uuid) to ainigma_external_provisioning_worker;
alter function private.list_external_course_access_to_reconcile() owner to ainigma_function_owner;
alter function private.record_external_course_access_invitation(uuid, uuid, private.external_invitation_method, text, text) owner to ainigma_function_owner;
alter function private.record_external_course_access_status(uuid, uuid, private.external_course_access_state, text) owner to ainigma_function_owner;
alter function private.record_external_course_access_check_failure(uuid, uuid, text) owner to ainigma_function_owner;
alter function private.record_external_course_access_membership_absence(uuid, uuid) owner to ainigma_function_owner;
alter function private.claim_course_repository_provisioning(integer, uuid, uuid, text) owner to ainigma_function_owner;
alter function private.complete_course_repository_provisioning(uuid, uuid, uuid, text, text, text) owner to ainigma_function_owner;
alter function private.record_course_repository_provisioning_failure(uuid, uuid, uuid, text, boolean) owner to ainigma_function_owner;
alter function public.receive_external_platform_webhook(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name, private.external_webhook_action, jsonb) owner to ainigma_function_owner;
alter function private.claim_external_platform_webhook(private.external_provider_kind) owner to ainigma_function_owner;
alter function private.complete_external_platform_webhook(private.external_provider_kind, private.external_webhook_delivery_id, uuid) owner to ainigma_function_owner;
alter function public.list_available_courses() owner to ainigma_function_owner;
alter function public.list_my_courses() owner to ainigma_function_owner;
alter function public.get_my_course_membership(text) owner to ainigma_function_owner;
-- This adapter alone needs the schema-installer owner's access to the
-- Supabase-managed Realtime schema. It exposes no data and remains private.
alter function private.send_learner_activity_broadcast(uuid, bigint) owner to postgres;
alter function private.record_ready_assignment_activity() owner to ainigma_function_owner;
alter function private.record_completed_assignment_activity() owner to ainigma_function_owner;
alter function private.record_ready_repository_activity() owner to ainigma_function_owner;
alter function private.record_course_access_granted_activity() owner to ainigma_function_owner;
alter function public.list_my_activity(bigint, integer) owner to ainigma_function_owner;
alter function public.clear_my_activity(bigint) owner to ainigma_function_owner;
alter function public.get_my_learning_workspace() owner to ainigma_function_owner;
alter function public.list_course_roster(text) owner to ainigma_function_owner;
alter function public.set_course_enrollment_mode(text, public.course_enrollment_mode) owner to ainigma_function_owner;
alter function public.add_course_roster_allowlist_entry(text, public.course_roster_identifier_kind, text) owner to ainigma_function_owner;
alter function private.confirm_external_course_access(uuid, uuid, text, text, text, text, text) owner to ainigma_function_owner;
alter function public.request_course_access(text, text) owner to ainigma_function_owner;
alter function public.get_my_course_repository(text) owner to ainigma_function_owner;
alter function public.request_my_course_repository(text) owner to ainigma_function_owner;
alter function public.list_my_course_access_requests() owner to ainigma_function_owner;
alter function public.list_course_access_requests(text, public.course_access_request_status, text) owner to ainigma_function_owner;
alter function public.approve_course_access_requests(text, uuid[]) owner to ainigma_function_owner;
alter function public.reject_course_access_requests(text, uuid[], text) owner to ainigma_function_owner;
alter function private.valid_assignment_capabilities(private.assignment_capability[]) owner to ainigma_function_owner;
alter function private.valid_assignment_labels(jsonb) owner to ainigma_function_owner;
alter function private.valid_assignment_semver_range(text) owner to ainigma_function_owner;
alter function private.valid_assignment_semver(text) owner to ainigma_function_owner;
alter function private.valid_sha256_hex(text) owner to ainigma_function_owner;
alter function private.valid_worker_lease_seconds(integer) owner to ainigma_function_owner;
alter function private.register_assignment_definition(text, text) owner to ainigma_function_owner;
alter function private.register_assignment_version(uuid, text, private.assignment_backend, integer, integer, private.assignment_capability[], jsonb, text) owner to ainigma_function_owner;
alter function private.register_assignment_version_subpart(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind, integer, private.assignment_grading_mode, boolean) owner to ainigma_function_owner;
alter function private.publish_course_release_assignments(uuid, jsonb) owner to ainigma_function_owner;
alter function private.register_worker_host(uuid, name, private.worker_kind, text, uuid) owner to ainigma_function_owner;
alter function private.bind_instance_worker_offering(uuid, uuid) owner to ainigma_function_owner;
alter function private.register_worker_assignment_support(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) owner to ainigma_function_owner;
alter function private.current_worker_host_id() owner to ainigma_function_owner;
alter function private.start_worker_process(uuid) owner to ainigma_function_owner;
alter function private.effective_assignment_group_deadline(uuid, uuid, uuid) owner to ainigma_function_owner;
alter function private.effective_assignment_deadline(uuid, uuid, uuid) owner to ainigma_function_owner;
alter function private.publish_course_offering_assignments(text, jsonb) owner to ainigma_function_owner;
alter function public.extend_assignment_group_deadline(text, text, timestamptz, text, text, uuid) owner to ainigma_function_owner;
alter function private.validate_assignment_bookmark_subpart() owner to ainigma_function_owner;
alter function public.request_assignment_generation(uuid, text, text) owner to ainigma_function_owner;
alter function public.get_my_assignment_generation(uuid) owner to ainigma_function_owner;
alter function public.set_my_assignment_bookmark(text, text, text, text, boolean) owner to ainigma_function_owner;
alter function private.register_assignment_verifier_pepper(uuid) owner to ainigma_function_owner;
alter function private.normalize_assignment_answer(private.assignment_normalizer, text) owner to ainigma_function_owner;
alter function private.assignment_hmac_digest(uuid, text) owner to ainigma_function_owner;
alter function private.assignment_submission_fingerprint(uuid, text, text) owner to ainigma_function_owner;
alter function private.register_shared_assignment_verifier(uuid, text, text, uuid) owner to ainigma_function_owner;
alter function private.assignment_version_satisfies_range(private.assignment_semver, private.assignment_semver_range) owner to ainigma_function_owner;
alter function private.enqueue_assignment_generation_operation(uuid) owner to ainigma_function_owner;
alter function private.enqueue_assignment_operation(uuid, private.assignment_generation_operation_kind) owner to ainigma_function_owner;
alter function private.configure_assignment_instance_capacity(integer, integer, integer, integer, integer) owner to ainigma_function_owner;
alter function private.assignment_generation_instance_prerequisites_complete(uuid) owner to ainigma_function_owner;
alter function private.renew_assignment_instance_provision(uuid, uuid, integer) owner to ainigma_function_owner;
alter function private.claim_assignment_instance_provision(uuid, uuid, integer) owner to ainigma_function_owner;
alter function private.complete_assignment_instance_provision(uuid, uuid, uuid, uuid, text, text, text, integer) owner to ainigma_function_owner;
alter function private.fail_assignment_instance_provision(uuid, uuid, uuid, uuid, text) owner to ainigma_function_owner;
alter function private.lock_assignment_execution(uuid, uuid, boolean) owner to ainigma_function_owner;
alter function private.sync_assignment_queue_delivery() owner to ainigma_function_owner;
alter function private.assert_instance_assignment_deadline() owner to ainigma_function_owner;
alter function private.worker_supports_assignment_version(uuid, uuid) owner to ainigma_function_owner;
alter function private.claim_next_assignment_work(uuid, text, integer) owner to ainigma_function_owner;
alter function private.get_assignment_work_input(uuid, uuid) owner to ainigma_function_owner;
alter function private.assignment_download_object_name(uuid, text, text) owner to ainigma_function_owner;
alter function private.register_assignment_generation_output(uuid, uuid, text, text, text, text, text, text, bigint, jsonb) owner to ainigma_function_owner;
alter function private.can_upload_assignment_download_object(text, text) owner to ainigma_function_owner;
alter function private.can_download_assignment_object(text, text) owner to ainigma_function_owner;
alter function public.get_my_assignment_outputs(uuid) owner to ainigma_function_owner;
alter function public.get_my_assignment_download(uuid, uuid) owner to ainigma_function_owner;
alter function public.get_my_assignment_workspace_status(uuid) owner to ainigma_function_owner;
revoke all on function
  private.assignment_download_object_name(uuid, text, text),
  private.can_upload_assignment_download_object(text, text),
  private.can_download_assignment_object(text, text)
  from public, anon, authenticated, service_role,
    ainigma_maintenance, ainigma_publisher, ainigma_artifact_builder,
    ainigma_artifact_storage_uploader, ainigma_instance_worker;
revoke all on function private.sync_assignment_queue_delivery(), private.worker_supports_assignment_version(uuid, uuid),
  private.claim_next_assignment_work(uuid, text, integer), private.get_assignment_work_input(uuid, uuid),
  private.register_assignment_generation_output(uuid, uuid, text, text, text, text, text, text, bigint, jsonb),
  public.get_my_assignment_outputs(uuid), public.get_my_assignment_download(uuid, uuid),
  public.get_my_assignment_workspace_status(uuid)
  from public, anon, authenticated, service_role;
grant execute on function private.claim_next_assignment_work(uuid, text, integer), private.get_assignment_work_input(uuid, uuid)
  to ainigma_artifact_builder, ainigma_instance_worker;
grant execute on function private.register_assignment_generation_output(uuid, uuid, text, text, text, text, text, text, bigint, jsonb)
  to ainigma_artifact_builder;
grant execute on function private.assignment_download_object_name(uuid, text, text)
  to ainigma_artifact_builder;
grant usage on schema private to ainigma_artifact_storage_uploader;
grant execute on function private.can_upload_assignment_download_object(text, text)
  to ainigma_artifact_storage_uploader;
grant execute on function private.can_download_assignment_object(text, text)
  to authenticated;
grant execute on function public.get_my_assignment_outputs(uuid),
  public.get_my_assignment_download(uuid, uuid),
  public.get_my_assignment_workspace_status(uuid)
  to authenticated;
create policy assignment_generation_outputs_function_access on private.assignment_generation_outputs
for all to ainigma_function_owner using (true) with check (true);
grant select, insert on private.assignment_generation_outputs to ainigma_function_owner;
revoke all on private.assignment_generation_outputs from public, anon, authenticated, service_role;
alter function private.consume_assignment_request_limit(uuid, uuid, boolean) owner to ainigma_function_owner;
revoke all on function private.consume_assignment_request_limit(uuid, uuid, boolean) from public;
create policy assignment_request_limits_function_access on private.assignment_request_limits
for all to ainigma_function_owner using (true) with check (true);
grant select, insert, update on private.assignment_request_limits to ainigma_function_owner;
revoke all on private.assignment_request_limits from public, anon, authenticated, service_role;
create policy learner_challenge_credentials_function_access
on private.learner_challenge_credentials
for all to ainigma_function_owner using (true) with check (true);
create policy assignment_ingress_policies_function_access
on private.assignment_ingress_policies
for all to ainigma_function_owner using (true) with check (true);
create policy assignment_ingress_accounting_function_access
on private.assignment_ingress_accounting
for all to ainigma_function_owner using (true) with check (true);
create policy ingress_hosts_function_access
on private.ingress_hosts
for all to ainigma_function_owner using (true) with check (true);
create policy worker_ingress_endpoints_function_access
on private.worker_ingress_endpoints
for all to ainigma_function_owner using (true) with check (true);
create policy ingress_allowed_worker_endpoints_function_access
on private.ingress_allowed_worker_endpoints
for all to ainigma_function_owner using (true) with check (true);
create policy challenge_ingress_sessions_function_access
on private.challenge_ingress_sessions
for all to ainigma_function_owner using (true) with check (true);
grant select, insert, update on private.learner_challenge_credentials,
  private.assignment_ingress_accounting, private.ingress_hosts,
  private.worker_ingress_endpoints, private.ingress_allowed_worker_endpoints,
  private.challenge_ingress_sessions to ainigma_function_owner;
grant delete on private.ingress_allowed_worker_endpoints to ainigma_function_owner;
grant select, insert on private.assignment_ingress_policies to ainigma_function_owner;
revoke all on private.learner_challenge_credentials,
  private.assignment_ingress_policies,
  private.assignment_ingress_accounting,
  private.ingress_hosts,
  private.worker_ingress_endpoints,
  private.ingress_allowed_worker_endpoints,
  private.challenge_ingress_sessions
from public, anon, authenticated, service_role, ainigma_ingress, ainigma_instance_worker;
alter function private.assignment_required_answers_complete(uuid, uuid) owner to ainigma_function_owner;
alter function private.assignment_subpart_scores(uuid, uuid, uuid) owner to ainigma_function_owner;
alter function private.jsonb_matches_object_shape(jsonb, jsonb, jsonb) owner to ainigma_function_owner;
alter function private.jsonb_is_nonnegative_integer(jsonb) owner to ainigma_function_owner;
alter function private.valid_reduced_fraction(integer, integer) owner to ainigma_function_owner;
alter function private.valid_reduced_rational(numeric, numeric) owner to ainigma_function_owner;
alter function private.valid_credit_rational(numeric, numeric) owner to ainigma_function_owner;
alter function private.reduce_rational(numeric, numeric) owner to ainigma_function_owner;
alter function private.weighted_points(numeric, numeric, numeric, numeric, numeric, numeric) owner to ainigma_function_owner;
alter function private.add_rational(private.rational_value, numeric, numeric) owner to ainigma_function_owner;
alter aggregate private.rational_sum(numeric, numeric) owner to ainigma_function_owner;
alter function private.parse_exact_fraction_input(jsonb) owner to ainigma_function_owner;
alter function private.valid_assignment_subpart_contract(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer, private.assignment_grading_mode) owner to ainigma_function_owner;
alter function private.parse_assignment_subpart_input(jsonb) owner to ainigma_function_owner;
alter function private.assignment_progress_status(integer, integer, boolean) owner to ainigma_function_owner;
alter function private.validate_assignment_submission_grading_mode() owner to ainigma_function_owner;
alter function private.validate_assignment_grading_event() owner to ainigma_function_owner;
alter function private.assignment_version_subpart_points(uuid, uuid, numeric, numeric) owner to ainigma_function_owner;
alter function private.assignment_submission_detail(uuid) owner to ainigma_function_owner;
alter function private.publish_assignment_release(text, uuid, jsonb, uuid) owner to ainigma_function_owner;
revoke all on function private.assignment_subpart_scores(uuid, uuid, uuid),
  private.jsonb_matches_object_shape(jsonb, jsonb, jsonb),
  private.jsonb_is_nonnegative_integer(jsonb),
  private.valid_assignment_semver(text),
  private.valid_sha256_hex(text),
  private.valid_reduced_fraction(integer, integer),
  private.valid_reduced_rational(numeric, numeric),
  private.valid_credit_rational(numeric, numeric),
  private.reduce_rational(numeric, numeric),
  private.weighted_points(numeric, numeric, numeric, numeric, numeric, numeric),
  private.add_rational(private.rational_value, numeric, numeric),
  private.rational_sum(numeric, numeric),
  private.parse_exact_fraction_input(jsonb),
  private.valid_assignment_subpart_contract(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer, private.assignment_grading_mode),
  private.parse_assignment_subpart_input(jsonb), private.assignment_progress_status(integer, integer, boolean),
  private.validate_assignment_submission_grading_mode(), private.validate_assignment_grading_event(),
  private.assignment_version_subpart_points(uuid, uuid, numeric, numeric),
  private.assignment_submission_detail(uuid),
  private.publish_assignment_release(text, uuid, jsonb, uuid)
from public, anon, authenticated, service_role;
grant execute on function private.publish_assignment_release(text, uuid, jsonb, uuid) to ainigma_publisher;
revoke all on function private.assignment_required_answers_complete(uuid, uuid) from public;
alter function private.advance_offering_assignment_contracts() owner to ainigma_function_owner;
alter function private.refresh_assignment_generation_locks() owner to ainigma_function_owner;
alter function private.validate_assignment_subpart_publication() owner to ainigma_function_owner;
alter function private.validate_assignment_release_publication() owner to ainigma_function_owner;
revoke all on function private.advance_offering_assignment_contracts(),
  private.refresh_assignment_generation_locks(), private.validate_assignment_subpart_publication(),
  private.validate_assignment_release_publication(),
  private.assert_instance_assignment_deadline() from public;
revoke all on function private.lock_assignment_execution(uuid, uuid, boolean) from public;
alter function private.revoke_assignment_execution() owner to ainigma_function_owner;
revoke all on function private.revoke_assignment_execution() from public;
alter function private.cancel_assignment_instance_generation(uuid, text) owner to ainigma_function_owner;
alter function private.assignment_instance_control_result(uuid, uuid) owner to ainigma_function_owner;
alter function private.emit_assignment_instance_cleanup(uuid, integer) owner to ainigma_function_owner;
alter function private.ensure_assignment_instance_cleanup(uuid, integer) owner to ainigma_function_owner;
alter function private.schedule_assignment_instance_cleanup() owner to ainigma_function_owner;
alter function private.renew_assignment_instance_cleanup(uuid, uuid, integer) owner to ainigma_function_owner;
alter function private.claim_assignment_instance_cleanup(uuid, uuid, integer) owner to ainigma_function_owner;
alter function private.complete_assignment_instance_cleanup(uuid, uuid, uuid, uuid) owner to ainigma_function_owner;
alter function public.get_my_assignment_instance(uuid) owner to ainigma_function_owner;
alter function public.list_my_assignment_instances(text, text) owner to ainigma_function_owner;
alter function public.request_assignment_instance_stop(uuid, text) owner to ainigma_function_owner;
alter function public.request_assignment_instance_restart(uuid, text) owner to ainigma_function_owner;
alter function public.submit_assignment_answer(uuid, text, text, text) owner to ainigma_function_owner;
alter function public.get_my_assignment_progress(text, text) owner to ainigma_function_owner;
alter function public.get_my_course_progress(text) owner to ainigma_function_owner;
alter function public.list_my_assignment_submissions(text, text, timestamptz, uuid, integer) owner to ainigma_function_owner;
alter function public.get_my_assignment_submission(uuid) owner to ainigma_function_owner;
alter function public.review_assignment_submission(text, uuid, boolean, integer, integer, text, text) owner to ainigma_function_owner;
alter function public.list_course_assignment_grades(text, text, bigint, integer) owner to ainigma_function_owner;
alter function public.list_course_assignment_submissions(text, text, timestamptz, uuid, integer) owner to ainigma_function_owner;
alter function public.get_course_assignment_submission(text, uuid) owner to ainigma_function_owner;
alter function private.purge_assignment_submission_answers(integer) owner to ainigma_function_owner;
alter function private.claim_assignment_artifact_build(uuid, uuid, integer) owner to ainigma_function_owner;
alter function private.renew_assignment_artifact_build(uuid, uuid, integer) owner to ainigma_function_owner;
alter function private.register_generated_assignment_verifier(uuid, uuid, text, text, uuid) owner to ainigma_function_owner;
alter function private.complete_assignment_artifact_build(uuid, uuid, text, text) owner to ainigma_function_owner;
alter function private.fail_assignment_artifact_build(uuid, uuid, text) owner to ainigma_function_owner;
alter function private.purge_external_platform_webhook_events(interval) owner to ainigma_function_owner;

alter function private.new_challenge_ticket() owner to ainigma_function_owner;
alter function private.ensure_learner_challenge_credential(uuid) owner to ainigma_function_owner;
alter function private.ensure_membership_challenge_credential() owner to ainigma_function_owner;
alter function private.backfill_learner_challenge_credentials(uuid, integer) owner to ainigma_function_owner;
alter function public.get_my_challenge_ticket() owner to ainigma_function_owner;
alter function public.rotate_my_challenge_ticket(integer) owner to ainigma_function_owner;
alter function private.publish_assignment_ingress_policy(uuid, jsonb) owner to ainigma_function_owner;
alter function private.initialize_assignment_ingress_policy() owner to ainigma_function_owner;
alter function private.backfill_assignment_ingress_policies(uuid, integer) owner to ainigma_function_owner;
alter function private.register_ingress_host(uuid, name, text, bigint) owner to ainigma_function_owner;
alter function private.current_ingress_host_id() owner to ainigma_function_owner;
alter function private.start_ingress_process(uuid) owner to ainigma_function_owner;
alter function private.register_worker_ingress_endpoint(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean) owner to ainigma_function_owner;
alter function private.set_worker_ingress_endpoint_enabled(uuid, uuid, boolean) owner to ainigma_function_owner;
alter function private.bind_ingress_worker_endpoint(uuid, uuid) owner to ainigma_function_owner;
alter function private.challenge_execution_eligible(uuid, uuid, uuid, timestamptz) owner to ainigma_function_owner;
alter function private.reap_challenge_ingress_sessions(uuid, uuid, timestamptz) owner to ainigma_function_owner;
alter function private.admit_challenge_connection(bytea, uuid, uuid) owner to ainigma_function_owner;
alter function private.claim_worker_challenge_session(uuid, uuid) owner to ainigma_function_owner;
alter function private.current_challenge_relay_side() owner to ainigma_function_owner;
alter function private.renew_challenge_sessions(uuid, jsonb) owner to ainigma_function_owner;
alter function private.close_challenge_sessions(uuid, jsonb) owner to ainigma_function_owner;
alter function public.get_my_challenge_connection_status() owner to ainigma_function_owner;
alter function private.end_challenge_assignment_execution(uuid, uuid, text) owner to ainigma_function_owner;
alter function private.close_membership_challenge_sessions() owner to ainigma_function_owner;
alter function private.close_completed_challenge_execution() owner to ainigma_function_owner;
alter function private.close_archived_offering_execution() owner to ainigma_function_owner;

revoke all on function
  private.new_challenge_ticket(),
  private.ensure_learner_challenge_credential(uuid),
  private.ensure_membership_challenge_credential(),
  private.backfill_learner_challenge_credentials(uuid, integer),
  public.get_my_challenge_ticket(),
  public.rotate_my_challenge_ticket(integer),
  private.publish_assignment_ingress_policy(uuid, jsonb),
  private.initialize_assignment_ingress_policy(),
  private.backfill_assignment_ingress_policies(uuid, integer),
  private.register_ingress_host(uuid, name, text, bigint),
  private.current_ingress_host_id(),
  private.start_ingress_process(uuid),
  private.register_worker_ingress_endpoint(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean),
  private.set_worker_ingress_endpoint_enabled(uuid, uuid, boolean),
  private.bind_ingress_worker_endpoint(uuid, uuid),
  private.challenge_execution_eligible(uuid, uuid, uuid, timestamptz),
  private.reap_challenge_ingress_sessions(uuid, uuid, timestamptz),
  private.admit_challenge_connection(bytea, uuid, uuid),
  private.claim_worker_challenge_session(uuid, uuid),
  private.current_challenge_relay_side(),
  private.renew_challenge_sessions(uuid, jsonb),
  private.close_challenge_sessions(uuid, jsonb),
  public.get_my_challenge_connection_status(),
  private.end_challenge_assignment_execution(uuid, uuid, text),
  private.close_membership_challenge_sessions(),
  private.close_completed_challenge_execution(),
  private.close_archived_offering_execution()
from public, anon, authenticated, service_role, ainigma_maintenance,
  ainigma_publisher, ainigma_artifact_builder, ainigma_instance_worker, ainigma_ingress;

grant execute on function
  public.get_my_challenge_ticket(),
  public.rotate_my_challenge_ticket(integer),
  public.get_my_challenge_connection_status()
to authenticated;

grant usage on schema private to ainigma_ingress;
grant execute on function
  private.start_ingress_process(uuid),
  private.admit_challenge_connection(bytea, uuid, uuid),
  private.renew_challenge_sessions(uuid, jsonb),
  private.close_challenge_sessions(uuid, jsonb)
to ainigma_ingress;

grant execute on function
  private.claim_worker_challenge_session(uuid, uuid),
  private.renew_challenge_sessions(uuid, jsonb),
  private.close_challenge_sessions(uuid, jsonb)
to ainigma_instance_worker;

grant execute on function
  private.backfill_learner_challenge_credentials(uuid, integer),
  private.backfill_assignment_ingress_policies(uuid, integer),
  private.register_ingress_host(uuid, name, text, bigint),
  private.register_worker_ingress_endpoint(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean),
  private.set_worker_ingress_endpoint_enabled(uuid, uuid, boolean),
  private.bind_ingress_worker_endpoint(uuid, uuid)
to ainigma_maintenance;

grant execute on function private.publish_assignment_ingress_policy(uuid, jsonb)
to ainigma_publisher;

-- ============================================================================
-- DEFAULT FUNCTION LOCKDOWN
-- Remove PostgreSQL's default PUBLIC EXECUTE privilege before adding explicit
-- grants below. This keeps every function's caller set auditable.
revoke all on function
  private.set_updated_at(),
  private.request_auth_user_id(),
  private.ensure_auth_user_profile(uuid),
  private.handle_auth_user_created(),
  private.handle_auth_identity_changed(),
  private.upsert_verified_identifier(uuid, private.profile_identifier_kind, text, integer, text, timestamptz, uuid, text),
  private.unique_active_profile_identifier(uuid, private.profile_identifier_kind, text),
  private.sync_auth_identity(uuid),
  private.reconcile_auth_users(),
  private.reconcile_auth_identities(),
  private.report_identity_anomalies(),
  private.current_profile_id(),
  private.reject_mutation(),
  private.has_course_role(uuid, private.course_membership_role[]),
  private.can_view_profile(uuid),
  private.register_course_definition_release(text, text, text, text),
  private.advance_open_course_offerings_to_release(uuid),
  private.branch_course_offering(text, uuid, text, uuid, timestamptz, timestamptz, text, private.course_membership_verification),
  private.configure_github_course_definition(text, text, text, text, text, text),
  private.provision_live_course_offering(text, text, text, uuid, timestamptz, timestamptz, text, private.course_membership_verification, private.course_offering_status),
  private.add_course_membership(uuid, uuid, private.course_membership_role, uuid, text),
  private.transition_course_membership(uuid, uuid, private.course_membership_role, private.course_membership_status, uuid, text),
  private.transfer_course_ownership(uuid, uuid, uuid, text),
  private.activate_course_membership_from_request(uuid, text),
  private.enqueue_course_repository_provisioning(uuid, uuid),
  private.build_course_repository_name(text, text),
  private.list_external_course_access_to_reconcile(),
  private.record_external_course_access_invitation(uuid, uuid, private.external_invitation_method, text, text),
  private.record_external_course_access_status(uuid, uuid, private.external_course_access_state, text),
  private.record_external_course_access_check_failure(uuid, uuid, text),
  private.record_external_course_access_membership_absence(uuid, uuid),
  private.claim_course_repository_provisioning(integer, uuid, uuid, text),
  private.complete_course_repository_provisioning(uuid, uuid, uuid, text, text, text),
  private.record_course_repository_provisioning_failure(uuid, uuid, uuid, text, boolean),
  public.receive_external_platform_webhook(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name, private.external_webhook_action, jsonb),
  private.claim_external_platform_webhook(private.external_provider_kind),
  private.complete_external_platform_webhook(private.external_provider_kind, private.external_webhook_delivery_id, uuid),
  private.purge_external_platform_webhook_events(interval),
  public.list_available_courses(),
  public.get_my_profile(),
  public.update_my_profile(text),
  public.list_my_courses(),
  public.get_my_course_membership(text),
  private.send_learner_activity_broadcast(uuid, bigint),
  private.record_ready_assignment_activity(),
  private.record_completed_assignment_activity(),
  private.record_ready_repository_activity(),
  private.record_course_access_granted_activity(),
  public.list_my_activity(bigint, integer),
  public.clear_my_activity(bigint),
  public.get_my_learning_workspace(),
  public.list_course_roster(text),
  public.set_course_enrollment_mode(text, public.course_enrollment_mode),
  public.add_course_roster_allowlist_entry(text, public.course_roster_identifier_kind, text),
  private.confirm_external_course_access(uuid, uuid, text, text, text, text, text),
  public.request_course_access(text, text),
  public.get_my_course_repository(text),
  public.request_my_course_repository(text),
  public.list_my_course_access_requests(),
  public.list_course_access_requests(text, public.course_access_request_status, text),
  public.approve_course_access_requests(text, uuid[]),
  public.reject_course_access_requests(text, uuid[], text),
  private.valid_assignment_capabilities(private.assignment_capability[]),
  private.valid_assignment_labels(jsonb),
  private.valid_assignment_semver_range(text),
  private.valid_worker_lease_seconds(integer),
  private.register_assignment_definition(text, text),
  private.register_assignment_version(uuid, text, private.assignment_backend, integer, integer, private.assignment_capability[], jsonb, text),
  private.register_assignment_version_subpart(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind, integer, private.assignment_grading_mode, boolean),
  private.publish_course_release_assignments(uuid, jsonb),
  private.register_worker_host(uuid, name, private.worker_kind, text, uuid),
  private.bind_instance_worker_offering(uuid, uuid),
  private.register_worker_assignment_support(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb),
  private.current_worker_host_id(),
  private.start_worker_process(uuid),
  private.effective_assignment_group_deadline(uuid, uuid, uuid),
  private.effective_assignment_deadline(uuid, uuid, uuid),
  private.publish_course_offering_assignments(text, jsonb),
  public.extend_assignment_group_deadline(text, text, timestamptz, text, text, uuid),
  private.validate_assignment_bookmark_subpart(),
  public.request_assignment_generation(uuid, text, text),
  public.get_my_assignment_generation(uuid),
  public.set_my_assignment_bookmark(text, text, text, text, boolean),
  private.register_assignment_verifier_pepper(uuid),
  private.normalize_assignment_answer(private.assignment_normalizer, text),
  private.assignment_hmac_digest(uuid, text),
  private.assignment_submission_fingerprint(uuid, text, text),
  private.register_shared_assignment_verifier(uuid, text, text, uuid),
  private.assignment_version_satisfies_range(private.assignment_semver, private.assignment_semver_range),
  private.enqueue_assignment_generation_operation(uuid),
  private.enqueue_assignment_operation(uuid, private.assignment_generation_operation_kind),
  private.configure_assignment_instance_capacity(integer, integer, integer, integer, integer),
  private.assignment_generation_instance_prerequisites_complete(uuid),
  private.renew_assignment_instance_provision(uuid, uuid, integer),
  private.claim_assignment_instance_provision(uuid, uuid, integer),
  private.complete_assignment_instance_provision(uuid, uuid, uuid, uuid, text, text, text, integer),
  private.fail_assignment_instance_provision(uuid, uuid, uuid, uuid, text),
  private.cancel_assignment_instance_generation(uuid, text),
  private.assignment_instance_control_result(uuid, uuid),
  private.emit_assignment_instance_cleanup(uuid, integer),
  private.ensure_assignment_instance_cleanup(uuid, integer),
  private.schedule_assignment_instance_cleanup(),
  private.renew_assignment_instance_cleanup(uuid, uuid, integer),
  private.claim_assignment_instance_cleanup(uuid, uuid, integer),
  private.complete_assignment_instance_cleanup(uuid, uuid, uuid, uuid),
  public.get_my_assignment_instance(uuid),
  public.list_my_assignment_instances(text, text),
  public.request_assignment_instance_stop(uuid, text),
  public.request_assignment_instance_restart(uuid, text),
  public.submit_assignment_answer(uuid, text, text, text),
  public.get_my_assignment_progress(text, text),
  public.get_my_course_progress(text),
  public.list_my_assignment_submissions(text, text, timestamptz, uuid, integer),
  public.get_my_assignment_submission(uuid),
  public.review_assignment_submission(text, uuid, boolean, integer, integer, text, text),
  public.list_course_assignment_grades(text, text, bigint, integer),
  public.list_course_assignment_submissions(text, text, timestamptz, uuid, integer),
  public.get_course_assignment_submission(text, uuid),
  private.purge_assignment_submission_answers(integer),
  private.claim_assignment_artifact_build(uuid, uuid, integer),
  private.renew_assignment_artifact_build(uuid, uuid, integer),
  private.register_generated_assignment_verifier(uuid, uuid, text, text, uuid),
  private.complete_assignment_artifact_build(uuid, uuid, text, text),
  private.fail_assignment_artifact_build(uuid, uuid, text)
from public, anon, authenticated, service_role, ainigma_maintenance,
  ainigma_publisher, ainigma_artifact_builder, ainigma_instance_worker;

-- ============================================================================
-- AUTHENTICATED BROWSER API
grant execute on function private.request_auth_user_id() to ainigma_function_owner;
-- This narrowly scoped, non-returning adapter retains the schema-installer
-- owner because the external Realtime schema is not granted to the general
-- application function owner.
grant execute on function private.send_learner_activity_broadcast(uuid, bigint)
  to ainigma_function_owner;
grant execute on function private.current_profile_id() to authenticated;
grant execute on function private.has_course_role(uuid, private.course_membership_role[]) to authenticated;
grant execute on function private.can_view_profile(uuid) to authenticated;
grant execute on function public.add_course_roster_allowlist_entry(text, public.course_roster_identifier_kind, text) to authenticated;
-- ============================================================================
-- GENERAL MAINTENANCE API
grant usage on schema private to ainigma_maintenance;
grant execute on function private.ensure_auth_user_profile(uuid) to ainigma_maintenance;
grant execute on function private.sync_auth_identity(uuid) to ainigma_maintenance;
grant execute on function private.reconcile_auth_users() to ainigma_maintenance;
grant execute on function private.reconcile_auth_identities() to ainigma_maintenance;
grant execute on function private.report_identity_anomalies() to ainigma_maintenance;
grant execute on function private.register_course_definition_release(text, text, text, text) to ainigma_maintenance;
grant execute on function private.advance_open_course_offerings_to_release(uuid) to ainigma_maintenance;
grant execute on function private.branch_course_offering(text, uuid, text, uuid, timestamptz, timestamptz, text, private.course_membership_verification) to ainigma_maintenance;
grant execute on function private.add_course_membership(uuid, uuid, private.course_membership_role, uuid, text) to ainigma_maintenance;
grant execute on function private.transition_course_membership(uuid, uuid, private.course_membership_role, private.course_membership_status, uuid, text) to ainigma_maintenance;
grant execute on function private.transfer_course_ownership(uuid, uuid, uuid, text) to ainigma_maintenance;
grant execute on function private.activate_course_membership_from_request(uuid, text) to ainigma_function_owner, ainigma_maintenance;
grant execute on function private.enqueue_course_repository_provisioning(uuid, uuid) to ainigma_function_owner, ainigma_maintenance;
grant execute on function private.list_external_course_access_to_reconcile() to ainigma_maintenance;
grant execute on function private.record_external_course_access_invitation(uuid, uuid, private.external_invitation_method, text, text) to ainigma_maintenance;
grant execute on function private.record_external_course_access_status(uuid, uuid, private.external_course_access_state, text) to ainigma_maintenance;
grant execute on function private.record_external_course_access_check_failure(uuid, uuid, text) to ainigma_maintenance;
grant execute on function private.record_external_course_access_membership_absence(uuid, uuid) to ainigma_maintenance;
grant execute on function private.claim_course_repository_provisioning(integer, uuid, uuid, text) to ainigma_maintenance;
grant execute on function private.complete_course_repository_provisioning(uuid, uuid, uuid, text, text, text) to ainigma_maintenance;
grant execute on function private.record_course_repository_provisioning_failure(uuid, uuid, uuid, text, boolean) to ainigma_maintenance;
grant execute on function private.confirm_external_course_access(uuid, uuid, text, text, text, text, text) to ainigma_maintenance;
grant execute on function private.register_assignment_verifier_pepper(uuid) to ainigma_maintenance;
grant execute on function private.purge_assignment_submission_answers(integer) to ainigma_maintenance;
grant execute on function private.configure_assignment_instance_capacity(integer, integer, integer, integer, integer) to ainigma_maintenance;
grant usage on schema private to ainigma_publisher;
grant execute on function private.configure_github_course_definition(text, text, text, text, text, text) to ainigma_publisher;
grant execute on function private.provision_live_course_offering(text, text, text, uuid, timestamptz, timestamptz, text, private.course_membership_verification, private.course_offering_status) to ainigma_publisher;
grant execute on function private.register_course_definition_release(text, text, text, text) to ainigma_publisher;
grant execute on function private.register_assignment_definition(text, text) to ainigma_publisher;
grant execute on function private.register_assignment_version(uuid, text, private.assignment_backend, integer, integer, private.assignment_capability[], jsonb, text) to ainigma_publisher;
grant execute on function private.register_assignment_version_subpart(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind, integer, private.assignment_grading_mode, boolean) to ainigma_publisher;
grant execute on function private.publish_course_release_assignments(uuid, jsonb) to ainigma_publisher;
grant execute on function private.publish_course_offering_assignments(text, jsonb) to ainigma_publisher;
grant execute on function private.register_shared_assignment_verifier(uuid, text, text, uuid) to ainigma_publisher;

grant execute on function private.register_worker_host(uuid, name, private.worker_kind, text, uuid) to ainigma_maintenance;
grant execute on function private.bind_instance_worker_offering(uuid, uuid) to ainigma_maintenance;
grant execute on function private.register_worker_assignment_support(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) to ainigma_maintenance;
grant usage on schema private to ainigma_artifact_builder, ainigma_instance_worker;
grant execute on function private.start_worker_process(uuid) to ainigma_artifact_builder, ainigma_instance_worker;
grant execute on function private.validate_assignment_bookmark_subpart() to ainigma_function_owner;
grant execute on function private.normalize_assignment_answer(private.assignment_normalizer, text),
  private.assignment_hmac_digest(uuid, text),
  private.assignment_submission_fingerprint(uuid, text, text),
  private.assignment_version_satisfies_range(private.assignment_semver, private.assignment_semver_range),
  private.enqueue_assignment_generation_operation(uuid),
  private.enqueue_assignment_operation(uuid, private.assignment_generation_operation_kind),
  private.configure_assignment_instance_capacity(integer, integer, integer, integer, integer),
  private.assignment_generation_instance_prerequisites_complete(uuid),
  private.renew_assignment_instance_provision(uuid, uuid, integer),
  private.claim_assignment_instance_provision(uuid, uuid, integer),
  private.complete_assignment_instance_provision(uuid, uuid, uuid, uuid, text, text, text, integer),
  private.fail_assignment_instance_provision(uuid, uuid, uuid, uuid, text),
  private.cancel_assignment_instance_generation(uuid, text),
  private.assignment_instance_control_result(uuid, uuid),
  private.emit_assignment_instance_cleanup(uuid, integer),
  private.ensure_assignment_instance_cleanup(uuid, integer),
  private.schedule_assignment_instance_cleanup(),
  private.renew_assignment_instance_cleanup(uuid, uuid, integer),
  private.claim_assignment_instance_cleanup(uuid, uuid, integer),
  private.complete_assignment_instance_cleanup(uuid, uuid, uuid, uuid),
  public.get_my_assignment_instance(uuid),
  public.list_my_assignment_instances(text, text),
  public.request_assignment_instance_stop(uuid, text),
  public.request_assignment_instance_restart(uuid, text)
to ainigma_function_owner;

grant execute on function
  private.claim_assignment_artifact_build(uuid, uuid, integer),
  private.renew_assignment_artifact_build(uuid, uuid, integer),
  private.register_generated_assignment_verifier(uuid, uuid, text, text, uuid),
  private.complete_assignment_artifact_build(uuid, uuid, text, text),
  private.fail_assignment_artifact_build(uuid, uuid, text)
to ainigma_artifact_builder;

grant execute on function
  private.renew_assignment_instance_provision(uuid, uuid, integer),
  private.claim_assignment_instance_provision(uuid, uuid, integer),
  private.complete_assignment_instance_provision(uuid, uuid, uuid, uuid, text, text, text, integer),
  private.fail_assignment_instance_provision(uuid, uuid, uuid, uuid, text),
  private.renew_assignment_instance_cleanup(uuid, uuid, integer),
  private.claim_assignment_instance_cleanup(uuid, uuid, integer),
  private.complete_assignment_instance_cleanup(uuid, uuid, uuid, uuid)
to ainigma_instance_worker;

-- ============================================================================
-- EXTERNAL PROVISIONING WORKER API
-- This capability role has no direct write access. Deployment creates a
-- separate restricted LOGIN role as its member. The invitation query below
-- needs only these configuration columns; all workflow state is behind the
-- SECURITY DEFINER RPCs above.
grant usage on schema private to ainigma_external_provisioning_worker;
grant execute on function private.list_external_course_access_to_reconcile() to ainigma_external_provisioning_worker;
grant execute on function private.record_external_course_access_status(uuid, uuid, private.external_course_access_state, text) to ainigma_external_provisioning_worker;
grant execute on function private.record_external_course_access_check_failure(uuid, uuid, text) to ainigma_external_provisioning_worker;
grant execute on function private.record_external_course_access_membership_absence(uuid, uuid) to ainigma_external_provisioning_worker;
grant execute on function private.confirm_external_course_access(uuid, uuid, text, text, text, text, text) to ainigma_external_provisioning_worker;
grant execute on function private.claim_course_repository_provisioning(integer, uuid, uuid, text) to ainigma_external_provisioning_worker;
grant execute on function private.complete_course_repository_provisioning(uuid, uuid, uuid, text, text, text) to ainigma_external_provisioning_worker;
grant execute on function private.record_course_repository_provisioning_failure(uuid, uuid, uuid, text, boolean) to ainigma_external_provisioning_worker;
grant execute on function private.purge_external_platform_webhook_events(interval) to ainigma_maintenance;
grant execute on function private.claim_external_platform_webhook(private.external_provider_kind) to ainigma_external_provisioning_worker;
grant execute on function private.complete_external_platform_webhook(private.external_provider_kind, private.external_webhook_delivery_id, uuid) to ainigma_external_provisioning_worker;
-- The invitation workflow validates email-domain overrides against the course
-- configuration before recording an invitation. Keep this as column-level
-- access so adding a configuration column does not expose it automatically.
grant select (id, course_definition_key)
  on table public.courses to ainigma_external_provisioning_worker;
grant select (course_definition_key, email_domain_enforced)
  on table private.course_definition_external_groups
  to ainigma_external_provisioning_worker;
grant select (course_definition_key, domain_suffix)
  on table private.course_definition_external_email_domains
  to ainigma_external_provisioning_worker;

-- The Edge Function calls this public RPC with the service-role key. It is
-- intentionally not part of the browser API; signature validation happens at
-- the Edge boundary before this function accepts an event.
grant execute on function public.receive_external_platform_webhook(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name, private.external_webhook_action, jsonb) to service_role;

-- ============================================================================
-- AUTHENTICATED PUBLIC RPC API
grant execute on function
  public.get_my_profile(),
  public.update_my_profile(text),
  public.list_available_courses(),
  public.list_my_courses(),
  public.get_my_course_membership(text),
  public.list_my_activity(bigint, integer),
  public.clear_my_activity(bigint),
  public.get_my_learning_workspace(),
  public.list_course_roster(text),
  public.request_course_access(text, text),
  public.get_my_course_repository(text),
  public.request_my_course_repository(text),
  public.list_my_course_access_requests()
to authenticated;
grant execute on function public.extend_assignment_group_deadline(text, text, timestamptz, text, text, uuid) to authenticated;
grant execute on function
  public.request_assignment_generation(uuid, text, text),
  public.get_my_assignment_generation(uuid),
  public.set_my_assignment_bookmark(text, text, text, text, boolean),
  public.get_my_assignment_instance(uuid),
  public.list_my_assignment_instances(text, text),
  public.request_assignment_instance_stop(uuid, text),
  public.request_assignment_instance_restart(uuid, text)
to authenticated;
grant execute on function
  public.submit_assignment_answer(uuid, text, text, text),
  public.get_my_assignment_progress(text, text),
  public.get_my_course_progress(text),
  public.list_my_assignment_submissions(text, text, timestamptz, uuid, integer),
  public.get_my_assignment_submission(uuid),
  public.review_assignment_submission(text, uuid, boolean, integer, integer, text, text),
  public.list_course_assignment_grades(text, text, bigint, integer),
  public.list_course_assignment_submissions(text, text, timestamptz, uuid, integer),
  public.get_course_assignment_submission(text, uuid)
to authenticated;
grant execute on function public.list_available_courses() to anon;
grant execute on function
  public.set_course_enrollment_mode(text, public.course_enrollment_mode),
  public.list_course_access_requests(text, public.course_access_request_status, text),
  public.approve_course_access_requests(text, uuid[]),
  public.reject_course_access_requests(text, uuid[], text)
to authenticated;

-- ============================================================================
-- PUBLIC TABLE RLS
-- RLS is already enabled and forced for every public table by the catalog
-- guard above; the following policies define the reviewed browser access.

-- Function-owner policies allow trusted functions to access public relations
-- without recursive browser policies or BYPASSRLS.
create policy profiles_function_owner_access
on public.profiles
for all
to ainigma_function_owner
using (true)
with check (true);

create policy courses_function_owner_access
on public.courses
for all
to ainigma_function_owner
using (true)
with check (true);

-- The provisioning worker reads course rows only for courses with a
-- configured external platform (its direct configuration query).
create policy courses_select_external_provisioning
on public.courses
for select
to ainigma_external_provisioning_worker
using (
  exists (
    select 1
    from private.course_definition_external_groups as organization
    where organization.course_definition_key = courses.course_definition_key
  )
);

create policy course_memberships_function_owner_access
on public.course_memberships
for all
to ainigma_function_owner
using (true)
with check (true);

create policy profiles_select_authorized
on public.profiles
for select
to authenticated
using ((select private.can_view_profile(id)));

create policy profiles_update_own_display_name
on public.profiles
for update
to authenticated
using (id = (select private.current_profile_id()))
with check (id = (select private.current_profile_id()));

create policy courses_select_enrolled
on public.courses
for select
to authenticated
using (
  (
    status = 'published'
    and (select private.has_course_role(id, array['owner', 'instructor', 'learner']::private.course_membership_role[]))
  )
  or (
    status = 'draft'
    and (select private.has_course_role(id, array['owner', 'instructor']::private.course_membership_role[]))
  )
);

create policy course_memberships_select_authorized
on public.course_memberships
for select
to authenticated
using (
  profile_id = (select private.current_profile_id())
  or (select private.has_course_role(course_id, array['owner', 'instructor']::private.course_membership_role[]))
);

-- ============================================================================
-- DIRECT TABLE ACCESS LOCKDOWN
-- The external-platform webhook still has service-only private domain inputs.
-- Browser RPC contract types live in public and require no private access.
grant usage on schema private to service_role;
grant usage on schema public to authenticated;

-- The roster-kind input is a public contract type for the authenticated RPC;
-- it is not needed by anonymous or service-role callers.
revoke all on type public.course_roster_identifier_kind from public, anon, service_role;
grant usage on type public.course_roster_identifier_kind to authenticated;

-- Direct relation access.
-- Browser and service roles use the RPC surface; table access is denied even
-- when a table lives in an exposed schema.
revoke all on public.profiles, public.courses, public.course_memberships
  from public, anon, authenticated, service_role;
revoke all on private.auth_users,
  private.auth_identities,
  private.auth_user_links,
  private.profile_identifiers,
  private.course_membership_events,
  private.course_access_requests,
  private.course_roster_allowlist,
  private.external_course_access,
  private.course_repository_provisioning,
  private.course_announcements,
  private.assignment_definitions,
  private.assignment_versions,
  private.assignment_version_subparts,
  private.course_release_assignments,
  private.assignment_groups,
  private.assignment_group_learner_extensions,
  private.assignment_group_deadline_events,
  private.assignments,
  private.worker_hosts,
  private.worker_assignment_support,
  private.assignment_learner_states,
  private.assignment_generations,
  private.assignment_generation_operations,
  private.assignment_generation_artifacts,
  private.learner_activity_events,
  private.learner_activity_inbox_states,
  private.assignment_instance_capacity,
  private.assignment_instances,
  private.assignment_instance_control_operations,
  private.assignment_bookmarks,
  private.assignment_verifier_peppers,
  private.assignment_verifiers,
  private.assignment_submissions,
  private.assignment_submission_answers,
  private.assignment_grading_events,
  private.assignment_subpart_progress
  from public, anon, authenticated, service_role;
revoke all on sequence private.course_membership_events_id_seq
  from public, anon, authenticated, service_role;
revoke all on sequence private.assignment_group_deadline_events_id_seq
  from public, anon, authenticated, service_role;
revoke all on sequence private.assignment_grading_events_grading_event_id_seq
  from public, anon, authenticated, service_role;
revoke all on sequence private.learner_activity_events_event_id_seq
  from public, anon, authenticated, service_role;

-- Vault is provisioned and owned by Supabase, so its ACLs are not diffed by the
-- declarative schema and a revoke from this file would be a silent no-op: only
-- the grantor or the object owner can remove a grant, and Vault's grants belong
-- to `supabase_admin`. `vault_access.sql` performs the narrowing as that owner.
