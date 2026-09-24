-- Stable offering identities point to the current published contract.
-- Generations and grading evidence retain their own immutable release context.

create table private.assignments (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null,
  course_definition_key text not null,
  course_definition_release_id uuid not null,
  assignment_definition_id uuid not null,
  assignment_version_id uuid not null,
  assignment_key private.assignment_key not null,
  assignment_group_id uuid not null,
  availability private.assignment_availability not null default 'enabled',
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignments_course_fkey foreign key (
    course_id,
    course_definition_key
  ) references public.courses (id, course_definition_key) on delete restrict,
  constraint assignments_release_fkey foreign key (
    course_definition_release_id,
    course_definition_key
  ) references private.course_definition_releases (id, course_definition_key) on delete restrict,
  constraint assignments_definition_fkey foreign key (
    assignment_definition_id,
    course_definition_key,
    assignment_key
  ) references private.assignment_definitions (id, course_definition_key, assignment_key) on delete restrict,
  constraint assignments_version_fkey foreign key (
    assignment_version_id,
    assignment_definition_id,
    assignment_key
  ) references private.assignment_versions (id, assignment_definition_id, assignment_key) on delete restrict,
  constraint assignments_group_fkey foreign key (
    assignment_group_id,
    course_id
  ) references private.assignment_groups (id, course_id) on delete restrict,
  constraint assignments_release_mapping_fkey foreign key (
    course_definition_release_id,
    course_definition_key,
    assignment_definition_id,
    assignment_version_id,
    assignment_key
  ) references private.course_release_assignments (
    course_definition_release_id,
    course_definition_key,
    assignment_definition_id,
    assignment_version_id,
    assignment_key
  ) on delete restrict,
  constraint assignments_id_course_unique unique (id, course_id),
  constraint assignments_id_course_key_unique unique (id, course_id, assignment_key),
  constraint assignments_course_key_unique unique (course_id, assignment_key),
  constraint assignments_generation_parent_unique unique (
    id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  )
);

create index assignments_course_group_idx
  on private.assignments (course_id, assignment_group_id, assignment_key);
create index assignments_definition_idx
  on private.assignments (assignment_definition_id, course_id);
create index assignments_release_idx
  on private.assignments (course_definition_release_id, course_id, assignment_key);

create trigger assignments_set_updated_at
before update on private.assignments
for each row execute function private.set_updated_at();

create function private.effective_assignment_deadline(
  p_assignment_id uuid,
  p_course_id uuid,
  p_profile_id uuid
)
returns timestamptz
language sql
stable
security definer
set search_path = ''
begin atomic
  select private.effective_assignment_group_deadline(
    assignment.assignment_group_id,
    assignment.course_id,
    p_profile_id
  )
  from private.assignments as assignment
  where assignment.id = p_assignment_id
    and assignment.course_id = p_course_id;
end;

-- Registering offering assignments is a publisher action. Natural keys make
-- retries safe. Version advancement updates the live pointer, never the
-- immutable context of an existing generation.
create function private.publish_course_offering_assignments(
  p_course_route_key text,
  p_assignments jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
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

comment on table private.assignments is
  'Stable offering assignment identities with current release/version pointers; evidence is independently pinned. A rolling offering with a NULL course release cannot publish assignments until its first release is published.';
comment on function private.publish_course_offering_assignments(text, jsonb) is
  'Publisher-only idempotent publication of release assignments into one offering.';

-- Instance sandboxes expire with their assignment deadline and both provisioning
-- and challenge connections are refused without one, so an instance assignment
-- must never sit in a deadline-less group. The rule validates committed rows, so
-- it also covers release advancement, later assignment moves and direct SQL
-- instead of every caller having to remember it.
create function private.assert_instance_assignment_deadline()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_group_id uuid;
begin
  if tg_table_name = 'assignment_groups' then
    v_group_id := new.id;
  else
    v_group_id := new.assignment_group_id;
  end if;
  if exists (
    select 1
    from private.assignment_groups as group_row
    join private.assignments as assignment
      on assignment.assignment_group_id = group_row.id
    join private.assignment_versions as version
      on version.id = assignment.assignment_version_id
    where group_row.id = v_group_id
      and group_row.submission_deadline is null
      and version.backend = 'instance'
  ) then
    raise sqlstate 'PT400' using message = 'instance_assignment_deadline_required';
  end if;
  return null;
end
$function$;

create trigger assignments_require_instance_deadline
after insert or update on private.assignments
for each row execute function private.assert_instance_assignment_deadline();
create trigger assignment_groups_require_instance_deadline
after insert or update on private.assignment_groups
for each row execute function private.assert_instance_assignment_deadline();

-- Ordinary release advancement updates only mapped contracts. An omitted
-- assignment remains available in this offering until explicitly disabled.
create function private.advance_offering_assignment_contracts()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  update private.assignments as assignment
  set course_definition_release_id = mapping.course_definition_release_id,
      assignment_version_id = mapping.assignment_version_id
  from private.course_release_assignments as mapping
  where assignment.course_id = new.id
    and mapping.course_definition_release_id = new.course_definition_release_id
    and mapping.assignment_definition_id = assignment.assignment_definition_id
    and mapping.assignment_key = assignment.assignment_key
    and (assignment.course_definition_release_id <> mapping.course_definition_release_id
      or assignment.assignment_version_id <> mapping.assignment_version_id);
  return new;
end
$function$;

create trigger courses_advance_assignment_contracts
after update of course_definition_release_id on public.courses
for each row execute function private.advance_offering_assignment_contracts();
