begin;
\ir fixtures/toolkit.sql
select extensions.no_plan();
select t.remember('pepper',
  private.register_assignment_verifier_pepper(
  vault.create_secret('publication-refactor-pepper', null, 'Publication test', null))::text);
select t.remember('r1',
  private.register_course_definition_release(
  (t.course('a')).definition_key, repeat('6',40), repeat('6',64), 'artifact://publication-one')::text);
select t.remember('r2',
  private.register_course_definition_release(
  (t.course('a')).definition_key, repeat('7',40), repeat('7',64), 'artifact://publication-two')::text);
select t.remember('r3',
  private.register_course_definition_release(
  (t.course('a')).definition_key, repeat('8',40), repeat('8',64), 'artifact://publication-three')::text);
select t.remember('rolling',
  private.register_course_definition_release(
  (t.course('a')).definition_key, repeat('5',40), repeat('5',64), 'artifact://publication-rolling')::text);

create function pg_temp.publication_manifest(p_version text, p_points integer, p_extra boolean default false)
returns jsonb language sql as $$
  select jsonb_build_array(jsonb_build_object(
    'assignment_key', 'publication-task', 'assignment_version', p_version, 'backend', 'static',
    'points', jsonb_build_object(
      'numerator', case when p_extra then 1 else p_points end,
      'denominator', 1
    ),
    'group_key', 'publication-week', 'submission_deadline', '2099-01-01T00:00:00Z',
    'subparts', jsonb_build_array(jsonb_build_object(
      'subpart_key', 'answer', 'subpart_type', 'generated_answer', 'weight', p_points,
      'is_required', true, 'normalizer', 'trim-v1', 'verifier_kind', 'shared',
      'max_answer_bytes', 128, 'shared_answer', 'first-answer', 'pepper_id', t.ref('pepper')),
      jsonb_build_object('subpart_key', 'bookmark', 'subpart_type', 'bookmark', 'weight', 0, 'is_required', false))
    || case when p_extra then jsonb_build_array(jsonb_build_object(
      'subpart_key', 'extra', 'subpart_type', 'generated_answer', 'weight', 3,
      'is_required', true, 'normalizer', 'trim-v1', 'verifier_kind', 'shared',
      'max_answer_bytes', 128, 'shared_answer', 'extra-answer', 'pepper_id', t.ref('pepper')))
      else '[]'::jsonb end));
$$;

select extensions.ok(
  not private.valid_assignment_subpart_contract('generated_answer', 5, 'trim-v1', 'shared', null),
  'answer contracts reject a missing size bound rather than returning SQL NULL');
select extensions.ok(
  not private.valid_assignment_subpart_contract('bookmark', 1, null, null, null),
  'bookmark contracts cannot award points');
select extensions.ok(
  not private.valid_assignment_labels('{"host":null}')
  and not private.valid_assignment_labels('{"host":42}'),
  'labels must contain actual strings');
select extensions.throws_ok(
  $$select 65537::private.assignment_answer_byte_limit$$, '23514', null,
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
  $$select private.parse_assignment_subpart_input(
  '{"subpart_key":"read","subpart_type":"bookmark","weight":0.5,"is_required":true}')$$,
  'PT400', 'invalid_assignment_subpart_input', 'fractional JSON weights cannot be silently rounded');
select extensions.throws_ok(
  $$select private.parse_assignment_subpart_input(
  '{"subpart_key":"read","subpart_type":"bookmark","weight":0,"is_required":"true"}')$$,
  'PT400', 'invalid_assignment_subpart_input', 'boolean strings cannot masquerade as typed flags');
select extensions.throws_ok(
  $$select private.parse_assignment_subpart_input(
  '{"subpart_key":"read","subpart_type":"bookmark","weight":0,"is_required":true,"weights":7}')$$,
  'PT400', 'invalid_assignment_subpart_input', 'unknown keys are rejected instead of ignoring typos');
select extensions.throws_ok(
  $$select private.parse_assignment_subpart_input(
  '{"subpart_key":"read","subpart_type":"bookmark","weight":0,"is_required":null}')$$,
  'PT400', 'invalid_assignment_subpart_input', 'required fields cannot be null');
select extensions.throws_ok(
  $$select private.parse_assignment_subpart_input(
  '{"subpart_key":"answer","subpart_type":"generated_answer","weight":5,"is_required":true,"normalizer":"trim-v1","verifier_kind":"shared","max_answer_bytes":128}')$$,
  'PT400', 'invalid_assignment_subpart_input', 'shared publication requires its verifier input');
