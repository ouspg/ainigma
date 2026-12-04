-- Explicit access for the teaching module, the reviewed half of its permission
-- model. Every table, view and function starts denied in the generated
-- 98_permission_defaults.sql: RLS forced, no PUBLIC or API-role access,
-- functions owned by ainigma_function_owner. This file grants each role only
-- what it needs on teaching objects; core grants live in the core module.

-- ============================================================================
-- POLICIES FOR ROLES OTHER THAN THE FUNCTION OWNER

create policy track_external_groups_worker_read
on private.track_external_groups
for select to ainigma_external_provisioning_worker
using (true);

create policy track_external_email_domains_worker_read
on private.track_external_email_domains
for select to ainigma_external_provisioning_worker
using (true);

create policy offering_access_requests_maintenance_access on private.offering_access_requests
for all to ainigma_maintenance using (true) with check (true);
create policy offering_roster_allowlist_maintenance_access on private.offering_roster_allowlist
for all to ainigma_maintenance using (true) with check (true);
create policy external_offering_access_maintenance_access on private.external_offering_access
for all to ainigma_maintenance using (true) with check (true);
create policy external_platform_webhook_events_maintenance_access on private.external_platform_webhook_events
for all to ainigma_maintenance using (true) with check (true);
-- Clients may receive only database-originated Broadcast messages on their
-- own Auth-user topic. No INSERT policy is granted, so browser clients cannot
-- publish on these channels.
create policy participant_activity_broadcast_receive
on realtime.messages
for select
to authenticated
using (
  extension = 'broadcast'
  -- Both the joined channel and each message must be the caller's own topic.
  and topic = (select realtime.topic())
  and (select realtime.topic()) = 'user:' || (select auth.uid())::text
);

-- ============================================================================
-- FUNCTION OWNER RELATION ACCESS
-- This NOLOGIN role receives only the relation privileges required by the SECURITY DEFINER functions it owns.
grant select, insert on private.track_external_groups to ainigma_function_owner;
grant select, insert on private.track_external_email_domains to ainigma_function_owner;
grant select, insert, update on private.offering_access_settings to ainigma_function_owner;
grant select, insert, update on private.offering_access_requests to ainigma_function_owner, ainigma_maintenance;
grant select, insert, update on private.offering_roster_allowlist to ainigma_function_owner, ainigma_maintenance;
grant select, insert, update on private.external_offering_access to ainigma_function_owner, ainigma_maintenance;
grant select, insert, update on private.offering_repository_provisioning to ainigma_function_owner;
grant select on private.offering_announcements to ainigma_function_owner;
grant select, insert, update, delete on private.external_platform_webhook_events to ainigma_function_owner;
grant select, insert, update on private.external_platform_webhook_events to ainigma_maintenance;
grant select, insert on private.participant_activity_events to ainigma_function_owner;
grant select, insert, update on private.participant_activity_inbox_states to ainigma_function_owner;
grant usage, select on sequence private.participant_activity_events_event_id_seq to ainigma_function_owner;

-- ============================================================================
-- WORKER AND PUBLISHER API
grant execute on function private.claim_external_invitation(text, uuid, uuid),
  private.complete_external_invitation(uuid, uuid, bigint, integer, text, text, text, boolean)
  to ainigma_external_provisioning_worker;
grant execute on function private.repository_provisioning_identity(uuid, uuid, uuid) to ainigma_external_provisioning_worker;

-- ============================================================================
-- AUTHENTICATED BROWSER API
-- The function owner reaches Realtime only through this installer-owned adapter.
grant execute on function private.send_participant_activity_broadcast(uuid, bigint)
  to ainigma_function_owner;
grant execute on function public.add_offering_roster_allowlist_entry(text, public.offering_roster_identifier_kind, text) to authenticated;
-- ============================================================================
-- GENERAL MAINTENANCE API
grant execute on function private.activate_offering_membership_from_request(uuid, text) to ainigma_function_owner, ainigma_maintenance;
grant execute on function private.enqueue_offering_repository_provisioning(uuid, uuid) to ainigma_function_owner, ainigma_maintenance;
grant execute on function private.list_external_offering_access_to_reconcile() to ainigma_maintenance;
grant execute on function private.record_external_offering_access_invitation(uuid, uuid, private.external_invitation_method, text, text) to ainigma_maintenance;
grant execute on function private.record_external_offering_access_status(uuid, uuid, private.external_offering_access_state, text) to ainigma_maintenance;
grant execute on function private.record_external_offering_access_check_failure(uuid, uuid, text) to ainigma_maintenance;
grant execute on function private.record_external_offering_access_membership_absence(uuid, uuid) to ainigma_maintenance;
grant execute on function private.claim_offering_repository_provisioning(integer, uuid, uuid, text) to ainigma_maintenance;
grant execute on function private.complete_offering_repository_provisioning(uuid, uuid, uuid, text, text, text) to ainigma_maintenance;
grant execute on function private.record_offering_repository_provisioning_failure(uuid, uuid, uuid, text, boolean) to ainigma_maintenance;
grant execute on function private.confirm_external_offering_access(uuid, uuid, text, text, text, text, text) to ainigma_maintenance;
grant execute on function private.configure_github_track(text, text, text, text, text, text) to ainigma_publisher;
grant execute on function private.provision_teaching_offering(text, text, text, uuid, timestamptz, timestamptz, text, private.offering_membership_verification, private.offering_status) to ainigma_publisher;

