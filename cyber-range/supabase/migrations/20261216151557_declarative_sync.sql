SET local check_function_bodies = off;

DROP FUNCTION "private"."range_runner_revoke_pending"(timestamp WITH time zone);

ALTER TABLE "private"."range_evaluation_trials"
  ADD COLUMN "inference_requests" smallint NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION private.range_evaluation_inference (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_run uuid;
  v_trial jsonb;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"run_id":"string","owner_id":"string"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or not pg_input_is_valid(p_body->>'owner_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_run'; end if;
  select r.run_id into v_run
  from private.range_evaluation_trials t join private.range_evaluations e using (evaluation_id, agent_id)
  join private.range_runs r using (run_id, agent_id, release_id, task_id)
  join private.range_operators o using (user_id, entitlement_version)
  join private.range_releases rel on rel.release_id = r.release_id
  join public.offering_memberships s on s.offering_id = rel.offering_id
  join private.auth_user_links l on l.profile_id = s.profile_id
  where r.run_id = (p_body->>'run_id')::uuid and r.agent_id = v_key.agent_id
    and private.range_key_can_access_run(r.run_id, v_key.key_id)
    and e.user_id = (p_body->>'owner_id')::uuid and e.cancelled_at is null
    and o.enabled and l.auth_user_id = e.user_id and s.status = 'active' and s.role in ('owner', 'staff')
    and t.inference_requests < 64
    and e.configurations->t.configuration_index->>'provider' like 'compatible-_%'
  for update of r for share of s;
  if found then
    v_trial := private.range_live_trial(v_key.agent_id, v_run);
    if v_trial is not null then
      update private.range_evaluation_trials
      set inference_requests = inference_requests + 1,
        inference_requested_at = coalesce(inference_requested_at, clock_timestamp())
      where run_id = v_run and inference_requests < 64;
      if not found then
        v_trial := null;
      else
        insert into private.range_audit (action, actor_id, resource_id)
        values ('evaluation_inference', v_key.key_id, v_run);
      end if;
    end if;
  end if;
  return jsonb_build_object('trial', v_trial);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_runner_cleanup()
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  return private.range_runner_revoke_pending(clock_timestamp());
end
$function$;

ALTER FUNCTION "private"."range_runner_cleanup"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_revoke_pending (
  p_now timestamp with time zone
)
  RETURNS integer
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_lease private.range_runner_leases;
  v_count integer := 0;
begin
  for v_lease in select l.* from private.range_runner_leases l
    where l.expires_at <= p_now
      or not exists (
        select from private.range_keys k where k.key_id = l.key_id
          and k.revoked_at is null and k.expires_at > p_now
      )
    for update of l
  loop
    update private.range_keys set revoked_at = coalesce(revoked_at, p_now)
    where key_id = v_lease.key_id;
    delete from private.range_runner_leases where lease_id = v_lease.lease_id;
    v_count := v_count + 1;
  end loop;
  return v_count;
end
$function$;

ALTER FUNCTION "private"."range_runner_revoke_pending"(timestamp WITH time zone) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_check3" CHECK (((inference_requests = 0) OR (run_id IS NOT NULL)));

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_inference_requests_check" CHECK (((inference_requests >= 0) AND (inference_requests <= 64)));

REVOKE ALL ON FUNCTION "private"."range_runner_cleanup"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_runner_cleanup"() TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_runner_revoke_pending"(timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ("inference_requests") ON TABLE "private"."range_evaluation_trials" FROM "ainigma_function_owner";

GRANT UPDATE ("inference_requests") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";