select extensions.throws_ok(
  $$select private.parse_assignment_subpart_input(
  '{"subpart_key":"answer","subpart_type":"generated_answer","weight":5,"is_required":true,"scoring_mode":"peer","max_answer_bytes":128}')$$,
  'PT400', 'invalid_assignment_subpart_input',
  'publication maps invalid enum values to its stable boundary error');
select extensions.throws_ok(
  $$select private.parse_assignment_subpart_input(
  '{"subpart_key":"answer","subpart_type":"generated_answer","weight":5,"is_required":true,"normalizer":"trim-v1","verifier_kind":"shared","max_answer_bytes":128,"shared_answer":"fixed","pepper_id":"00000000-0000-0000-0000-000000000001","allow_generated_answer_reuse":true}')$$,
  'PT400', 'invalid_assignment_subpart_input', 'only generated participant answers may permit reuse');
select extensions.throws_ok(
  $$select private.parse_assignment_subpart_input(
  '{"subpart_key":"read","subpart_type":"bookmark","weight":0,"is_required":true,"allow_generated_answer_reuse":true}')$$,
  'PT400', 'invalid_assignment_subpart_input', 'bookmarks cannot set an answer reuse policy');
select extensions.col_type_is(
  'private', 'assignment_generation_outputs', 'output_kind',
  'private.assignment_generation_output_kind',
  'generation output kind is represented by its finite database enum'
);
select extensions.ok(
  exists (
    select 1
    from pg_catalog.pg_proc as function_row
    cross join lateral unnest(function_row.proallargtypes) with ordinality as argument(type_oid, position)
    where function_row.oid = 'public.list_available_courses()'::regprocedure
      and function_row.proargnames[argument.position] = 'enrollment_mode'
      and argument.type_oid = 'public.course_enrollment_mode'::regtype
  )
  and pg_catalog.pg_get_function_result(
    'public.request_assignment_generation(uuid,text,text)'::regprocedure
  ) like '%backend private.assignment_backend%'
  and pg_catalog.pg_get_function_result(
    'public.get_my_assignment_progress(text,text)'::regprocedure
  ) like '%completion_source private.assignment_completion_source%'
  and pg_catalog.pg_get_function_result(
    'public.get_my_assignment_instance(uuid)'::regprocedure
  ) like '%state private.assignment_instance_state%'
  and pg_catalog.pg_get_function_result(
    'public.get_my_assignment_outputs(uuid)'::regprocedure
  ) like '%output_kind private.assignment_generation_output_kind%'
  and pg_catalog.pg_get_function_result(
    'public.get_my_assignment_workspace_status(uuid)'::regprocedure
  ) like '%workspace_state assignment_workspace_state%',
  'finite public RPC states retain enum-backed contracts');

insert into public.courses (
  offering_key,
  course_definition_key,
  code,
  status,
  membership_verification
)
values (
  'test-course-a-rolling-publication',
  (t.course('a')).definition_key,
  'ROLLING-PUB',
  'published',
  'approval_only'
);
select t.is('ainigma_publisher',
  $$select private.publish_assignment_release(
    'test-course-a-test-course-a-rolling-publication',
    t.id('rolling'),
    jsonb_set(
      pg_temp.publication_manifest('1.0.0', 5), '{0,assignment_key}',
      '"rolling-publication-task"'::jsonb
    ),
    null
  )$$,
  1, 'a rolling offering publishes assignments into its first real release');
select extensions.is(
  (
    select course_definition_release_id
    from public.courses
    where offering_key = 'test-course-a-rolling-publication'
  ),
  t.id('rolling'), 'first assignment publication advances the offering from a null release pointer');
select t.is('ainigma_publisher',
  $$select private.publish_assignment_release(t.offering('a'), t.id('r1'),
  pg_temp.publication_manifest('1.0.0', 5), t.release_id('a'))$$,
  1, 'one publisher call registers, seals, advances and exposes an assignment');
select t.is('ainigma_publisher',
  $$select private.publish_assignment_release(t.offering('a'), t.id('r1'),
  pg_temp.publication_manifest('1.0.0', 5), t.release_id('a'))$$,
  0, 'complete publication replay is idempotent');
select t.remember('assignment',
  (select id::text from private.assignments where assignment_key='publication-task'));
select t.row_count('private.assignment_version_subparts',
  jsonb_build_object('assignment_key', 'publication-task'), 2, 'retries do not duplicate subparts');
select t.remember('generation',
  t.value('memberCourseA', $$select generation_id::text from public.request_assignment_generation(
    t.id('assignment'), '1.0.0', 'publication-generation-one')$$));
select t.is('memberCourseA',
  $$select points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_assignment_answer(
  t.id('assignment'), 'first-answer', 'publication-answer-one', 'answer')$$,
  '5/1', 'published shared verifier grades independently');
