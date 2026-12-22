-- Evaluation plans retain the owner and profile. Never point either an active
-- or a retired profile at another URL.
create table private.range_compatible_endpoints (
  user_id uuid not null,
  profile text collate "C" not null,
  database_login_role name references private.range_provider_owners,
  base_url text collate "C" not null,
  revision uuid,
  name text,
  models jsonb,
  efforts jsonb,
  connection jsonb not null default '{}',
  header_names jsonb not null default '[]',
  model_defaults jsonb not null default '{}',
  primary key (user_id, profile),
  check (num_nonnulls(revision, name, models, efforts) in (0, 4))
);

create function private.range_compatible_check_binding(p_entry private.range_compatible_endpoints)
returns void language plpgsql stable set search_path = ''
as $function$
declare
  v_id uuid;
begin
  if p_entry.profile is null then return; end if;
  v_id := private.range_provider_id(p_entry.user_id, 'compatible-' || p_entry.profile);
  if v_id is null then
    raise no_data_found using message = 'range_provider_secret_missing';
  end if;
  if p_entry.database_login_role is not null and not exists (
    select from private.range_provider_secrets
    where vault_secret_id = v_id and database_login_role = p_entry.database_login_role
  ) then
    raise insufficient_privilege using message = 'range_provider_owner_ambiguous';
  end if;
end
$function$;

create function private.range_compatible_list(p_owner uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $function$
begin
  perform private.range_require_provider_owner(p_owner);
  perform private.range_compatible_check_binding(e)
  from private.range_compatible_endpoints e where user_id = p_owner and revision is not null;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'profile', profile, 'name', name, 'base_url', base_url, 'revision', revision,
      'models', models, 'efforts', efforts
    ) || jsonb_strip_nulls(jsonb_build_object(
      'connection', nullif(connection, '{}'::jsonb),
      'header_names', nullif(header_names, '[]'::jsonb),
      'model_defaults', nullif(model_defaults, '{}'::jsonb)
    )) order by profile), '[]'::jsonb)
    from private.range_compatible_endpoints
    where user_id = p_owner and revision is not null
  );
end
$function$;

