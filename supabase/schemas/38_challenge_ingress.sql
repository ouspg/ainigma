-- Durable challenge ingress authorization, policy, routing, and session state.
-- PostgreSQL owns admission and leases. Neither relay holds database locks
-- while opening sockets or forwarding learner payloads.

create type private.challenge_ingress_session_state as enum (
  'reserved',
  'active',
  'closing',
  'closed'
);

create type private.ingress_host_status as enum (
  'active',
  'draining',
  'disabled'
);

create type private.ingress_transport_kind as enum (
  'local_unix',
  'remote_mtls'
);

alter table private.assignments
  add column ingress_policy_revision private.positive_integer;

create table private.learner_challenge_credentials (
  profile_id uuid primary key references public.profiles (id) on delete restrict,
  token text not null,
  token_digest bytea not null unique,
  generation private.positive_integer not null default 1,
  revoked_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  rotated_at timestamptz,
  updated_at timestamptz not null default clock_timestamp(),
  constraint learner_challenge_credentials_token_check check (
    char_length(token) = 48
    and token ~ '^ain1_[A-Za-z0-9_-]{43}$'
  ),
  constraint learner_challenge_credentials_digest_check check (
    octet_length(token_digest) = 32
  ),
  constraint learner_challenge_credentials_rotation_check check (
    (generation = 1 and rotated_at is null)
    or (generation > 1 and rotated_at is not null)
  )
);

create trigger learner_challenge_credentials_set_updated_at
before update on private.learner_challenge_credentials
for each row execute function private.set_updated_at();

create table private.assignment_ingress_policies (
  assignment_id uuid not null references private.assignments (id) on delete restrict,
  revision private.positive_integer not null,
  enabled boolean not null,
  max_concurrent_sessions private.positive_integer not null,
  refill_tokens private.positive_integer not null,
  refill_period_seconds private.positive_integer not null,
  bucket_capacity private.positive_integer not null,
  rolling_hour_limit private.positive_integer not null,
  session_duration_seconds private.positive_integer not null,
  idle_timeout_seconds private.positive_integer not null,
  max_input_bytes bigint not null,
  max_output_bytes bigint not null,
  cooldown_initial_seconds private.positive_integer not null,
  cooldown_second_seconds private.positive_integer not null,
  cooldown_max_seconds private.positive_integer not null,
  strike_decay_seconds private.positive_integer not null,
  published_at timestamptz not null default clock_timestamp(),
  primary key (assignment_id, revision),
  constraint assignment_ingress_policies_limits_check check (
    max_concurrent_sessions::integer >= 1 and max_concurrent_sessions::integer <= 16
    and refill_tokens::integer >= 1 and refill_tokens::integer <= 60
    and refill_period_seconds::integer >= 1 and refill_period_seconds::integer <= 3600
    and bucket_capacity::integer >= 1 and bucket_capacity::integer <= 60
    and rolling_hour_limit::integer >= 1 and rolling_hour_limit::integer <= 1000
    and session_duration_seconds::integer >= 30 and session_duration_seconds::integer <= 7200
    and idle_timeout_seconds::integer >= 10 and idle_timeout_seconds::integer <= 1800
    and idle_timeout_seconds::integer <= session_duration_seconds::integer
    and max_input_bytes >= 1024 and max_input_bytes <= 67108864
    and max_output_bytes >= 1024 and max_output_bytes <= 268435456
    and cooldown_initial_seconds::integer >= 1 and cooldown_initial_seconds::integer <= 3600
    and cooldown_second_seconds::integer >= cooldown_initial_seconds::integer
    and cooldown_second_seconds::integer <= 7200
    and cooldown_max_seconds::integer >= cooldown_second_seconds::integer
    and cooldown_max_seconds::integer <= 86400
    and strike_decay_seconds::integer >= 60 and strike_decay_seconds::integer <= 86400
  )
);

alter table private.assignments
  add constraint assignments_ingress_policy_fkey
  foreign key (id, ingress_policy_revision)
  references private.assignment_ingress_policies (assignment_id, revision)
  deferrable initially deferred;

