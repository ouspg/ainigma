SET local check_function_bodies = off;

ALTER TABLE "private"."track_release_tasks"
  ADD COLUMN "service" jsonb;

CREATE OR REPLACE FUNCTION private.claim_next_task_work (
  p_process_generation uuid,
  p_operation_kind     text,
  p_lease_seconds      integer DEFAULT 300,
  p_buildable          jsonb   DEFAULT NULL::jsonb
)
  RETURNS TABLE (
    operation_id   uuid,
    operation_kind text,
    claim          jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
        -- Reclaims use the same immutable service even after the offering advances.
        select to_jsonb(result) || jsonb_strip_nulls(jsonb_build_object('service', mapping.service))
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

CREATE OR REPLACE FUNCTION private.publish_task_release (
  p_offering_route_key  text,
  p_release_id          uuid,
  p_tasks               jsonb,
  p_expected_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering public.offerings%rowtype;
  v_item jsonb;
  v_part_json jsonb;
  v_part private.task_stage_input;
  v_points private.exact_fraction_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.task_capability[];
  v_mapping jsonb := '[]'::jsonb;
  v_offering_tasks jsonb := '[]'::jsonb;
  v_count integer;
begin
  if p_tasks is null or jsonb_typeof(p_tasks) <> 'array'
    or p_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_task_publication';
  end if;
  if jsonb_array_length(p_tasks) = 0 then
    raise sqlstate 'PT400' using message = 'empty_task_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_tasks) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"task_key":"string","task_version":"string","backend":"string","category_key":"string","points":"object","stages":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string","ingress_policy":"object","service":"object"}'))
    or (select count(*) <> count(distinct value->>'task_key') from jsonb_array_elements(p_tasks)) then
    raise sqlstate 'PT400' using message = 'invalid_task_publication';
  end if;
  select * into v_offering from public.offerings where route_key = p_offering_route_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'offering_not_found'; end if;
  if v_offering.status = 'archived' then
    raise sqlstate 'PT409' using message = 'offering_archived';
  end if;
  if v_offering.track_release_id is distinct from p_expected_release_id
    and v_offering.track_release_id is distinct from p_release_id then
    raise sqlstate 'PT409' using message = 'track_release_changed';
  end if;
  if not exists (select 1 from private.track_releases
    where id = p_release_id and track_key = v_offering.track_key) then
    raise sqlstate 'PT404' using message = 'track_release_not_found';
  end if;
  -- Match the lower-level release publisher's lock order before registering
  -- stages. Sort natural keys so multi-task publications also agree.
  perform pg_advisory_xact_lock(hashtextextended('task-release:' || p_release_id::text, 0));
  for v_item in select value from jsonb_array_elements(p_tasks) order by value->>'task_key'
  loop
    v_definition_id := private.register_task_definition(v_offering.track_key, v_item->>'task_key');
    v_points := private.parse_exact_fraction_input(v_item->'points');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_task_publication';
    end if;
    select coalesce(array_agg(value::private.task_capability), '{}'::private.task_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_task_version(v_definition_id, v_item->>'task_version',
      (v_item->>'backend')::private.task_backend, v_points.numerator,
      v_points.denominator, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'stages') as part(value)
      group by value->>'stage_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_task_stage';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'stages') order by value->>'stage_key'
    loop
      v_part := private.parse_task_stage_input(v_part_json);
      if v_item->>'backend' = 'static'
        and v_part.scoring_mode = 'automatic'
        and v_part.verifier_kind = 'generated'
      then
        raise sqlstate 'PT400' using message = 'static_task_requires_shared_verifier';
      end if;
      perform private.register_task_version_stage(v_version_id, v_part.stage_key,
        v_part.stage_type, v_part.weight, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes, v_part.scoring_mode,
        v_part.allow_generated_answer_reuse);
      if v_part.scoring_mode = 'automatic' and v_part.verifier_kind = 'shared' then
        perform private.register_shared_task_verifier(v_version_id, v_part.stage_key,
          v_part.shared_answer, v_part.pepper_id);
      end if;
    end loop;
    if (select count(*) from private.task_version_stages where task_version_id = v_version_id)
      <> jsonb_array_length(v_item->'stages') then
      raise sqlstate 'PT409' using message = 'task_stage_set_mismatch';
    end if;
    v_mapping := v_mapping || (jsonb_build_object('task_key', v_item->>'task_key',
      'task_version', v_item->>'task_version') || case when v_item ? 'service'
        then jsonb_build_object('service', v_item->'service') else '{}'::jsonb end);
    v_offering_tasks := v_offering_tasks || jsonb_build_object('task_key', v_item->>'task_key',
      'category_key', v_item->>'category_key', 'submission_deadline', v_item->>'submission_deadline',
      'ingress_policy', coalesce(nullif(v_item->'ingress_policy', 'null'::jsonb), '{}'::jsonb));
  end loop;
  perform private.publish_track_release_tasks(p_release_id, v_mapping);
  if (select count(*) from private.track_release_tasks where track_release_id = p_release_id)
    <> jsonb_array_length(p_tasks) then
    raise sqlstate 'PT409' using message = 'release_task_set_mismatch';
  end if;
  update public.offerings set track_release_id = p_release_id
  where id = v_offering.id and track_release_id is distinct from p_release_id;
  v_count := private.publish_offering_tasks(p_offering_route_key, v_offering_tasks);
  return v_count;
end
$function$;

