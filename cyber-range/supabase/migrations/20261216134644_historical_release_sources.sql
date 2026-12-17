SET local check_function_bodies = off;

CREATE TABLE "private"."range_historical_registrations" (
  "worker_host_id" uuid               NOT NULL,
  "release_digest" private.sha256_hex NOT NULL,
  CONSTRAINT "range_historical_registrations_pkey" PRIMARY KEY (worker_host_id, release_digest)
);

ALTER TABLE "private"."range_historical_registrations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_historical_registrations"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.range_builder_history (
  p_process_generation uuid,
  p_after              uuid
)
  RETURNS TABLE (
    release_id      uuid,
    track_key       text,
    source_revision text,
    manifest_digest text,
    task_digests    jsonb
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'worker_process_generation_required';
  end if;
  v_host := private.require_worker_host('artifact_builder', p_process_generation);
  return query
    select src.* from private.range_builder_git_sources src
    where (p_after is null or src.release_id > p_after)
      and not private.worker_builds_release(v_host.worker_host_id, src.release_id)
    order by src.release_id limit 8;
end
$function$;

ALTER FUNCTION "private"."range_builder_history"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_range_historical_release (
  p_process_generation uuid,
  p_release_id         uuid,
  p_revision           text,
  p_task_digests       jsonb
)
  RETURNS text
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
  v_source private.range_builder_git_sources;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'worker_process_generation_required';
  end if;
  v_host := private.lock_worker_host('artifact_builder', p_process_generation);
  select src.* into v_source from private.range_builder_git_sources src
  where src.release_id = p_release_id;
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  if p_revision is distinct from v_source.source_revision
    or p_task_digests is distinct from v_source.task_digests then
    raise sqlstate 'PT409' using message = 'release_source_mismatch';
  end if;
  insert into private.worker_release_registrations (worker_host_id, process_generation, release_digest)
  values (v_host.worker_host_id, p_process_generation, v_source.manifest_digest)
  on conflict do nothing;
  if found then
    insert into private.range_historical_registrations (worker_host_id, release_digest)
    values (v_host.worker_host_id, v_source.manifest_digest);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('register_historical_release', v_host.worker_host_id, p_release_id);
  end if;
  return v_source.manifest_digest;
end
$function$;

ALTER FUNCTION "private"."register_range_historical_release"(uuid, uuid, text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_range_inventory (
  p_process_generation uuid,
  p_inventory          jsonb
)
  RETURNS text
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
  v_track text;
  v_labels jsonb;
  v_catalog text;
  v_ingress jsonb;
  v_tasks jsonb;
  v_digest text;
  v_registered text;
  v_registered_revision text;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  select h.* into v_host from private.worker_hosts h
  where h.worker_host_id = private.current_worker_host_id() for update;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  if not private.jsonb_matches_object_shape(p_inventory,
      '{"track_key":"string","version":"string","duration_seconds":"number","ingress":"object","tasks":"array"}',
      '{"source_revision":"string"}')
    or octet_length(p_inventory::text) > 262144 then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  v_track := p_inventory->>'track_key';
  select s.labels into v_labels from private.worker_task_support s
  where s.worker_host_id = v_host.worker_host_id and s.task_backend = 'instance' for share;
  v_catalog := v_labels->>'source_catalog';
  if v_track !~ '^[a-z][a-z0-9-]{2,63}$' then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  if v_catalog is null and not coalesce(private.builder_supports_track(v_labels, v_track), false)
    or v_catalog is not null and (v_labels ? 'source_track' or v_catalog = v_track) then
    raise sqlstate 'PT403' using message = 'range_track_not_authorized';
  end if;

  v_ingress := p_inventory->'ingress';
  if not private.valid_task_semver(p_inventory->>'version')
    or not private.jsonb_is_nonnegative_integer(p_inventory->'duration_seconds')
    or p_inventory->'duration_seconds' not between '10'::jsonb and '3600'::jsonb
    or not private.jsonb_matches_object_shape(v_ingress,
      '{"ticket_ttl_seconds":"number","max_concurrent_sessions":"number","bucket_capacity":"number"}')
    or not private.jsonb_is_nonnegative_integer(v_ingress->'ticket_ttl_seconds')
    or v_ingress->'ticket_ttl_seconds' not between '1'::jsonb and '3600'::jsonb
    or jsonb_array_length(p_inventory->'tasks') not between 1 and 64
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      where not private.jsonb_matches_object_shape(t,
        '{"key":"string","version":"string","points":"number","stages":"array","digest":"string"}',
        '{"alias":"string","service":"object"}')
        or t->>'key' !~ '^[a-z][a-z0-9_-]{2,127}$'
        or t->>'alias' !~ '^[a-z0-9_-]{1,128}$'
        or not private.valid_task_semver(t->>'version')
        or not private.valid_sha256_hex(t->>'digest')
    )
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      cross join lateral (values (t->>'key'), (t->>'alias')) as names(name)
      where name is not null group by name having count(*) > 1
    )
  then raise sqlstate 'PT400' using message = 'invalid_range_inventory'; end if;

  select jsonb_agg(private.range_http_task(value - 'version' - 'alias', value->>'version',
      v_ingress - 'ticket_ttl_seconds') || jsonb_strip_nulls(jsonb_build_object(
        'image_digest', value->>'digest', 'alias', value->>'alias')) order by ordinality)
  into v_tasks from jsonb_array_elements(p_inventory->'tasks') with ordinality;
  if p_inventory->>'source_revision' !~ '^[0-9a-f]{40}([0-9a-f]{24})?$' then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;

  perform private.lock_offering_key(v_track, 'range-publication');
  -- Only maintenance can delegate a catalog. Its builder can introduce new
  -- tracks but cannot adopt a previously independent track or another catalog.
  if v_catalog is not null and not private.builder_supports_track(v_labels, v_track) then
    if not exists (select from private.managed_worker_hosts where track_key = v_catalog)
      or exists (select from private.tracks where track_key = v_track)
      or exists (select from private.range_manifests where track_key = v_track)
      or exists (select from private.range_operators where track_key = v_track)
      or exists (select from private.range_agents where track_key = v_track)
      or exists (select from private.worker_task_support s where s.task_backend = 'instance'
        and v_track in (s.labels->>'source_track', s.labels->>'source_catalog'))
      or exists (select from private.managed_track_members where track_key = v_track)
    then raise sqlstate 'PT403' using message = 'range_track_not_authorized'; end if;
    insert into private.managed_track_members (scope_key, track_key) values (v_catalog, v_track);
  end if;
  select b.release_digest, m.source_revision into v_registered, v_registered_revision
  from private.range_current_inventories b
  join private.range_manifests m on m.digest = b.release_digest
  where b.worker_host_id = v_host.worker_host_id and b.process_generation = p_process_generation
    and m.track_key = v_track;
  -- The process already holds its original source. Source-only retries keep
  -- that registration, while a new process attests to the commit it loaded.
  v_digest := (private.range_record_manifest(v_track,
    coalesce(v_registered_revision, p_inventory->>'source_revision'),
    (p_inventory->>'duration_seconds')::integer, v_tasks, (v_ingress->>'ticket_ttl_seconds')::integer)).digest;
  if v_registered is null then
    -- An exact historical snapshot may also become the first current
    -- inventory. Only this full inventory validation can promote it.
    delete from private.range_historical_registrations
    where worker_host_id = v_host.worker_host_id and release_digest = v_digest;
    if not found then
      insert into private.worker_release_registrations (worker_host_id, process_generation, release_digest)
      values (v_host.worker_host_id, p_process_generation, v_digest);
    end if;
    perform private.range_link_release_sources(null, v_digest);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('register_inventory', v_host.worker_host_id, p_process_generation);
  elsif v_registered <> v_digest then
    raise sqlstate 'PT409' using message = 'builder_already_registered';
  end if;
  return v_digest;
