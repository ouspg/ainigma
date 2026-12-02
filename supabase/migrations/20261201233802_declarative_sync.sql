SET local check_function_bodies = off;

DROP INDEX "private"."worker_assignment_support_backend_idx";

ALTER TABLE "private"."worker_assignment_support"
  DROP CONSTRAINT "worker_assignment_support_pkey";

ALTER TABLE "private"."worker_assignment_support"
  DROP CONSTRAINT "worker_assignment_support_range_check";

DROP FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer);

DROP FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb);

DROP FUNCTION "private"."valid_assignment_semver_range"(text);

DROP FUNCTION "private"."worker_supports_assignment_version"(uuid, uuid);

DROP FUNCTION "private"."assignment_version_satisfies_range"(private.assignment_semver, private.assignment_semver_range);

ALTER TABLE "private"."worker_assignment_support"
  DROP COLUMN "assignment_version_range";

DROP DOMAIN "private"."assignment_semver_range";

CREATE OR REPLACE FUNCTION private.assignment_version_compatible (
  p_version  private.assignment_semver,
  p_declared private.assignment_semver
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (((split_part((p_version)::text, '.'::text, 1))::numeric = (split_part((p_declared)::text, '.'::text, 1))::numeric) AND ((string_to_array((p_version)::text,
   '.'::text))::numeric[] <= (string_to_array((p_declared)::text, '.'::text))::numeric[]));
END;

CREATE OR REPLACE FUNCTION private.assignment_version_buildable (
  p_version_id uuid,
  p_buildable  jsonb
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (private.assignment_versions VERSION
              CROSS JOIN LATERAL jsonb_to_recordset(assignment_version_buildable.p_buildable) declared(track_key text, assignment_key text, VERSION text))
           WHERE
             ((version.id = assignment_version_buildable.p_version_id) AND (declared.track_key = (version.track_key)::text) AND (declared.assignment_key =
             (version.assignment_key)::text) AND private.assignment_version_compatible(version.assignment_version, (declared.version)::private.assignment_semver))))
  AS "exists";
END;

