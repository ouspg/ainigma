-- Offline inventory for a drained Range. A managed profile belongs to one
-- trial for life. Its membership survives even deletion of the run report.
begin read only;
set local statement_timeout = '30s';
set local lock_timeout = '2s';
set local row_security = off;
set local search_path = pg_catalog;

select g.generation_id, image.image_digest,
  case when not pg_is_in_recovery()
    and member.status = 'revoked' and member.revocation_source = 'managed_closure'
    and g.status <> 'pending'
    and not exists (select from private.range_runs r
      where r.profile_id = g.profile_id and r.status = 'running')
    and not exists (select from private.task_generation_operations op
      where op.generation_id = g.generation_id and op.status in ('queued', 'claimed'))
    and not exists (select from private.task_instances i
      where i.generation_id = g.generation_id and i.state <> 'stopped')
    and not exists (select from private.task_instance_control_operations c
      where c.generation_id = g.generation_id and c.status in ('queued', 'claimed'))
    and not exists (select from private.task_generation_artifacts other
      where other.artifact_digest = image.image_digest and other.generation_id <> g.generation_id)
    then 'retire' else 'keep' end
from private.task_instance_images image
join private.task_generations g using (generation_id)
join private.managed_participants p using (profile_id, offering_id)
join public.offering_memberships member using (profile_id, offering_id)
where g.backend = 'instance' and image.image_ref = 'sha256:' || image.image_digest
order by g.generation_id;
commit;
