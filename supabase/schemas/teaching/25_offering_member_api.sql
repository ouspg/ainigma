-- Authenticated offering discovery, roster, access, and repository self-service RPCs.

-- Published offering metadata is safe to discover before enrollment. This
-- endpoint does not expose membership, repository, or authored content state;
-- the caller still has to request access for the selected offering.
-- Keep this as a SQL function; its quoted body also remains executable when
-- the Supabase CLI generates a migration for a newly created function.
create function public.list_available_offerings()
returns table (
  offering_key text,
  track_key text,
  track_release_id uuid,
  code text,
  enrollment_mode public.offering_enrollment_mode,
  starts_at timestamptz,
  ends_at timestamptz,
  external_url text
)
language sql
stable
security definer
set search_path = ''
as $function$
  select
    offering.offering_key,
    offering.track_key,
    offering.track_release_id,
    offering.code,
    settings.enrollment_mode,
    offering.starts_at,
    offering.ends_at,
    offering.external_url
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  where offering.status = 'published';
$function$;

-- Participants see published or archived memberships; draft offerings remain visible only to active staff.
create function public.list_my_offerings()
returns jsonb
language sql
stable
security definer
set search_path = ''
begin atomic
  select jsonb_build_object(
    'offerings', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', offering.offering_key,
            'track_key', offering.track_key,
            'track_release_id', offering.track_release_id,
            'code', offering.code,
            'offering_status', offering.status,
            'membership_role', membership.role,
            'membership_status', membership.status,
            'starts_at', offering.starts_at,
            'ends_at', offering.ends_at,
            'external_url', offering.external_url,
            'created_at', offering.created_at,
            'updated_at', offering.updated_at
          )
          order by offering.offering_key
        )
        from public.offerings as offering
        join public.offering_memberships as membership
          on membership.offering_id = offering.id
        where membership.profile_id = private.current_profile_id()
          and membership.status = 'active'
          and (
            offering.status in ('published', 'archived')
            or (
              offering.status = 'draft'
              and membership.role in ('owner', 'staff')
            )
          )
      ),
      '[]'::jsonb
    ),
    'inactive_memberships', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', offering.offering_key,
            'track_release_id', offering.track_release_id,
            'offering_status', offering.status,
            'membership_role', membership.role,
            'membership_status', membership.status,
            'created_at', membership.created_at,
            'suspended_at', membership.suspended_at,
            'revoked_at', membership.revoked_at
          )
          order by offering.offering_key
        )
        from public.offerings as offering
        join public.offering_memberships as membership
          on membership.offering_id = offering.id
        where membership.profile_id = private.current_profile_id()
          and not (
            membership.status = 'active'
            and (
              offering.status in ('published', 'archived')
              or (
                offering.status = 'draft'
                and membership.role in ('owner', 'staff')
              )
            )
          )
      ),
      '[]'::jsonb
    )
  );
end;

