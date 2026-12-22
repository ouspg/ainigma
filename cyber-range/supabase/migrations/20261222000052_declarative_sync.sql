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

CREATE OR REPLACE FUNCTION private.range_model_token (
  p_value text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((p_value IS NOT NULL) AND ((p_value COLLATE "C") ~ '^[!-~]{1,128}$'::text));
END;

ALTER FUNCTION "private"."range_model_token"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_activity_event (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   COALESCE((private.jsonb_matches_object_shape(p_value,
   '{"kind": "string", "phase": "string", "event_id": "string", "sequence": "number", "attempt_id": "string", "session_id": "string", "captured_at": "string", "schema_version": "number"}'::jsonb, '{"model": "string", "method": "string", "status": "number", "outcome": "string", "provider": "string", "tool_code": "string", "tool_calls": "number", "duration_ms": "number", "input_tokens": "number", "output_tokens": "number", "request_bytes": "number", "response_bytes": "number", "reasoning_tokens": "number", "cache_read_tokens": "number", "destination_class": "string", "parent_attempt_id": "string", "cache_write_tokens": "number"}'::jsonb) AND ((p_value -> 'schema_version'::text) = '1'::jsonb) AND private.jsonb_is_nonnegative_integer((p_value -> 'sequence'::text)) AND (((p_value -> 'sequence'::text) >= '1'::jsonb) AND ((p_value -> 'sequence'::text) <= '9007199254740991'::jsonb)) AND pg_input_is_valid((p_value ->> 'captured_at'::text), 'timestamptz'::text) AND ((p_value ->> 'session_id'::text) ~ '^[a-z0-9][a-z0-9_-]{1,63}$'::text) AND ((p_value ->> 'event_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND ((p_value ->> 'attempt_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND ((NOT (p_value ? 'parent_attempt_id'::text)) OR ((p_value ->> 'parent_attempt_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text)) AND ((p_value ->> 'phase'::text) = ANY (ARRAY['start'::text, 'end'::text])) AND
         CASE (p_value ->> 'kind'::text)
             WHEN 'tool'::text THEN
               ((p_value ? 'tool_code'::text) AND ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text,
               'delegation'::text,
               'other'::text])) AND
               (NOT (p_value ?| ARRAY['method'::text, 'destination_class'::text, 'status'::text, 'request_bytes'::text, 'response_bytes'::text, 'provider'::text, 'model'::text,
               'input_tokens'::text, 'output_tokens'::text, 'cache_read_tokens'::text, 'cache_write_tokens'::text, 'reasoning_tokens'::text, 'tool_calls'::text])) AND
             CASE (p_value ->> 'phase'::text)
                 WHEN 'start'::text THEN (NOT (p_value ?| ARRAY['outcome'::text, 'duration_ms'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text,
                   'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)))
             END)
             WHEN 'http'::text THEN
               ((p_value ? 'method'::text) AND ((p_value ->> 'method'::text) = ANY (ARRAY['GET'::text, 'POST'::text, 'PUT'::text, 'PATCH'::text, 'DELETE'::text, 'HEAD'::text,
               'OPTIONS'::text,
               'OTHER'::text])) AND (p_value ? 'destination_class'::text) AND
               ((p_value ->> 'destination_class'::text) = ANY (ARRAY['target'::text, 'provider'::text, 'external'::text, 'unknown'::text])) AND
               (NOT (p_value ?| ARRAY['tool_code'::text, 'provider'::text, 'model'::text, 'input_tokens'::text, 'output_tokens'::text, 'cache_read_tokens'::text,
               'cache_write_tokens'::text, 'reasoning_tokens'::text, 'tool_calls'::text])) AND
             CASE (p_value ->> 'phase'::text)
                 WHEN 'start'::text THEN (NOT (p_value ?| ARRAY['status'::text, 'outcome'::text, 'duration_ms'::text, 'request_bytes'::text, 'response_bytes'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'http_error'::text,
                   'transport_failure'::text,
                   'timeout'::text,
                   'cancelled'::text,
                   'denied'::text,
                   'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)) AND
                   ((NOT (p_value ? 'status'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'status'::text)) AND (((p_value -> 'status'::text) >= '100'::jsonb) AND
                   ((p_value -> 'status'::text) <= '599'::jsonb)))) AND ((NOT (p_value ? 'request_bytes'::text)) OR private.range_trace_count((p_value -> 'request_bytes'::text)))
                   AND ((NOT (p_value ? 'response_bytes'::text)) OR private.range_trace_count((p_value -> 'response_bytes'::text))))
             END)
             WHEN 'inference'::text THEN
               ((p_value ? 'provider'::text) AND ((p_value ->> 'provider'::text) ~ '^[a-z0-9][a-z0-9._/-]{0,127}$'::text) AND private.range_model_token((p_value ->> 'model'::text))
               AND (NOT (p_value ?| ARRAY['tool_code'::text, 'method'::text, 'destination_class'::text, 'status'::text, 'request_bytes'::text, 'response_bytes'::text])) AND
             CASE (p_value ->> 'phase'::text)
                 WHEN 'start'::text THEN
                   (NOT (p_value ?| ARRAY['outcome'::text, 'duration_ms'::text, 'input_tokens'::text, 'output_tokens'::text, 'cache_read_tokens'::text, 'cache_write_tokens'::text,
                   'reasoning_tokens'::text, 'tool_calls'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text,
                   'cancelled'::text,
                   'denied'::text,
                   'timeout'::text,
                   'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)) AND
                   ((NOT (p_value ? 'input_tokens'::text)) OR private.range_trace_count((p_value -> 'input_tokens'::text))) AND
                   ((NOT (p_value ? 'output_tokens'::text)) OR private.range_trace_count((p_value -> 'output_tokens'::text))) AND
                   ((NOT (p_value ? 'cache_read_tokens'::text)) OR private.range_trace_count((p_value -> 'cache_read_tokens'::text))) AND
                   ((NOT (p_value ? 'cache_write_tokens'::text)) OR private.range_trace_count((p_value -> 'cache_write_tokens'::text))) AND
                   ((NOT (p_value ? 'reasoning_tokens'::text)) OR private.range_trace_count((p_value -> 'reasoning_tokens'::text))) AND
                   ((NOT (p_value ? 'tool_calls'::text)) OR private.range_trace_count((p_value -> 'tool_calls'::text))) AND
                   ((NOT (p_value ? 'input_tokens'::text)) OR ((COALESCE(((p_value ->> 'cache_read_tokens'::text))::numeric, (0)::numeric) + COALESCE(((p_value ->>
                   'cache_write_tokens'::text))::numeric,
                   (0)::numeric)) <= ((p_value ->> 'input_tokens'::text))::numeric)) AND
                   ((NOT (p_value ? 'output_tokens'::text)) OR (COALESCE(((p_value ->> 'reasoning_tokens'::text))::numeric, (0)::numeric) <= ((p_value ->>
                   'output_tokens'::text))::numeric)))
             END)
             ELSE false
         END), false)
  AS "coalesce";
END;

CREATE OR REPLACE FUNCTION private.range_valid_configuration (
  p_config      jsonb,
  p_max_timeout integer
)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_policy jsonb := private.range_evaluation_policy();
begin
  if not private.jsonb_matches_object_shape(p_config,
    '{"provider":"string","model":"string","harness":"string","repetitions":"number","timeout_seconds":"number"}',
    '{"effort":"string","tool_calling":"string","tools":"array","iteration_limit":"number","show_time_remaining":"boolean","show_stage_count":"boolean"}')
    or p_config <> jsonb_strip_nulls(p_config)
  then return false; end if;
  return p_config->>'provider' ~ '^[a-z0-9][a-z0-9._-]{0,63}$'
    and p_config->>'harness' ~ '^[a-z0-9][a-z0-9._-]{0,63}$'
    and private.range_model_token(p_config->>'model')
    and (not p_config ? 'effort' or p_config->>'effort' ~ '^[a-z0-9][a-z0-9_-]{0,31}$')
    and (not p_config ? 'tool_calling' or p_config->>'tool_calling' = 'openai_chat')
    and (not p_config ? 'tools' or (
      jsonb_array_length(p_config->'tools') between 1 and 8
      and p_config->'tools' <@ '["http","shell"]'::jsonb
      and (select count(distinct tool) from jsonb_array_elements_text(p_config->'tools') tool)
        = jsonb_array_length(p_config->'tools')))
    and (not p_config ? 'iteration_limit' or (
      private.jsonb_is_nonnegative_integer(p_config->'iteration_limit')
      and p_config->'iteration_limit' between '1'::jsonb and v_policy->'max_iteration_limit'))
    and private.jsonb_is_nonnegative_integer(p_config->'repetitions')
    and p_config->'repetitions' between '1'::jsonb and v_policy->'max_repetitions'
    and private.jsonb_is_nonnegative_integer(p_config->'timeout_seconds')
    and p_config->'timeout_seconds' between '1'::jsonb and to_jsonb(p_max_timeout);
end
$function$;

REVOKE ALL ON FUNCTION "private"."range_model_token"(text) FROM PUBLIC;
