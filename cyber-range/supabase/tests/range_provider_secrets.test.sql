begin;
\ir ../../../supabase/tests/fixtures/toolkit.sql
select extensions.no_plan();

select t.executable_only_by('{ainigma_range_api}', 'only the range API has provider access',
  'private.range_provider_read(uuid,text)', 'private.range_provider_write(uuid,text,text,text)');
select t.executable_only_by('{}', 'the Vault adapters and authorization checks are internal',
  'private.range_require_provider_owner(uuid)', 'private.range_provider_id(uuid,text)',
  'private.range_provider_store(uuid,text,text,text)');
select t.tables_sealed('provider bindings are not a client interface',
  'private.range_provider_owners', 'private.range_provider_secrets');

select t.remember('read', $$select private.range_provider_read(t.user_id('staff'), 'chatgpt')$$);
select t.remember('create', $$select private.range_provider_write(
  t.user_id('staff'), 'chatgpt', '{"token":"fixture-one"}', null)$$);
select t.denied('ainigma_range_api', t.ref('read'), '42501', 'range_provider_owner_required',
  'a profile without an operator entitlement cannot read credentials');
select t.denied('ainigma_range_api', t.ref('create'), '42501', 'range_provider_owner_required',
  'a profile without an operator entitlement cannot store credentials');
select t.act('ainigma_maintenance', $$select private.register_range_operator(t.user_id('staff'), 'local-range', 'Vault Staff')$$);
select t.act('ainigma_maintenance', $$select private.register_range_operator(t.user_id('owner'), 'local-range', 'Vault Owner')$$);

-- An earlier API login bound a Vault reference to this operator.
select t.remember('other_login', 'api-' || gen_random_uuid());
insert into private.range_provider_owners values (t.ref('other_login'), t.user_id('staff'));
insert into private.range_provider_secrets (database_login_role, provider, vault_secret_id)
values (t.ref('other_login'), 'chatgpt', vault.create_secret('legacy-fixture'));
select t.remember('vault_id', (select vault_secret_id::text from private.range_provider_secrets
  where database_login_role = t.ref('other_login') and provider = 'chatgpt'));
select t.is('ainigma_range_api', t.ref('read'), 'legacy-fixture', 'the historical operator retains the stored token');
select t.is('ainigma_range_api', $$select private.range_provider_read(t.user_id('owner'), 'chatgpt')$$,
  null::text, 'a different operator cannot see the historical token');
select t.is('ainigma_range_api', $$select private.range_provider_write(
  t.user_id('owner'), 'chatgpt', 'replacement', 'missing')$$,
  false, 'a stale write cannot create a personal registration');
select t.is('ainigma_range_api', $$select private.range_provider_write(
  t.user_id('owner'), 'chatgpt', 'peer-fixture', null)$$,
  true, 'the same API login can store a second operator’s token');
select t.is('ainigma_range_api', t.ref('create'), false, 'a write expecting no registration cannot replace the historical token');
select t.is('ainigma_range_api', $$select private.range_provider_write(
  t.user_id('staff'), 'chatgpt', '{"token":"fixture-one"}', 'legacy-fixture')$$,
  true, 'rotation preserves the historical registration');
select t.is('ainigma_range_api', t.ref('read'), '{"token":"fixture-one"}', 'the rotated value is readable');
grant usage on schema vault to service_role;
select t.denied('ainigma_range_api', t.ref('read'), '42501', 'range_provider_vault_access_unsafe',
  'a restored platform grant stops provider reads');
revoke usage on schema vault from service_role;
grant usage on schema vault to ainigma_range_api;
select t.denied('ainigma_range_api', t.ref('create'), '42501', 'range_provider_vault_access_unsafe',
  'a direct Vault grant to the API stops writes');
revoke usage on schema vault from ainigma_range_api;
select t.denied('ainigma_range_api', format(
  'select private.range_provider_read(t.user_id(''staff''), %L)', provider),
  '22023', 'invalid_range_provider', 'only supported provider names are accepted')
from unnest(array[null, '', 'worker', gen_random_uuid()::text, 'compatible-', 'compatible-_invalid',
  'compatible-a/b', 'compatible-Upper', 'compatible-' || repeat('x', 33)]) as provider;
select t.denied('ainigma_range_api',
  $$select private.range_provider_write(t.user_id('staff'), 'chatgpt', repeat('x', 262145), null)$$,
  '22023', 'invalid_range_provider_value', 'provider content has a byte limit');
