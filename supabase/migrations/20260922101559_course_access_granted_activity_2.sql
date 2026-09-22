SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.record_course_access_granted_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
begin
  insert into private.learner_activity_events (
    profile_id,
    course_id,
    event_kind,
    occurred_at,
    course_membership_event_id
  )
  values (
    new.profile_id,
    new.course_id,
    'course_access_granted',
    new.created_at,
    new.id
  )
  on conflict on constraint learner_activity_events_course_membership_event_key do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_learner_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_course_access_granted_activity"() OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."course_membership_events"
  ADD CONSTRAINT "course_membership_events_activity_target_key" UNIQUE (id, profile_id, course_id);

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_course_membership_event_fkey" FOREIGN KEY (course_membership_event_id, profile_id, course_id)
    REFERENCES private.course_membership_events(id, profile_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_course_membership_event_key" UNIQUE (course_membership_event_id);

