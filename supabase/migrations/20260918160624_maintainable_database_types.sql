SET local check_function_bodies = off;

ALTER TABLE "private"."assignment_generation_artifacts"
  DROP CONSTRAINT "assignment_generation_artifacts_digest_check";

ALTER TABLE "private"."assignment_generation_outputs"
  DROP CONSTRAINT "assignment_generation_outputs_check";

ALTER TABLE "private"."assignment_generation_outputs"
  DROP CONSTRAINT "assignment_generation_outputs_output_kind_check";

ALTER DOMAIN "private"."assignment_semver"
  DROP CONSTRAINT "assignment_semver_check";

ALTER TABLE "private"."assignment_versions"
  DROP CONSTRAINT "assignment_versions_content_digest_check";

ALTER TABLE "private"."course_definition_releases"
  DROP CONSTRAINT "course_definition_releases_digest_check";

DROP FUNCTION "private"."assignment_required_answers_complete"(uuid, uuid);

DROP FUNCTION "private"."assignment_submission_detail"(uuid);

DROP FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid);

DROP FUNCTION "private"."assignment_vm_control_result"(uuid, uuid);

DROP FUNCTION "public"."get_course_assignment_submission"(text, uuid);

DROP FUNCTION "public"."get_my_assignment_generation"(uuid);

DROP FUNCTION "public"."get_my_assignment_instance"(uuid);

DROP FUNCTION "public"."get_my_assignment_outputs"(uuid);

DROP FUNCTION "public"."get_my_assignment_progress"(text, text);

DROP FUNCTION "public"."get_my_assignment_submission"(uuid);

DROP FUNCTION "public"."get_my_course_progress"(text);

DROP FUNCTION "public"."list_available_courses"();

DROP FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text);

DROP FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer);

DROP FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer);

DROP FUNCTION "public"."list_my_assignment_instances"(text, text);

DROP FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer);

DROP FUNCTION "public"."request_assignment_generation"(uuid, text, text);

DROP FUNCTION "public"."request_assignment_instance_restart"(uuid, text);

DROP FUNCTION "public"."request_assignment_instance_stop"(uuid, text);

DROP FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text);

DROP FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text);

ALTER TABLE "private"."assignment_generation_outputs"
  ALTER COLUMN "output_kind" DROP DEFAULT;

CREATE TYPE "private"."assignment_completion_source" AS ENUM (
  'bookmark',
  'verification',
  'manual_review'
);

CREATE TYPE "private"."assignment_generation_output_kind" AS ENUM (
  'download',
  'instruction_data'
);

ALTER TABLE "private"."assignment_generation_outputs"
  ALTER COLUMN "output_kind" TYPE private.assignment_generation_output_kind USING "output_kind"::private.assignment_generation_output_kind;

CREATE TYPE "private"."course_access_authorization_status" AS ENUM (
  'preauthorized',
  'not_preauthorized',
  'unverified'
);

