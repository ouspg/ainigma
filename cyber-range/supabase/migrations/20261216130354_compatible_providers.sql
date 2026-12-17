SET local check_function_bodies = off;

REVOKE ALL ON FUNCTION "private"."range_provider_write"(uuid, text, text, text) FROM "postgres";

CREATE TABLE "private"."range_compatible_endpoints" (
  "user_id"             uuid  NOT NULL,
  "profile"             text  COLLATE pg_catalog."C" NOT NULL,
  "database_login_role" name  NOT NULL,
  "base_url"            text  COLLATE pg_catalog."C" NOT NULL,
  "revision"            uuid,
  "name"                text,
  "models"              jsonb,
  "efforts"             jsonb,
  CONSTRAINT "range_compatible_endpoints_check" CHECK ((num_nonnulls(revision, name, models, efforts) = ANY (ARRAY[0, 4]))),
  CONSTRAINT "range_compatible_endpoints_pkey" PRIMARY KEY (user_id, profile)
);

ALTER TABLE "private"."range_compatible_endpoints"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_compatible_endpoints"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.range_compatible_list (
  p_owner uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.range_require_provider_owner(p_owner);
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'profile', profile, 'name', name, 'base_url', base_url, 'revision', revision,
      'models', models, 'efforts', efforts
    ) order by profile), '[]'::jsonb)
    from private.range_compatible_endpoints
    where user_id = p_owner and database_login_role = session_user and revision is not null
  );
end
$function$;

