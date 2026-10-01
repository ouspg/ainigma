begin;
\ir fixtures/seed_identities.inc

create extension if not exists pgtap with schema extensions;

select extensions.plan(53);

select extensions.has_table(
  'private',
  'assignment_learner_states',
  'learner-assignment state table exists'
);
select extensions.has_table(
  'private',
  'assignment_generations',
  'assignment generations table exists'
);
select extensions.has_table(
  'private',
  'assignment_bookmarks',
  'assignment bookmarks table exists'
);

select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_learner_states'::regclass),
  'learner-assignment state has RLS enabled'
);
select extensions.ok(
  (select relforcerowsecurity from pg_class where oid = 'private.assignment_learner_states'::regclass),
  'learner-assignment state forces RLS'
);
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_generations'::regclass),
  'assignment generations have RLS enabled'
);
select extensions.ok(
  (select relforcerowsecurity from pg_class where oid = 'private.assignment_generations'::regclass),
  'assignment generations force RLS'
);
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_bookmarks'::regclass),
  'assignment bookmarks have RLS enabled'
);
select extensions.ok(
  (select relforcerowsecurity from pg_class where oid = 'private.assignment_bookmarks'::regclass),
  'assignment bookmarks force RLS'
);

select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_learner_states', 'SELECT'),
  'learners cannot read generation lock rows directly'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_generations', 'SELECT'),
  'learners cannot read generation rows directly'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_bookmarks', 'SELECT'),
  'learners cannot read bookmark rows directly'
);
select extensions.ok(
  not has_table_privilege('service_role', 'private.assignment_learner_states', 'SELECT'),
  'service role cannot read generation lock rows directly'
);
select extensions.ok(
  not has_table_privilege('service_role', 'private.assignment_generations', 'SELECT'),
  'service role cannot read generation rows directly'
);
select extensions.ok(
  not has_table_privilege('service_role', 'private.assignment_bookmarks', 'SELECT'),
  'service role cannot read bookmark rows directly'
);
select extensions.ok(
  not has_table_privilege('ainigma_artifact_builder', 'private.assignment_learner_states', 'SELECT'),
  'artifact builders cannot read learner lock rows directly'
);
select extensions.ok(
  not has_table_privilege('ainigma_instance_worker', 'private.assignment_generations', 'SELECT'),
  'instance workers cannot read generation rows directly'
);

select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.request_assignment_generation(uuid, text, text)',
    'EXECUTE'
  ),
  'authenticated learners can request generations through the RPC'
);
select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.get_my_assignment_generation(uuid)',
    'EXECUTE'
  ),
  'authenticated learners can read their generation summary through the RPC'
);
select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.set_my_assignment_bookmark(text, text, text, text, boolean)',
    'EXECUTE'
  ),
  'authenticated learners can set bookmarks through the RPC'
);
select extensions.ok(
  not has_function_privilege(
    'anon',
    'public.request_assignment_generation(uuid, text, text)',
    'EXECUTE'
  ),
  'anonymous callers cannot request generations'
);
select extensions.ok(
  not has_function_privilege(
    'ainigma_maintenance',
    'public.request_assignment_generation(uuid, text, text)',
    'EXECUTE'
  ),
  'maintenance cannot impersonate learners through the generation RPC'
);
select extensions.ok(
  not has_function_privilege(
    'ainigma_artifact_builder',
    'public.set_my_assignment_bookmark(text, text, text, text, boolean)',
    'EXECUTE'
  ),
  'artifact builders cannot call the learner bookmark RPC'
);

grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance, ainigma_publisher;
grant ainigma_maintenance to postgres;

