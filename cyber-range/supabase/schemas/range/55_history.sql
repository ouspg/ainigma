-- Compare adjacent publications, including across page boundaries. Never
-- expose an earlier offering after its staff membership has been revoked.
create function private.range_release_history(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_after uuid;
  v_release uuid;
  v_page jsonb;
  v_next uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{}', '{"after":"string","release_id":"string"}')
    or (p_body ? 'after' and p_body ? 'release_id')
    or (p_body->>'after' is not null and not pg_input_is_valid(p_body->>'after', 'uuid'))
    or (p_body ? 'release_id' and pg_input_is_valid(p_body->>'release_id', 'uuid') is not true)
  then raise sqlstate 'PT400' using message = 'invalid_release_filter'; end if;
  v_after := (p_body->>'after')::uuid;
  v_release := (p_body->>'release_id')::uuid;
  with ordered as (
    select r.release_id, r.offering_id, r.digest, c.track_key, c.created_at,
      m.status = 'active' and m.role in ('owner','staff') as visible
    from private.range_releases r
    join private.track_releases c on c.id = r.release_id
    left join private.auth_user_links l on l.auth_user_id = v_operator.user_id
    left join public.offering_memberships m on m.profile_id = l.profile_id and m.offering_id = r.offering_id
    where private.managed_track_allowed(v_operator.track_key, c.track_key)
  ), history as (
    select *, lag(case when visible then release_id end) over (partition by track_key order by created_at, release_id) as previous_id
    from ordered
  ), page as (
    select * from history
    where visible and (v_release is null or release_id = v_release)
      and (v_after is null or (created_at, release_id) <
      (select created_at, release_id from history where release_id = v_after and visible))
    order by created_at desc, release_id desc limit 11
  ), inventories as materialized (
    select h.*, a.source_revision, a.duration_seconds, a.policy, a.task, a.image_digest,
      private.range_versions(a.task, a.image_digest) as versions,
      private.range_versions(b.task, b.image_digest) as previous_versions
    from page h join private.range_manifests a using (digest)
    left join private.range_releases prev on prev.release_id = h.previous_id
    left join private.range_manifests b on b.digest = prev.digest
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'track_key', h.track_key, 'release_id', h.release_id, 'published_at', h.created_at, 'previous_release_id', h.previous_id,
    'source_revision', h.source_revision, 'duration_seconds', h.duration_seconds,
    'ticket_ttl_seconds', coalesce((h.policy->>'ticket_ttl_seconds')::integer, 300),
    'version_digest', case when h.image_digest <> h.task#>>'{0,image_digest}'
      then h.image_digest else encode(private.range_hash(h.versions::text), 'hex') end,
    'tasks', (
      select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key,
        'version', i.contract->>'task_version', 'image_digest', i.image_digest,
        'previous_version', h.previous_versions->>t.task_key,
        'points', i.contract#>'{points,numerator}',
        'rate_limit_enabled', coalesce(p.rate_limit_enabled,
          (i.contract#>>'{ingress_policy,rate_limit_enabled}')::boolean, true),
        'max_concurrent_sessions', coalesce(p.max_concurrent_sessions::integer,
          (i.contract#>>'{ingress_policy,max_concurrent_sessions}')::integer, 8),
        'bucket_capacity', coalesce(p.bucket_capacity::integer,
          (i.contract#>>'{ingress_policy,bucket_capacity}')::integer, 60),
        'refill_tokens', coalesce(p.refill_tokens::integer,
          (i.contract#>>'{ingress_policy,refill_tokens}')::integer, 60),
        'refill_period_seconds', coalesce(p.refill_period_seconds::integer,
          (i.contract#>>'{ingress_policy,refill_period_seconds}')::integer, 60),
        'rolling_hour_limit', coalesce(p.rolling_hour_limit::integer,
          (i.contract#>>'{ingress_policy,rolling_hour_limit}')::integer, 1000)) order by i.item_no)
      from private.range_manifest_items(h.task, h.image_digest) i
      join private.tasks t on t.track_release_id = h.release_id and t.offering_id = h.offering_id
        and t.task_key = i.contract->>'task_key'
      left join private.task_ingress_policies p on p.task_id = t.id
        and p.revision = t.ingress_policy_revision
    ),
    'removed', array(select key from jsonb_object_keys(h.previous_versions) as k(key)
       where not h.versions ? key order by key)
  ) order by h.created_at desc, h.release_id desc), '[]'::jsonb) into v_page
  from inventories h;
  if jsonb_array_length(v_page) > 10 then
    v_next := (v_page->9->>'release_id')::uuid;
    v_page := v_page - 10;
  end if;
  return jsonb_build_object('releases', v_page, 'next_after', v_next);
end
$function$;

-- Only return whitelisted evidence. A submission references the precise
-- cumulative observation committed with it, even after newer samples arrive.
create function private.range_evidence(p_credential text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_run uuid := (p_body->>'run_id')::uuid;
  v_before bigint := (p_body->>'before')::bigint;
  v_page jsonb;
  v_next bigint;
begin
  perform private.range_run_release(private.range_operator(p_credential), p_body - 'before');
  select coalesce(jsonb_agg(jsonb_build_object(
    'snapshot', s.counters || jsonb_build_object('sequence', s.sequence, 'captured_at', s.captured_at),
    'received_at', s.received_at,
    'attempts', coalesce((
      select jsonb_agg(jsonb_build_object('submission_id', q.submission_id,
        'stage_key', t.stage_key, 'submitted_at', t.submitted_at, 'verdict', q.result->>'verdict',
        'points', q.result->'points') order by t.submitted_at, t.submission_id)
      from private.range_requests q join private.task_submissions t using (submission_id)
      where q.run_id = v_run and q.sequence = s.sequence and q.operation = 'submit'
    ), '[]'::jsonb)
  ) order by s.sequence desc), '[]'::jsonb) into v_page
  from (
    select sequence, captured_at, received_at, counters from private.range_snapshots
    where run_id = v_run and (v_before is null or sequence < v_before)
    order by sequence desc limit 51
  ) s;
  if jsonb_array_length(v_page) > 50 then
    v_next := (v_page#>>'{49,snapshot,sequence}')::bigint;
    v_page := v_page - 50;
  end if;
  return jsonb_build_object('observations', v_page, 'next_before', v_next);
end
$function$;
