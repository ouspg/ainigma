SET local check_function_bodies = off;

ALTER TABLE "public"."courses"
  DROP CONSTRAINT "courses_offering_key_key";

DROP FUNCTION "private"."build_course_repository_name"(text, text);

DROP FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid);

DROP FUNCTION "private"."publish_course_offering_assignments"(text, jsonb);

DROP FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text);

DROP FUNCTION "public"."approve_course_access_requests"(text, uuid[]);

DROP FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid);

DROP FUNCTION "public"."get_course_assignment_submission"(text, uuid);

DROP FUNCTION "public"."get_my_assignment_progress"(text, text);

DROP FUNCTION "public"."get_my_course_progress"(text);

DROP FUNCTION "public"."get_my_course_repository"(text);

DROP FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text);

DROP FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer);

DROP FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer);

DROP FUNCTION "public"."list_course_roster"(text);

DROP FUNCTION "public"."list_my_activity"(bigint, integer);

DROP FUNCTION "public"."list_my_assignment_instances"(text, text);

DROP FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer);

DROP FUNCTION "public"."list_my_course_access_requests"();

DROP FUNCTION "public"."reject_course_access_requests"(text, uuid[], text);

DROP FUNCTION "public"."request_course_access"(text, text);

DROP FUNCTION "public"."request_my_course_repository"(text);

DROP FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text);

DROP FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode);

DROP FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean);

CREATE OR REPLACE FUNCTION private.build_course_repository_name (
  p_course_route_key text,
  p_user_handle      text
)
  RETURNS text
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
  select case
    when char_length('submissions-' || p_course_route_key || '-' || p_user_handle) <= 100
      then 'submissions-' || p_course_route_key || '-' || p_user_handle
    else 'submissions-' || left(p_course_route_key, 58) || '-' ||
      right(encode(extensions.digest(p_course_route_key || ':' || p_user_handle, 'sha256'), 'hex'), 8) || '-' ||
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

    select c.offering_key, (c.course_definition_key || '-' || c.offering_key) as course_route_key, c.status as course_status, c.membership_verification,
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
        private.build_course_repository_name(v_context.course_route_key, v_context.user_handle)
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

CREATE OR REPLACE FUNCTION private.provision_live_course_offering (
  p_offering_key            text,
  p_course_definition_key   text,
  p_code                    text,
  p_owner_auth_user_id      uuid,
  p_starts_at               timestamp with time zone               DEFAULT NULL::timestamp WITH time zone,
  p_ends_at                 timestamp with time zone               DEFAULT NULL::timestamp WITH time zone,
  p_external_url            text                                   DEFAULT NULL::text,
  p_membership_verification private.course_membership_verification DEFAULT 'approval_only'::private.course_membership_verification,
  p_status                  private.course_offering_status         DEFAULT 'published'::private.course_offering_status
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course public.courses%rowtype;
  v_course_id uuid;
  v_owner_profile_id uuid;
  v_existing_owner_profile_id uuid;
begin
  if p_offering_key is null or p_offering_key = '' then
    raise sqlstate 'PT400' using message = 'offering_key_required';
  end if;

  if p_course_definition_key is null or p_course_definition_key = '' then
    raise sqlstate 'PT400' using message = 'course_definition_key_required';
  end if;

  if p_owner_auth_user_id is null then
    raise sqlstate 'PT400' using message = 'owner_auth_user_id_required';
  end if;

  -- Serialize retries for one definition and offering pair before checking and inserting the row.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('course-offering:' || p_course_definition_key || ':' || p_offering_key, 0)
  );

  if not exists (
    select 1
    from private.course_definition_external_groups as definition
    where definition.course_definition_key = p_course_definition_key
  ) then
    raise sqlstate 'PT404' using message = 'course_definition_not_found';
  end if;

  v_owner_profile_id := private.ensure_auth_user_profile(p_owner_auth_user_id);

  select course.*
  into v_course
  from public.courses as course
  where course.offering_key = p_offering_key
    and course.course_definition_key = p_course_definition_key
  for update;

  if found then
    select membership.profile_id
    into v_existing_owner_profile_id
    from public.course_memberships as membership
    where membership.course_id = v_course.id
      and membership.role = 'owner'
      and membership.status = 'active';

    if v_existing_owner_profile_id is null then
      raise sqlstate 'PT409' using message = 'course_offering_owner_missing';
    end if;

    if v_existing_owner_profile_id <> v_owner_profile_id then
      raise sqlstate 'PT409' using message = 'course_offering_owner_conflict';
    end if;

    return v_course.id;
  end if;

  insert into public.courses (
    offering_key,
    course_definition_key,
    course_definition_release_id,
    code,
    status,
    starts_at,
    ends_at,
    external_url,
    membership_verification
  )
  values (
    p_offering_key,
    p_course_definition_key,
    null,
    p_code,
    p_status,
    p_starts_at,
    p_ends_at,
    p_external_url,
    p_membership_verification
  )
  returning id into v_course_id;

  insert into public.course_memberships (course_id, profile_id, role, status)
  values (v_course_id, v_owner_profile_id, 'owner', 'active');

  insert into private.course_membership_events (
    course_id,
    profile_id,
    event_kind,
    new_role,
    new_status,
    actor_profile_id,
    reason
  )
  values (
    v_course_id,
    v_owner_profile_id,
    'created',
    'owner',
    'active',
    v_owner_profile_id,
    'initial rolling course owner'
  );

  return v_course_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.publish_assignment_release (
  p_course_route_key    text,
  p_release_id          uuid,
  p_assignments         jsonb,
  p_expected_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course public.courses%rowtype;
  v_item jsonb;
  v_part_json jsonb;
  v_part private.assignment_subpart_input;
  v_points private.exact_fraction_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.assignment_capability[];
  v_mapping jsonb := '[]'::jsonb;
  v_offering jsonb := '[]'::jsonb;
  v_count integer;
begin
  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array'
    or p_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  if jsonb_array_length(p_assignments) = 0 then
    raise sqlstate 'PT400' using message = 'empty_assignment_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_assignments) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"assignment_key":"string","assignment_version":"string","backend":"string","group_key":"string","points":"object","subparts":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string","ingress_policy":"object"}'))
    or (select count(*) <> count(distinct value->>'assignment_key') from jsonb_array_elements(p_assignments)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  select * into v_course from public.courses where (course_definition_key || '-' || offering_key) = p_course_route_key for update;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if v_course.status = 'archived' then
    raise sqlstate 'PT409' using message = 'course_offering_archived';
  end if;
  if v_course.course_definition_release_id is distinct from p_expected_release_id
    and v_course.course_definition_release_id is distinct from p_release_id then
    raise sqlstate 'PT409' using message = 'course_release_changed';
  end if;
  if not exists (select 1 from private.course_definition_releases
    where id = p_release_id and course_definition_key = v_course.course_definition_key) then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;
  -- Match the lower-level release publisher's lock order before registering
  -- subparts. Sort natural keys so multi-assignment publications also agree.
  perform pg_advisory_xact_lock(hashtextextended('assignment-release:' || p_release_id::text, 0));
  for v_item in select value from jsonb_array_elements(p_assignments) order by value->>'assignment_key'
  loop
    v_definition_id := private.register_assignment_definition(v_course.course_definition_key, v_item->>'assignment_key');
    v_points := private.parse_exact_fraction_input(v_item->'points');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;
    select coalesce(array_agg(value::private.assignment_capability), '{}'::private.assignment_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_assignment_version(v_definition_id, v_item->>'assignment_version',
      (v_item->>'backend')::private.assignment_backend, v_points.numerator,
      v_points.denominator, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'subparts') as part(value)
      group by value->>'subpart_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_assignment_subpart';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'subparts') order by value->>'subpart_key'
    loop
      v_part := private.parse_assignment_subpart_input(v_part_json);
      if v_item->>'backend' = 'static'
        and v_part.grading_mode = 'automatic'
        and v_part.verifier_kind = 'generated'
      then
        raise sqlstate 'PT400' using message = 'static_assignment_requires_shared_verifier';
      end if;
      perform private.register_assignment_version_subpart(v_version_id, v_part.subpart_key,
        v_part.subpart_type, v_part.weight, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes, v_part.grading_mode);
      if v_part.grading_mode = 'automatic' and v_part.verifier_kind = 'shared' then
        perform private.register_shared_assignment_verifier(v_version_id, v_part.subpart_key,
          v_part.shared_answer, v_part.pepper_id);
      end if;
    end loop;
    if (select count(*) from private.assignment_version_subparts where assignment_version_id = v_version_id)
      <> jsonb_array_length(v_item->'subparts') then
      raise sqlstate 'PT409' using message = 'assignment_subpart_set_mismatch';
    end if;
    v_mapping := v_mapping || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'assignment_version', v_item->>'assignment_version');
    v_offering := v_offering || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'group_key', v_item->>'group_key', 'submission_deadline', v_item->>'submission_deadline',
      'ingress_policy', coalesce(nullif(v_item->'ingress_policy', 'null'::jsonb), '{}'::jsonb));
  end loop;
  perform private.publish_course_release_assignments(p_release_id, v_mapping);
  if (select count(*) from private.course_release_assignments where course_definition_release_id = p_release_id)
    <> jsonb_array_length(p_assignments) then
    raise sqlstate 'PT409' using message = 'release_assignment_set_mismatch';
  end if;
  update public.courses set course_definition_release_id = p_release_id
  where id = v_course.id and course_definition_release_id is distinct from p_release_id;
  v_count := private.publish_course_offering_assignments(p_course_route_key, v_offering);
  return v_count;
