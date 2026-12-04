begin;
\ir fixtures/toolkit.sql
select extensions.no_plan();
select t.remember('pepper',
  private.register_task_verifier_pepper(
  vault.create_secret('publication-refactor-pepper', null, 'Publication test', null))::text);
select t.remember('r1',
  private.register_track_release(
  (t.offering_row('a')).definition_key, repeat('6',40), repeat('6',64), 'artifact://publication-one')::text);
select t.remember('r2',
  private.register_track_release(
  (t.offering_row('a')).definition_key, repeat('7',40), repeat('7',64), 'artifact://publication-two')::text);
select t.remember('r3',
  private.register_track_release(
  (t.offering_row('a')).definition_key, repeat('8',40), repeat('8',64), 'artifact://publication-three')::text);
select t.remember('rolling',
  private.register_track_release(
  (t.offering_row('a')).definition_key, repeat('5',40), repeat('5',64), 'artifact://publication-rolling')::text);

create function pg_temp.publication_manifest(p_version text, p_points integer, p_extra boolean default false)
returns jsonb language sql as $$
  select jsonb_build_array(jsonb_build_object(
    'task_key', 'publication-task', 'task_version', p_version, 'backend', 'static',
    'points', jsonb_build_object(
      'numerator', case when p_extra then 1 else p_points end,
      'denominator', 1
    ),
    'category_key', 'publication-week', 'submission_deadline', '2099-01-01T00:00:00Z',
    'stages', jsonb_build_array(jsonb_build_object(
      'stage_key', 'answer', 'stage_type', 'generated_answer', 'weight', p_points,
      'is_required', true, 'normalizer', 'trim-v1', 'verifier_kind', 'shared',
      'max_answer_bytes', 128, 'shared_answer', 'first-answer', 'pepper_id', t.ref('pepper')),
      jsonb_build_object('stage_key', 'bookmark', 'stage_type', 'bookmark', 'weight', 0, 'is_required', false))
    || case when p_extra then jsonb_build_array(jsonb_build_object(
      'stage_key', 'extra', 'stage_type', 'generated_answer', 'weight', 3,
      'is_required', true, 'normalizer', 'trim-v1', 'verifier_kind', 'shared',
      'max_answer_bytes', 128, 'shared_answer', 'extra-answer', 'pepper_id', t.ref('pepper')))
      else '[]'::jsonb end));
$$;

select extensions.ok(
  not private.valid_task_stage_contract('generated_answer', 5, 'trim-v1', 'shared', null),
  'answer contracts reject a missing size bound rather than returning SQL NULL');
select extensions.ok(
  not private.valid_task_stage_contract('bookmark', 1, null, null, null),
  'bookmark contracts cannot award points');
select extensions.ok(
  not private.valid_task_labels('{"host":null}')
  and not private.valid_task_labels('{"host":42}'),
  'labels must contain actual strings');
select extensions.throws_ok(
  $$select 65537::private.task_answer_byte_limit$$, '23514', null,
  'answer-size domain rejects oversized bounds');
select extensions.is(
  (select (points).numerator::text || '/' || (points).denominator::text
  from private.weighted_points(1, 1, 1, 3, 1, 1) as points),
  '1/3', 'one of three equally weighted parts is represented exactly');
select extensions.is(
  (
    select (total).numerator::text || '/' || (total).denominator::text
    from (
      select private.rational_sum(value.numerator, value.denominator) as total
      from (values (1::numeric, 3::numeric), (1::numeric, 3::numeric))
        as value(numerator, denominator)
    ) as sum_result
  ),
  '2/3', 'exact weighted fractions sum without decimal rounding');
select extensions.throws_ok(
  $$select private.parse_task_stage_input(
  '{"stage_key":"read","stage_type":"bookmark","weight":0.5,"is_required":true}')$$,
  'PT400', 'invalid_task_stage_input', 'fractional JSON weights cannot be silently rounded');
