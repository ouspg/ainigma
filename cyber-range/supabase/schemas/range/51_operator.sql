create function private.register_range_operator(p_user_id uuid, p_track_key text)
returns uuid language plpgsql security definer set search_path = ''
as $function$
begin
  insert into private.range_operators (user_id, track_key)
  values (p_user_id, p_track_key) on conflict (user_id) do nothing;
  if found then
    insert into private.range_audit (action, resource_id)
    values ('provision_operator', p_user_id);
  elsif not exists (
    select 1 from private.range_operators o
    where o.user_id = p_user_id and o.track_key = p_track_key and o.enabled
  ) then
    raise unique_violation using message = 'operator_entitlement_conflict';
  end if;
  return p_user_id;
end
$function$;

create function private.range_hash(p_secret text)
returns bytea language sql immutable strict set search_path = ''
begin atomic
  select sha256(convert_to(p_secret, 'UTF8'));
end;

create index range_manifest_versions_idx on private.range_manifests
  (track_key, private.range_hash(private.range_versions(task, image_digest)::text));

create function private.range_login(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_user_id uuid := (p_body->>'user_id')::uuid;
begin
  if p_credential !~ '^rs_[0-9a-f]{64}$' then
    raise sqlstate 'PT400' using message = 'invalid_session';
  end if;
  delete from private.range_sessions where verifier = private.range_hash(p_body->>'previous_token');
  insert into private.range_sessions (verifier, user_id, session_id, factor_id, password_version, entitlement_version)
  select private.range_hash(p_credential), s.user_id, s.session_id, s.factor_id, s.password_version, o.entitlement_version
  from private.range_verified_sessions s
  join private.range_operators o using (user_id)
  where s.user_id = v_user_id and o.enabled
    and s.session_id = (p_body->>'session_id')::uuid and s.factor_id = (p_body->>'factor_id')::uuid;
  if not found then raise sqlstate 'PT403' using message = 'operator_required'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('login', v_user_id, v_user_id);
  return private.range_session(p_credential, '{}'::jsonb);
end
$function$;

create function private.range_operator(p_credential text)
returns private.range_operators language plpgsql set search_path = ''
as $function$
declare
  v_operator private.range_operators;
begin
  update private.range_sessions s set last_seen = clock_timestamp()
  from private.range_verified_sessions live, private.range_operators o
  where s.verifier = private.range_hash(p_credential)
    and s.last_seen > clock_timestamp() - interval '30 minutes'
    and s.created_at > clock_timestamp() - interval '8 hours'
    and (live.session_id, live.user_id, live.factor_id, live.password_version) =
        (s.session_id, s.user_id, s.factor_id, s.password_version)
    and o.user_id = s.user_id and o.enabled and o.entitlement_version = s.entitlement_version
  returning o.* into v_operator;
  if not found then raise sqlstate 'PT401' using message = 'session_required'; end if;
  return v_operator;
end
$function$;

create function private.range_session(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_expires timestamptz;
begin
  if p_body <> '{}'::jsonb then raise sqlstate 'PT400' using message = 'invalid_session'; end if;
  select least(created_at + interval '8 hours', last_seen + interval '30 minutes')
  into strict v_expires from private.range_sessions where verifier = private.range_hash(p_credential);
  return jsonb_build_object('user_id', v_operator.user_id, 'expires_at', v_expires);
end
$function$;

create function private.range_require_staff(p_user_id uuid, p_offering_id uuid)
returns void language plpgsql set search_path = ''
as $function$
begin
  perform 1 from public.offering_memberships m
  join private.auth_user_links l using (profile_id)
  where l.auth_user_id = p_user_id and m.offering_id = p_offering_id
    and m.status = 'active' and m.role in ('owner', 'staff')
  for share of m;
  if not found then raise sqlstate 'PT403' using message = 'staff_required'; end if;
end
$function$;

-- Bind every operator read or mutation of a run to its authorized release.
create function private.range_run_release(p_operator private.range_operators, p_body jsonb)
returns uuid language plpgsql set search_path = ''
as $function$
declare
  v_release uuid;
  v_offering uuid;
begin
  if jsonb_typeof(p_body->'run_id') is distinct from 'string'
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or p_body <> jsonb_build_object('run_id', p_body->'run_id') then
    raise sqlstate 'PT400' using message = 'invalid_run';
  end if;
  select r.release_id, r.offering_id into v_release, v_offering from private.range_runs u
  join private.range_releases r using (release_id)
  join private.range_manifests m using (digest)
  where u.run_id = (p_body->>'run_id')::uuid and private.managed_track_allowed(p_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_release;
end
$function$;

create function private.range_logout(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_user_id uuid;
begin
  if p_body <> '{}'::jsonb then raise sqlstate 'PT400' using message = 'invalid_logout'; end if;
  delete from private.range_sessions where verifier = private.range_hash(p_credential)
  returning user_id into v_user_id;
  if found then
    insert into private.range_audit (action, actor_id, resource_id) values ('logout', v_user_id, v_user_id);
  end if;
  return jsonb_build_object('logged_out', true);
end
$function$;

create function private.range_challenges(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_result jsonb;
begin
  if p_body is distinct from '{}'::jsonb and (
    p_body is null or not private.jsonb_matches_object_shape(p_body, '{"after":"string"}')
    or not private.valid_sha256_hex(p_body->>'after')
  ) then
    raise sqlstate 'PT400' using message = 'invalid_catalog_request';
  end if;
  with available as (
    select m.* from private.range_manifests m
    where m.digest > coalesce(p_body->>'after', '')
      and private.managed_track_allowed(v_operator.track_key, m.track_key)
      and private.range_manifest_registered(m.digest, m.track_key)
    order by m.digest limit 65
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'track_key', m.track_key,
    'manifest_digest', m.digest, 'source_revision', m.source_revision, 'duration_seconds', m.duration_seconds,
    'tasks', (select jsonb_agg(jsonb_build_object('key', value->>'task_key',
        'version', value->>'task_version', 'points', value#>'{points,numerator}', 'alias', value->>'alias')
        order by ordinality)
      from jsonb_array_elements(m.task) with ordinality)) order by m.digest), '[]'::jsonb)
  into v_result from available m;
  if jsonb_array_length(v_result) > 64 then
    return jsonb_build_object('manifests', v_result - 64, 'next_after', v_result->63->>'manifest_digest');
  end if;
  return jsonb_build_object('manifests', v_result);
end
$function$;

create function private.range_publish(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_manifest private.range_manifests;
  v_existing private.range_manifests;
  v_versions bytea;
  v_release private.range_releases;
  v_route text;
  v_key text;
  v_tasks jsonb;
begin
  select * into v_manifest from private.range_manifests
  where digest = p_body->>'manifest_digest' and private.managed_track_allowed(v_operator.track_key, track_key);
  if not found then raise sqlstate 'PT404' using message = 'manifest_not_found'; end if;
  -- Serialize publications, including approvals made at two different Git
  -- revisions. A replay always returns the original offering and task IDs.
  perform private.lock_offering_key(v_manifest.track_key, 'range-publication');
  v_versions := private.range_hash(private.range_versions(v_manifest.task, v_manifest.image_digest)::text);
  select m.* into v_existing from private.range_manifests m
  join private.range_releases r using (digest)
  where m.track_key = v_manifest.track_key
    and private.range_hash(private.range_versions(m.task, m.image_digest)::text) = v_versions
  order by m.digest = v_manifest.digest desc, m.digest limit 1;
  if found then
    if v_existing.duration_seconds <> v_manifest.duration_seconds or v_existing.policy <> v_manifest.policy
      or (jsonb_typeof(v_manifest.task) = 'array' and jsonb_typeof(v_existing.task) = 'array'
        and not (v_existing.task @> v_manifest.task and v_manifest.task @> v_existing.task))
      or exists (
        select contract, image_digest from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
        except
        select contract, image_digest from private.range_manifest_items(v_existing.task, v_existing.image_digest)
      )
    then raise sqlstate 'PT409' using message = 'release_settings_or_content_conflict'; end if;
    v_manifest := v_existing;
  end if;
  v_key := 'r' || v_manifest.digest;
  select * into v_release from private.range_releases where digest = v_manifest.digest;
  if not found then
    if not private.range_manifest_registered(v_manifest.digest, v_manifest.track_key) then
      raise sqlstate 'PT409' using message = 'builder_registration_required';
    end if;
    perform private.register_track(v_manifest.track_key);
    v_release.release_id := private.register_track_release(v_manifest.track_key,
      v_manifest.source_revision, v_manifest.digest, v_manifest.image_ref);
    v_release.offering_id := private.provision_live_offering(v_key, v_manifest.track_key,
      'Range ' || left(v_manifest.digest, 12), v_operator.user_id);
    perform private.pin_managed_offering(v_release.offering_id);
    select route_key into strict v_route from public.offerings where id = v_release.offering_id;
    -- Release policy can change without rebuilding the image. Keep the
    -- request budget and ticket lifetime in the approval digest only.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract - 'ingress_policy', image_digest,
        v_manifest.policy - 'ticket_ttl_seconds')::text), 'hex'))
      order by item_no)
    into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest);
    perform private.publish_task_release(v_route, v_release.release_id, v_tasks, null);
    select id into strict v_release.task_id from private.tasks
    where offering_id = v_release.offering_id and task_key = v_tasks->0->>'task_key';
    insert into private.range_releases (release_id, digest, offering_id, task_id)
    values (v_release.release_id, v_manifest.digest, v_release.offering_id, v_release.task_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('publish', v_operator.user_id, v_release.release_id);
  end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  select route_key into strict v_route from public.offerings where id = v_release.offering_id;
  select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key) order by item_no)
  into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
  join private.tasks t on t.task_key = m.contract->>'task_key'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id;
  return jsonb_build_object('release_id', v_release.release_id, 'offering_id', v_release.offering_id,
    'route_key', v_route, 'task_id', v_release.task_id, 'tasks', v_tasks);
