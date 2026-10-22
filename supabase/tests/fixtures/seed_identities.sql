-- Resolve generated development fixtures by semantic identity. Tests should
-- not copy UUID implementation details from dev-personas.json or seed.sql.
-- These helpers live only in pg_temp and disappear with the test transaction.
-- Read-only lookups use the fixture owner's authority to resolve scenario
-- inputs under any role; authorization assertions still call the real API.
\ir auth_context.sql

create or replace function pg_temp.test_identity(p_persona_key text)
returns auth.identities
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_identity auth.identities;
begin
  select identity_row.* into strict v_identity
  from auth.identities as identity_row
  where identity_row.provider = 'github'
    and identity_row.identity_data ->> 'user_name' = 'ainigma-local-' || p_persona_key;
  return v_identity;
end;
$function$;

create or replace function pg_temp.test_auth_user_id(p_persona_key text)
returns uuid
language sql stable security invoker set search_path = ''
as $function$
  select (pg_temp.test_identity(p_persona_key)).user_id;
$function$;

create or replace function pg_temp.test_external_user_id(p_persona_key text)
returns text
language sql stable security invoker set search_path = ''
as $function$
  select (pg_temp.test_identity(p_persona_key)).provider_id;
$function$;

create or replace function pg_temp.test_external_user_name(p_persona_key text)
returns text
language sql stable security invoker set search_path = ''
as $function$
  select (pg_temp.test_identity(p_persona_key)).identity_data ->> 'user_name';
$function$;

create or replace function pg_temp.test_profile_id(p_persona_key text)
returns uuid
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_profile_id uuid;
begin
  select link.profile_id into strict v_profile_id
  from private.auth_user_links as link
  where link.auth_user_id = pg_temp.test_auth_user_id(p_persona_key);
  return v_profile_id;
end;
$function$;

-- Live lookups use the complete domain identity. These helpers only resolve
-- fixture IDs; assertions about visibility still query the real RPC or table.
create or replace function pg_temp.test_course_id(p_definition_key text, p_offering_key text)
returns uuid
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_course_id uuid;
begin
  select course.id into strict v_course_id
  from public.courses as course
  where course.course_definition_key = p_definition_key
    and course.offering_key = p_offering_key;
  return v_course_id;
end;
$function$;

create or replace function pg_temp.test_assignment_id(
  p_definition_key text, p_offering_key text, p_assignment_key text
)
returns uuid
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_assignment_id uuid;
begin
  select assignment.id into strict v_assignment_id
  from private.assignments as assignment
  where assignment.course_id = pg_temp.test_course_id(p_definition_key, p_offering_key)
    and assignment.assignment_key = p_assignment_key;
  return v_assignment_id;
end;
$function$;

create or replace function pg_temp.test_external_group(p_definition_key text)
returns private.course_definition_external_groups
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_group private.course_definition_external_groups;
begin
  select external_group.* into strict v_group
  from private.course_definition_external_groups as external_group
  where external_group.course_definition_key = p_definition_key;
  return v_group;
end;
$function$;

-- Snapshot seeded offering releases before a test mutates an offering. The
-- lookup stays tied to seed semantics without copying release UUIDs or refs.
create temporary table test_seed_course_releases on commit drop as
select course.course_definition_key, course.offering_key, course.course_definition_release_id
from public.courses as course;

create or replace function pg_temp.test_course_release_id(
  p_definition_key text, p_offering_key text
)
returns uuid
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_release_id uuid;
begin
  select fixture.course_definition_release_id into strict v_release_id
  from pg_temp.test_seed_course_releases as fixture
  where fixture.course_definition_key = p_definition_key
    and fixture.offering_key = p_offering_key;
  -- NULL is a valid release pointer for an unpublished rolling offering.
  return v_release_id;
end;
$function$;

-- The JavaScript harnesses still include this file and use the original
-- one-key interface. Keep it until their separate refactor, but reject an
-- ambiguous offering key instead of returning an arbitrary course's release.
create or replace function pg_temp.test_course_release_id(p_offering_key text)
returns uuid
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_release_id uuid;
begin
  select fixture.course_definition_release_id into strict v_release_id
  from pg_temp.test_seed_course_releases as fixture
  where fixture.offering_key = p_offering_key;
  return v_release_id;
end;
$function$;
