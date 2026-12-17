SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_valid_http_exchange (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE plpgsql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
declare
  v_side text;
  v_phase text;
  v_setup_ms bigint := 0;
  v_headers jsonb;
  v_body text;
  v_unavailable text;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"attempt_id":"string","url":"string","request_headers":"array","response_headers":"array","request_body_truncated":"boolean","response_body_truncated":"boolean"}',
    '{"request_body":"string","response_body":"string","request_headers_truncated":"boolean","response_headers_truncated":"boolean","request_body_unavailable":"string","response_body_unavailable":"string",
      "request_http_version":"string","response_http_version":"string","upstream_tls_version":"string",
      "upstream_connection_id":"number","upstream_connection_reused":"boolean",
      "dns_ms":"number","tcp_connect_ms":"number","tls_handshake_ms":"number","response_headers_ms":"number"}')
    or p_value <> jsonb_strip_nulls(p_value)
    or p_value->>'upstream_tls_version' not in ('TLS 1.2', 'TLS 1.3')
    or (p_value ? 'upstream_connection_id' and (
      not private.range_trace_count(p_value->'upstream_connection_id')
      or p_value->'upstream_connection_id' = '0'::jsonb))
    or (p_value ? 'response_headers_ms' and not private.range_trace_count(p_value->'response_headers_ms'))
    or p_value->>'attempt_id' !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
    or octet_length(p_value->>'url') > 4096
    or p_value->>'url' !~ '^https?://[^/@?#[:space:][:cntrl:]]+(/[^#[:space:][:cntrl:]]*)?$'
    or strpos(p_value->>'url', chr(92)) > 0
  then return false; end if;
  -- The header observation is elapsed time, including any connection setup.
  foreach v_phase in array array['dns_ms', 'tcp_connect_ms', 'tls_handshake_ms'] loop
    if p_value ? v_phase then
      if p_value->'upstream_connection_reused' = 'true'::jsonb
        or not private.range_trace_count(p_value->v_phase)
      then return false; end if;
      v_setup_ms := v_setup_ms + (p_value->>v_phase)::bigint;
    end if;
  end loop;
  if v_setup_ms > (p_value->>'response_headers_ms')::bigint then return false; end if;
  foreach v_side in array array['request', 'response'] loop
    v_body := p_value->>(v_side || '_body');
    v_unavailable := p_value->>(v_side || '_body_unavailable');
    v_headers := p_value->(v_side || '_headers');
    if p_value->>(v_side || '_http_version') not in ('HTTP/0.9', 'HTTP/1.0', 'HTTP/1.1', 'HTTP/2', 'HTTP/3')
      or octet_length(v_body) > 8192
      or (v_body is not null and v_unavailable is not null)
      or (v_body is null and p_value->(v_side || '_body_truncated') = 'true'::jsonb)
      or v_unavailable not in ('binary', 'encoded', 'incomplete', 'filtered')
      or jsonb_array_length(v_headers) > 32
      or exists (
        select 1 from jsonb_array_elements(v_headers) as h(item)
        where not private.jsonb_matches_object_shape(h.item, '{"name":"string","value":"string"}')
          or h.item->>'name' collate "C" !~ '^[a-z0-9!#$%&''*+.^_`|~-]{1,128}$'
          or h.item->>'name' = 'x-ainigma-ticket'
          or octet_length(h.item->>'value') > 512
          or h.item->>'value' ~ '[[:cntrl:]]'
          or (h.item->>'name' ~ '(auth|cookie|token|key|secret|session|signature|credential|ticket)'
            and h.item->>'value' <> '[redacted]')
      )
    then return false; end if;
  end loop;
  return true;
end
$function$;
