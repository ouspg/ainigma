begin;
\ir fixtures/toolkit.sql

select extensions.plan(30);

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

-- A track is registered once; releases, task definitions and offerings need it.
select extensions.lives_ok(
  $$select private.register_track((t.offering_row('a')).definition_key)$$,
  'registering an existing track again is a no-op');
select extensions.throws_ok(
  $$select private.register_track('')$$, 'PT400', 'track_key_required',
  'a track needs a key');
select extensions.throws_ok(
  $$update private.tracks set track_key = track_key$$, '55000', null,
  'registered tracks are immutable');
select extensions.throws_ok(
  $$insert into private.track_releases (track_key, source_commit_sha, track_release_digest, artifact_ref)
  values ('unregistered-track', repeat('4', 40), repeat('4', 64), 'test:unregistered')$$,
  '23503', null, 'a release needs a registered track');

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

-- People read and rename only their own profile.
select t.act('owner', $$select * from public.update_my_profile('Offering Owner')$$);
select t.is('owner',
  $$select display_name from public.get_my_profile()$$, 'Offering Owner'::text,
  'a user updates their own display name');
select t.is('owner',
  $$select to_regprocedure('public.update_my_profile(uuid,text)') is null$$, true,
  'the profile RPC has no target profile argument');
select t.is('memberCourseA',
  $$select count(*)::bigint from public.get_my_profile()$$, 1::bigint,
  'a participant receives only their own profile');
select t.act('memberCourseA', $$select * from public.update_my_profile('Offering Participant')$$);
select t.is('memberCourseA',
  $$select display_name from public.get_my_profile()$$, 'Offering Participant'::text,
  'a participant updates their own display name');

-- Staff membership changes, each recorded once in the audit history.
select t.remember('events_before',
  (select count(*)::text from private.offering_membership_events where offering_id = t.offering_id('a')));
select t.act('ainigma_maintenance',
  $$select private.transition_offering_membership(
    t.offering_id('a'), t.profile('instructor'), 'instructor', 'suspended', t.profile('owner'), 'test suspension'
  )$$);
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

select * from extensions.finish();
rollback;