-- Narrow request preflight; operation RPCs still authorize their own work.
-- Apply the same active-membership visibility rules as list_my_offerings.
create function public.get_my_offering_membership(p_offering_route_key text)
returns table (
  offering_key text,
  track_key text,
  track_release_id uuid
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
begin
  return query
  select offering.offering_key::text, offering.track_key::text, offering.track_release_id
  from public.offerings as offering
  join public.offering_memberships as membership on membership.offering_id = offering.id
  where membership.profile_id = v_profile_id
    and membership.status = 'active'
    and offering.route_key = p_offering_route_key
    and (
      offering.status in ('published', 'archived')
      or (offering.status = 'draft' and membership.role in ('owner', 'staff'))
    );
end
$function$;

-- Roster access intentionally hides whether an unknown or unauthorized offering exists.
create function public.list_offering_roster(p_offering_route_key text)
returns table (
  display_name text,
    role private.offering_membership_role,
  status private.offering_membership_status,
  created_at timestamptz,
  suspended_at timestamptz,
  revoked_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,staff}');

  return query
  select
    profile.display_name,
    membership.role,
    membership.status,
    membership.created_at,
    membership.suspended_at,
    membership.revoked_at
  from public.offering_memberships as membership
  join public.profiles as profile
    on profile.id = membership.profile_id
  where membership.offering_id = v_offering_id
  order by membership.created_at, profile.id;
end
$function$;

-- What a person may do about one offering, decided here for every caller:
-- staff closures first, then the latest request, then whether the offering
-- takes requests at all. Offering visibility is the caller's concern.
create function private.offering_access_state(p_offering_id uuid, p_profile_id uuid)
returns public.offering_access_state
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_offering public.offerings%rowtype;
  v_settings private.offering_access_settings%rowtype;
  v_membership public.offering_memberships%rowtype;
  v_request private.offering_access_requests%rowtype;
begin
  select offering.* into strict v_offering from public.offerings as offering where offering.id = p_offering_id;
  select settings.* into strict v_settings
  from private.offering_access_settings as settings where settings.offering_id = p_offering_id;

  select membership.* into v_membership
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id and membership.profile_id = p_profile_id;

  if v_membership.status = 'active' then
    return 'active'::public.offering_access_state;
  elsif v_membership.status = 'suspended' then
    return 'suspended'::public.offering_access_state;
  elsif v_membership.revocation_source = 'staff' then
    return 'revoked'::public.offering_access_state;
  end if;

  select request_row.* into v_request
  from private.offering_access_requests as request_row
  where request_row.offering_id = p_offering_id and request_row.requester_profile_id = p_profile_id
  order by request_row.requested_at desc
  limit 1;

  if v_request.status = 'pending' then
    return 'pending'::public.offering_access_state;
  end if;

  -- An approved request waits for the external group until that membership
  -- lapses or the invitation expires; then the participant may ask again.
  if v_request.status = 'approved'
    and v_settings.membership_verification = 'external_membership'
    and v_membership.status is distinct from 'revoked'
    and not exists (
      select 1 from private.external_offering_access as access_row
      where access_row.offering_id = p_offering_id and access_row.profile_id = p_profile_id
        and (access_row.state = 'revoked' or access_row.failure_code = 'invitation_expired')
    )
  then
    return 'awaiting_external_access'::public.offering_access_state;
  end if;

  if v_offering.status <> 'published' or v_settings.enrollment_mode = 'closed' then
    return 'enrollment_closed'::public.offering_access_state;
  end if;
  return 'requestable'::public.offering_access_state;
end
$function$;

-- The caller's access state for a offering page. A draft offering exists only
-- for its staff, as in get_my_offering_membership.
create function public.get_my_offering_access_state(p_offering_route_key text)
returns public.offering_access_state
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_offering public.offerings%rowtype;
begin
  select offering.* into v_offering from public.offerings as offering where offering.route_key = p_offering_route_key;
  if v_offering.id is null or (
    v_offering.status = 'draft'
    and not private.has_offering_role(v_offering.id, array['owner', 'staff']::private.offering_membership_role[])
  ) then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;
  return private.offering_access_state(v_offering.id, v_profile_id);
end
$function$;

-- An access request is offering-specific and may auto-approve only from a
-- currently verified allowlist fact. Only a requestable offering takes one.
create function public.request_offering_access(p_offering_route_key text, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_offering public.offerings%rowtype;
  v_settings private.offering_access_settings%rowtype;
  v_state public.offering_access_state;
  v_auto_approved boolean;
  v_request private.offering_access_requests%rowtype;
begin
  if p_reason is not null and (p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000) then
    raise sqlstate 'PT400' using message = 'invalid_request_reason';
  end if;

  select offering.* into v_offering
  from public.offerings as offering
  where offering.route_key = p_offering_route_key
    and offering.status = 'published'
  for no key update of offering;

  if v_offering.id is null then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  select settings.* into strict v_settings
  from private.offering_access_settings as settings where settings.offering_id = v_offering.id;

  v_state := private.offering_access_state(v_offering.id, v_profile_id);
  case v_state
    when 'requestable' then
      null;
    when 'enrollment_closed' then
      raise sqlstate 'PT403' using message = 'offering_enrollment_closed';
    when 'suspended' then
      raise sqlstate 'PT403' using message = 'offering_membership_suspended';
    when 'revoked' then
      raise sqlstate 'PT403' using message = 'offering_membership_revoked';
    when 'active' then
      return jsonb_build_object('state', v_state, 'offering_key', v_offering.offering_key);
    when 'pending', 'awaiting_external_access' then
      return jsonb_build_object(
        'state', v_state,
        'offering_key', v_offering.offering_key,
        'request_id', (
          select request_row.id from private.offering_access_requests as request_row
          where request_row.offering_id = v_offering.id and request_row.requester_profile_id = v_profile_id
          order by request_row.requested_at desc
          limit 1
        )
      );
  end case;

  -- A requestable caller has no membership, or one the external group ended;
  -- a participant whose external access lapsed waits for staff, not the allowlist.
  select
      v_settings.enrollment_mode = 'allowlist_auto'
    and not exists (
      select 1 from public.offering_memberships as membership
      where membership.offering_id = v_offering.id and membership.profile_id = v_profile_id
        and membership.status = 'revoked'
    )
    and not exists (select 1 from private.external_offering_access a where a.offering_id = v_offering.id
      and a.profile_id = v_profile_id and a.state = 'revoked')
    and exists (
      select 1
      from private.offering_roster_allowlist as allowlist
      join private.profile_identifiers as identifier
        on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
       and identifier.issuer = allowlist.identifier_issuer
       and identifier.scheme_version = allowlist.identifier_scheme_version
       and identifier.normalized_value = allowlist.normalized_identifier_value
       and identifier.profile_id = v_profile_id
       and identifier.revoked_at is null
      where allowlist.offering_id = v_offering.id and allowlist.status = 'active'
    )
  into v_auto_approved;

  insert into private.offering_access_requests (
    offering_id,
    requester_profile_id,
    reason,
    status,
    decision_source,
    decided_at
  )
  values (
    v_offering.id,
    v_profile_id,
    nullif(btrim(p_reason), ''),
    case when v_auto_approved then 'approved'::public.offering_access_request_status
         else 'pending'::public.offering_access_request_status end,
    (
      case when v_auto_approved then 'allowlist' else 'owner' end
    )::private.offering_access_decision_source,
    case when v_auto_approved then clock_timestamp() else null end
  )
  returning * into v_request;

  if v_auto_approved then
    if v_settings.membership_verification = 'approval_only' then
      perform private.activate_offering_membership_from_request(
        v_request.id,
        'Offering access request approved from allowlist'
      );

      return jsonb_build_object(
        'state', 'active',
        'offering_key', v_offering.offering_key,
        'request_id', v_request.id
      );
    end if;

    perform private.start_external_offering_access(v_request.id);

    return jsonb_build_object(
      'state', 'awaiting_external_access',
      'offering_key', v_offering.offering_key,
      'request_id', v_request.id
    );
  end if;

  return jsonb_build_object(
    'state', 'pending',
    'offering_key', v_offering.offering_key,
    'request_id', v_request.id
  );
end
$function$;

-- Return only the caller's offering-specific repository state. This read does
-- not create a provisioning job, so offering pages can render an explicit button.
create function public.get_my_offering_repository(p_offering_route_key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_offering_id uuid;
  v_offering_status private.offering_status;
  v_repository_available boolean;
  v_repository private.offering_repository_provisioning%rowtype;
begin
  select
    offering.id,
    offering.status,
    exists (
      select 1
      from private.track_external_groups as external_group
      where external_group.track_key = offering.track_key
    )
  into v_offering_id, v_offering_status, v_repository_available
  from public.offerings as offering
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_profile_id
  where offering.route_key = p_offering_route_key
    and offering.status in ('published', 'archived');

  if v_offering_id is null then
    raise sqlstate 'PT404' using message = 'offering_membership_not_found';
  end if;

  select repository.*
  into v_repository
  from private.offering_repository_provisioning as repository
  where repository.offering_id = v_offering_id
    and repository.profile_id = v_profile_id;

  if not found then
    return jsonb_build_object(
      'offering_key', (select offering.offering_key from public.offerings as offering where offering.id = v_offering_id),
      'state', case
        when v_offering_status = 'published' and v_repository_available then 'not_requested'
        else 'unavailable'
      end
    );
  end if;

  return jsonb_strip_nulls(jsonb_build_object(
    'offering_key', (select offering.offering_key from public.offerings as offering where offering.id = v_offering_id),
    'state', v_repository.state,
    'repository_name', v_repository.repository_name,
    'repository_url', v_repository.external_repository_url,
    'failure_code', v_repository.last_error,
    'requested_at', v_repository.created_at,
    'updated_at', v_repository.updated_at
  ));
end
$function$;

-- Enqueue one optional submissions repository for the authenticated participant.
-- Identity and offering values are derived from the authenticated profile and
-- trusted rows. Repeating the request returns the same durable job.
create function public.request_my_offering_repository(p_offering_route_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_offering_id uuid;
begin
  select offering.id
  into v_offering_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key
  for no key update;

  if v_offering_id is null then
    raise sqlstate 'PT403' using message = 'offering_repository_request_not_allowed';
  end if;

  if not private.enqueue_offering_repository_provisioning(v_offering_id, v_profile_id) then
    raise sqlstate 'PT403' using message = 'offering_repository_request_not_allowed';
  end if;

  return public.get_my_offering_repository(p_offering_route_key);
end
$function$;

-- Reading request history never exposes another profile's application or external-provider state.
create function public.list_my_offering_access_requests()
returns table (
  offering_key text,
  track_key text,
  request_id uuid,
  status public.offering_access_request_status,
  reason text,
  requested_at timestamptz,
  decided_at timestamptz,
  external_access_state private.external_offering_access_state
)
language sql
stable
security definer
set search_path = ''
begin atomic
  select
    offering.offering_key,
    offering.track_key,
    request_row.id,
    request_row.status,
    request_row.reason,
    request_row.requested_at,
    request_row.decided_at,
    access_row.state
  from private.offering_access_requests as request_row
  join public.offerings as offering on offering.id = request_row.offering_id
  left join private.external_offering_access as access_row
    on access_row.access_request_id = request_row.id
  where request_row.requester_profile_id = private.current_profile_id()
  order by request_row.requested_at desc;
end;
