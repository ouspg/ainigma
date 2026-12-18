-- Run in a fresh transaction after closing admission on every API process.
-- The caller must consume only the final boolean and end the transaction
-- before doing any other work. Any error or timeout leaves idleness unproven.
set transaction isolation level read committed, read only;
set local statement_timeout = '4s';
set local lock_timeout = '2s';
set local row_security = off;
set local search_path = pg_catalog;

-- Each admission holds the shared lock from before its final marker check
-- until commit. Take a new READ COMMITTED snapshot *after* obtaining this lock.
select pg_advisory_xact_lock(1396786247, 1);

-- Queued trials have no run or clock and must survive the upgrade. A lease
-- remains busy until the runner releases it or the API completes revocation.
select not pg_is_in_recovery()
  and not exists (select from private.range_runs where status = 'running')
  and not exists (select from private.range_runner_leases)
  and not exists (select from private.task_generation_operations where status in ('queued', 'claimed'))
  and not exists (select from private.task_instances where state in ('provisioning', 'ready', 'cleanup_pending'))
  and not exists (select from private.task_instance_control_operations where status in ('queued', 'claimed'))
  and not exists (select from private.ingress_sessions where state in ('reserved', 'active', 'closing'))
  as idle;