set local role ainigma_publisher;
select set_config(
  'ainigma_generation_test.static_definition_id',
  private.register_assignment_definition('test-course-a', 'static-one')::text,
  true
);
select set_config(
  'ainigma_generation_test.static_version_id',
  private.register_assignment_version(
    current_setting('ainigma_generation_test.static_definition_id')::uuid,
    '1.0.0',
    'static',
    10,
    1,
    '{}'::private.assignment_capability[],
    '{}'::jsonb,
    null
  )::text,
  true
);
select set_config(
  'ainigma_generation_test.static_bookmark_subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_generation_test.static_version_id')::uuid,
    'bookmark',
    'bookmark',
    0,
    true,
    null,
    null,
    null
  )::text,
  true
);
select set_config(
  'ainigma_generation_test.static_answer_subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_generation_test.static_version_id')::uuid,
    'answer',
    'learner_answer',
    10,
    true,
    'exact-v1',
    'shared',
    128
  )::text,
  true
);

select set_config(
  'ainigma_generation_test.artifact_definition_id',
  private.register_assignment_definition('test-course-a', 'artifact-one')::text,
  true
);
select set_config(
  'ainigma_generation_test.artifact_version_id',
  private.register_assignment_version(
    current_setting('ainigma_generation_test.artifact_definition_id')::uuid,
    '1.0.0',
    'artifact',
    5,
    1,
    array['artifact:build']::private.assignment_capability[],
    '{}'::jsonb,
    null
  )::text,
  true
);
select private.register_assignment_version_subpart(
  current_setting('ainigma_generation_test.artifact_version_id')::uuid,
  'answer',
  'learner_answer',
  5,
  true,
  'trim-v1',
  'generated',
  128
);

select set_config(
  'ainigma_generation_test.instance_definition_id',
  private.register_assignment_definition('test-course-a', 'instance-one')::text,
  true
);
select set_config(
  'ainigma_generation_test.instance_version_id',
  private.register_assignment_version(
    current_setting('ainigma_generation_test.instance_definition_id')::uuid,
    '1.0.0',
    'instance',
    5,
    1,
    array['instance:provision']::private.assignment_capability[],
    '{}'::jsonb,
    null
  )::text,
  true
);
select private.register_assignment_version_subpart(
  current_setting('ainigma_generation_test.instance_version_id')::uuid,
  'answer',
  'learner_answer',
  5,
  true,
  'exact-v1',
  'generated',
  128
);

select set_config(
  'ainigma_generation_test.expired_definition_id',
  private.register_assignment_definition('test-course-a', 'expired-one')::text,
  true
);
select set_config(
  'ainigma_generation_test.expired_version_id',
  private.register_assignment_version(
    current_setting('ainigma_generation_test.expired_definition_id')::uuid,
    '1.0.0',
    'static',
    1,
    1,
    '{}'::private.assignment_capability[],
    '{}'::jsonb,
    null
  )::text,
  true
);
select private.register_assignment_version_subpart(
  current_setting('ainigma_generation_test.expired_version_id')::uuid,
  'answer',
  'learner_answer',
  1,
  true,
  'exact-v1',
  'shared',
  128
);

select extensions.is(
  private.publish_course_release_assignments(
    pg_temp.test_course_release_id('test-course-a-local'),
    jsonb_build_array(
      jsonb_build_object('assignment_key', 'static-one', 'assignment_version', '1.0.0'),
      jsonb_build_object('assignment_key', 'artifact-one', 'assignment_version', '1.0.0'),
      jsonb_build_object('assignment_key', 'instance-one', 'assignment_version', '1.0.0'),
      jsonb_build_object('assignment_key', 'expired-one', 'assignment_version', '1.0.0')
    )
  ),
  4,
  'publisher maps every generation backend fixture into the release'
);

select pg_temp.test_reset_authentication();
set local role ainigma_publisher;
select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-test-course-a-local',
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'static-one',
        'group_key', 'week-1',
        'submission_deadline', '2099-01-01T00:00:00Z'
      ),
      jsonb_build_object(
        'assignment_key', 'artifact-one',
        'group_key', 'week-1',
        'submission_deadline', '2099-01-01T00:00:00Z'
      ),
      jsonb_build_object(
        'assignment_key', 'instance-one',
        'group_key', 'week-1',
        'submission_deadline', '2099-01-01T00:00:00Z'
      ),
      jsonb_build_object(
        'assignment_key', 'expired-one',
        'group_key', 'week-2',
        'submission_deadline', '2000-01-01T00:00:00Z'
      )
    )
  ),
  4,
  'publisher creates four offering-specific assignments'
);

