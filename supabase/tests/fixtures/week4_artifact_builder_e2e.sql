begin;
\ir fixtures/seed_identities.inc

grant usage on schema extensions to ainigma_maintenance, ainigma_publisher,
  ainigma_artifact_builder;
grant ainigma_maintenance, ainigma_publisher, ainigma_artifact_builder to postgres;

select set_config('week4_e2e.pepper_id', private.register_assignment_verifier_pepper(
  vault.create_secret('week4-artifact-e2e-pepper', null, 'Temporary artifact E2E', null)
)::text, true);
select set_config('week4_e2e.release_id', private.register_course_definition_release(
  'test-course-a', repeat('4', 40), repeat('4', 64), 'artifact://week4-artifact-e2e'
)::text, true);

set local role ainigma_publisher;
select private.publish_assignment_release(
  'test-course-a-local',
  current_setting('week4_e2e.release_id')::uuid,
  '[{"assignment_key":"week4-malware-task-1","assignment_version":"1.0.0",
    "backend":"artifact","points":{"numerator":1,"denominator":1},
    "group_key":"week-04","submission_deadline":"2099-01-01T00:00:00Z",
    "subparts":[{"subpart_key":"answer","subpart_type":"learner_answer",
      "weight":1,"is_required":true,"normalizer":"trim-v1",
      "verifier_kind":"generated","max_answer_bytes":128}]}]'::jsonb,
  pg_temp.test_course_release_id('test-course-a-local')
);
select pg_temp.test_reset_authentication();

select set_config('week4_e2e.assignment_id', (
  select assignment.id::text
  from private.assignments as assignment
  where assignment.assignment_key = 'week4-malware-task-1'
    and assignment.availability = 'enabled'
) , true);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config('week4_e2e.generation_id', (
  select generation_id::text
  from public.request_assignment_generation(
    current_setting('week4_e2e.assignment_id')::uuid,
    '1.0.0', 'week4-artifact-e2e'
  )
), true);
select pg_temp.test_reset_authentication();

insert into private.worker_hosts (
  worker_host_id, database_login_role, worker_kind, host_label
) values (
  '74000000-0000-0000-0000-000000000001', 'ainigma_week4_e2e',
  'artifact_builder', 'week4-artifact-e2e'
);
select private.register_worker_assignment_support(
  '74000000-0000-0000-0000-000000000001', 'artifact', '1.0.0'
);

select json_build_object(
  'assignment_id', current_setting('week4_e2e.assignment_id'),
  'generation_id', current_setting('week4_e2e.generation_id'),
  'profile_id', (
    select profile_id
    from private.auth_user_links
    where auth_user_id = pg_temp.test_auth_user_id('memberCourseA')
  ),
  'pepper_id', current_setting('week4_e2e.pepper_id'),
  'owner_auth_id', pg_temp.test_auth_user_id('memberCourseA')
);
commit;
