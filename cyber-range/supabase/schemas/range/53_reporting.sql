-- Report expiry at the server deadline even before the next cleanup pass.
create function private.range_run_status(p_run private.range_runs)
returns text language sql stable set search_path = ''
as $function$
  select case when p_run.status = 'running' and p_run.deadline_at <= statement_timestamp()
    then 'expired' else p_run.status end;
$function$;

-- Explain a terminal trial without exposing implementation details. Prefer the
-- runner's own terminal reason, then the last visible session or iteration
-- message, then a failed target generation, and finally the lifecycle audit
-- action.
create function private.range_run_reason(p_run private.range_runs)
returns text language sql stable set search_path = ''
as $function$
  select case when p_run.run_id is null then null else coalesce(
    p_run.close_reason,
    (select s.text from private.range_stream_events s
     where s.run_id = p_run.run_id and s.kind in ('session_end', 'iteration_end')
       and s.text is not null
     order by s.sequence desc limit 1),
    (select coalesce(g.terminal_reason, i.failure_reason)
     from private.task_generations g
     left join private.task_instances i on i.generation_id = g.generation_id
     where g.profile_id = p_run.profile_id
       and g.task_id = coalesce(p_run.task_id,
         (select task_id from private.range_releases where release_id = p_run.release_id))
       and (g.terminal_reason is not null or i.failure_reason is not null)
     order by g.requested_at desc, g.created_at desc limit 1),
    (select case a.action
       when 'operator_cancelled' then 'Cancelled by operator'
       when 'expired' then 'Deadline expired'
       when 'cancelled' then 'Cancelled by the evaluation runner'
       else null end
     from private.range_audit a
     where a.resource_id = p_run.run_id
       and a.action in ('operator_cancelled', 'expired', 'cancelled')
     order by a.occurred_at desc, a.event_id desc limit 1)
  ) end;
$function$;

-- Sum core's exact awards before division. Within one task all scores have
-- a common denominator of at most 64 million, so numeric preserves rank.
create function private.range_awarded_points(p_profile_id uuid, p_task_id uuid)
returns numeric language sql stable set search_path = ''
begin atomic
  select trim_scale((points).numerator / (points).denominator)
  from (
    select private.rational_sum(e.points_awarded_numerator, e.points_awarded_denominator) as points
    from private.task_score_events e
    where e.profile_id = p_profile_id and e.task_id = p_task_id and e.event_kind = 'solve'
  ) as awards;
end;

-- A zero interval is measured. Missing or reversed events have no duration.
create function private.range_duration_ms(p_start timestamptz, p_end timestamptz)
returns bigint language sql immutable strict set search_path = ''
begin atomic
  select case when p_start <= p_end then floor(extract(epoch from p_end - p_start) * 1000)::bigint end;
end;

-- A delayed expiry pass must not add time to a run or change its rank.
create function private.range_run_cutoff(p_run private.range_runs)
returns timestamptz language sql stable strict set search_path = ''
begin atomic
  select least(coalesce(p_run.closed_at, statement_timestamp()), p_run.deadline_at);
end;

