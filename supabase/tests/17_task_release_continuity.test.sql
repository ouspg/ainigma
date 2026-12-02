begin;
\ir fixtures/toolkit.sql
select extensions.no_plan();

select t.remember('pepper',
  private.register_task_verifier_pepper(
  vault.create_secret('release-continuity-pepper', null, 'Regression test', null)
)::text);
select t.remember('definition',
  t.value('ainigma_publisher', $$select private.register_task_definition((t.offering_row('a')).definition_key, 'release-continuity')::text$$));
select t.remember('v1',
  t.value('ainigma_publisher', $$select private.register_task_version(t.id('definition'), '1.0.0', 'static', 5)::text$$));
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v1'), 'answer', 'generated_answer', 5, true,
  'trim-v1', 'shared', 128)$$);
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v1'), 'bookmark', 'bookmark', 0, false)$$);
select t.act('ainigma_publisher',
  $$select private.register_shared_task_verifier(
  t.id('v1'), 'answer', 'answer-v1', t.id('pepper'))$$);
select t.act('ainigma_publisher',
  $$select private.publish_track_release_tasks(t.release_id('a'),
  '[{"task_key":"release-continuity","task_version":"1.0.0"}]')$$);
select t.act('ainigma_publisher',
  $$select private.publish_offering_tasks(t.offering('a'),
  '[{"task_key":"release-continuity","category_key":"release-week","submission_deadline":"2099-01-01T00:00:00Z"}]')$$);
select t.denied('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v1'), 'late', 'bookmark', 0, false)$$,
  'PT409', 'task_version_published', 'published stage contracts cannot be extended');
select t.lives('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v1'), 'answer', 'generated_answer', 5, true,
  'trim-v1', 'shared', 128)$$,
  'identical published registration is idempotent');
select t.remember('task', t.task_id('release-continuity')::text);
select t.remember('g1',
  t.value('memberCourseA', $$select generation_id::text from public.request_task_generation(
    t.id('task'), '1.0.0', 'release-generation-one')$$));
select t.act('memberCourseA', $$select t.reset_submission_window()$$);
select t.is('memberCourseA',
  $$select points_awarded_numerator || '/' || points_awarded_denominator from public.submit_task_answer(
  t.id('task'), 'answer-v1', 'release-answer-one', 'answer')$$,
  '5/1', 'original answer awards five points');
select t.act('memberCourseA',
  $$select public.set_my_task_bookmark(t.offering('a'), 'release-continuity', '1.0.0', 'bookmark', true)$$);
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator
  from public.get_my_offering_progress(t.offering('a'))$$,
  '5/1', 'original offering total is five');
select t.act('owner',
  $$select public.extend_category_deadline(t.offering('a'), 'release-week',
  '2100-01-01T00:00:00Z', 'publication continuity test', 'release-deadline-extension')$$);
select t.remember('v2',
  t.value('ainigma_publisher', $$select private.register_task_version(
    t.id('definition'), '1.1.0', 'static', 8)::text$$));
select t.denied('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v2'), 'answer', 'bookmark', 0, false)$$,
  'PT409', 'task_stage_identity_conflict', 'a stable scoring key cannot become a bookmark');
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v2'), 'answer', 'generated_answer', 8, true, 'trim-v1', 'shared', 256)$$);
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v2'), 'bookmark', 'bookmark', 0, false)$$);
select t.act('ainigma_publisher',
  $$select private.register_shared_task_verifier(
  t.id('v2'), 'answer', 'answer-v2', t.id('pepper'))$$);
select t.remember('r2',
  t.value('ainigma_maintenance', $$select private.register_track_release(
    (t.offering_row('a')).definition_key, repeat('2',40), repeat('2',64), 'artifact://release-two')::text$$));
select t.act('ainigma_publisher',
  $$select private.publish_track_release_tasks(t.id('r2'),
  '[{"task_key":"release-continuity","task_version":"1.1.0"}]')$$);
select t.lives('ainigma_maintenance',
  $$select private.advance_open_offerings_to_release(
  t.id('r2'))$$,
  'ordinary advancement preserves historical foreign keys');