end
$function$;

ALTER FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_course_offering_assignments (
  p_course_route_key text,
  p_assignments      jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_course_definition_key text;
  v_release_id uuid;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_group_key private.assignment_group_key;
  v_deadline timestamptz;
  v_group_id uuid;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing private.assignments%rowtype;
  v_ingress_policy jsonb;
  v_inserted integer := 0;
begin
  if p_course_route_key is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;

  select course.id,
         course.course_definition_key,
         course.course_definition_release_id
  into v_course_id,
       v_course_definition_key,
       v_release_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update;

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if v_release_id is null then
    raise sqlstate 'PT409' using message = 'course_offering_release_required_for_assignments';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
  loop
    if v_item->>'assignment_key' is null or v_item->>'group_key' is null then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_group_key := (v_item->>'group_key')::private.assignment_group_key;
    v_deadline := case
      when v_item ? 'submission_deadline'
        and v_item->>'submission_deadline' is not null
      then (v_item->>'submission_deadline')::timestamptz
      else null
    end;
    v_ingress_policy := coalesce(
      nullif(v_item->'ingress_policy', 'null'::jsonb),
      '{}'::jsonb
    );

    select group_row.id
    into v_group_id
    from private.assignment_groups as group_row
    where group_row.course_id = v_course_id
      and group_row.group_key = v_group_key
    for update;

    if v_group_id is null then
      insert into private.assignment_groups (
        course_id,
        group_key,
        submission_deadline
      )
      values (v_course_id, v_group_key, v_deadline)
      returning id into v_group_id;
    end if;
    -- Publication initializes new groups only. Existing deadlines belong to
    -- the audited staff API, so release retries cannot undo their extensions.

    select release_assignment.assignment_definition_id,
           release_assignment.assignment_version_id
    into v_definition_id,
         v_version_id
    from private.course_release_assignments as release_assignment
    where release_assignment.course_definition_release_id = v_release_id
      and release_assignment.course_definition_key = v_course_definition_key
      and release_assignment.assignment_key = v_assignment_key;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_not_published_in_release';
    end if;

    insert into private.assignments (
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      assignment_group_id
    )
    values (
      v_course_id,
      v_course_definition_key,
      v_release_id,
      v_definition_id,
      v_version_id,
      v_assignment_key,
      v_group_id
    )
    on conflict (course_id, assignment_key) do nothing
    returning * into v_existing;

    if v_existing.id is null then
      select assignment.*
      into strict v_existing
      from private.assignments as assignment
      where assignment.course_id = v_course_id
        and assignment.assignment_key = v_assignment_key
      for update;

      if v_existing.assignment_definition_id <> v_definition_id
        or v_existing.assignment_group_id <> v_group_id
      then
        raise sqlstate 'PT409' using message = 'assignment_publication_conflict';
      end if;

      update private.assignments
      set course_definition_release_id = v_release_id,
          assignment_version_id = v_version_id
      where id = v_existing.id
        and (course_definition_release_id <> v_release_id
          or assignment_version_id <> v_version_id);
    else
      v_inserted := v_inserted + 1;
    end if;

    perform private.publish_assignment_ingress_policy(
      v_existing.id,
      v_ingress_policy
    );
  end loop;

  return v_inserted;
end
$function$;

ALTER FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.add_course_roster_allowlist_entry (
  p_course_route_key text,
  p_identifier_kind  public.course_roster_identifier_kind,
  p_identifier_value text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_course_id uuid;
  v_provider_issuer private.external_provider_issuer;
  v_enrollment_mode public.course_enrollment_mode;
  v_membership_verification private.course_membership_verification;
  v_identifier_kind private.course_roster_identifier_kind;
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

  v_identifier_kind := p_identifier_kind::text::private.course_roster_identifier_kind;
  v_identifier_value := (
    case when v_identifier_kind::text = 'email'
      then lower(btrim(p_identifier_value))
      else btrim(p_identifier_value)
    end
  )::private.normalized_identifier_value;

  select course.id,
         organization.provider_issuer,
         course.enrollment_mode,
         course.membership_verification
  into v_course_id,
       v_provider_issuer,
       v_enrollment_mode,
       v_membership_verification
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update of course;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  insert into private.course_roster_allowlist (
    course_id,
    identifier_kind,
    identifier_issuer,
    identifier_scheme_version,
    normalized_identifier_value,
    source,
    imported_by
  )
  values (
    v_course_id,
    v_identifier_kind,
    v_provider_issuer,
    1,
    v_identifier_value,
    'staff_api',
    v_actor_profile_id
  )
  on conflict (
    course_id,
    identifier_kind,
    identifier_issuer,
    identifier_scheme_version,
    normalized_identifier_value
  ) where status = 'active' do nothing
  returning id into v_allowlist_id;

  if v_allowlist_id is null then
    select allowlist.id
    into v_allowlist_id
    from private.course_roster_allowlist as allowlist
    where allowlist.course_id = v_course_id
      and allowlist.identifier_kind::private.profile_identifier_kind = v_identifier_kind::private.profile_identifier_kind
      and allowlist.identifier_issuer = v_provider_issuer
      and allowlist.identifier_scheme_version = 1
      and allowlist.normalized_identifier_value = v_identifier_value
      and allowlist.status = 'active';
  end if;

  if v_enrollment_mode = 'allowlist_auto' then
    for v_pending in
      select request_row.id, request_row.requester_profile_id
      from private.course_access_requests as request_row
      join private.profile_identifiers as identifier
        on identifier.profile_id = request_row.requester_profile_id
       and identifier.kind = v_identifier_kind::private.profile_identifier_kind
       and identifier.issuer = v_provider_issuer
       and identifier.scheme_version = 1
       and identifier.normalized_value = v_identifier_value
       and identifier.revoked_at is null
      where request_row.course_id = v_course_id
        and request_row.status = 'pending'
        and request_row.requested_role = 'learner'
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

      update private.course_access_requests as request_row
      set status = 'approved',
          decision_source = 'allowlist',
          decided_at = clock_timestamp(),
          decided_by = null
      where request_row.id = v_pending.id
        and request_row.status = 'pending';

      if v_membership_verification = 'approval_only' then
        perform private.activate_course_membership_from_request(
          v_pending.id,
          'Course access request approved from staff-managed allowlist'
        );
      else
        perform private.start_external_course_access(v_pending.id);
      end if;

      v_auto_approved_request_ids := array_append(
        v_auto_approved_request_ids,
        v_pending.id
      );
    end loop;
  end if;

  return jsonb_build_object(
    'allowlist_entry_id', v_allowlist_id,
    'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
    'identifier_kind', v_identifier_kind::text,
    'identifier_issuer', v_provider_issuer::text,
    'identifier_scheme_version', 1,
    'auto_approved_request_ids', to_jsonb(v_auto_approved_request_ids),
    'auto_approved_request_count', cardinality(v_auto_approved_request_ids),
    'skipped_request_count', v_skipped_request_count
  );
end
$function$;

ALTER FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.approve_course_access_requests (
  p_course_route_key text,
  p_request_ids      uuid[] DEFAULT NULL::uuid[]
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update of course;
  if v_course_id is null or not private.has_course_role(v_course_id, array['owner', 'instructor']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_request_ids is not null and exists (
    select 1 from private.course_access_requests as request_row
    where request_row.id = any (p_request_ids) and request_row.course_id <> v_course_id
  ) then
    raise sqlstate 'PT400' using message = 'request_course_mismatch';
  end if;

  if p_request_ids is not null and exists (
    select 1
    from private.course_access_requests as request_row
    where request_row.id = any (p_request_ids)
      and request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and request_row.requested_role <> 'learner'
  ) then
    raise sqlstate 'PT403' using message = 'learner_access_requests_only';
  end if;

  if v_membership_verification = 'external_membership'
    and exists (
    select 1
    from private.course_access_requests as request_row
    where request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and request_row.requested_role = 'learner'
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
      and request_row.requested_role = 'learner'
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
        'Course access request approved by course staff'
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

ALTER FUNCTION "public"."approve_course_access_requests"(text, uuid[]) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.extend_assignment_group_deadline (
  p_course_route_key  text,
  p_group_key         text,
  p_new_deadline      timestamp with time zone,
  p_reason            text,
  p_idempotency_key   text,
  p_target_profile_id uuid                     DEFAULT NULL::uuid
)
  RETURNS TABLE (
    offering_key       text,
    group_key          text,
    target_profile_id  uuid,
    effective_deadline timestamp with time zone,
    event_id           bigint,
    extended_at        timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_group_key private.assignment_group_key;
  v_idempotency_key private.assignment_idempotency_key;
  v_course_id uuid;
  v_group_id uuid;
  v_group_deadline timestamptz;
  v_old_extension timestamptz;
  v_previous_deadline timestamptz;
  v_effective_deadline timestamptz;
  v_event private.assignment_group_deadline_events%rowtype;
  v_membership_role private.course_membership_role;
  v_membership_status private.course_membership_status;
  v_instance record;
  v_cleanup_delay integer;
begin
  v_group_key := p_group_key::private.assignment_group_key;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  if p_new_deadline is null or p_new_deadline <= clock_timestamp() then
    raise sqlstate 'PT400' using message = 'deadline_must_be_in_the_future';
  end if;

  if p_reason is null
    or p_reason <> btrim(p_reason)
    or char_length(p_reason) not between 1 and 2000
  then
    raise sqlstate 'PT400' using message = 'invalid_deadline_extension_reason';
  end if;

  -- Lock in course -> group order, matching membership and publication paths.
  select course.id,
         group_row.id,
         group_row.submission_deadline
  into v_course_id,
       v_group_id,
       v_group_deadline
  from public.courses as course
  join private.assignment_groups as group_row
    on group_row.course_id = course.id
   and group_row.group_key = v_group_key
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update of course, group_row;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_target_profile_id is not null then
    select membership.role, membership.status
    into v_membership_role, v_membership_status
    from public.course_memberships as membership
    where membership.course_id = v_course_id
      and membership.profile_id = p_target_profile_id
    for share;

    if v_membership_role is distinct from 'learner'
      or v_membership_status is distinct from 'active'
    then
      raise sqlstate 'PT404' using message = 'course_not_found';
    end if;

    select extension_row.extended_until
    into v_old_extension
    from private.assignment_group_learner_extensions as extension_row
    where extension_row.assignment_group_id = v_group_id
      and extension_row.course_id = v_course_id
      and extension_row.profile_id = p_target_profile_id
    for update;
  end if;

  select event_row.*
  into v_event
  from private.assignment_group_deadline_events as event_row
  where event_row.assignment_group_id = v_group_id
    and event_row.course_id = v_course_id
    and event_row.actor_profile_id = v_actor_profile_id
    and event_row.idempotency_key = v_idempotency_key;

  if v_event.id is not null then
    if v_event.target_profile_id is distinct from p_target_profile_id
      or v_event.new_deadline <> p_new_deadline
      or v_event.reason <> p_reason
    then
      raise sqlstate 'PT409' using message = 'deadline_extension_idempotency_conflict';
    end if;

    return query
    select (select course.offering_key from public.courses as course where course.id = v_course_id),
           v_group_key::text,
           v_event.target_profile_id,
           v_event.effective_deadline,
           v_event.id,
           v_event.created_at;
    return;
  end if;

  if p_target_profile_id is null then
    if v_group_deadline is not null and p_new_deadline <= v_group_deadline then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    v_previous_deadline := v_group_deadline;
    update private.assignment_groups as group_row
    set submission_deadline = p_new_deadline
    where group_row.id = v_group_id
      and group_row.course_id = v_course_id;
  else
    v_previous_deadline := case
      when v_group_deadline is null then v_old_extension
      when v_old_extension is null then v_group_deadline
      else greatest(v_group_deadline, v_old_extension)
    end;

    if v_old_extension is not null and p_new_deadline <= v_old_extension then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    insert into private.assignment_group_learner_extensions (
      assignment_group_id,
      course_id,
      profile_id,
      extended_until
    )
    values (
      v_group_id,
      v_course_id,
      p_target_profile_id,
      p_new_deadline
    )
    on conflict (assignment_group_id, profile_id) do update
    set extended_until = excluded.extended_until;
  end if;

  v_effective_deadline := private.effective_assignment_group_deadline(
    v_group_id,
    v_course_id,
    p_target_profile_id
  );

  insert into private.assignment_group_deadline_events (
    assignment_group_id,
    course_id,
    target_profile_id,
    previous_deadline,
    new_deadline,
    effective_deadline,
    actor_profile_id,
    idempotency_key,
    reason
  )
  values (
    v_group_id,
    v_course_id,
    p_target_profile_id,
    v_previous_deadline,
    p_new_deadline,
    v_effective_deadline,
    v_actor_profile_id,
    v_idempotency_key,
    p_reason
  )
  returning * into v_event;

  -- Preserve one durable cleanup delivery per incarnation while moving its
  -- visibility to the earlier of the hard instance lifetime and extended deadline.
  for v_instance in
    select instance.instance_id, instance.expires_at,
      assignment.id as assignment_id, instance.profile_id
    from private.assignment_instances as instance
    join private.assignments as assignment
      on assignment.id = instance.assignment_id
     and assignment.course_id = instance.course_id
    where assignment.assignment_group_id = v_group_id
      and instance.course_id = v_course_id
      and instance.state = 'ready'
      and (p_target_profile_id is null or instance.profile_id = p_target_profile_id)
  loop
    v_cleanup_delay := greatest(1, ceil(extract(epoch from
      least(
        v_instance.expires_at,
        private.effective_assignment_deadline(
          v_instance.assignment_id, v_course_id, v_instance.profile_id
        )
      ) - clock_timestamp()
    ))::integer);
    perform private.ensure_assignment_instance_cleanup(v_instance.instance_id, v_cleanup_delay);
  end loop;

  return query
  select (select course.offering_key from public.courses as course where course.id = v_course_id),
         v_group_key::text,
         v_event.target_profile_id,
         v_event.effective_deadline,
         v_event.id,
         v_event.created_at;
end
$function$;

ALTER FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_course_assignment_submission (
  p_course_route_key text,
  p_submission_id    uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    learner_display_name                 text,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_answer                     text,
    answer_available                     boolean,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_profile_id                  uuid,
    reviewer_display_name                text,
    reviewer_role                        private.course_membership_role,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  select detail.submission_id,
         detail.profile_id,
         learner.display_name,
         detail.assignment_id,
         detail.assignment_key::text,
         detail.assignment_version::text,
         detail.subpart_key::text,
         detail.grading_mode,
         detail.verdict,
         detail.automatic_points_awarded_numerator::text,
         detail.automatic_points_awarded_denominator::text,
         detail.attempt_number,
         detail.generation_id,
         detail.submitted_answer,
         detail.answer_available,
         detail.submitted_at,
         detail.current_completed,
         detail.current_points_awarded_numerator::text,
         detail.current_points_awarded_denominator::text,
         detail.completion_source,
         detail.review_event_id,
         detail.review_completed,
         detail.review_credit_numerator::text,
         detail.review_credit_denominator::text,
         detail.review_points_awarded_numerator::text,
         detail.review_points_awarded_denominator::text,
         detail.review_feedback,
         detail.reviewer_profile_id,
         reviewer.display_name,
         detail.reviewer_role,
         detail.reviewed_at
  from private.assignment_submission_detail(p_submission_id) as detail
  join public.profiles as learner on learner.id = detail.profile_id
  left join public.profiles as reviewer on reviewer.id = detail.reviewer_profile_id
  where detail.course_id = v_course_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;
end
$function$;

ALTER FUNCTION "public"."get_course_assignment_submission"(text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_progress (
  p_course_route_key text,
  p_assignment_key   text
)
  RETURNS TABLE (
    assignment_id                      uuid,
    assignment_key                     text,
    assignment_version                 text,
    subpart_key                        text,
    subpart_type                       private.assignment_subpart_type,
    required                           boolean,
    weight                             integer,
    available_points_numerator         text,
    available_points_denominator       text,
    earned_points_numerator            text,
    earned_points_denominator          text,
    completed                          boolean,
    completion_source                  private.assignment_completion_source,
    bookmarked                         boolean,
    effective_deadline                 timestamp with time zone,
    generation_locked                  boolean,
    progress_status                    private.assignment_progress_status,
    required_subparts_completed        integer,
    required_subparts_total            integer,
    earned_points_total_numerator      text,
    earned_points_total_denominator    text,
    available_points_total_numerator   text,
    available_points_total_denominator text,
    required_progress_percent          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_effective_deadline timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id,
         assignment.id,
         assignment.assignment_key,
         version.assignment_version
  into v_course_id,
       v_assignment_id,
       v_assignment_key,
       v_assignment_version
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  v_effective_deadline := private.effective_assignment_deadline(
    v_assignment_id,
    v_course_id,
    v_actor_profile_id
  );

  return query
  with subpart_rows as (
    select * from private.assignment_subpart_scores(v_actor_profile_id, v_course_id, v_assignment_id)
  ),
  activity as (
    select coalesce(state.started_at is not null, false)
      or exists (
        select 1
        from private.assignment_subpart_progress as progress
        where progress.profile_id = v_actor_profile_id
          and progress.assignment_id = v_assignment_id
      )
      or exists (
        select 1
        from private.assignment_bookmarks as bookmark
        where bookmark.profile_id = v_actor_profile_id
          and bookmark.assignment_id = v_assignment_id
      ) as has_activity
    from private.assignment_learner_states as state
    where state.profile_id = v_actor_profile_id
      and state.assignment_id = v_assignment_id
      and state.course_id = v_course_id
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           private.rational_sum(
             rows.earned_points_numerator,
             rows.earned_points_denominator
           ) as earned_total,
           private.rational_sum(
             rows.available_points_numerator,
             rows.available_points_denominator
           ) as available_total,
           coalesce((select activity.has_activity from activity), false) as has_activity
    from subpart_rows as rows
  )
  select v_assignment_id,
         v_assignment_key::text,
         v_assignment_version::text,
         rows.subpart_key::text,
         rows.subpart_type,
         rows.is_required,
         rows.weight,
         rows.available_points_numerator::text,
         rows.available_points_denominator::text,
         rows.earned_points_numerator::text,
         rows.earned_points_denominator::text,
         rows.completed,
         rows.completion_source,
         rows.bookmarked,
         v_effective_deadline,
         coalesce(state.generation_locked_at is not null, false),
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
         summary.required_completed,
         summary.required_total,
         (summary.earned_total).numerator::text,
         (summary.earned_total).denominator::text,
         (summary.available_total).numerator::text,
         (summary.available_total).denominator::text,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end
  from subpart_rows as rows
  cross join summary
  left join private.assignment_learner_states as state
    on state.profile_id = v_actor_profile_id
   and state.assignment_id = v_assignment_id
   and state.course_id = v_course_id;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_progress"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_course_progress (
  p_course_route_key text
)
  RETURNS TABLE (
    offering_key                 text,
    required_subparts_completed  integer,
    required_subparts_total      integer,
    earned_points_numerator      text,
    earned_points_denominator    text,
    available_points_numerator   text,
    available_points_denominator text,
    progress_percent             integer,
    progress_status              private.assignment_progress_status,
    locked_assignments           integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id
  into v_course_id
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  with subpart_rows as (
    select * from private.assignment_subpart_scores(v_actor_profile_id, v_course_id)
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           private.rational_sum(
             rows.earned_points_numerator,
             rows.earned_points_denominator
           ) as earned_total,
           private.rational_sum(
             rows.available_points_numerator,
             rows.available_points_denominator
           ) as available_total,
           coalesce(bool_or(rows.has_activity), false) as has_activity,
           count(distinct rows.assignment_id) filter (where rows.generation_locked)::integer as locked_count
    from subpart_rows as rows
  )
  select (select course.offering_key from public.courses as course where course.id = v_course_id),
         summary.required_completed,
         summary.required_total,
         (summary.earned_total).numerator::text,
         (summary.earned_total).denominator::text,
         (summary.available_total).numerator::text,
         (summary.available_total).denominator::text,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end,
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
         summary.locked_count
  from summary;
end
$function$;

ALTER FUNCTION "public"."get_my_course_progress"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_course_repository (
  p_course_route_key text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_course_id uuid;
  v_course_status private.course_offering_status;
  v_repository_available boolean;
  v_repository private.course_repository_provisioning%rowtype;
begin
  select
    course.id,
    course.status,
    exists (
      select 1
      from private.course_definition_external_groups as external_group
      where external_group.course_definition_key = course.course_definition_key
    )
  into v_course_id, v_course_status, v_repository_available
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
    and course.status in ('published', 'archived');

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_membership_not_found';
  end if;

  select repository.*
  into v_repository
  from private.course_repository_provisioning as repository
  where repository.course_id = v_course_id
    and repository.profile_id = v_profile_id;

  if not found then
    return jsonb_build_object(
      'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
      'state', case
        when v_course_status = 'published' and v_repository_available then 'not_requested'
        else 'unavailable'
      end
    );
  end if;

  return jsonb_strip_nulls(jsonb_build_object(
    'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
    'state', v_repository.state,
    'repository_name', v_repository.repository_name,
    'repository_url', v_repository.external_repository_url,
    'failure_code', v_repository.last_error,
    'requested_at', v_repository.created_at,
    'updated_at', v_repository.updated_at
  ));
end
$function$;

ALTER FUNCTION "public"."get_my_course_repository"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_learning_workspace()
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_result jsonb;
begin
  with enrolled_courses as (
    select
      course.id,
      course.offering_key,
      course.course_definition_key,
      course.course_definition_release_id,
      course.starts_at,
      course.ends_at
    from public.courses as course
    join public.course_memberships as membership
      on membership.course_id = course.id
     and membership.profile_id = v_profile_id
     and membership.status = 'active'
    where course.status in ('published', 'archived')
      or membership.role in ('owner', 'instructor')
  ),
  course_progress as (
    select
      course.id as course_id,
      count(*) filter (where score.is_required)::integer as required_total,
      count(*) filter (where score.is_required and score.completed)::integer as required_completed,
      private.rational_sum(
        score.earned_points_numerator,
        score.earned_points_denominator
      ) as earned_points,
      private.rational_sum(
        score.available_points_numerator,
        score.available_points_denominator
      ) as available_points,
      coalesce(bool_or(score.has_activity), false) as has_activity
    from enrolled_courses as course
    left join lateral private.assignment_subpart_scores(v_profile_id, course.id) as score
      on true
    group by course.id
  )
  select jsonb_build_object(
    'as_of', current_timestamp,
    'courses', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', course.offering_key,
            'course_definition_key', course.course_definition_key,
            'course_definition_release_id', course.course_definition_release_id,
            'starts_at', course.starts_at,
            'ends_at', course.ends_at,
            'required_activities_completed', progress.required_completed,
            'required_activities_total', progress.required_total,
            'earned_points_numerator', (progress.earned_points).numerator::text,
            'earned_points_denominator', (progress.earned_points).denominator::text,
            'available_points_numerator', (progress.available_points).numerator::text,
            'available_points_denominator', (progress.available_points).denominator::text,
            'progress_percent', case
              when progress.required_total = 0 then null
              else (progress.required_completed::bigint * 100 / progress.required_total)::integer
            end,
            'progress_status', private.assignment_progress_status(
              progress.required_total,
              progress.required_completed,
              progress.has_activity
            )
          )
          order by course.offering_key
        )
        from enrolled_courses as course
        join course_progress as progress on progress.course_id = course.id
      ),
      '[]'::jsonb
    ),
    'announcements', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', announcement.id,
            'offering_key', announcement.offering_key,
            'course_definition_key', announcement.course_definition_key,
            'title', announcement.title,
            'published_at', announcement.published_at
          )
          order by announcement.published_at desc, announcement.id desc
        )
        from (
          select
            announcement.id,
            course.offering_key,
            course.course_definition_key,
            announcement.title,
            announcement.published_at
          from private.course_announcements as announcement
          join enrolled_courses as course on course.id = announcement.course_id
          order by announcement.published_at desc, announcement.id desc
          limit 20
        ) as announcement
      ),
      '[]'::jsonb
    ),
    -- Agenda must come from real scheduling events. Keep its contract explicit
    -- and empty until that durable projection exists.
    'agenda', '[]'::jsonb,
    'activity', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'event_id', activity.event_id,
            'offering_key', activity.offering_key,
            'course_definition_key', activity.course_definition_key,
            'assignment_id', activity.assignment_id,
            'assignment_key', activity.assignment_key,
            'activity_kind', activity.activity_kind,
            'occurred_at', activity.occurred_at,
            'is_cleared', activity.is_cleared
          )
          order by activity.event_id desc
        )
        from public.list_my_activity(null, 50) as activity
      ),
      '[]'::jsonb
    )
  )
  into v_result;

  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION public.list_course_access_requests (
  p_course_route_key     text,
  p_status               public.course_access_request_status DEFAULT 'pending'::public.course_access_request_status,
  p_authorization_filter text                                DEFAULT NULL::text
)
  RETURNS TABLE (
    request_id            uuid,
    offering_key          text,
    display_name          text,
    external_user_handle  text,
    verified_email        text,
    reason                text,
    status                public.course_access_request_status,
    authorization_status  private.course_access_authorization_status,
    requested_at          timestamp with time zone,
    decided_at            timestamp with time zone,
    external_access_state private.external_course_access_state
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_provider_issuer text;
  v_authorization_filter private.course_access_authorization_status;
begin
  select course.id, organization.provider_issuer
  into v_course_id, v_provider_issuer
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if v_course_id is null or not private.has_course_role(v_course_id, array['owner', 'instructor']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_authorization_filter is not null then
    begin
      v_authorization_filter := p_authorization_filter::private.course_access_authorization_status;
    exception
      when invalid_text_representation then
        raise sqlstate 'PT400' using message = 'invalid_authorization_filter';
    end;
  end if;

  return query
  select
    request_row.id,
    course.offering_key,
    profile.display_name,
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
    request_row.reason,
    request_row.status,
    authz.status,
    request_row.requested_at,
    request_row.decided_at,
    access_row.state
  from private.course_access_requests as request_row
  join public.courses as course on course.id = request_row.course_id
  join public.profiles as profile on profile.id = request_row.requester_profile_id
  left join private.external_course_access as access_row on access_row.access_request_id = request_row.id
  cross join lateral (
    select case
      when exists (
        select 1
        from private.course_roster_allowlist as allowlist
        join private.profile_identifiers as identifier
          on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
         and identifier.issuer = allowlist.identifier_issuer
         and identifier.scheme_version = allowlist.identifier_scheme_version
         and identifier.normalized_value = allowlist.normalized_identifier_value
         and identifier.profile_id = request_row.requester_profile_id
         and identifier.revoked_at is null
        where allowlist.course_id = v_course_id
          and allowlist.status = 'active'
      ) then 'preauthorized'
      when exists (
        select 1 from private.profile_identifiers as identifier
        where identifier.profile_id = request_row.requester_profile_id
          and identifier.revoked_at is null
      ) then 'not_preauthorized'
      else 'unverified'
    end::private.course_access_authorization_status as status
  ) as authz
  where request_row.course_id = v_course_id
    and request_row.requested_role = 'learner'
    and (p_status is null or request_row.status = p_status)
    and (
      v_authorization_filter is null
      or v_authorization_filter = authz.status
    )
  order by request_row.requested_at;
end
$function$;

ALTER FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_assignment_grades (
  p_course_route_key text,
  p_assignment_key   text    DEFAULT NULL::text,
  p_cursor_event_id  bigint  DEFAULT NULL::bigint,
  p_limit            integer DEFAULT 50
)
  RETURNS TABLE (
    profile_id                   uuid,
    learner_display_name         text,
    assignment_id                uuid,
    assignment_key               text,
    assignment_version           text,
    subpart_key                  text,
    required                     boolean,
    weight                       integer,
    available_points_numerator   text,
    available_points_denominator text,
    earned_points_numerator      text,
    earned_points_denominator    text,
    credit_numerator             text,
    credit_denominator           text,
    completion_source            private.assignment_completion_source,
    generation_id                uuid,
    grading_event_id             bigint,
    attempt_number               integer,
    verified_at                  timestamp with time zone,
    effective_deadline           timestamp with time zone,
    generation_locked            boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_limit integer;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select progress.profile_id,
         profile.display_name,
         progress.assignment_id,
         progress.assignment_key::text,
         version.assignment_version::text,
         progress.subpart_key::text,
         subpart.is_required,
         subpart.weight::integer,
         available_points.numerator::text,
         available_points.denominator::text,
         earned_points.numerator::text,
         earned_points.denominator::text,
         progress.credit_numerator::text,
         progress.credit_denominator::text,
         progress.source::text::private.assignment_completion_source,
         progress.source_generation_id,
         event_row.grading_event_id,
         event_row.attempt_number::integer,
         progress.verified_at,
         private.effective_assignment_deadline(
           progress.assignment_id,
           progress.course_id,
           progress.profile_id
         ),
         state.generation_locked_at is not null
  from private.assignment_subpart_progress as progress
  join public.profiles as profile
    on profile.id = progress.profile_id
  join private.assignments as assignment
    on assignment.id = progress.assignment_id
   and assignment.course_id = progress.course_id
   and assignment.assignment_key = progress.assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = progress.assignment_definition_id
   and version.assignment_key = progress.assignment_key
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = assignment.assignment_version_id
   and subpart.assignment_definition_id = progress.assignment_definition_id
   and subpart.assignment_key = progress.assignment_key
   and subpart.subpart_key = progress.subpart_key
  cross join lateral private.assignment_version_subpart_points(
    assignment.assignment_version_id,
    subpart.id,
    1,
    1
  ) as available_points
  cross join lateral private.assignment_version_subpart_points(
    assignment.assignment_version_id,
    subpart.id,
    progress.credit_numerator,
    progress.credit_denominator
  ) as earned_points
  join private.assignment_grading_events as event_row
    on event_row.grading_event_id = progress.source_grading_event_id
  left join private.assignment_learner_states as state
    on state.profile_id = progress.profile_id
   and state.assignment_id = progress.assignment_id
   and state.course_id = progress.course_id
  where progress.course_id = v_course_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_event_id is null
      or event_row.grading_event_id < p_cursor_event_id
    )
  order by event_row.grading_event_id desc
  limit v_limit;
end
$function$;

ALTER FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_assignment_submissions (
  p_course_route_key     text,
  p_assignment_key       text                     DEFAULT NULL::text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    learner_display_name                 text,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_limit integer;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select submission.submission_id,
         submission.profile_id,
         profile.display_name,
         submission.assignment_id,
         submission.assignment_key::text,
         version.assignment_version::text,
         submission.subpart_key::text,
         submitted_subpart.grading_mode,
         submission.verdict,
         submission.points_awarded_numerator::text,
         submission.points_awarded_denominator::text,
         submission.attempt_number::integer,
         submission.generation_id,
         submission.submitted_at,
         progress.profile_id is not null,
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).numerator::text, '0'),
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).denominator::text, '1'),
         progress.source::text::private.assignment_completion_source,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator::text,
         review.credit_denominator::text,
         review.points_awarded_numerator::text,
         review.points_awarded_denominator::text,
         review.created_at
  from private.assignment_submissions as submission
  join public.profiles as profile
    on profile.id = submission.profile_id
  join private.assignments as assignment
    on assignment.id = submission.assignment_id
   and assignment.course_id = submission.course_id
   and assignment.assignment_key = submission.assignment_key
  join private.assignment_versions as version
    on version.id = submission.assignment_version_id
   and version.assignment_definition_id = submission.assignment_definition_id
   and version.assignment_key = submission.assignment_key
  join private.assignment_version_subparts as submitted_subpart
    on submitted_subpart.id = submission.subpart_id
   and submitted_subpart.assignment_version_id = submission.assignment_version_id
   and submitted_subpart.assignment_definition_id = submission.assignment_definition_id
   and submitted_subpart.assignment_key = submission.assignment_key
   and submitted_subpart.subpart_key = submission.subpart_key
  left join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = submission.subpart_key
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = submission.profile_id
   and progress.assignment_id = submission.assignment_id
   and progress.course_id = submission.course_id
   and progress.subpart_key = submission.subpart_key
  left join lateral (
    select event_row.*
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.source_submission_id = submission.submission_id
    order by event_row.grading_event_id desc
    limit 1
  ) as review on true
  where submission.course_id = v_course_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_submitted_at is null
      or submission.submitted_at < p_cursor_submitted_at
      or (
        submission.submitted_at = p_cursor_submitted_at
        and p_cursor_submission_id is not null
        and submission.submission_id < p_cursor_submission_id
      )
    )
  order by submission.submitted_at desc, submission.submission_id desc
  limit v_limit;
