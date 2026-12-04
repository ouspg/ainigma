-- Offering-scoped external invitations, group membership reconciliation, and activation.

create table private.external_offering_access (
  offering_id uuid not null references public.offerings (id) on delete restrict,
  profile_id uuid not null references public.profiles (id) on delete restrict,
  access_request_id uuid not null,
  external_group_id private.external_provider_opaque_id,
  external_group_handle private.external_provider_group_handle,
  -- Stable external user ID is authoritative once an email invitation is
  -- accepted. It is absent only before that email identity is confirmed.
  external_user_id private.external_provider_opaque_id,
  -- The handle is the current provider API handle and a cache used for
  -- repository permissions/naming.
  external_user_handle text,
  external_invitation_id private.external_provider_opaque_id,
  invitation_method private.external_invitation_method not null default 'external_user_id',
  invitation_target private.normalized_identifier_value,
  state private.external_offering_access_state not null default 'not_started',
  invited_at timestamptz,
  accepted_at timestamptz,
  last_checked_at timestamptz,
  failure_code text,
  consecutive_membership_absences private.nonnegative_integer not null default 0,
  work_message_id private.queue_message_id,
  primary key (offering_id, profile_id),
  constraint external_offering_access_group_shape_check check (
    (state = 'not_started' and external_group_id is null and external_group_handle is null)
    or (state <> 'not_started' and external_group_id is not null and external_group_handle is not null)
  ),
  constraint external_offering_access_identity_shape_check check (
    external_user_id is not null
    or (invitation_method = 'email' and state <> 'active')
  ),
  constraint external_offering_access_user_handle_check check (
    external_user_handle is null
    or (external_user_handle = btrim(external_user_handle)
      and char_length(external_user_handle) between 1 and 255
      and external_user_handle !~ '[[:space:]]')
  ),
  -- Each state keeps the evidence that reached it: an invitation is dated, an
  -- active row was accepted, and a failure says why.
  constraint external_offering_access_state_evidence_check check (
    (state not in ('invitation_pending', 'sso_required') or invited_at is not null)
    and (state <> 'active' or accepted_at is not null)
    and (state <> 'failed' or failure_code is not null)
    and (external_invitation_id is null or invited_at is not null)
  ),
  constraint external_offering_access_failure_check check (
    failure_code is null or (failure_code = btrim(failure_code) and char_length(failure_code) between 1 and 255)
  ),
  constraint external_offering_access_request_offering_profile_fk foreign key (
    access_request_id,
    offering_id,
    profile_id
  ) references private.offering_access_requests (
    id,
    offering_id,
    requester_profile_id
  ) on delete restrict,
  constraint external_offering_access_repository_identity_unique unique (
    offering_id,
    profile_id,
    access_request_id,
    external_group_id,
    external_group_handle
  )
);

comment on column private.external_offering_access.external_user_id is
  'Stable external provider account ID. It is bound after the invitation is accepted and is the identity key thereafter.';
comment on column private.external_offering_access.external_user_handle is
  'Current provider login or handle cached from verified membership (e.g. GitHub username). It may change and is not an identity key.';
comment on column private.external_offering_access.external_invitation_id is
  'Provider invitation ID for the current invitation attempt; acceptance must match this ID.';

create unique index external_offering_access_request_uidx
  on private.external_offering_access (access_request_id);
create unique index external_offering_access_work_uidx
  on private.external_offering_access (work_message_id);

