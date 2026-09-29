SET local check_function_bodies = off;

DROP FUNCTION "private"."consume_assignment_request_limit"(uuid, uuid);

CREATE OR REPLACE FUNCTION private.consume_assignment_request_limit (
  p_profile_id    uuid,
  p_assignment_id uuid    DEFAULT NULL::uuid,
  p_consume       boolean DEFAULT true
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_scope text := case when p_assignment_id is null then 'generation'
    else 'submission:' || p_assignment_id::text end;
  v_limit integer := case when p_assignment_id is null then 6 else 2 end;
  v_window interval := case when p_assignment_id is null then interval '1 hour' else interval '1 minute' end;
  v_recent timestamptz[];
  v_now timestamptz;
begin
  insert into private.assignment_request_limits(profile_id, scope_key)
  values (p_profile_id, v_scope) on conflict do nothing;
  select recent_requests into v_recent from private.assignment_request_limits
  where profile_id = p_profile_id and scope_key = v_scope for update;
  v_now := clock_timestamp();
  select coalesce(array_agg(requested_at), '{}'::timestamptz[]) into v_recent
  from unnest(v_recent) as request(requested_at)
  where requested_at > v_now - v_window;
  if cardinality(v_recent) >= v_limit then
    raise sqlstate 'PT429' using message = 'assignment_request_rate_limited';
  end if;
  if p_consume then
    update private.assignment_request_limits
    set recent_requests = array_append(v_recent, v_now)
    where profile_id = p_profile_id and scope_key = v_scope;
  end if;
end
$function$;

ALTER FUNCTION "private"."consume_assignment_request_limit"(uuid, uuid, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.submit_assignment_answer (
  p_assignment_id   uuid,
  p_answer          text,
  p_idempotency_key text,
  p_subpart_key     text DEFAULT NULL::text
)
  RETURNS TABLE (
    submission_id              uuid,
    assignment_id              uuid,
    subpart_key                text,
    verdict                    private.assignment_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_requested_subpart_key private.assignment_subpart_key;
  v_idempotency_key private.assignment_idempotency_key;
  v_assignment private.assignments%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_subpart private.assignment_version_subparts%rowtype;
  v_existing_submission private.assignment_submissions%rowtype;
  v_existing_answer private.assignment_submission_answers%rowtype;
  v_verifier private.assignment_verifiers%rowtype;
  v_fingerprint_pepper_key_id uuid;
  v_submission_fingerprint bytea;
  v_normalized_answer text;
  v_computed_digest bytea;
  v_submission_verdict private.assignment_submission_verdict;
  v_submitted_verifier_id uuid;
  v_credit_awarded_numerator integer := 0;
  v_credit_awarded_denominator integer := 1;
  v_points_awarded private.rational_value;
  v_attempt_number integer;
  v_answer_subpart_count integer;
  v_already_completed boolean := false;
  v_has_staff_review boolean := false;
  v_grading_event_id bigint;
  v_deadline timestamptz;
  v_retention_until timestamptz;
  v_submission private.assignment_submissions%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_assignment_execution(assignment.course_id, v_actor_profile_id, false)
  from private.assignments as assignment where assignment.id = p_assignment_id;

  -- Assignment and active learner membership are resolved before validating
  -- any answer, idempotency, or subpart input.
  select assignment.*
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id
  for update of course, assignment;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  if p_answer is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'submission_required';
  end if;

  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;
  if p_subpart_key is not null then
    v_requested_subpart_key := p_subpart_key::private.assignment_subpart_key;
  end if;

  -- All mutable grading operations serialize on this row. A missing row means
  -- the learner has not requested a generation, so no answer can be graded.
  perform 1
  from private.assignment_learner_states as state
  where state.profile_id = v_actor_profile_id
    and state.assignment_id = v_assignment.id
    and state.course_id = v_assignment.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_generation_required';
  end if;

  -- Matching retries are authorized first and returned before generation,
  -- deadline, or verifier checks. This preserves the original outcome after
  -- a supersession or a closed deadline.
  select submission.*
  into v_existing_submission
  from private.assignment_submissions as submission
  where submission.profile_id = v_actor_profile_id
    and submission.assignment_id = v_assignment.id
    and submission.idempotency_key = v_idempotency_key;

  if found then
    if v_requested_subpart_key is not null
      and v_existing_submission.subpart_key <> v_requested_subpart_key
    then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    select answer.*
    into v_existing_answer
    from private.assignment_submission_answers as answer
    where answer.submission_id = v_existing_submission.submission_id;

    if found then
      if v_existing_answer.submitted_answer is distinct from p_answer then
        raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
      end if;
    elsif private.assignment_submission_fingerprint(
      v_existing_submission.fingerprint_pepper_key_id,
      v_existing_submission.assignment_id::text || ':' || v_existing_submission.subpart_id::text,
      p_answer
    ) is distinct from v_existing_submission.submission_fingerprint then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    return query
    select v_existing_submission.submission_id,
         v_existing_submission.assignment_id,
         v_existing_submission.subpart_key::text,
         v_existing_submission.verdict,
         v_existing_submission.points_awarded_numerator::text,
         v_existing_submission.points_awarded_denominator::text,
         v_existing_submission.attempt_number::integer,
           v_existing_submission.generation_id,
           v_existing_submission.submitted_at;
    return;
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.course_id = v_assignment.course_id
    and generation.slot = 'current'
    and generation.status = 'ready'
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_generation_required';
  end if;

  if v_requested_subpart_key is null then
    select count(*)::integer
    into v_answer_subpart_count
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if v_answer_subpart_count <> 1 then
      raise sqlstate 'PT400' using message = 'answer_subpart_required';
    end if;

    select subpart.*
    into v_subpart
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');
  else
    select subpart.*
    into v_subpart
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_key = v_requested_subpart_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if not found then
      raise sqlstate 'PT404' using message = 'assignment_subpart_not_found';
    end if;
  end if;

  v_deadline := private.effective_assignment_deadline(
    v_assignment.id,
    v_assignment.course_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'assignment_deadline_closed';
  end if;

  -- Reject every new answer while locked out, before checking correctness.
  -- Otherwise correct-vs-429 responses would allow unlimited guesses at the
  -- verifier even after the failed-attempt budget is exhausted.
  perform private.consume_assignment_request_limit(
    v_actor_profile_id, v_assignment.id, p_consume => false
  );

  if octet_length(p_answer) > 65536 then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  select pepper.pepper_key_id
  into v_fingerprint_pepper_key_id
  from private.assignment_verifier_peppers as pepper
  where pepper.status = 'active'
  order by pepper.created_at desc, pepper.pepper_key_id desc
  limit 1;

  if not found then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  if octet_length(p_answer) > v_subpart.max_answer_bytes then
    v_submission_verdict := 'invalid_format';
  elsif v_subpart.grading_mode = 'manual' then
    v_submission_verdict := 'submitted_for_review';
  else
    v_normalized_answer := private.normalize_assignment_answer(
      v_subpart.normalizer,
      p_answer
    );

    if octet_length(v_normalized_answer) > v_subpart.max_answer_bytes then
      v_submission_verdict := 'invalid_format';
    elsif v_subpart.verifier_kind = 'shared' then
      select verifier.*
      into v_verifier
      from private.assignment_verifiers as verifier
      where verifier.verifier_kind = 'shared'
        and verifier.assignment_version_id = v_generation.assignment_version_id
        and verifier.assignment_definition_id = v_generation.assignment_definition_id
        and verifier.assignment_key = v_generation.assignment_key
        and verifier.subpart_id = v_subpart.id
        and verifier.subpart_key = v_subpart.subpart_key
        and verifier.generation_id is null;
    else
      select verifier.*
      into v_verifier
      from private.assignment_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.assignment_version_id = v_generation.assignment_version_id
        and verifier.assignment_definition_id = v_generation.assignment_definition_id
        and verifier.assignment_key = v_generation.assignment_key
        and verifier.subpart_id = v_subpart.id
        and verifier.subpart_key = v_subpart.subpart_key
        and verifier.generation_id = v_generation.generation_id
        and verifier.profile_id = v_actor_profile_id
        and verifier.assignment_id = v_assignment.id
        and verifier.course_id = v_assignment.course_id;
    end if;

    if v_submission_verdict = 'invalid_format' then
      null;
    elsif not found then
      v_submission_verdict := 'verifier_error';
    else
      v_computed_digest := private.assignment_hmac_digest(
        v_verifier.pepper_key_id,
        v_normalized_answer
      );

      if v_computed_digest is null then
        v_submission_verdict := 'verifier_error';
      elsif v_computed_digest = v_verifier.expected_digest then
        v_submission_verdict := 'correct';
        v_submitted_verifier_id := v_verifier.verifier_id;
      else
        v_submission_verdict := 'incorrect';
        v_submitted_verifier_id := v_verifier.verifier_id;
      end if;
    end if;
  end if;

  -- Correct answers remain durable attempts but do not consume rate-limit
  -- budget. The learner-state and limiter row locks cover both admission and
  -- accounting, so concurrent submissions cannot overspend the window.
  if v_submission_verdict is distinct from 'correct' then
    perform private.consume_assignment_request_limit(v_actor_profile_id, v_assignment.id);
  end if;

  /*
   * Manual review is authoritative once present. A later automatic retry may
   * still record its immutable verdict, but it cannot silently replace the
   * instructor's current projection.
   */
  select exists (
    select 1
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.profile_id = v_actor_profile_id
      and event_row.assignment_id = v_assignment.id
      and event_row.subpart_key = v_subpart.subpart_key
  )
  into v_has_staff_review;

  v_submission_fingerprint := private.assignment_submission_fingerprint(
    v_fingerprint_pepper_key_id,
    v_assignment.id::text || ':' || v_subpart.id::text,
    p_answer
  );

  if v_submission_fingerprint is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  select coalesce(max(submission.attempt_number), 0) + 1
  into v_attempt_number
  from private.assignment_submissions as submission
  where submission.profile_id = v_actor_profile_id
    and submission.assignment_id = v_assignment.id
    and submission.subpart_key = v_subpart.subpart_key;

  select exists (
    select 1
    from private.assignment_subpart_progress as progress
    where progress.profile_id = v_actor_profile_id
      and progress.assignment_id = v_assignment.id
      and progress.subpart_key = v_subpart.subpart_key
  )
  into v_already_completed;

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_credit_awarded_numerator := 1;
  end if;

  v_points_awarded := private.assignment_version_subpart_points(
    v_generation.assignment_version_id,
    v_subpart.id,
    v_credit_awarded_numerator,
    v_credit_awarded_denominator
  );

  v_retention_until := coalesce(v_deadline, clock_timestamp()) + interval '90 days';

  insert into private.assignment_submissions (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    generation_id,
    subpart_id,
    subpart_key,
    idempotency_key,
    fingerprint_pepper_key_id,
    submission_fingerprint,
    verdict,
    verifier_id,
    attempt_number,
    credit_awarded_numerator,
    credit_awarded_denominator,
    points_awarded_numerator,
    points_awarded_denominator,
    answer_retention_until
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    v_assignment.course_definition_key,
    v_generation.course_definition_release_id,
    v_assignment.assignment_definition_id,
    v_generation.assignment_version_id,
    v_assignment.assignment_key,
    v_generation.generation_id,
    v_subpart.id,
    v_subpart.subpart_key,
    v_idempotency_key,
    v_fingerprint_pepper_key_id,
    v_submission_fingerprint,
    v_submission_verdict,
    case
      when v_submission_verdict in ('correct', 'incorrect') then v_submitted_verifier_id
      else null
    end,
    v_attempt_number,
    v_credit_awarded_numerator,
    v_credit_awarded_denominator,
    (v_points_awarded).numerator,
    (v_points_awarded).denominator,
    v_retention_until
  )
  returning * into v_submission;

  insert into private.assignment_submission_answers (
    submission_id,
    profile_id,
    assignment_id,
    course_id,
    submitted_answer,
    normalized_answer
  )
  values (
    v_submission.submission_id,
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    p_answer,
    v_normalized_answer
  );

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_grading_event_id := null;

    insert into private.assignment_grading_events (
      event_kind,
      profile_id,
      assignment_id,
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      generation_id,
      subpart_id,
      subpart_key,
      source_submission_id,
      attempt_number,
      credit_numerator,
      credit_denominator,
      points_awarded_numerator,
      points_awarded_denominator
    )
    values (
      'award',
      v_actor_profile_id,
      v_assignment.id,
      v_assignment.course_id,
      v_assignment.course_definition_key,
      v_generation.course_definition_release_id,
      v_assignment.assignment_definition_id,
      v_generation.assignment_version_id,
      v_assignment.assignment_key,
      v_generation.generation_id,
      v_subpart.id,
      v_subpart.subpart_key,
      v_submission.submission_id,
      v_attempt_number,
      1,
      1,
      (v_points_awarded).numerator,
      (v_points_awarded).denominator
    )
    on conflict do nothing
    returning grading_event_id into v_grading_event_id;

    if v_grading_event_id is null then
      select event_row.grading_event_id
      into strict v_grading_event_id
      from private.assignment_grading_events as event_row
      where event_row.event_kind = 'award'
        and event_row.profile_id = v_actor_profile_id
        and event_row.assignment_id = v_assignment.id
        and event_row.subpart_key = v_subpart.subpart_key;
    end if;

    insert into private.assignment_subpart_progress (
      profile_id,
      assignment_id,
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      subpart_id,
      subpart_key,
      source_generation_id,
      source_grading_event_id,
      credit_numerator,
      credit_denominator
    )
    values (
      v_actor_profile_id,
      v_assignment.id,
      v_assignment.course_id,
      v_assignment.course_definition_key,
      v_generation.course_definition_release_id,
      v_assignment.assignment_definition_id,
      v_generation.assignment_version_id,
      v_assignment.assignment_key,
      v_subpart.id,
      v_subpart.subpart_key,
      v_generation.generation_id,
      v_grading_event_id,
      1,
      1
    )
    on conflict on constraint assignment_subpart_progress_pkey do nothing;

    if private.assignment_required_answers_complete(v_assignment.id, v_actor_profile_id) then
      update private.assignment_learner_states as state
      set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
      where state.profile_id = v_actor_profile_id
        and state.assignment_id = v_assignment.id
        and state.course_id = v_assignment.course_id;

      update private.assignment_generations as generation
      set slot = null,
          status = 'cancelled',
          cancelled_at = clock_timestamp(),
          terminal_reason = 'required_subparts_verified'
      where generation.profile_id = v_actor_profile_id
        and generation.assignment_id = v_assignment.id
        and generation.slot = 'pending';
    end if;
  end if;

  return query
  select v_submission.submission_id,
         v_submission.assignment_id,
         v_submission.subpart_key::text,
         v_submission.verdict,
         v_submission.points_awarded_numerator::text,
         v_submission.points_awarded_denominator::text,
         v_submission.attempt_number::integer,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

REVOKE ALL ON FUNCTION "private"."consume_assignment_request_limit"(uuid, uuid, boolean) FROM PUBLIC;
