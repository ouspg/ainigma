SET local check_function_bodies = off;

ALTER TABLE "private"."learner_activity_events"
  ADD COLUMN "repository_profile_id" uuid;

ALTER TABLE "private"."learner_activity_events"
  ALTER COLUMN "assignment_id" DROP NOT NULL;

ALTER TABLE "private"."learner_activity_events"
  ALTER COLUMN "generation_id" DROP NOT NULL;

ALTER TYPE "private"."learner_activity_kind" ADD VALUE 'repository_ready' AFTER 'vm_ready';

