-- Immutable assignment contracts and operator-managed worker compatibility.
-- Course presentation remains in Git; these relations are the trusted grading
-- and execution contract used by later learner and worker RPCs.

create function private.valid_assignment_capabilities(
  p_capabilities private.assignment_capability[]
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

create function private.valid_assignment_labels(p_labels jsonb)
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

create function private.valid_assignment_semver_range(p_range text)
returns boolean
language sql
immutable
strict
set search_path = ''
begin atomic
  select
    pg_catalog.btrim(p_range) = '*'
    or not exists (
      select 1
      from pg_catalog.unnest(
        pg_catalog.regexp_split_to_array(pg_catalog.btrim(p_range), '[[:space:]]+')
      ) as range_part(value)
      where not private.valid_assignment_semver(
        pg_catalog.regexp_replace(range_part.value, '^(\^|~|>=|<=|>|<|=)?', '')
      )
    );
end;

create table private.assignment_definitions (
  id uuid primary key default gen_random_uuid(),
  course_definition_key private.course_definition_key not null,
  assignment_key private.assignment_key not null,
  created_at timestamptz not null default clock_timestamp(),
  constraint assignment_definitions_external_group_fkey foreign key (
    course_definition_key
  ) references private.course_definition_external_groups (course_definition_key) on delete restrict,
  constraint assignment_definitions_key_unique unique (course_definition_key, assignment_key),
  constraint assignment_definitions_id_tuple_unique unique (id, course_definition_key, assignment_key)
);

create table private.assignment_versions (
  id uuid primary key default gen_random_uuid(),
  assignment_definition_id uuid not null,
  course_definition_key private.course_definition_key not null,
  assignment_key private.assignment_key not null,
  assignment_version private.assignment_semver not null,
  backend private.assignment_backend not null,
  points_numerator private.exact_fraction_numerator not null,
  points_denominator private.exact_fraction_denominator not null,
  required_capabilities private.assignment_capability[] not null default '{}',
  required_labels jsonb not null default '{}'::jsonb,
  content_digest text,
  created_at timestamptz not null default clock_timestamp(),
  constraint assignment_versions_definition_fkey foreign key (
    assignment_definition_id,
    course_definition_key,
    assignment_key
  ) references private.assignment_definitions (id, course_definition_key, assignment_key) on delete restrict,
  constraint assignment_versions_capabilities_check check (
    private.valid_assignment_capabilities(required_capabilities)
  ),
  constraint assignment_versions_labels_check check (
    private.valid_assignment_labels(required_labels)
  ),
  constraint assignment_versions_content_digest_check check (
    content_digest is null or private.valid_sha256_hex(content_digest)
  ),
  constraint assignment_versions_points_check check (
    private.valid_reduced_fraction(points_numerator, points_denominator)
  ),
  constraint assignment_versions_definition_version_unique unique (
    assignment_definition_id,
    assignment_version
  ),
  constraint assignment_versions_id_tuple_unique unique (
    id,
    assignment_definition_id,
    assignment_key
  )
);

create table private.assignment_version_subparts (
  id uuid primary key default gen_random_uuid(),
  assignment_version_id uuid not null,
  assignment_definition_id uuid not null,
  assignment_key private.assignment_key not null,
  subpart_key private.assignment_subpart_key not null,
  subpart_type private.assignment_subpart_type not null,
  weight private.assignment_weight not null default 0,
  is_required boolean not null default true,
  grading_mode private.assignment_grading_mode not null default 'automatic',
  normalizer private.assignment_normalizer,
  verifier_kind private.assignment_verifier_kind,
  max_answer_bytes private.assignment_answer_byte_limit,
  created_at timestamptz not null default clock_timestamp(),
  allow_generated_answer_reuse boolean not null default false,
  constraint assignment_version_subparts_version_fkey foreign key (
    assignment_version_id,
    assignment_definition_id,
    assignment_key
  ) references private.assignment_versions (id, assignment_definition_id, assignment_key) on delete restrict,
  constraint assignment_version_subparts_contract_check check (
    private.valid_assignment_subpart_contract(
      subpart_type, weight, normalizer, verifier_kind, max_answer_bytes, grading_mode
    )
  ),
  constraint assignment_version_subparts_reuse_check check (
    not allow_generated_answer_reuse or (
      subpart_type = 'learner_answer'
      and grading_mode = 'automatic'
      and verifier_kind = 'generated'
    )
  ),
  constraint assignment_version_subparts_key_unique unique (
    assignment_version_id,
    subpart_key
  ),
  constraint assignment_version_subparts_id_tuple_unique unique (
    id,
    assignment_version_id,
    assignment_definition_id,
    subpart_key
  )
);

create table private.course_release_assignments (
  course_definition_release_id uuid not null,
  course_definition_key private.course_definition_key not null,
  assignment_definition_id uuid not null,
  assignment_version_id uuid not null,
  assignment_key private.assignment_key not null,
  created_at timestamptz not null default clock_timestamp(),
  primary key (course_definition_release_id, assignment_definition_id),
  constraint course_release_assignments_release_fkey foreign key (
    course_definition_release_id,
    course_definition_key
  ) references private.course_definition_releases (id, course_definition_key) on delete restrict,
  constraint course_release_assignments_definition_fkey foreign key (
    assignment_definition_id,
    course_definition_key,
    assignment_key
  ) references private.assignment_definitions (id, course_definition_key, assignment_key) on delete restrict,
  constraint course_release_assignments_version_fkey foreign key (
    assignment_version_id,
    assignment_definition_id,
    assignment_key
  ) references private.assignment_versions (id, assignment_definition_id, assignment_key) on delete restrict,
  constraint course_release_assignments_key_unique unique (
    course_definition_release_id,
    assignment_key
  ),
  constraint course_release_assignments_tuple_unique unique (
    course_definition_release_id,
    course_definition_key,
    assignment_definition_id,
    assignment_version_id,
    assignment_key
  )
);

-- The natural-key UNIQUE constraints already index definition/version/subpart
-- lookups. The larger tuple below is retained as a historical-evidence FK target.
create unique index assignment_version_subparts_id_tuple_key_unique
  on private.assignment_version_subparts (
    id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  );
create index course_release_assignments_definition_idx
  on private.course_release_assignments (assignment_definition_id, course_definition_release_id);

-- Contract rows are publication evidence. Corrections require a new key or
-- version so old generations can keep resolving their immutable context.
create trigger assignment_definitions_reject_mutation
before update or delete on private.assignment_definitions
for each row execute function private.reject_mutation();

create trigger assignment_versions_reject_mutation
before update or delete on private.assignment_versions
for each row execute function private.reject_mutation();

create trigger assignment_version_subparts_reject_mutation
before update or delete on private.assignment_version_subparts
for each row execute function private.reject_mutation();

create trigger course_release_assignments_reject_mutation
before update or delete on private.course_release_assignments
for each row execute function private.reject_mutation();

create function private.register_assignment_definition(
  p_course_definition_key text,
  p_assignment_key text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_definition_id uuid;
  v_key private.assignment_key;
begin
  v_key := p_assignment_key::private.assignment_key;

  insert into private.assignment_definitions (
    course_definition_key,
    assignment_key
  )
  values (
    p_course_definition_key,
    v_key
  )
  on conflict (course_definition_key, assignment_key) do nothing
  returning id into v_definition_id;

  if v_definition_id is null then
    select definition.id
    into strict v_definition_id
    from private.assignment_definitions as definition
    where definition.course_definition_key = p_course_definition_key
      and definition.assignment_key = v_key;
  end if;

  return v_definition_id;
end
$function$;

create function private.register_assignment_version(
  p_assignment_definition_id uuid,
  p_assignment_version text,
  p_backend private.assignment_backend,
  p_points_numerator integer,
  p_points_denominator integer default 1,
  p_required_capabilities private.assignment_capability[] default '{}',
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
  v_version private.assignment_semver;
  v_points private.exact_fraction_input;
  v_definition private.assignment_definitions%rowtype;
  v_existing private.assignment_versions%rowtype;
begin
  v_version := p_assignment_version::private.assignment_semver;

  begin
    v_points := row(p_points_numerator, p_points_denominator)::private.exact_fraction_input;
  exception
    when numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_points';
  end;

  if not private.valid_reduced_fraction(v_points.numerator, v_points.denominator) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_points';
  end if;

  select definition.*
  into v_definition
  from private.assignment_definitions as definition
  where definition.id = p_assignment_definition_id;

  if v_definition.id is null then
    raise sqlstate 'PT404' using message = 'assignment_definition_not_found';
  end if;

  insert into private.assignment_versions (
    assignment_definition_id,
    course_definition_key,
    assignment_key,
    assignment_version,
    backend,
    points_numerator,
    points_denominator,
    required_capabilities,
    required_labels,
    content_digest
  )
  values (
    v_definition.id,
    v_definition.course_definition_key,
    v_definition.assignment_key,
    v_version,
    p_backend,
    v_points.numerator,
    v_points.denominator,
    coalesce(p_required_capabilities, '{}'),
    coalesce(p_required_labels, '{}'),
    p_content_digest
  )
  on conflict (assignment_definition_id, assignment_version) do nothing
  returning id into v_version_id;

  if v_version_id is null then
    select version.*
    into strict v_existing
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition.id
      and version.assignment_version = v_version;

    if v_existing.backend <> p_backend
      or v_existing.points_numerator <> v_points.numerator
      or v_existing.points_denominator <> v_points.denominator
      or v_existing.required_capabilities <> coalesce(p_required_capabilities, '{}')
      or v_existing.required_labels <> coalesce(p_required_labels, '{}')
      or v_existing.content_digest is distinct from p_content_digest
    then
      raise sqlstate 'PT409' using message = 'assignment_version_metadata_mismatch';
    end if;

    v_version_id := v_existing.id;
  end if;

  return v_version_id;
end
$function$;

create function private.register_assignment_version_subpart(
  p_assignment_version_id uuid,
  p_subpart_key text,
  p_subpart_type private.assignment_subpart_type,
  p_weight integer default 0,
  p_is_required boolean default true,
  p_normalizer private.assignment_normalizer default null,
  p_verifier_kind private.assignment_verifier_kind default null,
  p_max_answer_bytes integer default null,
  p_grading_mode private.assignment_grading_mode default 'automatic',
  p_allow_generated_answer_reuse boolean default false
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_subpart_id uuid;
  v_subpart_key private.assignment_subpart_key;
  v_version private.assignment_versions%rowtype;
  v_existing private.assignment_version_subparts%rowtype;
begin
  v_subpart_key := p_subpart_key::private.assignment_subpart_key;

  select version.*
  into v_version
  from private.assignment_versions as version
  where version.id = p_assignment_version_id;

  if v_version.id is null then
    raise sqlstate 'PT404' using message = 'assignment_version_not_found';
  end if;

  insert into private.assignment_version_subparts (
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key,
    subpart_type,
    weight,
    is_required,
    grading_mode,
    normalizer,
    verifier_kind,
    max_answer_bytes,
    allow_generated_answer_reuse
  )
  values (
    v_version.id,
    v_version.assignment_definition_id,
    v_version.assignment_key,
    v_subpart_key,
    p_subpart_type,
    p_weight,
    p_is_required,
    p_grading_mode,
    p_normalizer,
    p_verifier_kind,
    p_max_answer_bytes,
    p_allow_generated_answer_reuse
  )
  on conflict (assignment_version_id, subpart_key) do nothing
  returning id into v_subpart_id;

  if v_subpart_id is null then
    select subpart.*
    into strict v_existing
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_version.id
      and subpart.subpart_key = v_subpart_key;

    if v_existing.subpart_type <> p_subpart_type
      or v_existing.weight <> p_weight
      or v_existing.is_required <> p_is_required
      or v_existing.grading_mode <> p_grading_mode
      or v_existing.normalizer is distinct from p_normalizer
      or v_existing.verifier_kind is distinct from p_verifier_kind
      or v_existing.max_answer_bytes is distinct from p_max_answer_bytes
      or v_existing.allow_generated_answer_reuse is distinct from p_allow_generated_answer_reuse
    then
      raise sqlstate 'PT409' using message = 'assignment_subpart_metadata_mismatch';
    end if;

    v_subpart_id := v_existing.id;
  end if;

  return v_subpart_id;
end
$function$;

create function private.publish_course_release_assignments(
  p_course_definition_release_id uuid,
  p_assignments jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_course_definition_key text;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing_version_id uuid;
  v_points_numerator integer;
  v_total_weight bigint;
  v_inserted integer := 0;
  v_already_published boolean;
begin
  if p_course_definition_release_id is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
  end if;

  -- One atomic mapping set per release; identical/subset retries are safe.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'assignment-release:' || p_course_definition_release_id::text, 0
  ));
  select exists (
    select 1 from private.course_release_assignments
    where course_definition_release_id = p_course_definition_release_id
  ) into v_already_published;

  select release.course_definition_key
  into v_course_definition_key
  from private.course_definition_releases as release
  where release.id = p_course_definition_release_id;

  if v_course_definition_key is null then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
    order by value->>'assignment_key'
  loop
    if v_item->>'assignment_key' is null or v_item->>'assignment_version' is null then
      raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_assignment_version := (v_item->>'assignment_version')::private.assignment_semver;

    select definition.id
    into v_definition_id
    from private.assignment_definitions as definition
    where definition.course_definition_key = v_course_definition_key
      and definition.assignment_key = v_assignment_key;

    select version.id, version.points_numerator
    into v_version_id, v_points_numerator
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition_id
      and version.assignment_version = v_assignment_version;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_version_not_registered';
    end if;

    select coalesce(sum(subpart.weight), 0)
    into v_total_weight
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_version_id;

    if v_points_numerator > 0 and v_total_weight = 0 then
      raise sqlstate 'PT400' using message = 'invalid_assignment_weight_total';
    end if;

    if v_already_published and not exists (
      select 1 from private.course_release_assignments
      where course_definition_release_id = p_course_definition_release_id
        and assignment_key = v_assignment_key
    ) then
      raise sqlstate 'PT409' using message = 'release_assignment_set_published';
    end if;

    insert into private.course_release_assignments (
      course_definition_release_id,
      course_definition_key,
      assignment_definition_id,
      assignment_version_id,
      assignment_key
    )
    values (
      p_course_definition_release_id,
      v_course_definition_key,
      v_definition_id,
      v_version_id,
      v_assignment_key
    )
    on conflict (course_definition_release_id, assignment_key) do nothing
    returning assignment_version_id into v_existing_version_id;

    if v_existing_version_id is null then
      select release_assignment.assignment_version_id
      into strict v_existing_version_id
      from private.course_release_assignments as release_assignment
      where release_assignment.course_definition_release_id = p_course_definition_release_id
        and release_assignment.assignment_key = v_assignment_key;

      if v_existing_version_id <> v_version_id then
        raise sqlstate 'PT409' using message = 'release_assignment_mapping_conflict';
      end if;
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return v_inserted;
end
$function$;

-- Version rows remain immutable. A release mapping seals their subpart set;
-- edits must register a new version. The natural subpart key is the durable
-- scoring identity, so its verification semantics cannot be repurposed.
create function private.validate_assignment_subpart_publication()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'assignment-contract:' || new.assignment_definition_id::text, 0
  ));
  if exists (
    select 1 from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = new.assignment_version_id
      and subpart.subpart_key = new.subpart_key
  ) then
    return new; -- Registration retries still validate all metadata in the RPC.
  end if;
  if exists (
    select 1 from private.course_release_assignments
    where assignment_version_id = new.assignment_version_id
  ) then
    raise sqlstate 'PT409' using message = 'assignment_version_published';
  end if;
  if exists (
    select 1 from private.assignment_version_subparts as subpart
    where subpart.assignment_definition_id = new.assignment_definition_id
      and subpart.subpart_key = new.subpart_key
      and (subpart.subpart_type is distinct from new.subpart_type
        or subpart.grading_mode is distinct from new.grading_mode
        or subpart.normalizer is distinct from new.normalizer
        or subpart.verifier_kind is distinct from new.verifier_kind
        or subpart.allow_generated_answer_reuse is distinct from new.allow_generated_answer_reuse)
  ) then
    raise sqlstate 'PT409' using message = 'assignment_subpart_identity_conflict';
  end if;
  return new;
end
$function$;

create trigger assignment_subparts_validate_publication
before insert on private.assignment_version_subparts
for each row execute function private.validate_assignment_subpart_publication();

create function private.validate_assignment_release_publication()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'assignment-contract:' || new.assignment_definition_id::text, 0
  ));
  return new;
