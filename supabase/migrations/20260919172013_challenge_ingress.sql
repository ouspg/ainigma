SET local check_function_bodies = off;

DROP FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text);

CREATE TABLE "private"."assignment_ingress_accounting" (
  "profile_id"             uuid                        NOT NULL,
  "assignment_id"          uuid                        NOT NULL,
  "applied_revision"       private.positive_integer    NOT NULL,
  "bucket_tokens"          numeric                     NOT NULL,
  "bucket_updated_at"      timestamp with time zone    NOT NULL,
  "strikes"                private.nonnegative_integer NOT NULL DEFAULT 0,
  "last_violation_at"      timestamp with time zone,
  "restriction_started_at" timestamp with time zone,
  "restriction_until"      timestamp with time zone,
  "updated_at"             timestamp with time zone    NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_ingress_accounting_bucket_check" CHECK ((bucket_tokens >= (0)::numeric)),
  CONSTRAINT "assignment_ingress_accounting_pkey" PRIMARY KEY (profile_id, assignment_id),
  CONSTRAINT "assignment_ingress_accounting_restriction_check" CHECK ((((restriction_started_at IS NULL) AND (restriction_until IS NULL)) OR ((restriction_started_at IS
    NOT NULL) AND (restriction_until IS NOT NULL) AND (restriction_until > restriction_started_at))))
);

ALTER TABLE "private"."assignment_ingress_accounting"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_ingress_accounting"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_ingress_policies" (
  "assignment_id"            uuid                     NOT NULL,
  "revision"                 private.positive_integer NOT NULL,
  "enabled"                  boolean                  NOT NULL,
  "max_concurrent_sessions"  private.positive_integer NOT NULL,
  "refill_tokens"            private.positive_integer NOT NULL,
  "refill_period_seconds"    private.positive_integer NOT NULL,
  "bucket_capacity"          private.positive_integer NOT NULL,
  "rolling_hour_limit"       private.positive_integer NOT NULL,
  "session_duration_seconds" private.positive_integer NOT NULL,
  "idle_timeout_seconds"     private.positive_integer NOT NULL,
  "max_input_bytes"          bigint                   NOT NULL,
  "max_output_bytes"         bigint                   NOT NULL,
  "cooldown_initial_seconds" private.positive_integer NOT NULL,
  "cooldown_second_seconds"  private.positive_integer NOT NULL,
  "cooldown_max_seconds"     private.positive_integer NOT NULL,
  "strike_decay_seconds"     private.positive_integer NOT NULL,
  "published_at"             timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_ingress_policies_limits_check"
    CHECK
    (((((max_concurrent_sessions)::integer >= 1) AND ((max_concurrent_sessions)::integer <= 16)) AND (((refill_tokens)::integer >= 1) AND ((refill_tokens)::integer <= 60)) AND
    (((refill_period_seconds)::integer >= 1) AND ((refill_period_seconds)::integer <= 3600)) AND (((bucket_capacity)::integer >= 1) AND ((bucket_capacity)::integer <= 60)) AND
    (((rolling_hour_limit)::integer >= 1) AND ((rolling_hour_limit)::integer <= 1000)) AND
    (((session_duration_seconds)::integer >= 30) AND ((session_duration_seconds)::integer <= 7200)) AND
    (((idle_timeout_seconds)::integer >= 10) AND ((idle_timeout_seconds)::integer <= 1800)) AND ((idle_timeout_seconds)::integer <= (session_duration_seconds)::integer) AND
    ((max_input_bytes >= 1024) AND (max_input_bytes <= 67108864)) AND ((max_output_bytes >= 1024) AND (max_output_bytes <= 268435456)) AND
    (((cooldown_initial_seconds)::integer >= 1) AND ((cooldown_initial_seconds)::integer <= 3600)) AND
    (((cooldown_second_seconds)::integer >= (cooldown_initial_seconds)::integer) AND ((cooldown_second_seconds)::integer <= 7200)) AND
    (((cooldown_max_seconds)::integer >= (cooldown_second_seconds)::integer) AND ((cooldown_max_seconds)::integer <= 86400)) AND
    (((strike_decay_seconds)::integer >= 60) AND ((strike_decay_seconds)::integer <= 86400)))),
  CONSTRAINT "assignment_ingress_policies_pkey" PRIMARY KEY (assignment_id, revision)
);

ALTER TABLE "private"."assignment_ingress_policies"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_ingress_policies"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."challenge_ingress_sessions" (
  "session_id"                 uuid                     NOT NULL,
  "profile_id"                 uuid                     NOT NULL,
  "assignment_id"              uuid                     NOT NULL,
  "course_id"                  uuid                     NOT NULL,
  "credential_generation"      private.positive_integer NOT NULL,
  "instance_id"                uuid                     NOT NULL,
  "instance_incarnation"       uuid                     NOT NULL,
  "generation_id"              uuid                     NOT NULL,
  "service_name"               text                     NOT NULL DEFAULT 'main'::text,
  "ingress_host_id"            uuid                     NOT NULL,
  "ingress_process_generation" uuid                     NOT NULL,
  "worker_host_id"             uuid                     NOT NULL,
  "worker_process_generation"  uuid,
  "endpoint_id"                uuid                     NOT NULL,
  "endpoint_generation"        uuid                     NOT NULL,
  "policy_revision"            private.positive_integer NOT NULL,
  "admitted_at"                timestamp with time zone NOT NULL,
  "activated_at"               timestamp with time zone,
  "hard_deadline_at"           timestamp with time zone NOT NULL,
  "idle_timeout_seconds"       private.positive_integer NOT NULL,
  "max_input_bytes"            bigint                   NOT NULL,
  "max_output_bytes"           bigint                   NOT NULL,
  "ingress_lease_expires_at"   timestamp with time zone NOT NULL,
  "worker_lease_expires_at"    timestamp with time zone,
  "ingress_closed_at"          timestamp with time zone,
  "worker_closed_at"           timestamp with time zone,
  "ingress_input_bytes"        bigint                   NOT NULL DEFAULT 0,
  "ingress_output_bytes"       bigint                   NOT NULL DEFAULT 0,
  "worker_input_bytes"         bigint                   NOT NULL DEFAULT 0,
  "worker_output_bytes"        bigint                   NOT NULL DEFAULT 0,
  "outcome"                    text,
  "close_reason"               text,
  "closed_at"                  timestamp with time zone,
  "updated_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "challenge_ingress_sessions_limits_check"
    CHECK
    (((max_input_bytes > 0) AND (max_output_bytes > 0) AND ((ingress_input_bytes >= 0) AND (ingress_input_bytes <= max_input_bytes)) AND ((ingress_output_bytes >= 0) AND
    (ingress_output_bytes <= max_output_bytes)) AND ((worker_input_bytes >= 0) AND (worker_input_bytes <= max_input_bytes)) AND
    ((worker_output_bytes >= 0) AND (worker_output_bytes <= max_output_bytes)))),
  CONSTRAINT "challenge_ingress_sessions_pkey" PRIMARY KEY (session_id),
  CONSTRAINT "challenge_ingress_sessions_reason_check"
    CHECK
    ((((outcome IS NULL) OR ((outcome = btrim(outcome)) AND ((char_length(outcome) >= 1) AND (char_length(outcome) <= 64)))) AND ((close_reason IS NULL) OR ((close_reason =
    btrim(close_reason)) AND ((char_length(close_reason) >= 1) AND (char_length(close_reason) <= 255)))))),
  CONSTRAINT "challenge_ingress_sessions_service_check" CHECK ((service_name = 'main'::text))
);

ALTER TABLE "private"."challenge_ingress_sessions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."challenge_ingress_sessions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."ingress_allowed_worker_endpoints" (
  "ingress_host_id" uuid                     NOT NULL,
  "endpoint_id"     uuid                     NOT NULL,
  "created_at"      timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "ingress_allowed_worker_endpoints_pkey" PRIMARY KEY (ingress_host_id, endpoint_id)
);

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."ingress_hosts" (
  "ingress_host_id"            uuid                     NOT NULL,
  "database_login_role"        name                     NOT NULL,
  "expected_peer_uid"          bigint                   NOT NULL,
  "host_label"                 text                     NOT NULL,
  "current_process_generation" uuid,
  "last_seen_at"               timestamp with time zone,
  "created_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "ingress_hosts_database_login_role_key" UNIQUE (database_login_role),
  CONSTRAINT "ingress_hosts_label_check" CHECK (((host_label = btrim(host_label)) AND ((char_length(host_label) >= 1) AND (char_length(host_label) <= 128)))),
  CONSTRAINT "ingress_hosts_peer_uid_check" CHECK (((expected_peer_uid >= 0) AND (expected_peer_uid <= '4294967295'::bigint))),
  CONSTRAINT "ingress_hosts_pkey" PRIMARY KEY (ingress_host_id),
  CONSTRAINT "ingress_hosts_role_name_check"
    CHECK
    ((((database_login_role)::text = btrim((database_login_role)::text)) AND ((database_login_role)::text !~ '[[:space:]]'::text) AND ((char_length((database_login_role)::text) >=
    1) AND (char_length((database_login_role)::text) <= 63))))
);

ALTER TABLE "private"."ingress_hosts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."ingress_hosts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."learner_challenge_credentials" (
  "profile_id"   uuid                     NOT NULL,
  "token"        text                     NOT NULL,
  "token_digest" bytea                    NOT NULL,
  "generation"   private.positive_integer NOT NULL DEFAULT 1,
  "revoked_at"   timestamp with time zone,
  "created_at"   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "rotated_at"   timestamp with time zone,
  "updated_at"   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "learner_challenge_credentials_digest_check" CHECK ((octet_length(token_digest) = 32)),
  CONSTRAINT "learner_challenge_credentials_pkey" PRIMARY KEY (profile_id),
  CONSTRAINT "learner_challenge_credentials_rotation_check" CHECK (((((generation)::integer = 1) AND (rotated_at IS NULL)) OR (((generation)::integer > 1) AND (rotated_at IS
    NOT NULL)))),
  CONSTRAINT "learner_challenge_credentials_token_check" CHECK (((char_length(token) = 48) AND (token ~ '^ain1_[A-Za-z0-9_-]{43}$'::text))),
  CONSTRAINT "learner_challenge_credentials_token_digest_key" UNIQUE (token_digest)
);

ALTER TABLE "private"."learner_challenge_credentials"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."learner_challenge_credentials"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."worker_ingress_endpoints" (
  "endpoint_id"          uuid                     NOT NULL,
  "worker_host_id"       uuid                     NOT NULL,
  "endpoint_generation"  uuid                     NOT NULL,
  "enabled"              boolean                  NOT NULL DEFAULT false,
  "unix_socket_path"     text,
  "expected_peer_uid"    bigint,
  "remote_host"          text,
  "remote_port"          integer,
  "remote_peer_identity" text,
  "created_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "worker_ingress_endpoints_pkey" PRIMARY KEY (endpoint_id),
  CONSTRAINT "worker_ingress_endpoints_worker_generation_unique" UNIQUE (worker_host_id, endpoint_generation)
);

ALTER TABLE "private"."worker_ingress_endpoints"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_ingress_endpoints"
  FORCE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignments"
  ADD COLUMN "ingress_policy_revision" private.positive_integer;

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "course_id" uuid;

CREATE TYPE "private"."challenge_ingress_session_state" AS ENUM (
  'reserved',
  'active',
  'closing',
  'closed'
);

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD COLUMN "state" private.challenge_ingress_session_state NOT NULL DEFAULT 'reserved'::private.challenge_ingress_session_state;

CREATE TYPE "private"."ingress_host_status" AS ENUM (
  'active',
  'draining',
  'disabled'
);

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "status" private.ingress_host_status NOT NULL DEFAULT 'active'::private.ingress_host_status;

CREATE TYPE "private"."ingress_transport_kind" AS ENUM (
  'local_unix',
  'remote_mtls'
);

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "transport" private.ingress_transport_kind NOT NULL;

