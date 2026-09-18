SET local check_function_bodies = off;

ALTER TABLE "private"."assignment_submissions"
  DROP CONSTRAINT "assignment_submissions_points_shape_check";

ALTER TABLE "private"."assignment_submissions"
  DROP CONSTRAINT "assignment_submissions_verdict_shape_check";

ALTER TABLE "private"."assignment_version_subparts"
  DROP CONSTRAINT "assignment_version_subparts_contract_check";

DROP FUNCTION "private"."assignment_required_answers_complete"(uuid, uuid);

DROP FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid);

DROP FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, private.assignment_capability[], jsonb, text);

DROP FUNCTION
  "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
  integer);

DROP FUNCTION "private"."valid_assignment_subpart_contract"(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer);

DROP FUNCTION "public"."get_my_assignment_progress"(text, text);

DROP FUNCTION "public"."get_my_course_progress"(text);

DROP FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer);

DROP FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer);

DROP FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text);

ALTER TYPE "private"."assignment_subpart_input" DROP ATTRIBUTE "points" CASCADE;

ALTER TABLE "private"."assignment_grading_events"
  DROP COLUMN "points_awarded";

ALTER TABLE "private"."assignment_submissions"
  DROP COLUMN "points_awarded";

ALTER TABLE "private"."assignment_subpart_progress"
  DROP COLUMN "points_earned";

ALTER TABLE "private"."assignment_version_subparts"
  DROP COLUMN "points";

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "credit_numerator" numeric NOT NULL;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "credit_denominator" numeric NOT NULL;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "points_awarded_numerator" numeric NOT NULL;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "points_awarded_denominator" numeric NOT NULL;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "reviewer_profile_id" uuid;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "reviewer_role" private.course_membership_role;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "review_completed" boolean;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "feedback" text;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "idempotency_key" private.assignment_idempotency_key;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "credit_awarded_numerator" numeric NOT NULL DEFAULT 0;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "credit_awarded_denominator" numeric NOT NULL DEFAULT 1;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "points_awarded_numerator" numeric NOT NULL DEFAULT 0;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "points_awarded_denominator" numeric NOT NULL DEFAULT 1;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD COLUMN "credit_numerator" numeric NOT NULL;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD COLUMN "credit_denominator" numeric NOT NULL;

CREATE DOMAIN "private"."assignment_weight" AS integer CONSTRAINT "assignment_weight_check"
  CHECK (((VALUE >= 0) AND (VALUE <= 1000000)));

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "weight" private.assignment_weight NOT NULL DEFAULT 0;

CREATE DOMAIN "private"."exact_fraction_denominator" AS integer CONSTRAINT "exact_fraction_denominator_check"
  CHECK (((VALUE >= 1) AND (VALUE <= 1000000000)));

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "points_denominator" private.exact_fraction_denominator NOT NULL;

CREATE DOMAIN "private"."exact_fraction_numerator" AS integer CONSTRAINT "exact_fraction_numerator_check"
  CHECK (((VALUE >= 0) AND (VALUE <= 1000000000)));

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "points_numerator" private.exact_fraction_numerator NOT NULL;

ALTER TYPE "private"."assignment_grading_event_kind" ADD VALUE 'review' AFTER 'restore';

