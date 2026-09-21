SET local check_function_bodies = off;

ALTER TABLE "public"."courses"
  ALTER COLUMN "course_definition_release_id" DROP NOT NULL;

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

  -- Serialize retries for one offering key before checking and inserting the row.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_offering_key, 0)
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
  for update;

  if found then
    if v_course.course_definition_key <> p_course_definition_key then
      raise sqlstate 'PT409' using message = 'offering_key_definition_conflict';
    end if;

    if v_course.course_definition_release_id is not null then
      raise sqlstate 'PT409' using message = 'course_offering_release_bound';
    end if;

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
    'initial live web-content course owner'
  );

  return v_course_id;
end
$function$;

ALTER FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
  WITH time zone, text, private.course_membership_verification, private.course_offering_status) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_course_offering_assignments (
  p_offering_key text,
  p_assignments  jsonb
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
  if p_offering_key is null or p_assignments is null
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
  where course.offering_key = p_offering_key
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

COMMENT ON COLUMN "public"."courses"."course_definition_release_id" IS 'Exact compiler release currently rendered for this offering; ended offerings stop advancing. TEMPORARY live-content mode permits NULL, which means the web app follows the deployed content for course_definition_key. Assignment publication and grading remain release-backed and require a non-null value.';

COMMENT ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp with time zone, timestamp
  with time zone, text, private.course_membership_verification, private.course_offering_status) IS 'Temporary maintenance-only bootstrap for a published offering that follows deployed web content. It intentionally leaves course_definition_release_id NULL; Auth user creation remains outside SQL, and assignment publication remains release-backed.';

COMMENT ON TABLE "private"."assignments" IS 'Stable offering assignment identities with current release/version pointers; evidence is independently pinned. Temporary live-web-content offerings with a NULL course release cannot publish assignments until they are migrated to a compiler release.';

COMMENT ON TABLE "public"."courses" IS 'Operational course offerings. Titles, navigation, and authored content remain in Git. During the temporary live-content phase, a published offering may follow the deployed web definition without a compiler release; release-backed assignment publication still requires a release.';

REVOKE ALL
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status)
  TO "ainigma_maintenance";
