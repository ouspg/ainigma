-- Operators and their agents share a maintenance-assigned scope. It can name
-- an individual track or a catalog. Manifest keys always name actual tracks.
create table private.range_operators (
  user_id uuid primary key references auth.users (id) on delete cascade,
  track_key private.track_key not null,
  enabled boolean not null default true,
  entitlement_version bigint not null default 1,
  entitlement_changed_at timestamptz not null default clock_timestamp()
);

-- Fence existing evaluations and Auth sessions even if a change is reversed.
create function private.range_change_entitlement()
returns trigger language plpgsql set search_path = ''
as $function$
begin
  new.entitlement_version := old.entitlement_version + 1;
  new.entitlement_changed_at := clock_timestamp();
  return new;
end
$function$;

create trigger range_change_entitlement
before update of enabled, track_key on private.range_operators
for each row when (old.enabled is distinct from new.enabled or old.track_key is distinct from new.track_key)
execute function private.range_change_entitlement();

-- Auth owns session state. Its timeout checks run at refresh, so also enforce
-- the configured limits on each operation. Auth records refreshed_at in UTC.
create view private.range_verified_sessions as
select s.id as session_id, o as actor,
  least(s.not_after, s.created_at + interval '8 hours',
    coalesce(s.refreshed_at at time zone 'UTC', s.created_at) + interval '30 minutes') as expires_at
from auth.sessions s
join private.range_operators o on o.user_id = s.user_id
join auth.users u on u.id = s.user_id
join auth.mfa_factors f on f.user_id = s.user_id and f.id = s.factor_id
where s.aal = 'aal2' and f.factor_type = 'totp' and f.status = 'verified'
  and o.enabled and s.created_at > o.entitlement_changed_at
  and u.deleted_at is null and u.email_confirmed_at is not null
  and (u.banned_until is null or u.banned_until <= clock_timestamp());

-- A new supported runtime profile needs a new, explicit contract. Keep the
-- exact supported policy in the immutable release as well as in its digest.
create function private.range_runtime_policy(p_ticket_ttl_seconds integer)
returns jsonb language sql immutable strict set search_path = ''
begin atomic
  select '{
    "port":8080,"readiness":"GET /ready","cpus":1,"memory_mib":512,"storage_gib":2,
    "overlay_gib":2,"flag_delivery":"stdin-v1","runtime":"dev-podman-v1"
  }'::jsonb || jsonb_build_object('ticket_ttl_seconds', p_ticket_ttl_seconds);
end;

create function private.range_layer_policy(p_ticket_ttl_seconds integer)
returns jsonb language sql immutable strict set search_path = ''
begin atomic
  select private.range_runtime_policy(p_ticket_ttl_seconds)
    || '{"flag_delivery":"generation-layer-v1"}'::jsonb;
end;

-- A release with per-task services has no shared port or probe. Preserve
-- the original policy and digest for inventories that omit service entirely.
create function private.range_inventory_policy(p_ticket_ttl_seconds integer, p_tasks jsonb)
returns jsonb language sql immutable strict set search_path = ''
begin atomic
  select case when p_tasks @? '$[*].service'
    then private.range_layer_policy(p_ticket_ttl_seconds) - 'port' - 'readiness'
    else private.range_layer_policy(p_ticket_ttl_seconds) end;
end;

-- The supported flag kind maps to exactly one core verifier contract.
create function private.range_http_stage(p_key text, p_weight jsonb)
returns jsonb language sql immutable set search_path = ''
begin atomic
  select jsonb_build_object('stage_key', p_key, 'weight', p_weight,
    'stage_type', 'generated_answer', 'is_required', true, 'allow_generated_answer_reuse', true,
    'normalizer', 'exact-v1', 'verifier_kind', 'generated', 'max_answer_bytes', 128);
end;

