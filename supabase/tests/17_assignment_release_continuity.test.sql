begin;
\ir fixtures/seed_identities.sql
\ir fixtures/reset_rate_window.sql
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_publisher, ainigma_maintenance;
grant ainigma_maintenance to postgres;
select extensions.no_plan();

select set_config('release_test.pepper', private.register_assignment_verifier_pepper(
  vault.create_secret('release-continuity-pepper', null, 'Regression test', null)
)::text, true);

set local role ainigma_publisher;
select set_config('release_test.definition',
  private.register_assignment_definition('test-course-a', 'release-continuity')::text, true);
select set_config('release_test.v1', private.register_assignment_version(
  current_setting('release_test.definition')::uuid, '1.0.0', 'static', 5
)::text, true);
select private.register_assignment_version_subpart(
  current_setting('release_test.v1')::uuid, 'answer', 'learner_answer', 5, true,
  'trim-v1', 'shared', 128);
select private.register_assignment_version_subpart(
  current_setting('release_test.v1')::uuid, 'bookmark', 'bookmark', 0, false);
select private.register_shared_assignment_verifier(
  current_setting('release_test.v1')::uuid, 'answer', 'answer-v1', current_setting('release_test.pepper')::uuid);
select private.publish_course_release_assignments(pg_temp.test_course_release_id('test-course-a', 'test-course-a-local'),
  '[{"assignment_key":"release-continuity","assignment_version":"1.0.0"}]');
select private.publish_course_offering_assignments('test-course-a-test-course-a-local',
  '[{"assignment_key":"release-continuity","group_key":"release-week","submission_deadline":"2099-01-01T00:00:00Z"}]');
select extensions.throws_ok($$select private.register_assignment_version_subpart(
  current_setting('release_test.v1')::uuid, 'late', 'bookmark', 0, false)$$,
  'PT409', 'assignment_version_published', 'published subpart contracts cannot be extended');
select extensions.lives_ok($$select private.register_assignment_version_subpart(
  current_setting('release_test.v1')::uuid, 'answer', 'learner_answer', 5, true,
  'trim-v1', 'shared', 128)$$, 'identical published registration is idempotent');
select pg_temp.test_reset_authentication();
select set_config('release_test.assignment', pg_temp.test_assignment_id('test-course-a', 'test-course-a-local', 'release-continuity')::text, true);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config('release_test.g1', (select generation_id::text from public.request_assignment_generation(
  current_setting('release_test.assignment')::uuid, '1.0.0', 'release-generation-one')), true);
select pg_temp.reset_submission_window();
select extensions.is((select points_awarded_numerator || '/' || points_awarded_denominator from public.submit_assignment_answer(
  current_setting('release_test.assignment')::uuid, 'answer-v1', 'release-answer-one', 'answer')),
  '5/1', 'original answer awards five points');
select public.set_my_assignment_bookmark('test-course-a-test-course-a-local', 'release-continuity', '1.0.0', 'bookmark', true);
select extensions.is((select earned_points_numerator || '/' || earned_points_denominator
  from public.get_my_course_progress('test-course-a-test-course-a-local')),
  '5/1', 'original offering total is five');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('owner'));
select public.extend_assignment_group_deadline('test-course-a-test-course-a-local', 'release-week',
  '2100-01-01T00:00:00Z', 'publication continuity test', 'release-deadline-extension');
select pg_temp.test_reset_authentication();
set local role ainigma_publisher;
select set_config('release_test.v2', private.register_assignment_version(
  current_setting('release_test.definition')::uuid, '1.1.0', 'static', 8)::text, true);
select extensions.throws_ok($$select private.register_assignment_version_subpart(
  current_setting('release_test.v2')::uuid, 'answer', 'bookmark', 0, false)$$,
  'PT409', 'assignment_subpart_identity_conflict', 'a stable scoring key cannot become a bookmark');
select private.register_assignment_version_subpart(
  current_setting('release_test.v2')::uuid, 'answer', 'learner_answer', 8, true, 'trim-v1', 'shared', 256);
select private.register_assignment_version_subpart(
  current_setting('release_test.v2')::uuid, 'bookmark', 'bookmark', 0, false);
select private.register_shared_assignment_verifier(
  current_setting('release_test.v2')::uuid, 'answer', 'answer-v2', current_setting('release_test.pepper')::uuid);
set local role ainigma_maintenance;
select set_config('release_test.r2', private.register_course_definition_release(
  'test-course-a', repeat('2',40), repeat('2',64), 'artifact://release-two')::text, true);
set local role ainigma_publisher;
select private.publish_course_release_assignments(current_setting('release_test.r2')::uuid,
  '[{"assignment_key":"release-continuity","assignment_version":"1.1.0"}]');