end
$function$;

create trigger assignment_releases_validate_publication
before insert on private.course_release_assignments
for each row execute function private.validate_assignment_release_publication();

create table private.worker_hosts (
  worker_host_id uuid primary key,
  database_login_role name not null unique,
  worker_kind private.worker_kind not null,
  course_id uuid references public.courses (id) on delete restrict,
  host_label text not null,
  status private.worker_host_status not null default 'active',
  current_process_generation uuid,
  last_seen_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint worker_hosts_role_name_check check (
    database_login_role::text = pg_catalog.btrim(database_login_role::text)
    and database_login_role::text !~ '[[:space:]]'
    and pg_catalog.char_length(database_login_role::text) between 1 and 63
  ),
  constraint worker_hosts_label_check check (
    host_label = pg_catalog.btrim(host_label)
    and pg_catalog.char_length(host_label) between 1 and 128
  ),
  constraint worker_hosts_offering_scope_check check (
    worker_kind = 'instance_worker'
    or (worker_kind = 'artifact_builder' and course_id is null)
  )
);

create table private.worker_assignment_support (
  worker_host_id uuid not null references private.worker_hosts (worker_host_id) on delete restrict,
  assignment_backend private.assignment_backend not null,
  assignment_version_range private.assignment_semver_range not null,
  capabilities private.assignment_capability[] not null default '{}',
  labels jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default clock_timestamp(),
  primary key (worker_host_id, assignment_backend, assignment_version_range),
  constraint worker_assignment_support_capabilities_check check (
    private.valid_assignment_capabilities(capabilities)
  ),
  constraint worker_assignment_support_labels_check check (
    private.valid_assignment_labels(labels)
  ),
  constraint worker_assignment_support_range_check check (
    private.valid_assignment_semver_range(assignment_version_range::text)
  )
);

