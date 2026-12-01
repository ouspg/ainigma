-- PGMQ owns delivery, visibility and redelivery. Domain tables own outcomes.
-- These helpers are INTERNAL: workers receive only domain-specific RPCs, never
-- arbitrary queue access. New capabilities get separate queues and role grants.
create extension if not exists pgmq;

-- Queue creation is lazy so schema-generated migrations need not capture
-- pgmq.create() side effects. Only trusted database functions can enqueue.
-- @owner postgres: PGMQ objects belong to the schema installer; the function
-- owner holds no PGMQ privilege.
create function private.send_work(
  p_queue text,
  p_message jsonb,
  p_delay_seconds integer default 0
)
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  v_message_id bigint;
begin
  if p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_work_delay';
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('queue:' || p_queue, 0));
    perform pgmq.create(p_queue);
  end if;
  v_message_id := pgmq.send(p_queue, p_message, p_delay_seconds);
  -- A notification is only a wake-up hint.  The committed PGMQ message and
  -- fenced domain claim remain the source of truth, including after a missed
  -- notification or listener reconnect.
  perform pg_catalog.pg_notify(
    'ainigma_assignment_work',
    jsonb_build_object('queue', p_queue)::text
  );
  return v_message_id;
end
$$;

-- PGMQ 1.5 supports payload filtering. A provider/course maintenance pass must
-- not consume work belonging to another provider or offering.
-- @owner postgres: PGMQ objects belong to the schema installer; the function
-- owner holds no PGMQ privilege.
create function private.read_work(p_queue text, p_filter jsonb default '{}')
returns table (message_id bigint, receipt integer, payload jsonb)
language plpgsql security definer set search_path = '' as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then return; end if;
  return query select msg.msg_id, msg.read_ct, msg.message
    from pgmq.read(p_queue, 300, 1, p_filter) msg;
end
$$;

-- Lock the current delivery before writing domain state and acknowledging it.
-- A worker whose visibility window elapsed cannot complete a newer delivery.
-- Keep this lock only inside the short outcome transaction, never during HTTP.
-- @owner postgres: PGMQ objects belong to the schema installer; the function
-- owner holds no PGMQ privilege.
create function private.lock_work(p_queue text, p_message_id bigint, p_receipt integer)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_current boolean;
begin
  execute format('select true from pgmq.%I where msg_id = $1 and read_ct = $2 and vt > clock_timestamp() for update', 'q_' || p_queue)
    into v_current using p_message_id, p_receipt;
  return coalesce(v_current, false);
end
$$;

-- @owner postgres: PGMQ objects belong to the schema installer; the function
-- owner holds no PGMQ privilege.
create function private.finish_work(p_queue text, p_message_id bigint, p_receipt integer, p_delay integer default null)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not private.lock_work(p_queue, p_message_id, p_receipt) then return false; end if;
  if p_delay is null then
    perform pgmq.delete(p_queue, p_message_id);
  else
    perform pgmq.set_vt(p_queue, p_message_id, greatest(1, p_delay));
  end if;
  return true;
end
$$;

revoke all on function private.send_work(text, jsonb, integer), private.read_work(text, jsonb),
  private.lock_work(text, bigint, integer), private.finish_work(text, bigint, integer, integer)
  from public, anon, authenticated, service_role;
grant execute on function private.send_work(text, jsonb, integer), private.read_work(text, jsonb),
  private.lock_work(text, bigint, integer), private.finish_work(text, bigint, integer, integer)
  to ainigma_function_owner;
-- PGMQ itself is not a browser or worker API. Its SECURITY DEFINER wrappers
-- above run as the schema installer; domain functions run as the NOLOGIN owner.
revoke all on schema pgmq from public, anon, authenticated, service_role;

-- Assignment queues retain terminal deliveries in PGMQ's archive. Enrollment
-- queues keep their existing delete/retry semantics. These helpers are never
-- granted to worker logins: a domain lease, not a queue receipt, owns authority.
-- @owner postgres: PGMQ objects belong to the schema installer; the function
-- owner holds no PGMQ privilege.
create function private.assignment_queue_delivery(
  p_queue text, p_operation_id uuid, p_action text, p_visibility integer default 300
)
returns boolean language plpgsql security definer set search_path = '' as $function$
declare
  v_key text := case when p_queue = 'cleanup_instance' then 'control_operation_id' else 'operation_id' end;
  v_message_id bigint;
  v_found boolean := false;
begin
  if p_queue not in ('build_assignment_artifact', 'provision_instance', 'cleanup_instance')
    or p_action not in ('read', 'exists', 'renew', 'release', 'archive')
    or p_operation_id is null or p_visibility is null or p_visibility not between 1 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_queue_operation';
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    return false;
  end if;
  if p_action = 'read' then
    select msg.msg_id into v_message_id
    from pgmq.read(p_queue, p_visibility, 1, jsonb_build_object(v_key, p_operation_id)) as msg;
    return found;
  end if;
  for v_message_id in execute format(
    'select msg_id from pgmq.%I where message->>$1 = $2 order by msg_id', 'q_' || p_queue
  ) using v_key, p_operation_id::text loop
    v_found := true;
    if p_action = 'archive' then
      perform pgmq.archive(p_queue, v_message_id);
    elsif p_action = 'renew' then
      perform pgmq.set_vt(p_queue, v_message_id, p_visibility);
    elsif p_action = 'release' then
      perform pgmq.set_vt(p_queue, v_message_id, 0);
    end if;
  end loop;
  -- `release` makes a retry immediately visible.  Wake listeners after the
  -- visibility transition is part of the enclosing transaction; PostgreSQL
  -- emits the notification only if that transaction commits.
  if p_action = 'release' and v_found then
    perform pg_catalog.pg_notify(
      'ainigma_assignment_work',
      jsonb_build_object('queue', p_queue)::text
    );
  end if;
  return v_found;
end
$function$;
revoke all on function private.assignment_queue_delivery(text, uuid, text, integer)
  from public, anon, authenticated, service_role;
grant execute on function private.assignment_queue_delivery(text, uuid, text, integer)
  to ainigma_function_owner;
