SET local check_function_bodies = off;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_verdict_shape_check"
    CHECK ((((verdict = ANY (ARRAY['correct'::private.assignment_submission_verdict, 'incorrect'::private.assignment_submission_verdict])) AND (verifier_id IS
    NOT NULL)) OR
    ((verdict = ANY (ARRAY['invalid_format'::private.assignment_submission_verdict, 'verifier_error'::private.assignment_submission_verdict,
    'submitted_for_review'::private.assignment_submission_verdict])) AND (verifier_id IS NULL))));

CREATE UNIQUE INDEX assignment_grading_events_review_idempotency_uidx ON private.assignment_grading_events USING btree (reviewer_profile_id, course_id, idempotency_key)
  WHERE (event_kind = 'review'::private.assignment_grading_event_kind);

CREATE INDEX assignment_grading_events_reviewer_membership_idx ON private.assignment_grading_events USING btree (course_id, reviewer_profile_id)
  WHERE (reviewer_profile_id IS NOT NULL);

CREATE INDEX assignment_grading_events_submission_review_idx ON private.assignment_grading_events USING btree (source_submission_id, grading_event_id DESC)
  WHERE (event_kind = 'review'::private.assignment_grading_event_kind);

CREATE INDEX assignment_grading_events_subpart_review_idx ON private.assignment_grading_events USING btree (profile_id, assignment_id, subpart_key, grading_event_id DESC)
  WHERE (event_kind = 'review'::private.assignment_grading_event_kind);

CREATE TRIGGER assignment_grading_events_validate
  BEFORE INSERT ON private.assignment_grading_events
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_grading_event();

CREATE TRIGGER assignment_submissions_validate_grading_mode
  BEFORE INSERT ON private.assignment_submissions
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_submission_grading_mode();

COMMENT ON FUNCTION "private"."assignment_submission_detail"(uuid) IS 'Internal raw-answer and latest-review projection used only by authorized learner/staff wrappers.';

COMMENT ON FUNCTION "private"."purge_assignment_submission_answers"(integer) IS 'Bounded answer purge that retains unreviewed manual work and extends retention after the latest review; immutable evidence survives.';

COMMENT ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) IS 'Return one retained answer and latest review to an active owner/instructor of the same offering.';

COMMENT ON FUNCTION "public"."get_my_assignment_progress"(text, text) IS 'Return the assignment identity, current learner subpart completion, points, bookmark state, deadline, and generation-lock summary.';

COMMENT ON FUNCTION "public"."get_my_assignment_submission"(uuid) IS 'Return one active learner own retained answer payload and latest review outcome.';

COMMENT ON FUNCTION "public"."get_my_course_progress"(text) IS 'Return current offering totals, repricing stable completed subparts using published points without rewriting award history.';

COMMENT ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) IS 'Owner/instructor offering-scoped progress review with an event-id keyset cursor; no answer or verifier material.';

COMMENT ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'Owner/instructor offering-scoped submission verdict review with a timestamp/UUID keyset cursor; no answer payload.';

COMMENT ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'List the active learner own submission outcomes and latest review metadata without returning answer payloads.';

COMMENT ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) IS 'Append one offering-scoped owner/instructor review and atomically replace the current score/completion projection.';

COMMENT ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) IS 'Learner-only current-generation submission with manual-review routing or Vault-backed HMAC verification, durable attempts, and atomic automatic awards.';

COMMENT ON TABLE "private"."assignment_grading_events" IS 'Append-only automatic award and staff review evidence; it contains no submitted or expected answer.';

COMMENT ON TABLE "private"."assignment_subpart_progress" IS 'Current completion and score projection; append-only grading evidence remains authoritative history.';

GRANT USAGE ON TYPE "private"."assignment_weight" TO "postgres";

GRANT USAGE ON TYPE "private"."exact_fraction_denominator" TO "postgres";

GRANT USAGE ON TYPE "private"."exact_fraction_numerator" TO "postgres";

REVOKE ALL ON FUNCTION "private"."add_rational"(private.rational_value, numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_required_answers_complete"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_submission_detail"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_version_subpart_points"(uuid, uuid, numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."parse_exact_fraction_input"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reduce_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, integer, integer, private.assignment_capability[], jsonb, text) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, integer, integer, private.assignment_capability[], jsonb, text)
  TO "ainigma_publisher";

REVOKE ALL
  ON FUNCTION
    "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
    integer, private.assignment_grading_mode)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION
    "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
    integer, private.assignment_grading_mode)
  TO "ainigma_publisher";

REVOKE ALL
  ON FUNCTION
    "private"."valid_assignment_subpart_contract"(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer,
    private.assignment_grading_mode)
  FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_credit_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_reduced_fraction"(integer, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_reduced_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_grading_event"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_submission_grading_mode"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."weighted_points"(numeric, numeric, numeric, numeric, numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_submission"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_submission"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_submission"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_submission"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) TO "authenticated";

REVOKE ALL ON TABLE "private"."assignment_subpart_progress" FROM "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."assignment_subpart_progress" TO "ainigma_function_owner";

GRANT USAGE ON TYPE "private"."assignment_grading_mode" TO "postgres";

GRANT USAGE ON TYPE "private"."exact_fraction_input" TO "postgres";

GRANT USAGE ON TYPE "private"."rational_value" TO "postgres";

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_credit_check"
    CHECK
    ((private.valid_credit_rational(credit_numerator, credit_denominator) AND ((event_kind <> 'award'::private.assignment_grading_event_kind) OR ((credit_numerator = (1)::numeric)
    AND (credit_denominator = (1)::numeric))) AND ((event_kind <> 'review'::private.assignment_grading_event_kind) OR review_completed OR (credit_numerator = (0)::numeric))));

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_points_check"
    CHECK
    ((private.valid_reduced_rational(points_awarded_numerator, points_awarded_denominator) AND ((event_kind <> 'review'::private.assignment_grading_event_kind) OR review_completed
    OR (points_awarded_numerator = (0)::numeric))));

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_credit_check"
    CHECK
    ((private.valid_credit_rational(credit_awarded_numerator, credit_awarded_denominator) AND ((verdict = 'correct'::private.assignment_submission_verdict) OR
    (credit_awarded_numerator = (0)::numeric))));

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_points_check"
    CHECK
    ((private.valid_reduced_rational(points_awarded_numerator, points_awarded_denominator) AND ((verdict = 'correct'::private.assignment_submission_verdict) OR
    (points_awarded_numerator = (0)::numeric))));

