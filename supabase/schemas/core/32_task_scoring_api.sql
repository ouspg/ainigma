-- Authoritative answer submission and participant progress APIs.
-- All answer verification, attempt numbering, awards, and generation locking
-- happen in one transaction while the participant-task state row is locked.

create function private.score_task_answer(
  p_profile_id uuid, p_task_id uuid, p_answer text, p_idempotency_key text, p_stage_key text
)
returns table (
  submission_id uuid,
  task_id uuid,
  stage_key text,
  verdict private.task_submission_verdict,
  points_awarded_numerator text,
  points_awarded_denominator text,
  attempt_number integer,
  generation_id uuid,
  submitted_at timestamptz
)
language plpgsql
set search_path = ''
as $function$
declare
  v_managed boolean;
  v_requested_stage_key private.task_stage_key;
  v_idempotency_key private.task_idempotency_key;
  v_task private.tasks%rowtype;
  v_generation private.task_generations%rowtype;
  v_stage private.task_version_stages%rowtype;
  v_existing_submission private.task_submissions%rowtype;
  v_existing_answer private.task_submission_answers%rowtype;
  v_verifier private.task_verifiers%rowtype;
  v_fingerprint_pepper_key_id uuid;
  v_submission_fingerprint bytea;
  v_normalized_answer text;
  v_computed_digest bytea;
  v_submission_verdict private.task_submission_verdict;
  v_submitted_verifier_id uuid;
  v_credit_awarded_numerator integer := 0;
  v_credit_awarded_denominator integer := 1;
  v_points_awarded private.rational_value;
  v_attempt_number integer;
  v_answer_stage_count integer;
  v_already_completed boolean := false;
  v_has_staff_review boolean := false;
  v_score_event_id bigint;
  v_deadline timestamptz;
  v_retention_until timestamptz;
  v_submission private.task_submissions%rowtype;
