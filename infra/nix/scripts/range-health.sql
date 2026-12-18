-- Run in a fresh transaction on the range primary. Require the registered
-- local route and the builder serving this host to have current heartbeats.
set transaction isolation level read committed, read only;
set local statement_timeout = '4s';
set local lock_timeout = '2s';
set local row_security = off;
set local search_path = pg_catalog;

select not pg_is_in_recovery()
  and exists (
    select from private.worker_hosts w
    join private.worker_ingress_endpoints e using (worker_host_id)
    join private.ingress_allowed_worker_endpoints a using (endpoint_id)
    join private.ingress_hosts i using (ingress_host_id)
    where w.database_login_role = 'ainigma_range_sandbox' and w.worker_kind = 'instance_worker'
      and i.database_login_role = 'ainigma_range_ingress'
      and w.status = 'active' and i.status = 'active' and e.enabled and e.transport = 'local_unix'
      and w.current_process_generation is not null and i.current_process_generation is not null
      and private.worker_recent(w.last_seen_at) and private.worker_recent(i.last_seen_at)
  )
  and exists (
    select from private.worker_hosts b
    where b.database_login_role = 'ainigma_range_builder' and b.worker_kind = 'artifact_builder'
      and b.status = 'active' and b.current_process_generation is not null
      and private.worker_recent(b.last_seen_at)
  ) as healthy;
