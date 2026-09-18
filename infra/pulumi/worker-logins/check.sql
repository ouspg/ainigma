-- Deployment guard only. Application grants belong to Supabase schemas.
-- The same guard runs before Role mutation and before final membership setup.
begin;
select set_config('ainigma.worker_login', :'worker', true) as ignored \gset
select set_config('ainigma.worker_capability', :'capability', true) as ignored \gset
select set_config('ainigma.worker_finalize', :'finalize', true) as ignored \gset
do $$
declare
  v_name text := current_setting('ainigma.worker_login');
  v_capability text := current_setting('ainigma.worker_capability');
  v_finalize boolean := current_setting('ainigma.worker_finalize')::boolean;
  v_cap pg_catalog.pg_roles%rowtype;
  v_role pg_catalog.pg_roles%rowtype;
begin
  if current_setting('server_version_num')::integer < 170000 then
    raise exception 'worker_requires_postgresql_seventeen';
  end if;
  select * into v_cap from pg_catalog.pg_roles where rolname = v_capability;
  if not found or v_cap.rolcanlogin or v_cap.rolinherit or v_cap.rolsuper
     or v_cap.rolcreatedb or v_cap.rolcreaterole or v_cap.rolreplication or v_cap.rolbypassrls
     or exists (select from pg_catalog.pg_auth_members where member = v_cap.oid)
     or exists (select from pg_catalog.pg_db_role_setting where setrole = v_cap.oid)
     or exists (select from pg_catalog.pg_shdepend where refclassid = 'pg_catalog.pg_authid'::regclass
                and refobjid = v_cap.oid and deptype = 'o') then
    raise exception 'worker_capability_not_eligible';
  end if;
  select * into v_role from pg_catalog.pg_roles where rolname = v_name;
  if not found then
    if v_finalize then raise exception 'worker_login_missing'; end if;
    return;
  end if;
  if not v_role.rolcanlogin or v_role.rolsuper or v_role.rolcreatedb or v_role.rolcreaterole
     or v_role.rolreplication or v_role.rolbypassrls
     or (v_role.rolvaliduntil is not null and v_role.rolvaliduntil <> 'infinity'::timestamptz)
     or exists (select from pg_catalog.pg_db_role_setting where setrole = v_role.oid)
     or exists (select from pg_catalog.pg_shdepend where refclassid = 'pg_catalog.pg_authid'::regclass and refobjid = v_role.oid)
     or exists (select from pg_catalog.pg_auth_members where member = v_role.oid and (roleid <> v_cap.oid or admin_option))
     or exists (
       select from pg_catalog.pg_auth_members m join pg_catalog.pg_roles r on r.oid = m.member
       where m.roleid = v_role.oid and not (r.rolsuper or
         (r.rolcreaterole and m.admin_option and not m.inherit_option and not m.set_option))
     ) then
    raise exception 'worker_login_has_unexpected_authority_or_configuration';
  end if;
  if v_finalize then
    -- The native provider does not expose per-membership INHERIT/SET options.
    execute format('grant %I to %I with inherit true', v_capability, v_name);
    execute format('grant %I to %I with set false', v_capability, v_name);
    execute format('grant %I to %I with admin false', v_capability, v_name);
    if (select count(*) from pg_catalog.pg_auth_members where member = v_role.oid) <> 1
       or not exists (select from pg_catalog.pg_auth_members where member = v_role.oid
                      and roleid = v_cap.oid and inherit_option and not set_option and not admin_option) then
      raise exception 'worker_membership_postcondition_failed';
    end if;
  end if;
end
$$;
commit;
