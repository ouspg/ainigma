-- Development-only task fixture. Run after `supabase db reset --local`.
-- It is intentionally separate from the base seed because the database tests
-- use test-course-a-local as an empty publication target.

begin;

grant ainigma_maintenance to postgres;

select set_config(
  'ainigma_seed.task_pepper_id',
  coalesce(
    (
      select verifier.pepper_key_id::text
      from private.task_verifiers as verifier
      where verifier.task_key = 'investigation-flag'
        and verifier.verifier_kind = 'shared'
      limit 1
    ),
    private.register_task_verifier_pepper(
      vault.create_secret(
        'ainigma-task-seed-pepper',
        'ainigma-task-seed-pepper',
        'Development-only task verifier pepper',
        null
      )
    )::text
  ),
  false
);

set role ainigma_publisher;
select private.publish_task_release(
  'test-course-a-test-course-a-local',
  '60000000-0000-0000-0000-000000000001',
  jsonb_build_array(
    jsonb_build_object(
      'task_key', 'investigation-flag',
      'task_version', '1.0.0',
      'backend', 'static',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'category_key', 'week-one',
      'stages', jsonb_build_array(
        jsonb_build_object(
          'stage_key', 'answer',
          'stage_type', 'generated_answer',
          'weight', 1,
          'is_required', true,
          'normalizer', 'trim-v1',
          'verifier_kind', 'shared',
          'max_answer_bytes', 128,
          'shared_answer', 'AINIGMA{TTL-17}',
          'pepper_id', current_setting('ainigma_seed.task_pepper_id')::uuid
        )
      )
    ),
    jsonb_build_object(
      'task_key', 'packet-triage',
      'task_version', '1.0.0',
      'backend', 'static',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'category_key', 'week-one',
      'stages', jsonb_build_array(
        jsonb_build_object(
          'stage_key', 'application-protocol',
          'stage_type', 'generated_answer',
          'weight', 1,
          'is_required', true,
          'normalizer', 'trim-v1',
          'verifier_kind', 'shared',
          'max_answer_bytes', 128,
          'shared_answer', 'dns',
          'pepper_id', current_setting('ainigma_seed.task_pepper_id')::uuid
        )
      )
    )
  ),
  '60000000-0000-0000-0000-000000000001'
);
reset role;

select set_config(
  'ainigma_seed.flag_task_id',
  (
    select task.id::text
    from private.tasks as task
    where task.offering_id = (
      select offering.id
      from public.offerings as offering
      where offering.offering_key = 'test-course-a-local'
    )
      and task.task_key = 'investigation-flag'
  ),
  false
);
select set_config(
  'ainigma_seed.packet_task_id',
  (
    select task.id::text
    from private.tasks as task
    where task.offering_id = (
      select offering.id
      from public.offerings as offering
      where offering.offering_key = 'test-course-a-local'
    )
      and task.task_key = 'packet-triage'
  ),
  false
);

-- Static tasks need a current generation before the participant can submit.
-- Seed it through the participant RPC for the two course-A personas used locally.
set local role authenticated;
select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000002', true);
select public.request_task_generation(
  current_setting('ainigma_seed.flag_task_id')::uuid,
  '1.0.0',
  'seed-memberCourseA-flag'
);
select public.request_task_generation(
  current_setting('ainigma_seed.packet_task_id')::uuid,
  '1.0.0',
  'seed-memberCourseA-packet'
);

select set_config('request.jwt.claim.sub', '50000000-0000-0000-0000-000000000007', true);
select public.request_task_generation(
  current_setting('ainigma_seed.flag_task_id')::uuid,
  '1.0.0',
  'seed-multiCourseParticipant-flag'
);
select public.request_task_generation(
  current_setting('ainigma_seed.packet_task_id')::uuid,
  '1.0.0',
  'seed-multiCourseParticipant-packet'
);
reset role;

revoke ainigma_maintenance from postgres;

commit;
