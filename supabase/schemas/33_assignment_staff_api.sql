-- Offering-scoped staff scoring and review of authoritative progress and
-- submission evidence. List RPCs omit answer payloads; a separate detail RPC
-- exposes one retained answer only after offering-scoped authorization.

create function public.review_assignment_submission(
  p_offering_route_key text,
  p_submission_id uuid,
  p_completed boolean,
  p_points_awarded_numerator integer,
  p_points_awarded_denominator integer,
  p_feedback text,
  p_idempotency_key text
)
returns table (
  score_event_id bigint,
  submission_id uuid,
  profile_id uuid,
  assignment_id uuid,
  subpart_key text,
  completed boolean,
  points_awarded_numerator text,
  points_awarded_denominator text,
  credit_numerator text,
  credit_denominator text,
  feedback text,
  reviewer_profile_id uuid,
  reviewer_role private.offering_membership_role,
  reviewed_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
  v_offering_status private.offering_status;
  v_reviewer_role private.offering_membership_role;
  v_idempotency_key private.assignment_idempotency_key;
  v_feedback text;
  v_submission private.assignment_submissions%rowtype;
  v_current_assignment_version_id uuid;
  v_current_subpart_id uuid;
  v_requested_points private.rational_value;
  v_current_max_points private.rational_value;
  v_credit private.rational_value;
  v_existing_review private.assignment_score_events%rowtype;
  v_review private.assignment_score_events%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();

  if p_completed is null
    or p_points_awarded_numerator is null
    or p_points_awarded_denominator is null
    or p_idempotency_key is null
  then
    raise sqlstate 'PT400' using message = 'assignment_review_required';
  end if;
  if p_points_awarded_numerator < 0
    or p_points_awarded_denominator <= 0
    or (not p_completed and p_points_awarded_numerator <> 0)
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_review_points';
  end if;

  v_requested_points := private.reduce_rational(
    p_points_awarded_numerator,
    p_points_awarded_denominator
  );

  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;
  v_feedback := nullif(pg_catalog.btrim(p_feedback), '');
  if v_feedback is not null and (
    pg_catalog.char_length(v_feedback) > 10000
    or pg_catalog.octet_length(v_feedback) > 65536
  ) then
    raise sqlstate 'PT400' using message = 'assignment_review_feedback_too_large';
  end if;

  select offering.id
  into v_offering_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  -- Reviews are course-wide: they serialize with each other, so a retried
  -- idempotency key replays, and with the reviewer's own membership changes.
  perform 1 from public.offerings as offering where offering.id = v_offering_id for no key update;

  select offering.status, membership.role
  into v_offering_status, v_reviewer_role
  from public.offerings as offering
  join public.offering_memberships as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
   and membership.status = 'active'
   and membership.role in ('owner', 'instructor')
  where offering.id = v_offering_id;

  if not found then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  -- Matching retries remain stable after archival, but no new review may
  -- mutate the projection of an archived offering.
  select event_row.*
  into v_existing_review
  from private.assignment_score_events as event_row
  where event_row.event_kind = 'review'
    and event_row.reviewer_profile_id = v_actor_profile_id
    and event_row.offering_id = v_offering_id
    and event_row.idempotency_key = v_idempotency_key;

  if found then
    if v_existing_review.source_submission_id <> p_submission_id
      or v_existing_review.review_completed <> p_completed
      or v_existing_review.points_awarded_numerator <> (v_requested_points).numerator
      or v_existing_review.points_awarded_denominator <> (v_requested_points).denominator
      or v_existing_review.feedback is distinct from v_feedback
    then
      raise sqlstate 'PT409' using message = 'assignment_review_idempotency_conflict';
    end if;

    return query
    select v_existing_review.score_event_id,
           v_existing_review.source_submission_id,
           v_existing_review.profile_id,
           v_existing_review.assignment_id,
           v_existing_review.subpart_key::text,
           v_existing_review.review_completed,
           v_existing_review.points_awarded_numerator::text,
           v_existing_review.points_awarded_denominator::text,
           v_existing_review.credit_numerator::text,
           v_existing_review.credit_denominator::text,
           v_existing_review.feedback,
           v_existing_review.reviewer_profile_id,
           v_existing_review.reviewer_role,
           v_existing_review.created_at;
    return;
  end if;

  if v_offering_status = 'archived' then
    raise sqlstate 'PT409' using message = 'offering_archived_read_only';
  end if;

  select submission.*
  into v_submission
  from private.assignment_submissions as submission
  where submission.submission_id = p_submission_id
    and submission.offering_id = v_offering_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;

  select assignment.assignment_version_id,
         current_subpart.id
  into v_current_assignment_version_id,
       v_current_subpart_id
  from private.assignments as assignment
  join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = v_submission.subpart_key
  where assignment.id = v_submission.assignment_id
    and assignment.offering_id = v_submission.offering_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;

  v_current_max_points := private.assignment_version_subpart_points(
    v_current_assignment_version_id,
    v_current_subpart_id,
    1,
    1
  );

  if (v_requested_points).numerator * (v_current_max_points).denominator
    > (v_current_max_points).numerator * (v_requested_points).denominator
  then
    raise sqlstate 'PT400' using message = 'assignment_review_points_exceed_maximum';
  end if;

  v_credit := case
    when not p_completed then row(0::numeric, 1::numeric)::private.rational_value
    when (v_current_max_points).numerator = 0
      then row(1::numeric, 1::numeric)::private.rational_value
    else private.reduce_rational(
      (v_requested_points).numerator * (v_current_max_points).denominator,
      (v_requested_points).denominator * (v_current_max_points).numerator
    )
  end;

  perform 1
  from private.assignment_participant_states as state
  where state.profile_id = v_submission.profile_id
    and state.assignment_id = v_submission.assignment_id
    and state.offering_id = v_submission.offering_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_participant_state_missing';
  end if;

  insert into private.assignment_score_events (
    event_kind,
    profile_id,
    assignment_id,
    offering_id,
    assignment_version_id,
    generation_id,
    subpart_id,
    subpart_key,
    source_submission_id,
    attempt_number,
    credit_numerator,
    credit_denominator,
    points_awarded_numerator,
    points_awarded_denominator,
    reviewer_profile_id,
    reviewer_role,
    review_completed,
    feedback,
    idempotency_key
  )
  values (
    'review',
    v_submission.profile_id,
    v_submission.assignment_id,
    v_submission.offering_id,
    v_submission.assignment_version_id,
    v_submission.generation_id,
    v_submission.subpart_id,
    v_submission.subpart_key,
    v_submission.submission_id,
    v_submission.attempt_number,
    (v_credit).numerator,
    (v_credit).denominator,
    (v_requested_points).numerator,
    (v_requested_points).denominator,
    v_actor_profile_id,
    v_reviewer_role,
    p_completed,
    v_feedback,
    v_idempotency_key
  )
  returning * into v_review;

  if p_completed then
    insert into private.assignment_subpart_progress (
      profile_id,
      assignment_id,
      offering_id,
      assignment_version_id,
      subpart_id,
      subpart_key,
      source,
      source_generation_id,
      source_score_event_id,
      credit_numerator,
      credit_denominator,
      completed_at
    )
    values (
      v_submission.profile_id,
      v_submission.assignment_id,
      v_submission.offering_id,
      v_submission.assignment_version_id,
      v_submission.subpart_id,
      v_submission.subpart_key,
      'review',
      v_submission.generation_id,
      v_review.score_event_id,
      (v_credit).numerator,
      (v_credit).denominator,
      v_review.created_at
    )
    on conflict on constraint assignment_subpart_progress_pkey do update
    set offering_id = excluded.offering_id,
        assignment_version_id = excluded.assignment_version_id,
        subpart_id = excluded.subpart_id,
        source = excluded.source,
        source_generation_id = excluded.source_generation_id,
        source_score_event_id = excluded.source_score_event_id,
        credit_numerator = excluded.credit_numerator,
        credit_denominator = excluded.credit_denominator,
        completed_at = excluded.completed_at;
  else
    delete from private.assignment_subpart_progress as progress
    where progress.profile_id = v_submission.profile_id
      and progress.assignment_id = v_submission.assignment_id
      and progress.subpart_key = v_submission.subpart_key;
  end if;

  if private.assignment_required_answers_complete(
    v_submission.assignment_id,
    v_submission.profile_id
  ) then
    update private.assignment_participant_states as state
    set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
    where state.profile_id = v_submission.profile_id
      and state.assignment_id = v_submission.assignment_id
      and state.offering_id = v_submission.offering_id;

    update private.assignment_generations as generation
    set slot = null,
        status = 'cancelled',
        cancelled_at = clock_timestamp(),
        terminal_reason = 'required_subparts_reviewed'
    where generation.profile_id = v_submission.profile_id
      and generation.assignment_id = v_submission.assignment_id
      and generation.slot = 'pending';
  else
    update private.assignment_participant_states as state
    set generation_locked_at = null
    where state.profile_id = v_submission.profile_id
      and state.assignment_id = v_submission.assignment_id
      and state.offering_id = v_submission.offering_id;
  end if;

  return query
  select v_review.score_event_id,
         v_review.source_submission_id,
         v_review.profile_id,
         v_review.assignment_id,
         v_review.subpart_key::text,
         v_review.review_completed,
         v_review.points_awarded_numerator::text,
         v_review.points_awarded_denominator::text,
         v_review.credit_numerator::text,
         v_review.credit_denominator::text,
         v_review.feedback,
         v_review.reviewer_profile_id,
         v_review.reviewer_role,
         v_review.created_at;
end
$function$;

create function public.list_offering_assignment_scores(
  p_offering_route_key text,
  p_assignment_key text default null,
  p_cursor_event_id bigint default null,
  p_limit integer default 50
)
returns table (
  profile_id uuid,
  participant_display_name text,
  assignment_id uuid,
  assignment_key text,
  assignment_version text,
  subpart_key text,
  required boolean,
  weight integer,
  available_points_numerator text,
  available_points_denominator text,
  earned_points_numerator text,
  earned_points_denominator text,
  credit_numerator text,
  credit_denominator text,
  completion_source private.assignment_completion_source,
  generation_id uuid,
  score_event_id bigint,
  attempt_number integer,
  completed_at timestamptz,
  effective_deadline timestamptz,
  generation_locked boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
  v_limit integer;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,instructor}');

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select progress.profile_id,
         profile.display_name,
         progress.assignment_id,
         assignment.assignment_key::text,
         version.assignment_version::text,
         progress.subpart_key::text,
         subpart.is_required,
         subpart.weight::integer,
         available_points.numerator::text,
         available_points.denominator::text,
         earned_points.numerator::text,
         earned_points.denominator::text,
         progress.credit_numerator::text,
         progress.credit_denominator::text,
         progress.source::text::private.assignment_completion_source,
         progress.source_generation_id,
         event_row.score_event_id,
         event_row.attempt_number::integer,
         progress.completed_at,
         private.effective_assignment_deadline(
           progress.assignment_id,
           progress.offering_id,
           progress.profile_id
         ),
         state.generation_locked_at is not null
  from private.assignment_subpart_progress as progress
  join public.profiles as profile
    on profile.id = progress.profile_id
  join private.assignments as assignment
    on assignment.id = progress.assignment_id
   and assignment.offering_id = progress.offering_id
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = assignment.assignment_version_id
   and subpart.subpart_key = progress.subpart_key
  cross join lateral private.assignment_version_subpart_points(
    assignment.assignment_version_id,
    subpart.id,
    1,
    1
  ) as available_points
  cross join lateral private.assignment_version_subpart_points(
    assignment.assignment_version_id,
    subpart.id,
    progress.credit_numerator,
    progress.credit_denominator
  ) as earned_points
  join private.assignment_score_events as event_row
    on event_row.score_event_id = progress.source_score_event_id
  left join private.assignment_participant_states as state
    on state.profile_id = progress.profile_id
   and state.assignment_id = progress.assignment_id
   and state.offering_id = progress.offering_id
  where progress.offering_id = v_offering_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_event_id is null
      or event_row.score_event_id < p_cursor_event_id
    )
  order by event_row.score_event_id desc
  limit v_limit;
