begin;
\ir fixtures/toolkit.sql

select extensions.plan(2);
select t.is('pendingLearner',
  $$select count(*)::bigint
  from public.list_my_course_access_requests()
  where offering_key = (t.course('a')).offering_key$$,
  1::bigint, 'a learner can see their own access request');
select t.is('memberCourseA',
  $$select count(*)::bigint
  from public.list_my_course_access_requests()
  where offering_key = (t.course('a')).offering_key$$,
  0::bigint, 'a different learner cannot see another learner’s access request');

select * from extensions.finish();
rollback;