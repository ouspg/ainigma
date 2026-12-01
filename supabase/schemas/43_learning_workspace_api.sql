-- One request-sized participant projection. Offering structure and presentation stay
-- in the compiled Git manifest; progress is calculated from durable assignment
-- state, and announcements come from the operational offering feed.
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
  with enrolled_offerings as (
    select
      offering.id,
      offering.offering_key,
      offering.track_key,
      offering.track_release_id,
      offering.starts_at,
      offering.ends_at,
      offering.status,
      membership.role
    from public.offerings as offering
    join public.offering_memberships as membership
      on membership.offering_id = offering.id
     and membership.profile_id = v_profile_id
     and membership.status = 'active'
    where offering.status in ('published', 'archived')
      or membership.role in ('owner', 'instructor')
  ),
  subpart_scores as (
    select offering.id as offering_id, score.*
    from enrolled_offerings as offering
    cross join lateral private.assignment_subpart_scores(v_profile_id, offering.id) as score
  ),
  offering_progress as (
    select
      offering.id as offering_id,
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
    from enrolled_offerings as offering
    left join subpart_scores as score on score.offering_id = offering.id
    group by offering.id
  ),
  assignment_progress as (
    select
      score.assignment_id,
      count(*) filter (where score.is_required)::integer as required_total,
      count(*) filter (where score.is_required and score.completed)::integer as required_completed,
      coalesce(bool_or(score.has_activity), false) as has_activity
    from subpart_scores as score
    group by score.assignment_id
  ),
  available_assignments as (
    select
      assignment.id,
      assignment.assignment_key,
      offering.offering_key,
      offering.track_key,
      private.effective_assignment_deadline(
        assignment.id,
        offering.id,
        v_profile_id
      ) as effective_deadline,
      private.assignment_progress_status(
        coalesce(progress.required_total, 0),
        coalesce(progress.required_completed, 0),
        coalesce(progress.has_activity, false)
      ) as progress_status
    from enrolled_offerings as offering
    join private.assignments as assignment on assignment.offering_id = offering.id
    left join assignment_progress as progress on progress.assignment_id = assignment.id
    where offering.status = 'published'
      and offering.role = 'participant'
      and assignment.availability = 'enabled'
  ),
  recent_activity as materialized (
    select * from public.list_my_activity(null, 51)
  )
  select jsonb_build_object(
    'as_of', current_timestamp,
    'offerings', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', offering.offering_key,
            'track_key', offering.track_key,
            'track_release_id', offering.track_release_id,
            'starts_at', offering.starts_at,
            'ends_at', offering.ends_at,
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
          order by offering.offering_key
        )
        from enrolled_offerings as offering
        join offering_progress as progress on progress.offering_id = offering.id
      ),
      '[]'::jsonb
    ),
    'announcements', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', announcement.id,
            'offering_key', announcement.offering_key,
            'track_key', announcement.track_key,
            'title', announcement.title,
            'published_at', announcement.published_at
          )
          order by announcement.published_at desc, announcement.id desc
        )
        from (
          select
            announcement.id,
            offering.offering_key,
            offering.track_key,
            announcement.title,
            announcement.published_at
          from private.offering_announcements as announcement
          join enrolled_offerings as offering on offering.id = announcement.offering_id
          order by announcement.published_at desc, announcement.id desc
          limit 20
        ) as announcement
      ),
      '[]'::jsonb
    ),
    'assignments', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', assignment.id,
            'offering_key', assignment.offering_key,
            'track_key', assignment.track_key,
            'assignment_key', assignment.assignment_key,
            'effective_deadline', assignment.effective_deadline,
            'progress_status', assignment.progress_status
          )
          order by assignment.effective_deadline nulls last,
            assignment.offering_key, assignment.assignment_key
        )
        from available_assignments as assignment
      ),
      '[]'::jsonb
    ),
    'activity', coalesce(
      (
        select jsonb_agg(to_jsonb(activity) order by activity.event_id desc)
        from (select * from recent_activity order by event_id desc limit 50) as activity
      ),
      '[]'::jsonb
    ),
    'activity_has_more', (select count(*) > 50 from recent_activity)
  )
  into v_result;

  return v_result;
end
$function$;

comment on function public.get_my_learning_workspace() is
  'Return the authenticated participant workspace projection without authored track content or verifier material.';
