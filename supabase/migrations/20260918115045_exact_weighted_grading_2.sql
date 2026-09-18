SET local check_function_bodies = off;

CREATE TYPE "private"."assignment_grading_mode" AS ENUM (
  'automatic',
  'manual'
);

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "grading_mode" private.assignment_grading_mode NOT NULL DEFAULT 'automatic'::private.assignment_grading_mode;

ALTER TYPE "private"."assignment_progress_source" ADD VALUE 'manual_review' AFTER 'verification';