select t.is('ainigma_publisher',
  $$select private.publish_assignment_release(t.offering('a'), t.id('r2'),
  pg_temp.publication_manifest('1.1.0', 8, true), t.id('r1'))$$,
  0, 'point edits and added parts preserve the offering assignment identity');
select t.denied('ainigma_publisher',
  $$select private.publish_assignment_release(t.offering('a'), t.id('r1'),
  pg_temp.publication_manifest('1.0.0', 5), t.release_id('a'))$$,
  'PT409', 'course_release_changed', 'delayed publication retry cannot roll back a newer offering');
select extensions.is(
  (select course_definition_release_id from private.assignment_generations
  where generation_id=t.id('generation')),
  t.id('r1'), 'publication leaves existing generation provenance pinned');
select extensions.is(
  (select sum(points_awarded_numerator)::integer from private.assignment_score_events
  where assignment_id=t.id('assignment')),
  5, 'historical award retains five points');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_course_progress(t.offering('a'))$$,
  '8/11:1/1', 'current course totals reprice completion with exact weight-based fractions');
select t.returns('memberCourseA',
  $$select earned_points_total_numerator || '/' || earned_points_total_denominator as value_1,
    not generation_locked as value_2
  from public.get_my_assignment_progress(t.offering('a'),'publication-task') limit 1$$,
  jsonb_build_object('value_1', '8/11', 'value_2', true),
  'assignment and course scoring projections agree exactly; new required part unlocks generation without discarding completion');
select t.is('ainigma_publisher',
  $$select private.publish_assignment_release(
    t.offering('a'), t.id('r1'), pg_temp.publication_manifest('1.0.0', 5), t.id('r2')
  )$$,
  0, 'an explicitly fenced rollback reuses the immutable older release');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_course_progress(t.offering('a'))$$,
  '5/1:5/1', 'rollback restores the exact older scoring contract');
select t.is('ainigma_publisher',
  $$select private.publish_assignment_release(
    t.offering('a'), t.id('r2'), pg_temp.publication_manifest('1.1.0', 8, true), t.id('r1')
  )$$,
  0, 'the offering can advance again after an explicit rollback');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator || ':'
    || available_points_numerator || '/' || available_points_denominator
  from public.get_my_course_progress(t.offering('a'))$$,
  '8/11:1/1', 're-advancement deterministically restores exact weighted scoring');
select t.act('memberCourseA',
  $$select public.request_assignment_generation(t.id('assignment'), '1.1.0', 'publication-generation-two')$$);
select t.is('memberCourseA',
  $$select points_awarded_numerator || '/' || points_awarded_denominator
  from public.submit_assignment_answer(
  t.id('assignment'), 'extra-answer', 'publication-answer-two', 'extra')$$,
  '3/11', 'added subpart receives its exact weighted fraction');
select t.is('memberCourseA',
  $$select earned_points_total_numerator || '/' || earned_points_total_denominator
  from public.get_my_assignment_progress(t.offering('a'),'publication-task') limit 1$$,
  '1/1', 'weighted fractions sum exactly to the assignment total');
select t.is('memberCourseA',
  $$select progress_status from public.get_my_course_progress(t.offering('a'))$$, 'completed',
  'shared progress status follows the complete required set');

-- A late conflict must roll back new versions, release mappings and live pointers.

select t.denied('ainigma_publisher',
  $$select private.publish_assignment_release(t.offering('a'), t.id('r3'),
  jsonb_set(pg_temp.publication_manifest('1.2.0', 9, true), '{0,group_key}', '"different-week"'), t.id('r2'))$$,
  'PT409', 'assignment_publication_conflict', 'late offering conflict aborts the whole publication');
select t.denied('ainigma_publisher',
  $$select private.publish_assignment_release(t.offering('a'), t.id('r3'),
  pg_temp.publication_manifest('1.2.0', 9) || pg_temp.publication_manifest('1.2.0', 9), t.id('r2'))$$,
  'PT400', 'invalid_assignment_publication',
  'duplicate assignment keys cannot create ambiguous contracts');
select t.denied('ainigma_publisher',
  $$select private.publish_assignment_release(t.offering('a'), t.id('r2'),
  jsonb_set(pg_temp.publication_manifest('1.1.0', 8), '{0,points,numerator}', '1'),
  t.id('r1'))$$,
  'PT409', 'assignment_subpart_set_mismatch',
  'a subset cannot masquerade as an identical version replay');
select t.row_count('private.assignment_versions',
  jsonb_build_object('assignment_key', 'publication-task', 'assignment_version', '1.2.0'), 0,
  'failed publication leaves no partial version');
