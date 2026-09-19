-- Transaction-local Supabase Auth helpers. They are never installed by a
-- migration or exposed through the Data API.
create or replace function pg_temp.test_auth_user_exists(p_auth_user_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $function$
  select exists (select 1 from auth.users where id = p_auth_user_id);
$function$;

-- Validate before changing context so fixture typos fail closed rather than
-- silently exercising an unauthenticated denial path.
create or replace function pg_temp.test_authenticate_as(p_auth_user_id uuid)
returns void
language plpgsql security invoker set search_path = ''
as $function$
begin
  if p_auth_user_id is null or not pg_temp.test_auth_user_exists(p_auth_user_id) then
    raise invalid_parameter_value using message = 'test_auth_user_not_found';
  end if;
  perform pg_catalog.set_config('request.jwt.claim.sub', p_auth_user_id::text, true);
  perform pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object(
    'sub', p_auth_user_id::text, 'role', 'authenticated'
  )::text, true);
  -- Change role last so a failure leaves the caller's context unchanged.
  perform pg_catalog.set_config('role', 'authenticated', true);
end;
$function$;

-- Explicit malformed request for the authentication-boundary test.
create or replace function pg_temp.test_authenticate_without_subject()
returns void
language plpgsql security invoker set search_path = ''
as $function$
begin
  perform pg_catalog.set_config('request.jwt.claim.sub', null, true);
  perform pg_catalog.set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  perform pg_catalog.set_config('role', 'authenticated', true);
end;
$function$;

-- Explicit JWT for an Auth user that must not exist locally.
create or replace function pg_temp.test_authenticate_as_unprovisioned(p_auth_user_id uuid)
returns void
language plpgsql security invoker set search_path = ''
as $function$
begin
  if p_auth_user_id is null or pg_temp.test_auth_user_exists(p_auth_user_id) then
    raise invalid_parameter_value using
      message = 'test_auth_user_must_be_unprovisioned';
  end if;
  perform pg_catalog.set_config('request.jwt.claim.sub', p_auth_user_id::text, true);
  perform pg_catalog.set_config('request.jwt.claims', pg_catalog.jsonb_build_object(
    'sub', p_auth_user_id::text, 'role', 'authenticated'
  )::text, true);
  perform pg_catalog.set_config('role', 'authenticated', true);
end;
$function$;

-- RESET ROLE alone leaves the transaction-local JWT settings behind.
create or replace function pg_temp.test_reset_authentication()
returns void
language plpgsql security invoker set search_path = ''
as $function$
begin
  perform pg_catalog.set_config('request.jwt.claim.sub', null, true);
  perform pg_catalog.set_config('request.jwt.claims', null, true);
  perform pg_catalog.set_config('role', 'none', true);
end;
$function$;
