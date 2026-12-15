SET local check_function_bodies = off;

ALTER TABLE "private"."range_manifests"
  DROP CONSTRAINT "range_manifests_check";

DROP FUNCTION "private"."task_generation_instance_prerequisites_complete"(uuid);

DROP VIEW "private"."task_instance_images";

CREATE OR REPLACE FUNCTION private.begin_managed_task_generation (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_task_version_id uuid,
  p_idempotency_key text
)
  RETURNS TABLE (
    requested_id uuid,
    created      boolean
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_task private.tasks%rowtype;
  v_generation_id uuid;
begin
  perform private.lock_active_participant(task.offering_id, p_profile_id)
  from private.tasks as task where task.id = p_task_id;
  select task.* into v_task from private.tasks as task
  join private.managed_participants as participant on participant.offering_id = task.offering_id
  join private.task_versions as version on version.id = task.task_version_id
  where participant.profile_id = p_profile_id and task.id = p_task_id
    and task.task_version_id = p_task_version_id and version.backend = 'instance'
    and version.points_numerator > 0 and version.points_denominator = 1;
  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;
  if p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'invalid_generation_request';
  end if;
  -- A committed request is replayable even after its generation ends. A
  -- different request for outstanding work joins that work until cleanup.
  select generation.generation_id into v_generation_id
  from private.task_generations as generation
  where generation.profile_id = p_profile_id and generation.task_id = p_task_id
    and generation.request_idempotency_key = p_idempotency_key;
  if found then return query select v_generation_id, false; return; end if;
  if not private.task_execution_eligible(p_profile_id, p_task_id, v_task.offering_id) then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  select generation.generation_id into v_generation_id
  from private.task_generations as generation
  left join private.task_instances as instance on instance.generation_id = generation.generation_id
  where generation.profile_id = p_profile_id and generation.task_id = p_task_id
    and (generation.slot = 'pending' or instance.state in ('provisioning', 'ready', 'cleanup_pending'));
  if found then return query select v_generation_id, false; return; end if;

  perform private.consume_task_request_limit(p_profile_id);

  insert into private.task_participant_states (profile_id, task_id, offering_id)
  values (p_profile_id, p_task_id, v_task.offering_id) on conflict do nothing;
  insert into private.task_generations (
    profile_id, task_id, offering_id, track_release_id, task_definition_id, task_version_id,
    backend, slot, status, request_idempotency_key
  ) values (
    p_profile_id, p_task_id, v_task.offering_id, v_task.track_release_id,
    v_task.task_definition_id, v_task.task_version_id, 'instance', 'pending', 'pending', p_idempotency_key
  ) returning generation_id into v_generation_id;
  return query select v_generation_id, true;
end
$function$;

ALTER FUNCTION "private"."begin_managed_task_generation"(uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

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
        or private.task_version_buildable(generation.task_version_id, p_buildable)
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

CREATE OR REPLACE FUNCTION private.get_task_instance_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    image_ref      text,
    image_digest   text,
    prebuilt_flag  text,
    deadline_epoch bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_generation_id uuid;
  v_instance private.task_instances%rowtype;
begin
  select work.generation_id, work.image_ref, work.image_digest
  into v_generation_id, image_ref, image_digest
  from private.get_task_work_input(p_operation_id, p_lease_token) as work
  where work.image_ref is not null;
  select instance.* into v_instance from private.task_instances as instance
  where instance.generation_id = v_generation_id and instance.state = 'provisioning'
    and instance.operation_id = p_operation_id and instance.provision_lease_token = p_lease_token
    and instance.provisioning_deadline_at > clock_timestamp() and instance.expires_at > clock_timestamp();
  if not found then
    raise sqlstate 'PT404' using message = 'task_work_not_found';
  end if;
  if not exists (
    select 1 from private.managed_participants where profile_id = v_instance.profile_id
  ) then
    return next;
    return;
  end if;

  if not exists (
    select 1 from private.task_generation_artifacts where generation_id = v_generation_id
  ) then
    prebuilt_flag := private.verified_managed_task_flag(v_generation_id);
  elsif image_ref <> 'sha256:' || image_digest then
    raise sqlstate 'PT409' using message = 'invalid_managed_image';
  end if;
  deadline_epoch := floor(extract(epoch from v_instance.expires_at))::bigint;
  return next;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_mutate (
  p_credential text,
  p_body       jsonb,
  p_operation  text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_request uuid;
  v_release private.range_releases;
  v_run private.range_runs;
  v_manifest private.range_manifests;
  v_replay private.range_requests;
  v_pepper uuid;
  v_fingerprint bytea;
  v_snapshot bigint;
  v_submission uuid;
  v_score record;
  v_generation uuid;
  v_result jsonb;
begin
  -- A ticket is only returned at issuance. It must never enter durable
  -- request replay storage, including via a caller-supplied request_id.
  if p_operation = 'issue_ingress_ticket' and (
    not private.jsonb_matches_object_shape(p_body, '{"run_id":"string"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
  ) then raise sqlstate 'PT400' using message = 'invalid_run'; end if;
  v_request := (p_body->>'request_id')::uuid;
  if v_request is not null then
    select * into v_replay from private.range_requests
    where agent_id = v_key.agent_id and operation = p_operation and request_id = v_request;
    v_pepper := coalesce(v_replay.pepper_id, private.active_task_verifier_pepper());
    v_fingerprint := private.task_hmac_digest(v_pepper, 'range/' || p_operation || '/' || p_body::text);
    if v_fingerprint is null then raise sqlstate 'PT503' using message = 'verifier_unavailable'; end if;
    if v_replay.result is not null then
      if not private.task_digest_matches(v_replay.fingerprint, v_fingerprint) then
        raise sqlstate 'PT409' using message = 'request_conflict';
      end if;
      return v_replay.result;
    end if;
  elsif p_operation not in ('snapshot', 'issue_ingress_ticket') then
    raise sqlstate 'PT400' using message = 'request_id_required';
  end if;
  if p_operation <> 'start' then
    select * into v_run from private.range_runs
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
    if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
    -- An already committed sequence is a read, even after closure. Compare
    -- the complete evidence without consuming budget or auditing twice.
    if p_operation = 'snapshot' and exists (
      select 1 from private.range_snapshots where run_id = v_run.run_id
        and sequence = (p_body->'snapshot'->>'sequence')::bigint
    ) then
      return jsonb_build_object('sequence',
        private.range_record_snapshot(v_run.run_id, p_body->'snapshot', false));
    end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
  end if;
  if (select count(*) from private.range_audit
      where actor_id = v_key.key_id and action <> 'admit'
        and occurred_at > statement_timestamp() - interval '1 minute') >= 120 then
    raise sqlstate 'PT429' using message = 'mutation_limit';
  end if;
  if p_operation = 'start' then
    select r.* into v_release from private.range_releases r
    join private.range_manifests m using (digest)
    join private.range_agents a on a.track_key = m.track_key
    where r.release_id = (p_body->>'release_id')::uuid and a.agent_id = v_key.agent_id;
    if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  else
    select * into strict v_release from private.range_releases where release_id = v_run.release_id;
    if p_operation in ('submit','snapshot') or (p_operation = 'close' and p_body ? 'snapshot') then
      v_snapshot := private.range_record_snapshot(v_run.run_id, p_body->'snapshot', p_operation <> 'snapshot');
    end if;
  end if;
  select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
  -- The selected task is immutable for the life of a run. Older rows were
  -- created when a release could only have one placement.
  v_run.task_id := coalesce(v_run.task_id, v_release.task_id);
  case p_operation
    when 'start' then
      v_run := private.range_begin_run(v_key.agent_id, v_release, v_manifest, p_body);
      v_result := jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
        'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
    when 'target' then
      select private.request_managed_task_generation(v_run.profile_id, t.id, t.task_version_id, v_request::text)
      into strict v_generation from private.tasks t
      where t.id = v_run.task_id and t.offering_id = v_release.offering_id
        and t.track_release_id = v_release.release_id;
      v_result := jsonb_build_object('generation_id', v_generation);
    when 'issue_ingress_ticket' then
      select to_jsonb(issued) into strict v_result
      from private.issue_managed_ingress_ticket(v_run.profile_id, v_run.task_id, v_key.key_id,
        least(v_key.expires_at, clock_timestamp() + make_interval(
          secs => coalesce((v_manifest.policy->>'ticket_ttl_seconds')::integer, 300)))
      ) as issued;
    when 'submit' then
      if p_body ? 'stage_key' and (jsonb_typeof(p_body->'stage_key') <> 'string'
        or p_body->>'stage_key' !~ '^[a-z][a-z0-9_-]{0,63}$') then
        raise sqlstate 'PT400' using message = 'invalid_stage_key';
      end if;
      select * into strict v_score from private.submit_managed_task_answer(v_run.profile_id,
        v_run.task_id, p_body->>'answer', v_request::text, p_body->>'stage_key');
      v_submission := v_score.submission_id;
      v_result := jsonb_build_object('submission_id', v_submission,
        'verdict', case when v_score.verdict = 'correct' and v_score.points_awarded_numerator::numeric = 0
          then 'already_solved' else v_score.verdict::text end,
        'points', trim_scale(v_score.points_awarded_numerator::numeric / v_score.points_awarded_denominator::numeric));
    when 'snapshot' then
      v_result := jsonb_build_object('sequence', v_snapshot);
    when 'close' then
      if coalesce(p_body->>'outcome', '') not in ('completed', 'cancelled') then
        raise sqlstate 'PT400' using message = 'invalid_outcome';
      end if;
      if p_body->>'outcome' = 'completed' and v_snapshot is null then
        raise sqlstate 'PT400' using message = 'final_snapshot_required';
      end if;
      perform private.range_finish(v_run, p_body->>'outcome', v_key.key_id);
      v_result := jsonb_build_object('status', p_body->>'outcome');
    else raise sqlstate 'PT400' using message = 'invalid_operation';
  end case;
  if p_operation <> 'close' then
    insert into private.range_audit (action, actor_id, resource_id) values (p_operation, v_key.key_id, v_run.run_id);
  end if;
  if v_request is not null then
    insert into private.range_requests (agent_id, operation, request_id, pepper_id, fingerprint,
      result, key_id, run_id, submission_id, sequence)
    values (v_key.agent_id, p_operation, v_request, v_pepper, v_fingerprint,
      v_result, v_key.key_id, v_run.run_id, v_submission, v_snapshot);
  end if;
  if clock_timestamp() >= v_run.deadline_at then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.request_managed_task_generation (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_task_version_id uuid,
  p_idempotency_key text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_generation_id uuid;
  v_created boolean;
begin
  select requested_id, created into strict v_generation_id, v_created
  from private.begin_managed_task_generation(p_profile_id, p_task_id, p_task_version_id, p_idempotency_key);
  if v_created then
    perform private.enqueue_task_generation_operation(v_generation_id);
  end if;
  return v_generation_id;
end
$function$;

ALTER FUNCTION "private"."request_managed_task_generation"(uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.request_prebuilt_task_generation (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_task_version_id uuid,
  p_image_ref       text,
  p_image_digest    text,
  p_idempotency_key text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_created boolean;
  v_stage_count integer;
  v_verifier_count integer;
  v_generation_id uuid;
  v_pepper_id uuid;
begin
  if p_idempotency_key is null or p_image_ref is null or not private.valid_sha256_hex(p_image_digest) then
    raise sqlstate 'PT400' using message = 'invalid_prebuilt_task';
  end if;

  select requested_id, created into strict v_generation_id, v_created
  from private.begin_managed_task_generation(p_profile_id, p_task_id, p_task_version_id, p_idempotency_key);

  -- Reuse is restricted to automatically verified generated answers. Legacy
  -- single-stage contracts permit any byte limit that fits the original flag.
  select count(*)::integer into v_stage_count from private.task_version_stages as stage
  where stage.task_version_id = p_task_version_id
  having count(*) between 1 and 64
    and bool_and(stage.allow_generated_answer_reuse and stage.normalizer = 'exact-v1'
      and stage.is_required and stage.weight > 0 and stage.max_answer_bytes >= 70)
    and (count(*) = 1 or bool_and(stage.max_answer_bytes = 128));
  if not found then
    raise sqlstate 'PT409' using message = 'invalid_prebuilt_stage';
  end if;

  insert into private.prebuilt_task_images (task_version_id, image_ref, image_digest)
  values (p_task_version_id, p_image_ref, p_image_digest) on conflict do nothing;
  if not exists (
    select 1 from private.prebuilt_task_images where task_version_id = p_task_version_id
      and image_ref = p_image_ref and image_digest = p_image_digest
  ) then
    raise sqlstate 'PT409' using message = 'prebuilt_image_conflict';
  end if;

  if not v_created then return v_generation_id; end if;
  v_pepper_id := private.active_task_verifier_pepper();
  with digests as materialized (
    select flags.stage_id, flags.stage_key, private.task_hmac_digest(v_pepper_id, flags.flag) as digest
    from private.managed_task_flags(p_profile_id, p_task_id) as flags
  )
  insert into private.task_verifiers (
    verifier_kind, task_version_id, stage_id, stage_key, generation_id,
    profile_id, task_id, offering_id, pepper_key_id, algorithm, expected_digest
  )
  select 'generated', p_task_version_id, stage_id, stage_key, v_generation_id,
    p_profile_id, p_task_id, v_task.offering_id, v_pepper_id, 'hmac-sha256-v1', digest
  from digests where digest is not null;
  get diagnostics v_verifier_count = row_count;
  if v_verifier_count <> v_stage_count then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;
  perform private.enqueue_task_operation(v_generation_id, 'provision_instance');
  return v_generation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.score_task_answer (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text,
  p_stage_key       text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_managed boolean;
  v_requested_stage_key private.task_stage_key;
  v_idempotency_key private.task_idempotency_key;
  v_task private.tasks%rowtype;
  v_generation private.task_generations%rowtype;
  v_stage private.task_version_stages%rowtype;
  v_existing_submission private.task_submissions%rowtype;
  v_existing_answer private.task_submission_answers%rowtype;
  v_verifier private.task_verifiers%rowtype;
  v_fingerprint_pepper_key_id uuid;
  v_submission_fingerprint bytea;
  v_normalized_answer text;
  v_computed_digest bytea;
  v_submission_verdict private.task_submission_verdict;
  v_submitted_verifier_id uuid;
  v_credit_awarded_numerator integer := 0;
  v_credit_awarded_denominator integer := 1;
  v_points_awarded private.rational_value;
  v_attempt_number integer;
  v_answer_stage_count integer;
  v_already_completed boolean := false;
  v_has_staff_review boolean := false;
  v_score_event_id bigint;
  v_deadline timestamptz;
  v_retention_until timestamptz;
  v_submission private.task_submissions%rowtype;
begin
  perform private.lock_participant(task.offering_id, p_profile_id)
  from private.tasks as task where task.id = p_task_id;

  -- Task and active participant membership are resolved before validating
  -- any answer, idempotency, or stage input.
  select task.*
  into v_task
  from private.tasks as task
  join private.active_participants as membership
    on membership.offering_id = task.offering_id
   and membership.profile_id = p_profile_id
  where task.id = p_task_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  if p_answer is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'submission_required';
  end if;

  select exists (
    select 1 from private.managed_participants as managed
    where managed.profile_id = p_profile_id and managed.offering_id = v_task.offering_id
  ) into v_managed;
  if v_managed then
    if octet_length(p_answer) > 65536 then
      raise sqlstate 'PT400' using message = 'answer_too_large';
    end if;
    p_answer := btrim(p_answer, E' \t\n\r\f\013');
    if p_answer = '' then
      raise sqlstate 'PT400' using message = 'submission_required';
    end if;
  end if;
  v_idempotency_key := p_idempotency_key::private.task_idempotency_key;
  if p_stage_key is not null then
    v_requested_stage_key := p_stage_key::private.task_stage_key;
  end if;

  -- All mutable scoring operations serialize on this row. A missing row means
  -- the participant has not requested a generation, so no answer can be graded.
  perform 1
  from private.task_participant_states as state
  where state.profile_id = p_profile_id
    and state.task_id = v_task.id
    and state.offering_id = v_task.offering_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_generation_required';
  end if;

  -- Matching retries are authorized first and returned before generation,
  -- deadline, or verifier checks. This preserves the original outcome after
  -- a supersession or a closed deadline.
  select submission.*
  into v_existing_submission
  from private.task_submissions as submission
  where submission.profile_id = p_profile_id
    and submission.task_id = v_task.id
    and submission.idempotency_key = v_idempotency_key;

  if found then
    if v_requested_stage_key is not null
      and v_existing_submission.stage_key <> v_requested_stage_key
    then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    select answer.*
    into v_existing_answer
    from private.task_submission_answers as answer
    where answer.submission_id = v_existing_submission.submission_id;

    if found then
      if v_existing_answer.submitted_answer is distinct from p_answer then
        raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
      end if;
    elsif private.task_digest_matches(private.task_submission_fingerprint(
      v_existing_submission.fingerprint_pepper_key_id,
      v_existing_submission.task_id::text || ':' || v_existing_submission.stage_id::text,
      p_answer
    ), v_existing_submission.submission_fingerprint) is not true then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    return query
    select v_existing_submission.submission_id,
         v_existing_submission.task_id,
         v_existing_submission.stage_key::text,
         v_existing_submission.verdict,
         v_existing_submission.points_awarded_numerator::text,
         v_existing_submission.points_awarded_denominator::text,
         v_existing_submission.attempt_number::integer,
           v_existing_submission.generation_id,
           v_existing_submission.submitted_at;
    return;
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.profile_id = p_profile_id
    and generation.task_id = v_task.id
    and generation.offering_id = v_task.offering_id
    and generation.slot = 'current'
    and generation.status = 'ready'
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_generation_required';
  end if;

  if v_requested_stage_key is null then
    select count(*)::integer
    into v_answer_stage_count
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer');

    if v_answer_stage_count <> 1 then
      raise sqlstate 'PT400' using message = 'answer_stage_required';
    end if;

    select stage.*
    into v_stage
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer');
  else
    select stage.*
    into v_stage
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_key = v_requested_stage_key
      and stage.stage_type in ('generated_answer', 'shared_answer');

    if not found then
      raise sqlstate 'PT404' using message = 'task_stage_not_found';
    end if;
  end if;

  v_deadline := private.effective_task_deadline(
    v_task.id,
    v_task.offering_id,
    p_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  -- Reject every new answer while locked out, before checking correctness.
  -- Otherwise correct-vs-429 responses would allow unlimited guesses at the
  -- verifier even after the failed-attempt budget is exhausted.
  perform private.consume_task_request_limit(
    p_profile_id, v_task.id, p_consume => false
  );

  -- Only legacy prebuilt deliveries need the Vault key for redelivery.
  -- Worker-built answers are checked against the registered verifier below.
  if v_managed and not exists (
    select 1 from private.task_generation_artifacts where generation_id = v_generation.generation_id
  ) then
    perform private.verified_managed_task_flag(v_generation.generation_id);
  end if;
  if octet_length(p_answer) > 65536 then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_fingerprint_pepper_key_id := private.active_task_verifier_pepper();
  if v_fingerprint_pepper_key_id is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  if v_managed and octet_length(p_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;
  if octet_length(p_answer) > v_stage.max_answer_bytes then
    v_submission_verdict := 'invalid_format';
  elsif v_stage.scoring_mode = 'manual' then
    v_submission_verdict := 'submitted_for_review';
  else
    v_normalized_answer := private.normalize_task_answer(
      v_stage.normalizer,
      p_answer
    );

    if octet_length(v_normalized_answer) > v_stage.max_answer_bytes then
      v_submission_verdict := 'invalid_format';
    elsif v_stage.verifier_kind = 'shared' then
      select verifier.*
      into v_verifier
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'shared'
        and verifier.task_version_id = v_generation.task_version_id
        and verifier.stage_id = v_stage.id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id is null;
    else
      select verifier.*
      into v_verifier
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.task_version_id = v_generation.task_version_id
        and verifier.stage_id = v_stage.id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id = v_generation.generation_id
        and verifier.profile_id = p_profile_id
        and verifier.task_id = v_task.id
        and verifier.offering_id = v_task.offering_id;
    end if;

    if v_submission_verdict = 'invalid_format' then
      null;
    elsif not found then
      v_submission_verdict := 'verifier_error';
    else
      v_computed_digest := private.task_hmac_digest(
        v_verifier.pepper_key_id,
        v_normalized_answer
      );

      if v_computed_digest is null then
        v_submission_verdict := 'verifier_error';
      elsif private.task_digest_matches(v_computed_digest, v_verifier.expected_digest) then
        v_submission_verdict := 'correct';
        v_submitted_verifier_id := v_verifier.verifier_id;
      else
        v_submission_verdict := 'incorrect';
        v_submitted_verifier_id := v_verifier.verifier_id;
      end if;
    end if;
  end if;

  if v_managed and v_submission_verdict not in ('correct', 'incorrect') then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;

  -- Correct answers remain durable attempts but do not consume rate-limit
  -- budget. The participant-state and limiter row locks cover both admission and
  -- accounting, so concurrent submissions cannot overspend the window.
  if v_submission_verdict is distinct from 'correct' then
    perform private.consume_task_request_limit(p_profile_id, v_task.id);
  end if;

  /*
   * Manual review is authoritative once present. A later automatic retry may
   * still record its immutable verdict, but it cannot silently replace the
   * staff member's current projection.
   */
  select exists (
    select 1
    from private.task_score_events as event_row
    where event_row.event_kind = 'review'
      and event_row.profile_id = p_profile_id
      and event_row.task_id = v_task.id
      and event_row.stage_key = v_stage.stage_key
  )
  into v_has_staff_review;

  v_submission_fingerprint := private.task_submission_fingerprint(
    v_fingerprint_pepper_key_id,
    v_task.id::text || ':' || v_stage.id::text,
    p_answer
  );

  if v_submission_fingerprint is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  select coalesce(max(submission.attempt_number), 0) + 1
  into v_attempt_number
  from private.task_submissions as submission
  where submission.profile_id = p_profile_id
    and submission.task_id = v_task.id
    and submission.stage_key = v_stage.stage_key;

  select exists (
    select 1
    from private.task_stage_progress as progress
    where progress.profile_id = p_profile_id
      and progress.task_id = v_task.id
      and progress.stage_key = v_stage.stage_key
  )
  into v_already_completed;

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_credit_awarded_numerator := 1;
  end if;

  v_points_awarded := private.task_version_stage_points(
    v_generation.task_version_id,
    v_stage.id,
    v_credit_awarded_numerator,
    v_credit_awarded_denominator
  );

  v_retention_until := case when v_managed then clock_timestamp()
    else coalesce(v_deadline, clock_timestamp()) + interval '90 days' end;
  if v_managed and (v_deadline is null or clock_timestamp() >= v_deadline) then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  insert into private.task_submissions (
    profile_id,
    task_id,
    offering_id,
    task_version_id,
    generation_id,
    stage_id,
    stage_key,
    idempotency_key,
    fingerprint_pepper_key_id,
    submission_fingerprint,
    verdict,
    verifier_id,
    attempt_number,
    credit_awarded_numerator,
    credit_awarded_denominator,
    points_awarded_numerator,
    points_awarded_denominator,
    answer_retention_until
  )
  values (
    p_profile_id,
    v_task.id,
    v_task.offering_id,
    v_generation.task_version_id,
    v_generation.generation_id,
    v_stage.id,
    v_stage.stage_key,
    v_idempotency_key,
    v_fingerprint_pepper_key_id,
    v_submission_fingerprint,
    v_submission_verdict,
    case
      when v_submission_verdict in ('correct', 'incorrect') then v_submitted_verifier_id
      else null
    end,
    v_attempt_number,
    v_credit_awarded_numerator,
    v_credit_awarded_denominator,
    (v_points_awarded).numerator,
    (v_points_awarded).denominator,
    v_retention_until
  )
  returning * into v_submission;

  if not v_managed then
    insert into private.task_submission_answers (
      submission_id,
      profile_id,
      task_id,
      offering_id,
      submitted_answer,
      normalized_answer
    )
    values (
      v_submission.submission_id,
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      p_answer,
      v_normalized_answer
    );
  end if;

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_score_event_id := null;

    insert into private.task_score_events (
      event_kind,
      profile_id,
      task_id,
      offering_id,
      task_version_id,
      generation_id,
      stage_id,
      stage_key,
      source_submission_id,
      attempt_number,
      credit_numerator,
      credit_denominator,
      points_awarded_numerator,
      points_awarded_denominator
    )
    values (
      'solve',
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      v_generation.task_version_id,
      v_generation.generation_id,
      v_stage.id,
      v_stage.stage_key,
      v_submission.submission_id,
      v_attempt_number,
      1,
      1,
      (v_points_awarded).numerator,
      (v_points_awarded).denominator
    )
    on conflict do nothing
    returning score_event_id into v_score_event_id;

    if v_score_event_id is null then
      select event_row.score_event_id
      into strict v_score_event_id
      from private.task_score_events as event_row
      where event_row.event_kind = 'solve'
        and event_row.profile_id = p_profile_id
        and event_row.task_id = v_task.id
        and event_row.stage_key = v_stage.stage_key;
    end if;

    insert into private.task_stage_progress (
      profile_id,
      task_id,
      offering_id,
      task_version_id,
      stage_id,
      stage_key,
      source_generation_id,
      source_score_event_id,
      credit_numerator,
      credit_denominator
    )
    values (
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      v_generation.task_version_id,
      v_stage.id,
      v_stage.stage_key,
      v_generation.generation_id,
      v_score_event_id,
      1,
      1
    )
    on conflict on constraint task_stage_progress_pkey do nothing;

    if private.task_required_answers_complete(v_task.id, p_profile_id) then
      update private.task_participant_states as state
      set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
      where state.profile_id = p_profile_id
        and state.task_id = v_task.id
        and state.offering_id = v_task.offering_id;

      with cancelled as (
        update private.task_generations as generation
        set slot = null,
            status = 'cancelled',
            cancelled_at = clock_timestamp(),
            terminal_reason = 'required_stages_verified'
        where generation.profile_id = p_profile_id
          and generation.task_id = v_task.id
          and generation.slot = 'pending'
        returning generation.generation_id
      )
      update private.task_generation_operations as operation
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'required_stages_verified'
      where operation.generation_id in (select cancelled.generation_id from cancelled)
        and operation.status in ('queued', 'claimed');
    end if;
  end if;

  return query
  select v_submission.submission_id,
         v_submission.task_id,
         v_submission.stage_key::text,
         v_submission.verdict,
         v_submission.points_awarded_numerator::text,
         v_submission.points_awarded_denominator::text,
         v_submission.attempt_number::integer,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

CREATE VIEW "private"."task_instance_images" WITH (security_invoker=true) AS  SELECT generation.generation_id,
    image.image_ref,
    image.image_digest
   FROM ((private.task_generations generation
     JOIN private.managed_participants managed USING (profile_id, offering_id))
     JOIN private.prebuilt_task_images image USING (task_version_id))
  WHERE (NOT (EXISTS ( SELECT 1
           FROM private.task_generation_operations op
          WHERE ((op.generation_id = generation.generation_id) AND (op.operation_kind = 'build_task_artifact'::private.task_generation_operation_kind)))))
UNION ALL
 SELECT artifact.generation_id,
    artifact.artifact_ref AS image_ref,
    artifact.artifact_digest AS image_digest
   FROM (private.task_generation_artifacts artifact
     JOIN private.task_generation_operations builder ON (((builder.operation_id = artifact.operation_id) AND (builder.operation_kind = 'build_task_artifact'::private.task_generation_operation_kind) AND (builder.status = 'completed'::private.task_generation_operation_status))));

CREATE OR REPLACE FUNCTION private.task_generation_instance_prerequisites_complete (
  p_generation_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (private.task_generations generation
              JOIN private.task_instance_images image USING (generation_id))
           WHERE
             ((generation.generation_id = task_generation_instance_prerequisites_complete.p_generation_id) AND (generation.backend = 'instance'::private.task_backend) AND
             (generation.slot = 'pending'::private.task_generation_slot) AND (generation.status = 'pending'::private.task_generation_status) AND (NOT (EXISTS ( SELECT 1
                    FROM private.task_version_stages stage
                   WHERE
                     ((stage.task_version_id = generation.task_version_id) AND (stage.task_definition_id = generation.task_definition_id) AND (stage.stage_type = ANY
                     (ARRAY['generated_answer'::private.task_stage_type, 'shared_answer'::private.task_stage_type])) AND
                     (stage.scoring_mode = 'automatic'::private.task_scoring_mode) AND (NOT (EXISTS ( SELECT 1
                            FROM private.task_verifiers verifier
                           WHERE
                             ((verifier.task_version_id = stage.task_version_id) AND (verifier.stage_id = stage.id) AND ((verifier.stage_key)::text = (stage.stage_key)::text) AND
                             (((stage.verifier_kind = 'shared'::private.task_verifier_kind) AND (verifier.verifier_kind = 'shared'::private.task_verifier_kind) AND
                             (verifier.generation_id IS NULL)) OR
                             ((stage.verifier_kind = 'generated'::private.task_verifier_kind) AND (verifier.verifier_kind = 'generated'::private.task_verifier_kind) AND
                             (verifier.generation_id = generation.generation_id) AND (verifier.profile_id = generation.profile_id) AND (verifier.task_id = generation.task_id) AND
                             (verifier.offering_id = generation.offering_id))))))))))))))
  AS "exists";
END;

ALTER FUNCTION "private"."task_generation_instance_prerequisites_complete"(uuid) OWNER TO "ainigma_function_owner";

COMMENT ON FUNCTION "private"."task_generation_instance_prerequisites_complete"(uuid) IS 'Check that a pending instance generation has committed artifact provenance and every verifier.';

REVOKE ALL ON FUNCTION "private"."begin_managed_task_generation"(uuid, uuid, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."request_managed_task_generation"(uuid, uuid, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_generation_instance_prerequisites_complete"(uuid) FROM PUBLIC;

GRANT SELECT ON TABLE "private"."task_instance_images" TO "ainigma_function_owner";

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_check"
    CHECK
    (((image_ref = (('file:///var/lib/ainigma-artifacts/'::text || (image_digest)::text) || '.tar'::text)) OR (image_ref = ('source://sha256/'::text || (image_digest)::text))));
