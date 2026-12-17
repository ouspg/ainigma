SET local check_function_bodies = off;

CREATE TABLE "private"."range_runner_leases" (
  "lease_id"   uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "agent_id"   uuid                     NOT NULL,
  "key_id"     uuid                     NOT NULL,
  "created_at" timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "expires_at" timestamp with time zone NOT NULL,
  CONSTRAINT "range_runner_leases_agent_id_key" UNIQUE (agent_id),
  CONSTRAINT "range_runner_leases_check" CHECK ((expires_at > created_at)),
  CONSTRAINT "range_runner_leases_key_id_key" UNIQUE (key_id),
  CONSTRAINT "range_runner_leases_pkey" PRIMARY KEY (lease_id)
);

ALTER TABLE "private"."range_runner_leases"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_runner_leases"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.range_runner_heartbeat (
  p_body jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz := clock_timestamp();
  v_lease private.range_runner_leases;
  v_key private.range_keys;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"lease_id":"string"}')
    or not pg_input_is_valid(p_body->>'lease_id', 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_runner';
  end if;
  perform private.range_runner_revoke_pending(v_now);
  select * into v_lease from private.range_runner_leases
  where lease_id = (p_body->>'lease_id')::uuid for update;
  if not found then return jsonb_build_object('valid', false, 'expires_at', null::timestamptz); end if;
  select * into v_key from private.range_keys where key_id = v_lease.key_id for update;
  if not found or v_key.revoked_at is not null or v_key.expires_at <= v_now then
    delete from private.range_runner_leases where lease_id = v_lease.lease_id;
    return jsonb_build_object('valid', false, 'expires_at', null::timestamptz);
  end if;
  update private.range_runner_leases
  set expires_at = v_now + interval '120 seconds'
  where lease_id = v_lease.lease_id returning * into v_lease;
  update private.range_keys
  set expires_at = v_now + interval '120 seconds'
  where key_id = v_lease.key_id;
  return jsonb_build_object('valid', true, 'expires_at', v_lease.expires_at);
end
$function$;

ALTER FUNCTION "private"."range_runner_heartbeat"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_lease (
  p_body jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz := clock_timestamp();
  v_agent uuid;
  v_key uuid;
  v_lease private.range_runner_leases;
  v_secret text := 'ra_' || encode(extensions.gen_random_bytes(32), 'hex');
begin
  if p_body is distinct from '{}'::jsonb then
    raise sqlstate 'PT400' using message = 'invalid_runner';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('range-runner', 0));
  perform private.range_runner_revoke_pending(v_now);

  select a.agent_id into v_agent
  from private.range_agents a
  where a.enabled
    and exists (
      select from private.range_evaluation_trials t
      join private.range_evaluations e using (evaluation_id, agent_id)
      join private.range_operators o using (user_id, entitlement_version)
      join private.range_releases r using (release_id)
      join private.range_manifests m on m.digest = r.digest
      join public.offering_memberships s using (offering_id)
      join private.auth_user_links l using (profile_id)
      where t.agent_id = a.agent_id and t.run_id is null and e.cancelled_at is null
        and o.enabled and o.track_key = a.track_key
        and private.managed_track_allowed(o.track_key, m.track_key)
        and l.auth_user_id = e.user_id and s.status = 'active'
        and s.role in ('owner', 'staff')
    )
    and not exists (
      select from private.range_runs r
      where r.agent_id = a.agent_id and r.status = 'running'
    )
    and not exists (
      select from private.range_runner_leases l where l.agent_id = a.agent_id
    )
  order by (
    select min(t.trial_id) from private.range_evaluation_trials t
    join private.range_evaluations e using (evaluation_id, agent_id)
    where t.agent_id = a.agent_id and t.run_id is null and e.cancelled_at is null
  ), a.agent_id
  limit 1
  for no key update of a skip locked;
  if not found then return jsonb_build_object('lease', null); end if;

  insert into private.range_keys (agent_id, verifier, name, created_at, expires_at)
  values (v_agent, private.range_hash(v_secret), 'Evaluation runner', v_now,
    v_now + interval '120 seconds')
  returning key_id into v_key;
  insert into private.range_runner_leases (agent_id, key_id, created_at, expires_at)
  values (v_agent, v_key, v_now, v_now + interval '120 seconds')
  returning * into v_lease;
  insert into private.range_audit (action, resource_id)
  values ('runner_lease', v_lease.lease_id);
  return jsonb_build_object('lease', jsonb_build_object(
    'lease_id', v_lease.lease_id,
    'agent_id', v_agent,
    'agent_key', v_secret,
    'expires_at', v_lease.expires_at
  ));
end
$function$;

ALTER FUNCTION "private"."range_runner_lease"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_release (
  p_body jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz := clock_timestamp();
  v_lease private.range_runner_leases;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"lease_id":"string"}')
    or not pg_input_is_valid(p_body->>'lease_id', 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_runner';
  end if;
  select * into v_lease from private.range_runner_leases
  where lease_id = (p_body->>'lease_id')::uuid for update;
  if found then
    update private.range_keys set revoked_at = coalesce(revoked_at, v_now)
    where key_id = v_lease.key_id;
    delete from private.range_runner_leases where lease_id = v_lease.lease_id;
  end if;
  return jsonb_build_object('released', true);
end
$function$;

ALTER FUNCTION "private"."range_runner_release"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_revoke_pending (
  p_now timestamp with time zone
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_lease private.range_runner_leases;
begin
  for v_lease in select * from private.range_runner_leases
    where expires_at <= p_now for update
  loop
    update private.range_keys set revoked_at = coalesce(revoked_at, p_now)
    where key_id = v_lease.key_id;
    delete from private.range_runner_leases where lease_id = v_lease.lease_id;
  end loop;
end
$function$;

ALTER FUNCTION "private"."range_runner_revoke_pending"(timestamp WITH time zone) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."range_runner_leases"
  ADD CONSTRAINT "range_runner_leases_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_runner_leases"
  ADD CONSTRAINT "range_runner_leases_key_id_fkey" FOREIGN KEY (key_id) REFERENCES private.range_keys(key_id);

CREATE POLICY "range_runner_leases_function_access" ON "private"."range_runner_leases"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_runner_heartbeat"(jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_runner_heartbeat"(jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_runner_lease"(jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_runner_lease"(jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_runner_release"(jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_runner_release"(jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_runner_revoke_pending"(timestamp WITH time zone) FROM PUBLIC;

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."range_runner_leases" TO "ainigma_function_owner";
