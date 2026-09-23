-- Development-only assignment fixture. Run after `supabase db reset --local`.
-- It is intentionally separate from the base seed because the database tests
-- use test-course-a-local as an empty publication target.

begin;

grant ainigma_maintenance to postgres;

select set_config(
  'ainigma_seed.assignment_pepper_id',
  coalesce(
    (
      select verifier.pepper_key_id::text
      from private.assignment_verifiers as verifier
      where verifier.assignment_key = 'investigation-flag'
        and verifier.verifier_kind = 'shared'
      limit 1
    ),
    private.register_assignment_verifier_pepper(
      vault.create_secret(
        'ainigma-assignment-seed-pepper',
        'ainigma-assignment-seed-pepper',
        'Development-only assignment verifier pepper',
        null
      )
    )::text
  ),
  false
);

set role ainigma_publisher;
select private.publish_assignment_release(
  'test-course-a-test-course-a-local',
  '60000000-0000-0000-0000-000000000001',
  jsonb_build_array(
    jsonb_build_object(
      'assignment_key', 'investigation-flag',
      'assignment_version', '1.0.0',
      'backend', 'static',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'group_key', 'week-one',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'learner_answer',
          'weight', 1,
          'is_required', true,
          'normalizer', 'trim-v1',
          'verifier_kind', 'shared',
          'max_answer_bytes', 128,
          'shared_answer', 'AINIGMA{TTL-17}',
          'pepper_id', current_setting('ainigma_seed.assignment_pepper_id')::uuid
        )
      )
    ),
    jsonb_build_object(
      'assignment_key', 'packet-triage',
      'assignment_version', '1.0.0',
      'backend', 'static',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'group_key', 'week-one',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'unusual-exchange',
          'subpart_type', 'bookmark',
          'weight', 0,
          'is_required', true
        ),
        jsonb_build_object(
          'subpart_key', 'application-protocol',
          'subpart_type', 'learner_answer',
          'weight', 1,
          'is_required', true,
          'normalizer', 'trim-v1',
          'verifier_kind', 'shared',
          'max_answer_bytes', 128,
          'shared_answer', 'dns',
          'pepper_id', current_setting('ainigma_seed.assignment_pepper_id')::uuid
        )
      )
    )
  ),
  '60000000-0000-0000-0000-000000000001'
);
reset role;

select set_config(
  'ainigma_seed.flag_assignment_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.course_id = (
      select course.id
      from public.courses as course
      where course.offering_key = 'test-course-a-local'
    )
      and assignment.assignment_key = 'investigation-flag'
  ),
  false
);
select set_config(
  'ainigma_seed.packet_assignment_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.course_id = (
      select course.id
      from public.courses as course
      where course.offering_key = 'test-course-a-local'
    )
      and assignment.assignment_key = 'packet-triage'
  ),
  false
);

-- Static assignments need a current generation before the learner can submit.
-- Seed it through the learner RPC for the two course-A personas used locally.
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select public.request_assignment_generation(
  current_setting('ainigma_seed.flag_assignment_id')::uuid,
  '1.0.0',
  'seed-memberCourseA-flag'
);
select public.request_assignment_generation(
  current_setting('ainigma_seed.packet_assignment_id')::uuid,
  '1.0.0',
  'seed-memberCourseA-packet'
);

select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000007', true);
select public.request_assignment_generation(
  current_setting('ainigma_seed.flag_assignment_id')::uuid,
  '1.0.0',
  'seed-multiCourseLearner-flag'
);
select public.request_assignment_generation(
  current_setting('ainigma_seed.packet_assignment_id')::uuid,
  '1.0.0',
  'seed-multiCourseLearner-packet'
);
reset role;

revoke ainigma_maintenance from postgres;

commit;
