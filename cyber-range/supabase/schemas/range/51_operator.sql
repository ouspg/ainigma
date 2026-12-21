create function private.register_range_operator(p_user_id uuid, p_track_key text)
returns uuid language plpgsql security definer set search_path = ''
as $function$
begin
  perform pg_advisory_xact_lock(hashtextextended('operator:' || p_user_id, 0));
  if exists (select from private.range_audit where action = 'provision_operator' and resource_id = p_user_id)
    and not exists (select from private.range_operators where user_id = p_user_id)
  then raise unique_violation using message = 'operator_entitlement_conflict'; end if;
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

create function private.register_range_operator(p_user_id uuid, p_track_key text, p_display_name text)
returns uuid language plpgsql security definer set search_path = ''
as $function$
declare
  v_profile uuid;
begin
  if p_display_name is null or p_display_name ~ '[[:cntrl:]]' or btrim(p_display_name) = ''
    or char_length(p_display_name) > 100 then
    raise invalid_parameter_value using message = 'invalid_operator_name';
  end if;
  perform private.register_range_operator(p_user_id, p_track_key);
  v_profile := private.ensure_auth_user_profile(p_user_id);
  update public.profiles set display_name = btrim(p_display_name) where id = v_profile and display_name is distinct from btrim(p_display_name);
  return p_user_id;
end
$function$;

create function private.range_operator_name(p_user_id uuid)
returns text language sql stable strict set search_path = ''
begin atomic
  select p.display_name
  from private.auth_user_links l join public.profiles p on p.id = l.profile_id
  where l.auth_user_id = p_user_id;
end;

-- Creation and its audit row are atomic. A missing or ambiguous historical
-- actor cannot confer access, even if a different operator later used the agent.
create function private.range_agent_owner(p_agent_id uuid)
returns uuid language sql stable strict set search_path = ''
begin atomic
  select case when count(*) = 1 then min(actor_id::text)::uuid end
  from private.range_audit where resource_id = p_agent_id and action = 'agent';
end;

-- Only keys with a single recorded issuer are personal keys. Runner
-- credentials are scoped separately by their short-lived lease.
create function private.range_key_owner(p_key_id uuid)
returns uuid language sql stable strict set search_path = ''
begin atomic
  select case when count(*) = 1 then min(actor_id::text)::uuid end
  from private.range_audit where resource_id = p_key_id and action = 'issue_key';
end;

create function private.range_hash(p_secret text)
returns bytea language sql immutable strict set search_path = ''
begin atomic
  select sha256(convert_to(p_secret, 'UTF8'));
end;

create index range_manifest_versions_idx on private.range_manifests
  (track_key, private.range_hash(private.range_versions(task, image_digest)::text));

-- Only the restricted Rust API supplies the verified session_id claim.
-- Read the native session and entitlement in the operation's own transaction.
create function private.range_live_session(p_credential text)
returns private.range_verified_sessions language plpgsql set search_path = ''
as $function$
declare
  v_session private.range_verified_sessions;
begin
  if not pg_input_is_valid(p_credential, 'uuid') then
    raise sqlstate 'PT401' using message = 'session_required';
  end if;
  select s.* into v_session from private.range_verified_sessions s
  where s.session_id = p_credential::uuid and s.session_id::text = p_credential
    and s.expires_at > clock_timestamp();
  if not found then raise sqlstate 'PT401' using message = 'session_required'; end if;
  return v_session;
end
$function$;

create function private.range_operator(p_credential text)
returns private.range_operators language sql set search_path = ''
begin atomic
  select (private.range_live_session(p_credential)).actor;
end;

create function private.range_session(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_session private.range_verified_sessions := private.range_live_session(p_credential);
begin
  if p_body is distinct from '{}'::jsonb then raise sqlstate 'PT400' using message = 'invalid_session'; end if;
  return jsonb_build_object('user_id', (v_session.actor).user_id, 'expires_at', v_session.expires_at);
end
$function$;

create function private.range_login(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_session jsonb;
  v_user_id uuid;
begin
  v_session := private.range_session(p_credential, p_body);
  v_user_id := (v_session->>'user_id')::uuid;
  insert into private.range_audit (action, actor_id, resource_id) values ('login', v_user_id, v_user_id);
  return v_session;
exception when sqlstate 'PT401' then
  raise sqlstate 'PT403' using message = 'operator_required';
end
$function$;

-- Range entitlements cover every release in an authorized track. A separate
-- teaching membership is unnecessary. Explicit membership revocation still wins.
create function private.range_offering_access(p_user_id uuid, p_offering_id uuid)
returns boolean language sql stable set search_path = ''
begin atomic
  select exists (
    select from private.range_operators o
    join private.range_releases r on r.offering_id = p_offering_id
    join private.range_manifests m using (digest)
    join private.auth_user_links l on l.auth_user_id = o.user_id
    left join public.offering_memberships s on s.profile_id = l.profile_id and s.offering_id = r.offering_id
    where o.user_id = p_user_id and o.enabled and private.managed_track_allowed(o.track_key,m.track_key)
      and (s.profile_id is null or (s.status = 'active' and s.role in ('owner','staff')))
  );
end;

create function private.range_require_staff(p_user_id uuid, p_offering_id uuid)
returns void language plpgsql set search_path = ''
as $function$
begin
  perform 1 from public.offering_memberships m join private.auth_user_links l using (profile_id)
  where l.auth_user_id = p_user_id and m.offering_id = p_offering_id for share of m;
  if not private.range_offering_access(p_user_id, p_offering_id) then
    raise sqlstate 'PT403' using message = 'staff_required';
  end if;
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
  where u.run_id = (p_body->>'run_id')::uuid and u.deleted_at is null and private.managed_track_allowed(p_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_release;
end
$function$;

-- Auth has already revoked this session. The API passes the verified user ID
-- captured before revocation, solely for the range audit record.
create function private.range_logout(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_user_id uuid;
begin
  if p_body is distinct from '{}'::jsonb or not pg_input_is_valid(p_credential, 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_logout';
  end if;
  select user_id into v_user_id from private.range_operators where user_id = p_credential::uuid;
  if not found then raise sqlstate 'PT403' using message = 'operator_required'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('logout', v_user_id, v_user_id);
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
        || private.range_task_limits(value)
        order by ordinality)
      from jsonb_array_elements(m.task) with ordinality)) order by m.digest), '[]'::jsonb)
  into v_result from available m;
  if jsonb_array_length(v_result) > 64 then
    return jsonb_build_object('manifests', v_result - 64, 'next_after', v_result->63->>'manifest_digest');
  end if;
  return jsonb_build_object('manifests', v_result);
