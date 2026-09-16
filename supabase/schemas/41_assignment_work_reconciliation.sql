-- A safety net for work that has not reached a VM. Workers own execution
-- recovery; this sweep restores delivery and eventually releases pending slots.
create function private.reconcile_assignment_generation_work(p_limit integer default 100)
returns integer
language plpgsql security definer set search_path = ''
as $function$
declare
  v_candidate record;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_deadline timestamptz;
  v_reason text;
  v_wait_seconds integer;
  v_processed integer := 0;
begin
  if p_limit is null or p_limit not between 1 and 1000 then
    raise sqlstate 'PT400' using message = 'invalid_generation_reconciliation_batch_size';
  end if;
  select capacity_wait_seconds into v_wait_seconds from private.assignment_vm_capacity where capacity_key;
  v_wait_seconds := coalesce(v_wait_seconds, 900);
  for v_candidate in
    select operation_id, course_id from private.assignment_generation_operations
    -- Healthy long-running claims must not occupy the entire bounded batch.
    where status = 'queued' or (status = 'claimed' and lease_expires_at <= clock_timestamp())
    order by requested_at, operation_id limit p_limit
  loop
    perform 1 from public.courses where id = v_candidate.course_id for update skip locked;
    if not found then continue; end if;
    select * into v_operation from private.assignment_generation_operations
    where operation_id = v_candidate.operation_id for update;
    if v_operation.status not in ('queued', 'claimed') then continue; end if;
    select * into strict v_generation from private.assignment_generations
    where generation_id = v_operation.generation_id for update;
    v_deadline := private.effective_assignment_deadline(v_generation.assignment_id, v_generation.course_id, v_generation.profile_id);
    v_reason := null;
    if v_generation.status <> 'pending' or v_generation.slot is distinct from 'pending' then
      v_reason := 'generation no longer pending';
    elsif not exists (select 1 from public.course_memberships
      where course_id = v_generation.course_id and profile_id = v_generation.profile_id
        and role = 'learner' and status = 'active') then
      v_reason := 'assignment membership revoked';
    elsif v_deadline is not null and v_deadline <= clock_timestamp() then
      v_reason := 'assignment deadline closed';
    elsif exists (select 1 from private.assignment_learner_states
      where profile_id = v_generation.profile_id and assignment_id = v_generation.assignment_id
        and generation_locked_at is not null) then
      v_reason := 'required_subparts_verified';
    elsif exists (select 1 from private.assignment_vm_instances where operation_id = v_operation.operation_id) then
      continue; -- Never discard a physical reservation or re-place an existing VM.
    elsif v_operation.status = 'queued'
      and v_operation.requested_at <= clock_timestamp() - make_interval(secs => v_wait_seconds) then
      v_reason := 'assignment queue wait expired';
    elsif v_operation.status = 'claimed' and v_operation.lease_expires_at <= clock_timestamp()
      and v_operation.attempt_count >= 3 then
      v_reason := 'assignment worker retry limit reached';
    end if;

    if v_reason is not null then
      update private.assignment_generations set slot = null, status = 'cancelled',
        cancelled_at = clock_timestamp(), terminal_reason = v_reason
      where generation_id = v_generation.generation_id and status = 'pending';
      update private.assignment_generation_operations set status = 'cancelled',
        cancelled_at = clock_timestamp(), terminal_reason = v_reason
      where generation_id = v_generation.generation_id and status in ('queued', 'claimed');
      update private.assignment_vm_instances set state = 'cleanup_pending',
        desired_state = 'cleanup_requested', observed_state = 'unknown', cleanup_state = 'pending',
        failure_reason = v_reason
      where generation_id = v_generation.generation_id
        and state in ('provisioning', 'running', 'unknown', 'stopping', 'cleanup_pending');
      v_processed := v_processed + 1;
      continue;
    end if;
    if v_operation.status = 'claimed' then
      if v_operation.lease_expires_at > clock_timestamp() then continue; end if;
      update private.assignment_generation_operations set status = 'queued', worker_host_id = null,
        process_generation = null, lease_token = null, lease_expires_at = null, claimed_at = null
      where operation_id = v_operation.operation_id;
    end if;
    if not private.assignment_queue_delivery(v_operation.operation_kind::text, v_operation.operation_id, 'exists') then
      perform private.send_work(v_operation.operation_kind::text, jsonb_build_object(
        'queue_message_schema_version', 1, 'operation_id', v_operation.operation_id));
      v_processed := v_processed + 1;
    end if;
  end loop;
  return v_processed;
end
$function$;

select cron.schedule('reconcile-assignment-generation-work', '* * * * *',
  $$select private.reconcile_assignment_generation_work()$$);
