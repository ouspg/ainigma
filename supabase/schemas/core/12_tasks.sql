-- Stable offering identities point to the current published contract.
-- Generations and scoring evidence retain their own immutable release context.

create table private.tasks (
  id uuid primary key default gen_random_uuid(),
  offering_id uuid not null,
  track_key private.track_key not null,
  track_release_id uuid not null,
  task_definition_id uuid not null,
  task_version_id uuid not null,
  task_key private.task_key not null,
  category_id uuid not null,
  availability private.task_availability not null default 'enabled',
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint tasks_offering_fkey foreign key (
    offering_id,
    track_key
  ) references public.offerings (id, track_key) on delete restrict,
  constraint tasks_release_fkey foreign key (
    track_release_id,
    track_key
  ) references private.track_releases (id, track_key) on delete restrict,
  constraint tasks_definition_fkey foreign key (
    task_definition_id,
    track_key,
    task_key
  ) references private.task_definitions (id, track_key, task_key) on delete restrict,
  constraint tasks_version_fkey foreign key (
    task_version_id,
    task_definition_id,
    task_key
  ) references private.task_versions (id, task_definition_id, task_key) on delete restrict,
  constraint tasks_group_fkey foreign key (
    category_id,
    offering_id
  ) references private.categories (id, offering_id) on delete restrict,
  constraint tasks_release_mapping_fkey foreign key (
    track_release_id,
    track_key,
    task_definition_id,
    task_version_id,
    task_key
  ) references private.track_release_tasks (
    track_release_id,
    track_key,
    task_definition_id,
    task_version_id,
    task_key
  ) on delete restrict,
  constraint tasks_id_offering_unique unique (id, offering_id),
  constraint tasks_offering_key_unique unique (offering_id, task_key),
  constraint tasks_generation_parent_unique unique (id, offering_id, task_definition_id)
);

create index tasks_offering_group_idx
  on private.tasks (offering_id, category_id, task_key);
create index tasks_definition_idx
  on private.tasks (task_definition_id, offering_id);
create index tasks_release_idx
  on private.tasks (track_release_id, offering_id, task_key);

create trigger tasks_set_updated_at
before update on private.tasks
for each row execute function private.set_updated_at();

create function private.effective_task_deadline(
  p_task_id uuid,
  p_offering_id uuid,
  p_profile_id uuid
)
returns timestamptz
language sql
stable
security definer
set search_path = ''
begin atomic
  select case when managed.offering_id is null
    then private.effective_category_deadline(task.category_id, task.offering_id, p_profile_id)
    else participant.deadline
  end
  from private.tasks as task
  left join private.managed_offerings as managed on managed.offering_id = task.offering_id
  left join private.managed_participants as participant
    on participant.offering_id = task.offering_id and participant.profile_id = p_profile_id
  where task.id = p_task_id
    and task.offering_id = p_offering_id;
end;

