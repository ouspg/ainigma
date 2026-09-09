SET local check_function_bodies = off;

REVOKE ALL ON FUNCTION "private"."enqueue_course_repository_provisioning"(uuid, uuid) FROM "ainigma_external_provisioning_worker";

DROP INDEX "private"."course_repository_provisioning_claim_idx";

DROP INDEX "private"."external_platform_webhook_claim_idx";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_lease_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_next_attempt_check";

ALTER TABLE "private"."external_platform_webhook_events"
  DROP CONSTRAINT "external_platform_webhook_lease_check";

ALTER TABLE "private"."external_platform_webhook_events"
  DROP CONSTRAINT "external_platform_webhook_next_attempt_check";

DROP FUNCTION "private"."list_external_course_access_to_reconcile"();

ALTER TABLE "private"."course_repository_provisioning"
  DROP COLUMN "lease_expires_at";

ALTER TABLE "private"."course_repository_provisioning"
  DROP COLUMN "next_attempt_at";

ALTER TABLE "private"."external_platform_webhook_events"
  DROP COLUMN "lease_expires_at";

ALTER TABLE "private"."external_platform_webhook_events"
  DROP COLUMN "next_attempt_at";

CREATE EXTENSION "pgmq";

ALTER TABLE "private"."course_definition_external_groups"
  ADD COLUMN "invitation_retention_days" integer NOT NULL DEFAULT 14;

ALTER TABLE "private"."course_repository_provisioning"
  ADD COLUMN "work_message_id" bigint;

ALTER TABLE "private"."course_repository_provisioning"
  ADD COLUMN "work_receipt" integer;

ALTER TABLE "private"."external_course_access"
  ADD COLUMN "work_message_id" bigint;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "work_message_id" bigint;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "work_receipt" integer;

