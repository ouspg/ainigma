SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.list_external_course_access_to_reconcile()
  RETURNS TABLE (
    course_id                      uuid,
    profile_id                     uuid,
    access_request_id              uuid,
    offering_key                   text,
    provider_kind                  text,
    provider_issuer                private.external_provider_issuer,
    expected_external_group_id     private.external_provider_opaque_id,
    expected_external_group_handle private.external_provider_group_handle,
    external_user_id               private.external_provider_opaque_id,
    external_user_handle           text,
    external_invitation_id         private.external_provider_opaque_id,
    external_email                 private.normalized_identifier_value,
    invitation_method              private.external_invitation_method,
    invitation_target              private.normalized_identifier_value,
    state                          private.external_course_access_state,
    invitation_expired             boolean
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select
    access_row.course_id,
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
    coalesce(access_row.invited_at + make_interval(days => organization.invitation_retention_days) <= clock_timestamp(), false)
  from private.external_course_access as access_row
  join private.course_access_requests as request_row
    on request_row.id = access_row.access_request_id
   and request_row.course_id = access_row.course_id
   and request_row.requester_profile_id = access_row.profile_id
  join public.courses as course on course.id = access_row.course_id
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  left join lateral (
    select private.unique_active_profile_identifier(
      access_row.profile_id,
      'email',
      organization.provider_issuer
    ) as normalized_value
  ) as email on true
  where request_row.status = 'approved'
    and course.status = 'published'
    and course.membership_verification = 'external_membership'
    and access_row.state <> 'revoked'
    and access_row.failure_code is distinct from 'invitation_expired'
    and not exists (select 1 from public.course_memberships m
      where m.course_id = access_row.course_id and m.profile_id = access_row.profile_id
        and m.status <> 'active' and m.created_from_access_request_id = access_row.access_request_id);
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
  AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.list_my_course_access_requests()
  RETURNS TABLE (
    offering_key          text,
    course_definition_key text,
    request_id            uuid,
    status                public.course_access_request_status,
    reason                text,
    requested_at          timestamp with time zone,
    decided_at            timestamp with time zone,
    external_access_state private.external_course_access_state
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select
    course.offering_key,
    course.course_definition_key,
    request_row.id,
    request_row.status,
    request_row.reason,
    request_row.requested_at,
    request_row.decided_at,
    access_row.state
  from private.course_access_requests as request_row
  join public.courses as course on course.id = request_row.course_id
  left join private.external_course_access as access_row
    on access_row.access_request_id = request_row.id
  where request_row.requester_profile_id = private.current_profile_id()
  order by request_row.requested_at desc;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_courses()
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'courses', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', course.offering_key,
            'course_definition_key', course.course_definition_key,
            'course_definition_release_id', course.course_definition_release_id,
            'code', course.code,
            'course_status', course.status,
            'membership_role', membership.role,
            'membership_status', membership.status,
            'starts_at', course.starts_at,
            'ends_at', course.ends_at,
            'external_url', course.external_url,
            'created_at', course.created_at,
            'updated_at', course.updated_at
          )
          order by course.offering_key
        )
        from public.courses as course
        join public.course_memberships as membership
          on membership.course_id = course.id
        where membership.profile_id = private.current_profile_id()
          and membership.status = 'active'
          and (
            course.status in ('published', 'archived')
            or (
              course.status = 'draft'
              and membership.role in ('owner', 'instructor')
            )
          )
      ),
      '[]'::jsonb
    ),
    'inactive_memberships', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', course.offering_key,
            'course_definition_release_id', course.course_definition_release_id,
            'course_status', course.status,
            'membership_role', membership.role,
            'membership_status', membership.status,
            'created_at', membership.created_at,
            'suspended_at', membership.suspended_at,
            'revoked_at', membership.revoked_at
          )
          order by course.offering_key
        )
        from public.courses as course
        join public.course_memberships as membership
          on membership.course_id = course.id
        where membership.profile_id = private.current_profile_id()
          and not (
            membership.status = 'active'
            and (
              course.status in ('published', 'archived')
              or (
                course.status = 'draft'
                and membership.role in ('owner', 'instructor')
              )
            )
          )
      ),
      '[]'::jsonb
    )
  );
$function$;
