-- One request-sized learner projection. Course structure and presentation stay
-- in the compiled Git manifest; progress is calculated from durable assignment
-- state, and announcements come from the operational course feed.
create function public.get_my_learning_workspace()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_result jsonb;
begin
  with enrolled_courses as (
    select
      course.id,
      course.offering_key,
      course.course_definition_key,
      course.course_definition_release_id,
      course.starts_at,
      course.ends_at
    from public.courses as course
    join public.course_memberships as membership
      on membership.course_id = course.id
     and membership.profile_id = v_profile_id
     and membership.status = 'active'
    where course.status in ('published', 'archived')
      or membership.role in ('owner', 'instructor')
  ),
  course_progress as (
    select
      course.id as course_id,
      count(*) filter (where score.is_required)::integer as required_total,
      count(*) filter (where score.is_required and score.completed)::integer as required_completed,
      private.rational_sum(
        score.earned_points_numerator,
        score.earned_points_denominator
      ) as earned_points,
      private.rational_sum(
        score.available_points_numerator,
        score.available_points_denominator
      ) as available_points,
      coalesce(bool_or(score.has_activity), false) as has_activity
    from enrolled_courses as course
    left join lateral private.assignment_subpart_scores(v_profile_id, course.id) as score
      on true
    group by course.id
  )
  select jsonb_build_object(
    'as_of', current_timestamp,
    'courses', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', course.offering_key,
            'course_definition_key', course.course_definition_key,
            'course_definition_release_id', course.course_definition_release_id,
            'starts_at', course.starts_at,
            'ends_at', course.ends_at,
            'required_activities_completed', progress.required_completed,
            'required_activities_total', progress.required_total,
            'earned_points_numerator', (progress.earned_points).numerator::text,
            'earned_points_denominator', (progress.earned_points).denominator::text,
            'available_points_numerator', (progress.available_points).numerator::text,
            'available_points_denominator', (progress.available_points).denominator::text,
            'progress_percent', case
              when progress.required_total = 0 then null
              else (progress.required_completed::bigint * 100 / progress.required_total)::integer
            end,
            'progress_status', private.assignment_progress_status(
              progress.required_total,
              progress.required_completed,
              progress.has_activity
            )
          )
          order by course.offering_key
        )
        from enrolled_courses as course
        join course_progress as progress on progress.course_id = course.id
      ),
      '[]'::jsonb
    ),
    'announcements', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', announcement.id,
            'offering_key', announcement.offering_key,
            'course_definition_key', announcement.course_definition_key,
            'title', announcement.title,
            'published_at', announcement.published_at
          )
          order by announcement.published_at desc, announcement.id desc
        )
        from (
          select
            announcement.id,
            course.offering_key,
            course.course_definition_key,
            announcement.title,
            announcement.published_at
          from private.course_announcements as announcement
          join enrolled_courses as course on course.id = announcement.course_id
          order by announcement.published_at desc, announcement.id desc
          limit 20
        ) as announcement
      ),
      '[]'::jsonb
    ),
    -- Agenda must come from real scheduling events. Keep its contract explicit
    -- and empty until that durable projection exists.
    'agenda', '[]'::jsonb,
    'activity', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'event_id', activity.event_id,
            'offering_key', activity.offering_key,
            'course_definition_key', activity.course_definition_key,
            'assignment_id', activity.assignment_id,
            'assignment_key', activity.assignment_key,
            'activity_kind', activity.activity_kind,
            'occurred_at', activity.occurred_at,
            'is_cleared', activity.is_cleared
          )
          order by activity.event_id desc
        )
        from public.list_my_activity(null, 50) as activity
      ),
      '[]'::jsonb
    )
  )
  into v_result;

  return v_result;
end
$function$;

comment on function public.get_my_learning_workspace() is
  'Return the authenticated learner workspace projection without authored course content or verifier material.';
