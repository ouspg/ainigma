-- The API authenticates the runner host and derives a secret for each
-- idempotency key. Only its verifier persists, including after revocation.
create function private.range_runner_trial(p_lease private.range_runner_leases)
returns jsonb language sql stable set search_path = ''
begin atomic
  select private.range_live_trial(t.agent_id, t.run_id)
  from private.range_evaluation_trials t
  join private.range_keys k on k.key_id = t.claim_key_id and k.agent_id = t.agent_id
  join private.range_agents a on a.agent_id = k.agent_id
  where t.agent_id = p_lease.agent_id and t.claim_key_id = p_lease.key_id
    and a.enabled and k.revoked_at is null and k.expires_at > clock_timestamp()
    and p_lease.expires_at > clock_timestamp();
end;

-- Caller locks the lease and its key before locking a run. Releasing a
-- failed runner must not strand its participant or affect another lease.
create function private.range_runner_revoke(p_lease private.range_runner_leases)
returns void language plpgsql set search_path = ''
as $function$
declare
  v_run private.range_runs;
begin
  for v_run in
    select r.* from private.range_evaluation_trials t
    join private.range_runs r using (run_id, agent_id)
    where t.agent_id = p_lease.agent_id and t.claim_key_id = p_lease.key_id
      and r.status = 'running'
    order by r.run_id for update of r nowait
  loop
    perform private.range_finish(v_run, 'runner_lost', p_lease.key_id);
  end loop;
  update private.range_keys set revoked_at = clock_timestamp()
  where key_id = p_lease.key_id and agent_id = p_lease.agent_id and revoked_at is null;
  delete from private.range_runner_leases where lease_id = p_lease.lease_id;
end
$function$;

-- The expiry loop drains bounded batches. Use the same run order as plan
-- cancellation and leave a concurrent heartbeat or release to its owner.
create function private.range_runner_cleanup()
returns integer language plpgsql security definer set search_path = ''
as $function$
declare
  v_lease private.range_runner_leases;
  v_count integer := 0;
begin
  for v_lease in
    select l.* from private.range_runner_leases l
    join private.range_keys k using (key_id, agent_id)
    left join private.range_evaluation_trials t on t.agent_id = l.agent_id and t.claim_id = l.lease_id
    where l.expires_at <= statement_timestamp() or k.revoked_at is not null or k.expires_at <= statement_timestamp()
    order by t.run_id, l.lease_id limit 32 for update of l, k skip locked
  loop
    begin
      perform private.range_runner_revoke(v_lease);
      v_count := v_count + 1;
    exception when lock_not_available then
      -- Expiry can already hold offering locks. Retry busy runs next tick
      -- instead of waiting for a closer that needs the same offering.
      continue;
    end;
  end loop;
  return v_count;
end
$function$;

create function private.range_runner_lease_seconds()
returns integer language sql immutable set search_path = ''
begin atomic
  select 120;
end;

-- Creation and renewal give the key and lease one identical deadline.
create function private.range_runner_expiry()
returns timestamptz language sql volatile set search_path = ''
begin atomic
  select clock_timestamp() + make_interval(secs => private.range_runner_lease_seconds());
end;

-- Start, bind and lease one trial atomically. A retry may recover a live
-- assignment but an old verifier can never consume more work.
create function private.range_runner_lease(p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_secret text := p_body->>'agent_key';
  v_verifier bytea;
  v_expires timestamptz;
  v_key uuid;
  v_lease private.range_runner_leases;
  v_trial private.range_evaluation_trials;
  v_assigned jsonb;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"agent_key":"string"}')
    or v_secret !~ '^ra_[0-9a-f]{64}$' then
    raise sqlstate 'PT400' using message = 'invalid_runner';
  end if;
  v_verifier := private.range_hash(v_secret);
  perform pg_advisory_xact_lock(hashtextextended('runner:' || encode(v_verifier, 'hex'), 0));
  select key_id into v_key from private.range_keys where verifier = v_verifier;
  if found then
    select l.* into v_lease from private.range_runner_leases l
    join private.range_keys k using (key_id, agent_id)
    where l.key_id = v_key for update of l, k;
    if not found then return '{"lease":null}'::jsonb; end if;
    v_assigned := private.range_runner_trial(v_lease);
    if v_assigned is null then return '{"lease":null}'::jsonb; end if;
  else
    v_trial := private.range_start_trial(null);
    if v_trial.run_id is null then return '{"lease":null}'::jsonb; end if;
    v_expires := private.range_runner_expiry();
    insert into private.range_keys (agent_id, verifier, name, created_at, expires_at)
    values (v_trial.agent_id, v_verifier, 'Evaluation runner', clock_timestamp(), v_expires)
    returning key_id into v_key;
    insert into private.range_runner_leases (agent_id, key_id, created_at, expires_at)
    values (v_trial.agent_id, v_key, clock_timestamp(), v_expires)
    returning * into v_lease;
    v_assigned := private.range_assign_trial(v_trial, v_key, v_lease.lease_id);
    insert into private.range_audit (action, resource_id)
    values ('runner_lease', v_lease.lease_id);
  end if;
  return jsonb_build_object('lease', jsonb_build_object(
    'lease_id', v_lease.lease_id, 'agent_id', v_lease.agent_id, 'agent_key', v_secret,
    'expires_at', v_lease.expires_at, 'trial', v_assigned
  ));
end
$function$;

create function private.range_runner_heartbeat(p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_lease private.range_runner_leases;
  v_expires timestamptz;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"lease_id":"string"}')
    or not pg_input_is_valid(p_body->>'lease_id', 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_runner';
  end if;
  select l.* into v_lease from private.range_runner_leases l
  join private.range_keys k using (key_id, agent_id)
  where l.lease_id = (p_body->>'lease_id')::uuid for update of l, k;
  if not found or private.range_runner_trial(v_lease) is null then
    return '{"valid":false,"expires_at":null}'::jsonb;
  end if;
  v_expires := private.range_runner_expiry();
  update private.range_runner_leases set expires_at = v_expires where lease_id = v_lease.lease_id;
  update private.range_keys set expires_at = v_expires where key_id = v_lease.key_id;
  return jsonb_build_object('valid', true, 'expires_at', v_expires);
end
$function$;

create function private.range_runner_release(p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_lease private.range_runner_leases;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"lease_id":"string"}')
    or not pg_input_is_valid(p_body->>'lease_id', 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_runner';
  end if;
  select l.* into v_lease from private.range_runner_leases l
  join private.range_keys k using (key_id, agent_id)
  where l.lease_id = (p_body->>'lease_id')::uuid for update of l, k;
  if found then perform private.range_runner_revoke(v_lease); end if;
  return '{"released":true}'::jsonb;
end
$function$;
