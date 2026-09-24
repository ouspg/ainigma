SET local check_function_bodies = off;

DROP FUNCTION "public"."get_my_challenge_connection_status"();

CREATE OR REPLACE FUNCTION public.get_my_challenge_connection_status()
  RETURNS TABLE (
    assignment_id            uuid,
    assignment_key           text,
    instance_state           private.assignment_instance_state,
    connection_host          text,
    connection_port          integer,
    challenge_enabled        boolean,
    max_concurrent_sessions  integer,
    remaining_admissions     integer,
    retry_at                 timestamp with time zone,
    session_duration_seconds integer,
    idle_timeout_seconds     integer,
    max_input_bytes          bigint,
    max_output_bytes         bigint,
    last_outcome             text,
    last_outcome_at          timestamp with time zone,
    bucket_capacity          integer,
    refill_tokens            integer,
    refill_period_seconds    integer,
    rolling_hour_limit       integer
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select
    assignment.id,
    assignment.assignment_key::text,
    instance.state,
    instance.connection_host,
    instance.connection_port,
    policy.enabled,
    policy.max_concurrent_sessions::integer,
    greatest(0, least(
      policy.rolling_hour_limit::integer - coalesce(recent.admissions, 0)::integer,
      floor(least(
        policy.bucket_capacity::numeric,
        coalesce(accounting.bucket_tokens, policy.bucket_capacity::numeric)
          + greatest(0::numeric, extract(epoch from clock_timestamp() - coalesce(
              accounting.bucket_updated_at, clock_timestamp()
            )))
            * policy.refill_tokens::numeric / policy.refill_period_seconds::numeric
      ))::integer
    )),
    case
      when accounting.restriction_until > clock_timestamp() then accounting.restriction_until
      when coalesce(recent.admissions, 0) >= policy.rolling_hour_limit then recent.retry_at
      else null
    end,
    policy.session_duration_seconds::integer,
    policy.idle_timeout_seconds::integer,
    policy.max_input_bytes,
    policy.max_output_bytes,
    latest.outcome,
    latest.updated_at,
    policy.bucket_capacity::integer,
    policy.refill_tokens::integer,
    policy.refill_period_seconds::integer,
    policy.rolling_hour_limit::integer
  from private.assignment_instances as instance
  join private.assignments as assignment
    on assignment.id = instance.assignment_id
   and assignment.course_id = instance.course_id
  join private.assignment_ingress_policies as policy
    on policy.assignment_id = assignment.id
   and policy.revision = assignment.ingress_policy_revision
  join public.course_memberships as membership
    on membership.course_id = instance.course_id
   and membership.profile_id = instance.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  left join private.assignment_ingress_accounting as accounting
    on accounting.profile_id = instance.profile_id
   and accounting.assignment_id = instance.assignment_id
  left join lateral (
    select count(*) as admissions, min(session.admitted_at) + interval '1 hour' as retry_at
    from private.challenge_ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.assignment_id = instance.assignment_id
      and session.admitted_at > clock_timestamp() - interval '1 hour'
  ) as recent on true
  left join lateral (
    select session.outcome, session.updated_at
    from private.challenge_ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.assignment_id = instance.assignment_id
      and session.outcome is not null
    order by session.admitted_at desc, session.session_id
    limit 1
  ) as latest on true
  where instance.profile_id = private.current_profile_id()
    and instance.state in ('provisioning', 'ready', 'cleanup_pending')
$function$;

ALTER FUNCTION "public"."get_my_challenge_connection_status"() OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "public"."get_my_challenge_connection_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_challenge_connection_status"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_connection_status"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_connection_status"() TO "authenticated";
