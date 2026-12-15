SET local check_function_bodies = off;

DROP VIEW "private"."range_verified_sessions";

ALTER TABLE "private"."range_sessions"
  DROP CONSTRAINT "range_sessions_user_id_fkey";

DROP FUNCTION "private"."range_operator"(text);

DROP TABLE "private"."range_sessions";

ALTER TABLE "private"."range_operators"
  ADD COLUMN "entitlement_changed_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE OR REPLACE FUNCTION private.range_change_entitlement()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  new.entitlement_version := old.entitlement_version + 1;
  new.entitlement_changed_at := clock_timestamp();
  return new;
end
$function$;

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
  v_session jsonb;
  v_user_id uuid;
begin
  v_session := private.range_session(p_credential, p_body);
  v_user_id := (v_session->>'user_id')::uuid;
  insert into private.range_audit (action, actor_id, resource_id) values ('login', v_user_id, v_user_id);
  return v_session;
exception when sqlstate 'PT401' then
  raise sqlstate 'PT403' using message = 'operator_required';
end
$function$;

CREATE OR REPLACE FUNCTION private.range_logout (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_user_id uuid;
begin
  if p_body is distinct from '{}'::jsonb or not pg_input_is_valid(p_credential, 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_logout';
  end if;
  select user_id into v_user_id from private.range_operators where user_id = p_credential::uuid;
  if not found then raise sqlstate 'PT403' using message = 'operator_required'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('logout', v_user_id, v_user_id);
  return jsonb_build_object('logged_out', true);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_run (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_run_id uuid := (p_body->>'run_id')::uuid;
  v_release uuid;
  v_key private.range_keys;
  v_result jsonb;
begin
  if left(p_credential, 3) = 'ra_' then
    v_key := private.range_key(p_credential);
  else
    v_release := private.range_run_release(private.range_operator(p_credential), p_body);
  end if;
  -- Read status and metrics in the same snapshot, including during closure.
  select private.range_report(u) into v_result from private.range_runs u
  where u.run_id = v_run_id and (u.release_id = v_release or
    (u.agent_id = v_key.agent_id and private.range_key_can_access_run(u.run_id, v_key.key_id)));
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return v_result;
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
  v_session private.range_verified_sessions := private.range_live_session(p_credential);
begin
  if p_body is distinct from '{}'::jsonb then raise sqlstate 'PT400' using message = 'invalid_session'; end if;
  return jsonb_build_object('user_id', (v_session.actor).user_id, 'expires_at', v_session.expires_at);
end
$function$;

CREATE VIEW "private"."range_verified_sessions" AS  SELECT s.id AS session_id,
    o.*::private.range_operators AS actor,
    LEAST(s.not_after, (s.created_at + '08:00:00'::interval), (COALESCE((s.refreshed_at AT TIME ZONE 'UTC'::text), s.created_at) + '00:30:00'::interval)) AS expires_at
   FROM (((auth.sessions s
     JOIN private.range_operators o ON ((o.user_id = s.user_id)))
     JOIN auth.users u ON ((u.id = s.user_id)))
     JOIN auth.mfa_factors f ON (((f.user_id = s.user_id) AND (f.id = s.factor_id))))
  WHERE ((s.aal = 'aal2'::auth.aal_level) AND (f.factor_type = 'totp'::auth.factor_type) AND (f.status = 'verified'::auth.factor_status) AND o.enabled AND (s.created_at > o.entitlement_changed_at) AND (u.deleted_at IS NULL) AND (u.email_confirmed_at IS NOT NULL) AND ((u.banned_until IS NULL) OR (u.banned_until <= clock_timestamp())));

CREATE OR REPLACE FUNCTION private.range_live_session (
  p_credential text
)
  RETURNS private.range_verified_sessions
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_session private.range_verified_sessions;
begin
  if not pg_input_is_valid(p_credential, 'uuid') then
    raise sqlstate 'PT401' using message = 'session_required';
  end if;
  select s.* into v_session from private.range_verified_sessions s
  where s.session_id = p_credential::uuid and s.session_id::text = p_credential
    and s.expires_at > clock_timestamp();
  if not found then raise sqlstate 'PT401' using message = 'session_required'; end if;
  return v_session;
end
$function$;

ALTER FUNCTION "private"."range_live_session"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_operator (
  p_credential text
)
  RETURNS private.range_operators
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (private.range_live_session(p_credential)).actor
  AS actor;
END;

ALTER FUNCTION "private"."range_operator"(text) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_live_session"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_operator"(text) FROM PUBLIC;

GRANT SELECT ON TABLE "private"."range_verified_sessions" TO "ainigma_function_owner";
