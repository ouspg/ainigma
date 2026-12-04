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
      and table_name = 'offerings'
      and column_name = 'track_release_id'
      and is_nullable = 'YES'
  ),
  'a rolling offering may await its first compiler release');

-- The teaching module registers a track through its GitHub configuration;
-- without it the track is registered directly.
\if :teaching_module
select t.denied('ainigma_publisher',
  $$select private.configure_github_track(
    p_track_key => 'invalid-github-track-test',
    p_external_group_id => 'not-numeric', p_external_group_handle => 'ainigma-test',
    p_repository_template_owner => 'ouspg',
    p_repository_template_name => 'SoftwareHardwareSec-template'
  )$$,
  'PT400', 'github_external_group_id_invalid',
  'the GitHub adapter requires a stable numeric external group id');

select t.act('ainigma_publisher',
  $$select private.configure_github_track(
      p_track_key => 'github-configured-track-test',
      p_external_group_id => '320458245', p_external_group_handle => 'ainigma-test',
      p_repository_template_owner => 'ouspg',
      p_repository_template_name => 'SoftwareHardwareSec-template',
      p_invitation_email_domain => 'nicce.dev'
  )$$);
select t.act('ainigma_publisher',
  $$select private.configure_github_track(
      p_track_key => 'github-configured-track-test',
      p_external_group_id => '320458245', p_external_group_handle => 'ainigma-test',
      p_repository_template_owner => 'ouspg',
      p_repository_template_name => 'SoftwareHardwareSec-template',
      p_invitation_email_domain => 'nicce.dev'
  )$$);

select t.denied('ainigma_publisher',
  $$select private.configure_github_track(
    p_track_key => 'github-configured-track-test',
    p_external_group_id => '320458245', p_external_group_handle => 'different-organization',
    p_repository_template_owner => 'ouspg',
    p_repository_template_name => 'SoftwareHardwareSec-template'
  )$$,
  'PT409', 'track_external_configuration_conflict',
  'GitHub bootstrap never retargets existing external configuration');

select t.denied('ainigma_publisher',
  $$select private.configure_github_track(
    p_track_key => 'github-duplicate-organization-test',
    p_external_group_id => '320458245', p_external_group_handle => 'renamed-organization',
    p_repository_template_owner => 'ouspg',
    p_repository_template_name => 'SoftwareHardwareSec-template'
  )$$,
  '23505', null,
  'a different track cannot reuse a GitHub organization ID even with another handle');

select t.remember('github_offering_id',
  t.value('ainigma_publisher', $$select private.provision_teaching_offering(
      p_offering_key => 'github-configured-track-test-offering-test',
      p_track_key => 'github-configured-track-test', p_code => 'GH-CONFIG',
      p_owner_auth_user_id => t.user_id('owner'), p_membership_verification => 'external_membership'
    )::text$$));
select extensions.is(
  (
    select settings.membership_verification::text
    from private.offering_access_settings as settings
    where settings.offering_id = t.id('github_offering_id')
  ),
  'external_membership', 'the configured offering can require external GitHub membership');
select extensions.is(
  t.value('ainigma_publisher', $$select private.provision_teaching_offering(
      p_offering_key => 'github-configured-track-test-offering-test',
      p_track_key => 'github-configured-track-test', p_code => 'GH-CONFIG',
      p_owner_auth_user_id => t.user_id('owner'), p_membership_verification => 'external_membership'
    )::text$$),
  t.ref('github_offering_id'), 'a matching teaching provisioning retry returns the original offering');
select t.denied('ainigma_publisher',
  $$select private.provision_teaching_offering(
    p_offering_key => 'github-configured-track-test-offering-test',
    p_track_key => 'github-configured-track-test', p_code => 'GH-CONFIG',
    p_owner_auth_user_id => t.user_id('owner'), p_membership_verification => 'approval_only'
  )$$,
  'PT409', 'offering_membership_verification_conflict',
  'a provisioning retry cannot change the membership verification');
