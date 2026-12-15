-- Use stable, scoped cursors. The next cursor is the final visible ID,
-- and the extra row only indicates whether there is another page.
create function private.range_list_agents(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_after text := '';
  v_agents jsonb;
  v_next uuid;
begin
  if p_body->>'after' is not null then
    select name into v_after from private.range_agents
    where track_key = v_operator.track_key and agent_id = (p_body->>'after')::uuid;
    if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  end if;
  select coalesce(jsonb_agg(page order by page.name), '[]'::jsonb) into v_agents
  from (
    select agent_id, name, enabled from private.range_agents
    where track_key = v_operator.track_key and name > v_after
    order by name limit 51
  ) page;
  if jsonb_array_length(v_agents) > 50 then
    v_next := (v_agents->49->>'agent_id')::uuid;
    v_agents := v_agents - 50;
  end if;
  return jsonb_build_object('agents', v_agents, 'next_after', v_next);
end
$function$;

create function private.range_agent_detail(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent private.range_agents;
  v_after uuid := (p_body->>'after')::uuid;
  v_created timestamptz;
  v_next uuid;
  v_keys jsonb;
  v_runs jsonb;
begin
  select * into v_agent from private.range_agents
  where agent_id = (p_body->>'agent_id')::uuid and track_key = v_operator.track_key
  for share;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if v_after is not null then
    select created_at into v_created from private.range_keys
    where key_id = v_after and agent_id = v_agent.agent_id;
    if not found then raise sqlstate 'PT404' using message = 'key_not_found'; end if;
  end if;
  select coalesce(jsonb_agg(page order by page.created_at desc nulls last, page.key_id desc),
    '[]'::jsonb) into v_keys
  from (
    select k.key_id, k.name, k.created_at, k.last_used_at, k.expires_at, k.revoked_at,
      case when k.revoked_at is not null then 'revoked'
           when k.expires_at <= statement_timestamp() then 'expired'
           else 'active' end as status
    from private.range_keys k
    where k.agent_id = v_agent.agent_id and (
      v_after is null or (coalesce(k.created_at, '-infinity'::timestamptz), k.key_id)
        < (coalesce(v_created, '-infinity'::timestamptz), v_after)
    )
    order by k.created_at desc nulls last, k.key_id desc limit 51
  ) page;
  if jsonb_array_length(v_keys) > 50 then
    v_next := (v_keys->49->>'key_id')::uuid;
    v_keys := v_keys - 50;
  end if;

  -- Catalog authority alone is insufficient to disclose run history.
  select coalesce(jsonb_agg(recent order by recent.started_at desc, recent.run_id desc), '[]'::jsonb)
  into v_runs
  from (
    select u.run_id, u.release_id, u.started_at, private.range_run_status(u) as status
    from private.range_runs u
    join private.range_releases r using (release_id)
    join public.offering_memberships m using (offering_id)
    join private.auth_user_links l on l.profile_id = m.profile_id
    where u.agent_id = v_agent.agent_id and l.auth_user_id = v_operator.user_id
      and m.status = 'active' and m.role in ('owner', 'staff')
    order by u.started_at desc, u.run_id desc limit 20
  ) recent;
  return jsonb_build_object('agent', jsonb_build_object('agent_id', v_agent.agent_id,
    'name', v_agent.name, 'enabled', v_agent.enabled), 'keys', v_keys, 'next_after', v_next, 'runs', v_runs);
end
$function$;
