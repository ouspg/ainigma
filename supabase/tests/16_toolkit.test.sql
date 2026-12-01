begin;
\ir fixtures/toolkit.sql

select extensions.plan(70);

-- The toolkit is trusted by every converted suite, so each helper is shown to
-- fail when the boundary it guards is broken. `check_test` consumes a helper's
-- result and asserts whether it passed.
create function t.fails(p_result text, p_description text)
returns setof text language sql set search_path = extensions
as $function$
  select extensions.check_test(p_result, false, p_description);
$function$;
create function t.passes(p_result text, p_description text)
returns setof text language sql set search_path = extensions
as $function$
  select extensions.check_test(p_result, true, p_description);
$function$;

-- Probe objects. Nothing here touches an application table.
create table t.probe_rows (id integer primary key, secret text);
insert into t.probe_rows values (1, 'kept');
-- Refuses each kind of caller the way the application does.
create function t.require_owner()
returns boolean language plpgsql security definer set search_path = ''
as $function$
begin
  if pg_catalog.current_setting('role') <> 'authenticated' then
    raise insufficient_privilege using message = 'role_not_granted';
  elsif auth.uid() is null then
    raise sqlstate 'PT401' using message = 'authentication_required';
  elsif not exists (select 1 from auth.users where id = auth.uid()) then
    raise sqlstate 'PT403' using message = 'profile_not_provisioned';
  end if;
  return auth.uid() = t.user_id('owner');
end;
$function$;
create function t.owner_only()
returns integer language plpgsql security invoker set search_path = ''
as $function$
begin
  if not t.require_owner() then
    raise sqlstate 'PT404' using message = 'owner_required';
  end if;
  return 1;
end;
$function$;
create function t.owner_rows()
returns setof integer language sql security invoker set search_path = ''
as $function$
  select 1 where t.require_owner();
$function$;
create function t.sealed_routine() returns integer language sql as 'select 1';
revoke all on function t.sealed_routine() from public;

-- Actors and identity.
select t.passes(
  t.returns(
    'owner',
    $$select pg_catalog.current_setting('role') as role,
        auth.uid() = t.user_id('owner') as is_owner,
        (auth.jwt() ->> 'sub')::uuid = t.user_id('owner') as subject_claim$$,
    '{"role": "authenticated", "is_owner": true, "subject_claim": true}', 'x'
  ),
  'a persona statement runs as that authenticated user, with both JWT subject forms'
);
select t.passes(
  t.returns(
    'authenticated_without_subject',
    $$select current_user::text as role, auth.uid() is null as no_subject$$,
    '{"role": "authenticated", "no_subject": true}', 'x'
  ),
  'the subject-less caller is authenticated but carries no subject'
);
select t.passes(
  t.returns(
    'unprovisioned_user',
    $$select auth.uid() = t.id('unprovisioned_user') as generated_subject$$,
    '{"generated_subject": true}', 'x'
  ),
  'the unprovisioned caller carries a subject'
);
select extensions.is(
  (select count(*)::integer from auth.users where id = t.id('unprovisioned_user')), 0,
  'the unprovisioned caller has no Auth user');
select t.new_person('toolkitGuest');
select t.passes(
  t.is('toolkitGuest', $$select auth.uid() = t.user_id('toolkitGuest')$$, true, 'x'),
  'a person a suite creates becomes an actor'
);
select t.new_actor('toolkitWorker', 'ainigma_ingress', '{"worker_login": "probe"}');
select t.passes(
  t.returns(
    'toolkitWorker',
    $$select current_user::text as role,
        pg_catalog.current_setting('request.jwt.claims')::jsonb ->> 'worker_login' as login$$,
    '{"role": "ainigma_ingress", "login": "probe"}', 'x'
  ),
  'a claims actor runs as its role with its claims'
);
select t.passes(
  t.returns(
    'anon', $$select pg_catalog.current_setting('role') as role, auth.uid() is null as anonymous$$,
    '{"role": "anon", "anonymous": true}', 'x'
  ),
  'an API role statement runs without a subject'
);
select t.passes(
  t.returns(
    'ainigma_publisher', $$select current_user::text as role$$,
    '{"role": "ainigma_publisher"}', 'x'
  ),
  'a capability role statement runs as that role'
);
select extensions.is(
  current_user::text || '/' || coalesce(nullif(current_setting('request.jwt.claims', true), ''), '-'),
  'postgres/-', 'every helper returns to the test owner with no claims left behind');
select t.passes(
  t.denied('owner', $$select 1 / 0$$, '22012', null, 'x'), 'denied passes on the raised SQLSTATE'
);
select extensions.is(current_user::text,
  'postgres', 'a failing statement still returns to the test owner');
select extensions.throws_ok(
  $$select t.lives('nobody', 'select 1', 'x')$$, 'P0002', null,
  'an unknown actor raises instead of running unauthenticated');
select extensions.throws_ok(
  $$select t.id('never-remembered')$$, 'P0002', null, 'an unknown reference raises');
