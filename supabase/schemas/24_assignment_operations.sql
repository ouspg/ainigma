-- Durable generation work ownership. Queue delivery is only a hint; these
-- rows, the learner-assignment lock, and the worker lease own authority.

-- Course membership transitions take this same lock. Always acquire it before
-- operation, learner-state, generation, or instance locks, then read authorization
-- again in a fresh statement. Cleanup is allowed after access is revoked.
create function private.lock_assignment_execution(
  p_course_id uuid,
  p_profile_id uuid,
  p_require_active boolean default true
)
returns void
language plpgsql
set search_path = ''
as $function$
begin
  if p_course_id is null then
    return;
  end if;
  perform 1 from public.courses where id = p_course_id for update;
  if p_require_active and not exists (
    select 1 from public.course_memberships
    where course_id = p_course_id and profile_id = p_profile_id
      and role = 'learner' and status = 'active'
  ) then
    raise sqlstate 'PT403' using message = 'assignment_membership_inactive';
  end if;
end
$function$;

create function private.assignment_version_satisfies_range(
  p_version private.assignment_semver,
  p_range private.assignment_semver_range
)
returns boolean
language plpgsql
immutable
strict
set search_path = ''
as $function$
declare
  v_version_core bigint[];
  v_range_core bigint[];
  v_token text;
  v_operator_match text[];
  v_operator text;
  v_range_version text;
  v_compare integer;
  v_upper_core bigint[];
begin
  if p_range = '*' then
    return true;
  end if;

  v_version_core := array[
    split_part(p_version::text, '.', 1)::bigint,
    split_part(p_version::text, '.', 2)::bigint,
    split_part(
      split_part(split_part(p_version::text, '.', 3), '-', 1),
      '+',
      1
    )::bigint
  ];

  foreach v_token in array pg_catalog.regexp_split_to_array(
    pg_catalog.btrim(p_range::text),
    '[[:space:]]+'
  ) loop
    v_operator_match := pg_catalog.regexp_match(v_token, '^(\^|~|>=|<=|>|<|=)');
    v_operator := coalesce(v_operator_match[1], '');
    v_range_version := pg_catalog.regexp_replace(
      v_token,
      '^(\^|~|>=|<=|>|<|=)?',
      ''
    );

    if not private.valid_assignment_semver(v_range_version) then
      return false;
    end if;

    if v_operator in ('', '=') then
      if p_version::text <> v_range_version then
        return false;
      end if;
      continue;
    end if;

    v_range_core := array[
      pg_catalog.split_part(v_range_version, '.', 1)::bigint,
      pg_catalog.split_part(v_range_version, '.', 2)::bigint,
      pg_catalog.split_part(
        pg_catalog.split_part(pg_catalog.split_part(v_range_version, '.', 3), '-', 1),
        '+',
        1
      )::bigint
    ];

    if v_version_core[1] < v_range_core[1]
      or (
        v_version_core[1] = v_range_core[1]
        and v_version_core[2] < v_range_core[2]
      )
      or (
        v_version_core[1] = v_range_core[1]
        and v_version_core[2] = v_range_core[2]
        and v_version_core[3] < v_range_core[3]
      )
    then
      v_compare := -1;
    elsif v_version_core = v_range_core then
      v_compare := 0;
    else
      v_compare := 1;
    end if;

    if v_operator = '>' and v_compare <= 0 then
      return false;
    elsif v_operator = '>=' and v_compare < 0 then
      return false;
    elsif v_operator = '<' and v_compare >= 0 then
      return false;
    elsif v_operator = '<=' and v_compare > 0 then
      return false;
    elsif v_operator in ('^', '~') then
      if v_compare < 0 then
        return false;
      end if;

      if v_operator = '^' then
        if v_range_core[1] > 0 then
          v_upper_core := array[v_range_core[1] + 1, 0, 0];
        elsif v_range_core[2] > 0 then
          v_upper_core := array[0, v_range_core[2] + 1, 0];
        else
          v_upper_core := array[0, 0, v_range_core[3] + 1];
        end if;
      else
        v_upper_core := array[v_range_core[1], v_range_core[2] + 1, 0];
      end if;

      if v_version_core[1] > v_upper_core[1]
        or (
          v_version_core[1] = v_upper_core[1]
          and v_version_core[2] > v_upper_core[2]
        )
        or (
          v_version_core[1] = v_upper_core[1]
          and v_version_core[2] = v_upper_core[2]
          and v_version_core[3] >= v_upper_core[3]
        )
      then
        return false;
      end if;
    end if;
  end loop;

  return true;