select pg_temp.test_reset_authentication();
select set_config(
  'ainigma_generation_test.static_assignment_id',
  (select assignment.id::text from private.assignments as assignment where assignment.assignment_key = 'static-one'),
  true
);
select set_config(
  'ainigma_generation_test.artifact_assignment_id',
  (select assignment.id::text from private.assignments as assignment where assignment.assignment_key = 'artifact-one'),
  true
);
select set_config(
  'ainigma_generation_test.instance_assignment_id',
  (select assignment.id::text from private.assignments as assignment where assignment.assignment_key = 'instance-one'),
  true
);
select set_config(
  'ainigma_generation_test.expired_assignment_id',
  (select assignment.id::text from private.assignments as assignment where assignment.assignment_key = 'expired-one'),
  true
);
select set_config(
  'ainigma_generation_test.member_a_profile_id',
  (select link.profile_id::text from private.auth_user_links as link where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseA')),
  true
);
select set_config(
  'ainigma_generation_test.member_b_profile_id',
  (select link.profile_id::text from private.auth_user_links as link where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseB')),
  true
);
select set_config(
  'ainigma_generation_test.owner_profile_id',
  (select link.profile_id::text from private.auth_user_links as link where link.auth_user_id = pg_temp.test_auth_user_id('owner')),
  true
);
select set_config(
  'ainigma_generation_test.course_id',
  (select course.id::text from public.courses as course where course.offering_key = 'test-course-a-local'),
  true
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config(
  'ainigma_generation_test.static_generation_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_generation_test.static_assignment_id')::uuid,
      '1.0.0',
      'generation-static-1'
    )
  ),
  true
);
select extensions.is(
  (
    select status
    from public.request_assignment_generation(
      current_setting('ainigma_generation_test.static_assignment_id')::uuid,
      '1.0.0',
      'generation-static-1'
    )
  ),
  'ready',
  'a static generation completes immediately'
);
select extensions.is(
  (
    select current_generation_id is not null and pending_generation_id is null
    from public.get_my_assignment_generation(
      current_setting('ainigma_generation_test.static_assignment_id')::uuid
    )
  ),
  true,
  'the static generation occupies the current slot'
);
select extensions.is(
  (
    select current_status
    from public.get_my_assignment_generation(
      current_setting('ainigma_generation_test.static_assignment_id')::uuid
    )
  ),
  'ready',
  'the generation summary reports ready status'
);
select extensions.ok(
  (
    select started_at is not null and not generation_locked
    from public.get_my_assignment_generation(
      current_setting('ainigma_generation_test.static_assignment_id')::uuid
    )
  ),
  'creating a generation records activity without locking it'
);

select set_config(
  'ainigma_generation_test.replay_generation_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_generation_test.static_assignment_id')::uuid,
      '1.0.0',
      'generation-static-1'
    )
  ),
  true
);
select extensions.is(
  current_setting('ainigma_generation_test.replay_generation_id'),
  current_setting('ainigma_generation_test.static_generation_id'),
  'matching generation retries return the original generation'
);
select extensions.throws_ok(
  $$select * from public.request_assignment_generation(
    current_setting('ainigma_generation_test.static_assignment_id')::uuid,
    '2.0.0',
    'generation-static-1'
  )$$,
  'PT409',
  'generation_idempotency_conflict',
  'reusing a generation key with a different version is rejected'
);
select extensions.throws_ok(
  $$select * from public.request_assignment_generation(
    current_setting('ainigma_generation_test.static_assignment_id')::uuid,
    '2.0.0',
    'generation-static-stale'
  )$$,
  'PT409',
  'assignment_version_mismatch',
  'a generation request cannot select a stale assignment version'
);

select set_config(
  'ainigma_generation_test.replacement_generation_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_generation_test.static_assignment_id')::uuid,
      '1.0.0',
      'generation-static-2'
    )
  ),
  true
);
select extensions.is(
  (
    select current_status
    from public.get_my_assignment_generation(
      current_setting('ainigma_generation_test.static_assignment_id')::uuid
    )
  ),
  'ready',
  'a completed static replacement is promoted atomically'
);

