SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.publish_course_release_assignments (
  p_course_definition_release_id uuid,
  p_assignments                  jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_definition_key text;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing_version_id uuid;
  v_inserted integer := 0;
  v_already_published boolean;
begin
  if p_course_definition_release_id is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
  end if;

  -- One atomic mapping set per release; identical/subset retries are safe.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'assignment-release:' || p_course_definition_release_id::text, 0
  ));
  select exists (
    select 1 from private.course_release_assignments
    where course_definition_release_id = p_course_definition_release_id
  ) into v_already_published;

  select release.course_definition_key
  into v_course_definition_key
  from private.course_definition_releases as release
  where release.id = p_course_definition_release_id;

  if v_course_definition_key is null then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
    order by value->>'assignment_key'
  loop
    if v_item->>'assignment_key' is null or v_item->>'assignment_version' is null then
      raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_assignment_version := (v_item->>'assignment_version')::private.assignment_semver;

    select definition.id
    into v_definition_id
    from private.assignment_definitions as definition
    where definition.course_definition_key = v_course_definition_key
      and definition.assignment_key = v_assignment_key;

    select version.id
    into v_version_id
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition_id
      and version.assignment_version = v_assignment_version;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_version_not_registered';
    end if;

    if v_already_published and not exists (
      select 1 from private.course_release_assignments
      where course_definition_release_id = p_course_definition_release_id
        and assignment_key = v_assignment_key
    ) then
      raise sqlstate 'PT409' using message = 'release_assignment_set_published';
    end if;

    insert into private.course_release_assignments (
      course_definition_release_id,
      course_definition_key,
      assignment_definition_id,
      assignment_version_id,
      assignment_key
    )
    values (
      p_course_definition_release_id,
      v_course_definition_key,
      v_definition_id,
      v_version_id,
      v_assignment_key
    )
    on conflict (course_definition_release_id, assignment_key) do nothing
    returning assignment_version_id into v_existing_version_id;

    if v_existing_version_id is null then
      select release_assignment.assignment_version_id
      into strict v_existing_version_id
      from private.course_release_assignments as release_assignment
      where release_assignment.course_definition_release_id = p_course_definition_release_id
        and release_assignment.assignment_key = v_assignment_key;

      if v_existing_version_id <> v_version_id then
        raise sqlstate 'PT409' using message = 'release_assignment_mapping_conflict';
      end if;
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return v_inserted;
end
$function$;
