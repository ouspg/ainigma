SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.list_ready_task_instances (
  p_process_generation uuid
)
  RETURNS TABLE (
    instance_id          uuid,
    instance_incarnation uuid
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
  v_host := private.require_worker_host('instance_worker', p_process_generation);
  return query select instance.instance_id, instance.instance_incarnation
    from private.task_instances as instance
    where instance.worker_host_id = v_host.worker_host_id and instance.state = 'ready';
end
$function$;

ALTER FUNCTION "private"."list_ready_task_instances"(uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."list_ready_task_instances"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."list_ready_task_instances"(uuid) TO "ainigma_instance_worker";
