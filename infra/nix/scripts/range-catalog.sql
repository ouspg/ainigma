-- Builder startup commits the process generation, all current inventories
-- and the first heartbeat together. Historical release pins do not count.
set transaction isolation level read committed, read only;
set local statement_timeout = '4s';
set local lock_timeout = '2s';
set local row_security = off;
set local search_path = pg_catalog;

-- A registration without a manifest or a still-authorized track must fail
-- the whole probe, even when another inventory is ready.
select not pg_is_in_recovery() and count(*) > 0
  and bool_and((m.source_revision = {revision}
    and private.builder_supports_track(s.labels, m.track_key)) is true) as ready
from private.worker_hosts h
join private.worker_task_support s using (worker_host_id)
join private.range_current_inventories i using (worker_host_id)
left join private.range_manifests m on m.digest = i.release_digest
where h.database_login_role = 'ainigma_range_builder' and h.worker_kind = 'artifact_builder'
  and h.status = 'active' and private.worker_recent(h.last_seen_at)
  and i.process_generation = h.current_process_generation and s.task_backend = 'instance';