end
$function$;

-- Only the two authenticated publication entry points may supply an operator.
-- A null key list denotes the original whole-inventory publication operation.
create function private.range_publish_manifest(
  p_operator private.range_operators, p_source_digest text, p_task_keys jsonb
)
returns jsonb language plpgsql set search_path = ''
as $function$
declare
  v_manifest private.range_manifests;
  v_existing private.range_manifests;
  v_versions bytea;
  v_release private.range_releases;
  v_route text;
  v_key text;
  v_tasks jsonb;
begin
  select * into v_manifest from private.range_manifests
  where digest = p_source_digest and private.managed_track_allowed(p_operator.track_key, track_key);
  if not found then raise sqlstate 'PT404' using message = 'manifest_not_found'; end if;
  -- Serialize publications, including approvals made at two different Git
  -- revisions. A replay always returns the original offering and task IDs.
  perform private.lock_offering_key(v_manifest.track_key, 'range-publication');
  if p_task_keys is not null then
    -- Inventory keys are unique. Matching every requested entry exactly once
    -- rejects duplicates, non-string keys, aliases and foreign tasks together.
    select jsonb_agg(value order by (value->>'task_key') collate "C") into v_tasks
    from jsonb_array_elements(case when jsonb_typeof(v_manifest.task) = 'array'
      then v_manifest.task else jsonb_build_array(v_manifest.task) end)
    where p_task_keys ? (value->>'task_key');
    if jsonb_array_length(v_tasks) is distinct from jsonb_array_length(p_task_keys) then
      raise sqlstate 'PT400' using message = 'invalid_task_selection';
    end if;
    -- Full selections retain the original digest, task order and legacy policy.
    if jsonb_typeof(v_manifest.task) = 'array' then
      if jsonb_array_length(v_tasks) < jsonb_array_length(v_manifest.task) then
        v_manifest := private.range_record_manifest(v_manifest.track_key, v_manifest.source_revision,
          v_manifest.duration_seconds, v_tasks, (v_manifest.policy->>'ticket_ttl_seconds')::integer);
      end if;
    end if;
  end if;
  v_versions := private.range_hash(private.range_versions(v_manifest.task, v_manifest.image_digest)::text);
  select m.* into v_existing from private.range_manifests m
  join private.range_releases r using (digest)
  where m.track_key = v_manifest.track_key
    and private.range_hash(private.range_versions(m.task, m.image_digest)::text) = v_versions
  -- The same versions may have several approvals with different runner
  -- limits. Prefer an exact replay, including across source revisions.
  order by m.digest = v_manifest.digest desc,
    (m.task @> v_manifest.task and v_manifest.task @> m.task) desc, m.digest limit 1;
  if found then
    if v_existing.duration_seconds <> v_manifest.duration_seconds or v_existing.policy <> v_manifest.policy
      or (case when jsonb_typeof(v_manifest.task) = 'array' and jsonb_typeof(v_existing.task) = 'array'
        then exists (
          select value - 'runner_limits' from jsonb_array_elements(v_manifest.task)
          except
          select value - 'runner_limits' from jsonb_array_elements(v_existing.task)
        )
        else exists (
          select contract - 'runner_limits', image_digest from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
          except
          select contract - 'runner_limits', image_digest from private.range_manifest_items(v_existing.task, v_existing.image_digest)
        ) end)
    then raise sqlstate 'PT409' using message = 'release_settings_or_content_conflict'; end if;
    if not exists (
        select contract from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
        except
        select contract from private.range_manifest_items(v_existing.task, v_existing.image_digest)
    ) then v_manifest := v_existing; end if;
  end if;
  v_key := 'r' || v_manifest.digest;
  select * into v_release from private.range_releases where digest = v_manifest.digest;
  if not found then
    if not private.range_manifest_registered(p_source_digest, v_manifest.track_key) then
      raise sqlstate 'PT409' using message = 'builder_registration_required';
    end if;
    perform private.register_track(v_manifest.track_key);
    v_release.release_id := private.register_track_release(v_manifest.track_key,
      v_manifest.source_revision, v_manifest.digest, v_manifest.image_ref);
    perform private.range_link_release_sources(v_release.release_id, null);
    if not private.range_release_registered(v_release.release_id) then
      raise sqlstate 'PT409' using message = 'builder_registration_required';
    end if;
    v_release.offering_id := private.provision_live_offering(v_key, v_manifest.track_key,
      'Range ' || left(v_manifest.digest, 12), p_operator.user_id);
    perform private.pin_managed_offering(v_release.offering_id);
    select route_key into strict v_route from public.offerings where id = v_release.offering_id;
    -- Runner limits belong to this approval. Only sandbox settings travel
    -- into the core task contract and its content digest.
    -- In a mixed release, a task without service retains its legacy version
    -- digest even though a sibling now declares a different port or probe.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract - 'ingress_policy', image_digest,
        case when not contract ? 'service' and not v_manifest.policy ? 'port'
          then private.range_layer_policy((v_manifest.policy->>'ticket_ttl_seconds')::integer)
          else v_manifest.policy end - 'ticket_ttl_seconds')::text), 'hex'))
      order by item_no)
    into v_tasks from (
      select item_no, contract - 'runner_limits' as contract, image_digest
      from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
    ) as core_tasks;
    perform private.publish_task_release(v_route, v_release.release_id, v_tasks, null);
    select id into strict v_release.task_id from private.tasks
    where offering_id = v_release.offering_id and task_key = v_tasks->0->>'task_key';
    insert into private.range_releases (release_id, digest, offering_id, task_id)
    values (v_release.release_id, v_manifest.digest, v_release.offering_id, v_release.task_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('publish', p_operator.user_id, v_release.release_id);
  end if;
  perform private.range_require_staff(p_operator.user_id, v_release.offering_id);
  select route_key into strict v_route from public.offerings where id = v_release.offering_id;
  select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key) order by item_no)
  into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
  join private.tasks t on t.task_key = m.contract->>'task_key'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id;
  return jsonb_build_object('release_id', v_release.release_id, 'offering_id', v_release.offering_id,
    'route_key', v_route, 'task_id', v_release.task_id, 'tasks', v_tasks);
