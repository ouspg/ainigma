-- Local development seed and fake publication for the software and hardware
-- security course. Run after the base seed has created the shared dev personas.
-- Provider and release metadata below are development fixtures.

begin;

grant ainigma_maintenance to postgres;

\o /dev/null
select set_config('ainigma_seed.personas', :'dev_personas_json', true);
\o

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
), (
  '60000000-0000-0000-0000-000000000004',
  'software-hardware-security',
  'dddddddddddddddddddddddddddddddddddddddd',
  'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd',
  'ainigma-dev:software-hardware-security:week-04'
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
  if not exists (
    select 1
    from private.course_definition_releases as release
    where release.id = '60000000-0000-0000-0000-000000000004'
      and release.course_definition_key = 'software-hardware-security'
      and release.source_commit_sha = 'dddddddddddddddddddddddddddddddddddddddd'
      and release.course_release_digest = 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'
      and release.artifact_ref = 'ainigma-dev:software-hardware-security:week-04'
  ) then
    raise exception 'software_hardware_security_week4_seed_release_metadata_mismatch';
  end if;
end
$seed$;

\o /dev/null
select set_config(
  'ainigma_seed.owner_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    join jsonb_array_elements(current_setting('ainigma_seed.personas')::jsonb)
      as people(persona) on link.auth_user_id = (persona ->> 'userId')::uuid
    where persona ->> 'key' = 'owner'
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
\o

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

\o /dev/null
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
  'ainigma_seed.owner_membership',
  coalesce(
    (
      select membership.role::text || ':' || membership.status::text
      from public.course_memberships as membership
      where membership.course_id = current_setting('ainigma_seed.course_id')::uuid
        and membership.profile_id = current_setting('ainigma_seed.owner_profile_id')::uuid
    ),
    'none'
  ),
  true
);
select set_config(
  'ainigma_seed.course_seed_memberships',
  coalesce(
    (
      select jsonb_object_agg(
        link.profile_id::text,
        jsonb_build_object(
          'persona_key', persona ->> 'key',
          'role', requested_membership ->> 'role',
          'existing_role', existing_membership.role,
          'existing_status', existing_membership.status
        )
      )::text
      from jsonb_array_elements(current_setting('ainigma_seed.personas')::jsonb)
        as people(persona)
      cross join lateral jsonb_array_elements(
        coalesce(persona -> 'courseSeedMemberships', '[]'::jsonb)
      ) as requested(requested_membership)
      join private.auth_user_links as link
        on link.auth_user_id = (persona ->> 'userId')::uuid
      left join public.course_memberships as existing_membership
        on existing_membership.course_id = current_setting('ainigma_seed.course_id')::uuid
        and existing_membership.profile_id = link.profile_id
      where requested_membership ->> 'offeringKey' = 'local'
    ),
    '{}'::text
  ),
  true
);
\o

set role ainigma_maintenance;

do $seed$
declare
  v_course_id uuid := current_setting('ainigma_seed.course_id')::uuid;
  v_owner_profile_id uuid;
  v_memberships jsonb := current_setting('ainigma_seed.course_seed_memberships')::jsonb;
  v_persona_key text;
  v_profile_id uuid;
  v_requested_role private.course_membership_role;
  v_membership jsonb;
begin
  v_owner_profile_id := current_setting('ainigma_seed.owner_profile_id')::uuid;

  if current_setting('ainigma_seed.owner_membership') <> 'owner:active' then
    raise exception 'software_hardware_security_seed_owner_membership_mismatch';
  end if;

  for v_profile_id, v_membership in
    select entry.key::uuid, entry.value
    from jsonb_each(v_memberships) as entry(key, value)
    order by entry.value ->> 'persona_key'
  loop
    v_persona_key := v_membership ->> 'persona_key';
    v_requested_role := (v_membership ->> 'role')::private.course_membership_role;

    if v_membership ->> 'existing_role' is null then
      perform private.add_course_membership(
        v_course_id,
        v_profile_id,
        v_requested_role,
        v_owner_profile_id,
        'local software and hardware security course seed'
      );
    elsif v_membership ->> 'existing_role' = v_membership ->> 'role' then
      perform private.transition_course_membership(
        v_course_id,
        v_profile_id,
        v_requested_role,
        'active',
        v_owner_profile_id,
        'local software and hardware security course seed'
      );
    else
      raise exception 'software_hardware_security_seed_membership_role_mismatch'
        using detail = v_persona_key;
    end if;
  end loop;
end
$seed$;

reset role;

-- Replaying the original release leaves existing Week 3 assignment identities,
-- versions, generations, and submission evidence untouched.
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
      'submission_deadline', '2026-12-13T23:59:59+02:00',
      'required_capabilities', jsonb_build_array(),
      'required_labels', '{}'::jsonb,
      'content_digest', 'fc3b9a3119cfe620987dd0fe2610be00e6bf4bc26f25f7e71fdeef93d4fb1160',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'generated_answer',
          'weight', 1,
          'is_required', true,
          'scoring_mode', 'automatic',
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
      'submission_deadline', '2026-12-13T23:59:59+02:00',
      'required_capabilities', jsonb_build_array(),
      'required_labels', '{}'::jsonb,
      'content_digest', '4be5f9ef384b628b49313d4b5bfd9b413c92c9f3cb9cf538d33ef42e1aa13a84',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'generated_answer',
          'weight', 1,
          'is_required', true,
          'scoring_mode', 'automatic',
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
      'submission_deadline', '2026-12-13T23:59:59+02:00',
      'required_capabilities', jsonb_build_array(),
      'required_labels', '{}'::jsonb,
      'content_digest', 'c71d7dd93946a817ca330bef44fd7fc3891818a291ebb7a36dbf7f1e401ade0e',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'generated_answer',
          'weight', 1,
          'is_required', true,
          'scoring_mode', 'automatic',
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
      'submission_deadline', '2026-12-13T23:59:59+02:00',
      'required_capabilities', jsonb_build_array(),
      'required_labels', jsonb_build_object('isolation.profile', 'setuid-exercise'),
      'content_digest', 'ff526f7b8360af1246bc2c5ad7103aecccc2c4206fbcf68a9e505e395bfdcdf7',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'generated_answer',
          'weight', 1,
          'is_required', true,
          'scoring_mode', 'automatic',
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
          'subpart_type', 'generated_answer',
          'weight', 1,
          'is_required', true,
          'scoring_mode', 'automatic',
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

-- Publish only Week 4 against a new immutable release. An omitted Week 3
-- mapping deliberately leaves its existing offering rows on release 003.
set role ainigma_publisher;
select case
when current_setting('ainigma_seed.course_release_id') in (
  '60000000-0000-0000-0000-000000000003',
  '60000000-0000-0000-0000-000000000004'
)
then private.publish_assignment_release(
  'software-hardware-security-local',
  '60000000-0000-0000-0000-000000000004',
  jsonb_build_array(
    jsonb_build_object(
      'assignment_key', 'week4-malware-task-1',
      'assignment_version', '1.0.2',
      'backend', 'artifact',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'group_key', 'week-04',
      'required_capabilities', jsonb_build_array(),
      'required_labels', '{}'::jsonb,
      'content_digest', 'a6f6610c99dc7942caf60e25f47dc17813cae250c47e2af1f6b7a7fa06cc2efb',
      'subparts', jsonb_build_array(
        jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'generated_answer',
          'weight', 1,
          'is_required', true,
          'scoring_mode', 'automatic',
          'normalizer', 'exact-v1',
          'verifier_kind', 'generated',
          'max_answer_bytes', 128
        )
      )
    ),
    jsonb_build_object(
      'assignment_key', 'week4-malware-task-2',
      'assignment_version', '1.0.2',
      'backend', 'artifact',
      'points', jsonb_build_object('numerator', 1, 'denominator', 1),
      'group_key', 'week-04',
      'required_capabilities', jsonb_build_array(),
      'required_labels', '{}'::jsonb,
      'content_digest', 'eccee8e8711cdc0d67ee1ed64b155c35959e706b35a3f1eb652eec43537fee2b',
      'subparts', (
        select jsonb_agg(jsonb_build_object(
          'subpart_key', part.key,
          'subpart_type', 'generated_answer',
          'weight', 1,
          'is_required', true,
          'scoring_mode', 'automatic',
          'normalizer', 'exact-v1',
          'verifier_kind', 'generated',
          'max_answer_bytes', 128,
          'allow_generated_answer_reuse', part.key <> 'pdf_decoded_message'
        ) order by part.position)
        from unnest(array[
          'malicious_pdf', 'pdf_auto_execution_key', 'pdf_action_type',
          'pdf_decoded_message',
          'pdf_javascript_method', 'pdf_target', 'malicious_doc',
          'macro_entrypoint', 'interpreter', 'powershell_option',
          'written_filename', 'executed_program'
        ]) with ordinality as part(key, position)
      )
    )
  ),
  current_setting('ainigma_seed.course_release_id')::uuid
)
end;
reset role;

revoke ainigma_maintenance from postgres;

commit;