create index worker_assignment_support_backend_idx
  on private.worker_assignment_support (assignment_backend, worker_host_id);
create index worker_hosts_status_idx
  on private.worker_hosts (status, worker_host_id);
create index worker_hosts_course_status_idx
  on private.worker_hosts (course_id, status, worker_host_id)
  where worker_kind = 'instance_worker';

create trigger worker_hosts_set_updated_at
before update on private.worker_hosts
for each row execute function private.set_updated_at();

-- Registering a host is an operator action. The database login is checked here
-- so a random role name cannot be bound to a worker identity.
create function private.register_worker_host(
  p_worker_host_id uuid,
  p_database_login_role name,
  p_worker_kind private.worker_kind,
  p_host_label text,
  p_course_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker_host_id uuid;
  v_role oid;
  v_capability_role name;
begin
  if p_worker_host_id is null or p_database_login_role is null or p_worker_kind is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_registration';
  end if;

  if (p_worker_kind = 'instance_worker' and p_course_id is null)
    or (p_worker_kind = 'artifact_builder' and p_course_id is not null)
  then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if p_course_id is not null
    and not exists (select 1 from public.courses as course where course.id = p_course_id)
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
    course_id,
    host_label
  )
  values (
    p_worker_host_id,
    p_database_login_role,
    p_worker_kind,
    p_course_id,
    p_host_label
  )
  on conflict (worker_host_id) do nothing
  returning worker_host_id into v_worker_host_id;

  if v_worker_host_id is null then
    select host.worker_host_id
    into strict v_worker_host_id
    from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id;

    if exists (
      select 1
      from private.worker_hosts as host
      where host.worker_host_id = v_worker_host_id
        and (
          host.database_login_role <> p_database_login_role
          or host.worker_kind <> p_worker_kind
          or host.course_id is distinct from p_course_id
          or host.host_label <> p_host_label
        )
    ) then
      raise sqlstate 'PT409' using message = 'worker_registration_conflict';
    end if;
  end if;

  return v_worker_host_id;
