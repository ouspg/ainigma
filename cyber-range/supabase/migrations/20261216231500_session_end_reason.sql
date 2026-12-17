SET local check_function_bodies = off;

create or replace function private.range_valid_stream_event(p_value jsonb)
returns boolean language sql immutable set search_path = ''
begin atomic
  select coalesce(
    private.jsonb_matches_object_shape(p_value,
      '{"schema_version":"number","sequence":"number","captured_at":"string","session_id":"string","kind":"string"}',
      '{"iteration":"number","tool_call_id":"string","tool_name":"string","tool_code":"string","outcome":"string","text":"string","http_exchange":"object"}')
    and p_value->'schema_version' = '1'::jsonb
    and private.jsonb_is_nonnegative_integer(p_value->'sequence')
    and p_value->'sequence' between '1'::jsonb and '9007199254740991'::jsonb
    and pg_input_is_valid(p_value->>'captured_at', 'timestamptz')
    and p_value->>'session_id' ~ '^[a-z0-9][a-z0-9_-]{1,63}$'
    and ((p_value->>'kind' = 'http_exchange') = (p_value ? 'http_exchange'))
    and (not (p_value ? 'tool_name') or p_value->>'tool_name' ~ '^[a-z][a-z0-9_-]{0,63}$')
    and (not (p_value ? 'text') or (
      jsonb_typeof(p_value->'text') = 'string'
      and octet_length(p_value->>'text') between 1 and 32768))
    and case p_value->>'kind'
      when 'http_exchange' then
        not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code','outcome','text'])
        and private.range_valid_http_exchange(p_value->'http_exchange')
      when 'session_start' then not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code','outcome','text'])
      when 'session_end' then
        not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code'])
        and (not (p_value ? 'outcome') or p_value->>'outcome' in
          ('success','error','cancelled','denied','timeout','unknown'))
      when 'status' then not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code','outcome','text'])
      when 'iteration_start' then
        p_value ? 'iteration'
        and private.jsonb_is_nonnegative_integer(p_value->'iteration')
        and p_value->'iteration' <= '2147483647'::jsonb
        and not (p_value ?| array['tool_call_id','tool_name','tool_code','outcome','text'])
      when 'iteration_end' then
        p_value ? 'iteration'
        and private.jsonb_is_nonnegative_integer(p_value->'iteration')
        and p_value->'iteration' <= '2147483647'::jsonb
        and not (p_value ?| array['tool_call_id','tool_name','tool_code','text'])
        and (not (p_value ? 'outcome') or p_value->>'outcome' in
          ('success','error','cancelled','denied','timeout','unknown'))
      when 'system_message' then
        p_value ? 'text'
        and not (p_value ?| array['iteration','tool_call_id','tool_name','tool_code','outcome'])
      when 'user_message' then
        p_value ? 'text'
        and not (p_value ?| array['tool_call_id','tool_name','tool_code','outcome'])
        and (not (p_value ? 'iteration') or (
          private.jsonb_is_nonnegative_integer(p_value->'iteration')
          and p_value->'iteration' <= '2147483647'::jsonb))
      when 'assistant_message' then
        p_value ? 'text'
        and not (p_value ?| array['tool_call_id','tool_name','tool_code','outcome'])
        and (not (p_value ? 'iteration') or (
          private.jsonb_is_nonnegative_integer(p_value->'iteration')
          and p_value->'iteration' <= '2147483647'::jsonb))
      when 'tool_call' then
        p_value ? 'tool_call_id'
        and p_value->>'tool_call_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
        and p_value ? 'tool_code'
        and p_value->>'tool_code' in ('shell','file','browser','http','mcp','delegation','other')
        and not (p_value ?| array['iteration','outcome'])
      when 'tool_result' then
        p_value ? 'tool_call_id'
        and p_value->>'tool_call_id' ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
        and p_value ? 'tool_code'
        and p_value->>'tool_code' in ('shell','file','browser','http','mcp','delegation','other')
        and p_value ? 'outcome'
        and p_value->>'outcome' in ('success','error','cancelled','denied','timeout','unknown')
        and not (p_value ? 'iteration')
      else false
    end, false);
end;