begin
  perform private.lock_participant(task.offering_id, p_profile_id)
  from private.tasks as task where task.id = p_task_id;

  -- Task and active participant membership are resolved before validating
  -- any answer, idempotency, or stage input.
  select task.*
  into v_task
  from private.tasks as task
  join private.active_participants as membership
    on membership.offering_id = task.offering_id
   and membership.profile_id = p_profile_id
  where task.id = p_task_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  if p_answer is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'submission_required';
  end if;

  select exists (
    select 1 from private.managed_participants as managed
    where managed.profile_id = p_profile_id and managed.offering_id = v_task.offering_id
  ) into v_managed;
  if v_managed then
    if octet_length(p_answer) > 65536 then
      raise sqlstate 'PT400' using message = 'answer_too_large';
    end if;
    p_answer := btrim(p_answer, E' \t\n\r\f\013');
    if p_answer = '' then
      raise sqlstate 'PT400' using message = 'submission_required';
    end if;
  end if;
  v_idempotency_key := p_idempotency_key::private.task_idempotency_key;
  if p_stage_key is not null then
    v_requested_stage_key := p_stage_key::private.task_stage_key;
  end if;

  -- All mutable scoring operations serialize on this row. A missing row means
  -- the participant has not requested a generation, so no answer can be graded.
  perform 1
  from private.task_participant_states as state
  where state.profile_id = p_profile_id
    and state.task_id = v_task.id
    and state.offering_id = v_task.offering_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_generation_required';
  end if;

  -- Matching retries are authorized first and returned before generation,
  -- deadline, or verifier checks. This preserves the original outcome after
  -- a supersession or a closed deadline.
  select submission.*
  into v_existing_submission
  from private.task_submissions as submission
  where submission.profile_id = p_profile_id
    and submission.task_id = v_task.id
    and submission.idempotency_key = v_idempotency_key;

  if found then
    if v_requested_stage_key is not null
      and v_existing_submission.stage_key <> v_requested_stage_key
    then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    select answer.*
    into v_existing_answer
    from private.task_submission_answers as answer
    where answer.submission_id = v_existing_submission.submission_id;

    if found then
      if v_existing_answer.submitted_answer is distinct from p_answer then
        raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
      end if;
    elsif private.task_digest_matches(private.task_submission_fingerprint(
      v_existing_submission.fingerprint_pepper_key_id,
      v_existing_submission.task_id::text || ':' || v_existing_submission.stage_id::text,
      p_answer
    ), v_existing_submission.submission_fingerprint) is not true then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    return query
    select v_existing_submission.submission_id,
         v_existing_submission.task_id,
         v_existing_submission.stage_key::text,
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
  from private.task_generations as generation
  where generation.profile_id = p_profile_id
    and generation.task_id = v_task.id
    and generation.offering_id = v_task.offering_id
    and generation.slot = 'current'
    and generation.status = 'ready'
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_generation_required';
  end if;

  if v_requested_stage_key is null then
    select count(*)::integer
    into v_answer_stage_count
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer');

    if v_answer_stage_count <> 1 then
      raise sqlstate 'PT400' using message = 'answer_stage_required';
    end if;

    select stage.*
    into v_stage
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer');
  else
    select stage.*
    into v_stage
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_key = v_requested_stage_key
      and stage.stage_type in ('generated_answer', 'shared_answer');

    if not found then
      raise sqlstate 'PT404' using message = 'task_stage_not_found';
    end if;
  end if;

  v_deadline := private.effective_task_deadline(
    v_task.id,
    v_task.offering_id,
    p_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  -- Reject every new answer while locked out, before checking correctness.
  -- Otherwise correct-vs-429 responses would allow unlimited guesses at the
  -- verifier even after the failed-attempt budget is exhausted.
  perform private.consume_task_request_limit(
    p_profile_id, v_task.id, p_consume => false
  );

  if octet_length(p_answer) > 65536 then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_fingerprint_pepper_key_id := private.active_task_verifier_pepper();
  if v_fingerprint_pepper_key_id is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  if v_managed and octet_length(p_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;
  if octet_length(p_answer) > v_stage.max_answer_bytes then
    v_submission_verdict := 'invalid_format';
  elsif v_stage.scoring_mode = 'manual' then
    v_submission_verdict := 'submitted_for_review';
  else
    v_normalized_answer := private.normalize_task_answer(
      v_stage.normalizer,
      p_answer
    );

    if octet_length(v_normalized_answer) > v_stage.max_answer_bytes then
      v_submission_verdict := 'invalid_format';
    elsif v_stage.verifier_kind = 'shared' then
      select verifier.*
      into v_verifier
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'shared'
        and verifier.task_version_id = v_generation.task_version_id
        and verifier.stage_id = v_stage.id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id is null;
    else
      select verifier.*
      into v_verifier
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.task_version_id = v_generation.task_version_id
        and verifier.stage_id = v_stage.id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id = v_generation.generation_id
        and verifier.profile_id = p_profile_id
        and verifier.task_id = v_task.id
        and verifier.offering_id = v_task.offering_id;
    end if;

    if v_submission_verdict = 'invalid_format' then
      null;
    elsif not found then
      v_submission_verdict := 'verifier_error';
    else
      v_computed_digest := private.task_hmac_digest(
        v_verifier.pepper_key_id,
        v_normalized_answer
      );

      if v_computed_digest is null then
        v_submission_verdict := 'verifier_error';
      elsif private.task_digest_matches(v_computed_digest, v_verifier.expected_digest) then
        v_submission_verdict := 'correct';
        v_submitted_verifier_id := v_verifier.verifier_id;
      else
        v_submission_verdict := 'incorrect';
        v_submitted_verifier_id := v_verifier.verifier_id;
      end if;
    end if;
  end if;

  if v_managed and v_submission_verdict not in ('correct', 'incorrect') then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;

  -- Correct answers remain durable attempts but do not consume rate-limit
  -- budget. The participant-state and limiter row locks cover both admission and
  -- accounting, so concurrent submissions cannot overspend the window.
  if v_submission_verdict is distinct from 'correct' then
    perform private.consume_task_request_limit(p_profile_id, v_task.id);
  end if;

  /*
   * Manual review is authoritative once present. A later automatic retry may
   * still record its immutable verdict, but it cannot silently replace the
   * staff member's current projection.
   */
  select exists (
    select 1
    from private.task_score_events as event_row
    where event_row.event_kind = 'review'
      and event_row.profile_id = p_profile_id
      and event_row.task_id = v_task.id
      and event_row.stage_key = v_stage.stage_key
  )
  into v_has_staff_review;

  v_submission_fingerprint := private.task_submission_fingerprint(
    v_fingerprint_pepper_key_id,
    v_task.id::text || ':' || v_stage.id::text,
    p_answer
  );

  if v_submission_fingerprint is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  select coalesce(max(submission.attempt_number), 0) + 1
  into v_attempt_number
  from private.task_submissions as submission
  where submission.profile_id = p_profile_id
    and submission.task_id = v_task.id
    and submission.stage_key = v_stage.stage_key;

  select exists (
    select 1
    from private.task_stage_progress as progress
    where progress.profile_id = p_profile_id
      and progress.task_id = v_task.id
      and progress.stage_key = v_stage.stage_key
  )
  into v_already_completed;

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_credit_awarded_numerator := 1;
  end if;

  v_points_awarded := private.task_version_stage_points(
    v_generation.task_version_id,
    v_stage.id,
    v_credit_awarded_numerator,
    v_credit_awarded_denominator
  );

  v_retention_until := case when v_managed then clock_timestamp()
    else coalesce(v_deadline, clock_timestamp()) + interval '90 days' end;
  if v_managed and (v_deadline is null or clock_timestamp() >= v_deadline) then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  insert into private.task_submissions (
    profile_id,
    task_id,
    offering_id,
    task_version_id,
    generation_id,
    stage_id,
    stage_key,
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
    p_profile_id,
    v_task.id,
    v_task.offering_id,
    v_generation.task_version_id,
    v_generation.generation_id,
    v_stage.id,
    v_stage.stage_key,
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

  if not v_managed then
    insert into private.task_submission_answers (
      submission_id,
      profile_id,
      task_id,
      offering_id,
      submitted_answer,
      normalized_answer
    )
    values (
      v_submission.submission_id,
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      p_answer,
      v_normalized_answer
    );
  end if;

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_score_event_id := null;

    insert into private.task_score_events (
      event_kind,
      profile_id,
      task_id,
      offering_id,
      task_version_id,
      generation_id,
      stage_id,
      stage_key,
      source_submission_id,
      attempt_number,
      credit_numerator,
      credit_denominator,
      points_awarded_numerator,
      points_awarded_denominator
    )
    values (
      'solve',
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      v_generation.task_version_id,
      v_generation.generation_id,
      v_stage.id,
      v_stage.stage_key,
      v_submission.submission_id,
      v_attempt_number,
      1,
      1,
      (v_points_awarded).numerator,
      (v_points_awarded).denominator
    )
    on conflict do nothing
    returning score_event_id into v_score_event_id;

    if v_score_event_id is null then
      select event_row.score_event_id
      into strict v_score_event_id
      from private.task_score_events as event_row
      where event_row.event_kind = 'solve'
        and event_row.profile_id = p_profile_id
        and event_row.task_id = v_task.id
        and event_row.stage_key = v_stage.stage_key;
    end if;

    insert into private.task_stage_progress (
      profile_id,
      task_id,
      offering_id,
      task_version_id,
      stage_id,
      stage_key,
      source_generation_id,
      source_score_event_id,
      credit_numerator,
      credit_denominator
    )
    values (
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      v_generation.task_version_id,
      v_stage.id,
      v_stage.stage_key,
      v_generation.generation_id,
      v_score_event_id,
      1,
      1
    )
    on conflict on constraint task_stage_progress_pkey do nothing;

    if private.task_required_answers_complete(v_task.id, p_profile_id) then
      update private.task_participant_states as state
      set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
      where state.profile_id = p_profile_id
        and state.task_id = v_task.id
        and state.offering_id = v_task.offering_id;

      with cancelled as (
        update private.task_generations as generation
        set slot = null,
            status = 'cancelled',
            cancelled_at = clock_timestamp(),
            terminal_reason = 'required_stages_verified'
        where generation.profile_id = p_profile_id
          and generation.task_id = v_task.id
          and generation.slot = 'pending'
        returning generation.generation_id
      )
      update private.task_generation_operations as operation
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'required_stages_verified'
      where operation.generation_id in (select cancelled.generation_id from cancelled)
        and operation.status in ('queued', 'claimed');
    end if;
  end if;

  return query
  select v_submission.submission_id,
         v_submission.task_id,
         v_submission.stage_key::text,
         v_submission.verdict,
         v_submission.points_awarded_numerator::text,
         v_submission.points_awarded_denominator::text,
         v_submission.attempt_number::integer,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

create function public.submit_task_answer(
  p_task_id uuid,
  p_answer text,
  p_idempotency_key text,
  p_stage_key text default null
)
returns table (
  submission_id uuid,
  task_id uuid,
  stage_key text,
  verdict private.task_submission_verdict,
  points_awarded_numerator text,
  points_awarded_denominator text,
  attempt_number integer,
  generation_id uuid,
  submitted_at timestamptz
)
language plpgsql security definer set search_path = ''
as $function$
begin
  return query select * from private.score_task_answer(
    private.current_profile_id(), p_task_id, p_answer, p_idempotency_key, p_stage_key
  );
end
$function$;

-- No Auth impersonation. The caller must own the managed identity and
-- provide its own authorization and replay checks before entering scoring.
create function private.submit_managed_task_answer(
  p_profile_id uuid, p_task_id uuid, p_answer text, p_idempotency_key text, p_stage_key text
)
returns table (
  submission_id uuid,
  task_id uuid,
  stage_key text,
  verdict private.task_submission_verdict,
  points_awarded_numerator text,
  points_awarded_denominator text,
  attempt_number integer,
  generation_id uuid,
  submitted_at timestamptz
)
language plpgsql set search_path = ''
as $function$
begin
  if not exists (
    select 1 from private.managed_participants as managed
    join private.tasks as task on task.offering_id = managed.offering_id
    where managed.profile_id = p_profile_id and task.id = p_task_id
  ) then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;
  return query select * from private.score_task_answer(
    p_profile_id, p_task_id, p_answer, p_idempotency_key, p_stage_key
  );
end
$function$;

create function private.submit_managed_task_answer(
  p_profile_id uuid, p_task_id uuid, p_answer text, p_idempotency_key text
)
returns table (
  submission_id uuid,
  task_id uuid,
  stage_key text,
  verdict private.task_submission_verdict,
  points_awarded_numerator text,
  points_awarded_denominator text,
  attempt_number integer,
  generation_id uuid,
  submitted_at timestamptz
)
language sql set search_path = ''
begin atomic
  select * from private.submit_managed_task_answer(
    p_profile_id, p_task_id, p_answer, p_idempotency_key, null
  );
end;

create function public.get_my_task_progress(
  p_offering_route_key text,
  p_task_key text
)
returns table (
  task_id uuid,
  task_key text,
  task_version text,
  stage_key text,
  stage_type private.task_stage_type,
  required boolean,
  weight integer,
  available_points_numerator text,
  available_points_denominator text,
  earned_points_numerator text,
  earned_points_denominator text,
  completed boolean,
  completion_source private.task_completion_source,
  bookmarked boolean,
  effective_deadline timestamptz,
  generation_locked boolean,
  progress_status private.task_progress_status,
  required_stages_completed integer,
  required_stages_total integer,
  earned_points_total_numerator text,
  earned_points_total_denominator text,
  available_points_total_numerator text,
  available_points_total_denominator text,
  required_progress_percent integer
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
  v_task_id uuid;
  v_task_key private.task_key;
  v_task_version private.task_semver;
  v_effective_deadline timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();

  select offering.id,
         task.id,
         task.task_key,
         version.task_version
  into v_offering_id,
       v_task_id,
       v_task_key,
       v_task_version
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
   and task.task_key = p_task_key
  join private.task_versions as version
    on version.id = task.task_version_id
   and version.task_definition_id = task.task_definition_id
   and version.task_key = task.task_key
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where offering.route_key = p_offering_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  v_effective_deadline := private.effective_task_deadline(
    v_task_id,
    v_offering_id,
    v_actor_profile_id
  );

  return query
  with stage_rows as (
    select * from private.task_stage_scores(v_actor_profile_id, v_offering_id, v_task_id)
  ),
  activity as (
    select coalesce(state.started_at is not null, false)
      or exists (
        select 1
        from private.task_stage_progress as progress
        where progress.profile_id = v_actor_profile_id
          and progress.task_id = v_task_id
      )
      or exists (
        select 1
        from private.task_bookmarks as bookmark
        where bookmark.profile_id = v_actor_profile_id
          and bookmark.task_id = v_task_id
      ) as has_activity
    from private.task_participant_states as state
    where state.profile_id = v_actor_profile_id
      and state.task_id = v_task_id
      and state.offering_id = v_offering_id
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           private.rational_sum(
             rows.earned_points_numerator,
             rows.earned_points_denominator
           ) as earned_total,
           private.rational_sum(
             rows.available_points_numerator,
             rows.available_points_denominator
           ) as available_total,
           coalesce((select activity.has_activity from activity), false) as has_activity
    from stage_rows as rows
  )
  select v_task_id,
         v_task_key::text,
         v_task_version::text,
         rows.stage_key::text,
         rows.stage_type,
         rows.is_required,
         rows.weight,
         rows.available_points_numerator::text,
         rows.available_points_denominator::text,
         rows.earned_points_numerator::text,
         rows.earned_points_denominator::text,
         rows.completed,
         rows.completion_source,
         rows.bookmarked,
         v_effective_deadline,
         coalesce(state.generation_locked_at is not null, false),
         private.task_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
         summary.required_completed,
         summary.required_total,
         (summary.earned_total).numerator::text,
         (summary.earned_total).denominator::text,
         (summary.available_total).numerator::text,
         (summary.available_total).denominator::text,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end
  from stage_rows as rows
  cross join summary
  left join private.task_participant_states as state
    on state.profile_id = v_actor_profile_id
   and state.task_id = v_task_id
   and state.offering_id = v_offering_id;
end
$function$;

create function public.get_my_offering_progress(
  p_offering_route_key text
)
returns table (
  offering_key text,
  required_stages_completed integer,
  required_stages_total integer,
  earned_points_numerator text,
  earned_points_denominator text,
  available_points_numerator text,
  available_points_denominator text,
  progress_percent integer,
  progress_status private.task_progress_status,
  locked_tasks integer
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  v_offering_id := private.require_offering(p_offering_route_key, '{participant}');

  return query
  with stage_rows as (
    select * from private.task_stage_scores(v_actor_profile_id, v_offering_id)
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           private.rational_sum(
             rows.earned_points_numerator,
             rows.earned_points_denominator
           ) as earned_total,
           private.rational_sum(
             rows.available_points_numerator,
             rows.available_points_denominator
           ) as available_total,
           coalesce(bool_or(rows.has_activity), false) as has_activity,
           count(distinct rows.task_id) filter (where rows.generation_locked)::integer as locked_count
    from stage_rows as rows
  )
  select (select offering.offering_key::text from public.offerings as offering where offering.id = v_offering_id),
         summary.required_completed,
         summary.required_total,
         (summary.earned_total).numerator::text,
         (summary.earned_total).denominator::text,
         (summary.available_total).numerator::text,
         (summary.available_total).denominator::text,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end,
         private.task_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
         summary.locked_count
  from summary;
end
$function$;

create function public.list_my_task_submissions(
  p_offering_route_key text,
  p_task_key text,
  p_cursor_submitted_at timestamptz default null,
  p_cursor_submission_id uuid default null,
  p_limit integer default 50
)
returns table (
  submission_id uuid,
  task_id uuid,
  task_key text,
  task_version text,
  stage_key text,
  scoring_mode private.task_scoring_mode,
  verdict private.task_submission_verdict,
  automatic_points_awarded_numerator text,
  automatic_points_awarded_denominator text,
  attempt_number integer,
  generation_id uuid,
  submitted_at timestamptz,
  current_completed boolean,
  current_points_awarded_numerator text,
  current_points_awarded_denominator text,
  completion_source private.task_completion_source,
  review_event_id bigint,
  review_completed boolean,
  review_credit_numerator text,
  review_credit_denominator text,
  review_points_awarded_numerator text,
  review_points_awarded_denominator text,
  review_feedback text,
  reviewer_role private.offering_membership_role,
  reviewed_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
  v_task_id uuid;
  v_limit integer;
begin
  v_actor_profile_id := private.current_profile_id();

  select offering.id, task.id
  into v_offering_id, v_task_id
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
   and task.task_key = p_task_key
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where offering.route_key = p_offering_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select detail.submission_id,
         detail.task_id,
         detail.task_key::text,
         detail.task_version::text,
         detail.stage_key::text,
         detail.scoring_mode,
         detail.verdict,
         detail.automatic_points_awarded_numerator::text,
         detail.automatic_points_awarded_denominator::text,
         detail.attempt_number,
         detail.generation_id,
         detail.submitted_at,
         detail.current_completed,
         detail.current_points_awarded_numerator::text,
         detail.current_points_awarded_denominator::text,
         detail.completion_source,
         detail.review_event_id,
         detail.review_completed,
         detail.review_credit_numerator::text,
         detail.review_credit_denominator::text,
         detail.review_points_awarded_numerator::text,
         detail.review_points_awarded_denominator::text,
         detail.review_feedback,
         detail.reviewer_role,
         detail.reviewed_at
  from private.task_submission_details as detail
  where detail.profile_id = v_actor_profile_id
    and detail.offering_id = v_offering_id
    and detail.task_id = v_task_id
    and (
      p_cursor_submitted_at is null
      or detail.submitted_at < p_cursor_submitted_at
      or (
        detail.submitted_at = p_cursor_submitted_at
        and p_cursor_submission_id is not null
        and detail.submission_id < p_cursor_submission_id
      )
    )
  order by detail.submitted_at desc, detail.submission_id desc
  limit v_limit;
end
$function$;

create function public.get_my_task_submission(p_submission_id uuid)
returns table (
  submission_id uuid,
  task_id uuid,
  task_key text,
  task_version text,
  stage_key text,
  scoring_mode private.task_scoring_mode,
  verdict private.task_submission_verdict,
  automatic_points_awarded_numerator text,
  automatic_points_awarded_denominator text,
  attempt_number integer,
  generation_id uuid,
  submitted_answer text,
  answer_available boolean,
  submitted_at timestamptz,
  current_completed boolean,
  current_points_awarded_numerator text,
  current_points_awarded_denominator text,
  completion_source private.task_completion_source,
  review_event_id bigint,
  review_completed boolean,
  review_credit_numerator text,
  review_credit_denominator text,
  review_points_awarded_numerator text,
  review_points_awarded_denominator text,
  review_feedback text,
  reviewer_role private.offering_membership_role,
  reviewed_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  return query
  select detail.submission_id,
         detail.task_id,
         detail.task_key::text,
         detail.task_version::text,
         detail.stage_key::text,
         detail.scoring_mode,
         detail.verdict,
         detail.automatic_points_awarded_numerator::text,
         detail.automatic_points_awarded_denominator::text,
         detail.attempt_number,
         detail.generation_id,
         detail.submitted_answer,
         detail.answer_available,
         detail.submitted_at,
         detail.current_completed,
         detail.current_points_awarded_numerator::text,
         detail.current_points_awarded_denominator::text,
         detail.completion_source,
         detail.review_event_id,
         detail.review_completed,
         detail.review_credit_numerator::text,
         detail.review_credit_denominator::text,
         detail.review_points_awarded_numerator::text,
         detail.review_points_awarded_denominator::text,
         detail.review_feedback,
         detail.reviewer_role,
         detail.reviewed_at
  from private.task_submission_details as detail
  join private.active_participants as membership
    on membership.offering_id = detail.offering_id
   and membership.profile_id = detail.profile_id
  where detail.submission_id = p_submission_id
    and detail.profile_id = v_actor_profile_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_submission_not_found';
  end if;
end
$function$;

comment on function public.submit_task_answer(uuid, text, text, text) is
  'Participant-only current-generation submission with manual-review routing or Vault-backed HMAC verification, durable attempts, and atomic automatic awards.';
comment on function public.get_my_task_progress(text, text) is
  'Return the task identity, current participant stage completion, points, bookmark state, deadline, and generation-lock summary.';
comment on function public.get_my_offering_progress(text) is
  'Return current offering totals, repricing stable completed stages using published points without rewriting award history.';
comment on function public.list_my_task_submissions(text, text, timestamptz, uuid, integer) is
  'List the active participant own submission outcomes and latest review metadata without returning answer payloads.';
comment on function public.get_my_task_submission(uuid) is
  'Return one active participant own retained answer payload and latest review outcome.';

create function private.refresh_task_generation_locks()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  -- A points-only edit preserves completion. New unfinished required answer
  -- parts unlock generation, while bookmarks never impose a generation lock.
  update private.task_participant_states as state
  set generation_locked_at = case
    when private.task_required_answers_complete(new.id, state.profile_id) then coalesce(state.generation_locked_at, clock_timestamp())
    else null end
  where state.task_id = new.id;
  return new;
end
$function$;

create trigger tasks_refresh_generation_locks
after update of task_version_id on private.tasks
for each row when (old.task_version_id is distinct from new.task_version_id)
execute function private.refresh_task_generation_locks();
