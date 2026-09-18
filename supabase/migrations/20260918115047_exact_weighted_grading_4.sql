SET local check_function_bodies = off;

CREATE TYPE "private"."exact_fraction_input" AS (
  "numerator"   private.exact_fraction_numerator,
  "denominator" private.exact_fraction_denominator
);

CREATE TYPE "private"."rational_value" AS (
  "numerator"   numeric,
  "denominator" numeric
);

ALTER TYPE "private"."assignment_subpart_input" ADD ATTRIBUTE "grading_mode" private.assignment_grading_mode CASCADE;

ALTER TYPE "private"."assignment_subpart_input" ADD ATTRIBUTE "weight" private.assignment_weight CASCADE;

CREATE OR REPLACE FUNCTION private.add_rational (
  p_state       private.rational_value,
  p_numerator   numeric,
  p_denominator numeric
)
  RETURNS private.rational_value
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
  select private.reduce_rational(
    (p_state).numerator * p_denominator
      + p_numerator * (p_state).denominator,
    (p_state).denominator * p_denominator
  );
$function$;

ALTER FUNCTION "private"."add_rational"(private.rational_value, numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_generation_vm_prerequisites_complete (
  p_generation_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.assignment_generations generation
              JOIN private.assignment_generation_artifacts artifact
                ON
                (((artifact.generation_id = generation.generation_id) AND (artifact.profile_id = generation.profile_id) AND (artifact.assignment_id = generation.assignment_id) AND
                (artifact.course_id = generation.course_id))))
              JOIN private.assignment_generation_operations builder_operation
                ON
                (((builder_operation.operation_id = artifact.operation_id) AND (builder_operation.operation_kind =
                'build_assignment_artifact'::private.assignment_generation_operation_kind) AND
                (builder_operation.status = 'completed'::private.assignment_generation_operation_status))))
           WHERE
             ((generation.generation_id = assignment_generation_vm_prerequisites_complete.p_generation_id) AND (generation.backend = 'vm'::private.assignment_backend) AND
             (generation.slot = 'pending'::private.assignment_generation_slot) AND (generation.status = 'pending'::private.assignment_generation_status) AND (NOT (EXISTS ( SELECT 1
                    FROM private.assignment_version_subparts subpart
                   WHERE
                     ((subpart.assignment_version_id = generation.assignment_version_id) AND (subpart.assignment_definition_id = generation.assignment_definition_id) AND
                     ((subpart.assignment_key)::text = (generation.assignment_key)::text) AND
                     (subpart.subpart_type = ANY (ARRAY['learner_answer'::private.assignment_subpart_type, 'shared_answer'::private.assignment_subpart_type])) AND
                     (subpart.grading_mode = 'automatic'::private.assignment_grading_mode) AND (NOT (EXISTS ( SELECT 1
                            FROM private.assignment_verifiers verifier
                           WHERE
                             ((verifier.assignment_version_id = subpart.assignment_version_id) AND (verifier.assignment_definition_id = subpart.assignment_definition_id) AND
                             ((verifier.assignment_key)::text = (subpart.assignment_key)::text) AND (verifier.subpart_id = subpart.id) AND
                             ((verifier.subpart_key)::text = (subpart.subpart_key)::text) AND
                             (((subpart.verifier_kind = 'shared'::private.assignment_verifier_kind) AND (verifier.verifier_kind = 'shared'::private.assignment_verifier_kind) AND
                             (verifier.generation_id IS NULL)) OR
                             ((subpart.verifier_kind = 'generated'::private.assignment_verifier_kind) AND (verifier.verifier_kind = 'generated'::private.assignment_verifier_kind)
                             AND (verifier.generation_id = generation.generation_id) AND (verifier.profile_id = generation.profile_id) AND
                             (verifier.assignment_id = generation.assignment_id) AND (verifier.course_id = generation.course_id))))))))))))))
  AS "exists";
END;

