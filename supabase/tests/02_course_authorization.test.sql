begin;
\ir fixtures/toolkit.sql

select extensions.plan(45);

select extensions.ok(
  exists (
    select 1
    from pg_constraint
    where conrelid = 'public.course_memberships'::regclass
      and conname = 'course_memberships_owner_status_check'
  ),
  'owner memberships must remain active');
select extensions.ok(
  to_regclass('public.course_memberships_one_active_owner_uidx') is not null,
  'each course has at most one active owner');

select t.new_person('courseOwner', 'owner@example.test');
select t.new_person('courseInstructor', 'instructor@example.test');
select t.new_person('courseLearner', 'learner@example.test');
select t.new_person('courseOutsider', 'outsider@example.test');

select t.remember('owner_profile_id', t.profile('courseOwner')::text);
select t.remember('instructor_profile_id', t.profile('courseInstructor')::text);
select t.remember('learner_profile_id', t.profile('courseLearner')::text);
select t.remember('outsider_profile_id', t.profile('courseOutsider')::text);
insert into private.course_definition_external_groups (
  course_definition_key,
  provider_kind,
  provider_issuer,
  external_group_id,
  external_group_handle,
  repository_template_owner,
  repository_template_name
)
values
  ('security-fundamentals', 'forgejo', 'https://forgejo.example.test', '88000001', 'security-test-org', 'shared-template-org', 'course-template'),
  ('unrelated-course', 'github', 'github', '88000002', 'unrelated-test-org', 'shared-template-org', 'course-template');
select extensions.is(
  (select jsonb_build_object('provider_kind', provider_kind::text, 'provider_issuer', provider_issuer::text, 'repository_template_owner', repository_template_owner::text)
  from private.course_definition_external_groups
   where course_definition_key = 'security-fundamentals'),
  jsonb_build_object('provider_kind', 'forgejo'::text, 'provider_issuer', 'https://forgejo.example.test'::text, 'repository_template_owner', 'shared-template-org'::text),
  'course definitions store an opaque external provider adapter key; course definitions store an explicit external provider identity namespace; course definitions store a repository template owner separately from the access group');
select extensions.ok(
  not exists (
    select 1
    from information_schema.columns
    where table_schema = 'private'
      and table_name = 'course_definition_external_groups'
      and column_name in ('provider_kind', 'provider_issuer')
      and column_default is not null
  ),
  'external provider columns have no provider-specific defaults');
select t.remember('security_release_id',
  t.value('ainigma_maintenance', $$select private.register_course_definition_release(
      'security-fundamentals', '1111111111111111111111111111111111111111',
      '1111111111111111111111111111111111111111111111111111111111111111',
      'test:security-fundamentals:release-1'
    )::text$$));
select t.remember('unrelated_release_id',
  t.value('ainigma_maintenance', $$select private.register_course_definition_release(
      'unrelated-course', '2222222222222222222222222222222222222222',
      '2222222222222222222222222222222222222222222222222222222222222222',
      'test:unrelated-course:release-1'
    )::text$$));
select t.act('ainigma_maintenance',
  $$select private.branch_course_offering(
    'security-fundamentals-2026-test', t.id('security_release_id'), 'SEC-TEST',
    t.id('owner_profile_id')
  )$$);
select t.act('ainigma_maintenance',
  $$select private.branch_course_offering(
    'unrelated-course-2026-test', t.id('unrelated_release_id'), 'OTHER', t.id('outsider_profile_id')
  )$$);
select t.act('ainigma_maintenance',
  $$select private.branch_course_offering(
    'security-fundamentals-2027-test', t.id('security_release_id'), 'SEC-NEXT',
    t.id('outsider_profile_id'), null, null, null, 'approval_only'
  )$$);

select t.row_count('public.courses',
  jsonb_build_object('course_definition_key', 'security-fundamentals'), 2,
  'multiple course offerings may share one authored course definition');
select extensions.is(
  (
    select membership_verification::text
    from public.courses
    where offering_key = 'security-fundamentals-2027-test'
  ),
  'approval_only', 'branching an offering can select approval-only membership verification');

update public.courses
set status = 'archived'
where offering_key = 'security-fundamentals-2027-test';
select t.remember('next_security_release_id',
  t.value('ainigma_maintenance', $$select private.register_course_definition_release(
      'security-fundamentals', '3333333333333333333333333333333333333333',
      '3333333333333333333333333333333333333333333333333333333333333333',
      'test:security-fundamentals:release-2'
    )::text$$));
select t.remember('advanced_offering_count',
  t.value('ainigma_maintenance', $$select private.advance_open_course_offerings_to_release(t.id('next_security_release_id'))::text$$));

select extensions.is(
  t.ref('advanced_offering_count')::integer, 1,
  'the compiler advances only the open offering of a course definition');

select extensions.is(
  (
    select course_definition_release_id
    from public.courses
    where offering_key = 'security-fundamentals-2026-test'
  ),
  t.id('next_security_release_id'),
  'an open offering follows the newly published definition release');
