-- One participant-safe lifecycle for generated downloads and optional remote
-- instances. Output locators and worker error text remain private.
create function public.get_my_task_workspace_status(
  p_task_id uuid
)
returns table (
  task_id uuid,
  task_key text,
  task_version text,
  has_instance boolean,
  workspace_state public.task_workspace_state,
  generation_id uuid,
  instance_id uuid,
  requested_at timestamptz,
  failure_code text,
  support_reference text
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_task record;
  v_generation private.task_generations%rowtype;
  v_instance private.task_instances%rowtype;
  v_build_status private.task_generation_operation_status;
  v_provision_status private.task_generation_operation_status;
  v_workspace_state public.task_workspace_state;
  v_failure_code text;
begin
  select task.id,
         task.task_key,
         task.task_version_id,
         version.task_version,
         version.backend
  into v_task
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
   and task.availability = 'enabled'
  join private.task_versions as version
    on version.id = task.task_version_id
   and version.task_definition_id = task.task_definition_id
   and version.task_key = task.task_key
   and version.backend in ('artifact', 'instance')
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where task.id = p_task_id
    and offering.status = 'published';

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  -- A pending replacement is what the participant is waiting for. Otherwise the
  -- current usable generation wins over historical terminal attempts.
  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.task_id = v_task.id
    and generation.task_version_id = v_task.task_version_id
    and generation.backend = v_task.backend
  order by case generation.slot
      when 'pending' then 0
      when 'current' then 1
      else 2
    end,
    generation.requested_at desc,
    generation.generation_id desc
  limit 1;

  if not found then
    return query select
      v_task.id,
      v_task.task_key::text,
      v_task.task_version::text,
      v_task.backend = 'instance',
      'not_started'::public.task_workspace_state,
      null::uuid,
      null::uuid,
      null::timestamptz,
      null::text,
      null::text;
    return;
  end if;

  select operation.status
  into v_build_status
  from private.task_generation_operations as operation
  where operation.generation_id = v_generation.generation_id
    and operation.operation_kind = 'build_task_artifact';

  if v_task.backend = 'artifact' then
    if v_generation.status = 'ready' and v_generation.slot = 'current' then
      v_workspace_state := 'ready';
    elsif v_generation.status = 'failed' then
      v_workspace_state := 'failed';
      v_failure_code := 'artifact_build_failed';
    elsif v_generation.status in ('cancelled', 'superseded') then
      v_workspace_state := 'stopped';
    else
      v_workspace_state := 'building';
    end if;
  else
    select instance.*
    into v_instance
    from private.task_instances as instance
    where instance.generation_id = v_generation.generation_id;

    select operation.status
    into v_provision_status
    from private.task_generation_operations as operation
    where operation.generation_id = v_generation.generation_id
      and operation.operation_kind = 'provision_instance';

    if v_instance.state = 'ready' and v_instance.expires_at > statement_timestamp() then
      v_workspace_state := 'ready';
    elsif v_instance.state = 'cleanup_pending'
      or (v_instance.state = 'ready' and v_instance.expires_at <= statement_timestamp())
    then
      v_workspace_state := 'stopping';
    elsif v_instance.state = 'provisioning' or v_provision_status = 'claimed' then
      v_workspace_state := 'provisioning';
    elsif v_generation.status = 'failed' then
      v_workspace_state := 'failed';
      v_failure_code := case
        when v_provision_status = 'failed' then 'instance_provision_failed'
        when v_build_status = 'failed' then 'artifact_build_failed'
        else 'workspace_failed'
      end;
    elsif v_generation.status in ('cancelled', 'superseded')
      or v_instance.state = 'stopped'
      or v_generation.status = 'ready'
    then
      v_workspace_state := 'stopped';
    elsif v_provision_status = 'queued' or v_build_status = 'completed' then
      v_workspace_state := 'waiting_for_capacity';
    else
      v_workspace_state := 'building';
    end if;
  end if;

  return query select
    v_task.id,
    v_task.task_key::text,
    v_task.task_version::text,
    v_task.backend = 'instance',
    v_workspace_state,
    v_generation.generation_id,
    v_instance.instance_id,
    v_generation.requested_at,
    v_failure_code,
    case when v_workspace_state = 'failed'
      then v_generation.generation_id::text
      else null
    end;
end
$function$;

comment on function public.get_my_task_workspace_status(uuid) is
  'Return the authenticated participant lifecycle for generated files and an optional remote instance without exposing worker errors.';
