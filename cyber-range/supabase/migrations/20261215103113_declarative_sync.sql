SET local check_function_bodies = off;

REVOKE ALL ON SCHEMA "private" FROM "ainigma_range_gateway";

DROP INDEX "private"."range_audit_admission_idx";

ALTER TABLE "private"."range_manifests"
  DROP CONSTRAINT "range_manifests_contract_check";

ALTER TABLE "private"."range_manifests"
  DROP CONSTRAINT "range_manifests_policy_check";

ALTER TABLE "private"."range_target_tokens"
  DROP CONSTRAINT "range_target_tokens_key_id_fkey";

ALTER TABLE "private"."range_target_tokens"
  DROP CONSTRAINT "range_target_tokens_run_id_fkey";

DROP FUNCTION "private"."admit_ingress_connection"(bytea, uuid, uuid);

DROP FUNCTION "private"."ingress_credential_valid"(private.ingress_sessions);

DROP FUNCTION "private"."issue_managed_ingress_grant"(uuid, uuid, timestamp WITH time zone);

DROP FUNCTION "private"."range_admit"(text, uuid);

DROP FUNCTION "private"."range_fixture_policy"();

DROP FUNCTION "private"."range_issue_target"(text, jsonb);

DROP FUNCTION "private"."range_valid_manifest"(jsonb, text);

DROP FUNCTION "private"."range_workflow_task"(text, text);

DROP FUNCTION "private"."range_fixture_task"(text, text);

DROP TABLE "private"."range_target_tokens";

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "managed_ticket_digest" private.sha256_digest;

ALTER TABLE "private"."managed_ingress_grants"
  ADD COLUMN "issuer_id" uuid;