end
$function$;

create function private.range_agent(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent_id uuid;
begin
  insert into private.range_agents (name, track_key) values (p_body->>'name', v_operator.track_key)
  on conflict do nothing returning agent_id into v_agent_id;
  if not found then raise sqlstate 'PT409' using message = 'name_taken'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('agent', v_operator.user_id, v_agent_id);
  return jsonb_build_object('agent_id', v_agent_id);
end
$function$;

-- An actor may manage agents on their own track. Only the key verifier
-- crosses the persistence boundary. No audit or retry record holds a secret.
create function private.range_new_key(
  p_operator private.range_operators, p_agent_id uuid, p_body jsonb, p_default_name text
)
returns jsonb language plpgsql set search_path = ''
as $function$
declare
  v_name text := coalesce(p_body->>'name', p_default_name);
  v_days integer := coalesce((p_body->>'expires_in_days')::integer, 30);
  v_secret text := 'ra_' || encode(extensions.gen_random_bytes(32), 'hex');
  v_key_id uuid;
  v_created timestamptz := clock_timestamp();
begin
  if char_length(v_name) not between 1 and 64 or v_name <> btrim(v_name)
    or v_name ~ '[[:cntrl:]]' or v_days not between 1 and 365 then
    raise sqlstate 'PT400' using message = 'invalid_key_settings';
  end if;
  insert into private.range_keys (agent_id, verifier, name, created_at, expires_at)
  values (p_agent_id, private.range_hash(v_secret), v_name, v_created, v_created + make_interval(days => v_days))
  returning key_id into v_key_id;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('issue_key', p_operator.user_id, v_key_id);
  return jsonb_build_object('key_id', v_key_id, 'key', v_secret);
end
$function$;

create function private.range_issue_key(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent private.range_agents;
begin
  select * into v_agent from private.range_agents
  where agent_id = (p_body->>'agent_id')::uuid and track_key = v_operator.track_key
  for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if not v_agent.enabled then raise sqlstate 'PT409' using message = 'agent_disabled'; end if;
  return private.range_new_key(v_operator, v_agent.agent_id, p_body, 'Agent key');
end
$function$;

-- Normal expiry is already a ticket deadline. Revocation, rotation, agent
-- disablement and any earlier key cutoff must also fence issued tickets.
create function private.range_revoke_ingress_tickets()
returns trigger language plpgsql set search_path = ''
as $function$
begin
  delete from private.managed_ingress_grants where issuer_id = new.key_id;
  return new;
end
$function$;

create trigger range_keys_revoke_ingress_tickets
after update of revoked_at, expires_at on private.range_keys
for each row when (new.revoked_at is not null or new.expires_at < old.expires_at)
execute function private.range_revoke_ingress_tickets();

-- Revocation is retryable. Rotation must retire one *active* key and
-- issue exactly one replacement, even when two operator sessions race.
create function private.range_retire_key(
  p_operator private.range_operators, p_key_id uuid, p_rotate boolean
)
returns private.range_keys language plpgsql set search_path = ''
as $function$
declare
  v_enabled boolean;
  v_key private.range_keys;
begin
  select a.enabled into v_enabled from private.range_agents a
  join private.range_keys k using (agent_id)
  where k.key_id = p_key_id and a.track_key = p_operator.track_key
  for no key update of a;
  if not found then raise sqlstate 'PT404' using message = 'key_not_found'; end if;

  update private.range_keys set revoked_at = clock_timestamp()
  where key_id = p_key_id and revoked_at is null
    and (not p_rotate or (v_enabled and expires_at > clock_timestamp()))
  returning * into v_key;
  if not found then
    if p_rotate then raise sqlstate 'PT409' using message = 'key_inactive'; end if;
    return null;
  end if;
  insert into private.range_audit (action, actor_id, resource_id)
  values (case when p_rotate then 'rotate_key' else 'revoke_key' end, p_operator.user_id, p_key_id);
  return v_key;
end
$function$;

create function private.range_rotate_key(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_previous private.range_keys := private.range_retire_key(v_operator, (p_body->>'key_id')::uuid, true);
begin
  return private.range_new_key(v_operator, v_previous.agent_id, p_body, v_previous.name);
end
$function$;

create function private.range_revoke_key(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
begin
  perform private.range_retire_key(private.range_operator(p_credential), (p_body->>'key_id')::uuid, false);
  return jsonb_build_object('revoked', true);
end
$function$;

create function private.range_disable_agent(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent uuid := (p_body->>'agent_id')::uuid;
  v_enabled boolean;
begin
  select enabled into v_enabled from private.range_agents
  where agent_id = v_agent and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if v_enabled then
    update private.range_agents set enabled = false where agent_id = v_agent;
    update private.range_keys set revoked_at = clock_timestamp()
    where agent_id = v_agent and revoked_at is null;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('disable_agent', v_operator.user_id, v_agent);
  end if;
  return jsonb_build_object('disabled', true);
end
$function$;