set local role ainigma_maintenance;
select extensions.lives_ok($$select private.advance_open_course_offerings_to_release(
  current_setting('release_test.r2')::uuid)$$, 'ordinary advancement preserves historical foreign keys');
set local role ainigma_publisher;
select extensions.is(private.publish_course_offering_assignments('test-course-a-test-course-a-local',
  '[{"assignment_key":"release-continuity","group_key":"release-week"}]'),
  0, 'republishing the advanced offering keeps the assignment identity');
select pg_temp.test_reset_authentication();
select extensions.is((select submission_deadline from private.assignment_groups where group_key = 'release-week'),
  '2100-01-01T00:00:00Z'::timestamptz, 'release publication preserves staff-managed deadlines');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is((select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_course_progress('test-course-a-test-course-a-local')), '8/1:8/1',
  'current totals reprice completed work without losing it');
select extensions.ok((select bookmarked from public.get_my_assignment_progress(
  'test-course-a-test-course-a-local', 'release-continuity') where subpart_key = 'bookmark'),
  'bookmarks survive version advancement');
select extensions.ok((select generation_locked from public.get_my_assignment_progress(
  'test-course-a-test-course-a-local', 'release-continuity') where subpart_key = 'answer'),
  'points-only changes do not unlock a completed assignment');
select pg_temp.reset_submission_window();
select extensions.is((select points_awarded_numerator || '/' || points_awarded_denominator from public.submit_assignment_answer(
  current_setting('release_test.assignment')::uuid, 'answer-v1', 'release-answer-one', 'answer')),
  '5/1', 'historical idempotent retries retain the original award');
select pg_temp.reset_submission_window();
select extensions.is((select verdict || '/' || points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_assignment_answer(
  current_setting('release_test.assignment')::uuid, 'answer-v1', 'release-old-current', 'answer')),
  'correct/0/1', 'old current generation remains usable without a second award');
select pg_temp.test_reset_authentication();
select extensions.is((select count(*)::integer from private.assignment_grading_events
  where assignment_id = current_setting('release_test.assignment')::uuid), 1,
  'point changes leave one immutable original award');

set local role ainigma_publisher;
select set_config('release_test.v3', private.register_assignment_version(
  current_setting('release_test.definition')::uuid, '1.2.0', 'static', 11)::text, true);
select private.register_assignment_version_subpart(
  current_setting('release_test.v3')::uuid, 'answer', 'learner_answer', 8, true, 'trim-v1', 'shared', 256);
select private.register_assignment_version_subpart(
  current_setting('release_test.v3')::uuid, 'extra', 'learner_answer', 3, true, 'trim-v1', 'shared', 128);
select private.register_assignment_version_subpart(
  current_setting('release_test.v3')::uuid, 'bookmark', 'bookmark', 0, false);
select private.register_shared_assignment_verifier(
  current_setting('release_test.v3')::uuid, 'answer', 'answer-v3', current_setting('release_test.pepper')::uuid);
select private.register_shared_assignment_verifier(
  current_setting('release_test.v3')::uuid, 'extra', 'extra-answer', current_setting('release_test.pepper')::uuid);
set local role ainigma_maintenance;
select set_config('release_test.r3', private.register_course_definition_release(
  'test-course-a', repeat('3',40), repeat('3',64), 'artifact://release-three')::text, true);
set local role ainigma_publisher;
select private.publish_course_release_assignments(current_setting('release_test.r3')::uuid,
  '[{"assignment_key":"release-continuity","assignment_version":"1.2.0"}]');
set local role ainigma_maintenance;
select private.advance_open_course_offerings_to_release(current_setting('release_test.r3')::uuid);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.ok(not (select generation_locked from public.get_my_assignment_progress(
  'test-course-a-test-course-a-local', 'release-continuity') where subpart_key = 'answer'),
  'new unfinished required answer parts unlock generation');
select extensions.is((select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_course_progress('test-course-a-test-course-a-local')), '8/1:11/1',
  'new parts increase available points only');
select extensions.lives_ok($$select public.request_assignment_generation(
  current_setting('release_test.assignment')::uuid, '1.2.0', 'release-generation-three')$$,
  'learner can request the extended version without manual database edits');
select pg_temp.reset_submission_window();
select extensions.is((select verdict from public.submit_assignment_answer(
  current_setting('release_test.assignment')::uuid, 'answer-v1', 'release-superseded', 'answer')),
  'incorrect', 'only the latest successful generation verifier is accepted');
