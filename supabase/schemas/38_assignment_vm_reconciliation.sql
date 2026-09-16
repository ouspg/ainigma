-- Bounded maintenance for VM reservations. Reconciliation never creates a
-- resource or promotes a generation; it only fences stale execution, cancels
-- abandoned candidates, and ensures that cleanup intent reaches a worker.

create function private.reconcile_assignment_vm_instances(
  p_limit integer default 100
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_limit integer;
  v_now timestamptz;
  v_processed integer := 0;
  v_cleanup_required boolean;
  v_access_revoked boolean;
  v_deadline timestamptz;
  v_reason text;
  v_pending_generation_id uuid;
  v_control_kind private.assignment_vm_control_kind;
  v_successor_generation_id uuid;
  v_reconcile_key private.assignment_idempotency_key;
  v_instance private.assignment_vm_instances%rowtype;
  v_open_control private.assignment_vm_control_operations%rowtype;
  v_latest_control private.assignment_vm_control_operations%rowtype;
  v_new_control private.assignment_vm_control_operations%rowtype;
begin
  v_limit := coalesce(p_limit, 100);
  if v_limit < 1 or v_limit > 1000 then
    raise sqlstate 'PT400' using message = 'invalid_vm_reconciliation_batch_size';
  end if;

  v_now := clock_timestamp();

  for v_instance in
    select instance.*
    from private.assignment_vm_instances as instance
    where (
      (instance.state in ('provisioning', 'running', 'unknown') and not exists (
        select 1 from public.course_memberships as membership
        where membership.course_id = instance.course_id
          and membership.profile_id = instance.profile_id
          and membership.role = 'learner' and membership.status = 'active'
      ))
      or
      (
        instance.state = 'provisioning'
        and (
          instance.provisioning_deadline_at <= v_now
          or instance.expires_at <= v_now
        )
      )
      or (
        instance.state in ('running', 'unknown')
        and instance.expires_at <= v_now
      )
      or (
        instance.state in ('stopping', 'cleanup_pending')
        and instance.cleanup_state = 'pending'
      )
      or (
        instance.state = 'running'
        and coalesce(
          instance.last_heartbeat_at,
          instance.ready_at,
          instance.created_at
        ) <= v_now - interval '5 minutes'
      )
    )
    order by instance.expires_at, instance.created_at, instance.instance_id
    limit v_limit
  loop
    -- Membership transitions and worker RPCs lock the course first. Re-read
    -- the instance after acquiring it; a candidate may have changed meanwhile.
    perform 1 from public.courses where id = v_instance.course_id
    for update skip locked;
    if not found then
      continue;
    end if;
    select instance.* into v_instance
    from private.assignment_vm_instances as instance
    where instance.instance_id = v_instance.instance_id
    for update;

    v_access_revoked := not exists (
      select 1 from public.course_memberships as membership
      where membership.course_id = v_instance.course_id
        and membership.profile_id = v_instance.profile_id
        and membership.role = 'learner' and membership.status = 'active'
    );
    v_cleanup_required :=
      (v_access_revoked and v_instance.state in ('provisioning', 'running', 'unknown')) or
      (
        v_instance.state = 'provisioning'
        and (
          v_instance.provisioning_deadline_at <= v_now
          or v_instance.expires_at <= v_now
        )
      )
      or (
        v_instance.state in ('running', 'unknown')
        and v_instance.expires_at <= v_now
      )
      or (
        v_instance.state in ('stopping', 'cleanup_pending')
        and v_instance.cleanup_state = 'pending'
      );

    if v_cleanup_required then
      v_deadline := private.effective_assignment_deadline(
        v_instance.assignment_id,
        v_instance.course_id,
        v_instance.profile_id
      );

      if v_access_revoked then
        v_reason := 'assignment membership revoked';
        perform private.cancel_assignment_vm_generation(v_instance.generation_id, v_reason);
      elsif v_instance.state = 'provisioning'
        and (
          v_instance.provisioning_deadline_at <= v_now
          or v_instance.expires_at <= v_now
        )
      then
        v_reason := 'vm provisioning expired';
        perform private.cancel_assignment_vm_generation(
          v_instance.generation_id,
          v_reason
        );
      elsif v_instance.state in ('running', 'unknown')
        and v_instance.expires_at <= v_now
      then
        v_reason := 'vm execution window expired';
      else
        v_reason := 'vm cleanup remains unconfirmed';
      end if;

      -- A closed submission deadline abandons only the pending generation
      -- belonging to this instance. Other assignments for the same learner
      -- remain independent and are not cancelled by this sweep.
      if v_access_revoked or (v_deadline is not null and v_deadline <= v_now) then
        for v_pending_generation_id in
          select generation.generation_id
          from private.assignment_generations as generation
          where generation.profile_id = v_instance.profile_id
            and generation.assignment_id = v_instance.assignment_id
            and generation.course_id = v_instance.course_id
            and generation.slot = 'pending'
          for update
        loop
          perform private.cancel_assignment_vm_generation(
            v_pending_generation_id,
            case when v_access_revoked then 'assignment membership revoked' else 'assignment deadline closed' end
          );
        end loop;
      end if;

      update private.assignment_vm_instances as instance
      set state = 'cleanup_pending',
          desired_state = 'cleanup_requested',
          observed_state = 'unknown',
          cleanup_state = 'pending',
          failure_reason = coalesce(instance.failure_reason, v_reason)
      where instance.instance_id = v_instance.instance_id
        and instance.instance_incarnation = v_instance.instance_incarnation;

      select control.*
      into v_open_control
      from private.assignment_vm_control_operations as control
      where control.instance_id = v_instance.instance_id
        and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed')
      order by control.requested_at desc, control.control_operation_id desc
      limit 1
      for update;

      if found then
        if (
          v_open_control.status = 'queued'
          and (
            v_open_control.last_enqueued_at is null
            or v_open_control.last_enqueued_at <= v_now - interval '5 minutes'
          )
        )
          or (
            v_open_control.status = 'claimed'
            and v_open_control.lease_expires_at <= v_now
            and (
              v_open_control.last_enqueued_at is null
              or v_open_control.last_enqueued_at <= v_now - interval '5 minutes'
            )
          )
        then
          perform private.send_work(
            'cleanup_vm',
            pg_catalog.jsonb_build_object(
              'queue_message_schema_version', 1,
              'control_operation_id', v_open_control.control_operation_id,
              'instance_id', v_open_control.instance_id,
              'instance_incarnation', v_open_control.instance_incarnation,
              'operation', 'cleanup_vm'
            )
          );
          update private.assignment_vm_control_operations as control
          set last_enqueued_at = v_now
          where control.control_operation_id = v_open_control.control_operation_id;
        end if;
      else
        -- A failed cleanup is retried with a new durable control operation.
        -- A failed restart retains its pending successor; a stop or a
        -- deadline-closed successor becomes a dominating stop retry.
        select control.*
        into v_latest_control
        from private.assignment_vm_control_operations as control
        where control.instance_id = v_instance.instance_id
          and control.instance_incarnation = v_instance.instance_incarnation
        order by control.requested_at desc, control.control_operation_id desc
        limit 1
        for update;

        v_control_kind := 'stop';
        v_successor_generation_id := null;
        if found
          and v_latest_control.control_kind = 'restart'
          and v_latest_control.successor_generation_id is not null
          and (v_deadline is null or v_deadline > v_now)
          and exists (
            select 1
            from private.assignment_generations as successor
            where successor.generation_id = v_latest_control.successor_generation_id
              and successor.slot = 'pending'
              and successor.status = 'pending'
          )
        then
          v_control_kind := 'restart';
          v_successor_generation_id := v_latest_control.successor_generation_id;
        elsif found
          and v_latest_control.successor_generation_id is not null
          and exists (
            select 1
            from private.assignment_generations as successor
            where successor.generation_id = v_latest_control.successor_generation_id
              and successor.slot = 'pending'
              and successor.status = 'pending'
          )
          and v_deadline is not null
          and v_deadline <= v_now
        then
          perform private.cancel_assignment_vm_generation(
            v_latest_control.successor_generation_id,
            'assignment deadline closed'
          );
        end if;

        v_reconcile_key := (
          'reconcile-' || v_instance.instance_id::text || '-' ||
          v_instance.instance_incarnation::text || '-' ||
          coalesce(v_latest_control.control_operation_id::text, 'initial')
        )::private.assignment_idempotency_key;

        insert into private.assignment_vm_control_operations (
          generation_id,
          profile_id,
          assignment_id,
          course_id,
          instance_id,
          instance_incarnation,
          control_kind,
          status,
          successor_generation_id,
          request_idempotency_key
        )
        values (
          v_instance.generation_id,
          v_instance.profile_id,
          v_instance.assignment_id,
          v_instance.course_id,
          v_instance.instance_id,
          v_instance.instance_incarnation,
          v_control_kind,
          'queued',
          v_successor_generation_id,
          v_reconcile_key
        )
        on conflict (profile_id, request_idempotency_key) do nothing
        returning * into v_new_control;

        if not found then
          select control.*
          into strict v_new_control
          from private.assignment_vm_control_operations as control
          where control.profile_id = v_instance.profile_id
            and control.request_idempotency_key = v_reconcile_key
          for update;
        end if;

        perform private.send_work(
          'cleanup_vm',
          pg_catalog.jsonb_build_object(
            'queue_message_schema_version', 1,
            'control_operation_id', v_new_control.control_operation_id,
            'instance_id', v_new_control.instance_id,
            'instance_incarnation', v_new_control.instance_incarnation,
            'operation', 'cleanup_vm'
          )
        );
        update private.assignment_vm_control_operations as control
        set last_enqueued_at = v_now
        where control.control_operation_id = v_new_control.control_operation_id;
      end if;

      v_processed := v_processed + 1;
    elsif v_instance.state = 'running'
      and coalesce(
        v_instance.last_heartbeat_at,
        v_instance.ready_at,
        v_instance.created_at
      ) <= v_now - interval '5 minutes'
    then
      -- A missed heartbeat changes only the observation. The reservation
      -- remains held and no replacement is admitted until explicit expiry
      -- or confirmed cleanup.
      update private.assignment_vm_instances as instance
      set state = 'unknown',
          observed_state = 'unknown'
      where instance.instance_id = v_instance.instance_id
        and instance.instance_incarnation = v_instance.instance_incarnation;
      v_processed := v_processed + 1;
    end if;
  end loop;

  return v_processed;
end
$function$;

comment on function private.reconcile_assignment_vm_instances(integer) is
  'Bounded VM maintenance sweep for expired execution, stale observations, missing cleanup deliveries, and unconfirmed cleanup.';

select cron.schedule(
  'reconcile-assignment-vm-instances',
  '*/5 * * * *',
  $$select private.reconcile_assignment_vm_instances()$$
);

-- Access revocation fences pending work synchronously. Cleanup intent is
-- durable even if no worker is online; the regular sweep delivers/retries it.
create function private.revoke_assignment_execution()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if old.role = 'learner' and old.status = 'active'
    and (new.role <> 'learner' or new.status <> 'active')
  then
    perform private.lock_assignment_execution(new.course_id, new.profile_id, false);
    with cancelled as (
      update private.assignment_generations as generation
      set slot = null, status = 'cancelled', cancelled_at = clock_timestamp(),
          terminal_reason = 'assignment membership revoked'
      where generation.course_id = new.course_id
        and generation.profile_id = new.profile_id
        and generation.slot = 'pending'
      returning generation.generation_id
    )
    update private.assignment_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(),
        terminal_reason = 'assignment membership revoked'
    where operation.generation_id in (select generation_id from cancelled)
      and operation.status in ('queued', 'claimed');

    update private.assignment_vm_instances as instance
    set state = 'cleanup_pending', desired_state = 'cleanup_requested',
        observed_state = 'unknown', cleanup_state = 'pending',
        failure_reason = 'assignment membership revoked'
    where instance.course_id = new.course_id and instance.profile_id = new.profile_id
      and instance.state in ('provisioning', 'running', 'unknown', 'stopping', 'cleanup_pending');
  end if;
  return new;
end
$function$;

create trigger course_memberships_revoke_assignment_execution
after update of role, status on public.course_memberships
for each row execute function private.revoke_assignment_execution();