select t.denied('ainigma_publisher',
  $$select private.provision_teaching_offering(
    p_offering_key => 'github-configured-track-test-offering-test',
    p_track_key => 'github-configured-track-test', p_code => 'GH-CONFIG',
    p_owner_auth_user_id => t.user_id('owner'), p_membership_verification => null
  )$$,
  'PT400', 'membership_verification_required',
  'teaching provisioning requires an explicit membership verification');
\else
select private.register_track('github-configured-track-test');
\endif

select t.remember('short_key_offering_id',
  t.value('ainigma_publisher', $$select private.provision_live_offering(
      p_offering_key => 'autumn-2026',
      p_track_key => 'github-configured-track-test', p_code => 'SHORT-KEY',
      p_owner_auth_user_id => t.user_id('owner')
    )::text$$));
select t.remember('same_short_key_offering_id',
  t.value('ainigma_publisher', $$select private.provision_live_offering(
      p_offering_key => 'autumn-2026', p_track_key => (t.offering_row('a')).track_key,
      p_code => 'SAME-KEY', p_owner_auth_user_id => t.user_id('owner')
    )::text$$));
select extensions.is(
  (select offering.offering_key from public.offerings as offering
  where offering.id = t.id('short_key_offering_id')),
  'autumn-2026', 'the database stores the offering key without the track prefix');
select t.row_count('public.offerings',
  jsonb_build_object('offering_key', 'autumn-2026'), 2,
  'two tracks may own the same short offering key');
select extensions.ok(
  t.id('same_short_key_offering_id') <>
    t.id('short_key_offering_id'),
  'the two offerings have independent offering identities');
\if :teaching_module
select extensions.is(
  private.build_offering_repository_name('autumn-2026', 'participant'), 'submissions-autumn-2026-participant',
  'repository naming uses the offering key alone');
select t.is('owner',
  $$select public.set_offering_enrollment_mode('test-course-a-autumn-2026', 'closed')::text$$,
  'closed', 'staff administration resolves the track and offering pair');
select extensions.is(
  (select enrollment_mode::text from private.offering_access_settings
  where offering_id = t.id('short_key_offering_id')),
  'approval_required',
  'changing one offering does not change another with the same short offering key');
\endif

select t.denied('ainigma_publisher',
  $$select private.provision_live_offering(
    'test-course-a-missing-owner-test', (t.offering_row('a')).track_key, 'LIVE-MISSING',
    t.id('unknown_auth_user')
  )$$,
  'P0002', 'auth_user_not_found',
  'provisioning fails before creating an owner placeholder for an unknown Auth user');
select t.remember('offering_id',
  t.value('ainigma_publisher', $$select private.provision_live_offering(
      'test-course-a-live-web-test', (t.offering_row('a')).track_key, 'LIVE-A', t.user_id('owner')
    )::text$$));
select t.remember('replayed_offering_id',
  t.value('ainigma_publisher', $$select private.provision_live_offering(
      'test-course-a-live-web-test', (t.offering_row('a')).track_key, 'LIVE-A', t.user_id('owner')
    )::text$$));

select t.denied('ainigma_publisher',
  $$select private.provision_live_offering(
    'test-course-a-live-web-test', (t.offering_row('a')).track_key, 'LIVE-A', t.user_id('staff')
  )$$,
  'PT409', 'offering_owner_conflict',
  'a provisioning retry cannot replace the existing owner');

\if :teaching_module
select extensions.is(
  (
    select concat_ws(':',
      external_group.provider_kind,
      external_group.provider_issuer,
      external_group.external_group_id,
      external_group.external_group_handle,
      external_group.repository_template_owner,
      external_group.repository_template_name
    )
    from private.track_external_groups as external_group
    where external_group.track_key = 'github-configured-track-test'
  ),
  'github:https://api.github.com:320458245:ainigma-test:ouspg:SoftwareHardwareSec-template',
  'GitHub configuration records the external group and repository template');
select extensions.is(
  (
    select domain.domain_suffix
    from private.track_external_email_domains as domain
    where domain.track_key = 'github-configured-track-test'
  ),
  'nicce.dev', 'GitHub configuration records the optional invitation email domain');
