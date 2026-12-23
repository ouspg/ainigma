-- Serialize work for an agent, including competing request IDs. Lock the
-- agent before the key, as for issuance, rotation and disablement. A failed
-- operation rolls back the usage timestamp along with the rest of the work.
create function private.range_key(p_credential text)
returns private.range_keys language plpgsql set search_path = ''
as $function$
declare
  v_key private.range_keys;
begin
  select k.key_id into v_key.key_id from private.range_keys k join private.range_agents a using (agent_id)
  where k.verifier = private.range_hash(p_credential) and a.enabled
    and k.revoked_at is null and k.expires_at > clock_timestamp()
    and private.range_agent_owner(a.agent_id) is not null
    and (exists (select from private.range_runner_leases x where x.key_id = k.key_id)
      or private.range_key_owner(k.key_id) = private.range_agent_owner(a.agent_id))
  for no key update of a;
  update private.range_keys set last_used_at = clock_timestamp()
  where key_id = v_key.key_id and revoked_at is null and expires_at > clock_timestamp()
  returning * into v_key;
  if not found then
    raise sqlstate 'PT401' using message = 'agent_key_required';
  end if;
  return v_key;
end
$function$;

create function private.range_record_snapshot(p_run_id uuid, p_snapshot jsonb, p_latest boolean)
returns bigint language plpgsql set search_path = ''
as $function$
declare
  v_sequence bigint := (p_snapshot->>'sequence')::bigint;
  v_captured timestamptz := (p_snapshot->>'captured_at')::timestamptz;
  v_counts jsonb := p_snapshot - 'captured_at' - 'sequence';
  v_lower_bounds jsonb;
  v_max bigint;
  v_old private.range_snapshots;
begin
  if v_sequence is null or v_sequence not between 1 and 9007199254740991
    or v_captured is null or not isfinite(v_captured)
    or exists (
      select 1 from jsonb_each(v_counts) x
      where x.key not in ('input_tokens','output_tokens','cache_read_tokens','cache_write_tokens','reasoning_tokens','tool_calls')
        or jsonb_typeof(x.value) <> 'number' or x.value::text !~ '^[0-9]{1,16}$'
        or x.value::numeric > 9007199254740991
    )
  then raise sqlstate 'PT400' using message = 'invalid_snapshot'; end if;
  select max(sequence) into v_max from private.range_snapshots where run_id = p_run_id;
  if v_sequence <= v_max then
    select * into v_old from private.range_snapshots where run_id = p_run_id and sequence = v_sequence;
    if not found or (p_latest and v_sequence <> v_max)
      or (v_old.captured_at, v_old.counters) is distinct from (v_captured, v_counts) then
      raise sqlstate 'PT409' using message = 'snapshot_conflict';
    end if;
    return v_sequence;
  end if;
  if exists (
    select 1 from jsonb_each_text(v_counts) c
    where c.value::bigint < (
      select (s.counters->>c.key)::bigint from private.range_snapshots s
      where s.run_id = p_run_id and s.counters ? c.key order by s.sequence desc limit 1
    )
  ) then raise sqlstate 'PT409' using message = 'snapshot_decrease'; end if;
  -- A missing cumulative counter still has its previous value as a lower
  -- bound. Only store and report the measurements actually supplied.
  select jsonb_object_agg(k, coalesce(v_counts->k, (
    select s.counters->k from private.range_snapshots s
    where s.run_id = p_run_id and s.counters ? k order by s.sequence desc limit 1
  ), '0'::jsonb)) into v_lower_bounds
  from unnest(array['cache_read_tokens', 'cache_write_tokens', 'reasoning_tokens']) as keys(k);
  if (v_lower_bounds->>'cache_read_tokens')::bigint + (v_lower_bounds->>'cache_write_tokens')::bigint
       > (v_counts->>'input_tokens')::bigint
    or (v_lower_bounds->>'reasoning_tokens')::bigint > (v_counts->>'output_tokens')::bigint
  then raise sqlstate 'PT400' using message = 'invalid_snapshot'; end if;
  insert into private.range_snapshots (run_id, sequence, captured_at, counters)
  values (p_run_id, v_sequence, v_captured, v_counts);
  return v_sequence;
end
$function$;

