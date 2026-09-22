-- One learner-safe lifecycle for generated downloads and optional remote
-- instances. Output locators and worker error text remain private.
create function public.get_my_assignment_workspace_status(
  p_assignment_id uuid
)
returns table (
  assignment_id uuid,
  assignment_key text,
  assignment_version text,
  has_instance boolean,
  workspace_state public.assignment_workspace_state,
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
  v_assignment record;
  v_generation private.assignment_generations%rowtype;
  v_instance private.assignment_instances%rowtype;
  v_build_status private.assignment_generation_operation_status;
  v_provision_status private.assignment_generation_operation_status;
  v_workspace_state public.assignment_workspace_state;
  v_failure_code text;
begin
  select assignment.id,
         assignment.assignment_key,
         assignment.assignment_version_id,
         version.assignment_version,
         version.backend
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.availability = 'enabled'
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
   and version.backend in ('artifact', 'instance')
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id
    and course.status = 'published';

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  -- A pending replacement is what the learner is waiting for. Otherwise the
  -- current usable generation wins over historical terminal attempts.
  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.assignment_version_id = v_assignment.assignment_version_id
    and generation.backend = v_assignment.backend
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
      v_assignment.id,
      v_assignment.assignment_key::text,
      v_assignment.assignment_version::text,
      v_assignment.backend = 'instance',
      'not_started'::public.assignment_workspace_state,
      null::uuid,
      null::uuid,
      null::timestamptz,
      null::text,
      null::text;
    return;
  end if;

  select operation.status
  into v_build_status
  from private.assignment_generation_operations as operation
  where operation.generation_id = v_generation.generation_id
    and operation.operation_kind = 'build_assignment_artifact';

  if v_assignment.backend = 'artifact' then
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
    from private.assignment_instances as instance
    where instance.generation_id = v_generation.generation_id;

    select operation.status
    into v_provision_status
    from private.assignment_generation_operations as operation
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
    v_assignment.id,
    v_assignment.assignment_key::text,
    v_assignment.assignment_version::text,
    v_assignment.backend = 'instance',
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

comment on function public.get_my_assignment_workspace_status(uuid) is
  'Return the authenticated learner lifecycle for generated files and an optional remote instance without exposing worker errors.';
