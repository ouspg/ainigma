begin;
\ir fixtures/toolkit.sql
\ir fixtures/teaching.sql

select extensions.plan(43);

-- These are database contract tests. A GitHub organization snapshot is not
-- stored locally, so the trusted confirmation RPC represents the worker's
-- observation of an active GitHub member. Direct assertions run as the local
-- test connection; provider RPCs remain security-definer functions.

-- A GitHub member without an access request must not be enrolled.
select extensions.throws_ok(
  $$select private.confirm_external_offering_access(
    t.offering_id('a'), t.profile('emptyParticipant'), (t.external_group('a')).external_group_id,
    (t.external_group('a')).external_group_handle, null, t.external_user_id('emptyParticipant'),
    t.external_user_name('emptyParticipant')
  )$$,
  'P0002', 'external_access_not_started',
  'organization membership alone cannot create offering access');
select t.row_count('public.offering_memberships',
  jsonb_build_object('profile_id', t.profile('emptyParticipant'), 'offering_id', t.offering_id('a')), 0,
  'a member without an access request has no local offering membership');
select extensions.is(
  (select count(*)::bigint
  from private.list_external_offering_access_to_reconcile() access_row
  where access_row.profile_id = t.profile('emptyParticipant')
    and access_row.offering_id = t.offering_id('a')),
  0::bigint, 'a member without an access request is not returned for reconciliation');

-- A pending request creates neither external access nor local membership.

select extensions.throws_ok(
  $$select private.record_external_offering_access_invitation(
    t.offering_id('a'), t.profile('pendingParticipant'), 'external_user_id',
    t.external_user_id('pendingParticipant'), '99000004'
  )$$,
  'P0002', 'external_access_not_started',
  'a pending request cannot start external invitation provisioning');
select t.row_count('private.external_offering_access',
  jsonb_build_object('profile_id', t.profile('pendingParticipant'), 'offering_id', t.offering_id('a')), 0,
  'a pending request has no external access record');
select t.row_count('public.offering_memberships',
  jsonb_build_object('profile_id', t.profile('pendingParticipant'), 'offering_id', t.offering_id('a')), 0,
  'a pending request has no local membership');

-- Approval for a non-member starts invitation provisioning, but does not
-- activate local access yet. The empty participant is the non-member fixture.

select t.act('emptyParticipant',
  $$select public.request_offering_access(t.offering('a'), 'external platform test')$$);
select t.is('owner',
  $$select public.approve_offering_access_requests(t.offering('a'))$$, 2,
  'the owner approves both pending requests');
select extensions.is(
  (select count(*)::bigint
  from private.list_external_offering_access_to_reconcile() access_row
  where access_row.profile_id = t.profile('pendingParticipant')
    and access_row.offering_id = t.offering_id('a')
    and access_row.state = 'not_started'),
  1::bigint, 'an approved request without an invitation is returned for reconciliation');
select private.record_external_offering_access_invitation(
  t.offering_id('a'),
  t.profile('emptyParticipant'),
  'external_user_id',
  t.external_user_id('emptyParticipant'),
  '99000003'
);
select extensions.is(
  (select state::text from private.external_offering_access access_row
  where access_row.profile_id = t.profile('emptyParticipant')
    and access_row.offering_id = t.offering_id('a')),
  'invitation_pending', 'the non-member invitation workflow starts after approval');
select extensions.throws_ok(
  $$select private.confirm_external_offering_access(
    t.offering_id('a'), t.profile('emptyParticipant'), (t.external_group('a')).external_group_id,
    (t.external_group('a')).external_group_handle, null, t.external_user_id('emptyParticipant'),
    t.external_user_name('emptyParticipant')
  )$$,
  '42501', 'external_invitation_mismatch',
  'an invitation-backed access row cannot be confirmed without its invitation ID');

select t.remember('pending_request_id',
  (
    select request_row.id::text
    from private.offering_access_requests request_row
    where request_row.requester_profile_id = t.profile('pendingParticipant')
      and request_row.offering_id = t.offering_id('a')
  ));
