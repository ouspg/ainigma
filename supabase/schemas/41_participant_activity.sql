-- Durable participant activity is authoritative; Realtime Broadcast is only a
-- best-effort signal telling connected clients to refetch this state.

create type private.participant_activity_kind as enum (
  'artifact_ready',
  'instance_ready',
  'repository_ready',
  'offering_access_granted',
  'assignment_completed'
);

create table private.participant_activity_events (
  event_id bigint generated always as identity,
  profile_id uuid not null,
  assignment_id uuid,
  offering_id uuid not null,
  generation_id uuid,
  repository_profile_id uuid,
  event_kind private.participant_activity_kind not null,
  occurred_at timestamptz not null,
  created_at timestamptz not null default clock_timestamp(),
  offering_membership_event_id bigint,
  constraint participant_activity_events_pkey primary key (event_id),
  constraint participant_activity_events_generation_key unique (generation_id),
  constraint participant_activity_events_offering_membership_event_key unique (
    offering_membership_event_id
  ),
  constraint participant_activity_events_profile_event_key unique (profile_id, event_id),
  constraint participant_activity_events_generation_fkey foreign key (
    generation_id,
    profile_id,
    assignment_id,
    offering_id
  ) references private.assignment_generations (
    generation_id,
    profile_id,
    assignment_id,
    offering_id
  ) on delete restrict,
  constraint participant_activity_events_repository_fkey foreign key (
    offering_id,
    repository_profile_id
  ) references private.offering_repository_provisioning (
    offering_id,
    profile_id
  ) on delete restrict,
  constraint participant_activity_events_offering_membership_event_fkey foreign key (
    offering_membership_event_id,
    profile_id,
    offering_id
  ) references private.offering_membership_events (
    id,
    profile_id,
    offering_id
  ) on delete restrict,
  constraint participant_activity_events_assignment_fkey foreign key (assignment_id, offering_id)
    references private.assignments (id, offering_id) on delete restrict,
  constraint participant_activity_events_target_check check (
    (
      event_kind in ('artifact_ready', 'instance_ready')
      and assignment_id is not null
      and generation_id is not null
      and repository_profile_id is null
      and offering_membership_event_id is null
    )
    or (
      event_kind = 'repository_ready'
      and assignment_id is null
      and generation_id is null
      and repository_profile_id is not null
      and repository_profile_id = profile_id
      and offering_membership_event_id is null
    )
    or (
      event_kind = 'offering_access_granted'
      and assignment_id is null
      and generation_id is null
      and repository_profile_id is null
      and offering_membership_event_id is not null
    )
    or (
      event_kind = 'assignment_completed'
      and assignment_id is not null
      and generation_id is null
      and repository_profile_id is null
      and offering_membership_event_id is null
    )
  ),
  constraint participant_activity_events_time_check check (created_at >= occurred_at)
);

create unique index participant_activity_events_repository_key
on private.participant_activity_events (offering_id, repository_profile_id)
where repository_profile_id is not null;

create unique index participant_activity_events_assignment_completion_key
on private.participant_activity_events (profile_id, assignment_id)
where event_kind = 'assignment_completed';

create trigger participant_activity_events_immutable
before update or delete on private.participant_activity_events
for each row execute function private.reject_mutation();

create table private.participant_activity_inbox_states (
  profile_id uuid primary key references public.profiles (id) on delete restrict,
  cleared_through_event_id bigint not null,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint participant_activity_inbox_states_cursor_fkey foreign key (
    profile_id,
    cleared_through_event_id
  ) references private.participant_activity_events (
    profile_id,
    event_id
  ) on delete restrict
);

create trigger participant_activity_inbox_states_set_updated_at
before update on private.participant_activity_inbox_states
for each row execute function private.set_updated_at();

