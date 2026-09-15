SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.list_course_assignment_grades (
  p_offering_key    text,
  p_assignment_key  text    DEFAULT NULL::text,
  p_cursor_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    profile_id           uuid,
    learner_display_name text,
    assignment_id        uuid,
    assignment_key       text,
    assignment_version   text,
    subpart_key          text,
    required             boolean,
    available_points     integer,
    earned_points        integer,
    completion_source    text,
    generation_id        uuid,
    grading_event_id     bigint,
    attempt_number       integer,
    verified_at          timestamp with time zone,
    effective_deadline   timestamp with time zone,
    generation_locked    boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_limit integer;
begin
  v_actor_profile_id := private.current_profile_id();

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
         subpart.points::integer,
         progress.points_earned::integer,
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
    on version.id = progress.assignment_version_id
   and version.assignment_definition_id = progress.assignment_definition_id
   and version.assignment_key = progress.assignment_key
  join private.assignment_version_subparts as subpart
    on subpart.id = progress.subpart_id
   and subpart.assignment_version_id = progress.assignment_version_id
   and subpart.assignment_definition_id = progress.assignment_definition_id
   and subpart.assignment_key = progress.assignment_key
   and subpart.subpart_key = progress.subpart_key
  join private.assignment_grading_events as event_row
    on event_row.grading_event_id = progress.source_grading_event_id
   and event_row.event_kind = 'award'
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
    submission_id        uuid,
    profile_id           uuid,
    learner_display_name text,
    assignment_id        uuid,
    assignment_key       text,
    assignment_version   text,
    subpart_key          text,
    verdict              text,
    points_awarded       integer,
    attempt_number       integer,
    generation_id        uuid,
    submitted_at         timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_limit integer;
begin
  v_actor_profile_id := private.current_profile_id();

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
         submission.verdict::text,
         submission.points_awarded::integer,
         submission.attempt_number::integer,
         submission.generation_id,
         submission.submitted_at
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

COMMENT ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) IS 'Owner/instructor offering-scoped progress review with an event-id keyset cursor; no answer or verifier material.';

COMMENT ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'Owner/instructor offering-scoped submission verdict review with a timestamp/UUID keyset cursor; no answer payload.';

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";
