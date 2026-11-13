-- Explicit access, the reviewed half of the permission model. Every table,
-- view and function starts denied in the generated 98_permission_defaults.sql:
-- RLS forced, no PUBLIC or API-role access, functions owned by
-- ainigma_function_owner. This file grants each role only what it needs.

-- ============================================================================
-- POLICIES FOR ROLES OTHER THAN THE FUNCTION OWNER

create policy course_definition_external_groups_worker_read
on private.course_definition_external_groups
for select to ainigma_external_provisioning_worker
using (true);

create policy course_definition_external_email_domains_worker_read
on private.course_definition_external_email_domains
for select to ainigma_external_provisioning_worker
using (true);

create policy course_access_requests_maintenance_access on private.course_access_requests
for all to ainigma_maintenance using (true) with check (true);
create policy course_roster_allowlist_maintenance_access on private.course_roster_allowlist
for all to ainigma_maintenance using (true) with check (true);
create policy external_course_access_maintenance_access on private.external_course_access
for all to ainigma_maintenance using (true) with check (true);
create policy course_repository_provisioning_maintenance_access on private.course_repository_provisioning
for all to ainigma_maintenance using (true) with check (true);
create policy external_platform_webhook_events_maintenance_access on private.external_platform_webhook_events
for all to ainigma_maintenance using (true) with check (true);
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
-- WORKER AND PUBLISHER API
grant execute on function private.claim_external_invitation(text, uuid, uuid),
  private.complete_external_invitation(uuid, uuid, bigint, integer, text, text, text, boolean)
  to ainigma_external_provisioning_worker;
grant execute on function private.repository_provisioning_identity(uuid, uuid, uuid) to ainigma_external_provisioning_worker;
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
grant select, insert on private.assignment_generation_outputs to ainigma_function_owner;
grant select, insert, update on private.assignment_request_limits to ainigma_function_owner;
grant select, insert, update on private.learner_challenge_credentials,
  private.assignment_ingress_accounting, private.ingress_hosts,
  private.worker_ingress_endpoints, private.ingress_allowed_worker_endpoints,
  private.challenge_ingress_sessions to ainigma_function_owner;
grant delete on private.ingress_allowed_worker_endpoints to ainigma_function_owner;
grant select, insert on private.assignment_ingress_policies to ainigma_function_owner;
grant execute on function private.publish_assignment_release(text, uuid, jsonb, uuid) to ainigma_publisher;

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
-- AUTHENTICATED BROWSER API
grant execute on function private.request_auth_user_id() to ainigma_function_owner;
-- The function owner reaches Realtime only through this installer-owned adapter.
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
-- The reviewed browser and worker access to public tables.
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
-- SCHEMA, TYPE AND SEQUENCE ACCESS
-- The external-platform webhook still has service-only private domain inputs.
-- Browser RPC contract types live in public and require no private access.
grant usage on schema private to service_role;
grant usage on schema public to authenticated;

-- The roster-kind input is a public contract type for the authenticated RPC;
-- it is not needed by anonymous or service-role callers.
revoke all on type public.course_roster_identifier_kind from public, anon, service_role;
grant usage on type public.course_roster_identifier_kind to authenticated;

-- Identity sequences are not in the generated defaults; deny them explicitly.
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