-- Called with the run locked. Membership revocation invokes the core
-- cancellation and durable cleanup triggers in this transaction.
create function private.range_finish(p_run private.range_runs, p_outcome text, p_actor uuid)
returns void language plpgsql set search_path = ''
as $function$
declare
  v_offering uuid;
  v_now timestamptz;
  v_reason text;
begin
  select offering_id into strict v_offering from private.range_releases where release_id = p_run.release_id;
  perform private.close_managed_participant(v_offering, p_run.profile_id);
  v_now := clock_timestamp();
  -- A deadline crossed during bulk cancellation or lease cleanup must not
  -- roll back the other closures. Expiry wins at the actual close time.
  if p_outcome in ('evaluation_cancelled', 'runner_lost') then
    if v_now >= p_run.deadline_at then
      p_outcome := 'expired';
      p_actor := null;
    elsif p_outcome = 'evaluation_cancelled' then
      p_outcome := 'operator_cancelled';
    else
      p_outcome := 'cancelled';
      v_reason := 'Evaluation runner lease ended before the trial finished';
    end if;
  end if;
  if (v_now >= p_run.deadline_at) <> (p_outcome = 'expired') then
    if p_outcome = 'operator_cancelled' then raise sqlstate 'PT409' using message = 'run_closed'; end if;
    raise sqlstate 'PT410' using message = 'run_closed';
  end if;
  update private.range_runs
  set status = case p_outcome when 'operator_cancelled' then 'cancelled' else p_outcome end,
    closed_at = least(v_now, deadline_at), close_reason = v_reason
  where run_id = p_run.run_id and status = 'running';
  if not found then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values (p_outcome, p_actor, p_run.run_id);
end
$function$;

create function private.range_cancel(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_release uuid := private.range_run_release(v_operator, p_body);
  v_run private.range_runs;
begin
  select * into v_run from private.range_runs r
  where run_id = (p_body->>'run_id')::uuid and release_id = v_release
    and private.range_run_owner(r) = v_operator.user_id and r.deleted_at is null for update;
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  if v_run.status = 'running' and clock_timestamp() < v_run.deadline_at then
    perform private.range_finish(v_run, 'operator_cancelled', v_operator.user_id);
  elsif v_run.status <> 'cancelled' then
    raise sqlstate 'PT409' using message = 'run_closed';
  end if;
  return jsonb_build_object('run_id', v_run.run_id, 'status', 'cancelled');
end
$function$;

create function private.range_expire()
returns integer language plpgsql security definer set search_path = ''
as $function$
declare
  v_run private.range_runs;
  v_count integer := 0;
begin
  for v_run in select * from private.range_runs
    where status = 'running' and deadline_at <= statement_timestamp()
    order by deadline_at limit 8 for update skip locked
  loop
    perform private.range_finish(v_run, 'expired', null);
    v_count := v_count + 1;
  end loop;
  return v_count;
end
$function$;

create function private.range_evaluation_policy()
returns jsonb language sql immutable set search_path = ''
begin atomic
  select '{"max_configurations":8,"max_tasks":64,"max_repetitions":20,
           "max_iteration_limit":1000000,"max_timeout_seconds":3600,"max_trials":100,"max_active_runs":8}'::jsonb;
end;

create function private.range_max_agent_mutations_per_minute()
returns integer language sql immutable set search_path = ''
begin atomic
  select 120;
end;

create function private.range_operator_evaluation_policy()
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_capacity private.task_instance_capacity;
begin
  select * into v_capacity from private.task_instance_capacity where capacity_key;
  if not found then
    -- Core initializes this singleton lazily. Read back the winner if another
    -- session configured capacity before our insert.
    insert into private.task_instance_capacity default values
      on conflict (capacity_key) do nothing;
    select * into strict v_capacity from private.task_instance_capacity where capacity_key;
  end if;
  return private.range_evaluation_policy() || jsonb_build_object(
    'provisioning_timeout_seconds', v_capacity.provisioning_timeout_seconds,
    'max_absolute_lifetime_seconds', v_capacity.max_absolute_lifetime_seconds,
    'global_resource_limit', v_capacity.global_resource_limit,
    'max_concurrent_provisioning', v_capacity.max_concurrent_provisioning,
    'runner_lease_seconds', private.range_runner_lease_seconds(),
    'max_agent_mutations_per_minute', private.range_max_agent_mutations_per_minute());
