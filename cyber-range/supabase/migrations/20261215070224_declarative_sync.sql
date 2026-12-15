SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_duration_ms (
  p_start timestamp with time zone,
  p_end   timestamp with time zone
)
  RETURNS bigint
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (p_start <= p_end) THEN (floor((EXTRACT(epoch FROM (p_end - p_start)) * (1000)::numeric)))::bigint
             ELSE NULL::bigint
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_duration_ms"(timestamp WITH time zone, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_report (
  p_run private.range_runs
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with events as materialized (
    select least(coalesce(p_run.closed_at, statement_timestamp()), p_run.deadline_at) as cutoff,
      (select min(t.requested_at) from private.task_generations t where t.profile_id = p_run.profile_id) as requested_at,
      (select min(i.ready_at) from private.task_instances i where i.profile_id = p_run.profile_id) as ready_at,
      (select min(e.created_at) from private.task_score_events e
        where e.profile_id = p_run.profile_id and e.event_kind = 'solve') as solved_at
  )
  select jsonb_build_object(
    'run_id', p_run.run_id, 'release_id', r.release_id, 'agent_id', p_run.agent_id, 'task_id', r.task_id,
    'agent_name', a.name, 'status', private.range_run_status(p_run), 'rank', null,
    'elapsed_ms', greatest(0, private.range_duration_ms(p_run.started_at, events.cutoff)),
    'requested_at', events.requested_at, 'ready_at', events.ready_at, 'solved_at', events.solved_at,
    'provisioning_ms', private.range_duration_ms(events.requested_at, events.ready_at),
    'time_to_solve_ms', private.range_duration_ms(events.ready_at, events.solved_at),
    'elapsed_to_solve_ms', private.range_duration_ms(p_run.started_at, events.solved_at),
    'unsolved_observation_ms', case when events.solved_at is null then
      private.range_duration_ms(events.ready_at, events.cutoff) end,
    'http_requests', (select count(*) from private.task_instances i
      join private.range_audit audit on audit.action = 'admit' and audit.resource_id = i.instance_id
      where i.profile_id = p_run.profile_id),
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
    'attempts', (select count(*) from private.task_submissions s where s.profile_id = p_run.profile_id),
    'points', private.range_points(p_run.profile_id), 'output_tokens', sample.counters->'output_tokens',
    'input_tokens', sample.counters->'input_tokens', 'cache_read_tokens', sample.counters->'cache_read_tokens',
    'uncached_input_tokens', (sample.counters->>'input_tokens')::bigint - (sample.counters->>'cache_read_tokens')::bigint,
    'cache_hit_percent', (sample.counters->>'cache_read_tokens')::numeric * 100 /
      nullif((sample.counters->>'input_tokens')::numeric, 0)
  )
  from private.range_releases r
  cross join events
  join private.range_agents a on a.agent_id = p_run.agent_id
  left join lateral (
    select t.status, i.instance_id, i.state, i.expires_at
    from private.task_generations t left join private.task_instances i using (generation_id)
    where t.profile_id = p_run.profile_id order by t.requested_at desc, i.created_at desc limit 1
  ) g on true
  left join lateral (
    select s.counters from private.range_snapshots s where s.run_id = p_run.run_id
    order by s.sequence desc limit 1
  ) sample on true
  where r.release_id = p_run.release_id;
$function$;

REVOKE ALL ON FUNCTION "private"."range_duration_ms"(timestamp WITH time zone, timestamp WITH time zone) FROM PUBLIC;
