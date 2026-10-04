begin;
\ir fixtures/seed_identities.inc
create extension if not exists pgtap with schema extensions;
select extensions.plan(11);

select extensions.ok(
  not has_function_privilege('anon', 'public.get_my_learning_workspace()', 'execute'),
  'anonymous callers cannot read learner workspace projections'
);

insert into auth.users (id, aud, role, email, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values ('34000000-0000-0000-0000-000000000024', 'authenticated', 'authenticated',
  'projection@auth-refactor.example.test', '{}', '{}', clock_timestamp(), clock_timestamp());
select set_config('ainigma_test.projection_profile',
  (select profile_id::text from private.auth_user_links where auth_user_id = '34000000-0000-0000-0000-000000000024'), true);
select set_config('ainigma_test.projection_course',
  (select id::text from public.courses where course_definition_key = 'test-course-a' and offering_key = 'test-course-a-local'), true);
select set_config('ainigma_test.projection_owner',
  (select profile_id::text from public.course_memberships where course_id = current_setting('ainigma_test.projection_course')::uuid and role = 'owner'), true);

select pg_temp.test_authenticate_as('34000000-0000-0000-0000-000000000024');
select extensions.is(jsonb_array_length(public.get_my_learning_workspace()->'activity'), 0,
  'an empty workspace has no activity');
select extensions.is((public.get_my_learning_workspace()->>'activity_has_more')::boolean, false,
  'an empty workspace has no older activity');

select pg_temp.test_reset_authentication();
grant ainigma_maintenance to postgres;
set role ainigma_maintenance;
select private.add_course_membership(current_setting('ainigma_test.projection_course')::uuid,
  current_setting('ainigma_test.projection_profile')::uuid, 'learner',
  current_setting('ainigma_test.projection_owner')::uuid, 'projection test membership');
do $events$
begin
  for event_number in 1..49 loop
    perform private.transition_course_membership(current_setting('ainigma_test.projection_course')::uuid,
      current_setting('ainigma_test.projection_profile')::uuid, 'learner', 'suspended',
      current_setting('ainigma_test.projection_owner')::uuid, 'projection test suspension');
    perform private.transition_course_membership(current_setting('ainigma_test.projection_course')::uuid,
      current_setting('ainigma_test.projection_profile')::uuid, 'learner', 'active',
      current_setting('ainigma_test.projection_owner')::uuid, 'projection test reactivation');
  end loop;
end
$events$;
select pg_temp.test_reset_authentication();
select pg_temp.test_authenticate_as('34000000-0000-0000-0000-000000000024');
select extensions.is(jsonb_array_length(public.get_my_learning_workspace()->'activity'), 50,
  'exactly fifty events produce a full initial page');
select extensions.is((public.get_my_learning_workspace()->>'activity_has_more')::boolean, false,
  'a full page alone does not imply older activity');
select extensions.is(public.get_my_learning_workspace()->'activity',
  (select jsonb_agg(to_jsonb(activity) order by event_id desc) from public.list_my_activity(null, 50) as activity),
  'workspace activity preserves the existing activity RPC fields and ordering');

select pg_temp.test_reset_authentication();
set role ainigma_maintenance;
select private.transition_course_membership(current_setting('ainigma_test.projection_course')::uuid,
  current_setting('ainigma_test.projection_profile')::uuid, 'learner', 'suspended',
  current_setting('ainigma_test.projection_owner')::uuid, 'projection test suspension');
select private.transition_course_membership(current_setting('ainigma_test.projection_course')::uuid,
  current_setting('ainigma_test.projection_profile')::uuid, 'learner', 'active',
  current_setting('ainigma_test.projection_owner')::uuid, 'projection test reactivation');
select pg_temp.test_reset_authentication();
select set_config('ainigma_test.projection_events',
  (select array_agg(event_id)::text from private.learner_activity_events where profile_id = current_setting('ainigma_test.projection_profile')::uuid), true);
select pg_temp.test_authenticate_as('34000000-0000-0000-0000-000000000024');
select extensions.is(jsonb_array_length(public.get_my_learning_workspace()->'activity'), 50,
  'fifty-one events still return only fifty initial rows');
select extensions.is((public.get_my_learning_workspace()->>'activity_has_more')::boolean, true,
  'the lookahead row identifies older activity');
select extensions.is((select count(*) from public.list_my_activity(
  (public.get_my_learning_workspace()->'activity'->49->>'event_id')::bigint, 51)), 1::bigint,
  'the existing cursor loads the older event without repeating the initial page');

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.ok(not exists (
  select 1 from public.list_my_activity(null, 100)
  where event_id = any(current_setting('ainigma_test.projection_events')::bigint[])
), 'another learner in the same course cannot see these activity events');
select pg_temp.test_reset_authentication();
set role authenticated;
select extensions.throws_ok($$select public.get_my_learning_workspace()$$,
  'PT401', 'authentication_required', 'workspace reads verify identity independently of web middleware');
reset role;

select * from extensions.finish();
rollback;
