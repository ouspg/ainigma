-- Durable ingress authorization, policy, routing, and session state.
-- PostgreSQL owns admission and leases. Neither relay holds database locks
-- while opening sockets or forwarding participant payloads.

create type private.ingress_session_state as enum (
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

alter table private.tasks
  add column ingress_policy_revision private.positive_integer;

create table private.ingress_tickets (
  profile_id uuid primary key references public.profiles (id) on delete restrict,
  token text not null,
  token_digest private.sha256_digest not null unique,
  generation private.positive_integer not null default 1,
  revoked_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  rotated_at timestamptz,
  updated_at timestamptz not null default clock_timestamp(),
  constraint ingress_tickets_token_check check (
    char_length(token) = 48
    and token ~ '^ain1_[A-Za-z0-9_-]{43}$'
  ),
  constraint ingress_tickets_rotation_check check (
    (generation = 1 and rotated_at is null)
    or (generation > 1 and rotated_at is not null)
  )
);

create trigger ingress_tickets_set_updated_at
before update on private.ingress_tickets
for each row execute function private.set_updated_at();

-- An issuer may hold one current ticket per managed participant. Only the
-- digest is stored. Historical one-use grants have no issuer and fail closed.
create table private.managed_ingress_grants (
  token_digest private.sha256_digest primary key,
  profile_id uuid not null references private.managed_participants (profile_id) on delete restrict,
  instance_id uuid not null references private.task_instances (instance_id) on delete restrict,
  expires_at timestamptz not null,
  issuer_id uuid,
  unique (issuer_id, profile_id)
);

create index managed_ingress_grants_profile_idx on private.managed_ingress_grants (profile_id);

create table private.task_ingress_policies (
  task_id uuid not null references private.tasks (id) on delete restrict,
  revision private.positive_integer not null,
  enabled boolean not null,
  rate_limit_enabled boolean not null default true,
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
  primary key (task_id, revision),
  constraint task_ingress_policies_limits_check check (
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

alter table private.tasks
  add constraint tasks_ingress_policy_fkey
  foreign key (id, ingress_policy_revision)
  references private.task_ingress_policies (task_id, revision)
  deferrable initially deferred;

create table private.task_ingress_accounting (
  profile_id uuid not null references public.profiles (id) on delete restrict,
  task_id uuid not null references private.tasks (id) on delete restrict,
  applied_revision private.positive_integer not null,
  bucket_tokens numeric not null,
  bucket_updated_at timestamptz not null,
  strikes private.nonnegative_integer not null default 0,
  last_violation_at timestamptz,
  restriction_started_at timestamptz,
  restriction_until timestamptz,
  updated_at timestamptz not null default clock_timestamp(),
  primary key (profile_id, task_id),
  constraint task_ingress_accounting_policy_fkey foreign key (
    task_id, applied_revision
  ) references private.task_ingress_policies (task_id, revision) on delete restrict,
  constraint task_ingress_accounting_bucket_check check (bucket_tokens >= 0),
  constraint task_ingress_accounting_restriction_check check (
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
  database_login_role private.database_login_role not null unique,
  expected_peer_uid private.unix_uid not null,
  host_label private.host_label not null,
  status private.ingress_host_status not null default 'active',
  current_process_generation uuid,
  last_seen_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp()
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
  expected_peer_uid private.unix_uid,
  remote_host private.network_host,
  remote_port private.network_port,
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
      and remote_port is not null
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

-- A route belongs to a specific sandbox host. Another worker on the same
-- track may have no listener, no authorized ingress or an expired heartbeat.
create function private.worker_route_ready(p_worker_host_id uuid)
returns boolean language sql stable set search_path = ''
begin atomic
  select exists (
    select from private.worker_hosts h
    join private.worker_ingress_endpoints e using (worker_host_id)
    join private.ingress_allowed_worker_endpoints route using (endpoint_id)
    join private.ingress_hosts i using (ingress_host_id)
    where h.worker_host_id = p_worker_host_id and h.worker_kind = 'instance_worker'
      and h.status = 'active' and i.status = 'active' and e.enabled and e.transport = 'local_unix'
      and h.current_process_generation is not null and i.current_process_generation is not null
      and private.worker_recent(h.last_seen_at) and private.worker_recent(i.last_seen_at)
  );
end;

create table private.ingress_sessions (
  session_id uuid primary key,
  profile_id uuid not null references public.profiles (id) on delete restrict,
  task_id uuid not null,
  offering_id uuid not null,
  -- Teaching sessions pin a generation. Managed sessions pin the exact
  -- digest so replacing or deleting a grant also fences existing sessions.
  ticket_generation private.positive_integer,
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
  state private.ingress_session_state not null default 'reserved',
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
  managed_ticket_digest private.sha256_digest,
  -- Both are null only for historical sessions with a consumed grant.
  constraint ingress_sessions_ticket_check check (ticket_generation is null or managed_ticket_digest is null),
  constraint ingress_sessions_task_fkey foreign key (
    task_id, offering_id
  ) references private.tasks (id, offering_id) on delete restrict,
  constraint ingress_sessions_instance_fkey foreign key (
    instance_id, instance_incarnation, generation_id, profile_id, task_id, offering_id
  ) references private.task_instances (
    instance_id, instance_incarnation, generation_id, profile_id, task_id, offering_id
  ) on delete restrict,
  constraint ingress_sessions_policy_fkey foreign key (
    task_id, policy_revision
  ) references private.task_ingress_policies (task_id, revision) on delete restrict,
  constraint ingress_sessions_endpoint_fkey foreign key (
    worker_host_id, endpoint_generation
  ) references private.worker_ingress_endpoints (
    worker_host_id, endpoint_generation
  ) on delete restrict,
  constraint ingress_sessions_service_check check (service_name = 'main'),
  constraint ingress_sessions_limits_check check (
    max_input_bytes > 0
    and max_output_bytes > 0
    and ingress_input_bytes between 0 and max_input_bytes
    and ingress_output_bytes between 0 and max_output_bytes
    and worker_input_bytes between 0 and max_input_bytes
    and worker_output_bytes between 0 and max_output_bytes
  ),
  constraint ingress_sessions_reason_check check (
    (outcome is null or (outcome = btrim(outcome) and char_length(outcome) between 1 and 64))
    and (close_reason is null or (close_reason = btrim(close_reason) and char_length(close_reason) between 1 and 255))
  ),
  constraint ingress_sessions_lifecycle_check check (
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

create index ingress_sessions_profile_task_admitted_idx
  on private.ingress_sessions (profile_id, task_id, admitted_at desc);
create index ingress_sessions_ingress_lease_idx
  on private.ingress_sessions (ingress_host_id, state, ingress_lease_expires_at)
  where state in ('reserved', 'active', 'closing');
create index ingress_sessions_worker_lease_idx
  on private.ingress_sessions (worker_host_id, state, worker_lease_expires_at)
  where state in ('active', 'closing');
create index ingress_sessions_instance_state_idx
  on private.ingress_sessions (instance_id, instance_incarnation, state);

create trigger ingress_sessions_set_updated_at
before update on private.ingress_sessions
for each row execute function private.set_updated_at();

-- Policy revisions are historical authorization evidence and never mutate.
create trigger task_ingress_policies_reject_mutation
before update or delete on private.task_ingress_policies
for each row execute function private.reject_mutation();

create function private.new_ingress_ticket()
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

create function private.ensure_ingress_ticket(p_profile_id uuid)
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
    from private.active_participants as membership
    where membership.profile_id = p_profile_id
  ) or exists (select 1 from private.managed_participants where profile_id = p_profile_id) then
    raise sqlstate 'PT409' using message = 'active_participant_membership_required';
  end if;

  select generated.* into strict v_ticket
  from private.new_ingress_ticket() as generated;
  insert into private.ingress_tickets (
    profile_id, token, token_digest
  ) values (
    p_profile_id, v_ticket.token, v_ticket.token_digest
  )
  on conflict (profile_id) do nothing
  returning generation into v_generation;

  if v_generation is null then
    select ingress_ticket.generation into strict v_generation
    from private.ingress_tickets as ingress_ticket
    where ingress_ticket.profile_id = p_profile_id;
  end if;
  return v_generation;
end
$function$;

create function private.ensure_membership_ingress_ticket()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.role = 'participant' and new.status = 'active'
    and (tg_op = 'INSERT' or old.role is distinct from new.role or old.status is distinct from new.status)
    and not exists (select 1 from private.managed_participants where profile_id = new.profile_id)
  then
    perform private.ensure_ingress_ticket(new.profile_id);
  end if;
  return new;
end
$function$;

create trigger offering_memberships_ensure_ingress_ticket
after insert or update of role, status on public.offering_memberships
for each row execute function private.ensure_membership_ingress_ticket();

create function private.backfill_ingress_tickets(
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
    from private.active_participants as membership
    where (p_after_profile_id is null or membership.profile_id > p_after_profile_id)
      and not exists (
        select 1 from private.managed_participants as managed where managed.profile_id = membership.profile_id
      )
    order by membership.profile_id
    limit p_limit
  loop
    perform private.ensure_ingress_ticket(v_profile_id);
    v_processed := v_processed + 1;
    v_last := v_profile_id;
  end loop;
  return query select v_processed, v_last;
end
$function$;

create function public.get_my_ingress_ticket()
returns table (ticket text, generation integer, created_at timestamptz, rotated_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $function$
  select ingress_ticket.token, ingress_ticket.generation::integer,
    ingress_ticket.created_at, ingress_ticket.rotated_at
  from private.ingress_tickets as ingress_ticket
  where ingress_ticket.profile_id = private.current_profile_id()
    and ingress_ticket.revoked_at is null
$function$;

create function public.rotate_my_ingress_ticket(p_expected_generation integer)
returns table (ticket text, generation integer, created_at timestamptz, rotated_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_ingress_ticket private.ingress_tickets%rowtype;
  v_ticket record;
  v_offering_id uuid;
begin
  if p_expected_generation is null or p_expected_generation < 1 then
    raise sqlstate 'PT400' using message = 'invalid_ingress_ticket_generation';
  end if;
  -- Rotation closes the profile's live sessions in every offering, so it locks
  -- those participants first, in lock order (24_task_operations), and the
  -- ticket after them, as admission does. An admission that then waits
  -- for the ticket sees it rotated.
  for v_offering_id in
    select distinct session.offering_id
    from private.ingress_sessions as session
    where session.profile_id = v_profile_id
      and session.state in ('reserved', 'active')
    order by session.offering_id
  loop
    perform private.lock_participant(v_offering_id, v_profile_id);
  end loop;
  select ingress_ticket.* into v_ingress_ticket
  from private.ingress_tickets as ingress_ticket
  where ingress_ticket.profile_id = v_profile_id
  for update;
  if not found then
    raise sqlstate 'PT404' using message = 'ingress_ticket_not_found';
  end if;

  if v_ingress_ticket.generation = p_expected_generation + 1 then
    return query select v_ingress_ticket.token, v_ingress_ticket.generation::integer,
      v_ingress_ticket.created_at, v_ingress_ticket.rotated_at;
    return;
  end if;
  if v_ingress_ticket.generation <> p_expected_generation then
    raise sqlstate 'PT409' using message = 'ingress_ticket_generation_conflict';
  end if;

  select generated.* into strict v_ticket
  from private.new_ingress_ticket() as generated;
  update private.ingress_tickets as ingress_ticket
  set token = v_ticket.token,
      token_digest = v_ticket.token_digest,
      generation = ingress_ticket.generation + 1,
      revoked_at = null,
      rotated_at = clock_timestamp()
  where ingress_ticket.profile_id = v_profile_id
  returning ingress_ticket.* into v_ingress_ticket;

  update private.ingress_sessions as session
  set state = 'closing', outcome = 'ticket_rotated', close_reason = 'challenge ticket rotated'
  where session.profile_id = v_profile_id
    and session.state in ('reserved', 'active');

  return query select v_ingress_ticket.token, v_ingress_ticket.generation::integer,
    v_ingress_ticket.created_at, v_ingress_ticket.rotated_at;
end
$function$;

create function private.publish_task_ingress_policy(
  p_task_id uuid,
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
  v_rate_limit_enabled boolean := true;
  v_max_concurrent integer := 8;
  v_refill_tokens integer := 60;
  v_refill_period integer := 60;
  v_bucket_capacity integer := 60;
  v_hour_limit integer := 1000;
  v_duration integer := 300;
  v_idle integer := 120;
  v_input bigint := 1048576;
  v_output bigint := 8388608;
  v_cooldown_initial integer := 5;
  v_cooldown_second integer := 15;
  v_cooldown_max integer := 60;
  v_strike_decay integer := 300;
begin
  if p_task_id is null
    or not private.jsonb_matches_object_shape(
      v_override,
      '{}'::jsonb,
      '{"enabled":"boolean","rate_limit_enabled":"boolean","max_concurrent_sessions":"number","refill_tokens":"number","refill_period_seconds":"number","bucket_capacity":"number","rolling_hour_limit":"number","session_duration_seconds":"number","idle_timeout_seconds":"number","max_input_bytes":"number","max_output_bytes":"number","cooldown_initial_seconds":"number","cooldown_second_seconds":"number","cooldown_max_seconds":"number","strike_decay_seconds":"number"}'::jsonb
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
    v_rate_limit_enabled := coalesce((v_override->>'rate_limit_enabled')::boolean, v_rate_limit_enabled);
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

  -- A policy is offering configuration: publishing it waits for, and then
  -- excludes, the offering's admissions and renewals.
  perform 1
  from public.offerings as offering
  join private.tasks as task on task.offering_id = offering.id
  where task.id = p_task_id
  for no key update of offering;
  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  select policy.revision::integer into v_revision
  from private.task_ingress_policies as policy
  where policy.task_id = p_task_id
    and policy.enabled = v_enabled
    and policy.rate_limit_enabled = v_rate_limit_enabled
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
    from private.task_ingress_policies as policy
    where policy.task_id = p_task_id;
    insert into private.task_ingress_policies (
      task_id, revision, enabled, rate_limit_enabled, max_concurrent_sessions,
      refill_tokens, refill_period_seconds, bucket_capacity, rolling_hour_limit,
      session_duration_seconds, idle_timeout_seconds, max_input_bytes, max_output_bytes,
      cooldown_initial_seconds, cooldown_second_seconds, cooldown_max_seconds,
      strike_decay_seconds
    ) values (
      p_task_id, v_revision, v_enabled, v_rate_limit_enabled, v_max_concurrent,
      v_refill_tokens, v_refill_period, v_bucket_capacity, v_hour_limit,
      v_duration, v_idle, v_input, v_output,
      v_cooldown_initial, v_cooldown_second, v_cooldown_max, v_strike_decay
    );
  end if;

  update private.tasks as task
  set ingress_policy_revision = v_revision
  where task.id = p_task_id
    and task.ingress_policy_revision is distinct from v_revision;
  return v_revision;
end
$function$;

create function private.initialize_task_ingress_policy()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  perform private.publish_task_ingress_policy(new.id, '{}'::jsonb);
  return new;
end
$function$;

create trigger tasks_initialize_ingress_policy
after insert on private.tasks
for each row execute function private.initialize_task_ingress_policy();

create function private.backfill_task_ingress_policies(
  p_after_task_id uuid default null,
  p_limit integer default 500
)
returns table (processed integer, last_task_id uuid)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_task_id uuid;
  v_processed integer := 0;
  v_last uuid;
begin
  if p_limit is null or p_limit not between 1 and 1000 then
    raise sqlstate 'PT400' using message = 'invalid_backfill_limit';
  end if;
  -- The page is the next tasks by ID. Publishing locks each one's
  -- offering, so the page is processed in lock order (24_task_operations).
  for v_task_id in
    select page.id from (
      select task.id, task.offering_id from private.tasks as task
      where task.ingress_policy_revision is null
        and (p_after_task_id is null or task.id > p_after_task_id)
      order by task.id limit p_limit
    ) as page
    order by page.offering_id, page.id
  loop
    perform private.publish_task_ingress_policy(v_task_id, '{}'::jsonb);
    v_processed := v_processed + 1;
    v_last := greatest(v_last, v_task_id);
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
      last_seen_at = null
  where host.ingress_host_id = v_ingress_host_id
    and host.status = 'active';
  if not found then
    raise sqlstate 'PT403' using message = 'ingress_host_not_active';
  end if;
  return v_ingress_host_id;
end
$function$;

create function private.heartbeat_ingress_process(p_process_generation uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
begin
  update private.ingress_hosts h set last_seen_at = clock_timestamp()
  where h.database_login_role = session_user::name and h.status = 'active'
    and h.current_process_generation = p_process_generation;
  if not found then
    if not exists (select from private.ingress_hosts h
      where h.database_login_role = session_user::name and h.status = 'active') then
      raise sqlstate 'PT403' using message = 'ingress_host_not_active';
    end if;
    raise sqlstate 'PT409' using message = 'ingress_process_fenced';
  end if;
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
      and host.worker_kind = 'instance_worker'
      and (host.offering_id is not null or exists (
        select 1 from private.managed_worker_hosts as scope
        where scope.worker_host_id = host.worker_host_id
      ))
      and host.status <> 'disabled'
  ) then
    raise sqlstate 'PT404' using message = 'instance_worker_not_found';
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

create function private.task_execution_eligible(
  p_profile_id uuid,
  p_task_id uuid,
  p_offering_id uuid,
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
    from private.tasks as task
    join public.offerings as offering
      on offering.id = task.offering_id
    join private.active_participants as membership
      on membership.offering_id = task.offering_id
     and membership.profile_id = p_profile_id
    where task.id = p_task_id
      and task.offering_id = p_offering_id
      and task.availability = 'enabled'
      and offering.status = 'published'
      and private.effective_task_deadline(
        task.id, task.offering_id, p_profile_id
      ) > p_now
      and not private.task_required_answers_complete(
        task.id, p_profile_id
      )
  )
$function$;

create function private.issue_managed_ingress_ticket(
  p_profile_id uuid, p_task_id uuid, p_issuer_id uuid, p_expires_at timestamptz
)
returns table (ticket text, expires_at timestamptz)
language plpgsql set search_path = ''
as $function$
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

-- Claim and renewal check the original credential, including revocations
-- between admission and the worker's first claim.
create function private.ingress_credential_valid(p_session_id uuid)
returns boolean
language sql volatile set search_path = ''
begin atomic
  select exists (
    select 1 from private.ingress_sessions as session
    where session.session_id = p_session_id and case when session.ticket_generation is null then exists (
      select 1 from private.managed_ingress_grants as managed
      where managed.token_digest = session.managed_ticket_digest
        and managed.profile_id = session.profile_id and managed.instance_id = session.instance_id
        and managed.issuer_id is not null and managed.expires_at > clock_timestamp()
        and session.hard_deadline_at <= managed.expires_at
    ) else exists (
      select 1 from private.ingress_tickets as ticket
      where ticket.profile_id = session.profile_id and ticket.generation = session.ticket_generation
        and ticket.revoked_at is null
    ) end
  );
end;

-- Resolve expired observations before concurrency accounting. An unclaimed
-- reservation has no worker relay to confirm; its worker side is therefore
-- complete when the ingress reservation lease expires.
create function private.reap_ingress_sessions(
  p_profile_id uuid,
  p_task_id uuid,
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
  update private.ingress_sessions as session
  set state = 'closed',
      ingress_closed_at = coalesce(session.ingress_closed_at, p_now),
      worker_closed_at = coalesce(session.worker_closed_at, p_now),
      outcome = coalesce(session.outcome, 'reservation_expired'),
      close_reason = coalesce(session.close_reason, 'reservation authorization lease expired'),
      closed_at = coalesce(session.closed_at, p_now)
  where session.profile_id = p_profile_id
    and session.task_id = p_task_id
    and session.state in ('reserved', 'closing')
    and session.worker_process_generation is null
    and least(session.ingress_lease_expires_at, session.hard_deadline_at) <= p_now;
  get diagnostics v_count = row_count;

  update private.ingress_sessions as session
  set state = case
        when (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= p_now)
         and (session.worker_closed_at is not null or session.worker_lease_expires_at <= p_now)
        then 'closed'::private.ingress_session_state
        else 'closing'::private.ingress_session_state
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
    and session.task_id = p_task_id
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

create function public.get_my_ingress_connection_status()
returns table (
  task_id uuid,
  task_key text,
  instance_state private.task_instance_state,
  connection_host text,
  connection_port integer,
  ingress_enabled boolean,
  rate_limit_enabled boolean,
  max_concurrent_sessions integer,
  remaining_admissions integer,
  retry_at timestamptz,
  session_duration_seconds integer,
  idle_timeout_seconds integer,
  max_input_bytes bigint,
  max_output_bytes bigint,
  last_outcome text,
  last_outcome_at timestamptz,
  bucket_capacity integer,
  refill_tokens integer,
  refill_period_seconds integer,
  rolling_hour_limit integer
)
language sql
stable
security definer
set search_path = ''
as $function$
  select
    task.id,
    task.task_key::text,
    instance.state,
    instance.connection_host,
    instance.connection_port,
    policy.enabled,
    policy.rate_limit_enabled,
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
  from private.task_instances as instance
  join private.tasks as task
    on task.id = instance.task_id
   and task.offering_id = instance.offering_id
  join private.task_ingress_policies as policy
    on policy.task_id = task.id
   and policy.revision = task.ingress_policy_revision
  join private.active_participants as membership
    on membership.offering_id = instance.offering_id
   and membership.profile_id = instance.profile_id
  left join private.task_ingress_accounting as accounting
    on accounting.profile_id = instance.profile_id
   and accounting.task_id = instance.task_id
  left join lateral (
    select count(*) as admissions, min(session.admitted_at) + interval '1 hour' as retry_at
    from private.ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.task_id = instance.task_id
      and session.admitted_at > clock_timestamp() - interval '1 hour'
  ) as recent on true
  left join lateral (
    select session.outcome, session.updated_at
    from private.ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.task_id = instance.task_id
      and session.outcome is not null
    order by session.admitted_at desc, session.session_id
    limit 1
  ) as latest on true
  where instance.profile_id = private.current_profile_id()
    and instance.state in ('provisioning', 'ready', 'cleanup_pending')
$function$;

create function private.end_task_execution(
  p_profile_id uuid,
  p_task_id uuid,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if p_profile_id is null or p_task_id is null or p_reason is null
    or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 255
  then
    raise sqlstate 'PT400' using message = 'invalid_task_execution_end';
  end if;
  update private.ingress_sessions as session
  set state = 'closing', outcome = coalesce(session.outcome, 'access_closed'),
      close_reason = coalesce(session.close_reason, p_reason)
  where session.profile_id = p_profile_id
    and session.task_id = p_task_id
    and session.state in ('reserved', 'active');

  update private.task_instances as instance
  set state = 'cleanup_pending', failure_reason = p_reason
  where instance.profile_id = p_profile_id
    and instance.task_id = p_task_id
    and instance.state in ('provisioning', 'ready');
end
$function$;

create function private.close_membership_ingress_sessions()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if old.role = 'participant' and old.status = 'active'
    and (new.role <> 'participant' or new.status <> 'active')
  then
    delete from private.managed_ingress_grants where profile_id = new.profile_id;
    update private.ingress_sessions as session
    set state = 'closing', outcome = coalesce(session.outcome, 'membership_revoked'),
        close_reason = coalesce(session.close_reason, 'active participant membership ended')
    where session.profile_id = new.profile_id
      and session.offering_id = new.offering_id
      and session.state in ('reserved', 'active');
  end if;
  return new;
end
$function$;

create trigger offering_memberships_close_ingress_sessions
after update of role, status on public.offering_memberships
for each row execute function private.close_membership_ingress_sessions();

create function private.close_completed_task_execution()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if old.generation_locked_at is null and new.generation_locked_at is not null then
    perform private.end_task_execution(
      new.profile_id, new.task_id, 'task completed'
    );
  end if;
  return new;
end
$function$;

create trigger task_participant_states_close_completed_execution
after update of generation_locked_at on private.task_participant_states
for each row execute function private.close_completed_task_execution();

create function private.close_archived_offering_execution()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if old.status <> 'archived' and new.status = 'archived' then
    update private.ingress_sessions as session
    set state = 'closing', outcome = coalesce(session.outcome, 'offering_archived'),
        close_reason = coalesce(session.close_reason, 'offering archived')
    where session.offering_id = new.id
      and session.state in ('reserved', 'active');
    update private.task_instances as instance
    set state = 'cleanup_pending', failure_reason = 'offering archived'
    where instance.offering_id = new.id
      and instance.state in ('provisioning', 'ready');
  end if;
  return new;
end
$function$;

create trigger offerings_close_archived_task_execution
after update of status on public.offerings
for each row execute function private.close_archived_offering_execution();

comment on table private.ingress_tickets is
  'One reusable opaque account ticket; plaintext is available only through owner-scoped HTTPS RPCs.';
comment on table private.task_ingress_policies is
  'Immutable resolved ingress policy revisions for offering tasks.';
comment on table private.task_ingress_accounting is
  'Durable teaching admission state keyed only by participant profile and task.';
comment on table private.ingress_hosts is
  'Operator-managed ingress identities derived from dedicated PostgreSQL logins.';
comment on table private.worker_ingress_endpoints is
  'Versioned worker transport endpoints; remote mTLS rows are disabled metadata only.';
comment on table private.ingress_sessions is
  'Durable idempotent admission reservations and independently leased relay observations.';

create function private.current_ingress_relay_side()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_is_ingress boolean := pg_catalog.pg_has_role(session_user, 'ainigma_ingress', 'MEMBER');
  v_is_worker boolean := pg_catalog.pg_has_role(session_user, 'ainigma_instance_worker', 'MEMBER');
begin
  if v_is_ingress = v_is_worker then
    raise sqlstate 'PT403' using message = 'ingress_relay_role_required';
  end if;
  return case when v_is_ingress then 'ingress' else 'worker' end;
end
$function$;

-- Relay reports cross the transport boundary as JSON. Each must name its
-- session and carry nonnegative bigint byte counters; p_shape lists the fields.
-- A valid batch converts to typed rows with jsonb_to_recordset.
create function private.valid_ingress_relay_reports(p_reports jsonb, p_shape jsonb)
returns boolean
language sql
stable
set search_path = ''
as $function$
  select coalesce(pg_catalog.bool_and(
    private.jsonb_matches_object_shape(report.value, p_shape)
    and private.jsonb_is_nonnegative_integer(report.value->'input_bytes')
    and private.jsonb_is_nonnegative_integer(report.value->'output_bytes')
    and pg_catalog.pg_input_is_valid(report.value->>'session_id', 'uuid')
    and pg_catalog.pg_input_is_valid(report.value->>'input_bytes', 'bigint')
    and pg_catalog.pg_input_is_valid(report.value->>'output_bytes', 'bigint')
  ), false)
  from pg_catalog.jsonb_array_elements(p_reports) as report(value)
$function$;

-- Lock hosts only after the participant and its work. Shared locks permit
-- parallel relays, but a process change or route revocation must serialize
-- with the authorization. Return the caller's fence even if its peer is gone.
create function private.lock_ingress_route(p_ingress_host_id uuid, p_worker_host_id uuid)
returns table (
  ingress_caller boolean, ingress_process_generation uuid, expected_ingress_peer_uid bigint,
  worker_caller boolean, worker_process_generation uuid,
  endpoint_id uuid, endpoint_generation uuid, unix_socket_path text, expected_peer_uid bigint
)
language plpgsql set search_path = ''
as $function$
begin
  select host.database_login_role = session_user::name, host.current_process_generation,
    host.expected_peer_uid::bigint
  into ingress_caller, ingress_process_generation, expected_ingress_peer_uid
  from private.ingress_hosts as host
  where host.ingress_host_id = p_ingress_host_id and host.status = 'active'
  for share;

  select host.database_login_role = session_user::name, host.current_process_generation
  into worker_caller, worker_process_generation
  from private.worker_hosts as host
  where host.worker_host_id = p_worker_host_id and host.status = 'active'
    and host.worker_kind = 'instance_worker'
  for share;

  if ingress_process_generation is not null and worker_process_generation is not null then
    select endpoint.endpoint_id, endpoint.endpoint_generation, endpoint.unix_socket_path,
      endpoint.expected_peer_uid::bigint
    into endpoint_id, endpoint_generation, unix_socket_path, expected_peer_uid
    from private.worker_ingress_endpoints as endpoint
    join private.ingress_allowed_worker_endpoints as allowed
      on allowed.endpoint_id = endpoint.endpoint_id and allowed.ingress_host_id = p_ingress_host_id
    where endpoint.worker_host_id = p_worker_host_id
      and endpoint.enabled and endpoint.transport = 'local_unix'
    for share of endpoint, allowed;
  end if;
  return next;
end
$function$;

-- A batch must not wait on another participant while holding a host lock.
-- Keep the set of sessions discovered here so a concurrent new reservation
-- cannot enter the batch without its participant lock.
create function private.lock_ingress_participants(p_reports jsonb)
returns uuid[] language plpgsql set search_path = ''
as $function$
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

create function private.renew_ingress_sessions(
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
  v_locked_sessions uuid[];
  v_route record;
  v_session_id uuid;
  v_known boolean;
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

  v_locked_sessions := private.lock_ingress_participants(p_reports);
  for v_session_id, v_known, v_input_bytes, v_output_bytes in
    select report.session_id, locked.session_id is not null, report.input_bytes, report.output_bytes
    from pg_catalog.jsonb_to_recordset(p_reports)
      as report(session_id uuid, input_bytes bigint, output_bytes bigint)
    left join pg_catalog.unnest(v_locked_sessions) with ordinality as locked(session_id, position)
      on locked.session_id = report.session_id
    order by locked.position, report.session_id
  loop
    if not v_known then
      return query select v_session_id, false, 'session_not_found'::text,
        null::timestamptz, null::timestamptz, null::integer, null::bigint, null::bigint;
      continue;
    end if;
    select session.* into strict v_session
    from private.ingress_sessions as session
    where session.session_id = v_session_id for update;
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

    -- Check both process generations after any wait for cleanup or another
    -- participant operation. Only the authenticated owner may close a session.
    select instance.* into v_instance
    from private.task_instances as instance
    where instance.instance_id = v_session.instance_id
      and instance.instance_incarnation = v_session.instance_incarnation
      and instance.worker_host_id = v_session.worker_host_id
    for update;
    select * into strict v_route
    from private.lock_ingress_route(v_session.ingress_host_id, v_session.worker_host_id);
    if (v_side = 'ingress' and (v_route.ingress_caller is not true
        or v_route.ingress_process_generation is distinct from p_process_generation))
      or (v_side = 'worker' and (v_route.worker_caller is not true
        or v_route.worker_process_generation is distinct from p_process_generation))
    then
      raise sqlstate 'PT409' using message = 'relay_process_fenced';
    end if;
    v_now := clock_timestamp();
    select policy.* into v_policy
    from private.tasks as task
    join private.task_ingress_policies as policy
      on policy.task_id = task.id
     and policy.revision = task.ingress_policy_revision
    where task.id = v_session.task_id;

    if v_session.state <> 'active'
      or v_route.ingress_process_generation is distinct from v_session.ingress_process_generation
      or v_route.worker_process_generation is distinct from v_session.worker_process_generation
      or v_route.endpoint_id is distinct from v_session.endpoint_id
      or v_route.endpoint_generation is distinct from v_session.endpoint_generation
      or (v_side = 'ingress' and v_session.ingress_lease_expires_at <= v_now)
      or (v_side = 'worker' and v_session.worker_lease_expires_at <= v_now)
      or v_session.hard_deadline_at <= v_now
      or not found
      or not v_policy.enabled
      or not private.task_execution_eligible(
        v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
      )
      or not private.ingress_credential_valid(v_session.session_id)
      or not private.instance_worker_serves_generation(v_session.worker_host_id, v_session.generation_id)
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

    if (v_policy.rate_limit_enabled and v_rank > v_policy.max_concurrent_sessions)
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
            case when v_policy.rate_limit_enabled and v_rank > v_policy.max_concurrent_sessions then 'concurrency_tightened' else 'limit_reached' end),
          close_reason = coalesce(session.close_reason,
            case when v_policy.rate_limit_enabled and v_rank > v_policy.max_concurrent_sessions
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

create function private.close_ingress_sessions(
  p_process_generation uuid,
  p_reports jsonb
)
returns table (session_id uuid, state private.ingress_session_state)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_side text;
  v_ingress_id uuid;
  v_worker_id uuid;
  v_current_generation uuid;
  v_locked_sessions uuid[];
  v_session_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_outcome text;
  v_reason text;
  v_session private.ingress_sessions%rowtype;
  v_now timestamptz;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_closure_batch';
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
    '{"session_id":"string","input_bytes":"number","output_bytes":"number","outcome":"string","reason":"string"}')
    or exists (
      select 1
      from pg_catalog.jsonb_to_recordset(p_reports) as report(outcome text, reason text)
      where report.outcome <> pg_catalog.btrim(report.outcome)
        or pg_catalog.char_length(report.outcome) not between 1 and 64
        or report.reason <> pg_catalog.btrim(report.reason)
        or pg_catalog.char_length(report.reason) not between 1 and 255
    )
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_closure_report';
  end if;

  -- A draining process can still close its own sessions after a peer or
  -- route disappears. Fence only the reporting side after the batch lock.
  v_locked_sessions := private.lock_ingress_participants(p_reports);
  if v_side = 'ingress' then
    perform 1 from private.ingress_hosts as host
    where host.ingress_host_id = v_ingress_id and host.database_login_role = session_user::name
      and host.status <> 'disabled' and host.current_process_generation = p_process_generation
    for share;
  else
    perform 1 from private.worker_hosts as host
    where host.worker_host_id = v_worker_id and host.database_login_role = session_user::name
      and host.status <> 'disabled' and host.current_process_generation = p_process_generation
    for share;
  end if;
  if not found then
    raise sqlstate 'PT409' using message = 'relay_process_fenced';
  end if;
  for v_session_id, v_input_bytes, v_output_bytes, v_outcome, v_reason in
    select report.session_id, report.input_bytes, report.output_bytes, report.outcome, report.reason
    from pg_catalog.jsonb_to_recordset(p_reports)
      as report(session_id uuid, input_bytes bigint, output_bytes bigint, outcome text, reason text)
    join pg_catalog.unnest(v_locked_sessions) with ordinality as locked(session_id, position)
      on locked.session_id = report.session_id
    order by locked.position
  loop
    select session.* into v_session
    from private.ingress_sessions as session
    where session.session_id = v_session_id for update;
    if not found then
      continue;
    end if;
    if (v_side = 'ingress' and (
        v_session.ingress_host_id is distinct from v_ingress_id
        or v_session.ingress_process_generation is distinct from p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id is distinct from v_worker_id
        or v_session.worker_process_generation is distinct from p_process_generation
      ))
    then
      raise sqlstate 'PT403' using message = 'ingress_session_owner_mismatch';
    end if;
    if v_input_bytes > v_session.max_input_bytes or v_output_bytes > v_session.max_output_bytes
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
    then
      raise sqlstate 'PT400' using message = 'invalid_ingress_cumulative_counters';
    end if;
    v_now := clock_timestamp();
    if v_side = 'ingress' then
      update private.ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_closed_at = coalesce(session.ingress_closed_at, v_now),
          worker_closed_at = case
            when session.worker_process_generation is null then coalesce(session.worker_closed_at, v_now)
            else session.worker_closed_at end,
          state = case
            when session.worker_process_generation is null
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then 'closed'::private.ingress_session_state
            else 'closing'::private.ingress_session_state end,
          outcome = coalesce(session.outcome, v_outcome),
          close_reason = coalesce(session.close_reason, v_reason),
          closed_at = case
            when session.worker_process_generation is null
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then coalesce(session.closed_at, v_now)
            else session.closed_at end
      where session.session_id = v_session_id
      returning session.* into v_session;
    else
      update private.ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_closed_at = coalesce(session.worker_closed_at, v_now),
          state = case
            when session.ingress_closed_at is not null
              or session.ingress_lease_expires_at <= v_now
            then 'closed'::private.ingress_session_state
            else 'closing'::private.ingress_session_state end,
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

-- Both ingress transports share policy, route selection and accounting.
-- Only the teaching entry point may omit the expected instance.
create function private.reserve_ingress_connection(
  p_token_digest bytea,
  p_session_id uuid,
  p_process_generation uuid,
  p_expected_instance_id uuid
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
set search_path = ''
as $function$
declare
  v_now timestamptz;
  v_ingress private.ingress_hosts%rowtype;
  v_profile_id uuid;
  v_ticket_generation integer;
  v_grant private.managed_ingress_grants%rowtype;
  v_instance private.task_instances%rowtype;
  v_task private.tasks%rowtype;
  v_policy private.task_ingress_policies%rowtype;
  v_route record;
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
    admitted := false;
    result_code := case when p_expected_instance_id is null then 'backend_unavailable' else 'access_closed' end;
    return next; return;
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
  if found then
    select session.* into v_existing
    from private.ingress_sessions as session
    where session.session_id = p_session_id
    for update;
    select * into strict v_route
    from private.lock_ingress_route(v_ingress.ingress_host_id, v_instance.worker_host_id);
    if v_route.ingress_caller is not true then
      raise sqlstate 'PT403' using message = 'ingress_host_not_active';
    end if;
    if v_route.ingress_process_generation is distinct from p_process_generation then
      raise sqlstate 'PT409' using message = 'ingress_process_fenced';
    end if;
  end if;
  v_now := clock_timestamp();
  if v_instance.instance_id is null or v_instance.expires_at <= v_now then
    admitted := false;
    result_code := case when p_expected_instance_id is null then 'backend_unavailable' else 'access_closed' end;
    return next; return;
  end if;
  if v_grant.expires_at <= v_now then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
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
  if v_route.endpoint_id is null
    or not private.instance_worker_serves_generation(v_instance.worker_host_id, v_instance.generation_id)
  then
    admitted := false; result_code := 'route_unavailable'; return next; return;
  end if;

  if v_existing.session_id is not null then
    if v_existing.profile_id <> v_profile_id
      or v_existing.ticket_generation is distinct from v_ticket_generation
      or v_existing.managed_ticket_digest is distinct from v_grant.token_digest
      or v_existing.instance_id <> v_instance.instance_id
      or v_existing.ingress_host_id <> v_ingress.ingress_host_id
      or v_existing.ingress_process_generation <> p_process_generation
    then
      admitted := false; result_code := 'connection_id_conflict'; return next; return;
    end if;
    if v_existing.worker_host_id <> v_instance.worker_host_id
      or v_existing.endpoint_id <> v_route.endpoint_id
      or v_existing.endpoint_generation <> v_route.endpoint_generation
      or (v_existing.worker_process_generation is not null
        and v_existing.worker_process_generation is distinct from v_route.worker_process_generation)
    then
      admitted := false; result_code := 'route_unavailable'; return next; return;
    end if;
    return query select v_existing.state in ('reserved', 'active'),
      case when v_existing.state in ('reserved', 'active') then 'admitted' else 'session_closed' end,
      null::timestamptz, v_existing.session_id, v_existing.endpoint_id,
      v_existing.endpoint_generation, v_route.unix_socket_path, v_route.expected_peer_uid,
      v_existing.hard_deadline_at, v_existing.idle_timeout_seconds::integer,
      v_existing.max_input_bytes, v_existing.max_output_bytes,
      v_existing.policy_revision::integer;
    return;
  end if;

  perform private.reap_ingress_sessions(
    v_profile_id, v_task.id, v_now
  );
  if v_policy.rate_limit_enabled then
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
  end if;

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
    v_route.endpoint_id, v_route.endpoint_generation, v_policy.revision,
    v_now, v_hard_deadline, v_policy.idle_timeout_seconds,
    v_policy.max_input_bytes, v_policy.max_output_bytes,
    least(v_now + interval '30 seconds', v_hard_deadline, v_instance.expires_at)
  );

  return query select true, 'admitted'::text, null::timestamptz,
    p_session_id, v_route.endpoint_id, v_route.endpoint_generation,
    v_route.unix_socket_path, v_route.expected_peer_uid, v_hard_deadline,
    v_policy.idle_timeout_seconds::integer, v_policy.max_input_bytes,
    v_policy.max_output_bytes, v_policy.revision::integer;
end
$function$;

create function private.admit_ingress_connection(
  p_token_digest bytea, p_session_id uuid, p_process_generation uuid
)
returns table (
  admitted boolean, result_code text, retry_at timestamptz, session_id uuid,
  endpoint_id uuid, endpoint_generation uuid, unix_socket_path text, expected_peer_uid bigint,
  hard_deadline_at timestamptz, idle_timeout_seconds integer,
  max_input_bytes bigint, max_output_bytes bigint, policy_revision integer
)
language sql security definer set search_path = ''
begin atomic
  select * from private.reserve_ingress_connection(p_token_digest, p_session_id, p_process_generation, null);
end;

create function private.admit_managed_ingress_connection(
  p_token_digest bytea, p_session_id uuid, p_process_generation uuid, p_expected_instance_id uuid
)
returns table (
  admitted boolean, result_code text, retry_at timestamptz, session_id uuid,
  endpoint_id uuid, endpoint_generation uuid, unix_socket_path text, expected_peer_uid bigint,
  hard_deadline_at timestamptz, idle_timeout_seconds integer,
  max_input_bytes bigint, max_output_bytes bigint, policy_revision integer
)
language plpgsql security definer set search_path = ''
as $function$
begin
  if p_expected_instance_id is null then
    raise sqlstate 'PT400' using message = 'invalid_ingress_admission_request';
  end if;
  return query select * from private.reserve_ingress_connection(
    p_token_digest, p_session_id, p_process_generation, p_expected_instance_id
  );
end
$function$;

create function private.claim_worker_ingress_session(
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
  expected_ingress_peer_uid bigint,
  managed_image_digest text,
  managed_deadline_epoch bigint
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_now timestamptz;
  v_worker private.worker_hosts%rowtype;
  v_session private.ingress_sessions%rowtype;
  v_instance private.task_instances%rowtype;
  v_route record;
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
  select session.* into strict v_session
  from private.ingress_sessions as session
  where session.session_id = p_session_id for update;
  if v_session.worker_host_id <> v_worker.worker_host_id then
    raise sqlstate 'PT403' using message = 'ingress_session_worker_mismatch';
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.instance_id = v_session.instance_id
    and instance.instance_incarnation = v_session.instance_incarnation
    and instance.worker_host_id = v_worker.worker_host_id
  for update;
  select * into strict v_route
  from private.lock_ingress_route(v_session.ingress_host_id, v_session.worker_host_id);
  if v_route.worker_caller is not true then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_route.worker_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  if not private.instance_worker_serves_generation(v_worker.worker_host_id, v_session.generation_id) then
    raise sqlstate 'PT403' using message = 'ingress_session_worker_mismatch';
  end if;
  if v_session.state <> 'reserved' then
    return query select false, 'session_not_claimable'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint, null::text, null::bigint;
    return;
  end if;
  -- A recovered container must still match the generation admitted here.
  -- Never accept its self-reported labels as the source of authorization.
  if v_session.ticket_generation is null then
    select image.image_digest, floor(extract(epoch from v_instance.expires_at))::bigint
    into managed_image_digest, managed_deadline_epoch
    from private.task_instance_images as image
    where image.generation_id = v_instance.generation_id
      and image.image_ref = 'sha256:' || image.image_digest;
  end if;
  v_now := clock_timestamp();
  if v_session.ingress_lease_expires_at <= v_now or v_session.hard_deadline_at <= v_now
    or v_route.ingress_process_generation is distinct from v_session.ingress_process_generation
    or v_route.endpoint_id is distinct from v_session.endpoint_id
    or v_route.endpoint_generation is distinct from v_session.endpoint_generation
    or (v_session.ticket_generation is null and managed_image_digest is null)
    or not private.task_execution_eligible(
      v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
    )
    or not private.ingress_credential_valid(v_session.session_id)
    or v_instance.instance_id is null
    or v_instance.state <> 'ready'
    or v_instance.expires_at <= v_now
  then
    update private.ingress_sessions as session
    set state = 'closing', outcome = 'claim_denied', worker_closed_at = v_now,
        close_reason = 'session authorization changed before backend claim'
    where session.session_id = p_session_id;
    return query select false, 'authorization_expired'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint, null::text, null::bigint;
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
    v_session.worker_lease_expires_at, v_route.expected_ingress_peer_uid,
    managed_image_digest, managed_deadline_epoch;
end
$function$;