end
$function$;

create function public.list_offering_assignment_submissions(
  p_offering_route_key text,
  p_assignment_key text default null,
  p_cursor_submitted_at timestamptz default null,
  p_cursor_submission_id uuid default null,
  p_limit integer default 50
)
returns table (
  submission_id uuid,
  profile_id uuid,
  participant_display_name text,
  assignment_id uuid,
  assignment_key text,
  assignment_version text,
  subpart_key text,
  scoring_mode private.assignment_scoring_mode,
  verdict private.assignment_submission_verdict,
  automatic_points_awarded_numerator text,
  automatic_points_awarded_denominator text,
  attempt_number integer,
  generation_id uuid,
  submitted_at timestamptz,
  current_completed boolean,
  current_points_awarded_numerator text,
  current_points_awarded_denominator text,
  completion_source private.assignment_completion_source,
  review_event_id bigint,
  review_completed boolean,
  review_credit_numerator text,
  review_credit_denominator text,
  review_points_awarded_numerator text,
  review_points_awarded_denominator text,
  reviewed_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
  v_limit integer;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,instructor}');

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select detail.submission_id,
         detail.profile_id,
         participant.display_name,
         detail.assignment_id,
         detail.assignment_key::text,
         detail.assignment_version::text,
         detail.subpart_key::text,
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
         detail.reviewed_at
  from private.assignment_submission_details as detail
  join public.profiles as participant on participant.id = detail.profile_id
  where detail.offering_id = v_offering_id
    and (
      p_assignment_key is null
      or detail.assignment_key::text = p_assignment_key
    )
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

