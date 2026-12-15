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
    'version_digest', case when h.image_digest <> h.task#>>'{0,image_digest}'
      then h.image_digest else encode(private.range_hash(h.versions::text), 'hex') end,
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

CREATE OR REPLACE FUNCTION private.range_valid_manifest (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE jsonb_typeof(p_task)
             WHEN 'object'::text THEN private.range_valid_http_task(p_task)
             WHEN 'array'::text THEN
             CASE
                 WHEN ((jsonb_array_length(p_task) >= 1) AND (jsonb_array_length(p_task) <= 64)) THEN
                   ( SELECT ((count(*) = count(DISTINCT (range_manifest_items.contract ->> 'task_key'::text))) AND
                   bool_and(COALESCE((private.range_valid_http_task(range_manifest_items.contract) AND (jsonb_typeof(((range_valid_manifest.p_task ->
                   ((range_manifest_items.item_no)::integer - 1)) -> 'image_digest'::text)) = 'string'::text) AND (range_manifest_items.image_digest ~ '^[0-9a-f]{64}$'::text)),
                   false)) AND
                   ((range_valid_manifest.p_image_digest = (range_valid_manifest.p_task #>> '{0,image_digest}'::text[])) OR (range_valid_manifest.p_image_digest =
                   encode(sha256(convert_to(string_agg(((((range_manifest_items.contract ->> 'task_key'::text) || ':'::text) || range_manifest_items.image_digest) || '
'::text), ''::text ORDER BY ((range_manifest_items.contract ->> 'task_key'::text) COLLATE "C")), 'UTF8'::name)), 'hex'::text))))
                    FROM private.range_manifest_items(range_valid_manifest.p_task, range_valid_manifest.p_image_digest) range_manifest_items(item_no, contract, image_digest))
                 ELSE false
             END
             ELSE false
         END
  AS "case";
END;