-- Ordinary approval requires the configured platform's verified stable ID.
-- Email enrollment is explicitly provisioned through the separate manual flow.
create function private.start_external_offering_access(p_request_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_request private.offering_access_requests%rowtype; v_user_id text;
begin
  select * into strict v_request from private.offering_access_requests where id = p_request_id and status = 'approved';
  if v_request.requested_role <> 'participant' then
    raise invalid_parameter_value using message = 'requested_role_not_supported';
  end if;
  select private.unique_active_profile_identifier(v_request.requester_profile_id, 'external_user_id', g.provider_issuer)
    into v_user_id from public.offerings c join private.track_external_groups g
    on g.track_key = c.track_key where c.id = v_request.offering_id;
  if v_user_id is null then raise sqlstate 'PT403' using message = 'external_identity_not_provisioned'; end if;
  insert into private.external_offering_access(offering_id, profile_id, access_request_id, external_user_id)
  values(v_request.offering_id, v_request.requester_profile_id, v_request.id, v_user_id)
  on conflict(offering_id, profile_id) do update set access_request_id = excluded.access_request_id,
    external_user_id = excluded.external_user_id, external_user_handle = null,
    invitation_method = 'external_user_id', invitation_target = null, external_invitation_id = null,
    external_group_id = null, external_group_handle = null, state = 'not_started',
    invited_at = null, accepted_at = null, last_checked_at = null, failure_code = null,
    consecutive_membership_absences = 0
  where external_offering_access.access_request_id <> excluded.access_request_id;
end
$$;

-- Approval and delivery intent commit together. Explicit email workflows can
-- insert an email row; ordinary approval always selects external_user_id.
create function private.schedule_external_invitation()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.state = 'not_started' then
    update private.external_offering_access set work_message_id = private.send_work('offering_invitations', jsonb_build_object(
      'offering_id', new.offering_id, 'profile_id', new.profile_id,
      'provider_kind', (select g.provider_kind from public.offerings c
        join private.track_external_groups g on g.track_key = c.track_key
        where c.id = new.offering_id)))
      where offering_id = new.offering_id and profile_id = new.profile_id;
  end if;
  return new;
end
$$;
create trigger external_invitation_enqueue after insert or update of access_request_id
on private.external_offering_access for each row execute function private.schedule_external_invitation();

create function private.claim_external_invitation(p_provider_kind text, p_offering_id uuid default null, p_profile_id uuid default null)
returns table (offering_id uuid, profile_id uuid, invitation_method text, message_id bigint, receipt integer)
language plpgsql security definer set search_path = '' as $$
declare v_work record; v_access private.external_offering_access%rowtype;
begin
  for i in 1..25 loop
    select * into v_work from private.read_work('offering_invitations', jsonb_strip_nulls(jsonb_build_object(
      'provider_kind', p_provider_kind, 'offering_id', p_offering_id, 'profile_id', p_profile_id)));
    if not found then return; end if;
    -- Match the outcome RPC's queue -> offering -> access lock order.
    perform 1 from public.offerings where id = (v_work.payload->>'offering_id')::uuid for no key update;
    select a.* into v_access from private.external_offering_access a
      join private.offering_access_requests r on r.id = a.access_request_id and r.status = 'approved'
      join public.offerings c on c.id = a.offering_id and c.status = 'published'
      join private.offering_access_settings s on s.offering_id = c.id and s.membership_verification = 'external_membership'
      where a.work_message_id = v_work.message_id
        and a.state in ('not_started', 'failed') and a.external_invitation_id is null
        and not exists (select 1 from public.offering_memberships m where m.offering_id = a.offering_id
          and m.profile_id = a.profile_id and m.status <> 'active'
          and m.created_from_access_request_id = a.access_request_id)
      for update of a;
    if not found then
      perform private.finish_work('offering_invitations', v_work.message_id, v_work.receipt);
      continue;
    end if;
    if v_work.receipt > 8 then
      perform private.record_external_offering_access_status(v_access.offering_id, v_access.profile_id, 'failed', 'invitation_attempts_exhausted');
      perform private.finish_work('offering_invitations', v_work.message_id, v_work.receipt);
      continue;
    end if;
    return query select v_access.offering_id, v_access.profile_id, v_access.invitation_method::text, v_work.message_id, v_work.receipt;
    return;
  end loop;
end
$$;

-- Apply the provider result and acknowledge/defer the delivery atomically.
-- Checking the row's message ID also fences an obsolete approval attempt.
create function private.complete_external_invitation(
  p_offering_id uuid, p_profile_id uuid, p_message_id bigint, p_receipt integer,
  p_invitation_id text, p_member_login text, p_error text, p_retryable boolean
)
returns void language plpgsql security definer set search_path = '' as $$
declare v_access private.external_offering_access%rowtype; v_group record;
begin
  if not private.lock_work('offering_invitations', p_message_id, p_receipt) then return; end if;
  perform 1 from public.offerings where id = p_offering_id for no key update;
  select * into v_access from private.external_offering_access
    where offering_id = p_offering_id and profile_id = p_profile_id for update;
  if not found or v_access.work_message_id is distinct from p_message_id
    or not private.lock_work('offering_invitations', p_message_id, p_receipt) then return; end if;
  if v_access.state in ('active', 'revoked') or exists (
    select 1 from public.offering_memberships where offering_id = p_offering_id and profile_id = p_profile_id and status <> 'active'
      and created_from_access_request_id = v_access.access_request_id
  ) then
    perform private.finish_work('offering_invitations', p_message_id, p_receipt);
    return;
  end if;
  select g.* into strict v_group from public.offerings c
    join private.track_external_groups g on g.track_key = c.track_key where c.id = p_offering_id;
  if p_error is not null then
    perform private.record_external_offering_access_status(p_offering_id, p_profile_id, 'failed', p_error);
  elsif p_member_login is not null then
    perform private.confirm_external_offering_access(p_offering_id, p_profile_id, v_group.external_group_id,
      v_group.external_group_handle, v_access.external_invitation_id, v_access.external_user_id, p_member_login);
  else
    perform private.record_external_offering_access_invitation(p_offering_id, p_profile_id, v_access.invitation_method,
      case when v_access.invitation_method = 'external_user_id' then v_access.external_user_id else v_access.invitation_target end,
      p_invitation_id);
  end if;
  perform private.finish_work('offering_invitations', p_message_id, p_receipt,
    case when p_error is not null and p_retryable and p_receipt < 8 then least(3600, 30 * (2 ^ (p_receipt - 1))::integer) else null end);
end
$$;

-- Return only approved external-access records that a trusted provider worker may
-- reconcile. The stable external user ID is authoritative when present; an
-- email invitation may be reconciled before the provider identity is bound.
create function private.list_external_offering_access_to_reconcile()
returns table (
  offering_id uuid,
  profile_id uuid,
  access_request_id uuid,
  offering_key text,
  provider_kind text,
  provider_issuer private.external_provider_issuer,
  expected_external_group_id private.external_provider_opaque_id,
  expected_external_group_handle private.external_provider_group_handle,
  external_user_id private.external_provider_opaque_id,
  external_user_handle text,
  external_invitation_id private.external_provider_opaque_id,
  external_email private.normalized_identifier_value,
  invitation_method private.external_invitation_method,
  invitation_target private.normalized_identifier_value,
  state private.external_offering_access_state,
  invitation_expired boolean
)
language sql
stable
security definer
set search_path = ''
begin atomic
  select
    access_row.offering_id,
    access_row.profile_id,
    access_row.access_request_id,
    offering.offering_key,
    organization.provider_kind,
    organization.provider_issuer,
    organization.external_group_id,
    organization.external_group_handle,
    access_row.external_user_id,
    access_row.external_user_handle,
    access_row.external_invitation_id,
    email.normalized_value,
    access_row.invitation_method,
    access_row.invitation_target,
    access_row.state,
    coalesce(access_row.invited_at + make_interval(days => organization.invitation_retention_days) <= clock_timestamp(), false)
  from private.external_offering_access as access_row
  join private.offering_access_requests as request_row
    on request_row.id = access_row.access_request_id
   and request_row.offering_id = access_row.offering_id
   and request_row.requester_profile_id = access_row.profile_id
  join public.offerings as offering on offering.id = access_row.offering_id
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  left join lateral (
    select private.unique_active_profile_identifier(
      access_row.profile_id,
      'email',
      organization.provider_issuer
    ) as normalized_value
  ) as email on true
  where request_row.status = 'approved'
    and offering.status = 'published'
    and settings.membership_verification = 'external_membership'
    and access_row.state <> 'revoked'
    and access_row.failure_code is distinct from 'invitation_expired'
    and not exists (select 1 from public.offering_memberships m
      where m.offering_id = access_row.offering_id and m.profile_id = access_row.profile_id
        and m.status <> 'active' and m.created_from_access_request_id = access_row.access_request_id);
end;

-- Record an invitation sent through the configured provider. Email targets are
-- restricted to the institution's approved domains and may be supplied when a
-- profile's verified email is not available yet. Stable external IDs remain
-- tied to the approved profile.
create function private.record_external_offering_access_invitation(
  p_offering_id uuid,
  p_profile_id uuid,
  p_invitation_method private.external_invitation_method,
  p_invitation_target text,
  p_external_invitation_id text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_access private.external_offering_access%rowtype;
  v_expected_target text;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_email_domain text;
  v_email_domain_enforced boolean;
  v_email_domain_allowed boolean;
  v_membership_verification private.offering_membership_verification;
begin
  if p_invitation_method not in ('email', 'external_user_id')
    or p_invitation_target is null
    or p_invitation_target <> btrim(p_invitation_target)
    or char_length(p_invitation_target) not between 1 and 512
    or p_external_invitation_id is null
    or p_external_invitation_id <> btrim(p_external_invitation_id)
    or char_length(p_external_invitation_id) not between 1 and 255
  then
    raise invalid_parameter_value using message = 'invalid_external_invitation_target';
  end if;

  if p_invitation_method = 'email' then
    p_invitation_target := lower(p_invitation_target);
    v_email_domain := split_part(p_invitation_target, '@', 2);
    if p_invitation_target !~ '^[^@[:space:]]+@[^@[:space:]]+$'
      or v_email_domain ~ '(^[.]|[.]$|[.][.])' then
      raise invalid_parameter_value using message = 'email_domain_not_allowed';
    end if;

    select organization.email_domain_enforced,
           exists (
             select 1
             from private.track_external_email_domains as domain
             where domain.track_key = organization.track_key
               and (v_email_domain = domain.domain_suffix
                 or v_email_domain like '%.' || domain.domain_suffix)
           )
    into v_email_domain_enforced, v_email_domain_allowed
    from public.offerings as offering
    join private.track_external_groups as organization
      on organization.track_key = offering.track_key
    where offering.id = p_offering_id;

    if coalesce(v_email_domain_enforced, true)
      and not coalesce(v_email_domain_allowed, false) then
      raise invalid_parameter_value using message = 'email_domain_not_allowed';
    end if;
  end if;

  select settings.membership_verification
  into v_membership_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  where offering.id = p_offering_id
  for no key update of offering;

  if not found then
    raise no_data_found using message = 'offering_not_found';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise object_not_in_prerequisite_state using message = 'external_access_not_required';
  end if;

  select access_row.*
  into v_access
  from private.external_offering_access as access_row
  where access_row.offering_id = p_offering_id
    and access_row.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'external_access_not_started';
  end if;

  perform 1
  from private.offering_access_requests as request_row
  where request_row.id = v_access.access_request_id
    and request_row.offering_id = p_offering_id
    and request_row.requester_profile_id = p_profile_id
    and request_row.status = 'approved';

  if not found then
    raise object_not_in_prerequisite_state using message = 'offering_access_not_approved';
  end if;

  if p_invitation_method <> 'email' then
    v_expected_target := v_access.external_user_id;
    if v_expected_target is null or v_expected_target <> p_invitation_target then
      raise insufficient_privilege using message = 'external_invitation_identity_mismatch';
    end if;
  end if;

  select organization.external_group_id, organization.external_group_handle
  into v_expected_external_group_id, v_expected_external_group_handle
  from public.offerings as offering
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.id = p_offering_id;

  if not found then
    raise no_data_found using message = 'external_group_not_configured';
  end if;

  if v_access.state in ('active', 'revoked') then
    return;
  end if;

  if v_access.state = 'invitation_pending'
    and v_access.external_invitation_id = p_external_invitation_id
    and v_access.invitation_method = p_invitation_method
    and v_access.invitation_target = p_invitation_target
  then
    return;
  end if;

  update private.external_offering_access
  set external_group_id = v_expected_external_group_id,
      external_group_handle = v_expected_external_group_handle,
      external_invitation_id = p_external_invitation_id,
      invitation_method = p_invitation_method,
      invitation_target = p_invitation_target,
      state = 'invitation_pending',
      invited_at = case
        when external_invitation_id is distinct from p_external_invitation_id
          then clock_timestamp()
        else coalesce(invited_at, clock_timestamp())
      end,
      accepted_at = null,
      last_checked_at = clock_timestamp(),
      failure_code = null,
      consecutive_membership_absences = 0
  where offering_id = p_offering_id and profile_id = p_profile_id;
end
$function$;


-- Record that an external invitation was sent or that polling observed a
-- non-active provider state. This never creates local offering membership.
create function private.record_external_offering_access_status(
  p_offering_id uuid,
  p_profile_id uuid,
  p_state private.external_offering_access_state,
  p_failure_code text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_access private.external_offering_access%rowtype;
  v_request private.offering_access_requests%rowtype;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_failure_code text := nullif(btrim(p_failure_code), '');
  v_revoked_role private.offering_membership_role;
begin
  if p_state not in ('invitation_pending', 'sso_required', 'failed', 'revoked') then
    raise invalid_parameter_value using message = 'invalid_external_offering_access_state';
  end if;

  if p_state = 'failed' and v_failure_code is null then
    raise invalid_parameter_value using message = 'external_access_failure_code_required';
  end if;

  perform 1
  from public.offerings as offering
  where offering.id = p_offering_id
  for no key update;

  if not found then
    raise no_data_found using message = 'offering_not_found';
  end if;

  select access_row.*
  into v_access
  from private.external_offering_access as access_row
  where access_row.offering_id = p_offering_id
    and access_row.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'external_access_not_started';
  end if;

  select request_row.*
  into v_request
  from private.offering_access_requests as request_row
  where request_row.id = v_access.access_request_id
    and request_row.offering_id = p_offering_id
    and request_row.requester_profile_id = p_profile_id
    and request_row.status = 'approved';

  if not found then
    raise object_not_in_prerequisite_state using message = 'offering_access_not_approved';
  end if;

  select organization.external_group_id, organization.external_group_handle
  into v_expected_external_group_id, v_expected_external_group_handle
  from public.offerings as offering
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.id = p_offering_id;

  if not found then
    raise no_data_found using message = 'external_group_not_configured';
  end if;

  if v_access.state = 'active' and p_state <> 'revoked' then
    raise object_not_in_prerequisite_state using message = 'active_external_access_requires_confirmation';
  end if;

  if v_access.state = p_state and v_access.failure_code is not distinct from v_failure_code then
    update private.external_offering_access
    set last_checked_at = clock_timestamp()
    where offering_id = p_offering_id and profile_id = p_profile_id;
    return;
  end if;

  update private.external_offering_access
  set external_group_id = v_expected_external_group_id,
      external_group_handle = v_expected_external_group_handle,
      state = p_state,
      invited_at = case
        when p_state in ('invitation_pending', 'sso_required') then coalesce(invited_at, clock_timestamp())
        else invited_at
      end,
      last_checked_at = clock_timestamp(),
      failure_code = v_failure_code
  where offering_id = p_offering_id and profile_id = p_profile_id;

  -- Each revocation is recorded exactly when it happens, so a participant who
  -- returns and lapses again gets a second event.
  if p_state = 'revoked' then
    update public.offering_memberships
    set status = 'revoked',
        revoked_at = clock_timestamp(),
        suspended_at = null,
        revocation_source = 'eligibility_check'
    where offering_id = p_offering_id
      and profile_id = p_profile_id
      and created_from_access_request_id = v_request.id
      and status = 'active'
    returning role into v_revoked_role;

    if found then
      perform private.record_offering_membership_event(
        p_offering_id, p_profile_id, v_revoked_role, 'active', v_revoked_role, 'revoked', null,
        'External provider group membership no longer active'
      );
    end if;
  end if;
end
$function$;

-- Preserve the last confirmed access state when the provider cannot be checked.
-- A transient provider or SSO error must not revoke or downgrade active access.
create function private.record_external_offering_access_check_failure(
  p_offering_id uuid,
  p_profile_id uuid,
  p_failure_code text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_failure_code text := nullif(btrim(p_failure_code), '');
begin
  if v_failure_code is null or char_length(v_failure_code) > 255 then
    raise invalid_parameter_value using message = 'invalid_external_access_failure_code';
  end if;

  update private.external_offering_access as access_row
  set last_checked_at = clock_timestamp(),
      failure_code = v_failure_code
  from private.offering_access_requests as request_row,
       public.offerings as offering
  where access_row.offering_id = p_offering_id
    and access_row.profile_id = p_profile_id
    and request_row.id = access_row.access_request_id
    and request_row.offering_id = access_row.offering_id
    and request_row.requester_profile_id = access_row.profile_id
    and request_row.status = 'approved'
    and offering.id = access_row.offering_id
    and offering.status = 'published'
    and access_row.state <> 'revoked';

  if not found then
    raise no_data_found using message = 'external_access_not_reconcilable';
  end if;
end
$function$;

-- Treat absence from one organization snapshot as inconclusive. Three
-- consecutive complete snapshots must omit an active member before local
-- offering access is revoked.
create function private.record_external_offering_access_membership_absence(
  p_offering_id uuid,
  p_profile_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_absence_count integer;
begin
  perform 1
  from public.offerings as offering
  where offering.id = p_offering_id
    and offering.status = 'published'
  for no key update;

  if not found then
    raise no_data_found using message = 'published_offering_not_found';
  end if;

  update private.external_offering_access as access_row
  set consecutive_membership_absences = access_row.consecutive_membership_absences + 1,
      last_checked_at = clock_timestamp(),
      failure_code = 'external_membership_temporarily_missing'
  from private.offering_access_requests as request_row
  where access_row.offering_id = p_offering_id
    and access_row.profile_id = p_profile_id
    and access_row.state = 'active'
    and request_row.id = access_row.access_request_id
    and request_row.offering_id = access_row.offering_id
    and request_row.requester_profile_id = access_row.profile_id
    and request_row.status = 'approved'
  returning access_row.consecutive_membership_absences into v_absence_count;

  if not found then
    raise no_data_found using message = 'active_external_access_not_reconcilable';
  end if;

  if v_absence_count < 3 then
    return false;
  end if;

  perform private.record_external_offering_access_status(
    p_offering_id,
    p_profile_id,
    'revoked',
    null
  );
  return true;
end
$function$;


-- Called only by the trusted provider integration after it has confirmed the
-- stable user ID is an active membership in the offering organization. An
-- invitation ID is required for invitation-based access, but is null when
-- confirming a participant who was already a member. The username is a current
-- provider API handle, not the identity key.
create function private.confirm_external_offering_access(
  p_offering_id uuid,
  p_profile_id uuid,
  p_external_group_id text,
  p_external_group_handle text,
  p_external_invitation_id text,
  p_external_user_id text,
  p_external_user_handle text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_access private.external_offering_access%rowtype;
  v_request private.offering_access_requests%rowtype;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_provider_issuer text;
  v_membership_verification private.offering_membership_verification;
begin
  if p_external_group_id is null
    or p_external_group_id <> btrim(p_external_group_id)
    or char_length(p_external_group_id) not between 1 and 255
    or p_external_group_handle is null
    or p_external_group_handle <> btrim(p_external_group_handle)
    or char_length(p_external_group_handle) not between 1 and 255
    or (p_external_invitation_id is not null and (
      p_external_invitation_id <> btrim(p_external_invitation_id)
      or char_length(p_external_invitation_id) not between 1 and 255
    ))
    or p_external_user_id is null
    or p_external_user_id <> btrim(p_external_user_id)
    or char_length(p_external_user_id) not between 1 and 255
    or p_external_user_handle is null
    or p_external_user_handle <> btrim(p_external_user_handle)
    or char_length(p_external_user_handle) not between 1 and 255
    or p_external_user_handle ~ '[[:space:]]'
  then
    raise invalid_parameter_value using message = 'invalid_external_membership_identity';
  end if;

  select organization.external_group_id,
         organization.external_group_handle,
         organization.provider_issuer,
         settings.membership_verification
  into v_expected_external_group_id,
       v_expected_external_group_handle,
       v_provider_issuer,
       v_membership_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.id = p_offering_id
    and offering.status = 'published'
  for no key update of offering;

  if not found then
    raise object_not_in_prerequisite_state using message = 'offering_not_reconcilable';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise object_not_in_prerequisite_state using message = 'external_access_not_required';
  end if;

  select access_row.* into v_access
  from private.external_offering_access as access_row
  where access_row.offering_id = p_offering_id and access_row.profile_id = p_profile_id
  for update;

  if not found then raise no_data_found using message = 'external_access_not_started'; end if;

  if v_access.state = 'revoked' then return; end if;

  select request_row.* into v_request
  from private.offering_access_requests as request_row
  where request_row.id = v_access.access_request_id and request_row.status = 'approved';
  if not found then raise object_not_in_prerequisite_state using message = 'offering_access_not_approved'; end if;

  if p_external_group_id is distinct from v_expected_external_group_id
    or p_external_group_handle is distinct from v_expected_external_group_handle
  then
    raise insufficient_privilege using message = 'external_group_mismatch';
  end if;

  if v_access.external_invitation_id is distinct from p_external_invitation_id
  then
    raise insufficient_privilege using message = 'external_invitation_mismatch';
  end if;

  if not exists (
    select 1 from private.profile_identifiers as identifier
    where identifier.profile_id = p_profile_id
      and identifier.kind = 'external_user_id'
      and identifier.issuer = v_provider_issuer
      and identifier.normalized_value = p_external_user_id
      and identifier.revoked_at is null
  ) then
    if v_access.external_user_id is not null
      or v_access.invitation_method <> 'email'
      or p_external_invitation_id is null
    then
      raise insufficient_privilege using message = 'external_identity_mismatch';
    end if;

    if exists (
      select 1
      from private.profile_identifiers as identifier
      where identifier.kind = 'external_user_id'
        and identifier.issuer = v_provider_issuer
        and identifier.scheme_version = 1
        and identifier.normalized_value = p_external_user_id
        and identifier.profile_id <> p_profile_id
        and identifier.revoked_at is null
    ) or exists (
      select 1
      from private.profile_identifiers as identifier
      where identifier.profile_id = p_profile_id
        and identifier.kind = 'external_user_id'
        and identifier.issuer = v_provider_issuer
        and identifier.scheme_version = 1
        and identifier.normalized_value <> p_external_user_id
        and identifier.revoked_at is null
    ) then
      update private.external_offering_access
      set state = 'failed',
          last_checked_at = clock_timestamp(),
          failure_code = 'external_identity_conflict'
      where offering_id = p_offering_id and profile_id = p_profile_id;
      return;
    end if;

    -- Email invitations may discover the provider identity only after
    -- acceptance. The trusted worker has already matched this accepted
    -- invitation ID to p_external_user_id.
    perform private.upsert_verified_identifier(
      p_profile_id,
      'external_user_id',
      v_provider_issuer,
      1,
      p_external_user_id,
      clock_timestamp(),
      null,
      null
    );
  end if;

  update private.profile_identifiers
  set revoked_at = clock_timestamp(),
      last_verified_at = clock_timestamp()
  where profile_id = p_profile_id
    and kind = 'external_user_handle'
    and issuer = v_provider_issuer
    and scheme_version = 1
    and normalized_value <> p_external_user_handle
    and revoked_at is null;

  perform private.upsert_verified_identifier(
    p_profile_id,
    'external_user_handle',
    v_provider_issuer,
    1,
    p_external_user_handle,
    clock_timestamp(),
    null,
    null
  );

  update private.external_offering_access
  set external_group_id = p_external_group_id,
      external_group_handle = v_expected_external_group_handle,
      external_user_id = p_external_user_id,
      external_user_handle = p_external_user_handle,
      state = 'active',
      accepted_at = coalesce(accepted_at, clock_timestamp()),
      last_checked_at = clock_timestamp(),
      failure_code = null,
      consecutive_membership_absences = 0
  where offering_id = p_offering_id and profile_id = p_profile_id;

  perform private.activate_offering_membership_from_request(
    v_request.id,
    case when p_external_invitation_id is null
      then 'Existing platform organization membership confirmed'
      else 'Platform organization invitation and membership confirmed'
    end
  );

end
$function$;