select extensions.throws_ok(
  $$select t.user_id('missing-persona')$$, 'P0002', null,
  'a missing persona raises before a security scenario runs');
select extensions.throws_ok(
  $$select t.replace('never-remembered', '1')$$, 'P0002', null,
  'only an existing reference can be replaced');
select t.remember('probe', '1');
select extensions.throws_ok(
  $$select t.remember('probe', '2')$$, '23505', null, 'a reference cannot be silently replaced');
select extensions.throws_ok(
  $$select t.offering('missing-course')$$, 'P0002', null, 'an unknown offering raises');

-- Scenario assertions.
select t.passes(t.is('owner', $$select 1::bigint$$, 1, 'x'), 'is compares values, not SQL types');
select t.passes(t.is('owner', $$select 'ready'::text$$, 'ready', 'x'), 'is accepts a text expectation');
select t.fails(t.is('owner', $$select 1$$, 2, 'x'), 'is fails on a different value');
select t.fails(t.is('owner', $$select 1, 2$$, 1, 'x'), 'is fails on more than one column');
select t.fails(t.is('owner', $$select 1 / 0$$, 1, 'x'), 'is fails when the statement raises');
select extensions.throws_ok(
  $$select t.act('owner', 'select 1 / 0')$$, 'P0001', null, 'a failing setup step raises');
select t.fails(
  t.returns('owner', $$select 1 as value$$, '{"value": 2}', 'x'),
  'returns fails on a different row'
);
select t.fails(
  t.returns('owner', $$select 1 as value from pg_catalog.generate_series(1, 2)$$, '{"value": 1}', 'x'),
  'returns fails when an object is expected but several rows come back'
);
select t.fails(
  t.returns('owner', $$select 1 / 0 as value$$, '{"value": 1}', 'x'),
  'returns fails when the statement raises'
);
select t.fails(t.returns('owner', $$select 1 as value$$, null, 'x'), 'returns fails without an expectation');
select t.fails(t.lives('owner', $$select 1 / 0$$, 'x'), 'lives fails when the statement raises');
select t.fails(
  t.denied('owner', $$select 1$$, '42501', null, 'x'), 'denied fails when the statement succeeds'
);
select t.fails(
  t.denied('owner', $$select 1 / 0$$, '42501', null, 'x'), 'denied fails on a different SQLSTATE'
);
select t.fails(
  t.denied('memberCourseA', $$select t.owner_only()$$, 'PT404', 'another_message', 'x'),
  'denied fails on a different message'
);
select t.fails(t.denied('owner', $$select 1 / 0$$, null, null, 'x'), 'denied fails without a SQLSTATE');
select t.passes(
  t.denied('memberCourseA', $$select t.owner_only()$$, 'PT404', 'owner_required', 'x'),
  'denied passes on the exact SQLSTATE and message'
);

-- Deny-by-default boundaries.
select t.passes(
  t.only($$select t.owner_only()$$, array['owner'], 'x'),
  'only passes when the listed actor succeeds and each other kind gets its own SQLSTATE'
);
select t.fails(
  t.only($$select t.owner_only()$$, array['owner', 'instructor'], 'x'),
  'only fails when a listed actor is denied'
);
select t.fails(
  t.only($$select t.owner_only()$$, '{}', 'x'), 'only fails when an unlisted actor succeeds'
);
select t.fails(
  t.only($$select t.owner_only()$$, array['owner'], 'x', array['PT403']),
  'only fails when a person is refused for a reason the assertion does not accept'
);
select t.fails(
  t.only($$select 1 / (t.owner_only() - 1)$$, '{}', 'x'),
  'only fails when a caller is refused with another kind''s SQLSTATE'
);
select t.passes(
  t.only($$select 1 where t.require_owner() is not null$$, array['@people'], 'x'),
  '@people stands for every person in the world'
);
select t.passes(
  t.only($$select * from t.owner_rows()$$, array['owner'], 'x', array['empty']),
  'only accepts an empty result as a person''s denial when asked to'
);
select t.fails(
  t.only($$select * from t.owner_rows()$$, array['owner'], 'x'),
  'only does not accept an empty result as a denial by default'
);
select t.passes(
  t.only($$delete from t.probe_rows$$, '{}', 'x', array['42501']),
  'only passes when every actor is denied a write'
);
grant delete on t.probe_rows to authenticated;
select t.fails(
  t.only($$delete from t.probe_rows$$, '{}', 'x', array['42501']),
  'only detects a write that became possible'
);
select extensions.is(
  (select count(*)::integer from t.probe_rows), 1, 'a boundary probe never keeps its effects');
select extensions.throws_ok(
  $$select t.only('select 1', array['nobody'], 'x')$$, '22023', null,
  'only rejects an allow list naming an unknown actor');
select extensions.throws_ok(
  $$select t.only('select 1', array['owner'], 'x', '{}')$$, '22023', null,
  'only rejects an empty person denial');
