SET local check_function_bodies = off;

ALTER TABLE "private"."learner_activity_events"
  DROP CONSTRAINT "learner_activity_events_target_check";

ALTER TYPE "private"."learner_activity_kind" ADD VALUE 'assignment_completed' AFTER 'course_access_granted';

