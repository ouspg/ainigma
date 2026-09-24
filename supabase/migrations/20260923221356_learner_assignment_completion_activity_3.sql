SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.list_my_activity (
  p_before_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    event_id              bigint,
    offering_key          text,
    course_definition_key text,
    assignment_id         uuid,
    assignment_key        text,
    activity_kind         private.learner_activity_kind,
    occurred_at           timestamp with time zone,
    is_cleared            boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
    course.offering_key,
    course.course_definition_key,
    activity.assignment_id,
    coalesce(generation.assignment_key, assignment.assignment_key)::text,
    activity.event_kind,
    activity.occurred_at,
    activity.event_id <= coalesce(inbox.cleared_through_event_id, 0)
  from private.learner_activity_events as activity
  left join private.assignment_generations as generation
    on generation.generation_id = activity.generation_id
   and generation.profile_id = activity.profile_id
   and generation.assignment_id = activity.assignment_id
   and generation.course_id = activity.course_id
  left join private.assignments as assignment
    on assignment.id = activity.assignment_id
   and assignment.course_id = activity.course_id
  join public.courses as course
    on course.id = activity.course_id
  join public.course_memberships as membership
    on membership.course_id = activity.course_id
   and membership.profile_id = activity.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  left join private.learner_activity_inbox_states as inbox
    on inbox.profile_id = activity.profile_id
  where activity.profile_id = v_profile_id
    and (p_before_event_id is null or activity.event_id < p_before_event_id)
  order by activity.event_id desc
  limit p_limit;
end
$function$;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_assignment_fkey" FOREIGN KEY (assignment_id, course_id) REFERENCES private.assignments(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_target_check"
    CHECK ((((event_kind = ANY (ARRAY['artifact_ready'::private.learner_activity_kind, 'instance_ready'::private.learner_activity_kind])) AND (assignment_id IS
    NOT NULL) AND (generation_id IS
    NOT NULL) AND (repository_profile_id IS NULL) AND (course_membership_event_id IS NULL)) OR
    ((event_kind = 'repository_ready'::private.learner_activity_kind) AND (assignment_id IS NULL) AND (generation_id IS NULL) AND (repository_profile_id IS
    NOT NULL) AND (repository_profile_id = profile_id) AND (course_membership_event_id IS NULL)) OR
    ((event_kind = 'course_access_granted'::private.learner_activity_kind) AND (assignment_id IS NULL) AND (generation_id IS NULL) AND (repository_profile_id IS NULL) AND
    (course_membership_event_id IS NOT NULL)) OR ((event_kind = 'assignment_completed'::private.learner_activity_kind) AND (assignment_id IS
    NOT NULL) AND (generation_id IS NULL) AND (repository_profile_id IS NULL) AND (course_membership_event_id IS NULL))));

CREATE UNIQUE INDEX learner_activity_events_assignment_completion_key ON private.learner_activity_events USING btree (profile_id, assignment_id)
  WHERE (event_kind = 'assignment_completed'::private.learner_activity_kind);

CREATE TRIGGER assignment_bookmarks_record_completed_activity
  AFTER INSERT OR UPDATE ON private.assignment_bookmarks
  FOR EACH ROW
  EXECUTE FUNCTION private.record_completed_assignment_activity();

CREATE TRIGGER assignment_subpart_progress_record_completed_activity
  AFTER INSERT OR UPDATE ON private.assignment_subpart_progress
  FOR EACH ROW
  EXECUTE FUNCTION private.record_completed_assignment_activity();

REVOKE ALL ON FUNCTION "private"."record_completed_assignment_activity"() FROM PUBLIC;