end
$function$;

-- Existing instance workers predate offering-scoped routing. They may remain
-- unbound while an operator audits their owned instances, but all new
-- registrations require a course and every instance admission/claim path rejects an
-- unbound worker. This idempotent transition RPC refuses ambiguous ownership.
create function private.bind_instance_worker_offering(
  p_worker_host_id uuid,
  p_course_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_worker private.worker_hosts%rowtype;
begin
  if p_worker_host_id is null or p_course_id is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if not exists (select 1 from public.courses as course where course.id = p_course_id) then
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

  if v_worker.course_id = p_course_id then
    return v_worker.worker_host_id;
  end if;

  if v_worker.course_id is not null then
    raise sqlstate 'PT409' using message = 'worker_offering_binding_conflict';
  end if;

  if exists (
    select 1
    from private.assignment_instances as instance
    where instance.worker_host_id = p_worker_host_id
      and instance.course_id <> p_course_id
  ) then
    raise sqlstate 'PT409' using message = 'worker_owned_instance_scope_conflict';
  end if;

  update private.worker_hosts as host
  set course_id = p_course_id
  where host.worker_host_id = p_worker_host_id;

  return p_worker_host_id;
end
$function$;

create function private.register_worker_assignment_support(
  p_worker_host_id uuid,
  p_assignment_backend private.assignment_backend,
  p_assignment_version_range text,
  p_capabilities private.assignment_capability[] default '{}',
  p_labels jsonb default '{}'
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_range private.assignment_semver_range;
begin
  v_range := p_assignment_version_range::private.assignment_semver_range;

  if p_worker_host_id is null or p_assignment_backend is null
    or not private.valid_assignment_semver_range(v_range::text)
  then
    raise sqlstate 'PT400' using message = 'invalid_worker_support';
  end if;

  if not exists (
    select 1 from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id
      and host.status <> 'disabled'
  ) then
    raise sqlstate 'PT404' using message = 'worker_host_not_found';
  end if;

  insert into private.worker_assignment_support (
    worker_host_id,
    assignment_backend,
    assignment_version_range,
    capabilities,
    labels
  )
  values (
    p_worker_host_id,
    p_assignment_backend,
    v_range,
    coalesce(p_capabilities, '{}'),
    coalesce(p_labels, '{}')
  )
  on conflict (worker_host_id, assignment_backend, assignment_version_range) do update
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
  elsif v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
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
      last_seen_at = clock_timestamp()
  where host.worker_host_id = v_worker_host_id
    and host.status = 'active';

  if not found then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  return v_worker_host_id;
end
$function$;

comment on function private.start_worker_process(uuid) is
  'Install a host-local process fencing epoch. This is not a health lease: a newer epoch fences and may recover only that host''s in-flight work; per-operation leases remain authoritative.';

comment on table private.assignment_definitions is
  'Stable authored assignment identities within a reusable course definition.';
comment on table private.assignment_versions is
  'Immutable exact-SemVer assignment contracts. A version is not a content digest.';
comment on table private.assignment_version_subparts is
  'Immutable version-scoped interaction and scoring contracts.';
comment on table private.course_release_assignments is
  'Exact assignment-version mappings included in one compiler release.';
comment on table private.worker_hosts is
  'Operator-managed bindings between worker hosts, dedicated database login roles, and one offering per active instance worker; legacy unbound instance workers are denied new work until bound.';
comment on function private.current_worker_host_id() is
  'Resolve worker authority from session_user; caller-supplied host IDs are not accepted.';