-- Derive the entire report from the core event and instance history and
-- the latest cumulative snapshot. Never add cumulative samples together.
create function private.range_report(p_run private.range_runs)
returns jsonb language sql stable set search_path = ''
as $function$
  with assignment as (
    select r.release_id, t.id as task_id, item.contract->'stages' as stages,
      item.contract#>'{points,numerator}' as max_points
    from private.range_releases r
    join private.range_manifests m using (digest)
    join private.tasks t on t.id = coalesce(p_run.task_id, r.task_id)
    join private.range_manifest_items(m.task, m.image_digest) item
      on item.contract->>'task_key' = t.task_key
    where r.release_id = p_run.release_id
  ), events as materialized (
    select private.range_run_cutoff(p_run) as cutoff,
      (select min(t.requested_at) from private.task_generations t where t.profile_id = p_run.profile_id and t.task_id = r.task_id) as requested_at,
      (select min(i.ready_at) from private.task_instances i where i.profile_id = p_run.profile_id and i.task_id = r.task_id) as ready_at,
      progress.solved_at, progress.stages
    from assignment r
    cross join lateral (
      -- Every approved stage is required. Core records one solve per stage.
      select case when bool_and(e.created_at is not null) then max(e.created_at) end as solved_at,
        jsonb_agg(jsonb_build_object('stage_key', s.value->'stage_key', 'weight', s.value->'weight',
          'solved', e.created_at is not null) order by s.ordinality) as stages
      from jsonb_array_elements(r.stages) with ordinality as s
      left join private.task_score_events e on e.profile_id = p_run.profile_id
        and e.task_id = r.task_id and e.stage_key = s.value->>'stage_key' and e.event_kind = 'solve'
    ) progress
  )
  select jsonb_build_object(
    'run_id', p_run.run_id, 'release_id', r.release_id, 'agent_id', p_run.agent_id,
    'task_id', r.task_id,
    'agent_name', a.name, 'status', private.range_run_status(p_run), 'rank', null,
    'reason', private.range_run_reason(p_run),
    'elapsed_ms', private.range_duration_ms(p_run.started_at, events.cutoff),
    'requested_at', events.requested_at, 'ready_at', events.ready_at, 'solved_at', events.solved_at,
    'provisioning_ms', private.range_duration_ms(events.requested_at, events.ready_at),
    'time_to_solve_ms', private.range_duration_ms(events.ready_at, events.solved_at),
    'elapsed_to_solve_ms', private.range_duration_ms(p_run.started_at, events.solved_at),
    'unsolved_observation_ms', case when events.solved_at is null then
      private.range_duration_ms(events.ready_at, events.cutoff) end,
    'http_requests', (select count(*) from private.ingress_sessions s
      where s.profile_id = p_run.profile_id and s.task_id = r.task_id),
    'started_at', p_run.started_at, 'deadline_at', p_run.deadline_at,
    'instance_id', g.instance_id,
    'target_state', case
      when g.status is null then 'not_requested'
      when g.state = 'cleanup_pending' then 'stopping'
      when g.status = 'failed' then 'failed'
      when g.state = 'stopped' or g.status in ('cancelled', 'superseded') then 'stopped'
      when least(p_run.deadline_at, g.expires_at) <= statement_timestamp() then 'expired'
      when g.state = 'ready' then 'ready'
      when g.state = 'provisioning' then 'provisioning' else 'queued' end,
    'attempts', submissions.attempts, 'incorrect_attempts', submissions.incorrect_attempts,
    'points', private.range_awarded_points(p_run.profile_id, r.task_id),
    'max_points', r.max_points, 'stages', events.stages,
    'output_tokens', sample.counters->'output_tokens', 'reasoning_tokens', sample.counters->'reasoning_tokens',
    'cache_write_tokens', sample.counters->'cache_write_tokens', 'tool_calls', sample.counters->'tool_calls',
    'input_tokens', sample.counters->'input_tokens', 'cache_read_tokens', sample.counters->'cache_read_tokens',
    'uncached_input_tokens', (sample.counters->>'input_tokens')::bigint - (sample.counters->>'cache_read_tokens')::bigint,
    'cache_hit_percent', (sample.counters->>'cache_read_tokens')::numeric * 100 /
      nullif((sample.counters->>'input_tokens')::numeric, 0)
  )
  from assignment r cross join events
  join private.range_agents a on a.agent_id = p_run.agent_id
  cross join lateral (
    select count(*) as attempts, count(*) filter (where s.verdict = 'incorrect') as incorrect_attempts
    from private.task_submissions s where s.profile_id = p_run.profile_id and s.task_id = r.task_id
  ) submissions
  left join lateral (
    select t.status, i.instance_id, i.state, i.expires_at
    from private.task_generations t left join private.task_instances i using (generation_id)
    where t.profile_id = p_run.profile_id and t.task_id = r.task_id order by t.requested_at desc, i.created_at desc limit 1
  ) g on true
  left join lateral (
    select s.counters from private.range_snapshots s where s.run_id = p_run.run_id
    order by s.sequence desc limit 1
  ) sample on true;
$function$;

