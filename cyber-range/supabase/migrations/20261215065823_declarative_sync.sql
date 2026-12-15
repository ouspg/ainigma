SET local check_function_bodies = off;

ALTER TABLE "private"."range_operators"
  ADD COLUMN "entitlement_version" bigint NOT NULL DEFAULT 1;

ALTER TABLE "private"."range_sessions"
  ADD COLUMN "entitlement_version" bigint NOT NULL DEFAULT 1;

CREATE OR REPLACE FUNCTION private.range_change_entitlement()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  new.entitlement_version := old.entitlement_version + 1;
  return new;
end
$function$;

ALTER FUNCTION "private"."range_change_entitlement"() OWNER TO "ainigma_function_owner";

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
  insert into private.range_sessions (verifier, user_id, session_id, factor_id, password_version, entitlement_version)
  select private.range_hash(p_credential), s.user_id, s.session_id, s.factor_id, s.password_version, o.entitlement_version
  from private.range_verified_sessions s
  join private.range_operators o using (user_id)
  where s.user_id = v_user_id and o.enabled
    and s.session_id = (p_body->>'session_id')::uuid and s.factor_id = (p_body->>'factor_id')::uuid;
  if not found then raise sqlstate 'PT403' using message = 'operator_required'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('login', v_user_id, v_user_id);
  return private.range_session(p_credential, '{}'::jsonb);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_operator (
  p_credential text
)
  RETURNS private.range_operators
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators;
begin
  update private.range_sessions s set last_seen = clock_timestamp()
  from private.range_verified_sessions live, private.range_operators o
  where s.verifier = private.range_hash(p_credential)
    and s.last_seen > clock_timestamp() - interval '30 minutes'
    and s.created_at > clock_timestamp() - interval '8 hours'
    and (live.session_id, live.user_id, live.factor_id, live.password_version) =
        (s.session_id, s.user_id, s.factor_id, s.password_version)
    and o.user_id = s.user_id and o.enabled and o.entitlement_version = s.entitlement_version
  returning o.* into v_operator;
  if not found then raise sqlstate 'PT401' using message = 'session_required'; end if;
  return v_operator;
end
$function$;

CREATE TRIGGER range_change_entitlement
  BEFORE UPDATE OF enabled, track_key ON private.range_operators
  FOR EACH ROW
  WHEN (((old.enabled IS DISTINCT FROM new.enabled) OR ((old.track_key)::text IS DISTINCT FROM (new.track_key)::text)))
  EXECUTE FUNCTION private.range_change_entitlement();

REVOKE ALL ON FUNCTION "private"."range_change_entitlement"() FROM PUBLIC;
