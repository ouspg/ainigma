-- Local development seed and fake publication for the software and hardware
-- security course. Run after the base seed has created the shared dev personas.
-- Provider and release metadata below are development fixtures.

begin;

grant ainigma_maintenance to postgres;

insert into private.course_definition_external_groups (
  course_definition_key,
  provider_kind,
  provider_issuer,
  external_group_id,
  external_group_handle,
  repository_template_owner,
  repository_template_name
)
values (
  'software-hardware-security',
  'github',
  'https://api.github.com',
  '88000103',
  'ainigma-dev-software-hardware-security',
  'ainigma-course-templates',
  'course-submission-template'
)
on conflict (course_definition_key) do nothing;

-- Preserve an existing provider target. The local offering uses approval_only,
-- so it does not depend on live GitHub membership verification.

insert into private.course_definition_releases (
  id,
  course_definition_key,
  source_commit_sha,
  course_release_digest,
  artifact_ref
)
values (
  '60000000-0000-0000-0000-000000000003',
  'software-hardware-security',
  'cccccccccccccccccccccccccccccccccccccccc',
  'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
  'ainigma-dev:software-hardware-security:bootstrap'
)
on conflict (course_definition_key, course_release_digest) do nothing;

do $seed$
begin
  if not exists (
    select 1
    from private.course_definition_releases as release
    where release.id = '60000000-0000-0000-0000-000000000003'
      and release.course_definition_key = 'software-hardware-security'
      and release.source_commit_sha = 'cccccccccccccccccccccccccccccccccccccccc'
      and release.course_release_digest = 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc'
      and release.artifact_ref = 'ainigma-dev:software-hardware-security:bootstrap'
  ) then
    raise exception 'software_hardware_security_seed_release_metadata_mismatch';
  end if;
end
$seed$;

select set_config(
  'ainigma_seed.owner_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000001'
  ),
  true
);
select set_config(
  'ainigma_seed.multi_learner_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000007'
  ),
  true
);
select set_config(
  'ainigma_seed.instructor_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = '50000000-0000-0000-0000-000000000005'
  ),
  true
);
select set_config(
  'ainigma_seed.offering_exists',
  exists (
    select 1 from public.courses
    where course_definition_key = 'software-hardware-security'
      and offering_key = 'local'
  )::text,
  true
);

set role ainigma_maintenance;

do $seed$
begin
  if current_setting('ainigma_seed.offering_exists')::boolean is false then
    perform private.branch_course_offering(
      'local',
      '60000000-0000-0000-0000-000000000003',
      'SHS-LOCAL',
      current_setting('ainigma_seed.owner_profile_id')::uuid,
      '2026-08-24 00:00:00+03'::timestamptz,
      '2026-12-13 23:59:59+02'::timestamptz,
      null,
      'approval_only'
    );
  end if;
end
$seed$;

reset role;

update public.courses
set status = 'published'
where course_definition_key = 'software-hardware-security'
  and offering_key = 'local';

select set_config(
  'ainigma_seed.course_id',
  (
    select course.id::text
    from public.courses as course
    where course.course_definition_key = 'software-hardware-security'
      and course.offering_key = 'local'
  ),
  true
);
select set_config(
  'ainigma_seed.course_release_id',
  (
    select course.course_definition_release_id::text
    from public.courses as course
    where course.course_definition_key = 'software-hardware-security'
      and course.offering_key = 'local'
  ),
  true
);
select set_config(
  'ainigma_seed.course_memberships',
  coalesce(
    (
      select jsonb_object_agg(
        membership.profile_id::text,
        jsonb_build_object('role', membership.role, 'status', membership.status)
      )::text
      from public.course_memberships as membership
      where membership.course_id = current_setting('ainigma_seed.course_id')::uuid
        and membership.profile_id in (
          current_setting('ainigma_seed.owner_profile_id')::uuid,
          current_setting('ainigma_seed.instructor_profile_id')::uuid,
          current_setting('ainigma_seed.multi_learner_profile_id')::uuid
        )
    ),
    '{}'::text
  ),
  true
);

set role ainigma_maintenance;

do $seed$
declare
  v_course_id uuid := current_setting('ainigma_seed.course_id')::uuid;
  v_owner_profile_id uuid;
  v_instructor_profile_id uuid;
  v_learner_profile_id uuid;
  v_memberships jsonb := current_setting('ainigma_seed.course_memberships')::jsonb;
  v_membership jsonb;
