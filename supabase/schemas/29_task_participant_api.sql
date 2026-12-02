-- Participant-facing generation and bookmark APIs.
-- Generation orchestration for artifact and instance backends will attach worker
-- operations in a later stage; this stage makes their pending candidate and
-- participant-task serialization durable.

create function public.request_task_generation(
  p_task_id uuid,
  p_task_version text,
  p_idempotency_key text
)
returns table (
  task_id uuid,
  task_key text,
  task_version text,
  backend private.task_backend,
  generation_id uuid,
  status private.task_generation_status,
  slot private.task_generation_slot,
  requested_at timestamptz,
  ready_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid;
  v_requested_version private.task_semver;
  v_idempotency_key private.task_idempotency_key;
  v_task private.tasks%rowtype;
  v_task_version private.task_semver;
  v_backend private.task_backend;
  v_state private.task_participant_states%rowtype;
  v_existing_generation private.task_generations%rowtype;
  v_current_generation private.task_generations%rowtype;
  v_deadline timestamptz;
  v_generation private.task_generations%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_participant(task.offering_id, v_actor_profile_id)
  from private.tasks as task where task.id = p_task_id;

  -- Resolve membership before validating caller-supplied version/key domains.
  -- An unauthorized task therefore has one stable outward error.
  select task.*
  into v_task
  from private.tasks as task
  join private.active_participants as membership
    on membership.offering_id = task.offering_id
   and membership.profile_id = v_actor_profile_id
  where task.id = p_task_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  if p_task_version is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'generation_request_required';
  end if;

  v_requested_version := p_task_version::private.task_semver;
  v_idempotency_key := p_idempotency_key::private.task_idempotency_key;

  select version.task_version, version.backend
  into v_task_version, v_backend
  from private.task_versions as version
  where version.id = v_task.task_version_id
    and version.task_definition_id = v_task.task_definition_id
    and version.task_key = v_task.task_key;

  -- This row is the serialization point for current/pending replacement
  -- requests and the future scoring/promotion transaction.
  insert into private.task_participant_states (
    profile_id,
    task_id,
    offering_id
  )
  values (
    v_actor_profile_id,
    v_task.id,
    v_task.offering_id
  )
  on conflict on constraint task_participant_states_pkey do nothing;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_actor_profile_id
    and state.task_id = v_task.id
  for update;

  -- Matching retries are returned after current authorization, even when the
  -- original generation is now superseded or the deadline has passed.
  select generation.*
  into v_existing_generation
  from private.task_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.task_id = v_task.id
    and generation.request_idempotency_key = v_idempotency_key;

  if found then
    if not exists (
      select 1
      from private.task_versions as version
      where version.id = v_existing_generation.task_version_id
        and version.task_definition_id = v_existing_generation.task_definition_id
        and version.task_version = v_requested_version
    ) then
      raise sqlstate 'PT409' using message = 'generation_idempotency_conflict';
    end if;

    return query
    select v_existing_generation.task_id,
           v_task.task_key::text,
           version.task_version::text,
           v_existing_generation.backend,
           v_existing_generation.generation_id,
           v_existing_generation.status,
           v_existing_generation.slot,
           v_existing_generation.requested_at,
           v_existing_generation.ready_at
    from private.task_versions as version
    where version.id = v_existing_generation.task_version_id
      and version.task_definition_id = v_existing_generation.task_definition_id;
    return;
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  if v_task.availability <> 'enabled' then
    raise sqlstate 'PT409' using message = 'task_unavailable';
  end if;

  if v_requested_version <> v_task_version then
    raise sqlstate 'PT409' using message = 'task_version_mismatch';
  end if;

  v_deadline := private.effective_task_deadline(
    v_task.id,
    v_task.offering_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  if exists (
    select 1
    from private.task_generations as generation
    where generation.profile_id = v_actor_profile_id
      and generation.task_id = v_task.id
      and generation.slot = 'pending'
  ) then
    raise sqlstate 'PT409' using message = 'generation_already_pending';
  end if;

  if v_backend = 'instance' then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(
        'pending-instance-generation:' || v_actor_profile_id::text,
        0
      )
    );

    if exists (
      select 1
      from private.task_generations as generation
      where generation.profile_id = v_actor_profile_id
        and generation.backend = 'instance'
        and generation.slot = 'pending'
    ) then
      raise sqlstate 'PT409' using message = 'instance_generation_already_pending';
    end if;
  end if;

  select generation.*
  into v_current_generation
  from private.task_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.task_id = v_task.id
    and generation.slot = 'current'
  for update;

  -- Downloadable tasks have one ready file set per published version.
  -- A fresh request key must not let participants replace their files/answers.
  -- Failed builds (no ready current generation) and newly published versions
  -- can still be generated. Instance-backed labs retain their lifecycle.
  if v_backend = 'artifact'
     and v_current_generation.status = 'ready'
     and v_current_generation.task_version_id = v_task.task_version_id then
    return query
    select v_current_generation.task_id,
           v_task.task_key::text,
           v_task_version::text,
           v_current_generation.backend,
           v_current_generation.generation_id,
           v_current_generation.status,
           v_current_generation.slot,
           v_current_generation.requested_at,
           v_current_generation.ready_at;
    return;
  end if;

  perform private.consume_task_request_limit(v_actor_profile_id);

  insert into private.task_generations (
    profile_id,
    task_id,
    offering_id,
    track_release_id,
    task_definition_id,
    task_version_id,
    backend,
    slot,
    status,
    request_idempotency_key
  )
  values (
    v_actor_profile_id,
    v_task.id,
    v_task.offering_id,
    v_task.track_release_id,
    v_task.task_definition_id,
    v_task.task_version_id,
    v_backend,
    'pending',
    'pending',
    v_idempotency_key
  )
  returning * into v_generation;

  -- Static tasks have no external work, so their candidate is
  -- completed and promoted within this same transaction. Artifact and instance
  -- candidates remain pending until the orchestration stage completes them.
  if v_backend = 'static' then
    if v_current_generation.generation_id is not null then
      update private.task_generations as generation
      set slot = null,
          status = 'superseded',
          superseded_at = clock_timestamp()
      where generation.generation_id = v_current_generation.generation_id;
    end if;

    update private.task_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning * into v_generation;
  else
    perform private.enqueue_task_generation_operation(v_generation.generation_id);
  end if;

  return query
  select v_generation.task_id,
         v_task.task_key::text,
         v_task_version::text,
         v_generation.backend,
         v_generation.generation_id,
         v_generation.status,
         v_generation.slot,
         v_generation.requested_at,
         v_generation.ready_at;
end
$function$;

create function public.get_my_task_generation(
  p_task_id uuid
)
returns table (
  task_id uuid,
  task_key text,
  current_generation_id uuid,
  current_status private.task_generation_status,
  current_task_version text,
  current_backend private.task_backend,
  pending_generation_id uuid,
  pending_status private.task_generation_status,
  pending_task_version text,
  pending_backend private.task_backend,
  generation_locked boolean,
  started_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
  v_task_key private.task_key;
begin
  v_actor_profile_id := private.current_profile_id();

  select task.offering_id, task.task_key
  into v_offering_id, v_task_key
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where task.id = p_task_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  return query
  select p_task_id,
         v_task_key::text,
         current_generation.generation_id,
         current_generation.status,
         current_version.task_version::text,
         current_generation.backend,
         pending_generation.generation_id,
         pending_generation.status,
         pending_version.task_version::text,
         pending_generation.backend,
         state.generation_locked_at is not null,
         state.started_at
  from (select 1) as anchor
  left join private.task_participant_states as state
    on state.profile_id = v_actor_profile_id
   and state.task_id = p_task_id
   and state.offering_id = v_offering_id
  left join private.task_generations as current_generation
    on current_generation.profile_id = v_actor_profile_id
   and current_generation.task_id = p_task_id
   and current_generation.slot = 'current'
  left join private.task_versions as current_version
    on current_version.id = current_generation.task_version_id
   and current_version.task_definition_id = current_generation.task_definition_id
  left join private.task_generations as pending_generation
    on pending_generation.profile_id = v_actor_profile_id
   and pending_generation.task_id = p_task_id
   and pending_generation.slot = 'pending'
  left join private.task_versions as pending_version
    on pending_version.id = pending_generation.task_version_id
   and pending_version.task_definition_id = pending_generation.task_definition_id;
end
$function$;

create function public.set_my_task_bookmark(
  p_offering_route_key text,
  p_task_key text,
  p_task_version text,
  p_stage_key text,
  p_completed boolean
)
returns table (
  offering_key text,
  task_key text,
  task_version text,
  stage_key text,
  completed boolean,
  updated_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
  v_task_id uuid;
  v_track_release_id uuid;
  v_task_definition_id uuid;
  v_task_version_id uuid;
  v_task_key private.task_key;
  v_task_version private.task_semver;
  v_stage_id uuid;
  v_stage_key private.task_stage_key;
  v_updated_at timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_participant(offering.id, v_actor_profile_id)
  from public.offerings as offering where offering.route_key = p_offering_route_key;

  if p_completed is null then
    raise sqlstate 'PT400' using message = 'bookmark_completion_required';
  end if;

  -- Task/version/stage resolution and participant membership are one
  -- predicate, so staff, revoked participants, stale versions, and answer
  -- stages receive the same not-found response.
  select offering.id,
         task.id,
         task.track_release_id,
         task.task_definition_id,
         task.task_version_id,
         task.task_key,
         version.task_version,
         stage.id,
         stage.stage_key
  into v_offering_id,
       v_task_id,
       v_track_release_id,
       v_task_definition_id,
       v_task_version_id,
       v_task_key,
       v_task_version,
       v_stage_id,
       v_stage_key
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
   and task.task_key = p_task_key
   and task.availability = 'enabled'
  join private.task_versions as version
    on version.id = task.task_version_id
   and version.task_definition_id = task.task_definition_id
   and version.task_key = task.task_key
   and version.task_version = p_task_version
  join private.task_version_stages as stage
    on stage.task_version_id = version.id
   and stage.task_definition_id = version.task_definition_id
   and stage.task_key = version.task_key
   and stage.stage_key = p_stage_key
   and stage.stage_type = 'bookmark'
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where offering.route_key = p_offering_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  insert into private.task_bookmarks (
    profile_id,
    task_id,
    offering_id,
    track_release_id,
    task_definition_id,
    task_version_id,
    stage_id,
    stage_key,
    completed
  )
  values (
    v_actor_profile_id,
    v_task_id,
    v_offering_id,
    v_track_release_id,
    v_task_definition_id,
    v_task_version_id,
    v_stage_id,
    v_stage_key,
    p_completed
  )
  on conflict on constraint task_bookmarks_pkey do update
  set completed = excluded.completed
  returning task_bookmarks.updated_at into v_updated_at;

  return query
  select (select offering.offering_key::text from public.offerings as offering where offering.id = v_offering_id),
         v_task_key::text,
         v_task_version::text,
         v_stage_key::text,
         p_completed,
         v_updated_at;
end
$function$;

comment on function public.request_task_generation(uuid, text, text) is
  'Participant-owned generation request with exact-version, deadline, lock, and idempotency enforcement.';
comment on function public.get_my_task_generation(uuid) is
  'Return only the authenticated participant current/pending generation summary.';
comment on function public.set_my_task_bookmark(text, text, text, text, boolean) is
  'Set one authenticated participant bookmark without affecting scoring or generation locks.';
