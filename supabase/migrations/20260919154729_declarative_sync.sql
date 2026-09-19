SET local check_function_bodies = off;

DROP FUNCTION "private"."broadcast_learner_activity_change"(uuid, bigint);

CREATE OR REPLACE FUNCTION private.record_ready_assignment_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
  v_event_kind private.learner_activity_kind;
begin
  v_event_kind := case new.backend
    when 'artifact' then 'artifact_ready'::private.learner_activity_kind
    when 'vm' then 'vm_ready'::private.learner_activity_kind
  end;

  insert into private.learner_activity_events (
    profile_id,
    assignment_id,
    course_id,
    generation_id,
    event_kind,
    occurred_at
  )
  values (
    new.profile_id,
    new.assignment_id,
    new.course_id,
    new.generation_id,
    v_event_kind,
    new.ready_at
  )
  on conflict on constraint learner_activity_events_generation_key do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_learner_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

CREATE OR REPLACE FUNCTION private.send_learner_activity_broadcast (
  p_profile_id uuid,
  p_event_id   bigint
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
        raise warning 'best-effort learner activity broadcast failed for event %: %',
          p_event_id,
          sqlerrm;
    end;
  end loop;
end
$function$;

CREATE OR REPLACE FUNCTION public.clear_my_activity (
  p_through_event_id bigint
)
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_cleared_through_event_id bigint;
begin
  if p_through_event_id is null or p_through_event_id <= 0 then
    raise sqlstate 'PT400' using message = 'invalid_activity_cursor';
  end if;

  perform 1
  from private.learner_activity_events as activity
  where activity.profile_id = v_profile_id
    and activity.event_id = p_through_event_id;

  if not found then
    raise sqlstate 'PT404' using message = 'activity_not_found';
  end if;

  insert into private.learner_activity_inbox_states as inbox (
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
    perform private.send_learner_activity_broadcast(
      v_profile_id,
      v_cleared_through_event_id
    );
  else
    select inbox.cleared_through_event_id
    into strict v_cleared_through_event_id
    from private.learner_activity_inbox_states as inbox
    where inbox.profile_id = v_profile_id;
  end if;

  return v_cleared_through_event_id;
end
$function$;

REVOKE ALL ON FUNCTION "private"."send_learner_activity_broadcast"(uuid, bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."send_learner_activity_broadcast"(uuid, bigint) TO "ainigma_function_owner", "postgres";
