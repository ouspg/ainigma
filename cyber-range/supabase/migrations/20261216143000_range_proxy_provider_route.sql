-- Provider-route HTTP observations are classified separately from target and
-- external egress. Replace the declarative validation function so fresh and
-- upgraded databases accept the expanded destination class.
create or replace function private.range_valid_activity_event(p_value jsonb)
returns boolean language sql immutable set search_path = ''
begin atomic
  select coalesce(
    private.jsonb_matches_object_shape(p_value,
      '{"schema_version":"number","sequence":"number","captured_at":"string","session_id":"string","event_id":"string","kind":"string","phase":"string","attempt_id":"string"}',
      '{"parent_attempt_id":"string","tool_code":"string","method":"string","destination_class":"string","status":"number","outcome":"string","duration_ms":"number","request_bytes":"number","response_bytes":"number","provider":"string","model":"string"}')
    and p_value->'schema_version' = '1'::jsonb
    and private.jsonb_is_nonnegative_integer(p_value->'sequence')
    and p_value->'sequence' between '1'::jsonb and '9007199254740991'::jsonb
    and pg_input_is_valid(p_value->>'captured_at', 'timestamptz')
    and p_value->>'session_id' ~ '^[a-z0-9][a-z0-9_-]{1,63}$'
    and p_value->>'event_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
    and p_value->>'attempt_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
    and (not (p_value ? 'parent_attempt_id')
      or p_value->>'parent_attempt_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$')
    and p_value->>'phase' in ('start','end')
    and case p_value->>'kind'
      when 'tool' then
        p_value ? 'tool_code'
        and p_value->>'tool_code' in ('shell','file','browser','http','mcp','delegation','other')
        and not (p_value ?| array['method','destination_class','status','request_bytes','response_bytes','provider','model'])
        and case p_value->>'phase'
          when 'start' then not (p_value ?| array['outcome','duration_ms'])
          else p_value ? 'outcome' and p_value ? 'duration_ms'
            and p_value->>'outcome' in ('success','error','cancelled','denied','timeout','unknown')
            and private.range_trace_count(p_value->'duration_ms')
        end
      when 'http' then
        p_value ? 'method'
        and p_value->>'method' in ('GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS','OTHER')
        and p_value ? 'destination_class'
        and p_value->>'destination_class' in ('target','provider','external','unknown')
        and not (p_value ?| array['tool_code','provider','model'])
        and case p_value->>'phase'
          when 'start' then not (p_value ?| array['status','outcome','duration_ms','request_bytes','response_bytes'])
          else p_value ? 'outcome' and p_value ? 'duration_ms'
            and p_value->>'outcome' in ('success','http_error','transport_failure','timeout','cancelled','denied','unknown')
            and private.range_trace_count(p_value->'duration_ms')
            and (not (p_value ? 'status') or (
              private.jsonb_is_nonnegative_integer(p_value->'status')
              and p_value->'status' between '100'::jsonb and '599'::jsonb))
            and (not (p_value ? 'request_bytes') or private.range_trace_count(p_value->'request_bytes'))
            and (not (p_value ? 'response_bytes') or private.range_trace_count(p_value->'response_bytes'))
        end
      when 'inference' then
        p_value ? 'provider'
        and p_value->>'provider' ~ '^[a-z0-9][a-z0-9._/-]{0,127}$'
        and p_value ? 'model'
        and p_value->>'model' ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$'
        and not (p_value ?| array['tool_code','method','destination_class','status','request_bytes','response_bytes'])
        and case p_value->>'phase'
          when 'start' then not (p_value ?| array['outcome','duration_ms'])
          else p_value ? 'outcome' and p_value ? 'duration_ms'
            and p_value->>'outcome' in ('success','error','cancelled','denied','timeout','unknown')
            and private.range_trace_count(p_value->'duration_ms')
        end
      else false
    end, false);
end;