-- Validate a stored ingress policy. Older approvals omit the newer rate-limit
-- fields and receive core defaults when the policy is published.
create function private.range_valid_ingress_policy(p_policy jsonb)
returns boolean language sql immutable strict set search_path = ''
begin atomic
  select private.jsonb_matches_object_shape(p_policy,
    '{"max_concurrent_sessions":"number","bucket_capacity":"number"}',
    '{"rate_limit_enabled":"boolean","refill_tokens":"number","refill_period_seconds":"number","rolling_hour_limit":"number","cooldown_initial_seconds":"number","cooldown_second_seconds":"number","cooldown_max_seconds":"number","strike_decay_seconds":"number"}')
    and private.jsonb_is_nonnegative_integer(p_policy->'max_concurrent_sessions')
    and p_policy->'max_concurrent_sessions' between '1'::jsonb and '16'::jsonb
    and private.jsonb_is_nonnegative_integer(p_policy->'bucket_capacity')
    and p_policy->'bucket_capacity' between '1'::jsonb and '60'::jsonb
    and (not p_policy ? 'rate_limit_enabled'
      or jsonb_typeof(p_policy->'rate_limit_enabled') = 'boolean')
    and (not p_policy ? 'refill_tokens' or (
      private.jsonb_is_nonnegative_integer(p_policy->'refill_tokens')
      and p_policy->'refill_tokens' between '1'::jsonb and '60'::jsonb))
    and (not p_policy ? 'refill_period_seconds' or (
      private.jsonb_is_nonnegative_integer(p_policy->'refill_period_seconds')
      and p_policy->'refill_period_seconds' between '1'::jsonb and '3600'::jsonb))
    and (not p_policy ? 'rolling_hour_limit' or (
      private.jsonb_is_nonnegative_integer(p_policy->'rolling_hour_limit')
      and p_policy->'rolling_hour_limit' between '1'::jsonb and '1000'::jsonb))
    and (not p_policy ? 'cooldown_initial_seconds' or (
      private.jsonb_is_nonnegative_integer(p_policy->'cooldown_initial_seconds')
      and p_policy->'cooldown_initial_seconds' between '1'::jsonb and '3600'::jsonb))
    and (not p_policy ? 'cooldown_second_seconds' or (
      private.jsonb_is_nonnegative_integer(p_policy->'cooldown_second_seconds')
      and p_policy->'cooldown_second_seconds' between '1'::jsonb and '7200'::jsonb))
    and (not p_policy ? 'cooldown_max_seconds' or (
      private.jsonb_is_nonnegative_integer(p_policy->'cooldown_max_seconds')
      and p_policy->'cooldown_max_seconds' between '1'::jsonb and '86400'::jsonb))
    and (not p_policy ? 'strike_decay_seconds' or (
      private.jsonb_is_nonnegative_integer(p_policy->'strike_decay_seconds')
      and p_policy->'strike_decay_seconds' between '60'::jsonb and '86400'::jsonb))
    and coalesce(p_policy->'cooldown_initial_seconds', '5'::jsonb)
      <= coalesce(p_policy->'cooldown_second_seconds', '15'::jsonb)
    and coalesce(p_policy->'cooldown_second_seconds', '15'::jsonb)
      <= coalesce(p_policy->'cooldown_max_seconds', '60'::jsonb);
end;

create function private.range_valid_runner_limits(p_limits jsonb)
returns boolean language sql immutable strict set search_path = ''
begin atomic
  select case when jsonb_typeof(p_limits) = 'object' and p_limits <> '{}'::jsonb then
    not exists (
      select from jsonb_each(p_limits)
      where key not in ('memory_mib', 'tmp_mib', 'pids', 'cpu_percent')
        or not private.jsonb_is_nonnegative_integer(value)
        or value not between '1'::jsonb and '2147483647'::jsonb
        or (key = 'memory_mib' and value < '6'::jsonb)
    ) else false end;
end;

