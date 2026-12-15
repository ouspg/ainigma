-- Run with psql -XqAt as the local Supabase administrator.
\set ON_ERROR_STOP on
\getenv offering AINIGMA_DEV_OFFERING
\getenv mode AINIGMA_DEV_MODE
\set catalog 'local-range'
\getenv socket_path AINIGMA_SANDBOX_CHALLENGE_SOCKET
\getenv worker_login AINIGMA_DEV_WORKER_LOGIN
\getenv worker_password AINIGMA_DEV_WORKER_PASSWORD
\getenv worker_uid AINIGMA_DEV_WORKER_UID
\getenv ingress_login AINIGMA_DEV_INGRESS_LOGIN
\getenv ingress_password AINIGMA_DEV_INGRESS_PASSWORD
\getenv ingress_uid AINIGMA_DEV_INGRESS_UID

\set worker_host_id '74000000-0000-4000-8000-000000000101'
\set ingress_host_id '74000000-0000-4000-8000-000000000102'
\set endpoint_id '74000000-0000-4000-8000-000000000103'
\set endpoint_generation '74000000-0000-4000-8000-000000000104'
\set builder_host_id '74000000-0000-4000-8000-000000000105'

\o /dev/null
begin;
set local lock_timeout = '5s';
set local statement_timeout = '15s';
set local search_path = pg_catalog;
set local log_parameter_max_length = 0;
set local log_parameter_max_length_on_error = 0;
set local password_encryption = 'scram-sha-256';
select pg_advisory_xact_lock(74000000, 101);

-- Refuse the platform's default Vault grants until the project owner has
-- applied vault_access.sql. No API or service login needs to decrypt secrets.
do $$
begin
  if exists (
    select from pg_roles
    where (rolname in ('anon', 'authenticated', 'service_role')
           or (rolname like 'ainigma\_%' and rolname <> 'ainigma_function_owner'))
      and has_schema_privilege(oid, 'vault', 'usage')
  ) then
    raise exception 'apply supabase/vault_access.sql before registering workers';
  end if;
end
$$;

-- This Vault version inserts the create_secret argument before encrypting
-- it. Only pass a placeholder there. update_secret encrypts before storage.
create function pg_temp.store_secret(p_name text, p_value text)
returns uuid language plpgsql as $$
declare
  secret_id uuid := vault.create_secret('pending', p_name);
begin
  perform vault.update_secret(secret_id, p_value);
  return secret_id;
end
$$;

-- The registrar authenticates any legacy password before binding it here.
-- Read back from Vault even on first creation, before retiring any files.
create function pg_temp.dev_secret(p_name text, p_new boolean, p_legacy text)
returns text language plpgsql as $$
declare
  value text;
begin
  p_legacy := nullif(p_legacy, '');
  if exists (select from vault.secrets where name = p_name) then
    if p_new then
      raise exception 'unexpected existing development secret %', p_name;
    end if;
  elsif p_new and p_legacy is null then
    perform pg_temp.store_secret(p_name, encode(extensions.gen_random_bytes(32), 'hex'));
  elsif not p_new and p_legacy is not null then
    perform pg_temp.store_secret(p_name, p_legacy);
  else
    raise exception 'missing or inconsistent development secret %', p_name;
  end if;
  select decrypted_secret into strict value from vault.decrypted_secrets where name = p_name;
  if value is null or value !~ '^[0-9a-f]{64}$' or (p_legacy is not null and value <> p_legacy) then
    raise exception 'invalid or conflicting development secret %', p_name;
  end if;
  return value;
end
$$;

-- Only provision credentials with a new host. A restart must never reset a
-- password or restore revoked access. Bind passwords outside the query text.
create function pg_temp.dev_login(p_login text, p_capability regrole, p_new boolean, p_legacy text)
returns text language plpgsql as $$
declare
  api boolean := p_capability::text = 'ainigma_range_api';
  provision boolean := p_new and not exists (select from pg_roles where rolname = p_login);
  password text;
begin
  if p_login <> p_capability::text || '_dev' then
    raise exception 'invalid development credential for %', p_capability;
  end if;
  password := pg_temp.dev_secret('ainigma-local-' || p_login || '-password', provision, p_legacy);
  if provision then
    begin
      execute format('create role %I login noinherit password %L', p_login, password);
    exception when others then
      -- Suppress dynamic SQL context that would include the password.
      raise exception 'failed to provision development login %', p_login;
    end;
    execute format('grant %s to %I with inherit %s, set %s',
      p_capability, p_login, (not api)::text, api::text);
    execute format('grant connect on database postgres to %I', p_login);
  end if;

  if not exists (
    select from pg_authid r join pg_auth_members m on m.member = r.oid
    where r.rolname = p_login and r.rolcanlogin and r.rolpassword is not null
      and (r.rolvaliduntil is null or r.rolvaliduntil > now())
      and r.rolconnlimit <> 0 and has_database_privilege(r.oid, current_database(), 'connect')
      and not (r.rolsuper or r.rolcreaterole or r.rolcreatedb or r.rolreplication or r.rolbypassrls)
      and m.roleid = p_capability and not m.admin_option and m.inherit_option <> api
      and (
        (not r.rolinherit and m.set_option = api)
        -- Historical teaching logins used PostgreSQL's default grant options.
        or (p_capability in ('ainigma_instance_worker', 'ainigma_ingress') and r.rolinherit and m.set_option)
      )
      and not exists (
        select from pg_auth_members other
        where other.member in (r.oid, m.roleid) and other.oid <> m.oid
      )
  ) then
    raise exception 'missing, disabled or unexpected service identity %', p_login;
  end if;
  return password;
