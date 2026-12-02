-- Included by assignment_storage_e2e.mjs; not a standalone pgTAP test. It
-- commits into the harness's disposable database, so the harness drops the
-- toolkit schema before the commit.
begin;
\ir ../tests/fixtures/toolkit.sql

select t.remember('pepper_id', private.register_assignment_verifier_pepper(
  vault.create_secret('week4-artifact-e2e-pepper', null, 'Temporary artifact E2E', null)
)::text);
select t.remember('release_id', private.register_track_release(
  (t.offering_row('a')).definition_key, repeat('4', 40), repeat('4', 64), 'artifact://week4-artifact-e2e'
)::text);
select t.act(
  'ainigma_publisher',
  $$select private.publish_assignment_release(
    t.offering('a'),
    t.id('release_id'),
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'week4-malware-task-1',
        -- Older than the contract on purpose: a newer patch builds it.
        'assignment_version', '1.0.2',
        'backend', 'artifact',
        'points', jsonb_build_object('numerator', 1, 'denominator', 1),
        'group_key', 'week-04',
        'submission_deadline', '2099-01-01T00:00:00Z',
        'subparts', jsonb_build_array(jsonb_build_object(
          'subpart_key', 'answer', 'subpart_type', 'generated_answer',
          'weight', 1, 'is_required', true, 'normalizer', 'exact-v1',
          'verifier_kind', 'generated', 'max_answer_bytes', 128
        ))
      )
    ),
    t.release_id('a')
  )$$
);

select t.remember('task1_assignment_id', (
  select assignment.id::text
  from private.assignments as assignment
  join public.offerings as offering on offering.id = assignment.offering_id
  where assignment.assignment_key = 'week4-malware-task-1'
    and offering.track_key = (t.offering_row('a')).definition_key
    and offering.offering_key = (t.offering_row('a')).offering_key
    and assignment.availability = 'enabled'
));
insert into private.worker_hosts (
  worker_host_id, database_login_role, worker_kind, host_label
) values (
  '74000000-0000-0000-0000-000000000001', 'ainigma_week4_e2e',
  'artifact_builder', 'week4-artifact-e2e'
);
select private.register_worker_assignment_support(
  '74000000-0000-0000-0000-000000000001', 'artifact'
);

select json_build_object(
  'task1_assignment_id', t.ref('task1_assignment_id'),
  'task1_version', (
    select version.assignment_version
    from private.assignments as assignment
    join private.assignment_versions as version on version.id = assignment.assignment_version_id
    where assignment.id = t.id('task1_assignment_id')
  ),
  'profile_id', (
    select profile_id
    from private.auth_user_links
    where auth_user_id = t.user_id('memberCourseA')
  ),
  'pepper_id', t.ref('pepper_id'),
  'owner_auth_id', t.user_id('memberCourseA')
);
commit;