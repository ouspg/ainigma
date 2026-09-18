-- Resolve generated development fixtures by semantic identity. Tests should
-- not copy UUID implementation details from dev-personas.json or seed.sql.
-- These helpers live only in pg_temp and disappear with the test transaction.
create or replace function pg_temp.test_auth_user_id(p_persona_key text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $function$
  select auth_user.id
  from (
    values
      ('empty_learner', 'empty-learner@local.ainigma'),
      ('pending_learner', 'pending-learner@local.ainigma'),
      ('member_course_a', 'learner-a@local.ainigma'),
      ('member_course_b', 'learner-b@local.ainigma'),
      ('member_both_courses', 'learner-both@local.ainigma'),
      ('instructor', 'instructor@local.ainigma'),
      ('owner', 'owner@local.ainigma')
  ) as persona(persona_key, email)
  join auth.users as auth_user on auth_user.email = persona.email
  where persona.persona_key = p_persona_key;
$function$;

create or replace function pg_temp.test_course_release_id(p_release_key text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $function$
  select release.id
  from (
    values
      ('test_course_a_release_1', 'ainigma-dev:test-course-a:release-1'),
      ('test_course_b_release_1', 'ainigma-dev:test-course-b:release-1'),
      ('hardware_security_release_1', 'ainigma-dev:software-hardware-security:release-1')
  ) as fixture(release_key, artifact_ref)
  join private.course_definition_releases as release
    on release.artifact_ref = fixture.artifact_ref
  where fixture.release_key = p_release_key;
$function$;
