SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_login (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_user_id uuid := (p_body->>'user_id')::uuid;
begin
  if p_credential !~ '^rs_[0-9a-f]{64}$' then
    raise sqlstate 'PT400' using message = 'invalid_session';
  end if;
  delete from private.range_sessions where verifier = private.range_hash(p_body->>'previous_token');
  insert into private.range_sessions (verifier, user_id, session_id, factor_id, password_version)
  select private.range_hash(p_credential), s.user_id, s.session_id, s.factor_id, s.password_version
  from private.range_verified_sessions s
  join private.range_operators o using (user_id)
  where s.user_id = v_user_id and o.enabled
    and s.session_id = (p_body->>'session_id')::uuid and s.factor_id = (p_body->>'factor_id')::uuid;
  if not found then raise sqlstate 'PT403' using message = 'operator_required'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('login', v_user_id, v_user_id);
  return private.range_session(p_credential, '{}'::jsonb);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_session (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_expires timestamptz;
begin
  if p_body <> '{}'::jsonb then raise sqlstate 'PT400' using message = 'invalid_session'; end if;
  select least(created_at + interval '8 hours', last_seen + interval '30 minutes')
  into strict v_expires from private.range_sessions where verifier = private.range_hash(p_credential);
  return jsonb_build_object('user_id', v_operator.user_id, 'expires_at', v_expires);
end
$function$;

ALTER FUNCTION "private"."range_session"(text, jsonb) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_session"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_session"(text, jsonb) TO "ainigma_range_api";