end
$function$;

ALTER FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_roster (
  p_course_route_key text
)
  RETURNS TABLE (
    display_name text,
    role         private.course_membership_role,
    status       private.course_membership_status,
    created_at   timestamp with time zone,
    suspended_at timestamp with time zone,
    revoked_at   timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if v_course_id is null
    or not private.has_course_role(v_course_id, array['owner', 'instructor']::private.course_membership_role[])
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  select
    profile.display_name,
    membership.role,
    membership.status,
    membership.created_at,
    membership.suspended_at,
    membership.revoked_at
  from public.course_memberships as membership
  join public.profiles as profile
    on profile.id = membership.profile_id
  where membership.course_id = v_course_id
  order by membership.created_at, profile.id;
end
$function$;

ALTER FUNCTION "public"."list_course_roster"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_activity (
  p_before_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    event_id              bigint,
    offering_key          text,
    course_definition_key text,
    assignment_id         uuid,
    assignment_key        text,
    activity_kind         private.learner_activity_kind,
    occurred_at           timestamp with time zone,
    is_cleared            boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
begin
  if p_limit is null or p_limit not between 1 and 100 then
    raise sqlstate 'PT400' using message = 'invalid_activity_page_size';
  end if;

  if p_before_event_id is not null and p_before_event_id <= 0 then
    raise sqlstate 'PT400' using message = 'invalid_activity_cursor';
  end if;

  return query
  select
    activity.event_id,
    course.offering_key,
    course.course_definition_key,
    activity.assignment_id,
    generation.assignment_key::text,
    activity.event_kind,
    activity.occurred_at,
    activity.event_id <= coalesce(inbox.cleared_through_event_id, 0)
  from private.learner_activity_events as activity
  left join private.assignment_generations as generation
    on generation.generation_id = activity.generation_id
   and generation.profile_id = activity.profile_id
   and generation.assignment_id = activity.assignment_id
   and generation.course_id = activity.course_id
  join public.courses as course
    on course.id = activity.course_id
  join public.course_memberships as membership
    on membership.course_id = activity.course_id
   and membership.profile_id = activity.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  left join private.learner_activity_inbox_states as inbox
    on inbox.profile_id = activity.profile_id
  where activity.profile_id = v_profile_id
    and (p_before_event_id is null or activity.event_id < p_before_event_id)
  order by activity.event_id desc
  limit p_limit;
end
$function$;

ALTER FUNCTION "public"."list_my_activity"(bigint, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_assignment_instances (
  p_course_route_key text,
  p_assignment_key   text DEFAULT NULL::text
)
  RETURNS TABLE (
    instance_id              uuid,
    assignment_id            uuid,
    assignment_key           text,
    assignment_version       text,
    state                    private.assignment_instance_state,
    authorized_at            timestamp with time zone,
    provisioning_deadline_at timestamp with time zone,
    expires_at               timestamp with time zone,
    ready_at                 timestamp with time zone,
    stopped_at               timestamp with time zone,
    connection_protocol      text,
    connection_host          text,
    connection_port          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_profile_id uuid; v_course_id uuid; v_assignment_key private.assignment_key;
begin
  if p_course_route_key is null then raise sqlstate 'PT400' using message = 'offering_key_required'; end if;
  v_profile_id := private.current_profile_id();
  select course.id into v_course_id from public.courses as course
  join public.course_memberships as membership on membership.course_id = course.id
    and membership.profile_id = v_profile_id and membership.role = 'learner' and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if p_assignment_key is not null then v_assignment_key := p_assignment_key::private.assignment_key; end if;
  return query
  select instance.instance_id, instance.assignment_id, assignment.assignment_key::text,
    version.assignment_version::text, instance.state, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host, instance.connection_port
  from private.assignment_instances as instance
  join private.assignments as assignment on assignment.id = instance.assignment_id and assignment.course_id = instance.course_id
  join private.assignment_versions as version on version.id = assignment.assignment_version_id
  where instance.profile_id = v_profile_id and instance.course_id = v_course_id
    and (v_assignment_key is null or assignment.assignment_key = v_assignment_key)
  order by instance.created_at desc, instance.instance_id;
end
$function$;

ALTER FUNCTION "public"."list_my_assignment_instances"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_assignment_submissions (
  p_course_route_key     text,
  p_assignment_key       text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id                        uuid,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_role                        private.course_membership_role,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_limit integer;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id, assignment.id
  into v_course_id, v_assignment_id
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select submission.submission_id,
         submission.assignment_id,
         submission.assignment_key::text,
         version.assignment_version::text,
         submission.subpart_key::text,
         submitted_subpart.grading_mode,
         submission.verdict,
         submission.points_awarded_numerator::text,
         submission.points_awarded_denominator::text,
         submission.attempt_number::integer,
         submission.generation_id,
         submission.submitted_at,
         progress.profile_id is not null,
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).numerator::text, '0'),
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).denominator::text, '1'),
         progress.source::text::private.assignment_completion_source,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator::text,
         review.credit_denominator::text,
         review.points_awarded_numerator::text,
         review.points_awarded_denominator::text,
         review.feedback,
         review.reviewer_role,
         review.created_at
  from private.assignment_submissions as submission
  join private.assignment_versions as version
    on version.id = submission.assignment_version_id
   and version.assignment_definition_id = submission.assignment_definition_id
   and version.assignment_key = submission.assignment_key
  join private.assignment_version_subparts as submitted_subpart
    on submitted_subpart.id = submission.subpart_id
   and submitted_subpart.assignment_version_id = submission.assignment_version_id
   and submitted_subpart.assignment_definition_id = submission.assignment_definition_id
   and submitted_subpart.assignment_key = submission.assignment_key
   and submitted_subpart.subpart_key = submission.subpart_key
  join private.assignments as assignment
    on assignment.id = submission.assignment_id
   and assignment.course_id = submission.course_id
  left join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = submission.subpart_key
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = submission.profile_id
   and progress.assignment_id = submission.assignment_id
   and progress.course_id = submission.course_id
   and progress.subpart_key = submission.subpart_key
  left join lateral (
    select event_row.*
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.source_submission_id = submission.submission_id
    order by event_row.grading_event_id desc
    limit 1
  ) as review on true
  where submission.profile_id = v_actor_profile_id
    and submission.course_id = v_course_id
    and submission.assignment_id = v_assignment_id
    and (
      p_cursor_submitted_at is null
      or submission.submitted_at < p_cursor_submitted_at
      or (
        submission.submitted_at = p_cursor_submitted_at
        and p_cursor_submission_id is not null
        and submission.submission_id < p_cursor_submission_id
      )
    )
  order by submission.submitted_at desc, submission.submission_id desc
  limit v_limit;
end
$function$;

ALTER FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) OWNER TO "ainigma_function_owner";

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
BEGIN ATOMIC
 SELECT course.offering_key,
     course.course_definition_key,
     request_row.id,
     request_row.status,
     request_row.reason,
     request_row.requested_at,
     request_row.decided_at,
     access_row.state
    FROM ((private.course_access_requests request_row
      JOIN public.courses course ON ((course.id = request_row.course_id)))
      LEFT JOIN private.external_course_access access_row ON ((access_row.access_request_id = request_row.id)))
   WHERE (request_row.requester_profile_id = private.current_profile_id())
   ORDER BY request_row.requested_at DESC;
