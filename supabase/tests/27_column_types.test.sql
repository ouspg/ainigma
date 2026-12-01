begin;
\ir fixtures/toolkit.sql

select extensions.plan(26);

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
  ('private.assignment_capability_set', '{artifact:build}', '{artifact:build,artifact:build}'),
  ('private.assignment_label_map', '{"os": "linux"}', '{"os": ""}');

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

-- State rules: a row cannot claim a state without the evidence that reaches it.
select t.remember('request', (
  select request_row.id::text from private.offering_access_requests as request_row
  where request_row.offering_id = t.offering_id('a') and request_row.requester_profile_id = t.profile('pendingParticipant')
  order by request_row.requested_at limit 1));
select extensions.throws_ok(
  $$update private.offering_access_requests set decision_reason = 'not rejected' where id = t.id('request')$$,
  '23514', 'new row for relation "offering_access_requests" violates check constraint "offering_access_requests_decision_reason_check"',
  'only a rejected access request records a decision reason');
select extensions.throws_ok(
  $$insert into private.external_offering_access
      (offering_id, profile_id, access_request_id, external_group_id, external_group_handle,
       external_user_id, state)
    values (t.offering_id('a'), t.profile('pendingParticipant'), t.id('request'),
      (t.external_group('a')).external_group_id, (t.external_group('a')).external_group_handle,
      t.external_user_id('pendingParticipant'), 'active')$$,
  '23514', 'new row for relation "external_offering_access" violates check constraint "external_offering_access_state_evidence_check"',
  'external access cannot be active without an acceptance time');
select extensions.throws_ok(
  $$insert into private.external_platform_webhook_events
      (provider_kind, delivery_id, event_name, payload, work_receipt)
    values ('github', 'column-types-delivery', 'membership', '{}', 1)$$,
  '23514', 'new row for relation "external_platform_webhook_events" violates check constraint "external_platform_webhook_work_check"',
  'a queue receipt cannot exist without its message');

-- The evidence tables keep only the identity they point at. Their narrower
-- keys must still refuse a row that mixes two assignments.
select t.register_pepper();
select t.publish_assignments(array['scoring-one', 'static-one']);
select t.act('memberCourseA', $$select public.request_assignment_generation(
  t.assignment_id('scoring-one'), t.assignment_version('scoring-one'), 'integrity-generation')$$);
select t.act('memberCourseA', $$select public.submit_assignment_answer(
  t.assignment_id('scoring-one'), 'letmein', 'integrity-answer', 'required')$$);
select t.remember('other_version', (
  select assignment.assignment_version_id::text from private.assignments as assignment
  where assignment.id = t.assignment_id('static-one')));
select t.remember('other_subpart', (
  select subpart.id::text from private.assignment_version_subparts as subpart
  where subpart.assignment_version_id = t.id('other_version') and subpart.subpart_key = 'answer'));
select extensions.throws_ok(
  $$update private.assignment_subpart_progress set subpart_id = t.id('other_subpart')
    where profile_id = t.profile('memberCourseA') and assignment_id = t.assignment_id('scoring-one')$$,
  '23503', null, 'progress cannot point at a subpart of another version');
select extensions.throws_ok(
  $$update private.assignment_subpart_progress set assignment_version_id = t.id('other_version')
    where profile_id = t.profile('memberCourseA') and assignment_id = t.assignment_id('scoring-one')$$,
  '23503', null, 'progress cannot claim a version other than its generation''s');
select extensions.throws_ok(
  $$update private.assignment_generations set assignment_version_id = t.id('other_version')
    where profile_id = t.profile('memberCourseA') and assignment_id = t.assignment_id('scoring-one')$$,
  '23503', null, 'a generation cannot take a version of another assignment definition');

select * from extensions.finish();
rollback;
