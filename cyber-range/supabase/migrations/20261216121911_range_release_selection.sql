SET local check_function_bodies = off;

CREATE TABLE "private"."track_release_sources" (
  "track_release_id" uuid               NOT NULL,
  "inventory_digest" private.sha256_hex NOT NULL,
  CONSTRAINT "track_release_sources_pkey" PRIMARY KEY (track_release_id, inventory_digest)
);

ALTER TABLE "private"."track_release_sources"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."track_release_sources"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.get_task_work_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    input_schema_version integer,
    generation_id        uuid,
    task_key             text,
    task_version         text,
    backend              text,
    source_ref           text,
    source_digest        text,
    image_ref            text,
    image_digest         text,
    track_key            text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.task_generation_operations%rowtype;
  v_host private.worker_hosts%rowtype;
begin
  perform private.lock_active_participant(operation.offering_id, operation.profile_id)
  from private.task_generation_operations as operation where operation.operation_id = p_operation_id;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  select * into v_operation from private.task_generation_operations as operation
  where operation.operation_id = p_operation_id and operation.status = 'claimed'
    and private.holds_worker_lease(v_host, operation, p_lease_token) and operation.lease_expires_at > clock_timestamp()
    and v_host.status = 'active'
    and ((v_host.worker_kind = 'artifact_builder' and operation.operation_kind = 'build_task_artifact')
      or (v_host.worker_kind = 'instance_worker' and operation.operation_kind = 'provision_instance'));
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
  return query
  select 1, generation.generation_id, task.task_key::text,
    version.task_version::text, generation.backend::text,
    case when v_host.worker_kind = 'artifact_builder' then release.artifact_ref end,
    source.digest,
    case when v_host.worker_kind = 'instance_worker' then image.image_ref end,
    case when v_host.worker_kind = 'instance_worker' then image.image_digest end,
    task.track_key::text
  from private.task_generations as generation
  join private.tasks as task on task.id = generation.task_id
  join private.task_versions as version on version.id = generation.task_version_id
  join private.track_releases as release on release.id = generation.track_release_id
  left join lateral (
    select private.worker_release_source(v_host.worker_host_id, generation.track_release_id) as digest
    where v_host.worker_kind = 'artifact_builder'
  ) as source on true
  left join private.task_instance_images as image on image.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and (v_host.worker_kind <> 'artifact_builder'
      or (source.digest is not null
        and not exists (select 1 from private.managed_participants m
          where m.profile_id = generation.profile_id and m.deadline <= clock_timestamp())))
    and (
      v_host.worker_kind <> 'instance_worker'
      or (image.generation_id is not null
        and private.instance_worker_serves_generation(v_host.worker_host_id, generation.generation_id))
    )
    and private.worker_supports_task_version(v_host.worker_host_id, version.id);
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_begin_run (
  p_agent_id        uuid,
  p_release         private.range_releases,
  p_manifest        private.range_manifests,
  p_body            jsonb,
  p_timeout_seconds integer                 DEFAULT NULL::integer
)
  RETURNS private.range_runs
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_run private.range_runs;
  v_version uuid;
