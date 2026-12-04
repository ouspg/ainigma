-- Offering access requests and trusted roster allowlists.

create type private.offering_access_decision_source as enum (
  'owner',
  'allowlist'
);

create type private.offering_roster_allowlist_status as enum (
  'active',
  'revoked'
);

-- Roster imports may use only profile identifier kinds that prove enrolment;
-- handles remain provider metadata rather than an allowlist identity.
create domain private.offering_roster_identifier_kind as private.profile_identifier_kind
check (value in ('email', 'external_user_id', 'student_identifier'));

create table private.offering_access_requests (
  id uuid primary key default gen_random_uuid(),
  offering_id uuid not null references public.offerings (id) on delete restrict,
  requester_profile_id uuid not null references public.profiles (id) on delete restrict,
  requested_role private.offering_membership_role not null default 'participant',
  reason private.reason_text,
  status public.offering_access_request_status not null default 'pending',
  decision_source private.offering_access_decision_source not null default 'owner',
  requested_at timestamptz not null default clock_timestamp(),
  decided_at timestamptz,
  decided_by uuid references public.profiles (id) on delete restrict,
  decision_reason private.reason_text,
  constraint offering_access_requests_decision_shape_check check (
    (status in ('pending', 'cancelled') and decided_at is null and decided_by is null)
    or (status = 'approved' and decided_at is not null and (decided_by is not null or decision_source = 'allowlist'))
    or (status = 'rejected' and decided_at is not null and decided_by is not null and decision_source = 'owner')
  ),
  -- Only a rejection records a reason.
  constraint offering_access_requests_decision_reason_check check (
    decision_reason is null or status = 'rejected'
  ),
  constraint offering_access_requests_id_offering_profile_unique
    unique (id, offering_id, requester_profile_id)
);

create unique index offering_access_requests_pending_uidx
  on private.offering_access_requests (offering_id, requester_profile_id)
  where status = 'pending';

create index offering_access_requests_offering_status_idx
  on private.offering_access_requests (offering_id, status, requested_at);

alter table public.offering_memberships
  add column created_from_access_request_id uuid;

alter table public.offering_memberships
  add constraint offering_memberships_access_request_fk
  foreign key (created_from_access_request_id)
  references private.offering_access_requests (id)
  on delete restrict;

create unique index offering_memberships_access_request_uidx
  on public.offering_memberships (created_from_access_request_id)
  where created_from_access_request_id is not null;

-- Staff closed this person's access, so their open requests get the same
-- answer; approving every pending request cannot reopen it. Staff changes
-- always record an actor; a provider revocation records none and leaves the
-- participant free to ask again.
create function private.reject_pending_access_requests()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  update private.offering_access_requests as request_row
  set status = 'rejected', decision_source = 'owner', decided_at = clock_timestamp(),
      decided_by = new.actor_profile_id,
      decision_reason = 'Offering membership ' || new.new_status::text || ' by offering staff'
  where request_row.offering_id = new.offering_id
    and request_row.requester_profile_id = new.profile_id
    and request_row.status = 'pending';
  return null;
end
$function$;

create trigger offering_membership_events_reject_pending_access_requests
after insert on private.offering_membership_events
for each row
when (new.new_status <> 'active' and new.actor_profile_id is not null)
execute function private.reject_pending_access_requests();

create table private.offering_roster_allowlist (
  id uuid primary key default gen_random_uuid(),
  offering_id uuid not null references public.offerings (id) on delete restrict,
  identifier_kind private.offering_roster_identifier_kind not null,
  identifier_issuer private.external_provider_issuer not null,
  identifier_scheme_version private.positive_integer not null,
  normalized_identifier_value private.normalized_identifier_value not null,
  role private.offering_membership_role not null default 'participant',
  source text not null,
  status private.offering_roster_allowlist_status not null default 'active',
  imported_at timestamptz not null default clock_timestamp(),
  imported_by uuid references public.profiles (id) on delete restrict,
  revoked_at timestamptz,
  constraint offering_roster_allowlist_source_check check (
    source = btrim(source) and char_length(source) between 1 and 255
  ),
  constraint offering_roster_allowlist_revoked_shape_check check (
    (status = 'active' and revoked_at is null)
    or (status = 'revoked' and revoked_at is not null)
  )
);

create unique index offering_roster_allowlist_active_uidx
  on private.offering_roster_allowlist (
    offering_id,
    identifier_kind,
    identifier_issuer,
    identifier_scheme_version,
    normalized_identifier_value
  )
  where status = 'active';

create index offering_roster_allowlist_offering_idx
  on private.offering_roster_allowlist (offering_id, status);

-- Activate a participant only from an approved request. Both first-party
-- approval-only access and external-provider confirmation use this helper so
-- the request link and audit event cannot drift between workflows.
create function private.activate_offering_membership_from_request(
  p_access_request_id uuid,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_request private.offering_access_requests%rowtype;
  v_previous public.offering_memberships%rowtype;
begin
  if p_access_request_id is null then
    raise null_value_not_allowed using message = 'access_request_id_required';
  end if;

  if p_reason is null or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000 then
    raise invalid_parameter_value using message = 'invalid_offering_membership_reason';
  end if;

  perform 1
  from public.offerings as offering
  join private.offering_access_requests as request_row
    on request_row.offering_id = offering.id
  where request_row.id = p_access_request_id
  for no key update of offering;

  select request_row.*
  into v_request
  from private.offering_access_requests as request_row
  where request_row.id = p_access_request_id
  for update;

  if not found then
    raise no_data_found using message = 'access_request_not_found';
  end if;

  if v_request.status <> 'approved' then
    raise object_not_in_prerequisite_state using message = 'offering_access_not_approved';
  end if;

  if v_request.requested_role <> 'participant' then
    raise invalid_parameter_value using message = 'requested_role_not_supported';
  end if;

  select * into v_previous from public.offering_memberships
  where offering_id = v_request.offering_id and profile_id = v_request.requester_profile_id for update;

  insert into public.offering_memberships (
    offering_id, profile_id, role, status, created_from_access_request_id
  ) values (
    v_request.offering_id, v_request.requester_profile_id, 'participant', 'active', v_request.id
  )
  on conflict (offering_id, profile_id) do update
  set status = 'active', revoked_at = null, suspended_at = null, revocation_source = null,
      created_from_access_request_id = excluded.created_from_access_request_id
  -- Only a NEW approved request can restore a membership, and only one the
  -- external group ended. Replaying an old GitHub confirmation or approving a
  -- request must never undo offering staff's revocation.
  where offering_memberships.status = 'revoked'
    and offering_memberships.revocation_source = 'eligibility_check'
    and offering_memberships.created_from_access_request_id is distinct from excluded.created_from_access_request_id;

  if not found then
    return;
  end if;

  perform private.record_offering_membership_event(
    v_request.offering_id, v_request.requester_profile_id, v_previous.role, v_previous.status,
    coalesce(v_previous.role, 'participant'), 'active', null, p_reason
  );
end
$function$;