end
$function$;

create table private.assignment_generation_operations (
  operation_id uuid primary key default gen_random_uuid(),
  generation_id uuid not null,
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  operation_kind private.assignment_generation_operation_kind not null,
  status private.assignment_generation_operation_status not null default 'queued',
  worker_host_id uuid references private.worker_hosts (worker_host_id) on delete restrict,
  process_generation uuid,
  lease_token uuid,
  lease_expires_at timestamptz,
  attempt_count private.nonnegative_integer not null default 0,
  requested_at timestamptz not null default clock_timestamp(),
  claimed_at timestamptz,
  completed_at timestamptz,
  failed_at timestamptz,
  cancelled_at timestamptz,
  terminal_reason private.reason_text,
  constraint assignment_generation_operations_generation_fkey foreign key (
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) references private.assignment_generations (
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) on delete restrict,
  constraint assignment_generation_operations_identity_unique unique (
    operation_id,
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_kind
  ),
  constraint assignment_generation_operations_generation_kind_unique unique (
    generation_id,
    operation_kind
  ),
  constraint assignment_generation_operations_lifecycle_check check (
    (
      status = 'queued'
      and worker_host_id is null
      and process_generation is null
      and lease_token is null
      and lease_expires_at is null
      and claimed_at is null
      and completed_at is null
      and failed_at is null
      and cancelled_at is null
      and terminal_reason is null
    )
    or (
      status = 'claimed'
      and worker_host_id is not null
      and process_generation is not null
      and lease_token is not null
      and lease_expires_at is not null
      and claimed_at is not null
      and completed_at is null
      and failed_at is null
      and cancelled_at is null
      and terminal_reason is null
    )
    or (
      status = 'completed'
      and worker_host_id is not null
      and process_generation is not null
      and lease_token is not null
      and lease_expires_at is not null
      and claimed_at is not null
      and completed_at is not null
      and failed_at is null
      and cancelled_at is null
      and terminal_reason is null
    )
    or (
      status = 'failed'
      and worker_host_id is not null
      and process_generation is not null
      and lease_token is not null
      and lease_expires_at is not null
      and claimed_at is not null
      and completed_at is null
      and failed_at is not null
      and cancelled_at is null
      and terminal_reason is not null
    )
    or (
      status = 'cancelled'
      and completed_at is null
      and failed_at is null
      and cancelled_at is not null
      and terminal_reason is not null
      and (
        (
          worker_host_id is null
          and process_generation is null
          and lease_token is null
          and lease_expires_at is null
          and claimed_at is null
        )
        or (
          worker_host_id is not null
          and process_generation is not null
          and lease_token is not null
          and lease_expires_at is not null
          and claimed_at is not null
        )
      )
    )
  )
);

create index assignment_generation_operations_claim_idx
  on private.assignment_generation_operations (operation_kind, status, requested_at, operation_id);
create index assignment_generation_operations_worker_idx
  on private.assignment_generation_operations (worker_host_id, status, lease_expires_at);

create table private.assignment_generation_artifacts (
  generation_id uuid primary key,
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  operation_id uuid not null,
  operation_kind private.assignment_generation_operation_kind not null default 'build_assignment_artifact',
  artifact_ref text not null,
  artifact_digest text not null,
  committed_at timestamptz not null default clock_timestamp(),
  constraint assignment_generation_artifacts_operation_kind_check check (
    operation_kind = 'build_assignment_artifact'
  ),
  constraint assignment_generation_artifacts_ref_check check (
    artifact_ref = btrim(artifact_ref)
    and char_length(artifact_ref) between 1 and 2048
    and artifact_ref !~ '[[:cntrl:]]'
  ),
  constraint assignment_generation_artifacts_digest_check check (
    private.valid_sha256_hex(artifact_digest)
  ),
  constraint assignment_generation_artifacts_generation_fkey foreign key (
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) references private.assignment_generations (
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) on delete restrict,
  constraint assignment_generation_artifacts_operation_fkey foreign key (
    operation_id,
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_kind
  ) references private.assignment_generation_operations (
    operation_id,
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_kind
  ) on delete restrict
);

