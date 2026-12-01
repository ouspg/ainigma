-- Durable external repository provisioning.

-- Durable outbox/state machine for one offering-specific submissions repository
-- per profile. External provider calls happen outside the database transaction.
create type private.repository_provisioning_state as enum (
  'queued',
  'provisioning',
  'retry_wait',
  'ready',
  'blocked'
);

create table private.course_repository_provisioning (
  course_id uuid not null,
  profile_id uuid not null,
  course_definition_key private.course_definition_key not null,
  access_request_id uuid not null,
  external_group_id private.external_provider_opaque_id not null,
  external_group_handle private.external_provider_group_handle not null,
  repository_template_owner private.repository_template_owner not null,
  repository_template_name private.repository_template_name not null,
  repository_name text,
  external_repository_id private.external_provider_opaque_id,
  external_repository_url text,
  state private.repository_provisioning_state not null default 'queued',
  attempt_count private.nonnegative_integer not null default 0,
  lease_token uuid,
  work_message_id private.queue_message_id,
  work_receipt private.positive_integer,
  last_error text,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  primary key (course_id, profile_id),
  constraint course_repository_provisioning_course_definition_fkey foreign key (
    course_id,
    course_definition_key
  ) references public.courses (id, course_definition_key) on delete restrict,
  constraint course_repository_provisioning_repository_target_fkey foreign key (
    course_definition_key,
    external_group_id,
    external_group_handle
  ) references private.course_definition_external_groups (
    course_definition_key,
    external_group_id,
    external_group_handle
  ) on delete restrict,
  constraint course_repository_provisioning_access_request_fkey foreign key (
    access_request_id,
    course_id,
    profile_id
  ) references private.course_access_requests (id, course_id, requester_profile_id) on delete restrict,
  constraint course_repository_provisioning_name_check check (
    repository_name is null
    or (repository_name = btrim(repository_name) and char_length(repository_name) between 1 and 100)
  ),
  constraint course_repository_provisioning_url_check check (
    external_repository_url is null
    or (external_repository_url = btrim(external_repository_url) and char_length(external_repository_url) between 1 and 2048)
  ),
  -- A receipt exists only for a message that was read.
  constraint course_repository_provisioning_work_check check (
    work_receipt is null or work_message_id is not null
  ),
  constraint course_repository_provisioning_lease_check check (
    (state = 'provisioning' and lease_token is not null)
    or (state <> 'provisioning' and lease_token is null)
  ),
  constraint course_repository_provisioning_ready_shape_check check (
    (state = 'ready'
      and repository_name is not null
      and external_repository_id is not null
      and external_repository_url is not null)
    or state <> 'ready'
  ),
  constraint course_repository_provisioning_error_check check (
    (
      state in ('retry_wait', 'blocked')
      and last_error is not null
      and last_error = btrim(last_error)
      and char_length(last_error) between 1 and 1000
    )
    or (state not in ('retry_wait', 'blocked') and last_error is null)
  )
);

comment on table private.course_repository_provisioning is
  'Durable idempotent outbox for one external submissions repository per offering and profile.';
comment on column private.course_repository_provisioning.repository_name is
  'Deterministic offering-specific repository name, normally submissions-<offering_key>-<user_handle>.';
comment on column private.course_repository_provisioning.external_repository_id is
  'Stable provider repository ID; used instead of the mutable repository name for reconciliation.';
comment on column private.course_repository_provisioning.repository_template_owner is
  'Snapshot of the public repository template owner used for this job; it may differ from the target group.';
comment on column private.course_repository_provisioning.repository_template_name is
  'Snapshot of the public repository template name used for this job.';

create function private.schedule_course_repository()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.state = 'ready' then return new; end if;
  update private.course_repository_provisioning set work_message_id = private.send_work('course_repositories', jsonb_build_object(
    'course_id', new.course_id, 'profile_id', new.profile_id,
    'provider_kind', (select provider_kind from private.course_definition_external_groups
                      where course_definition_key = new.course_definition_key)))
    where course_id = new.course_id and profile_id = new.profile_id;
  return new;
