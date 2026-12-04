-- Authenticated offering administration RPCs.

-- Enrollment policy is mutable offering state, not compiler-authored offering
-- content. Owner and staff membership is checked inside the RPC so the
-- internet-facing client never needs direct table access.
create function public.set_offering_enrollment_mode(
  p_offering_route_key text,
  p_enrollment_mode public.offering_enrollment_mode
)
returns public.offering_enrollment_mode
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
begin
  if p_enrollment_mode is null then
    raise sqlstate 'PT400' using message = 'enrollment_mode_required';
  end if;

  select offering.id
  into v_offering_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key
  for no key update;

  if v_offering_id is null
    or not private.has_offering_role(
      v_offering_id,
      array['owner', 'staff']::private.offering_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  -- The offering row lock above orders this change with access requests.
  update private.offering_access_settings as settings
  set enrollment_mode = p_enrollment_mode
  where settings.offering_id = v_offering_id;

  return p_enrollment_mode;
end
$function$;

-- Staff request review is scoped to one offering and reveals no caller-controlled profile identifiers.
create function public.list_offering_access_requests(
  p_offering_route_key text,
  p_status public.offering_access_request_status default 'pending',
  p_authorization_filter text default null
)
returns table (
  request_id uuid,
  offering_key text,
  display_name text,
  external_user_id text,
  external_user_handle text,
  verified_email text,
  reason text,
  status public.offering_access_request_status,
  authorization_status private.offering_access_authorization_status,
  requested_at timestamptz,
  decided_at timestamptz,
  external_access_state private.external_offering_access_state
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
  v_provider_issuer text;
  v_authorization_filter private.offering_access_authorization_status;
begin
  select offering.id, organization.provider_issuer
  into v_offering_id, v_provider_issuer
  from public.offerings as offering
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.route_key = p_offering_route_key;

  if v_offering_id is null or not private.has_offering_role(v_offering_id, array['owner', 'staff']::private.offering_membership_role[]) then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  if p_authorization_filter is not null then
    begin
      v_authorization_filter := p_authorization_filter::private.offering_access_authorization_status;
    exception
      when invalid_text_representation then
        raise sqlstate 'PT400' using message = 'invalid_authorization_filter';
    end;
  end if;

  return query
  select
    request_row.id,
    offering.offering_key::text,
    profile.display_name,
    private.unique_active_profile_identifier(
      request_row.requester_profile_id,
      'external_user_id',
      v_provider_issuer
    ),
    private.unique_active_profile_identifier(
      request_row.requester_profile_id,
      'external_user_handle',
      v_provider_issuer
    ),
    private.unique_active_profile_identifier(
      request_row.requester_profile_id,
      'email',
      null
    ),
    request_row.reason::text,
    request_row.status,
    authz.status,
    request_row.requested_at,
    request_row.decided_at,
    access_row.state
  from private.offering_access_requests as request_row
  join public.offerings as offering on offering.id = request_row.offering_id
  join public.profiles as profile on profile.id = request_row.requester_profile_id
  left join private.external_offering_access as access_row on access_row.access_request_id = request_row.id
  cross join lateral (
    select case
      when exists (
        select 1
        from private.offering_roster_allowlist as allowlist
        join private.profile_identifiers as identifier
          on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
         and identifier.issuer = allowlist.identifier_issuer
         and identifier.scheme_version = allowlist.identifier_scheme_version
         and identifier.normalized_value = allowlist.normalized_identifier_value
         and identifier.profile_id = request_row.requester_profile_id
         and identifier.revoked_at is null
        where allowlist.offering_id = v_offering_id
          and allowlist.status = 'active'
      ) then 'preauthorized'
      when exists (
        select 1 from private.profile_identifiers as identifier
        where identifier.profile_id = request_row.requester_profile_id
          and identifier.revoked_at is null
      ) then 'not_preauthorized'
      else 'unverified'
    end::private.offering_access_authorization_status as status
  ) as authz
  where request_row.offering_id = v_offering_id
    and request_row.requested_role = 'participant'
    and (p_status is null or request_row.status = p_status)
    and (
      v_authorization_filter is null
      or v_authorization_filter = authz.status
    )
  order by request_row.requested_at;
end
$function$;

-- Offering-staff-managed allowlist entry creation is offering-scoped and repeat-safe.
-- The provider issuer is derived from the offering configuration so a caller
-- cannot add an identifier from another provider namespace. When allowlist
-- auto-enrollment is enabled, matching pending participant requests are approved
-- in the same transaction and enter the normal access workflow.
create function public.add_offering_roster_allowlist_entry(
  p_offering_route_key text,
  p_identifier_kind public.offering_roster_identifier_kind,
  p_identifier_value text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_offering_id uuid;
  v_provider_issuer private.external_provider_issuer;
  v_enrollment_mode public.offering_enrollment_mode;
  v_membership_verification private.offering_membership_verification;
  v_identifier_kind private.offering_roster_identifier_kind;
  v_identifier_value private.normalized_identifier_value;
  v_allowlist_id uuid;
  v_auto_approved_request_ids uuid[] := '{}'::uuid[];
  v_skipped_request_count integer := 0;
  v_pending record;
begin
  if p_identifier_kind is null then
    raise sqlstate 'PT400' using message = 'invalid_allowlist_identifier_kind';
  end if;

  if p_identifier_value is null then
    raise sqlstate 'PT400' using message = 'allowlist_identifier_required';
  end if;

  v_identifier_kind := p_identifier_kind::text::private.offering_roster_identifier_kind;
  v_identifier_value := (
    case when v_identifier_kind::text = 'email'
      then lower(btrim(p_identifier_value))
      else btrim(p_identifier_value)
    end
  )::private.normalized_identifier_value;

  select offering.id,
         organization.provider_issuer,
         settings.enrollment_mode,
         settings.membership_verification
  into v_offering_id,
       v_provider_issuer,
       v_enrollment_mode,
       v_membership_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.route_key = p_offering_route_key
  for no key update of offering;

  if v_offering_id is null
    or not private.has_offering_role(
      v_offering_id,
      array['owner', 'staff']::private.offering_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  insert into private.offering_roster_allowlist (
    offering_id,
    identifier_kind,
    identifier_issuer,
    identifier_scheme_version,
    normalized_identifier_value,
    source,
    imported_by
  )
  values (
    v_offering_id,
    v_identifier_kind,
    v_provider_issuer,
    1,
    v_identifier_value,
    'staff_api',
    v_actor_profile_id
  )
  on conflict (
    offering_id,
    identifier_kind,
    identifier_issuer,
    identifier_scheme_version,
    normalized_identifier_value
  ) where status = 'active' do nothing
  returning id into v_allowlist_id;

  if v_allowlist_id is null then
    select allowlist.id
    into v_allowlist_id
    from private.offering_roster_allowlist as allowlist
    where allowlist.offering_id = v_offering_id
      and allowlist.identifier_kind::private.profile_identifier_kind = v_identifier_kind::private.profile_identifier_kind
      and allowlist.identifier_issuer = v_provider_issuer
      and allowlist.identifier_scheme_version = 1
      and allowlist.normalized_identifier_value = v_identifier_value
      and allowlist.status = 'active';
  end if;

  if v_enrollment_mode = 'allowlist_auto' then
    for v_pending in
      select request_row.id, request_row.requester_profile_id
      from private.offering_access_requests as request_row
      join private.profile_identifiers as identifier
        on identifier.profile_id = request_row.requester_profile_id
       and identifier.kind = v_identifier_kind::private.profile_identifier_kind
       and identifier.issuer = v_provider_issuer
       and identifier.scheme_version = 1
       and identifier.normalized_value = v_identifier_value
       and identifier.revoked_at is null
      where request_row.offering_id = v_offering_id
        and request_row.status = 'pending'
        and request_row.requested_role = 'participant'
      order by request_row.requested_at, request_row.id
      for update of request_row
    loop
      -- External-provider access still requires the stable provider identity.
      -- An email allowlist entry may match a profile before GitHub identity
      -- synchronization has provided that identity; leave that request
      -- pending rather than creating an unusable approved access record.
      if v_membership_verification = 'external_membership'
        and private.unique_active_profile_identifier(
          v_pending.requester_profile_id,
          'external_user_id',
          v_provider_issuer
        ) is null
      then
        v_skipped_request_count := v_skipped_request_count + 1;
        continue;
      end if;

      update private.offering_access_requests as request_row
      set status = 'approved',
          decision_source = 'allowlist',
          decided_at = clock_timestamp(),
          decided_by = null
      where request_row.id = v_pending.id
        and request_row.status = 'pending';

      if v_membership_verification = 'approval_only' then
        perform private.activate_offering_membership_from_request(
          v_pending.id,
          'Offering access request approved from staff-managed allowlist'
        );
      else
        perform private.start_external_offering_access(v_pending.id);
      end if;

      v_auto_approved_request_ids := array_append(
        v_auto_approved_request_ids,
        v_pending.id
      );
    end loop;
  end if;

  return jsonb_build_object(
    'allowlist_entry_id', v_allowlist_id,
    'offering_key', (select offering.offering_key from public.offerings as offering where offering.id = v_offering_id),
    'identifier_kind', v_identifier_kind::text,
    'identifier_issuer', v_provider_issuer::text,
    'identifier_scheme_version', 1,
    'auto_approved_request_ids', to_jsonb(v_auto_approved_request_ids),
    'auto_approved_request_count', cardinality(v_auto_approved_request_ids),
    'skipped_request_count', v_skipped_request_count
  );
end
$function$;

-- Approval is staff-controlled and repeat-safe: only this offering's still-pending
-- requests can transition. Ids of other offerings' requests are ignored, as in
-- rejection, so neither call reveals whether such an id exists.
create function public.approve_offering_access_requests(
  p_offering_route_key text,
  p_request_ids uuid[] default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
  v_actor_profile_id uuid := private.current_profile_id();
  v_count integer;
  v_provider_issuer text;
  v_membership_verification private.offering_membership_verification;
  v_changed_request_ids uuid[];
  v_request_id uuid;
begin
  select offering.id, organization.provider_issuer, settings.membership_verification
  into v_offering_id, v_provider_issuer, v_membership_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.route_key = p_offering_route_key
  for no key update of offering;
  if v_offering_id is null or not private.has_offering_role(v_offering_id, array['owner', 'staff']::private.offering_membership_role[]) then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  if p_request_ids is not null and exists (
    select 1
    from private.offering_access_requests as request_row
    where request_row.id = any (p_request_ids)
      and request_row.offering_id = v_offering_id
      and request_row.status = 'pending'
      and request_row.requested_role <> 'participant'
  ) then
    raise sqlstate 'PT403' using message = 'participant_access_requests_only';
  end if;

  if v_membership_verification = 'external_membership'
    and exists (
    select 1
    from private.offering_access_requests as request_row
    where request_row.offering_id = v_offering_id
      and request_row.status = 'pending'
      and request_row.requested_role = 'participant'
      and (p_request_ids is null or request_row.id = any (p_request_ids))
      and not exists (
        select 1 from private.profile_identifiers as identifier
        where identifier.profile_id = request_row.requester_profile_id
          and identifier.kind = 'external_user_id'
          and identifier.issuer = v_provider_issuer
          and identifier.revoked_at is null
      )
  ) then
    raise sqlstate 'PT403' using message = 'external_identity_not_provisioned';
  end if;

  with selected as (
    select request_row.id
    from private.offering_access_requests as request_row
    where request_row.offering_id = v_offering_id
      and request_row.status = 'pending'
      and request_row.requested_role = 'participant'
      and (p_request_ids is null or request_row.id = any (p_request_ids))
    for update
  ), changed as (
    update private.offering_access_requests as request_row
    set status = 'approved', decided_at = clock_timestamp(), decided_by = v_actor_profile_id
    from selected
    where request_row.id = selected.id
    returning request_row.*
  )
  select coalesce(array_agg(changed.id), '{}'::uuid[])
  into v_changed_request_ids
  from changed;

  v_count := cardinality(v_changed_request_ids);

  if v_membership_verification = 'approval_only' then
    foreach v_request_id in array v_changed_request_ids loop
      perform private.activate_offering_membership_from_request(
        v_request_id,
        'Offering access request approved by offering staff'
      );
    end loop;
  else
    foreach v_request_id in array v_changed_request_ids loop
      perform private.start_external_offering_access(v_request_id);
    end loop;
  end if;

  return v_count;
end
$function$;

-- Rejection shares the same staff-only, pending-only transition boundary as approval.
create function public.reject_offering_access_requests(
  p_offering_route_key text,
  p_request_ids uuid[] default null,
  p_decision_reason text default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
  v_actor_profile_id uuid := private.current_profile_id();
  v_count integer;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,staff}');

  if p_request_ids is not null and exists (
    select 1
    from private.offering_access_requests as request_row
    where request_row.id = any (p_request_ids)
      and request_row.offering_id = v_offering_id
      and request_row.status = 'pending'
      and request_row.requested_role <> 'participant'
  ) then
    raise sqlstate 'PT403' using message = 'participant_access_requests_only';
  end if;

  if char_length(btrim(p_decision_reason)) > 2000 then
    raise sqlstate 'PT400' using message = 'decision_reason_too_long';
  end if;

  update private.offering_access_requests as request_row
  set status = 'rejected', decided_at = clock_timestamp(), decided_by = v_actor_profile_id,
      decision_reason = nullif(btrim(p_decision_reason), '')
  where request_row.offering_id = v_offering_id
    and request_row.status = 'pending'
    and request_row.requested_role = 'participant'
    and (p_request_ids is null or request_row.id = any (p_request_ids));

  get diagnostics v_count = row_count;
  return v_count;
end
$function$;