create table private.assignment_ingress_accounting (
  profile_id uuid not null references public.profiles (id) on delete restrict,
  assignment_id uuid not null references private.assignments (id) on delete restrict,
  applied_revision private.positive_integer not null,
  bucket_tokens numeric not null,
  bucket_updated_at timestamptz not null,
  strikes private.nonnegative_integer not null default 0,
  last_violation_at timestamptz,
  restriction_started_at timestamptz,
  restriction_until timestamptz,
  updated_at timestamptz not null default clock_timestamp(),
  primary key (profile_id, assignment_id),
  constraint assignment_ingress_accounting_policy_fkey foreign key (
    assignment_id, applied_revision
  ) references private.assignment_ingress_policies (assignment_id, revision) on delete restrict,
  constraint assignment_ingress_accounting_bucket_check check (bucket_tokens >= 0),
  constraint assignment_ingress_accounting_restriction_check check (
    (restriction_started_at is null and restriction_until is null)
    or (
      restriction_started_at is not null
      and restriction_until is not null
      and restriction_until > restriction_started_at
    )
  )
);

create table private.ingress_hosts (
  ingress_host_id uuid primary key,
  database_login_role name not null unique,
  expected_peer_uid bigint not null,
  host_label text not null,
  status private.ingress_host_status not null default 'active',
  current_process_generation uuid,
  last_seen_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint ingress_hosts_role_name_check check (
    database_login_role::text = btrim(database_login_role::text)
    and database_login_role::text !~ '[[:space:]]'
    and char_length(database_login_role::text) between 1 and 63
  ),
  constraint ingress_hosts_label_check check (
    host_label = btrim(host_label)
    and char_length(host_label) between 1 and 128
  ),
  constraint ingress_hosts_peer_uid_check check (
    expected_peer_uid between 0 and 4294967295
  )
);

create trigger ingress_hosts_set_updated_at
before update on private.ingress_hosts
for each row execute function private.set_updated_at();

create table private.worker_ingress_endpoints (
  endpoint_id uuid primary key,
  worker_host_id uuid not null references private.worker_hosts (worker_host_id) on delete restrict,
  endpoint_generation uuid not null,
  transport private.ingress_transport_kind not null,
  enabled boolean not null default false,
  unix_socket_path text,
  expected_peer_uid bigint,
  remote_host text,
  remote_port integer,
  remote_peer_identity text,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint worker_ingress_endpoints_transport_check check (
    (
      transport = 'local_unix'
      and unix_socket_path is not null
      and unix_socket_path ~ '^/'
      and unix_socket_path = btrim(unix_socket_path)
      and char_length(unix_socket_path) between 2 and 255
      and unix_socket_path !~ '[[:cntrl:]]'
      and expected_peer_uid is not null
      and expected_peer_uid between 0 and 4294967295
      and remote_host is null
      and remote_port is null
      and remote_peer_identity is null
    )
    or (
      transport = 'remote_mtls'
      and not enabled
      and unix_socket_path is null
      and expected_peer_uid is null
      and remote_host is not null
      and remote_host = btrim(remote_host)
      and char_length(remote_host) between 1 and 255
      and remote_port between 1 and 65535
      and remote_peer_identity is not null
      and remote_peer_identity = btrim(remote_peer_identity)
      and char_length(remote_peer_identity) between 1 and 255
    )
  ),
  constraint worker_ingress_endpoints_worker_generation_unique unique (
    worker_host_id, endpoint_generation
  )
);

create unique index worker_ingress_endpoints_enabled_worker_uidx
  on private.worker_ingress_endpoints (worker_host_id)
  where enabled;

create trigger worker_ingress_endpoints_set_updated_at
before update on private.worker_ingress_endpoints
for each row execute function private.set_updated_at();

