SET local check_function_bodies = off;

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
  -- Legacy Vault entries predate the metadata table. Reserve the profile
  -- across logins without reading any other login's credential. Only the
  -- original login may adopt it, and only at its original destination.
  if v_entry.profile is null then
    if exists (
      select from private.range_provider_owners b
      join private.range_provider_secrets s using (database_login_role)
      where b.user_id = p_owner and b.database_login_role <> session_user
        and s.provider = 'compatible-' || v_profile
    ) then return false; end if;
    if v_previous is not null then
      if not pg_input_is_valid(v_previous, 'jsonb') then return false; end if;
      if (v_previous::jsonb->>'base_url') collate "C" is distinct from v_base then return false; end if;
    end if;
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
