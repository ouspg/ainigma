SET local check_function_bodies = off;

DROP FUNCTION "private"."holds_worker_lease"(private.worker_hosts, anyelement, uuid);

CREATE OR REPLACE FUNCTION private.holds_worker_lease (
  p_host        private.worker_hosts,
  p_leased      private.assignment_generation_operations,
  p_lease_token uuid
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
RETURN
  (((p_leased).worker_host_id = (p_host).worker_host_id) AND ((p_leased).process_generation = (p_host).current_process_generation) AND ((p_leased).lease_token = p_lease_token));

ALTER FUNCTION "private"."holds_worker_lease"(private.worker_hosts, private.assignment_generation_operations, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.holds_worker_lease (
  p_host        private.worker_hosts,
  p_leased      private.assignment_instance_control_operations,
  p_lease_token uuid
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
RETURN
  (((p_leased).worker_host_id = (p_host).worker_host_id) AND ((p_leased).process_generation = (p_host).current_process_generation) AND ((p_leased).lease_token = p_lease_token));

ALTER FUNCTION "private"."holds_worker_lease"(private.worker_hosts, private.assignment_instance_control_operations, uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."holds_worker_lease"(private.worker_hosts, private.assignment_generation_operations, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."holds_worker_lease"(private.worker_hosts, private.assignment_instance_control_operations, uuid) FROM PUBLIC;
