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
  v_duration integer;
  v_policy jsonb;
  v_tasks jsonb;
  v_source text;
  v_ref text;
  v_revision text;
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

  v_duration := (p_inventory->>'duration_seconds')::integer;
  select jsonb_agg(private.range_http_task(value - 'version' - 'alias', value->>'version',
      v_ingress - 'ticket_ttl_seconds') || jsonb_strip_nulls(jsonb_build_object(
        'image_digest', value->>'digest', 'alias', value->>'alias')) order by ordinality)
  into v_tasks from jsonb_array_elements(p_inventory->'tasks') with ordinality;
  v_policy := private.range_inventory_policy((v_ingress->>'ticket_ttl_seconds')::integer, v_tasks);
  -- The historical image columns here describe source. Only the leased
  -- generation artifact contains the output image ID.
  v_source := private.range_source_digest(v_tasks);
  v_ref := 'source://sha256/' || v_source;
  v_revision := coalesce(p_inventory->>'source_revision', v_source);
  if v_revision !~ '^[0-9a-f]{40}([0-9a-f]{24})?$' then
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
  -- An unrelated commit or different enumeration order must not leave the
  -- only compatible worker bound to a different digest than the release.
  select m.digest into v_digest from private.range_manifests m
  where m.track_key = v_track and m.image_ref = v_ref
    and m.duration_seconds = v_duration and m.policy = v_policy
    and jsonb_typeof(m.task) = 'array'
    and (select jsonb_agg(value order by value->>'task_key') from jsonb_array_elements(m.task))
      = (select jsonb_agg(value order by value->>'task_key') from jsonb_array_elements(v_tasks))
  order by m.digest limit 1;
  if not found then
    v_digest := encode(sha256(convert_to(jsonb_build_array(
      v_track, v_revision, v_source, v_ref, v_duration, v_tasks, v_policy)::text, 'UTF8')), 'hex');
    insert into private.range_manifests (digest, track_key, source_revision, image_digest,
      image_ref, duration_seconds, task, policy)
    values (v_digest, v_track, v_revision, v_source, v_ref, v_duration, v_tasks, v_policy);
  end if;
  select b.release_digest into v_registered from private.worker_release_registrations b
  join private.range_manifests m on m.digest = b.release_digest
  where b.worker_host_id = v_host.worker_host_id and b.process_generation = p_process_generation
    and m.track_key = v_track;
  if not found then
    insert into private.worker_release_registrations (worker_host_id, process_generation, release_digest)
    values (v_host.worker_host_id, p_process_generation, v_digest);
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
    join private.worker_release_registrations b using (worker_host_id)
    where h.worker_kind = 'artifact_builder' and h.status = 'active'
      and private.worker_recent(h.last_seen_at)
      and b.process_generation = h.current_process_generation and b.release_digest = p_digest
      and s.task_backend = 'instance' and private.builder_supports_track(s.labels, p_track_key)
  );
end;
