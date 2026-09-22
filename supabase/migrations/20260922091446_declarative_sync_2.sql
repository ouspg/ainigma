SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.build_course_repository_name (
  p_offering_key text,
  p_user_handle  text
)
  RETURNS text
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
  select case
    when char_length('submissions-' || p_offering_key || '-' || p_user_handle) <= 100
      then 'submissions-' || p_offering_key || '-' || p_user_handle
    else 'submissions-' || left(p_offering_key, 58) || '-' ||
      right(encode(extensions.digest(p_offering_key || ':' || p_user_handle, 'sha256'), 'hex'), 8) || '-' ||
      left(p_user_handle, 20)
  end
$function$;

ALTER FUNCTION "private"."build_course_repository_name"(text, text) OWNER TO "ainigma_function_owner";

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
    provider_issuer           private.external_provider_issuer,
    external_group_id         private.external_provider_opaque_id,
    external_group_handle     private.external_provider_group_handle,
    repository_template_owner private.repository_template_owner,
    repository_template_name  private.repository_template_name,
    repository_name           text,
    external_repository_id    private.external_provider_opaque_id,
    external_repository_url   text,
    external_user_handle      text,
    external_user_id          private.external_provider_opaque_id,
    lease_token               uuid,
    attempt_count             private.nonnegative_integer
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

CREATE OR REPLACE FUNCTION private.record_ready_repository_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
begin
  insert into private.learner_activity_events (
    profile_id,
    course_id,
    repository_profile_id,
    event_kind,
    occurred_at
  )
  values (
    new.profile_id,
    new.course_id,
    new.profile_id,
    'repository_ready',
    new.updated_at
  )
  on conflict (course_id, repository_profile_id)
    where repository_profile_id is not null
    do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_learner_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_ready_repository_activity"() OWNER TO "ainigma_function_owner";