create function public.get_offering_assignment_submission(
  p_offering_route_key text,
  p_submission_id uuid
)
returns table (
  submission_id uuid,
  profile_id uuid,
  participant_display_name text,
  assignment_id uuid,
  assignment_key text,
  assignment_version text,
  subpart_key text,
  scoring_mode private.assignment_scoring_mode,
  verdict private.assignment_submission_verdict,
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
  completion_source private.assignment_completion_source,
  review_event_id bigint,
  review_completed boolean,
  review_credit_numerator text,
  review_credit_denominator text,
  review_points_awarded_numerator text,
  review_points_awarded_denominator text,
  review_feedback text,
  reviewer_profile_id uuid,
  reviewer_display_name text,
  reviewer_role private.offering_membership_role,
  reviewed_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_offering_id uuid;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,instructor}');

  return query
  select detail.submission_id,
         detail.profile_id,
         participant.display_name,
         detail.assignment_id,
         detail.assignment_key::text,
         detail.assignment_version::text,
         detail.subpart_key::text,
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
         detail.reviewer_profile_id,
         reviewer.display_name,
         detail.reviewer_role,
         detail.reviewed_at
  from private.assignment_submission_details as detail
  join public.profiles as participant on participant.id = detail.profile_id
  left join public.profiles as reviewer on reviewer.id = detail.reviewer_profile_id
  where detail.submission_id = p_submission_id
    and detail.offering_id = v_offering_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;
end
$function$;

comment on function public.review_assignment_submission(text, uuid, boolean, integer, integer, text, text) is
  'Append one offering-scoped owner/instructor review and atomically replace the current score/completion projection.';
comment on function public.list_offering_assignment_scores(text, text, bigint, integer) is
  'Owner/instructor offering-scoped progress review with an event-id keyset cursor; no answer or verifier material.';
comment on function public.list_offering_assignment_submissions(text, text, timestamptz, uuid, integer) is
  'Owner/instructor offering-scoped submission verdict review with a timestamp/UUID keyset cursor; no answer payload.';
comment on function public.get_offering_assignment_submission(text, uuid) is
  'Return one retained answer and latest review to an active owner/instructor of the same offering.';