ALTER FUNCTION "private"."range_compatible_list"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_compatible_remove (
  p_owner             uuid,
  p_profile           text,
  p_expected_revision uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_previous text;
begin
  perform pg_advisory_xact_lock(hashtextextended('range-compatible:' || p_owner, 0));
  v_previous := private.range_provider_read(p_owner, 'compatible-' || p_profile);
  if not exists (
    select from private.range_compatible_endpoints where user_id = p_owner
      and database_login_role = session_user and profile = p_profile and revision = p_expected_revision
  ) then return false; end if;
  if v_previous is null then raise no_data_found using message = 'range_provider_secret_missing'; end if;

  -- Keep the Vault reference but erase the old credential. This marker cannot
  -- authorize even an unauthenticated provider if a reader races removal.
  if not private.range_provider_store(p_owner, 'compatible-' || p_profile, '{"removed":true}', v_previous)
  then return false; end if;
  update private.range_compatible_endpoints set revision = null, name = null, models = null, efforts = null
  where user_id = p_owner and profile = p_profile;
  return true;
end
$function$;

ALTER FUNCTION "private"."range_compatible_remove"(uuid, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_compatible_save (
  p_owner             uuid,
  p_body              jsonb,
  p_secret            text,
  p_expected_revision uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile text := p_body->>'profile';
  v_base text := p_body->>'base_url';
  v_efforts jsonb := coalesce(p_body->'efforts', '{}');
  v_model_pattern constant text := '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$';
  v_entry private.range_compatible_endpoints;
  v_previous text;
  v_credential jsonb;
  v_active integer;
  v_total integer;
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"profile":"string","base_url":"string","name":"string","models":"array"}', '{"efforts":"object"}')
    or octet_length(p_body::text) > 262144
    or jsonb_typeof(v_efforts) <> 'object'
    or octet_length(v_base) > 512
    or v_base collate "C" !~ '^https?://([a-z0-9._-]+|\[[a-f0-9:]+\])(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$'
    or (p_body->>'name') collate "C" !~ '^[A-Za-z0-9+._()-]([A-Za-z0-9 +._()-]{0,126}[A-Za-z0-9+._()-])?$'
  then raise invalid_parameter_value using message = 'invalid_range_endpoint'; end if;

  if not private.range_compatible_tokens(p_body->'models', 256, v_model_pattern)
    or (select count(*) from jsonb_object_keys(v_efforts)) > 256
    or exists (
      select from jsonb_each(v_efforts) where key collate "C" !~ v_model_pattern
        or not private.range_compatible_tokens(value, 16, '^[a-z0-9][a-z0-9_-]{0,31}$')
    )
  then raise invalid_parameter_value using message = 'invalid_range_endpoint'; end if;

  -- Never let a malformed secret appear in a cast error or in endpoint data.
  if p_secret is not null then
    if octet_length(p_secret) > 16384 or not pg_input_is_valid(p_secret, 'jsonb') then
      raise invalid_parameter_value using message = 'invalid_range_endpoint_credential';
    end if;
    v_credential := p_secret::jsonb;
    if not private.jsonb_matches_object_shape(v_credential, '{"base_url":"string"}', '{"api_key":"string"}')
      or not v_credential ? 'api_key'
      or (v_credential->>'base_url') collate "C" <> v_base
      or octet_length(v_credential->>'api_key') not between 1 and 4096
      or (v_credential->>'api_key') collate "C" ~ '[^!-~]'
    then raise invalid_parameter_value using message = 'invalid_range_endpoint_credential'; end if;
  end if;

  -- Serialize the quota and initial profile binding across all of this owner's
  -- logins. The Vault writer also serializes first use of a database login.
  perform pg_advisory_xact_lock(hashtextextended('range-compatible:' || p_owner, 0));
  v_previous := private.range_provider_read(p_owner, 'compatible-' || v_profile);
  select * into v_entry from private.range_compatible_endpoints
  where user_id = p_owner and profile = v_profile;
  if v_entry.revision is distinct from p_expected_revision
    or v_entry.database_login_role <> session_user or v_entry.base_url <> v_base
    or (v_entry.revision is null and p_secret is null)
  then return false; end if;

  if v_entry.revision is null then
    select count(revision), count(*) into v_active, v_total
    from private.range_compatible_endpoints where user_id = p_owner;
    if v_active >= 8 or (v_entry.profile is null and v_total >= 4096) then return false; end if;
  end if;

  if v_entry.profile is not null and v_previous is null then
    raise no_data_found using message = 'range_provider_secret_missing';
  end if;
  -- Legacy Vault entries predate the metadata table. Only an explicit save
  -- for their original destination can take ownership of such a profile.
  if v_entry.profile is null and v_previous is not null then
    if not pg_input_is_valid(v_previous, 'jsonb') then return false; end if;
    if (v_previous::jsonb->>'base_url') collate "C" is distinct from v_base then return false; end if;
  end if;
  if p_secret is not null and not private.range_provider_store(
    p_owner, 'compatible-' || v_profile, p_secret, v_previous
  ) then return false; end if;

  insert into private.range_compatible_endpoints
    (user_id, profile, database_login_role, base_url, revision, name, models, efforts)
  values (p_owner, v_profile, session_user, v_base, gen_random_uuid(), p_body->>'name', p_body->'models', v_efforts)
  on conflict (user_id, profile) do update set
    revision = excluded.revision, name = excluded.name, models = excluded.models, efforts = excluded.efforts;
  return true;
end
$function$;

ALTER FUNCTION "private"."range_compatible_save"(uuid, jsonb, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_compatible_tokens (
  p_values  jsonb,
  p_limit   integer,
  p_pattern text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (jsonb_typeof(p_values) = 'array'::text) THEN ((jsonb_array_length(p_values) <= p_limit) AND (( SELECT count(DISTINCT jsonb_array_elements.value) AS count
                FROM jsonb_array_elements(range_compatible_tokens.p_values) jsonb_array_elements(VALUE)) = jsonb_array_length(p_values)) AND (NOT (EXISTS ( SELECT
                FROM jsonb_array_elements(range_compatible_tokens.p_values) jsonb_array_elements(VALUE)
               WHERE
                 ((jsonb_typeof(jsonb_array_elements.value) <> 'string'::text) OR (((jsonb_array_elements.value #>> '{}'::text[]) COLLATE "C") !~
                 range_compatible_tokens.p_pattern))))))
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_compatible_tokens"(jsonb, integer, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_provider_id (
  p_owner    uuid,
  p_provider text
)
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
begin
  if p_provider is null or p_provider collate "C" !~ '^(chatgpt|compatible-[a-z0-9][a-z0-9._-]{0,31})$' then
    raise invalid_parameter_value using message = 'invalid_range_provider';
  end if;
  perform private.range_require_provider_owner(p_owner);
  return (select vault_secret_id from private.range_provider_secrets
    where database_login_role = session_user and provider = p_provider);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_provider_store (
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
begin
  if p_provider is distinct from 'chatgpt' then
    raise invalid_parameter_value using message = 'invalid_range_provider';
  end if;
  return private.range_provider_store(p_owner, p_provider, p_value, p_expected);
end
$function$;

ALTER FUNCTION "private"."range_provider_write"(uuid, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_require_provider_owner (
  p_owner uuid
)
  RETURNS void
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_owner uuid;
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

  select b.user_id into v_owner
  from private.range_operators o
  left join private.range_provider_owners b on b.database_login_role = session_user
  where o.user_id = p_owner and o.enabled;
  if not found or (v_owner is not null and v_owner <> p_owner)
    or not pg_has_role(session_user, 'ainigma_range_api', 'SET')
  then
    raise insufficient_privilege using message = 'range_provider_owner_required';
  end if;
end
$function$;

ALTER FUNCTION "private"."range_require_provider_owner"(uuid) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."range_compatible_endpoints"
  ADD CONSTRAINT "range_compatible_endpoints_database_login_role_fkey" FOREIGN KEY (database_login_role) REFERENCES private.range_provider_owners(database_login_role);

CREATE POLICY "range_compatible_endpoints_function_access" ON "private"."range_compatible_endpoints"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_compatible_list"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_compatible_list"(uuid) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_compatible_remove"(uuid, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_compatible_remove"(uuid, text, uuid) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_compatible_save"(uuid, jsonb, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_compatible_save"(uuid, jsonb, text, uuid) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_compatible_tokens"(jsonb, integer, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_provider_store"(uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_provider_store"(uuid, text, text, text) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_provider_write"(uuid, text, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "private"."range_provider_write"(uuid, text, text, text) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_require_provider_owner"(uuid) FROM PUBLIC;

GRANT UPDATE ("efforts") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("models") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("name") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("revision") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";