create index assignment_generation_artifacts_course_idx
  on private.assignment_generation_artifacts (course_id, assignment_id, committed_at desc);

create function private.enqueue_assignment_generation_operation(p_generation_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
begin
  return private.enqueue_assignment_operation(p_generation_id, 'build_assignment_artifact');
end
$function$;

-- The one fencing rule for a leased row: claimed by this host, in its current
-- process, under the presented token. NULL for an unclaimed row, so callers'
-- status and expiry checks still decide. One overload per leased table keeps
-- the argument typed, so a wrong row is a missing function, not a runtime error.
create function private.holds_worker_lease(
  p_host private.worker_hosts, p_leased private.assignment_generation_operations, p_lease_token uuid
)
returns boolean language sql immutable set search_path = ''
return p_leased.worker_host_id = p_host.worker_host_id
  and p_leased.process_generation = p_host.current_process_generation
  and p_leased.lease_token = p_lease_token;

-- Locks one operation for the rest of the transaction, so a worker call
-- validates and changes it without a concurrent claim in between.
create function private.lock_assignment_operation(p_operation_id uuid)
returns private.assignment_generation_operations
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_operation private.assignment_generation_operations;
begin
  select operation.* into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;
  return v_operation;
end
$function$;

create function private.enqueue_assignment_operation(
  p_generation_id uuid,
  p_operation_kind private.assignment_generation_operation_kind
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_generation private.assignment_generations%rowtype;
  v_operation_id uuid;
  v_assignment_version text;
  v_inserted boolean := false;
  v_queue text;
begin
  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = p_generation_id
    and generation.slot = 'pending'
    and generation.status = 'pending';

  if not found then
    raise sqlstate 'PT404' using message = 'pending_generation_not_found';
  end if;

  if p_operation_kind = 'build_assignment_artifact'
    and v_generation.backend not in ('artifact', 'instance')
  then
    raise sqlstate 'PT400' using message = 'artifact_operation_backend_mismatch';
  elsif p_operation_kind = 'provision_instance'
    and v_generation.backend <> 'instance'
  then
    raise sqlstate 'PT400' using message = 'instance_operation_backend_mismatch';
  end if;

  v_queue := case p_operation_kind
    when 'build_assignment_artifact' then 'build_assignment_artifact'
    when 'provision_instance' then 'provision_instance'
  end;

  select version.assignment_version::text
  into v_assignment_version
  from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id
    and version.assignment_definition_id = v_generation.assignment_definition_id
    and version.assignment_key = v_generation.assignment_key;

  insert into private.assignment_generation_operations (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_kind
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    p_operation_kind
  )
  on conflict (generation_id, operation_kind) do nothing
  returning operation_id into v_operation_id;

  if v_operation_id is null then
    select operation.operation_id
    into strict v_operation_id
    from private.assignment_generation_operations as operation
    where operation.generation_id = v_generation.generation_id
      and operation.operation_kind = p_operation_kind;
  else
    v_inserted := true;
  end if;

  if v_inserted then
    perform private.send_work(
      v_queue,
      pg_catalog.jsonb_build_object(
        'queue_message_schema_version', 1,
        'operation_id', v_operation_id,
        'generation_id', v_generation.generation_id,
        'assignment_id', v_generation.assignment_id,
        'assignment_version', v_assignment_version,
        'backend', v_generation.backend::text,
        'operation', p_operation_kind::text
      )
    );
  end if;

  return v_operation_id;
end
$function$;

comment on table private.assignment_generation_operations is
  'Fenced generation work operations; PGMQ delivery does not grant authority by itself.';
comment on table private.assignment_generation_artifacts is
  'Private artifact provenance committed before artifact generations are promoted or instance provisioning is admitted.';
comment on function private.assignment_version_satisfies_range(private.assignment_semver, private.assignment_semver_range) is
  'Evaluate the supported worker SemVer range against one exact assignment version.';
comment on function private.enqueue_assignment_generation_operation(uuid) is
  'Create one durable artifact-build operation and enqueue a versioned PGMQ envelope for a pending non-static generation.';
comment on function private.enqueue_assignment_operation(uuid, private.assignment_generation_operation_kind) is
  'Create one durable generation operation and enqueue its derived capability-specific PGMQ envelope.';