begin
  if (select count(*) from private.range_runs where agent_id = p_agent_id and status = 'running') >= 4
  then raise sqlstate 'PT429' using message = 'active_run_limit'; end if;
  if p_body->>'task_id' is null and (p_body ? 'task_id' or p_manifest.task->1 is not null) then
    raise sqlstate 'PT400' using message = 'task_required';
  end if;
  select t.id, t.task_version_id into v_run.task_id, v_version from private.tasks t
  where t.id = coalesce((p_body->>'task_id')::uuid, p_release.task_id)
    and t.offering_id = p_release.offering_id and t.track_release_id = p_release.release_id
    and t.availability = 'enabled';
  if not found then raise sqlstate 'PT404' using message = 'task_not_found'; end if;
  if not private.range_release_registered(p_release.release_id) then
    raise sqlstate 'PT409' using message = 'builder_registration_required';
  end if;
  if not exists (
    select from private.worker_hosts h
    left join private.managed_worker_hosts scope using (worker_host_id)
    where (h.offering_id = p_release.offering_id or private.managed_track_allowed(scope.track_key, p_manifest.track_key))
      and private.worker_supports_task_version(h.worker_host_id, v_version)
      and private.worker_route_ready(h.worker_host_id)
  ) then
    raise sqlstate 'PT503' using message = 'range_workers_unavailable';
  end if;
  v_run.started_at := clock_timestamp();
  v_run.deadline_at := v_run.started_at
    + make_interval(secs => least(p_manifest.duration_seconds, p_timeout_seconds));
  v_run.profile_id := private.enroll_managed_participant(p_release.offering_id, v_run.deadline_at);
  insert into private.range_runs (release_id, task_id, agent_id, profile_id, started_at, deadline_at)
  values (p_release.release_id, v_run.task_id, p_agent_id, v_run.profile_id, v_run.started_at, v_run.deadline_at)
  returning run_id into v_run.run_id;
  return v_run;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_publish (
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
begin
  if not private.jsonb_matches_object_shape(p_body, '{"manifest_digest":"string"}')
    or not private.valid_sha256_hex(p_body->>'manifest_digest') then
    raise sqlstate 'PT400' using message = 'invalid_manifest';
  end if;
  return private.range_publish_manifest(v_operator, p_body->>'manifest_digest', null);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_publish_manifest (
  p_operator      private.range_operators,
  p_source_digest text,
  p_task_keys     jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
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
    -- Release policy can change without rebuilding the image. Keep the
    -- request budget and ticket lifetime in the approval digest only.
    -- In a mixed release, a task without service retains its legacy version
    -- digest even though a sibling now declares a different port or probe.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract - 'ingress_policy', image_digest,
        case when not contract ? 'service' and not v_manifest.policy ? 'port'
          then private.range_layer_policy((v_manifest.policy->>'ticket_ttl_seconds')::integer)
          else v_manifest.policy end - 'ticket_ttl_seconds')::text), 'hex'))
      order by item_no)
    into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest);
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

