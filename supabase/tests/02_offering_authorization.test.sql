begin;
\ir fixtures/toolkit.sql

select extensions.plan(52);

-- Offering authorization on the world's offering A: its owner, instructor and
-- participant, and memberCourseB as a member of another offering. Expectations that
-- depend on how large the world is are read from the tables, not hard-coded.

select extensions.ok(
  exists (
    select 1
    from pg_constraint
    where conrelid = 'public.offering_memberships'::regclass
      and conname = 'offering_memberships_owner_status_check'
  ),
  'owner memberships must remain active');
select extensions.ok(
  to_regclass('public.offering_memberships_one_active_owner_uidx') is not null,
  'each offering has at most one active owner');

-- The provider adapter key is opaque: a non-GitHub provider and its own
-- identity namespace are stored as given, apart from the repository template.
savepoint provider_identity;
update private.track_external_groups
set provider_kind = 'forgejo', provider_issuer = 'https://forgejo.example.test'
where track_key = (t.offering_row('a')).definition_key;
select extensions.is(
  (select jsonb_build_object('provider_kind', provider_kind::text, 'provider_issuer', provider_issuer::text)
  from private.track_external_groups
  where track_key = (t.offering_row('a')).definition_key),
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

-- One track may run several offerings. The compiler advances every
-- open offering to a new release and leaves an archived one where it branched.
select t.act('ainigma_maintenance',
  $$select private.branch_offering(
    'archived-offering', t.release_id('a'), 'A-ARCHIVE', t.profile('memberCourseB'),
    null, null, null, 'approval_only'
  )$$);
select t.remember('archived_route', (t.offering_row('a')).definition_key || '-archived-offering');
select t.row_count('public.offerings',
  jsonb_build_object('track_key', (t.offering_row('a')).definition_key), 2,
  'multiple offerings may share one authored track');
select t.row_count('public.offerings',
  jsonb_build_object('offering_key', 'archived-offering', 'membership_verification', 'approval_only'), 1,
  'branching an offering can select approval-only membership verification');
update public.offerings set status = 'archived' where offering_key = 'archived-offering';
select t.remember('next_release_id',
  t.value('ainigma_maintenance', $$select private.register_track_release(
      (t.offering_row('a')).definition_key, repeat('3', 40), repeat('3', 64), 'test:course-a:release-2'
    )::text$$));
select extensions.is(
  t.value('ainigma_maintenance',
    $$select private.advance_open_offerings_to_release(t.id('next_release_id'))::text$$)::integer,
  1, 'the compiler advances only the open offering of a track');
select t.row_count('public.offerings',
  jsonb_build_object('id', t.offering_id('a'), 'track_release_id', t.id('next_release_id')), 1,
  'an open offering follows the newly published definition release');
select t.row_count('public.offerings',
  jsonb_build_object('offering_key', 'archived-offering', 'track_release_id', t.release_id('a')), 1,
  'an archived offering retains the release from which it branched');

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
select t.act('owner', $$select * from public.update_my_profile('Offering Owner')$$);
select t.is('owner',
  $$select display_name from public.get_my_profile()$$, 'Offering Owner'::text,
  'a user updates their own display name');
select t.is('owner',
  $$select to_regprocedure('public.update_my_profile(uuid,text)') is null$$, true,
  'the profile RPC has no target profile argument');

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
select t.is('memberCourseA',
  $$select count(*)::bigint from public.get_my_profile()$$, 1::bigint,
  'a participant receives only their own profile');
select t.act('memberCourseA', $$select * from public.update_my_profile('Offering Participant')$$);
select t.is('memberCourseA',
  $$select display_name from public.get_my_profile()$$, 'Offering Participant'::text,
  'a participant updates their own display name');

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

select t.is('instructor',
  $$select count(*)::bigint from public.list_offering_roster(t.offering('a'))$$,
  (select count(*)::bigint from public.offering_memberships where offering_id = t.offering_id('a')),
  'an active instructor sees their offering roster profiles');
select t.is('instructor',
  $$select count(*) from public.list_offering_access_requests(t.offering('a'), 'pending', null)$$,
  (select count(*) from private.offering_access_requests where offering_id = t.offering_id('a') and status = 'pending'),
  'an active instructor can administer the offering access-request queue');
select t.is('instructor',
  $$select public.set_offering_enrollment_mode(
    t.offering('a'),
    (
      select request_args.enrollment_mode
      from jsonb_to_record('{"enrollment_mode":"approval_required"}'::jsonb)
        as request_args(enrollment_mode public.offering_enrollment_mode)
    )
  )::text$$,
  'approval_required'::text,
  'an authenticated instructor can pass JSON-decoded enrollment mode to the RPC');

-- Staff membership changes, each recorded once in the audit history.
select t.remember('events_before',
  (select count(*)::text from private.offering_membership_events where offering_id = t.offering_id('a')));
select t.act('ainigma_maintenance',
  $$select private.transition_offering_membership(
    t.offering_id('a'), t.profile('instructor'), 'instructor', 'suspended', t.profile('owner'), 'test suspension'
  )$$);
select t.is('instructor',
  $$select count(*)::bigint from jsonb_array_elements(public.list_my_offerings()->'offerings') as offering
  where offering->>'offering_key' = (t.offering_row('a')).offering_key$$,
  0::bigint, 'a suspended instructor loses access to that offering');
select t.is('instructor',
  $$select count(*) from public.get_my_offering_membership(t.offering('a'))$$,
  0::bigint, 'the preflight rejects suspended membership');
select t.is('instructor',
  $$select count(*)::bigint
  from jsonb_array_elements(public.list_my_offerings()->'inactive_memberships') as membership
  where membership->>'membership_status' = 'suspended'$$,
  1::bigint, 'a suspended instructor sees their inactive membership status');
select t.denied('instructor',
  $$select * from public.list_offering_roster(t.offering('a'))$$,
  'PT404', null, 'a suspended instructor loses roster profile access');
select t.denied('ainigma_maintenance',
  $$select private.transition_offering_membership(
    t.offering_id('a'), t.profile('owner'), 'instructor', 'active', t.profile('owner'),
    'invalid final-owner demotion'
  )$$,
  '55000', null, 'the final active owner cannot be demoted');
select t.denied('ainigma_maintenance',
  $$select private.add_offering_membership(
    t.offering_id('a'), t.profile('memberCourseB'), 'owner', t.profile('owner'),
    'direct owner creation is not allowed'
  )$$,
  '55000', null, 'owner membership creation requires the ownership transfer function');
select t.act('ainigma_maintenance',
  $$select private.transition_offering_membership(
    t.offering_id('a'), t.profile('instructor'), 'instructor', 'active', t.profile('owner'),
    'reactivate instructor for ownership transfer'
  )$$);
select t.act('ainigma_maintenance',
  $$select private.transfer_offering_ownership(
    t.offering_id('a'), t.profile('instructor'), t.profile('owner'), 'test ownership transfer'
  )$$);
select t.denied('ainigma_maintenance',
  $$select private.transition_offering_membership(
    t.offering_id('a'), t.profile('instructor'), 'participant', 'active', t.profile('owner'),
    'instructor cannot administer staff'
  )$$,
  '42501', null, 'an instructor cannot administer staff memberships');
select t.denied('ainigma_maintenance',
  $$select private.transfer_offering_ownership(
    t.offering_id('a'), t.profile('owner'), t.profile('owner'), 'invalid transfer actor'
  )$$,
  '42501', null, 'the former owner cannot transfer ownership after demotion');
select t.row_count('public.offering_memberships',
  jsonb_build_object('offering_id', t.offering_id('a'), 'role', 'owner', 'status', 'active'), 1,
  'ownership transfer leaves one active owner');
select t.row_count('public.offering_memberships',
  jsonb_build_object('offering_id', t.offering_id('a'), 'profile_id', t.profile('owner'), 'role', 'instructor'), 1,
  'ownership transfer demotes the previous owner to instructor');
select t.row_count('public.offering_memberships',
  jsonb_build_object('offering_id', t.offering_id('a'), 'profile_id', t.profile('instructor'), 'role', 'owner'), 1,
  'ownership transfer promotes the selected instructor to owner');
select extensions.is(
  (select count(*)::integer from private.offering_membership_events where offering_id = t.offering_id('a')),
  t.ref('events_before')::integer + 4,
  'suspension, reactivation and both sides of the transfer append one audit event each');
select extensions.throws_ok(
  $$update private.offering_membership_events set reason = 'tampered'$$, '55000', null,
  'membership audit events are immutable');

-- The event kind is derived from the previous state, never written.
select extensions.is(
  (select array_agg(event_row.event_kind::text order by event_row.id)
  from private.offering_membership_events as event_row
  where event_row.offering_id = t.offering_id('a') and event_row.profile_id = t.profile('revokedParticipant')),
  array['created', 'transitioned'],
  'a membership''s first event is its creation and later ones are transitions');
select extensions.throws_ok(
  $$insert into private.offering_membership_events (offering_id, profile_id, event_kind, new_role, new_status, reason)
  values (t.offering_id('a'), t.profile('memberCourseA'), 'transitioned', 'participant', 'active', 'forged kind')$$,
  '428C9', null, 'nobody can write a membership event kind');
select extensions.throws_ok(
  $$insert into private.offering_membership_events (offering_id, profile_id, previous_role, new_role, new_status, reason)
  values (t.offering_id('a'), t.profile('memberCourseA'), 'participant', 'participant', 'active', 'half a previous state')$$,
  '23514', null, 'a previous role and status are recorded together');

-- Every participant-access check reads one definition of an active participant.
select t.row_count('private.active_participants',
  jsonb_build_object('offering_id', t.offering_id('a'), 'profile_id', t.profile('memberCourseA')), 1,
  'an active participant membership counts as an active participant');
select extensions.is(
  (select count(*)::integer from private.active_participants
  where offering_id = t.offering_id('a')
    and profile_id = any (array[t.profile('revokedParticipant'), t.profile('suspendedParticipant'), t.profile('owner')])),
  0, 'revoked, suspended and staff memberships are not active participants');
select extensions.throws_ok(
  $$update private.track_releases set artifact_ref = 'tampered'$$, '55000', null,
  'track releases are immutable');
select t.denied('authenticated_without_subject',
  $$select * from public.get_my_offering_membership('unknown-course-unknown-offering')$$, 'PT401',
  'authentication_required', 'the preflight verifies identity even when the offering does not exist');

select * from extensions.finish();
rollback;