select extensions.throws_ok(
  $$select private.parse_task_stage_input(
  '{"stage_key":"read","stage_type":"bookmark","weight":0,"is_required":"true"}')$$,
  'PT400', 'invalid_task_stage_input', 'boolean strings cannot masquerade as typed flags');
select extensions.throws_ok(
  $$select private.parse_task_stage_input(
  '{"stage_key":"read","stage_type":"bookmark","weight":0,"is_required":true,"weights":7}')$$,
  'PT400', 'invalid_task_stage_input', 'unknown keys are rejected instead of ignoring typos');
select extensions.throws_ok(
  $$select private.parse_task_stage_input(
  '{"stage_key":"read","stage_type":"bookmark","weight":0,"is_required":null}')$$,
  'PT400', 'invalid_task_stage_input', 'required fields cannot be null');
select extensions.throws_ok(
  $$select private.parse_task_stage_input(
  '{"stage_key":"answer","stage_type":"generated_answer","weight":5,"is_required":true,"normalizer":"trim-v1","verifier_kind":"shared","max_answer_bytes":128}')$$,
  'PT400', 'invalid_task_stage_input', 'shared publication requires its verifier input');
select extensions.throws_ok(
  $$select private.parse_task_stage_input(
  '{"stage_key":"answer","stage_type":"generated_answer","weight":5,"is_required":true,"scoring_mode":"peer","max_answer_bytes":128}')$$,
  'PT400', 'invalid_task_stage_input',
  'publication maps invalid enum values to its stable boundary error');
select extensions.throws_ok(
  $$select private.parse_task_stage_input(
  '{"stage_key":"answer","stage_type":"generated_answer","weight":5,"is_required":true,"normalizer":"trim-v1","verifier_kind":"shared","max_answer_bytes":128,"shared_answer":"fixed","pepper_id":"00000000-0000-0000-0000-000000000001","allow_generated_answer_reuse":true}')$$,
  'PT400', 'invalid_task_stage_input', 'only generated participant answers may permit reuse');
select extensions.throws_ok(
  $$select private.parse_task_stage_input(
  '{"stage_key":"read","stage_type":"bookmark","weight":0,"is_required":true,"allow_generated_answer_reuse":true}')$$,
  'PT400', 'invalid_task_stage_input', 'bookmarks cannot set an answer reuse policy');
select extensions.col_type_is(
  'private', 'task_generation_outputs', 'output_kind',
  'private.task_generation_output_kind',
  'generation output kind is represented by its finite database enum'
);
\if :teaching_module
select extensions.ok(
  exists (
    select 1
    from pg_catalog.pg_proc as function_row
    cross join lateral unnest(function_row.proallargtypes) with ordinality as argument(type_oid, position)
    where function_row.oid = 'public.list_available_offerings()'::regprocedure
      and function_row.proargnames[argument.position] = 'enrollment_mode'
      and argument.type_oid = 'public.offering_enrollment_mode'::regtype
  ),
  'the offering catalogue exposes its enum-backed enrollment mode');
\endif
select extensions.ok(
  pg_catalog.pg_get_function_result(
    'public.request_task_generation(uuid,text,text)'::regprocedure
  ) like '%backend private.task_backend%'
  and pg_catalog.pg_get_function_result(
    'public.get_my_task_progress(text,text)'::regprocedure
  ) like '%completion_source private.task_completion_source%'
  and pg_catalog.pg_get_function_result(
    'public.get_my_task_instance(uuid)'::regprocedure
  ) like '%state private.task_instance_state%'
  and pg_catalog.pg_get_function_result(
    'public.get_my_task_outputs(uuid)'::regprocedure
  ) like '%output_kind private.task_generation_output_kind%'
  and pg_catalog.pg_get_function_result(
    'public.get_my_task_workspace_status(uuid)'::regprocedure
  ) like '%workspace_state task_workspace_state%',
  'finite public RPC states retain enum-backed contracts');

