begin;
\ir fixtures/toolkit.sql

select extensions.plan(2);
select t.is('pendingParticipant',
  $$select count(*)::bigint
  from public.list_my_offering_access_requests()
  where offering_key = (t.offering_row('a')).offering_key$$,
  1::bigint, 'a participant can see their own access request');
select t.is('memberCourseA',
  $$select count(*)::bigint
  from public.list_my_offering_access_requests()
  where offering_key = (t.offering_row('a')).offering_key$$,
  0::bigint, 'a different participant cannot see another participant’s access request');

select * from extensions.finish();
rollback;