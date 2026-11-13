-- Included by assignment_storage_e2e.mjs; not a standalone pgTAP test. It
-- commits into the harness's disposable database, so the harness drops the
-- toolkit schema before the commit.
begin;
\ir ../tests/fixtures/toolkit.sql

select t.remember('pepper_id', private.register_assignment_verifier_pepper(
  vault.create_secret('week4-artifact-e2e-pepper', null, 'Temporary artifact E2E', null)
)::text);
select t.remember('release_id', private.register_course_definition_release(
  (t.course('a')).definition_key, repeat('4', 40), repeat('4', 64), 'artifact://week4-artifact-e2e'
)::text);
select t.act(
  'ainigma_publisher',
  $$select private.publish_assignment_release(
    t.offering('a'),
    t.id('release_id'),
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'week4-malware-task-1',
        'assignment_version', '1.0.2',
        'backend', 'artifact',
        'points', jsonb_build_object('numerator', 1, 'denominator', 1),
        'group_key', 'week-04',
        'submission_deadline', '2099-01-01T00:00:00Z',
        'subparts', jsonb_build_array(jsonb_build_object(
          'subpart_key', 'answer', 'subpart_type', 'learner_answer',
          'weight', 1, 'is_required', true, 'normalizer', 'exact-v1',
          'verifier_kind', 'generated', 'max_answer_bytes', 128
        ))
      ),
      jsonb_build_object(
        'assignment_key', 'week4-malware-task-2',
        'assignment_version', '1.0.2',
        'backend', 'artifact',
        'points', jsonb_build_object('numerator', 1, 'denominator', 1),
        'group_key', 'week-04',
        'submission_deadline', '2099-01-01T00:00:00Z',
        'subparts', (
          select jsonb_agg(jsonb_build_object(
            'subpart_key', part.key, 'subpart_type', 'learner_answer',
            'weight', 1, 'is_required', true, 'normalizer', 'exact-v1',
            'verifier_kind', 'generated', 'max_answer_bytes', 128,
            'allow_generated_answer_reuse', part.key <> 'pdf_decoded_message'
          ) order by part.position)
          from unnest(array[
            'malicious_pdf', 'pdf_auto_execution_key', 'pdf_action_type',
            'pdf_decoded_message',
            'pdf_javascript_method', 'pdf_target', 'malicious_doc',
            'macro_entrypoint', 'interpreter', 'powershell_option',
            'written_filename', 'executed_program'
          ]) with ordinality as part(key, position)
        )
      )
    ),
    t.release_id('a')
  )$$
);

select t.remember('task1_assignment_id', (
  select assignment.id::text
  from private.assignments as assignment
  join public.courses as course on course.id = assignment.course_id
  where assignment.assignment_key = 'week4-malware-task-1'
    and course.course_definition_key = (t.course('a')).definition_key
    and course.offering_key = (t.course('a')).offering_key
    and assignment.availability = 'enabled'
));
select t.remember('task2_assignment_id', (
  select assignment.id::text
  from private.assignments as assignment
  join public.courses as course on course.id = assignment.course_id
  where assignment.assignment_key = 'week4-malware-task-2'
    and course.course_definition_key = (t.course('a')).definition_key
    and course.offering_key = (t.course('a')).offering_key
    and assignment.availability = 'enabled'
));
insert into private.worker_hosts (
  worker_host_id, database_login_role, worker_kind, host_label
) values (
  '74000000-0000-0000-0000-000000000001', 'ainigma_week4_e2e',
  'artifact_builder', 'week4-artifact-e2e'
);
select private.register_worker_assignment_support(
  '74000000-0000-0000-0000-000000000001', 'artifact', '1.0.2'
);

select json_build_object(
  'task1_assignment_id', t.ref('task1_assignment_id'),
  'task2_assignment_id', t.ref('task2_assignment_id'),
  'profile_id', (
    select profile_id
    from private.auth_user_links
    where auth_user_id = t.user_id('memberCourseA')
  ),
  'pepper_id', t.ref('pepper_id'),
  'owner_auth_id', t.user_id('memberCourseA')
);
commit;