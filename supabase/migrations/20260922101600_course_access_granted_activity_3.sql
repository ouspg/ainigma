SET local check_function_bodies = off;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_target_check"
    CHECK ((((event_kind = ANY (ARRAY['artifact_ready'::private.learner_activity_kind, 'vm_ready'::private.learner_activity_kind])) AND (assignment_id IS
    NOT NULL) AND (generation_id IS
    NOT NULL) AND (repository_profile_id IS NULL) AND (course_membership_event_id IS NULL)) OR
    ((event_kind = 'repository_ready'::private.learner_activity_kind) AND (assignment_id IS NULL) AND (generation_id IS NULL) AND (repository_profile_id IS
    NOT NULL) AND (repository_profile_id = profile_id) AND (course_membership_event_id IS NULL)) OR
    ((event_kind = 'course_access_granted'::private.learner_activity_kind) AND (assignment_id IS NULL) AND (generation_id IS NULL) AND (repository_profile_id IS NULL) AND
    (course_membership_event_id IS NOT NULL))));

CREATE TRIGGER course_membership_events_record_access_granted_activity
  AFTER INSERT ON private.course_membership_events
  FOR EACH ROW
  WHEN
    (((new.new_role = 'learner'::private.course_membership_role) AND (new.new_status = 'active'::private.course_membership_status) AND ((new.previous_status IS NULL) OR
    (new.previous_status <> 'active'::private.course_membership_status))))
  EXECUTE FUNCTION private.record_course_access_granted_activity();

COMMENT ON TABLE "private"."learner_activity_events" IS 'Immutable learner-visible course and readiness history. Each event kind has a constrained relational target; Broadcast is derived delivery only.';

REVOKE ALL ON FUNCTION "private"."record_course_access_granted_activity"() FROM PUBLIC;

