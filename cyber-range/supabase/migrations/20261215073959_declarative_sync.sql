SET local check_function_bodies = off;

DROP FUNCTION "private"."range_points"(uuid);

CREATE OR REPLACE FUNCTION private.range_admit (
  p_credential  text,
  p_instance_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_grant text;
  v_expires timestamptz;
  v_profile uuid;
  v_key uuid;
begin
  select u.profile_id, k.key_id, least(u.deadline_at, k.expires_at, t.expires_at, i.expires_at)
  into v_profile, v_key, v_expires
  from private.range_target_tokens t
  join private.range_keys k using (key_id)
  join private.range_agents a using (agent_id)
  join private.range_runs u on u.run_id = t.run_id and u.agent_id = k.agent_id
  join private.range_releases r on r.release_id = u.release_id
  join private.task_instances i on i.profile_id = u.profile_id and i.offering_id = r.offering_id
    and i.task_id = coalesce(u.task_id, r.task_id)
  where t.verifier = private.range_hash(p_credential) and i.instance_id = p_instance_id
    and a.enabled and k.revoked_at is null and u.status = 'running' and i.state = 'ready'
  for share of a, k, u, t;
  if not found or v_expires <= clock_timestamp() then
    raise sqlstate 'PT401' using message = 'target_credential_required';
  end if;
  v_grant := private.issue_managed_ingress_grant(v_profile, p_instance_id, v_expires);
  insert into private.range_audit (action, actor_id, resource_id)
  values ('admit', v_key, p_instance_id);
  return jsonb_build_object('grant', v_grant,
    'remaining_ms', greatest(0, floor(extract(epoch from v_expires - clock_timestamp()) * 1000))::integer);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_points (
  p_profile_id uuid,
  p_task_id    uuid
)
  RETURNS integer
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (COALESCE(sum(e.points_awarded_numerator), (0)::numeric))::integer
  AS "coalesce"
    FROM private.task_score_events e
   WHERE ((e.profile_id = range_points.p_profile_id) AND (e.task_id = range_points.p_task_id) AND (e.event_kind = 'solve'::private.task_score_event_kind));
END;

ALTER FUNCTION "private"."range_points"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_report (
  p_run private.range_runs
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with assignment as (
    select release_id, coalesce(p_run.task_id, task_id) as task_id
    from private.range_releases where release_id = p_run.release_id
  ), events as materialized (
    select least(coalesce(p_run.closed_at, statement_timestamp()), p_run.deadline_at) as cutoff,
      (select min(t.requested_at) from private.task_generations t where t.profile_id = p_run.profile_id and t.task_id = r.task_id) as requested_at,
      (select min(i.ready_at) from private.task_instances i where i.profile_id = p_run.profile_id and i.task_id = r.task_id) as ready_at,
      (select min(e.created_at) from private.task_score_events e
        where e.profile_id = p_run.profile_id and e.task_id = r.task_id and e.event_kind = 'solve') as solved_at
    from assignment r
  )
  select jsonb_build_object(
    'run_id', p_run.run_id, 'release_id', r.release_id, 'agent_id', p_run.agent_id,
    'task_id', r.task_id,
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
      where i.profile_id = p_run.profile_id and i.task_id = r.task_id),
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
    'attempts', (select count(*) from private.task_submissions s where s.profile_id = p_run.profile_id and s.task_id = r.task_id),
    'points', private.range_points(p_run.profile_id, r.task_id), 'output_tokens', sample.counters->'output_tokens',
    'input_tokens', sample.counters->'input_tokens', 'cache_read_tokens', sample.counters->'cache_read_tokens',
    'uncached_input_tokens', (sample.counters->>'input_tokens')::bigint - (sample.counters->>'cache_read_tokens')::bigint,
    'cache_hit_percent', (sample.counters->>'cache_read_tokens')::numeric * 100 /
      nullif((sample.counters->>'input_tokens')::numeric, 0)
  )
  from assignment r cross join events
  join private.range_agents a on a.agent_id = p_run.agent_id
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
  where r.release_id = v_release and m.track_key = v_operator.track_key;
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
      private.range_points(u.profile_id, coalesce(u.task_id, r.task_id)) as points
    from private.range_runs u join private.range_releases r using (release_id)
    where u.release_id = v_release
  ), ordered as (
    select evaluation, bucket,
      rank() over (partition by bucket, assignment order by points desc) as place,
      row_number() over (partition by bucket order by
        case when bucket = 'ranked' then points end desc,
        (evaluation).started_at desc, (evaluation).run_id) as position
    from cohort
  )
  select jsonb_build_object(
    'runs', coalesce(jsonb_agg(private.range_report(evaluation) || jsonb_build_object('rank', place)
      order by position) filter (where bucket = 'ranked' and position <= 100), '[]'::jsonb),
    'provisional', coalesce(jsonb_agg(private.range_report(evaluation) order by position)
      filter (where bucket = 'provisional' and position <= 25), '[]'::jsonb),
    'cancelled', coalesce(jsonb_agg(private.range_report(evaluation) order by position)
      filter (where bucket = 'cancelled' and position <= 25), '[]'::jsonb),
    'total_ranked', count(*) filter (where bucket = 'ranked'),
    'total_provisional', count(*) filter (where bucket = 'provisional'),
    'total_cancelled', count(*) filter (where bucket = 'cancelled')
  ) into v_result from ordered;
  return v_result;
end
$function$;

REVOKE ALL ON FUNCTION "private"."range_points"(uuid, uuid) FROM PUBLIC;