END;

ALTER FUNCTION "public"."list_my_course_access_requests"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.reject_course_access_requests (
  p_course_route_key text,
  p_request_ids      uuid[] DEFAULT NULL::uuid[],
  p_decision_reason  text   DEFAULT NULL::text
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
begin
  select course.id into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;
  if v_course_id is null or not private.has_course_role(v_course_id, array['owner', 'instructor']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_request_ids is not null and exists (
    select 1
    from private.course_access_requests as request_row
    where request_row.id = any (p_request_ids)
      and request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and request_row.requested_role <> 'learner'
  ) then
    raise sqlstate 'PT403' using message = 'learner_access_requests_only';
  end if;

  update private.course_access_requests as request_row
  set status = 'rejected', decided_at = clock_timestamp(), decided_by = v_actor_profile_id,
      decision_reason = nullif(btrim(p_decision_reason), '')
  where request_row.course_id = v_course_id
    and request_row.status = 'pending'
    and request_row.requested_role = 'learner'
    and (p_request_ids is null or request_row.id = any (p_request_ids));

  get diagnostics v_count = row_count;
  return v_count;
end
$function$;

ALTER FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_course_access (
  p_course_route_key text,
  p_reason           text DEFAULT NULL::text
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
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
    return jsonb_build_object('state', 'active', 'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id));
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
      'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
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
        on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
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
    case when v_auto_approved then 'approved'::public.course_access_request_status
         else 'pending'::public.course_access_request_status end,
    (
      case when v_auto_approved then 'allowlist' else 'owner' end
    )::private.course_access_decision_source,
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
        'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
        'request_id', v_request.id
      );
    end if;

    perform private.start_external_course_access(v_request.id);

    return jsonb_build_object(
      'state', 'awaiting_external_access',
      'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
      'request_id', v_request.id
    );
  end if;

  return jsonb_build_object(
    'state', 'pending',
    'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
    'request_id', v_request.id
  );
end
$function$;

ALTER FUNCTION "public"."request_course_access"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_my_course_repository (
  p_course_route_key text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_course_id uuid;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update;

  if v_course_id is null then
    raise sqlstate 'PT403' using message = 'course_repository_request_not_allowed';
  end if;

  if not private.enqueue_course_repository_provisioning(v_course_id, v_profile_id) then
    raise sqlstate 'PT403' using message = 'course_repository_request_not_allowed';
  end if;

  return public.get_my_course_repository(p_course_route_key);
end
$function$;

ALTER FUNCTION "public"."request_my_course_repository"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.review_assignment_submission (
  p_course_route_key           text,
  p_submission_id              uuid,
  p_completed                  boolean,
  p_points_awarded_numerator   integer,
  p_points_awarded_denominator integer,
  p_feedback                   text,
  p_idempotency_key            text
)
  RETURNS TABLE (
    grading_event_id           bigint,
    submission_id              uuid,
    profile_id                 uuid,
    assignment_id              uuid,
    subpart_key                text,
    completed                  boolean,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    credit_numerator           text,
    credit_denominator         text,
    feedback                   text,
    reviewer_profile_id        uuid,
    reviewer_role              private.course_membership_role,
    reviewed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_course_status private.course_offering_status;
  v_reviewer_role private.course_membership_role;
  v_idempotency_key private.assignment_idempotency_key;
  v_feedback text;
  v_submission private.assignment_submissions%rowtype;
  v_current_assignment_version_id uuid;
  v_current_subpart_id uuid;
  v_requested_points private.rational_value;
  v_current_max_points private.rational_value;
  v_credit private.rational_value;
  v_existing_review private.assignment_grading_events%rowtype;
  v_review private.assignment_grading_events%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();

  if p_completed is null
    or p_points_awarded_numerator is null
    or p_points_awarded_denominator is null
    or p_idempotency_key is null
  then
    raise sqlstate 'PT400' using message = 'assignment_review_required';
  end if;
  if p_points_awarded_numerator < 0
    or p_points_awarded_denominator <= 0
    or (not p_completed and p_points_awarded_numerator <> 0)
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_review_points';
  end if;

  v_requested_points := private.reduce_rational(
    p_points_awarded_numerator,
    p_points_awarded_denominator
  );

  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;
  v_feedback := nullif(pg_catalog.btrim(p_feedback), '');
  if v_feedback is not null and (
    pg_catalog.char_length(v_feedback) > 10000
    or pg_catalog.octet_length(v_feedback) > 65536
  ) then
    raise sqlstate 'PT400' using message = 'assignment_review_feedback_too_large';
  end if;

  select course.id
  into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  perform private.lock_assignment_execution(v_course_id, v_actor_profile_id, false);

  select course.status, membership.role
  into v_course_status, v_reviewer_role
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.status = 'active'
   and membership.role in ('owner', 'instructor')
  where course.id = v_course_id;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  -- Matching retries remain stable after archival, but no new review may
  -- mutate the projection of an archived offering.
  select event_row.*
  into v_existing_review
  from private.assignment_grading_events as event_row
  where event_row.event_kind = 'review'
    and event_row.reviewer_profile_id = v_actor_profile_id
    and event_row.course_id = v_course_id
    and event_row.idempotency_key = v_idempotency_key;

  if found then
    if v_existing_review.source_submission_id <> p_submission_id
      or v_existing_review.review_completed <> p_completed
      or v_existing_review.points_awarded_numerator <> (v_requested_points).numerator
      or v_existing_review.points_awarded_denominator <> (v_requested_points).denominator
      or v_existing_review.feedback is distinct from v_feedback
    then
      raise sqlstate 'PT409' using message = 'assignment_review_idempotency_conflict';
    end if;

    return query
    select v_existing_review.grading_event_id,
           v_existing_review.source_submission_id,
           v_existing_review.profile_id,
           v_existing_review.assignment_id,
           v_existing_review.subpart_key::text,
           v_existing_review.review_completed,
           v_existing_review.points_awarded_numerator::text,
           v_existing_review.points_awarded_denominator::text,
           v_existing_review.credit_numerator::text,
           v_existing_review.credit_denominator::text,
           v_existing_review.feedback,
           v_existing_review.reviewer_profile_id,
           v_existing_review.reviewer_role,
           v_existing_review.created_at;
    return;
  end if;

  if v_course_status = 'archived' then
    raise sqlstate 'PT409' using message = 'course_archived_read_only';
  end if;

  select submission.*
  into v_submission
  from private.assignment_submissions as submission
  where submission.submission_id = p_submission_id
    and submission.course_id = v_course_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;

  select assignment.assignment_version_id,
         current_subpart.id
  into v_current_assignment_version_id,
       v_current_subpart_id
  from private.assignments as assignment
  join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = v_submission.subpart_key
  where assignment.id = v_submission.assignment_id
    and assignment.course_id = v_submission.course_id
    and assignment.assignment_definition_id = v_submission.assignment_definition_id
    and assignment.assignment_key = v_submission.assignment_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;

  v_current_max_points := private.assignment_version_subpart_points(
    v_current_assignment_version_id,
    v_current_subpart_id,
    1,
    1
  );

  if (v_requested_points).numerator * (v_current_max_points).denominator
    > (v_current_max_points).numerator * (v_requested_points).denominator
  then
    raise sqlstate 'PT400' using message = 'assignment_review_points_exceed_maximum';
  end if;

  v_credit := case
    when not p_completed then row(0::numeric, 1::numeric)::private.rational_value
    when (v_current_max_points).numerator = 0
      then row(1::numeric, 1::numeric)::private.rational_value
    else private.reduce_rational(
      (v_requested_points).numerator * (v_current_max_points).denominator,
      (v_requested_points).denominator * (v_current_max_points).numerator
    )
  end;

  perform 1
  from private.assignment_learner_states as state
  where state.profile_id = v_submission.profile_id
    and state.assignment_id = v_submission.assignment_id
    and state.course_id = v_submission.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_learner_state_missing';
  end if;

  insert into private.assignment_grading_events (
    event_kind,
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    generation_id,
    subpart_id,
    subpart_key,
    source_submission_id,
    attempt_number,
    credit_numerator,
    credit_denominator,
    points_awarded_numerator,
    points_awarded_denominator,
    reviewer_profile_id,
    reviewer_role,
    review_completed,
    feedback,
    idempotency_key
  )
  values (
    'review',
    v_submission.profile_id,
    v_submission.assignment_id,
    v_submission.course_id,
    v_submission.course_definition_key,
    v_submission.course_definition_release_id,
    v_submission.assignment_definition_id,
    v_submission.assignment_version_id,
    v_submission.assignment_key,
    v_submission.generation_id,
    v_submission.subpart_id,
    v_submission.subpart_key,
    v_submission.submission_id,
    v_submission.attempt_number,
    (v_credit).numerator,
    (v_credit).denominator,
    (v_requested_points).numerator,
    (v_requested_points).denominator,
    v_actor_profile_id,
    v_reviewer_role,
    p_completed,
    v_feedback,
    v_idempotency_key
  )
  returning * into v_review;

  if p_completed then
    insert into private.assignment_subpart_progress (
      profile_id,
      assignment_id,
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      subpart_id,
      subpart_key,
      source,
      source_generation_id,
      source_grading_event_id,
      credit_numerator,
      credit_denominator,
      verified_at
    )
    values (
      v_submission.profile_id,
      v_submission.assignment_id,
      v_submission.course_id,
      v_submission.course_definition_key,
      v_submission.course_definition_release_id,
      v_submission.assignment_definition_id,
      v_submission.assignment_version_id,
      v_submission.assignment_key,
      v_submission.subpart_id,
      v_submission.subpart_key,
      'manual_review',
      v_submission.generation_id,
      v_review.grading_event_id,
      (v_credit).numerator,
      (v_credit).denominator,
      v_review.created_at
    )
    on conflict on constraint assignment_subpart_progress_pkey do update
    set course_id = excluded.course_id,
        course_definition_key = excluded.course_definition_key,
        course_definition_release_id = excluded.course_definition_release_id,
        assignment_definition_id = excluded.assignment_definition_id,
        assignment_version_id = excluded.assignment_version_id,
        assignment_key = excluded.assignment_key,
        subpart_id = excluded.subpart_id,
        source = excluded.source,
        source_generation_id = excluded.source_generation_id,
        source_grading_event_id = excluded.source_grading_event_id,
        credit_numerator = excluded.credit_numerator,
        credit_denominator = excluded.credit_denominator,
        verified_at = excluded.verified_at;
  else
    delete from private.assignment_subpart_progress as progress
    where progress.profile_id = v_submission.profile_id
      and progress.assignment_id = v_submission.assignment_id
      and progress.subpart_key = v_submission.subpart_key;
  end if;

  if private.assignment_required_answers_complete(
    v_submission.assignment_id,
    v_submission.profile_id
  ) then
    update private.assignment_learner_states as state
    set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
    where state.profile_id = v_submission.profile_id
      and state.assignment_id = v_submission.assignment_id
      and state.course_id = v_submission.course_id;

    update private.assignment_generations as generation
    set slot = null,
        status = 'cancelled',
        cancelled_at = clock_timestamp(),
        terminal_reason = 'required_subparts_reviewed'
    where generation.profile_id = v_submission.profile_id
      and generation.assignment_id = v_submission.assignment_id
      and generation.slot = 'pending';
  else
    update private.assignment_learner_states as state
    set generation_locked_at = null
    where state.profile_id = v_submission.profile_id
      and state.assignment_id = v_submission.assignment_id
      and state.course_id = v_submission.course_id;
  end if;

  return query
  select v_review.grading_event_id,
         v_review.source_submission_id,
         v_review.profile_id,
         v_review.assignment_id,
         v_review.subpart_key::text,
         v_review.review_completed,
         v_review.points_awarded_numerator::text,
         v_review.points_awarded_denominator::text,
         v_review.credit_numerator::text,
         v_review.credit_denominator::text,
         v_review.feedback,
         v_review.reviewer_profile_id,
         v_review.reviewer_role,
         v_review.created_at;
end
$function$;

ALTER FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.set_course_enrollment_mode (
  p_course_route_key text,
  p_enrollment_mode  public.course_enrollment_mode
)
  RETURNS public.course_enrollment_mode
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
begin
  if p_enrollment_mode is null then
    raise sqlstate 'PT400' using message = 'enrollment_mode_required';
  end if;

  select course.id
  into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  update public.courses as course
  set enrollment_mode = p_enrollment_mode
  where course.id = v_course_id;

  return p_enrollment_mode;
end
$function$;

ALTER FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.set_my_assignment_bookmark (
  p_course_route_key   text,
  p_assignment_key     text,
  p_assignment_version text,
  p_subpart_key        text,
  p_completed          boolean
)
  RETURNS TABLE (
    offering_key       text,
    assignment_key     text,
    assignment_version text,
    subpart_key        text,
    completed          boolean,
    updated_at         timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_course_definition_key text;
  v_course_definition_release_id uuid;
  v_assignment_definition_id uuid;
  v_assignment_version_id uuid;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_subpart_id uuid;
  v_subpart_key private.assignment_subpart_key;
  v_updated_at timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_assignment_execution(course.id, v_actor_profile_id, false)
  from public.courses as course where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if p_completed is null then
    raise sqlstate 'PT400' using message = 'bookmark_completion_required';
  end if;

  -- Assignment/version/subpart resolution and learner membership are one
  -- predicate, so staff, revoked learners, stale versions, and answer
  -- subparts receive the same not-found response.
  select course.id,
         assignment.id,
         assignment.course_definition_key,
         assignment.course_definition_release_id,
         assignment.assignment_definition_id,
         assignment.assignment_version_id,
         assignment.assignment_key,
         version.assignment_version,
         subpart.id,
         subpart.subpart_key
  into v_course_id,
       v_assignment_id,
       v_course_definition_key,
       v_course_definition_release_id,
       v_assignment_definition_id,
       v_assignment_version_id,
       v_assignment_key,
       v_assignment_version,
       v_subpart_id,
       v_subpart_key
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
   and assignment.availability = 'enabled'
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
   and version.assignment_version = p_assignment_version
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = version.id
   and subpart.assignment_definition_id = version.assignment_definition_id
   and subpart.assignment_key = version.assignment_key
   and subpart.subpart_key = p_subpart_key
   and subpart.subpart_type = 'bookmark'
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update of course;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  insert into private.assignment_bookmarks (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    subpart_id,
    subpart_key,
    completed
  )
  values (
    v_actor_profile_id,
    v_assignment_id,
    v_course_id,
    v_course_definition_key,
    v_course_definition_release_id,
    v_assignment_definition_id,
    v_assignment_version_id,
    v_assignment_key,
    v_subpart_id,
    v_subpart_key,
    p_completed
  )
  on conflict on constraint assignment_bookmarks_pkey do update
  set completed = excluded.completed
  returning assignment_bookmarks.updated_at into v_updated_at;

  return query
  select (select course.offering_key from public.courses as course where course.id = v_course_id),
         v_assignment_key::text,
         v_assignment_version::text,
         v_subpart_key::text,
         p_completed,
         v_updated_at;
end
$function$;

ALTER FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) OWNER TO "ainigma_function_owner";

ALTER TABLE "public"."courses"
  ADD CONSTRAINT "courses_definition_offering_unique" UNIQUE (course_definition_key, offering_key);

COMMENT ON COLUMN "public"."courses"."offering_key" IS 'Immutable term or cohort key, unique within a course definition. Web routes append it to the course definition key; the stored value stays separate.';

COMMENT ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) IS 'Publisher-only atomic assignment release. The expected release is a compare-and-swap fence and may be NULL only for an offering awaiting its first release.';

COMMENT ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) IS 'Publisher-only idempotent publication of release assignments into one offering.';

COMMENT ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp with time zone, text, text, uuid) IS 'Owner/instructor-only audited deadline extension; caller identity is derived from Auth.';

COMMENT ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) IS 'Return one retained answer and latest review to an active owner/instructor of the same offering.';

COMMENT ON FUNCTION "public"."get_my_assignment_progress"(text, text) IS 'Return the assignment identity, current learner subpart completion, points, bookmark state, deadline, and generation-lock summary.';

COMMENT ON FUNCTION "public"."get_my_course_progress"(text) IS 'Return current offering totals, repricing stable completed subparts using published points without rewriting award history.';

COMMENT ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) IS 'Owner/instructor offering-scoped progress review with an event-id keyset cursor; no answer or verifier material.';

