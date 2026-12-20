SET local check_function_bodies = off;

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
  v_id uuid := private.range_owned_evaluation(private.range_operator(p_credential), p_body);
  v_result jsonb;
begin
  -- Read status and every score in a single snapshot, even during closure.
  select private.range_evaluation_summary(e) - 'trial_count' - 'finished_count'
    || jsonb_build_object('configurations', e.configurations, 'trials', (
      select jsonb_agg(jsonb_build_object(
        'configuration_index', t.configuration_index, 'repetition', t.repetition,
        'task_id', t.task_id, 'task_key', a.task_key, 'run_id', t.run_id,
        'status', coalesce(private.range_run_status(r),
          case when e.cancelled_at is null then 'queued' else 'cancelled' end),
        'reason', case when r.run_id is null then
          case when e.cancelled_at is not null then 'Evaluation cancelled' else null end
          else private.range_run_reason(r) end,
        'points', case when t.run_id is not null then private.range_awarded_points(r.profile_id, t.task_id) end,
        'max_points', v.points_numerator,
        'elapsed_ms', private.range_duration_ms(r.started_at, private.range_run_cutoff(r))) order by t.trial_id)
      from private.range_evaluation_trials t
      join private.tasks a on a.id = t.task_id
      join private.task_versions v on v.id = a.task_version_id
      left join private.range_runs r using (run_id)
      where t.evaluation_id = e.evaluation_id
    )) into strict v_result
  from private.range_evaluations e where e.evaluation_id = v_id;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_report (
  p_run private.range_runs
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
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

CREATE OR REPLACE FUNCTION private.range_run_cutoff (
  p_run private.range_runs
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT LEAST(COALESCE((p_run).closed_at, statement_timestamp()), (p_run).deadline_at)
  AS "least";
END;

ALTER FUNCTION "private"."range_run_cutoff"(private.range_runs) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_standings (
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

REVOKE ALL ON FUNCTION "private"."range_run_cutoff"(private.range_runs) FROM PUBLIC;
