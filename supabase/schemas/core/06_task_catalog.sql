-- Immutable task contracts and operator-managed worker compatibility.
-- Offering presentation remains in Git; these relations are the trusted scoring
-- and execution contract used by later participant and worker RPCs.

create function private.valid_task_capabilities(
  p_capabilities private.task_capability[]
)
returns boolean
language sql
immutable
strict
set search_path = ''
begin atomic
  select
    cardinality(p_capabilities) <= 32
    and pg_catalog.array_position(p_capabilities, null) is null
    and (
      select count(*)
      from pg_catalog.unnest(p_capabilities) as capability(value)
    ) = (
      select count(distinct capability.value)
      from pg_catalog.unnest(p_capabilities) as capability(value)
    );
end;

create function private.valid_task_labels(p_labels jsonb)
returns boolean
language sql
immutable
strict
set search_path = ''
begin atomic
  select
    pg_catalog.jsonb_typeof(p_labels) = 'object'
    and (
      select count(*)
      from pg_catalog.jsonb_object_keys(p_labels) as label(key)
    ) <= 64
    and not exists (
      select 1
      from pg_catalog.jsonb_each(p_labels) as label(key, value)
      where label.key !~ '^[a-z][a-z0-9_.:-]{0,63}$'
        or pg_catalog.jsonb_typeof(label.value) <> 'string'
        or (label.value #>> '{}') = ''
        or (label.value #>> '{}') <> pg_catalog.btrim(label.value #>> '{}')
        or pg_catalog.char_length(label.value #>> '{}') > 128
    );
end;

-- Capability and label sets are the matching contract between a task
-- version and the workers that may run it.
create domain private.task_capability_set as private.task_capability[]
check (private.valid_task_capabilities(value));

create domain private.task_label_map as jsonb
check (private.valid_task_labels(value));

create table private.task_definitions (
  id uuid primary key default gen_random_uuid(),
  track_key private.track_key not null,
  task_key private.task_key not null,
  created_at timestamptz not null default clock_timestamp(),
  constraint task_definitions_track_fkey foreign key (
    track_key
  ) references private.tracks (track_key) on delete restrict,
  constraint task_definitions_key_unique unique (track_key, task_key),
  constraint task_definitions_id_tuple_unique unique (id, track_key, task_key)
);

create table private.task_versions (
  id uuid primary key default gen_random_uuid(),
  task_definition_id uuid not null,
  track_key private.track_key not null,
  task_key private.task_key not null,
  task_version private.task_semver not null,
  backend private.task_backend not null,
  points_numerator private.exact_fraction_numerator not null,
  points_denominator private.exact_fraction_denominator not null,
  required_capabilities private.task_capability_set not null default '{}',
  required_labels private.task_label_map not null default '{}'::jsonb,
  content_digest private.sha256_hex,
  created_at timestamptz not null default clock_timestamp(),
  constraint task_versions_definition_fkey foreign key (
    task_definition_id,
    track_key,
    task_key
  ) references private.task_definitions (id, track_key, task_key) on delete restrict,
  constraint task_versions_points_check check (
    private.valid_reduced_fraction(points_numerator, points_denominator)
  ),
  constraint task_versions_definition_version_unique unique (
    task_definition_id,
    task_version
  ),
  constraint task_versions_id_tuple_unique unique (
    id,
    task_definition_id,
    task_key
  ),
  constraint task_versions_definition_unique unique (id, task_definition_id)
);

create table private.task_version_stages (
  id uuid primary key default gen_random_uuid(),
  task_version_id uuid not null,
  task_definition_id uuid not null,
  task_key private.task_key not null,
  stage_key private.task_stage_key not null,
  stage_type private.task_stage_type not null,
  weight private.task_weight not null default 0,
  is_required boolean not null default true,
  scoring_mode private.task_scoring_mode not null default 'automatic',
  normalizer private.task_normalizer,
  verifier_kind private.task_verifier_kind,
  max_answer_bytes private.task_answer_byte_limit,
  created_at timestamptz not null default clock_timestamp(),
  allow_generated_answer_reuse boolean not null default false,
  constraint task_version_stages_version_fkey foreign key (
    task_version_id,
    task_definition_id,
    task_key
  ) references private.task_versions (id, task_definition_id, task_key) on delete restrict,
  constraint task_version_stages_contract_check check (
    private.valid_task_stage_contract(
      stage_type, weight, normalizer, verifier_kind, max_answer_bytes, scoring_mode
    )
  ),
  constraint task_version_stages_reuse_check check (
    not allow_generated_answer_reuse or (
      stage_type = 'generated_answer'
      and scoring_mode = 'automatic'
      and verifier_kind = 'generated'
    )
  ),
  constraint task_version_stages_key_unique unique (
    task_version_id,
    stage_key
  ),
  constraint task_version_stages_version_key_unique unique (id, task_version_id, stage_key)
);

create table private.track_release_tasks (
  track_release_id uuid not null,
  track_key private.track_key not null,
  task_definition_id uuid not null,
  task_version_id uuid not null,
  task_key private.task_key not null,
  created_at timestamptz not null default clock_timestamp(),
  service jsonb,
  sandbox_limits jsonb,
  primary key (track_release_id, task_definition_id),
  constraint track_release_tasks_release_fkey foreign key (
    track_release_id,
    track_key
  ) references private.track_releases (id, track_key) on delete restrict,
  constraint track_release_tasks_definition_fkey foreign key (
    task_definition_id,
    track_key,
    task_key
  ) references private.task_definitions (id, track_key, task_key) on delete restrict,
  constraint track_release_tasks_version_fkey foreign key (
    task_version_id,
    task_definition_id,
    task_key
  ) references private.task_versions (id, task_definition_id, task_key) on delete restrict,
  constraint track_release_tasks_key_unique unique (
    track_release_id,
    task_key
  ),
  constraint track_release_tasks_tuple_unique unique (
    track_release_id,
    track_key,
    task_definition_id,
    task_version_id,
    task_key
  ),
  constraint track_release_tasks_version_unique unique (track_release_id, task_definition_id, task_version_id)
);

create index track_release_tasks_definition_idx
  on private.track_release_tasks (task_definition_id, track_release_id);

-- Contract rows are publication evidence. Corrections require a new key or
-- version so old generations can keep resolving their immutable context.
create trigger task_definitions_reject_mutation
before update or delete on private.task_definitions
for each row execute function private.reject_mutation();

create trigger task_versions_reject_mutation
before update or delete on private.task_versions
for each row execute function private.reject_mutation();

create trigger task_version_stages_reject_mutation
before update or delete on private.task_version_stages
for each row execute function private.reject_mutation();

create trigger track_release_tasks_reject_mutation
before update or delete on private.track_release_tasks
for each row execute function private.reject_mutation();

create function private.register_task_definition(
  p_track_key text,
  p_task_key text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_definition_id uuid;
  v_key private.task_key;
begin
  v_key := p_task_key::private.task_key;

  insert into private.task_definitions (
    track_key,
    task_key
  )
  values (
    p_track_key,
    v_key
  )
  on conflict (track_key, task_key) do nothing
  returning id into v_definition_id;

  if v_definition_id is null then
    select definition.id
    into strict v_definition_id
    from private.task_definitions as definition
    where definition.track_key = p_track_key
      and definition.task_key = v_key;
  end if;

  return v_definition_id;
end
$function$;

create function private.register_task_version(
  p_task_definition_id uuid,
  p_task_version text,
  p_backend private.task_backend,
  p_points_numerator integer,
  p_points_denominator integer default 1,
  p_required_capabilities private.task_capability[] default '{}',
  p_required_labels jsonb default '{}',
  p_content_digest text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_version_id uuid;
  v_version private.task_semver;
  v_points private.exact_fraction_input;
  v_definition private.task_definitions%rowtype;
  v_existing private.task_versions%rowtype;
begin
  v_version := p_task_version::private.task_semver;

  begin
    v_points := row(p_points_numerator, p_points_denominator)::private.exact_fraction_input;
  exception
    when numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_task_points';
  end;

  if not private.valid_reduced_fraction(v_points.numerator, v_points.denominator) then
    raise sqlstate 'PT400' using message = 'invalid_task_points';
  end if;

  select definition.*
  into v_definition
  from private.task_definitions as definition
  where definition.id = p_task_definition_id;

  if v_definition.id is null then
    raise sqlstate 'PT404' using message = 'task_definition_not_found';
  end if;

  insert into private.task_versions (
    task_definition_id,
    track_key,
    task_key,
    task_version,
    backend,
    points_numerator,
    points_denominator,
    required_capabilities,
    required_labels,
    content_digest
  )
  values (
    v_definition.id,
    v_definition.track_key,
    v_definition.task_key,
    v_version,
    p_backend,
    v_points.numerator,
    v_points.denominator,
    coalesce(p_required_capabilities, '{}'),
    coalesce(p_required_labels, '{}'),
    p_content_digest
  )
  on conflict (task_definition_id, task_version) do nothing
  returning id into v_version_id;

  if v_version_id is null then
    select version.*
    into strict v_existing
    from private.task_versions as version
    where version.task_definition_id = v_definition.id
      and version.task_version = v_version;

    if v_existing.backend <> p_backend
      or v_existing.points_numerator <> v_points.numerator
      or v_existing.points_denominator <> v_points.denominator
      or v_existing.required_capabilities <> coalesce(p_required_capabilities, '{}')
      or v_existing.required_labels <> coalesce(p_required_labels, '{}')
      or v_existing.content_digest is distinct from p_content_digest
    then
      raise sqlstate 'PT409' using message = 'task_version_metadata_mismatch';
    end if;

    v_version_id := v_existing.id;
  end if;

  return v_version_id;
end
$function$;

create function private.register_task_version_stage(
  p_task_version_id uuid,
  p_stage_key text,
  p_stage_type private.task_stage_type,
  p_weight integer default 0,
  p_is_required boolean default true,
  p_normalizer private.task_normalizer default null,
  p_verifier_kind private.task_verifier_kind default null,
  p_max_answer_bytes integer default null,
  p_scoring_mode private.task_scoring_mode default 'automatic',
  p_allow_generated_answer_reuse boolean default false
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_stage_id uuid;
  v_stage_key private.task_stage_key;
  v_version private.task_versions%rowtype;
  v_existing private.task_version_stages%rowtype;
begin
  v_stage_key := p_stage_key::private.task_stage_key;

  select version.*
  into v_version
  from private.task_versions as version
  where version.id = p_task_version_id;

  if v_version.id is null then
    raise sqlstate 'PT404' using message = 'task_version_not_found';
  end if;

  insert into private.task_version_stages (
    task_version_id,
    task_definition_id,
    task_key,
    stage_key,
    stage_type,
    weight,
    is_required,
    scoring_mode,
    normalizer,
    verifier_kind,
    max_answer_bytes,
    allow_generated_answer_reuse
  )
  values (
    v_version.id,
    v_version.task_definition_id,
    v_version.task_key,
    v_stage_key,
    p_stage_type,
    p_weight,
    p_is_required,
    p_scoring_mode,
    p_normalizer,
    p_verifier_kind,
    p_max_answer_bytes,
    p_allow_generated_answer_reuse
  )
  on conflict (task_version_id, stage_key) do nothing
  returning id into v_stage_id;

  if v_stage_id is null then
    select stage.*
    into strict v_existing
    from private.task_version_stages as stage
    where stage.task_version_id = v_version.id
      and stage.stage_key = v_stage_key;

    if v_existing.stage_type <> p_stage_type
      or v_existing.weight <> p_weight
      or v_existing.is_required <> p_is_required
      or v_existing.scoring_mode <> p_scoring_mode
      or v_existing.normalizer is distinct from p_normalizer
      or v_existing.verifier_kind is distinct from p_verifier_kind
      or v_existing.max_answer_bytes is distinct from p_max_answer_bytes
      or v_existing.allow_generated_answer_reuse is distinct from p_allow_generated_answer_reuse
    then
      raise sqlstate 'PT409' using message = 'task_stage_metadata_mismatch';
    end if;

    v_stage_id := v_existing.id;
  end if;

  return v_stage_id;
end
$function$;

create function private.publish_track_release_tasks(
  p_track_release_id uuid,
  p_tasks jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_track_key text;
  v_item jsonb;
  v_task_key private.task_key;
  v_task_version private.task_semver;
  v_definition_id uuid;
  v_version_id uuid;
  v_points_numerator integer;
  v_total_weight bigint;
  v_inserted integer := 0;
  v_already_published boolean;
begin
  if p_track_release_id is null or p_tasks is null
    or pg_catalog.jsonb_typeof(p_tasks) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_release_task_publication';
  end if;

  -- One atomic mapping set per release; identical/subset retries are safe.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-release:' || p_track_release_id::text, 0
  ));
  select exists (
    select 1 from private.track_release_tasks
    where track_release_id = p_track_release_id
  ) into v_already_published;

  select release.track_key
  into v_track_key
  from private.track_releases as release
  where release.id = p_track_release_id;

  if v_track_key is null then
    raise sqlstate 'PT404' using message = 'track_release_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_tasks) as item(value)
    order by value->>'task_key'
  loop
    if not private.jsonb_matches_object_shape(v_item,
      '{"task_key":"string","task_version":"string"}', '{"service":"object","sandbox_limits":"object"}') then
      raise sqlstate 'PT400' using message = 'invalid_release_task_publication';
    end if;

    v_task_key := (v_item->>'task_key')::private.task_key;
    v_task_version := (v_item->>'task_version')::private.task_semver;

    select definition.id
    into v_definition_id
    from private.task_definitions as definition
    where definition.track_key = v_track_key
      and definition.task_key = v_task_key;

    select version.id, version.points_numerator
    into v_version_id, v_points_numerator
    from private.task_versions as version
    where version.task_definition_id = v_definition_id
      and version.task_version = v_task_version;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'task_version_not_registered';
    end if;

    select coalesce(sum(stage.weight), 0)
    into v_total_weight
    from private.task_version_stages as stage
    where stage.task_version_id = v_version_id;

    if v_points_numerator > 0 and v_total_weight = 0 then
      raise sqlstate 'PT400' using message = 'invalid_task_weight_total';
    end if;

    if v_already_published and not exists (
      select 1 from private.track_release_tasks
      where track_release_id = p_track_release_id
        and task_key = v_task_key
    ) then
      raise sqlstate 'PT409' using message = 'release_task_set_published';
    end if;

    insert into private.track_release_tasks (
      track_release_id,
      track_key,
      task_definition_id,
      task_version_id,
      task_key,
      service,
      sandbox_limits
    )
    values (
      p_track_release_id,
      v_track_key,
      v_definition_id,
      v_version_id,
      v_task_key,
      v_item->'service',
      v_item->'sandbox_limits'
    )
    on conflict (track_release_id, task_key) do nothing;

    if found then
      v_inserted := v_inserted + 1;
    elsif not exists (
      select 1
      from private.track_release_tasks as release_task
      where release_task.track_release_id = p_track_release_id
        and release_task.task_key = v_task_key
        and release_task.task_version_id = v_version_id
        and release_task.service is not distinct from v_item->'service'
        and release_task.sandbox_limits is not distinct from v_item->'sandbox_limits'
    ) then
      raise sqlstate 'PT409' using message = 'release_task_mapping_conflict';
    end if;
  end loop;

  return v_inserted;
end
$function$;

-- Version rows remain immutable. A release mapping seals their stage set;
-- edits must register a new version. The natural stage key is the durable
-- scoring identity, so its verification semantics cannot be repurposed.
create function private.validate_task_stage_publication()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-contract:' || new.task_definition_id::text, 0
  ));
  if exists (
    select 1 from private.task_version_stages as stage
    where stage.task_version_id = new.task_version_id
      and stage.stage_key = new.stage_key
  ) then
    return new; -- Registration retries still validate all metadata in the RPC.
  end if;
  if exists (
    select 1 from private.track_release_tasks
    where task_version_id = new.task_version_id
  ) then
    raise sqlstate 'PT409' using message = 'task_version_published';
  end if;
  if exists (
    select 1 from private.task_version_stages as stage
    where stage.task_definition_id = new.task_definition_id
      and stage.stage_key = new.stage_key
      and (stage.stage_type is distinct from new.stage_type
        or stage.scoring_mode is distinct from new.scoring_mode
        or stage.normalizer is distinct from new.normalizer
        or stage.verifier_kind is distinct from new.verifier_kind
        or stage.allow_generated_answer_reuse is distinct from new.allow_generated_answer_reuse)
  ) then
    raise sqlstate 'PT409' using message = 'task_stage_identity_conflict';
  end if;
  return new;
end
$function$;

create trigger task_stages_validate_publication
before insert on private.task_version_stages
for each row execute function private.validate_task_stage_publication();

create function private.validate_task_release_publication()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_instance boolean;
begin
  if new.service is not null or new.sandbox_limits is not null then
    select backend = 'instance' into v_instance from private.task_versions where id = new.task_version_id;
  end if;
  if new.service is not null and (v_instance is not true or not private.valid_task_service(new.service)) then
    raise sqlstate 'PT400' using message = 'invalid_task_service';
  end if;
  if new.sandbox_limits is not null and (v_instance is not true or not private.valid_task_sandbox_limits(new.sandbox_limits)) then
    raise sqlstate 'PT400' using message = 'invalid_task_sandbox_limits';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-contract:' || new.task_definition_id::text, 0
  ));
  -- The first publication pins instance settings for this version, including
  -- legacy absence. A publisher may omit the optional content digest.
  if exists (
    select 1 from private.track_release_tasks as mapping
    where mapping.task_definition_id = new.task_definition_id
      and mapping.task_version_id = new.task_version_id
      and (mapping.service, mapping.sandbox_limits) is distinct from (new.service, new.sandbox_limits)
  ) then
    raise sqlstate 'PT409' using message = 'release_task_mapping_conflict';
  end if;
  return new;
end
$function$;

create trigger task_releases_validate_publication
before insert on private.track_release_tasks
for each row execute function private.validate_task_release_publication();

create table private.worker_hosts (
  worker_host_id uuid primary key,
  database_login_role private.database_login_role not null unique,
  worker_kind private.worker_kind not null,
  offering_id uuid references public.offerings (id) on delete restrict,
  host_label private.host_label not null,
  status private.worker_host_status not null default 'active',
  current_process_generation uuid,
  last_seen_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint worker_hosts_offering_scope_check check (
    worker_kind = 'instance_worker'
    or (worker_kind = 'artifact_builder' and offering_id is null)
  )
);

-- A null offering alone never authorizes an instance worker. Maintenance
-- creates this permanent scope together with the host, before publication.
create table private.managed_worker_hosts (
  worker_host_id uuid primary key references private.worker_hosts (worker_host_id) on delete restrict,
  track_key private.track_key not null references private.tracks (track_key) on delete restrict
);

create trigger managed_worker_hosts_reject_mutation
before update or delete on private.managed_worker_hosts
for each row execute function private.reject_mutation();

-- An explicit catalog can serve several managed tracks. The database keeps
-- these bindings after a builder stops so history and cleanup still work.
-- Ordinary single-track scopes retain their exact match.
create table private.managed_track_members (
  track_key private.track_key primary key,
  scope_key private.track_key not null references private.tracks (track_key) on delete restrict,
  check (track_key <> scope_key)
);

create trigger managed_track_members_reject_mutation
before update or delete on private.managed_track_members
for each row execute function private.reject_mutation();

create function private.managed_track_allowed(p_scope text, p_track text)
returns boolean language sql stable strict set search_path = ''
begin atomic
  select p_scope = p_track or exists (
    select from private.managed_track_members where track_key = p_track and scope_key = p_scope
  );
end;

-- Only the application's authenticated catalog function can bind a process
-- to a digest. It verifies one immutable snapshot per track under the host lock.
create table private.worker_release_registrations (
  worker_host_id uuid not null references private.worker_hosts (worker_host_id) on delete restrict,
  process_generation uuid not null,
  release_digest private.sha256_hex not null,
  primary key (worker_host_id, release_digest)
);

create index worker_release_registrations_digest_idx
  on private.worker_release_registrations (release_digest);

create table private.worker_task_support (
  worker_host_id uuid not null references private.worker_hosts (worker_host_id) on delete restrict,
  task_backend private.task_backend not null,
  capabilities private.task_capability_set not null default '{}',
  labels private.task_label_map not null default '{}'::jsonb,
  created_at timestamptz not null default clock_timestamp(),
  primary key (worker_host_id, task_backend)
);

create index worker_hosts_status_idx
  on private.worker_hosts (status, worker_host_id);
create index worker_hosts_offering_status_idx
  on private.worker_hosts (offering_id, status, worker_host_id)
  where worker_kind = 'instance_worker';

create trigger worker_hosts_set_updated_at
before update on private.worker_hosts
for each row execute function private.set_updated_at();

-- Both maintenance entry points validate the same dedicated database roles.
-- Only a newly inserted host can acquire a scope. Retries must match it.
create function private.register_scoped_worker_host(
  p_worker_host_id uuid,
  p_database_login_role name,
  p_worker_kind private.worker_kind,
  p_host_label text,
  p_offering_id uuid,
  p_managed_track text
)
returns uuid
language plpgsql
set search_path = ''
as $function$
declare
  v_role oid;
  v_capability_role name;
begin
  if p_worker_host_id is null or p_database_login_role is null or p_worker_kind is null
    or p_host_label is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_registration';
  end if;

  if (p_worker_kind = 'instance_worker' and num_nonnulls(p_offering_id, p_managed_track) <> 1)
    or (p_worker_kind = 'artifact_builder' and num_nonnulls(p_offering_id, p_managed_track) <> 0)
  then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if p_offering_id is not null
    and not exists (select 1 from public.offerings as offering where offering.id = p_offering_id)
  then
    raise sqlstate 'PT404' using message = 'worker_offering_not_found';
  end if;

  v_capability_role := case p_worker_kind
    when 'artifact_builder' then 'ainigma_artifact_builder'
    when 'instance_worker' then 'ainigma_instance_worker'
  end;

  select role_row.oid
  into v_role
  from pg_catalog.pg_roles as role_row
  where role_row.rolname = p_database_login_role
    and role_row.rolcanlogin
    and not role_row.rolsuper
    and not role_row.rolbypassrls
    and not role_row.rolcreaterole
    and not role_row.rolcreatedb
    and not role_row.rolreplication;

  if v_role is null then
    raise sqlstate 'PT400' using message = 'worker_login_role_not_eligible';
  end if;

  if not exists (
    select 1
    from pg_catalog.pg_auth_members as membership
    join pg_catalog.pg_roles as member_role on member_role.oid = membership.member
    join pg_catalog.pg_roles as capability_role on capability_role.oid = membership.roleid
    where member_role.oid = v_role
      and capability_role.rolname = v_capability_role
  ) then
    raise sqlstate 'PT400' using message = 'worker_login_role_capability_missing';
  end if;

  insert into private.worker_hosts (
    worker_host_id,
    database_login_role,
    worker_kind,
    offering_id,
    host_label
  )
  values (
    p_worker_host_id,
    p_database_login_role,
    p_worker_kind,
    p_offering_id,
    p_host_label
  )
  on conflict (worker_host_id) do nothing;

  if found then
    if p_managed_track is not null then
      insert into private.managed_worker_hosts (worker_host_id, track_key)
      values (p_worker_host_id, p_managed_track);
    end if;
  elsif not exists (
    select 1 from private.worker_hosts as host
    left join private.managed_worker_hosts as managed using (worker_host_id)
    where host.worker_host_id = p_worker_host_id
      and host.database_login_role = p_database_login_role
      and host.worker_kind = p_worker_kind
      and host.host_label = p_host_label
      and host.offering_id is not distinct from p_offering_id
      and managed.track_key is not distinct from p_managed_track
  ) then
    raise sqlstate 'PT409' using message = 'worker_registration_conflict';
  end if;

  return p_worker_host_id;
end
$function$;

create function private.register_worker_host(
  p_worker_host_id uuid,
  p_database_login_role name,
  p_worker_kind private.worker_kind,
  p_host_label text,
  p_offering_id uuid default null
)
returns uuid language sql security definer set search_path = ''
begin atomic
  select private.register_scoped_worker_host(
    p_worker_host_id, p_database_login_role, p_worker_kind, p_host_label, p_offering_id, null
  );
end;

create function private.register_managed_worker_host(
  p_worker_host_id uuid, p_database_login_role name, p_host_label text, p_track_key text
)
returns uuid language plpgsql security definer set search_path = ''
as $function$
begin
  perform private.register_track(p_track_key);
  return private.register_scoped_worker_host(
    p_worker_host_id, p_database_login_role, 'instance_worker', p_host_label, null, p_track_key
  );
end
$function$;

-- Only legacy instance workers may transition from unbound to one offering.
create function private.bind_instance_worker_offering(
  p_worker_host_id uuid,
  p_offering_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker private.worker_hosts%rowtype;
begin
  if p_worker_host_id is null or p_offering_id is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if not exists (select 1 from public.offerings as offering where offering.id = p_offering_id) then
    raise sqlstate 'PT404' using message = 'worker_offering_not_found';
  end if;

  select host.*
  into v_worker
  from private.worker_hosts as host
  where host.worker_host_id = p_worker_host_id
  for update;

  if not found or v_worker.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT404' using message = 'instance_worker_not_found';
  end if;

  if v_worker.offering_id = p_offering_id then
    return v_worker.worker_host_id;
  end if;

  if v_worker.offering_id is not null or exists (
    select 1 from private.managed_worker_hosts where worker_host_id = p_worker_host_id
  ) then
    raise sqlstate 'PT409' using message = 'worker_offering_binding_conflict';
  end if;

  if exists (
    select 1
    from private.task_instances as instance
    where instance.worker_host_id = p_worker_host_id
      and instance.offering_id <> p_offering_id
  ) then
    raise sqlstate 'PT409' using message = 'worker_owned_instance_scope_conflict';
  end if;

  update private.worker_hosts as host
  set offering_id = p_offering_id
  where host.worker_host_id = p_worker_host_id;

  return p_worker_host_id;
end
$function$;

create function private.register_worker_task_support(
  p_worker_host_id uuid,
  p_task_backend private.task_backend,
  p_capabilities private.task_capability[] default '{}',
  p_labels jsonb default '{}'
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if p_worker_host_id is null or p_task_backend is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_support';
  end if;

  if not exists (
    select 1 from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id
      and host.status <> 'disabled'
  ) then
    raise sqlstate 'PT404' using message = 'worker_host_not_found';
  end if;

  insert into private.worker_task_support (
    worker_host_id,
    task_backend,
    capabilities,
    labels
  )
  values (
    p_worker_host_id,
    p_task_backend,
    coalesce(p_capabilities, '{}'),
    coalesce(p_labels, '{}')
  )
  on conflict (worker_host_id, task_backend) do update
  set capabilities = excluded.capabilities,
      labels = excluded.labels;
end
$function$;

-- A worker cannot select a host by passing an ID. Runtime functions use this
-- resolver, which is intentionally based on session_user rather than JWT or a
-- caller-controlled argument.
create function private.current_worker_host_id()
returns uuid
language sql
stable
security definer
set search_path = ''
begin atomic
  select host.worker_host_id
  from private.worker_hosts as host
  where host.database_login_role = session_user::name
    and host.status <> 'disabled';
end;

-- The calling login's worker host, proven active and of the expected kind.
-- Given a process generation, a superseded process is fenced.
create function private.require_worker_host(
  p_worker_kind private.worker_kind, p_process_generation uuid default null
)
returns private.worker_hosts
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_host private.worker_hosts;
begin
  select host.* into v_host
  from private.worker_hosts as host
  where host.worker_host_id = private.current_worker_host_id();

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  elsif v_host.status <> 'active' or v_host.worker_kind <> p_worker_kind then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  elsif p_process_generation is not null
    and v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  return v_host;
end
$function$;

-- Mutating callbacks keep the host epoch and capability scope stable until
-- the short database transaction ends. Runtime work happens outside it.
create function private.lock_worker_host(
  p_kind private.worker_kind, p_process_generation uuid default null
)
returns private.worker_hosts language plpgsql set search_path = ''
as $function$
declare v_host private.worker_hosts;
begin
  perform 1 from private.worker_hosts
  where worker_host_id = private.current_worker_host_id() for share;
  v_host := private.require_worker_host(p_kind, p_process_generation);
  perform 1 from private.worker_task_support
  where worker_host_id = v_host.worker_host_id for share;
  return v_host;
end
$function$;

create function private.start_worker_process(p_process_generation uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'worker_process_generation_required';
  end if;

  v_worker_host_id := private.current_worker_host_id();
  if v_worker_host_id is null then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  update private.worker_hosts as host
  set current_process_generation = p_process_generation,
      last_seen_at = null
  where host.worker_host_id = v_worker_host_id
    and host.status = 'active';

  if not found then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  delete from private.worker_release_registrations
  where worker_host_id = v_worker_host_id and process_generation <> p_process_generation;
  return v_worker_host_id;
end
$function$;

comment on function private.start_worker_process(uuid) is
  'Install a host-local process fencing epoch. This is not a health lease: a newer epoch fences and may recover only that host''s in-flight work; per-operation leases remain authoritative.';

-- Ready processes report every ten seconds. Allow three missed reports and
-- a small scheduling margin. An epoch installed at startup has no report.
create function private.worker_recent(p_last_seen timestamptz)
returns boolean language sql stable set search_path = ''
begin atomic
  select coalesce(p_last_seen >= statement_timestamp() - interval '35 seconds', false);
end;

create function private.heartbeat_worker_process(p_process_generation uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
begin
  update private.worker_hosts h set last_seen_at = clock_timestamp()
  where h.database_login_role = session_user::name and h.status = 'active'
    and h.current_process_generation = p_process_generation;
  if not found then
    if not exists (select from private.worker_hosts h
      where h.database_login_role = session_user::name and h.status = 'active') then
      raise sqlstate 'PT403' using message = 'worker_host_not_active';
    end if;
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
end
$function$;

-- A dedicated builder is scoped to one track. A catalog builder needs the
-- track binding created by authenticated registration as well as its grant.
create function private.builder_supports_track(p_labels jsonb, p_track text)
returns boolean language sql stable strict set search_path = ''
begin atomic
  select case when p_labels ? 'source_catalog' then
    not p_labels ? 'source_track' and exists (
      select from private.managed_track_members
      where track_key = p_track and scope_key = p_labels->>'source_catalog'
    )
  else coalesce(p_labels->>'source_track' = p_track, false) end;
end;

-- A source builder must hold the release itself or an inventory attested
-- for the whole release. Return the digest that this process registered so
-- the builder can independently check its local snapshot under the lease.
create function private.worker_release_source(p_host_id uuid, p_release_id uuid)
returns text language sql stable set search_path = ''
begin atomic
  select coalesce(b.release_digest, r.track_release_digest)
  from private.worker_hosts h
  join private.track_releases r on r.id = p_release_id
  left join private.worker_release_registrations b
    on b.worker_host_id = h.worker_host_id and b.process_generation = h.current_process_generation
  left join private.worker_task_support s
    on s.worker_host_id = h.worker_host_id and s.task_backend = 'instance'
  where h.worker_host_id = p_host_id and h.worker_kind = 'artifact_builder'
    and h.status = 'active'
    and case when r.artifact_ref like 'source://%' then
      private.builder_supports_track(s.labels, r.track_key)
      and (b.release_digest = r.track_release_digest or exists (
        select from private.track_release_sources source
        where source.track_release_id = r.id and source.inventory_digest = b.release_digest
      ))
    else b.release_digest is null and not coalesce(s.labels ?| array['source_track', 'source_catalog'], false)
    end
  order by b.release_digest = r.track_release_digest desc, b.release_digest
  limit 1;
end;

create function private.worker_builds_release(p_host_id uuid, p_release_id uuid)
returns boolean language sql stable set search_path = ''
begin atomic
  select private.worker_release_source(p_host_id, p_release_id) is not null;
end;

comment on table private.task_definitions is
  'Stable authored task identities within a reusable track.';
comment on table private.task_versions is
  'Immutable exact-SemVer task contracts. A version is not a content digest.';
comment on table private.task_version_stages is
  'Immutable version-scoped interaction and scoring contracts.';
comment on table private.track_release_tasks is
  'Exact task-version mappings included in one compiler release.';
comment on table private.worker_hosts is
  'Dedicated worker logins. Instance workers need one offering or an explicit managed track binding.';
comment on table private.managed_worker_hosts is
  'Immutable sandbox scope for managed participants on a track or its catalog and pinned source releases.';
comment on function private.current_worker_host_id() is
  'Resolve worker authority from session_user; caller-supplied host IDs are not accepted.';
