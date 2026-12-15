SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_run (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_run_id uuid := (p_body->>'run_id')::uuid;
  v_operator private.range_operators;
  v_release uuid;
  v_offering uuid;
  v_agent_id uuid;
  v_result jsonb;
begin
  if left(p_credential, 3) = 'rs_' then
    v_operator := private.range_operator(p_credential);
    select r.release_id, r.offering_id into v_release, v_offering from private.range_runs u
    join private.range_releases r using (release_id)
    join private.range_manifests m using (digest)
    where u.run_id = v_run_id and m.track_key = v_operator.track_key;
    if found then perform private.range_require_staff(v_operator.user_id, v_offering); end if;
  else
    v_agent_id := (private.range_key(p_credential)).agent_id;
  end if;
  -- Read status and metrics in the same snapshot, including during closure.
  select private.range_report(u) into v_result from private.range_runs u
  where u.run_id = v_run_id and (u.agent_id = v_agent_id or u.release_id = v_release);
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return v_result;
end
$function$;
