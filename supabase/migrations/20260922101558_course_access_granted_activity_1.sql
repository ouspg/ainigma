SET local check_function_bodies = off;

ALTER TABLE "private"."learner_activity_events"
  DROP CONSTRAINT "learner_activity_events_target_check";

ALTER TABLE "private"."learner_activity_events"
  ADD COLUMN "course_membership_event_id" bigint;

ALTER TYPE "private"."learner_activity_kind" ADD VALUE 'course_access_granted' AFTER 'repository_ready';

