-- Offering membership state, immutable audit events, authorization helpers, and membership operations.

create type private.offering_membership_event_kind as enum (
  'created',
  'transitioned'
);

create table public.offering_memberships (
  offering_id uuid not null references public.offerings (id) on delete restrict,
  profile_id uuid not null references public.profiles (id) on delete restrict,
  role private.offering_membership_role not null,
  status private.offering_membership_status not null default 'active',
  created_at timestamptz not null default clock_timestamp(),
  suspended_at timestamptz,
  revoked_at timestamptz,
  revocation_source private.offering_membership_revocation_source,
  primary key (offering_id, profile_id),
  constraint offering_memberships_status_check check (
    (status = 'active' and suspended_at is null and revoked_at is null and revocation_source is null)
    or (status = 'suspended' and suspended_at is not null and revoked_at is null and revocation_source is null)
    or (status = 'revoked' and revoked_at is not null and revocation_source is not null)
  ),
  constraint offering_memberships_owner_status_check check (
    role <> 'owner' or status = 'active'
  )
);


create index offering_memberships_profile_status_role_idx
  on public.offering_memberships (profile_id, status, role, offering_id);

create index offering_memberships_offering_role_status_idx
  on public.offering_memberships (offering_id, role, status);

create unique index offering_memberships_one_active_owner_uidx
  on public.offering_memberships (offering_id)
  where role = 'owner' and status = 'active';

-- An active participant of an offering: a participant membership that is neither
-- suspended nor revoked, with the access request that admitted it. Every
-- participant-access check joins this view instead of repeating the rule, so no
-- query can forget the status.
create view private.active_participants
with (security_invoker = true)
as
select membership.offering_id, membership.profile_id, membership.created_from_access_request_id
from public.offering_memberships as membership
where membership.role = 'participant'
  and membership.status = 'active';

create table private.offering_membership_events (
  id bigint generated always as identity primary key,
  offering_id uuid not null references public.offerings (id) on delete restrict,
  profile_id uuid not null references public.profiles (id) on delete restrict,
  -- Derived from the previous state, so it can never disagree with it: an
  -- event without one created the membership.
  event_kind private.offering_membership_event_kind generated always as (
    case when previous_role is null then 'created'::private.offering_membership_event_kind
      else 'transitioned'::private.offering_membership_event_kind end
  ) stored,
  previous_role private.offering_membership_role,
  previous_status private.offering_membership_status,
  new_role private.offering_membership_role not null,
  new_status private.offering_membership_status not null,
  actor_profile_id uuid references public.profiles (id) on delete restrict,
  reason private.reason_text not null,
  created_at timestamptz not null default clock_timestamp(),
  constraint offering_membership_events_activity_target_key unique (
    id,
    profile_id,
    offering_id
  ),
  constraint offering_membership_events_previous_state_check check (
    (previous_role is null) = (previous_status is null)
  )
);

create index offering_membership_events_offering_created_idx
  on private.offering_membership_events (offering_id, created_at desc);

create index offering_membership_events_profile_created_idx
  on private.offering_membership_events (profile_id, created_at desc);

-- Membership history is evidence: corrections append a new event instead of rewriting the past.
create function private.reject_mutation()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  raise object_not_in_prerequisite_state using
    message = format('%I.%I is append-only', tg_table_schema, tg_table_name);
end
$function$;
create trigger offering_membership_events_reject_mutation
before update or delete on private.offering_membership_events
for each row execute function private.reject_mutation();

create trigger track_releases_reject_mutation
before update or delete on private.track_releases
for each row execute function private.reject_mutation();

-- Role checks derive the caller internally; null filters deny without requiring an authenticated identity.
-- Membership history is written only here. An event without a previous role
-- and status records a new membership; the table derives its kind.
create function private.record_offering_membership_event(
  p_offering_id uuid,
  p_profile_id uuid,
  p_previous_role private.offering_membership_role,
  p_previous_status private.offering_membership_status,
  p_new_role private.offering_membership_role,
  p_new_status private.offering_membership_status,
  p_actor_profile_id uuid,
  p_reason text
)
returns void
language sql
set search_path = ''
as $function$
  insert into private.offering_membership_events (
    offering_id, profile_id, previous_role, previous_status,
    new_role, new_status, actor_profile_id, reason
  ) values (
    p_offering_id, p_profile_id, p_previous_role, p_previous_status,
    p_new_role, p_new_status, p_actor_profile_id, p_reason
  );