COMMENT ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'Owner/instructor offering-scoped submission verdict review with a timestamp/UUID keyset cursor; no answer payload.';

COMMENT ON FUNCTION "public"."list_my_activity"(bigint, integer) IS 'Return one bounded keyset page of the authenticated learner activity history.';

COMMENT ON FUNCTION "public"."list_my_assignment_instances"(text, text) IS 'List learner-owned instance records and their non-secret connection descriptors.';

COMMENT ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'List the active learner own submission outcomes and latest review metadata without returning answer payloads.';

COMMENT ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) IS 'Append one offering-scoped owner/instructor review and atomically replace the current score/completion projection.';

COMMENT ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) IS 'Set one authenticated learner bookmark without affecting grading or generation locks.';

REVOKE ALL ON FUNCTION "private"."build_course_repository_name"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_course_repository"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_course_repository"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_repository"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_repository"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_roster"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_roster"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_roster"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_roster"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_activity"(bigint, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_activity"(bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_activity"(bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_activity"(bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_assignment_instances"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_assignment_instances"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_instances"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_instances"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_course_access_requests"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_course_access_requests"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_course_access_requests"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_course_access_requests"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_course_access"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_course_access"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_course_access"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_course_access"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_my_course_repository"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_my_course_repository"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_my_course_repository"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_my_course_repository"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) TO "authenticated";
