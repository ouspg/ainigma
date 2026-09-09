-- Durable provider webhook inbox.
--
-- Webhook requests are hints, not authority: the Rust worker still fetches a
-- provider snapshot before changing course access. Keeping the verified payload
-- here makes delivery durable and deduplicated without putting provider API
-- calls, leases, or retry policy into a short-lived Edge Function.
-- These identifiers and states belong only to this inbox; the provider kind
-- domain remains shared because course configuration also routes by provider.
create domain private.external_webhook_delivery_id as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 255
  and value !~ '[[:space:]]'
);

create domain private.external_webhook_event_name as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 100
  and value ~ '^[A-Za-z0-9_.-]+$'
);

create domain private.external_webhook_action as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 100
);

create type private.external_platform_webhook_state as enum (
  'queued',
  'processing',
  'processed',
  'blocked'
);

create table private.external_platform_webhook_events (
  provider_kind private.external_provider_kind not null,
  delivery_id private.external_webhook_delivery_id not null,
  event_name private.external_webhook_event_name not null,
  action private.external_webhook_action,
  payload jsonb not null,
  state private.external_platform_webhook_state not null default 'queued',
  attempt_count integer not null default 0,
  lease_token uuid,
  lease_expires_at timestamptz,
  next_attempt_at timestamptz not null default clock_timestamp(),
  processed_at timestamptz,
  last_error text,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  primary key (provider_kind, delivery_id),
  constraint external_platform_webhook_payload_check check (
    pg_column_size(payload) <= 1048576
  ),
  constraint external_platform_webhook_attempt_check check (attempt_count >= 0),
  constraint external_platform_webhook_lease_check check (
    (state = 'processing' and lease_token is not null and lease_expires_at is not null)
    or (state <> 'processing' and lease_token is null and lease_expires_at is null)
  ),
  constraint external_platform_webhook_next_attempt_check check (
    (state in ('queued', 'processing') and next_attempt_at is not null)
    or (state in ('processed', 'blocked') and next_attempt_at is null)
  ),
  constraint external_platform_webhook_processed_check check (
    (state = 'processed' and processed_at is not null)
    or (state <> 'processed' and processed_at is null)
  ),
  constraint external_platform_webhook_error_check check (
    (state = 'blocked'
      and last_error is not null
      and last_error = btrim(last_error)
      and char_length(last_error) between 1 and 255)
    or (state <> 'blocked' and last_error is null)
  )
);

comment on table private.external_platform_webhook_events is
  'Durable, deduplicated provider webhook inbox; payloads are hints and never direct authorization.';
comment on column private.external_platform_webhook_events.payload is
  'Parsed signed provider payload retained for audit and future event-specific handling; the worker re-fetches authoritative state.';

create index external_platform_webhook_claim_idx
  on private.external_platform_webhook_events (provider_kind, state, next_attempt_at, lease_expires_at, created_at)
  where state in ('queued', 'processing');

create trigger external_platform_webhook_set_updated_at
before update on private.external_platform_webhook_events
for each row execute function private.set_updated_at();

-- The Edge Function is the only caller. It supplies the service-role key, but
-- this security-definer RPC is still explicitly granted below in the final ACL
-- file so browsers cannot inject arbitrary provider events.
create function public.receive_external_platform_webhook(
  p_provider_kind private.external_provider_kind,
  p_delivery_id private.external_webhook_delivery_id,
  p_event_name private.external_webhook_event_name,
  p_action private.external_webhook_action,
  p_payload jsonb
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_inserted integer;
begin
  if p_provider_kind is null
    or p_delivery_id is null
    or p_event_name is null
    or p_payload is null
    or p_payload = 'null'::jsonb
    or pg_column_size(p_payload) > 1048576
  then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_platform_webhook';
  end if;

  insert into private.external_platform_webhook_events (
    provider_kind,
    delivery_id,
    event_name,
    action,
    payload
  ) values (
    p_provider_kind,
    p_delivery_id,
    p_event_name,
    p_action,
    p_payload
  )
  on conflict (provider_kind, delivery_id) do nothing;

  get diagnostics v_inserted = row_count;
  return v_inserted = 1;
end
$function$;

-- Claim one event at a time. A crashed worker leaves a lease that can be
-- reclaimed; the event is only acknowledged after a successful authoritative
-- reconciliation pass.
create function private.claim_external_platform_webhook(
  p_provider_kind private.external_provider_kind
)
returns table (
  provider_kind text,
  delivery_id text,
  event_name text,
  action text,
  lease_token uuid,
  attempt_count integer
)
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if p_provider_kind is null then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_provider_kind';
  end if;

  update private.external_platform_webhook_events as webhook
  set state = 'blocked',
      lease_token = null,
      lease_expires_at = null,
      next_attempt_at = null,
      last_error = 'webhook_attempts_exhausted',
      updated_at = clock_timestamp()
  where webhook.provider_kind = p_provider_kind
    and webhook.attempt_count >= 8
    and (
      (webhook.state = 'queued' and webhook.next_attempt_at <= clock_timestamp())
      or (webhook.state = 'processing' and webhook.lease_expires_at <= clock_timestamp())
    );

  return query
  with candidate as (
    select webhook.provider_kind, webhook.delivery_id
    from private.external_platform_webhook_events as webhook
    where webhook.provider_kind = p_provider_kind
      and (
        (webhook.state = 'queued' and webhook.next_attempt_at <= clock_timestamp())
        or (webhook.state = 'processing' and webhook.lease_expires_at <= clock_timestamp())
      )
      and webhook.attempt_count < 8
    order by webhook.created_at
    limit 1
    for update skip locked
  )
  update private.external_platform_webhook_events as webhook
  set state = 'processing',
      lease_token = extensions.gen_random_uuid(),
      lease_expires_at = clock_timestamp() + interval '5 minutes',
      attempt_count = webhook.attempt_count + 1,
      next_attempt_at = clock_timestamp(),
      last_error = null,
      updated_at = clock_timestamp()
  from candidate
  where webhook.provider_kind = candidate.provider_kind
    and webhook.delivery_id = candidate.delivery_id
  returning webhook.provider_kind,
            webhook.delivery_id,
            webhook.event_name,
            webhook.action,
            webhook.lease_token,
            webhook.attempt_count;
end
$function$;

-- A duplicate completion is harmless, but a stale worker cannot acknowledge a
-- lease that another worker has reclaimed.
create function private.complete_external_platform_webhook(
  p_provider_kind private.external_provider_kind,
  p_delivery_id private.external_webhook_delivery_id,
  p_lease_token uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  update private.external_platform_webhook_events
  set state = 'processed',
      lease_token = null,
      lease_expires_at = null,
      next_attempt_at = null,
      processed_at = clock_timestamp(),
      last_error = null,
      updated_at = clock_timestamp()
  where provider_kind = p_provider_kind
    and delivery_id = p_delivery_id
    and state = 'processing'
    and lease_token is not distinct from p_lease_token;
end
$function$;