select t.is('ainigma_publisher',
  $$select private.publish_offering_tasks(t.offering('a'),
  '[{"task_key":"release-continuity","category_key":"release-week"}]')$$,
  0, 'republishing the advanced offering keeps the task identity');
select extensions.is(
  (select submission_deadline from private.categories where category_key = 'release-week'),
  '2100-01-01T00:00:00Z'::timestamptz, 'release publication preserves staff-managed deadlines');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_offering_progress(t.offering('a'))$$,
  '8/1:8/1', 'current totals reprice completed work without losing it');
select t.is('memberCourseA',
  $$select bookmarked from public.get_my_task_progress(
  t.offering('a'), 'release-continuity') where stage_key = 'bookmark'$$,
  true, 'bookmarks survive version advancement');
select t.is('memberCourseA',
  $$select generation_locked from public.get_my_task_progress(
  t.offering('a'), 'release-continuity') where stage_key = 'answer'$$,
  true, 'points-only changes do not unlock a completed task');
select t.act('memberCourseA', $$select t.reset_submission_window()$$);
select t.is('memberCourseA',
  $$select points_awarded_numerator || '/' || points_awarded_denominator from public.submit_task_answer(
  t.id('task'), 'answer-v1', 'release-answer-one', 'answer')$$,
  '5/1', 'historical idempotent retries retain the original award');
select t.act('memberCourseA', $$select t.reset_submission_window()$$);
select t.is('memberCourseA',
  $$select verdict || '/' || points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_task_answer(
  t.id('task'), 'answer-v1', 'release-old-current', 'answer')$$,
  'correct/0/1', 'old current generation remains usable without a second award');
select t.row_count('private.task_score_events',
  jsonb_build_object('task_id', t.id('task')), 1,
  'point changes leave one immutable original award');
select t.remember('v3',
  t.value('ainigma_publisher', $$select private.register_task_version(
    t.id('definition'), '1.2.0', 'static', 11)::text$$));
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v3'), 'answer', 'generated_answer', 8, true, 'trim-v1', 'shared', 256)$$);
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v3'), 'extra', 'generated_answer', 3, true, 'trim-v1', 'shared', 128)$$);
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v3'), 'bookmark', 'bookmark', 0, false)$$);
select t.act('ainigma_publisher',
  $$select private.register_shared_task_verifier(
  t.id('v3'), 'answer', 'answer-v3', t.id('pepper'))$$);
select t.act('ainigma_publisher',
  $$select private.register_shared_task_verifier(
  t.id('v3'), 'extra', 'extra-answer', t.id('pepper'))$$);
select t.remember('r3',
  t.value('ainigma_maintenance', $$select private.register_track_release(
    (t.offering_row('a')).definition_key, repeat('3',40), repeat('3',64), 'artifact://release-three')::text$$));
select t.act('ainigma_publisher',
  $$select private.publish_track_release_tasks(t.id('r3'),
  '[{"task_key":"release-continuity","task_version":"1.2.0"}]')$$);
select t.act('ainigma_maintenance',
  $$select private.advance_open_offerings_to_release(t.id('r3'))$$);
select t.is('memberCourseA',
  $$select not (select generation_locked from public.get_my_task_progress(
  t.offering('a'), 'release-continuity') where stage_key = 'answer')$$,
  true, 'new unfinished required answer parts unlock generation');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_offering_progress(t.offering('a'))$$,
  '8/1:11/1', 'new parts increase available points only');
select t.lives('memberCourseA',
  $$select public.request_task_generation(
  t.id('task'), '1.2.0', 'release-generation-three')$$,
  'participant can request the extended version without manual database edits');
select t.act('memberCourseA', $$select t.reset_submission_window()$$);
select t.is('memberCourseA',
  $$select verdict from public.submit_task_answer(
  t.id('task'), 'answer-v1', 'release-superseded', 'answer')$$,
  'incorrect', 'only the latest successful generation verifier is accepted');
select t.act('memberCourseA', $$select t.reset_submission_window()$$);
select t.is('memberCourseA',
  $$select points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_task_answer(
  t.id('task'), 'answer-v3', 'release-repeat', 'answer')$$,
  '0/1', 'stable completed stage cannot earn a second award in a new version');