CREATE OR REPLACE FUNCTION private.admit_managed_ingress_connection (
  p_token_digest         bytea,
  p_session_id           uuid,
  p_process_generation   uuid,
  p_expected_instance_id uuid
)
  RETURNS TABLE (
    admitted             boolean,
    result_code          text,
    retry_at             timestamp with time zone,
    session_id           uuid,
    endpoint_id          uuid,
    endpoint_generation  uuid,
    unix_socket_path     text,
    expected_peer_uid    bigint,
    hard_deadline_at     timestamp with time zone,
    idle_timeout_seconds integer,
    max_input_bytes      bigint,
    max_output_bytes     bigint,
    policy_revision      integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_expected_instance_id is null then
    raise sqlstate 'PT400' using message = 'invalid_ingress_admission_request';
  end if;
  return query select * from private.reserve_ingress_connection(
    p_token_digest, p_session_id, p_process_generation, p_expected_instance_id
  );
end
$function$;

ALTER FUNCTION "private"."admit_managed_ingress_connection"(bytea, uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_worker_ingress_session (
  p_session_id         uuid,
  p_process_generation uuid
)
  RETURNS TABLE (
    claimed                   boolean,
    result_code               text,
    instance_id               uuid,
    instance_incarnation      uuid,
    service_name              text,
    hard_deadline_at          timestamp with time zone,
    idle_timeout_seconds      integer,
    max_input_bytes           bigint,
    max_output_bytes          bigint,
    worker_lease_expires_at   timestamp with time zone,
    expected_ingress_peer_uid bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz;
  v_worker private.worker_hosts%rowtype;
  v_session private.ingress_sessions%rowtype;
  v_instance private.task_instances%rowtype;
begin
  if p_session_id is null or p_process_generation is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_session_claim';
  end if;
  select host.* into v_worker from private.worker_hosts as host
  where host.worker_host_id = private.current_worker_host_id();
  if not found or v_worker.status <> 'active' or v_worker.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_worker.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  select session.* into v_session
  from private.ingress_sessions as session
  where session.session_id = p_session_id;
  if not found then
    raise sqlstate 'PT404' using message = 'ingress_session_not_found';
  end if;
  perform private.lock_participant(v_session.offering_id, v_session.profile_id);
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.instance_id = v_session.instance_id
    and instance.instance_incarnation = v_session.instance_incarnation
    and instance.worker_host_id = v_worker.worker_host_id
  for update;
  v_now := clock_timestamp();
  select session.* into strict v_session
  from private.ingress_sessions as session
  where session.session_id = p_session_id for update;

  if v_session.worker_host_id <> v_worker.worker_host_id
    or v_session.offering_id <> v_worker.offering_id
  then
    raise sqlstate 'PT403' using message = 'ingress_session_worker_mismatch';
  end if;
  if v_session.state <> 'reserved' then
    return query select false, 'session_not_claimable'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint;
    return;
  end if;
  if v_session.ingress_lease_expires_at <= v_now or v_session.hard_deadline_at <= v_now
    or not private.task_execution_eligible(
      v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
    )
    or not private.ingress_credential_valid(v_session.session_id)
    or v_instance.instance_id is null
    or v_instance.state <> 'ready'
    or v_instance.expires_at <= v_now
  then
    update private.ingress_sessions as session
    set state = 'closing', outcome = 'claim_denied',
        close_reason = 'session authorization changed before backend claim'
    where session.session_id = p_session_id;
    return query select false, 'authorization_expired'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint;
    return;
  end if;

  update private.ingress_sessions as session
  set state = 'active', activated_at = v_now,
      worker_process_generation = p_process_generation,
      worker_lease_expires_at = least(
        v_now + interval '30 seconds', session.hard_deadline_at, v_instance.expires_at
      )
  where session.session_id = p_session_id
  returning session.* into v_session;
  return query select true, 'claimed'::text, v_session.instance_id,
    v_session.instance_incarnation, v_session.service_name,
    v_session.hard_deadline_at, v_session.idle_timeout_seconds::integer,
    v_session.max_input_bytes, v_session.max_output_bytes,
    v_session.worker_lease_expires_at,
    (select ingress.expected_peer_uid::bigint
     from private.ingress_hosts as ingress
     where ingress.ingress_host_id = v_session.ingress_host_id);
end
$function$;

CREATE OR REPLACE FUNCTION private.ingress_credential_valid (
  p_session_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM private.ingress_sessions session
           WHERE ((session.session_id = ingress_credential_valid.p_session_id) AND
                 CASE
                     WHEN (session.ticket_generation IS NULL) THEN (EXISTS ( SELECT 1
                        FROM private.managed_ingress_grants managed
                       WHERE
                         (((managed.token_digest)::bytea = (session.managed_ticket_digest)::bytea) AND (managed.profile_id = session.profile_id) AND (managed.instance_id =
                         session.instance_id) AND (managed.issuer_id IS
                         NOT NULL) AND (managed.expires_at > clock_timestamp()) AND (session.hard_deadline_at <= managed.expires_at))))
                     ELSE (EXISTS ( SELECT 1
                        FROM private.ingress_tickets ticket
                       WHERE ((ticket.profile_id = session.profile_id) AND ((ticket.generation)::integer = (session.ticket_generation)::integer) AND (ticket.revoked_at IS NULL))))
                 END)))
  AS "exists";
END;

ALTER FUNCTION "private"."ingress_credential_valid"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.issue_managed_ingress_ticket (
  p_profile_id uuid,
  p_task_id    uuid,
  p_issuer_id  uuid,
  p_expires_at timestamp with time zone
)
  RETURNS TABLE (
    ticket     text,
    expires_at timestamp with time zone
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_instance_id uuid;
  v_offering_id uuid;
  v_now timestamptz;
  v_ticket record;
begin
  perform private.lock_active_participant(managed.offering_id, managed.profile_id)
  from private.managed_participants as managed where managed.profile_id = p_profile_id;
  select instance.instance_id, instance.offering_id, least(p_expires_at, instance.expires_at, managed.deadline)
  into v_instance_id, v_offering_id, expires_at
  from private.task_instances as instance
  join private.managed_participants as managed using (profile_id, offering_id)
  where instance.profile_id = p_profile_id and instance.task_id = p_task_id
    and instance.state = 'ready'
  for no key update of instance;
  v_now := clock_timestamp();
  if not found or p_issuer_id is null or p_expires_at is null or expires_at <= v_now
    or not private.task_execution_eligible(p_profile_id, p_task_id, v_offering_id, v_now)
  then
    raise sqlstate 'PT404' using message = 'instance_not_available';
  end if;
  delete from private.managed_ingress_grants as managed
  where managed.profile_id = p_profile_id and managed.expires_at <= v_now;
  if (select count(*) from private.managed_ingress_grants
      where profile_id = p_profile_id and issuer_id <> p_issuer_id) >= 16 then
    raise sqlstate 'PT429' using message = 'ingress_grant_limit';
  end if;
  select * into strict v_ticket from private.new_ingress_ticket();
  insert into private.managed_ingress_grants (token_digest, profile_id, instance_id, issuer_id, expires_at)
  values (v_ticket.token_digest, p_profile_id, v_instance_id, p_issuer_id, expires_at)
  on conflict (issuer_id, profile_id) do update
  set token_digest = excluded.token_digest, instance_id = excluded.instance_id, expires_at = excluded.expires_at;
  ticket := v_ticket.token;
  return next;
end
$function$;

ALTER FUNCTION "private"."issue_managed_ingress_ticket"(uuid, uuid, uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_activity (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_events jsonb;
begin
  perform private.range_run_release(private.range_operator(p_credential), p_body);
  select jsonb_agg(jsonb_build_object(
    'occurred_at', occurred_at,
    'action', case action when 'operator_cancelled' then 'cancelled'
      when 'issue_target' then 'issue_ingress_ticket' else action end,
    'actor', case action when 'operator_cancelled' then 'operator' when 'expired' then 'system' else 'agent' end
  ) order by occurred_at desc, event_id desc) into v_events
  from (
    select occurred_at, event_id, action from private.range_audit
    where resource_id = (p_body->>'run_id')::uuid
      and action in ('start', 'target', 'issue_target', 'issue_ingress_ticket', 'submit', 'snapshot',
                     'completed', 'cancelled', 'operator_cancelled', 'expired')
    order by occurred_at desc, event_id desc limit 50
  ) recent;
  return jsonb_build_object('events', coalesce(v_events, '[]'::jsonb));
end
$function$;

CREATE OR REPLACE FUNCTION private.range_disable_agent (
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
  v_agent uuid := (p_body->>'agent_id')::uuid;
  v_enabled boolean;
begin
  select enabled into v_enabled from private.range_agents
  where agent_id = v_agent and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if v_enabled then
    update private.range_agents set enabled = false where agent_id = v_agent;
    update private.range_keys set revoked_at = clock_timestamp()
    where agent_id = v_agent and revoked_at is null;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('disable_agent', v_operator.user_id, v_agent);
  end if;
  return jsonb_build_object('disabled', true);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_finish (
  p_run     private.range_runs,
  p_outcome text,
  p_actor   uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_offering uuid;
  v_now timestamptz;
  -- Keep the audit action distinct even if a key and a user share a UUID.
  v_status text := case p_outcome when 'operator_cancelled' then 'cancelled' else p_outcome end;
begin
  select offering_id into strict v_offering from private.range_releases where release_id = p_run.release_id;
  perform private.close_managed_participant(v_offering, p_run.profile_id);
  v_now := clock_timestamp();
  if (v_now >= p_run.deadline_at) <> (p_outcome = 'expired') then
    if p_outcome = 'operator_cancelled' then raise sqlstate 'PT409' using message = 'run_closed'; end if;
    raise sqlstate 'PT410' using message = 'run_closed';
  end if;
  update private.range_runs set status = v_status, closed_at = least(v_now, deadline_at)
  where run_id = p_run.run_id and status = 'running';
  if not found then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values (p_outcome, p_actor, p_run.run_id);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_http_task (
  p_key      text,
  p_version  text,
  p_sessions integer DEFAULT NULL::integer,
  p_bucket   integer DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   ((jsonb_build_object('task_key', p_key, 'task_version', p_version) ||
   '{"points": {"numerator": 100, "denominator": 1}, "stages": [{"weight": 1, "stage_key": "flag", "normalizer": "exact-v1", "stage_type": "generated_answer", "is_required": true, "verifier_kind": "generated", "max_answer_bytes": 128, "allow_generated_answer_reuse": true}], "backend": "instance", "category_key": "http"}'::jsonb) ||
         CASE
             WHEN ((p_sessions IS NULL) AND (p_bucket IS NULL)) THEN '{}'::jsonb
             ELSE jsonb_build_object('ingress_policy', jsonb_build_object('max_concurrent_sessions', p_sessions, 'bucket_capacity', p_bucket))
         END);
END;

ALTER FUNCTION "private"."range_http_task"(text, text, integer, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_mutate (
  p_credential text,
  p_body       jsonb,
  p_operation  text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_request uuid;
  v_release private.range_releases;
  v_run private.range_runs;
  v_manifest private.range_manifests;
  v_replay private.range_requests;
  v_pepper uuid;
  v_fingerprint bytea;
  v_snapshot bigint;
  v_submission uuid;
  v_score record;
  v_generation uuid;
  v_result jsonb;
begin
  -- A ticket is only returned at issuance. It must never enter durable
  -- request replay storage, including via a caller-supplied request_id.
  if p_operation = 'issue_ingress_ticket' and (
    not private.jsonb_matches_object_shape(p_body, '{"run_id":"string"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
  ) then raise sqlstate 'PT400' using message = 'invalid_run'; end if;
  v_request := (p_body->>'request_id')::uuid;
  if v_request is not null then
    select * into v_replay from private.range_requests
    where agent_id = v_key.agent_id and operation = p_operation and request_id = v_request;
    v_pepper := coalesce(v_replay.pepper_id, private.active_task_verifier_pepper());
    v_fingerprint := private.task_hmac_digest(v_pepper, 'range/' || p_operation || '/' || p_body::text);
    if v_fingerprint is null then raise sqlstate 'PT503' using message = 'verifier_unavailable'; end if;
    if v_replay.result is not null then
      if not private.task_digest_matches(v_replay.fingerprint, v_fingerprint) then
        raise sqlstate 'PT409' using message = 'request_conflict';
      end if;
      return v_replay.result;
    end if;
  elsif p_operation not in ('snapshot', 'issue_ingress_ticket') then
    raise sqlstate 'PT400' using message = 'request_id_required';
  end if;
  if p_operation <> 'start' then
    select * into v_run from private.range_runs
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
    if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
    -- An already committed sequence is a read, even after closure. Compare
    -- the complete evidence without consuming budget or auditing twice.
    if p_operation = 'snapshot' and exists (
      select 1 from private.range_snapshots where run_id = v_run.run_id
        and sequence = (p_body->'snapshot'->>'sequence')::bigint
    ) then
      return jsonb_build_object('sequence',
        private.range_record_snapshot(v_run.run_id, p_body->'snapshot', false));
    end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
  end if;
  if (select count(*) from private.range_audit
      where actor_id = v_key.key_id and action <> 'admit'
        and occurred_at > statement_timestamp() - interval '1 minute') >= 120 then
    raise sqlstate 'PT429' using message = 'mutation_limit';
  end if;
  if p_operation = 'start' then
    select r.* into v_release from private.range_releases r
    join private.range_manifests m using (digest)
    join private.range_agents a on a.track_key = m.track_key
    where r.release_id = (p_body->>'release_id')::uuid and a.agent_id = v_key.agent_id;
    if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
    if (select count(*) from private.range_runs where agent_id = v_key.agent_id and status = 'running') >= 4
    then raise sqlstate 'PT429' using message = 'active_run_limit'; end if;
  else
    select * into strict v_release from private.range_releases where release_id = v_run.release_id;
    if p_operation in ('submit','snapshot') or (p_operation = 'close' and p_body ? 'snapshot') then
      v_snapshot := private.range_record_snapshot(v_run.run_id, p_body->'snapshot', p_operation <> 'snapshot');
    end if;
  end if;
  select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
  -- The selected task is immutable for the life of a run. Older rows were
  -- created when a release could only have one placement.
  v_run.task_id := coalesce(v_run.task_id, v_release.task_id);
  case p_operation
    when 'start' then
      if p_body->>'task_id' is null and (p_body ? 'task_id' or v_manifest.task->1 is not null) then
        raise sqlstate 'PT400' using message = 'task_required';
      end if;
      select t.id into v_run.task_id from private.tasks t
      where t.id = coalesce((p_body->>'task_id')::uuid, v_release.task_id)
        and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id
        and t.availability = 'enabled';
      if not found then raise sqlstate 'PT404' using message = 'task_not_found'; end if;
      v_run.started_at := clock_timestamp();
      v_run.deadline_at := v_run.started_at + make_interval(secs => v_manifest.duration_seconds);
      v_run.profile_id := private.enroll_managed_participant(v_release.offering_id, v_run.deadline_at);
      insert into private.range_runs (release_id, task_id, agent_id, profile_id, started_at, deadline_at)
      values (v_release.release_id, v_run.task_id, v_key.agent_id, v_run.profile_id, v_run.started_at, v_run.deadline_at)
      returning run_id into v_run.run_id;
      v_result := jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
        'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
    when 'target' then
      select private.request_prebuilt_task_generation(v_run.profile_id, t.id, t.task_version_id,
        'file:///var/lib/ainigma-artifacts/' || m.image_digest || '.tar', m.image_digest, v_request::text)
      into strict v_generation from private.tasks t
      join private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
        on m.contract->>'task_key' = t.task_key
      where t.id = v_run.task_id and t.offering_id = v_release.offering_id
        and t.track_release_id = v_release.release_id;
      v_result := jsonb_build_object('generation_id', v_generation);
    when 'issue_ingress_ticket' then
      select to_jsonb(issued) into strict v_result
      from private.issue_managed_ingress_ticket(v_run.profile_id, v_run.task_id, v_key.key_id,
        least(v_key.expires_at, clock_timestamp() + make_interval(
          secs => coalesce((v_manifest.policy->>'ticket_ttl_seconds')::integer, 300)))
      ) as issued;
    when 'submit' then
      select * into strict v_score from private.submit_managed_task_answer(v_run.profile_id,
        v_run.task_id, p_body->>'answer', v_request::text);
      v_submission := v_score.submission_id;
      v_result := jsonb_build_object('submission_id', v_submission,
        'verdict', case when v_score.verdict = 'correct' and v_score.points_awarded_numerator::numeric = 0
          then 'already_solved' else v_score.verdict::text end,
        'points', v_score.points_awarded_numerator::integer);
    when 'snapshot' then
      v_result := jsonb_build_object('sequence', v_snapshot);
    when 'close' then
      if coalesce(p_body->>'outcome', '') not in ('completed', 'cancelled') then
        raise sqlstate 'PT400' using message = 'invalid_outcome';
      end if;
      if p_body->>'outcome' = 'completed' and v_snapshot is null then
        raise sqlstate 'PT400' using message = 'final_snapshot_required';
      end if;
      perform private.range_finish(v_run, p_body->>'outcome', v_key.key_id);
      v_result := jsonb_build_object('status', p_body->>'outcome');
    else raise sqlstate 'PT400' using message = 'invalid_operation';
  end case;
  if p_operation <> 'close' then
    insert into private.range_audit (action, actor_id, resource_id) values (p_operation, v_key.key_id, v_run.run_id);
  end if;
  if v_request is not null then
    insert into private.range_requests (agent_id, operation, request_id, pepper_id, fingerprint,
      result, key_id, run_id, submission_id, sequence)
    values (v_key.agent_id, p_operation, v_request, v_pepper, v_fingerprint,
      v_result, v_key.key_id, v_run.run_id, v_submission, v_snapshot);
  end if;
  if clock_timestamp() >= v_run.deadline_at then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_issue_ingress_ticket (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'issue_ingress_ticket'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_issue_ingress_ticket"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_publish (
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
  v_manifest private.range_manifests;
  v_release private.range_releases;
  v_route text;
  v_key text;
  v_tasks jsonb;
begin
  select * into v_manifest from private.range_manifests
  where digest = p_body->>'manifest_digest' and track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'manifest_not_found'; end if;
  v_key := 'r' || v_manifest.digest;
  perform private.lock_offering_key(v_manifest.track_key, v_key);
  select * into v_release from private.range_releases where digest = v_manifest.digest;
  if not found then
    perform private.register_track(v_manifest.track_key);
    v_release.release_id := private.register_track_release(v_manifest.track_key,
      v_manifest.source_revision, v_manifest.digest, v_manifest.image_ref);
    v_release.offering_id := private.provision_live_offering(v_key, v_manifest.track_key,
      'Range ' || left(v_manifest.digest, 12), v_operator.user_id);
    perform private.pin_managed_offering(v_release.offering_id);
    select route_key into strict v_route from public.offerings where id = v_release.offering_id;
    -- Release policy can change without rebuilding the image. Keep the
    -- request budget and ticket lifetime in the approval digest only.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract - 'ingress_policy', image_digest,
        v_manifest.policy - 'ticket_ttl_seconds')::text), 'hex'))
      order by item_no)
    into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest);
    perform private.publish_task_release(v_route, v_release.release_id, v_tasks, null);
    select id into strict v_release.task_id from private.tasks
    where offering_id = v_release.offering_id and task_key = v_tasks->0->>'task_key';
    insert into private.range_releases (release_id, digest, offering_id, task_id)
    values (v_release.release_id, v_manifest.digest, v_release.offering_id, v_release.task_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('publish', v_operator.user_id, v_release.release_id);
  end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  select route_key into strict v_route from public.offerings where id = v_release.offering_id;
  select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key) order by item_no)
  into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
  join private.tasks t on t.task_key = m.contract->>'task_key'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id;
  return jsonb_build_object('release_id', v_release.release_id, 'offering_id', v_release.offering_id,
    'route_key', v_route, 'task_id', v_release.task_id, 'tasks', v_tasks);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_report (
  p_run private.range_runs
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with assignment as (
    select release_id, coalesce(p_run.task_id, task_id) as task_id
    from private.range_releases where release_id = p_run.release_id
  ), events as materialized (
    select least(coalesce(p_run.closed_at, statement_timestamp()), p_run.deadline_at) as cutoff,
      (select min(t.requested_at) from private.task_generations t where t.profile_id = p_run.profile_id and t.task_id = r.task_id) as requested_at,
      (select min(i.ready_at) from private.task_instances i where i.profile_id = p_run.profile_id and i.task_id = r.task_id) as ready_at,
      (select min(e.created_at) from private.task_score_events e
        where e.profile_id = p_run.profile_id and e.task_id = r.task_id and e.event_kind = 'solve') as solved_at
    from assignment r
  )
  select jsonb_build_object(
    'run_id', p_run.run_id, 'release_id', r.release_id, 'agent_id', p_run.agent_id,
    'task_id', r.task_id,
    'agent_name', a.name, 'status', private.range_run_status(p_run), 'rank', null,
    'elapsed_ms', greatest(0, private.range_duration_ms(p_run.started_at, events.cutoff)),
    'requested_at', events.requested_at, 'ready_at', events.ready_at, 'solved_at', events.solved_at,
    'provisioning_ms', private.range_duration_ms(events.requested_at, events.ready_at),
    'time_to_solve_ms', private.range_duration_ms(events.ready_at, events.solved_at),
    'elapsed_to_solve_ms', private.range_duration_ms(p_run.started_at, events.solved_at),
    'unsolved_observation_ms', case when events.solved_at is null then
      private.range_duration_ms(events.ready_at, events.cutoff) end,
    'http_requests', (select count(*) from private.ingress_sessions s
      where s.profile_id = p_run.profile_id and s.task_id = r.task_id),
    'started_at', p_run.started_at, 'deadline_at', p_run.deadline_at,
    'instance_id', g.instance_id,
    'target_state', case
      when g.status is null then 'not_requested'
      when g.state = 'cleanup_pending' then 'stopping'
      when g.status = 'failed' then 'failed'
      when g.state = 'stopped' or g.status in ('cancelled', 'superseded') then 'stopped'
      when least(p_run.deadline_at, g.expires_at) <= statement_timestamp() then 'expired'
      when g.state = 'ready' then 'ready'
      when g.state = 'provisioning' then 'provisioning' else 'queued' end,
    'attempts', (select count(*) from private.task_submissions s where s.profile_id = p_run.profile_id and s.task_id = r.task_id),
    'points', private.range_points(p_run.profile_id, r.task_id), 'output_tokens', sample.counters->'output_tokens',
    'input_tokens', sample.counters->'input_tokens', 'cache_read_tokens', sample.counters->'cache_read_tokens',
    'uncached_input_tokens', (sample.counters->>'input_tokens')::bigint - (sample.counters->>'cache_read_tokens')::bigint,
    'cache_hit_percent', (sample.counters->>'cache_read_tokens')::numeric * 100 /
      nullif((sample.counters->>'input_tokens')::numeric, 0)
  )
  from assignment r cross join events
  join private.range_agents a on a.agent_id = p_run.agent_id
  left join lateral (
    select t.status, i.instance_id, i.state, i.expires_at
    from private.task_generations t left join private.task_instances i using (generation_id)
    where t.profile_id = p_run.profile_id and t.task_id = r.task_id order by t.requested_at desc, i.created_at desc limit 1
  ) g on true
  left join lateral (
    select s.counters from private.range_snapshots s where s.run_id = p_run.run_id
    order by s.sequence desc limit 1
  ) sample on true;
$function$;

CREATE OR REPLACE FUNCTION private.range_retire_key (
  p_operator private.range_operators,
  p_key_id   uuid,
  p_rotate   boolean
)
  RETURNS private.range_keys
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_enabled boolean;
  v_key private.range_keys;
begin
  select a.enabled into v_enabled from private.range_agents a
  join private.range_keys k using (agent_id)
  where k.key_id = p_key_id and a.track_key = p_operator.track_key
  for no key update of a;
  if not found then raise sqlstate 'PT404' using message = 'key_not_found'; end if;

  update private.range_keys set revoked_at = clock_timestamp()
  where key_id = p_key_id and revoked_at is null
    and (not p_rotate or (v_enabled and expires_at > clock_timestamp()))
  returning * into v_key;
  if not found then
    if p_rotate then raise sqlstate 'PT409' using message = 'key_inactive'; end if;
    return null;
  end if;
  insert into private.range_audit (action, actor_id, resource_id)
  values (case when p_rotate then 'rotate_key' else 'revoke_key' end, p_operator.user_id, p_key_id);
  return v_key;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_revoke_ingress_tickets()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  delete from private.managed_ingress_grants where issuer_id = new.key_id;
  return new;
end
$function$;

ALTER FUNCTION "private"."range_revoke_ingress_tickets"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runtime_policy (
  p_ticket_ttl_seconds integer
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   ('{"cpus": 1, "port": 8080, "runtime": "dev-podman-v1", "readiness": "GET /ready", "memory_mib": 512, "overlay_gib": 2, "storage_gib": 2, "flag_delivery": "stdin-v1"}'::jsonb ||
   jsonb_build_object('ticket_ttl_seconds', p_ticket_ttl_seconds));
END;

ALTER FUNCTION "private"."range_runtime_policy"(integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_http_task (
  p_task jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE(((jsonb_typeof((p_task -> 'task_key'::text)) = 'string'::text) AND (jsonb_typeof((p_task -> 'task_version'::text)) = 'string'::text) AND
         CASE
             WHEN (NOT (p_task ? 'ingress_policy'::text)) THEN (p_task = private.range_http_task((p_task ->> 'task_key'::text), (p_task ->> 'task_version'::text)))
             WHEN
               (((p_task #>> '{ingress_policy,max_concurrent_sessions}'::text[]) ~ '^[0-9]{1,2}$'::text) AND ((p_task #>> '{ingress_policy,bucket_capacity}'::text[]) ~
               '^[0-9]{1,2}$'::text)) THEN
               ((((p_task #>> '{ingress_policy,max_concurrent_sessions}'::text[]))::integer >= 1) AND (((p_task #>> '{ingress_policy,max_concurrent_sessions}'::text[]))::integer <=
               16) AND ((((p_task #>> '{ingress_policy,bucket_capacity}'::text[]))::integer >= 1) AND (((p_task #>> '{ingress_policy,bucket_capacity}'::text[]))::integer <= 60))
               AND
               (p_task = private.range_http_task((p_task ->> 'task_key'::text), (p_task ->> 'task_version'::text), ((p_task #>>
               '{ingress_policy,max_concurrent_sessions}'::text[]))::integer, ((p_task #>> '{ingress_policy,bucket_capacity}'::text[]))::integer)))
             ELSE false
         END), false)
  AS "coalesce";
END;

ALTER FUNCTION "private"."range_valid_http_task"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_manifest (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE jsonb_typeof(p_task)
             WHEN 'object'::text THEN private.range_valid_http_task(p_task)
             WHEN 'array'::text THEN
             CASE
                 WHEN ((jsonb_array_length(p_task) >= 1) AND (jsonb_array_length(p_task) <= 64)) THEN
                   ( SELECT ((count(*) = count(DISTINCT (range_manifest_items.contract ->> 'task_key'::text))) AND
                   bool_and(COALESCE((private.range_valid_http_task(range_manifest_items.contract) AND (jsonb_typeof(((range_valid_manifest.p_task ->
                   ((range_manifest_items.item_no)::integer - 1)) -> 'image_digest'::text)) = 'string'::text) AND (range_manifest_items.image_digest ~ '^[0-9a-f]{64}$'::text) AND
                   ((range_manifest_items.item_no > 1) OR (range_manifest_items.image_digest = range_valid_manifest.p_image_digest))), false)))
                    FROM private.range_manifest_items(range_valid_manifest.p_task, range_valid_manifest.p_image_digest) range_manifest_items(item_no, contract, image_digest))
                 ELSE false
             END
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_valid_manifest"(jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_ingress_sessions (
  p_process_generation uuid,
  p_reports            jsonb
)
  RETURNS TABLE (
    session_id           uuid,
    renewed              boolean,
    result_code          text,
    lease_expires_at     timestamp with time zone,
    hard_deadline_at     timestamp with time zone,
    idle_timeout_seconds integer,
    max_input_bytes      bigint,
    max_output_bytes     bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_side text;
  v_ingress_id uuid;
  v_worker_id uuid;
  v_current_generation uuid;
  v_session_id uuid;
  v_offering_id uuid;
  v_profile_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_session private.ingress_sessions%rowtype;
  v_instance private.task_instances%rowtype;
  v_policy private.task_ingress_policies%rowtype;
  v_now timestamptz;
  v_extended_expiry timestamptz;
  v_rank bigint;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_renewal_batch';
  end if;
  v_side := private.current_ingress_relay_side();
  if v_side = 'ingress' then
    v_ingress_id := private.current_ingress_host_id();
    select host.current_process_generation into v_current_generation
    from private.ingress_hosts as host where host.ingress_host_id = v_ingress_id;
  else
    v_worker_id := private.current_worker_host_id();
    select host.current_process_generation into v_current_generation
    from private.worker_hosts as host where host.worker_host_id = v_worker_id;
  end if;
  if v_current_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'relay_process_fenced';
  end if;

  if not private.valid_ingress_relay_reports(p_reports,
    '{"session_id":"string","input_bytes":"number","output_bytes":"number"}')
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_renewal_report';
  end if;

  -- Participants are locked in lock order (24_task_operations), whatever
  -- order the relay sent, so concurrent batches never wait on each other in a
  -- cycle. Each result row names its session and comes back in that order.
  for v_session_id, v_offering_id, v_profile_id, v_input_bytes, v_output_bytes in
    select report.session_id, session.offering_id, session.profile_id,
      report.input_bytes, report.output_bytes
    from pg_catalog.jsonb_to_recordset(p_reports)
      as report(session_id uuid, input_bytes bigint, output_bytes bigint)
    left join private.ingress_sessions as session
      on session.session_id = report.session_id
    order by session.offering_id, session.profile_id, report.session_id
  loop
    if v_offering_id is null then
      return query select v_session_id, false, 'session_not_found'::text,
        null::timestamptz, null::timestamptz, null::integer, null::bigint, null::bigint;
      continue;
    end if;
    perform private.lock_participant(v_offering_id, v_profile_id);
    select session.* into strict v_session
    from private.ingress_sessions as session
    where session.session_id = v_session_id for update;
    -- Cleanup takes the same participant and instance locks. Once it changes the
    -- state, no renewal may extend or revive that incarnation.
    select instance.* into v_instance
    from private.task_instances as instance
    where instance.instance_id = v_session.instance_id
      and instance.instance_incarnation = v_session.instance_incarnation
    for update;
    v_now := clock_timestamp();

    -- A worker owns a session only once it has claimed it; an unclaimed
    -- reservation has no worker process, so it never matches.
    if (v_side = 'ingress' and (
        v_session.ingress_host_id is distinct from v_ingress_id
        or v_session.ingress_process_generation is distinct from p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id is distinct from v_worker_id
        or v_session.worker_process_generation is distinct from p_process_generation
      ))
    then
      return query select v_session_id, false, 'session_owner_mismatch'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    select policy.* into v_policy
    from private.tasks as task
    join private.task_ingress_policies as policy
      on policy.task_id = task.id
     and policy.revision = task.ingress_policy_revision
    where task.id = v_session.task_id;

    if v_session.state <> 'active'
      or (v_side = 'ingress' and v_session.ingress_lease_expires_at <= v_now)
      or (v_side = 'worker' and v_session.worker_lease_expires_at <= v_now)
      or v_session.hard_deadline_at <= v_now
      or not found
      or not v_policy.enabled
      or not private.task_execution_eligible(
        v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
      )
      or not private.ingress_credential_valid(v_session.session_id)
      or v_instance.instance_id is null
      or v_instance.state <> 'ready'
      or v_instance.expires_at <= v_now
    then
      update private.ingress_sessions as session
      set state = case when session.state = 'closed' then session.state else 'closing' end,
          outcome = coalesce(session.outcome, 'authorization_expired'),
          close_reason = coalesce(session.close_reason, 'session authorization no longer valid')
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'authorization_expired'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Policy limits only tighten for a live session; relaxed limits never
    -- enlarge it. The task deadline is not a session limit: eligibility
    -- above rechecks it and the lab expiry caps every lease.
    v_session.hard_deadline_at := least(
      v_session.hard_deadline_at,
      v_session.admitted_at + pg_catalog.make_interval(secs => v_policy.session_duration_seconds)
    );
    v_session.idle_timeout_seconds := least(
      v_session.idle_timeout_seconds::integer, v_policy.idle_timeout_seconds::integer
    );
    v_session.max_input_bytes := least(v_session.max_input_bytes, v_policy.max_input_bytes);
    v_session.max_output_bytes := least(v_session.max_output_bytes, v_policy.max_output_bytes);

    select count(*) into v_rank
    from private.ingress_sessions as older
    where older.profile_id = v_session.profile_id
      and older.task_id = v_session.task_id
      and older.state in ('reserved', 'active', 'closing')
      and (older.admitted_at, older.session_id) <= (v_session.admitted_at, v_session.session_id);

    if v_rank > v_policy.max_concurrent_sessions
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
      or v_input_bytes > v_session.max_input_bytes
      or v_output_bytes > v_session.max_output_bytes
      or v_session.hard_deadline_at <= v_now
    then
      update private.ingress_sessions as session
      set state = 'closing',
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes,
          outcome = coalesce(session.outcome,
            case when v_rank > v_policy.max_concurrent_sessions then 'concurrency_tightened' else 'limit_reached' end),
          close_reason = coalesce(session.close_reason,
            case when v_rank > v_policy.max_concurrent_sessions
              then 'newer session closed by tightened concurrency policy'
              else 'session limit reached or invalid cumulative counter' end)
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'close_required'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Only the authenticated sandbox relay extends a live lab. Recheck the
    -- threshold under the instance lock so retries and concurrent connections
    -- cannot stack extensions. The original authorization time anchors the cap.
    -- Managed instances receive an immutable deadline at launch. Only
    -- renewable profile tickets can request a longer teaching session.
    if v_side = 'worker' and v_session.ticket_generation is not null
      and v_instance.expires_at < v_now + interval '5 minutes' then
      select least(
        v_instance.expires_at + interval '15 minutes',
        v_instance.authorized_at + pg_catalog.make_interval(secs => capacity.max_absolute_lifetime_seconds),
        private.effective_task_deadline(
          v_instance.task_id, v_instance.offering_id, v_instance.profile_id
        )
      ) into v_extended_expiry
      from private.task_instance_capacity as capacity
      where capacity.capacity_key;
      if v_extended_expiry > v_instance.expires_at then
        update private.task_instances as instance
        set expires_at = v_extended_expiry
        where instance.instance_id = v_instance.instance_id
        returning instance.* into v_instance;
      end if;
    end if;

    if v_side = 'ingress' then
      update private.ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_lease_expires_at = least(
            v_now + interval '30 seconds', v_session.hard_deadline_at, v_instance.expires_at
          ),
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes
      where session.session_id = v_session_id
      returning session.ingress_lease_expires_at into lease_expires_at;
    else
      update private.ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_lease_expires_at = least(
            v_now + interval '30 seconds', v_session.hard_deadline_at, v_instance.expires_at
          ),
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes
      where session.session_id = v_session_id
      returning session.worker_lease_expires_at into lease_expires_at;
    end if;
    return query select v_session_id, true, 'renewed'::text, lease_expires_at,
      v_session.hard_deadline_at, v_session.idle_timeout_seconds::integer,
      v_session.max_input_bytes, v_session.max_output_bytes;
  end loop;
end
$function$;

CREATE OR REPLACE FUNCTION private.reserve_ingress_connection (
  p_token_digest         bytea,
  p_session_id           uuid,
  p_process_generation   uuid,
  p_expected_instance_id uuid
)
  RETURNS TABLE (
    admitted             boolean,
    result_code          text,
    retry_at             timestamp with time zone,
    session_id           uuid,
    endpoint_id          uuid,
    endpoint_generation  uuid,
    unix_socket_path     text,
    expected_peer_uid    bigint,
    hard_deadline_at     timestamp with time zone,
    idle_timeout_seconds integer,
    max_input_bytes      bigint,
    max_output_bytes     bigint,
    policy_revision      integer
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz;
  v_ingress private.ingress_hosts%rowtype;
  v_profile_id uuid;
  v_ticket_generation integer;
  v_grant private.managed_ingress_grants%rowtype;
  v_instance private.task_instances%rowtype;
  v_task private.tasks%rowtype;
  v_policy private.task_ingress_policies%rowtype;
  v_endpoint private.worker_ingress_endpoints%rowtype;
  v_account private.task_ingress_accounting%rowtype;
  v_old_policy private.task_ingress_policies%rowtype;
  v_existing private.ingress_sessions%rowtype;
  v_active_count bigint;
  v_hour_count bigint;
  v_hour_retry timestamptz;
  v_rate_retry timestamptz;
  v_cooldown_seconds integer;
  v_elapsed_seconds numeric;
  v_hard_deadline timestamptz;
begin
  if p_token_digest is null or octet_length(p_token_digest) <> 32
    or p_session_id is null or p_process_generation is null
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_admission_request';
  end if;

  select host.* into v_ingress
  from private.ingress_hosts as host
  where host.ingress_host_id = private.current_ingress_host_id();
  if not found or v_ingress.status <> 'active' then
    raise sqlstate 'PT403' using message = 'ingress_host_not_active';
  end if;
  if v_ingress.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'ingress_process_fenced';
  end if;

  -- These first reads discover the participant to lock. They establish no
  -- authority; every value is re-read after the participant is locked.
  if p_expected_instance_id is not null then
    select managed.profile_id into v_profile_id from private.managed_ingress_grants as managed
    where managed.token_digest = p_token_digest and managed.instance_id = p_expected_instance_id
      and managed.issuer_id is not null and managed.expires_at > clock_timestamp();
  else
    select ticket.profile_id into v_profile_id from private.ingress_tickets as ticket
    where ticket.token_digest = p_token_digest and ticket.revoked_at is null
      and not exists (
        select 1 from private.managed_participants as managed where managed.profile_id = ticket.profile_id
      );
  end if;
  if not found then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.profile_id = v_profile_id and instance.state = 'ready'
    and (p_expected_instance_id is null or instance.instance_id = p_expected_instance_id);
  if not found then
    admitted := false; result_code := 'backend_unavailable'; return next; return;
  end if;

  perform private.lock_participant(v_instance.offering_id, v_profile_id);
  if p_expected_instance_id is not null then
    select managed.* into v_grant from private.managed_ingress_grants as managed
    where managed.token_digest = p_token_digest and managed.profile_id = v_profile_id
      and managed.instance_id = p_expected_instance_id and managed.issuer_id is not null
      and managed.expires_at > clock_timestamp()
    for share;
  else
    select ticket.generation into v_ticket_generation from private.ingress_tickets as ticket
    where ticket.profile_id = v_profile_id and ticket.token_digest = p_token_digest
      and ticket.revoked_at is null
    for update;
  end if;
  if not found then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.instance_id = v_instance.instance_id
    and instance.profile_id = v_profile_id and instance.state = 'ready'
  for update;
  v_now := clock_timestamp();
  if not found or v_instance.expires_at <= v_now then
    admitted := false; result_code := 'backend_unavailable'; return next; return;
  end if;

  select task.* into strict v_task
  from private.tasks as task
  where task.id = v_instance.task_id
    and task.offering_id = v_instance.offering_id;
  if not private.task_execution_eligible(
    v_profile_id, v_task.id, v_task.offering_id, v_now
  ) then
    admitted := false; result_code := 'access_closed'; return next; return;
  end if;
  select policy.* into v_policy
  from private.task_ingress_policies as policy
  where policy.task_id = v_task.id
    and policy.revision = v_task.ingress_policy_revision;
  if not found or not v_policy.enabled then
    admitted := false; result_code := 'ingress_disabled'; return next; return;
  end if;

  -- A routable local endpoint is required before accounting is touched.
  select endpoint.* into v_endpoint
  from private.worker_ingress_endpoints as endpoint
  join private.ingress_allowed_worker_endpoints as allowed
    on allowed.endpoint_id = endpoint.endpoint_id
   and allowed.ingress_host_id = v_ingress.ingress_host_id
  join private.worker_hosts as worker
    on worker.worker_host_id = endpoint.worker_host_id
  where endpoint.worker_host_id = v_instance.worker_host_id
    and endpoint.enabled
    and endpoint.transport = 'local_unix'
    and worker.worker_kind = 'instance_worker'
    and worker.status = 'active'
    and worker.offering_id = v_instance.offering_id;
  if not found then
    admitted := false; result_code := 'route_unavailable'; return next; return;
  end if;

  select session.* into v_existing
  from private.ingress_sessions as session
  where session.session_id = p_session_id
  for update;
  if found then
    if v_existing.profile_id <> v_profile_id
      or v_existing.ticket_generation is distinct from v_ticket_generation
      or v_existing.managed_ticket_digest is distinct from v_grant.token_digest
      or v_existing.instance_id <> v_instance.instance_id
      or v_existing.ingress_host_id <> v_ingress.ingress_host_id
      or v_existing.ingress_process_generation <> p_process_generation
    then
      admitted := false; result_code := 'connection_id_conflict'; return next; return;
    end if;
    return query select v_existing.state in ('reserved', 'active'),
      case when v_existing.state in ('reserved', 'active') then 'admitted' else 'session_closed' end,
      null::timestamptz, v_existing.session_id, v_existing.endpoint_id,
      v_existing.endpoint_generation, v_endpoint.unix_socket_path, v_endpoint.expected_peer_uid::bigint,
      v_existing.hard_deadline_at, v_existing.idle_timeout_seconds::integer,
      v_existing.max_input_bytes, v_existing.max_output_bytes,
      v_existing.policy_revision::integer;
    return;
  end if;

  perform private.reap_ingress_sessions(
    v_profile_id, v_task.id, v_now
  );
  insert into private.task_ingress_accounting (
    profile_id, task_id, applied_revision, bucket_tokens, bucket_updated_at
  ) values (
    v_profile_id, v_task.id, v_policy.revision,
    v_policy.bucket_capacity, v_now
  ) on conflict (profile_id, task_id) do nothing;
  select accounting.* into strict v_account
  from private.task_ingress_accounting as accounting
  where accounting.profile_id = v_profile_id
    and accounting.task_id = v_task.id
  for update;

  select policy.* into strict v_old_policy
  from private.task_ingress_policies as policy
  where policy.task_id = v_account.task_id
    and policy.revision = v_account.applied_revision;
  v_elapsed_seconds := greatest(
    0::numeric,
    extract(epoch from v_now - v_account.bucket_updated_at)
  );
  v_account.bucket_tokens := least(
    v_old_policy.bucket_capacity::numeric,
    v_account.bucket_tokens
      + (v_elapsed_seconds * v_old_policy.refill_tokens::numeric
        / v_old_policy.refill_period_seconds::numeric)
  );
  -- A larger new capacity never manufactures credit; a smaller one clamps it.
  v_account.bucket_tokens := least(v_account.bucket_tokens, v_policy.bucket_capacity::numeric);
  v_account.bucket_updated_at := v_now;
  v_account.applied_revision := v_policy.revision;

  if v_account.restriction_until is not null and v_account.restriction_until > v_now then
    update private.task_ingress_accounting as accounting
    set bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        applied_revision = v_account.applied_revision
    where accounting.profile_id = v_account.profile_id
      and accounting.task_id = v_account.task_id;
    return query select false, 'admission_restricted'::text, v_account.restriction_until,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  select count(*) into v_active_count
  from private.ingress_sessions as session
  where session.profile_id = v_profile_id
    and session.task_id = v_task.id
    and session.state in ('reserved', 'active', 'closing')
    and not (
      (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= v_now)
      and (
        session.worker_closed_at is not null
        or session.worker_lease_expires_at is null
        or session.worker_lease_expires_at <= v_now
      )
    );
  if v_active_count >= v_policy.max_concurrent_sessions then
    update private.task_ingress_accounting as accounting
    set bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        applied_revision = v_account.applied_revision
    where accounting.profile_id = v_account.profile_id
      and accounting.task_id = v_account.task_id;
    return query select false, 'session_limit'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  select count(*), min(session.admitted_at) + interval '1 hour'
  into v_hour_count, v_hour_retry
  from private.ingress_sessions as session
  where session.profile_id = v_profile_id
    and session.task_id = v_task.id
    and session.admitted_at > v_now - interval '1 hour';

  if v_account.bucket_tokens < 1 or v_hour_count >= v_policy.rolling_hour_limit then
    if v_account.last_violation_at is null
      or v_account.last_violation_at + pg_catalog.make_interval(secs => v_policy.strike_decay_seconds) <= v_now
    then
      v_account.strikes := 0;
    end if;
    v_account.strikes := v_account.strikes + 1;
    v_cooldown_seconds := case
      when v_account.strikes = 1 then v_policy.cooldown_initial_seconds
      when v_account.strikes = 2 then v_policy.cooldown_second_seconds
      else v_policy.cooldown_max_seconds
    end;
    if v_account.bucket_tokens < 1 then
      v_rate_retry := v_now + pg_catalog.make_interval(
        secs => ceil(
          (1 - v_account.bucket_tokens)
          * v_policy.refill_period_seconds::numeric
          / v_policy.refill_tokens::numeric
        )::integer
      );
    end if;
    v_account.restriction_started_at := v_now;
    v_account.restriction_until := greatest(
      v_now + pg_catalog.make_interval(secs => v_cooldown_seconds),
      coalesce(v_rate_retry, v_now),
      case when v_hour_count >= v_policy.rolling_hour_limit then v_hour_retry else v_now end
    );
    v_account.last_violation_at := v_now;
    update private.task_ingress_accounting as accounting
    set applied_revision = v_account.applied_revision,
        bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        strikes = v_account.strikes,
        last_violation_at = v_account.last_violation_at,
        restriction_started_at = v_account.restriction_started_at,
        restriction_until = v_account.restriction_until
    where accounting.profile_id = v_account.profile_id
      and accounting.task_id = v_account.task_id;
    return query select false, 'admission_restricted'::text, v_account.restriction_until,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  v_account.bucket_tokens := v_account.bucket_tokens - 1;
  update private.task_ingress_accounting as accounting
  set applied_revision = v_account.applied_revision,
      bucket_tokens = v_account.bucket_tokens,
      bucket_updated_at = v_account.bucket_updated_at,
      restriction_started_at = null,
      restriction_until = null
  where accounting.profile_id = v_account.profile_id
    and accounting.task_id = v_account.task_id;

  -- A session lasts its policy duration. The task deadline is enforced
  -- live instead: the lab never outlives it, leases never outlive the lab, and
  -- every renewal rechecks eligibility. An extension thus reaches live sessions;
  -- a deadline moved earlier ends them at their next renewal, within one lease.
  -- A reusable managed ticket can span many requests. Bound each relay to
  -- the revocation window even if the next lease renewal would happen later.
  v_hard_deadline := least(v_now + pg_catalog.make_interval(secs => v_policy.session_duration_seconds),
                           v_grant.expires_at,
                           case when p_expected_instance_id is not null then v_now + interval '5 seconds' end);
  if v_hard_deadline <= clock_timestamp() then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  insert into private.ingress_sessions (
    session_id, profile_id, task_id, offering_id, ticket_generation, managed_ticket_digest,
    instance_id, instance_incarnation, generation_id, ingress_host_id, ingress_process_generation,
    worker_host_id, endpoint_id, endpoint_generation, policy_revision,
    admitted_at, hard_deadline_at, idle_timeout_seconds,
    max_input_bytes, max_output_bytes, ingress_lease_expires_at
  ) values (
    p_session_id, v_profile_id, v_task.id, v_task.offering_id,
    v_ticket_generation, v_grant.token_digest, v_instance.instance_id, v_instance.instance_incarnation,
    v_instance.generation_id,
    v_ingress.ingress_host_id, p_process_generation, v_instance.worker_host_id,
    v_endpoint.endpoint_id, v_endpoint.endpoint_generation, v_policy.revision,
    v_now, v_hard_deadline, v_policy.idle_timeout_seconds,
    v_policy.max_input_bytes, v_policy.max_output_bytes,
    least(v_now + interval '30 seconds', v_hard_deadline, v_instance.expires_at)
  );

  return query select true, 'admitted'::text, null::timestamptz,
    p_session_id, v_endpoint.endpoint_id, v_endpoint.endpoint_generation,
    v_endpoint.unix_socket_path, v_endpoint.expected_peer_uid::bigint, v_hard_deadline,
    v_policy.idle_timeout_seconds::integer, v_policy.max_input_bytes,
    v_policy.max_output_bytes, v_policy.revision::integer;
end
$function$;

CREATE OR REPLACE FUNCTION private.admit_ingress_connection (
  p_token_digest       bytea,
  p_session_id         uuid,
  p_process_generation uuid
)
  RETURNS TABLE (
    admitted             boolean,
    result_code          text,
    retry_at             timestamp with time zone,
    session_id           uuid,
    endpoint_id          uuid,
    endpoint_generation  uuid,
    unix_socket_path     text,
    expected_peer_uid    bigint,
    hard_deadline_at     timestamp with time zone,
    idle_timeout_seconds integer,
    max_input_bytes      bigint,
    max_output_bytes     bigint,
    policy_revision      integer
  )
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT reserve_ingress_connection.admitted,
     reserve_ingress_connection.result_code,
     reserve_ingress_connection.retry_at,
     reserve_ingress_connection.session_id,
     reserve_ingress_connection.endpoint_id,
     reserve_ingress_connection.endpoint_generation,
     reserve_ingress_connection.unix_socket_path,
     reserve_ingress_connection.expected_peer_uid,
     reserve_ingress_connection.hard_deadline_at,
     reserve_ingress_connection.idle_timeout_seconds,
     reserve_ingress_connection.max_input_bytes,
     reserve_ingress_connection.max_output_bytes,
     reserve_ingress_connection.policy_revision
    FROM
      private.reserve_ingress_connection(admit_ingress_connection.p_token_digest, admit_ingress_connection.p_session_id, admit_ingress_connection.p_process_generation, NULL::uuid)
      reserve_ingress_connection(admitted, result_code, retry_at, session_id, endpoint_id, endpoint_generation, unix_socket_path, expected_peer_uid, hard_deadline_at,
      idle_timeout_seconds, max_input_bytes, max_output_bytes, policy_revision);
END;

ALTER FUNCTION "private"."admit_ingress_connection"(bytea, uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."reserve_ingress_connection"(bytea, uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_ticket_check" CHECK (((ticket_generation IS NULL) OR (managed_ticket_digest IS NULL)));

ALTER TABLE "private"."managed_ingress_grants"
  ADD CONSTRAINT "managed_ingress_grants_issuer_id_profile_id_key" UNIQUE (issuer_id, profile_id);

CREATE TRIGGER range_keys_revoke_ingress_tickets
  AFTER UPDATE OF revoked_at, expires_at ON private.range_keys
  FOR EACH ROW
  WHEN (((new.revoked_at IS NOT NULL) OR (new.expires_at < old.expires_at)))
  EXECUTE FUNCTION private.range_revoke_ingress_tickets();

REVOKE ALL ON FUNCTION "private"."admit_ingress_connection"(bytea, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."admit_ingress_connection"(bytea, uuid, uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "private"."admit_managed_ingress_connection"(bytea, uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."admit_managed_ingress_connection"(bytea, uuid, uuid, uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "private"."ingress_credential_valid"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."issue_managed_ingress_ticket"(uuid, uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_http_task"(text, text, integer, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_issue_ingress_ticket"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_issue_ingress_ticket"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_revoke_ingress_tickets"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_runtime_policy"(integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_http_task"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_manifest"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reserve_ingress_connection"(bytea, uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON TABLE "private"."managed_ingress_grants" FROM "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."managed_ingress_grants" TO "ainigma_function_owner";

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_contract_check" CHECK ((private.range_valid_manifest(task, (image_digest)::text) IS TRUE));

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_policy_check" CHECK (
CASE
    WHEN ((policy ->> 'ticket_ttl_seconds'::text) ~ '^[0-9]{1,4}$'::text) THEN
      ((((policy ->> 'ticket_ttl_seconds'::text))::integer >= 1) AND (((policy ->> 'ticket_ttl_seconds'::text))::integer <= 3600) AND (policy =
      private.range_runtime_policy(((policy ->> 'ticket_ttl_seconds'::text))::integer)))
    WHEN ((jsonb_typeof((policy -> 'description'::text)) = 'string'::text) AND (jsonb_typeof((policy -> 'difficulty'::text)) = 'string'::text)) THEN
      (((policy - 'description'::text) - 'difficulty'::text) = (private.range_runtime_policy(300) - 'ticket_ttl_seconds'::text))
    ELSE false
END);