select t.denied('ainigma_range_api',
  $$select private.range_provider_write(t.user_id('staff'), 'chatgpt', null, null)$$,
  '22023', 'invalid_range_provider_value', 'null is not a valid new credential');

select t.denied('ainigma_range_api', $$select private.range_provider_write(
  t.user_id('staff'), 'compatible-test._-1', 'fixture', null)$$,
  '22023', 'invalid_range_provider', 'the API cannot bypass compatible endpoint revisions');
select t.remember('compatible', '{"base_url":"https://example.test/v1","api_key":"fixture-key"}');
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), '{"profile":"test._-1","name":"Fixture","base_url":"https://example.test/v1","models":[]}',
  t.ref('compatible'), null)$$,
  true, 'each compatible profile has an independent credential');
select t.is('ainigma_range_api', $$select private.range_provider_read(
  t.user_id('staff'), 'compatible-test')$$, null::text, 'a different profile cannot read that credential');
select t.is('ainigma_range_api', $$select private.range_provider_write(
  t.user_id('staff'), 'chatgpt', '{"token":"fixture-two"}', '{"token":"fixture-one"}')$$,
  true, 'a refresh uses the expected value');
select t.is('ainigma_range_api', $$select private.range_provider_write(
  t.user_id('staff'), 'chatgpt', 'stale', '{"token":"fixture-one"}')$$,
  false, 'a stale refresh cannot overwrite the new token');
select t.is('ainigma_range_api', t.ref('read'), '{"token":"fixture-two"}', 'refresh persists the latest token');
select t.is('ainigma_range_api', $$select private.range_provider_read(
  t.user_id('staff'), 'compatible-test._-1')$$, t.ref('compatible'), 'refresh leaves the key intact');
select extensions.is((select count(*) from private.range_provider_secrets r
  join vault.secrets s on s.id = r.vault_secret_id
  join vault.decrypted_secrets d on d.id = s.id
  where (r.database_login_role = t.ref('other_login') or r.user_id in (t.user_id('staff'), t.user_id('owner')))
    and s.name is null and s.description = '' and s.secret <> d.decrypted_secret),
  3::bigint, 'Vault stores all three encrypted values without plaintext metadata');
select extensions.is((select decrypted_secret from vault.decrypted_secrets where id = t.id('vault_id')),
  '{"token":"fixture-two"}', 'refresh preserves Vault identity');
select t.is('ainigma_range_api', $$select private.range_provider_read(t.user_id('owner'), 'chatgpt')$$,
  'peer-fixture', 'rotation leaves the second operator’s token unchanged');

select t.remember('duplicate_login', 'api-' || gen_random_uuid());
insert into private.range_provider_owners values (t.ref('duplicate_login'), t.user_id('staff'));
insert into private.range_provider_secrets (database_login_role, provider, vault_secret_id)
values (t.ref('duplicate_login'), 'chatgpt', vault.create_secret('duplicate-fixture'));
select t.denied('ainigma_range_api', t.ref('read'), '42501', 'range_provider_owner_ambiguous',
  'conflicting historical registrations block reads');
select t.denied('ainigma_range_api', t.ref('create'), '42501', 'range_provider_owner_ambiguous',
  'conflicting historical registrations block mutations');
select t.is('ainigma_range_api', $$select private.range_provider_read(t.user_id('owner'), 'chatgpt')$$,
  'peer-fixture', 'an ambiguity never transfers credentials to another operator');
delete from private.range_provider_secrets where database_login_role = t.ref('duplicate_login');

update private.range_operators set enabled = false where user_id = t.user_id('staff');
select t.denied('ainigma_range_api', t.ref('read'), '42501', 'range_provider_owner_required',
  'disabling the operator immediately blocks reads');
select t.denied('ainigma_range_api', t.ref('create'), '42501', 'range_provider_owner_required',
  'disabling the operator also blocks writes');
update private.range_operators set enabled = true where user_id = t.user_id('staff');
delete from vault.secrets where id = t.id('vault_id');
select t.denied('ainigma_range_api', t.ref('read'), 'P0002', null, 'a lost Vault row is an error');
select t.denied('ainigma_range_api', t.ref('create'), 'P0002', null, 'a lost Vault row is never silently replaced');

select * from extensions.finish();
rollback;
