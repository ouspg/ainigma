-- PGMQ owns delivery, visibility and redelivery. Domain tables own outcomes.
-- These helpers are INTERNAL: workers receive only domain-specific RPCs, never
-- arbitrary queue access. New capabilities get separate queues and role grants.
create extension if not exists pgmq;

-- Queue creation is lazy so schema-generated migrations need not capture
-- pgmq.create() side effects. Only trusted database functions can enqueue.
create function private.send_work(p_queue text, p_message jsonb)
returns bigint language plpgsql security definer set search_path = '' as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('queue:' || p_queue, 0));
    perform pgmq.create(p_queue);
  end if;
  return pgmq.send(p_queue, p_message);
end
$$;

-- PGMQ 1.5 supports payload filtering. A provider/course maintenance pass must
-- not consume work belonging to another provider or course.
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
create function private.lock_work(p_queue text, p_message_id bigint, p_receipt integer)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_current boolean;
begin
  execute format('select true from pgmq.%I where msg_id = $1 and read_ct = $2 and vt > clock_timestamp() for update', 'q_' || p_queue)
    into v_current using p_message_id, p_receipt;
  return coalesce(v_current, false);
end
$$;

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

revoke all on function private.send_work(text, jsonb), private.read_work(text, jsonb),
  private.lock_work(text, bigint, integer), private.finish_work(text, bigint, integer, integer)
  from public, anon, authenticated, service_role;
grant execute on function private.send_work(text, jsonb), private.read_work(text, jsonb),
  private.lock_work(text, bigint, integer), private.finish_work(text, bigint, integer, integer)
  to ainigma_function_owner;
-- PGMQ itself is not a browser or worker API. Its SECURITY DEFINER wrappers
-- above run as the schema installer; domain functions run as the NOLOGIN owner.
revoke all on schema pgmq from public, anon, authenticated, service_role;