insert into public.offerings (
  offering_key,
  track_key,
  code,
  status,
  membership_verification
)
values (
  'test-course-a-rolling-publication',
  (t.offering_row('a')).definition_key,
  'ROLLING-PUB',
  'published',
  'approval_only'
);
select t.is('ainigma_publisher',
  $$select private.publish_task_release(
    'test-course-a-test-course-a-rolling-publication',
    t.id('rolling'),
    jsonb_set(
      pg_temp.publication_manifest('1.0.0', 5), '{0,task_key}',
      '"rolling-publication-task"'::jsonb
    ),
    null
  )$$,
  1, 'a rolling offering publishes tasks into its first real release');
select extensions.is(
  (
    select track_release_id
    from public.offerings
    where offering_key = 'test-course-a-rolling-publication'
  ),
  t.id('rolling'), 'first task publication advances the offering from a null release pointer');
select t.is('ainigma_publisher',
  $$select private.publish_task_release(t.offering('a'), t.id('r1'),
  pg_temp.publication_manifest('1.0.0', 5), t.release_id('a'))$$,
  1, 'one publisher call registers, seals, advances and exposes a task');
select t.is('ainigma_publisher',
  $$select private.publish_task_release(t.offering('a'), t.id('r1'),
  pg_temp.publication_manifest('1.0.0', 5), t.release_id('a'))$$,
  0, 'complete publication replay is idempotent');
select t.remember('task',
  (select id::text from private.tasks where task_key='publication-task'));
select t.row_count('private.task_version_stages',
  jsonb_build_object('task_key', 'publication-task'), 2, 'retries do not duplicate stages');
select t.remember('generation',
  t.value('memberCourseA', $$select generation_id::text from public.request_task_generation(
    t.id('task'), '1.0.0', 'publication-generation-one')$$));
select t.is('memberCourseA',
  $$select points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_task_answer(
  t.id('task'), 'first-answer', 'publication-answer-one', 'answer')$$,
  '5/1', 'published shared verifier grades independently');
select t.is('ainigma_publisher',
  $$select private.publish_task_release(t.offering('a'), t.id('r2'),
  pg_temp.publication_manifest('1.1.0', 8, true), t.id('r1'))$$,
  0, 'point edits and added parts preserve the offering task identity');
select t.denied('ainigma_publisher',
  $$select private.publish_task_release(t.offering('a'), t.id('r1'),
  pg_temp.publication_manifest('1.0.0', 5), t.release_id('a'))$$,
  'PT409', 'track_release_changed', 'delayed publication retry cannot roll back a newer offering');
select extensions.is(
  (select track_release_id from private.task_generations
  where generation_id=t.id('generation')),
  t.id('r1'), 'publication leaves existing generation provenance pinned');
select extensions.is(
  (select sum(points_awarded_numerator)::integer from private.task_score_events
  where task_id=t.id('task')),
  5, 'historical award retains five points');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_offering_progress(t.offering('a'))$$,
  '8/11:1/1', 'current offering totals reprice completion with exact weight-based fractions');
select t.returns('memberCourseA',
  $$select earned_points_total_numerator || '/' || earned_points_total_denominator as value_1,
    not generation_locked as value_2
  from public.get_my_task_progress(t.offering('a'),'publication-task') limit 1$$,
  jsonb_build_object('value_1', '8/11', 'value_2', true),
  'task and offering scoring projections agree exactly; new required part unlocks generation without discarding completion');
select t.is('ainigma_publisher',
  $$select private.publish_task_release(
    t.offering('a'), t.id('r1'), pg_temp.publication_manifest('1.0.0', 5), t.id('r2')
  )$$,
  0, 'an explicitly fenced rollback reuses the immutable older release');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_offering_progress(t.offering('a'))$$,
  '5/1:5/1', 'rollback restores the exact older scoring contract');
