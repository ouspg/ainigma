-- Scheduled jobs (pg_cron).
--
-- All cron jobs live in this file: the extension, the schedules, and
-- the functions that exist only to fulfill a cron job.
-- Functions with a broader role stay with their domain.
-- Only job-only functions belong here.
create extension if not exists pg_cron;

-- ============================================================================
-- RETENTION
-- ============================================================================

-- Webhook payloads are durable wake-up hints, not authority: the worker
-- reads them only to identify a stable membership hint and always verifies
-- current provider state. Terminal events (processed, blocked) are purged
-- after the retention window so routine webhook traffic does not grow the
-- database forever. Active events (queued, processing) are never purged.
create function private.purge_external_platform_webhook_events(
  p_retention interval default interval '7 days'
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_purged integer;
begin
  if p_retention is null or p_retention <= interval '0' then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_webhook_retention';
  end if;

  delete from private.external_platform_webhook_events
  where state in ('processed', 'blocked')
    and updated_at < clock_timestamp() - p_retention;

  get diagnostics v_purged = row_count;
  return v_purged;
end
$function$;

-- Purge terminal webhook events daily, keeping seven days of history.
select cron.schedule(
  'purge-external-platform-webhooks',
  '0 3 * * *',
  $$select private.purge_external_platform_webhook_events()$$
);
