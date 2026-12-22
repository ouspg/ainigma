begin;
\ir ../../../supabase/tests/fixtures/toolkit.sql
select extensions.no_plan();

select t.executable_only_by('{ainigma_range_api}', 'only the range API manages compatible endpoints',
  'private.range_compatible_list(uuid)', 'private.range_compatible_save(uuid,jsonb,text,uuid)',
  'private.range_compatible_remove(uuid,text,uuid)');
select t.executable_only_by('{}', 'the endpoint validators are internal',
  'private.range_model_token(text)', 'private.range_compatible_tokens(jsonb,integer,text)',
  'private.range_compatible_check_binding(private.range_compatible_endpoints)');
select t.tables_sealed('endpoint metadata has no direct client access', 'private.range_compatible_endpoints');

select t.remember('body', '{"profile":"lab","name":"Lab","base_url":"http://[::1]:11434/v1",
  "models":["org/Model"],"efforts":{"org/Model":["low","high"]}}');
select t.remember('keyless', '{"base_url":"http://[::1]:11434/v1","api_key":null}');
select t.remember('secret', '{"base_url":"http://[::1]:11434/v1","api_key":"fixture-key"}');
select t.remember('list', $$select private.range_compatible_list(t.user_id('staff'))$$);
select t.remember('create', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('body')::jsonb, t.ref('keyless'), null)$$);
select t.remember('read', $$select private.range_provider_read(t.user_id('staff'), 'compatible-lab')$$);
select t.denied('ainigma_range_api', t.ref('list'), '42501', 'range_provider_owner_required',
  'listing requires a live operator');
select t.denied('ainigma_range_api', t.ref('create'), '42501', 'range_provider_owner_required',
  'an unentitled caller cannot claim the login');
select t.act('ainigma_maintenance', $$select private.register_range_operator(t.user_id('staff'), 'local-range', 'Provider Staff')$$);
select t.act('ainigma_maintenance', $$select private.register_range_operator(t.user_id('owner'), 'local-range', 'Provider Owner')$$);
select t.is('ainigma_range_api', t.ref('list'), '[]'::jsonb, 'an operator without saved providers has an empty catalog');

select t.denied('ainigma_range_api', format(
  $$select private.range_compatible_save(t.user_id('staff'), t.ref('body')::jsonb || %L::jsonb,
    t.ref('secret'), null)$$, patch),
  '22023', 'invalid_range_endpoint', 'metadata rejects unknown fields, malformed names, URLs and capabilities')
from unnest(array[
  '{"api_key":"fixture-key"}', '{"name":" trailing "}', '{"base_url":"https://token@example.test/v1"}',
  '{"base_url":"https://example.test?token=key"}', '{"models":[1]}', '{"models":["a","a"]}',
  '{"models":["a b"]}', '{"efforts":null}', '{"efforts":{"a":[false]}}', '{"efforts":{"bad model":[]}}',
  '{"efforts":{"a":["low","low"]}}', '{"efforts":{"a":["invalid effort"]}}'
]) patch;

select t.denied('ainigma_range_api', format(
  $$select private.range_compatible_save(t.user_id('staff'), t.ref('body')::jsonb, %L, null)$$, secret),
  '22023', 'invalid_range_endpoint_credential', 'the Vault envelope must be explicit, bounded and URL-bound')
from unnest(array[
  'not-json', '{}', '{"base_url":"http://[::1]:11434/v1"}',
  '{"base_url":"http://[::1]:11434/v1","api_key":true}',
  '{"base_url":"http://[::1]:11434/v1","api_key":"a b"}',
  '{"base_url":"http://[::1]:11434/v1","api_key":""}',
  '{"base_url":"http://[::1]:11434/v1","api_key":null,"extra":false}',
  '{"base_url":"https://elsewhere.test/v1","api_key":"fixture-key"}',
  jsonb_build_object('base_url', 'http://[::1]:11434/v1', 'api_key', repeat('x', 4097))::text
]) secret;
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('body')::jsonb, null, null)$$, false, 'a refresh cannot create an endpoint');
-- Force failure after Vault creation, during the metadata write.
revoke insert on private.range_compatible_endpoints from ainigma_function_owner;
select t.denied('ainigma_range_api', t.ref('create'), '42501', null,
  'a failed metadata write fails the whole operation');