-- ============================================================================
-- EXTERNAL PROVISIONING WORKER API
-- This capability role has no direct write access. Deployment creates a
-- separate restricted LOGIN role as its member. The invitation query below
-- needs only these configuration columns; all workflow state is behind the
-- SECURITY DEFINER RPCs above.
grant usage on schema private to ainigma_external_provisioning_worker;
grant execute on function private.list_external_offering_access_to_reconcile() to ainigma_external_provisioning_worker;
grant execute on function private.record_external_offering_access_status(uuid, uuid, private.external_offering_access_state, text) to ainigma_external_provisioning_worker;
grant execute on function private.record_external_offering_access_check_failure(uuid, uuid, text) to ainigma_external_provisioning_worker;
grant execute on function private.record_external_offering_access_membership_absence(uuid, uuid) to ainigma_external_provisioning_worker;
grant execute on function private.confirm_external_offering_access(uuid, uuid, text, text, text, text, text) to ainigma_external_provisioning_worker;
grant execute on function private.claim_offering_repository_provisioning(integer, uuid, uuid, text) to ainigma_external_provisioning_worker;
grant execute on function private.complete_offering_repository_provisioning(uuid, uuid, uuid, text, text, text) to ainigma_external_provisioning_worker;
grant execute on function private.record_offering_repository_provisioning_failure(uuid, uuid, uuid, text, boolean) to ainigma_external_provisioning_worker;
grant execute on function private.purge_external_platform_webhook_events(interval) to ainigma_maintenance;
grant execute on function private.claim_external_platform_webhook(private.external_provider_kind) to ainigma_external_provisioning_worker;
grant execute on function private.complete_external_platform_webhook(private.external_provider_kind, private.external_webhook_delivery_id, uuid) to ainigma_external_provisioning_worker;
-- The invitation workflow validates email-domain overrides against the offering
-- configuration before recording an invitation. Keep this as column-level
-- access so adding a configuration column does not expose it automatically.
grant select (id, track_key)
  on table public.offerings to ainigma_external_provisioning_worker;
grant select (track_key, email_domain_enforced)
  on table private.track_external_groups
  to ainigma_external_provisioning_worker;
grant select (track_key, domain_suffix)
  on table private.track_external_email_domains
  to ainigma_external_provisioning_worker;

-- The Edge Function calls this public RPC with the service-role key. It is
-- intentionally not part of the browser API; signature validation happens at
-- the Edge boundary before this function accepts an event.
grant execute on function public.receive_external_platform_webhook(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name, private.external_webhook_action, jsonb) to service_role;

-- ============================================================================
-- AUTHENTICATED PUBLIC RPC API
grant execute on function
  public.list_available_offerings(),
  public.list_my_offerings(),
  public.get_my_offering_membership(text),
  public.get_my_offering_access_state(text),
  public.list_my_activity(bigint, integer),
  public.clear_my_activity(bigint),
  public.get_my_learning_workspace(),
  public.list_offering_roster(text),
  public.request_offering_access(text, text),
  public.get_my_offering_repository(text),
  public.request_my_offering_repository(text),
  public.list_my_offering_access_requests()
to authenticated;
grant execute on function public.list_available_offerings() to anon;
grant execute on function
  public.set_offering_enrollment_mode(text, public.offering_enrollment_mode),
  public.list_offering_access_requests(text, public.offering_access_request_status, text),
  public.approve_offering_access_requests(text, uuid[]),
  public.reject_offering_access_requests(text, uuid[], text)
to authenticated;

-- ============================================================================
-- PUBLIC TABLE RLS
-- The reviewed browser and worker access to public tables.
-- The provisioning worker reads offering rows only for offerings with a
-- configured external platform (its direct configuration query).
create policy offerings_select_external_provisioning
on public.offerings
for select
to ainigma_external_provisioning_worker
using (
  exists (
    select 1
    from private.track_external_groups as organization
    where organization.track_key = offerings.track_key
  )
);

-- ============================================================================
-- SCHEMA, TYPE AND SEQUENCE ACCESS
-- The external-platform webhook still has service-only private domain inputs.
-- Browser RPC contract types live in public and require no private access.
grant usage on schema private to service_role;

-- The roster-kind input is a public contract type for the authenticated RPC;
-- it is not needed by anonymous or service-role callers.
revoke all on type public.offering_roster_identifier_kind from public, anon, service_role;
grant usage on type public.offering_roster_identifier_kind to authenticated;

-- Identity sequences are not in the generated defaults; deny them explicitly.
revoke all on sequence private.participant_activity_events_event_id_seq
  from public, anon, authenticated, service_role;
