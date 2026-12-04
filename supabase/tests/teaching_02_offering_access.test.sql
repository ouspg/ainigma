begin;
\ir fixtures/toolkit.sql
\ir fixtures/teaching.sql

select extensions.plan(26);

-- Offering access through the member API on the world's offering A: its owner,
-- staff member and participant, and memberCourseB as a member of another offering.
-- Expectations that depend on how large the world is are read from the tables.

-- The provider adapter key is opaque: a non-GitHub provider and its own
-- identity namespace are stored as given, apart from the repository template.
savepoint provider_identity;
update private.track_external_groups
set provider_kind = 'forgejo', provider_issuer = 'https://forgejo.example.test'
where track_key = (t.offering_row('a')).track_key;
select extensions.is(
  (select jsonb_build_object('provider_kind', provider_kind::text, 'provider_issuer', provider_issuer::text)
  from private.track_external_groups
  where track_key = (t.offering_row('a')).track_key),
  jsonb_build_object('provider_kind', 'forgejo'::text, 'provider_issuer', 'https://forgejo.example.test'::text),
  'a track stores an opaque provider adapter key and its identity namespace');
rollback to savepoint provider_identity;
select extensions.ok(
  (t.external_group('a')).repository_template_owner::text <> (t.external_group('a')).external_group_handle::text,
  'a track stores its repository template owner apart from its access group');
select extensions.ok(
  not exists (
    select 1
    from information_schema.columns
    where table_schema = 'private'
      and table_name = 'track_external_groups'
      and column_name in ('provider_kind', 'provider_issuer')
      and column_default is not null
  ),
  'external provider columns have no provider-specific defaults');

-- memberCourseB owns an archived offering of track A, branched from its first release.
select t.act('ainigma_maintenance',
  $$select private.branch_offering(
    'archived-offering', t.release_id('a'), 'A-ARCHIVE', t.profile('memberCourseB')
  )$$);
update private.offering_access_settings
set membership_verification = 'approval_only'
where offering_id = (select id from public.offerings where offering_key = 'archived-offering');
select t.remember('archived_route', (t.offering_row('a')).track_key || '-archived-offering');
update public.offerings set status = 'archived' where offering_key = 'archived-offering';

-- A draft offering exists only for its staff.
update public.offerings set status = 'draft' where id = t.offering_id('a');
select t.is('owner',
  $$select count(*) from public.get_my_offering_membership(t.offering('a'))$$,
  1::bigint, 'the narrow preflight retains active staff access to draft offerings');
select t.is('memberCourseA',
  $$select count(*) from public.get_my_offering_membership(t.offering('a'))$$,
  0::bigint, 'a participant has no preflight membership in a draft offering');
select t.is('owner',
  $$select count(*)::bigint from jsonb_array_elements(public.list_my_offerings()->'offerings') as offering
  where offering->>'offering_key' = (t.offering_row('a')).offering_key$$,
  1::bigint, 'an active owner sees their draft offering');
update public.offerings set status = 'published' where id = t.offering_id('a');

select t.is('owner',
  $$select count(*)::bigint from public.list_offering_roster(t.offering('a'))$$,
  (select count(*)::bigint from public.offering_memberships where offering_id = t.offering_id('a')),
  'an active owner sees exactly the memberships of their own roster');
select t.is('owner',
  $$select jsonb_array_length(public.list_my_offerings()->'inactive_memberships')$$, 0,
  'an active owner has no inactive memberships');

select t.is('memberCourseA',
  $$select offering_key from public.get_my_offering_membership(t.offering('a'))$$,
  (t.offering_row('a')).offering_key,
  'the narrow preflight returns the selected active participant membership');
select t.is('memberCourseA',
  $$select array_agg(key order by key) from public.get_my_offering_membership(t.offering('a')) as membership,
  lateral jsonb_object_keys(to_jsonb(membership)) as key$$,
  array['offering_key', 'track_key', 'track_release_id']::text[],
  'the preflight exposes only offering identifiers, not roster or inactive membership state');
select t.is('memberCourseA',
  $$select count(*) from public.get_my_offering_membership('unknown-course-unknown-offering')$$,
  0::bigint, 'the preflight returns no membership for an unknown offering');
