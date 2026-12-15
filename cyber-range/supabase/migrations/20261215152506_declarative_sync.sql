SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.lock_ingress_participants (
  p_reports jsonb
)
  RETURNS uuid[]
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_participant record;
  v_sessions uuid[] := array[]::uuid[];
begin
  for v_participant in
    select session.offering_id, session.profile_id,
      array_agg(distinct session.session_id order by session.session_id) as ids
    from pg_catalog.jsonb_to_recordset(p_reports) as report(session_id uuid)
    join private.ingress_sessions as session on session.session_id = report.session_id
    group by session.offering_id, session.profile_id
    order by session.offering_id, session.profile_id
  loop
    perform private.lock_participant(v_participant.offering_id, v_participant.profile_id);
    v_sessions := v_sessions || v_participant.ids;
  end loop;
  return v_sessions;
end
$function$;
