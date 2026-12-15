SET local check_function_bodies = off;

ALTER TABLE "private"."range_manifests"
  DROP CONSTRAINT "range_manifests_policy_check";

CREATE TABLE "private"."worker_release_registrations" (
  "worker_host_id"     uuid               NOT NULL,
  "process_generation" uuid               NOT NULL,
  CONSTRAINT "worker_release_registrations_pkey" PRIMARY KEY (worker_host_id),
  "release_digest"     private.sha256_hex NOT NULL
);

ALTER TABLE "private"."worker_release_registrations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_release_registrations"
  FORCE ROW LEVEL SECURITY;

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
        or generation.offering_id = v_host.offering_id
      )
      and private.worker_supports_task_version(v_host.worker_host_id, generation.task_version_id)
      and (
        p_operation_kind <> 'build_task_artifact'
        or (private.worker_builds_release(v_host.worker_host_id, generation.track_release_id)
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
        select to_jsonb(result) into v_claim
        from private.claim_task_instance_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result;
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

CREATE OR REPLACE FUNCTION private.claim_task_artifact_build (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    operation_id       uuid,
    generation_id      uuid,
    task_id            uuid,
    task_version       text,
    backend            text,
    lease_token        uuid,
    lease_expires_at   timestamp with time zone,
    process_generation uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_task_version private.task_versions%rowtype;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_claim';
  end if;

  v_host := private.require_worker_host('artifact_builder', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact' then
    raise sqlstate 'PT403' using message = 'artifact_build_operation_required';
  end if;

  if v_operation.status not in ('queued', 'claimed') then
    raise sqlstate 'PT409' using message = 'task_operation_not_claimable';
  end if;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  select version.*
  into v_task_version
  from private.task_versions as version
  where version.id = v_generation.task_version_id
    and version.task_definition_id = v_generation.task_definition_id;

  if not found then
    raise sqlstate 'PT409' using message = 'task_version_not_found';
  end if;

  if not private.worker_supports_task_version(v_worker_host_id, v_generation.task_version_id)
    or not private.worker_builds_release(v_worker_host_id, v_generation.track_release_id) then
    raise sqlstate 'PT409' using message = 'worker_task_compatibility_mismatch';
  end if;

  if v_operation.status = 'claimed' then
    if v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query
      select v_operation.operation_id,
             v_operation.generation_id,
             v_operation.task_id,
             v_task_version.task_version::text,
             v_generation.backend::text,
             v_operation.lease_token,
             v_operation.lease_expires_at,
             v_operation.process_generation;
      return;
    elsif v_operation.lease_expires_at > clock_timestamp()
      and v_operation.worker_host_id is distinct from v_worker_host_id then
      raise sqlstate 'PT409' using message = 'task_operation_leased';
    end if;
  end if;

  update private.task_generation_operations as operation
  set status = 'claimed',
      worker_host_id = v_worker_host_id,
      process_generation = p_process_generation,
      lease_token = gen_random_uuid(),
      lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = operation.attempt_count + 1,
      claimed_at = clock_timestamp(),
      completed_at = null,
      failed_at = null,
      cancelled_at = null,
      terminal_reason = null
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.task_id,
         v_task_version.task_version::text,
         v_generation.backend::text,
         v_operation.lease_token,
         v_operation.lease_expires_at,
         v_operation.process_generation;
end
$function$;

CREATE OR REPLACE FUNCTION private.complete_task_artifact_build (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_artifact_ref    text,
  p_artifact_digest text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    slot              text,
    artifact_digest   text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_artifact private.task_generation_artifacts%rowtype;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_artifact_ref is null or p_artifact_digest is null
  then
    raise sqlstate 'PT400' using message = 'artifact_completion_request_required';
  end if;

  if p_artifact_ref <> btrim(p_artifact_ref)
    or char_length(p_artifact_ref) not between 1 and 2048
    or p_artifact_ref ~ '[[:cntrl:]]'
    or not private.valid_sha256_hex(p_artifact_digest)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
  end if;

  v_host := private.require_worker_host('artifact_builder');
  v_worker_host_id := v_host.worker_host_id;

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  if v_operation.status = 'completed' then
    select artifact.*
    into v_artifact
    from private.task_generation_artifacts as artifact
    where artifact.generation_id = v_operation.generation_id
      and artifact.profile_id = v_operation.profile_id
      and artifact.task_id = v_operation.task_id
      and artifact.offering_id = v_operation.offering_id;

    if not found
      or v_artifact.artifact_ref <> p_artifact_ref
      or v_artifact.artifact_digest <> p_artifact_digest
    then
      raise sqlstate 'PT409' using message = 'artifact_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.task_generations as generation
    where generation.generation_id = v_operation.generation_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_artifact.artifact_digest::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'task_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  if not private.worker_supports_task_version(v_worker_host_id, v_generation.task_version_id)
    or not private.worker_builds_release(v_worker_host_id, v_generation.track_release_id) then
    raise sqlstate 'PT409' using message = 'worker_task_compatibility_mismatch';
  end if;

  if p_artifact_ref is distinct from 'sha256:' || p_artifact_digest
    and exists (select 1 from private.worker_release_registrations b
      where b.worker_host_id = v_worker_host_id and b.process_generation = v_host.current_process_generation) then
    raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
  end if;

  if exists (
    select 1
    from private.task_generation_artifacts as artifact
    where artifact.generation_id = v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'artifact_already_committed';
  end if;

  if exists (
    select 1
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer')
      and stage.scoring_mode = 'automatic'
      and not exists (
        select 1
        from private.task_verifiers as verifier
        where verifier.task_version_id = stage.task_version_id
          and verifier.stage_id = stage.id
          and verifier.stage_key = stage.stage_key
          and (
            (
              stage.verifier_kind = 'shared'
              and verifier.verifier_kind = 'shared'
              and verifier.generation_id is null
            )
            or (
              stage.verifier_kind = 'generated'
              and verifier.verifier_kind = 'generated'
              and verifier.generation_id = v_generation.generation_id
              and verifier.profile_id = v_generation.profile_id
              and verifier.task_id = v_generation.task_id
              and verifier.offering_id = v_generation.offering_id
            )
          )
      )
  ) then
    raise sqlstate 'PT409' using message = 'task_verifiers_incomplete';
  end if;

  if v_generation.backend = 'artifact'
    and not exists (
      select 1
      from private.task_generation_outputs as output
      where output.generation_id = v_generation.generation_id
        and output.profile_id = v_generation.profile_id
        and output.task_id = v_generation.task_id
        and output.offering_id = v_generation.offering_id
        and output.output_kind = 'download'
    )
  then
    raise sqlstate 'PT409' using message = 'task_download_output_required';
  end if;

  insert into private.task_generation_artifacts (
    generation_id,
    profile_id,
    task_id,
    offering_id,
    operation_id,
    operation_kind,
    artifact_ref,
    artifact_digest
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.task_id,
    v_generation.offering_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    p_artifact_ref,
    p_artifact_digest
  )
  returning * into v_artifact;

  if v_generation.backend = 'artifact' then
    update private.task_generations as generation
    set slot = null,
        status = 'superseded',
        superseded_at = clock_timestamp()
    where generation.profile_id = v_generation.profile_id
      and generation.task_id = v_generation.task_id
      and generation.slot = 'current';

    update private.task_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning generation.* into v_generation;
  end if;

  update private.task_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  if v_generation.backend = 'instance' then
    perform private.enqueue_task_operation(
      v_generation.generation_id,
      'provision_instance'
    );
  end if;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text,
         v_generation.slot::text,
         v_artifact.artifact_digest::text;
end
$function$;

CREATE OR REPLACE FUNCTION private.get_task_work_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    input_schema_version integer,
    generation_id        uuid,
    task_key             text,
    task_version         text,
    backend              text,
    source_ref           text,
    source_digest        text,
    image_ref            text,
    image_digest         text,
    track_key            text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
    case when v_host.worker_kind = 'artifact_builder' then release.track_release_digest end,
    case when v_host.worker_kind = 'instance_worker' then image.image_ref end,
    case when v_host.worker_kind = 'instance_worker' then image.image_digest end,
    task.track_key::text
  from private.task_generations as generation
  join private.tasks as task on task.id = generation.task_id
  join private.task_versions as version on version.id = generation.task_version_id
  join private.track_releases as release on release.id = generation.track_release_id
  left join private.task_instance_images as image on image.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and (v_host.worker_kind <> 'artifact_builder'
      or private.worker_builds_release(v_host.worker_host_id, generation.track_release_id))
    and (
      v_host.worker_kind <> 'instance_worker'
      or (generation.offering_id = v_host.offering_id and image.generation_id is not null)
    )
    and private.worker_supports_task_version(v_host.worker_host_id, version.id);
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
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
  if p_body is distinct from '{}'::jsonb then
    raise sqlstate 'PT400' using message = 'invalid_catalog_request';
  end if;
  with available as (
    select m.* from private.range_manifests m
    where m.track_key = v_operator.track_key and private.range_manifest_registered(m.digest, m.track_key)
    order by m.digest limit 64
  )
  select jsonb_build_object('manifests', coalesce(jsonb_agg(jsonb_build_object(
    'manifest_digest', m.digest, 'source_revision', m.source_revision, 'duration_seconds', m.duration_seconds,
    'tasks', (select jsonb_agg(jsonb_build_object('key', value->>'task_key',
        'version', value->>'task_version', 'points', value#>'{points,numerator}', 'alias', value->>'alias')
        order by ordinality)
      from jsonb_array_elements(m.task) with ordinality)) order by m.digest), '[]'::jsonb))
  into v_result from available m;
  return v_result;
end
$function$;

ALTER FUNCTION "private"."range_challenges"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_layer_policy (
  p_ticket_ttl_seconds integer
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (private.range_runtime_policy(p_ticket_ttl_seconds) || '{"flag_delivery": "generation-layer-v1"}'::jsonb);
END;

ALTER FUNCTION "private"."range_layer_policy"(integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_manifest_items (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS TABLE (
    item_no      bigint,
    contract     jsonb,
    image_digest text
  )
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT item.ordinality,
     ((item.value - 'image_digest'::text) - 'alias'::text),
     (item.value ->> 'image_digest'::text)
    FROM jsonb_array_elements(
         CASE
             WHEN (jsonb_typeof(range_manifest_items.p_task) = 'array'::text) THEN range_manifest_items.p_task
             ELSE jsonb_build_array((range_manifest_items.p_task || jsonb_build_object('image_digest', range_manifest_items.p_image_digest)))
         END) WITH ORDINALITY item(VALUE, ordinality);
END;

CREATE OR REPLACE FUNCTION private.range_publish (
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
  v_manifest private.range_manifests;
  v_existing private.range_manifests;
  v_versions bytea;
  v_release private.range_releases;
  v_route text;
  v_key text;
  v_tasks jsonb;
begin
  select * into v_manifest from private.range_manifests
  where digest = p_body->>'manifest_digest' and track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'manifest_not_found'; end if;
  -- Serialize publications, including approvals made at two different Git
  -- revisions. A replay always returns the original offering and task IDs.
  perform private.lock_offering_key(v_manifest.track_key, 'range-publication');
  v_versions := private.range_hash(private.range_versions(v_manifest.task, v_manifest.image_digest)::text);
  select m.* into v_existing from private.range_manifests m
  join private.range_releases r using (digest)
  where m.track_key = v_manifest.track_key
    and private.range_hash(private.range_versions(m.task, m.image_digest)::text) = v_versions
  order by m.digest = v_manifest.digest desc, m.digest limit 1;
  if found then
    if v_existing.duration_seconds <> v_manifest.duration_seconds or v_existing.policy <> v_manifest.policy
      or (jsonb_typeof(v_manifest.task) = 'array' and jsonb_typeof(v_existing.task) = 'array'
        and not (v_existing.task @> v_manifest.task and v_manifest.task @> v_existing.task))
      or exists (
        select contract, image_digest from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
        except
        select contract, image_digest from private.range_manifest_items(v_existing.task, v_existing.image_digest)
      )
    then raise sqlstate 'PT409' using message = 'release_settings_or_content_conflict'; end if;
    v_manifest := v_existing;
  end if;
  v_key := 'r' || v_manifest.digest;
  select * into v_release from private.range_releases where digest = v_manifest.digest;
  if not found then
    if not private.range_manifest_registered(v_manifest.digest, v_manifest.track_key) then
      raise sqlstate 'PT409' using message = 'builder_registration_required';
    end if;
    perform private.register_track(v_manifest.track_key);
    v_release.release_id := private.register_track_release(v_manifest.track_key,
      v_manifest.source_revision, v_manifest.digest, v_manifest.image_ref);
    v_release.offering_id := private.provision_live_offering(v_key, v_manifest.track_key,
      'Range ' || left(v_manifest.digest, 12), v_operator.user_id);
    perform private.pin_managed_offering(v_release.offering_id);
    select route_key into strict v_route from public.offerings where id = v_release.offering_id;
    -- Release policy can change without rebuilding the image. Keep the
    -- request budget and ticket lifetime in the approval digest only.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract - 'ingress_policy', image_digest,
        v_manifest.policy - 'ticket_ttl_seconds')::text), 'hex'))
      order by item_no)
    into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest);
    perform private.publish_task_release(v_route, v_release.release_id, v_tasks, null);
    select id into strict v_release.task_id from private.tasks
    where offering_id = v_release.offering_id and task_key = v_tasks->0->>'task_key';
    insert into private.range_releases (release_id, digest, offering_id, task_id)
    values (v_release.release_id, v_manifest.digest, v_release.offering_id, v_release.task_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('publish', v_operator.user_id, v_release.release_id);
  end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  select route_key into strict v_route from public.offerings where id = v_release.offering_id;
  select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key) order by item_no)
  into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
  join private.tasks t on t.task_key = m.contract->>'task_key'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id;
  return jsonb_build_object('release_id', v_release.release_id, 'offering_id', v_release.offering_id,
    'route_key', v_route, 'task_id', v_release.task_id, 'tasks', v_tasks);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_source_digest (
  p_task jsonb
)
  RETURNS text
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT encode(sha256(convert_to(string_agg(((((jsonb_array_elements.value ->> 'task_key'::text) || ':'::text) || (jsonb_array_elements.value ->> 'image_digest'::text)) || '
'::text), ''::text ORDER BY ((jsonb_array_elements.value ->> 'task_key'::text) COLLATE "C")), 'UTF8'::name)), 'hex'::text)
  AS encode
    FROM jsonb_array_elements(range_source_digest.p_task) jsonb_array_elements(value);
END;

ALTER FUNCTION "private"."range_source_digest"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_manifest (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE jsonb_typeof(p_task)
             WHEN 'object'::text THEN private.range_valid_http_task(p_task)
             WHEN 'array'::text THEN
             CASE
                 WHEN ((jsonb_array_length(p_task) >= 1) AND (jsonb_array_length(p_task) <= 64)) THEN
                   ( SELECT ((count(*) = count(DISTINCT (range_manifest_items.contract ->> 'task_key'::text))) AND
                   bool_and(COALESCE((private.range_valid_http_task(range_manifest_items.contract) AND (jsonb_typeof(((range_valid_manifest.p_task ->
                   ((range_manifest_items.item_no)::integer - 1)) -> 'image_digest'::text)) = 'string'::text) AND (range_manifest_items.image_digest ~ '^[0-9a-f]{64}$'::text)),
                   false)) AND
                   ((range_valid_manifest.p_image_digest = (range_valid_manifest.p_task #>> '{0,image_digest}'::text[])) OR (range_valid_manifest.p_image_digest =
                   private.range_source_digest(range_valid_manifest.p_task))))
                    FROM private.range_manifest_items(range_valid_manifest.p_task, range_valid_manifest.p_image_digest) range_manifest_items(item_no, contract, image_digest))
                 ELSE false
             END
             ELSE false
         END
  AS "case";
END;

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
  v_ingress jsonb;
  v_duration integer;
  v_policy jsonb;
  v_tasks jsonb;
  v_source text;
  v_ref text;
  v_revision text;
  v_digest text;
  v_registered text;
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
  perform 1 from private.worker_task_support s
  where s.worker_host_id = v_host.worker_host_id and s.task_backend = 'instance'
    and s.labels->>'source_track' = v_track for share;
  if not found then
    raise sqlstate 'PT403' using message = 'range_track_not_authorized';
  end if;

  v_ingress := p_inventory->'ingress';
  if not private.valid_task_semver(p_inventory->>'version')
    or not private.jsonb_is_nonnegative_integer(p_inventory->'duration_seconds')
    or p_inventory->'duration_seconds' not between '10'::jsonb and '3600'::jsonb
    or not private.jsonb_matches_object_shape(v_ingress,
      '{"ticket_ttl_seconds":"number","max_concurrent_sessions":"number","bucket_capacity":"number"}')
    or not private.jsonb_is_nonnegative_integer(v_ingress->'ticket_ttl_seconds')
    or v_ingress->'ticket_ttl_seconds' not between '1'::jsonb and '3600'::jsonb
    or jsonb_array_length(p_inventory->'tasks') not between 1 and 64
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      where not private.jsonb_matches_object_shape(t,
        '{"key":"string","version":"string","points":"number","stages":"array","digest":"string"}',
        '{"alias":"string"}')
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

  v_duration := (p_inventory->>'duration_seconds')::integer;
  v_policy := private.range_layer_policy((v_ingress->>'ticket_ttl_seconds')::integer);
  select jsonb_agg(private.range_http_task(value - 'version' - 'alias', value->>'version',
      v_ingress - 'ticket_ttl_seconds') || jsonb_strip_nulls(jsonb_build_object(
        'image_digest', value->>'digest', 'alias', value->>'alias')) order by ordinality)
  into v_tasks from jsonb_array_elements(p_inventory->'tasks') with ordinality;
  -- The historical image columns here describe source. Only the leased
  -- generation artifact contains the output image ID.
  v_source := private.range_source_digest(v_tasks);
  v_ref := 'source://sha256/' || v_source;
  v_revision := coalesce(p_inventory->>'source_revision', v_source);
  if v_revision !~ '^[0-9a-f]{40}([0-9a-f]{24})?$' then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;

  perform private.lock_offering_key(v_track, 'range-publication');
  -- An unrelated commit or different enumeration order must not leave the
  -- only compatible worker bound to a different digest than the release.
  select m.digest into v_digest from private.range_manifests m
  where m.track_key = v_track and m.image_ref = v_ref
    and m.duration_seconds = v_duration and m.policy = v_policy
    and jsonb_typeof(m.task) = 'array'
    and (select jsonb_agg(value order by value->>'task_key') from jsonb_array_elements(m.task))
      = (select jsonb_agg(value order by value->>'task_key') from jsonb_array_elements(v_tasks))
  order by m.digest limit 1;
  if not found then
    v_digest := encode(sha256(convert_to(jsonb_build_array(
      v_track, v_revision, v_source, v_ref, v_duration, v_tasks, v_policy)::text, 'UTF8')), 'hex');
    insert into private.range_manifests (digest, track_key, source_revision, image_digest,
      image_ref, duration_seconds, task, policy)
    values (v_digest, v_track, v_revision, v_source, v_ref, v_duration, v_tasks, v_policy);
  end if;
  select release_digest into v_registered from private.worker_release_registrations
  where worker_host_id = v_host.worker_host_id and process_generation = p_process_generation;
  if not found then
    insert into private.worker_release_registrations (worker_host_id, process_generation, release_digest)
    values (v_host.worker_host_id, p_process_generation, v_digest);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('register_inventory', v_host.worker_host_id, p_process_generation);
  elsif v_registered <> v_digest then
    raise sqlstate 'PT409' using message = 'builder_already_registered';
  end if;
  return v_digest;
end
$function$;

ALTER FUNCTION "private"."register_range_inventory"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.require_worker_host (
  p_worker_kind        private.worker_kind,
  p_process_generation uuid                DEFAULT NULL::uuid
)
  RETURNS private.worker_hosts
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
begin
  select host.* into v_host
  from private.worker_hosts as host
  where host.worker_host_id = private.current_worker_host_id();

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  elsif v_host.status <> 'active' or v_host.worker_kind <> p_worker_kind then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  elsif p_process_generation is not null
    and v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  return v_host;
end
$function$;

CREATE OR REPLACE FUNCTION private.start_worker_process (
  p_process_generation uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'worker_process_generation_required';
  end if;

  v_worker_host_id := private.current_worker_host_id();
  if v_worker_host_id is null then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  update private.worker_hosts as host
  set current_process_generation = p_process_generation,
      last_seen_at = clock_timestamp()
  where host.worker_host_id = v_worker_host_id
    and host.status = 'active';

  if not found then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  delete from private.worker_release_registrations
  where worker_host_id = v_worker_host_id and process_generation <> p_process_generation;
  return v_worker_host_id;
end
$function$;

ALTER TABLE "private"."worker_release_registrations"
  ADD CONSTRAINT "worker_release_registrations_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

CREATE POLICY "worker_release_registrations_function_access" ON "private"."worker_release_registrations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_challenges"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_challenges"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_layer_policy"(integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_source_digest"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_range_inventory"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_range_inventory"(uuid, jsonb) TO "ainigma_artifact_builder";

REVOKE ALL ON TABLE "private"."range_manifests" FROM "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_manifests" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."worker_release_registrations" TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_manifest_registered (
  p_digest    text,
  p_track_key text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.worker_hosts h
              JOIN private.worker_task_support s USING (worker_host_id))
              JOIN private.worker_release_registrations b USING (worker_host_id))
           WHERE
             ((h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status = 'active'::private.worker_host_status) AND (b.process_generation =
             h.current_process_generation) AND ((b.release_digest)::text = range_manifest_registered.p_digest) AND (s.task_backend = 'instance'::private.task_backend) AND
             (((s.labels)::jsonb ->> 'source_track'::text) = range_manifest_registered.p_track_key))))
  AS "exists";
END;

ALTER FUNCTION "private"."range_manifest_registered"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_builds_release (
  p_host_id    uuid,
  p_release_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (((private.worker_hosts h
              JOIN private.track_releases r ON ((r.id = worker_builds_release.p_release_id)))
              LEFT JOIN private.worker_release_registrations b ON (((b.worker_host_id = h.worker_host_id) AND (b.process_generation = h.current_process_generation))))
              LEFT JOIN private.worker_task_support s ON (((s.worker_host_id = h.worker_host_id) AND (s.task_backend = 'instance'::private.task_backend))))
           WHERE
             ((h.worker_host_id = worker_builds_release.p_host_id) AND (h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status =
             'active'::private.worker_host_status) AND
                 CASE
                     WHEN (r.artifact_ref ~~ 'source://%'::text) THEN
                       (((b.release_digest)::text = (r.track_release_digest)::text) AND (((s.labels)::jsonb ->> 'source_track'::text) = (r.track_key)::text))
                     ELSE ((b.release_digest IS NULL) AND (NOT COALESCE(((s.labels)::jsonb ? 'source_track'::text), false)))
                 END)))
  AS "exists";
END;

ALTER FUNCTION "private"."worker_builds_release"(uuid, uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_manifest_registered"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_builds_release"(uuid, uuid) FROM PUBLIC;

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_policy_check" CHECK (
CASE
    WHEN ((policy ->> 'ticket_ttl_seconds'::text) ~ '^[0-9]{1,4}$'::text) THEN
      ((((policy ->> 'ticket_ttl_seconds'::text))::integer >= 1) AND (((policy ->> 'ticket_ttl_seconds'::text))::integer <= 3600) AND ((policy =
      private.range_runtime_policy(((policy ->> 'ticket_ttl_seconds'::text))::integer)) OR
      (policy = private.range_layer_policy(((policy ->> 'ticket_ttl_seconds'::text))::integer))))
    WHEN ((jsonb_typeof((policy -> 'description'::text)) = 'string'::text) AND (jsonb_typeof((policy -> 'difficulty'::text)) = 'string'::text)) THEN
      (((policy - 'description'::text) - 'difficulty'::text) = (private.range_runtime_policy(300) - 'ticket_ttl_seconds'::text))
    ELSE false
END);

CREATE INDEX worker_release_registrations_digest_idx ON private.worker_release_registrations USING btree (release_digest);
