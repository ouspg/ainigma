SET local check_function_bodies = off;

DROP FUNCTION "public"."get_my_assignment_progress"(text, text);

CREATE OR REPLACE FUNCTION public.get_my_assignment_progress (
  p_offering_key   text,
  p_assignment_key text
)
  RETURNS TABLE (
    assignment_id               uuid,
    assignment_key              text,
    assignment_version          text,
    subpart_key                 text,
    subpart_type                text,
    required                    boolean,
    available_points            integer,
    earned_points               integer,
    completed                   boolean,
    completion_source           text,
    bookmarked                  boolean,
    effective_deadline          timestamp with time zone,
    generation_locked           boolean,
    progress_status             text,
    required_subparts_completed integer,
    required_subparts_total     integer,
    earned_points_total         integer,
    available_points_total      integer,
    required_progress_percent   integer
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
           coalesce(sum(rows.earned_points), 0)::integer as earned_total,
           coalesce(sum(rows.available_points), 0)::integer as available_total,
           coalesce((select activity.has_activity from activity), false) as has_activity
    from subpart_rows as rows
  )
  select v_assignment_id,
         v_assignment_key::text,
         v_assignment_version::text,
         rows.subpart_key::text,
         rows.subpart_type::text,
         rows.is_required,
         rows.available_points,
         rows.earned_points,
         rows.completed,
         rows.completion_source,
         rows.bookmarked,
         v_effective_deadline,
         coalesce(state.generation_locked_at is not null, false),
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity)::text,
         summary.required_completed,
         summary.required_total,
         summary.earned_total,
         summary.available_total,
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

COMMENT ON FUNCTION "public"."get_my_assignment_progress"(text, text) IS 'Return the assignment identity, current learner subpart completion, points, bookmark state, deadline, and generation-lock summary.';

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "authenticated";