$function$;

create function private.has_offering_role(p_offering_id uuid, p_roles private.offering_membership_role[])
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid;
begin
  if p_offering_id is null or coalesce(cardinality(p_roles), 0) = 0 then
    return false;
  end if;

  v_profile_id := private.current_profile_id();

  return exists (
    select 1
    from public.offering_memberships as membership
    where membership.offering_id = p_offering_id
      and membership.profile_id = v_profile_id
      and membership.status = 'active'
      and membership.role = any (p_roles)
  );
end
$function$;

-- The one place a route key becomes a offering for the caller. An unknown
-- offering and one where the caller holds none of p_roles are the same PT404,
-- so the API never reveals that an offering exists.
create function private.require_offering(
  p_offering_route_key text, p_roles private.offering_membership_role[]
)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
begin
  select offering.id into v_offering_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key;

  if not private.has_offering_role(v_offering_id, p_roles) then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;
  return v_offering_id;
end
$function$;

-- Staff authority is asymmetric: instructors may admit participants, while only owners may add staff.
create function private.add_offering_membership(
  p_offering_id uuid,
  p_profile_id uuid,
  p_role private.offering_membership_role,
  p_actor_profile_id uuid,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor_role private.offering_membership_role;
begin
  if p_role is null or p_role not in ('instructor', 'participant') then
    if p_role = 'owner' then
      raise object_not_in_prerequisite_state using message = 'offering_owner_transfer_required';
    end if;
    raise invalid_parameter_value using message = 'invalid_offering_membership_role';
  end if;

  perform 1 from public.offerings as offering where offering.id = p_offering_id for no key update;
  if not found then
    raise no_data_found using message = 'offering_not_found';
  end if;

  select membership.role
  into v_actor_role
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id
    and membership.profile_id = p_actor_profile_id
    and membership.status = 'active'
  for share;

  if v_actor_role is null
    or (p_role in ('owner', 'instructor') and v_actor_role <> 'owner')
    or (p_role = 'participant' and v_actor_role not in ('owner', 'instructor'))
  then
    raise insufficient_privilege using message = 'offering_membership_admin_required';
  end if;

  insert into public.offering_memberships (offering_id, profile_id, role, status)
  values (p_offering_id, p_profile_id, p_role, 'active');

  perform private.record_offering_membership_event(
    p_offering_id, p_profile_id, null, null, p_role, 'active', p_actor_profile_id, p_reason
  );
end
$function$;

-- Every state change is serialized per offering and records the previous and resulting membership state.
create function private.transition_offering_membership(
  p_offering_id uuid,
  p_profile_id uuid,
  p_new_role private.offering_membership_role,
  p_new_status private.offering_membership_status,
  p_actor_profile_id uuid,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_membership public.offering_memberships%rowtype;
  v_actor_role private.offering_membership_role;
  v_active_owner_count integer;
begin
  if p_new_role is null or p_new_role not in ('owner', 'instructor', 'participant') then
    raise invalid_parameter_value using message = 'invalid_offering_membership_role';
  end if;

  if p_new_role = 'owner' then
    raise object_not_in_prerequisite_state using message = 'offering_owner_transfer_required';
  end if;

  perform 1 from public.offerings as offering where offering.id = p_offering_id for no key update;
  if not found then
    raise no_data_found using message = 'offering_not_found';
  end if;

  select membership.role
  into v_actor_role
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id
    and membership.profile_id = p_actor_profile_id
    and membership.status = 'active'
  for share;

  if v_actor_role is null
    or (
      p_new_role in ('owner', 'instructor')
      and v_actor_role <> 'owner'
    )
    or (
      p_new_role = 'participant'
      and v_actor_role not in ('owner', 'instructor')
    )
  then
    raise insufficient_privilege using message = 'offering_membership_admin_required';
  end if;

  select membership.*
  into v_membership
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id
    and membership.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'offering_membership_not_found';
  end if;

  if v_actor_role = 'instructor' and v_membership.role <> 'participant' then
    raise insufficient_privilege using message = 'offering_staff_admin_required';
  end if;

  -- Revoking a membership the external group already ended still changes it:
  -- the revocation becomes the staff's decision, which a request cannot undo.
  if v_membership.role = p_new_role and v_membership.status = p_new_status
    and (p_new_status <> 'revoked' or v_membership.revocation_source = 'offering_staff')
  then
    return;
  end if;

  if v_membership.role = 'owner'
    and v_membership.status = 'active'
    and (p_new_role <> 'owner' or p_new_status <> 'active')
  then
    select count(*)
    into v_active_owner_count
    from public.offering_memberships as membership
    where membership.offering_id = p_offering_id
      and membership.role = 'owner'
      and membership.status = 'active';

    if v_active_owner_count <= 1 then
      raise object_not_in_prerequisite_state using message = 'offering_requires_active_owner';
    end if;
  end if;

  update public.offering_memberships
  set role = p_new_role,
      status = p_new_status,
      suspended_at = case when p_new_status = 'suspended' then clock_timestamp() else null end,
      revoked_at = case when p_new_status = 'revoked' then clock_timestamp() else null end,
      -- Every caller acts for an active owner or instructor of the offering.
      revocation_source = case when p_new_status = 'revoked' then 'offering_staff'::private.offering_membership_revocation_source end
  where offering_id = p_offering_id
    and profile_id = p_profile_id;

  perform private.record_offering_membership_event(
    p_offering_id, p_profile_id, v_membership.role, v_membership.status,
    p_new_role, p_new_status, p_actor_profile_id, p_reason
  );

  -- Staff closed this person's access, so their open requests get the same
  -- answer; approving every pending request cannot reopen it.
  if p_new_status <> 'active' then
    update private.offering_access_requests as request_row
    set status = 'rejected', decision_source = 'owner', decided_at = clock_timestamp(),
        decided_by = p_actor_profile_id,
        decision_reason = 'Offering membership ' || p_new_status::text || ' by offering staff'
    where request_row.offering_id = p_offering_id
      and request_row.requester_profile_id = p_profile_id
      and request_row.status = 'pending';
  end if;
end
$function$;

-- Ownership transfer preserves exactly one active owner and accepts only an active instructor as successor.
create function private.transfer_offering_ownership(
  p_offering_id uuid,
  p_new_owner_profile_id uuid,
  p_actor_profile_id uuid,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_current_owner_profile_id uuid;
  v_target_membership public.offering_memberships%rowtype;
begin
  if p_offering_id is null or p_new_owner_profile_id is null or p_actor_profile_id is null then
    raise null_value_not_allowed using message = 'offering_ownership_transfer_arguments_required';
  end if;

  if p_reason is null or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000 then
    raise invalid_parameter_value using message = 'invalid_offering_membership_reason';
  end if;

  -- All membership mutations lock the offering row, so ownership changes are
  -- serialized with staff and participant membership changes.
  perform 1
  from public.offerings as offering
  where offering.id = p_offering_id
  for no key update;

  if not found then
    raise no_data_found using message = 'offering_not_found';
  end if;

  select membership.profile_id
  into v_current_owner_profile_id
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id
    and membership.role = 'owner'
    and membership.status = 'active'
  for update;

  if not found then
    raise object_not_in_prerequisite_state using message = 'offering_requires_active_owner';
  end if;

  if p_actor_profile_id <> v_current_owner_profile_id then
    raise insufficient_privilege using message = 'offering_owner_required';
  end if;

  if p_new_owner_profile_id = v_current_owner_profile_id then
    return;
  end if;

  select membership.*
  into v_target_membership
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id
    and membership.profile_id = p_new_owner_profile_id
    and membership.status = 'active'
  for update;

  if not found then
    raise no_data_found using message = 'offering_owner_target_membership_not_found';
  end if;

  if v_target_membership.role <> 'instructor' then
    raise object_not_in_prerequisite_state using message = 'offering_owner_target_must_be_instructor';
  end if;

  -- Demote first so the partial unique index can enforce one active owner
  -- throughout the transaction, then promote the selected instructor.
  update public.offering_memberships
  set role = 'instructor'
  where offering_id = p_offering_id
    and profile_id = v_current_owner_profile_id;

  perform private.record_offering_membership_event(
    p_offering_id, v_current_owner_profile_id, 'owner', 'active', 'instructor', 'active',
    p_actor_profile_id, p_reason
  );

  update public.offering_memberships
  set role = 'owner'
  where offering_id = p_offering_id
    and profile_id = p_new_owner_profile_id;

  perform private.record_offering_membership_event(
    p_offering_id, v_target_membership.profile_id, v_target_membership.role,
    v_target_membership.status, 'owner', 'active', p_actor_profile_id, p_reason
  );
end
$function$;