select t.is('owner',
  $$select public.approve_offering_access_requests(t.offering('a'), array[t.id('pending_request_id')])$$,
  0, 'already approved requests are not approved twice');

-- Approval for an existing organization member can confirm access without an
-- invitation identifier. The seeded pending participant represents that member.

select private.confirm_external_offering_access(
  t.offering_id('a'),
  t.profile('pendingParticipant'),
  (t.external_group('a')).external_group_id,
  (t.external_group('a')).external_group_handle,
  null,
  t.external_user_id('pendingParticipant'),
  t.external_user_name('pendingParticipant')
);
select extensions.is(
  (select state::text from private.external_offering_access access_row
  where access_row.profile_id = t.profile('pendingParticipant')
    and access_row.offering_id = t.offering_id('a')),
  'active', 'an existing organization member can be confirmed after approval');
select extensions.throws_ok(
  $$select private.confirm_external_offering_access(
    t.offering_id('a'), t.profile('pendingParticipant'), (t.external_group('a')).external_group_id,
    (t.external_group('a')).external_group_handle, '99000004', t.external_user_id('pendingParticipant'),
    t.external_user_name('pendingParticipant')
  )$$,
  '42501', 'external_invitation_mismatch',
  'an existing-member access row cannot be confirmed with a fabricated invitation ID');
select extensions.ok(
  (select external_invitation_id is null from private.external_offering_access access_row
  where access_row.profile_id = t.profile('pendingParticipant')
    and access_row.offering_id = t.offering_id('a')),
  'an existing organization member has no invitation identifier');
select extensions.is(
  (select jsonb_build_object('status', membership.status::text, 'created_from_access_request_id', membership.created_from_access_request_id)
  from public.offering_memberships membership
  where membership.profile_id = t.profile('pendingParticipant')
    and membership.offering_id = t.offering_id('a')),
  jsonb_build_object('status', 'active', 'created_from_access_request_id', (select access_row.access_request_id
   from private.external_offering_access access_row
   where access_row.profile_id = t.profile('pendingParticipant')
     and access_row.offering_id = t.offering_id('a'))),
  'existing organization membership creates local offering membership; the local membership records its approved access request');
select extensions.is(
  (select count(*)::integer
  from public.offering_memberships membership
  join private.external_offering_access access_row
    on access_row.offering_id = membership.offering_id
   and access_row.profile_id = membership.profile_id
  join private.offering_access_requests request_row
    on request_row.id = access_row.access_request_id
  where membership.offering_id = t.offering_id('a')
    and membership.profile_id = access_row.profile_id
    and membership.status = 'active'
    and access_row.state = 'active'
    and request_row.status <> 'approved'),
  0, 'every externally activated membership has an approved access request');
select private.confirm_external_offering_access(
  t.offering_id('a'),
  t.profile('pendingParticipant'),
  (t.external_group('a')).external_group_id,
  (t.external_group('a')).external_group_handle,
  null,
  t.external_user_id('pendingParticipant'),
  t.external_user_name('pendingParticipant')
);
select t.row_count('public.offering_memberships',
  jsonb_build_object('profile_id', t.profile('pendingParticipant'), 'offering_id', t.offering_id('a')), 1,
  'repeated confirmation does not create a duplicate membership');
select t.row_count('private.offering_membership_events',
  jsonb_build_object('profile_id', t.profile('pendingParticipant'), 'offering_id', t.offering_id('a'), 'event_kind', 'created', 'new_role', 'participant', 'new_status', 'active'),
  1, 'repeated confirmation does not create a duplicate membership event');

-- A rejected request never creates external access or local membership.

select t.is('memberCourseB',
  $$select (public.request_offering_access(t.offering('a'), 'rejection test') ->> 'state')$$,
  'pending', 'a participant can submit a request that will be rejected');
select t.is('owner',
  $$select public.reject_offering_access_requests(t.offering('a'))$$, 1,
  'the owner can reject a pending request');
select extensions.is(
  (select status::text from private.offering_access_requests request_row
  where request_row.requester_profile_id = t.profile('memberCourseB')
    and request_row.offering_id = t.offering_id('a')),
  'rejected', 'the request remains rejected');
