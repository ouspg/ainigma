SET local check_function_bodies = off;

CREATE TYPE "public"."assignment_lab_state" AS ENUM (
  'not_started',
  'building',
  'waiting_for_capacity',
  'provisioning',
  'ready',
  'stopping',
  'stopped',
  'failed'
);

CREATE OR REPLACE FUNCTION public.get_my_assignment_lab_status (
  p_assignment_id uuid
)
  RETURNS TABLE (
    assignment_id      uuid,
    assignment_key     text,
    assignment_version text,
    lab_state          public.assignment_lab_state,
    generation_id      uuid,
    instance_id        uuid,
    requested_at       timestamp with time zone,
    failure_code       text,
    support_reference  text
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_assignment record;
  v_generation private.assignment_generations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_build_status private.assignment_generation_operation_status;
  v_provision_status private.assignment_generation_operation_status;
  v_lab_state public.assignment_lab_state;
  v_failure_code text;
begin
  v_actor_profile_id := private.current_profile_id();

  select assignment.id,
         assignment.assignment_key,
         version.assignment_version
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.availability = 'enabled'
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
   and version.backend = 'vm'
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.backend = 'vm'
  order by generation.requested_at desc, generation.generation_id desc
  limit 1;

  if not found then
    return query select
      v_assignment.id,
      v_assignment.assignment_key::text,
      v_assignment.assignment_version::text,
      'not_started'::public.assignment_lab_state,
      null::uuid,
      null::uuid,
      null::timestamptz,
      null::text,
      null::text;
    return;
  end if;

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.generation_id = v_generation.generation_id;

  select operation.status
  into v_build_status
  from private.assignment_generation_operations as operation
  where operation.generation_id = v_generation.generation_id
    and operation.operation_kind = 'build_assignment_artifact';

  select operation.status
  into v_provision_status
  from private.assignment_generation_operations as operation
  where operation.generation_id = v_generation.generation_id
    and operation.operation_kind = 'provision_vm';

  if v_instance.state = 'ready' and v_instance.expires_at > clock_timestamp() then
    v_lab_state := 'ready';
  elsif v_instance.state = 'cleanup_pending'
    or (v_instance.state = 'ready' and v_instance.expires_at <= clock_timestamp())
  then
    v_lab_state := 'stopping';
  elsif v_instance.state = 'provisioning' or v_provision_status = 'claimed' then
    v_lab_state := 'provisioning';
  elsif v_generation.status = 'failed' then
    v_lab_state := 'failed';
    v_failure_code := case
      when v_provision_status = 'failed' then 'vm_provision_failed'
      when v_build_status = 'failed' then 'artifact_build_failed'
      else 'lab_failed'
    end;
  elsif v_generation.status in ('cancelled', 'superseded')
    or v_instance.state = 'stopped'
    or v_generation.status = 'ready'
  then
    v_lab_state := 'stopped';
  elsif v_provision_status = 'queued' or v_build_status = 'completed' then
    v_lab_state := 'waiting_for_capacity';
  else
    v_lab_state := 'building';
  end if;

  return query select
    v_assignment.id,
    v_assignment.assignment_key::text,
    v_assignment.assignment_version::text,
    v_lab_state,
    v_generation.generation_id,
    v_instance.instance_id,
    v_generation.requested_at,
    v_failure_code,
    case when v_lab_state = 'failed' then v_generation.generation_id::text else null end;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_lab_status"(uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_lab_status"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_lab_status"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_lab_status"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_lab_status"(uuid) TO "authenticated";

GRANT USAGE ON TYPE "public"."assignment_lab_state" TO "postgres";