select extensions.throws_ok(
  $$select t.only('select 1', array['postgres'], 'x')$$, '22023', null,
  'a trusted platform role cannot be listed as an allowed caller');

-- Fixture inputs never confer the publisher's authority.
select t.passes(
  t.denied(
    'owner', $$select * from t.register_assignment_fixture('staff-review-one')$$, '42501', null, 'x'
  ),
  'fixture registration cannot elevate an authenticated caller'
);
select extensions.throws_ok(
  $$select t.fixture_manifests(array['staff-review-one', 'missing-assignment'])$$, 'P0002', null,
  'publication input cannot silently omit a missing fixture');

-- Row visibility.
select t.passes(t.visible_only($$select * from t.owner_rows()$$, array['owner'], 'x'),
  'visible_only passes when only the listed actor sees rows');
select t.fails(t.visible_only($$select * from t.owner_rows()$$, '{}', 'x'),
  'visible_only fails when an unlisted actor sees a row');
select t.fails(t.visible_only($$select * from t.owner_rows()$$, array['owner', 'instructor'], 'x'),
  'visible_only fails when a listed actor sees nothing');
select t.fails(t.visible_only($$select 1 / 0$$, '{}', 'x'),
  'visible_only does not count an unrelated error as a refusal');
grant select on t.probe_rows to authenticated;
select t.fails(t.visible_only($$with gone as (delete from t.probe_rows returning id) select * from gone$$,
  '{}', 'x'), 'visible_only flags a write that succeeds for an unlisted actor');
select extensions.is((select count(*)::integer from t.probe_rows), 1, 'a visibility probe keeps no effects');

-- Tenant isolation.
create table t.owned_rows (owner_key text, id integer);
insert into t.owned_rows values ('owner', 1), ('instructor', 2);
grant select on t.owned_rows to authenticated;
create function t.my_rows() returns setof t.owned_rows language sql security invoker set search_path = ''
as $$ select * from t.owned_rows where t.user_id(owner_key) = auth.uid() $$;
select t.passes(t.only_own($$select * from t.my_rows()$$, 'id',
  $$select 1 from t.owned_rows where id = $1::integer and t.profile(owner_key) = $2$$, 'x'),
  'only_own passes when each person receives only their own rows');
select t.fails(t.only_own($$select * from t.owned_rows$$, 'id',
  $$select 1 from t.owned_rows where id = $1::integer and t.profile(owner_key) = $2$$, 'x'),
  'only_own fails when a person receives another person''s row');
select t.fails(t.only_own($$select * from t.owned_rows where false$$, 'id', $$select 1$$, 'x'),
  'only_own fails when no row is ever returned, since that proves nothing');

-- Row counts.
select t.passes(t.row_count('t.probe_rows', '{"id": 1}', 1, 'x'), 'row_count passes on the exact count');
select t.passes(
  t.row_count('t.probe_rows', jsonb_build_object('id', 1, 'secret', 'kept'), 1, 'x'),
  'row_count matches every named column');
select t.fails(t.row_count('t.probe_rows', '{"id": 2}', 1, 'x'), 'row_count fails on a different count');
select t.fails(
  t.row_count('t.probe_rows', jsonb_build_object('id', 1, 'secret', 'other'), 1, 'x'),
  'row_count fails when one named column differs');
select extensions.throws_ok($$select t.row_count('t.probe_rows', '{"missing": 1}', 0, 'x')$$,
  '42703', null, 'row_count rejects a column the table does not have');
select extensions.throws_ok($$select t.row_count('t.probe_rows', '{}', 1, 'x')$$,
  '22023', null, 'row_count rejects an empty match, which would count the whole table');

-- Exact grants.
select t.passes(
  t.executable_only_by('{}', 'x', 't.sealed_routine()'), 'a routine nobody may execute is sealed'
);
grant execute on function t.sealed_routine() to public;
select t.fails(
  t.executable_only_by('{}', 'x', 't.sealed_routine()'), 'a PUBLIC grant breaks a sealed routine'
);
revoke execute on function t.sealed_routine() from public;
grant execute on function t.sealed_routine() to authenticated, supabase_auth_admin;
select t.fails(
  t.executable_only_by('{authenticated}', 'x', 't.sealed_routine()'),
  'a grant to a role nobody listed breaks an exact grant'
);
revoke all on t.probe_rows from authenticated;
grant select (id) on t.probe_rows to ainigma_ingress;
select t.fails(
  t.tables_sealed('x', 't.probe_rows'), 'a column grant breaks a sealed table'
);
select t.passes(
  t.tables_grant_only(array['ainigma_ingress:SELECT'], 'x', 't.probe_rows'),
  'table grants are stated exactly'
);
select t.fails(
  t.readable_columns('ainigma_ingress', 't.probe_rows', array['id', 'secret'], 'x'),
  'readable columns are stated exactly'
);

select * from extensions.finish();
rollback;
