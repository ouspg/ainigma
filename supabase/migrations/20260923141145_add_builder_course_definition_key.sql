SET local check_function_bodies = off;

DROP FUNCTION "private"."get_assignment_work_input"(uuid, uuid);

CREATE OR REPLACE FUNCTION private.get_assignment_work_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    input_schema_version  integer,
    generation_id         uuid,
    assignment_key        text,
    assignment_version    text,
    backend               text,
    source_ref            text,
    source_digest         text,
    image_ref             text,
    image_digest          text,
    course_definition_key text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.assignment_generation_operations%rowtype;
  v_host private.worker_hosts%rowtype;
begin
  perform private.lock_assignment_execution(operation.course_id, operation.profile_id, true)
  from private.assignment_generation_operations as operation where operation.operation_id = p_operation_id;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  select * into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id and operation.status = 'claimed'
    and operation.worker_host_id = v_host.worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_lease_token and operation.lease_expires_at > clock_timestamp()
    and v_host.status = 'active'
    and ((v_host.worker_kind = 'artifact_builder' and operation.operation_kind = 'build_assignment_artifact')
      or (v_host.worker_kind = 'instance_worker' and operation.operation_kind = 'provision_instance'));
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
  return query
  select 1, generation.generation_id, generation.assignment_key::text,
    version.assignment_version::text, generation.backend::text,
    case when v_host.worker_kind = 'artifact_builder' then release.artifact_ref end,
    case when v_host.worker_kind = 'artifact_builder' then release.course_release_digest end,
    case when v_host.worker_kind = 'instance_worker' then artifact.artifact_ref end,
    case when v_host.worker_kind = 'instance_worker' then artifact.artifact_digest end,
    generation.course_definition_key
  from private.assignment_generations as generation
  join private.assignment_versions as version on version.id = generation.assignment_version_id
  join private.course_definition_releases as release on release.id = generation.course_definition_release_id
  left join private.assignment_generation_artifacts as artifact on artifact.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and (
      v_host.worker_kind <> 'instance_worker'
      or generation.course_id = v_host.course_id
    )
    and private.worker_supports_assignment_version(v_host.worker_host_id, version.id);
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
end
$function$;

ALTER FUNCTION "private"."get_assignment_work_input"(uuid, uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."get_assignment_work_input"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."get_assignment_work_input"(uuid, uuid) TO "ainigma_artifact_builder", "ainigma_instance_worker";
