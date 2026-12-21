begin;
\ir ../../../supabase/tests/fixtures/toolkit.sql
select extensions.no_plan();

select t.only($$select private.range_operator_evaluation_policy()$$, array['ainigma_range_api'],
  'only the Range API can fetch the operator evaluation policy');
select t.denied('ainigma_range_api', $$select * from private.task_instance_capacity$$,
  '42501', null, 'the API cannot read instance capacity directly');
select t.remember('plan-policy', t.value('ainigma_range_api', $$select private.range_evaluation_policy()$$));
select extensions.ok(not (t.ref('plan-policy')::jsonb ?| array['provisioning_timeout_seconds',
    'max_absolute_lifetime_seconds', 'global_resource_limit', 'max_concurrent_provisioning',
    'runner_lease_seconds', 'max_agent_mutations_per_minute']),
  'the original plan policy remains independent of operational settings');
select t.row_count('private.task_instance_capacity', '{"capacity_key":true}', 0,
  'reading the plan policy leaves capacity uninitialized');
select t.remember('operator-policy', t.value('ainigma_range_api', $$select private.range_operator_evaluation_policy()$$));
select extensions.is(t.ref('operator-policy')::jsonb, t.ref('plan-policy')::jsonb || (
  select to_jsonb(limits) from (
    select provisioning_timeout_seconds, max_absolute_lifetime_seconds,
      global_resource_limit, max_concurrent_provisioning, private.range_runner_lease_seconds() as runner_lease_seconds,
      private.range_max_agent_mutations_per_minute() as max_agent_mutations_per_minute
    from private.task_instance_capacity
  ) limits), 'the first operator policy read initializes and reports the core defaults');
select t.act('ainigma_maintenance', $$select private.configure_task_instance_capacity(31, 7, 240, 1800, 4500)$$);
select t.is_json('ainigma_range_api', $$select private.range_operator_evaluation_policy()$$,
  t.ref('plan-policy')::jsonb || '{"global_resource_limit":31,"max_concurrent_provisioning":7,
    "provisioning_timeout_seconds":240,"max_absolute_lifetime_seconds":4500,
    "runner_lease_seconds":120,"max_agent_mutations_per_minute":120}'::jsonb,
  'the operator policy includes current capacity and lease limits as numbers');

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

-- Only Auth owns sessions. Age its timestamps to exercise the exact cutoffs
-- without waiting for refresh or manufacturing any range session state.
select t.remember('session', gen_random_uuid()::text);
select t.remember('factor', gen_random_uuid()::text);
select t.remember('restore', $$select private.range_session(t.ref('session'), '{}')$$);
select t.remember('login', $$select private.range_login(t.ref('session'), '{}')$$);
update private.range_operators set entitlement_changed_at = now() - interval '1 day'
  where user_id = t.user_id('staff');
update auth.users set email_confirmed_at = now() where id = t.user_id('staff');
insert into auth.mfa_factors (id, user_id, factor_type, status, created_at, updated_at)
values (t.id('factor'), t.user_id('staff'), 'totp', 'verified', now(), now());
insert into auth.sessions (id, user_id, factor_id, aal, created_at, updated_at)
values (t.id('session'), t.user_id('staff'), t.id('factor'), 'aal1', now(), now());
select t.denied('ainigma_range_api', t.ref('login'), 'PT403', 'operator_required',
  'an enrolled operator still needs a second-factor session');
update auth.sessions set aal = 'aal2' where id = t.id('session');
select t.is_json('ainigma_range_api', t.ref('login'),
  jsonb_build_object('user_id', t.user_id('staff'), 'expires_at', now() + interval '30 minutes'),
  'login reports the Auth identity and initial inactivity deadline');
select t.row_count('private.range_audit', jsonb_build_object('action', 'login', 'actor_id', t.user_id('staff')),
  1, 'only a successful login is audited');
select t.denied('ainigma_range_api', $$select private.range_session(t.user_id('staff')::text, '{}')$$,
  'PT401', 'session_required', 'a user ID cannot authorize a session');
select t.denied('ainigma_range_api', $$select private.range_session('invalid', '{}')$$,
  'PT401', 'session_required', 'an invalid session ID fails closed');
savepoint aged;
update auth.sessions set created_at = now() - interval '30 minutes' where id = t.id('session');
select t.denied('ainigma_range_api', t.ref('restore'), 'PT401', 'session_required',
  'inactivity expires a native session even while its row remains present');
update auth.sessions set created_at = now() - interval '7 hours 50 minutes',
  refreshed_at = now() at time zone 'UTC' where id = t.id('session');
select t.is_json('ainigma_range_api', t.ref('restore'),
  jsonb_build_object('user_id', t.user_id('staff'), 'expires_at', now() + interval '10 minutes'),
  'native refresh extends the inactivity deadline only up to the absolute limit');
update auth.sessions set created_at = now() - interval '8 hours' where id = t.id('session');
select t.denied('ainigma_range_api', t.ref('restore'), 'PT401', 'session_required',
  'a recent refresh cannot extend the absolute lifetime');
rollback to savepoint aged;
update auth.sessions set not_after = now() where id = t.id('session');
select t.denied('ainigma_range_api', t.ref('restore'), 'PT401', 'session_required',
  'an earlier Auth deadline overrides the configured limits');
rollback to savepoint aged;
update auth.mfa_factors set status = 'unverified' where id = t.id('factor');
select t.denied('ainigma_range_api', t.ref('restore'), 'PT401', 'session_required',
  'a session loses access immediately if its verified factor is removed');
rollback to savepoint aged;
update auth.users set banned_until = now() + interval '1 day' where id = t.user_id('staff');
select t.denied('ainigma_range_api', t.ref('restore'), 'PT401', 'session_required',
  'a ban denies an otherwise live session');
rollback to savepoint aged;
update private.range_operators set enabled = false where user_id = t.user_id('staff');
select t.denied('ainigma_maintenance', t.ref('provision'), '23505', 'operator_entitlement_conflict',
  'replaying a grant cannot reactivate a disabled operator');
update private.range_operators set enabled = true where user_id = t.user_id('staff');
select t.denied('ainigma_range_api', t.ref('restore'), 'PT401', 'session_required',
  're-enabling an operator cannot revive sessions issued before the change');
rollback to savepoint aged;
delete from auth.sessions where id = t.id('session');
select t.denied('ainigma_range_api', t.ref('restore'), 'PT401', 'session_required',
  'Auth logout revokes access immediately');
select t.is_json('ainigma_range_api', $$select private.range_logout(t.user_id('staff')::text, '{}')$$,
  '{"logged_out":true}', 'logout records the verified identity after Auth revocation');
select t.row_count('private.range_audit', jsonb_build_object('action', 'logout', 'actor_id', t.user_id('staff')),
  1, 'the logout audit identifies the operator');
select extensions.is((select count(*) from private.range_audit
  where action = 'provision_operator' and resource_id = t.user_id('staff')), 1::bigint,
  'only the effective grant is audited');

select * from extensions.finish();
rollback;
