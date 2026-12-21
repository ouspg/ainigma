-- The participant lock (24_task_operations) precedes domain and queue locks
-- in every lifecycle path.
-- Workers have no standalone acknowledge API:
-- terminal domain state and PGMQ archival commit or roll back together.
create function private.sync_task_queue_delivery()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_queue text;
  v_id uuid;
begin
  if tg_table_name = 'task_instance_control_operations' then
    v_queue := 'cleanup_instance';
    v_id := new.control_operation_id;
  else
    v_queue := new.operation_kind::text;
    v_id := new.operation_id;
  end if;
  if new.status::text in ('completed', 'failed', 'cancelled') then
    perform private.task_queue_delivery(v_queue, v_id, 'archive');
  elsif new.status::text = 'claimed' then
    perform private.task_queue_delivery(v_queue, v_id, 'renew',
      greatest(1, least(3600, ceil(extract(epoch from new.lease_expires_at - clock_timestamp()))::integer)));
  end if;
  return new;
end
$function$;

create trigger task_operations_sync_delivery
after update of status, lease_expires_at on private.task_generation_operations
for each row execute function private.sync_task_queue_delivery();
create trigger task_controls_sync_delivery
after update of status, lease_expires_at on private.task_instance_control_operations
for each row execute function private.sync_task_queue_delivery();

-- Operator-registered authorization: the host may run this backend and
-- satisfies the version's required capabilities and labels. Versions are not
-- an authorization concern; see private.task_version_buildable.
create function private.worker_supports_task_version(p_worker_host_id uuid, p_version_id uuid)
returns boolean
language sql stable set search_path = ''
begin atomic
  select exists (
    select 1 from private.task_versions as version
    join private.worker_task_support as support
      on support.worker_host_id = p_worker_host_id
     and support.task_backend = version.backend
     and support.capabilities @> version.required_capabilities
     and support.labels @> version.required_labels
    where version.id = p_version_id
  );
end;

-- An artifact builder declares on every claim which task versions its
-- deployed contract builds: [{"track_key", "task_key", "version"}]. The
-- list only narrows what support already authorizes, so a stale or missing
-- entry leaves work queued instead of failing it.
create function private.valid_task_buildable(p_buildable jsonb)
returns boolean
language sql immutable set search_path = ''
begin atomic
  select case when pg_catalog.jsonb_typeof(p_buildable) is distinct from 'array' then false else
    pg_catalog.jsonb_array_length(p_buildable) <= 256
    and not exists (
      select 1 from pg_catalog.jsonb_array_elements(p_buildable) as declared(value)
      where not private.jsonb_matches_object_shape(declared.value,
          '{"track_key":"string","task_key":"string","version":"string"}')
        or not private.valid_task_semver(declared.value->>'version')
    ) end;
end;

create function private.task_version_buildable(p_version_id uuid, p_buildable jsonb)
returns boolean
language sql stable set search_path = ''
begin atomic
  select exists (
    select 1 from private.task_versions as version
    cross join lateral pg_catalog.jsonb_to_recordset(p_buildable)
      as declared(track_key text, task_key text, version text)
    where version.id = p_version_id
      and declared.track_key = version.track_key::text
      and declared.task_key = version.task_key::text
      and private.task_version_compatible(version.task_version,
        declared.version::private.task_semver)
  );
end;

-- Each call claims at most one compatible delivery. Cleanup uses host ownership,
-- not creation compatibility/capacity. Existing claim RPCs remain the single
-- implementation of all lifecycle, quota, membership and generation fences.
create function private.claim_next_task_work(
  p_process_generation uuid,
  p_operation_kind text,
  p_lease_seconds integer default 300,
  p_buildable jsonb default null
)
returns table (operation_id uuid, operation_kind text, claim jsonb)
language plpgsql security definer set search_path = ''
as $function$
declare
  v_host private.worker_hosts%rowtype;
  v_candidate record;
  v_claim jsonb;