select extensions.is(
  (
    select course_definition_release_id
    from public.courses
    where offering_key = 'security-fundamentals-2027-test'
  ),
  t.id('security_release_id'), 'an archived offering retains the release from which it branched');

select t.remember('course_id',
  (select id::text from public.courses where offering_key = 'security-fundamentals-2026-test'));
select t.act('ainigma_maintenance',
  $$select private.add_course_membership(
    t.id('course_id'), t.id('instructor_profile_id'), 'instructor', t.id('owner_profile_id'),
    'test instructor'
  )$$);
select t.act('ainigma_maintenance',
  $$select private.add_course_membership(
    t.id('course_id'), t.id('learner_profile_id'), 'learner', t.id('owner_profile_id'),
    'test learner'
  )$$);

select t.is('courseOwner',
  $$select count(*) from public.get_my_course_membership('security-fundamentals-security-fundamentals-2026-test')$$,
  1::bigint, 'the narrow preflight retains active staff access to draft offerings');

select t.is('courseOwner',
  $$select count(*)::bigint
  from public.list_course_roster('security-fundamentals-security-fundamentals-2026-test')$$,
  3::bigint, 'an active owner sees profiles in their own roster only');
select t.is('courseOwner',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 1,
  'an active owner sees their draft course');
select t.is('courseOwner',
  $$select jsonb_array_length(public.list_my_courses()->'inactive_memberships')$$, 0,
  'an active owner has no inactive memberships');
select t.act('courseOwner', $$select * from public.update_my_profile('Course Owner')$$);

select t.is('courseOwner',
  $$select display_name from public.get_my_profile()$$, 'Course Owner'::text,
  'a user updates their own display name');

select t.is('courseOwner',
  $$select to_regprocedure('public.update_my_profile(uuid,text)') is null$$, true,
  'the profile RPC has no target profile argument');
update public.courses
set status = 'published'
where offering_key = 'security-fundamentals-2026-test';

select t.is('courseLearner',
  $$select offering_key from public.get_my_course_membership('security-fundamentals-security-fundamentals-2026-test')$$,
  'security-fundamentals-2026-test'::text,
  'the narrow preflight returns the selected active learner membership');
select t.is('courseLearner',
  $$select array_agg(key order by key) from public.get_my_course_membership('security-fundamentals-security-fundamentals-2026-test') as membership,
  lateral jsonb_object_keys(to_jsonb(membership)) as key$$,
  array['course_definition_key', 'course_definition_release_id', 'offering_key']::text[],
  'the preflight exposes only offering identifiers, not roster or inactive membership state');
select t.is('courseLearner',
  $$select count(*) from public.get_my_course_membership('unknown-course-unknown-offering')$$,
  0::bigint, 'the preflight returns no membership for an unknown offering');

select t.is('courseLearner',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 1,
  'an active learner sees their published course');
select t.is('courseLearner',
  $$select jsonb_array_length(public.list_my_courses()->'inactive_memberships')$$, 0,
  'an active learner has no inactive memberships');
select t.is('courseLearner',
  $$select count(*)::bigint from public.get_my_profile()$$, 1::bigint,
  'a learner receives only their own profile');
select t.act('courseLearner', $$select * from public.update_my_profile('Course Learner')$$);

select t.is('courseLearner',
  $$select display_name from public.get_my_profile()$$, 'Course Learner'::text,
  'a learner updates their own display name');
select t.is('courseOutsider',
  $$select count(*) from public.get_my_course_membership('security-fundamentals-security-fundamentals-2026-test')$$,
  0::bigint, 'the preflight rejects a membership in a different course');
select t.is('courseOutsider',
  $$select course_definition_release_id from public.get_my_course_membership('security-fundamentals-security-fundamentals-2027-test')$$,
  t.id('security_release_id'), 'the preflight retains archived membership and its release identity');
select t.is('courseOutsider',
  $$select count(*)::bigint
  from jsonb_array_elements(public.list_my_courses()->'courses') as course
  where course->>'offering_key' = 'security-fundamentals-2026-test'$$,
  0::bigint, 'a member of another course cannot see this course');
select t.denied('courseOutsider',
  $$select * from public.list_course_roster('security-fundamentals-security-fundamentals-2026-test')$$,
  'PT404', 'course_not_found', 'an unrelated authenticated user cannot inspect a course roster');
select t.is('courseOutsider',
  $$select count(*)::bigint
  from jsonb_array_elements(public.list_my_courses()->'courses') as course
  where course->>'offering_key' = 'security-fundamentals-2027-test'
    and course->>'course_definition_release_id' =
      t.ref('security_release_id')$$,
  1::bigint, 'a member retains access to an archived offering at its retained release');
select t.is('courseInstructor',
  $$select count(*)::bigint
  from public.list_course_roster('security-fundamentals-security-fundamentals-2026-test')$$,
  3::bigint, 'an active instructor sees their course roster profiles');
