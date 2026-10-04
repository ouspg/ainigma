SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.get_my_course_membership (
  p_course_route_key text
)
  RETURNS TABLE (
    offering_key                 text,
    course_definition_key        text,
    course_definition_release_id uuid
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
begin
  return query
  select course.offering_key, course.course_definition_key, course.course_definition_release_id
  from public.courses as course
  join public.course_memberships as membership on membership.course_id = course.id
  where membership.profile_id = v_profile_id
    and membership.status = 'active'
    and (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
    and (
      course.status in ('published', 'archived')
      or (course.status = 'draft' and membership.role in ('owner', 'instructor'))
    );
end
$function$;

ALTER FUNCTION "public"."get_my_course_membership"(text) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "public"."get_my_course_membership"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_course_membership"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_membership"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_membership"(text) TO "authenticated";