end
$$;
create trigger course_repository_enqueue after insert or update of access_request_id on private.course_repository_provisioning
for each row execute function private.schedule_course_repository();

-- Enqueue one repository only after an explicit participant or operator request.
create function private.enqueue_course_repository_provisioning(
  p_course_id uuid,
  p_profile_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_course_definition_key text;
  v_access_request_id uuid;
  v_external_group_id text;
  v_external_group_handle text;
  v_repository_template_owner text;
  v_repository_template_name text;
begin
  select
    course.course_definition_key,
    request_row.id,
    organization.external_group_id,
    organization.external_group_handle,
    organization.repository_template_owner,
    organization.repository_template_name
  into
    v_course_definition_key,
    v_access_request_id,
    v_external_group_id,
    v_external_group_handle,
    v_repository_template_owner,
    v_repository_template_name
  from public.courses as course
  join private.active_participants as membership
    on membership.course_id = course.id
   and membership.profile_id = p_profile_id
  join private.course_access_requests as request_row
    on request_row.course_id = course.id
   and request_row.requester_profile_id = p_profile_id
   and request_row.id = membership.created_from_access_request_id
   and request_row.status = 'approved'
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.id = p_course_id
    and course.status = 'published'
    and (
      course.membership_verification = 'approval_only'
      or exists (
        select 1
        from private.external_course_access as access_row
        where access_row.course_id = course.id
          and access_row.profile_id = p_profile_id
          and access_row.state = 'active'
          and access_row.external_group_id = organization.external_group_id
          and access_row.external_group_handle = organization.external_group_handle
      )
    )
  for no key update of course;

  if v_access_request_id is null then
    return false;
  end if;

  insert into private.course_repository_provisioning (
    course_id,
    profile_id,
    course_definition_key,
    access_request_id,
    external_group_id,
    external_group_handle,
    repository_template_owner,
    repository_template_name
  ) values (
    p_course_id,
    p_profile_id,
    v_course_definition_key,
    v_access_request_id,
    v_external_group_id,
    v_external_group_handle,
    v_repository_template_owner,
    v_repository_template_name
  )
  on conflict (course_id, profile_id) do update
  set access_request_id = excluded.access_request_id,
      state = (
        case when course_repository_provisioning.state = 'ready' then 'ready' else 'queued' end
      )::private.repository_provisioning_state,
      lease_token = null, attempt_count = 0, last_error = null
  -- A new approved request starts over, and so does a job a revocation
  -- blocked once staff restore the membership: the lookup above admits only
  -- active, approved access. Other blocked jobs, such as exhausted ones, stay.
  where course_repository_provisioning.access_request_id <> excluded.access_request_id
    or (course_repository_provisioning.state = 'blocked'
      and course_repository_provisioning.last_error = 'course_membership_revoked');

  return true;
end
$function$;

create unique index course_repository_provisioning_repository_id_uidx
  on private.course_repository_provisioning (external_repository_id)
  where external_repository_id is not null;
create unique index course_repository_provisioning_work_uidx
  on private.course_repository_provisioning (work_message_id);
create unique index course_repository_provisioning_org_name_uidx
  on private.course_repository_provisioning (external_group_id, repository_name)
  where repository_name is not null;
create trigger course_repository_provisioning_set_updated_at
before update on private.course_repository_provisioning
for each row execute function private.set_updated_at();

-- Repository names are part of the worker contract. Keep their deterministic
-- construction in one place so claim retries and future providers use the
-- same bounded name.
create function private.build_course_repository_name(
  p_offering_key text,
  p_user_handle text
)
returns text
language sql
immutable
strict
set search_path = ''
as $function$
  select case
    when char_length('submissions-' || p_offering_key || '-' || p_user_handle) <= 100
      then 'submissions-' || p_offering_key || '-' || p_user_handle
    else 'submissions-' || left(p_offering_key, 58) || '-' ||
      right(encode(extensions.digest(p_offering_key || ':' || p_user_handle, 'sha256'), 'hex'), 8) || '-' ||
      left(p_user_handle, 20)
  end
$function$;

-- Claim repository work with a short lease. A worker may crash after claiming;
-- another worker can retry it after the lease expires.
create function private.claim_course_repository_provisioning(
  p_limit integer default 25,
  p_course_id uuid default null,
  p_profile_id uuid default null,
  p_provider_kind text default null
)
returns table (
  course_id uuid,
  profile_id uuid,
  access_request_id uuid,
  offering_key private.course_offering_key,
  provider_kind text,
  provider_issuer private.external_provider_issuer,
  external_group_id private.external_provider_opaque_id,
  external_group_handle private.external_provider_group_handle,
  repository_template_owner private.repository_template_owner,
  repository_template_name private.repository_template_name,
  repository_name text,
  external_repository_id private.external_provider_opaque_id,
  external_repository_url text,
  external_user_handle text,
  external_user_id private.external_provider_opaque_id,
  lease_token uuid,
  attempt_count private.nonnegative_integer
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_work record;
  v_job private.course_repository_provisioning%rowtype;
  v_context record;
  v_filter jsonb := jsonb_strip_nulls(jsonb_build_object(
    'course_id', p_course_id, 'profile_id', p_profile_id, 'provider_kind', p_provider_kind));
begin
  if p_limit is null or p_limit < 1 or p_limit > 100 then
    raise invalid_parameter_value using message = 'invalid_repository_claim_limit';
  end if;

  for i in 1..p_limit loop
    select * into v_work from private.read_work('course_repositories', v_filter);
    if not found then return; end if;
    select r.* into v_job from private.course_repository_provisioning r
    where r.work_message_id = v_work.message_id for update;
    if not found then
      perform private.finish_work('course_repositories', v_work.message_id, v_work.receipt);
      continue;
    end if;

    select c.offering_key, c.status as course_status, c.membership_verification,
      g.provider_kind, g.provider_issuer,
      m.status as membership_status, a.state as access_state,
      a.failure_code, a.last_checked_at,
      case when c.membership_verification = 'external_membership' then a.external_user_id
        else private.unique_active_profile_identifier(v_job.profile_id, 'external_user_id', g.provider_issuer)
      end as user_id,
      case when c.membership_verification = 'external_membership' then a.external_user_handle
        else private.unique_active_profile_identifier(v_job.profile_id, 'external_user_handle', g.provider_issuer)
      end as user_handle
    into v_context
    from public.courses c
    join private.course_definition_external_groups g on g.course_definition_key = c.course_definition_key
    join private.course_access_requests r on r.id = v_job.access_request_id and r.status = 'approved'
    join public.course_memberships m on m.course_id = c.id and m.profile_id = v_job.profile_id
      and m.created_from_access_request_id = r.id
    left join private.external_course_access a on a.course_id = c.id and a.profile_id = v_job.profile_id
      and a.access_request_id = r.id
      and a.external_group_id = v_job.external_group_id
      and a.external_group_handle = v_job.external_group_handle
    where c.id = v_job.course_id;

    if not found or v_context.membership_status <> 'active' or v_context.course_status <> 'published'
      or (v_context.membership_verification = 'external_membership' and v_context.access_state = 'revoked')
      or v_job.attempt_count >= 8
      or v_job.state in ('ready', 'blocked') then
      if v_job.state not in ('ready', 'blocked') then
        update private.course_repository_provisioning r
        set state = 'blocked', last_error = 'repository_access_or_attempts_exhausted', lease_token = null
        where r.course_id = v_job.course_id and r.profile_id = v_job.profile_id;
      end if;
      perform private.finish_work('course_repositories', v_work.message_id, v_work.receipt);
      continue;
    end if;
    if v_context.user_id is null or v_context.user_handle is null
      or (v_context.membership_verification = 'external_membership' and
        (v_context.access_state is distinct from 'active' or v_context.failure_code is not null
         or v_context.last_checked_at is null
         or v_context.last_checked_at < clock_timestamp() - interval '5 minutes')) then
      -- Waiting for identity/reconciliation is not a provisioning attempt.
      perform private.finish_work('course_repositories', v_work.message_id, v_work.receipt, 30);
      continue;
    end if;

    update private.course_repository_provisioning r
    set state = 'provisioning', lease_token = gen_random_uuid(), work_receipt = v_work.receipt,
      attempt_count = r.attempt_count + 1, last_error = null,
      repository_name = coalesce(
        r.repository_name,
        private.build_course_repository_name(v_context.offering_key, v_context.user_handle)
      )
    where r.course_id = v_job.course_id and r.profile_id = v_job.profile_id
    returning r.* into v_job;

    return query select v_job.course_id, v_job.profile_id, v_job.access_request_id,
      v_context.offering_key, v_context.provider_kind::text, v_context.provider_issuer,
      v_job.external_group_id, v_job.external_group_handle,
      v_job.repository_template_owner, v_job.repository_template_name,
      v_job.repository_name, v_job.external_repository_id, v_job.external_repository_url,
      v_context.user_handle, v_context.user_id::private.external_provider_opaque_id,
      v_job.lease_token, v_job.attempt_count;
  end loop;
end
$function$;

-- Complete a repository job only with the lease that claimed it. Repeating a
-- completion for a repository already marked ready is harmless.
-- Also used immediately before granting provider access: a job claim is not
-- authorization forever. Remote HTTP and local revocation cannot be atomic.
create function private.repository_provisioning_identity(p_course_id uuid, p_profile_id uuid, p_lease_token uuid)
returns text language sql security definer set search_path = ''
begin atomic
  select private.unique_active_profile_identifier(p_profile_id, 'external_user_id', g.provider_issuer)::text
  from private.course_repository_provisioning j
  join public.courses c on c.id = j.course_id and c.status = 'published'
  join private.course_definition_external_groups g on g.course_definition_key = c.course_definition_key
  join public.course_memberships m on m.course_id = j.course_id and m.profile_id = j.profile_id
    and m.status = 'active' and m.created_from_access_request_id = j.access_request_id
  join private.course_access_requests r on r.id = j.access_request_id and r.status = 'approved'
  where j.course_id = p_course_id and j.profile_id = p_profile_id
    and j.state = 'provisioning' and j.lease_token = p_lease_token
    and private.lock_work('course_repositories', j.work_message_id, j.work_receipt)
    and (c.membership_verification = 'approval_only' or exists (
      select 1 from private.external_course_access a where a.course_id = j.course_id and a.profile_id = j.profile_id
        and a.access_request_id = j.access_request_id and a.state = 'active' and a.failure_code is null));
end;

create function private.complete_course_repository_provisioning(
  p_course_id uuid,
  p_profile_id uuid,
  p_lease_token uuid,
  p_external_repository_id text,
  p_repository_name text,
  p_external_repository_url text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_repository private.course_repository_provisioning%rowtype;
begin
  if p_external_repository_id is null
    or p_external_repository_id <> btrim(p_external_repository_id)
    or char_length(p_external_repository_id) not between 1 and 255
    or p_repository_name is null
    or p_repository_name <> btrim(p_repository_name)
    or char_length(p_repository_name) not between 1 and 100
    or p_external_repository_url is null
    or p_external_repository_url <> btrim(p_external_repository_url)
    or char_length(p_external_repository_url) not between 1 and 2048
  then
    raise invalid_parameter_value using message = 'invalid_external_repository';
  end if;

  -- Use the same queue-before-domain lock order as claim.
  perform private.lock_work('course_repositories', r.work_message_id, r.work_receipt)
  from private.course_repository_provisioning r
  where r.course_id = p_course_id and r.profile_id = p_profile_id;

  select repository.*
  into v_repository
  from private.course_repository_provisioning as repository
  where repository.course_id = p_course_id
    and repository.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'repository_provisioning_not_started';
  end if;

  if v_repository.state = 'ready' then
    if v_repository.external_repository_id = p_external_repository_id
      and v_repository.repository_name = p_repository_name
      and v_repository.external_repository_url = p_external_repository_url
    then
      return;
    end if;
    raise object_not_in_prerequisite_state using message = 'repository_already_bound';
  end if;

  if v_repository.state <> 'provisioning'
    or v_repository.lease_token is distinct from p_lease_token
    or not private.lock_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt)
  then
    raise object_not_in_prerequisite_state using message = 'repository_lease_invalid';
  end if;

  if v_repository.repository_name is distinct from p_repository_name then
    raise object_not_in_prerequisite_state using message = 'repository_name_mismatch';
  end if;

  -- A local revocation after claim must not publish a successful result.
  if private.repository_provisioning_identity(p_course_id, p_profile_id, p_lease_token) is null then
    raise object_not_in_prerequisite_state using message = 'course_membership_revoked';
  end if;
  perform private.finish_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt);
  update private.course_repository_provisioning
  set state = 'ready',
      external_repository_id = p_external_repository_id,
      external_repository_url = p_external_repository_url,
      lease_token = null,
      last_error = null,
      updated_at = clock_timestamp()
  where course_id = p_course_id and profile_id = p_profile_id;
end
$function$;

-- Record a bounded worker failure classification. Retryable failures use
-- exponential backoff and eventually become blocked instead of retrying forever.
create function private.record_course_repository_provisioning_failure(
  p_course_id uuid,
  p_profile_id uuid,
  p_lease_token uuid,
  p_error_code text,
  p_retryable boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_repository private.course_repository_provisioning%rowtype;
  v_retry_after_seconds integer;
begin
  if p_error_code is null
    or p_error_code <> btrim(p_error_code)
    or char_length(p_error_code) not between 1 and 255
    or p_retryable is null
  then
    raise invalid_parameter_value using message = 'invalid_repository_failure';
  end if;

  -- Use the same queue-before-domain lock order as claim.
  perform private.lock_work('course_repositories', r.work_message_id, r.work_receipt)
  from private.course_repository_provisioning r
  where r.course_id = p_course_id and r.profile_id = p_profile_id;

  select repository.*
  into v_repository
  from private.course_repository_provisioning as repository
  where repository.course_id = p_course_id
    and repository.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'repository_provisioning_not_started';
  end if;

  if v_repository.state in ('retry_wait', 'blocked')
    and v_repository.last_error = p_error_code
  then
    return;
  end if;

  if v_repository.state <> 'provisioning'
    or v_repository.lease_token is distinct from p_lease_token
    or not private.lock_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt)
  then
    raise object_not_in_prerequisite_state using message = 'repository_lease_invalid';
  end if;

  v_retry_after_seconds := least(
    3600,
    30 * (2 ^ least(greatest(v_repository.attempt_count - 1, 0), 7))::integer
  );

  perform private.finish_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt,
    case when p_retryable and v_repository.attempt_count < 8 then v_retry_after_seconds else null end);
  update private.course_repository_provisioning
  set state = (
        case
          when p_retryable and v_repository.attempt_count < 8 then 'retry_wait'
          else 'blocked'
        end
      )::private.repository_provisioning_state,
      lease_token = null,
      last_error = p_error_code,
      updated_at = clock_timestamp()
  where course_id = p_course_id and profile_id = p_profile_id;
end
$function$;
