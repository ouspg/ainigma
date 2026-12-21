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
        'pricing', case when r.run_id is not null or (t.run_id is null and e.cancelled_at is null)
          then private.range_pricing(r,e.pricing->t.configuration_index) end,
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

CREATE OR REPLACE FUNCTION private.range_pricing (
  p_run   private.range_runs,
  p_terms jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (range_pricing.p_terms || jsonb_build_object('coverage',
         CASE
             WHEN (trial.status = 'completed'::text) THEN 'final_direct'::text
             ELSE 'incomplete'::text
         END,
           'input_tokens',
           (sample.counters -> 'input_tokens'::text),
           'output_tokens',
           (sample.counters -> 'output_tokens'::text),
           'cache_read_tokens',
           (sample.counters -> 'cache_read_tokens'::text),
           'cache_write_tokens', (sample.counters -> 'cache_write_tokens'::text), 'reasoning_tokens', (sample.counters -> 'reasoning_tokens'::text)))
    FROM (( VALUES ((range_pricing.p_run).run_id,private.range_run_status(range_pricing.p_run))) trial(run_id, status)
      LEFT JOIN LATERAL ( SELECT s.counters
            FROM private.range_snapshots s
           WHERE (s.run_id = trial.run_id)
           ORDER BY s.sequence DESC
          LIMIT 1) sample ON (true))
   WHERE
     ((jsonb_typeof(range_pricing.p_terms) = 'object'::text) AND ((range_pricing.p_run).deleted_at IS NULL) AND ((trial.run_id IS NULL) OR (trial.status = 'running'::text) OR
     (sample.counters IS NOT NULL)));
END;