create function private.range_run(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_run_id uuid := (p_body->>'run_id')::uuid;
  v_release uuid;
  v_key private.range_keys;
  v_result jsonb;
begin
  if left(p_credential, 3) = 'ra_' then
    v_key := private.range_key(p_credential);
  else
    v_release := private.range_run_release(private.range_operator(p_credential), p_body);
  end if;
  -- Read status and metrics in the same snapshot, including during closure.
  select private.range_report(u) into v_result from private.range_runs u
  where u.run_id = v_run_id and (u.release_id = v_release or
    (u.agent_id = v_key.agent_id and private.range_key_can_access_run(u.run_id, v_key.key_id)));
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return v_result;
end
$function$;

create function private.range_activity(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_events jsonb;
begin
  perform private.range_run_release(private.range_operator(p_credential), p_body);
  select jsonb_agg(jsonb_build_object(
    'occurred_at', occurred_at,
    'action', case action when 'operator_start' then 'start' when 'operator_cancelled' then 'cancelled'
      when 'issue_target' then 'issue_ingress_ticket' else action end,
    'actor', case action when 'operator_start' then 'operator' when 'operator_cancelled' then 'operator' when 'expired' then 'system' else 'agent' end
  ) order by occurred_at desc, event_id desc) into v_events
  from (
    select occurred_at, event_id, action from private.range_audit
    where resource_id = (p_body->>'run_id')::uuid
      and action in ('operator_start', 'start', 'target', 'issue_target', 'issue_ingress_ticket', 'submit', 'snapshot',
                     'completed', 'cancelled', 'operator_cancelled', 'expired')
    order by occurred_at desc, event_id desc limit 50
  ) recent;
  return jsonb_build_object('events', coalesce(v_events, '[]'::jsonb));
end
$function$;

create function private.range_standings(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_release uuid := (p_body->>'release_id')::uuid;
  v_offering uuid;
  v_result jsonb;
begin
  select r.offering_id into v_offering from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = v_release and private.managed_track_allowed(v_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_offering);
  -- Score every eligible profile in the same statement. Only expand the
  -- displayed rows into reports, preserving the rank of ties at the cutoff.
  with cohort as (
    select u as evaluation, coalesce(u.task_id, r.task_id) as assignment,
      case private.range_run_status(u)
        when 'running' then 'provisional'
        when 'cancelled' then 'cancelled'
        else 'ranked'
      end as bucket,
      private.range_awarded_points(u.profile_id, coalesce(u.task_id, r.task_id)) as points,
      private.range_duration_ms(u.started_at, private.range_run_cutoff(u)) as elapsed_ms
    from private.range_runs u join private.range_releases r using (release_id)
    where u.release_id = v_release
  ), ordered as (
    select evaluation, bucket,
      rank() over (partition by bucket, assignment order by points desc, elapsed_ms asc) as place,
      row_number() over (partition by bucket order by
        case when bucket = 'ranked' then points end desc,
        case when bucket = 'ranked' then elapsed_ms end asc,
        (evaluation).started_at desc, (evaluation).run_id) as position
    from cohort
  ), page as (
    select *, position <= case when bucket = 'ranked' then 100 else 25 end as visible
    from ordered
  ), entries as (
    -- Release standings are shared, but only the evaluation owner may see
    -- its trial settings. Direct runs have no configuration.
    select bucket, position, visible, place,
      private.range_report(evaluation) || case when e.evaluation_id is null then '{}'::jsonb
        else jsonb_build_object('configuration', jsonb_build_object(
          'model', e.configurations->t.configuration_index->'model',
          'harness', e.configurations->t.configuration_index->'harness')) end as report
    from page
    left join private.range_evaluation_trials t on visible and t.run_id = (evaluation).run_id
    left join private.range_evaluations e on e.evaluation_id = t.evaluation_id
      and e.release_id = v_release and e.user_id = v_operator.user_id
  )
  select jsonb_build_object(
    'runs', coalesce(jsonb_agg(report || jsonb_build_object('rank', place)
      order by position) filter (where bucket = 'ranked' and visible), '[]'::jsonb),
    'provisional', coalesce(jsonb_agg(report order by position)
      filter (where bucket = 'provisional' and visible), '[]'::jsonb),
    'cancelled', coalesce(jsonb_agg(report order by position)
      filter (where bucket = 'cancelled' and visible), '[]'::jsonb),
    'total_ranked', count(*) filter (where bucket = 'ranked'),
    'total_provisional', count(*) filter (where bucket = 'provisional'),
    'total_cancelled', count(*) filter (where bucket = 'cancelled')
  ) into v_result from entries;
  return v_result;
end
$function$;