ALTER FUNCTION "private"."assignment_version_buildable"(uuid, jsonb) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."assignment_version_compatible"(private.assignment_semver, private.assignment_semver) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_next_assignment_work (
  p_process_generation uuid,
  p_operation_kind     text,
  p_lease_seconds      integer DEFAULT 300,
  p_buildable          jsonb   DEFAULT NULL::jsonb
)
  RETURNS TABLE (
    operation_id   uuid,
    operation_kind text,
    claim          jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts%rowtype;
  v_candidate record;
  v_claim jsonb;
begin
  if p_process_generation is null or p_operation_kind is null
    or p_operation_kind not in ('build_assignment_artifact', 'provision_instance', 'cleanup_instance')
    or not private.valid_worker_lease_seconds(p_lease_seconds)
    or (case when p_operation_kind = 'build_assignment_artifact'
      then not private.valid_assignment_buildable(p_buildable)
      else p_buildable is not null end) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_delivery_request';
  end if;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  if not found or v_host.status <> 'active'
    or (p_operation_kind = 'build_assignment_artifact' and v_host.worker_kind <> 'artifact_builder')
    or (p_operation_kind <> 'build_assignment_artifact' and v_host.worker_kind <> 'instance_worker') then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  for v_candidate in
    select operation.operation_id as id, operation.offering_id, operation.profile_id,
      operation.requested_at
    from private.assignment_generation_operations as operation
    join private.assignment_generations as generation using (generation_id)
    where p_operation_kind <> 'cleanup_instance'
      and operation.operation_kind::text = p_operation_kind
      and (operation.status = 'queued' or
        (operation.status = 'claimed' and (
          operation.lease_expires_at <= clock_timestamp()
          -- A new process generation on this *same host* fences its
          -- predecessor.  It may recover that predecessor's operation
          -- immediately; it never steals a live lease from another host.
          or (operation.worker_host_id = v_host.worker_host_id
              and operation.process_generation is distinct from p_process_generation)
        )))
      and generation.slot = 'pending' and generation.status = 'pending'
      and (
        p_operation_kind <> 'provision_instance'
        or generation.offering_id = v_host.offering_id
      )
      and private.worker_supports_assignment_version(v_host.worker_host_id, generation.assignment_version_id)
      and (
        p_operation_kind <> 'build_assignment_artifact'
        or private.assignment_version_buildable(generation.assignment_version_id, p_buildable)
      )
    union all
    select control.control_operation_id, control.offering_id, control.profile_id,
      control.requested_at
    from private.assignment_instance_control_operations as control
    join private.assignment_instances as instance
      on instance.instance_id = control.instance_id
     and instance.instance_incarnation = control.instance_incarnation
    where p_operation_kind = 'cleanup_instance' and instance.worker_host_id = v_host.worker_host_id
      and (control.status = 'queued' or
        (control.status = 'claimed' and (
          control.lease_expires_at <= clock_timestamp()
          or (control.worker_host_id = v_host.worker_host_id
              and control.process_generation is distinct from p_process_generation)
        )))
    order by requested_at, id
    limit 100
  loop
    begin
      -- A busy participant is skipped, not waited for: the loop takes participants in
      -- delivery order, not lock order, so it never waits for one while it
      -- may hold another.
      if not private.try_lock_participant(v_candidate.offering_id, v_candidate.profile_id) then
        continue;
      end if;
      -- A new process generation has already fenced its predecessor in the
      -- domain rows. Release only that predecessor's PGMQ visibility before
      -- reading, so recovery is immediate instead of waiting for the old
      -- visibility timeout. A lease belonging to another host is never
      -- released here.
      if p_operation_kind = 'cleanup_instance' then
        if exists (
          select 1
          from private.assignment_instance_control_operations as control
          where control.control_operation_id = v_candidate.id
            and control.status = 'claimed'
            and control.worker_host_id = v_host.worker_host_id
            and control.process_generation is distinct from p_process_generation
        ) then
          perform private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'release');
        end if;
      elsif exists (
        select 1
        from private.assignment_generation_operations as operation
        where operation.operation_id = v_candidate.id
          and operation.status = 'claimed'
          and operation.worker_host_id = v_host.worker_host_id
          and operation.process_generation is distinct from p_process_generation
      ) then
        perform private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'release');
      end if;
      if not private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'read', p_lease_seconds) then
        continue;
      end if;
      if p_operation_kind = 'build_assignment_artifact' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_artifact_build(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      elsif p_operation_kind = 'provision_instance' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_instance_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      else
        select to_jsonb(result) into v_claim
        from private.claim_assignment_instance_cleanup(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      end if;
      if v_claim is null then
        continue;
      end if;
      return query select v_candidate.id, p_operation_kind, v_claim;
      return;
    exception when sqlstate 'PT409' or sqlstate 'PT403' then
      -- Capacity/authorization may change between discovery and claim. The
      -- subtransaction rolls back visibility as well as partial reservations.
      continue;
    end;
  end loop;
end
$function$;

ALTER FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_assignment_artifact_build (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_artifact_ref    text,
  p_artifact_digest text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    slot              text,
    artifact_digest   text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_participant_states%rowtype;
  v_artifact private.assignment_generation_artifacts%rowtype;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_artifact_ref is null or p_artifact_digest is null
  then
    raise sqlstate 'PT400' using message = 'artifact_completion_request_required';
  end if;

  if p_artifact_ref <> btrim(p_artifact_ref)
    or char_length(p_artifact_ref) not between 1 and 2048
    or p_artifact_ref ~ '[[:cntrl:]]'
    or not private.valid_sha256_hex(p_artifact_digest)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
  end if;

  v_host := private.require_worker_host('artifact_builder');
  v_worker_host_id := v_host.worker_host_id;

  v_operation := private.lock_assignment_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.status = 'completed' then
    select artifact.*
    into v_artifact
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_operation.generation_id
      and artifact.profile_id = v_operation.profile_id
      and artifact.assignment_id = v_operation.assignment_id
      and artifact.offering_id = v_operation.offering_id;

    if not found
      or v_artifact.artifact_ref <> p_artifact_ref
      or v_artifact.artifact_digest <> p_artifact_digest
    then
      raise sqlstate 'PT409' using message = 'artifact_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_artifact.artifact_digest::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.assignment_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;

  if exists (
    select 1
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'artifact_already_committed';
  end if;

  if exists (
    select 1
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.subpart_type in ('generated_answer', 'shared_answer')
      and subpart.scoring_mode = 'automatic'
      and not exists (
        select 1
        from private.assignment_verifiers as verifier
        where verifier.assignment_version_id = subpart.assignment_version_id
          and verifier.subpart_id = subpart.id
          and verifier.subpart_key = subpart.subpart_key
          and (
            (
              subpart.verifier_kind = 'shared'
              and verifier.verifier_kind = 'shared'
              and verifier.generation_id is null
            )
            or (
              subpart.verifier_kind = 'generated'
              and verifier.verifier_kind = 'generated'
              and verifier.generation_id = v_generation.generation_id
              and verifier.profile_id = v_generation.profile_id
              and verifier.assignment_id = v_generation.assignment_id
              and verifier.offering_id = v_generation.offering_id
            )
          )
      )
  ) then
    raise sqlstate 'PT409' using message = 'assignment_verifiers_incomplete';
  end if;

  if v_generation.backend = 'artifact'
    and not exists (
      select 1
      from private.assignment_generation_outputs as output
      where output.generation_id = v_generation.generation_id
        and output.profile_id = v_generation.profile_id
        and output.assignment_id = v_generation.assignment_id
        and output.offering_id = v_generation.offering_id
        and output.output_kind = 'download'
    )
  then
    raise sqlstate 'PT409' using message = 'assignment_download_output_required';
  end if;

  insert into private.assignment_generation_artifacts (
    generation_id,
    profile_id,
    assignment_id,
    offering_id,
    operation_id,
    operation_kind,
    artifact_ref,
    artifact_digest
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.offering_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    p_artifact_ref,
    p_artifact_digest
  )
  returning * into v_artifact;

  if v_generation.backend = 'artifact' then
    update private.assignment_generations as generation
    set slot = null,
        status = 'superseded',
        superseded_at = clock_timestamp()
    where generation.profile_id = v_generation.profile_id
      and generation.assignment_id = v_generation.assignment_id
      and generation.slot = 'current';

    update private.assignment_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning generation.* into v_generation;
  end if;

  update private.assignment_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  if v_generation.backend = 'instance' then
    perform private.enqueue_assignment_operation(
      v_generation.generation_id,
      'provision_instance'
    );
  end if;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text,
         v_generation.slot::text,
         v_artifact.artifact_digest::text;
end
$function$;

CREATE OR REPLACE FUNCTION private.register_worker_assignment_support (
  p_worker_host_id     uuid,
  p_assignment_backend private.assignment_backend,
  p_capabilities       private.assignment_capability[] DEFAULT '{}'::private.assignment_capability[],
  p_labels             jsonb                           DEFAULT '{}'::jsonb
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_worker_host_id is null or p_assignment_backend is null then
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
    capabilities,
    labels
  )
  values (
    p_worker_host_id,
    p_assignment_backend,
    coalesce(p_capabilities, '{}'),
    coalesce(p_labels, '{}')
  )
  on conflict (worker_host_id, assignment_backend) do update
  set capabilities = excluded.capabilities,
      labels = excluded.labels;
end
$function$;

ALTER FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, private.assignment_capability[], jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_semver (
  p_value text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(
    p_value = pg_catalog.btrim(p_value)
    and pg_catalog.char_length(p_value) between 5 and 255
    and p_value ~ '^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$',
    false
  );
$function$;

CREATE OR REPLACE FUNCTION private.valid_assignment_buildable (
  p_buildable jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (jsonb_typeof(p_buildable) IS DISTINCT FROM 'array'::text) THEN false
             ELSE ((jsonb_array_length(p_buildable) >= 1) AND (jsonb_array_length(p_buildable) <= 256) AND (NOT (EXISTS ( SELECT 1
                FROM jsonb_array_elements(valid_assignment_buildable.p_buildable) declared(VALUE)
               WHERE
                 ((NOT private.jsonb_matches_object_shape(declared.value, '{"version": "string", "track_key": "string", "assignment_key": "string"}'::jsonb)) OR (NOT
                 private.valid_assignment_semver((declared.value ->> 'version'::text))))))))
         END
  AS "case";
END;

ALTER FUNCTION "private"."valid_assignment_buildable"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_supports_assignment_version (
  p_worker_host_id uuid,
  p_version_id     uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (private.assignment_versions VERSION
              JOIN private.worker_assignment_support SUPPORT
                ON
                (((support.worker_host_id = worker_supports_assignment_version.p_worker_host_id) AND (support.assignment_backend = version.backend) AND
                ((support.capabilities)::private.assignment_capability[] @> (version.required_capabilities)::private.assignment_capability[]) AND
                ((support.labels)::jsonb @> (version.required_labels)::jsonb))))
           WHERE (version.id = worker_supports_assignment_version.p_version_id)))
  AS "exists";
END;

ALTER FUNCTION "private"."worker_supports_assignment_version"(uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_pkey" PRIMARY KEY (worker_host_id, assignment_backend);

COMMENT ON FUNCTION "private"."assignment_version_compatible"(private.assignment_semver, private.assignment_semver) IS 'True when a build declared at the second version serves the first: same major, not newer.';

REVOKE ALL ON FUNCTION "private"."assignment_version_buildable"(uuid, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_version_compatible"(private.assignment_semver, private.assignment_semver) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer, jsonb) TO "ainigma_artifact_builder", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, private.assignment_capability[], jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, private.assignment_capability[], jsonb) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."valid_assignment_buildable"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_supports_assignment_version"(uuid, uuid) FROM PUBLIC;
