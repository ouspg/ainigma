SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_evaluation_claim (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  -- The same agent lock covers key rotation, concurrent claims and ordinary starts.
  v_key private.range_keys := private.range_key(p_credential);
  v_request uuid;
  v_trial private.range_evaluation_trials;
  v_candidate record;
  v_release private.range_releases;
  v_manifest private.range_manifests;
  v_run private.range_runs;
  v_skip_releases uuid[] := array[]::uuid[];
  v_skip_tasks uuid[] := array[]::uuid[];
  v_code text;
  v_error text;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"request_id":"string"}')
    or not pg_input_is_valid(p_body->>'request_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_claim'; end if;
  v_request := (p_body->>'request_id')::uuid;
  select * into v_trial from private.range_evaluation_trials
  where agent_id = v_key.agent_id and claim_id = v_request;
  if found then
    -- A late retry cannot consume a second trial or restart a closed one.
    if not private.range_key_can_access_run(v_trial.run_id, v_key.key_id) then
      return '{"trial":null}'::jsonb;
    end if;
    return jsonb_build_object('trial', private.range_live_trial(v_key.agent_id, v_trial.run_id));
  end if;
  if exists (
    select from private.range_runs r join private.range_evaluation_trials t using (run_id)
    where r.agent_id = v_key.agent_id and r.status = 'running' and r.deadline_at > clock_timestamp()
  ) then return '{"trial":null}'::jsonb; end if;

  -- Recheck the delegation at execution time. Look past one full 100-trial
  -- plan, making at most eight distinct admission attempts. Leave unavailable
  -- work queued and preserve the original error when nothing can start.
  for v_candidate in
    select t as trial, r.release_id,
      (e.configurations->t.configuration_index->>'timeout_seconds')::integer as timeout_seconds
    from private.range_evaluation_trials t
    join private.range_evaluations e using (evaluation_id, agent_id)
    join private.range_agents a using (agent_id)
    join private.range_operators o using (user_id, entitlement_version, track_key)
    join private.range_releases r using (release_id)
    join private.range_manifests m using (digest, track_key)
    join public.offering_memberships s using (offering_id)
    join private.auth_user_links l using (profile_id)
    where t.agent_id = v_key.agent_id and t.run_id is null and e.cancelled_at is null
      and o.enabled and l.auth_user_id = e.user_id and s.status = 'active' and s.role in ('owner', 'staff')
    order by t.trial_id limit 101 for no key update of e for share of s
  loop
    v_trial := v_candidate.trial;
    continue when v_candidate.release_id = any(v_skip_releases) or v_trial.task_id = any(v_skip_tasks);
    select * into strict v_release from private.range_releases where release_id = v_candidate.release_id;
    select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
    begin
      v_run := private.range_begin_run(v_key.agent_id, v_release, v_manifest,
        jsonb_build_object('task_id', v_trial.task_id), v_candidate.timeout_seconds);
    exception when sqlstate 'PT404' or sqlstate 'PT409' or sqlstate 'PT503' then
      if (sqlstate, sqlerrm) in (('PT409','builder_registration_required'), ('PT404','offering_not_found')) then
        v_skip_releases := array_append(v_skip_releases, v_release.release_id);
      elsif (sqlstate, sqlerrm) in (('PT404','task_not_found'), ('PT503','range_workers_unavailable')) then
        v_skip_tasks := array_append(v_skip_tasks, v_trial.task_id);
      else
        raise;
      end if;
      v_code := coalesce(v_code, sqlstate);
      v_error := coalesce(v_error, sqlerrm);
      exit when cardinality(v_skip_releases) + cardinality(v_skip_tasks) >= 8;
      continue;
    end;
    update private.range_evaluation_trials
      set run_id = v_run.run_id, claim_id = v_request, claim_key_id = v_key.key_id
    where trial_id = v_trial.trial_id;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('start', v_key.key_id, v_run.run_id);
    return jsonb_build_object('trial', private.range_live_trial(v_key.agent_id, v_run.run_id));
  end loop;
  if v_code is not null then raise exception using errcode = v_code, message = v_error; end if;
  return '{"trial":null}'::jsonb;
end
$function$;