select t.is('ainigma_publisher',
  $$select private.publish_task_release(
    t.offering('a'), t.id('r2'), pg_temp.publication_manifest('1.1.0', 8, true), t.id('r1')
  )$$,
  0, 'the offering can advance again after an explicit rollback');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_offering_progress(t.offering('a'))$$,
  '8/11:1/1', 're-advancement deterministically restores exact weighted scoring');
select t.act('memberCourseA',
  $$select public.request_task_generation(t.id('task'), '1.1.0', 'publication-generation-two')$$);
select t.is('memberCourseA',
  $$select points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_task_answer(
  t.id('task'), 'extra-answer', 'publication-answer-two', 'extra')$$,
  '3/11', 'added stage receives its exact weighted fraction');
select t.is('memberCourseA',
  $$select earned_points_total_numerator || '/' || earned_points_total_denominator
  from public.get_my_task_progress(t.offering('a'),'publication-task') limit 1$$,
  '1/1', 'weighted fractions sum exactly to the task total');
select t.is('memberCourseA',
  $$select progress_status from public.get_my_offering_progress(t.offering('a'))$$, 'completed',
  'shared progress status follows the complete required set');

-- A late conflict must roll back new versions, release mappings and live pointers.

select t.denied('ainigma_publisher',
  $$select private.publish_task_release(t.offering('a'), t.id('r3'),
  jsonb_set(pg_temp.publication_manifest('1.2.0', 9, true), '{0,category_key}', '"different-week"'), t.id('r2'))$$,
  'PT409', 'task_publication_conflict', 'late offering conflict aborts the whole publication');
select t.denied('ainigma_publisher',
  $$select private.publish_task_release(t.offering('a'), t.id('r3'),
  pg_temp.publication_manifest('1.2.0', 9) || pg_temp.publication_manifest('1.2.0', 9), t.id('r2'))$$,
  'PT400', 'invalid_task_publication',
  'duplicate task keys cannot create ambiguous contracts');
select t.denied('ainigma_publisher',
  $$select private.publish_task_release(t.offering('a'), t.id('r2'),
  jsonb_set(pg_temp.publication_manifest('1.1.0', 8), '{0,points,numerator}', '1'),
  t.id('r1'))$$,
  'PT409', 'task_stage_set_mismatch',
  'a subset cannot masquerade as an identical version replay');
select t.row_count('private.task_versions',
  jsonb_build_object('task_key', 'publication-task', 'task_version', '1.2.0'), 0,
  'failed publication leaves no partial version');
select t.row_count('private.track_release_tasks',
  jsonb_build_object('track_release_id', t.id('r3')), 0,
  'failed publication leaves no partial release mapping');
select extensions.is(
  (select track_release_id from public.offerings where offering_key=(t.offering_row('a')).offering_key),
  t.id('r2'), 'failed publication preserves the live release');
select extensions.ok(
  to_regclass('private.task_definitions_track_idx') is null
  and to_regclass('private.task_versions_definition_idx') is null
  and to_regclass('private.task_version_stages_version_idx') is null,
  'duplicate lookup indexes have been removed');
select t.denied('ainigma_publisher',
  $$select private.register_task_version_stage(
  private.register_task_version(private.register_task_definition((t.offering_row('a')).definition_key,'invalid-contract'), '1.0.0', 'static', 5),
  'answer', 'generated_answer', 5, true, 'trim-v1', 'shared', null)$$,
  '23514', null, 'stored contract enforces answer bounds even through the lower-level API');
select t.denied('ainigma_publisher',
  $$select private.publish_task_release(t.offering('a'), t.id('r3'),
  jsonb_set(pg_temp.publication_manifest('1.2.0', 9), '{0,stages}',
    '[{"stage_key":"generated","stage_type":"generated_answer","weight":1,"is_required":true,"normalizer":"trim-v1","verifier_kind":"generated","max_answer_bytes":128}]'),
  t.id('r2'))$$,
  'PT400', 'static_task_requires_shared_verifier',
  'static publication cannot require an unavailable builder flag');
