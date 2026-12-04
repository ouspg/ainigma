-- @generated from supabase/seeds/teaching.template.sql and supabase/dev-personas.json; do not edit manually.
-- Development-only seed for the teaching module, loaded after core.sql in
-- Ainigma's project: GitHub groups, announcements and pending access requests.
-- The persona payload is generated from dev-personas.json.

grant ainigma_maintenance to postgres;

select set_config(
  'ainigma_seed.personas',
  $ainigma_fixture$
[
  {
    "key": "emptyParticipant",
    "label": "Empty participant",
    "description": "Signed in with no course membership or access request.",
    "email": "empty-learner@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000003",
    "identityId": "51000000-0000-0000-0000-000000000003",
    "providerId": "90000003",
    "profileLabel": "Empty Participant",
    "memberships": []
  },
  {
    "key": "pendingParticipant",
    "label": "Pending participant",
    "description": "Has requested access to test course A.",
    "email": "pending-learner@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000004",
    "identityId": "51000000-0000-0000-0000-000000000004",
    "providerId": "90000004",
    "profileLabel": "Pending Participant",
    "memberships": [],
    "accessRequests": [
      {
        "offeringKey": "test-course-a-local",
        "reason": "development seed pending request"
      }
    ]
  },
  {
    "key": "memberCourseA",
    "label": "Member · course A",
    "description": "Has active participant access to test course A only.",
    "email": "learner-a@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000002",
    "identityId": "51000000-0000-0000-0000-000000000002",
    "providerId": "90000002",
    "profileLabel": "Ainoa · Course A",
    "memberships": [
      {
        "offeringKey": "test-course-a-local",
        "role": "participant"
      }
    ]
  },
  {
    "key": "memberCourseB",
    "label": "Member · course B",
    "description": "Has active participant access to test course B only.",
    "email": "learner-b@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000006",
    "identityId": "51000000-0000-0000-0000-000000000006",
    "providerId": "90000006",
    "profileLabel": "Ainoa · Course B",
    "memberships": [
      {
        "offeringKey": "test-course-b-local",
        "role": "participant"
      }
    ]
  },
  {
    "key": "multiCourseParticipant",
    "label": "Multi-course participant",
    "description": "Has active participant access to multiple seeded courses, including hardware security.",
    "email": "learner-multi@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000007",
    "identityId": "51000000-0000-0000-0000-000000000007",
    "providerId": "90000007",
    "profileLabel": "Ainoa · Multiple Courses",
    "memberships": [
      {
        "offeringKey": "test-course-a-local",
        "role": "participant"
      },
      {
        "offeringKey": "test-course-b-local",
        "role": "participant"
      }
    ],
    "courseSeedMemberships": [
      {
        "offeringKey": "local",
        "role": "participant"
      }
    ]
  },
  {
    "key": "instructor",
    "label": "Instructor",
    "description": "Has instructor access to test course A.",
    "email": "instructor@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000005",
    "identityId": "51000000-0000-0000-0000-000000000005",
    "providerId": "90000005",
    "profileLabel": "Course Instructor",
    "memberships": [
      {
        "offeringKey": "test-course-a-local",
        "role": "instructor"
      }
    ],
    "courseSeedMemberships": [
      {
        "offeringKey": "local",
        "role": "instructor"
      }
    ]
  },
  {
    "key": "owner",
    "label": "Course owner",
    "description": "Owns the seeded test courses and can review requests.",
    "email": "owner@local.ainigma",
    "userId": "50000000-0000-0000-0000-000000000001",
    "identityId": "51000000-0000-0000-0000-000000000001",
    "providerId": "90000001",
    "profileLabel": "Course Owner",
    "memberships": []
  }
]
$ainigma_fixture$,
  false
);

insert into private.track_external_groups (
  track_key,
  provider_kind,
  provider_issuer,
  external_group_id,
  external_group_handle,
  repository_template_owner,
  repository_template_name
)
values
  ('test-course-a', 'github', 'github', '88000101', 'ainigma-dev-course-a-org', 'ainigma-course-templates', 'course-submission-template'),
  ('test-course-b', 'github', 'github', '88000102', 'ainigma-dev-course-b-org', 'ainigma-course-templates', 'course-submission-template');

-- software-hardware-security is intentionally not configured here. Use
-- `ainigma offering create` to configure its real provider target and owner.

insert into private.offering_announcements (
  id,
  offering_id,
  announcement_key,
  title,
  published_at
)
select
  announcement.id,
  offering.id,
  announcement.announcement_key,
  announcement.title,
  announcement.published_at
from (
  values
    (
      '53000000-0000-4000-8000-000000000001'::uuid,
      'test-course-a-local',
      'lab-maintenance',
      'Lab environment maintenance on Tuesday',
      '2026-08-24 13:00:00+03'::timestamptz
    ),
    (
      '53000000-0000-4000-8000-000000000002'::uuid,
      'test-course-a-local',
      'office-hours',
      'This week''s office hours move to TS135',
      '2026-08-23 12:00:00+03'::timestamptz
    )
) as announcement(id, offering_key, announcement_key, title, published_at)
join public.offerings as offering on offering.offering_key = announcement.offering_key;

-- Resolve offerings and profiles here; the maintenance role below may not read them.
with requests as (
  select
    row_number() over (order by persona ->> 'key', request ->> 'offeringKey') as request_number,
    (persona ->> 'userId')::uuid as user_id,
    request ->> 'offeringKey' as offering_key,
    request ->> 'reason' as reason
  from jsonb_array_elements(current_setting('ainigma_seed.personas')::jsonb) as people(persona)
  cross join lateral jsonb_array_elements(coalesce(persona -> 'accessRequests', '[]'::jsonb)) as access(request)
)
select set_config(
  'ainigma_seed.access_requests',
  coalesce(
    (
      select jsonb_agg(jsonb_build_object(
        'id', '52000000-0000-0000-0000-' || lpad(requests.request_number::text, 12, '0'),
        'offeringId', offering.id,
        'profileId', link.profile_id,
        'reason', requests.reason
      ))::text
      from requests
      join public.offerings as offering on offering.offering_key = requests.offering_key
      join private.auth_user_links as link on link.auth_user_id = requests.user_id
    ),
    '[]'
  ),
  false
);

set role ainigma_maintenance;

insert into private.offering_access_requests (
  id,
  offering_id,
  requester_profile_id,
  reason,
  status,
  decision_source
)
select
  (request ->> 'id')::uuid,
  (request ->> 'offeringId')::uuid,
  (request ->> 'profileId')::uuid,
  request ->> 'reason',
  'pending',
  'owner'
from jsonb_array_elements(current_setting('ainigma_seed.access_requests')::jsonb) as requests(request);

reset role;

revoke ainigma_maintenance from postgres;