create table private.ingress_allowed_worker_endpoints (
  ingress_host_id uuid not null references private.ingress_hosts (ingress_host_id) on delete restrict,
  endpoint_id uuid not null references private.worker_ingress_endpoints (endpoint_id) on delete restrict,
  created_at timestamptz not null default clock_timestamp(),
  primary key (ingress_host_id, endpoint_id)
);

create table private.challenge_ingress_sessions (
  session_id uuid primary key,
  profile_id uuid not null references public.profiles (id) on delete restrict,
  assignment_id uuid not null,
  course_id uuid not null,
  credential_generation private.positive_integer not null,
  instance_id uuid not null,
  instance_incarnation uuid not null,
  generation_id uuid not null,
  service_name text not null default 'main',
  ingress_host_id uuid not null references private.ingress_hosts (ingress_host_id) on delete restrict,
  ingress_process_generation uuid not null,
  worker_host_id uuid not null references private.worker_hosts (worker_host_id) on delete restrict,
  worker_process_generation uuid,
  endpoint_id uuid not null references private.worker_ingress_endpoints (endpoint_id) on delete restrict,
  endpoint_generation uuid not null,
  policy_revision private.positive_integer not null,
  state private.challenge_ingress_session_state not null default 'reserved',
  admitted_at timestamptz not null,
  activated_at timestamptz,
  hard_deadline_at timestamptz not null,
  idle_timeout_seconds private.positive_integer not null,
  max_input_bytes bigint not null,
  max_output_bytes bigint not null,
  ingress_lease_expires_at timestamptz not null,
  worker_lease_expires_at timestamptz,
  ingress_closed_at timestamptz,
  worker_closed_at timestamptz,
  ingress_input_bytes bigint not null default 0,
  ingress_output_bytes bigint not null default 0,
  worker_input_bytes bigint not null default 0,
  worker_output_bytes bigint not null default 0,
  outcome text,
  close_reason text,
  closed_at timestamptz,
  updated_at timestamptz not null default clock_timestamp(),
  constraint challenge_ingress_sessions_assignment_fkey foreign key (
    assignment_id, course_id
  ) references private.assignments (id, course_id) on delete restrict,
  constraint challenge_ingress_sessions_instance_fkey foreign key (
    instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id
  ) references private.assignment_vm_instances (
    instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id
  ) on delete restrict,
  constraint challenge_ingress_sessions_policy_fkey foreign key (
    assignment_id, policy_revision
  ) references private.assignment_ingress_policies (assignment_id, revision) on delete restrict,
  constraint challenge_ingress_sessions_endpoint_fkey foreign key (
    worker_host_id, endpoint_generation
  ) references private.worker_ingress_endpoints (
    worker_host_id, endpoint_generation
  ) on delete restrict,
  constraint challenge_ingress_sessions_service_check check (service_name = 'main'),
  constraint challenge_ingress_sessions_limits_check check (
    max_input_bytes > 0
    and max_output_bytes > 0
    and ingress_input_bytes between 0 and max_input_bytes
    and ingress_output_bytes between 0 and max_output_bytes
    and worker_input_bytes between 0 and max_input_bytes
    and worker_output_bytes between 0 and max_output_bytes
  ),
  constraint challenge_ingress_sessions_reason_check check (
    (outcome is null or (outcome = btrim(outcome) and char_length(outcome) between 1 and 64))
    and (close_reason is null or (close_reason = btrim(close_reason) and char_length(close_reason) between 1 and 255))
  ),
  constraint challenge_ingress_sessions_lifecycle_check check (
    (state = 'reserved' and activated_at is null and worker_process_generation is null
      and worker_lease_expires_at is null and ingress_closed_at is null
      and worker_closed_at is null and closed_at is null)
    or (state = 'active' and activated_at is not null and worker_process_generation is not null
      and worker_lease_expires_at is not null and ingress_closed_at is null
      and worker_closed_at is null and closed_at is null)
    or (state = 'closing' and closed_at is null)
    or (state = 'closed' and closed_at is not null)
  )
);

create index challenge_ingress_sessions_profile_assignment_admitted_idx
  on private.challenge_ingress_sessions (profile_id, assignment_id, admitted_at desc);
