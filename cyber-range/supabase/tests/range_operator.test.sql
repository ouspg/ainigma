begin;
\ir ../../../supabase/tests/fixtures/toolkit.sql
select extensions.no_plan();

select t.remember('track', 'public-' || gen_random_uuid());
select t.remember('provision',
  $$select private.register_range_operator(t.user_id('staff'), t.ref('track'))$$);
select t.denied(actor, t.ref('provision'), '42501', null,
  actor || ' cannot grant operator access')
from unnest(array['ainigma_range_api', 'ainigma_artifact_builder', 'staff']) as actor;
select t.is('ainigma_maintenance', t.ref('provision'), t.user_id('staff'),
  'maintenance grants access to an existing Auth user');
select t.is('ainigma_maintenance', t.ref('provision'), t.user_id('staff'),
  'replaying the same grant is idempotent');
select t.denied('ainigma_maintenance',
  $$select private.register_range_operator(t.user_id('staff'), 'another-track')$$,
  '23505', 'operator_entitlement_conflict', 'provisioning cannot move an operator to another track');
select t.denied('ainigma_maintenance',
  $$select private.register_range_operator(gen_random_uuid(), t.ref('track'))$$,
  '23503', null, 'provisioning cannot invent an Auth user');
update private.range_operators set enabled = false where user_id = t.user_id('staff');
select t.denied('ainigma_maintenance', t.ref('provision'), '23505', 'operator_entitlement_conflict',
  'replaying a grant cannot reactivate a disabled operator');
select extensions.is((select count(*) from private.range_audit
  where action = 'provision_operator' and resource_id = t.user_id('staff')), 1::bigint,
  'only the effective grant is audited');

select * from extensions.finish();
rollback;
