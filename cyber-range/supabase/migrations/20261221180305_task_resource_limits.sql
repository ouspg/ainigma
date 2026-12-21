SET local check_function_bodies = off;

ALTER TABLE "private"."track_release_tasks"
  ADD COLUMN "sandbox_limits" jsonb;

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
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string","ingress_policy":"object","service":"object","sandbox_limits":"object"}'))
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
    -- Preserve explicit nulls so the mapping validator can reject them.
    select v_mapping || jsonb_object_agg(key, value) into v_mapping
    from jsonb_each(v_item) where key in ('task_key', 'task_version', 'service', 'sandbox_limits');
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
      '{"task_key":"string","task_version":"string"}', '{"service":"object","sandbox_limits":"object"}') then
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
      service,
      sandbox_limits
    )
    values (
      p_track_release_id,
      v_track_key,
      v_definition_id,
      v_version_id,
      v_task_key,
      v_item->'service',
      v_item->'sandbox_limits'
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
        and release_task.sandbox_limits is not distinct from v_item->'sandbox_limits'
    ) then
      raise sqlstate 'PT409' using message = 'release_task_mapping_conflict';
    end if;
  end loop;

  return v_inserted;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_challenges (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_result jsonb;
begin
  if p_body is distinct from '{}'::jsonb and (
    p_body is null or not private.jsonb_matches_object_shape(p_body, '{"after":"string"}')
    or not private.valid_sha256_hex(p_body->>'after')
  ) then
    raise sqlstate 'PT400' using message = 'invalid_catalog_request';
  end if;
  with available as (
    select m.* from private.range_manifests m
    where m.digest > coalesce(p_body->>'after', '')
      and private.managed_track_allowed(v_operator.track_key, m.track_key)
      and private.range_manifest_registered(m.digest, m.track_key)
    order by m.digest limit 65
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'track_key', m.track_key,
    'manifest_digest', m.digest, 'source_revision', m.source_revision, 'duration_seconds', m.duration_seconds,
    'tasks', (select jsonb_agg(jsonb_build_object('key', value->>'task_key',
        'version', value->>'task_version', 'points', value#>'{points,numerator}', 'alias', value->>'alias')
        || private.range_task_limits(value)
        order by ordinality)
      from jsonb_array_elements(m.task) with ordinality)) order by m.digest), '[]'::jsonb)
  into v_result from available m;
  if jsonb_array_length(v_result) > 64 then
    return jsonb_build_object('manifests', v_result - 64, 'next_after', v_result->63->>'manifest_digest');
  end if;
  return jsonb_build_object('manifests', v_result);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_evaluation_get (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_id uuid := private.range_visible_evaluation(v_operator, p_body);
  v_result jsonb;
begin
  -- Read status and every score in a single snapshot, even during closure.
  select private.range_evaluation_summary(e,v_operator.user_id) - 'trial_count' - 'finished_count'
    || jsonb_build_object('configurations', case when e.user_id = v_operator.user_id then e.configurations else
      (select jsonb_agg(case when value->>'provider' like 'compatible-_%'
        then value || '{"provider":"private"}'::jsonb else value end order by ordinality)
       from jsonb_array_elements(e.configurations) with ordinality) end, 'trials', (
      select jsonb_agg(jsonb_build_object(
        'configuration_index', t.configuration_index, 'repetition', t.repetition,
        'task_id', t.task_id, 'task_key', a.task_key, 'run_id', r.run_id,
        'pricing', private.range_pricing(r,e.pricing->t.configuration_index),
        'deleted', t.run_id is not null and r.run_id is null,
        'status', case when t.run_id is not null and r.run_id is null then 'cancelled' else coalesce(private.range_run_status(r),
          case when e.cancelled_at is null then 'queued' else 'cancelled' end) end,
        'reason', case when t.run_id is not null and r.run_id is null then 'Run deleted'
          when e.user_id <> v_operator.user_id then null when r.run_id is null then
          case when e.cancelled_at is not null then 'Evaluation cancelled' else null end
          else private.range_run_reason(r) end,
        'points', case when r.run_id is not null then private.range_awarded_points(r.profile_id, t.task_id) end,
        'max_points', v.points_numerator,
        'elapsed_ms', private.range_duration_ms(r.started_at, private.range_run_cutoff(r)))
        || settings.limits order by t.trial_id)
      from private.range_evaluation_trials t
      join private.tasks a on a.id = t.task_id
      join private.range_release_task_limits(e.release_id) settings on settings.task_key = a.task_key
      join private.task_versions v on v.id = a.task_version_id
      left join private.range_runs r on r.run_id = t.run_id and r.deleted_at is null
      where t.evaluation_id = e.evaluation_id
    )) into strict v_result
  from private.range_evaluations e where e.evaluation_id = v_id;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_http_task (
  p_task    jsonb,
  p_version text,
  p_ingress jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_contract jsonb;
begin
  if not private.jsonb_matches_object_shape(p_task,
    '{"key":"string","digest":"string","points":"number","stages":"array"}',
    '{"service":"object","sandbox_limits":"object","runner_limits":"object"}') then
    raise sqlstate 'PT400' using message = 'invalid_http_task';
  end if;
  if jsonb_array_length(p_task->'stages') not between 1 and 64 or exists (
    select 1 from jsonb_array_elements(p_task->'stages')
    where value is distinct from jsonb_build_object('id', value->>'id', 'weight', value->'weight',
      'required', true, 'flag', '{"kind":"pure_random"}'::jsonb)
  ) then raise sqlstate 'PT400' using message = 'invalid_http_stages'; end if;

  select jsonb_build_object('task_key', p_task->>'key', 'task_version', p_version,
    'backend', 'instance', 'category_key', 'http', 'ingress_policy', p_ingress,
    'points', jsonb_build_object('numerator', p_task->'points', 'denominator', 1),
    'stages', jsonb_agg(private.range_http_stage(value->>'id', value->'weight') order by ordinality))
  into v_contract from jsonb_array_elements(p_task->'stages') with ordinality;
  if p_task ? 'service' then
    v_contract := v_contract || jsonb_build_object('service', p_task->'service');
  end if;
  v_contract := v_contract || private.range_task_limits(p_task);
  if private.range_valid_http_task(v_contract) is not true then
    raise sqlstate 'PT400' using message = 'invalid_http_task';
  end if;
  return v_contract;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_publish_manifest (
  p_operator      private.range_operators,
  p_source_digest text,
  p_task_keys     jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_manifest private.range_manifests;
  v_existing private.range_manifests;
  v_versions bytea;
  v_release private.range_releases;
  v_route text;
  v_key text;
  v_tasks jsonb;
begin
  select * into v_manifest from private.range_manifests
  where digest = p_source_digest and private.managed_track_allowed(p_operator.track_key, track_key);
  if not found then raise sqlstate 'PT404' using message = 'manifest_not_found'; end if;
  -- Serialize publications, including approvals made at two different Git
  -- revisions. A replay always returns the original offering and task IDs.
  perform private.lock_offering_key(v_manifest.track_key, 'range-publication');
  if p_task_keys is not null then
    -- Inventory keys are unique. Matching every requested entry exactly once
    -- rejects duplicates, non-string keys, aliases and foreign tasks together.
    select jsonb_agg(value order by (value->>'task_key') collate "C") into v_tasks
    from jsonb_array_elements(case when jsonb_typeof(v_manifest.task) = 'array'
      then v_manifest.task else jsonb_build_array(v_manifest.task) end)
    where p_task_keys ? (value->>'task_key');
    if jsonb_array_length(v_tasks) is distinct from jsonb_array_length(p_task_keys) then
      raise sqlstate 'PT400' using message = 'invalid_task_selection';
    end if;
    -- Full selections retain the original digest, task order and legacy policy.
    if jsonb_typeof(v_manifest.task) = 'array' then
      if jsonb_array_length(v_tasks) < jsonb_array_length(v_manifest.task) then
        v_manifest := private.range_record_manifest(v_manifest.track_key, v_manifest.source_revision,
          v_manifest.duration_seconds, v_tasks, (v_manifest.policy->>'ticket_ttl_seconds')::integer);
      end if;
    end if;
  end if;
  v_versions := private.range_hash(private.range_versions(v_manifest.task, v_manifest.image_digest)::text);
  select m.* into v_existing from private.range_manifests m
  join private.range_releases r using (digest)
  where m.track_key = v_manifest.track_key
    and private.range_hash(private.range_versions(m.task, m.image_digest)::text) = v_versions
  -- The same versions may have several approvals with different runner
  -- limits. Prefer an exact replay, including across source revisions.
  order by m.digest = v_manifest.digest desc,
    (m.task @> v_manifest.task and v_manifest.task @> m.task) desc, m.digest limit 1;
  if found then
    if v_existing.duration_seconds <> v_manifest.duration_seconds or v_existing.policy <> v_manifest.policy
      or (case when jsonb_typeof(v_manifest.task) = 'array' and jsonb_typeof(v_existing.task) = 'array'
        then exists (
          select value - 'runner_limits' from jsonb_array_elements(v_manifest.task)
          except
          select value - 'runner_limits' from jsonb_array_elements(v_existing.task)
        )
        else exists (
          select contract - 'runner_limits', image_digest from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
          except
          select contract - 'runner_limits', image_digest from private.range_manifest_items(v_existing.task, v_existing.image_digest)
        ) end)
    then raise sqlstate 'PT409' using message = 'release_settings_or_content_conflict'; end if;
    if not exists (
        select contract from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
        except
        select contract from private.range_manifest_items(v_existing.task, v_existing.image_digest)
    ) then v_manifest := v_existing; end if;
  end if;
  v_key := 'r' || v_manifest.digest;
  select * into v_release from private.range_releases where digest = v_manifest.digest;
  if not found then
    if not private.range_manifest_registered(p_source_digest, v_manifest.track_key) then
      raise sqlstate 'PT409' using message = 'builder_registration_required';
    end if;
    perform private.register_track(v_manifest.track_key);
    v_release.release_id := private.register_track_release(v_manifest.track_key,
      v_manifest.source_revision, v_manifest.digest, v_manifest.image_ref);
    perform private.range_link_release_sources(v_release.release_id, null);
    if not private.range_release_registered(v_release.release_id) then
      raise sqlstate 'PT409' using message = 'builder_registration_required';
    end if;
    v_release.offering_id := private.provision_live_offering(v_key, v_manifest.track_key,
      'Range ' || left(v_manifest.digest, 12), p_operator.user_id);
    perform private.pin_managed_offering(v_release.offering_id);
    select route_key into strict v_route from public.offerings where id = v_release.offering_id;
    -- Runner limits belong to this approval. Only sandbox settings travel
    -- into the core task contract and its content digest.
    -- In a mixed release, a task without service retains its legacy version
    -- digest even though a sibling now declares a different port or probe.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract - 'ingress_policy', image_digest,
        case when not contract ? 'service' and not v_manifest.policy ? 'port'
          then private.range_layer_policy((v_manifest.policy->>'ticket_ttl_seconds')::integer)
          else v_manifest.policy end - 'ticket_ttl_seconds')::text), 'hex'))
      order by item_no)
    into v_tasks from (
      select item_no, contract - 'runner_limits' as contract, image_digest
      from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
    ) as core_tasks;
    perform private.publish_task_release(v_route, v_release.release_id, v_tasks, null);
    select id into strict v_release.task_id from private.tasks
    where offering_id = v_release.offering_id and task_key = v_tasks->0->>'task_key';
    insert into private.range_releases (release_id, digest, offering_id, task_id)
    values (v_release.release_id, v_manifest.digest, v_release.offering_id, v_release.task_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('publish', p_operator.user_id, v_release.release_id);
  end if;
  perform private.range_require_staff(p_operator.user_id, v_release.offering_id);
  select route_key into strict v_route from public.offerings where id = v_release.offering_id;
  select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key) order by item_no)
  into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
  join private.tasks t on t.task_key = m.contract->>'task_key'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id;
  return jsonb_build_object('release_id', v_release.release_id, 'offering_id', v_release.offering_id,
    'route_key', v_route, 'task_id', v_release.task_id, 'tasks', v_tasks);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_release_history (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_after uuid;
  v_release uuid;
  v_page jsonb;
  v_next uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{}', '{"after":"string","release_id":"string"}')
    or (p_body ? 'after' and p_body ? 'release_id')
    or (p_body->>'after' is not null and not pg_input_is_valid(p_body->>'after', 'uuid'))
    or (p_body ? 'release_id' and pg_input_is_valid(p_body->>'release_id', 'uuid') is not true)
  then raise sqlstate 'PT400' using message = 'invalid_release_filter'; end if;
  v_after := (p_body->>'after')::uuid;
  v_release := (p_body->>'release_id')::uuid;
  with ordered as (
    select r.release_id, r.offering_id, r.digest, c.track_key, c.created_at,
      private.range_offering_access(v_operator.user_id, r.offering_id) as visible
    from private.range_releases r
    join private.track_releases c on c.id = r.release_id
    where private.managed_track_allowed(v_operator.track_key, c.track_key)
  ), history as (
    select *, lag(case when visible then release_id end) over (partition by track_key order by created_at, release_id) as previous_id
    from ordered
  ), page as (
    select * from history
    where visible and (v_release is null or release_id = v_release)
      and (v_after is null or (created_at, release_id) <
      (select created_at, release_id from history where release_id = v_after and visible))
    order by created_at desc, release_id desc limit 11
  ), inventories as materialized (
    select h.*, a.source_revision, a.duration_seconds, a.policy, a.task, a.image_digest,
      private.range_versions(a.task, a.image_digest) as versions,
      private.range_versions(b.task, b.image_digest) as previous_versions
    from page h join private.range_manifests a using (digest)
    left join private.range_releases prev on prev.release_id = h.previous_id
    left join private.range_manifests b on b.digest = prev.digest
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'track_key', h.track_key, 'release_id', h.release_id, 'published_at', h.created_at, 'previous_release_id', h.previous_id,
    'source_revision', h.source_revision, 'duration_seconds', h.duration_seconds,
    'ticket_ttl_seconds', coalesce((h.policy->>'ticket_ttl_seconds')::integer, 300),
    'version_digest', case when h.image_digest <> h.task#>>'{0,image_digest}'
      then h.image_digest else encode(private.range_hash(h.versions::text), 'hex') end,
    'tasks', (
      select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key,
        'version', i.contract->>'task_version', 'image_digest', i.image_digest,
        'previous_version', h.previous_versions->>t.task_key,
        'points', i.contract#>'{points,numerator}',
        'rate_limit_enabled', coalesce(p.rate_limit_enabled,
          (i.contract#>>'{ingress_policy,rate_limit_enabled}')::boolean, true),
        'max_concurrent_sessions', coalesce(p.max_concurrent_sessions::integer,
          (i.contract#>>'{ingress_policy,max_concurrent_sessions}')::integer, 8),
        'bucket_capacity', coalesce(p.bucket_capacity::integer,
          (i.contract#>>'{ingress_policy,bucket_capacity}')::integer, 60),
        'refill_tokens', coalesce(p.refill_tokens::integer,
          (i.contract#>>'{ingress_policy,refill_tokens}')::integer, 60),
        'refill_period_seconds', coalesce(p.refill_period_seconds::integer,
          (i.contract#>>'{ingress_policy,refill_period_seconds}')::integer, 60),
        'rolling_hour_limit', coalesce(p.rolling_hour_limit::integer,
          (i.contract#>>'{ingress_policy,rolling_hour_limit}')::integer, 1000))
        || private.range_task_limits(i.contract) order by i.item_no)
      from private.range_manifest_items(h.task, h.image_digest) i
      join private.tasks t on t.track_release_id = h.release_id and t.offering_id = h.offering_id
        and t.task_key = i.contract->>'task_key'
      left join private.task_ingress_policies p on p.task_id = t.id
        and p.revision = t.ingress_policy_revision
    ),
    'removed', array(select key from jsonb_object_keys(h.previous_versions) as k(key)
       where not h.versions ? key order by key)
  ) order by h.created_at desc, h.release_id desc), '[]'::jsonb) into v_page
  from inventories h;
  if jsonb_array_length(v_page) > 10 then
    v_next := (v_page->9->>'release_id')::uuid;
    v_page := v_page - 10;
  end if;
  return jsonb_build_object('releases', v_page, 'next_after', v_next);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_task_limits (
  p_task jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE(jsonb_object_agg(jsonb_each.key, jsonb_each.value), '{}'::jsonb)
  AS "coalesce"
    FROM jsonb_each(range_task_limits.p_task) jsonb_each(key, value)
   WHERE (jsonb_each.key = ANY (ARRAY['runner_limits'::text, 'sandbox_limits'::text]));
END;

CREATE OR REPLACE FUNCTION private.range_release_task_limits (
  p_release_id uuid
)
  RETURNS TABLE (
    task_key text,
    limits   jsonb
  )
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (item.contract ->> 'task_key'::text),
     private.range_task_limits(item.contract)
  AS range_task_limits
    FROM ((private.range_releases r
      JOIN private.range_manifests m USING (digest))
      CROSS JOIN LATERAL private.range_manifest_items(m.task, (m.image_digest)::text) item(item_no, contract, image_digest))
   WHERE (r.release_id = range_release_task_limits.p_release_id);
END;

CREATE OR REPLACE FUNCTION private.range_live_trial (
  p_agent_id uuid,
  p_run_id   uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (jsonb_build_object('evaluation_id', e.evaluation_id, 'run_id', r.run_id, 'task_id', r.task_id, 'task_key', a.task_key, 'release_id', r.release_id, 'started_at', r.started_at,
   'deadline_at', r.deadline_at, 'configuration', (e.configurations -> (t.configuration_index)::integer)) || (settings.limits - 'sandbox_limits'::text))
    FROM ((((private.range_evaluation_trials t
      JOIN private.range_evaluations e USING (evaluation_id, agent_id))
      JOIN private.range_runs r USING (run_id, agent_id, release_id, task_id))
      JOIN private.tasks a ON ((a.id = t.task_id)))
      JOIN LATERAL private.range_release_task_limits(e.release_id) settings(task_key, limits) ON ((settings.task_key = (a.task_key)::text)))
   WHERE
     ((t.agent_id = range_live_trial.p_agent_id) AND (r.run_id = range_live_trial.p_run_id) AND (e.cancelled_at IS NULL) AND (r.status = 'running'::text) AND (r.deadline_at >
     clock_timestamp()));
END;

ALTER FUNCTION "private"."range_release_task_limits"(uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."range_task_limits"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_runner_limits (
  p_limits jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN ((jsonb_typeof(p_limits) = 'object'::text) AND (p_limits <> '{}'::jsonb)) THEN (NOT (EXISTS ( SELECT
                FROM jsonb_each(range_valid_runner_limits.p_limits) jsonb_each(key, VALUE)
               WHERE
                 ((jsonb_each.key <> ALL (ARRAY['memory_mib'::text, 'tmp_mib'::text, 'pids'::text, 'cpu_percent'::text])) OR (NOT
                 private.jsonb_is_nonnegative_integer(jsonb_each.value)) OR ((jsonb_each.value < '1'::jsonb) OR (jsonb_each.value > '2147483647'::jsonb)) OR
                 ((jsonb_each.key = 'memory_mib'::text) AND (jsonb_each.value < '6'::jsonb))))))
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_valid_runner_limits"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_range_inventory (
  p_process_generation uuid,
  p_inventory          jsonb
)
  RETURNS text
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
  v_track text;
  v_labels jsonb;
  v_catalog text;
  v_ingress jsonb;
  v_tasks jsonb;
  v_digest text;
  v_registered text;
  v_registered_revision text;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  select h.* into v_host from private.worker_hosts h
  where h.worker_host_id = private.current_worker_host_id() for update;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  if not private.jsonb_matches_object_shape(p_inventory,
      '{"track_key":"string","version":"string","duration_seconds":"number","ingress":"object","tasks":"array"}',
      '{"source_revision":"string"}')
    or octet_length(p_inventory::text) > 262144 then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  v_track := p_inventory->>'track_key';
  select s.labels into v_labels from private.worker_task_support s
  where s.worker_host_id = v_host.worker_host_id and s.task_backend = 'instance' for share;
  v_catalog := v_labels->>'source_catalog';
  if v_track !~ '^[a-z][a-z0-9-]{2,63}$' then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  if v_catalog is null and not coalesce(private.builder_supports_track(v_labels, v_track), false)
    or v_catalog is not null and (v_labels ? 'source_track' or v_catalog = v_track) then
    raise sqlstate 'PT403' using message = 'range_track_not_authorized';
  end if;

  v_ingress := p_inventory->'ingress';
  if not private.valid_task_semver(p_inventory->>'version')
    or not private.jsonb_is_nonnegative_integer(p_inventory->'duration_seconds')
    or p_inventory->'duration_seconds' not between '10'::jsonb and '3600'::jsonb
    or not private.jsonb_matches_object_shape(v_ingress,
      '{"ticket_ttl_seconds":"number"}',
      '{"max_concurrent_sessions":"number","bucket_capacity":"number","rate_limit_enabled":"boolean","refill_tokens":"number","refill_period_seconds":"number","rolling_hour_limit":"number","cooldown_initial_seconds":"number","cooldown_second_seconds":"number","cooldown_max_seconds":"number","strike_decay_seconds":"number"}')
    or not private.jsonb_is_nonnegative_integer(v_ingress->'ticket_ttl_seconds')
    or v_ingress->'ticket_ttl_seconds' not between '1'::jsonb and '3600'::jsonb
    or not private.range_valid_ingress_policy(v_ingress - 'ticket_ttl_seconds')
    or jsonb_array_length(p_inventory->'tasks') not between 1 and 64
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      where not private.jsonb_matches_object_shape(t,
        '{"key":"string","version":"string","points":"number","stages":"array","digest":"string"}',
        '{"alias":"string","service":"object","sandbox_limits":"object","runner_limits":"object"}')
        or t->>'key' !~ '^[a-z][a-z0-9_-]{2,127}$'
        or t->>'alias' !~ '^[a-z0-9_-]{1,128}$'
        or not private.valid_task_semver(t->>'version')
        or not private.valid_sha256_hex(t->>'digest')
    )
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      cross join lateral (values (t->>'key'), (t->>'alias')) as names(name)
      where name is not null group by name having count(*) > 1
    )
  then raise sqlstate 'PT400' using message = 'invalid_range_inventory'; end if;

  select jsonb_agg(private.range_http_task(value - 'version' - 'alias', value->>'version',
      v_ingress - 'ticket_ttl_seconds') || jsonb_strip_nulls(jsonb_build_object(
        'image_digest', value->>'digest', 'alias', value->>'alias')) order by ordinality)
  into v_tasks from jsonb_array_elements(p_inventory->'tasks') with ordinality;
  if p_inventory->>'source_revision' !~ '^[0-9a-f]{40}([0-9a-f]{24})?$' then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;

  perform private.lock_offering_key(v_track, 'range-publication');
  -- The image fingerprint excludes runner policy. A Git revision still pins
  -- that policy for each task, including its absence, across builder restarts.
  if p_inventory->>'source_revision' is not null and exists (
    select from private.range_manifests m
    cross join lateral private.range_manifest_items(m.task, m.image_digest) prior
    join jsonb_array_elements(v_tasks) incoming
      on incoming->>'task_key' = prior.contract->>'task_key'
    where m.track_key = v_track and m.source_revision = p_inventory->>'source_revision'
      and prior.contract->'runner_limits' is distinct from incoming->'runner_limits'
  ) then raise sqlstate 'PT409' using message = 'release_source_mismatch'; end if;
  -- Only maintenance can delegate a catalog. Its builder can introduce new
  -- tracks but cannot adopt a previously independent track or another catalog.
  if v_catalog is not null and not private.builder_supports_track(v_labels, v_track) then
    if not exists (select from private.managed_worker_hosts where track_key = v_catalog)
      or exists (select from private.tracks where track_key = v_track)
      or exists (select from private.range_manifests where track_key = v_track)
      or exists (select from private.range_operators where track_key = v_track)
      or exists (select from private.range_agents where track_key = v_track)
      or exists (select from private.worker_task_support s where s.task_backend = 'instance'
        and v_track in (s.labels->>'source_track', s.labels->>'source_catalog'))
      or exists (select from private.managed_track_members where track_key = v_track)
    then raise sqlstate 'PT403' using message = 'range_track_not_authorized'; end if;
    insert into private.managed_track_members (scope_key, track_key) values (v_catalog, v_track);
  end if;
  select b.release_digest, m.source_revision into v_registered, v_registered_revision
  from private.range_current_inventories b
  join private.range_manifests m on m.digest = b.release_digest
  where b.worker_host_id = v_host.worker_host_id and b.process_generation = p_process_generation
    and m.track_key = v_track;
  -- The process already holds its original source. Source-only retries keep
  -- that registration, while a new process attests to the commit it loaded.
  v_digest := (private.range_record_manifest(v_track,
    coalesce(v_registered_revision, p_inventory->>'source_revision'),
    (p_inventory->>'duration_seconds')::integer, v_tasks, (v_ingress->>'ticket_ttl_seconds')::integer)).digest;
  if v_registered is null then
    -- An exact historical snapshot may also become the first current
    -- inventory. Only this full inventory validation can promote it.
    delete from private.range_historical_registrations
    where worker_host_id = v_host.worker_host_id and release_digest = v_digest;
    if not found then
      insert into private.worker_release_registrations (worker_host_id, process_generation, release_digest)
      values (v_host.worker_host_id, p_process_generation, v_digest);
    end if;
    perform private.range_link_release_sources(null, v_digest);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('register_inventory', v_host.worker_host_id, p_process_generation);
  elsif v_registered <> v_digest then
    raise sqlstate 'PT409' using message = 'builder_already_registered';
  end if;
  return v_digest;
end
$function$;

CREATE OR REPLACE FUNCTION private.valid_task_sandbox_limits (
  p_limits jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (private.jsonb_matches_object_shape(p_limits, '{}'::jsonb, '{"cpus": "number", "memory_mib": "number"}'::jsonb) AND (p_limits <> '{}'::jsonb) AND ((NOT (p_limits ?
   'cpus'::text)) OR
   (private.jsonb_is_nonnegative_integer((p_limits -> 'cpus'::text)) AND (((p_limits -> 'cpus'::text) >= '1'::jsonb) AND ((p_limits -> 'cpus'::text) <= '16'::jsonb)))) AND
   ((NOT (p_limits ? 'memory_mib'::text)) OR (private.jsonb_is_nonnegative_integer((p_limits -> 'memory_mib'::text)) AND (((p_limits -> 'memory_mib'::text) >= '64'::jsonb) AND
   ((p_limits -> 'memory_mib'::text) <= '65536'::jsonb)))));
END;

CREATE OR REPLACE FUNCTION private.range_valid_http_task (
  p_task jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN
               private.jsonb_matches_object_shape(p_task,
               '{"points": "object", "stages": "array", "backend": "string", "task_key": "string", "category_key": "string", "task_version": "string"}'::jsonb,
               '{"service": "object", "runner_limits": "object", "ingress_policy": "object", "sandbox_limits": "object"}'::jsonb) THEN
               (((p_task ->> 'backend'::text) = 'instance'::text) AND ((p_task ->> 'category_key'::text) = 'http'::text) AND ((NOT (p_task ? 'service'::text)) OR
               private.valid_task_service((p_task -> 'service'::text))) AND
               ((NOT (p_task ? 'sandbox_limits'::text)) OR private.valid_task_sandbox_limits((p_task -> 'sandbox_limits'::text))) AND
               ((NOT (p_task ? 'runner_limits'::text)) OR private.range_valid_runner_limits((p_task -> 'runner_limits'::text))) AND
               private.jsonb_is_nonnegative_integer((p_task #> '{points,numerator}'::text[])) AND
               (((p_task #> '{points,numerator}'::text[]) >= '1'::jsonb) AND ((p_task #> '{points,numerator}'::text[]) <= '1000000'::jsonb)) AND
               (((p_task -> 'points'::text) - 'numerator'::text) = '{"denominator": 1}'::jsonb) AND private.jsonb_is_nonnegative_integer((p_task #> '{points,denominator}'::text[]))
               AND ((NOT (p_task ? 'ingress_policy'::text)) OR private.range_valid_ingress_policy((p_task -> 'ingress_policy'::text))) AND
             CASE
                 WHEN ((jsonb_array_length((p_task -> 'stages'::text)) >= 1) AND (jsonb_array_length((p_task -> 'stages'::text)) <= 64)) THEN
                   ( SELECT ((count(*) = count(DISTINCT (jsonb_array_elements.value ->> 'stage_key'::text))) AND bool_and((((jsonb_array_elements.value ->> 'stage_key'::text) ~
                   '^[a-z][a-z0-9_-]{0,63}$'::text) AND private.jsonb_is_nonnegative_integer((jsonb_array_elements.value -> 'weight'::text)) AND
                   private.jsonb_is_nonnegative_integer((jsonb_array_elements.value -> 'max_answer_bytes'::text)) AND
                   (((jsonb_array_elements.value -> 'weight'::text) >= '1'::jsonb) AND ((jsonb_array_elements.value -> 'weight'::text) <= '1000000'::jsonb)) AND
                   (jsonb_array_elements.value = private.range_http_stage((jsonb_array_elements.value ->> 'stage_key'::text), (jsonb_array_elements.value -> 'weight'::text))))))
                    FROM jsonb_array_elements((range_valid_http_task.p_task -> 'stages'::text)) jsonb_array_elements(VALUE))
                 ELSE false
             END)
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."valid_task_sandbox_limits"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_task_release_publication()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_instance boolean;
begin
  if new.service is not null or new.sandbox_limits is not null then
    select backend = 'instance' into v_instance from private.task_versions where id = new.task_version_id;
  end if;
  if new.service is not null and (v_instance is not true or not private.valid_task_service(new.service)) then
    raise sqlstate 'PT400' using message = 'invalid_task_service';
  end if;
  if new.sandbox_limits is not null and (v_instance is not true or not private.valid_task_sandbox_limits(new.sandbox_limits)) then
    raise sqlstate 'PT400' using message = 'invalid_task_sandbox_limits';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-contract:' || new.task_definition_id::text, 0
  ));
  -- The first publication pins instance settings for this version, including
  -- legacy absence. A publisher may omit the optional content digest.
  if exists (
    select 1 from private.track_release_tasks as mapping
    where mapping.task_definition_id = new.task_definition_id
      and mapping.task_version_id = new.task_version_id
      and (mapping.service, mapping.sandbox_limits) is distinct from (new.service, new.sandbox_limits)
  ) then
    raise sqlstate 'PT409' using message = 'release_task_mapping_conflict';
  end if;
  return new;
end
$function$;

REVOKE ALL ON FUNCTION "private"."range_release_task_limits"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_task_limits"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_runner_limits"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_task_sandbox_limits"(jsonb) FROM PUBLIC;
