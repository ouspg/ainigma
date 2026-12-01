begin;
\ir fixtures/toolkit.sql

select extensions.no_plan();

-- An Auth user identifier that names no user.
select t.remember(name, pg_catalog.gen_random_uuid()::text)
from unnest(array['unknown_auth_user']) as name;

select extensions.ok(
  exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'courses'
      and column_name = 'course_definition_release_id'
      and is_nullable = 'YES'
  ),
  'a rolling offering may await its first compiler release');

select t.denied('ainigma_publisher',
  $$select private.configure_github_course_definition(
    p_course_definition_key => 'invalid-github-definition-test',
    p_external_group_id => 'not-numeric', p_external_group_handle => 'ainigma-test',
    p_repository_template_owner => 'ouspg',
    p_repository_template_name => 'SoftwareHardwareSec-template'
  )$$,
  'PT400', 'github_external_group_id_invalid',
  'the GitHub adapter requires a stable numeric external group id');

select t.act('ainigma_publisher',
  $$select private.configure_github_course_definition(
      p_course_definition_key => 'github-configured-definition-test',
      p_external_group_id => '320458245', p_external_group_handle => 'ainigma-test',
      p_repository_template_owner => 'ouspg',
      p_repository_template_name => 'SoftwareHardwareSec-template',
      p_invitation_email_domain => 'nicce.dev'
  )$$);
select t.act('ainigma_publisher',
  $$select private.configure_github_course_definition(
      p_course_definition_key => 'github-configured-definition-test',
      p_external_group_id => '320458245', p_external_group_handle => 'ainigma-test',
      p_repository_template_owner => 'ouspg',
      p_repository_template_name => 'SoftwareHardwareSec-template',
      p_invitation_email_domain => 'nicce.dev'
  )$$);

select t.denied('ainigma_publisher',
  $$select private.configure_github_course_definition(
    p_course_definition_key => 'github-configured-definition-test',
    p_external_group_id => '320458245', p_external_group_handle => 'different-organization',
    p_repository_template_owner => 'ouspg',
    p_repository_template_name => 'SoftwareHardwareSec-template'
  )$$,
  'PT409', 'course_definition_external_configuration_conflict',
  'GitHub bootstrap never retargets existing external configuration');

select t.denied('ainigma_publisher',
  $$select private.configure_github_course_definition(
    p_course_definition_key => 'github-duplicate-organization-test',
    p_external_group_id => '320458245', p_external_group_handle => 'renamed-organization',
    p_repository_template_owner => 'ouspg',
    p_repository_template_name => 'SoftwareHardwareSec-template'
  )$$,
  '23505', null,
  'a different course definition cannot reuse a GitHub organization ID even with another handle');

select t.remember('github_course_id',
  t.value('ainigma_publisher', $$select private.provision_live_course_offering(
      p_offering_key => 'github-configured-definition-test-offering-test',
      p_course_definition_key => 'github-configured-definition-test', p_code => 'GH-CONFIG',
      p_owner_auth_user_id => t.user_id('owner'), p_membership_verification => 'external_membership'
    )::text$$));

select t.remember('short_key_course_id',
  t.value('ainigma_publisher', $$select private.provision_live_course_offering(
      p_offering_key => 'autumn-2026',
      p_course_definition_key => 'github-configured-definition-test', p_code => 'SHORT-KEY',
      p_owner_auth_user_id => t.user_id('owner')
    )::text$$));
select t.remember('same_short_key_course_id',
  t.value('ainigma_publisher', $$select private.provision_live_course_offering(
      p_offering_key => 'autumn-2026', p_course_definition_key => (t.course('a')).definition_key,
      p_code => 'SAME-KEY', p_owner_auth_user_id => t.user_id('owner')
    )::text$$));
select extensions.is(
  (select course.offering_key from public.courses as course
  where course.id = t.id('short_key_course_id')),
  'autumn-2026', 'the database stores the offering key without the definition prefix');
select t.row_count('public.courses',
  jsonb_build_object('offering_key', 'autumn-2026'), 2,
  'two course definitions may own the same short offering key');
select extensions.ok(
  t.id('same_short_key_course_id') <>
    t.id('short_key_course_id'),
  'the two offerings have independent course identities');
select extensions.is(
  private.build_course_repository_name('autumn-2026', 'participant'), 'submissions-autumn-2026-participant',
  'repository naming uses the offering key alone');
select t.is('owner',
  $$select public.set_course_enrollment_mode('test-course-a-autumn-2026', 'closed')::text$$,
  'closed', 'staff administration resolves the definition and offering pair');
select extensions.is(
  (select enrollment_mode::text from public.courses
  where id = t.id('short_key_course_id')),
  'approval_required',
  'changing one course does not change another with the same short offering key');

select t.denied('ainigma_publisher',
  $$select private.provision_live_course_offering(
    'test-course-a-missing-owner-test', (t.course('a')).definition_key, 'LIVE-MISSING',
    t.id('unknown_auth_user')
  )$$,
  'P0002', 'auth_user_not_found',
  'provisioning fails before creating an owner placeholder for an unknown Auth user');
