begin;
\ir fixtures/toolkit.sql

select extensions.plan(23);

-- Shared domains reject what their columns must never hold. Each case names a
-- domain, a value it accepts, and one it rejects.
create table t.domain_cases (domain_name regtype, valid text, invalid text);
insert into t.domain_cases values
  ('private.sha256_hex', repeat('a', 64), repeat('A', 64)),
  ('private.host_label', 'builder-1', ' builder-1'),
  ('private.database_login_role', 'worker_login', 'worker login'),
  ('private.unix_uid', '0', '-1'),
  ('private.network_host', 'lab.example.test', 'lab example'),
  ('private.network_port', '65535', '65536'),
  ('private.queue_message_id', '1', '0'),
  ('private.task_capability_set', '{artifact:build}', '{artifact:build,artifact:build}'),
  ('private.task_label_map', '{"os": "linux"}', '{"os": ""}');

select extensions.lives_ok(
  pg_catalog.format('select %L::%s', case_row.valid, case_row.domain_name),
  case_row.domain_name::text || ' accepts a valid value')
from t.domain_cases as case_row order by case_row.domain_name::text;
select extensions.throws_ok(
  pg_catalog.format('select %L::%s', case_row.invalid, case_row.domain_name), '23514', null,
  case_row.domain_name::text || ' rejects an invalid value')
from t.domain_cases as case_row order by case_row.domain_name::text;
select extensions.throws_ok($$select decode(repeat('ab', 31), 'hex')::private.sha256_digest$$,
  '23514', null, 'a digest must be exactly 32 bytes');
select extensions.lives_ok($$select decode(repeat('ab', 32), 'hex')::private.sha256_digest$$,
  'a 32-byte digest is accepted');

-- The evidence tables keep only the identity they point at. Their narrower
-- keys must still refuse a row that mixes two tasks.
select t.register_pepper();
select t.publish_tasks(array['scoring-one', 'static-one']);
select t.act('memberCourseA', $$select public.request_task_generation(
  t.task_id('scoring-one'), t.task_version('scoring-one'), 'integrity-generation')$$);
select t.act('memberCourseA', $$select public.submit_task_answer(
  t.task_id('scoring-one'), 'letmein', 'integrity-answer', 'required')$$);
select t.remember('other_version', (
  select task.task_version_id::text from private.tasks as task
  where task.id = t.task_id('static-one')));
select t.remember('other_stage', (
  select stage.id::text from private.task_version_stages as stage
  where stage.task_version_id = t.id('other_version') and stage.stage_key = 'answer'));
select extensions.throws_ok(
  $$update private.task_stage_progress set stage_id = t.id('other_stage')
    where profile_id = t.profile('memberCourseA') and task_id = t.task_id('scoring-one')$$,
  '23503', null, 'progress cannot point at a stage of another version');
select extensions.throws_ok(
  $$update private.task_stage_progress set task_version_id = t.id('other_version')
    where profile_id = t.profile('memberCourseA') and task_id = t.task_id('scoring-one')$$,
  '23503', null, 'progress cannot claim a version other than its generation''s');
select extensions.throws_ok(
  $$update private.task_generations set task_version_id = t.id('other_version')
    where profile_id = t.profile('memberCourseA') and task_id = t.task_id('scoring-one')$$,
  '23503', null, 'a generation cannot take a version of another task definition');

select * from extensions.finish();
rollback;
