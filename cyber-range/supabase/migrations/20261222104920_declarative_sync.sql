SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_operator_report (
  p_run    private.range_runs,
  p_viewer uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_owner uuid := private.range_run_owner(p_run);
  v_report jsonb := private.range_report(p_run);
  v_config jsonb;
  v_pricing jsonb;
begin
  select e.configurations->t.configuration_index, private.range_pricing(p_run,e.pricing->t.configuration_index)
  into v_config, v_pricing from private.range_evaluation_trials t
  join private.range_evaluations e using (evaluation_id) where t.run_id = p_run.run_id;
  if found then
    v_report := v_report || jsonb_build_object('configuration',
      jsonb_strip_nulls(jsonb_build_object('model',v_config->'model','harness',v_config->'harness',
        'effort',v_config->'effort')), 'pricing',v_pricing);
  end if;
  v_report := v_report || private.range_report_agent(p_run.agent_id,p_run.release_id,v_owner,p_viewer);
  if v_report ? 'agent_private' then
    -- Share only the explicit outcome code. Never forward diagnostics or stream text.
    v_report := v_report || jsonb_build_object('agent_name','Private agent','instance_id',null,
      'reason',case when p_run.status = 'completed' and p_run.close_reason = 'refuse_task'
        then 'refuse_task' end);
  end if;
  return v_report || jsonb_build_object('operator_id',v_owner,'operator_name',private.range_operator_name(v_owner));
end
$function$;