select t.act('memberCourseA', $$select t.reset_submission_window()$$);
select t.is('memberCourseA',
  $$select points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_task_answer(
  t.id('task'), 'extra-answer', 'release-extra', 'extra')$$,
  '3/1', 'new stage can earn its own points');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator
  from public.get_my_offering_progress(t.offering('a'))$$,
  '11/1', 'all current published points can be earned');
select extensions.is(
  (select sum(points_awarded_numerator)::integer from private.task_score_events
  where task_id = t.id('task')),
  8, 'audit awards retain the original five plus the new three');
select t.is('owner',
  $$select sum(earned_points_numerator::numeric)::integer from public.list_offering_task_scores(
  t.offering('a'), 'release-continuity')$$,
  11, 'staff and participant current grades agree');
select t.remember('r4',
  t.value('ainigma_maintenance', $$select private.register_track_release(
    (t.offering_row('a')).definition_key, repeat('4',40), repeat('4',64), 'artifact://release-four')::text$$));
select t.act('ainigma_maintenance',
  $$select private.advance_open_offerings_to_release(t.id('r4'))$$);
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_offering_progress(t.offering('a'))$$,
  '11/1:11/1',
  'omitting a task from a later release does not erase offering availability or totals');
select t.remember('new_definition',
  t.value('ainigma_publisher', $$select private.register_task_definition((t.offering_row('a')).definition_key, 'release-added')::text$$));
select t.remember('new_version',
  t.value('ainigma_publisher', $$select private.register_task_version(
    t.id('new_definition'), '1.0.0', 'static', 2)::text$$));
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('new_version'), 'answer', 'generated_answer', 2, true, 'trim-v1', 'shared', 128)$$);
select t.denied('ainigma_publisher',
  $$select private.publish_track_release_tasks(
  t.id('r3'),
  '[{"task_key":"release-added","task_version":"1.0.0"}]')$$,
  'PT409', 'release_task_set_published', 'an existing release mapping set cannot be extended');
select t.remember('v5',
  t.value('ainigma_publisher', $$select private.register_task_version(
    t.id('definition'), '1.3.0', 'static', 7)::text$$));
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v5'), 'answer', 'generated_answer', 4, true, 'trim-v1', 'shared', 256)$$);
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v5'), 'extra', 'generated_answer', 3, true, 'trim-v1', 'shared', 128)$$);
select t.act('ainigma_publisher',
  $$select private.register_task_version_stage(
  t.id('v5'), 'bookmark', 'bookmark', 0, false)$$);
select t.remember('r5',
  t.value('ainigma_maintenance', $$select private.register_track_release(
    (t.offering_row('a')).definition_key, repeat('5',40), repeat('5',64), 'artifact://release-five')::text$$));
select t.act('ainigma_publisher',
  $$select private.publish_track_release_tasks(t.id('r5'),
    '[{"task_key":"release-continuity","task_version":"1.3.0"},
      {"task_key":"release-added","task_version":"1.0.0"}]')$$);
select t.act('ainigma_maintenance',
  $$select private.advance_open_offerings_to_release(t.id('r5'))$$);
select t.is('ainigma_publisher',
  $$select private.publish_offering_tasks(t.offering('a'),
  '[{"task_key":"release-added","category_key":"release-week"}]')$$,
  1, 'new tasks are added using publication RPCs only');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_offering_progress(t.offering('a'))$$,
  '7/1:9/1', 'point decreases reprice completed work and added tasks increase availability');
select t.lives('memberCourseA',
  $$select public.set_my_task_bookmark(
  t.offering('a'), 'release-continuity', '1.3.0', 'bookmark', false)$$,
  'an existing bookmark can be changed after version advancement');
select t.is('memberCourseA',
  $$select not (select bookmarked from public.get_my_task_progress(
  t.offering('a'), 'release-continuity') where stage_key = 'bookmark')$$,
  true, 'bookmark changes update the same stable completion key');
select * from extensions.finish();
rollback;