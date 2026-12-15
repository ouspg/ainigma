SET local check_function_bodies = off;

CREATE TABLE "private"."range_provider_owners" (
  "database_login_role" name NOT NULL,
  "user_id"             uuid NOT NULL,
  CONSTRAINT "range_provider_owners_pkey" PRIMARY KEY (database_login_role)
);

ALTER TABLE "private"."range_provider_owners"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_provider_owners"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_provider_secrets" (
  "database_login_role" name NOT NULL,
  "provider"            text COLLATE pg_catalog."C" NOT NULL,
  "vault_secret_id"     uuid NOT NULL,
  CONSTRAINT "range_provider_secrets_pkey" PRIMARY KEY (database_login_role, PROVIDER),
  CONSTRAINT "range_provider_secrets_vault_secret_id_key" UNIQUE (vault_secret_id)
);

ALTER TABLE "private"."range_provider_secrets"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_provider_secrets"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.range_provider_id (
  p_owner    uuid,
  p_provider text
)
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_owner uuid;
  v_id uuid;
begin
  if p_provider is null or p_provider collate "C" !~ '^(chatgpt|compatible-[a-z0-9][a-z0-9._-]{0,31})$' then
    raise invalid_parameter_value using message = 'invalid_range_provider';
  end if;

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

  select b.user_id, s.vault_secret_id into v_owner, v_id
  from private.range_operators o
  left join private.range_provider_owners b on b.database_login_role = session_user
  left join private.range_provider_secrets s on s.database_login_role = b.database_login_role
    and b.user_id = o.user_id and s.provider = p_provider
  where o.user_id = p_owner and o.enabled;
  if not found or (v_owner is not null and v_owner <> p_owner)
    or not pg_has_role(session_user, 'ainigma_range_api', 'SET')
  then
    raise insufficient_privilege using message = 'range_provider_owner_required';
  end if;
  return v_id;
end
$function$;

ALTER FUNCTION "private"."range_provider_id"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_provider_read (
  p_owner    uuid,
  p_provider text
)
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

ALTER FUNCTION "private"."range_provider_read"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_provider_write (
  p_owner    uuid,
  p_provider text,
  p_value    text,
  p_expected text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_id uuid;
  v_current text;
begin
  if p_value is null or octet_length(p_value) not between 1 and 262144
    or octet_length(p_expected) > 262144
  then
    raise invalid_parameter_value using message = 'invalid_range_provider_value';
  end if;

  -- First writes have no row to lock. Serialize the login's short database
  -- transactions, including competing first writes to different providers.
  perform pg_advisory_xact_lock(hashtextextended('range-provider:' || session_user, 0));
  v_id := private.range_provider_id(p_owner, p_provider);
  if v_id is null then
    if p_expected is not null then return false; end if;
    insert into private.range_provider_owners (database_login_role, user_id)
    values (session_user, p_owner) on conflict do nothing;
    -- Vault's create_secret inserts its argument before encrypting it. Only
    -- pass an inert placeholder there. update_secret encrypts before writing.
    v_id := vault.create_secret('uninitialized');
    insert into private.range_provider_secrets (database_login_role, provider, vault_secret_id)
    values (session_user, p_provider, v_id);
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

ALTER TABLE "private"."range_provider_secrets"
  ADD CONSTRAINT "range_provider_secrets_database_login_role_fkey" FOREIGN KEY (database_login_role) REFERENCES private.range_provider_owners(database_login_role);

CREATE POLICY "range_provider_owners_function_access" ON "private"."range_provider_owners"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_provider_secrets_function_access" ON "private"."range_provider_secrets"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_provider_id"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_provider_read"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_provider_read"(uuid, text) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_provider_write"(uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_provider_write"(uuid, text, text, text) TO "ainigma_range_api";

GRANT SELECT ON TABLE "private"."range_provider_owners" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."range_provider_secrets" TO "ainigma_function_owner";