CREATE OR REPLACE FUNCTION private.publish_track_release_tasks (
  p_track_release_id uuid,
  p_tasks            jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_track_key text;
  v_item jsonb;
  v_task_key private.task_key;
  v_task_version private.task_semver;
  v_definition_id uuid;
  v_version_id uuid;
  v_points_numerator integer;
  v_total_weight bigint;
  v_inserted integer := 0;
  v_already_published boolean;
begin
  if p_track_release_id is null or p_tasks is null
    or pg_catalog.jsonb_typeof(p_tasks) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_release_task_publication';
  end if;

  -- One atomic mapping set per release; identical/subset retries are safe.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-release:' || p_track_release_id::text, 0
  ));
  select exists (
    select 1 from private.track_release_tasks
    where track_release_id = p_track_release_id
  ) into v_already_published;

  select release.track_key
  into v_track_key
  from private.track_releases as release
  where release.id = p_track_release_id;

  if v_track_key is null then
    raise sqlstate 'PT404' using message = 'track_release_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_tasks) as item(value)
    order by value->>'task_key'
  loop
    if not private.jsonb_matches_object_shape(v_item,
      '{"task_key":"string","task_version":"string"}', '{"service":"object"}') then
      raise sqlstate 'PT400' using message = 'invalid_release_task_publication';
    end if;

    v_task_key := (v_item->>'task_key')::private.task_key;
    v_task_version := (v_item->>'task_version')::private.task_semver;

    select definition.id
    into v_definition_id
    from private.task_definitions as definition
    where definition.track_key = v_track_key
      and definition.task_key = v_task_key;

    select version.id, version.points_numerator
    into v_version_id, v_points_numerator
    from private.task_versions as version
    where version.task_definition_id = v_definition_id
      and version.task_version = v_task_version;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'task_version_not_registered';
    end if;

    select coalesce(sum(stage.weight), 0)
    into v_total_weight
    from private.task_version_stages as stage
    where stage.task_version_id = v_version_id;

    if v_points_numerator > 0 and v_total_weight = 0 then
      raise sqlstate 'PT400' using message = 'invalid_task_weight_total';
    end if;

    if v_already_published and not exists (
      select 1 from private.track_release_tasks
      where track_release_id = p_track_release_id
        and task_key = v_task_key
    ) then
      raise sqlstate 'PT409' using message = 'release_task_set_published';
    end if;

    insert into private.track_release_tasks (
      track_release_id,
      track_key,
      task_definition_id,
      task_version_id,
      task_key,
      service
    )
    values (
      p_track_release_id,
      v_track_key,
      v_definition_id,
      v_version_id,
      v_task_key,
      v_item->'service'
    )
    on conflict (track_release_id, task_key) do nothing;

    if found then
      v_inserted := v_inserted + 1;
    elsif not exists (
      select 1
      from private.track_release_tasks as release_task
      where release_task.track_release_id = p_track_release_id
        and release_task.task_key = v_task_key
        and release_task.task_version_id = v_version_id
        and release_task.service is not distinct from v_item->'service'
    ) then
      raise sqlstate 'PT409' using message = 'release_task_mapping_conflict';
    end if;
  end loop;

  return v_inserted;
end
$function$;

CREATE OR REPLACE FUNCTION private.valid_task_service (
  p_service jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (private.jsonb_matches_object_shape(p_service, '{"port": "number", "readiness": "object"}'::jsonb) AND private.jsonb_is_nonnegative_integer((p_service -> 'port'::text)) AND
   (((p_service -> 'port'::text) >= '1'::jsonb) AND ((p_service -> 'port'::text) <= '65535'::jsonb)) AND
         CASE
             WHEN ((p_service #>> '{readiness,type}'::text[]) = 'http'::text) THEN
               (private.jsonb_matches_object_shape((p_service -> 'readiness'::text), '{"path": "string", "type": "string", "status": "number"}'::jsonb) AND
               private.jsonb_is_nonnegative_integer((p_service #> '{readiness,status}'::text[])) AND
               (((p_service #> '{readiness,status}'::text[]) >= '200'::jsonb) AND ((p_service #> '{readiness,status}'::text[]) <= '299'::jsonb)) AND
               ((octet_length((p_service #>> '{readiness,path}'::text[])) >= 1) AND (octet_length((p_service #>> '{readiness,path}'::text[])) <= 256)) AND
               (((p_service #>> '{readiness,path}'::text[]) COLLATE "C") ~ '^/([a-zA-Z0-9._~-]+/)*[a-zA-Z0-9._~-]*$'::text) AND
               ((p_service #>> '{readiness,path}'::text[]) !~ '/[.]{1,2}(/|$)'::text))
             ELSE ((p_service -> 'readiness'::text) = ANY (ARRAY['{"type": "tcp"}'::jsonb, '{"type": "ssh"}'::jsonb]))
         END);
END;

ALTER FUNCTION "private"."valid_task_service"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_task_release_publication()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if new.service is not null and (not private.valid_task_service(new.service) or not exists (
    select 1 from private.task_versions where id = new.task_version_id and backend = 'instance'
  )) then
    raise sqlstate 'PT400' using message = 'invalid_task_service';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-contract:' || new.task_definition_id::text, 0
  ));
  -- The first publication pins the service for this version, including
  -- legacy absence. A publisher may omit the optional content digest.
  if exists (
    select 1 from private.track_release_tasks as mapping
    where mapping.task_definition_id = new.task_definition_id
      and mapping.task_version_id = new.task_version_id
      and mapping.service is distinct from new.service
  ) then
    raise sqlstate 'PT409' using message = 'release_task_mapping_conflict';
  end if;
  return new;
end
$function$;

REVOKE ALL ON FUNCTION "private"."valid_task_service"(jsonb) FROM PUBLIC;