CREATE OR REPLACE FUNCTION private.assignment_submission_detail (
  p_submission_id uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    assignment_id                        uuid,
    course_id                            uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         text,
    verdict                              text,
    automatic_points_awarded_numerator   numeric,
    automatic_points_awarded_denominator numeric,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_answer                     text,
    answer_available                     boolean,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     numeric,
    current_points_awarded_denominator   numeric,
    completion_source                    text,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              numeric,
    review_credit_denominator            numeric,
    review_points_awarded_numerator      numeric,
    review_points_awarded_denominator    numeric,
    review_feedback                      text,
    reviewer_profile_id                  uuid,
    reviewer_role                        text,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select submission.submission_id,
         submission.profile_id,
         submission.assignment_id,
         submission.course_id,
         submission.assignment_key::text,
         version.assignment_version::text,
         submission.subpart_key::text,
         submitted_subpart.grading_mode::text,
         submission.verdict::text,
         submission.points_awarded_numerator::numeric,
         submission.points_awarded_denominator::numeric,
         submission.attempt_number::integer,
         submission.generation_id,
         answer.submitted_answer,
         answer.submission_id is not null,
         submission.submitted_at,
         progress.profile_id is not null,
         coalesce(current_points.numerator, 0),
         coalesce(current_points.denominator, 1),
         progress.source::text,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator,
         review.credit_denominator,
         review.points_awarded_numerator,
         review.points_awarded_denominator,
         review.feedback,
         review.reviewer_profile_id,
         review.reviewer_role::text,
         review.created_at
  from private.assignment_submissions as submission
  join private.assignment_versions as version
    on version.id = submission.assignment_version_id
   and version.assignment_definition_id = submission.assignment_definition_id
   and version.assignment_key = submission.assignment_key
  join private.assignment_version_subparts as submitted_subpart
    on submitted_subpart.id = submission.subpart_id
   and submitted_subpart.assignment_version_id = submission.assignment_version_id
   and submitted_subpart.assignment_definition_id = submission.assignment_definition_id
   and submitted_subpart.assignment_key = submission.assignment_key
   and submitted_subpart.subpart_key = submission.subpart_key
  join private.assignments as assignment
    on assignment.id = submission.assignment_id
   and assignment.course_id = submission.course_id
  left join private.assignment_versions as current_version
    on current_version.id = assignment.assignment_version_id
   and current_version.assignment_definition_id = assignment.assignment_definition_id
   and current_version.assignment_key = assignment.assignment_key
  left join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = submission.subpart_key
  left join lateral (
    select sum(subpart.weight)::numeric as total_weight
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = assignment.assignment_version_id
  ) as current_weights on true
  left join private.assignment_submission_answers as answer
    on answer.submission_id = submission.submission_id
   and answer.profile_id = submission.profile_id
   and answer.assignment_id = submission.assignment_id
   and answer.course_id = submission.course_id
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = submission.profile_id
   and progress.assignment_id = submission.assignment_id
   and progress.course_id = submission.course_id
   and progress.subpart_key = submission.subpart_key
  left join lateral private.weighted_points(
    current_version.points_numerator,
    current_version.points_denominator,
    current_subpart.weight,
    current_weights.total_weight,
    coalesce(progress.credit_numerator, 0),
    coalesce(progress.credit_denominator, 1)
  ) as current_points on true
  left join lateral (
    select event_row.*
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.source_submission_id = submission.submission_id
    order by event_row.grading_event_id desc
    limit 1
  ) as review on true
  where submission.submission_id = p_submission_id;
$function$;

ALTER FUNCTION "private"."assignment_submission_detail"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_subpart_scores (
  p_profile_id    uuid,
  p_course_id     uuid,
  p_assignment_id uuid DEFAULT NULL::uuid
)
  RETURNS TABLE (
    assignment_id                uuid,
    subpart_id                   uuid,
    subpart_key                  private.assignment_subpart_key,
    subpart_type                 private.assignment_subpart_type,
    is_required                  boolean,
    weight                       integer,
    available_points_numerator   numeric,
    available_points_denominator numeric,
    earned_points_numerator      numeric,
    earned_points_denominator    numeric,
    completed                    boolean,
    completion_source            text,
    bookmarked                   boolean,
    generation_locked            boolean,
    has_activity                 boolean
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with contracts as (
    select assignment.id as assignment_id,
           assignment.course_id,
           assignment.assignment_definition_id,
           assignment.assignment_key,
           version.points_numerator,
           version.points_denominator,
           subpart.id as subpart_id,
           subpart.subpart_key,
           subpart.subpart_type,
           subpart.is_required,
           subpart.weight,
           sum(subpart.weight) over (partition by assignment.id) as total_weight
    from private.assignments as assignment
    join private.assignment_versions as version
      on version.id = assignment.assignment_version_id
     and version.assignment_definition_id = assignment.assignment_definition_id
     and version.assignment_key = assignment.assignment_key
    join private.assignment_version_subparts as subpart
      on subpart.assignment_version_id = assignment.assignment_version_id
     and subpart.assignment_definition_id = assignment.assignment_definition_id
     and subpart.assignment_key = assignment.assignment_key
    where assignment.course_id = p_course_id
      and (p_assignment_id is null or assignment.id = p_assignment_id)
  )
  select contract.assignment_id, contract.subpart_id, contract.subpart_key,
    contract.subpart_type, contract.is_required, contract.weight::integer,
    (available).numerator, (available).denominator,
    (earned).numerator, (earned).denominator,
    case when contract.subpart_type = 'bookmark' then coalesce(bookmark.completed, false)
      else progress.profile_id is not null end,
    case when contract.subpart_type = 'bookmark' and bookmark.completed then 'bookmark'
      when contract.subpart_type <> 'bookmark' and progress.profile_id is not null
        then progress.source::text end,
    coalesce(bookmark.completed, false), state.generation_locked_at is not null,
    state.started_at is not null or progress.profile_id is not null or bookmark.profile_id is not null
  from contracts as contract
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = p_profile_id and progress.assignment_id = contract.assignment_id
   and progress.subpart_key = contract.subpart_key
   and progress.assignment_definition_id = contract.assignment_definition_id
   and progress.assignment_key = contract.assignment_key
  left join private.assignment_bookmarks as bookmark
    on bookmark.profile_id = p_profile_id and bookmark.assignment_id = contract.assignment_id
   and bookmark.subpart_key = contract.subpart_key
   and bookmark.assignment_definition_id = contract.assignment_definition_id
   and bookmark.assignment_key = contract.assignment_key
  left join private.assignment_learner_states as state
    on state.profile_id = p_profile_id and state.assignment_id = contract.assignment_id
   and state.course_id = contract.course_id
  cross join lateral private.weighted_points(
    contract.points_numerator,
    contract.points_denominator,
    contract.weight,
    contract.total_weight,
    1,
    1
  ) as available
  cross join lateral private.weighted_points(
    contract.points_numerator,
    contract.points_denominator,
    contract.weight,
    contract.total_weight,
    coalesce(progress.credit_numerator, 0),
    coalesce(progress.credit_denominator, 1)
  ) as earned;
$function$;

CREATE OR REPLACE FUNCTION private.assignment_required_answers_complete (
  p_assignment_id uuid,
  p_profile_id    uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((count(*) > 0) AND bool_and(score.completed))
    FROM (private.assignments assignment
      CROSS JOIN LATERAL private.assignment_subpart_scores(assignment_required_answers_complete.p_profile_id, assignment.course_id, assignment.id)
        score(assignment_id, subpart_id, subpart_key, subpart_type, is_required, weight, available_points_numerator, available_points_denominator, earned_points_numerator,
        earned_points_denominator, completed, completion_source, bookmarked, generation_locked, has_activity))
   WHERE
     ((assignment.id = assignment_required_answers_complete.p_assignment_id) AND score.is_required AND (score.subpart_type = ANY
     (ARRAY['learner_answer'::private.assignment_subpart_type, 'shared_answer'::private.assignment_subpart_type])));
END;

ALTER FUNCTION "private"."assignment_required_answers_complete"(uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_version_subpart_points (
  p_assignment_version_id uuid,
  p_subpart_id            uuid,
  p_credit_numerator      numeric,
  p_credit_denominator    numeric
)
  RETURNS private.rational_value
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select private.weighted_points(
    version.points_numerator,
    version.points_denominator,
    subpart.weight,
    weights.total_weight,
    p_credit_numerator,
    p_credit_denominator
  )
  from private.assignment_versions as version
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = version.id
   and subpart.assignment_definition_id = version.assignment_definition_id
   and subpart.assignment_key = version.assignment_key
   and subpart.id = p_subpart_id
  cross join lateral (
    select sum(weight)::numeric as total_weight
    from private.assignment_version_subparts
    where assignment_version_id = version.id
  ) as weights
  where version.id = p_assignment_version_id;
$function$;

ALTER FUNCTION "private"."assignment_version_subpart_points"(uuid, uuid, numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_assignment_artifact_build (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_artifact_ref    text,
  p_artifact_digest text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    slot              text,
    artifact_digest   text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_artifact private.assignment_generation_artifacts%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_artifact_ref is null or p_artifact_digest is null
  then
    raise sqlstate 'PT400' using message = 'artifact_completion_request_required';
  end if;

  if p_artifact_ref <> btrim(p_artifact_ref)
    or char_length(p_artifact_ref) not between 1 and 2048
    or p_artifact_ref ~ '[[:cntrl:]]'
    or p_artifact_digest !~ '^[0-9a-f]{64}$'
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.status = 'completed' then
    select artifact.*
    into v_artifact
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_operation.generation_id
      and artifact.profile_id = v_operation.profile_id
      and artifact.assignment_id = v_operation.assignment_id
      and artifact.course_id = v_operation.course_id;

    if not found
      or v_artifact.artifact_ref <> p_artifact_ref
      or v_artifact.artifact_digest <> p_artifact_digest
    then
      raise sqlstate 'PT409' using message = 'artifact_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id
      and generation.profile_id = v_operation.profile_id
      and generation.assignment_id = v_operation.assignment_id
      and generation.course_id = v_operation.course_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_artifact.artifact_digest;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if not exists (
    select 1
    from private.assignment_versions as version
    join private.worker_assignment_support as support
      on support.worker_host_id = v_worker_host_id
     and support.assignment_backend = v_generation.backend
     and private.assignment_version_satisfies_range(
       version.assignment_version,
       support.assignment_version_range
     )
     and support.capabilities @> version.required_capabilities
     and support.labels @> version.required_labels
    where version.id = v_generation.assignment_version_id
      and version.assignment_definition_id = v_generation.assignment_definition_id
      and version.assignment_key = v_generation.assignment_key
  ) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;

  if exists (
    select 1
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'artifact_already_committed';
  end if;

  if exists (
    select 1
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer')
      and subpart.grading_mode = 'automatic'
      and not exists (
        select 1
        from private.assignment_verifiers as verifier
        where verifier.assignment_version_id = subpart.assignment_version_id
          and verifier.assignment_definition_id = subpart.assignment_definition_id
          and verifier.assignment_key = subpart.assignment_key
          and verifier.subpart_id = subpart.id
          and verifier.subpart_key = subpart.subpart_key
          and (
            (
              subpart.verifier_kind = 'shared'
              and verifier.verifier_kind = 'shared'
              and verifier.generation_id is null
            )
            or (
              subpart.verifier_kind = 'generated'
              and verifier.verifier_kind = 'generated'
              and verifier.generation_id = v_generation.generation_id
              and verifier.profile_id = v_generation.profile_id
              and verifier.assignment_id = v_generation.assignment_id
              and verifier.course_id = v_generation.course_id
            )
          )
      )
  ) then
    raise sqlstate 'PT409' using message = 'assignment_verifiers_incomplete';
  end if;

  insert into private.assignment_generation_artifacts (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_id,
    operation_kind,
    artifact_ref,
    artifact_digest
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    p_artifact_ref,
    p_artifact_digest
  )
  returning * into v_artifact;

  if v_generation.backend = 'artifact' then
    update private.assignment_generations as generation
    set slot = null,
        status = 'superseded',
        superseded_at = clock_timestamp()
    where generation.profile_id = v_generation.profile_id
      and generation.assignment_id = v_generation.assignment_id
      and generation.slot = 'current';

    update private.assignment_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning generation.* into v_generation;
  end if;

  update private.assignment_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  if v_generation.backend = 'vm' then
    perform private.enqueue_assignment_operation(
      v_generation.generation_id,
      'provision_vm'
    );
  end if;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text,
         v_generation.slot::text,
         v_artifact.artifact_digest;
end
$function$;

CREATE OR REPLACE FUNCTION private.parse_assignment_subpart_input (
  p_value jsonb
)
  RETURNS private.assignment_subpart_input
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare v_part private.assignment_subpart_input;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"subpart_key":"string","subpart_type":"string","weight":"number","is_required":"boolean"}',
    '{"grading_mode":"string","normalizer":"string","verifier_kind":"string","max_answer_bytes":"number","shared_answer":"string","pepper_id":"string"}')
    or (p_value->>'weight') !~ '^[0-9]+$'
    or (p_value->>'max_answer_bytes') !~ '^[0-9]+$' then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;
  v_part := jsonb_populate_record(null::private.assignment_subpart_input, p_value);
  v_part.grading_mode := coalesce(v_part.grading_mode, 'automatic');
  if not private.valid_assignment_subpart_contract(v_part.subpart_type, v_part.weight,
    v_part.normalizer, v_part.verifier_kind, v_part.max_answer_bytes, v_part.grading_mode)
    or (v_part.grading_mode = 'automatic' and v_part.verifier_kind = 'shared'
      and (v_part.shared_answer is null or v_part.pepper_id is null))
    or ((v_part.grading_mode <> 'automatic' or v_part.verifier_kind is distinct from 'shared')
      and (v_part.shared_answer is not null or v_part.pepper_id is not null)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;
  return v_part;
end
$function$;

CREATE OR REPLACE FUNCTION private.parse_exact_fraction_input (
  p_value jsonb
)
  RETURNS private.exact_fraction_input
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_fraction private.exact_fraction_input;
begin
  if not private.jsonb_matches_object_shape(
    p_value,
    '{"numerator":"number","denominator":"number"}'
  )
    or (p_value->>'numerator') !~ '^(0|[1-9][0-9]{0,9})$'
    or (p_value->>'denominator') !~ '^[1-9][0-9]{0,9}$'
  then
    raise sqlstate 'PT400' using message = 'invalid_exact_fraction';
  end if;

  begin
    v_fraction := jsonb_populate_record(null::private.exact_fraction_input, p_value);
  exception
    when numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_exact_fraction';
  end;

  if not private.valid_reduced_fraction(v_fraction.numerator, v_fraction.denominator) then
    raise sqlstate 'PT400' using message = 'invalid_exact_fraction';
  end if;

  return v_fraction;
end
$function$;

ALTER FUNCTION "private"."parse_exact_fraction_input"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_assignment_release (
  p_offering_key        text,
  p_release_id          uuid,
  p_assignments         jsonb,
  p_expected_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course public.courses%rowtype;
  v_item jsonb;
  v_part_json jsonb;
  v_part private.assignment_subpart_input;
  v_points private.exact_fraction_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.assignment_capability[];
  v_mapping jsonb := '[]'::jsonb;
  v_offering jsonb := '[]'::jsonb;
  v_count integer;
begin
  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array'
    or p_release_id is null or p_expected_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  if jsonb_array_length(p_assignments) = 0 then
    raise sqlstate 'PT400' using message = 'empty_assignment_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_assignments) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"assignment_key":"string","assignment_version":"string","backend":"string","group_key":"string","points":"object","subparts":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string"}'))
    or (select count(*) <> count(distinct value->>'assignment_key') from jsonb_array_elements(p_assignments)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  select * into v_course from public.courses where offering_key = p_offering_key for update;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if v_course.status = 'archived' then
    raise sqlstate 'PT409' using message = 'course_offering_archived';
  end if;
  if v_course.course_definition_release_id not in (p_expected_release_id, p_release_id) then
    raise sqlstate 'PT409' using message = 'course_release_changed';
  end if;
  if not exists (select 1 from private.course_definition_releases
    where id = p_release_id and course_definition_key = v_course.course_definition_key) then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;
  -- Match the lower-level release publisher's lock order before registering
  -- subparts. Sort natural keys so multi-assignment publications also agree.
  perform pg_advisory_xact_lock(hashtextextended('assignment-release:' || p_release_id::text, 0));
  for v_item in select value from jsonb_array_elements(p_assignments) order by value->>'assignment_key'
  loop
    v_definition_id := private.register_assignment_definition(v_course.course_definition_key, v_item->>'assignment_key');
    v_points := private.parse_exact_fraction_input(v_item->'points');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;
    select coalesce(array_agg(value::private.assignment_capability), '{}'::private.assignment_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_assignment_version(v_definition_id, v_item->>'assignment_version',
      (v_item->>'backend')::private.assignment_backend, v_points.numerator,
      v_points.denominator, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'subparts') as part(value)
      group by value->>'subpart_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_assignment_subpart';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'subparts') order by value->>'subpart_key'
    loop
      v_part := private.parse_assignment_subpart_input(v_part_json);
      if v_item->>'backend' = 'static'
        and v_part.grading_mode = 'automatic'
        and v_part.verifier_kind = 'generated'
      then
        raise sqlstate 'PT400' using message = 'static_assignment_requires_shared_verifier';
      end if;
      perform private.register_assignment_version_subpart(v_version_id, v_part.subpart_key,
        v_part.subpart_type, v_part.weight, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes, v_part.grading_mode);
      if v_part.grading_mode = 'automatic' and v_part.verifier_kind = 'shared' then
        perform private.register_shared_assignment_verifier(v_version_id, v_part.subpart_key,
          v_part.shared_answer, v_part.pepper_id);
      end if;
    end loop;
    if (select count(*) from private.assignment_version_subparts where assignment_version_id = v_version_id)
      <> jsonb_array_length(v_item->'subparts') then
      raise sqlstate 'PT409' using message = 'assignment_subpart_set_mismatch';
    end if;
    v_mapping := v_mapping || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'assignment_version', v_item->>'assignment_version');
    v_offering := v_offering || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'group_key', v_item->>'group_key', 'submission_deadline', v_item->>'submission_deadline');
  end loop;
  perform private.publish_course_release_assignments(p_release_id, v_mapping);
  if (select count(*) from private.course_release_assignments where course_definition_release_id = p_release_id)
    <> jsonb_array_length(p_assignments) then
    raise sqlstate 'PT409' using message = 'release_assignment_set_mismatch';
  end if;
  update public.courses set course_definition_release_id = p_release_id
  where id = v_course.id and course_definition_release_id <> p_release_id;
  v_count := private.publish_course_offering_assignments(p_offering_key, v_offering);
  return v_count;
end
$function$;

CREATE OR REPLACE FUNCTION private.publish_course_release_assignments (
  p_course_definition_release_id uuid,
  p_assignments                  jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_definition_key text;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing_version_id uuid;
  v_points_numerator integer;
  v_total_weight bigint;
  v_inserted integer := 0;
  v_already_published boolean;
begin
  if p_course_definition_release_id is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
  end if;

  -- One atomic mapping set per release; identical/subset retries are safe.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'assignment-release:' || p_course_definition_release_id::text, 0
  ));
  select exists (
    select 1 from private.course_release_assignments
    where course_definition_release_id = p_course_definition_release_id
  ) into v_already_published;

  select release.course_definition_key
  into v_course_definition_key
  from private.course_definition_releases as release
  where release.id = p_course_definition_release_id;

  if v_course_definition_key is null then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
    order by value->>'assignment_key'
  loop
    if v_item->>'assignment_key' is null or v_item->>'assignment_version' is null then
      raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_assignment_version := (v_item->>'assignment_version')::private.assignment_semver;

    select definition.id
    into v_definition_id
    from private.assignment_definitions as definition
    where definition.course_definition_key = v_course_definition_key
      and definition.assignment_key = v_assignment_key;

    select version.id, version.points_numerator
    into v_version_id, v_points_numerator
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition_id
      and version.assignment_version = v_assignment_version;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_version_not_registered';
    end if;

    select coalesce(sum(subpart.weight), 0)
    into v_total_weight
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_version_id;

    if v_points_numerator > 0 and v_total_weight = 0 then
      raise sqlstate 'PT400' using message = 'invalid_assignment_weight_total';
    end if;

    if v_already_published and not exists (
      select 1 from private.course_release_assignments
      where course_definition_release_id = p_course_definition_release_id
        and assignment_key = v_assignment_key
    ) then
      raise sqlstate 'PT409' using message = 'release_assignment_set_published';
    end if;

    insert into private.course_release_assignments (
      course_definition_release_id,
      course_definition_key,
      assignment_definition_id,
      assignment_version_id,
      assignment_key
    )
    values (
      p_course_definition_release_id,
      v_course_definition_key,
      v_definition_id,
      v_version_id,
      v_assignment_key
    )
    on conflict (course_definition_release_id, assignment_key) do nothing
    returning assignment_version_id into v_existing_version_id;

    if v_existing_version_id is null then
      select release_assignment.assignment_version_id
      into strict v_existing_version_id
      from private.course_release_assignments as release_assignment
      where release_assignment.course_definition_release_id = p_course_definition_release_id
        and release_assignment.assignment_key = v_assignment_key;

      if v_existing_version_id <> v_version_id then
        raise sqlstate 'PT409' using message = 'release_assignment_mapping_conflict';
      end if;
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return v_inserted;
end
$function$;

CREATE OR REPLACE FUNCTION private.purge_assignment_submission_answers (
  p_limit integer DEFAULT 1000
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_limit integer;
  v_deleted integer;
begin
  v_limit := coalesce(p_limit, 1000);
  if v_limit < 1 or v_limit > 10000 then
    raise sqlstate 'PT400' using message = 'invalid_retention_batch_size';
  end if;

  with candidates as (
    select answer.submission_id
    from private.assignment_submission_answers as answer
    join private.assignment_submissions as submission
      on submission.submission_id = answer.submission_id
    left join lateral (
      select event_row.created_at
      from private.assignment_grading_events as event_row
      where event_row.event_kind = 'review'
        and event_row.source_submission_id = submission.submission_id
      order by event_row.grading_event_id desc
      limit 1
    ) as latest_review on true
    where submission.answer_retention_until <= clock_timestamp()
      and (
        submission.verdict <> 'submitted_for_review'
        or latest_review.created_at is not null
      )
      and greatest(
        submission.answer_retention_until,
        coalesce(
          latest_review.created_at + interval '90 days',
          submission.answer_retention_until
        )
      ) <= clock_timestamp()
    order by greatest(
      submission.answer_retention_until,
      coalesce(
        latest_review.created_at + interval '90 days',
        submission.answer_retention_until
      )
    ), answer.submission_id
    limit v_limit
  )
  delete from private.assignment_submission_answers as answer
  using candidates
  where answer.submission_id = candidates.submission_id;

  get diagnostics v_deleted = row_count;
  return v_deleted;
end
$function$;

CREATE OR REPLACE FUNCTION private.reduce_rational (
  p_numerator   numeric,
  p_denominator numeric
)
  RETURNS private.rational_value
  LANGUAGE plpgsql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
declare
  v_divisor numeric;
begin
  if p_numerator < 0
    or p_denominator <= 0
    or p_numerator <> pg_catalog.trunc(p_numerator)
    or p_denominator <> pg_catalog.trunc(p_denominator)
  then
    raise invalid_parameter_value using message = 'invalid_rational';
  end if;

  v_divisor := pg_catalog.gcd(p_numerator, p_denominator);
  return row(
    pg_catalog.div(p_numerator, v_divisor),
    pg_catalog.div(p_denominator, v_divisor)
  )::private.rational_value;
end
$function$;

ALTER FUNCTION "private"."reduce_rational"(numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_version (
  p_assignment_definition_id uuid,
  p_assignment_version       text,
  p_backend                  private.assignment_backend,
  p_points_numerator         integer,
  p_points_denominator       integer                         DEFAULT 1,
  p_required_capabilities    private.assignment_capability[] DEFAULT '{}'::private.assignment_capability[],
  p_required_labels          jsonb                           DEFAULT '{}'::jsonb,
  p_content_digest           text                            DEFAULT NULL::text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_version_id uuid;
  v_version private.assignment_semver;
  v_definition private.assignment_definitions%rowtype;
  v_existing private.assignment_versions%rowtype;
begin
  v_version := p_assignment_version::private.assignment_semver;

  if not private.valid_reduced_fraction(p_points_numerator, p_points_denominator)
    or p_points_numerator > 1000000000
    or p_points_denominator > 1000000000
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_points';
  end if;

  select definition.*
  into v_definition
  from private.assignment_definitions as definition
  where definition.id = p_assignment_definition_id;

  if v_definition.id is null then
    raise sqlstate 'PT404' using message = 'assignment_definition_not_found';
  end if;

  insert into private.assignment_versions (
    assignment_definition_id,
    course_definition_key,
    assignment_key,
    assignment_version,
    backend,
    points_numerator,
    points_denominator,
    required_capabilities,
    required_labels,
    content_digest
  )
  values (
    v_definition.id,
    v_definition.course_definition_key,
    v_definition.assignment_key,
    v_version,
    p_backend,
    p_points_numerator,
    p_points_denominator,
    coalesce(p_required_capabilities, '{}'),
    coalesce(p_required_labels, '{}'),
    p_content_digest
  )
  on conflict (assignment_definition_id, assignment_version) do nothing
  returning id into v_version_id;

  if v_version_id is null then
    select version.*
    into strict v_existing
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition.id
      and version.assignment_version = v_version;

    if v_existing.backend <> p_backend
      or v_existing.points_numerator <> p_points_numerator
      or v_existing.points_denominator <> p_points_denominator
      or v_existing.required_capabilities <> coalesce(p_required_capabilities, '{}')
      or v_existing.required_labels <> coalesce(p_required_labels, '{}')
      or v_existing.content_digest is distinct from p_content_digest
    then
      raise sqlstate 'PT409' using message = 'assignment_version_metadata_mismatch';
    end if;

    v_version_id := v_existing.id;
  end if;

  return v_version_id;
end
$function$;

ALTER FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, integer, integer, private.assignment_capability[], jsonb, text) OWNER TO
  "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_version_subpart (
  p_assignment_version_id uuid,
  p_subpart_key           text,
  p_subpart_type          private.assignment_subpart_type,
  p_weight                integer                          DEFAULT 0,
  p_is_required           boolean                          DEFAULT true,
  p_normalizer            private.assignment_normalizer    DEFAULT NULL::private.assignment_normalizer,
  p_verifier_kind         private.assignment_verifier_kind DEFAULT NULL::private.assignment_verifier_kind,
  p_max_answer_bytes      integer                          DEFAULT NULL::integer,
  p_grading_mode          private.assignment_grading_mode  DEFAULT 'automatic'::private.assignment_grading_mode
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_subpart_id uuid;
  v_subpart_key private.assignment_subpart_key;
  v_version private.assignment_versions%rowtype;
  v_existing private.assignment_version_subparts%rowtype;
begin
  v_subpart_key := p_subpart_key::private.assignment_subpart_key;

  select version.*
  into v_version
  from private.assignment_versions as version
  where version.id = p_assignment_version_id;

  if v_version.id is null then
    raise sqlstate 'PT404' using message = 'assignment_version_not_found';
  end if;

  insert into private.assignment_version_subparts (
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key,
    subpart_type,
    weight,
    is_required,
    grading_mode,
    normalizer,
    verifier_kind,
    max_answer_bytes
  )
  values (
    v_version.id,
    v_version.assignment_definition_id,
    v_version.assignment_key,
    v_subpart_key,
    p_subpart_type,
    p_weight,
    p_is_required,
    p_grading_mode,
    p_normalizer,
    p_verifier_kind,
    p_max_answer_bytes
  )
  on conflict (assignment_version_id, subpart_key) do nothing
  returning id into v_subpart_id;

  if v_subpart_id is null then
    select subpart.*
    into strict v_existing
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_version.id
      and subpart.subpart_key = v_subpart_key;

    if v_existing.subpart_type <> p_subpart_type
      or v_existing.weight <> p_weight
      or v_existing.is_required <> p_is_required
      or v_existing.grading_mode <> p_grading_mode
      or v_existing.normalizer is distinct from p_normalizer
      or v_existing.verifier_kind is distinct from p_verifier_kind
      or v_existing.max_answer_bytes is distinct from p_max_answer_bytes
    then
      raise sqlstate 'PT409' using message = 'assignment_subpart_metadata_mismatch';
    end if;

    v_subpart_id := v_existing.id;
  end if;

  return v_subpart_id;
end
$function$;

ALTER FUNCTION
  "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
  integer, private.assignment_grading_mode) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_generated_assignment_verifier (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_subpart_key     text,
  p_expected_answer text,
  p_pepper_key_id   uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_subpart private.assignment_version_subparts%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.assignment_verifiers%rowtype;
  v_verifier_id uuid;
  v_previous private.assignment_verifiers%rowtype;
  v_previous_digest bytea;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_subpart_key is null or p_expected_answer is null or p_pepper_key_id is null
  then
    raise sqlstate 'PT400' using message = 'generated_verifier_request_required';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.status <> 'claimed'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  select subpart.*
  into v_subpart
  from private.assignment_version_subparts as subpart
  where subpart.assignment_version_id = v_generation.assignment_version_id
    and subpart.assignment_definition_id = v_generation.assignment_definition_id
    and subpart.assignment_key = v_generation.assignment_key
    and subpart.subpart_key = p_subpart_key
    and subpart.subpart_type in ('learner_answer', 'shared_answer')
    and subpart.grading_mode = 'automatic'
    and subpart.verifier_kind = 'generated';

  if not found then
    raise sqlstate 'PT404' using message = 'generated_verifier_subpart_not_found';
  end if;

  if octet_length(p_expected_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.assignment_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  if v_expected_digest <> private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  -- The learner-assignment lock above serializes registration and promotion.
  -- Compare using each historical pepper so rotation cannot permit flag reuse.
  -- A missing historical key fails closed rather than silently skipping history.
  for v_previous in
    select verifier.*
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'generated'
      and verifier.profile_id = v_generation.profile_id
      and verifier.assignment_id = v_generation.assignment_id
      and verifier.subpart_key = v_subpart.subpart_key
      and verifier.generation_id <> v_generation.generation_id
  loop
    v_previous_digest := private.assignment_hmac_digest(
      v_previous.pepper_key_id, v_normalized_answer
    );
    if v_previous_digest is null then
      raise sqlstate 'PT409' using message = 'verifier_history_unavailable';
    end if;
    if v_previous_digest = v_previous.expected_digest then
      raise sqlstate 'PT409' using message = 'generated_answer_reused';
    end if;
  end loop;

  insert into private.assignment_verifiers (
    verifier_kind,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_id,
    subpart_key,
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'generated',
    v_subpart.assignment_version_id,
    v_subpart.assignment_definition_id,
    v_subpart.assignment_key,
    v_subpart.id,
    v_subpart.subpart_key,
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (generation_id, subpart_id) where verifier_kind = 'generated'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'generated'
      and verifier.generation_id = v_generation.generation_id
      and verifier.profile_id = v_generation.profile_id
      and verifier.assignment_id = v_generation.assignment_id
      and verifier.course_id = v_generation.course_id
      and verifier.subpart_id = v_subpart.id;

    if v_existing.pepper_key_id <> p_pepper_key_id
      or v_existing.algorithm <> 'hmac-sha256-v1'
      or v_existing.expected_digest <> v_expected_digest
    then
      raise sqlstate 'PT409' using message = 'generated_verifier_conflict';
    end if;

    v_verifier_id := v_existing.verifier_id;
  end if;

  return v_verifier_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.register_shared_assignment_verifier (
  p_assignment_version_id uuid,
  p_subpart_key           text,
  p_expected_answer       text,
  p_pepper_key_id         uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_subpart private.assignment_version_subparts%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.assignment_verifiers%rowtype;
  v_verifier_id uuid;
begin
  if p_expected_answer is null then
    raise sqlstate 'PT400' using message = 'expected_answer_required';
  end if;

  select subpart.*
  into v_subpart
  from private.assignment_version_subparts as subpart
  where subpart.assignment_version_id = p_assignment_version_id
    and subpart.subpart_key = p_subpart_key;

  if not found
    or v_subpart.grading_mode <> 'automatic'
    or v_subpart.verifier_kind <> 'shared'
    or v_subpart.subpart_type = 'bookmark'
  then
    raise sqlstate 'PT404' using message = 'assignment_subpart_not_found';
  end if;

  if octet_length(p_expected_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.assignment_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  -- Compute a second digest before publication so a malformed Vault or crypto
  -- result cannot create a verifier that can never be self-tested.
  if v_expected_digest <> private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  insert into private.assignment_verifiers (
    verifier_kind,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_id,
    subpart_key,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'shared',
    v_subpart.assignment_version_id,
    v_subpart.assignment_definition_id,
    v_subpart.assignment_key,
    v_subpart.id,
    v_subpart.subpart_key,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (assignment_version_id, subpart_id) where verifier_kind = 'shared'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'shared'
      and verifier.assignment_version_id = v_subpart.assignment_version_id
      and verifier.subpart_id = v_subpart.id;

    if v_existing.pepper_key_id <> p_pepper_key_id
      or v_existing.algorithm <> 'hmac-sha256-v1'
      or v_existing.expected_digest <> v_expected_digest
    then
      raise sqlstate 'PT409' using message = 'shared_verifier_conflict';
    end if;

    v_verifier_id := v_existing.verifier_id;
  end if;

  return v_verifier_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.valid_assignment_subpart_contract (
  p_type             private.assignment_subpart_type,
  p_weight           integer,
  p_normalizer       private.assignment_normalizer,
  p_verifier_kind    private.assignment_verifier_kind,
  p_max_answer_bytes integer,
  p_grading_mode     private.assignment_grading_mode  DEFAULT 'automatic'::private.assignment_grading_mode
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(p_weight >= 0 and (
    (p_type = 'bookmark' and p_weight = 0 and p_normalizer is null
      and p_verifier_kind is null and p_max_answer_bytes is null
      and p_grading_mode = 'automatic')
    or (p_grading_mode = 'automatic'
      and p_type in ('learner_answer', 'shared_answer')
      and (p_type <> 'shared_answer' or p_weight = 0)
      and p_normalizer is not null and p_verifier_kind is not null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
    or (p_grading_mode = 'manual'
      and p_type = 'learner_answer'
      and p_normalizer is null and p_verifier_kind is null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
  ), false);
$function$;

ALTER FUNCTION
  "private"."valid_assignment_subpart_contract"(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer,
  private.assignment_grading_mode) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_credit_rational (
  p_numerator   numeric,
  p_denominator numeric
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select private.valid_reduced_rational(p_numerator, p_denominator)
    and p_numerator <= p_denominator;
$function$;

ALTER FUNCTION "private"."valid_credit_rational"(numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_reduced_fraction (
  p_numerator   integer,
  p_denominator integer
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(
    p_numerator >= 0
    and p_denominator > 0
    and pg_catalog.gcd(p_numerator, p_denominator) = 1,
    false
  );
$function$;

ALTER FUNCTION "private"."valid_reduced_fraction"(integer, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_reduced_rational (
  p_numerator   numeric,
  p_denominator numeric
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(
    p_numerator >= 0
    and p_denominator > 0
    and p_numerator = pg_catalog.trunc(p_numerator)
    and p_denominator = pg_catalog.trunc(p_denominator)
    and pg_catalog.gcd(p_numerator, p_denominator) = 1,
    false
  );
$function$;

ALTER FUNCTION "private"."valid_reduced_rational"(numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_assignment_grading_event()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_submission private.assignment_submissions%rowtype;
  v_reviewer_role private.course_membership_role;
  v_reviewer_status private.course_membership_status;
  v_course_status private.course_offering_status;
  v_current_assignment_version_id uuid;
  v_current_subpart_id uuid;
  v_current_max_points private.rational_value;
  v_expected_credit private.rational_value;
begin
  if new.event_kind <> 'review' then
    return new;
  end if;

  select submission.*
  into v_submission
  from private.assignment_submissions as submission
  where submission.submission_id = new.source_submission_id;

  if not found or row(
    new.profile_id,
    new.assignment_id,
    new.course_id,
    new.course_definition_key,
    new.course_definition_release_id,
    new.assignment_definition_id,
    new.assignment_version_id,
    new.assignment_key,
    new.generation_id,
    new.subpart_id,
    new.subpart_key,
    new.attempt_number
  ) is distinct from row(
    v_submission.profile_id,
    v_submission.assignment_id,
    v_submission.course_id,
    v_submission.course_definition_key,
    v_submission.course_definition_release_id,
    v_submission.assignment_definition_id,
    v_submission.assignment_version_id,
    v_submission.assignment_key,
    v_submission.generation_id,
    v_submission.subpart_id,
    v_submission.subpart_key,
    v_submission.attempt_number
  ) then
    raise check_violation using message = 'assignment_review_submission_mismatch';
  end if;

  select membership.role,
         membership.status,
         course.status,
         assignment.assignment_version_id,
         current_subpart.id
  into v_reviewer_role,
       v_reviewer_status,
       v_course_status,
       v_current_assignment_version_id,
       v_current_subpart_id
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = new.reviewer_profile_id
  join private.assignments as assignment
    on assignment.id = new.assignment_id
   and assignment.course_id = course.id
  join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = new.subpart_key
  where course.id = new.course_id;

  if not found
    or v_reviewer_status <> 'active'
    or v_reviewer_role not in ('owner', 'instructor')
    or new.reviewer_role <> v_reviewer_role
    or v_course_status = 'archived'
  then
    raise check_violation using message = 'assignment_review_contract_mismatch';
  end if;

  v_current_max_points := private.assignment_version_subpart_points(
    v_current_assignment_version_id,
    v_current_subpart_id,
    1,
    1
  );

  if new.points_awarded_numerator * (v_current_max_points).denominator
    > (v_current_max_points).numerator * new.points_awarded_denominator
  then
    raise check_violation using message = 'assignment_review_contract_mismatch';
  end if;

  v_expected_credit := case
    when not new.review_completed
      then row(0::numeric, 1::numeric)::private.rational_value
    when (v_current_max_points).numerator = 0
      then row(1::numeric, 1::numeric)::private.rational_value
    else private.reduce_rational(
      new.points_awarded_numerator * (v_current_max_points).denominator,
      new.points_awarded_denominator * (v_current_max_points).numerator
    )
  end;

  if new.credit_numerator <> (v_expected_credit).numerator
    or new.credit_denominator <> (v_expected_credit).denominator
  then
    raise check_violation using message = 'assignment_review_contract_mismatch';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_grading_event"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_assignment_submission_grading_mode()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_grading_mode private.assignment_grading_mode;
begin
  select subpart.grading_mode
  into v_grading_mode
  from private.assignment_version_subparts as subpart
  where subpart.id = new.subpart_id
    and subpart.assignment_version_id = new.assignment_version_id
    and subpart.assignment_definition_id = new.assignment_definition_id
    and subpart.assignment_key = new.assignment_key
    and subpart.subpart_key = new.subpart_key;

  if not found then
    return new;
  end if;

  if (
    v_grading_mode = 'manual'
    and new.verdict not in ('submitted_for_review', 'invalid_format')
  ) or (
    v_grading_mode = 'automatic'
    and new.verdict = 'submitted_for_review'
  ) then
    raise check_violation using message = 'assignment_submission_grading_mode_mismatch';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_submission_grading_mode"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_assignment_subpart_publication()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'assignment-contract:' || new.assignment_definition_id::text, 0
  ));
  if exists (
    select 1 from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = new.assignment_version_id
      and subpart.subpart_key = new.subpart_key
  ) then
    return new; -- Registration retries still validate all metadata in the RPC.
  end if;
  if exists (
    select 1 from private.course_release_assignments
    where assignment_version_id = new.assignment_version_id
  ) then
    raise sqlstate 'PT409' using message = 'assignment_version_published';
  end if;
  if exists (
    select 1 from private.assignment_version_subparts as subpart
    where subpart.assignment_definition_id = new.assignment_definition_id
      and subpart.subpart_key = new.subpart_key
      and (subpart.subpart_type is distinct from new.subpart_type
        or subpart.grading_mode is distinct from new.grading_mode
        or subpart.normalizer is distinct from new.normalizer
        or subpart.verifier_kind is distinct from new.verifier_kind)
  ) then
    raise sqlstate 'PT409' using message = 'assignment_subpart_identity_conflict';
  end if;
  return new;
end
$function$;

CREATE OR REPLACE FUNCTION private.weighted_points (
  p_points_numerator   numeric,
  p_points_denominator numeric,
  p_weight             numeric,
  p_total_weight       numeric,
  p_credit_numerator   numeric,
  p_credit_denominator numeric
)
  RETURNS private.rational_value
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
  select case
    when p_points_numerator = 0 or p_weight = 0 or p_credit_numerator = 0
      then row(0::numeric, 1::numeric)::private.rational_value
    else private.reduce_rational(
      p_points_numerator * p_weight * p_credit_numerator,
      p_points_denominator * p_total_weight * p_credit_denominator
    )
  end;
$function$;

ALTER FUNCTION "private"."weighted_points"(numeric, numeric, numeric, numeric, numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_course_assignment_submission (
  p_offering_key  text,
  p_submission_id uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    learner_display_name                 text,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         text,
    verdict                              text,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_answer                     text,
    answer_available                     boolean,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    text,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_profile_id                  uuid,
    reviewer_display_name                text,
    reviewer_role                        text,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  select detail.submission_id,
         detail.profile_id,
         learner.display_name,
         detail.assignment_id,
         detail.assignment_key,
         detail.assignment_version,
         detail.subpart_key,
         detail.grading_mode,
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
  from private.assignment_submission_detail(p_submission_id) as detail
  join public.profiles as learner on learner.id = detail.profile_id
  left join public.profiles as reviewer on reviewer.id = detail.reviewer_profile_id
  where detail.course_id = v_course_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;
end
$function$;

ALTER FUNCTION "public"."get_course_assignment_submission"(text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_progress (
  p_offering_key   text,
  p_assignment_key text
)
  RETURNS TABLE (
    assignment_id                      uuid,
    assignment_key                     text,
    assignment_version                 text,
    subpart_key                        text,
    subpart_type                       text,
    required                           boolean,
    weight                             integer,
    available_points_numerator         text,
    available_points_denominator       text,
    earned_points_numerator            text,
    earned_points_denominator          text,
    completed                          boolean,
    completion_source                  text,
    bookmarked                         boolean,
    effective_deadline                 timestamp with time zone,
    generation_locked                  boolean,
    progress_status                    text,
    required_subparts_completed        integer,
    required_subparts_total            integer,
    earned_points_total_numerator      text,
    earned_points_total_denominator    text,
    available_points_total_numerator   text,
    available_points_total_denominator text,
    required_progress_percent          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_effective_deadline timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id,
         assignment.id,
         assignment.assignment_key,
         version.assignment_version
  into v_course_id,
       v_assignment_id,
       v_assignment_key,
       v_assignment_version
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  v_effective_deadline := private.effective_assignment_deadline(
    v_assignment_id,
    v_course_id,
    v_actor_profile_id
  );

  return query
  with subpart_rows as (
    select * from private.assignment_subpart_scores(v_actor_profile_id, v_course_id, v_assignment_id)
  ),
  activity as (
    select coalesce(state.started_at is not null, false)
      or exists (
        select 1
        from private.assignment_subpart_progress as progress
        where progress.profile_id = v_actor_profile_id
          and progress.assignment_id = v_assignment_id
      )
      or exists (
        select 1
        from private.assignment_bookmarks as bookmark
        where bookmark.profile_id = v_actor_profile_id
          and bookmark.assignment_id = v_assignment_id
      ) as has_activity
    from private.assignment_learner_states as state
    where state.profile_id = v_actor_profile_id
      and state.assignment_id = v_assignment_id
      and state.course_id = v_course_id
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
    from subpart_rows as rows
  )
  select v_assignment_id,
         v_assignment_key::text,
         v_assignment_version::text,
         rows.subpart_key::text,
         rows.subpart_type::text,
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
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity)::text,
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
  from subpart_rows as rows
  cross join summary
  left join private.assignment_learner_states as state
    on state.profile_id = v_actor_profile_id
   and state.assignment_id = v_assignment_id
   and state.course_id = v_course_id;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_progress"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_submission (
  p_submission_id uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         text,
    verdict                              text,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_answer                     text,
    answer_available                     boolean,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    text,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_role                        text,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  return query
  select detail.submission_id,
         detail.assignment_id,
         detail.assignment_key,
         detail.assignment_version,
         detail.subpart_key,
         detail.grading_mode,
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
  from private.assignment_submission_detail(p_submission_id) as detail
  join public.course_memberships as membership
    on membership.course_id = detail.course_id
   and membership.profile_id = detail.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where detail.profile_id = v_actor_profile_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_submission"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_course_progress (
  p_offering_key text
)
  RETURNS TABLE (
    offering_key                 text,
    required_subparts_completed  integer,
    required_subparts_total      integer,
    earned_points_numerator      text,
    earned_points_denominator    text,
    available_points_numerator   text,
    available_points_denominator text,
    progress_percent             integer,
    progress_status              text,
    locked_assignments           integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id
  into v_course_id
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  with subpart_rows as (
    select * from private.assignment_subpart_scores(v_actor_profile_id, v_course_id)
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
           count(distinct rows.assignment_id) filter (where rows.generation_locked)::integer as locked_count
    from subpart_rows as rows
  )
  select p_offering_key,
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
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity)::text,
         summary.locked_count
  from summary;
end
$function$;

ALTER FUNCTION "public"."get_my_course_progress"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_assignment_grades (
  p_offering_key    text,
  p_assignment_key  text    DEFAULT NULL::text,
  p_cursor_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    profile_id                   uuid,
    learner_display_name         text,
    assignment_id                uuid,
    assignment_key               text,
    assignment_version           text,
    subpart_key                  text,
    required                     boolean,
    weight                       integer,
    available_points_numerator   text,
    available_points_denominator text,
    earned_points_numerator      text,
    earned_points_denominator    text,
    credit_numerator             text,
    credit_denominator           text,
    completion_source            text,
    generation_id                uuid,
    grading_event_id             bigint,
    attempt_number               integer,
    verified_at                  timestamp with time zone,
    effective_deadline           timestamp with time zone,
    generation_locked            boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_limit integer;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select progress.profile_id,
         profile.display_name,
         progress.assignment_id,
         progress.assignment_key::text,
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
         progress.source::text,
         progress.source_generation_id,
         event_row.grading_event_id,
         event_row.attempt_number::integer,
         progress.verified_at,
         private.effective_assignment_deadline(
           progress.assignment_id,
           progress.course_id,
           progress.profile_id
         ),
         state.generation_locked_at is not null
  from private.assignment_subpart_progress as progress
  join public.profiles as profile
    on profile.id = progress.profile_id
  join private.assignments as assignment
    on assignment.id = progress.assignment_id
   and assignment.course_id = progress.course_id
   and assignment.assignment_key = progress.assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = progress.assignment_definition_id
   and version.assignment_key = progress.assignment_key
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = assignment.assignment_version_id
   and subpart.assignment_definition_id = progress.assignment_definition_id
   and subpart.assignment_key = progress.assignment_key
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
  join private.assignment_grading_events as event_row
    on event_row.grading_event_id = progress.source_grading_event_id
  left join private.assignment_learner_states as state
    on state.profile_id = progress.profile_id
   and state.assignment_id = progress.assignment_id
   and state.course_id = progress.course_id
  where progress.course_id = v_course_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_event_id is null
      or event_row.grading_event_id < p_cursor_event_id
    )
  order by event_row.grading_event_id desc
  limit v_limit;
end
$function$;

ALTER FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_assignment_submissions (
  p_offering_key         text,
  p_assignment_key       text                     DEFAULT NULL::text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    learner_display_name                 text,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         text,
    verdict                              text,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    text,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_limit integer;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select submission.submission_id,
         submission.profile_id,
         profile.display_name,
         submission.assignment_id,
         submission.assignment_key::text,
         version.assignment_version::text,
         submission.subpart_key::text,
         submitted_subpart.grading_mode::text,
         submission.verdict::text,
         submission.points_awarded_numerator::text,
         submission.points_awarded_denominator::text,
         submission.attempt_number::integer,
         submission.generation_id,
         submission.submitted_at,
         progress.profile_id is not null,
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).numerator::text, '0'),
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).denominator::text, '1'),
         progress.source::text,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator::text,
         review.credit_denominator::text,
         review.points_awarded_numerator::text,
         review.points_awarded_denominator::text,
         review.created_at
  from private.assignment_submissions as submission
  join public.profiles as profile
    on profile.id = submission.profile_id
  join private.assignments as assignment
    on assignment.id = submission.assignment_id
   and assignment.course_id = submission.course_id
   and assignment.assignment_key = submission.assignment_key
  join private.assignment_versions as version
    on version.id = submission.assignment_version_id
   and version.assignment_definition_id = submission.assignment_definition_id
   and version.assignment_key = submission.assignment_key
  join private.assignment_version_subparts as submitted_subpart
    on submitted_subpart.id = submission.subpart_id
   and submitted_subpart.assignment_version_id = submission.assignment_version_id
   and submitted_subpart.assignment_definition_id = submission.assignment_definition_id
   and submitted_subpart.assignment_key = submission.assignment_key
   and submitted_subpart.subpart_key = submission.subpart_key
  left join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = submission.subpart_key
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = submission.profile_id
   and progress.assignment_id = submission.assignment_id
   and progress.course_id = submission.course_id
   and progress.subpart_key = submission.subpart_key
  left join lateral (
    select event_row.*
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.source_submission_id = submission.submission_id
    order by event_row.grading_event_id desc
    limit 1
  ) as review on true
  where submission.course_id = v_course_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_submitted_at is null
      or submission.submitted_at < p_cursor_submitted_at
      or (
        submission.submitted_at = p_cursor_submitted_at
        and p_cursor_submission_id is not null
        and submission.submission_id < p_cursor_submission_id
      )
    )
  order by submission.submitted_at desc, submission.submission_id desc
  limit v_limit;
end
$function$;

ALTER FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_assignment_submissions (
  p_offering_key         text,
  p_assignment_key       text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id                        uuid,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         text,
    verdict                              text,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    text,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_role                        text,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_limit integer;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id, assignment.id
  into v_course_id, v_assignment_id
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select submission.submission_id,
         submission.assignment_id,
         submission.assignment_key::text,
         version.assignment_version::text,
         submission.subpart_key::text,
         submitted_subpart.grading_mode::text,
         submission.verdict::text,
         submission.points_awarded_numerator::text,
         submission.points_awarded_denominator::text,
         submission.attempt_number::integer,
         submission.generation_id,
         submission.submitted_at,
         progress.profile_id is not null,
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).numerator::text, '0'),
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).denominator::text, '1'),
         progress.source::text,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator::text,
         review.credit_denominator::text,
         review.points_awarded_numerator::text,
         review.points_awarded_denominator::text,
         review.feedback,
         review.reviewer_role::text,
         review.created_at
  from private.assignment_submissions as submission
  join private.assignment_versions as version
    on version.id = submission.assignment_version_id
   and version.assignment_definition_id = submission.assignment_definition_id
   and version.assignment_key = submission.assignment_key
  join private.assignment_version_subparts as submitted_subpart
    on submitted_subpart.id = submission.subpart_id
   and submitted_subpart.assignment_version_id = submission.assignment_version_id
   and submitted_subpart.assignment_definition_id = submission.assignment_definition_id
   and submitted_subpart.assignment_key = submission.assignment_key
   and submitted_subpart.subpart_key = submission.subpart_key
  join private.assignments as assignment
    on assignment.id = submission.assignment_id
   and assignment.course_id = submission.course_id
  left join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = submission.subpart_key
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = submission.profile_id
   and progress.assignment_id = submission.assignment_id
   and progress.course_id = submission.course_id
   and progress.subpart_key = submission.subpart_key
  left join lateral (
    select event_row.*
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.source_submission_id = submission.submission_id
    order by event_row.grading_event_id desc
    limit 1
  ) as review on true
  where submission.profile_id = v_actor_profile_id
    and submission.course_id = v_course_id
    and submission.assignment_id = v_assignment_id
    and (
      p_cursor_submitted_at is null
      or submission.submitted_at < p_cursor_submitted_at
      or (
        submission.submitted_at = p_cursor_submitted_at
        and p_cursor_submission_id is not null
        and submission.submission_id < p_cursor_submission_id
      )
    )
  order by submission.submitted_at desc, submission.submission_id desc
  limit v_limit;
end
$function$;

ALTER FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.review_assignment_submission (
  p_offering_key               text,
  p_submission_id              uuid,
  p_completed                  boolean,
  p_points_awarded_numerator   integer,
  p_points_awarded_denominator integer,
  p_feedback                   text,
  p_idempotency_key            text
)
  RETURNS TABLE (
    grading_event_id           bigint,
    submission_id              uuid,
    profile_id                 uuid,
    assignment_id              uuid,
    subpart_key                text,
    completed                  boolean,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    credit_numerator           text,
    credit_denominator         text,
    feedback                   text,
    reviewer_profile_id        uuid,
    reviewer_role              text,
    reviewed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_course_status private.course_offering_status;
  v_reviewer_role private.course_membership_role;
  v_idempotency_key private.assignment_idempotency_key;
  v_feedback text;
  v_submission private.assignment_submissions%rowtype;
  v_current_assignment_version_id uuid;
  v_current_subpart_id uuid;
  v_requested_points private.rational_value;
  v_current_max_points private.rational_value;
  v_credit private.rational_value;
  v_existing_review private.assignment_grading_events%rowtype;
  v_review private.assignment_grading_events%rowtype;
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

  select course.id
  into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  perform private.lock_assignment_execution(v_course_id, v_actor_profile_id, false);

  select course.status, membership.role
  into v_course_status, v_reviewer_role
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.status = 'active'
   and membership.role in ('owner', 'instructor')
  where course.id = v_course_id;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  -- Matching retries remain stable after archival, but no new review may
  -- mutate the projection of an archived offering.
  select event_row.*
  into v_existing_review
  from private.assignment_grading_events as event_row
  where event_row.event_kind = 'review'
    and event_row.reviewer_profile_id = v_actor_profile_id
    and event_row.course_id = v_course_id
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
    select v_existing_review.grading_event_id,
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
           v_existing_review.reviewer_role::text,
           v_existing_review.created_at;
    return;
  end if;

  if v_course_status = 'archived' then
    raise sqlstate 'PT409' using message = 'course_archived_read_only';
  end if;

  select submission.*
  into v_submission
  from private.assignment_submissions as submission
  where submission.submission_id = p_submission_id
    and submission.course_id = v_course_id;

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
    and assignment.course_id = v_submission.course_id
    and assignment.assignment_definition_id = v_submission.assignment_definition_id
    and assignment.assignment_key = v_submission.assignment_key;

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
  from private.assignment_learner_states as state
  where state.profile_id = v_submission.profile_id
    and state.assignment_id = v_submission.assignment_id
    and state.course_id = v_submission.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_learner_state_missing';
  end if;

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
    v_submission.course_id,
    v_submission.course_definition_key,
    v_submission.course_definition_release_id,
    v_submission.assignment_definition_id,
    v_submission.assignment_version_id,
    v_submission.assignment_key,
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
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      subpart_id,
      subpart_key,
      source,
      source_generation_id,
      source_grading_event_id,
      credit_numerator,
      credit_denominator,
      verified_at
    )
    values (
      v_submission.profile_id,
      v_submission.assignment_id,
      v_submission.course_id,
      v_submission.course_definition_key,
      v_submission.course_definition_release_id,
      v_submission.assignment_definition_id,
      v_submission.assignment_version_id,
      v_submission.assignment_key,
      v_submission.subpart_id,
      v_submission.subpart_key,
      'manual_review',
      v_submission.generation_id,
      v_review.grading_event_id,
      (v_credit).numerator,
      (v_credit).denominator,
      v_review.created_at
    )
    on conflict on constraint assignment_subpart_progress_pkey do update
    set course_id = excluded.course_id,
        course_definition_key = excluded.course_definition_key,
        course_definition_release_id = excluded.course_definition_release_id,
        assignment_definition_id = excluded.assignment_definition_id,
        assignment_version_id = excluded.assignment_version_id,
        assignment_key = excluded.assignment_key,
        subpart_id = excluded.subpart_id,
        source = excluded.source,
        source_generation_id = excluded.source_generation_id,
        source_grading_event_id = excluded.source_grading_event_id,
        credit_numerator = excluded.credit_numerator,
        credit_denominator = excluded.credit_denominator,
        verified_at = excluded.verified_at;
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
    update private.assignment_learner_states as state
    set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
    where state.profile_id = v_submission.profile_id
      and state.assignment_id = v_submission.assignment_id
      and state.course_id = v_submission.course_id;

    update private.assignment_generations as generation
    set slot = null,
        status = 'cancelled',
        cancelled_at = clock_timestamp(),
        terminal_reason = 'required_subparts_reviewed'
    where generation.profile_id = v_submission.profile_id
      and generation.assignment_id = v_submission.assignment_id
      and generation.slot = 'pending';
  else
    update private.assignment_learner_states as state
    set generation_locked_at = null
    where state.profile_id = v_submission.profile_id
      and state.assignment_id = v_submission.assignment_id
      and state.course_id = v_submission.course_id;
  end if;

  return query
  select v_review.grading_event_id,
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
         v_review.reviewer_role::text,
         v_review.created_at;
end
$function$;

ALTER FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) OWNER TO "ainigma_function_owner";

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
    verdict                    text,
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
         v_existing_submission.verdict::text,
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

  perform private.consume_assignment_request_limit(v_actor_profile_id, v_assignment.id);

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
         v_submission.verdict::text,
         v_submission.points_awarded_numerator::text,
         v_submission.points_awarded_denominator::text,
         v_submission.attempt_number::integer,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

ALTER FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) OWNER TO "ainigma_function_owner";

CREATE AGGREGATE "private"."rational_sum"(numeric, numeric) (
  SFUNC    = private.add_rational,
  STYPE    = private.rational_value,
  INITCOND = '(0,1)',
  PARALLEL = SAFE
);

ALTER AGGREGATE "private"."rational_sum"(numeric, numeric) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_feedback_check"
    CHECK (((feedback IS NULL) OR ((btrim(feedback) <> ''::text) AND (char_length(feedback) <= 10000) AND (octet_length(feedback) <= 65536))));

