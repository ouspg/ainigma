-- Run after the operator migration, before activating the API and runners.
-- Return only issue types and resource IDs. Never decrypt or print a secret.
begin read only;
set local search_path = pg_catalog;
set local statement_timeout = '60s';
set local lock_timeout = '2s';
set local row_security = off;

with credentials as (
  select coalesce(s.user_id, b.user_id) as owner_id, s.vault_secret_id, s.provider,
    count(*) over (partition by coalesce(s.user_id, b.user_id), s.provider) as references_count
  from private.range_provider_secrets s
  left join private.range_provider_owners b using (database_login_role)
)
select 'unresolved credential' as issue, c.vault_secret_id as resource_id
from credentials c
left join private.range_operators o on o.user_id = c.owner_id
left join vault.secrets v on v.id = c.vault_secret_id
where c.references_count <> 1 or o.user_id is null or v.id is null
union all
select 'unresolved provider profile', e.user_id
from private.range_compatible_endpoints e
left join private.range_provider_owners b using (database_login_role)
where e.revision is not null and (
  (e.database_login_role is not null and b.user_id is distinct from e.user_id)
  or not exists (select from credentials c where c.owner_id = e.user_id and c.provider = 'compatible-' || e.profile)
)
union all
select 'unresolved agent', a.agent_id
from private.range_agents a
where not exists (select from private.range_operators o where o.user_id = private.range_agent_owner(a.agent_id))
union all
select 'unresolved active key', k.key_id
from private.range_keys k
where k.revoked_at is null and k.expires_at > statement_timestamp()
  and not exists (select from private.range_runner_leases l where l.key_id = k.key_id)
  and (private.range_key_owner(k.key_id) is null
       or private.range_key_owner(k.key_id) is distinct from private.range_agent_owner(k.agent_id))
union all
select 'saved settings for a formerly shared agent', r.agent_id
from private.range_agent_runners r where r.user_id is distinct from private.range_agent_owner(r.agent_id)
union all
select 'unresolved evaluation', e.evaluation_id
from private.range_evaluations e
where not exists (select from private.range_operators o where o.user_id = e.user_id)
union all
select 'unresolved run', r.run_id
from private.range_runs r where r.deleted_at is null and private.range_run_owner(r) is null
order by 1, 2;
rollback;