grant insert on private.range_compatible_endpoints to ainigma_function_owner;
select t.is('ainigma_range_api', t.ref('read'), null::text, 'the failed write left no credential');
select extensions.is_empty($$select from private.range_provider_secrets where user_id = t.user_id('staff')$$,
  'failed saves did not leave a Vault reference');

select t.is('ainigma_range_api', t.ref('create'), true, 'explicitly keyless discovery creates a personal connection');
select t.is('ainigma_range_api', t.ref('read'), t.ref('keyless'), 'keyless authorization is explicit in Vault');
select t.is('ainigma_range_api', t.ref('create'), false, 'two competing creates cannot both win');
select t.remember('revision', (select revision::text from private.range_compatible_endpoints
  where user_id = t.user_id('staff') and profile = 'lab'));
select t.is('ainigma_range_api', t.ref('list'),
  jsonb_build_array(t.ref('body')::jsonb || jsonb_build_object('revision', t.id('revision'))),
  'the catalog only contains public metadata and the revision');
select t.is('ainigma_range_api', $$select private.range_compatible_list(t.user_id('owner'))$$,
  '[]'::jsonb, 'another enabled operator cannot list this catalog');
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('owner'), t.ref('body')::jsonb || '{"name":"Peer","connection":{"org_id":"peer"}}',
  t.ref('secret'), null)$$, true, 'another operator can use the same profile name independently');
select t.is('ainigma_range_api', $$select private.range_compatible_remove(
  t.user_id('owner'), 'lab', t.id('revision'))$$,
  false, 'a different operator cannot remove the profile with a known revision');
select t.is('ainigma_range_api', t.ref('read'), t.ref('keyless'), 'the independent profile has its own credential');
select t.is('ainigma_range_api', $$select private.range_compatible_list(t.user_id('owner'))->0->'connection'$$,
  '{"org_id":"peer"}'::jsonb, 'the second operator sees their own connection settings');

select t.remember('rebind', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('body')::jsonb || '{"base_url":"https://elsewhere.test/v1"}',
  '{"base_url":"https://elsewhere.test/v1","api_key":null}', $$);
select t.is('ainigma_range_api', t.ref('rebind') || $$t.id('revision'))$$, false,
  'a current revision cannot redirect an existing provider');
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('body')::jsonb, t.ref('secret'), t.id('revision'))$$, true,
  'an authorized replacement updates the credential and revision atomically');
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('body')::jsonb, t.ref('keyless'), t.id('revision'))$$, false,
  'a late rotation cannot overwrite the new key');
select t.is('ainigma_range_api', $$select private.range_compatible_remove(
  t.user_id('staff'), 'lab', t.id('revision'))$$, false, 'a stale removal cannot overwrite the new key');
select t.is('ainigma_range_api', t.ref('read'), t.ref('secret'), 'the winning credential survives');
select t.remember('rotate', (select revision::text from private.range_compatible_endpoints
  where user_id = t.user_id('staff') and profile = 'lab'));
select t.remember('models', (select jsonb_agg('org/model-' || i order by i)::text
  from generate_series(1, 256) i));
select t.remember('catalog', (t.ref('body')::jsonb || jsonb_build_object(
  'models', t.ref('models')::jsonb || '["~org/latest","org/model:free"]'::jsonb,
  'efforts', '{"~org/latest":["low"]}'::jsonb,
  'model_defaults', '{"org/model:free":{"temperature":0.4}}'::jsonb))::text);
select t.remember('refresh', $$select private.range_compatible_save(t.user_id('staff'),
  t.ref('catalog')::jsonb, null, t.id('rotate'))$$);
