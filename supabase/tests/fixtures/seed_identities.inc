-- Resolve generated development fixtures by semantic identity. Tests should
-- not copy UUID implementation details from dev-personas.json or seed.sql.
-- These helpers live only in pg_temp and disappear with the test transaction.
\ir auth_context.inc

create or replace function pg_temp.test_auth_user_id(p_persona_key text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $function$
  select identity_row.user_id
  from auth.identities as identity_row
  where identity_row.provider = 'github'
    and identity_row.identity_data ->> 'user_name' = 'ainigma-local-' || p_persona_key;
$function$;

-- Snapshot seeded offering releases before a test mutates an offering. The
-- lookup stays tied to seed semantics without copying release UUIDs or refs.
create temporary table test_seed_course_releases on commit drop as
select course.offering_key, course.course_definition_release_id
from public.courses as course;

create or replace function pg_temp.test_course_release_id(p_offering_key text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $function$
  select fixture.course_definition_release_id
  from pg_temp.test_seed_course_releases as fixture
  where fixture.offering_key = p_offering_key;
$function$;