CREATE OR REPLACE FUNCTION private.assignment_submission_detail (
  p_submission_id uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    assignment_id                        uuid,
    course_id                            uuid,
    assignment_key                       private.assignment_key,
    assignment_version                   private.assignment_semver,
    subpart_key                          private.assignment_subpart_key,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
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
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              numeric,
    review_credit_denominator            numeric,
    review_points_awarded_numerator      numeric,
    review_points_awarded_denominator    numeric,
    review_feedback                      text,
    reviewer_profile_id                  uuid,
    reviewer_role                        private.course_membership_role,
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
         submission.assignment_key,
         version.assignment_version,
         submission.subpart_key,
         submitted_subpart.grading_mode,
         submission.verdict,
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
         progress.source::text::private.assignment_completion_source,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator,
         review.credit_denominator,
         review.points_awarded_numerator,
         review.points_awarded_denominator,
         review.feedback,
         review.reviewer_profile_id,
         review.reviewer_role,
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
    completion_source            private.assignment_completion_source,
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
    (case when contract.subpart_type = 'bookmark' and bookmark.completed then 'bookmark'
      when contract.subpart_type <> 'bookmark' and progress.profile_id is not null
        then progress.source::text end)::private.assignment_completion_source,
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

CREATE OR REPLACE FUNCTION private.assignment_version_satisfies_range (
  p_version private.assignment_semver,
  p_range   private.assignment_semver_range
)
  RETURNS boolean
  LANGUAGE plpgsql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
declare
  v_version_core bigint[];
  v_range_core bigint[];
  v_token text;
  v_operator_match text[];
  v_operator text;
  v_range_version text;
  v_compare integer;
  v_upper_core bigint[];
begin
  if p_range = '*' then
    return true;
  end if;

  v_version_core := array[
    split_part(p_version::text, '.', 1)::bigint,
    split_part(p_version::text, '.', 2)::bigint,
    split_part(
      split_part(split_part(p_version::text, '.', 3), '-', 1),
      '+',
      1
    )::bigint
  ];

  foreach v_token in array pg_catalog.regexp_split_to_array(
    pg_catalog.btrim(p_range::text),
    '[[:space:]]+'
  ) loop
    v_operator_match := pg_catalog.regexp_match(v_token, '^(\^|~|>=|<=|>|<|=)');
    v_operator := coalesce(v_operator_match[1], '');
    v_range_version := pg_catalog.regexp_replace(
      v_token,
      '^(\^|~|>=|<=|>|<|=)?',
      ''
    );

    if not private.valid_assignment_semver(v_range_version) then
      return false;
    end if;

    if v_operator in ('', '=') then
      if p_version::text <> v_range_version then
        return false;
      end if;
      continue;
    end if;

    v_range_core := array[
      pg_catalog.split_part(v_range_version, '.', 1)::bigint,
      pg_catalog.split_part(v_range_version, '.', 2)::bigint,
      pg_catalog.split_part(
        pg_catalog.split_part(pg_catalog.split_part(v_range_version, '.', 3), '-', 1),
        '+',
        1
      )::bigint
    ];

    if v_version_core[1] < v_range_core[1]
      or (
        v_version_core[1] = v_range_core[1]
        and v_version_core[2] < v_range_core[2]
      )
      or (
        v_version_core[1] = v_range_core[1]
        and v_version_core[2] = v_range_core[2]
        and v_version_core[3] < v_range_core[3]
      )
    then
      v_compare := -1;
    elsif v_version_core = v_range_core then
      v_compare := 0;
    else
      v_compare := 1;
    end if;

    if v_operator = '>' and v_compare <= 0 then
      return false;
    elsif v_operator = '>=' and v_compare < 0 then
      return false;
    elsif v_operator = '<' and v_compare >= 0 then
      return false;
    elsif v_operator = '<=' and v_compare > 0 then
      return false;
    elsif v_operator in ('^', '~') then
      if v_compare < 0 then
        return false;
      end if;

      if v_operator = '^' then
        if v_range_core[1] > 0 then
          v_upper_core := array[v_range_core[1] + 1, 0, 0];
        elsif v_range_core[2] > 0 then
          v_upper_core := array[0, v_range_core[2] + 1, 0];
        else
          v_upper_core := array[0, 0, v_range_core[3] + 1];
        end if;
      else
        v_upper_core := array[v_range_core[1], v_range_core[2] + 1, 0];
      end if;

      if v_version_core[1] > v_upper_core[1]
        or (
          v_version_core[1] = v_upper_core[1]
          and v_version_core[2] > v_upper_core[2]
        )
        or (
          v_version_core[1] = v_upper_core[1]
          and v_version_core[2] = v_upper_core[2]
          and v_version_core[3] >= v_upper_core[3]
        )
      then
        return false;
      end if;
    end if;
  end loop;

  return true;
end
$function$;

CREATE OR REPLACE FUNCTION private.assignment_vm_control_result (
  p_control_operation_id uuid,
  p_profile_id           uuid
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                private.assignment_vm_control_kind,
    control_status              private.assignment_vm_control_status,
    successor_generation_id     uuid,
    successor_generation_status private.assignment_generation_status,
    instance_state              private.assignment_vm_instance_state,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT control.control_operation_id,
     control.instance_id,
     control.generation_id,
     control.control_kind,
     control.status,
     control.successor_generation_id,
     successor.status,
     instance.state,
     control.requested_at,
     control.completed_at
    FROM ((private.assignment_vm_control_operations control
      JOIN private.assignment_vm_instances instance ON (((instance.instance_id = control.instance_id) AND (instance.instance_incarnation = control.instance_incarnation))))
      LEFT JOIN private.assignment_generations successor ON ((successor.generation_id = control.successor_generation_id)))
   WHERE ((control.control_operation_id = assignment_vm_control_result.p_control_operation_id) AND (control.profile_id = assignment_vm_control_result.p_profile_id));
END;

ALTER FUNCTION "private"."assignment_vm_control_result"(uuid, uuid) OWNER TO "ainigma_function_owner";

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
    or not private.valid_sha256_hex(p_artifact_digest)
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

CREATE OR REPLACE FUNCTION private.jsonb_is_nonnegative_integer (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(
    pg_catalog.jsonb_typeof(p_value) = 'number'
    and p_value::text ~ '^(0|[1-9][0-9]*)$',
    false
  );
$function$;

ALTER FUNCTION "private"."jsonb_is_nonnegative_integer"(jsonb) OWNER TO "ainigma_function_owner";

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
    or not private.jsonb_is_nonnegative_integer(p_value->'weight')
    or (
      p_value ? 'max_answer_bytes'
      and p_value->'max_answer_bytes' <> 'null'::jsonb
      and not private.jsonb_is_nonnegative_integer(p_value->'max_answer_bytes')
    ) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;

  begin
    v_part := jsonb_populate_record(null::private.assignment_subpart_input, p_value);
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end;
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
    or not private.jsonb_is_nonnegative_integer(p_value->'numerator')
    or not private.jsonb_is_nonnegative_integer(p_value->'denominator')
    or p_value->>'denominator' = '0'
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

CREATE OR REPLACE FUNCTION private.register_assignment_generation_output (
  p_operation_id     uuid,
  p_lease_token      uuid,
  p_output_key       text,
  p_output_kind      text,
  p_object_ref       text   DEFAULT NULL::text,
  p_object_digest    text   DEFAULT NULL::text,
  p_size_bytes       bigint DEFAULT NULL::bigint,
  p_instruction_data jsonb  DEFAULT NULL::jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.assignment_generation_operations%rowtype;
  v_output private.assignment_generation_outputs%rowtype;
  v_output_kind private.assignment_generation_output_kind;
begin
  begin
    v_output_kind := p_output_kind::private.assignment_generation_output_kind;
  exception
    when invalid_text_representation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_output';
  end;

  perform 1 from private.get_assignment_work_input(p_operation_id, p_lease_token);
  select * into v_operation from private.assignment_generation_operations
  where operation_id = p_operation_id and operation_kind = 'build_assignment_artifact';
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
  insert into private.assignment_generation_outputs (
    generation_id, profile_id, assignment_id, course_id, operation_id,
    output_key, output_kind, object_ref, object_digest, size_bytes, instruction_data
  ) values (v_operation.generation_id, v_operation.profile_id, v_operation.assignment_id,
    v_operation.course_id, v_operation.operation_id, p_output_key, v_output_kind,
    p_object_ref, p_object_digest, p_size_bytes, p_instruction_data)
  on conflict (generation_id, output_key) do nothing returning * into v_output;
  if not found then
    select * into strict v_output from private.assignment_generation_outputs
    where generation_id = v_operation.generation_id and output_key = p_output_key;
    if v_output.output_kind is distinct from v_output_kind or v_output.object_ref is distinct from p_object_ref
      or v_output.object_digest is distinct from p_object_digest or v_output.size_bytes is distinct from p_size_bytes
      or v_output.instruction_data is distinct from p_instruction_data then
      raise sqlstate 'PT409' using message = 'assignment_output_conflict';
    end if;
  end if;
  return v_output.output_id;
end
$function$;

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
  v_points private.exact_fraction_input;
  v_definition private.assignment_definitions%rowtype;
  v_existing private.assignment_versions%rowtype;
begin
  v_version := p_assignment_version::private.assignment_semver;

  begin
    v_points := row(p_points_numerator, p_points_denominator)::private.exact_fraction_input;
  exception
    when numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_points';
  end;

  if not private.valid_reduced_fraction(v_points.numerator, v_points.denominator) then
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
    v_points.numerator,
    v_points.denominator,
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
      or v_existing.points_numerator <> v_points.numerator
      or v_existing.points_denominator <> v_points.denominator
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

CREATE OR REPLACE FUNCTION private.valid_assignment_semver (
  p_value text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(
    p_value = pg_catalog.btrim(p_value)
    and pg_catalog.char_length(p_value) between 5 and 255
    and p_value ~ '^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?$',
    false
  );
$function$;

ALTER FUNCTION "private"."valid_assignment_semver"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_semver_range (
  p_range text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((btrim(p_range) = '*'::text) OR (NOT (EXISTS ( SELECT 1
            FROM unnest(regexp_split_to_array(btrim(valid_assignment_semver_range.p_range), '[[:space:]]+'::text)) range_part(VALUE)
           WHERE (NOT private.valid_assignment_semver(regexp_replace(range_part.value, '^(\^|~|>=|<=|>|<|=)?'::text, ''::text)))))));
END;

CREATE OR REPLACE FUNCTION private.valid_sha256_hex (
  p_value text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(p_value ~ '^[0-9a-f]{64}$', false);
$function$;

ALTER FUNCTION "private"."valid_sha256_hex"(text) OWNER TO "ainigma_function_owner";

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
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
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
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_profile_id                  uuid,
    reviewer_display_name                text,
    reviewer_role                        private.course_membership_role,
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
         detail.assignment_key::text,
         detail.assignment_version::text,
         detail.subpart_key::text,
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

CREATE OR REPLACE FUNCTION public.get_my_assignment_generation (
  p_assignment_id uuid
)
  RETURNS TABLE (
    assignment_id              uuid,
    assignment_key             text,
    current_generation_id      uuid,
    current_status             private.assignment_generation_status,
    current_assignment_version text,
    current_backend            private.assignment_backend,
    pending_generation_id      uuid,
    pending_status             private.assignment_generation_status,
    pending_assignment_version text,
    pending_backend            private.assignment_backend,
    generation_locked          boolean,
    started_at                 timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_key private.assignment_key;
begin
  v_actor_profile_id := private.current_profile_id();

  select assignment.course_id, assignment.assignment_key
  into v_course_id, v_assignment_key
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  return query
  select p_assignment_id,
         v_assignment_key::text,
         current_generation.generation_id,
         current_generation.status,
         current_version.assignment_version::text,
         current_generation.backend,
         pending_generation.generation_id,
         pending_generation.status,
         pending_version.assignment_version::text,
         pending_generation.backend,
         state.generation_locked_at is not null,
         state.started_at
  from (select 1) as anchor
  left join private.assignment_learner_states as state
    on state.profile_id = v_actor_profile_id
   and state.assignment_id = p_assignment_id
   and state.course_id = v_course_id
  left join private.assignment_generations as current_generation
    on current_generation.profile_id = v_actor_profile_id
   and current_generation.assignment_id = p_assignment_id
   and current_generation.slot = 'current'
  left join private.assignment_versions as current_version
    on current_version.id = current_generation.assignment_version_id
   and current_version.assignment_definition_id = current_generation.assignment_definition_id
   and current_version.assignment_key = current_generation.assignment_key
  left join private.assignment_generations as pending_generation
    on pending_generation.profile_id = v_actor_profile_id
   and pending_generation.assignment_id = p_assignment_id
   and pending_generation.slot = 'pending'
  left join private.assignment_versions as pending_version
    on pending_version.id = pending_generation.assignment_version_id
   and pending_version.assignment_definition_id = pending_generation.assignment_definition_id
   and pending_version.assignment_key = pending_generation.assignment_key;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_generation"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_instance (
  p_instance_id uuid
)
  RETURNS TABLE (
    instance_id              uuid,
    assignment_id            uuid,
    assignment_key           text,
    assignment_version       text,
    state                    private.assignment_vm_instance_state,
    authorized_at            timestamp with time zone,
    provisioning_deadline_at timestamp with time zone,
    expires_at               timestamp with time zone,
    ready_at                 timestamp with time zone,
    stopped_at               timestamp with time zone,
    connection_protocol      text,
    connection_host          text,
    connection_port          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_profile_id uuid;
begin
  if p_instance_id is null then raise sqlstate 'PT400' using message = 'instance_id_required'; end if;
  v_profile_id := private.current_profile_id();
  return query
  select instance.instance_id, instance.assignment_id, assignment.assignment_key::text,
    version.assignment_version::text, instance.state, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host, instance.connection_port
  from private.assignment_vm_instances as instance
  join private.assignments as assignment on assignment.id = instance.assignment_id and assignment.course_id = instance.course_id
  join private.assignment_versions as version on version.id = assignment.assignment_version_id
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id;
  if not found then raise sqlstate 'PT404' using message = 'vm_instance_not_found'; end if;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_instance"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_outputs (
  p_assignment_id uuid
)
  RETURNS TABLE (
    output_id        uuid,
    output_key       text,
    output_kind      private.assignment_generation_output_kind,
    object_digest    text,
    size_bytes       bigint,
    instruction_data jsonb
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_profile_id uuid := private.current_profile_id();
begin
  if not exists (
    select 1 from private.assignments as assignment
    join public.course_memberships as membership on membership.course_id = assignment.course_id
      and membership.profile_id = v_profile_id and membership.role = 'learner' and membership.status = 'active'
    where assignment.id = p_assignment_id
  ) then raise sqlstate 'PT404' using message = 'assignment_not_found'; end if;
  return query
  select output.output_id, output.output_key, output.output_kind,
    output.object_digest, output.size_bytes, output.instruction_data
  from private.assignment_generation_outputs as output
  join private.assignment_generations as generation on generation.generation_id = output.generation_id
  join private.assignment_generation_artifacts as artifact on artifact.generation_id = output.generation_id
  where output.profile_id = v_profile_id and output.assignment_id = p_assignment_id
    and generation.slot = 'current' and generation.status = 'ready'
  order by output.output_key;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_outputs"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_progress (
  p_offering_key   text,
  p_assignment_key text
)
  RETURNS TABLE (
    assignment_id                      uuid,
    assignment_key                     text,
    assignment_version                 text,
    subpart_key                        text,
    subpart_type                       private.assignment_subpart_type,
    required                           boolean,
    weight                             integer,
    available_points_numerator         text,
    available_points_denominator       text,
    earned_points_numerator            text,
    earned_points_denominator          text,
    completed                          boolean,
    completion_source                  private.assignment_completion_source,
    bookmarked                         boolean,
    effective_deadline                 timestamp with time zone,
    generation_locked                  boolean,
    progress_status                    private.assignment_progress_status,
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
         rows.subpart_type,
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
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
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
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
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
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_role                        private.course_membership_role,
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
         detail.assignment_key::text,
         detail.assignment_version::text,
         detail.subpart_key::text,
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
    progress_status              private.assignment_progress_status,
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
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
         summary.locked_count
  from summary;
end
$function$;

ALTER FUNCTION "public"."get_my_course_progress"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_available_courses()
  RETURNS TABLE (
    offering_key                 text,
    course_definition_key        text,
    course_definition_release_id uuid,
    code                         text,
    enrollment_mode              private.course_enrollment_mode,
    starts_at                    timestamp with time zone,
    ends_at                      timestamp with time zone,
    external_url                 text
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select
    course.offering_key,
    course.course_definition_key,
    course.course_definition_release_id,
    course.code,
    course.enrollment_mode,
    course.starts_at,
    course.ends_at,
    course.external_url
  from public.courses as course
  where course.status = 'published';
$function$;

ALTER FUNCTION "public"."list_available_courses"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_access_requests (
  p_offering_key         text,
  p_status               private.course_access_request_status DEFAULT 'pending'::private.course_access_request_status,
  p_authorization_filter text                                 DEFAULT NULL::text
)
  RETURNS TABLE (
    request_id            uuid,
    offering_key          text,
    display_name          text,
    external_user_handle  text,
    verified_email        text,
    reason                text,
    status                private.course_access_request_status,
    authorization_status  private.course_access_authorization_status,
    requested_at          timestamp with time zone,
    decided_at            timestamp with time zone,
    external_access_state private.external_course_access_state
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_provider_issuer text;
  v_authorization_filter private.course_access_authorization_status;
begin
  select course.id, organization.provider_issuer
  into v_course_id, v_provider_issuer
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.offering_key = p_offering_key;

  if v_course_id is null or not private.has_course_role(v_course_id, array['owner']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_authorization_filter is not null then
    begin
      v_authorization_filter := p_authorization_filter::private.course_access_authorization_status;
    exception
      when invalid_text_representation then
        raise sqlstate 'PT400' using message = 'invalid_authorization_filter';
    end;
  end if;

  return query
  select
    request_row.id,
    course.offering_key,
    profile.display_name,
    private.unique_active_profile_identifier(
      request_row.requester_profile_id,
      'external_user_handle',
      v_provider_issuer
    ),
    private.unique_active_profile_identifier(
      request_row.requester_profile_id,
      'email',
      null
    ),
    request_row.reason,
    request_row.status,
    authz.status,
    request_row.requested_at,
    request_row.decided_at,
    access_row.state
  from private.course_access_requests as request_row
  join public.courses as course on course.id = request_row.course_id
  join public.profiles as profile on profile.id = request_row.requester_profile_id
  left join private.external_course_access as access_row on access_row.access_request_id = request_row.id
  cross join lateral (
    select case
      when exists (
        select 1
        from private.course_roster_allowlist as allowlist
        join private.profile_identifiers as identifier
          on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
         and identifier.issuer = allowlist.identifier_issuer
         and identifier.scheme_version = allowlist.identifier_scheme_version
         and identifier.normalized_value = allowlist.normalized_identifier_value
         and identifier.profile_id = request_row.requester_profile_id
         and identifier.revoked_at is null
        where allowlist.course_id = v_course_id
          and allowlist.status = 'active'
      ) then 'preauthorized'
      when exists (
        select 1 from private.profile_identifiers as identifier
        where identifier.profile_id = request_row.requester_profile_id
          and identifier.revoked_at is null
      ) then 'not_preauthorized'
      else 'unverified'
    end::private.course_access_authorization_status as status
  ) as authz
  where request_row.course_id = v_course_id
    and (p_status is null or request_row.status = p_status)
    and (
      v_authorization_filter is null
      or v_authorization_filter = authz.status
    )
  order by request_row.requested_at;
end
$function$;

ALTER FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) OWNER TO "ainigma_function_owner";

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
    completion_source            private.assignment_completion_source,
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
         progress.source::text::private.assignment_completion_source,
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
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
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
         submitted_subpart.grading_mode,
         submission.verdict,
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
         progress.source::text::private.assignment_completion_source,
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

CREATE OR REPLACE FUNCTION public.list_my_assignment_instances (
  p_offering_key   text,
  p_assignment_key text DEFAULT NULL::text
)
  RETURNS TABLE (
    instance_id              uuid,
    assignment_id            uuid,
    assignment_key           text,
    assignment_version       text,
    state                    private.assignment_vm_instance_state,
    authorized_at            timestamp with time zone,
    provisioning_deadline_at timestamp with time zone,
    expires_at               timestamp with time zone,
    ready_at                 timestamp with time zone,
    stopped_at               timestamp with time zone,
    connection_protocol      text,
    connection_host          text,
    connection_port          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_profile_id uuid; v_course_id uuid; v_assignment_key private.assignment_key;
begin
  if p_offering_key is null then raise sqlstate 'PT400' using message = 'offering_key_required'; end if;
  v_profile_id := private.current_profile_id();
  select course.id into v_course_id from public.courses as course
  join public.course_memberships as membership on membership.course_id = course.id
    and membership.profile_id = v_profile_id and membership.role = 'learner' and membership.status = 'active'
  where course.offering_key = p_offering_key;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if p_assignment_key is not null then v_assignment_key := p_assignment_key::private.assignment_key; end if;
  return query
  select instance.instance_id, instance.assignment_id, assignment.assignment_key::text,
    version.assignment_version::text, instance.state, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host, instance.connection_port
  from private.assignment_vm_instances as instance
  join private.assignments as assignment on assignment.id = instance.assignment_id and assignment.course_id = instance.course_id
  join private.assignment_versions as version on version.id = assignment.assignment_version_id
  where instance.profile_id = v_profile_id and instance.course_id = v_course_id
    and (v_assignment_key is null or assignment.assignment_key = v_assignment_key)
  order by instance.created_at desc, instance.instance_id;
end
$function$;

ALTER FUNCTION "public"."list_my_assignment_instances"(text, text) OWNER TO "ainigma_function_owner";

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
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_role                        private.course_membership_role,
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
         submitted_subpart.grading_mode,
         submission.verdict,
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
         progress.source::text::private.assignment_completion_source,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator::text,
         review.credit_denominator::text,
         review.points_awarded_numerator::text,
         review.points_awarded_denominator::text,
         review.feedback,
         review.reviewer_role,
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

CREATE OR REPLACE FUNCTION public.request_assignment_generation (
  p_assignment_id      uuid,
  p_assignment_version text,
  p_idempotency_key    text
)
  RETURNS TABLE (
    assignment_id      uuid,
    assignment_key     text,
    assignment_version text,
    backend            private.assignment_backend,
    generation_id      uuid,
    status             private.assignment_generation_status,
    slot               private.assignment_generation_slot,
    requested_at       timestamp with time zone,
    ready_at           timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_requested_version private.assignment_semver;
  v_idempotency_key private.assignment_idempotency_key;
  v_assignment private.assignments%rowtype;
  v_assignment_version private.assignment_semver;
  v_backend private.assignment_backend;
  v_state private.assignment_learner_states%rowtype;
  v_existing_generation private.assignment_generations%rowtype;
  v_current_generation private.assignment_generations%rowtype;
  v_deadline timestamptz;
  v_generation private.assignment_generations%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_assignment_execution(assignment.course_id, v_actor_profile_id, false)
  from private.assignments as assignment where assignment.id = p_assignment_id;

  -- Resolve membership before validating caller-supplied version/key domains.
  -- An unauthorized assignment therefore has one stable outward error.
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

  if p_assignment_version is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'generation_request_required';
  end if;

  v_requested_version := p_assignment_version::private.assignment_semver;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  select version.assignment_version, version.backend
  into v_assignment_version, v_backend
  from private.assignment_versions as version
  where version.id = v_assignment.assignment_version_id
    and version.assignment_definition_id = v_assignment.assignment_definition_id
    and version.assignment_key = v_assignment.assignment_key;

  -- This row is the serialization point for current/pending replacement
  -- requests and the future grading/promotion transaction.
  insert into private.assignment_learner_states (
    profile_id,
    assignment_id,
    course_id
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id
  )
  on conflict on constraint assignment_learner_states_pkey do nothing;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_actor_profile_id
    and state.assignment_id = v_assignment.id
  for update;

  -- Matching retries are returned after current authorization, even when the
  -- original generation is now superseded or the deadline has passed.
  select generation.*
  into v_existing_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.request_idempotency_key = v_idempotency_key;

  if found then
    if not exists (
      select 1
      from private.assignment_versions as version
      where version.id = v_existing_generation.assignment_version_id
        and version.assignment_definition_id = v_existing_generation.assignment_definition_id
        and version.assignment_key = v_existing_generation.assignment_key
        and version.assignment_version = v_requested_version
    ) then
      raise sqlstate 'PT409' using message = 'generation_idempotency_conflict';
    end if;

    return query
    select v_existing_generation.assignment_id,
           v_existing_generation.assignment_key::text,
           version.assignment_version::text,
           v_existing_generation.backend,
           v_existing_generation.generation_id,
           v_existing_generation.status,
           v_existing_generation.slot,
           v_existing_generation.requested_at,
           v_existing_generation.ready_at
    from private.assignment_versions as version
    where version.id = v_existing_generation.assignment_version_id
      and version.assignment_definition_id = v_existing_generation.assignment_definition_id
      and version.assignment_key = v_existing_generation.assignment_key;
    return;
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if v_assignment.availability <> 'enabled' then
    raise sqlstate 'PT409' using message = 'assignment_unavailable';
  end if;

  if v_requested_version <> v_assignment_version then
    raise sqlstate 'PT409' using message = 'assignment_version_mismatch';
  end if;

  v_deadline := private.effective_assignment_deadline(
    v_assignment.id,
    v_assignment.course_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'assignment_deadline_closed';
  end if;

  if exists (
    select 1
    from private.assignment_generations as generation
    where generation.profile_id = v_actor_profile_id
      and generation.assignment_id = v_assignment.id
      and generation.slot = 'pending'
  ) then
    raise sqlstate 'PT409' using message = 'generation_already_pending';
  end if;

  if v_backend = 'vm' then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(
        'pending-vm-generation:' || v_actor_profile_id::text,
        0
      )
    );

    if exists (
      select 1
      from private.assignment_generations as generation
      where generation.profile_id = v_actor_profile_id
        and generation.backend = 'vm'
        and generation.slot = 'pending'
    ) then
      raise sqlstate 'PT409' using message = 'vm_generation_already_pending';
    end if;
  end if;

  select generation.*
  into v_current_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.slot = 'current'
  for update;

  perform private.consume_assignment_request_limit(v_actor_profile_id);

  insert into private.assignment_generations (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    backend,
    slot,
    status,
    request_idempotency_key
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    v_assignment.course_definition_key,
    v_assignment.course_definition_release_id,
    v_assignment.assignment_definition_id,
    v_assignment.assignment_version_id,
    v_assignment.assignment_key,
    v_backend,
    'pending',
    'pending',
    v_idempotency_key
  )
  returning * into v_generation;

  -- Static assignments have no external work, so their candidate is
  -- completed and promoted within this same transaction. Artifact and VM
  -- candidates remain pending until the orchestration stage completes them.
  if v_backend = 'static' then
    if v_current_generation.generation_id is not null then
      update private.assignment_generations as generation
      set slot = null,
          status = 'superseded',
          superseded_at = clock_timestamp()
      where generation.generation_id = v_current_generation.generation_id;
    end if;

    update private.assignment_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning * into v_generation;
  else
    perform private.enqueue_assignment_generation_operation(v_generation.generation_id);
  end if;

  return query
  select v_generation.assignment_id,
         v_generation.assignment_key::text,
         v_assignment_version::text,
         v_generation.backend,
         v_generation.generation_id,
         v_generation.status,
         v_generation.slot,
         v_generation.requested_at,
         v_generation.ready_at;
end
$function$;

ALTER FUNCTION "public"."request_assignment_generation"(uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_assignment_instance_restart (
  p_instance_id     uuid,
  p_idempotency_key text
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                private.assignment_vm_control_kind,
    control_status              private.assignment_vm_control_status,
    successor_generation_id     uuid,
    successor_generation_status private.assignment_generation_status,
    instance_state              private.assignment_vm_instance_state,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_key private.assignment_idempotency_key;
  v_instance private.assignment_vm_instances%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_existing private.assignment_vm_control_operations%rowtype;
  v_version text;
  v_successor_generation_id uuid;
  v_successor_key private.assignment_idempotency_key;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_vm_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_restart_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.assignment_idempotency_key;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'vm_instance_not_found'; end if;
  select control.* into v_existing from private.assignment_vm_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'restart' then
      raise sqlstate 'PT409' using message = 'vm_control_idempotency_conflict';
    end if;
    return query select * from private.assignment_vm_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_instance.generation_id for update;
  if not found or v_generation.status <> 'ready' or v_generation.slot <> 'current' then
    raise sqlstate 'PT409' using message = 'vm_instance_not_current';
  end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_profile_id and state.assignment_id = v_instance.assignment_id
    and state.course_id = v_instance.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  if v_instance.state = 'cleanup_pending' then
    raise sqlstate 'PT409' using message = 'vm_cleanup_pending';
  end if;
  if exists (select 1 from private.assignment_generations as generation
    where generation.profile_id = v_profile_id and generation.backend = 'vm' and generation.slot = 'pending') then
    raise sqlstate 'PT409' using message = 'vm_generation_already_pending';
  end if;
  select version.assignment_version::text into v_version from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id;
  v_successor_key := ('restart-' || pg_catalog.md5(v_key::text || ':' || v_instance.instance_id::text))::private.assignment_idempotency_key;
  select successor.generation_id into v_successor_generation_id
  from public.request_assignment_generation(v_instance.assignment_id, v_version, v_successor_key::text) as successor;
  if v_instance.state = 'stopped' then
    insert into private.assignment_vm_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, successor_generation_id, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'restart', 'completed',
      v_successor_generation_id, v_key, clock_timestamp()
    ) returning * into v_control;
  else
    for v_existing in select control.* from private.assignment_vm_control_operations as control
      where control.instance_id = v_instance.instance_id and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed') for update
    loop
      update private.assignment_vm_control_operations as control
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'superseded by restart request'
      where control.control_operation_id = v_existing.control_operation_id;
    end loop;
    insert into private.assignment_vm_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, successor_generation_id, request_idempotency_key
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'restart', 'queued',
      v_successor_generation_id, v_key
    ) returning * into v_control;
    update private.assignment_vm_instances as instance set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
    perform private.emit_assignment_vm_cleanup(v_control.control_operation_id, 0);
  end if;
  return query select * from private.assignment_vm_control_result(v_control.control_operation_id, v_profile_id);
end
$function$;

ALTER FUNCTION "public"."request_assignment_instance_restart"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_assignment_instance_stop (
  p_instance_id     uuid,
  p_idempotency_key text
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                private.assignment_vm_control_kind,
    control_status              private.assignment_vm_control_status,
    successor_generation_id     uuid,
    successor_generation_status private.assignment_generation_status,
    instance_state              private.assignment_vm_instance_state,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_key private.assignment_idempotency_key;
  v_instance private.assignment_vm_instances%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_existing private.assignment_vm_control_operations%rowtype;
  v_pending_generation_id uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_stop_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.assignment_idempotency_key;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'vm_instance_not_found'; end if;
  select control.* into v_existing from private.assignment_vm_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'stop' then
      raise sqlstate 'PT409' using message = 'vm_control_idempotency_conflict';
    end if;
    return query select * from private.assignment_vm_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  for v_pending_generation_id in select generation.generation_id from private.assignment_generations as generation
    where generation.profile_id = v_profile_id and generation.assignment_id = v_instance.assignment_id
      and generation.course_id = v_instance.course_id and generation.backend = 'vm'
      and generation.slot = 'pending' for update
  loop perform private.cancel_assignment_vm_generation(v_pending_generation_id, 'stop requested'); end loop;
  if v_instance.state = 'stopped' then
    insert into private.assignment_vm_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'completed', v_key, clock_timestamp()
    ) returning * into v_control;
  else
    for v_existing in select control.* from private.assignment_vm_control_operations as control
      where control.instance_id = v_instance.instance_id and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed') for update
    loop
      if v_existing.successor_generation_id is not null then
        perform private.cancel_assignment_vm_generation(v_existing.successor_generation_id, 'superseded by stop request');
      end if;
      update private.assignment_vm_control_operations as control
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'superseded by stop request'
      where control.control_operation_id = v_existing.control_operation_id;
    end loop;
    insert into private.assignment_vm_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, request_idempotency_key
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'queued', v_key
    ) returning * into v_control;
    update private.assignment_vm_instances as instance
    set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
    perform private.emit_assignment_vm_cleanup(v_control.control_operation_id, 0);
  end if;
  return query select * from private.assignment_vm_control_result(v_control.control_operation_id, v_profile_id);
end
$function$;

ALTER FUNCTION "public"."request_assignment_instance_stop"(uuid, text) OWNER TO "ainigma_function_owner";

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
    reviewer_role              private.course_membership_role,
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
           v_existing_review.reviewer_role,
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
         v_review.reviewer_role,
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
         v_submission.verdict,
         v_submission.points_awarded_numerator::text,
         v_submission.points_awarded_denominator::text,
         v_submission.attempt_number::integer,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

ALTER FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) OWNER TO "ainigma_function_owner";

COMMENT ON FUNCTION "private"."assignment_submission_detail"(uuid) IS 'Internal raw-answer and latest-review projection used only by authorized learner/staff wrappers.';

COMMENT ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) IS 'Return one retained answer and latest review to an active owner/instructor of the same offering.';

COMMENT ON FUNCTION "public"."get_my_assignment_generation"(uuid) IS 'Return only the authenticated learner current/pending generation summary.';

COMMENT ON FUNCTION "public"."get_my_assignment_instance"(uuid) IS 'Return one authorized VM record and a non-secret connection descriptor.';

COMMENT ON FUNCTION "public"."get_my_assignment_progress"(text, text) IS 'Return the assignment identity, current learner subpart completion, points, bookmark state, deadline, and generation-lock summary.';

COMMENT ON FUNCTION "public"."get_my_assignment_submission"(uuid) IS 'Return one active learner own retained answer payload and latest review outcome.';

COMMENT ON FUNCTION "public"."get_my_course_progress"(text) IS 'Return current offering totals, repricing stable completed subparts using published points without rewriting award history.';

COMMENT ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) IS 'Owner/instructor offering-scoped progress review with an event-id keyset cursor; no answer or verifier material.';

COMMENT ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'Owner/instructor offering-scoped submission verdict review with a timestamp/UUID keyset cursor; no answer payload.';

COMMENT ON FUNCTION "public"."list_my_assignment_instances"(text, text) IS 'List learner-owned VM records and their non-secret connection descriptors.';

COMMENT ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'List the active learner own submission outcomes and latest review metadata without returning answer payloads.';

COMMENT ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) IS 'Learner-owned generation request with exact-version, deadline, lock, and idempotency enforcement.';

COMMENT ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) IS 'Persist a replacement generation and an immediate cleanup event.';

COMMENT ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) IS 'Persist an immediate stop event and release any scheduled cleanup delivery.';

COMMENT ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) IS 'Append one offering-scoped owner/instructor review and atomically replace the current score/completion projection.';

COMMENT ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) IS 'Learner-only current-generation submission with manual-review routing or Vault-backed HMAC verification, durable attempts, and atomic automatic awards.';

REVOKE ALL ON FUNCTION "private"."assignment_required_answers_complete"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_submission_detail"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_vm_control_result"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."jsonb_is_nonnegative_integer"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_assignment_semver"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_sha256_hex"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_generation"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_generation"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_generation"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_generation"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_instance"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_instance"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_instance"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_instance"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_outputs"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_outputs"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_outputs"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_outputs"(uuid) TO "authenticated";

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

REVOKE ALL ON FUNCTION "public"."list_available_courses"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_available_courses"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_available_courses"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_available_courses"() TO "anon", "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_assignment_instances"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_assignment_instances"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_instances"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_instances"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) TO "authenticated";

GRANT USAGE ON TYPE "private"."assignment_completion_source" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_output_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."course_access_authorization_status" TO "postgres";

ALTER TABLE "private"."assignment_generation_artifacts"
  ADD CONSTRAINT "assignment_generation_artifacts_digest_check" CHECK (private.valid_sha256_hex(artifact_digest));

ALTER TABLE "private"."assignment_generation_outputs"
  ADD CONSTRAINT "assignment_generation_outputs_check" CHECK ((((output_kind = 'download'::private.assignment_generation_output_kind) AND (object_ref IS
    NOT NULL) AND (object_ref = btrim(object_ref)) AND ((char_length(object_ref) >= 1) AND (char_length(object_ref) <= 2048)) AND (object_ref !~ '[[:cntrl:]]'::text) AND
    private.valid_sha256_hex(object_digest) AND (object_digest IS NOT NULL) AND (size_bytes IS
    NOT NULL) AND (size_bytes >= 0) AND (instruction_data IS NULL)) OR
    ((output_kind = 'instruction_data'::private.assignment_generation_output_kind) AND (object_ref IS NULL) AND (object_digest IS NULL) AND (size_bytes IS NULL) AND
    (instruction_data IS NOT NULL) AND (jsonb_typeof(instruction_data) = 'object'::text) AND (octet_length((instruction_data)::text) <= 65536))));

ALTER DOMAIN "private"."assignment_semver"
  ADD CONSTRAINT "assignment_semver_check" CHECK (((VALUE IS NULL) OR private.valid_assignment_semver(VALUE)));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_content_digest_check" CHECK (((content_digest IS NULL) OR private.valid_sha256_hex(content_digest)));

ALTER TABLE "private"."course_definition_releases"
  ADD CONSTRAINT "course_definition_releases_digest_check" CHECK (private.valid_sha256_hex(course_release_digest));
