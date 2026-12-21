-- Historical login bindings remain the provenance for existing Vault rows.
-- Personal credentials written by the range API are keyed by operator.
create table private.range_provider_owners (
  database_login_role name primary key,
  user_id uuid not null
);

create table private.range_provider_secrets (
  database_login_role name references private.range_provider_owners,
  provider text collate "C" not null,
  vault_secret_id uuid primary key,
  user_id uuid,
  unique (database_login_role, provider),
  unique (user_id, provider),
  check (num_nonnulls(database_login_role, user_id) = 1)
);

create index range_provider_owners_user_idx on private.range_provider_owners (user_id);

create function private.range_require_provider_owner(p_owner uuid)
returns void language plpgsql stable set search_path = ''
as $function$
begin
  -- Refuse the default platform grants or later drift until the Vault owner
  -- reconciles access. The installer and the Vault owner administer Vault.
  if exists (
    select from pg_roles
    where (rolname in ('anon', 'authenticated', 'service_role')
      or (rolname like 'ainigma\_%' and rolname <> 'ainigma_function_owner')
      or (rolname = session_user and rolname not in ('postgres', 'supabase_admin')))
      and has_schema_privilege(oid, 'vault', 'USAGE')
  ) then
    raise insufficient_privilege using message = 'range_provider_vault_access_unsafe';
  end if;

  if not pg_has_role(session_user, 'ainigma_range_api', 'SET')
    or not exists (select from private.range_operators where user_id = p_owner and enabled)
  then
    raise insufficient_privilege using message = 'range_provider_owner_required';
  end if;
end
$function$;

create function private.range_provider_id(p_owner uuid, p_provider text)
returns uuid language plpgsql stable set search_path = ''
as $function$
declare
  v_ids uuid[];
begin
  if p_provider is null or p_provider collate "C" !~ '^(chatgpt|compatible-[a-z0-9][a-z0-9._-]{0,31})$' then
    raise invalid_parameter_value using message = 'invalid_range_provider';
  end if;
  perform private.range_require_provider_owner(p_owner);
  select array(select vault_secret_id from (
      select vault_secret_id from private.range_provider_secrets
      where user_id = p_owner and provider = p_provider
      union all
      select s.vault_secret_id from private.range_provider_secrets s
      join private.range_provider_owners b using (database_login_role)
      where b.user_id = p_owner and s.provider = p_provider
    ) candidates limit 2) into v_ids;
  if cardinality(v_ids) > 1 then
    raise insufficient_privilege using message = 'range_provider_owner_ambiguous';
  end if;
  return v_ids[1];
end
$function$;

create function private.range_provider_read(p_owner uuid, p_provider text)
returns text language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_id uuid := private.range_provider_id(p_owner, p_provider);
  v_value text;
begin
  if v_id is null then return null; end if;
  -- A dangling binding is an integrity failure, never an empty credential.
  select decrypted_secret into strict v_value from vault.decrypted_secrets where id = v_id;
  return v_value;
end
$function$;

-- @owner postgres: only the installer can invoke the Vault mutation functions.
-- The caller supplies neither a Vault ID nor a name. The API binds both
-- values as query parameters and never interpolates them into SQL.
create function private.range_provider_store(
  p_owner uuid, p_provider text, p_value text, p_expected text
)
returns boolean language plpgsql security definer set search_path = ''
as $function$
declare
  v_id uuid;
  v_current text;
begin
  if p_value is null or octet_length(p_value) not between 1 and 262144
    or octet_length(p_expected) > 262144
  then
    raise invalid_parameter_value using message = 'invalid_range_provider_value';
  end if;

  -- First writes have no row to lock. Serialize short transactions on the
  -- same operator/provider, including writes through a replacement API login.
  perform pg_advisory_xact_lock(hashtextextended('range-provider:' || p_owner || ':' || p_provider, 0));
  v_id := private.range_provider_id(p_owner, p_provider);
  if v_id is null then
    if p_expected is not null then return false; end if;
    -- Vault's create_secret inserts its argument before encrypting it. Only
    -- pass an inert placeholder there. update_secret encrypts before writing.
    v_id := vault.create_secret('uninitialized');
    insert into private.range_provider_secrets (user_id, provider, vault_secret_id)
    values (p_owner, p_provider, v_id);
  else
    select decrypted_secret into strict v_current from vault.decrypted_secrets where id = v_id;
    if v_current collate "C" is distinct from p_expected then return false; end if;
  end if;
  perform vault.update_secret(v_id, p_value);
  -- Vault returns void even if an administrator removed the row mid-write.
  if not exists (select from vault.decrypted_secrets where id = v_id) then
    raise no_data_found using message = 'range_provider_secret_missing';
  end if;
  return true;
end
$function$;

-- Compatible credentials must change together with the endpoint revision.
-- Only ChatGPT's token refresh can write a credential independently.
create function private.range_provider_write(
  p_owner uuid, p_provider text, p_value text, p_expected text
)
returns boolean language plpgsql security definer set search_path = ''
as $function$
begin
  if p_provider is distinct from 'chatgpt' then
    raise invalid_parameter_value using message = 'invalid_range_provider';
  end if;
  return private.range_provider_store(p_owner, p_provider, p_value, p_expected);
end
$function$;
