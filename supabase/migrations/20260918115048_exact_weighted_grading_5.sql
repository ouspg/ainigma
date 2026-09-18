SET local check_function_bodies = off;

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_review_shape_check" CHECK ((((event_kind = 'review'::private.assignment_grading_event_kind) AND (source_submission_id IS
    NOT NULL) AND (reviewer_profile_id IS
    NOT NULL) AND (reviewer_role = ANY (ARRAY['owner'::private.course_membership_role, 'instructor'::private.course_membership_role])) AND (review_completed IS
    NOT NULL) AND (idempotency_key IS
    NOT NULL) AND (reason IS NULL)) OR
    ((event_kind <> 'review'::private.assignment_grading_event_kind) AND (reviewer_profile_id IS NULL) AND (reviewer_role IS NULL) AND (review_completed IS NULL) AND (feedback IS
    NULL) AND (idempotency_key IS NULL))));

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_reviewer_membership_fkey" FOREIGN KEY (course_id, reviewer_profile_id) REFERENCES public.course_memberships(course_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_submission_fkey" FOREIGN KEY (source_submission_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_submissions(submission_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

