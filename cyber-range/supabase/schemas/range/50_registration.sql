-- Core leases use all registered digests. Only a current inventory can appear
-- in the catalog or supply new publications. Replacing the process deletes the
-- registration and its marker in the same transaction.
create table private.range_historical_registrations (
  worker_host_id uuid not null,
  release_digest private.sha256_hex not null references private.range_releases (digest),
  primary key (worker_host_id, release_digest),
  foreign key (worker_host_id, release_digest)
    references private.worker_release_registrations (worker_host_id, release_digest) on delete cascade
);

create view private.range_current_inventories with (security_invoker = true) as
select b.worker_host_id, b.process_generation, b.release_digest
from private.worker_release_registrations b
where not exists (
  select from private.range_historical_registrations h
  where h.worker_host_id = b.worker_host_id and h.release_digest = b.release_digest
);

-- Both inventory registration and publication hold the track publication lock.
-- Reuse an identical manifest within its source revision, regardless of task
-- order. Published release identity is deduplicated separately by task versions.
create function private.range_record_manifest(
  p_track text, p_revision text, p_duration integer, p_tasks jsonb, p_ttl integer
)
returns private.range_manifests language plpgsql set search_path = ''
as $function$
declare
  v_source text := private.range_source_digest(p_tasks);
  v_ref text := 'source://sha256/' || v_source;
  v_revision text := coalesce(p_revision, v_source);
  v_policy jsonb := private.range_inventory_policy(p_ttl, p_tasks);
  v_manifest private.range_manifests;
begin
  select m.* into v_manifest from private.range_manifests m
  where m.track_key = p_track and m.image_ref = v_ref
    and m.source_revision = v_revision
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

-- Publication and inventory registration hold the same per-track lock. Check
-- only pairs involving the new release or the newly registered inventory.
-- Compare complete items, including ordered stages and optional fields. JSON
-- containment alone would accept a partial contract or reordered stages.
create function private.range_link_release_sources(p_release_id uuid, p_inventory_digest text)
returns void language sql set search_path = ''
begin atomic
  insert into private.track_release_sources (track_release_id, inventory_digest)
  select r.id, inventory.digest
  from private.track_releases r
  join private.range_manifests selected on selected.digest = r.track_release_digest
    and selected.track_key = r.track_key and selected.image_ref = r.artifact_ref
  join private.range_manifests inventory on inventory.track_key = selected.track_key
    and inventory.digest <> selected.digest
  where (r.id = p_release_id or inventory.digest = p_inventory_digest)
    and exists (select from private.range_current_inventories b where b.release_digest = inventory.digest)
    and selected.image_ref like 'source://%' and inventory.image_ref like 'source://%'
    and selected.duration_seconds = inventory.duration_seconds
    -- Removing the only task with an explicit service restores the shared
    -- port and readiness policy for the selected tasks.
    and selected.policy = private.range_inventory_policy(
      (inventory.policy->>'ticket_ttl_seconds')::integer, selected.task)
    and case when jsonb_typeof(selected.task) = 'array' and jsonb_typeof(inventory.task) = 'array' then
      not exists (
        select value from jsonb_array_elements(selected.task)
        except
        select value from jsonb_array_elements(inventory.task)
      )
    else false end
  on conflict do nothing;
end;