end
$function$;

-- Count ordinary runs and evaluation trials alike until participant cleanup.
create function private.range_agent_has_capacity(p_agent_id uuid)
returns boolean language sql stable set search_path = ''
begin atomic
  select count(*) < (private.range_evaluation_policy()->>'max_active_runs')::integer
  from private.range_runs where agent_id = p_agent_id and status = 'running';
end;

-- Discovery and final admission use the same test. NULL means the task can
-- start. Enrollment still takes its own lock and checks the offering again.
create function private.range_task_blocker(p_release_id uuid, p_task_id uuid)
returns text language sql stable set search_path = ''
begin atomic
  select case
    when t.id is null or t.availability <> 'enabled' then 'task_not_found'
    when not private.range_release_registered(r.release_id) then 'builder_registration_required'
    when o.status <> 'published' or o.track_release_id is null then 'offering_not_found'
    when not exists (
      select from private.worker_hosts h
      left join private.managed_worker_hosts scope using (worker_host_id)
      where (h.offering_id = r.offering_id or private.managed_track_allowed(scope.track_key, m.track_key))
        and private.worker_supports_task_version(h.worker_host_id, t.task_version_id)
        and private.worker_route_ready(h.worker_host_id)
    ) then 'range_workers_unavailable'
  end
  from private.range_releases r
  join private.range_manifests m using (digest)
  join public.offerings o on o.id = r.offering_id
  left join private.tasks t on t.id = p_task_id and t.offering_id = r.offering_id
    and t.track_release_id = r.release_id
  where r.release_id = p_release_id;
end;

-- All entry points hold the agent lock through admission and enrollment.
-- Only an evaluation claim supplies a shorter, operator-approved timeout.
create function private.range_begin_run(p_agent_id uuid, p_release private.range_releases,
  p_manifest private.range_manifests, p_body jsonb, p_timeout_seconds integer default null)
returns private.range_runs language plpgsql set search_path = ''
as $function$
declare
  v_run private.range_runs;
  v_blocker text;
begin
  if not private.range_agent_has_capacity(p_agent_id)
  then raise sqlstate 'PT429' using message = 'active_run_limit'; end if;
  if p_body->>'task_id' is null and (p_body ? 'task_id' or p_manifest.task->1 is not null) then
    raise sqlstate 'PT400' using message = 'task_required';
  end if;
  v_run.task_id := coalesce((p_body->>'task_id')::uuid, p_release.task_id);
  v_blocker := private.range_task_blocker(p_release.release_id, v_run.task_id);
  if v_blocker is not null then
    case v_blocker
      when 'task_not_found', 'offering_not_found' then raise sqlstate 'PT404' using message = v_blocker;
      when 'builder_registration_required' then raise sqlstate 'PT409' using message = v_blocker;
      when 'range_workers_unavailable' then raise sqlstate 'PT503' using message = v_blocker;
    end case;
  end if;
  v_run.started_at := clock_timestamp();
  v_run.deadline_at := v_run.started_at
    + make_interval(secs => least(p_manifest.duration_seconds, p_timeout_seconds));
  v_run.profile_id := private.enroll_managed_participant(p_release.offering_id, v_run.deadline_at);
  insert into private.range_runs (release_id, task_id, agent_id, profile_id, started_at, deadline_at)
  values (p_release.release_id, v_run.task_id, p_agent_id, v_run.profile_id, v_run.started_at, v_run.deadline_at)
  returning run_id into v_run.run_id;
  return v_run;
end
$function$;

