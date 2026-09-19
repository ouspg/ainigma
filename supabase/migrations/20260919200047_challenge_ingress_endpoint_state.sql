SET local check_function_bodies = off;

ALTER TABLE "private"."assignment_ingress_policies"
  DROP CONSTRAINT "assignment_ingress_policies_limits_check";

CREATE OR REPLACE FUNCTION private.register_worker_ingress_endpoint (
  p_endpoint_id          uuid,
  p_worker_host_id       uuid,
  p_endpoint_generation  uuid,
  p_transport            private.ingress_transport_kind,
  p_unix_socket_path     text                           DEFAULT NULL::text,
  p_expected_peer_uid    bigint                         DEFAULT NULL::bigint,
  p_remote_host          text                           DEFAULT NULL::text,
  p_remote_port          integer                        DEFAULT NULL::integer,
  p_remote_peer_identity text                           DEFAULT NULL::text,
  p_enabled              boolean                        DEFAULT false
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_endpoint_id uuid;
begin
  if p_endpoint_id is null or p_worker_host_id is null or p_endpoint_generation is null
    or p_transport is null
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_endpoint';
  end if;
  if not exists (
    select 1 from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id
      and host.worker_kind = 'vm_worker'
      and host.course_id is not null
      and host.status <> 'disabled'
  ) then
    raise sqlstate 'PT404' using message = 'vm_worker_not_found';
  end if;
  insert into private.worker_ingress_endpoints (
    endpoint_id, worker_host_id, endpoint_generation, transport, enabled,
    unix_socket_path, expected_peer_uid, remote_host, remote_port, remote_peer_identity
  ) values (
    p_endpoint_id, p_worker_host_id, p_endpoint_generation, p_transport, p_enabled,
    p_unix_socket_path, p_expected_peer_uid, p_remote_host, p_remote_port, p_remote_peer_identity
  )
  on conflict (endpoint_id) do nothing
  returning endpoint_id into v_endpoint_id;
  if v_endpoint_id is null then
    select endpoint.endpoint_id into strict v_endpoint_id
    from private.worker_ingress_endpoints as endpoint
    where endpoint.endpoint_id = p_endpoint_id
      and endpoint.worker_host_id = p_worker_host_id
      and endpoint.endpoint_generation = p_endpoint_generation
      and endpoint.transport = p_transport
      and endpoint.unix_socket_path is not distinct from p_unix_socket_path
      and endpoint.expected_peer_uid is not distinct from p_expected_peer_uid
      and endpoint.remote_host is not distinct from p_remote_host
      and endpoint.remote_port is not distinct from p_remote_port
      and endpoint.remote_peer_identity is not distinct from p_remote_peer_identity;
  end if;
  return v_endpoint_id;
exception when check_violation then
  raise sqlstate 'PT400' using message = 'invalid_ingress_endpoint';
when no_data_found then
  raise sqlstate 'PT409' using message = 'ingress_endpoint_conflict';
end
$function$;

CREATE OR REPLACE FUNCTION private.set_worker_ingress_endpoint_enabled (
  p_endpoint_id         uuid,
  p_expected_generation uuid,
  p_enabled             boolean
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_endpoint private.worker_ingress_endpoints%rowtype;
begin
  if p_endpoint_id is null or p_expected_generation is null or p_enabled is null then
    raise sqlstate 'PT400' using message = 'invalid_ingress_endpoint_state';
  end if;

  select endpoint.* into strict v_endpoint
  from private.worker_ingress_endpoints as endpoint
  where endpoint.endpoint_id = p_endpoint_id
  for update;

  if v_endpoint.endpoint_generation <> p_expected_generation then
    raise sqlstate 'PT409' using message = 'ingress_endpoint_generation_conflict';
  end if;
  if p_enabled and v_endpoint.transport = 'remote_mtls' then
    raise sqlstate 'PT400' using message = 'remote_ingress_transport_unavailable';
  end if;

  update private.worker_ingress_endpoints as endpoint
  set enabled = p_enabled
  where endpoint.endpoint_id = p_endpoint_id
    and endpoint.enabled is distinct from p_enabled;
  return p_endpoint_id;
exception
when no_data_found then
  raise sqlstate 'PT404' using message = 'ingress_endpoint_not_found';
when unique_violation then
  raise sqlstate 'PT409' using message = 'worker_ingress_endpoint_already_enabled';
end
$function$;

ALTER FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."assignment_ingress_policies"
  ADD CONSTRAINT "assignment_ingress_policies_limits_check"
    CHECK
    ((((max_concurrent_sessions)::integer >= 1) AND ((max_concurrent_sessions)::integer <= 16) AND ((refill_tokens)::integer >= 1) AND ((refill_tokens)::integer <= 60) AND
    ((refill_period_seconds)::integer >= 1) AND ((refill_period_seconds)::integer <= 3600) AND ((bucket_capacity)::integer >= 1) AND ((bucket_capacity)::integer <= 60) AND
    ((rolling_hour_limit)::integer >= 1) AND ((rolling_hour_limit)::integer <= 1000) AND ((session_duration_seconds)::integer >= 30) AND
    ((session_duration_seconds)::integer <= 7200) AND ((idle_timeout_seconds)::integer >= 10) AND ((idle_timeout_seconds)::integer <= 1800) AND
    ((idle_timeout_seconds)::integer <= (session_duration_seconds)::integer) AND (max_input_bytes >= 1024) AND (max_input_bytes <= 67108864) AND (max_output_bytes >= 1024) AND
    (max_output_bytes <= 268435456) AND ((cooldown_initial_seconds)::integer >= 1) AND ((cooldown_initial_seconds)::integer <= 3600) AND
    ((cooldown_second_seconds)::integer >= (cooldown_initial_seconds)::integer) AND ((cooldown_second_seconds)::integer <= 7200) AND
    ((cooldown_max_seconds)::integer >= (cooldown_second_seconds)::integer) AND ((cooldown_max_seconds)::integer <= 86400) AND ((strike_decay_seconds)::integer >= 60) AND
    ((strike_decay_seconds)::integer <= 86400)));

REVOKE ALL ON FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) TO "ainigma_maintenance";
