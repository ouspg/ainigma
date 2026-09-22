SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.list_my_activity (
  p_before_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    event_id       bigint,
    offering_key   text,
    assignment_id  uuid,
    assignment_key text,
    activity_kind  private.learner_activity_kind,
    occurred_at    timestamp with time zone,
    is_cleared     boolean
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
    activity.assignment_id,
    generation.assignment_key::text,
    activity.event_kind,
    activity.occurred_at,
    activity.event_id <= coalesce(inbox.cleared_through_event_id, 0)
  from private.learner_activity_events as activity
  left join private.assignment_generations as generation
    on generation.generation_id = activity.generation_id
   and generation.profile_id = activity.profile_id
   and generation.assignment_id = activity.assignment_id
   and generation.course_id = activity.course_id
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
  ADD CONSTRAINT "learner_activity_events_repository_fkey" FOREIGN KEY (course_id, repository_profile_id) REFERENCES private.course_repository_provisioning(course_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_target_check"
    CHECK ((((event_kind = ANY (ARRAY['artifact_ready'::private.learner_activity_kind, 'vm_ready'::private.learner_activity_kind])) AND (assignment_id IS
    NOT NULL) AND (generation_id IS
    NOT NULL) AND (repository_profile_id IS NULL)) OR
    ((event_kind = 'repository_ready'::private.learner_activity_kind) AND (assignment_id IS NULL) AND (generation_id IS NULL) AND (repository_profile_id IS
    NOT NULL) AND (repository_profile_id = profile_id))));

CREATE UNIQUE INDEX learner_activity_events_repository_key ON private.learner_activity_events USING btree (course_id, repository_profile_id)
  WHERE (repository_profile_id IS NOT NULL);

CREATE TRIGGER course_repository_provisioning_record_ready_activity
  AFTER UPDATE OF state ON private.course_repository_provisioning
  FOR EACH ROW
  WHEN (((old.state <> 'ready'::private.repository_provisioning_state) AND (new.state = 'ready'::private.repository_provisioning_state)))
  EXECUTE FUNCTION private.record_ready_repository_activity();

COMMENT ON TABLE "private"."learner_activity_events" IS 'Immutable learner-visible readiness history. Each event kind has a constrained relational target; Broadcast is derived delivery only.';

REVOKE ALL ON FUNCTION "private"."build_course_repository_name"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."record_ready_repository_activity"() FROM PUBLIC;