-- A host's scope comes from maintenance, never from the advertised document.
-- The process fence and the binding to this exact inventory commit together.
create function private.register_range_inventory(p_process_generation uuid, p_inventory jsonb)
returns text language plpgsql security definer set search_path = ''
as $function$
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
      '{"ticket_ttl_seconds":"number"}',
      '{"max_concurrent_sessions":"number","bucket_capacity":"number","rate_limit_enabled":"boolean","refill_tokens":"number","refill_period_seconds":"number","rolling_hour_limit":"number","cooldown_initial_seconds":"number","cooldown_second_seconds":"number","cooldown_max_seconds":"number","strike_decay_seconds":"number"}')
    or not private.jsonb_is_nonnegative_integer(v_ingress->'ticket_ttl_seconds')
    or v_ingress->'ticket_ttl_seconds' not between '1'::jsonb and '3600'::jsonb
    or not private.range_valid_ingress_policy(v_ingress - 'ticket_ttl_seconds')
    or jsonb_array_length(p_inventory->'tasks') not between 1 and 64
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      where not private.jsonb_matches_object_shape(t,
        '{"key":"string","version":"string","points":"number","stages":"array","digest":"string"}',
        '{"alias":"string","service":"object","sandbox_limits":"object","runner_limits":"object"}')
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
  -- The image fingerprint excludes runner policy. A Git revision still pins
  -- that policy for each task, including its absence, across builder restarts.
  if p_inventory->>'source_revision' is not null and exists (
    select from private.range_manifests m
    cross join lateral private.range_manifest_items(m.task, m.image_digest) prior
    join jsonb_array_elements(v_tasks) incoming
      on incoming->>'task_key' = prior.contract->>'task_key'
    where m.track_key = v_track and m.source_revision = p_inventory->>'source_revision'
      and prior.contract->'runner_limits' is distinct from incoming->'runner_limits'
  ) then raise sqlstate 'PT409' using message = 'release_source_mismatch'; end if;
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

create function private.range_manifest_registered(p_digest text, p_track_key text)
returns boolean language sql stable set search_path = ''
begin atomic
  select exists (
    select 1 from private.worker_hosts h
    join private.worker_task_support s using (worker_host_id)
    join private.range_current_inventories b using (worker_host_id)
    where h.worker_kind = 'artifact_builder' and h.status = 'active'
      and private.worker_recent(h.last_seen_at)
      and b.process_generation = h.current_process_generation and b.release_digest = p_digest
      and s.task_backend = 'instance' and private.builder_supports_track(s.labels, p_track_key)
  );
end;

-- Only immutable, published sources in this worker's maintenance-assigned
-- scope are eligible. A filesystem snapshot uses its own aggregate digest as
-- the revision. A subset inherits the parent inventory's revision, so checking
-- just the subset's digest would mistake it for a SHA-256 Git commit.
create index range_filesystem_revisions_idx on private.range_manifests (track_key, source_revision)
  where source_revision = image_digest;

create view private.range_builder_git_sources with (security_invoker = true) as
select r.release_id, m.track_key::text as track_key, m.source_revision, m.digest::text as manifest_digest,
  (select jsonb_object_agg(item.contract->>'task_key', item.image_digest)
   from private.range_manifest_items(m.task, m.image_digest) item) as task_digests
from private.range_releases r
join private.range_manifests m using (digest)
join private.track_releases t on t.id = r.release_id and t.track_key = m.track_key
  and t.track_release_digest = m.digest and t.artifact_ref = m.image_ref
  and t.source_commit_sha = m.source_revision
join private.worker_task_support s on s.worker_host_id = private.current_worker_host_id()
  and s.task_backend = 'instance' and private.builder_supports_track(s.labels, m.track_key)
where m.image_ref like 'source://%' and not exists (
  select from private.range_manifests parent
  where parent.track_key = m.track_key and parent.source_revision = m.source_revision
    and parent.source_revision = parent.image_digest
);

create function private.range_builder_history(p_process_generation uuid, p_after uuid)
returns table (release_id uuid, track_key text, source_revision text, manifest_digest text, task_digests jsonb)
language plpgsql stable security definer set search_path = ''
as $function$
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

-- Check the complete selected task map again under the host and support locks.
-- The builder computes each digest over the versioned task and its Git inputs.
-- The release itself owns the contract and policy. No caller-supplied manifest
-- is ever published or substituted here.
create function private.register_range_historical_release(
  p_process_generation uuid, p_release_id uuid, p_revision text, p_task_digests jsonb
)
returns text language plpgsql security definer set search_path = ''
as $function$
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

-- Catalog discovery lists registered inventories only. A published selection
-- can also use a verified superset with a current, healthy builder.
create function private.range_release_registered(p_release_id uuid)
returns boolean language sql stable set search_path = ''
begin atomic
  select exists (
    select from private.worker_hosts h
    join private.track_releases r on r.id = p_release_id and r.artifact_ref like 'source://%'
    where h.worker_kind = 'artifact_builder' and private.worker_recent(h.last_seen_at)
      and private.worker_builds_release(h.worker_host_id, r.id)
  );
end;
