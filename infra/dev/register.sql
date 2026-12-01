-- Registers the dev stack's two least-privilege logins and the routing between
-- them. Idempotent: run on every `up` and after every `supabase db reset`.
-- Inputs come from runtime.sh through the environment.
\set ON_ERROR_STOP on
\getenv offering AINIGMA_DEV_OFFERING
\getenv version_range AINIGMA_DEV_ASSIGNMENT_VERSIONS
\getenv socket_path AINIGMA_SANDBOX_CHALLENGE_SOCKET
\getenv worker_login AINIGMA_DEV_WORKER_LOGIN
\getenv worker_password AINIGMA_DEV_WORKER_PASSWORD
\getenv worker_uid AINIGMA_DEV_WORKER_UID
\getenv ingress_login AINIGMA_DEV_INGRESS_LOGIN
\getenv ingress_password AINIGMA_DEV_INGRESS_PASSWORD
\getenv ingress_uid AINIGMA_DEV_INGRESS_UID

-- Fixed identities, so a re-run finds its earlier rows.
\set worker_host_id '74000000-0000-4000-8000-000000000101'
\set ingress_host_id '74000000-0000-4000-8000-000000000102'
\set endpoint_id '74000000-0000-4000-8000-000000000103'
\set endpoint_generation '74000000-0000-4000-8000-000000000104'

\o /dev/null
begin;
set local lock_timeout = '5s';
set local statement_timeout = '15s';
select pg_advisory_xact_lock(74000000, 101);

-- The offering by route key, which survives a reseed, or by its ID.
select set_config('ainigma_dev.offering', :'offering', true);
do $offering$
begin
  if not exists (
    select 1 from public.offerings
    where route_key = current_setting('ainigma_dev.offering')
      or id::text = lower(current_setting('ainigma_dev.offering'))
  ) then
    raise exception 'no offering has the route key or ID %', current_setting('ainigma_dev.offering');
  end if;
end
$offering$;
select id as offering_id from public.offerings
where route_key = :'offering' or id::text = lower(:'offering') \gset

-- Creates the login or resets its password. An existing role with any other
-- attribute or membership is refused rather than repaired.
create function pg_temp.dev_login(p_login name, p_password text, p_capability name)
returns void
language plpgsql
as $function$
declare
  v_role pg_catalog.pg_roles%rowtype;
begin
  select * into v_role from pg_catalog.pg_roles where rolname = p_login;
  if found then
    if not v_role.rolcanlogin or v_role.rolsuper or v_role.rolbypassrls
      or v_role.rolcreaterole or v_role.rolcreatedb or v_role.rolreplication
      or exists (
        select 1
        from pg_catalog.pg_auth_members as membership
        join pg_catalog.pg_roles as granted on granted.oid = membership.roleid
        where membership.member = v_role.oid and granted.rolname <> p_capability
      )
    then
      raise exception 'existing login % has unexpected privileges', p_login;
    end if;
    execute format('alter role %I password %L', p_login, p_password);
  else
    execute format('create role %I login password %L', p_login, p_password);
  end if;
  execute format('grant %I to %I', p_capability, p_login);
  execute format('grant connect on database postgres to %I', p_login);
end
$function$;

select pg_temp.dev_login(:'worker_login', :'worker_password', 'ainigma_instance_worker');
select pg_temp.dev_login(:'ingress_login', :'ingress_password', 'ainigma_ingress');

select private.register_worker_host(
  :'worker_host_id', :'worker_login', 'instance_worker', 'dev-sandbox-worker', :'offering_id'
);
select private.register_worker_assignment_support(:'worker_host_id', 'instance', :'version_range');
select private.register_ingress_host(:'ingress_host_id', :'ingress_login', 'dev-ingress', :ingress_uid);
select private.register_worker_ingress_endpoint(
  :'endpoint_id', :'worker_host_id', :'endpoint_generation', 'local_unix',
  :'socket_path', :worker_uid, null, null, null, true
);
select private.bind_ingress_worker_endpoint(:'ingress_host_id', :'endpoint_id');

-- The registrations keep an existing row unchanged, so a changed setting would
-- otherwise be ignored without notice.
select set_config('ainigma_dev.offering_id', :'offering_id', true),
  set_config('ainigma_dev.worker_host_id', :'worker_host_id', true),
  set_config('ainigma_dev.ingress_host_id', :'ingress_host_id', true),
  set_config('ainigma_dev.endpoint_id', :'endpoint_id', true),
  set_config('ainigma_dev.socket_path', :'socket_path', true),
  set_config('ainigma_dev.worker_uid', :'worker_uid', true),
  set_config('ainigma_dev.ingress_uid', :'ingress_uid', true);
do $check$
begin
  if not exists (
    select 1 from private.worker_hosts
    where worker_host_id = current_setting('ainigma_dev.worker_host_id')::uuid
      and offering_id = current_setting('ainigma_dev.offering_id')::uuid
      and status <> 'disabled'
  ) or not exists (
    select 1 from private.ingress_hosts
    where ingress_host_id = current_setting('ainigma_dev.ingress_host_id')::uuid
      and expected_peer_uid = current_setting('ainigma_dev.ingress_uid')::bigint
  ) or not exists (
    select 1 from private.worker_ingress_endpoints
    where endpoint_id = current_setting('ainigma_dev.endpoint_id')::uuid
      and unix_socket_path = current_setting('ainigma_dev.socket_path')
      and expected_peer_uid = current_setting('ainigma_dev.worker_uid')::bigint
      and enabled
  ) then
    raise exception 'the dev worker is registered with other settings; reset the database to change them';
  end if;
end
$check$;
commit;
