SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_price_terms (
  p_owner  uuid,
  p_card   jsonb,
  p_config jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  STRICT
  SET search_path TO ''
  AS $function$
declare
  v_provider text := p_config->>'provider';
  v_source jsonb;
begin
  if v_provider like 'compatible-_%' then
    -- Older bundled cards only supported OpenRouter.
    select coalesce(p_card->'providers', '{"https://openrouter.ai/api/v1":"openrouter"}'::jsonb)
      ->>rtrim(base_url,'/') into v_provider
    from private.range_compatible_endpoints
    where user_id = p_owner and 'compatible-' || profile = v_provider and revision is not null;
    if v_provider is null then return null; end if;
  elsif v_provider is distinct from 'chatgpt' then return null; end if;
  select case when count(*) = 1 then jsonb_agg(s.value || jsonb_build_object('models',jsonb_build_array(m.value)))->0 end
    into v_source from jsonb_array_elements(p_card->'sources') s
    cross join lateral jsonb_array_elements(s.value->'models') m
    where s.value->>'provider' = v_provider and m.value->>'model' = p_config->>'model';
  if v_source is null then return null; end if;
  return jsonb_build_object('card', jsonb_build_object('revision',p_card->'revision',
      'sources',jsonb_build_array(v_source)),
    'provider', v_provider, 'model', p_config->'model', 'tariff', v_source->'tariff');
end
$function$;