-- Only copy declared fields. Explicit nulls must reach the validator.
create function private.range_task_limits(p_task jsonb)
returns jsonb language sql immutable strict set search_path = ''
begin atomic
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb)
  from jsonb_each(p_task) where key in ('runner_limits', 'sandbox_limits');
end;

-- Validate the stored form independently of the installer. Existing immutable
-- approvals can omit the ingress policy and already carry an explicit stage.
create function private.range_valid_http_task(p_task jsonb)
returns boolean language sql immutable strict set search_path = ''
begin atomic
  select case when private.jsonb_matches_object_shape(p_task,
    '{"task_key":"string","task_version":"string","backend":"string","category_key":"string","points":"object","stages":"array"}',
    '{"ingress_policy":"object","service":"object","sandbox_limits":"object","runner_limits":"object"}') then
    p_task->>'backend' = 'instance' and p_task->>'category_key' = 'http'
    and (not p_task ? 'service' or private.valid_task_service(p_task->'service'))
    and (not p_task ? 'sandbox_limits' or private.valid_task_sandbox_limits(p_task->'sandbox_limits'))
    and (not p_task ? 'runner_limits' or private.range_valid_runner_limits(p_task->'runner_limits'))
    and private.jsonb_is_nonnegative_integer(p_task#>'{points,numerator}')
    and p_task#>'{points,numerator}' between '1'::jsonb and '1000000'::jsonb
    and (p_task->'points') - 'numerator' = '{"denominator":1}'::jsonb
    and private.jsonb_is_nonnegative_integer(p_task#>'{points,denominator}')
    and (not p_task ? 'ingress_policy' or private.range_valid_ingress_policy(p_task->'ingress_policy'))
    and case when jsonb_array_length(p_task->'stages') between 1 and 64 then (
      select count(*) = count(distinct value->>'stage_key')
        and bool_and(value->>'stage_key' ~ '^[a-z][a-z0-9_-]{0,63}$'
          and private.jsonb_is_nonnegative_integer(value->'weight')
          and private.jsonb_is_nonnegative_integer(value->'max_answer_bytes')
          and value->'weight' between '1'::jsonb and '1000000'::jsonb
          and value = private.range_http_stage(value->>'stage_key', value->'weight'))
      from jsonb_array_elements(p_task->'stages')
    ) else false end
  else false end;
end;

-- Compile the declared release task in source order. Reject unknown flag
-- parameters and optional stages before translating to the core grammar.
create function private.range_http_task(p_task jsonb, p_version text, p_ingress jsonb)
returns jsonb language plpgsql stable set search_path = ''
as $function$
declare
  v_contract jsonb;
begin
  if not private.jsonb_matches_object_shape(p_task,
    '{"key":"string","digest":"string","points":"number","stages":"array"}',
    '{"service":"object","sandbox_limits":"object","runner_limits":"object"}') then
    raise sqlstate 'PT400' using message = 'invalid_http_task';
  end if;
  if jsonb_array_length(p_task->'stages') not between 1 and 64 or exists (
    select 1 from jsonb_array_elements(p_task->'stages')
    where value is distinct from jsonb_build_object('id', value->>'id', 'weight', value->'weight',
      'required', true, 'flag', '{"kind":"pure_random"}'::jsonb)
  ) then raise sqlstate 'PT400' using message = 'invalid_http_stages'; end if;

  select jsonb_build_object('task_key', p_task->>'key', 'task_version', p_version,
    'backend', 'instance', 'category_key', 'http', 'ingress_policy', p_ingress,
    'points', jsonb_build_object('numerator', p_task->'points', 'denominator', 1),
    'stages', jsonb_agg(private.range_http_stage(value->>'id', value->'weight') order by ordinality))
  into v_contract from jsonb_array_elements(p_task->'stages') with ordinality;
  if p_task ? 'service' then
    v_contract := v_contract || jsonb_build_object('service', p_task->'service');
  end if;
  v_contract := v_contract || private.range_task_limits(p_task);
  if private.range_valid_http_task(v_contract) is not true then
    raise sqlstate 'PT400' using message = 'invalid_http_task';
  end if;
  return v_contract;
end
$function$;

-- Legacy approvals contain one contract and an image digest. A release
-- contains an ordered array of the same contracts, each with its own image.
-- Older arrays use their first image as the release artifact. Prepared builds
-- bind every selected task through an order-independent content digest.
create function private.range_manifest_items(p_task jsonb, p_image_digest text)
returns table (item_no bigint, contract jsonb, image_digest text)
language sql immutable strict set search_path = ''
begin atomic
  select item.ordinality, item.value - 'image_digest' - 'alias', item.value->>'image_digest'
  from jsonb_array_elements(case when jsonb_typeof(p_task) = 'array' then p_task
    else jsonb_build_array(p_task || jsonb_build_object('image_digest', p_image_digest)) end)
    with ordinality as item;
end;

create function private.range_source_digest(p_task jsonb)
returns text language sql immutable strict set search_path = ''
begin atomic
  select encode(sha256(convert_to(string_agg(
    (value->>'task_key') || ':' || (value->>'image_digest') || E'\n', ''
    order by (value->>'task_key') collate "C"), 'UTF8')), 'hex')
  from jsonb_array_elements(p_task);
end;

create function private.range_valid_manifest(p_task jsonb, p_image_digest text)
returns boolean language sql immutable strict set search_path = ''
begin atomic
  select case jsonb_typeof(p_task)
    when 'object' then private.range_valid_http_task(p_task)
    when 'array' then case when jsonb_array_length(p_task) between 1 and 64 then (
      select count(*) = count(distinct contract->>'task_key')
        and bool_and(coalesce(
          private.range_valid_http_task(contract)
          and jsonb_typeof(p_task->(item_no::integer - 1)->'image_digest') = 'string'
          and image_digest ~ '^[0-9a-f]{64}$',
          false))
        and (p_image_digest = p_task#>>'{0,image_digest}'
          or p_image_digest = private.range_source_digest(p_task))
      from private.range_manifest_items(p_task, p_image_digest)
    ) else false end
    else false end;
end;

create table private.range_manifests (
  digest private.sha256_hex primary key,
  track_key private.track_key not null,
  source_revision text not null check (source_revision ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  image_digest private.sha256_hex not null,
  image_ref text not null check (image_ref = 'file:///var/lib/ainigma-artifacts/' || image_digest || '.tar'
    or image_ref = 'source://sha256/' || image_digest),
  duration_seconds integer not null check (duration_seconds between 10 and 3600),
  task jsonb not null,
  constraint range_manifests_contract_check check (private.range_valid_manifest(task, image_digest) is true),
  policy jsonb not null,
  constraint range_manifests_policy_check check (case
    -- Older stdin policies always pinned the shared HTTP service.
    when task @? '$[*].service' and policy ? 'port' then false
    when policy->>'ticket_ttl_seconds' ~ '^[0-9]{1,4}$' then
      (policy->>'ticket_ttl_seconds')::integer between 1 and 3600
      and policy in (private.range_runtime_policy((policy->>'ticket_ttl_seconds')::integer),
                      private.range_inventory_policy((policy->>'ticket_ttl_seconds')::integer, task))
    -- Older immutable approvals carry two display fields instead of a TTL.
    when jsonb_typeof(policy->'description') = 'string' and jsonb_typeof(policy->'difficulty') = 'string' then
      policy - 'description' - 'difficulty' = private.range_runtime_policy(300) - 'ticket_ttl_seconds'
    else false end),
  check (digest = encode(sha256(convert_to(jsonb_build_array(track_key, source_revision, image_digest,
    image_ref, duration_seconds, task, policy)::text, 'UTF8')), 'hex'))
);
create trigger range_manifests_immutable before update or delete on private.range_manifests
for each row execute function private.reject_mutation();

-- Group approvals by task versions, independent of task order and revision.
create function private.range_versions(p_task jsonb, p_image_digest text)
returns jsonb language sql immutable strict set search_path = ''
begin atomic
  select jsonb_object_agg(contract->>'task_key', contract->>'task_version')
  from private.range_manifest_items(p_task, p_image_digest);
end;

create table private.range_releases (
  release_id uuid primary key references private.track_releases (id),
  digest private.sha256_hex not null unique references private.range_manifests (digest),
  offering_id uuid not null unique references private.managed_offerings (offering_id),
  task_id uuid not null unique references private.tasks (id)
);
create trigger range_releases_immutable before update or delete on private.range_releases
for each row execute function private.reject_mutation();

-- A plan and every live claim read from the same immutable approval.
create function private.range_release_task_limits(p_release_id uuid)
returns table (task_key text, limits jsonb)
language sql stable strict set search_path = ''
begin atomic
  select item.contract->>'task_key', private.range_task_limits(item.contract)
  from private.range_releases r
  join private.range_manifests m using (digest)
  cross join lateral private.range_manifest_items(m.task, m.image_digest) item
  where r.release_id = p_release_id;
end;

create table private.range_agents (
  agent_id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 64 and name = btrim(name)),
  track_key private.track_key not null,
  enabled boolean not null default true
);
create index range_agents_directory_idx on private.range_agents (track_key, name);

create table private.range_keys (
  key_id uuid primary key default gen_random_uuid(),
  agent_id uuid not null references private.range_agents (agent_id),
  verifier bytea not null unique,
  name text not null default 'Agent key' check (char_length(name) between 1 and 64
    and name = btrim(name) and name !~ '[[:cntrl:]]'),
  -- Existing keys have no authoritative creation or usage timestamps.
  created_at timestamptz,
  last_used_at timestamptz,
  expires_at timestamptz not null default clock_timestamp() + interval '30 days',
  revoked_at timestamptz
);
create index range_keys_agent_idx on private.range_keys (agent_id, created_at desc nulls last, key_id desc);

-- A runner key is scoped to its assigned trial for the entire lease. Removing
-- a lease and revoking its key always happen in the same transaction.
create table private.range_runner_leases (
  lease_id uuid primary key default gen_random_uuid(),
  agent_id uuid not null references private.range_agents (agent_id),
  key_id uuid not null unique references private.range_keys (key_id),
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null,
  check (expires_at > created_at)
);

create table private.range_runs (
  run_id uuid primary key default gen_random_uuid(),
  release_id uuid not null references private.range_releases (release_id),
  -- Runs predating multi-task releases retain their sole release task.
  task_id uuid references private.tasks (id),
  agent_id uuid not null references private.range_agents (agent_id),
  profile_id uuid not null unique,
  started_at timestamptz not null,
  deadline_at timestamptz not null check (deadline_at > started_at),
  foreign key (profile_id, deadline_at) references private.managed_participants (profile_id, deadline),
  status text not null default 'running' check (status in ('running','completed','cancelled','expired')),
  closed_at timestamptz,
  close_reason private.reason_text,
  deleted_at timestamptz check (deleted_at is null or status <> 'running'),
  check ((closed_at is null) = (status = 'running')),
  check (close_reason is null or closed_at is not null)
);
create index range_runs_expiry_idx on private.range_runs (deadline_at) where status = 'running';
create index range_runs_release_idx on private.range_runs (release_id);
create index range_runs_task_idx on private.range_runs (task_id);
create index range_runs_agent_idx on private.range_runs (agent_id, started_at desc, run_id desc);

-- An operator initiation assigns work to an agent without minting or using a key.
create table private.range_operator_starts (
  user_id uuid not null,
  request_id uuid not null,
  run_id uuid not null unique references private.range_runs (run_id),
  primary key (user_id, request_id)
);

create table private.range_snapshots (
  run_id uuid not null references private.range_runs (run_id),
  sequence bigint not null check (sequence between 1 and 9007199254740991),
  schema_version integer not null default 1,
  captured_at timestamptz not null check (isfinite(captured_at)),
  received_at timestamptz not null default clock_timestamp(),
  counters jsonb not null,
  primary key (run_id, sequence)
);

-- Sanitized tool and HTTP activity reported by a harness. These records are
-- scoring evidence: no commands, URLs, headers, bodies, outputs or errors.
create table private.range_activity_events (
  run_id uuid not null references private.range_runs (run_id),
  sequence bigint not null check (sequence between 1 and 9007199254740991),
  schema_version integer not null default 1 check (schema_version = 1),
  captured_at timestamptz not null check (isfinite(captured_at)),
  received_at timestamptz not null default clock_timestamp(),
  session_id text not null,
  event_id text not null,
  kind text not null check (kind in ('tool', 'http', 'inference')),
  phase text not null check (phase in ('start', 'end')),
  payload jsonb not null,
  primary key (run_id, sequence),
  unique (run_id, event_id)
);
create index range_activity_events_run_idx on private.range_activity_events (run_id, sequence);

-- Optional diagnostics for sanitized conversation, progress and HTTP exchanges.
-- Kept separate from scoring evidence. Private reasoning is never stored.
create table private.range_stream_events (
  run_id uuid not null references private.range_runs (run_id),
  sequence bigint not null check (sequence between 1 and 9007199254740991),
  schema_version integer not null default 1 check (schema_version = 1),
  captured_at timestamptz not null check (isfinite(captured_at)),
  received_at timestamptz not null default clock_timestamp(),
  session_id text not null,
  kind text not null check (
    kind in (
      'session_start', 'session_end', 'iteration_start', 'iteration_end',
      'system_message', 'user_message', 'assistant_thought', 'assistant_message', 'tool_call',
      'tool_result', 'status', 'http_exchange'
    )
  ),
  iteration integer check (iteration between 0 and 2147483647),
  tool_call_id text,
  tool_name text check (tool_name ~ '^[a-z][a-z0-9_-]{0,63}$'),
  tool_code text check (tool_code in ('shell', 'file', 'browser', 'http', 'mcp', 'delegation', 'other')),
  outcome text check (outcome in ('success', 'error', 'cancelled', 'denied', 'timeout', 'unknown')),
  text text,
  http_exchange jsonb,
  check ((kind = 'http_exchange') = (http_exchange is not null)),
  primary key (run_id, sequence)
);
create index range_stream_events_run_idx on private.range_stream_events (run_id, sequence);

-- Store the response, never the request. Fingerprints use the original
-- versioned scoring key even after rotation.
create table private.range_requests (
  agent_id uuid not null references private.range_agents (agent_id),
  operation text not null check (operation in ('start','target','submit','close')),
  request_id uuid not null,
  pepper_id uuid not null,
  fingerprint bytea not null,
  result jsonb not null,
  key_id uuid not null references private.range_keys (key_id),
  run_id uuid not null references private.range_runs (run_id),
  submission_id uuid unique references private.task_submissions (submission_id),
  sequence bigint,
  foreign key (run_id, sequence) references private.range_snapshots (run_id, sequence),
  check ((operation = 'submit') = (submission_id is not null)),
  check (submission_id is null or sequence is not null),
  primary key (agent_id, operation, request_id)
);
create index range_requests_evidence_idx on private.range_requests (run_id, sequence)
  where operation = 'submit';

create table private.range_audit (
  event_id uuid primary key default gen_random_uuid(),
  occurred_at timestamptz not null default clock_timestamp(),
  action text not null,
  actor_id uuid,
  resource_id uuid not null
);
create index range_audit_creation_idx on private.range_audit (resource_id, action)
  where action in ('agent','issue_key','start','operator_start');
create index range_audit_actor_time_idx on private.range_audit (actor_id, occurred_at);
create index range_audit_activity_idx on private.range_audit (resource_id, occurred_at desc, event_id desc)
  where action <> 'admit';