create function private.range_operator_start(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_request uuid := (p_body->>'request_id')::uuid;
  v_agent uuid := (p_body->>'agent_id')::uuid;
  v_release private.range_releases;
  v_manifest private.range_manifests;
  v_run private.range_runs;
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"request_id":"string","agent_id":"string","release_id":"string","task_id":"string"}')
    then raise sqlstate 'PT400' using message = 'invalid_start'; end if;
  perform 1 from private.range_agents where agent_id = v_agent and enabled
    and track_key = v_operator.track_key
    and private.range_agent_owner(agent_id) = v_operator.user_id for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  select r.* into v_release from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = (p_body->>'release_id')::uuid and private.managed_track_allowed(v_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  perform pg_advisory_xact_lock(hashtextextended('operator-start:' || v_operator.user_id || ':' || v_request, 0));
  select u.* into v_run from private.range_operator_starts s join private.range_runs u using (run_id)
  where s.user_id = v_operator.user_id and s.request_id = v_request;
  if found then
    if (v_run.release_id, v_run.agent_id, v_run.task_id) is distinct from
        (v_release.release_id, v_agent, (p_body->>'task_id')::uuid)
      then raise sqlstate 'PT409' using message = 'request_conflict'; end if;
  else
    select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
    v_run := private.range_begin_run(v_agent, v_release, v_manifest, p_body);
    insert into private.range_operator_starts (user_id, request_id, run_id)
    values (v_operator.user_id, v_request, v_run.run_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('operator_start', v_operator.user_id, v_run.run_id);
  end if;
  return jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
    'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
end
$function$;

create function private.range_mutate(p_credential text, p_body jsonb, p_operation text)
returns jsonb language plpgsql set search_path = ''
as $function$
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
  if p_operation = 'start' and exists (
    select from private.range_runner_leases where key_id = v_key.key_id
  ) then raise sqlstate 'PT403' using message = 'runner_key_restricted'; end if;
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
    if found and not private.range_key_can_access_run(v_replay.run_id, v_key.key_id) then
      raise sqlstate 'PT404' using message = 'run_not_found';
    end if;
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
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id and deleted_at is null for update;
    if not found or not private.range_key_can_access_run(v_run.run_id, v_key.key_id) then
      raise sqlstate 'PT404' using message = 'run_not_found';
    end if;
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
      where actor_id = v_key.key_id and action not in ('admit', 'evaluation_inference')
        and occurred_at > statement_timestamp() - interval '1 minute')
      >= private.range_max_agent_mutations_per_minute() then
    raise sqlstate 'PT429' using message = 'mutation_limit';
  end if;
  if p_operation = 'start' then
    select r.* into v_release from private.range_releases r
    join private.range_manifests m using (digest)
    join private.range_agents a on private.managed_track_allowed(a.track_key, m.track_key)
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
      if p_body ? 'reason' and (
        jsonb_typeof(p_body->'reason') <> 'string'
        or p_body->>'reason' is null
        or btrim(p_body->>'reason') <> p_body->>'reason'
        or char_length(p_body->>'reason') not between 1 and 2000
      ) then raise sqlstate 'PT400' using message = 'invalid_reason'; end if;
      if p_body->>'outcome' = 'completed' and v_snapshot is null then
        raise sqlstate 'PT400' using message = 'final_snapshot_required';
      end if;
      perform private.range_finish(v_run, p_body->>'outcome', v_key.key_id);
      if p_body ? 'reason' then
        update private.range_runs set close_reason = p_body->>'reason' where run_id = v_run.run_id;
      end if;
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

create function private.range_start(p_credential text, p_body jsonb)
returns jsonb language sql security definer set search_path = ''
begin atomic
  select private.range_mutate(p_credential, p_body, 'start');
end;

create function private.range_target(p_credential text, p_body jsonb)
returns jsonb language sql security definer set search_path = ''
begin atomic
  select private.range_mutate(p_credential, p_body, 'target');
end;

create function private.range_issue_ingress_ticket(p_credential text, p_body jsonb)
returns jsonb language sql security definer set search_path = ''
begin atomic
  select private.range_mutate(p_credential, p_body, 'issue_ingress_ticket');
end;

create function private.range_submit(p_credential text, p_body jsonb)
returns jsonb language sql security definer set search_path = ''
begin atomic
  select private.range_mutate(p_credential, p_body, 'submit');
end;

create function private.range_snapshot(p_credential text, p_body jsonb)
returns jsonb language sql security definer set search_path = ''
begin atomic
  select private.range_mutate(p_credential, p_body, 'snapshot');
end;

create function private.range_close(p_credential text, p_body jsonb)
returns jsonb language sql security definer set search_path = ''
begin atomic
  select private.range_mutate(p_credential, p_body, 'close');
end;