end
$function$;

CREATE VIEW "private"."range_builder_git_sources" WITH (security_invoker=true) AS  SELECT r.release_id,
    (m.track_key)::text AS track_key,
    m.source_revision,
    (m.digest)::text AS manifest_digest,
    ( SELECT jsonb_object_agg((item.contract ->> 'task_key'::text), item.image_digest) AS jsonb_object_agg
           FROM private.range_manifest_items(m.task, (m.image_digest)::text) item(item_no, contract, image_digest)) AS task_digests
   FROM (((private.range_releases r
     JOIN private.range_manifests m USING (digest))
     JOIN private.track_releases t ON (((t.id = r.release_id) AND ((t.track_key)::text = (m.track_key)::text) AND ((t.track_release_digest)::text = (m.digest)::text) AND (t.artifact_ref = m.image_ref) AND (t.source_commit_sha = m.source_revision))))
     JOIN private.worker_task_support s ON (((s.worker_host_id = private.current_worker_host_id()) AND (s.task_backend = 'instance'::private.task_backend) AND private.builder_supports_track((s.labels)::jsonb, (m.track_key)::text))))
  WHERE ((m.image_ref ~~ 'source://%'::text) AND (NOT (EXISTS ( SELECT
           FROM private.range_manifests parent
          WHERE (((parent.track_key)::text = (m.track_key)::text) AND (parent.source_revision = m.source_revision) AND (parent.source_revision = (parent.image_digest)::text))))));