select pg_temp.reset_submission_window();
select extensions.is((select points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_assignment_answer(
  current_setting('release_test.assignment')::uuid, 'answer-v3', 'release-repeat', 'answer')),
  '0/1', 'stable completed subpart cannot earn a second award in a new version');
select pg_temp.reset_submission_window();
select extensions.is((select points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_assignment_answer(
  current_setting('release_test.assignment')::uuid, 'extra-answer', 'release-extra', 'extra')),
  '3/1', 'new subpart can earn its own points');
select extensions.is((select earned_points_numerator || '/' || earned_points_denominator
  from public.get_my_course_progress('test-course-a-test-course-a-local')),
  '11/1', 'all current published points can be earned');
select pg_temp.test_reset_authentication();
select extensions.is((select sum(points_awarded_numerator)::integer from private.assignment_grading_events
  where assignment_id = current_setting('release_test.assignment')::uuid), 8,
  'audit awards retain the original five plus the new three');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('owner'));
select extensions.is((select sum(earned_points_numerator::numeric)::integer from public.list_course_assignment_grades(
  'test-course-a-test-course-a-local', 'release-continuity')), 11, 'staff and learner current grades agree');
select pg_temp.test_reset_authentication();

set local role ainigma_publisher;
set local role ainigma_maintenance;
select set_config('release_test.r4', private.register_course_definition_release(
  'test-course-a', repeat('4',40), repeat('4',64), 'artifact://release-four')::text, true);
set local role ainigma_publisher;
set local role ainigma_maintenance;
select private.advance_open_course_offerings_to_release(current_setting('release_test.r4')::uuid);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is((select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_course_progress('test-course-a-test-course-a-local')), '11/1:11/1',
  'omitting an assignment from a later release does not erase offering availability or totals');
select pg_temp.test_reset_authentication();

set local role ainigma_publisher;
select set_config('release_test.new_definition',
  private.register_assignment_definition('test-course-a', 'release-added')::text, true);
select set_config('release_test.new_version', private.register_assignment_version(
  current_setting('release_test.new_definition')::uuid, '1.0.0', 'static', 2)::text, true);
select private.register_assignment_version_subpart(
  current_setting('release_test.new_version')::uuid, 'answer', 'learner_answer', 2, true, 'trim-v1', 'shared', 128);
select extensions.throws_ok($$select private.publish_course_release_assignments(
  current_setting('release_test.r3')::uuid,
  '[{"assignment_key":"release-added","assignment_version":"1.0.0"}]')$$,
  'PT409', 'release_assignment_set_published', 'an existing release mapping set cannot be extended');
select set_config('release_test.v5', private.register_assignment_version(
  current_setting('release_test.definition')::uuid, '1.3.0', 'static', 7)::text, true);
select private.register_assignment_version_subpart(
  current_setting('release_test.v5')::uuid, 'answer', 'learner_answer', 4, true, 'trim-v1', 'shared', 256);
select private.register_assignment_version_subpart(
  current_setting('release_test.v5')::uuid, 'extra', 'learner_answer', 3, true, 'trim-v1', 'shared', 128);
select private.register_assignment_version_subpart(
  current_setting('release_test.v5')::uuid, 'bookmark', 'bookmark', 0, false);
set local role ainigma_maintenance;
select set_config('release_test.r5', private.register_course_definition_release(
  'test-course-a', repeat('5',40), repeat('5',64), 'artifact://release-five')::text, true);
set local role ainigma_publisher;
select private.publish_course_release_assignments(current_setting('release_test.r5')::uuid,
  '[{"assignment_key":"release-continuity","assignment_version":"1.3.0"},
    {"assignment_key":"release-added","assignment_version":"1.0.0"}]');
set local role ainigma_maintenance;
select private.advance_open_course_offerings_to_release(current_setting('release_test.r5')::uuid);
set local role ainigma_publisher;
select extensions.is(private.publish_course_offering_assignments('test-course-a-test-course-a-local',
  '[{"assignment_key":"release-added","group_key":"release-week"}]'),
  1, 'new assignments are added using publication RPCs only');
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is((select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_course_progress('test-course-a-test-course-a-local')), '7/1:9/1',
  'point decreases reprice completed work and added assignments increase availability');
select extensions.lives_ok($$select public.set_my_assignment_bookmark(
  'test-course-a-test-course-a-local', 'release-continuity', '1.3.0', 'bookmark', false)$$,
  'an existing bookmark can be changed after version advancement');
select extensions.ok(not (select bookmarked from public.get_my_assignment_progress(
  'test-course-a-test-course-a-local', 'release-continuity') where subpart_key = 'bookmark'),
  'bookmark changes update the same stable completion key');
select * from extensions.finish();
rollback;