select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_generations as generation
    where generation.profile_id = current_setting('ainigma_generation_test.member_a_profile_id')::uuid
      and generation.assignment_id = current_setting('ainigma_generation_test.static_assignment_id')::uuid
      and generation.status = 'superseded'
  ),
  1,
  'the previous current generation is retained as superseded history'
);
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_generations as generation
    where generation.profile_id = current_setting('ainigma_generation_test.member_a_profile_id')::uuid
      and generation.assignment_id = current_setting('ainigma_generation_test.static_assignment_id')::uuid
      and generation.slot = 'current'
  ),
  1,
  'database uniqueness leaves one current generation'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config(
  'ainigma_generation_test.artifact_generation_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_generation_test.artifact_assignment_id')::uuid,
      '1.0.0',
      'generation-artifact-1'
    )
  ),
  true
);
select extensions.is(
  (
    select pending_status
    from public.get_my_assignment_generation(
      current_setting('ainigma_generation_test.artifact_assignment_id')::uuid
    )
  ),
  'pending',
  'artifact generation remains pending for orchestration'
);
select extensions.is(
  (
    select pending_backend
    from public.get_my_assignment_generation(
      current_setting('ainigma_generation_test.artifact_assignment_id')::uuid
    )
  ),
  'artifact',
  'pending generation summary exposes only its backend contract'
);
select extensions.throws_ok(
  $$select * from public.request_assignment_generation(
    current_setting('ainigma_generation_test.artifact_assignment_id')::uuid,
    '1.0.0',
    'generation-artifact-2'
  )$$,
  'PT409',
  'generation_already_pending',
  'a second replacement cannot create a parallel pending generation'
);

-- Model a terminal initial build failure: learners still need a retry path.
select pg_temp.test_reset_authentication();
update private.assignment_generations
set status = 'failed', slot = null, failed_at = clock_timestamp(),
    terminal_reason = 'test build failure'
where generation_id = current_setting('ainigma_generation_test.artifact_generation_id')::uuid;
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (select status::text from public.request_assignment_generation(
    current_setting('ainigma_generation_test.artifact_assignment_id')::uuid,
    '1.0.0', 'generation-artifact-retry'
  )),
  'pending',
  'a failed initial artifact build can be retried by its learner'
);

select set_config(
  'ainigma_generation_test.instance_generation_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_generation_test.instance_assignment_id')::uuid,
      '1.0.0',
      'generation-instance-1'
    )
  ),
  true
);
select extensions.is(
  (
    select pending_status
    from public.get_my_assignment_generation(
      current_setting('ainigma_generation_test.instance_assignment_id')::uuid
    )
  ),
  'pending',
  'instance generation requests use the same durable pending contract'
);
select extensions.throws_ok(
  $$select * from public.request_assignment_generation(
    current_setting('ainigma_generation_test.expired_assignment_id')::uuid,
    '1.0.0',
    'generation-expired-1'
  )$$,
  'PT409',
  'assignment_deadline_closed',
  'generation requests use the effective database deadline'
);

select pg_temp.test_reset_authentication();
set role ainigma_function_owner;
update private.assignment_learner_states as state
set generation_locked_at = clock_timestamp()
where state.profile_id = current_setting('ainigma_generation_test.member_a_profile_id')::uuid
  and state.assignment_id = current_setting('ainigma_generation_test.static_assignment_id')::uuid;
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.throws_ok(
  $$select * from public.request_assignment_generation(
    current_setting('ainigma_generation_test.static_assignment_id')::uuid,
    '1.0.0',
    'generation-static-locked'
  )$$,
  'PT409',
  'assignment_generation_locked',
  'generation lock prevents new generation requests'
);
select extensions.is(
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_generation_test.static_assignment_id')::uuid,
      '1.0.0',
      'generation-static-1'
    )
  ),
  current_setting('ainigma_generation_test.static_generation_id'),
  'matching replay remains available after generation lock'
);