select t.row_count(
  'private.track_external_email_domains',
  jsonb_build_object('track_key', 'github-configured-track-test'), 1,
  'an exact GitHub configuration retry does not duplicate the invitation domain');
-- Core provisioning knows no admission policy; the teaching module gives the
-- offering its strict defaults.
select extensions.is(
  (
    select settings.enrollment_mode::text || ':' || settings.membership_verification::text
    from private.offering_access_settings as settings
    where settings.offering_id = t.id('offering_id')
  ),
  'approval_required:external_membership',
  'an offering created without the teaching provisioning gets the strict access defaults');
\endif

select extensions.is(t.ref('replayed_offering_id'),
  t.ref('offering_id'), 'matching provisioning retries return the original offering');
select extensions.is(
  (select jsonb_build_object('track_release_id', offering.track_release_id, 'status', offering.status::text)
  from public.offerings as offering
   where offering.id = t.id('offering_id')),
  jsonb_build_object('track_release_id', null::uuid, 'status', 'published'),
  'a new rolling offering has no synthetic release; the bootstrap defaults to a published offering');
select extensions.is(
  (
    select membership.profile_id
    from public.offering_memberships as membership
    where membership.offering_id = t.id('offering_id')
      and membership.role = 'owner'
      and membership.status = 'active'
  ),
  t.profile('owner'), 'the requested Auth user owns the offering through its application profile');
select t.row_count('private.offering_membership_events',
  jsonb_build_object('offering_id', t.id('offering_id'), 'new_role', 'owner'), 1,
  'a provisioning retry does not duplicate the owner audit event');
\if :teaching_module
select extensions.is(
  (
    select count(*)::bigint
    from public.list_available_offerings() as offering
    where offering.offering_key = 'test-course-a-live-web-test'
      and offering.track_release_id is null
  ),
  1::bigint, 'the published catalog exposes the unreleased rolling offering by track key');
\endif
select t.denied('ainigma_publisher',
  $$select private.publish_offering_tasks(
    'test-course-a-test-course-a-live-web-test', '[]'::jsonb
  )$$,
  'PT409', 'offering_release_required_for_tasks',
  'task publication fails explicitly until the offering has a release');
select t.remember('release_id',
  t.value('ainigma_maintenance', $$select private.register_track_release(
      (t.offering_row('a')).track_key, repeat('d', 40), repeat('d', 64),
      'test:test-course-a:rolling-release-one'
    )::text$$));
select t.act('ainigma_maintenance',
  $$select private.advance_open_offerings_to_release(t.id('release_id'))$$);

select extensions.is(
  (
    select offering.track_release_id
    from public.offerings as offering
    where offering.id = t.id('offering_id')
  ),
  t.id('release_id'), 'the first real release advances a rolling offering from its null pointer');
select t.remember('replayed_released_offering_id',
  t.value('ainigma_publisher', $$select private.provision_live_offering(
      'test-course-a-live-web-test', (t.offering_row('a')).track_key, 'LIVE-A', t.user_id('owner')
    )::text$$));

select extensions.is(t.ref('replayed_released_offering_id'),
  t.ref('offering_id'), 'registration remains idempotent after the rolling offering reaches a release');

update public.offerings
set status = 'archived'
where id = t.id('offering_id');
select t.remember('next_release_id',
  t.value('ainigma_maintenance', $$select private.register_track_release(
      (t.offering_row('a')).track_key, repeat('e', 40), repeat('e', 64),
      'test:test-course-a:rolling-release-two'
    )::text$$));
select t.act('ainigma_maintenance',
  $$select private.advance_open_offerings_to_release(t.id('next_release_id'))$$);

select extensions.is(
  (
    select offering.track_release_id
    from public.offerings as offering
    where offering.id = t.id('offering_id')
  ),
  t.id('release_id'), 'archiving freezes the rolling offering on its final release');

select * from extensions.finish();
rollback;