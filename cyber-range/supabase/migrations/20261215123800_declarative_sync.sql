SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_release_history (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_after uuid := (p_body->>'after')::uuid;
  v_page jsonb;
  v_next uuid;
begin
  with ordered as (
    select r.release_id, r.offering_id, r.digest, c.created_at,
      m.status = 'active' and m.role in ('owner','staff') as visible
    from private.range_releases r
    join private.track_releases c on c.id = r.release_id
    left join private.auth_user_links l on l.auth_user_id = v_operator.user_id
    left join public.offering_memberships m on m.profile_id = l.profile_id and m.offering_id = r.offering_id
    where c.track_key = v_operator.track_key
  ), history as (
    select *, lag(case when visible then release_id end) over (order by created_at, release_id) as previous_id
    from ordered
  ), page as (
    select * from history
    where visible and (v_after is null or (created_at, release_id) <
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
    'release_id', h.release_id, 'published_at', h.created_at, 'previous_release_id', h.previous_id,
    'source_revision', h.source_revision, 'duration_seconds', h.duration_seconds,
    'ticket_ttl_seconds', coalesce((h.policy->>'ticket_ttl_seconds')::integer, 300),
    'version_digest', encode(private.range_hash(h.versions::text), 'hex'),
    'tasks', (
      select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key,
        'version', i.contract->>'task_version', 'image_digest', i.image_digest,
        'previous_version', h.previous_versions->>t.task_key,
        'points', i.contract#>'{points,numerator}',
        'max_concurrent_sessions', i.contract#>'{ingress_policy,max_concurrent_sessions}',
        'bucket_capacity', i.contract#>'{ingress_policy,bucket_capacity}') order by i.item_no)
      from private.range_manifest_items(h.task, h.image_digest) i
      join private.tasks t on t.track_release_id = h.release_id and t.offering_id = h.offering_id
        and t.task_key = i.contract->>'task_key'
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

CREATE INDEX range_requests_evidence_idx ON private.range_requests USING btree (run_id, SEQUENCE)
  WHERE (operation = 'submit'::text);