CREATE OR REPLACE FUNCTION private.admit_challenge_connection (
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
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz;
  v_ingress private.ingress_hosts%rowtype;
  v_credential private.learner_challenge_credentials%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_assignment private.assignments%rowtype;
  v_policy private.assignment_ingress_policies%rowtype;
  v_endpoint private.worker_ingress_endpoints%rowtype;
  v_account private.assignment_ingress_accounting%rowtype;
  v_old_policy private.assignment_ingress_policies%rowtype;
  v_existing private.challenge_ingress_sessions%rowtype;
  v_active_count bigint;
  v_hour_count bigint;
  v_hour_retry timestamptz;
  v_rate_retry timestamptz;
  v_cooldown_seconds integer;
  v_elapsed_seconds numeric;
  v_deadline timestamptz;
begin
  if p_token_digest is null or octet_length(p_token_digest) <> 32
    or p_session_id is null or p_process_generation is null
  then
    raise sqlstate 'PT400' using message = 'invalid_challenge_admission_request';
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

  -- These first reads discover the course lock. They establish no authority;
  -- every value is re-read after the course row is locked.
  select credential.* into v_credential
  from private.learner_challenge_credentials as credential
  where credential.token_digest = p_token_digest
    and credential.revoked_at is null;
  if not found then
    return query select false, 'invalid_ticket'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;
  select instance.* into v_instance
  from private.assignment_vm_instances as instance
  where instance.profile_id = v_credential.profile_id
    and instance.state = 'ready';
  if not found then
    return query select false, 'backend_unavailable'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;

  perform 1 from public.courses as course
  where course.id = v_instance.course_id for update;
  v_now := clock_timestamp();
  select credential.* into v_credential
  from private.learner_challenge_credentials as credential
  where credential.profile_id = v_credential.profile_id
    and credential.token_digest = p_token_digest
    and credential.revoked_at is null
  for update;
  if not found then
    return query select false, 'invalid_ticket'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;
  select instance.* into v_instance
  from private.assignment_vm_instances as instance
  where instance.profile_id = v_credential.profile_id
    and instance.state = 'ready'
  for update;
  if not found or v_instance.expires_at <= v_now then
    return query select false, 'backend_unavailable'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;

  select assignment.* into strict v_assignment
  from private.assignments as assignment
  where assignment.id = v_instance.assignment_id
    and assignment.course_id = v_instance.course_id
  for update;
  if not private.challenge_execution_eligible(
    v_credential.profile_id, v_assignment.id, v_assignment.course_id, v_now
  ) then
    return query select false, 'access_closed'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;
  select policy.* into v_policy
  from private.assignment_ingress_policies as policy
  where policy.assignment_id = v_assignment.id
    and policy.revision = v_assignment.ingress_policy_revision;
  if not found or not v_policy.enabled then
    return query select false, 'challenge_disabled'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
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
    and worker.worker_kind = 'vm_worker'
    and worker.status = 'active'
    and worker.course_id = v_instance.course_id;
  if not found then
    return query select false, 'route_unavailable'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;

  select session.* into v_existing
  from private.challenge_ingress_sessions as session
  where session.session_id = p_session_id
  for update;
  if found then
    if v_existing.profile_id <> v_credential.profile_id
      or v_existing.credential_generation <> v_credential.generation
      or v_existing.ingress_host_id <> v_ingress.ingress_host_id
      or v_existing.ingress_process_generation <> p_process_generation
    then
      return query select false, 'connection_id_conflict'::text, null::timestamptz,
        null::uuid, null::uuid, null::uuid, null::text, null::bigint,
        null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
      return;
    end if;
    return query select v_existing.state in ('reserved', 'active'),
      case when v_existing.state in ('reserved', 'active') then 'admitted' else 'session_closed' end,
      null::timestamptz, v_existing.session_id, v_existing.endpoint_id,
      v_existing.endpoint_generation, v_endpoint.unix_socket_path, v_endpoint.expected_peer_uid,
      v_existing.hard_deadline_at, v_existing.idle_timeout_seconds::integer,
      v_existing.max_input_bytes, v_existing.max_output_bytes,
      v_existing.policy_revision::integer;
    return;
  end if;

  perform private.reap_challenge_ingress_sessions(
    v_credential.profile_id, v_assignment.id, v_now
  );
  insert into private.assignment_ingress_accounting (
    profile_id, assignment_id, applied_revision, bucket_tokens, bucket_updated_at
  ) values (
    v_credential.profile_id, v_assignment.id, v_policy.revision,
    v_policy.bucket_capacity, v_now
  ) on conflict (profile_id, assignment_id) do nothing;
  select accounting.* into strict v_account
  from private.assignment_ingress_accounting as accounting
  where accounting.profile_id = v_credential.profile_id
    and accounting.assignment_id = v_assignment.id
  for update;

  select policy.* into strict v_old_policy
  from private.assignment_ingress_policies as policy
  where policy.assignment_id = v_account.assignment_id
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
    update private.assignment_ingress_accounting as accounting
    set bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        applied_revision = v_account.applied_revision
    where accounting.profile_id = v_account.profile_id
      and accounting.assignment_id = v_account.assignment_id;
    return query select false, 'admission_restricted'::text, v_account.restriction_until,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  select count(*) into v_active_count
  from private.challenge_ingress_sessions as session
  where session.profile_id = v_credential.profile_id
    and session.assignment_id = v_assignment.id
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
    update private.assignment_ingress_accounting as accounting
    set bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        applied_revision = v_account.applied_revision
    where accounting.profile_id = v_account.profile_id
      and accounting.assignment_id = v_account.assignment_id;
    return query select false, 'session_limit'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  select count(*), min(session.admitted_at) + interval '1 hour'
  into v_hour_count, v_hour_retry
  from private.challenge_ingress_sessions as session
  where session.profile_id = v_credential.profile_id
    and session.assignment_id = v_assignment.id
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
    update private.assignment_ingress_accounting as accounting
    set applied_revision = v_account.applied_revision,
        bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        strikes = v_account.strikes,
        last_violation_at = v_account.last_violation_at,
        restriction_started_at = v_account.restriction_started_at,
        restriction_until = v_account.restriction_until
    where accounting.profile_id = v_account.profile_id
      and accounting.assignment_id = v_account.assignment_id;
    return query select false, 'admission_restricted'::text, v_account.restriction_until,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  v_account.bucket_tokens := v_account.bucket_tokens - 1;
  update private.assignment_ingress_accounting as accounting
  set applied_revision = v_account.applied_revision,
      bucket_tokens = v_account.bucket_tokens,
      bucket_updated_at = v_account.bucket_updated_at,
      restriction_started_at = null,
      restriction_until = null
  where accounting.profile_id = v_account.profile_id
    and accounting.assignment_id = v_account.assignment_id;

  v_deadline := least(
    v_now + pg_catalog.make_interval(secs => v_policy.session_duration_seconds),
    v_instance.expires_at,
    private.effective_assignment_deadline(v_assignment.id, v_assignment.course_id, v_credential.profile_id)
  );
  insert into private.challenge_ingress_sessions (
    session_id, profile_id, assignment_id, course_id, credential_generation,
    instance_id, instance_incarnation, generation_id, ingress_host_id, ingress_process_generation,
    worker_host_id, endpoint_id, endpoint_generation, policy_revision,
    admitted_at, hard_deadline_at, idle_timeout_seconds,
    max_input_bytes, max_output_bytes, ingress_lease_expires_at
  ) values (
    p_session_id, v_credential.profile_id, v_assignment.id, v_assignment.course_id,
    v_credential.generation, v_instance.instance_id, v_instance.instance_incarnation,
    v_instance.generation_id,
    v_ingress.ingress_host_id, p_process_generation, v_instance.worker_host_id,
    v_endpoint.endpoint_id, v_endpoint.endpoint_generation, v_policy.revision,
    v_now, v_deadline, v_policy.idle_timeout_seconds,
    v_policy.max_input_bytes, v_policy.max_output_bytes,
    least(v_now + interval '30 seconds', v_deadline)
  );

  return query select true, 'admitted'::text, null::timestamptz,
    p_session_id, v_endpoint.endpoint_id, v_endpoint.endpoint_generation,
    v_endpoint.unix_socket_path, v_endpoint.expected_peer_uid, v_deadline,
    v_policy.idle_timeout_seconds::integer, v_policy.max_input_bytes,
    v_policy.max_output_bytes, v_policy.revision::integer;
end
$function$;

ALTER FUNCTION "private"."admit_challenge_connection"(bytea, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.backfill_assignment_ingress_policies (
  p_after_assignment_id uuid    DEFAULT NULL::uuid,
  p_limit               integer DEFAULT 500
)
  RETURNS TABLE (
    processed          integer,
    last_assignment_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_assignment_id uuid;
  v_processed integer := 0;
  v_last uuid;
begin
  if p_limit is null or p_limit not between 1 and 1000 then
    raise sqlstate 'PT400' using message = 'invalid_backfill_limit';
  end if;
  for v_assignment_id in
    select assignment.id from private.assignments as assignment
    where assignment.ingress_policy_revision is null
      and (p_after_assignment_id is null or assignment.id > p_after_assignment_id)
    order by assignment.id limit p_limit
  loop
    perform private.publish_assignment_ingress_policy(v_assignment_id, '{}'::jsonb);
    v_processed := v_processed + 1;
    v_last := v_assignment_id;
  end loop;
  return query select v_processed, v_last;
end
$function$;

ALTER FUNCTION "private"."backfill_assignment_ingress_policies"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.backfill_learner_challenge_credentials (
  p_after_profile_id uuid    DEFAULT NULL::uuid,
  p_limit            integer DEFAULT 500
)
  RETURNS TABLE (
    processed       integer,
    last_profile_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_processed integer := 0;
  v_last uuid;
begin
  if p_limit is null or p_limit not between 1 and 1000 then
    raise sqlstate 'PT400' using message = 'invalid_backfill_limit';
  end if;
  for v_profile_id in
    select distinct membership.profile_id
    from public.course_memberships as membership
    where membership.role = 'learner'
      and membership.status = 'active'
      and (p_after_profile_id is null or membership.profile_id > p_after_profile_id)
    order by membership.profile_id
    limit p_limit
  loop
    perform private.ensure_learner_challenge_credential(v_profile_id);
    v_processed := v_processed + 1;
    v_last := v_profile_id;
  end loop;
  return query select v_processed, v_last;
end
$function$;

ALTER FUNCTION "private"."backfill_learner_challenge_credentials"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.bind_ingress_worker_endpoint (
  p_ingress_host_id uuid,
  p_endpoint_id     uuid
)
  RETURNS void
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  insert into private.ingress_allowed_worker_endpoints (ingress_host_id, endpoint_id)
  values (p_ingress_host_id, p_endpoint_id)
  on conflict (ingress_host_id, endpoint_id) do nothing
$function$;

ALTER FUNCTION "private"."bind_ingress_worker_endpoint"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.bind_vm_worker_offering (
  p_worker_host_id uuid,
  p_course_id      uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker private.worker_hosts%rowtype;
begin
  if p_worker_host_id is null or p_course_id is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if not exists (select 1 from public.courses as course where course.id = p_course_id) then
    raise sqlstate 'PT404' using message = 'worker_offering_not_found';
  end if;

  select host.*
  into v_worker
  from private.worker_hosts as host
  where host.worker_host_id = p_worker_host_id
  for update;

  if not found or v_worker.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT404' using message = 'vm_worker_not_found';
  end if;

  if v_worker.course_id = p_course_id then
    return v_worker.worker_host_id;
  end if;

  if v_worker.course_id is not null then
    raise sqlstate 'PT409' using message = 'worker_offering_binding_conflict';
  end if;

  if exists (
    select 1
    from private.assignment_vm_instances as instance
    where instance.worker_host_id = p_worker_host_id
      and instance.course_id <> p_course_id
  ) then
    raise sqlstate 'PT409' using message = 'worker_owned_instance_scope_conflict';
  end if;

  update private.worker_hosts as host
  set course_id = p_course_id
  where host.worker_host_id = p_worker_host_id;

  return p_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."bind_vm_worker_offering"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.challenge_execution_eligible (
  p_profile_id    uuid,
  p_assignment_id uuid,
  p_course_id     uuid,
  p_now           timestamp with time zone DEFAULT clock_timestamp()
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select exists (
    select 1
    from private.assignments as assignment
    join public.courses as course
      on course.id = assignment.course_id
    join public.course_memberships as membership
      on membership.course_id = assignment.course_id
     and membership.profile_id = p_profile_id
     and membership.role = 'learner'
     and membership.status = 'active'
    where assignment.id = p_assignment_id
      and assignment.course_id = p_course_id
      and assignment.availability = 'enabled'
      and course.status = 'published'
      and private.effective_assignment_deadline(
        assignment.id, assignment.course_id, p_profile_id
      ) > p_now
      and not private.assignment_required_answers_complete(
        assignment.id, p_profile_id
      )
  )
$function$;

ALTER FUNCTION "private"."challenge_execution_eligible"(uuid, uuid, uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_process_generation   uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS TABLE (
    control_operation_id    uuid,
    generation_id           uuid,
    instance_id             uuid,
    instance_incarnation    uuid,
    lease_token             uuid,
    lease_expires_at        timestamp with time zone,
    process_generation      uuid,
    control_kind            text,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid; v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_claim'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  select control.* into v_control from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'vm_control_operation_not_found'; end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.instance_id = v_control.instance_id and instance.instance_incarnation = v_control.instance_incarnation
    and instance.worker_host_id = v_worker_host_id for update;
  if not found then raise sqlstate 'PT403' using message = 'vm_cleanup_host_mismatch'; end if;
  if v_control.status = 'claimed' and v_control.worker_host_id = v_worker_host_id
    and v_control.process_generation = p_process_generation and v_control.lease_expires_at > clock_timestamp()
  then
    return query select v_control.control_operation_id, v_control.generation_id, v_instance.instance_id,
      v_instance.instance_incarnation, v_control.lease_token, v_control.lease_expires_at,
      v_control.process_generation, v_control.control_kind::text, v_control.successor_generation_id;
    return;
  end if;
  if v_control.status not in ('queued', 'claimed')
    or (v_control.status = 'claimed' and v_control.lease_expires_at > clock_timestamp()
      and (v_control.worker_host_id is distinct from v_worker_host_id
        or v_control.process_generation = p_process_generation))
  then raise sqlstate 'PT409' using message = 'vm_cleanup_not_claimable'; end if;
  if v_instance.state = 'ready'
    and v_instance.expires_at > clock_timestamp()
    and private.challenge_execution_eligible(
      v_instance.profile_id, v_instance.assignment_id, v_instance.course_id, clock_timestamp()
    )
  then
    perform private.assignment_queue_delivery(
      'cleanup_vm', v_control.control_operation_id, 'renew',
      least(3600, greatest(1, ceil(extract(epoch from
        least(
          v_instance.expires_at,
          private.effective_assignment_deadline(
            v_instance.assignment_id, v_instance.course_id, v_instance.profile_id
          )
        ) - clock_timestamp()
      ))::integer))
    );
    return;
  end if;
  if v_instance.state not in ('ready', 'cleanup_pending') then
    raise sqlstate 'PT409' using message = 'vm_cleanup_not_claimable';
  end if;
  update private.assignment_vm_control_operations as control
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = gen_random_uuid(), lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = control.attempt_count + 1, claimed_at = clock_timestamp(),
      completed_at = null, cancelled_at = null, terminal_reason = null
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  if v_instance.state = 'ready' then
    update private.assignment_vm_instances as instance
    set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id
      and instance.instance_incarnation = v_instance.instance_incarnation
    returning instance.* into v_instance;
  end if;
  return query select v_control.control_operation_id, v_control.generation_id, v_instance.instance_id,
    v_instance.instance_incarnation, v_control.lease_token, v_control.lease_expires_at,
    v_control.process_generation, v_control.control_kind::text, v_control.successor_generation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.claim_assignment_vm_provision (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    instance_id              uuid,
    operation_id             uuid,
    generation_id            uuid,
    assignment_id            uuid,
    assignment_version       text,
    instance_incarnation     uuid,
    provision_lease_token    uuid,
    provisioning_deadline_at timestamp with time zone,
    expires_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_assignment_version private.assignment_versions%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_capacity private.assignment_vm_capacity%rowtype;
  v_reserved_units bigint;
  v_provisioning_count bigint;
  v_deadline timestamptz;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_lease_token uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_vm_provision_claim'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_operation.operation_kind <> 'provision_vm' then
    raise sqlstate 'PT403' using message = 'vm_provision_operation_required';
  end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.operation_id = v_operation.operation_id for update;

  if found then
    if v_instance.worker_host_id <> v_worker_host_id then
      raise sqlstate 'PT409' using message = 'vm_instance_host_conflict';
    end if;
    if v_instance.state <> 'provisioning' then
      raise sqlstate 'PT409' using message = 'vm_instance_state_conflict';
    end if;
    if v_operation.status = 'claimed' and v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
        v_operation.assignment_id, (select version.assignment_version::text from private.assignment_generations as generation
          join private.assignment_versions as version on version.id = generation.assignment_version_id
          where generation.generation_id = v_operation.generation_id),
        v_instance.instance_incarnation, v_instance.provision_lease_token,
        v_instance.provisioning_deadline_at, v_instance.expires_at;
      return;
    end if;
    if v_operation.status not in ('queued', 'claimed')
      or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
        and (v_operation.worker_host_id is distinct from v_worker_host_id
          or v_operation.process_generation = p_process_generation))
    then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable'; end if;
    v_lease_token := gen_random_uuid();
    update private.assignment_generation_operations as operation
    set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        lease_token = v_lease_token, lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
        attempt_count = operation.attempt_count + 1, claimed_at = clock_timestamp(),
        completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
    where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
    update private.assignment_vm_instances as instance
    set worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        provision_lease_token = v_lease_token
    where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.assignment_id, (select version.assignment_version::text from private.assignment_generations as generation
        join private.assignment_versions as version on version.id = generation.assignment_version_id
        where generation.generation_id = v_operation.generation_id),
      v_instance.instance_incarnation, v_instance.provision_lease_token,
      v_instance.provisioning_deadline_at, v_instance.expires_at;
    return;
  end if;

  if v_operation.status not in ('queued', 'claimed')
    or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
      and (v_operation.worker_host_id is distinct from v_worker_host_id
        or v_operation.process_generation = p_process_generation))
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable'; end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found or v_generation.backend <> 'vm' or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_vm_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'vm_generation_prerequisites_incomplete';
  end if;
  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;
  if exists (select 1 from private.assignment_vm_instances as instance
    where instance.profile_id = v_generation.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending')) then
    raise sqlstate 'PT409' using message = 'learner_vm_instance_exists';
  end if;
  insert into private.assignment_vm_capacity (capacity_key) values (true)
  on conflict (capacity_key) do nothing;
  select capacity.* into v_capacity from private.assignment_vm_capacity as capacity
  where capacity.capacity_key for update;
  select coalesce(sum(instance.resource_units), 0)::bigint,
    coalesce(sum(case when instance.state = 'provisioning' then 1 else 0 end), 0)::bigint
  into v_reserved_units, v_provisioning_count
  from private.assignment_vm_instances as instance
  where instance.state in ('provisioning', 'ready', 'cleanup_pending');
  if v_reserved_units + 1 > v_capacity.global_resource_limit then
    raise sqlstate 'PT409' using message = 'vm_capacity_unavailable';
  end if;
  if v_provisioning_count >= v_capacity.max_concurrent_provisioning then
    raise sqlstate 'PT409' using message = 'vm_provisioning_capacity_unavailable';
  end if;
  v_deadline := private.effective_assignment_deadline(v_generation.assignment_id, v_generation.course_id, v_generation.profile_id);
  if v_deadline is null or v_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_execution_deadline_required';
  end if;
  v_now := clock_timestamp();
  v_expires_at := least(v_now + pg_catalog.make_interval(secs => v_capacity.max_lifetime_seconds),
    v_now + pg_catalog.make_interval(secs => v_capacity.max_absolute_lifetime_seconds), v_deadline);
  if v_expires_at <= v_now then raise sqlstate 'PT409' using message = 'vm_execution_window_closed'; end if;
  select version.* into v_assignment_version from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id;
  if not found then raise sqlstate 'PT409' using message = 'assignment_version_not_found'; end if;
  v_lease_token := gen_random_uuid();
  update private.assignment_generation_operations as operation
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = v_lease_token, lease_expires_at = v_now + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = operation.attempt_count + 1, claimed_at = v_now,
      completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  insert into private.assignment_vm_instances (
    generation_id, profile_id, assignment_id, course_id, operation_id, operation_kind,
    worker_host_id, process_generation, provision_lease_token, state, resource_units,
    authorized_at, provisioning_deadline_at, expires_at
  ) values (
    v_generation.generation_id, v_generation.profile_id, v_generation.assignment_id, v_generation.course_id,
    v_operation.operation_id, v_operation.operation_kind, v_worker_host_id, p_process_generation,
    v_lease_token, 'provisioning', 1, v_now,
    v_now + pg_catalog.make_interval(secs => v_capacity.provisioning_timeout_seconds), v_expires_at
  ) returning * into v_instance;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.assignment_id, v_assignment_version.assignment_version::text,
    v_instance.instance_incarnation, v_instance.provision_lease_token,
    v_instance.provisioning_deadline_at, v_instance.expires_at;
end
$function$;

CREATE OR REPLACE FUNCTION private.claim_next_assignment_work (
  p_process_generation uuid,
  p_operation_kind     text,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    operation_id   uuid,
    operation_kind text,
    claim          jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts%rowtype;
  v_candidate record;
  v_claim jsonb;
begin
  if p_process_generation is null or p_operation_kind is null
    or p_operation_kind not in ('build_assignment_artifact', 'provision_vm', 'cleanup_vm')
    or not private.valid_worker_lease_seconds(p_lease_seconds) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_delivery_request';
  end if;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  if not found or v_host.status <> 'active'
    or (p_operation_kind = 'build_assignment_artifact' and v_host.worker_kind <> 'artifact_builder')
    or (p_operation_kind <> 'build_assignment_artifact' and v_host.worker_kind <> 'vm_worker') then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  for v_candidate in
    select operation.operation_id as id, operation.course_id, operation.requested_at
    from private.assignment_generation_operations as operation
    join private.assignment_generations as generation using (generation_id)
    where p_operation_kind <> 'cleanup_vm'
      and operation.operation_kind::text = p_operation_kind
      and (operation.status = 'queued' or
        (operation.status = 'claimed' and (
          operation.lease_expires_at <= clock_timestamp()
          -- A new process generation on this *same host* fences its
          -- predecessor.  It may recover that predecessor's operation
          -- immediately; it never steals a live lease from another host.
          or (operation.worker_host_id = v_host.worker_host_id
              and operation.process_generation is distinct from p_process_generation)
        )))
      and generation.slot = 'pending' and generation.status = 'pending'
      and (
        p_operation_kind <> 'provision_vm'
        or generation.course_id = v_host.course_id
      )
      and private.worker_supports_assignment_version(v_host.worker_host_id, generation.assignment_version_id)
    union all
    select control.control_operation_id, control.course_id, control.requested_at
    from private.assignment_vm_control_operations as control
    join private.assignment_vm_instances as instance
      on instance.instance_id = control.instance_id
     and instance.instance_incarnation = control.instance_incarnation
    where p_operation_kind = 'cleanup_vm' and instance.worker_host_id = v_host.worker_host_id
      and (control.status = 'queued' or
        (control.status = 'claimed' and (
          control.lease_expires_at <= clock_timestamp()
          or (control.worker_host_id = v_host.worker_host_id
              and control.process_generation is distinct from p_process_generation)
        )))
    order by requested_at, id
    limit 100
  loop
    begin
      perform 1 from public.courses where id = v_candidate.course_id for update skip locked;
      if not found then continue; end if;
      -- A new process generation has already fenced its predecessor in the
      -- domain rows. Release only that predecessor's PGMQ visibility before
      -- reading, so recovery is immediate instead of waiting for the old
      -- visibility timeout. A lease belonging to another host is never
      -- released here.
      if p_operation_kind = 'cleanup_vm' then
        if exists (
          select 1
          from private.assignment_vm_control_operations as control
          where control.control_operation_id = v_candidate.id
            and control.status = 'claimed'
            and control.worker_host_id = v_host.worker_host_id
            and control.process_generation is distinct from p_process_generation
        ) then
          perform private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'release');
        end if;
      elsif exists (
        select 1
        from private.assignment_generation_operations as operation
        where operation.operation_id = v_candidate.id
          and operation.status = 'claimed'
          and operation.worker_host_id = v_host.worker_host_id
          and operation.process_generation is distinct from p_process_generation
      ) then
        perform private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'release');
      end if;
      if not private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'read', p_lease_seconds) then
        continue;
      end if;
      if p_operation_kind = 'build_assignment_artifact' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_artifact_build(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      elsif p_operation_kind = 'provision_vm' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_vm_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      else
        select to_jsonb(result) into v_claim
        from private.claim_assignment_vm_cleanup(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      end if;
      if v_claim is null then
        continue;
      end if;
      return query select v_candidate.id, p_operation_kind, v_claim;
      return;
    exception when sqlstate 'PT409' or sqlstate 'PT403' then
      -- Capacity/authorization may change between discovery and claim. The
      -- subtransaction rolls back visibility as well as partial reservations.
      continue;
    end;
  end loop;
end
$function$;

CREATE OR REPLACE FUNCTION private.claim_worker_challenge_session (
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
  v_session private.challenge_ingress_sessions%rowtype;
begin
  if p_session_id is null or p_process_generation is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_session_claim';
  end if;
  select host.* into v_worker from private.worker_hosts as host
  where host.worker_host_id = private.current_worker_host_id();
  if not found or v_worker.status <> 'active' or v_worker.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_worker.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  select session.* into v_session
  from private.challenge_ingress_sessions as session
  where session.session_id = p_session_id;
  if not found then
    raise sqlstate 'PT404' using message = 'challenge_session_not_found';
  end if;
  perform 1 from public.courses as course
  where course.id = v_session.course_id for update;
  v_now := clock_timestamp();
  select session.* into strict v_session
  from private.challenge_ingress_sessions as session
  where session.session_id = p_session_id for update;

  if v_session.worker_host_id <> v_worker.worker_host_id
    or v_session.course_id <> v_worker.course_id
  then
    raise sqlstate 'PT403' using message = 'challenge_session_worker_mismatch';
  end if;
  if v_session.state <> 'reserved' then
    return query select false, 'session_not_claimable'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint;
    return;
  end if;
  if v_session.ingress_lease_expires_at <= v_now or v_session.hard_deadline_at <= v_now
    or not private.challenge_execution_eligible(
      v_session.profile_id, v_session.assignment_id, v_session.course_id, v_now
    )
    or not exists (
      select 1 from private.learner_challenge_credentials as credential
      where credential.profile_id = v_session.profile_id
        and credential.generation = v_session.credential_generation
        and credential.revoked_at is null
    )
    or not exists (
      select 1 from private.assignment_vm_instances as instance
      where instance.instance_id = v_session.instance_id
        and instance.instance_incarnation = v_session.instance_incarnation
        and instance.worker_host_id = v_worker.worker_host_id
        and instance.state = 'ready'
        and instance.expires_at > v_now
    )
  then
    update private.challenge_ingress_sessions as session
    set state = 'closing', outcome = 'claim_denied',
        close_reason = 'session authorization changed before backend claim'
    where session.session_id = p_session_id;
    return query select false, 'authorization_expired'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint;
    return;
  end if;

  update private.challenge_ingress_sessions as session
  set state = 'active', activated_at = v_now,
      worker_process_generation = p_process_generation,
      worker_lease_expires_at = least(v_now + interval '30 seconds', session.hard_deadline_at)
  where session.session_id = p_session_id
  returning session.* into v_session;
  return query select true, 'claimed'::text, v_session.instance_id,
    v_session.instance_incarnation, v_session.service_name,
    v_session.hard_deadline_at, v_session.idle_timeout_seconds::integer,
    v_session.max_input_bytes, v_session.max_output_bytes,
    v_session.worker_lease_expires_at,
    (select ingress.expected_peer_uid
     from private.ingress_hosts as ingress
     where ingress.ingress_host_id = v_session.ingress_host_id);
end
$function$;

ALTER FUNCTION "private"."claim_worker_challenge_session"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_archived_offering_execution()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.status <> 'archived' and new.status = 'archived' then
    update private.challenge_ingress_sessions as session
    set state = 'closing', outcome = coalesce(session.outcome, 'offering_archived'),
        close_reason = coalesce(session.close_reason, 'course offering archived')
    where session.course_id = new.id
      and session.state in ('reserved', 'active');
    update private.assignment_vm_instances as instance
    set state = 'cleanup_pending', failure_reason = 'course offering archived'
    where instance.course_id = new.id
      and instance.state in ('provisioning', 'ready');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."close_archived_offering_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_challenge_sessions (
  p_process_generation uuid,
  p_reports            jsonb
)
  RETURNS TABLE (
    session_id uuid,
    state      private.challenge_ingress_session_state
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
  v_report jsonb;
  v_session_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_outcome text;
  v_reason text;
  v_session private.challenge_ingress_sessions%rowtype;
  v_now timestamptz;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_challenge_closure_batch';
  end if;
  v_side := private.current_challenge_relay_side();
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

  for v_report in
    select value from pg_catalog.jsonb_array_elements(p_reports) as report(value)
  loop
    if not private.jsonb_matches_object_shape(
      v_report,
      '{"session_id":"string","input_bytes":"number","output_bytes":"number","outcome":"string","reason":"string"}'::jsonb
    ) or not private.jsonb_is_nonnegative_integer(v_report->'input_bytes')
      or not private.jsonb_is_nonnegative_integer(v_report->'output_bytes')
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_closure_report';
    end if;
    begin
      v_session_id := (v_report->>'session_id')::uuid;
      v_input_bytes := (v_report->>'input_bytes')::bigint;
      v_output_bytes := (v_report->>'output_bytes')::bigint;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise sqlstate 'PT400' using message = 'invalid_challenge_closure_report';
    end;
    v_outcome := v_report->>'outcome';
    v_reason := v_report->>'reason';
    if v_outcome <> btrim(v_outcome) or char_length(v_outcome) not between 1 and 64
      or v_reason <> btrim(v_reason) or char_length(v_reason) not between 1 and 255
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_closure_report';
    end if;

    select session.* into v_session
    from private.challenge_ingress_sessions as session
    where session.session_id = v_session_id for update;
    if not found then
      continue;
    end if;
    if (v_side = 'ingress' and (
        v_session.ingress_host_id <> v_ingress_id
        or v_session.ingress_process_generation <> p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id <> v_worker_id
        or v_session.worker_process_generation is distinct from p_process_generation
      ))
    then
      raise sqlstate 'PT403' using message = 'challenge_session_owner_mismatch';
    end if;
    if v_input_bytes > v_session.max_input_bytes or v_output_bytes > v_session.max_output_bytes
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_cumulative_counters';
    end if;
    v_now := clock_timestamp();
    if v_side = 'ingress' then
      update private.challenge_ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_closed_at = coalesce(session.ingress_closed_at, v_now),
          worker_closed_at = case
            when session.state = 'reserved' then coalesce(session.worker_closed_at, v_now)
            else session.worker_closed_at end,
          state = case
            when session.state = 'reserved'
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then 'closed'::private.challenge_ingress_session_state
            else 'closing'::private.challenge_ingress_session_state end,
          outcome = coalesce(session.outcome, v_outcome),
          close_reason = coalesce(session.close_reason, v_reason),
          closed_at = case
            when session.state = 'reserved'
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then coalesce(session.closed_at, v_now)
            else session.closed_at end
      where session.session_id = v_session_id
      returning session.* into v_session;
    else
      update private.challenge_ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_closed_at = coalesce(session.worker_closed_at, v_now),
          state = case
            when session.ingress_closed_at is not null
              or session.ingress_lease_expires_at <= v_now
            then 'closed'::private.challenge_ingress_session_state
            else 'closing'::private.challenge_ingress_session_state end,
          outcome = coalesce(session.outcome, v_outcome),
          close_reason = coalesce(session.close_reason, v_reason),
          closed_at = case
            when session.ingress_closed_at is not null
              or session.ingress_lease_expires_at <= v_now
            then coalesce(session.closed_at, v_now)
            else session.closed_at end
      where session.session_id = v_session_id
      returning session.* into v_session;
    end if;
    return query select v_session.session_id, v_session.state;
  end loop;
end
$function$;

ALTER FUNCTION "private"."close_challenge_sessions"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_completed_challenge_execution()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.generation_locked_at is null and new.generation_locked_at is not null then
    perform private.end_challenge_assignment_execution(
      new.profile_id, new.assignment_id, 'assignment completed'
    );
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."close_completed_challenge_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_membership_challenge_sessions()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.role = 'learner' and old.status = 'active'
    and (new.role <> 'learner' or new.status <> 'active')
  then
    update private.challenge_ingress_sessions as session
    set state = 'closing', outcome = coalesce(session.outcome, 'membership_revoked'),
        close_reason = coalesce(session.close_reason, 'active learner membership ended')
    where session.profile_id = new.profile_id
      and session.course_id = new.course_id
      and session.state in ('reserved', 'active');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."close_membership_challenge_sessions"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_assignment_vm_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_instance_id           uuid,
  p_instance_incarnation  uuid,
  p_provider_instance_ref text,
  p_connection_protocol   text    DEFAULT NULL::text,
  p_connection_host       text    DEFAULT NULL::text,
  p_connection_port       integer DEFAULT NULL::integer
)
  RETURNS TABLE (
    instance_id           uuid,
    operation_id          uuid,
    generation_id         uuid,
    operation_status      text,
    generation_status     text,
    slot                  text,
    instance_state        text,
    instance_incarnation  uuid,
    expires_at            timestamp with time zone,
    provider_instance_ref text,
    connection_protocol   text,
    connection_host       text,
    connection_port       integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_provider_instance_ref is null
  then raise sqlstate 'PT400' using message = 'vm_provision_completion_required'; end if;
  if p_provider_instance_ref <> btrim(p_provider_instance_ref)
    or char_length(p_provider_instance_ref) not between 1 and 255
    or p_provider_instance_ref ~ '[[:cntrl:]]'
  then raise sqlstate 'PT400' using message = 'invalid_provider_instance_ref'; end if;
  if (p_connection_protocol is null) <> (p_connection_host is null)
    or (p_connection_protocol is null) <> (p_connection_port is null)
    or (p_connection_protocol is not null and (
      p_connection_protocol <> btrim(p_connection_protocol)
      or p_connection_protocol !~ '^[A-Za-z][A-Za-z0-9+.-]*$'
      or p_connection_host <> btrim(p_connection_host)
      or p_connection_host ~ '[[:cntrl:][:space:]]'
      or p_connection_port not between 1 and 65535
    ))
  then raise sqlstate 'PT400' using message = 'invalid_vm_connection_descriptor'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_vm' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'vm_instance_not_found'; end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if v_operation.status = 'completed' then
    if v_instance.provider_instance_ref <> p_provider_instance_ref or v_instance.state <> 'ready'
      or v_instance.connection_protocol is distinct from p_connection_protocol
      or v_instance.connection_host is distinct from p_connection_host
      or v_instance.connection_port is distinct from p_connection_port
    then raise sqlstate 'PT409' using message = 'vm_completion_conflict'; end if;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_generation.slot::text,
      v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
      v_instance.provider_instance_ref, v_instance.connection_protocol,
      v_instance.connection_host, v_instance.connection_port;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning' or v_instance.provision_lease_token <> p_provision_lease_token
    or v_instance.provisioning_deadline_at <= clock_timestamp() or v_instance.expires_at <= clock_timestamp()
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed'; end if;
  if v_generation.backend <> 'vm' or v_generation.slot <> 'pending' or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_vm_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'vm_generation_prerequisites_incomplete';
  end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  if not private.challenge_execution_eligible(
    v_operation.profile_id, v_operation.assignment_id, v_operation.course_id, clock_timestamp()
  ) then
    raise sqlstate 'PT409' using message = 'vm_execution_window_closed';
  end if;
  update private.assignment_vm_instances as instance
  set state = 'ready', provider_instance_ref = p_provider_instance_ref,
      connection_protocol = p_connection_protocol, connection_host = p_connection_host,
      connection_port = p_connection_port, ready_at = clock_timestamp(), failure_reason = null
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_generations as generation
  set slot = null, status = 'superseded', superseded_at = clock_timestamp()
  where generation.profile_id = v_generation.profile_id and generation.assignment_id = v_generation.assignment_id
    and generation.slot = 'current';
  update private.assignment_generations as generation
  set slot = 'current', status = 'ready', ready_at = clock_timestamp()
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.assignment_generation_operations as operation
  set status = 'completed', completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_generation.slot::text,
    v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
    v_instance.provider_instance_ref, v_instance.connection_protocol,
    v_instance.connection_host, v_instance.connection_port;
end
$function$;

CREATE OR REPLACE FUNCTION private.current_challenge_relay_side()
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_is_ingress boolean := pg_catalog.pg_has_role(session_user, 'ainigma_ingress', 'MEMBER');
  v_is_worker boolean := pg_catalog.pg_has_role(session_user, 'ainigma_vm_worker', 'MEMBER');
begin
  if v_is_ingress = v_is_worker then
    raise sqlstate 'PT403' using message = 'challenge_relay_role_required';
  end if;
  return case when v_is_ingress then 'ingress' else 'worker' end;
end
$function$;

ALTER FUNCTION "private"."current_challenge_relay_side"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.current_ingress_host_id()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select host.ingress_host_id
  from private.ingress_hosts as host
  where host.database_login_role = session_user::name
    and host.status <> 'disabled'
$function$;

ALTER FUNCTION "private"."current_ingress_host_id"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.emit_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_delay_seconds        integer DEFAULT 0
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_control private.assignment_vm_control_operations%rowtype;
begin
  if p_control_operation_id is null or p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_delivery';
  end if;
  select control.* into v_control from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found or v_control.status not in ('queued', 'claimed') then return; end if;
  if not private.assignment_queue_delivery('cleanup_vm', v_control.control_operation_id, 'exists') then
    perform private.send_work('cleanup_vm', pg_catalog.jsonb_build_object(
      'queue_message_schema_version', 1,
      'control_operation_id', v_control.control_operation_id,
      'instance_id', v_control.instance_id,
      'instance_incarnation', v_control.instance_incarnation,
      'operation', 'cleanup_vm'
    ), p_delay_seconds);
  elsif p_delay_seconds = 0 and v_control.status = 'queued' then
    perform private.assignment_queue_delivery('cleanup_vm', v_control.control_operation_id, 'release');
  elsif p_delay_seconds > 0 and v_control.status = 'queued' then
    perform private.assignment_queue_delivery(
      'cleanup_vm', v_control.control_operation_id, 'renew',
      least(3600, greatest(1, p_delay_seconds))
    );
  end if;
end
$function$;

CREATE OR REPLACE FUNCTION private.end_challenge_assignment_execution (
  p_profile_id    uuid,
  p_assignment_id uuid,
  p_reason        text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_profile_id is null or p_assignment_id is null or p_reason is null
    or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 255
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_execution_end';
  end if;
  update private.challenge_ingress_sessions as session
  set state = 'closing', outcome = coalesce(session.outcome, 'access_closed'),
      close_reason = coalesce(session.close_reason, p_reason)
  where session.profile_id = p_profile_id
    and session.assignment_id = p_assignment_id
    and session.state in ('reserved', 'active');

  update private.assignment_vm_instances as instance
  set state = 'cleanup_pending', failure_reason = p_reason
  where instance.profile_id = p_profile_id
    and instance.assignment_id = p_assignment_id
    and instance.state in ('provisioning', 'ready');
end
$function$;

ALTER FUNCTION "private"."end_challenge_assignment_execution"(uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.ensure_learner_challenge_credential (
  p_profile_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_ticket record;
  v_generation integer;
begin
  if p_profile_id is null then
    raise sqlstate 'PT400' using message = 'profile_id_required';
  end if;
  if not exists (
    select 1
    from public.course_memberships as membership
    where membership.profile_id = p_profile_id
      and membership.role = 'learner'
      and membership.status = 'active'
  ) then
    raise sqlstate 'PT409' using message = 'active_learner_membership_required';
  end if;

  select generated.* into strict v_ticket
  from private.new_challenge_ticket() as generated;
  insert into private.learner_challenge_credentials (
    profile_id, token, token_digest
  ) values (
    p_profile_id, v_ticket.token, v_ticket.token_digest
  )
  on conflict (profile_id) do nothing
  returning generation into v_generation;

  if v_generation is null then
    select credential.generation into strict v_generation
    from private.learner_challenge_credentials as credential
    where credential.profile_id = p_profile_id;
  end if;
  return v_generation;
end
$function$;

ALTER FUNCTION "private"."ensure_learner_challenge_credential"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.ensure_membership_challenge_credential()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.role = 'learner' and new.status = 'active'
    and (tg_op = 'INSERT' or old.role is distinct from new.role or old.status is distinct from new.status)
  then
    perform private.ensure_learner_challenge_credential(new.profile_id);
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."ensure_membership_challenge_credential"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.fail_assignment_vm_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_instance_id           uuid,
  p_instance_incarnation  uuid,
  p_reason                text
)
  RETURNS TABLE (
    instance_id       uuid,
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    instance_state    text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_reason is null
  then raise sqlstate 'PT400' using message = 'vm_provision_failure_required'; end if;
  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_vm_failure_reason';
  end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_vm' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'vm_instance_not_found'; end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if v_operation.status = 'failed' then
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_instance.state::text;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning'
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed'; end if;
  update private.assignment_vm_instances as instance
  set state = 'cleanup_pending', failure_reason = v_reason
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_generations as generation
  set slot = null, status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.assignment_generation_operations as operation
  set status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_instance.state::text;
end
$function$;

CREATE OR REPLACE FUNCTION private.get_assignment_work_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    input_schema_version integer,
    generation_id        uuid,
    assignment_key       text,
    assignment_version   text,
    backend              text,
    source_ref           text,
    source_digest        text,
    image_ref            text,
    image_digest         text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.assignment_generation_operations%rowtype;
  v_host private.worker_hosts%rowtype;
begin
  perform private.lock_assignment_execution(operation.course_id, operation.profile_id, true)
  from private.assignment_generation_operations as operation where operation.operation_id = p_operation_id;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  select * into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id and operation.status = 'claimed'
    and operation.worker_host_id = v_host.worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_lease_token and operation.lease_expires_at > clock_timestamp()
    and v_host.status = 'active'
    and ((v_host.worker_kind = 'artifact_builder' and operation.operation_kind = 'build_assignment_artifact')
      or (v_host.worker_kind = 'vm_worker' and operation.operation_kind = 'provision_vm'));
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
  return query
  select 1, generation.generation_id, generation.assignment_key::text,
    version.assignment_version::text, generation.backend::text,
    case when v_host.worker_kind = 'artifact_builder' then release.artifact_ref end,
    case when v_host.worker_kind = 'artifact_builder' then release.course_release_digest end,
    case when v_host.worker_kind = 'vm_worker' then artifact.artifact_ref end,
    case when v_host.worker_kind = 'vm_worker' then artifact.artifact_digest end
  from private.assignment_generations as generation
  join private.assignment_versions as version on version.id = generation.assignment_version_id
  join private.course_definition_releases as release on release.id = generation.course_definition_release_id
  left join private.assignment_generation_artifacts as artifact on artifact.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and (
      v_host.worker_kind <> 'vm_worker'
      or generation.course_id = v_host.course_id
    )
    and private.worker_supports_assignment_version(v_host.worker_host_id, version.id);
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
end
$function$;

CREATE OR REPLACE FUNCTION private.initialize_assignment_ingress_policy()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.publish_assignment_ingress_policy(new.id, '{}'::jsonb);
  return new;
end
$function$;

ALTER FUNCTION "private"."initialize_assignment_ingress_policy"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.new_challenge_ticket()
  RETURNS TABLE (
    token        text,
    token_digest bytea
  )
  LANGUAGE sql
  SET search_path TO ''
  AS $function$
  with secret as (
    select extensions.gen_random_bytes(32) as value
  )
  select
    'ain1_' || pg_catalog.translate(
      pg_catalog.rtrim(pg_catalog.encode(secret.value, 'base64'), '='),
      '+/',
      '-_'
    ),
    extensions.digest(secret.value, 'sha256')
  from secret
$function$;

ALTER FUNCTION "private"."new_challenge_ticket"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_assignment_ingress_policy (
  p_assignment_id uuid,
  p_override      jsonb DEFAULT '{}'::jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_override jsonb := coalesce(p_override, '{}'::jsonb);
  v_revision integer;
  v_enabled boolean := true;
  v_max_concurrent integer := 1;
  v_refill_tokens integer := 6;
  v_refill_period integer := 60;
  v_bucket_capacity integer := 3;
  v_hour_limit integer := 60;
  v_duration integer := 300;
  v_idle integer := 120;
  v_input bigint := 1048576;
  v_output bigint := 8388608;
  v_cooldown_initial integer := 30;
  v_cooldown_second integer := 120;
  v_cooldown_max integer := 600;
  v_strike_decay integer := 3600;
begin
  if p_assignment_id is null
    or not private.jsonb_matches_object_shape(
      v_override,
      '{}'::jsonb,
      '{"enabled":"boolean","max_concurrent_sessions":"number","refill_tokens":"number","refill_period_seconds":"number","bucket_capacity":"number","rolling_hour_limit":"number","session_duration_seconds":"number","idle_timeout_seconds":"number","max_input_bytes":"number","max_output_bytes":"number","cooldown_initial_seconds":"number","cooldown_second_seconds":"number","cooldown_max_seconds":"number","strike_decay_seconds":"number"}'::jsonb
    )
    or exists (
      select 1
      from pg_catalog.jsonb_each(v_override) as field(key, value)
      where pg_catalog.jsonb_typeof(field.value) = 'number'
        and not private.jsonb_is_nonnegative_integer(field.value)
    )
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_policy';
  end if;

  begin
    v_enabled := coalesce((v_override->>'enabled')::boolean, v_enabled);
    v_max_concurrent := coalesce((v_override->>'max_concurrent_sessions')::integer, v_max_concurrent);
    v_refill_tokens := coalesce((v_override->>'refill_tokens')::integer, v_refill_tokens);
    v_refill_period := coalesce((v_override->>'refill_period_seconds')::integer, v_refill_period);
    v_bucket_capacity := coalesce((v_override->>'bucket_capacity')::integer, v_bucket_capacity);
    v_hour_limit := coalesce((v_override->>'rolling_hour_limit')::integer, v_hour_limit);
    v_duration := coalesce((v_override->>'session_duration_seconds')::integer, v_duration);
    v_idle := coalesce((v_override->>'idle_timeout_seconds')::integer, v_idle);
    v_input := coalesce((v_override->>'max_input_bytes')::bigint, v_input);
    v_output := coalesce((v_override->>'max_output_bytes')::bigint, v_output);
    v_cooldown_initial := coalesce((v_override->>'cooldown_initial_seconds')::integer, v_cooldown_initial);
    v_cooldown_second := coalesce((v_override->>'cooldown_second_seconds')::integer, v_cooldown_second);
    v_cooldown_max := coalesce((v_override->>'cooldown_max_seconds')::integer, v_cooldown_max);
    v_strike_decay := coalesce((v_override->>'strike_decay_seconds')::integer, v_strike_decay);
  exception when invalid_text_representation or numeric_value_out_of_range then
    raise sqlstate 'PT400' using message = 'invalid_ingress_policy';
  end;

  if v_max_concurrent not between 1 and 16
    or v_refill_tokens not between 1 and 60
    or v_refill_period not between 1 and 3600
    or v_bucket_capacity not between 1 and 60
    or v_hour_limit not between 1 and 1000
    or v_duration not between 30 and 7200
    or v_idle not between 10 and least(1800, v_duration)
    or v_input not between 1024 and 67108864
    or v_output not between 1024 and 268435456
    or v_cooldown_initial not between 1 and 3600
    or v_cooldown_second not between v_cooldown_initial and 7200
    or v_cooldown_max not between v_cooldown_second and 86400
    or v_strike_decay not between 60 and 86400
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_policy';
  end if;

  perform 1 from private.assignments as assignment
  where assignment.id = p_assignment_id for update;
  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  select policy.revision::integer into v_revision
  from private.assignment_ingress_policies as policy
  where policy.assignment_id = p_assignment_id
    and policy.enabled = v_enabled
    and policy.max_concurrent_sessions = v_max_concurrent
    and policy.refill_tokens = v_refill_tokens
    and policy.refill_period_seconds = v_refill_period
    and policy.bucket_capacity = v_bucket_capacity
    and policy.rolling_hour_limit = v_hour_limit
    and policy.session_duration_seconds = v_duration
    and policy.idle_timeout_seconds = v_idle
    and policy.max_input_bytes = v_input
    and policy.max_output_bytes = v_output
    and policy.cooldown_initial_seconds = v_cooldown_initial
    and policy.cooldown_second_seconds = v_cooldown_second
    and policy.cooldown_max_seconds = v_cooldown_max
    and policy.strike_decay_seconds = v_strike_decay
  order by policy.revision desc
  limit 1;

  if v_revision is null then
    select coalesce(max(policy.revision::integer), 0) + 1 into v_revision
    from private.assignment_ingress_policies as policy
    where policy.assignment_id = p_assignment_id;
    insert into private.assignment_ingress_policies (
      assignment_id, revision, enabled, max_concurrent_sessions,
      refill_tokens, refill_period_seconds, bucket_capacity, rolling_hour_limit,
      session_duration_seconds, idle_timeout_seconds, max_input_bytes, max_output_bytes,
      cooldown_initial_seconds, cooldown_second_seconds, cooldown_max_seconds,
      strike_decay_seconds
    ) values (
      p_assignment_id, v_revision, v_enabled, v_max_concurrent,
      v_refill_tokens, v_refill_period, v_bucket_capacity, v_hour_limit,
      v_duration, v_idle, v_input, v_output,
      v_cooldown_initial, v_cooldown_second, v_cooldown_max, v_strike_decay
    );
  end if;

  update private.assignments as assignment
  set ingress_policy_revision = v_revision
  where assignment.id = p_assignment_id
    and assignment.ingress_policy_revision is distinct from v_revision;
  return v_revision;
end
$function$;

ALTER FUNCTION "private"."publish_assignment_ingress_policy"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_assignment_release (
  p_offering_key        text,
  p_release_id          uuid,
  p_assignments         jsonb,
  p_expected_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course public.courses%rowtype;
  v_item jsonb;
  v_part_json jsonb;
  v_part private.assignment_subpart_input;
  v_points private.exact_fraction_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.assignment_capability[];
  v_mapping jsonb := '[]'::jsonb;
  v_offering jsonb := '[]'::jsonb;
  v_count integer;
begin
  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array'
    or p_release_id is null or p_expected_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  if jsonb_array_length(p_assignments) = 0 then
    raise sqlstate 'PT400' using message = 'empty_assignment_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_assignments) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"assignment_key":"string","assignment_version":"string","backend":"string","group_key":"string","points":"object","subparts":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string","ingress_policy":"object"}'))
    or (select count(*) <> count(distinct value->>'assignment_key') from jsonb_array_elements(p_assignments)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  select * into v_course from public.courses where offering_key = p_offering_key for update;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if v_course.status = 'archived' then
    raise sqlstate 'PT409' using message = 'course_offering_archived';
  end if;
  if v_course.course_definition_release_id not in (p_expected_release_id, p_release_id) then
    raise sqlstate 'PT409' using message = 'course_release_changed';
  end if;
  if not exists (select 1 from private.course_definition_releases
    where id = p_release_id and course_definition_key = v_course.course_definition_key) then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;
  -- Match the lower-level release publisher's lock order before registering
  -- subparts. Sort natural keys so multi-assignment publications also agree.
  perform pg_advisory_xact_lock(hashtextextended('assignment-release:' || p_release_id::text, 0));
  for v_item in select value from jsonb_array_elements(p_assignments) order by value->>'assignment_key'
  loop
    v_definition_id := private.register_assignment_definition(v_course.course_definition_key, v_item->>'assignment_key');
    v_points := private.parse_exact_fraction_input(v_item->'points');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;
    select coalesce(array_agg(value::private.assignment_capability), '{}'::private.assignment_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_assignment_version(v_definition_id, v_item->>'assignment_version',
      (v_item->>'backend')::private.assignment_backend, v_points.numerator,
      v_points.denominator, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'subparts') as part(value)
      group by value->>'subpart_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_assignment_subpart';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'subparts') order by value->>'subpart_key'
    loop
      v_part := private.parse_assignment_subpart_input(v_part_json);
      if v_item->>'backend' = 'static'
        and v_part.grading_mode = 'automatic'
        and v_part.verifier_kind = 'generated'
      then
        raise sqlstate 'PT400' using message = 'static_assignment_requires_shared_verifier';
      end if;
      perform private.register_assignment_version_subpart(v_version_id, v_part.subpart_key,
        v_part.subpart_type, v_part.weight, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes, v_part.grading_mode);
      if v_part.grading_mode = 'automatic' and v_part.verifier_kind = 'shared' then
        perform private.register_shared_assignment_verifier(v_version_id, v_part.subpart_key,
          v_part.shared_answer, v_part.pepper_id);
      end if;
    end loop;
    if (select count(*) from private.assignment_version_subparts where assignment_version_id = v_version_id)
      <> jsonb_array_length(v_item->'subparts') then
      raise sqlstate 'PT409' using message = 'assignment_subpart_set_mismatch';
    end if;
    v_mapping := v_mapping || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'assignment_version', v_item->>'assignment_version');
    v_offering := v_offering || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'group_key', v_item->>'group_key', 'submission_deadline', v_item->>'submission_deadline',
      'ingress_policy', coalesce(nullif(v_item->'ingress_policy', 'null'::jsonb), '{}'::jsonb));
  end loop;
  perform private.publish_course_release_assignments(p_release_id, v_mapping);
  if (select count(*) from private.course_release_assignments where course_definition_release_id = p_release_id)
    <> jsonb_array_length(p_assignments) then
    raise sqlstate 'PT409' using message = 'release_assignment_set_mismatch';
  end if;
  update public.courses set course_definition_release_id = p_release_id
  where id = v_course.id and course_definition_release_id <> p_release_id;
  v_count := private.publish_course_offering_assignments(p_offering_key, v_offering);
  return v_count;
end
$function$;

CREATE OR REPLACE FUNCTION private.publish_course_offering_assignments (
  p_offering_key text,
  p_assignments  jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_course_definition_key text;
  v_release_id uuid;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_group_key private.assignment_group_key;
  v_deadline timestamptz;
  v_group_id uuid;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing private.assignments%rowtype;
  v_ingress_policy jsonb;
  v_inserted integer := 0;
begin
  if p_offering_key is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;

  select course.id,
         course.course_definition_key,
         course.course_definition_release_id
  into v_course_id,
       v_course_definition_key,
       v_release_id
  from public.courses as course
  where course.offering_key = p_offering_key
  for update;

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
  loop
    if v_item->>'assignment_key' is null or v_item->>'group_key' is null then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_group_key := (v_item->>'group_key')::private.assignment_group_key;
    v_deadline := case
      when v_item ? 'submission_deadline'
        and v_item->>'submission_deadline' is not null
      then (v_item->>'submission_deadline')::timestamptz
      else null
    end;
    v_ingress_policy := coalesce(
      nullif(v_item->'ingress_policy', 'null'::jsonb),
      '{}'::jsonb
    );

    select group_row.id
    into v_group_id
    from private.assignment_groups as group_row
    where group_row.course_id = v_course_id
      and group_row.group_key = v_group_key
    for update;

    if v_group_id is null then
      insert into private.assignment_groups (
        course_id,
        group_key,
        submission_deadline
      )
      values (v_course_id, v_group_key, v_deadline)
      returning id into v_group_id;
    end if;
    -- Publication initializes new groups only. Existing deadlines belong to
    -- the audited staff API, so release retries cannot undo their extensions.

    select release_assignment.assignment_definition_id,
           release_assignment.assignment_version_id
    into v_definition_id,
         v_version_id
    from private.course_release_assignments as release_assignment
    where release_assignment.course_definition_release_id = v_release_id
      and release_assignment.course_definition_key = v_course_definition_key
      and release_assignment.assignment_key = v_assignment_key;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_not_published_in_release';
    end if;

    insert into private.assignments (
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      assignment_group_id
    )
    values (
      v_course_id,
      v_course_definition_key,
      v_release_id,
      v_definition_id,
      v_version_id,
      v_assignment_key,
      v_group_id
    )
    on conflict (course_id, assignment_key) do nothing
    returning * into v_existing;

    if v_existing.id is null then
      select assignment.*
      into strict v_existing
      from private.assignments as assignment
      where assignment.course_id = v_course_id
        and assignment.assignment_key = v_assignment_key
      for update;

      if v_existing.assignment_definition_id <> v_definition_id
        or v_existing.assignment_group_id <> v_group_id
      then
        raise sqlstate 'PT409' using message = 'assignment_publication_conflict';
      end if;

      update private.assignments
      set course_definition_release_id = v_release_id,
          assignment_version_id = v_version_id
      where id = v_existing.id
        and (course_definition_release_id <> v_release_id
          or assignment_version_id <> v_version_id);
    else
      v_inserted := v_inserted + 1;
    end if;

    perform private.publish_assignment_ingress_policy(
      v_existing.id,
      v_ingress_policy
    );
  end loop;

  return v_inserted;
end
$function$;

CREATE OR REPLACE FUNCTION private.reap_challenge_ingress_sessions (
  p_profile_id    uuid,
  p_assignment_id uuid,
  p_now           timestamp with time zone DEFAULT clock_timestamp()
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_count integer;
  v_updated integer;
begin
  update private.challenge_ingress_sessions as session
  set state = 'closed',
      ingress_closed_at = coalesce(session.ingress_closed_at, p_now),
      worker_closed_at = coalesce(session.worker_closed_at, p_now),
      outcome = coalesce(session.outcome, 'reservation_expired'),
      close_reason = coalesce(session.close_reason, 'reservation authorization lease expired'),
      closed_at = coalesce(session.closed_at, p_now)
  where session.profile_id = p_profile_id
    and session.assignment_id = p_assignment_id
    and session.state = 'reserved'
    and least(session.ingress_lease_expires_at, session.hard_deadline_at) <= p_now;
  get diagnostics v_count = row_count;

  update private.challenge_ingress_sessions as session
  set state = case
        when (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= p_now)
         and (session.worker_closed_at is not null or session.worker_lease_expires_at <= p_now)
        then 'closed'::private.challenge_ingress_session_state
        else 'closing'::private.challenge_ingress_session_state
      end,
      outcome = coalesce(session.outcome, 'authorization_expired'),
      close_reason = coalesce(session.close_reason, 'session authorization ended'),
      closed_at = case
        when (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= p_now)
         and (session.worker_closed_at is not null or session.worker_lease_expires_at <= p_now)
        then coalesce(session.closed_at, p_now)
        else session.closed_at
      end
  where session.profile_id = p_profile_id
    and session.assignment_id = p_assignment_id
    and session.state in ('active', 'closing')
    and (
      session.hard_deadline_at <= p_now
      or session.ingress_lease_expires_at <= p_now
      or session.worker_lease_expires_at <= p_now
    );
  get diagnostics v_updated = row_count;
  v_count := v_count + v_updated;
  return v_count;
end
$function$;

ALTER FUNCTION "private"."reap_challenge_ingress_sessions"(uuid, uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_ingress_host (
  p_ingress_host_id     uuid,
  p_database_login_role name,
  p_host_label          text,
  p_expected_peer_uid   bigint
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_ingress_host_id uuid;
  v_role oid;
begin
  if p_ingress_host_id is null or p_database_login_role is null
    or p_expected_peer_uid is null or p_expected_peer_uid not between 0 and 4294967295
    or p_host_label is null or p_host_label <> btrim(p_host_label)
    or char_length(p_host_label) not between 1 and 128
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_registration';
  end if;
  select role_row.oid into v_role
  from pg_catalog.pg_roles as role_row
  where role_row.rolname = p_database_login_role
    and role_row.rolcanlogin
    and not role_row.rolsuper
    and not role_row.rolbypassrls
    and not role_row.rolcreaterole
    and not role_row.rolcreatedb
    and not role_row.rolreplication
    and pg_catalog.pg_has_role(role_row.oid, 'ainigma_ingress', 'MEMBER');
  if v_role is null then
    raise sqlstate 'PT400' using message = 'ingress_login_role_not_eligible';
  end if;
  insert into private.ingress_hosts (
    ingress_host_id, database_login_role, expected_peer_uid, host_label
  )
  values (p_ingress_host_id, p_database_login_role, p_expected_peer_uid, p_host_label)
  on conflict (ingress_host_id) do nothing
  returning ingress_host_id into v_ingress_host_id;
  if v_ingress_host_id is null then
    select host.ingress_host_id into strict v_ingress_host_id
    from private.ingress_hosts as host
    where host.ingress_host_id = p_ingress_host_id
      and host.database_login_role = p_database_login_role
      and host.expected_peer_uid = p_expected_peer_uid
      and host.host_label = p_host_label;
  end if;
  return v_ingress_host_id;
exception when no_data_found then
  raise sqlstate 'PT409' using message = 'ingress_registration_conflict';
end
$function$;

ALTER FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_worker_host (
  p_worker_host_id      uuid,
  p_database_login_role name,
  p_worker_kind         private.worker_kind,
  p_host_label          text,
  p_course_id           uuid                DEFAULT NULL::uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_role oid;
  v_capability_role name;
begin
  if p_worker_host_id is null or p_database_login_role is null or p_worker_kind is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_registration';
  end if;

  if (p_worker_kind = 'vm_worker' and p_course_id is null)
    or (p_worker_kind = 'artifact_builder' and p_course_id is not null)
  then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if p_course_id is not null
    and not exists (select 1 from public.courses as course where course.id = p_course_id)
  then
    raise sqlstate 'PT404' using message = 'worker_offering_not_found';
  end if;

  v_capability_role := case p_worker_kind
    when 'artifact_builder' then 'ainigma_artifact_builder'
    when 'vm_worker' then 'ainigma_vm_worker'
  end;

  select role_row.oid
  into v_role
  from pg_catalog.pg_roles as role_row
  where role_row.rolname = p_database_login_role
    and role_row.rolcanlogin
    and not role_row.rolsuper
    and not role_row.rolbypassrls
    and not role_row.rolcreaterole
    and not role_row.rolcreatedb
    and not role_row.rolreplication;

  if v_role is null then
    raise sqlstate 'PT400' using message = 'worker_login_role_not_eligible';
  end if;

  if not exists (
    select 1
    from pg_catalog.pg_auth_members as membership
    join pg_catalog.pg_roles as member_role on member_role.oid = membership.member
    join pg_catalog.pg_roles as capability_role on capability_role.oid = membership.roleid
    where member_role.oid = v_role
      and capability_role.rolname = v_capability_role
  ) then
    raise sqlstate 'PT400' using message = 'worker_login_role_capability_missing';
  end if;

  insert into private.worker_hosts (
    worker_host_id,
    database_login_role,
    worker_kind,
    course_id,
    host_label
  )
  values (
    p_worker_host_id,
    p_database_login_role,
    p_worker_kind,
    p_course_id,
    p_host_label
  )
  on conflict (worker_host_id) do nothing
  returning worker_host_id into v_worker_host_id;

  if v_worker_host_id is null then
    select host.worker_host_id
    into strict v_worker_host_id
    from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id;

    if exists (
      select 1
      from private.worker_hosts as host
      where host.worker_host_id = v_worker_host_id
        and (
          host.database_login_role <> p_database_login_role
          or host.worker_kind <> p_worker_kind
          or host.course_id is distinct from p_course_id
          or host.host_label <> p_host_label
        )
    ) then
      raise sqlstate 'PT409' using message = 'worker_registration_conflict';
    end if;
  end if;

  return v_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text, uuid) OWNER TO "ainigma_function_owner";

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
      and endpoint.enabled = p_enabled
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

ALTER FUNCTION "private"."register_worker_ingress_endpoint"(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean) OWNER TO
  "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_assignment_vm_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_lease_seconds         integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_lease_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_vm_provision_renewal'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.course_id is distinct from (
    select operation.course_id
    from private.assignment_generation_operations as operation
    where operation.operation_id = p_operation_id
  ) then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  update private.assignment_generation_operations as operation
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where operation.operation_id = p_operation_id and operation.operation_kind = 'provision_vm'
    and operation.status = 'claimed' and operation.worker_host_id = v_worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_provision_lease_token
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  return v_lease_expires_at;
end
$function$;

CREATE OR REPLACE FUNCTION private.renew_challenge_sessions (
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
  v_report jsonb;
  v_session_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_session private.challenge_ingress_sessions%rowtype;
  v_policy private.assignment_ingress_policies%rowtype;
  v_now timestamptz;
  v_rank bigint;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_challenge_renewal_batch';
  end if;
  v_side := private.current_challenge_relay_side();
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

  for v_report in
    select value from pg_catalog.jsonb_array_elements(p_reports) as report(value)
  loop
    if not private.jsonb_matches_object_shape(
      v_report,
      '{"session_id":"string","input_bytes":"number","output_bytes":"number"}'::jsonb
    ) or not private.jsonb_is_nonnegative_integer(v_report->'input_bytes')
      or not private.jsonb_is_nonnegative_integer(v_report->'output_bytes')
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_renewal_report';
    end if;
    begin
      v_session_id := (v_report->>'session_id')::uuid;
      v_input_bytes := (v_report->>'input_bytes')::bigint;
      v_output_bytes := (v_report->>'output_bytes')::bigint;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise sqlstate 'PT400' using message = 'invalid_challenge_renewal_report';
    end;

    select session.* into v_session
    from private.challenge_ingress_sessions as session
    where session.session_id = v_session_id;
    if not found then
      return query select v_session_id, false, 'session_not_found'::text,
        null::timestamptz, null::timestamptz, null::integer, null::bigint, null::bigint;
      continue;
    end if;
    perform 1 from public.courses as course where course.id = v_session.course_id for update;
    v_now := clock_timestamp();
    select session.* into strict v_session
    from private.challenge_ingress_sessions as session
    where session.session_id = v_session_id for update;

    if (v_side = 'ingress' and (
        v_session.ingress_host_id <> v_ingress_id
        or v_session.ingress_process_generation <> p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id <> v_worker_id
        or v_session.worker_process_generation <> p_process_generation
      ))
    then
      return query select v_session_id, false, 'session_owner_mismatch'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    select policy.* into v_policy
    from private.assignments as assignment
    join private.assignment_ingress_policies as policy
      on policy.assignment_id = assignment.id
     and policy.revision = assignment.ingress_policy_revision
    where assignment.id = v_session.assignment_id;

    if v_session.state <> 'active'
      or (v_side = 'ingress' and v_session.ingress_lease_expires_at <= v_now)
      or (v_side = 'worker' and v_session.worker_lease_expires_at <= v_now)
      or v_session.hard_deadline_at <= v_now
      or not found
      or not v_policy.enabled
      or not private.challenge_execution_eligible(
        v_session.profile_id, v_session.assignment_id, v_session.course_id, v_now
      )
      or not exists (
        select 1 from private.learner_challenge_credentials as credential
        where credential.profile_id = v_session.profile_id
          and credential.generation = v_session.credential_generation
          and credential.revoked_at is null
      )
      or not exists (
        select 1 from private.assignment_vm_instances as instance
        where instance.instance_id = v_session.instance_id
          and instance.instance_incarnation = v_session.instance_incarnation
          and instance.state = 'ready'
          and instance.expires_at > v_now
      )
    then
      update private.challenge_ingress_sessions as session
      set state = case when session.state = 'closed' then session.state else 'closing' end,
          outcome = coalesce(session.outcome, 'authorization_expired'),
          close_reason = coalesce(session.close_reason, 'session authorization no longer valid')
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'authorization_expired'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Tightening is monotonic for a live session. Relaxed limits never enlarge it.
    v_session.hard_deadline_at := least(
      v_session.hard_deadline_at,
      v_session.admitted_at + pg_catalog.make_interval(secs => v_policy.session_duration_seconds),
      private.effective_assignment_deadline(
        v_session.assignment_id, v_session.course_id, v_session.profile_id
      )
    );
    v_session.idle_timeout_seconds := least(
      v_session.idle_timeout_seconds::integer, v_policy.idle_timeout_seconds::integer
    );
    v_session.max_input_bytes := least(v_session.max_input_bytes, v_policy.max_input_bytes);
    v_session.max_output_bytes := least(v_session.max_output_bytes, v_policy.max_output_bytes);

    select count(*) into v_rank
    from private.challenge_ingress_sessions as older
    where older.profile_id = v_session.profile_id
      and older.assignment_id = v_session.assignment_id
      and older.state in ('reserved', 'active', 'closing')
      and (older.admitted_at, older.session_id) <= (v_session.admitted_at, v_session.session_id);

    if v_rank > v_policy.max_concurrent_sessions
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
      or v_input_bytes > v_session.max_input_bytes
      or v_output_bytes > v_session.max_output_bytes
      or v_session.hard_deadline_at <= v_now
    then
      update private.challenge_ingress_sessions as session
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

    if v_side = 'ingress' then
      update private.challenge_ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_lease_expires_at = least(v_now + interval '30 seconds', v_session.hard_deadline_at),
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes
      where session.session_id = v_session_id
      returning session.ingress_lease_expires_at into lease_expires_at;
    else
      update private.challenge_ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_lease_expires_at = least(v_now + interval '30 seconds', v_session.hard_deadline_at),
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

ALTER FUNCTION "private"."renew_challenge_sessions"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.schedule_assignment_vm_cleanup()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_delay_seconds integer;
  v_effective_deadline timestamptz;
begin
  if new.state = 'ready' and old.state is distinct from 'ready' then
    v_effective_deadline := private.effective_assignment_deadline(
      new.assignment_id, new.course_id, new.profile_id
    );
    v_delay_seconds := greatest(1, ceil(extract(epoch from
      least(new.expires_at, coalesce(v_effective_deadline, new.expires_at))
      - clock_timestamp()
    ))::integer);
    perform private.ensure_assignment_vm_cleanup(new.instance_id, v_delay_seconds);
  elsif new.state = 'cleanup_pending' and old.state is distinct from 'cleanup_pending' then
    perform private.ensure_assignment_vm_cleanup(new.instance_id, 0);
  end if;
  return new;
end
$function$;

CREATE OR REPLACE FUNCTION private.start_ingress_process (
  p_process_generation uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_ingress_host_id uuid;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'ingress_process_generation_required';
  end if;
  v_ingress_host_id := private.current_ingress_host_id();
  update private.ingress_hosts as host
  set current_process_generation = p_process_generation,
      last_seen_at = clock_timestamp()
  where host.ingress_host_id = v_ingress_host_id
    and host.status = 'active';
  if not found then
    raise sqlstate 'PT403' using message = 'ingress_host_not_active';
  end if;
  return v_ingress_host_id;
end
$function$;

ALTER FUNCTION "private"."start_ingress_process"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.extend_assignment_group_deadline (
  p_offering_key      text,
  p_group_key         text,
  p_new_deadline      timestamp with time zone,
  p_reason            text,
  p_idempotency_key   text,
  p_target_profile_id uuid                     DEFAULT NULL::uuid
)
  RETURNS TABLE (
    offering_key       text,
    group_key          text,
    target_profile_id  uuid,
    effective_deadline timestamp with time zone,
    event_id           bigint,
    extended_at        timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_group_key private.assignment_group_key;
  v_idempotency_key private.assignment_idempotency_key;
  v_course_id uuid;
  v_group_id uuid;
  v_group_deadline timestamptz;
  v_old_extension timestamptz;
  v_previous_deadline timestamptz;
  v_effective_deadline timestamptz;
  v_event private.assignment_group_deadline_events%rowtype;
  v_membership_role private.course_membership_role;
  v_membership_status private.course_membership_status;
  v_instance record;
  v_cleanup_delay integer;
begin
  v_group_key := p_group_key::private.assignment_group_key;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  if p_new_deadline is null or p_new_deadline <= clock_timestamp() then
    raise sqlstate 'PT400' using message = 'deadline_must_be_in_the_future';
  end if;

  if p_reason is null
    or p_reason <> btrim(p_reason)
    or char_length(p_reason) not between 1 and 2000
  then
    raise sqlstate 'PT400' using message = 'invalid_deadline_extension_reason';
  end if;

  -- Lock in course -> group order, matching membership and publication paths.
  select course.id,
         group_row.id,
         group_row.submission_deadline
  into v_course_id,
       v_group_id,
       v_group_deadline
  from public.courses as course
  join private.assignment_groups as group_row
    on group_row.course_id = course.id
   and group_row.group_key = v_group_key
  where course.offering_key = p_offering_key
  for update of course, group_row;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_target_profile_id is not null then
    select membership.role, membership.status
    into v_membership_role, v_membership_status
    from public.course_memberships as membership
    where membership.course_id = v_course_id
      and membership.profile_id = p_target_profile_id
    for share;

    if v_membership_role is distinct from 'learner'
      or v_membership_status is distinct from 'active'
    then
      raise sqlstate 'PT404' using message = 'course_not_found';
    end if;

    select extension_row.extended_until
    into v_old_extension
    from private.assignment_group_learner_extensions as extension_row
    where extension_row.assignment_group_id = v_group_id
      and extension_row.course_id = v_course_id
      and extension_row.profile_id = p_target_profile_id
    for update;
  end if;

  select event_row.*
  into v_event
  from private.assignment_group_deadline_events as event_row
  where event_row.assignment_group_id = v_group_id
    and event_row.course_id = v_course_id
    and event_row.actor_profile_id = v_actor_profile_id
    and event_row.idempotency_key = v_idempotency_key;

  if v_event.id is not null then
    if v_event.target_profile_id is distinct from p_target_profile_id
      or v_event.new_deadline <> p_new_deadline
      or v_event.reason <> p_reason
    then
      raise sqlstate 'PT409' using message = 'deadline_extension_idempotency_conflict';
    end if;

    return query
    select p_offering_key,
           v_group_key::text,
           v_event.target_profile_id,
           v_event.effective_deadline,
           v_event.id,
           v_event.created_at;
    return;
  end if;

  if p_target_profile_id is null then
    if v_group_deadline is not null and p_new_deadline <= v_group_deadline then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    v_previous_deadline := v_group_deadline;
    update private.assignment_groups as group_row
    set submission_deadline = p_new_deadline
    where group_row.id = v_group_id
      and group_row.course_id = v_course_id;
  else
    v_previous_deadline := case
      when v_group_deadline is null then v_old_extension
      when v_old_extension is null then v_group_deadline
      else greatest(v_group_deadline, v_old_extension)
    end;

    if v_old_extension is not null and p_new_deadline <= v_old_extension then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    insert into private.assignment_group_learner_extensions (
      assignment_group_id,
      course_id,
      profile_id,
      extended_until
    )
    values (
      v_group_id,
      v_course_id,
      p_target_profile_id,
      p_new_deadline
    )
    on conflict (assignment_group_id, profile_id) do update
    set extended_until = excluded.extended_until;
  end if;

  v_effective_deadline := private.effective_assignment_group_deadline(
    v_group_id,
    v_course_id,
    p_target_profile_id
  );

  insert into private.assignment_group_deadline_events (
    assignment_group_id,
    course_id,
    target_profile_id,
    previous_deadline,
    new_deadline,
    effective_deadline,
    actor_profile_id,
    idempotency_key,
    reason
  )
  values (
    v_group_id,
    v_course_id,
    p_target_profile_id,
    v_previous_deadline,
    p_new_deadline,
    v_effective_deadline,
    v_actor_profile_id,
    v_idempotency_key,
    p_reason
  )
  returning * into v_event;

  -- Preserve one durable cleanup delivery per incarnation while moving its
  -- visibility to the earlier of the hard VM lifetime and extended deadline.
  for v_instance in
    select instance.instance_id, instance.expires_at,
      assignment.id as assignment_id, instance.profile_id
    from private.assignment_vm_instances as instance
    join private.assignments as assignment
      on assignment.id = instance.assignment_id
     and assignment.course_id = instance.course_id
    where assignment.assignment_group_id = v_group_id
      and instance.course_id = v_course_id
      and instance.state = 'ready'
      and (p_target_profile_id is null or instance.profile_id = p_target_profile_id)
  loop
    v_cleanup_delay := greatest(1, ceil(extract(epoch from
      least(
        v_instance.expires_at,
        private.effective_assignment_deadline(
          v_instance.assignment_id, v_course_id, v_instance.profile_id
        )
      ) - clock_timestamp()
    ))::integer);
    perform private.ensure_assignment_vm_cleanup(v_instance.instance_id, v_cleanup_delay);
  end loop;

  return query
  select p_offering_key,
         v_group_key::text,
         v_event.target_profile_id,
         v_event.effective_deadline,
         v_event.id,
         v_event.created_at;
end
$function$;

CREATE OR REPLACE FUNCTION public.get_my_challenge_connection_status()
  RETURNS TABLE (
    assignment_id            uuid,
    assignment_key           text,
    vm_state                 private.assignment_vm_instance_state,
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
    last_outcome_at          timestamp with time zone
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
    latest.updated_at
  from private.assignment_vm_instances as instance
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

CREATE OR REPLACE FUNCTION public.get_my_challenge_ticket()
  RETURNS TABLE (
    ticket     text,
    generation integer,
    created_at timestamp with time zone,
    rotated_at timestamp with time zone
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select credential.token, credential.generation::integer,
    credential.created_at, credential.rotated_at
  from private.learner_challenge_credentials as credential
  where credential.profile_id = private.current_profile_id()
    and credential.revoked_at is null
$function$;

ALTER FUNCTION "public"."get_my_challenge_ticket"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.rotate_my_challenge_ticket (
  p_expected_generation integer
)
  RETURNS TABLE (
    ticket     text,
    generation integer,
    created_at timestamp with time zone,
    rotated_at timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_credential private.learner_challenge_credentials%rowtype;
  v_ticket record;
begin
  if p_expected_generation is null or p_expected_generation < 1 then
    raise sqlstate 'PT400' using message = 'invalid_challenge_ticket_generation';
  end if;
  select credential.* into v_credential
  from private.learner_challenge_credentials as credential
  where credential.profile_id = v_profile_id
  for update;
  if not found then
    raise sqlstate 'PT404' using message = 'challenge_ticket_not_found';
  end if;

  if v_credential.generation = p_expected_generation + 1 then
    return query select v_credential.token, v_credential.generation::integer,
      v_credential.created_at, v_credential.rotated_at;
    return;
  end if;
  if v_credential.generation <> p_expected_generation then
    raise sqlstate 'PT409' using message = 'challenge_ticket_generation_conflict';
  end if;

  select generated.* into strict v_ticket
  from private.new_challenge_ticket() as generated;
  update private.learner_challenge_credentials as credential
  set token = v_ticket.token,
      token_digest = v_ticket.token_digest,
      generation = credential.generation + 1,
      revoked_at = null,
      rotated_at = clock_timestamp()
  where credential.profile_id = v_profile_id
  returning credential.* into v_credential;

  update private.challenge_ingress_sessions as session
  set state = 'closing', outcome = 'credential_rotated', close_reason = 'challenge credential rotated'
  where session.profile_id = v_profile_id
    and session.state in ('reserved', 'active');

  return query select v_credential.token, v_credential.generation::integer,
    v_credential.created_at, v_credential.rotated_at;
end
$function$;

ALTER FUNCTION "public"."rotate_my_challenge_ticket"(integer) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."assignment_ingress_accounting"
  ADD CONSTRAINT "assignment_ingress_accounting_assignment_id_fkey" FOREIGN KEY (assignment_id) REFERENCES private.assignments(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_ingress_accounting"
  ADD CONSTRAINT "assignment_ingress_accounting_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD CONSTRAINT "assignment_ingress_policies_assignment_id_fkey" FOREIGN KEY (assignment_id) REFERENCES private.assignments(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_ingress_accounting"
  ADD CONSTRAINT "assignment_ingress_accounting_policy_fkey" FOREIGN KEY (assignment_id, applied_revision) REFERENCES private.assignment_ingress_policies(assignment_id, revision)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_ingress_policy_fkey" FOREIGN KEY (id, ingress_policy_revision) REFERENCES private.assignment_ingress_policies(assignment_id, revision) DEFERRABLE
    INITIALLY DEFERRED;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_assignment_fkey" FOREIGN KEY (assignment_id, course_id) REFERENCES private.assignments(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_instance_fkey" FOREIGN KEY (instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_vm_instances(instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_lifecycle_check"
    CHECK
    ((((state = 'reserved'::private.challenge_ingress_session_state) AND (activated_at IS NULL) AND (worker_process_generation IS NULL) AND (worker_lease_expires_at IS NULL) AND
    (ingress_closed_at IS NULL) AND (worker_closed_at IS NULL) AND (closed_at IS NULL)) OR ((state = 'active'::private.challenge_ingress_session_state) AND (activated_at IS
    NOT NULL) AND (worker_process_generation IS NOT NULL) AND (worker_lease_expires_at IS
    NOT NULL) AND (ingress_closed_at IS NULL) AND (worker_closed_at IS NULL) AND (closed_at IS NULL)) OR
    ((state = 'closing'::private.challenge_ingress_session_state) AND (closed_at IS NULL)) OR ((state = 'closed'::private.challenge_ingress_session_state) AND (closed_at IS
    NOT NULL))));

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_policy_fkey" FOREIGN KEY (assignment_id, policy_revision) REFERENCES private.assignment_ingress_policies(assignment_id, revision)
    ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_ingress_host_id_fkey" FOREIGN KEY (ingress_host_id) REFERENCES private.ingress_hosts(ingress_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  ADD CONSTRAINT "ingress_allowed_worker_endpoints_ingress_host_id_fkey" FOREIGN KEY (ingress_host_id) REFERENCES private.ingress_hosts(ingress_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."learner_challenge_credentials"
  ADD CONSTRAINT "learner_challenge_credentials_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_hosts"
  ADD CONSTRAINT "worker_hosts_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_hosts"
  ADD CONSTRAINT "worker_hosts_offering_scope_check"
    CHECK (((worker_kind = 'vm_worker'::private.worker_kind) OR ((worker_kind = 'artifact_builder'::private.worker_kind) AND (course_id IS NULL))));

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_endpoint_id_fkey" FOREIGN KEY (endpoint_id) REFERENCES private.worker_ingress_endpoints(endpoint_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  ADD CONSTRAINT "ingress_allowed_worker_endpoints_endpoint_id_fkey" FOREIGN KEY (endpoint_id) REFERENCES private.worker_ingress_endpoints(endpoint_id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD CONSTRAINT "worker_ingress_endpoints_transport_check" CHECK ((((transport = 'local_unix'::private.ingress_transport_kind) AND (unix_socket_path IS
    NOT NULL) AND (unix_socket_path ~ '^/'::text) AND (unix_socket_path = btrim(unix_socket_path)) AND
    ((char_length(unix_socket_path) >= 2) AND (char_length(unix_socket_path) <= 255)) AND (unix_socket_path !~ '[[:cntrl:]]'::text) AND (expected_peer_uid IS
    NOT NULL) AND ((expected_peer_uid >= 0) AND (expected_peer_uid <= '4294967295'::bigint)) AND (remote_host IS NULL) AND (remote_port IS NULL) AND (remote_peer_identity IS NULL))
    OR ((transport = 'remote_mtls'::private.ingress_transport_kind) AND (NOT enabled) AND (unix_socket_path IS NULL) AND (expected_peer_uid IS NULL) AND (remote_host IS
    NOT NULL) AND (remote_host = btrim(remote_host)) AND ((char_length(remote_host) >= 1) AND (char_length(remote_host) <= 255)) AND ((remote_port >= 1) AND (remote_port <= 65535))
    AND (remote_peer_identity IS
    NOT NULL) AND (remote_peer_identity = btrim(remote_peer_identity)) AND ((char_length(remote_peer_identity) >= 1) AND (char_length(remote_peer_identity) <= 255)))));

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_endpoint_fkey" FOREIGN KEY (worker_host_id, endpoint_generation)
    REFERENCES private.worker_ingress_endpoints(worker_host_id, endpoint_generation) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD CONSTRAINT "worker_ingress_endpoints_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

CREATE INDEX challenge_ingress_sessions_ingress_lease_idx ON private.challenge_ingress_sessions USING btree (ingress_host_id, state, ingress_lease_expires_at)
  WHERE
    (state = ANY (ARRAY['reserved'::private.challenge_ingress_session_state, 'active'::private.challenge_ingress_session_state,
    'closing'::private.challenge_ingress_session_state]));

CREATE INDEX challenge_ingress_sessions_instance_state_idx ON private.challenge_ingress_sessions USING btree (instance_id, instance_incarnation, state);

CREATE INDEX challenge_ingress_sessions_profile_assignment_admitted_idx ON private.challenge_ingress_sessions USING btree (profile_id, assignment_id, admitted_at DESC);

CREATE INDEX challenge_ingress_sessions_worker_lease_idx ON private.challenge_ingress_sessions USING btree (worker_host_id, state, worker_lease_expires_at)
  WHERE (state = ANY (ARRAY['active'::private.challenge_ingress_session_state, 'closing'::private.challenge_ingress_session_state]));

CREATE INDEX worker_hosts_course_status_idx ON private.worker_hosts USING btree (course_id, status, worker_host_id)
  WHERE (worker_kind = 'vm_worker'::private.worker_kind);

CREATE UNIQUE INDEX worker_ingress_endpoints_enabled_worker_uidx ON private.worker_ingress_endpoints USING btree (worker_host_id)
  WHERE enabled;

CREATE TRIGGER assignment_ingress_policies_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_ingress_policies
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_learner_states_close_completed_execution
  AFTER UPDATE OF generation_locked_at ON private.assignment_learner_states
  FOR EACH ROW
  EXECUTE FUNCTION private.close_completed_challenge_execution();

CREATE TRIGGER assignments_initialize_ingress_policy
  AFTER INSERT ON private.assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.initialize_assignment_ingress_policy();

CREATE TRIGGER challenge_ingress_sessions_set_updated_at
  BEFORE UPDATE ON private.challenge_ingress_sessions
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER ingress_hosts_set_updated_at
  BEFORE UPDATE ON private.ingress_hosts
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER learner_challenge_credentials_set_updated_at
  BEFORE UPDATE ON private.learner_challenge_credentials
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER worker_ingress_endpoints_set_updated_at
  BEFORE UPDATE ON private.worker_ingress_endpoints
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER course_memberships_close_challenge_sessions
  AFTER UPDATE OF ROLE, status ON public.course_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.close_membership_challenge_sessions();

CREATE TRIGGER course_memberships_ensure_challenge_credential
  AFTER INSERT OR UPDATE OF ROLE, status ON public.course_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.ensure_membership_challenge_credential();

CREATE TRIGGER courses_close_archived_challenge_execution
  AFTER UPDATE OF status ON public.courses
  FOR EACH ROW
  EXECUTE FUNCTION private.close_archived_offering_execution();

CREATE POLICY "assignment_ingress_accounting_function_access" ON "private"."assignment_ingress_accounting"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_ingress_policies_function_access" ON "private"."assignment_ingress_policies"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "challenge_ingress_sessions_function_access" ON "private"."challenge_ingress_sessions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "ingress_allowed_worker_endpoints_function_access" ON "private"."ingress_allowed_worker_endpoints"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "ingress_hosts_function_access" ON "private"."ingress_hosts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "learner_challenge_credentials_function_access" ON "private"."learner_challenge_credentials"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "worker_ingress_endpoints_function_access" ON "private"."worker_ingress_endpoints"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

COMMENT ON TABLE "private"."assignment_ingress_accounting" IS 'Durable teaching admission state keyed only by learner profile and assignment.';

COMMENT ON TABLE "private"."assignment_ingress_policies" IS 'Immutable resolved challenge-ingress policy revisions for offering assignments.';

COMMENT ON TABLE "private"."challenge_ingress_sessions" IS 'Durable idempotent admission reservations and independently leased relay observations.';

COMMENT ON TABLE "private"."ingress_hosts" IS 'Operator-managed ingress identities derived from dedicated PostgreSQL logins.';

COMMENT ON TABLE "private"."learner_challenge_credentials" IS 'One reusable opaque account ticket; plaintext is available only through owner-scoped HTTPS RPCs.';

COMMENT ON TABLE "private"."worker_hosts" IS 'Operator-managed bindings between worker hosts, dedicated database login roles, and one offering per active VM worker; legacy unbound VM workers are denied new work until bound.';

COMMENT ON TABLE "private"."worker_ingress_endpoints" IS 'Versioned worker transport endpoints; remote mTLS rows are disabled metadata only.';

REVOKE ALL ON FUNCTION "private"."admit_challenge_connection"(bytea, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."admit_challenge_connection"(bytea, uuid, uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "private"."backfill_assignment_ingress_policies"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."backfill_assignment_ingress_policies"(uuid, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."backfill_learner_challenge_credentials"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."backfill_learner_challenge_credentials"(uuid, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."bind_ingress_worker_endpoint"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."bind_ingress_worker_endpoint"(uuid, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."bind_vm_worker_offering"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."bind_vm_worker_offering"(uuid, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."challenge_execution_eligible"(uuid, uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."claim_worker_challenge_session"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_worker_challenge_session"(uuid, uuid) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."close_archived_offering_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."close_challenge_sessions"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."close_challenge_sessions"(uuid, jsonb) TO "ainigma_ingress", "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."close_completed_challenge_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."close_membership_challenge_sessions"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_challenge_relay_side"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_ingress_host_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."end_challenge_assignment_execution"(uuid, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."ensure_learner_challenge_credential"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."ensure_membership_challenge_credential"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."initialize_assignment_ingress_policy"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."new_challenge_ticket"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."publish_assignment_ingress_policy"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_assignment_ingress_policy"(uuid, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."reap_challenge_ingress_sessions"(uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_worker_ingress_endpoint"(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."register_worker_ingress_endpoint"(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean)
  TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."renew_challenge_sessions"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_challenge_sessions"(uuid, jsonb) TO "ainigma_ingress", "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."start_ingress_process"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."start_ingress_process"(uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "public"."get_my_challenge_connection_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_challenge_connection_status"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_connection_status"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_connection_status"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_challenge_ticket"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_challenge_ticket"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_ticket"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_ticket"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."rotate_my_challenge_ticket"(integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."rotate_my_challenge_ticket"(integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."rotate_my_challenge_ticket"(integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."rotate_my_challenge_ticket"(integer) TO "authenticated";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_ingress";

GRANT USAGE ON SCHEMA "private" TO "ainigma_ingress";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_ingress_accounting" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_ingress_accounting" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_ingress_policies" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_ingress_policies" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."challenge_ingress_sessions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."challenge_ingress_sessions" TO "postgres";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."ingress_allowed_worker_endpoints" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."ingress_allowed_worker_endpoints" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."ingress_hosts" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."ingress_hosts" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."learner_challenge_credentials" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."learner_challenge_credentials" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_ingress_endpoints" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."worker_ingress_endpoints" TO "postgres";

GRANT USAGE ON TYPE "private"."challenge_ingress_session_state" TO "postgres";

GRANT USAGE ON TYPE "private"."ingress_host_status" TO "postgres";

GRANT USAGE ON TYPE "private"."ingress_transport_kind" TO "postgres";