create function private.range_compatible_tokens(p_values jsonb, p_limit integer, p_pattern text)
returns boolean language sql immutable set search_path = ''
begin atomic
  select case when jsonb_typeof(p_values) = 'array' then
    jsonb_array_length(p_values) <= p_limit
    and (select count(distinct value) from jsonb_array_elements(p_values)) = jsonb_array_length(p_values)
    and not exists (
      select from jsonb_array_elements(p_values)
      where jsonb_typeof(value) <> 'string' or (value#>>'{}') collate "C" !~ p_pattern
    )
  else false end;
end;

-- Discovery happens before this transaction. A null revision means create or
-- restore. A null secret means refresh with the existing credential, whereas
-- an intentionally keyless endpoint still gets an explicit Vault envelope.
create function private.range_compatible_save(
  p_owner uuid, p_body jsonb, p_secret text, p_expected_revision uuid
)
returns boolean language plpgsql security definer set search_path = ''
as $function$
declare
  v_profile text := p_body->>'profile';
  v_base text := p_body->>'base_url';
  v_efforts jsonb := coalesce(p_body->'efforts', '{}');
  v_connection jsonb := coalesce(p_body->'connection', '{}');
  v_header_names jsonb := coalesce(p_body->'header_names', '[]');
  v_model_defaults jsonb := coalesce(p_body->'model_defaults', '{}');

  v_header_pattern constant text := '^[a-z0-9][a-z0-9-]{0,63}$';
  v_entry private.range_compatible_endpoints;
  v_previous text;
  v_credential jsonb;
  v_headers jsonb;
  v_active integer;
  v_total integer;
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"profile":"string","base_url":"string","name":"string","models":"array"}',
      '{"efforts":"object","connection":"object","header_names":"array","model_defaults":"object"}')
    or octet_length(p_body::text) > 524288
    or jsonb_typeof(v_efforts) <> 'object'
    or jsonb_typeof(v_model_defaults) <> 'object'
    or not private.jsonb_matches_object_shape(v_connection, '{}', '{"org_id":"string","project_id":"string"}')
    or (v_connection->>'org_id') collate "C" !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
    or (v_connection->>'project_id') collate "C" !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
    or not private.range_compatible_tokens(v_header_names, 16, v_header_pattern)
    or octet_length(v_base) > 512
    or v_base collate "C" !~ '^https?://([a-z0-9._-]+|\[[a-f0-9:]+\])(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$'
    or (p_body->>'name') collate "C" !~ '^[A-Za-z0-9+._()-]([A-Za-z0-9 +._()-]{0,126}[A-Za-z0-9+._()-])?$'
  then raise invalid_parameter_value using message = 'invalid_range_endpoint'; end if;

  -- The endpoint byte budget bounds storage. Discovery count belongs to the
  -- connector; only individually configured settings have separate quotas.
  if (select count(distinct value) from jsonb_array_elements(p_body->'models')
      where jsonb_typeof(value) = 'string' and private.range_model_token(value#>>'{}'))
      <> jsonb_array_length(p_body->'models')
    or (select count(*) from jsonb_object_keys(v_efforts)) > 256
    or (select count(*) from jsonb_object_keys(v_model_defaults)) > 256
    or exists (
      select from jsonb_each(v_efforts) where not private.range_model_token(key)
        or not private.range_compatible_tokens(value, 16, '^[a-z0-9][a-z0-9_-]{0,31}$')
    )
    or exists (
      select from jsonb_each(v_model_defaults)
      where not private.range_model_token(key) or jsonb_typeof(value) <> 'object'
    )
  then raise invalid_parameter_value using message = 'invalid_range_endpoint'; end if;

  -- Never let a malformed secret appear in a cast error or in endpoint data.
  if p_secret is not null then
    if octet_length(p_secret) > 16384 or not pg_input_is_valid(p_secret, 'jsonb') then
      raise invalid_parameter_value using message = 'invalid_range_endpoint_credential';
    end if;
    v_credential := p_secret::jsonb;
    v_headers := coalesce(v_credential->'headers', '{}');
    if not private.jsonb_matches_object_shape(v_credential, '{"base_url":"string"}',
        '{"api_key":"string","headers":"object"}')
      or not v_credential ? 'api_key'
      or jsonb_typeof(v_headers) <> 'object'
      or (v_credential->>'base_url') collate "C" <> v_base
      or octet_length(v_credential->>'api_key') not between 1 and 4096
      or (v_credential->>'api_key') collate "C" ~ '[^!-~]'
    then raise invalid_parameter_value using message = 'invalid_range_endpoint_credential'; end if;

    if v_header_names is distinct from (
      select coalesce(jsonb_agg(key order by key collate "C"), '[]'::jsonb) from jsonb_object_keys(v_headers) key
    ) or exists (
      select from jsonb_each(v_headers)
      where jsonb_typeof(value) <> 'string' or octet_length(value#>>'{}') not between 1 and 2048
        or (value#>>'{}') collate "C" ~ '[^ -~]'
    ) then raise invalid_parameter_value using message = 'invalid_range_endpoint_credential'; end if;
  end if;

  -- Serialize the quota and initial profile binding for this operator.
  perform pg_advisory_xact_lock(hashtextextended('range-compatible:' || p_owner, 0));
  select * into v_entry from private.range_compatible_endpoints
  where user_id = p_owner and profile = v_profile;
  perform private.range_compatible_check_binding(v_entry);
  v_previous := private.range_provider_read(p_owner, 'compatible-' || v_profile);
  if v_entry.revision is distinct from p_expected_revision
    or v_entry.base_url <> v_base
    or (v_entry.revision is null and p_secret is null)
    or (p_secret is null and v_entry.header_names <> v_header_names)
  then return false; end if;

  if v_entry.revision is null then
    select count(revision), count(*) into v_active, v_total
    from private.range_compatible_endpoints where user_id = p_owner;
    if v_active >= 8 or (v_entry.profile is null and v_total >= 4096) then return false; end if;
  end if;

  if v_entry.profile is not null and v_previous is null then
    raise no_data_found using message = 'range_provider_secret_missing';
  end if;
  -- Older Vault entries predate endpoint metadata. Adopt one only at its
  -- original destination and reuse its Vault reference.
  if v_entry.profile is null and v_previous is not null then
    if not pg_input_is_valid(v_previous, 'jsonb') then return false; end if;
    if (v_previous::jsonb->>'base_url') collate "C" is distinct from v_base then return false; end if;
  end if;
  if p_secret is not null and not private.range_provider_store(
    p_owner, 'compatible-' || v_profile, p_secret, v_previous
  ) then return false; end if;

  insert into private.range_compatible_endpoints
    (user_id, profile, base_url, revision, name, models, efforts,
      connection, header_names, model_defaults)
  values (p_owner, v_profile, v_base, gen_random_uuid(), p_body->>'name', p_body->'models', v_efforts,
    v_connection, v_header_names, v_model_defaults)
  on conflict (user_id, profile) do update set
    revision = excluded.revision, name = excluded.name, models = excluded.models, efforts = excluded.efforts,
    connection = excluded.connection, header_names = excluded.header_names, model_defaults = excluded.model_defaults;
  return true;
end
$function$;

create function private.range_compatible_remove(p_owner uuid, p_profile text, p_expected_revision uuid)
returns boolean language plpgsql security definer set search_path = ''
as $function$
declare
  v_entry private.range_compatible_endpoints;
  v_previous text;
begin
  perform pg_advisory_xact_lock(hashtextextended('range-compatible:' || p_owner, 0));
  perform private.range_require_provider_owner(p_owner);
  select * into v_entry from private.range_compatible_endpoints
  where user_id = p_owner and profile = p_profile and revision = p_expected_revision;
  if not found then return false; end if;
  perform private.range_compatible_check_binding(v_entry);
  v_previous := private.range_provider_read(p_owner, 'compatible-' || p_profile);
  if v_previous is null then raise no_data_found using message = 'range_provider_secret_missing'; end if;

  -- Keep the Vault reference but erase the old credential. This marker cannot
  -- authorize even an unauthenticated provider if a reader races removal.
  if not private.range_provider_store(p_owner, 'compatible-' || p_profile, '{"removed":true}', v_previous)
  then return false; end if;
  update private.range_compatible_endpoints set revision = null, name = null, models = null, efforts = null,
    connection = default, header_names = default, model_defaults = default
  where user_id = p_owner and profile = p_profile;
  return true;
end
$function$;