create index challenge_ingress_sessions_ingress_lease_idx
  on private.challenge_ingress_sessions (ingress_host_id, state, ingress_lease_expires_at)
  where state in ('reserved', 'active', 'closing');
create index challenge_ingress_sessions_worker_lease_idx
  on private.challenge_ingress_sessions (worker_host_id, state, worker_lease_expires_at)
  where state in ('active', 'closing');
create index challenge_ingress_sessions_instance_state_idx
  on private.challenge_ingress_sessions (instance_id, instance_incarnation, state);

create trigger challenge_ingress_sessions_set_updated_at
before update on private.challenge_ingress_sessions
for each row execute function private.set_updated_at();

-- Policy revisions are historical authorization evidence and never mutate.
create trigger assignment_ingress_policies_reject_mutation
before update or delete on private.assignment_ingress_policies
for each row execute function private.reject_mutation();

create function private.new_challenge_ticket()
returns table (token text, token_digest bytea)
language sql
volatile
set search_path = ''
as $function$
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

create function private.ensure_learner_challenge_credential(p_profile_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.ensure_membership_challenge_credential()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.role = 'learner' and new.status = 'active'
    and (tg_op = 'INSERT' or old.role is distinct from new.role or old.status is distinct from new.status)
  then
    perform private.ensure_learner_challenge_credential(new.profile_id);
  end if;
  return new;
end
$function$;

create trigger course_memberships_ensure_challenge_credential
after insert or update of role, status on public.course_memberships
for each row execute function private.ensure_membership_challenge_credential();

create function private.backfill_learner_challenge_credentials(
  p_after_profile_id uuid default null,
  p_limit integer default 500
)
returns table (processed integer, last_profile_id uuid)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function public.get_my_challenge_ticket()
returns table (ticket text, generation integer, created_at timestamptz, rotated_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $function$
  select credential.token, credential.generation::integer,
    credential.created_at, credential.rotated_at
  from private.learner_challenge_credentials as credential
  where credential.profile_id = private.current_profile_id()
    and credential.revoked_at is null
$function$;

create function public.rotate_my_challenge_ticket(p_expected_generation integer)
returns table (ticket text, generation integer, created_at timestamptz, rotated_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.publish_assignment_ingress_policy(
  p_assignment_id uuid,
  p_override jsonb default '{}'::jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.initialize_assignment_ingress_policy()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  perform private.publish_assignment_ingress_policy(new.id, '{}'::jsonb);
  return new;
end
$function$;

create trigger assignments_initialize_ingress_policy
after insert on private.assignments
for each row execute function private.initialize_assignment_ingress_policy();

create function private.backfill_assignment_ingress_policies(
  p_after_assignment_id uuid default null,
  p_limit integer default 500
)
returns table (processed integer, last_assignment_id uuid)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.register_ingress_host(
  p_ingress_host_id uuid,
  p_database_login_role name,
  p_host_label text,
  p_expected_peer_uid bigint
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.current_ingress_host_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $function$
  select host.ingress_host_id
  from private.ingress_hosts as host
  where host.database_login_role = session_user::name
    and host.status <> 'disabled'
$function$;

create function private.start_ingress_process(p_process_generation uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.register_worker_ingress_endpoint(
  p_endpoint_id uuid,
  p_worker_host_id uuid,
  p_endpoint_generation uuid,
  p_transport private.ingress_transport_kind,
  p_unix_socket_path text default null,
  p_expected_peer_uid bigint default null,
  p_remote_host text default null,
  p_remote_port integer default null,
  p_remote_peer_identity text default null,
  p_enabled boolean default false
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.set_worker_ingress_endpoint_enabled(
  p_endpoint_id uuid,
  p_expected_generation uuid,
  p_enabled boolean
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.bind_ingress_worker_endpoint(
  p_ingress_host_id uuid,
  p_endpoint_id uuid
)
returns void
language sql
security definer
set search_path = ''
as $function$
  insert into private.ingress_allowed_worker_endpoints (ingress_host_id, endpoint_id)
  values (p_ingress_host_id, p_endpoint_id)
  on conflict (ingress_host_id, endpoint_id) do nothing
$function$;

create function private.challenge_execution_eligible(
  p_profile_id uuid,
  p_assignment_id uuid,
  p_course_id uuid,
  p_now timestamptz default clock_timestamp()
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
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

-- Resolve expired observations before concurrency accounting. An unclaimed
-- reservation has no worker relay to confirm; its worker side is therefore
-- complete when the ingress reservation lease expires.
create function private.reap_challenge_ingress_sessions(
  p_profile_id uuid,
  p_assignment_id uuid,
  p_now timestamptz default clock_timestamp()
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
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

create function public.get_my_challenge_connection_status()
returns table (
  assignment_id uuid,
  assignment_key text,
  vm_state private.assignment_vm_instance_state,
  connection_host text,
  connection_port integer,
  challenge_enabled boolean,
  max_concurrent_sessions integer,
  remaining_admissions integer,
  retry_at timestamptz,
  session_duration_seconds integer,
  idle_timeout_seconds integer,
  max_input_bytes bigint,
  max_output_bytes bigint,
  last_outcome text,
  last_outcome_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $function$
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

-- Combine learner-owned generation and VM state into the small lifecycle the
-- course UI needs. Worker error text stays private; generation_id is the
-- support correlation reference for terminal failures.
create function public.get_my_assignment_lab_status(
  p_assignment_id uuid
)
returns table (
  assignment_id uuid,
  assignment_key text,
  assignment_version text,
  lab_state public.assignment_lab_state,
  generation_id uuid,
  instance_id uuid,
  requested_at timestamptz,
  failure_code text,
  support_reference text
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_actor_profile_id uuid;
  v_assignment record;
  v_generation private.assignment_generations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_build_status private.assignment_generation_operation_status;
  v_provision_status private.assignment_generation_operation_status;
  v_lab_state public.assignment_lab_state;
  v_failure_code text;
begin
  v_actor_profile_id := private.current_profile_id();

  select assignment.id,
         assignment.assignment_key,
         version.assignment_version
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.availability = 'enabled'
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
   and version.backend = 'vm'
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.backend = 'vm'
  order by generation.requested_at desc, generation.generation_id desc
  limit 1;

  if not found then
    return query select
      v_assignment.id,
      v_assignment.assignment_key::text,
      v_assignment.assignment_version::text,
      'not_started'::public.assignment_lab_state,
      null::uuid,
      null::uuid,
      null::timestamptz,
      null::text,
      null::text;
    return;
  end if;

  select instance.*
  into v_instance
  from private.assignment_vm_instances as instance
  where instance.generation_id = v_generation.generation_id;

  select operation.status
  into v_build_status
  from private.assignment_generation_operations as operation
  where operation.generation_id = v_generation.generation_id
    and operation.operation_kind = 'build_assignment_artifact';

  select operation.status
  into v_provision_status
  from private.assignment_generation_operations as operation
  where operation.generation_id = v_generation.generation_id
    and operation.operation_kind = 'provision_vm';

  if v_instance.state = 'ready' and v_instance.expires_at > clock_timestamp() then
    v_lab_state := 'ready';
  elsif v_instance.state = 'cleanup_pending'
    or (v_instance.state = 'ready' and v_instance.expires_at <= clock_timestamp())
  then
    v_lab_state := 'stopping';
  elsif v_instance.state = 'provisioning' or v_provision_status = 'claimed' then
    v_lab_state := 'provisioning';
  elsif v_generation.status = 'failed' then
    v_lab_state := 'failed';
    v_failure_code := case
      when v_provision_status = 'failed' then 'vm_provision_failed'
      when v_build_status = 'failed' then 'artifact_build_failed'
      else 'lab_failed'
    end;
  elsif v_generation.status in ('cancelled', 'superseded')
    or v_instance.state = 'stopped'
    or v_generation.status = 'ready'
  then
    v_lab_state := 'stopped';
  elsif v_provision_status = 'queued' or v_build_status = 'completed' then
    v_lab_state := 'waiting_for_capacity';
  else
    v_lab_state := 'building';
  end if;

  return query select
    v_assignment.id,
    v_assignment.assignment_key::text,
    v_assignment.assignment_version::text,
    v_lab_state,
    v_generation.generation_id,
    v_instance.instance_id,
    v_generation.requested_at,
    v_failure_code,
    case when v_lab_state = 'failed' then v_generation.generation_id::text else null end;
end
$function$;

create function private.end_challenge_assignment_execution(
  p_profile_id uuid,
  p_assignment_id uuid,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.close_membership_challenge_sessions()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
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

create trigger course_memberships_close_challenge_sessions
after update of role, status on public.course_memberships
for each row execute function private.close_membership_challenge_sessions();

create function private.close_completed_challenge_execution()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if old.generation_locked_at is null and new.generation_locked_at is not null then
    perform private.end_challenge_assignment_execution(
      new.profile_id, new.assignment_id, 'assignment completed'
    );
  end if;
  return new;
end
$function$;

create trigger assignment_learner_states_close_completed_execution
after update of generation_locked_at on private.assignment_learner_states
for each row execute function private.close_completed_challenge_execution();

create function private.close_archived_offering_execution()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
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

create trigger courses_close_archived_challenge_execution
after update of status on public.courses
for each row execute function private.close_archived_offering_execution();

comment on table private.learner_challenge_credentials is
  'One reusable opaque account ticket; plaintext is available only through owner-scoped HTTPS RPCs.';
comment on table private.assignment_ingress_policies is
  'Immutable resolved challenge-ingress policy revisions for offering assignments.';
comment on table private.assignment_ingress_accounting is
  'Durable teaching admission state keyed only by learner profile and assignment.';
comment on table private.ingress_hosts is
  'Operator-managed ingress identities derived from dedicated PostgreSQL logins.';
comment on table private.worker_ingress_endpoints is
  'Versioned worker transport endpoints; remote mTLS rows are disabled metadata only.';
comment on table private.challenge_ingress_sessions is
  'Durable idempotent admission reservations and independently leased relay observations.';

create function private.current_challenge_relay_side()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $function$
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

create function private.renew_challenge_sessions(
  p_process_generation uuid,
  p_reports jsonb
)
returns table (
  session_id uuid,
  renewed boolean,
  result_code text,
  lease_expires_at timestamptz,
  hard_deadline_at timestamptz,
  idle_timeout_seconds integer,
  max_input_bytes bigint,
  max_output_bytes bigint
)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.close_challenge_sessions(
  p_process_generation uuid,
  p_reports jsonb
)
returns table (session_id uuid, state private.challenge_ingress_session_state)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.admit_challenge_connection(
  p_token_digest bytea,
  p_session_id uuid,
  p_process_generation uuid
)
returns table (
  admitted boolean,
  result_code text,
  retry_at timestamptz,
  session_id uuid,
  endpoint_id uuid,
  endpoint_generation uuid,
  unix_socket_path text,
  expected_peer_uid bigint,
  hard_deadline_at timestamptz,
  idle_timeout_seconds integer,
  max_input_bytes bigint,
  max_output_bytes bigint,
  policy_revision integer
)
language plpgsql
security definer
set search_path = ''
as $function$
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

create function private.claim_worker_challenge_session(
  p_session_id uuid,
  p_process_generation uuid
)
returns table (
  claimed boolean,
  result_code text,
  instance_id uuid,
  instance_incarnation uuid,
  service_name text,
  hard_deadline_at timestamptz,
  idle_timeout_seconds integer,
  max_input_bytes bigint,
  max_output_bytes bigint,
  worker_lease_expires_at timestamptz,
  expected_ingress_peer_uid bigint
)
language plpgsql
security definer
set search_path = ''
as $function$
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