-- Registering offering tasks is a publisher action. Natural keys make
-- retries safe. Version advancement updates the live pointer, never the
-- immutable context of an existing generation.
create function private.publish_offering_tasks(
  p_offering_route_key text,
  p_tasks jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
  v_track_key text;
  v_release_id uuid;
  v_item jsonb;
  v_task_key private.task_key;
  v_category_key private.category_key;
  v_deadline timestamptz;
  v_group_id uuid;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing private.tasks%rowtype;
  v_ingress_policy jsonb;
  v_inserted integer := 0;
begin
  if p_offering_route_key is null or p_tasks is null
    or pg_catalog.jsonb_typeof(p_tasks) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_task_publication';
  end if;

  select offering.id,
         offering.track_key,
         offering.track_release_id
  into v_offering_id,
       v_track_key,
       v_release_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key
  for no key update;

  if v_offering_id is null then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  if v_release_id is null then
    raise sqlstate 'PT409' using message = 'offering_release_required_for_tasks';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_tasks) as item(value)
  loop
    if v_item->>'task_key' is null or v_item->>'category_key' is null then
      raise sqlstate 'PT400' using message = 'invalid_task_publication';
    end if;

    v_task_key := (v_item->>'task_key')::private.task_key;
    v_category_key := (v_item->>'category_key')::private.category_key;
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
    from private.categories as group_row
    where group_row.offering_id = v_offering_id
      and group_row.category_key = v_category_key
    for update;

    if v_group_id is null then
      insert into private.categories (
        offering_id,
        category_key,
        submission_deadline
      )
      values (v_offering_id, v_category_key, v_deadline)
      returning id into v_group_id;
    end if;
    -- Publication initializes new groups only. Existing deadlines belong to
    -- the audited staff API, so release retries cannot undo their extensions.

    select release_task.task_definition_id,
           release_task.task_version_id
    into v_definition_id,
         v_version_id
    from private.track_release_tasks as release_task
    where release_task.track_release_id = v_release_id
      and release_task.track_key = v_track_key
      and release_task.task_key = v_task_key;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'task_not_published_in_release';
    end if;

    insert into private.tasks (
      offering_id,
      track_key,
      track_release_id,
      task_definition_id,
      task_version_id,
      task_key,
      category_id
    )
    values (
      v_offering_id,
      v_track_key,
      v_release_id,
      v_definition_id,
      v_version_id,
      v_task_key,
      v_group_id
    )
    on conflict (offering_id, task_key) do nothing
    returning * into v_existing;

    if v_existing.id is null then
      select task.*
      into strict v_existing
      from private.tasks as task
      where task.offering_id = v_offering_id
        and task.task_key = v_task_key
      for update;

      if v_existing.task_definition_id <> v_definition_id
        or v_existing.category_id <> v_group_id
      then
        raise sqlstate 'PT409' using message = 'task_publication_conflict';
      end if;

      update private.tasks
      set track_release_id = v_release_id,
          task_version_id = v_version_id
      where id = v_existing.id
        and (track_release_id <> v_release_id
          or task_version_id <> v_version_id);
    else
      v_inserted := v_inserted + 1;
    end if;

    perform private.publish_task_ingress_policy(
      v_existing.id,
      v_ingress_policy
    );
  end loop;

  return v_inserted;
end
$function$;

comment on table private.tasks is
  'Stable offering task identities with current release/version pointers; evidence is independently pinned. A rolling offering with a NULL track release cannot publish tasks until its first release is published.';
comment on function private.publish_offering_tasks(text, jsonb) is
  'Publisher-only idempotent publication of release tasks into one offering.';

-- Instance sandboxes expire with their task deadline and both provisioning
-- and challenge connections are refused without one, so an instance task
-- must never sit in a deadline-less group. The rule validates committed rows, so
-- it also covers release advancement, later task moves and direct SQL
-- instead of every caller having to remember it.
create function private.assert_instance_task_deadline()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_group_id uuid;
begin
  if tg_table_name = 'categories' then
    v_group_id := new.id;
  else
    v_group_id := new.category_id;
  end if;
  if exists (
    select 1
    from private.categories as group_row
    join private.tasks as task
      on task.category_id = group_row.id
    join private.task_versions as version
      on version.id = task.task_version_id
    where group_row.id = v_group_id
      and group_row.submission_deadline is null
      and not exists (
        select 1 from private.managed_offerings where offering_id = task.offering_id
      )
      and version.backend = 'instance'
  ) then
    raise sqlstate 'PT400' using message = 'instance_task_deadline_required';
  end if;
  return null;
end
$function$;

create trigger tasks_require_instance_deadline
after insert or update on private.tasks
for each row execute function private.assert_instance_task_deadline();
create trigger categories_require_instance_deadline
after insert or update on private.categories
for each row execute function private.assert_instance_task_deadline();

-- Ordinary release advancement updates only mapped contracts. An omitted
-- task remains available in this offering until explicitly disabled.
create function private.advance_offering_task_contracts()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if old.track_release_id is not null and old.track_release_id is distinct from new.track_release_id
    and exists (select 1 from private.managed_offerings where offering_id = new.id)
  then
    raise sqlstate 'PT409' using message = 'offering_release_pinned';
  end if;
  update private.tasks as task
  set track_release_id = mapping.track_release_id,
      task_version_id = mapping.task_version_id
  from private.track_release_tasks as mapping
  where task.offering_id = new.id
    and mapping.track_release_id = new.track_release_id
    and mapping.task_definition_id = task.task_definition_id
    and mapping.task_key = task.task_key
    and (task.track_release_id <> mapping.track_release_id
      or task.task_version_id <> mapping.task_version_id);
  return new;
end
$function$;

create trigger offerings_advance_task_contracts
after update of track_release_id on public.offerings
for each row execute function private.advance_offering_task_contracts();