-- Broadcast failure must not roll back a successfully completed readiness operation.
-- The durable event remains available through the participant RPC after reconnect.
-- @owner postgres: only the schema installer can reach the Supabase-managed
-- Realtime schema. This adapter exposes no data and stays private.
create function private.send_participant_activity_broadcast(
  p_profile_id uuid,
  p_event_id bigint
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_auth_user_id uuid;
begin
  for v_auth_user_id in
    select link.auth_user_id
    from private.auth_user_links as link
    where link.profile_id = p_profile_id
    order by link.auth_user_id
  loop
    begin
      perform realtime.send(
        jsonb_build_object('event_id', p_event_id),
        'activity_changed',
        'user:' || v_auth_user_id::text,
        true
      );
    exception
      when others then
        raise warning 'best-effort participant activity broadcast failed for event %: %',
          p_event_id,
          sqlerrm;
    end;
  end loop;
end
$function$;

create function private.record_ready_assignment_activity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_id bigint;
  v_event_kind private.participant_activity_kind;
begin
  v_event_kind := case new.backend
    when 'artifact' then 'artifact_ready'::private.participant_activity_kind
    when 'instance' then 'instance_ready'::private.participant_activity_kind
  end;

  insert into private.participant_activity_events (
    profile_id,
    assignment_id,
    offering_id,
    generation_id,
    event_kind,
    occurred_at
  )
  values (
    new.profile_id,
    new.assignment_id,
    new.offering_id,
    new.generation_id,
    v_event_kind,
    new.ready_at
  )
  on conflict on constraint participant_activity_events_generation_key do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_participant_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

create trigger assignment_generations_record_ready_activity
after update of status on private.assignment_generations
for each row
when (
  old.status = 'pending'
  and new.status = 'ready'
  and new.backend in ('artifact', 'instance')
)
execute function private.record_ready_assignment_activity();

-- Record the first completed state after verified, reviewed, or bookmarked progress.
-- The unique index makes retries and later reviews idempotent.
create function private.record_completed_assignment_activity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_id bigint;
  v_required_total integer;
  v_required_completed integer;
begin
  select count(*) filter (where score.is_required),
         count(*) filter (where score.is_required and score.completed)
  into v_required_total, v_required_completed
  from private.assignment_subpart_scores(new.profile_id, new.offering_id, new.assignment_id) as score;

  if v_required_total = 0 or v_required_completed <> v_required_total then
    return new;
  end if;

  insert into private.participant_activity_events (
    profile_id, assignment_id, offering_id, event_kind, occurred_at
  ) values (
    new.profile_id, new.assignment_id, new.offering_id,
    'assignment_completed', clock_timestamp()
  )
  on conflict (profile_id, assignment_id)
    where event_kind = 'assignment_completed' do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_participant_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

create trigger assignment_subpart_progress_record_completed_activity
after insert or update on private.assignment_subpart_progress
for each row execute function private.record_completed_assignment_activity();

create trigger assignment_bookmarks_record_completed_activity
after insert or update on private.assignment_bookmarks
for each row execute function private.record_completed_assignment_activity();

create function private.record_ready_repository_activity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_id bigint;
begin
  insert into private.participant_activity_events (
    profile_id,
    offering_id,
    repository_profile_id,
    event_kind,
    occurred_at
  )
  values (
    new.profile_id,
    new.offering_id,
    new.profile_id,
    'repository_ready',
    new.updated_at
  )
  on conflict (offering_id, repository_profile_id)
    where repository_profile_id is not null
    do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_participant_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

create trigger offering_repository_provisioning_record_ready_activity
after update of state on private.offering_repository_provisioning
for each row
when (old.state <> 'ready' and new.state = 'ready')
execute function private.record_ready_repository_activity();

create function private.record_offering_access_granted_activity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_id bigint;
begin
  insert into private.participant_activity_events (
    profile_id,
    offering_id,
    event_kind,
    occurred_at,
    offering_membership_event_id
  )
  values (
    new.profile_id,
    new.offering_id,
    'offering_access_granted',
    new.created_at,
    new.id
  )
  on conflict on constraint participant_activity_events_offering_membership_event_key do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_participant_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

create trigger offering_membership_events_record_access_granted_activity
after insert on private.offering_membership_events
for each row
when (
  new.new_role = 'participant'
  and new.new_status = 'active'
  and (new.previous_status is null or new.previous_status <> 'active')
)
execute function private.record_offering_access_granted_activity();

create function public.list_my_activity(
  p_before_event_id bigint default null,
  p_limit integer default 50
)
returns table (
  event_id bigint,
  offering_key text,
  track_key text,
  assignment_id uuid,
  assignment_key text,
  activity_kind private.participant_activity_kind,
  occurred_at timestamptz,
  is_cleared boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
begin
  if p_limit is null or p_limit not between 1 and 100 then
    raise sqlstate 'PT400' using message = 'invalid_activity_page_size';
  end if;

  if p_before_event_id is not null and p_before_event_id <= 0 then
    raise sqlstate 'PT400' using message = 'invalid_activity_cursor';
  end if;

  return query
  select
    activity.event_id,
    offering.offering_key::text,
    offering.track_key::text,
    activity.assignment_id,
    assignment.assignment_key::text,
    activity.event_kind,
    activity.occurred_at,
    activity.event_id <= coalesce(inbox.cleared_through_event_id, 0)
  from private.participant_activity_events as activity
  left join private.assignment_generations as generation
    on generation.generation_id = activity.generation_id
   and generation.profile_id = activity.profile_id
   and generation.assignment_id = activity.assignment_id
   and generation.offering_id = activity.offering_id
  left join private.assignments as assignment
    on assignment.id = activity.assignment_id
   and assignment.offering_id = activity.offering_id
  join public.offerings as offering
    on offering.id = activity.offering_id
  join private.active_participants as membership
    on membership.offering_id = activity.offering_id
   and membership.profile_id = activity.profile_id
  left join private.participant_activity_inbox_states as inbox
    on inbox.profile_id = activity.profile_id
  where activity.profile_id = v_profile_id
    and (p_before_event_id is null or activity.event_id < p_before_event_id)
  order by activity.event_id desc
  limit p_limit;
end
$function$;

create function public.clear_my_activity(p_through_event_id bigint)
returns bigint
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_cleared_through_event_id bigint;
begin
  if p_through_event_id is null or p_through_event_id <= 0 then
    raise sqlstate 'PT400' using message = 'invalid_activity_cursor';
  end if;

  perform 1
  from private.participant_activity_events as activity
  where activity.profile_id = v_profile_id
    and activity.event_id = p_through_event_id;

  if not found then
    raise sqlstate 'PT404' using message = 'activity_not_found';
  end if;

  insert into private.participant_activity_inbox_states as inbox (
    profile_id,
    cleared_through_event_id
  )
  values (v_profile_id, p_through_event_id)
  on conflict (profile_id) do update
  set cleared_through_event_id = greatest(
    inbox.cleared_through_event_id,
    excluded.cleared_through_event_id
  )
  where inbox.cleared_through_event_id < excluded.cleared_through_event_id
  returning inbox.cleared_through_event_id into v_cleared_through_event_id;

  if found then
    perform private.send_participant_activity_broadcast(
      v_profile_id,
      v_cleared_through_event_id
    );
  else
    select inbox.cleared_through_event_id
    into strict v_cleared_through_event_id
    from private.participant_activity_inbox_states as inbox
    where inbox.profile_id = v_profile_id;
  end if;

  return v_cleared_through_event_id;
end
$function$;

comment on table private.participant_activity_events is
  'Immutable participant-visible offering and readiness history. Each event kind has a constrained relational target; Broadcast is derived delivery only.';
comment on table private.participant_activity_inbox_states is
  'One monotonic per-profile cursor hiding recent notifications without deleting activity history.';
comment on function public.list_my_activity(bigint, integer) is
  'Return one bounded keyset page of the authenticated participant activity history.';
comment on function public.clear_my_activity(bigint) is
  'Advance the authenticated participant clear cursor through one owned activity event.';
