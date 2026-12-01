-- Offering-scoped staff operations for durable, audited deadline extensions.
-- Participant-facing APIs never receive a target profile or a mutable deadline.

create function public.extend_assignment_group_deadline(
  p_offering_route_key text,
  p_group_key text,
  p_new_deadline timestamptz,
  p_reason text,
  p_idempotency_key text,
  p_target_profile_id uuid default null
)
returns table (
  offering_key text,
  group_key text,
  target_profile_id uuid,
  effective_deadline timestamptz,
  event_id bigint,
  extended_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_group_key private.assignment_group_key;
  v_idempotency_key private.assignment_idempotency_key;
  v_offering_id uuid;
  v_group_id uuid;
  v_group_deadline timestamptz;
  v_old_extension timestamptz;
  v_previous_deadline timestamptz;
  v_effective_deadline timestamptz;
  v_event private.assignment_group_deadline_events%rowtype;
  v_membership_role private.offering_membership_role;
  v_membership_status private.offering_membership_status;
  v_instance record;
  v_cleanup_delay integer;
begin
  v_group_key := p_group_key::private.assignment_group_key;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  if p_new_deadline is null or p_new_deadline <= clock_timestamp() then
    raise sqlstate 'PT400' using message = 'deadline_must_be_in_the_future';
  end if;

  if p_reason is null
    or p_reason <> btrim(p_reason)
    or char_length(p_reason) not between 1 and 2000
  then
    raise sqlstate 'PT400' using message = 'invalid_deadline_extension_reason';
  end if;

  -- Lock in offering -> group order, matching membership and publication paths.
  select offering.id,
         group_row.id,
         group_row.submission_deadline
  into v_offering_id,
       v_group_id,
       v_group_deadline
  from public.offerings as offering
  join private.assignment_groups as group_row
    on group_row.offering_id = offering.id
   and group_row.group_key = v_group_key
  where offering.route_key = p_offering_route_key
  for no key update of offering, group_row;

  if v_offering_id is null
    or not private.has_offering_role(
      v_offering_id,
      array['owner', 'instructor']::private.offering_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  if p_target_profile_id is not null then
    select membership.role, membership.status
    into v_membership_role, v_membership_status
    from public.offering_memberships as membership
    where membership.offering_id = v_offering_id
      and membership.profile_id = p_target_profile_id
    for share;

    if v_membership_role is distinct from 'participant'
      or v_membership_status is distinct from 'active'
    then
      raise sqlstate 'PT404' using message = 'offering_not_found';
    end if;

    select extension_row.extended_until
    into v_old_extension
    from private.assignment_group_participant_extensions as extension_row
    where extension_row.assignment_group_id = v_group_id
      and extension_row.offering_id = v_offering_id
      and extension_row.profile_id = p_target_profile_id
    for update;
  end if;

  select event_row.*
  into v_event
  from private.assignment_group_deadline_events as event_row
  where event_row.assignment_group_id = v_group_id
    and event_row.offering_id = v_offering_id
    and event_row.actor_profile_id = v_actor_profile_id
    and event_row.idempotency_key = v_idempotency_key;

  if v_event.id is not null then
    if v_event.target_profile_id is distinct from p_target_profile_id
      or v_event.new_deadline <> p_new_deadline
      or v_event.reason <> p_reason
    then
      raise sqlstate 'PT409' using message = 'deadline_extension_idempotency_conflict';
    end if;

    return query
    select (select offering.offering_key::text from public.offerings as offering where offering.id = v_offering_id),
           v_group_key::text,
           v_event.target_profile_id,
           v_event.effective_deadline,
           v_event.id,
           v_event.created_at;
    return;
  end if;

  if p_target_profile_id is null then
    if v_group_deadline is not null and p_new_deadline <= v_group_deadline then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    v_previous_deadline := v_group_deadline;
    update private.assignment_groups as group_row
    set submission_deadline = p_new_deadline
    where group_row.id = v_group_id
      and group_row.offering_id = v_offering_id;
  else
    v_previous_deadline := case
      when v_group_deadline is null then v_old_extension
      when v_old_extension is null then v_group_deadline
      else greatest(v_group_deadline, v_old_extension)
    end;

    if v_old_extension is not null and p_new_deadline <= v_old_extension then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    insert into private.assignment_group_participant_extensions (
      assignment_group_id,
      offering_id,
      profile_id,
      extended_until
    )
    values (
      v_group_id,
      v_offering_id,
      p_target_profile_id,
      p_new_deadline
    )
    on conflict (assignment_group_id, profile_id) do update
    set extended_until = excluded.extended_until;
  end if;

  v_effective_deadline := private.effective_assignment_group_deadline(
    v_group_id,
    v_offering_id,
    p_target_profile_id
  );

  insert into private.assignment_group_deadline_events (
    assignment_group_id,
    offering_id,
    target_profile_id,
    previous_deadline,
    new_deadline,
    effective_deadline,
    actor_profile_id,
    idempotency_key,
    reason
  )
  values (
    v_group_id,
    v_offering_id,
    p_target_profile_id,
    v_previous_deadline,
    p_new_deadline,
    v_effective_deadline,
    v_actor_profile_id,
    v_idempotency_key,
    p_reason
  )
  returning * into v_event;

  -- Preserve one durable cleanup delivery per incarnation while moving its
  -- visibility to the earlier of the hard instance lifetime and extended deadline.
  for v_instance in
    select instance.instance_id, instance.expires_at,
      assignment.id as assignment_id, instance.profile_id
    from private.assignment_instances as instance
    join private.assignments as assignment
      on assignment.id = instance.assignment_id
     and assignment.offering_id = instance.offering_id
    where assignment.assignment_group_id = v_group_id
      and instance.offering_id = v_offering_id
      and instance.state = 'ready'
      and (p_target_profile_id is null or instance.profile_id = p_target_profile_id)
  loop
    v_cleanup_delay := greatest(1, ceil(extract(epoch from
      least(
        v_instance.expires_at,
        private.effective_assignment_deadline(
          v_instance.assignment_id, v_offering_id, v_instance.profile_id
        )
      ) - clock_timestamp()
    ))::integer);
    perform private.ensure_assignment_instance_cleanup(v_instance.instance_id, v_cleanup_delay);
  end loop;

  return query
  select (select offering.offering_key::text from public.offerings as offering where offering.id = v_offering_id),
         v_group_key::text,
         v_event.target_profile_id,
         v_event.effective_deadline,
         v_event.id,
         v_event.created_at;
end
$function$;

comment on function public.extend_assignment_group_deadline(text, text, timestamptz, text, text, uuid) is
  'Owner/instructor-only audited deadline extension; caller identity is derived from Auth.';
