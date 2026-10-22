begin;
\ir fixtures/seed_identities.sql

create extension if not exists pgtap with schema extensions;

select extensions.plan(2);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('pendingLearner'));
select extensions.is(
  (
    select count(*)::bigint
    from public.list_my_course_access_requests()
    where offering_key = 'test-course-a-local'
  ),
  1::bigint,
  'a learner can see their own access request'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (
    select count(*)::bigint
    from public.list_my_course_access_requests()
    where offering_key = 'test-course-a-local'
  ),
  0::bigint,
  'a different learner cannot see another learner’s access request'
);

select * from extensions.finish();
rollback;