select t.is('ainigma_range_api', t.ref('refresh'), true, 'refresh accepts a large catalog with aliases and variants');
select t.is('ainigma_range_api', t.ref('read'), t.ref('secret'), 'refresh leaves the credential intact');
select t.remember('fresh', (select revision::text from private.range_compatible_endpoints
  where user_id = t.user_id('staff') and profile = 'lab'));
select t.is('ainigma_range_api', t.ref('list'),
  jsonb_build_array(t.ref('catalog')::jsonb || jsonb_build_object('revision', t.id('fresh'))),
  'a keyed listing exposes no credential');
select t.remember('remove', $$select private.range_compatible_remove(t.user_id('staff'), 'lab', t.id('fresh'))$$);
select t.is('ainigma_range_api', t.ref('remove'), true, 'the current revision can be removed');
select t.is('ainigma_range_api', t.ref('list'), '[]'::jsonb, 'a removed provider disappears from discovery');
select t.is('ainigma_range_api', t.ref('read'), '{"removed":true}', 'removal erases the key without enabling keyless access');
select t.is('ainigma_range_api', t.ref('refresh'), false, 'a late discovery cannot undo removal');
select t.is('ainigma_range_api', t.ref('rebind') || 'null)', false,
  'a removed profile cannot redirect historical evaluations');
select t.is('ainigma_range_api', t.ref('create'), true, 'an explicit save can restore the same destination');
select t.is('ainigma_range_api', t.ref('remove'), false, 'restoring a profile never reuses a revision');

select t.remember('settings_body', (t.ref('body')::jsonb || '{
  "profile":"settings-lab", "connection":{"org_id":"org_fixture","project_id":"proj_fixture"},
  "header_names":["x-api-key"], "model_defaults":{"org/Model":{"temperature":0.4,"reasoning_effort":"high"}}
}')::text);
select t.remember('settings_secret', '{"base_url":"http://[::1]:11434/v1","api_key":null,
  "headers":{"x-api-key":"fixture-custom-secret"}}');
select t.denied('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('settings_body')::jsonb, t.ref('keyless'), null)$$,
  '22023', 'invalid_range_endpoint_credential', 'public header names must agree with the Vault envelope');
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('settings_body')::jsonb, t.ref('settings_secret'), null)$$, true,
  'settings and custom header credentials are saved together');
select t.remember('settings_revision', (select revision::text from private.range_compatible_endpoints
  where user_id = t.user_id('staff') and profile = 'settings-lab'));
select t.is('ainigma_range_api', $$select value from jsonb_array_elements(
    private.range_compatible_list(t.user_id('staff'))) where value->>'profile' = 'settings-lab'$$,
  t.ref('settings_body')::jsonb || jsonb_build_object('revision', t.id('settings_revision')),
  'the catalog exposes settings and header names without header credentials');
select t.is('ainigma_range_api', $$select private.range_provider_read(t.user_id('staff'), 'compatible-settings-lab')$$,
  t.ref('settings_secret'), 'custom header values are kept in Vault with the provider credential');
select t.is('ainigma_range_api', $$select private.range_compatible_save(t.user_id('staff'),
  t.ref('settings_body')::jsonb || '{"header_names":[]}', null, t.id('settings_revision'))$$, false,
  'a metadata-only update cannot change the saved header names');
select t.is('ainigma_range_api', $$select private.range_compatible_remove(
  t.user_id('staff'), 'settings-lab', t.id('settings_revision'))$$, true, 'removal clears the configured endpoint');
select t.is('ainigma_range_api', $$select private.range_provider_read(t.user_id('staff'), 'compatible-settings-lab')$$,
  '{"removed":true}', 'removal erases the custom header credentials');

-- Historical profiles stay with the operator and at their original URL.
select t.remember('other_login', 'api-' || gen_random_uuid());
insert into private.range_provider_owners values (t.ref('other_login'), t.user_id('staff'));
insert into private.range_provider_secrets (database_login_role, provider, vault_secret_id) values
  (t.ref('other_login'), 'compatible-retired', vault.create_secret('{"removed":true}')),
  (t.ref('other_login'), 'compatible-other', vault.create_secret(t.ref('secret'))),
  (t.ref('other_login'), 'compatible-legacy', vault.create_secret(t.ref('secret')));
