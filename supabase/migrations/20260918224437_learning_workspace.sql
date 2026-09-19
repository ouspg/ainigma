SET local check_function_bodies = off;

CREATE TABLE "private"."course_announcements" (
  "id"               uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_id"        uuid                     NOT NULL,
  "announcement_key" text                     NOT NULL,
  "title"            text                     NOT NULL,
  "published_at"     timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "created_at"       timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_announcements_course_key_unique" UNIQUE (course_id, announcement_key),
  CONSTRAINT "course_announcements_key_check" CHECK ((announcement_key ~ '^[a-z][a-z0-9-]{2,127}$'::text)),
  CONSTRAINT "course_announcements_pkey" PRIMARY KEY (id),
  CONSTRAINT "course_announcements_title_check" CHECK (((title = btrim(title)) AND ((char_length(title) >= 1) AND (char_length(title) <= 240)) AND (title !~ '[[:cntrl:]]'::text)))
);

ALTER TABLE "private"."course_announcements"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_announcements"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.get_my_learning_workspace()
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
            'title', announcement.title,
            'published_at', announcement.published_at
          )
          order by announcement.published_at desc, announcement.id desc
        )
        from (
          select
            announcement.id,
            course.offering_key,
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
    -- Agenda and activity must come from real assignment/workflow events. Keep
    -- the contract explicit and empty instead of publishing seeded fiction.
    'agenda', '[]'::jsonb,
    'activity', '[]'::jsonb
  )
  into v_result;

  return v_result;
end
$function$;

ALTER FUNCTION "public"."get_my_learning_workspace"() OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."course_announcements"
  ADD CONSTRAINT "course_announcements_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

CREATE INDEX course_announcements_course_published_idx ON private.course_announcements USING btree (course_id, published_at DESC, id DESC);

CREATE TRIGGER course_announcements_reject_mutation
  BEFORE DELETE OR UPDATE ON private.course_announcements
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE POLICY "course_announcements_function_access" ON "private"."course_announcements"
  FOR SELECT
  TO "ainigma_function_owner"
  USING (true);

COMMENT ON FUNCTION "public"."get_my_learning_workspace"() IS 'Return the authenticated learner workspace projection without authored course content or verifier material.';

COMMENT ON TABLE "private"."course_announcements" IS 'Append-only dated announcements shown to active members of one course offering.';

REVOKE ALL ON FUNCTION "public"."get_my_learning_workspace"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_learning_workspace"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_learning_workspace"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_learning_workspace"() TO "authenticated";

GRANT SELECT ON TABLE "private"."course_announcements" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_announcements" TO "postgres";