select t.row_count('private.external_offering_access',
  jsonb_build_object('profile_id', t.profile('memberCourseB'), 'offering_id', t.offering_id('a')), 0,
  'a rejected request has no external access');
select t.row_count('public.offering_memberships',
  jsonb_build_object('profile_id', t.profile('memberCourseB'), 'offering_id', t.offering_id('a')), 0,
  'a rejected request has no local membership');

-- Three consecutive complete snapshots without the member revoke access.
select extensions.is(
  private.record_external_offering_access_membership_absence(
    t.offering_id('a'),
    t.profile('pendingParticipant')
  ),
  false, 'one missing organization snapshot does not revoke access');
select private.confirm_external_offering_access(
  t.offering_id('a'),
  t.profile('pendingParticipant'),
  (t.external_group('a')).external_group_id,
  (t.external_group('a')).external_group_handle,
  null,
  t.external_user_id('pendingParticipant'),
  t.external_user_name('pendingParticipant')
);
select extensions.is(
  (select consecutive_membership_absences::integer
  from private.external_offering_access access_row
  where access_row.profile_id = t.profile('pendingParticipant')
    and access_row.offering_id = t.offering_id('a')),
  0, 'a confirmed member reappearing resets the absence counter');
select extensions.is(
  private.record_external_offering_access_membership_absence(
    t.offering_id('a'),
    t.profile('pendingParticipant')
  ),
  false, 'one missing snapshot after reappearance does not revoke access');
select extensions.is(
  private.record_external_offering_access_membership_absence(
    t.offering_id('a'),
    t.profile('pendingParticipant')
  ),
  false, 'two missing snapshots after reappearance do not revoke access');
select extensions.is(
  private.record_external_offering_access_membership_absence(
    t.offering_id('a'),
    t.profile('pendingParticipant')
  ),
  true, 'the configured third absence after reappearance revokes access');
select extensions.is(
  (select state::text from private.external_offering_access access_row
  where access_row.profile_id = t.profile('pendingParticipant')
    and access_row.offering_id = t.offering_id('a')),
  'revoked', 'external access is revoked after the absence threshold');
select extensions.is(
  (select status::text from public.offering_memberships membership
  where membership.profile_id = t.profile('pendingParticipant')
    and membership.offering_id = t.offering_id('a')),
  'revoked', 'local offering membership is revoked with external access');

-- First-party SSO can use the same request/approval boundary without requiring
-- a second organization membership check. The configured provider remains
-- available for optional repository provisioning.
update public.offerings
set membership_verification = 'approval_only'
where offering_key = (t.offering_row('b')).offering_key;
select t.is('emptyParticipant',
  $$select (public.request_offering_access(t.offering('b'), 'direct SSO request')->>'state')$$,
  'pending', 'approval-only access still requires an access request');
select t.row_count('private.external_offering_access',
  jsonb_build_object('profile_id', t.profile('emptyParticipant'), 'offering_id', t.offering_id('b')), 0,
  'approval-only requests do not create external access records');
select t.is('owner',
  $$select public.approve_offering_access_requests(t.offering('b'))$$, 1,
  'owner approval activates an approval-only participant');
select extensions.is(
  (select jsonb_build_object('status', status::text, 'created_from_access_request_id', membership.created_from_access_request_id)
  from public.offering_memberships membership
  where membership.profile_id = t.profile('emptyParticipant')
    and membership.offering_id = t.offering_id('b')),
  jsonb_build_object('status', 'active', 'created_from_access_request_id', (select request_row.id
   from private.offering_access_requests request_row
   where request_row.requester_profile_id = t.profile('emptyParticipant')
     and request_row.offering_id = t.offering_id('b'))),
  'approval-only access creates local offering membership; approval-only membership records its approved request');
select extensions.throws_ok(
  $$select private.record_external_offering_access_invitation(
    t.offering_id('b'), t.profile('emptyParticipant'), 'external_user_id',
    t.external_user_id('emptyParticipant'), '99100003'
  )$$,
  '55000', 'external_access_not_required',
  'external invitations cannot bypass approval-only offering access');
