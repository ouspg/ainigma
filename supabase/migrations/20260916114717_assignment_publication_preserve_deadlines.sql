SET local check_function_bodies = off;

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
  end loop;

  return v_inserted;
end
$function$;
