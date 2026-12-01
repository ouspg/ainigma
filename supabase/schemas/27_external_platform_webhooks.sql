-- Durable provider webhook inbox.
--
-- Webhook requests are hints, not authority: the Rust worker still fetches a
-- provider snapshot before changing offering access. Keeping the verified payload
-- here makes delivery durable and deduplicated without putting provider API
-- calls, leases, or retry policy into a short-lived Edge Function.
-- These identifiers and states belong only to this inbox; the provider kind
-- domain remains shared because offering configuration also routes by provider.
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
  attempt_count private.nonnegative_integer not null default 0,
  lease_token uuid,
  work_message_id private.queue_message_id,
  work_receipt private.positive_integer,
  processed_at timestamptz,
  last_error text,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  primary key (provider_kind, delivery_id),
  constraint external_platform_webhook_payload_check check (
    pg_column_size(payload) <= 1048576
  ),
  -- A receipt exists only for a message that was read.
  constraint external_platform_webhook_work_check check (
    work_receipt is null or work_message_id is not null
  ),
  constraint external_platform_webhook_lease_check check (
    (state = 'processing' and lease_token is not null)
    or (state <> 'processing' and lease_token is null)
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


create unique index external_platform_webhook_work_uidx
  on private.external_platform_webhook_events (work_message_id);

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
    raise invalid_parameter_value using message = 'invalid_external_platform_webhook';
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
  if v_inserted = 1 then
    update private.external_platform_webhook_events
    set work_message_id = private.send_work('external_webhooks', jsonb_build_object('provider_kind', p_provider_kind))
    where provider_kind = p_provider_kind and delivery_id = p_delivery_id;
  end if;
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
  attempt_count private.nonnegative_integer,
  payload jsonb
)
language plpgsql security definer set search_path = '' as $function$
declare v_work record;
begin
  if p_provider_kind is null then
    raise invalid_parameter_value using message = 'invalid_external_provider_kind';
  end if;
  for i in 1..25 loop
    select * into v_work from private.read_work('external_webhooks',
      jsonb_build_object('provider_kind', p_provider_kind));
    if not found then return; end if;
    if v_work.receipt > 8 then
      update private.external_platform_webhook_events w
      set state = 'blocked', lease_token = null, last_error = 'webhook_attempts_exhausted'
      where w.work_message_id = v_work.message_id;
      perform private.finish_work('external_webhooks', v_work.message_id, v_work.receipt);
      continue;
    end if;
    return query update private.external_platform_webhook_events w
      set state = 'processing', lease_token = gen_random_uuid(),
          attempt_count = v_work.receipt, work_receipt = v_work.receipt
      where w.work_message_id = v_work.message_id
      returning w.provider_kind::text, w.delivery_id::text, w.event_name::text,
        w.action::text, w.lease_token, w.attempt_count, w.payload;
    if found then return; end if;
    perform private.finish_work('external_webhooks', v_work.message_id, v_work.receipt);
  end loop;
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
language plpgsql security definer set search_path = '' as $function$
declare v_event private.external_platform_webhook_events%rowtype;
begin
  perform private.lock_work('external_webhooks', e.work_message_id, e.work_receipt)
  from private.external_platform_webhook_events e
  where e.provider_kind = p_provider_kind and e.delivery_id = p_delivery_id;
  select * into v_event from private.external_platform_webhook_events
  where provider_kind = p_provider_kind and delivery_id = p_delivery_id for update;
  if not found or v_event.state <> 'processing'
    or v_event.lease_token is distinct from p_lease_token then return; end if;
  if not private.finish_work('external_webhooks', v_event.work_message_id, v_event.work_receipt) then return; end if;
  update private.external_platform_webhook_events
  set state = 'processed', lease_token = null, processed_at = clock_timestamp()
  where provider_kind = p_provider_kind and delivery_id = p_delivery_id;
end
$function$;
