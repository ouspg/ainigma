-- Explicit access for the core module, the reviewed half of its permission
-- model. Every table, view and function starts denied in the generated
-- 98_permission_defaults.sql: RLS forced, no PUBLIC or API-role access,
-- functions owned by ainigma_function_owner. This file grants each role only
-- what it needs. Grants for the teaching or range objects live in their module.

-- ============================================================================
-- FUNCTION OWNER RELATION ACCESS
-- This NOLOGIN role receives only the relation privileges required by the SECURITY DEFINER functions it owns.
grant select on private.auth_users, private.auth_identities to ainigma_function_owner;
grant select on private.task_submission_details to ainigma_function_owner;
grant select on private.active_participants to ainigma_function_owner;
grant select on private.task_instance_images to ainigma_function_owner;
grant select, insert on private.managed_offerings, private.managed_participants to ainigma_function_owner;
-- Only historical identifiers are readable. The old payloads cannot be
-- used to deliver an image or to issue a flag.
grant select (vault_secret_id) on private.task_flag_keys to ainigma_function_owner;
grant select (task_version_id) on private.prebuilt_task_images to ainigma_function_owner;
grant select, insert, update, delete on private.managed_ingress_grants to ainigma_function_owner;
grant select, insert, update on public.profiles to ainigma_function_owner;
grant select, insert on private.auth_user_links to ainigma_function_owner;
grant select, insert, update on private.profile_identifiers to ainigma_function_owner;
grant select, insert on private.tracks to ainigma_function_owner;
grant select, insert on private.track_releases to ainigma_function_owner;
grant select on private.track_release_sources to ainigma_function_owner;
grant select, insert, update on public.offerings to ainigma_function_owner;
grant select, insert, update on public.offering_memberships to ainigma_function_owner;
grant select, insert on private.offering_membership_events to ainigma_function_owner;
grant usage, select on sequence private.offering_membership_events_id_seq to ainigma_function_owner;
grant select, insert on private.task_definitions to ainigma_function_owner;
grant select, insert on private.task_versions to ainigma_function_owner;
grant select, insert on private.task_version_stages to ainigma_function_owner;
grant select, insert on private.track_release_tasks to ainigma_function_owner;
grant select, insert, update on private.categories to ainigma_function_owner;
grant select, insert, update on private.category_participant_extensions to ainigma_function_owner;
grant select, insert on private.category_deadline_events to ainigma_function_owner;
grant select, insert, update on private.tasks to ainigma_function_owner;
grant select, insert, update on private.worker_hosts to ainigma_function_owner;
grant select, insert on private.managed_worker_hosts to ainigma_function_owner;
grant select, insert, delete on private.worker_release_registrations to ainigma_function_owner;
grant select on private.managed_track_members to ainigma_function_owner;
grant select, insert, update on private.worker_task_support to ainigma_function_owner;
grant select, insert, update on private.task_participant_states to ainigma_function_owner;
grant select, insert, update on private.task_generations to ainigma_function_owner;
grant select, insert, update on private.task_generation_operations to ainigma_function_owner;
grant select, insert on private.task_generation_artifacts to ainigma_function_owner;
grant select, insert, update on private.task_instance_capacity to ainigma_function_owner;
grant select, insert, update on private.task_instances to ainigma_function_owner;
grant select, insert, update on private.task_instance_control_operations to ainigma_function_owner;
grant select, insert, update on private.task_bookmarks to ainigma_function_owner;
grant select, insert on private.task_verifier_peppers to ainigma_function_owner;
grant select, insert on private.task_verifiers to ainigma_function_owner;
grant select, insert on private.task_submissions to ainigma_function_owner;
grant select, insert on private.task_submission_answers to ainigma_function_owner;
grant delete on private.task_submission_answers to ainigma_function_owner;
grant select, insert on private.task_score_events to ainigma_function_owner;
grant select, insert, update, delete on private.task_stage_progress to ainigma_function_owner;
grant usage, select on sequence private.category_deadline_events_id_seq to ainigma_function_owner;
grant usage, select on sequence private.task_score_events_score_event_id_seq to ainigma_function_owner;