CREATE OR REPLACE FUNCTION private.activate_course_membership_from_request (
  p_access_request_id uuid,
  p_reason            text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_request private.course_access_requests%rowtype;
  v_previous public.course_memberships%rowtype;
begin
  if p_access_request_id is null then
    raise exception using errcode = 'null_value_not_allowed', message = 'access_request_id_required';
  end if;

  if p_reason is null or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000 then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_course_membership_reason';
  end if;

  perform 1
  from public.courses as course
  join private.course_access_requests as request_row
    on request_row.course_id = course.id
  where request_row.id = p_access_request_id
  for update of course;

  select request_row.*
  into v_request
  from private.course_access_requests as request_row
  where request_row.id = p_access_request_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'access_request_not_found';
  end if;

  if v_request.status <> 'approved' then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_access_not_approved';
  end if;

  if v_request.requested_role <> 'learner' then
    raise exception using errcode = 'invalid_parameter_value', message = 'requested_role_not_supported';
  end if;

  select * into v_previous from public.course_memberships
  where course_id = v_request.course_id and profile_id = v_request.requester_profile_id for update;

  insert into public.course_memberships (
    course_id, profile_id, role, status, created_from_access_request_id
  ) values (
    v_request.course_id, v_request.requester_profile_id, 'learner', 'active', v_request.id
  )
  on conflict (course_id, profile_id) do update
  set status = 'active', revoked_at = null, suspended_at = null,
      created_from_access_request_id = excluded.created_from_access_request_id
  -- Only a NEW approved request can restore revoked membership. Replaying an
  -- old GitHub confirmation must never undo an instructor's revocation.
  where course_memberships.status = 'revoked'
    and course_memberships.created_from_access_request_id is distinct from excluded.created_from_access_request_id;

  if not found then
    return;
  end if;

  insert into private.course_membership_events (
    course_id, profile_id, event_kind, previous_role, previous_status,
    new_role, new_status, actor_profile_id, reason
  ) values (
    v_request.course_id,
    v_request.requester_profile_id,
    case when v_previous.profile_id is null then 'created'
      else 'transitioned' end,
    v_previous.role,
    v_previous.status,
    coalesce(v_previous.role, 'learner'),
    'active',
    null,
    p_reason
  );
end
$function$;

CREATE OR REPLACE FUNCTION private.claim_course_repository_provisioning (
  p_limit         integer DEFAULT 25,
  p_course_id     uuid    DEFAULT NULL::uuid,
  p_profile_id    uuid    DEFAULT NULL::uuid,
  p_provider_kind text    DEFAULT NULL::text
)
  RETURNS TABLE (
    course_id                 uuid,
    profile_id                uuid,
    access_request_id         uuid,
    offering_key              text,
    provider_kind             text,
    provider_issuer           text,
    external_group_id         text,
    external_group_handle     text,
    repository_template_owner text,
    repository_template_name  text,
    repository_name           text,
    external_repository_id    text,
    external_repository_url   text,
    external_user_handle      text,
    external_user_id          text,
    lease_token               uuid,
    attempt_count             integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_work record;
  v_job private.course_repository_provisioning%rowtype;
  v_context record;
  v_filter jsonb := jsonb_strip_nulls(jsonb_build_object(
    'course_id', p_course_id, 'profile_id', p_profile_id, 'provider_kind', p_provider_kind));
begin
  if p_limit is null or p_limit < 1 or p_limit > 100 then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_repository_claim_limit';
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
      repository_name = coalesce(r.repository_name,
        case when char_length('submissions-' || v_context.offering_key || '-' || v_context.user_handle) <= 100
          then 'submissions-' || v_context.offering_key || '-' || v_context.user_handle
          else 'submissions-' || left(v_context.offering_key, 58) || '-' ||
            right(md5(v_context.offering_key || ':' || v_context.user_handle), 8) || '-' ||
            left(v_context.user_handle, 20) end)
    where r.course_id = v_job.course_id and r.profile_id = v_job.profile_id
    returning r.* into v_job;

    return query select v_job.course_id, v_job.profile_id, v_job.access_request_id,
      v_context.offering_key, v_context.provider_kind::text, v_context.provider_issuer,
      v_job.external_group_id, v_job.external_group_handle,
      v_job.repository_template_owner, v_job.repository_template_name,
      v_job.repository_name, v_job.external_repository_id, v_job.external_repository_url,
      v_context.user_handle, v_context.user_id, v_job.lease_token, v_job.attempt_count;
  end loop;
end
$function$;

CREATE OR REPLACE FUNCTION private.claim_external_invitation (
  p_provider_kind text,
  p_course_id     uuid DEFAULT NULL::uuid,
  p_profile_id    uuid DEFAULT NULL::uuid
)
  RETURNS TABLE (
    course_id         uuid,
    profile_id        uuid,
    invitation_method text,
    message_id        bigint,
    receipt           integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_work record; v_access private.external_course_access%rowtype;
begin
  for i in 1..25 loop
    select * into v_work from private.read_work('course_invitations', jsonb_strip_nulls(jsonb_build_object(
      'provider_kind', p_provider_kind, 'course_id', p_course_id, 'profile_id', p_profile_id)));
    if not found then return; end if;
    -- Match the outcome RPC's queue -> course -> access lock order.
    perform 1 from public.courses where id = (v_work.payload->>'course_id')::uuid for update;
    select a.* into v_access from private.external_course_access a
      join private.course_access_requests r on r.id = a.access_request_id and r.status = 'approved'
      join public.courses c on c.id = a.course_id and c.status = 'published' and c.membership_verification = 'external_membership'
      where a.work_message_id = v_work.message_id
        and a.state in ('not_started', 'failed') and a.external_invitation_id is null
        and not exists (select 1 from public.course_memberships m where m.course_id = a.course_id
          and m.profile_id = a.profile_id and m.status <> 'active'
          and m.created_from_access_request_id = a.access_request_id)
      for update of a;
    if not found then
      perform private.finish_work('course_invitations', v_work.message_id, v_work.receipt);
      continue;
    end if;
    if v_work.receipt > 8 then
      perform private.record_external_course_access_status(v_access.course_id, v_access.profile_id, 'failed', 'invitation_attempts_exhausted');
      perform private.finish_work('course_invitations', v_work.message_id, v_work.receipt);
      continue;
    end if;
    return query select v_access.course_id, v_access.profile_id, v_access.invitation_method::text, v_work.message_id, v_work.receipt;
    return;
  end loop;
end
$function$;

ALTER FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_external_platform_webhook (
  p_provider_kind private.external_provider_kind
)
  RETURNS TABLE (
    provider_kind text,
    delivery_id   text,
    event_name    text,
    action        text,
    lease_token   uuid,
    attempt_count integer,
    payload       jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_work record;
begin
  if p_provider_kind is null then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_provider_kind';
  end if;
  for i in 1..25 loop
    select * into v_work from private.read_work('external_webhooks',
      jsonb_build_object('provider_kind', p_provider_kind));
    if not found then return; end if;
    if v_work.receipt > 8 then
      update private.external_platform_webhook_events w
      set state = 'blocked', lease_token = null, last_error = 'webhook_attempts_exhausted'
      where w.work_message_id = v_work.message_id;
      perform private.finish_work('external_webhooks', v_work.message_id, v_work.receipt);
      continue;
    end if;
    return query update private.external_platform_webhook_events w
      set state = 'processing', lease_token = gen_random_uuid(),
          attempt_count = v_work.receipt, work_receipt = v_work.receipt
      where w.work_message_id = v_work.message_id
      returning w.provider_kind::text, w.delivery_id::text, w.event_name::text,
        w.action::text, w.lease_token, w.attempt_count, w.payload;
    if found then return; end if;
    perform private.finish_work('external_webhooks', v_work.message_id, v_work.receipt);
  end loop;
end
$function$;

CREATE OR REPLACE FUNCTION private.complete_course_repository_provisioning (
  p_course_id               uuid,
  p_profile_id              uuid,
  p_lease_token             uuid,
  p_external_repository_id  text,
  p_repository_name         text,
  p_external_repository_url text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_repository';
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
    raise exception using errcode = 'no_data_found', message = 'repository_provisioning_not_started';
  end if;

  if v_repository.state = 'ready' then
    if v_repository.external_repository_id = p_external_repository_id
      and v_repository.repository_name = p_repository_name
      and v_repository.external_repository_url = p_external_repository_url
    then
      return;
    end if;
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'repository_already_bound';
  end if;

  if v_repository.state <> 'provisioning'
    or v_repository.lease_token is distinct from p_lease_token
    or not private.lock_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt)
  then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'repository_lease_invalid';
  end if;

  if v_repository.repository_name is distinct from p_repository_name then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'repository_name_mismatch';
  end if;

  -- A local revocation after claim must not publish a successful result.
  if private.repository_provisioning_identity(p_course_id, p_profile_id, p_lease_token) is null then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_membership_revoked';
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

CREATE OR REPLACE FUNCTION private.complete_external_invitation (
  p_course_id     uuid,
  p_profile_id    uuid,
  p_message_id    bigint,
  p_receipt       integer,
  p_invitation_id text,
  p_member_login  text,
  p_error         text,
  p_retryable     boolean
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_access private.external_course_access%rowtype; v_group record;
begin
  if not private.lock_work('course_invitations', p_message_id, p_receipt) then return; end if;
  perform 1 from public.courses where id = p_course_id for update;
  select * into v_access from private.external_course_access
    where course_id = p_course_id and profile_id = p_profile_id for update;
  if not found or v_access.work_message_id is distinct from p_message_id
    or not private.lock_work('course_invitations', p_message_id, p_receipt) then return; end if;
  if v_access.state in ('active', 'revoked') or exists (
    select 1 from public.course_memberships where course_id = p_course_id and profile_id = p_profile_id and status <> 'active'
      and created_from_access_request_id = v_access.access_request_id
  ) then
    perform private.finish_work('course_invitations', p_message_id, p_receipt);
    return;
  end if;
  select g.* into strict v_group from public.courses c
    join private.course_definition_external_groups g on g.course_definition_key = c.course_definition_key where c.id = p_course_id;
  if p_error is not null then
    perform private.record_external_course_access_status(p_course_id, p_profile_id, 'failed', p_error);
  elsif p_member_login is not null then
    perform private.confirm_external_course_access(p_course_id, p_profile_id, v_group.external_group_id,
      v_group.external_group_handle, v_access.external_invitation_id, v_access.external_user_id, p_member_login);
  else
    perform private.record_external_course_access_invitation(p_course_id, p_profile_id, v_access.invitation_method,
      case when v_access.invitation_method = 'external_user_id' then v_access.external_user_id else v_access.invitation_target end,
      p_invitation_id);
  end if;
  perform private.finish_work('course_invitations', p_message_id, p_receipt,
    case when p_error is not null and p_retryable and p_receipt < 8 then least(3600, 30 * (2 ^ (p_receipt - 1))::integer) else null end);
end
$function$;

ALTER FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_external_platform_webhook (
  p_provider_kind private.external_provider_kind,
  p_delivery_id   private.external_webhook_delivery_id,
  p_lease_token   uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_event private.external_platform_webhook_events%rowtype;
begin
  perform private.lock_work('external_webhooks', e.work_message_id, e.work_receipt)
  from private.external_platform_webhook_events e
  where e.provider_kind = p_provider_kind and e.delivery_id = p_delivery_id;
  select * into v_event from private.external_platform_webhook_events
  where provider_kind = p_provider_kind and delivery_id = p_delivery_id for update;
  if not found or v_event.state <> 'processing'
    or v_event.lease_token is distinct from p_lease_token then return; end if;
  if not private.finish_work('external_webhooks', v_event.work_message_id, v_event.work_receipt) then return; end if;
  update private.external_platform_webhook_events
  set state = 'processed', lease_token = null, processed_at = clock_timestamp()
  where provider_kind = p_provider_kind and delivery_id = p_delivery_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.confirm_external_course_access (
  p_course_id              uuid,
  p_profile_id             uuid,
  p_external_group_id      text,
  p_external_group_handle  text,
  p_external_invitation_id text,
  p_external_user_id       text,
  p_external_user_handle   text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_access private.external_course_access%rowtype;
  v_request private.course_access_requests%rowtype;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_provider_issuer text;
  v_membership_verification private.course_membership_verification;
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
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_membership_identity';
  end if;

  select organization.external_group_id,
         organization.external_group_handle,
         organization.provider_issuer,
         course.membership_verification
  into v_expected_external_group_id,
       v_expected_external_group_handle,
       v_provider_issuer,
       v_membership_verification
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.id = p_course_id
    and course.status = 'published'
  for update of course;

  if not found then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_offering_not_reconcilable';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'external_access_not_required';
  end if;

  select access_row.* into v_access
  from private.external_course_access as access_row
  where access_row.course_id = p_course_id and access_row.profile_id = p_profile_id
  for update;

  if not found then raise exception using errcode = 'no_data_found', message = 'external_access_not_started'; end if;

  if v_access.state = 'revoked' then return; end if;

  select request_row.* into v_request
  from private.course_access_requests as request_row
  where request_row.id = v_access.access_request_id and request_row.status = 'approved';
  if not found then raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_access_not_approved'; end if;

  if p_external_group_id is distinct from v_expected_external_group_id
    or p_external_group_handle is distinct from v_expected_external_group_handle
  then
    raise exception using errcode = 'insufficient_privilege', message = 'external_group_mismatch';
  end if;

  if v_access.external_invitation_id is distinct from p_external_invitation_id
  then
    raise exception using errcode = 'insufficient_privilege', message = 'external_invitation_mismatch';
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
      raise exception using errcode = 'insufficient_privilege', message = 'external_identity_mismatch';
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
      update private.external_course_access
      set state = 'failed',
          last_checked_at = clock_timestamp(),
          failure_code = 'external_identity_conflict'
      where course_id = p_course_id and profile_id = p_profile_id;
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

  update private.external_course_access
  set external_group_id = p_external_group_id,
      external_group_handle = v_expected_external_group_handle,
      external_user_id = p_external_user_id,
      external_user_handle = p_external_user_handle,
      state = 'active',
      accepted_at = coalesce(accepted_at, clock_timestamp()),
      last_checked_at = clock_timestamp(),
      failure_code = null,
      consecutive_membership_absences = 0
  where course_id = p_course_id and profile_id = p_profile_id;

  perform private.activate_course_membership_from_request(
    v_request.id,
    case when p_external_invitation_id is null
      then 'Existing platform organization membership confirmed'
      else 'Platform organization invitation and membership confirmed'
    end
  );

end
$function$;

CREATE OR REPLACE FUNCTION private.enqueue_course_repository_provisioning (
  p_course_id  uuid,
  p_profile_id uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = p_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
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
  for update of course;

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
      state = case when course_repository_provisioning.state = 'ready' then 'ready' else 'queued' end,
      lease_token = null, attempt_count = 0, last_error = null
  where course_repository_provisioning.access_request_id <> excluded.access_request_id;

  return true;
end
$function$;

CREATE OR REPLACE FUNCTION private.finish_work (
  p_queue      text,
  p_message_id bigint,
  p_receipt    integer,
  p_delay      integer DEFAULT NULL::integer
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not private.lock_work(p_queue, p_message_id, p_receipt) then return false; end if;
  if p_delay is null then
    perform pgmq.delete(p_queue, p_message_id);
  else
    perform pgmq.set_vt(p_queue, p_message_id, greatest(1, p_delay));
  end if;
  return true;
end
$function$;

CREATE OR REPLACE FUNCTION private.list_external_course_access_to_reconcile()
  RETURNS TABLE (
    course_id                      uuid,
    profile_id                     uuid,
    access_request_id              uuid,
    offering_key                   text,
    provider_kind                  text,
    provider_issuer                text,
    expected_external_group_id     text,
    expected_external_group_handle text,
    external_user_id               text,
    external_user_handle           text,
    external_invitation_id         text,
    external_email                 text,
    invitation_method              private.external_invitation_method,
    invitation_target              text,
    state                          private.external_course_access_state,
    invitation_expired             boolean
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT access_row.course_id,
     access_row.profile_id,
     access_row.access_request_id,
     course.offering_key,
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
     COALESCE(((access_row.invited_at + make_interval(days => organization.invitation_retention_days)) <= clock_timestamp()), false)
  AS "coalesce"
    FROM ((((private.external_course_access access_row
      JOIN private.course_access_requests request_row ON (((request_row.id = access_row.access_request_id) AND (request_row.course_id = access_row.course_id) AND (request_row.requester_profile_id = access_row.profile_id))))
      JOIN public.courses course ON ((course.id = access_row.course_id)))
      JOIN private.course_definition_external_groups organization ON ((organization.course_definition_key = course.course_definition_key)))
      LEFT JOIN LATERAL ( SELECT private.unique_active_profile_identifier(access_row.profile_id, 'email'::text, organization.provider_issuer) AS normalized_value) email ON (true))
   WHERE ((request_row.status = 'approved'::private.course_access_request_status) AND (course.status = 'published'::private.course_offering_status) AND (course.membership_verification = 'external_membership'::private.course_membership_verification) AND (access_row.state <> 'revoked'::private.external_course_access_state) AND (access_row.failure_code IS DISTINCT FROM 'invitation_expired'::text) AND (NOT (EXISTS ( SELECT 1
            FROM public.course_memberships m
           WHERE ((m.course_id = access_row.course_id) AND (m.profile_id = access_row.profile_id) AND (m.status <> 'active'::private.course_membership_status) AND (m.created_from_access_request_id = access_row.access_request_id))))));
END;

ALTER FUNCTION "private"."list_external_course_access_to_reconcile"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_work (
  p_queue      text,
  p_message_id bigint,
  p_receipt    integer
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_current boolean;
begin
  execute format('select true from pgmq.%I where msg_id = $1 and read_ct = $2 and vt > clock_timestamp() for update', 'q_' || p_queue)
    into v_current using p_message_id, p_receipt;
  return coalesce(v_current, false);
end
$function$;

CREATE OR REPLACE FUNCTION private.read_work (
  p_queue  text,
  p_filter jsonb DEFAULT '{}'::jsonb
)
  RETURNS TABLE (
    message_id bigint,
    receipt    integer,
    payload    jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then return; end if;
  return query select msg.msg_id, msg.read_ct, msg.message
    from pgmq.read(p_queue, 300, 1, p_filter) msg;
end
$function$;

CREATE OR REPLACE FUNCTION private.record_course_repository_provisioning_failure (
  p_course_id   uuid,
  p_profile_id  uuid,
  p_lease_token uuid,
  p_error_code  text,
  p_retryable   boolean
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_repository private.course_repository_provisioning%rowtype;
  v_retry_after_seconds integer;
begin
  if p_error_code is null
    or p_error_code <> btrim(p_error_code)
    or char_length(p_error_code) not between 1 and 255
    or p_retryable is null
  then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_repository_failure';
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
    raise exception using errcode = 'no_data_found', message = 'repository_provisioning_not_started';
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
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'repository_lease_invalid';
  end if;

  v_retry_after_seconds := least(
    3600,
    30 * (2 ^ least(greatest(v_repository.attempt_count - 1, 0), 7))::integer
  );

  perform private.finish_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt,
    case when p_retryable and v_repository.attempt_count < 8 then v_retry_after_seconds else null end);
  update private.course_repository_provisioning
  set state = case
        when p_retryable and v_repository.attempt_count < 8 then 'retry_wait'
        else 'blocked'
      end,
      lease_token = null,
      last_error = p_error_code,
      updated_at = clock_timestamp()
  where course_id = p_course_id and profile_id = p_profile_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.record_external_course_access_invitation (
  p_course_id              uuid,
  p_profile_id             uuid,
  p_invitation_method      private.external_invitation_method,
  p_invitation_target      text,
  p_external_invitation_id text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_access private.external_course_access%rowtype;
  v_expected_target text;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_email_domain text;
  v_email_domain_enforced boolean;
  v_email_domain_allowed boolean;
  v_membership_verification private.course_membership_verification;
begin
  if p_invitation_method not in ('email', 'external_user_id')
    or p_invitation_target is null
    or p_invitation_target <> btrim(p_invitation_target)
    or char_length(p_invitation_target) not between 1 and 512
    or p_external_invitation_id is null
    or p_external_invitation_id <> btrim(p_external_invitation_id)
    or char_length(p_external_invitation_id) not between 1 and 255
  then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_invitation_target';
  end if;

  if p_invitation_method = 'email' then
    p_invitation_target := lower(p_invitation_target);
    v_email_domain := split_part(p_invitation_target, '@', 2);
    if p_invitation_target !~ '^[^@[:space:]]+@[^@[:space:]]+$'
      or v_email_domain ~ '(^[.]|[.]$|[.][.])' then
      raise exception using errcode = 'invalid_parameter_value', message = 'email_domain_not_allowed';
    end if;

    select organization.email_domain_enforced,
           exists (
             select 1
             from private.course_definition_external_email_domains as domain
             where domain.course_definition_key = organization.course_definition_key
               and (v_email_domain = domain.domain_suffix
                 or v_email_domain like '%.' || domain.domain_suffix)
           )
    into v_email_domain_enforced, v_email_domain_allowed
    from public.courses as course
    join private.course_definition_external_groups as organization
      on organization.course_definition_key = course.course_definition_key
    where course.id = p_course_id;

    if coalesce(v_email_domain_enforced, true)
      and not coalesce(v_email_domain_allowed, false) then
      raise exception using errcode = 'invalid_parameter_value', message = 'email_domain_not_allowed';
    end if;
  end if;

  select course.membership_verification
  into v_membership_verification
  from public.courses as course
  where course.id = p_course_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'course_not_found';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'external_access_not_required';
  end if;

  select access_row.*
  into v_access
  from private.external_course_access as access_row
  where access_row.course_id = p_course_id
    and access_row.profile_id = p_profile_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'external_access_not_started';
  end if;

  perform 1
  from private.course_access_requests as request_row
  where request_row.id = v_access.access_request_id
    and request_row.course_id = p_course_id
    and request_row.requester_profile_id = p_profile_id
    and request_row.status = 'approved';

  if not found then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_access_not_approved';
  end if;

  if p_invitation_method <> 'email' then
    v_expected_target := v_access.external_user_id;
    if v_expected_target is null or v_expected_target <> p_invitation_target then
      raise exception using errcode = 'insufficient_privilege', message = 'external_invitation_identity_mismatch';
    end if;
  end if;

  select organization.external_group_id, organization.external_group_handle
  into v_expected_external_group_id, v_expected_external_group_handle
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.id = p_course_id;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'external_group_not_configured';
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

  update private.external_course_access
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
  where course_id = p_course_id and profile_id = p_profile_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.repository_provisioning_identity (
  p_course_id   uuid,
  p_profile_id  uuid,
  p_lease_token uuid
)
  RETURNS text
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.unique_active_profile_identifier(repository_provisioning_identity.p_profile_id, 'external_user_id'::text, g.provider_issuer)
  AS unique_active_profile_identifier
    FROM ((((private.course_repository_provisioning j
      JOIN public.courses c ON (((c.id = j.course_id) AND (c.status = 'published'::private.course_offering_status))))
      JOIN private.course_definition_external_groups g ON ((g.course_definition_key = c.course_definition_key)))
      JOIN public.course_memberships m ON (((m.course_id = j.course_id) AND (m.profile_id = j.profile_id) AND (m.status = 'active'::private.course_membership_status) AND (m.created_from_access_request_id = j.access_request_id))))
      JOIN private.course_access_requests r ON (((r.id = j.access_request_id) AND (r.status = 'approved'::private.course_access_request_status))))
   WHERE ((j.course_id = repository_provisioning_identity.p_course_id) AND (j.profile_id = repository_provisioning_identity.p_profile_id) AND (j.state = 'provisioning'::text) AND (j.lease_token = repository_provisioning_identity.p_lease_token) AND private.lock_work('course_repositories'::text, j.work_message_id, j.work_receipt) AND ((c.membership_verification = 'approval_only'::private.course_membership_verification) OR (EXISTS ( SELECT 1
            FROM private.external_course_access a
           WHERE ((a.course_id = j.course_id) AND (a.profile_id = j.profile_id) AND (a.access_request_id = j.access_request_id) AND (a.state = 'active'::private.external_course_access_state) AND (a.failure_code IS NULL))))));
END;

ALTER FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.schedule_course_repository()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.state = 'ready' then return new; end if;
  update private.course_repository_provisioning set work_message_id = private.send_work('course_repositories', jsonb_build_object(
    'course_id', new.course_id, 'profile_id', new.profile_id,
    'provider_kind', (select provider_kind from private.course_definition_external_groups
                      where course_definition_key = new.course_definition_key)))
    where course_id = new.course_id and profile_id = new.profile_id;
  return new;
end
$function$;

ALTER FUNCTION "private"."schedule_course_repository"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.schedule_external_invitation()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.state = 'not_started' then
    update private.external_course_access set work_message_id = private.send_work('course_invitations', jsonb_build_object(
      'course_id', new.course_id, 'profile_id', new.profile_id,
      'provider_kind', (select g.provider_kind from public.courses c
        join private.course_definition_external_groups g on g.course_definition_key = c.course_definition_key
        where c.id = new.course_id)))
      where course_id = new.course_id and profile_id = new.profile_id;
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."schedule_external_invitation"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.send_work (
  p_queue   text,
  p_message jsonb
)
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('queue:' || p_queue, 0));
    perform pgmq.create(p_queue);
  end if;
  return pgmq.send(p_queue, p_message);
end
$function$;

CREATE OR REPLACE FUNCTION private.start_external_course_access (
  p_request_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_request private.course_access_requests%rowtype; v_user_id text;
begin
  select * into strict v_request from private.course_access_requests where id = p_request_id and status = 'approved';
  select private.unique_active_profile_identifier(v_request.requester_profile_id, 'external_user_id', g.provider_issuer)
    into v_user_id from public.courses c join private.course_definition_external_groups g
    on g.course_definition_key = c.course_definition_key where c.id = v_request.course_id;
  if v_user_id is null then raise sqlstate 'PT403' using message = 'external_identity_not_provisioned'; end if;
  insert into private.external_course_access(course_id, profile_id, access_request_id, external_user_id)
  values(v_request.course_id, v_request.requester_profile_id, v_request.id, v_user_id)
  on conflict(course_id, profile_id) do update set access_request_id = excluded.access_request_id,
    external_user_id = excluded.external_user_id, external_user_handle = null,
    invitation_method = 'external_user_id', invitation_target = null, external_invitation_id = null,
    external_group_id = null, external_group_handle = null, state = 'not_started',
    invited_at = null, accepted_at = null, last_checked_at = null, failure_code = null,
    consecutive_membership_absences = 0
  where external_course_access.access_request_id <> excluded.access_request_id;
end
$function$;

ALTER FUNCTION "private"."start_external_course_access"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.approve_course_access_requests (
  p_offering_key text,
  p_request_ids  uuid[] DEFAULT NULL::uuid[]
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_actor_profile_id uuid := private.current_profile_id();
  v_count integer;
  v_provider_issuer text;
  v_membership_verification private.course_membership_verification;
  v_changed_request_ids uuid[];
  v_request_id uuid;
begin
  select course.id, organization.provider_issuer, course.membership_verification
  into v_course_id, v_provider_issuer, v_membership_verification
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.offering_key = p_offering_key
  for update of course;
  if v_course_id is null or not private.has_course_role(v_course_id, array['owner']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_request_ids is not null and exists (
    select 1 from private.course_access_requests as request_row
    where request_row.id = any (p_request_ids) and request_row.course_id <> v_course_id
  ) then
    raise sqlstate 'PT400' using message = 'request_course_mismatch';
  end if;

  if v_membership_verification = 'external_membership'
    and exists (
    select 1
    from private.course_access_requests as request_row
    where request_row.course_id = v_course_id
      and request_row.status = 'pending'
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
    from private.course_access_requests as request_row
    where request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and (p_request_ids is null or request_row.id = any (p_request_ids))
    for update
  ), changed as (
    update private.course_access_requests as request_row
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
      perform private.activate_course_membership_from_request(
        v_request_id,
        'Course access request approved by owner'
      );
    end loop;
  else
    foreach v_request_id in array v_changed_request_ids loop
      perform private.start_external_course_access(v_request_id);
    end loop;
  end if;

  return v_count;
end
$function$;

CREATE OR REPLACE FUNCTION public.receive_external_platform_webhook (
  p_provider_kind private.external_provider_kind,
  p_delivery_id   private.external_webhook_delivery_id,
  p_event_name    private.external_webhook_event_name,
  p_action        private.external_webhook_action,
  p_payload       jsonb
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_inserted integer;
begin
  if p_provider_kind is null
    or p_delivery_id is null
    or p_event_name is null
    or p_payload is null
    or p_payload = 'null'::jsonb
    or pg_column_size(p_payload) > 1048576
  then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_platform_webhook';
  end if;

  insert into private.external_platform_webhook_events (
    provider_kind,
    delivery_id,
    event_name,
    action,
    payload
  ) values (
    p_provider_kind,
    p_delivery_id,
    p_event_name,
    p_action,
    p_payload
  )
  on conflict (provider_kind, delivery_id) do nothing;

  get diagnostics v_inserted = row_count;
  if v_inserted = 1 then
    update private.external_platform_webhook_events
    set work_message_id = private.send_work('external_webhooks', jsonb_build_object('provider_kind', p_provider_kind))
    where provider_kind = p_provider_kind and delivery_id = p_delivery_id;
  end if;
  return v_inserted = 1;
end
$function$;

CREATE OR REPLACE FUNCTION public.request_course_access (
  p_offering_key text,
  p_reason       text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_course_id uuid;
  v_enrollment_mode text;
  v_membership_verification private.course_membership_verification;
  v_auto_approved boolean;
  v_request private.course_access_requests%rowtype;
  v_membership public.course_memberships%rowtype;
begin
  if p_reason is not null and (p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000) then
    raise sqlstate 'PT400' using message = 'invalid_request_reason';
  end if;

  select course.id,
         course.enrollment_mode::text,
         course.membership_verification
  into v_course_id, v_enrollment_mode, v_membership_verification
  from public.courses as course
  where course.offering_key = p_offering_key
    and course.status = 'published'
  for update of course;

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if v_enrollment_mode = 'closed' then
    raise sqlstate 'PT403' using message = 'course_enrollment_closed';
  end if;

  select membership.*
  into v_membership
  from public.course_memberships as membership
  where membership.course_id = v_course_id
    and membership.profile_id = v_profile_id;

  if found and v_membership.status = 'active' then
    return jsonb_build_object('state', 'active', 'offering_key', p_offering_key);
  end if;

  select request_row.*
  into v_request
  from private.course_access_requests as request_row
  where request_row.course_id = v_course_id
    and request_row.requester_profile_id = v_profile_id
  order by request_row.requested_at desc
  limit 1;

  if v_membership.status = 'suspended' then
    raise sqlstate 'PT403' using message = 'course_membership_suspended';
  end if;

  if found and (v_request.status = 'pending' or (v_request.status = 'approved'
    and v_membership.status is distinct from 'revoked'
    and not exists (select 1 from private.external_course_access a
      where a.course_id = v_course_id and a.profile_id = v_profile_id
        and (a.state = 'revoked' or a.failure_code = 'invitation_expired')))) then
    return jsonb_build_object(
      'state', case
        when v_request.status = 'approved'
          and v_membership_verification = 'external_membership'
          then 'awaiting_external_access'
        when v_request.status = 'approved' then 'active'
        else 'pending'
      end,
      'offering_key', p_offering_key,
      'request_id', v_request.id
    );
  end if;

  select
      v_enrollment_mode = 'allowlist_auto'
    and v_membership.status is distinct from 'revoked'
    and not exists (select 1 from private.external_course_access a where a.course_id = v_course_id
      and a.profile_id = v_profile_id and a.state = 'revoked')
    and exists (
      select 1
      from private.course_roster_allowlist as allowlist
      join private.profile_identifiers as identifier
        on identifier.kind = allowlist.identifier_kind
       and identifier.issuer = allowlist.identifier_issuer
       and identifier.scheme_version = allowlist.identifier_scheme_version
       and identifier.normalized_value = allowlist.normalized_identifier_value
       and identifier.profile_id = v_profile_id
       and identifier.revoked_at is null
      where allowlist.course_id = v_course_id and allowlist.status = 'active'
    )
  into v_auto_approved;

  insert into private.course_access_requests (
    course_id,
    requester_profile_id,
    reason,
    status,
    decision_source,
    decided_at
  )
  values (
    v_course_id,
    v_profile_id,
    nullif(btrim(p_reason), ''),
    case when v_auto_approved then 'approved'::private.course_access_request_status
         else 'pending'::private.course_access_request_status end,
    case when v_auto_approved then 'allowlist' else 'owner' end,
    case when v_auto_approved then clock_timestamp() else null end
  )
  returning * into v_request;

  if v_auto_approved then
    if v_membership_verification = 'approval_only' then
      perform private.activate_course_membership_from_request(
        v_request.id,
        'Course access request approved from allowlist'
      );

      return jsonb_build_object(
        'state', 'active',
        'offering_key', p_offering_key,
        'request_id', v_request.id
      );
    end if;

    perform private.start_external_course_access(v_request.id);

    return jsonb_build_object(
      'state', 'awaiting_external_access',
      'offering_key', p_offering_key,
      'request_id', v_request.id
    );
  end if;

  return jsonb_build_object(
    'state', 'pending',
    'offering_key', p_offering_key,
    'request_id', v_request.id
  );
end
$function$;

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_grou_invitation_retention_days_check" CHECK (((invitation_retention_days >= 1) AND (invitation_retention_days <= 365)));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_lease_check" CHECK ((((state = 'provisioning'::text) AND (lease_token IS
    NOT NULL)) OR ((state <> 'provisioning'::text) AND (lease_token IS NULL))));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD CONSTRAINT "external_platform_webhook_lease_check" CHECK ((((state = 'processing'::private.external_platform_webhook_state) AND (lease_token IS
    NOT NULL)) OR ((state <> 'processing'::private.external_platform_webhook_state) AND (lease_token IS NULL))));

CREATE UNIQUE INDEX course_repository_provisioning_work_uidx ON private.course_repository_provisioning USING btree (work_message_id);

CREATE UNIQUE INDEX external_course_access_work_uidx ON private.external_course_access USING btree (work_message_id);

CREATE UNIQUE INDEX external_platform_webhook_work_uidx ON private.external_platform_webhook_events USING btree (work_message_id);

CREATE TRIGGER course_repository_enqueue
  AFTER INSERT OR UPDATE OF access_request_id ON private.course_repository_provisioning
  FOR EACH ROW
  EXECUTE FUNCTION private.schedule_course_repository();

CREATE TRIGGER external_invitation_enqueue
  AFTER INSERT OR UPDATE OF access_request_id ON private.external_course_access
  FOR EACH ROW
  EXECUTE FUNCTION private.schedule_external_invitation();

COMMENT ON EXTENSION "pgmq" IS 'A lightweight message queue. Like AWS SQS and RSMQ but on Postgres.';

REVOKE ALL ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."list_external_course_access_to_reconcile"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."list_external_course_access_to_reconcile"() TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."lock_work"(text, bigint, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."lock_work"(text, bigint, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."read_work"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."read_work"(text, jsonb) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."schedule_course_repository"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_external_invitation"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."send_work"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."send_work"(text, jsonb) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."start_external_course_access"(uuid) FROM PUBLIC;