insert into private.range_compatible_endpoints (user_id, profile, database_login_role, base_url)
values (t.user_id('staff'), 'retired', t.ref('other_login'), t.ref('body')::jsonb->>'base_url');
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('body')::jsonb || '{"profile":"retired"}', t.ref('keyless'), null)$$, true,
  'a different API login can restore the same operator’s profile');
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('body')::jsonb || '{"profile":"other","base_url":"https://elsewhere.test/v1"}',
  '{"base_url":"https://elsewhere.test/v1","api_key":null}', null)$$, false,
  'another login’s legacy profile cannot be reused by the same owner at a new destination');
insert into private.range_compatible_endpoints
  (user_id, profile, database_login_role, base_url, revision, name, models, efforts)
values (t.user_id('staff'), 'other', t.ref('other_login'), t.ref('body')::jsonb->>'base_url',
  gen_random_uuid(), 'Other login', '[]', '{}');
select t.is('ainigma_range_api', $$select jsonb_array_length(private.range_compatible_list(t.user_id('staff')))$$,
  3, 'historical and personal profiles are listed together for the same operator');

select t.remember('wrong_login', 'api-' || gen_random_uuid());
insert into private.range_provider_owners values (t.ref('wrong_login'), t.user_id('owner'));
insert into private.range_compatible_endpoints
  (user_id, profile, database_login_role, base_url, revision, name, models, efforts)
values (t.user_id('owner'), 'other', t.ref('other_login'), t.ref('body')::jsonb->>'base_url',
  gen_random_uuid(), 'Inconsistent login', '[]', '{}');
select t.denied('ainigma_range_api', $$select private.range_compatible_list(t.user_id('owner'))$$,
  'P0002', 'range_provider_secret_missing', 'metadata cannot surface another operator’s legacy credential');
insert into private.range_provider_secrets (database_login_role, provider, vault_secret_id)
values (t.ref('wrong_login'), 'compatible-other', vault.create_secret(t.ref('keyless')));
select t.denied('ainigma_range_api', $$select private.range_compatible_list(t.user_id('owner'))$$,
  '42501', 'range_provider_owner_ambiguous', 'conflicting operator and login provenance fails closed');
delete from private.range_compatible_endpoints where user_id = t.user_id('owner') and profile = 'other';

-- Simulate a Vault entry created before the database held endpoint metadata.
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('body')::jsonb || '{"profile":"legacy","base_url":"https://elsewhere.test/v1"}',
  '{"base_url":"https://elsewhere.test/v1","api_key":null}', null)$$, false,
  'a legacy profile also retains its original destination');
select t.is('ainigma_range_api', $$select private.range_provider_read(t.user_id('staff'), 'compatible-legacy')$$,
  t.ref('secret'), 'a rejected adoption preserves the legacy credential');
select t.is('ainigma_range_api', $$select private.range_compatible_save(
  t.user_id('staff'), t.ref('body')::jsonb || '{"profile":"legacy"}', t.ref('keyless'), null)$$, true,
  'an explicit save at the original destination can adopt a legacy profile');

select t.is('ainigma_range_api', format($$select private.range_compatible_save(t.user_id('staff'),
  t.ref('body')::jsonb || jsonb_build_object('profile', %L), t.ref('keyless'), null)$$, 'lab-' || n),
  n <= 8, 'the eight active profiles per owner include all their logins')
from generate_series(5, 9) n;
select t.is('ainigma_range_api', $$select private.range_provider_read(t.user_id('staff'), 'compatible-lab-9')$$,
  null::text, 'an excess credential is never stored');
update private.range_operators set enabled = false where user_id = t.user_id('staff');
select t.denied('ainigma_range_api', t.ref('list'), '42501', 'range_provider_owner_required',
  'revocation blocks previously authorized metadata');
select t.denied('ainigma_range_api', t.ref('remove'), '42501', 'range_provider_owner_required',
  'revocation blocks mutations before revision checks');

select * from extensions.finish();
rollback;