select t.row_count('private.course_release_assignments',
  jsonb_build_object('course_definition_release_id', t.id('r3')), 0,
  'failed publication leaves no partial release mapping');
select extensions.is(
  (select course_definition_release_id from public.courses where offering_key=(t.course('a')).offering_key),
  t.id('r2'), 'failed publication preserves the live release');
select extensions.ok(
  to_regclass('private.assignment_definitions_course_definition_idx') is null
  and to_regclass('private.assignment_versions_definition_idx') is null
  and to_regclass('private.assignment_version_subparts_version_idx') is null,
  'duplicate lookup indexes have been removed');
select t.denied('ainigma_publisher',
  $$select private.register_assignment_version_subpart(
  private.register_assignment_version(private.register_assignment_definition((t.course('a')).definition_key,'invalid-contract'), '1.0.0', 'static', 5),
  'answer', 'generated_answer', 5, true, 'trim-v1', 'shared', null)$$,
  '23514', null, 'stored contract enforces answer bounds even through the lower-level API');
select t.denied('ainigma_publisher',
  $$select private.publish_assignment_release(t.offering('a'), t.id('r3'),
  jsonb_set(pg_temp.publication_manifest('1.2.0', 9), '{0,subparts}',
    '[{"subpart_key":"generated","subpart_type":"generated_answer","weight":1,"is_required":true,"normalizer":"trim-v1","verifier_kind":"generated","max_answer_bytes":128}]'),
  t.id('r2'))$$,
  'PT400', 'static_assignment_requires_shared_verifier',
  'static publication cannot require an unavailable builder flag');
select t.denied('ainigma_publisher',
  $$select private.publish_assignment_release(t.offering('a'), t.id('r3'),
  jsonb_set(pg_temp.publication_manifest('1.2.0', 9), '{0,subparts}',
    '[{"subpart_key":"read","subpart_type":"bookmark","weight":0,"is_required":true},{"subpart_key":"read","subpart_type":"bookmark","weight":0,"is_required":true}]'),
  t.id('r2'))$$,
  'PT400', 'duplicate_assignment_subpart',
  'duplicate subpart keys cannot create ambiguous contracts');
select t.remember('reusable_release',
  t.value('ainigma_publisher', $$select private.register_course_definition_release(
    (t.course('a')).definition_key, repeat('9',40), repeat('9',64), 'artifact://publication-reusable')::text$$));
select t.is('ainigma_publisher',
  $$select private.publish_assignment_release(
    t.offering('a'), t.id('reusable_release'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'publication-reusable-indicator',
      'assignment_version', '1.0.0',
      'backend', 'artifact',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'group_key', 'publication-week',
      'subparts', jsonb_build_array(jsonb_build_object(
        'subpart_key', 'indicator', 'subpart_type', 'generated_answer', 'weight', 1,
        'is_required', true, 'normalizer', 'exact-v1', 'verifier_kind', 'generated',
        'max_answer_bytes', 128, 'allow_generated_answer_reuse', true))
    )), t.id('r2')
  )$$,
  1, 'publication accepts an explicit reusable generated-answer subpart');
select extensions.ok(
  (select allow_generated_answer_reuse
  from private.assignment_version_subparts
  where assignment_key = 'publication-reusable-indicator'
    and subpart_key = 'indicator'),
  'publication persists the indicator reuse policy on its immutable subpart');
select t.denied('ainigma_publisher',
  $$select private.register_assignment_version_subpart(
  private.register_assignment_version(
    private.register_assignment_definition((t.course('a')).definition_key, 'publication-reusable-indicator'),
    '1.1.0', 'artifact', 1),
  'indicator', 'generated_answer', 1, true, 'exact-v1', 'generated', 128)$$,
  'PT409', 'assignment_subpart_identity_conflict',
  'an existing indicator key cannot silently change its reuse policy');
select t.remember('structured_release',
  t.value('ainigma_publisher', $$select private.register_course_definition_release(
    (t.course('a')).definition_key, repeat('d',40), repeat('d',64), 'artifact://publication-structured')::text$$));
select t.is('ainigma_publisher',
  $$select private.publish_assignment_release(
    t.offering('a'), t.id('structured_release'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'publication-structured-task',
      'assignment_version', '1.0.0',
      'backend', 'artifact',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'group_key', 'publication-week',
      'subparts', (
        select jsonb_agg(jsonb_build_object(
          'subpart_key', part.key, 'subpart_type', 'generated_answer', 'weight', 1, 'is_required',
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
  (select count(*)::integer from private.assignment_version_subparts
  where assignment_key = 'publication-structured-task'
    and allow_generated_answer_reuse),
  11, 'all eleven generated indicator policies are stored');
select * from extensions.finish();
rollback;