select t.is('emptyParticipant',
  $$select (public.request_my_offering_repository(t.offering('b'))->>'state')$$, 'queued',
  'an approval-only participant can request a repository');

-- A stale external-access row must not become the identity source for an
-- approval-only repository. The profile identifier remains authoritative.
insert into private.external_offering_access (
  offering_id,
  profile_id,
  access_request_id,
  external_group_id,
  external_group_handle,
  external_user_id,
  external_user_handle,
  state,
  accepted_at,
  last_checked_at
)
select
  offering.id,
  request_row.requester_profile_id,
  request_row.id,
  organization.external_group_id,
  organization.external_group_handle,
  'stale-external-id',
  'stale-external-handle',
  'active',
  clock_timestamp(),
  clock_timestamp()
from public.offerings as offering
join private.track_external_groups as organization
  on organization.track_key = offering.track_key
join private.offering_access_requests as request_row
  on request_row.offering_id = offering.id
where offering.offering_key = (t.offering_row('b')).offering_key
  and request_row.requester_profile_id = t.profile('emptyParticipant')
  and request_row.status = 'approved';
select extensions.is(
  (select count(*)::bigint
  from private.list_external_offering_access_to_reconcile() access_row
  where access_row.offering_id = t.offering_id('b')),
  0::bigint, 'a stale access row cannot re-enable external reconciliation for approval-only access');
select extensions.is(
  (
    select count(*)::bigint
    from private.claim_offering_repository_provisioning(
      1,
      t.offering_id('b'),
      t.profile('emptyParticipant'),
      'forgejo'
    )
  ),
  0::bigint, 'a repository worker does not claim jobs for another provider');
select extensions.is(
  (select external_user_handle || ':' || external_user_id
  from private.claim_offering_repository_provisioning(
    1,
    t.offering_id('b'),
    t.profile('emptyParticipant'))),
  lower(t.external_user_name('emptyParticipant')) || ':' || t.external_user_id('emptyParticipant'),
  'approval-only repository provisioning ignores a stale external access identity');
select extensions.is(
  (select repository_name
  from private.offering_repository_provisioning repository
  where repository.profile_id = t.profile('emptyParticipant')
    and repository.offering_id = t.offering_id('b')),
  'submissions-test-course-b-local-' || lower(t.external_user_name('emptyParticipant')),
  'approval-only repository claims keep deterministic repository naming');

-- Allowlist auto-approval still creates the request first, then activates the
-- local membership without consulting the external provider.
update public.offerings
set enrollment_mode = 'allowlist_auto'
where offering_key = (t.offering_row('b')).offering_key;
insert into private.offering_roster_allowlist (
  offering_id,
  identifier_kind,
  identifier_issuer,
  identifier_scheme_version,
  normalized_identifier_value,
  source,
  imported_by
)
select
  t.offering_id('b'),
  identifier.kind,
  identifier.issuer,
  identifier.scheme_version,
  identifier.normalized_value,
  'direct-sso-test',
  t.profile('owner')
from private.profile_identifiers identifier
where identifier.profile_id = t.profile('pendingParticipant')
  and identifier.kind = 'email'
  and identifier.revoked_at is null;
select t.is('pendingParticipant',
  $$select (public.request_offering_access(t.offering('b'), 'allowlist direct SSO request')->>'state')$$,
  'active', 'allowlisted approval-only access activates immediately after the request');
select t.row_count('private.external_offering_access',
  jsonb_build_object('profile_id', t.profile('pendingParticipant'), 'offering_id', t.offering_id('b')), 0,
  'allowlisted approval-only access has no external access record');
select extensions.is(
  (select request_row.decision_source
  from private.offering_access_requests request_row
  where request_row.requester_profile_id = t.profile('pendingParticipant')
    and request_row.offering_id = t.offering_id('b')
  order by request_row.requested_at desc
  limit 1),
  'allowlist', 'allowlist auto-approval remains recorded on the request');

select * from extensions.finish();
rollback;