select t.remember('course_id',
  t.value('ainigma_publisher', $$select private.provision_live_course_offering(
      'test-course-a-live-web-test', (t.course('a')).definition_key, 'LIVE-A', t.user_id('owner')
    )::text$$));
select t.remember('replayed_course_id',
  t.value('ainigma_publisher', $$select private.provision_live_course_offering(
      'test-course-a-live-web-test', (t.course('a')).definition_key, 'LIVE-A', t.user_id('owner')
    )::text$$));

select t.denied('ainigma_publisher',
  $$select private.provision_live_course_offering(
    'test-course-a-live-web-test', (t.course('a')).definition_key, 'LIVE-A', t.user_id('instructor')
  )$$,
  'PT409', 'course_offering_owner_conflict',
  'a provisioning retry cannot replace the existing owner');

select extensions.is(
  (
    select concat_ws(':',
      definition.provider_kind,
      definition.provider_issuer,
      definition.external_group_id,
      definition.external_group_handle,
      definition.repository_template_owner,
      definition.repository_template_name
    )
    from private.course_definition_external_groups as definition
    where definition.course_definition_key = 'github-configured-definition-test'
  ),
  'github:https://api.github.com:320458245:ainigma-test:ouspg:SoftwareHardwareSec-template',
  'GitHub configuration records the external group and repository template');
select extensions.is(
  (
    select domain.domain_suffix
    from private.course_definition_external_email_domains as domain
    where domain.course_definition_key = 'github-configured-definition-test'
  ),
  'nicce.dev', 'GitHub configuration records the optional invitation email domain');
select t.row_count(
  'private.course_definition_external_email_domains',
  jsonb_build_object('course_definition_key', 'github-configured-definition-test'), 1,
  'an exact GitHub configuration retry does not duplicate the invitation domain');
select extensions.is(
  (
    select course.membership_verification::text
    from public.courses as course
    where course.id = t.id('github_course_id')
  ),
  'external_membership', 'the configured offering can require external GitHub membership');

select extensions.is(t.ref('replayed_course_id'),
  t.ref('course_id'), 'matching provisioning retries return the original offering');
select extensions.is(
  (select jsonb_build_object('course_definition_release_id', course.course_definition_release_id, 'value_2', course.status::text || ':' || course.membership_verification::text)
  from public.courses as course
   where course.id = t.id('course_id')),
  jsonb_build_object('course_definition_release_id', null::uuid, 'value_2', 'published:approval_only'),
  'a new rolling offering has no synthetic release; the bootstrap defaults to a published approval-only offering');
select extensions.is(
  (
    select membership.profile_id
    from public.course_memberships as membership
    where membership.course_id = t.id('course_id')
      and membership.role = 'owner'
      and membership.status = 'active'
  ),
  t.profile('owner'), 'the requested Auth user owns the offering through its application profile');
select t.row_count('private.course_membership_events',
  jsonb_build_object('course_id', t.id('course_id'), 'new_role', 'owner'), 1,
  'a provisioning retry does not duplicate the owner audit event');
select extensions.is(
  (
    select count(*)::bigint
    from public.list_available_courses() as course
    where course.offering_key = 'test-course-a-live-web-test'
      and course.course_definition_release_id is null
  ),
  1::bigint, 'the published catalog exposes the unreleased rolling offering by definition key');
select t.denied('ainigma_publisher',
  $$select private.publish_course_offering_assignments(
    'test-course-a-test-course-a-live-web-test', '[]'::jsonb
  )$$,
  'PT409', 'course_offering_release_required_for_assignments',
  'assignment publication fails explicitly until the offering has a release');
select t.remember('release_id',
  t.value('ainigma_maintenance', $$select private.register_course_definition_release(
      (t.course('a')).definition_key, repeat('d', 40), repeat('d', 64),
      'test:test-course-a:rolling-release-one'
    )::text$$));
select t.act('ainigma_maintenance',
  $$select private.advance_open_course_offerings_to_release(t.id('release_id'))$$);

select extensions.is(
  (
    select course.course_definition_release_id
    from public.courses as course
    where course.id = t.id('course_id')
  ),
  t.id('release_id'), 'the first real release advances a rolling offering from its null pointer');
select t.remember('replayed_released_course_id',
  t.value('ainigma_publisher', $$select private.provision_live_course_offering(
      'test-course-a-live-web-test', (t.course('a')).definition_key, 'LIVE-A', t.user_id('owner')
    )::text$$));

select extensions.is(t.ref('replayed_released_course_id'),
  t.ref('course_id'), 'registration remains idempotent after the rolling offering reaches a release');

update public.courses
set status = 'archived'
where id = t.id('course_id');
select t.remember('next_release_id',
  t.value('ainigma_maintenance', $$select private.register_course_definition_release(
      (t.course('a')).definition_key, repeat('e', 40), repeat('e', 64),
      'test:test-course-a:rolling-release-two'
    )::text$$));
select t.act('ainigma_maintenance',
  $$select private.advance_open_course_offerings_to_release(t.id('next_release_id'))$$);

select extensions.is(
  (
    select course.course_definition_release_id
    from public.courses as course
    where course.id = t.id('course_id')
  ),
  t.id('release_id'), 'archiving freezes the rolling offering on its final release');

select * from extensions.finish();
rollback;