end
$$;

-- The support RPC replaces existing scope, so call it only at creation.
create function pg_temp.instance_support(p_host uuid, p_new boolean, p_labels jsonb default '{}')
returns void language plpgsql as $$
begin
  if p_new then
    perform private.register_worker_task_support(p_host, 'instance', '{}', p_labels);
  elsif (
    select h.status = 'active' and s.task_backend = 'instance' and s.capabilities = '{}' and s.labels = p_labels
    from private.worker_hosts h join private.worker_task_support s using (worker_host_id)
    where h.worker_host_id = p_host
  ) is not true then
    raise exception 'disabled worker or unexpected task support for %', p_host;
  end if;
end
$$;

select :'mode' = 'range' as managed,
  not exists (select from private.worker_hosts where worker_host_id = :'worker_host_id') as new_worker,
  not exists (select from private.worker_hosts where worker_host_id = :'builder_host_id') as new_builder \gset

select pg_temp.dev_login(:'worker_login', 'ainigma_instance_worker', :'new_worker', $1)
  \bind :worker_password \g /credentials/sandbox-worker/password
select pg_temp.dev_login(:'ingress_login', 'ainigma_ingress', :'new_worker', $1)
  \bind :ingress_password \g /credentials/ingress/password

-- The host and endpoint RPCs enforce identical identities and scope on retry.
\if :managed
  select private.register_managed_worker_host(
    :'worker_host_id', :'worker_login', 'dev-sandbox-worker', :'catalog'
  );
\else
  select id as offering_id from public.offerings
  where route_key = :'offering' or id::text = lower(:'offering') \gset
  select private.register_worker_host(
    :'worker_host_id', :'worker_login', 'instance_worker', 'dev-sandbox-worker', :'offering_id'
  );
\endif
select pg_temp.instance_support(:'worker_host_id', :'new_worker');
select private.register_ingress_host(:'ingress_host_id', :'ingress_login', 'dev-ingress', :'ingress_uid');
select private.register_worker_ingress_endpoint(
  :'endpoint_id', :'worker_host_id', :'endpoint_generation', 'local_unix',
  :'socket_path', :'worker_uid', p_enabled => true
);
\if :new_worker
  select private.bind_ingress_worker_endpoint(:'ingress_host_id', :'endpoint_id');
\endif
select not exists (
  select from private.ingress_hosts h
  join private.ingress_allowed_worker_endpoints b using (ingress_host_id)
  join private.worker_ingress_endpoints e using (endpoint_id)
  where h.ingress_host_id = :'ingress_host_id' and h.status = 'active'
    and e.endpoint_id = :'endpoint_id' and e.enabled
) as missing_route \gset
\if :missing_route
  do $$begin raise exception 'missing or disabled development ingress route'; end$$;
\endif

\if :managed
  \getenv api_password AINIGMA_DEV_API_PASSWORD
  \getenv builder_password AINIGMA_DEV_BUILDER_PASSWORD
  \getenv builder_salt AINIGMA_DEV_BUILDER_SALT
  \set builder_login ainigma_artifact_builder_dev
  \set pepper_name ainigma-local-range-pepper
  select :'new_builder' and to_regrole(:'builder_login') is null as new_salt \gset
  select pg_temp.dev_login('ainigma_range_api_dev', 'ainigma_range_api', :'new_builder', $1)
    \bind :api_password \g /credentials/api/password
  -- The API binds credentials as parameters, including on upgraded logins.
  alter role ainigma_range_api_dev set log_parameter_max_length = 0;
  alter role ainigma_range_api_dev set log_parameter_max_length_on_error = 0;
  select pg_temp.dev_login(:'builder_login', 'ainigma_artifact_builder', :'new_builder', $1)
    \bind :builder_password \g /credentials/builder/password
  select pg_temp.dev_secret('ainigma-local-range-builder-salt', :'new_salt', $1)
    \bind :builder_salt \g /credentials/builder/salt
  select private.register_worker_host(:'builder_host_id', :'builder_login', 'artifact_builder', :'builder_login');
  select pg_temp.instance_support(
    :'builder_host_id', :'new_builder', jsonb_build_object('source_catalog', :'catalog')
  );
  \if :new_builder
    select private.register_task_verifier_pepper(coalesce(
      (select id from vault.secrets where name = :'pepper_name'),
      pg_temp.store_secret(:'pepper_name', encode(extensions.gen_random_bytes(32), 'hex'))
    ));
  \endif
  select p.pepper_key_id from private.task_verifier_peppers p
  join vault.secrets s on s.id = p.vault_secret_id
  where s.name = :'pepper_name' and p.status = 'active' \gset
\endif
commit;

\if :managed
  select :'pepper_key_id' \g /credentials/builder/pepper
\endif