-- Vault ACLs are applied outside the declarative schema, which pg-delta does not
-- diff for Supabase-managed objects: `roles.sql` grants the function-owner read
-- path, and `vault_access.sql` narrows the platform's API-role grants as the
-- Vault owner.

-- ============================================================================
-- WORKER AND PUBLISHER API
grant execute on function private.claim_next_task_work(uuid, text, integer, jsonb), private.get_task_work_input(uuid, uuid)
  to ainigma_artifact_builder, ainigma_instance_worker;
grant execute on function private.get_task_instance_input(uuid, uuid) to ainigma_instance_worker;
grant execute on function private.register_task_generation_output(uuid, uuid, text, text, text, text, text, text, bigint, jsonb)
  to ainigma_artifact_builder;
grant execute on function private.task_download_object_name(uuid, text, text)
  to ainigma_artifact_builder;
grant usage on schema private to ainigma_artifact_storage_uploader;
grant execute on function private.can_upload_task_download_object(text, text)
  to ainigma_artifact_storage_uploader;
grant execute on function private.can_download_task_object(text, text)
  to authenticated;
grant execute on function public.get_my_task_outputs(uuid),
  public.get_my_task_download(uuid, uuid),
  public.get_my_task_workspace_status(uuid)
  to authenticated;
grant select, insert on private.task_generation_outputs to ainigma_function_owner;
grant select, insert, update on private.task_request_limits to ainigma_function_owner;
grant select, insert, update on private.ingress_tickets,
  private.task_ingress_accounting, private.ingress_hosts,
  private.worker_ingress_endpoints, private.ingress_allowed_worker_endpoints,
  private.ingress_sessions to ainigma_function_owner;
grant delete on private.ingress_allowed_worker_endpoints to ainigma_function_owner;
grant select, insert on private.task_ingress_policies to ainigma_function_owner;
grant execute on function private.publish_task_release(text, uuid, jsonb, uuid) to ainigma_publisher;

grant execute on function
  public.get_my_ingress_ticket(),
  public.rotate_my_ingress_ticket(integer),
  public.get_my_ingress_connection_status()
to authenticated;

grant usage on schema private to ainigma_ingress;
grant execute on function
  private.start_ingress_process(uuid),
  private.heartbeat_ingress_process(uuid),
  private.admit_ingress_connection(bytea, uuid, uuid),
  private.admit_managed_ingress_connection(bytea, uuid, uuid, uuid),
  private.renew_ingress_sessions(uuid, jsonb),
  private.close_ingress_sessions(uuid, jsonb)
to ainigma_ingress;

grant execute on function
  private.claim_worker_ingress_session(uuid, uuid),
  private.renew_ingress_sessions(uuid, jsonb),
  private.close_ingress_sessions(uuid, jsonb)
to ainigma_instance_worker;

grant execute on function
  private.backfill_ingress_tickets(uuid, integer),
  private.backfill_task_ingress_policies(uuid, integer),
  private.register_ingress_host(uuid, name, text, bigint),
  private.register_worker_ingress_endpoint(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean),
  private.set_worker_ingress_endpoint_enabled(uuid, uuid, boolean),
  private.bind_ingress_worker_endpoint(uuid, uuid)
to ainigma_maintenance;

grant execute on function private.publish_task_ingress_policy(uuid, jsonb)
to ainigma_publisher;