select pg_temp.test_reset_authentication();
set role ainigma_function_owner;
select extensions.throws_ok(
  $$insert into private.assignment_bookmarks (
    profile_id, assignment_id, course_id, course_definition_key,
    course_definition_release_id, assignment_definition_id,
    assignment_version_id, assignment_key, subpart_id, subpart_key, completed
  ) values (
    current_setting('ainigma_generation_test.member_a_profile_id')::uuid,
    current_setting('ainigma_generation_test.static_assignment_id')::uuid,
    current_setting('ainigma_generation_test.course_id')::uuid,
    'test-course-a',
    pg_temp.test_course_release_id('test-course-a-local'),
    current_setting('ainigma_generation_test.static_definition_id')::uuid,
    current_setting('ainigma_generation_test.static_version_id')::uuid,
    'static-one',
    current_setting('ainigma_generation_test.static_answer_subpart_id')::uuid,
    'answer',
    true
  )$$,
  '23514',
  'bookmark_subpart_required',
  'the database trigger rejects answer rows masquerading as bookmarks'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (
    select completed
    from public.set_my_assignment_bookmark(
      'test-course-a-test-course-a-local',
      'static-one',
      '1.0.0',
      'bookmark',
      true
    )
  ),
  true,
  'a learner can complete a bookmark subpart'
);
select extensions.is(
  (
    select completed
    from public.set_my_assignment_bookmark(
      'test-course-a-test-course-a-local',
      'static-one',
      '1.0.0',
      'bookmark',
      false
    )
  ),
  false,
  'a learner can uncomplete a bookmark without changing grades'
);
select extensions.throws_ok(
  $$select * from public.set_my_assignment_bookmark(
    'test-course-a-test-course-a-local', 'static-one', '1.0.0', 'answer', true
  )$$,
  'PT404',
  'assignment_not_found',
  'answer subparts are not accepted by the bookmark API'
);

select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_bookmarks as bookmark
    where bookmark.profile_id = current_setting('ainigma_generation_test.member_a_profile_id')::uuid
      and bookmark.assignment_id = current_setting('ainigma_generation_test.static_assignment_id')::uuid
  ),
  1,
  'bookmark updates retain one durable row'
);
select extensions.is(
  (
    select completed
    from private.assignment_bookmarks as bookmark
    where bookmark.profile_id = current_setting('ainigma_generation_test.member_a_profile_id')::uuid
      and bookmark.assignment_id = current_setting('ainigma_generation_test.static_assignment_id')::uuid
  ),
  false,
  'the durable bookmark projection reflects the latest toggle'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseB'));
select extensions.throws_ok(
  $$select * from public.set_my_assignment_bookmark(
    'test-course-a-test-course-a-local', 'static-one', '1.0.0', 'bookmark', true
  )$$,
  'PT404',
  'assignment_not_found',
  'a learner in another offering cannot create this bookmark'
);
select extensions.throws_ok(
  $$select * from public.get_my_assignment_generation(
    current_setting('ainigma_generation_test.static_assignment_id')::uuid
  )$$,
  'PT404',
  'assignment_not_found',
  'a learner in another offering cannot read this generation'
);

select pg_temp.test_reset_authentication();
set role ainigma_maintenance;
select private.transition_course_membership(
  current_setting('ainigma_generation_test.course_id')::uuid,
  current_setting('ainigma_generation_test.member_a_profile_id')::uuid,
  'learner',
  'revoked',
  current_setting('ainigma_generation_test.owner_profile_id')::uuid,
  'generation authorization test'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.throws_ok(
  $$select * from public.request_assignment_generation(
    current_setting('ainigma_generation_test.static_assignment_id')::uuid,
    '1.0.0',
    'generation-static-1'
  )$$,
  'PT404',
  'assignment_not_found',
  'revoked learners cannot replay or create generations'
);
select extensions.throws_ok(
  $$select * from public.set_my_assignment_bookmark(
    'test-course-a-test-course-a-local', 'static-one', '1.0.0', 'bookmark', true
  )$$,
  'PT404',
  'assignment_not_found',
  'revoked learners cannot change bookmarks'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));

select * from extensions.finish();
rollback;
