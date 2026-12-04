begin;
\ir fixtures/toolkit.sql
\ir fixtures/teaching.sql

select extensions.plan(3);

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

select * from extensions.finish();
rollback;