-- ============================================================================
-- AUTHENTICATED BROWSER API
grant execute on function private.request_auth_user_id() to ainigma_function_owner;
-- ============================================================================
-- GENERAL MAINTENANCE API
grant usage on schema private to ainigma_maintenance;
grant execute on function private.ensure_auth_user_profile(uuid) to ainigma_maintenance;
grant execute on function private.sync_auth_identity(uuid) to ainigma_maintenance;
grant execute on function private.reconcile_auth_users() to ainigma_maintenance;
grant execute on function private.reconcile_auth_identities() to ainigma_maintenance;
grant execute on function private.report_identity_anomalies() to ainigma_maintenance;
grant execute on function private.register_track_release(text, text, text, text) to ainigma_maintenance;
grant execute on function private.advance_open_offerings_to_release(uuid) to ainigma_maintenance;
grant execute on function private.branch_offering(text, uuid, text, uuid, timestamptz, timestamptz, text) to ainigma_maintenance;
grant execute on function private.add_offering_membership(uuid, uuid, private.offering_membership_role, uuid, text) to ainigma_maintenance;
grant execute on function private.transition_offering_membership(uuid, uuid, private.offering_membership_role, private.offering_membership_status, uuid, text) to ainigma_maintenance;
grant execute on function private.transfer_offering_ownership(uuid, uuid, uuid, text) to ainigma_maintenance;
grant execute on function private.register_task_verifier_pepper(uuid) to ainigma_maintenance;
grant execute on function private.purge_task_submission_answers(integer) to ainigma_maintenance;
grant execute on function private.configure_task_instance_capacity(integer, integer, integer, integer, integer) to ainigma_maintenance;
grant usage on schema private to ainigma_publisher;
grant execute on function private.provision_live_offering(text, text, text, uuid, timestamptz, timestamptz, text, private.offering_status) to ainigma_publisher;
grant execute on function private.register_track_release(text, text, text, text) to ainigma_publisher;
grant execute on function private.register_task_definition(text, text) to ainigma_publisher;
grant execute on function private.register_task_version(uuid, text, private.task_backend, integer, integer, private.task_capability[], jsonb, text) to ainigma_publisher;
grant execute on function private.register_task_version_stage(uuid, text, private.task_stage_type, integer, boolean, private.task_normalizer, private.task_verifier_kind, integer, private.task_scoring_mode, boolean) to ainigma_publisher;
grant execute on function private.publish_track_release_tasks(uuid, jsonb) to ainigma_publisher;
grant execute on function private.publish_offering_tasks(text, jsonb) to ainigma_publisher;
grant execute on function private.register_shared_task_verifier(uuid, text, text, uuid) to ainigma_publisher;

grant execute on function private.register_worker_host(uuid, name, private.worker_kind, text, uuid) to ainigma_maintenance;
grant execute on function private.register_managed_worker_host(uuid, name, text, text) to ainigma_maintenance;
grant execute on function private.bind_instance_worker_offering(uuid, uuid) to ainigma_maintenance;
grant execute on function private.register_worker_task_support(uuid, private.task_backend, private.task_capability[], jsonb) to ainigma_maintenance;
grant usage on schema private to ainigma_artifact_builder, ainigma_instance_worker;
grant execute on function private.start_worker_process(uuid) to ainigma_artifact_builder, ainigma_instance_worker;
grant execute on function private.heartbeat_worker_process(uuid) to ainigma_artifact_builder, ainigma_instance_worker;
grant execute on function private.validate_task_bookmark_stage() to ainigma_function_owner;
grant execute on function private.normalize_task_answer(private.task_normalizer, text),
  private.task_hmac_digest(uuid, text),
  private.task_submission_fingerprint(uuid, text, text),
  private.task_version_compatible(private.task_semver, private.task_semver),
  private.enqueue_task_generation_operation(uuid),
  private.enqueue_task_operation(uuid, private.task_generation_operation_kind),
  private.configure_task_instance_capacity(integer, integer, integer, integer, integer),
  private.task_generation_instance_prerequisites_complete(uuid),
  private.renew_task_instance_provision(uuid, uuid, integer),
  private.claim_task_instance_provision(uuid, uuid, integer),
  private.complete_task_instance_provision(uuid, uuid, uuid, uuid, text, text, text, integer),
  private.fail_task_instance_provision(uuid, uuid, uuid, uuid, text),
  private.cancel_task_instance_generation(uuid, text),
  private.task_instance_control_result(uuid, uuid),
  private.emit_task_instance_cleanup(uuid, integer),
  private.ensure_task_instance_cleanup(uuid, integer),
  private.schedule_task_instance_cleanup(),
  private.renew_task_instance_cleanup(uuid, uuid, integer),
  private.claim_task_instance_cleanup(uuid, uuid, integer),
  private.complete_task_instance_cleanup(uuid, uuid, uuid, uuid),
  private.list_ready_task_instances(uuid),
  private.report_task_instance_lost(uuid, uuid, uuid),
  public.get_my_task_instance(uuid),
  public.list_my_task_instances(text, text),
  public.request_task_instance_stop(uuid, text),
  public.request_task_instance_restart(uuid, text)
