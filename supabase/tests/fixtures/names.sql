-- Names: world lookups and values a scenario remembers
-- Lookups run with the fixture owner's authority so a scenario can name its
-- inputs under any role. They resolve identities only; every assertion about
-- visibility still calls the real API as an actor.

create function t.identity(p_persona text)
returns auth.identities language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_identity auth.identities;
begin
  select identity_row.* into strict v_identity
  from auth.identities as identity_row
  where identity_row.provider = 'github'
    and identity_row.identity_data ->> 'user_name' = 'ainigma-local-' || p_persona;
  return v_identity;
end;
$function$;

create function t.user_id(p_persona text)
returns uuid language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_user_id uuid;
begin
  select person.user_id into v_user_id from t.people as person where person.key = p_persona;
  return coalesce(v_user_id, (t.identity(p_persona)).user_id);
end;
$function$;

create function t.external_user_id(p_persona text)
returns text language sql stable security invoker set search_path = ''
as $function$
  select (t.identity(p_persona)).provider_id;
$function$;

create function t.external_user_name(p_persona text)
returns text language sql stable security invoker set search_path = ''
as $function$
  select (t.identity(p_persona)).identity_data ->> 'user_name';
$function$;

create function t.profile(p_persona text)
returns uuid language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_profile_id uuid;
begin
  select link.profile_id into strict v_profile_id
  from private.auth_user_links as link
  where link.auth_user_id = t.user_id(p_persona);
  return v_profile_id;
end;
$function$;

-- Creates an Auth user through the real provisioning path and makes it an
-- actor. Its identity is generated, so suites never write user UUIDs.
create function t.new_person(
  p_key text, p_email text default null, p_app_metadata jsonb default '{}'
)
returns uuid language plpgsql security invoker set search_path = ''
as $function$
declare
  v_user_id uuid := pg_catalog.gen_random_uuid();
begin
  insert into t.people (key, user_id) values (p_key, v_user_id);
  insert into auth.users (
    id, aud, role, email, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) values (
    v_user_id, 'authenticated', 'authenticated',
    -- Unique per load: a harness may commit one toolkit load and start another.
    coalesce(p_email, p_key || '-' || v_user_id::text || '@example.test'),
    p_app_metadata, '{}', pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
  );
  return v_user_id;
end;
$function$;

create function t.offering_row(p_name text)
returns t.offerings language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_offering t.offerings;
begin
  select offering.* into strict v_offering from t.offerings as offering where offering.name = p_name;
  return v_offering;
end;
$function$;

create function t.offering(p_offering text)
returns text language sql stable security invoker set search_path = ''
as $function$
  select (t.offering_row(p_offering)).definition_key || '-' || (t.offering_row(p_offering)).offering_key;
$function$;

create function t.offering_id(p_offering text)
returns uuid language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_offering_id uuid;
begin
  select offering.id into strict v_offering_id
  from public.offerings as offering
  where offering.track_key = (t.offering_row(p_offering)).definition_key
    and offering.offering_key = (t.offering_row(p_offering)).offering_key;
  return v_offering_id;
end;
$function$;

-- Seeded releases are snapshotted before any suite changes an offering.
create table t.seed_releases as
select offering.name, live.track_release_id as release_id
from t.offerings as offering
join public.offerings as live
  on live.track_key = offering.definition_key
  and live.offering_key = offering.offering_key;

create function t.release_id(p_offering text)
returns uuid language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_release_id uuid;
begin
  select release.release_id into strict v_release_id
  from t.seed_releases as release where release.name = p_offering;
  -- NULL is a valid release pointer for an unpublished rolling offering.
  return v_release_id;
end;
$function$;

create function t.external_group(p_offering text)
returns private.track_external_groups
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_group private.track_external_groups;
begin
  select external_group.* into strict v_group
  from private.track_external_groups as external_group
  where external_group.track_key = (t.offering_row(p_offering)).definition_key;
  return v_group;
end;
$function$;

create function t.assignment_id(p_assignment_key text, p_offering text default 'a')
returns uuid language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_assignment_id uuid;
begin
  select assignment.id into strict v_assignment_id
  from private.assignments as assignment
  where assignment.offering_id = t.offering_id(p_offering)
    and assignment.assignment_key = p_assignment_key;
  return v_assignment_id;
end;
$function$;

create function t.assignment_version(p_assignment_key text)
returns text language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_version text;
begin
  select fixture.assignment_version::text into strict v_version
  from t.assignment_fixtures as fixture
  where fixture.assignment_key = p_assignment_key;
  return v_version;
end;
$function$;

-- Values created during a scenario, by name. A name is written once.
create table t.refs (name text primary key, value text not null);

create function t.remember(p_name text, p_value text)
returns void language sql security invoker set search_path = ''
as $function$
  insert into t.refs (name, value) values (p_name, p_value);
$function$;

-- Deliberately moves a name to a new value; t.remember never overwrites.
create function t.replace(p_name text, p_value text)
returns void language plpgsql security invoker set search_path = ''
as $function$
begin
  update t.refs set value = p_value where name = p_name;
  if not found then
    raise no_data_found using message = 'unknown reference ' || p_name;
  end if;
end;
$function$;

create function t.ref(p_name text)
returns text language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_value text;
begin
  select ref.value into strict v_value from t.refs as ref where ref.name = p_name;
  return v_value;
end;
$function$;

create function t.id(p_name text)
returns uuid language sql stable security invoker set search_path = ''
as $function$
  select t.ref(p_name)::uuid;
$function$;

select t.remember('unprovisioned_user', pg_catalog.gen_random_uuid()::text);