begin
  v_owner_profile_id := current_setting('ainigma_seed.owner_profile_id')::uuid;
  v_instructor_profile_id := current_setting('ainigma_seed.instructor_profile_id')::uuid;
  v_learner_profile_id := current_setting('ainigma_seed.multi_learner_profile_id')::uuid;

  v_membership := v_memberships -> v_owner_profile_id::text;
  if v_membership ->> 'role' is distinct from 'owner'
    or v_membership ->> 'status' is distinct from 'active'
  then
    raise exception 'software_hardware_security_seed_owner_membership_mismatch';
  end if;

  v_membership := v_memberships -> v_instructor_profile_id::text;
  if v_membership is null then
    perform private.add_course_membership(
      v_course_id,
      v_instructor_profile_id,
      'instructor',
      v_owner_profile_id,
      'local software and hardware security course seed'
    );
  elsif v_membership ->> 'role' = 'instructor' then
    perform private.transition_course_membership(
      v_course_id,
      v_instructor_profile_id,
      'instructor',
      'active',
      v_owner_profile_id,
      'local software and hardware security course seed'
    );
  else
    raise exception 'software_hardware_security_seed_instructor_membership_role_mismatch';
  end if;

  v_membership := v_memberships -> v_learner_profile_id::text;
  if v_membership is null then
    perform private.add_course_membership(
      v_course_id,
      v_learner_profile_id,
      'learner',
      v_owner_profile_id,
      'local software and hardware security course seed'
    );
  elsif v_membership ->> 'role' = 'learner' then
    perform private.transition_course_membership(
      v_course_id,
      v_learner_profile_id,
      'learner',
      'active',
      v_owner_profile_id,
      'local software and hardware security course seed'
    );
  else
    raise exception 'software_hardware_security_seed_learner_membership_role_mismatch';
  end if;
end
$seed$;

reset role;

-- Mirrors the runnable entries and parser-derived content digests in
-- crates/ainigma-artifact-builder/contract/software_hardware_security.toml.
-- The fake release metadata above keeps this complete sample publication local.
set role ainigma_publisher;
select case
when current_setting('ainigma_seed.course_release_id')
  = '60000000-0000-0000-0000-000000000003'
then private.publish_assignment_release(
  'software-hardware-security-local',
  '60000000-0000-0000-0000-000000000003',
  jsonb_build_array(
    jsonb_build_object(
      'assignment_key', 'shellcoding-lab3-task-1',
      'assignment_version', '1.0.1',
      'backend', 'instance',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'group_key', 'week-03',
      'required_capabilities', jsonb_build_array(),
      'required_labels', '{}'::jsonb,
      'content_digest', 'fc3b9a3119cfe620987dd0fe2610be00e6bf4bc26f25f7e71fdeef93d4fb1160',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'learner_answer',
          'weight', 1,
          'is_required', true,
          'grading_mode', 'automatic',
          'normalizer', 'exact-v1',
          'verifier_kind', 'generated',
          'max_answer_bytes', 128
        )
      )
    ),
    jsonb_build_object(
      'assignment_key', 'shellcoding-lab3-task-2',
      'assignment_version', '1.0.1',
      'backend', 'instance',
      'points', jsonb_build_object('numerator', 2, 'denominator', 1),
      'group_key', 'week-03',
      'required_capabilities', jsonb_build_array(),
      'required_labels', '{}'::jsonb,
      'content_digest', '4be5f9ef384b628b49313d4b5bfd9b413c92c9f3cb9cf538d33ef42e1aa13a84',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'learner_answer',
          'weight', 1,
          'is_required', true,
          'grading_mode', 'automatic',
          'normalizer', 'exact-v1',
          'verifier_kind', 'generated',
          'max_answer_bytes', 128
        )
      )
    ),
    jsonb_build_object(
      'assignment_key', 'shellcoding-lab3-task-3a',
      'assignment_version', '1.0.1',
      'backend', 'instance',
      'points', jsonb_build_object('numerator', 1, 'denominator', 2),
      'group_key', 'week-03',
      'required_capabilities', jsonb_build_array(),
      'required_labels', '{}'::jsonb,
      'content_digest', 'c71d7dd93946a817ca330bef44fd7fc3891818a291ebb7a36dbf7f1e401ade0e',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'learner_answer',
          'weight', 1,
          'is_required', true,
          'grading_mode', 'automatic',
          'normalizer', 'exact-v1',
          'verifier_kind', 'generated',
          'max_answer_bytes', 128
        )
      )
    ),
    jsonb_build_object(
      'assignment_key', 'shellcoding-lab3-task-3b',
      'assignment_version', '1.0.1',
      'backend', 'instance',
      'points', jsonb_build_object('numerator', 1, 'denominator', 2),
      'group_key', 'week-03',
      'required_capabilities', jsonb_build_array(),
      'required_labels', jsonb_build_object('isolation.profile', 'setuid-exercise'),
      'content_digest', 'ff526f7b8360af1246bc2c5ad7103aecccc2c4206fbcf68a9e505e395bfdcdf7',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'learner_answer',
          'weight', 1,
          'is_required', true,
          'grading_mode', 'automatic',
          'normalizer', 'exact-v1',
          'verifier_kind', 'generated',
          'max_answer_bytes', 128
        )
      )
    ),
    jsonb_build_object(
      'assignment_key', 'week4-malware-task-1',
      'assignment_version', '1.0.1',
      'backend', 'artifact',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'group_key', 'week-04',
      'required_capabilities', jsonb_build_array(),
      'required_labels', '{}'::jsonb,
      'content_digest', 'e19ceca4ae728bf35ecd5e18c6c456d6da5f87200e44f1a2ca72fbf5c19cba61',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'learner_answer',
          'weight', 1,
          'is_required', true,
          'grading_mode', 'automatic',
          'normalizer', 'exact-v1',
          'verifier_kind', 'generated',
          'max_answer_bytes', 128
        )
      )
    )
  ),
  '60000000-0000-0000-0000-000000000003'
)
end;
reset role;

revoke ainigma_maintenance from postgres;

commit;