select t.denied('ainigma_publisher',
  $$select private.publish_task_release(t.offering('a'), t.id('r3'),
  jsonb_set(pg_temp.publication_manifest('1.2.0', 9), '{0,stages}',
    '[{"stage_key":"read","stage_type":"bookmark","weight":0,"is_required":true},{"stage_key":"read","stage_type":"bookmark","weight":0,"is_required":true}]'),
  t.id('r2'))$$,
  'PT400', 'duplicate_task_stage',
  'duplicate stage keys cannot create ambiguous contracts');
select t.remember('reusable_release',
  t.value('ainigma_publisher', $$select private.register_track_release(
    (t.offering_row('a')).definition_key, repeat('9',40), repeat('9',64), 'artifact://publication-reusable')::text$$));
select t.is('ainigma_publisher',
  $$select private.publish_task_release(
    t.offering('a'), t.id('reusable_release'),
    jsonb_build_array(jsonb_build_object(
      'task_key', 'publication-reusable-indicator',
      'task_version', '1.0.0',
      'backend', 'artifact',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'category_key', 'publication-week',
      'stages', jsonb_build_array(jsonb_build_object(
        'stage_key', 'indicator', 'stage_type', 'generated_answer', 'weight', 1,
        'is_required', true, 'normalizer', 'exact-v1', 'verifier_kind', 'generated',
        'max_answer_bytes', 128, 'allow_generated_answer_reuse', true))
    )), t.id('r2')
  )$$,
  1, 'publication accepts an explicit reusable generated-answer stage');
select extensions.ok(
  (select allow_generated_answer_reuse
  from private.task_version_stages
  where task_key = 'publication-reusable-indicator'
    and stage_key = 'indicator'),
  'publication persists the indicator reuse policy on its immutable stage');
select t.denied('ainigma_publisher',
  $$select private.register_task_version_stage(
  private.register_task_version(
    private.register_task_definition((t.offering_row('a')).definition_key, 'publication-reusable-indicator'),
    '1.1.0', 'artifact', 1),
  'indicator', 'generated_answer', 1, true, 'exact-v1', 'generated', 128)$$,
  'PT409', 'task_stage_identity_conflict',
  'an existing indicator key cannot silently change its reuse policy');
select t.remember('structured_release',
  t.value('ainigma_publisher', $$select private.register_track_release(
    (t.offering_row('a')).definition_key, repeat('d',40), repeat('d',64), 'artifact://publication-structured')::text$$));
select t.is('ainigma_publisher',
  $$select private.publish_task_release(
    t.offering('a'), t.id('structured_release'),
    jsonb_build_array(jsonb_build_object(
      'task_key', 'publication-structured-task',
      'task_version', '1.0.0',
      'backend', 'artifact',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'category_key', 'publication-week',
      'stages', (
        select jsonb_agg(jsonb_build_object(
          'stage_key', part.key, 'stage_type', 'generated_answer', 'weight', 1, 'is_required',
          true, 'normalizer', 'exact-v1', 'verifier_kind', 'generated', 'max_answer_bytes', 128,
          'allow_generated_answer_reuse', true
        ) order by part.position)
        from unnest(array[
          'malicious_pdf', 'pdf_auto_execution_key', 'pdf_action_type', 'pdf_javascript_method',
          'pdf_target', 'malicious_doc', 'macro_entrypoint', 'interpreter', 'powershell_option',
          'written_filename', 'executed_program'
        ]) with ordinality as part(key, position)
      )
    )), t.id('reusable_release')
  )$$,
  1, 'publication accepts eleven reusable structured answers in one task');
select extensions.is(
  (select count(*)::integer from private.task_version_stages
  where task_key = 'publication-structured-task'
    and allow_generated_answer_reuse),
  11, 'all eleven generated indicator policies are stored');
select * from extensions.finish();
rollback;