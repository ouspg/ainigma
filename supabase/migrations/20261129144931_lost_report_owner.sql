SET local check_function_bodies = off;

DROP FUNCTION "private"."report_assignment_instance_lost"(uuid, uuid, uuid);

CREATE OR REPLACE FUNCTION private.report_assignment_instance_lost (
  p_process_generation   uuid,
  p_instance_id          uuid,
  p_instance_incarnation uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts%rowtype;
  v_instance private.assignment_instances%rowtype;
begin
  if p_process_generation is null or p_instance_id is null or p_instance_incarnation is null
  then raise sqlstate 'PT400' using message = 'instance_loss_report_required'; end if;
  perform private.lock_learner(target.course_id, target.profile_id)
  from private.assignment_instances as target where target.instance_id = p_instance_id;
  v_host := private.require_worker_host('instance_worker', p_process_generation);
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.worker_host_id = v_host.worker_host_id
  for update;
  if not found then return false; end if;
  if v_instance.state = 'ready' then
    update private.assignment_instances as instance set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
  end if;
  return v_instance.state in ('provisioning', 'ready', 'cleanup_pending');
end
$function$;

ALTER FUNCTION "private"."report_assignment_instance_lost"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."report_assignment_instance_lost"(uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."report_assignment_instance_lost"(uuid, uuid, uuid) TO "ainigma_instance_worker";
