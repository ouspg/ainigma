SET local check_function_bodies = off;

ALTER TYPE "private"."assignment_submission_verdict" ADD VALUE 'submitted_for_review' AFTER 'verifier_error';