end
$function$;

create function private.range_publish(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
begin
  if not private.jsonb_matches_object_shape(p_body, '{"manifest_digest":"string"}')
    or not private.valid_sha256_hex(p_body->>'manifest_digest') then
    raise sqlstate 'PT400' using message = 'invalid_manifest';
  end if;
  return private.range_publish_manifest(v_operator, p_body->>'manifest_digest', null);
end
$function$;

create function private.range_publish_selection(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
begin
  if not private.jsonb_matches_object_shape(p_body, '{"manifest_digest":"string","task_keys":"array"}')
    or not private.valid_sha256_hex(p_body->>'manifest_digest') then
    raise sqlstate 'PT400' using message = 'invalid_task_selection';
  end if;
  if jsonb_array_length(p_body->'task_keys') not between 1 and 64 then
    raise sqlstate 'PT400' using message = 'invalid_task_selection';
  end if;
  return private.range_publish_manifest(v_operator, p_body->>'manifest_digest', p_body->'task_keys');
end
$function$;

create function private.range_agent(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent_id uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"name":"string"}', '{"runner":"object"}')
    or char_length(p_body->>'name') not between 1 and 64 or p_body->>'name' <> btrim(p_body->>'name')
    or p_body->>'name' ~ '[[:cntrl:]]'
  then raise sqlstate 'PT400' using message = 'invalid_agent'; end if;
  perform pg_advisory_xact_lock(hashtextextended('agent:' || v_operator.user_id || ':' || (p_body->>'name'), 0));
  if exists (select from private.range_agents where track_key = v_operator.track_key
      and name = p_body->>'name' and private.range_agent_owner(agent_id) = v_operator.user_id)
  then raise sqlstate 'PT409' using message = 'name_taken'; end if;
  insert into private.range_agents (name, track_key) values (p_body->>'name', v_operator.track_key)
  returning agent_id into v_agent_id;
  insert into private.range_audit (action, actor_id, resource_id) values ('agent', v_operator.user_id, v_agent_id);
  if p_body ? 'runner' then
    perform private.range_save_agent_runner(p_credential,
      jsonb_build_object('agent_id', v_agent_id, 'runner', p_body->'runner'));
  end if;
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
    and private.range_agent_owner(agent_id) = v_operator.user_id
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
    and private.range_agent_owner(a.agent_id) = p_operator.user_id
    and private.range_key_owner(p_key_id) = p_operator.user_id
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
  where agent_id = v_agent and track_key = v_operator.track_key
    and private.range_agent_owner(agent_id) = v_operator.user_id for no key update;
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
