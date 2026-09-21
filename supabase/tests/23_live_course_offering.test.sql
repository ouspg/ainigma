begin;
\ir fixtures/seed_identities.inc

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_maintenance, ainigma_publisher;

select extensions.no_plan();

select extensions.ok(
  exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'courses'
      and column_name = 'course_definition_release_id'
      and is_nullable = 'YES'
  ),
  'an offering may temporarily follow live web content without a compiler release'
);

select extensions.ok(
  has_function_privilege(
    'ainigma_publisher',
    'private.provision_live_course_offering(text,text,text,uuid,timestamp with time zone,timestamp with time zone,text,private.course_membership_verification,private.course_offering_status)',
    'EXECUTE'
  ),
  'the publisher may provision a temporary live-content offering'
);
select extensions.ok(
  not has_function_privilege(
    'ainigma_maintenance',
    'private.provision_live_course_offering(text,text,text,uuid,timestamp with time zone,timestamp with time zone,text,private.course_membership_verification,private.course_offering_status)',
    'EXECUTE'
  ),
  'general maintenance cannot provision offerings or owners'
);
select extensions.ok(
  not has_table_privilege('ainigma_publisher', 'public.courses', 'INSERT'),
  'the publisher provisions through the function without direct course-table writes'
);
select extensions.ok(
  not has_function_privilege(
    'authenticated',
    'private.provision_live_course_offering(text,text,text,uuid,timestamp with time zone,timestamp with time zone,text,private.course_membership_verification,private.course_offering_status)',
    'EXECUTE'
  ),
  'authenticated callers cannot provision offerings or owners'
);

set local role ainigma_publisher;
select extensions.throws_ok(
  $$select private.provision_live_course_offering(
    'test-course-a-missing-owner-test',
    'test-course-a',
    'LIVE-MISSING',
    'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid
  )$$,
  'P0002',
  'auth_user_not_found',
  'provisioning fails before creating an owner placeholder for an unknown Auth user'
);
select set_config(
  'ainigma_live_offering_test.course_id',
  private.provision_live_course_offering(
    'test-course-a-live-web-test',
    'test-course-a',
    'LIVE-A',
    pg_temp.test_auth_user_id('owner')
  )::text,
  true
);
select set_config(
  'ainigma_live_offering_test.replayed_course_id',
  private.provision_live_course_offering(
    'test-course-a-live-web-test',
    'test-course-a',
    'LIVE-A',
    pg_temp.test_auth_user_id('owner')
  )::text,
  true
);

select extensions.throws_ok(
  $$select private.provision_live_course_offering(
    'test-course-a-live-web-test',
    'test-course-a',
    'LIVE-A',
    pg_temp.test_auth_user_id('instructor')
  )$$,
  'PT409',
  'course_offering_owner_conflict',
  'a provisioning retry cannot replace the existing owner'
);
reset role;

select extensions.is(
  current_setting('ainigma_live_offering_test.replayed_course_id'),
  current_setting('ainigma_live_offering_test.course_id'),
  'matching provisioning retries return the original offering'
);
select extensions.is(
  (
    select course.course_definition_release_id
    from public.courses as course
    where course.id = current_setting('ainigma_live_offering_test.course_id')::uuid
  ),
  null::uuid,
  'the live-content offering has no synthetic release'
);
select extensions.is(
  (
    select course.status::text || ':' || course.membership_verification::text
    from public.courses as course
    where course.id = current_setting('ainigma_live_offering_test.course_id')::uuid
  ),
  'published:approval_only',
  'the bootstrap defaults to a published approval-only offering'
);
select extensions.is(
  (
    select membership.profile_id
    from public.course_memberships as membership
    where membership.course_id = current_setting('ainigma_live_offering_test.course_id')::uuid
      and membership.role = 'owner'
      and membership.status = 'active'
  ),
  (
    select link.profile_id
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('owner')
  ),
  'the requested Auth user owns the offering through its application profile'
);
select extensions.is(
  (
    select count(*)::bigint
    from private.course_membership_events as event_row
    where event_row.course_id = current_setting('ainigma_live_offering_test.course_id')::uuid
      and event_row.new_role = 'owner'
  ),
  1::bigint,
  'a provisioning retry does not duplicate the owner audit event'
);
select extensions.is(
  (
    select count(*)::bigint
    from public.list_available_courses() as course
    where course.offering_key = 'test-course-a-live-web-test'
      and course.course_definition_release_id is null
  ),
  1::bigint,
  'the published catalog exposes the live-content offering by definition key'
);

set local role ainigma_publisher;
select extensions.throws_ok(
  $$select private.publish_course_offering_assignments(
    'test-course-a-live-web-test',
    '[]'::jsonb
  )$$,
  'PT409',
  'course_offering_release_required_for_assignments',
  'assignment publication fails explicitly until the offering has a release'
);
reset role;

select * from extensions.finish();
rollback;