select t.is('courseInstructor',
  $$select count(*) from public.list_course_access_requests('security-fundamentals-security-fundamentals-2026-test', 'pending', null)$$,
  0::bigint, 'an active instructor can administer the offering access-request queue');
select t.is('courseInstructor',
  $$select public.set_course_enrollment_mode(
    'security-fundamentals-security-fundamentals-2026-test',
    (
      select request_args.enrollment_mode
      from jsonb_to_record('{"enrollment_mode":"approval_required"}'::jsonb)
        as request_args(enrollment_mode public.course_enrollment_mode)
    )
  )::text$$,
  'approval_required'::text,
  'an authenticated instructor can pass JSON-decoded enrollment mode to the RPC');
select t.act('ainigma_maintenance',
  $$select private.transition_course_membership(
    t.id('course_id'), t.id('instructor_profile_id'), 'instructor', 'suspended',
    t.id('owner_profile_id'), 'test suspension'
  )$$);
select t.is('courseInstructor',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 0,
  'a suspended instructor loses course access');
select t.is('courseInstructor',
  $$select count(*) from public.get_my_course_membership('security-fundamentals-security-fundamentals-2026-test')$$,
  0::bigint, 'the preflight rejects suspended membership');
select t.is('courseInstructor',
  $$select count(*)::bigint
  from jsonb_array_elements(public.list_my_courses()->'inactive_memberships') as membership
  where membership->>'membership_status' = 'suspended'$$,
  1::bigint, 'a suspended instructor sees their inactive membership status');
select t.denied('courseInstructor',
  $$select * from public.list_course_roster('security-fundamentals-security-fundamentals-2026-test')$$,
  'PT404', null, 'a suspended instructor loses roster profile access');
select t.denied('ainigma_maintenance',
  $$select private.transition_course_membership(
    t.id('course_id'), t.id('owner_profile_id'), 'instructor', 'active', t.id('owner_profile_id'),
    'invalid final-owner demotion'
  )$$,
  '55000', null, 'the final active owner cannot be demoted');
select t.denied('ainigma_maintenance',
  $$select private.add_course_membership(
    t.id('course_id'), t.id('outsider_profile_id'), 'owner', t.id('owner_profile_id'),
    'direct owner creation is not allowed'
  )$$,
  '55000', null, 'owner membership creation requires the ownership transfer function');
select t.act('ainigma_maintenance',
  $$select private.transition_course_membership(
    t.id('course_id'), t.id('instructor_profile_id'), 'instructor', 'active',
    t.id('owner_profile_id'), 'reactivate instructor for ownership transfer'
  )$$);
select t.act('ainigma_maintenance',
  $$select private.transfer_course_ownership(
    t.id('course_id'), t.id('instructor_profile_id'), t.id('owner_profile_id'),
    'test ownership transfer'
  )$$);

select t.denied('ainigma_maintenance',
  $$select private.transition_course_membership(
    t.id('course_id'), t.id('instructor_profile_id'), 'learner', 'active', t.id('owner_profile_id'),
    'instructor cannot administer staff'
  )$$,
  '42501', null, 'an instructor cannot administer staff memberships');

select t.denied('ainigma_maintenance',
  $$select private.transfer_course_ownership(
    t.id('course_id'), t.id('owner_profile_id'), t.id('owner_profile_id'), 'invalid transfer actor'
  )$$,
  '42501', null, 'the former owner cannot transfer ownership after demotion');

select t.row_count('public.course_memberships',
  jsonb_build_object('course_id', t.id('course_id'), 'role', 'owner', 'status', 'active'), 1,
  'ownership transfer leaves one active owner');
select extensions.is(
  (
    select role
    from public.course_memberships
    where course_id = t.id('course_id')
      and profile_id = t.id('owner_profile_id')
  ),
  'instructor'::private.course_membership_role,
  'ownership transfer demotes the previous owner to instructor');
select extensions.is(
  (
    select role
    from public.course_memberships
    where course_id = t.id('course_id')
      and profile_id = t.id('instructor_profile_id')
  ),
  'owner'::private.course_membership_role,
  'ownership transfer promotes the selected instructor to owner');
select t.row_count('private.course_membership_events',
  jsonb_build_object('course_id', t.id('course_id')), 7,
  'membership creation, reactivation, and transfer append audit events');
select extensions.throws_ok(
  $$update private.course_membership_events set reason = 'tampered'$$, '55000', null,
  'membership audit events are immutable');
select extensions.throws_ok(
  $$update private.course_definition_releases set artifact_ref = 'tampered'$$, '55000', null,
  'course definition releases are immutable');
select t.denied('authenticated_without_subject',
  $$select * from public.get_my_course_membership('unknown-course-unknown-offering')$$, 'PT401',
  'authentication_required', 'the preflight verifies identity even when the offering does not exist');

select * from extensions.finish();
rollback;