ALTER FUNCTION "private"."range_publish_manifest"(private.range_operators, text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_publish_selection (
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

ALTER FUNCTION "private"."range_publish_selection"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_record_manifest (
  p_track    text,
  p_revision text,
  p_duration integer,
  p_tasks    jsonb,
  p_ttl      integer
)
  RETURNS private.range_manifests
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_source text := private.range_source_digest(p_tasks);
  v_ref text := 'source://sha256/' || v_source;
  v_revision text := coalesce(p_revision, v_source);
  v_policy jsonb := private.range_inventory_policy(p_ttl, p_tasks);
  v_manifest private.range_manifests;
begin
  select m.* into v_manifest from private.range_manifests m
  where m.track_key = p_track and m.image_ref = v_ref
    and m.duration_seconds = p_duration and m.policy = v_policy
    and jsonb_typeof(m.task) = 'array'
    and (select jsonb_agg(value order by (value->>'task_key') collate "C") from jsonb_array_elements(m.task))
      = (select jsonb_agg(value order by (value->>'task_key') collate "C") from jsonb_array_elements(p_tasks))
  order by m.digest limit 1;
  if not found then
    insert into private.range_manifests (digest, track_key, source_revision, image_digest,
      image_ref, duration_seconds, task, policy)
    values (encode(sha256(convert_to(jsonb_build_array(
        p_track, v_revision, v_source, v_ref, p_duration, p_tasks, v_policy)::text, 'UTF8')), 'hex'),
      p_track, v_revision, v_source, v_ref, p_duration, p_tasks, v_policy)
    returning * into v_manifest;
  end if;
  return v_manifest;
end
$function$;

ALTER FUNCTION "private"."range_record_manifest"(text, text, integer, jsonb, integer) OWNER TO "ainigma_function_owner";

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
  v_digest := (private.range_record_manifest(v_track, p_inventory->>'source_revision',
    (p_inventory->>'duration_seconds')::integer, v_tasks, (v_ingress->>'ticket_ttl_seconds')::integer)).digest;
  select b.release_digest into v_registered from private.worker_release_registrations b
  join private.range_manifests m on m.digest = b.release_digest
  where b.worker_host_id = v_host.worker_host_id and b.process_generation = p_process_generation
    and m.track_key = v_track;
  if not found then
    insert into private.worker_release_registrations (worker_host_id, process_generation, release_digest)
    values (v_host.worker_host_id, p_process_generation, v_digest);
    perform private.range_link_release_sources(null, v_digest);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('register_inventory', v_host.worker_host_id, p_process_generation);
  elsif v_registered <> v_digest then
    raise sqlstate 'PT409' using message = 'builder_already_registered';
  end if;
  return v_digest;
end
$function$;

ALTER TABLE "private"."track_release_sources"
  ADD CONSTRAINT "track_release_sources_track_release_id_fkey" FOREIGN KEY (track_release_id) REFERENCES private.track_releases(id) ON DELETE RESTRICT;

CREATE TRIGGER track_release_sources_reject_mutation
  BEFORE DELETE OR UPDATE ON private.track_release_sources
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE POLICY "track_release_sources_function_access" ON "private"."track_release_sources"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_publish_manifest"(private.range_operators, text, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_publish_selection"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_publish_selection"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_record_manifest"(text, text, integer, jsonb, integer) FROM PUBLIC;

GRANT INSERT, SELECT ON TABLE "private"."track_release_sources" TO "ainigma_function_owner";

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
                    FROM private.worker_release_registrations b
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

ALTER FUNCTION "private"."range_link_release_sources"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_release_source (
  p_host_id    uuid,
  p_release_id uuid
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE(b.release_digest, r.track_release_digest)
  AS "coalesce"
    FROM (((private.worker_hosts h
      JOIN private.track_releases r ON ((r.id = worker_release_source.p_release_id)))
      LEFT JOIN private.worker_release_registrations b ON (((b.worker_host_id = h.worker_host_id) AND (b.process_generation = h.current_process_generation))))
      LEFT JOIN private.worker_task_support s ON (((s.worker_host_id = h.worker_host_id) AND (s.task_backend = 'instance'::private.task_backend))))
   WHERE ((h.worker_host_id = worker_release_source.p_host_id) AND (h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status = 'active'::private.worker_host_status) AND
         CASE
             WHEN (r.artifact_ref ~~ 'source://%'::text) THEN (private.builder_supports_track((s.labels)::jsonb, (r.track_key)::text) AND (((b.release_digest)::text = (r.track_release_digest)::text) OR (EXISTS ( SELECT
                FROM private.track_release_sources source
               WHERE ((source.track_release_id = r.id) AND ((source.inventory_digest)::text = (b.release_digest)::text))))))
             ELSE ((b.release_digest IS NULL) AND (NOT COALESCE(((s.labels)::jsonb ?| ARRAY['source_track'::text, 'source_catalog'::text]), false)))
         END)
   ORDER BY ((b.release_digest)::text = (r.track_release_digest)::text) DESC, b.release_digest
  LIMIT 1;
END;

CREATE OR REPLACE FUNCTION private.worker_builds_release (
  p_host_id    uuid,
  p_release_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (private.worker_release_source(p_host_id, p_release_id) IS NOT NULL);
END;

CREATE OR REPLACE FUNCTION private.range_release_registered (
  p_release_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT
            FROM (private.worker_hosts h
              JOIN private.track_releases r ON (((r.id = range_release_registered.p_release_id) AND (r.artifact_ref ~~ 'source://%'::text))))
           WHERE ((h.worker_kind = 'artifact_builder'::private.worker_kind) AND private.worker_recent(h.last_seen_at) AND private.worker_builds_release(h.worker_host_id, r.id))))
  AS "exists";
END;

ALTER FUNCTION "private"."range_release_registered"(uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."worker_release_source"(uuid, uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_link_release_sources"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_release_registered"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_release_source"(uuid, uuid) FROM PUBLIC;