to ainigma_function_owner;

grant execute on function
  private.claim_task_artifact_build(uuid, uuid, integer),
  private.renew_task_artifact_build(uuid, uuid, integer),
  private.register_generated_task_verifier(uuid, uuid, text, text, uuid),
  private.complete_task_artifact_build(uuid, uuid, text, text),
  private.fail_task_artifact_build(uuid, uuid, text)
to ainigma_artifact_builder;

grant execute on function
  private.renew_task_instance_provision(uuid, uuid, integer),
  private.claim_task_instance_provision(uuid, uuid, integer),
  private.complete_task_instance_provision(uuid, uuid, uuid, uuid, text, text, text, integer),
  private.fail_task_instance_provision(uuid, uuid, uuid, uuid, text),
  private.renew_task_instance_cleanup(uuid, uuid, integer),
  private.claim_task_instance_cleanup(uuid, uuid, integer),
  private.complete_task_instance_cleanup(uuid, uuid, uuid, uuid),
  private.list_ready_task_instances(uuid),
  private.report_task_instance_lost(uuid, uuid, uuid)
to ainigma_instance_worker;

-- ============================================================================
-- AUTHENTICATED PUBLIC RPC API
grant execute on function
  public.get_my_profile(),
  public.update_my_profile(text)
to authenticated;
grant execute on function public.extend_category_deadline(text, text, timestamptz, text, text, uuid) to authenticated;
grant execute on function
  public.request_task_generation(uuid, text, text),
  public.get_my_task_generation(uuid),
  public.set_my_task_bookmark(text, text, text, text, boolean),
  public.get_my_task_instance(uuid),
  public.list_my_task_instances(text, text),
  public.request_task_instance_stop(uuid, text),
  public.request_task_instance_restart(uuid, text)
to authenticated;
grant execute on function
  public.submit_task_answer(uuid, text, text, text),
  public.get_my_task_progress(text, text),
  public.get_my_offering_progress(text),
  public.list_my_task_submissions(text, text, timestamptz, uuid, integer),
  public.get_my_task_submission(uuid),
  public.review_task_submission(text, uuid, boolean, integer, integer, text, text),
  public.list_offering_task_scores(text, text, bigint, integer),
  public.list_offering_task_submissions(text, text, timestamptz, uuid, integer),
  public.get_offering_task_submission(text, uuid)
to authenticated;

-- ============================================================================
-- SCHEMA, TYPE AND SEQUENCE ACCESS
grant usage on schema public to authenticated;

-- Identity sequences are not in the generated defaults; deny them explicitly.
revoke all on sequence private.offering_membership_events_id_seq
  from public, anon, authenticated, service_role;
revoke all on sequence private.category_deadline_events_id_seq
  from public, anon, authenticated, service_role;
revoke all on sequence private.task_score_events_score_event_id_seq
  from public, anon, authenticated, service_role;

-- Vault is provisioned and owned by Supabase, so its ACLs are not diffed by the
-- declarative schema and a revoke from this file would be a silent no-op: only
-- the grantor or the object owner can remove a grant, and Vault's grants belong
-- to `supabase_admin`. `vault_access.sql` performs the narrowing as that owner.