CREATE POLICY "range_historical_registrations_function_access" ON "private"."range_historical_registrations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_builder_history"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_builder_history"(uuid, uuid) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_range_historical_release"(uuid, uuid, text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_range_historical_release"(uuid, uuid, text, jsonb) TO "ainigma_artifact_builder";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_historical_registrations" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."range_builder_git_sources" TO "ainigma_function_owner";

CREATE VIEW "private"."range_current_inventories" WITH (security_invoker=true) AS  SELECT worker_host_id,
    process_generation,
    release_digest
   FROM private.worker_release_registrations b
  WHERE (NOT (EXISTS ( SELECT
           FROM private.range_historical_registrations h
          WHERE ((h.worker_host_id = b.worker_host_id) AND ((h.release_digest)::text = (b.release_digest)::text)))));

GRANT SELECT ON TABLE "private"."range_current_inventories" TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_link_release_sources (
  p_release_id       uuid,
  p_inventory_digest text
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 INSERT INTO private.track_release_sources (track_release_id, inventory_digest)  SELECT r.id,
             inventory.digest
            FROM ((private.track_releases r
              JOIN private.range_manifests selected
                ON ((((selected.digest)::text = (r.track_release_digest)::text) AND ((selected.track_key)::text = (r.track_key)::text) AND (selected.image_ref = r.artifact_ref))))
              JOIN private.range_manifests inventory ON ((((inventory.track_key)::text = (selected.track_key)::text) AND ((inventory.digest)::text <> (selected.digest)::text))))
           WHERE (((r.id = range_link_release_sources.p_release_id) OR ((inventory.digest)::text = range_link_release_sources.p_inventory_digest)) AND (EXISTS ( SELECT
                    FROM private.range_current_inventories b
                   WHERE ((b.release_digest)::text = (inventory.digest)::text))) AND (selected.image_ref ~~ 'source://%'::text) AND (inventory.image_ref ~~ 'source://%'::text) AND
                     (selected.duration_seconds = inventory.duration_seconds) AND
                     (selected.policy = private.range_inventory_policy(((inventory.policy ->> 'ticket_ttl_seconds'::text))::integer, selected.task)) AND
                 CASE
                     WHEN ((jsonb_typeof(selected.task) = 'array'::text) AND (jsonb_typeof(inventory.task) = 'array'::text)) THEN (NOT (EXISTS ( SELECT jsonb_array_elements.value
                        FROM jsonb_array_elements(selected.task) jsonb_array_elements(VALUE)
                     EXCEPT
                      SELECT jsonb_array_elements.value
                        FROM jsonb_array_elements(inventory.task) jsonb_array_elements(VALUE))))
                     ELSE false
                 END) ON CONFLICT DO NOTHING;
END;

CREATE OR REPLACE FUNCTION private.range_manifest_registered (
  p_digest    text,
  p_track_key text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.worker_hosts h
              JOIN private.worker_task_support s USING (worker_host_id))
              JOIN private.range_current_inventories b USING (worker_host_id))
           WHERE
             ((h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status = 'active'::private.worker_host_status) AND private.worker_recent(h.last_seen_at) AND
             (b.process_generation = h.current_process_generation) AND ((b.release_digest)::text = range_manifest_registered.p_digest) AND
             (s.task_backend = 'instance'::private.task_backend) AND private.builder_supports_track((s.labels)::jsonb, range_manifest_registered.p_track_key))))
  AS "exists";
END;

ALTER TABLE "private"."range_historical_registrations"
  ADD CONSTRAINT "range_historical_registration_worker_host_id_release_diges_fkey" FOREIGN KEY (worker_host_id, release_digest)
    REFERENCES private.worker_release_registrations(worker_host_id, release_digest) ON DELETE CASCADE;

ALTER TABLE "private"."range_historical_registrations"
  ADD CONSTRAINT "range_historical_registrations_release_digest_fkey" FOREIGN KEY (release_digest) REFERENCES private.range_releases(digest);

CREATE INDEX range_filesystem_revisions_idx ON private.range_manifests USING btree (track_key, source_revision)
  WHERE (source_revision = (image_digest)::text);