select t.is('memberCourseA',
  $$select count(*)::bigint from jsonb_array_elements(public.list_my_offerings()->'offerings') as offering
  where offering->>'offering_key' = (t.offering_row('a')).offering_key$$,
  1::bigint, 'an active participant sees their published offering');
select t.is('memberCourseA',
  $$select jsonb_array_length(public.list_my_offerings()->'inactive_memberships')$$, 0,
  'an active participant has no inactive memberships');

select t.is('memberCourseB',
  $$select count(*) from public.get_my_offering_membership(t.offering('a'))$$,
  0::bigint, 'the preflight rejects a membership in a different offering');
select t.is('memberCourseB',
  $$select track_release_id from public.get_my_offering_membership(t.ref('archived_route'))$$,
  t.release_id('a'), 'the preflight retains archived membership and its release identity');
select t.is('memberCourseB',
  $$select count(*)::bigint from jsonb_array_elements(public.list_my_offerings()->'offerings') as offering
  where offering->>'offering_key' = (t.offering_row('a')).offering_key$$,
  0::bigint, 'a member of another offering cannot see this offering');
select t.denied('memberCourseB',
  $$select * from public.list_offering_roster(t.offering('a'))$$,
  'PT404', 'offering_not_found', 'an unrelated authenticated user cannot inspect a offering roster');
select t.is('memberCourseB',
  $$select count(*)::bigint from jsonb_array_elements(public.list_my_offerings()->'offerings') as offering
  where offering->>'offering_key' = 'archived-offering'
    and offering->>'track_release_id' = t.release_id('a')::text$$,
  1::bigint, 'a member retains access to an archived offering at its retained release');

select t.is('staff',
  $$select count(*)::bigint from public.list_offering_roster(t.offering('a'))$$,
  (select count(*)::bigint from public.offering_memberships where offering_id = t.offering_id('a')),
  'an active staff member sees their offering roster profiles');
select t.is('staff',
  $$select count(*) from public.list_offering_access_requests(t.offering('a'), 'pending', null)$$,
  (select count(*) from private.offering_access_requests where offering_id = t.offering_id('a') and status = 'pending'),
  'an active staff member can administer the offering access-request queue');
select t.is('staff',
  $$select public.set_offering_enrollment_mode(
    t.offering('a'),
    (
      select request_args.enrollment_mode
      from jsonb_to_record('{"enrollment_mode":"approval_required"}'::jsonb)
        as request_args(enrollment_mode public.offering_enrollment_mode)
    )
  )::text$$,
  'approval_required'::text,
  'an authenticated staff member can pass JSON-decoded enrollment mode to the RPC');

-- A suspended staff member loses the offering in the member API.
select t.act('ainigma_maintenance',
  $$select private.transition_offering_membership(
    t.offering_id('a'), t.profile('staff'), 'staff', 'suspended', t.profile('owner'), 'test suspension'
  )$$);
select t.is('staff',
  $$select count(*)::bigint from jsonb_array_elements(public.list_my_offerings()->'offerings') as offering
  where offering->>'offering_key' = (t.offering_row('a')).offering_key$$,
  0::bigint, 'a suspended staff member loses access to that offering');
select t.is('staff',
  $$select count(*) from public.get_my_offering_membership(t.offering('a'))$$,
  0::bigint, 'the preflight rejects suspended membership');
select t.is('staff',
  $$select count(*)::bigint
  from jsonb_array_elements(public.list_my_offerings()->'inactive_memberships') as membership
  where membership->>'membership_status' = 'suspended'$$,
  1::bigint, 'a suspended staff member sees their inactive membership status');
select t.denied('staff',
  $$select * from public.list_offering_roster(t.offering('a'))$$,
  'PT404', null, 'a suspended staff member loses roster profile access');
select t.denied('authenticated_without_subject',
  $$select * from public.get_my_offering_membership('unknown-course-unknown-offering')$$, 'PT401',
  'authentication_required', 'the preflight verifies identity even when the offering does not exist');

select * from extensions.finish();
rollback;
