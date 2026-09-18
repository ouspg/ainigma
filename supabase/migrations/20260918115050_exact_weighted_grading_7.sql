SET local check_function_bodies = off;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_credit_check"
    CHECK
    ((private.valid_credit_rational(credit_numerator, credit_denominator) AND ((source = 'manual_review'::private.assignment_progress_source) OR ((credit_numerator = (1)::numeric)
    AND (credit_denominator = (1)::numeric)))));

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_contract_check"
    CHECK (private.valid_assignment_subpart_contract(subpart_type, (weight)::integer, normalizer, verifier_kind, (max_answer_bytes)::integer, grading_mode));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_points_check" CHECK (private.valid_reduced_fraction((points_numerator)::integer, (points_denominator)::integer));