begin
  if p_process_generation is null or p_operation_kind is null
    or p_operation_kind not in ('build_task_artifact', 'provision_instance', 'cleanup_instance')
    or not private.valid_worker_lease_seconds(p_lease_seconds)
    or (case when p_operation_kind = 'build_task_artifact'
      then not private.valid_task_buildable(p_buildable)
      else p_buildable is not null end) then
    raise sqlstate 'PT400' using message = 'invalid_task_delivery_request';
  end if;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  if not found or v_host.status <> 'active'
    or (p_operation_kind = 'build_task_artifact' and v_host.worker_kind <> 'artifact_builder')
    or (p_operation_kind <> 'build_task_artifact' and v_host.worker_kind <> 'instance_worker') then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  -- A static-only contract has no builds. Its authenticated poll can finish
  -- without scanning the queue or taking a lease.
  if p_buildable = '[]'::jsonb then
    return;
  end if;

  for v_candidate in
    select operation.operation_id as id, operation.offering_id, operation.profile_id,
      operation.requested_at
    from private.task_generation_operations as operation
    join private.task_generations as generation using (generation_id)
    where p_operation_kind <> 'cleanup_instance'
      and operation.operation_kind::text = p_operation_kind
      and (operation.status = 'queued' or
        (operation.status = 'claimed' and (
          operation.lease_expires_at <= clock_timestamp()
          -- A new process generation on this *same host* fences its
          -- predecessor.  It may recover that predecessor's operation
          -- immediately; it never steals a live lease from another host.
          or (operation.worker_host_id = v_host.worker_host_id
              and operation.process_generation is distinct from p_process_generation)
        )))
      and generation.slot = 'pending' and generation.status = 'pending'
      and (
        p_operation_kind <> 'provision_instance'
        or (private.instance_worker_serves_generation(v_host.worker_host_id, generation.generation_id)
          and (operation.status = 'claimed' or not exists (select from private.managed_participants m
            where m.profile_id = generation.profile_id)
            or private.worker_route_ready(v_host.worker_host_id)))
      )
      and private.worker_supports_task_version(v_host.worker_host_id, generation.task_version_id)
      and (
        p_operation_kind <> 'build_task_artifact'
        or (private.worker_builds_release(v_host.worker_host_id, generation.track_release_id)
          and not exists (select 1 from private.managed_participants m
            where m.profile_id = generation.profile_id and m.deadline <= statement_timestamp())
          and case when not exists (select 1 from private.worker_release_registrations b
            where b.worker_host_id = v_host.worker_host_id and b.process_generation = p_process_generation) then
            private.task_version_buildable(generation.task_version_id, p_buildable)
          else exists (
            select 1 from private.task_versions v
            where v.id = generation.task_version_id and p_buildable @> jsonb_build_array(
              jsonb_build_object('track_key', v.track_key, 'task_key', v.task_key, 'version', v.task_version))
          ) end)
      )
    union all
    select control.control_operation_id, control.offering_id, control.profile_id,
      control.requested_at
    from private.task_instance_control_operations as control
    join private.task_instances as instance
      on instance.instance_id = control.instance_id
     and instance.instance_incarnation = control.instance_incarnation
    where p_operation_kind = 'cleanup_instance' and instance.worker_host_id = v_host.worker_host_id
      and private.instance_worker_serves_generation(v_host.worker_host_id, instance.generation_id)
      and (control.status = 'queued' or
        (control.status = 'claimed' and (
          control.lease_expires_at <= clock_timestamp()
          or (control.worker_host_id = v_host.worker_host_id
              and control.process_generation is distinct from p_process_generation)
        )))
    order by requested_at, id
    limit 100
  loop
    begin
      -- A busy participant is skipped, not waited for: the loop takes participants in
      -- delivery order, not lock order, so it never waits for one while it
      -- may hold another.
      if not private.try_lock_participant(v_candidate.offering_id, v_candidate.profile_id) then
        continue;
      end if;
      -- A new process generation has already fenced its predecessor in the
      -- domain rows. Release only that predecessor's PGMQ visibility before
      -- reading, so recovery is immediate instead of waiting for the old
      -- visibility timeout. A lease belonging to another host is never
      -- released here.
      if p_operation_kind = 'cleanup_instance' then
        if exists (
          select 1
          from private.task_instance_control_operations as control
          where control.control_operation_id = v_candidate.id
            and control.status = 'claimed'
            and control.worker_host_id = v_host.worker_host_id
            and control.process_generation is distinct from p_process_generation
        ) then
          perform private.task_queue_delivery(p_operation_kind, v_candidate.id, 'release');
        end if;
      elsif exists (
        select 1
        from private.task_generation_operations as operation
        where operation.operation_id = v_candidate.id
          and operation.status = 'claimed'
          and operation.worker_host_id = v_host.worker_host_id
          and operation.process_generation is distinct from p_process_generation
      ) then
        perform private.task_queue_delivery(p_operation_kind, v_candidate.id, 'release');
      end if;
      if not private.task_queue_delivery(p_operation_kind, v_candidate.id, 'read', p_lease_seconds) then
        continue;
      end if;
      if p_operation_kind = 'build_task_artifact' then
        select to_jsonb(result) into v_claim
        from private.claim_task_artifact_build(v_candidate.id, p_process_generation, p_lease_seconds) as result;
        -- One managed profile per run. Replacement builds need the same flag
        -- scope while normal teaching generations retain generation scope.
        if exists (select 1 from private.managed_participants as participant
                   where participant.profile_id = v_candidate.profile_id
                     and participant.offering_id = v_candidate.offering_id) then
          v_claim := v_claim || jsonb_build_object('managed_profile_id', v_candidate.profile_id);
        end if;
      elsif p_operation_kind = 'provision_instance' then
        -- Reclaims retain the generation's settings even after the offering advances.
        select to_jsonb(result) || jsonb_strip_nulls(jsonb_build_object(
          'service', mapping.service, 'sandbox_limits', mapping.sandbox_limits))
        into v_claim
        from private.claim_task_instance_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result
        join private.task_generations as generation using (generation_id)
        join private.track_release_tasks as mapping using (track_release_id, task_definition_id, task_version_id);
      else
        select to_jsonb(result) into v_claim
        from private.claim_task_instance_cleanup(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      end if;
      if v_claim is null then
        continue;
      end if;
      return query select v_candidate.id, p_operation_kind, v_claim;
      return;
    exception when sqlstate 'PT409' or sqlstate 'PT403' then
      -- Capacity/authorization may change between discovery and claim. The
      -- subtransaction rolls back visibility as well as partial reservations.
      continue;
    end;
  end loop;
end
$function$;

-- Inputs are resolved from committed catalog/provenance, never queue JSON.
-- The builder reads the compiler output; the instance worker reads its finished image.
create function private.get_task_work_input(p_operation_id uuid, p_lease_token uuid)
returns table (
  input_schema_version integer, generation_id uuid, task_key text,
  task_version text, backend text, source_ref text, source_digest text,
  image_ref text, image_digest text, track_key text
)
language plpgsql security definer set search_path = ''
as $function$
declare
  v_operation private.task_generation_operations%rowtype;
  v_host private.worker_hosts%rowtype;
begin
  perform private.lock_active_participant(operation.offering_id, operation.profile_id)
  from private.task_generation_operations as operation where operation.operation_id = p_operation_id;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  select * into v_operation from private.task_generation_operations as operation
  where operation.operation_id = p_operation_id and operation.status = 'claimed'
    and private.holds_worker_lease(v_host, operation, p_lease_token) and operation.lease_expires_at > clock_timestamp()
    and v_host.status = 'active'
    and ((v_host.worker_kind = 'artifact_builder' and operation.operation_kind = 'build_task_artifact')
      or (v_host.worker_kind = 'instance_worker' and operation.operation_kind = 'provision_instance'));
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
  return query
  select 1, generation.generation_id, task.task_key::text,
    version.task_version::text, generation.backend::text,
    case when v_host.worker_kind = 'artifact_builder' then release.artifact_ref end,
    source.digest,
    case when v_host.worker_kind = 'instance_worker' then image.image_ref end,
    case when v_host.worker_kind = 'instance_worker' then image.image_digest end,
    task.track_key::text
  from private.task_generations as generation
  join private.tasks as task on task.id = generation.task_id
  join private.task_versions as version on version.id = generation.task_version_id
  join private.track_releases as release on release.id = generation.track_release_id
  left join lateral (
    select private.worker_release_source(v_host.worker_host_id, generation.track_release_id) as digest
    where v_host.worker_kind = 'artifact_builder'
  ) as source on true
  left join private.task_instance_images as image on image.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and (v_host.worker_kind <> 'artifact_builder'
      or (source.digest is not null
        and not exists (select 1 from private.managed_participants m
          where m.profile_id = generation.profile_id and m.deadline <= clock_timestamp())))
    and (
      v_host.worker_kind <> 'instance_worker'
      or (image.generation_id is not null
        and private.instance_worker_serves_generation(v_host.worker_host_id, generation.generation_id))
    )
    and private.worker_supports_task_version(v_host.worker_host_id, version.id);
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
end
$function$;

-- The private layer is already in the committed image. Only the admission
-- deadline accompanies it across the provision lease boundary.
create function private.get_task_instance_input(p_operation_id uuid, p_lease_token uuid)
returns table (image_ref text, image_digest text, deadline_epoch bigint)
language plpgsql security definer set search_path = ''
as $function$
begin
  select work.image_ref, work.image_digest,
    case when participant.profile_id is not null then floor(extract(epoch from instance.expires_at))::bigint end
  into image_ref, image_digest, deadline_epoch
  from private.get_task_work_input(p_operation_id, p_lease_token) as work
  join private.task_instances as instance on instance.generation_id = work.generation_id
  left join private.managed_participants as participant using (profile_id, offering_id)
  where work.image_ref is not null and instance.state = 'provisioning'
    and instance.operation_id = p_operation_id and instance.provision_lease_token = p_lease_token
    and instance.provisioning_deadline_at > clock_timestamp() and instance.expires_at > clock_timestamp();
  if not found then
    raise sqlstate 'PT404' using message = 'task_work_not_found';
  end if;
  if deadline_epoch is not null and image_ref is distinct from 'sha256:' || image_digest then
    raise sqlstate 'PT409' using message = 'invalid_managed_image';
  end if;
  return next;
end
$function$;
