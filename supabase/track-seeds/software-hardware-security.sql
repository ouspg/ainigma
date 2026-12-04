-- Local development seed and fake publication for the software and hardware
-- security offering. Run after the base seed has created the shared dev personas.
-- Provider and release metadata below are development fixtures. The task
-- payloads come from track.toml through the publisher's parser; see
-- supabase/scripts/seed-software-hardware-security.mjs.

begin;

grant ainigma_maintenance to postgres;

\o /dev/null
select set_config('ainigma_seed.personas', :'dev_personas_json', true);
\o

select private.register_track('software-hardware-security');

insert into private.track_external_groups (
  track_key,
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
on conflict (track_key) do nothing;

-- Preserve an existing provider target. The local offering uses approval_only,
-- so it does not depend on live GitHub membership verification.

insert into private.track_releases (
  id,
  track_key,
  source_commit_sha,
  track_release_digest,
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
on conflict (track_key, track_release_digest) do nothing;

do $seed$
begin
  if not exists (
    select 1
    from private.track_releases as release
    where release.id = '60000000-0000-0000-0000-000000000003'
      and release.track_key = 'software-hardware-security'
      and release.source_commit_sha = 'cccccccccccccccccccccccccccccccccccccccc'
      and release.track_release_digest = 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc'
      and release.artifact_ref = 'ainigma-dev:software-hardware-security:bootstrap'
  ) then
    raise exception 'software_hardware_security_seed_release_metadata_mismatch';
  end if;
  if not exists (
    select 1
    from private.track_releases as release
    where release.id = '60000000-0000-0000-0000-000000000004'
      and release.track_key = 'software-hardware-security'
      and release.source_commit_sha = 'dddddddddddddddddddddddddddddddddddddddd'
      and release.track_release_digest = 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'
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
    select 1 from public.offerings
    where track_key = 'software-hardware-security'
      and offering_key = 'local'
  )::text,
  true
);
\o

set role ainigma_maintenance;

do $seed$
begin
  if current_setting('ainigma_seed.offering_exists')::boolean is false then
    perform private.branch_offering(
      'local',
      '60000000-0000-0000-0000-000000000003',
      'SHS-LOCAL',
      current_setting('ainigma_seed.owner_profile_id')::uuid,
      '2026-08-24 00:00:00+03'::timestamptz,
      '2026-12-13 23:59:59+02'::timestamptz,
      null
    );
  end if;
end
$seed$;

reset role;

update public.offerings
set status = 'published'
where track_key = 'software-hardware-security'
  and offering_key = 'local';

-- A new local offering admits approved requests without a GitHub membership proof.
update private.offering_access_settings as settings
set membership_verification = 'approval_only'
from public.offerings as offering
where settings.offering_id = offering.id
  and offering.track_key = 'software-hardware-security'
  and offering.offering_key = 'local'
  and not current_setting('ainigma_seed.offering_exists')::boolean;

\o /dev/null
select set_config(
  'ainigma_seed.offering_id',
  (
    select offering.id::text
    from public.offerings as offering
    where offering.track_key = 'software-hardware-security'
      and offering.offering_key = 'local'
  ),
  true
);
select set_config(
  'ainigma_seed.track_release_id',
  (
    select offering.track_release_id::text
    from public.offerings as offering
    where offering.track_key = 'software-hardware-security'
      and offering.offering_key = 'local'
  ),
  true
);
select set_config(
  'ainigma_seed.owner_membership',
  coalesce(
    (
      select membership.role::text || ':' || membership.status::text
      from public.offering_memberships as membership
      where membership.offering_id = current_setting('ainigma_seed.offering_id')::uuid
        and membership.profile_id = current_setting('ainigma_seed.owner_profile_id')::uuid
    ),
    'none'
  ),
  true
);
select set_config(
  'ainigma_seed.offering_seed_memberships',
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
      left join public.offering_memberships as existing_membership
        on existing_membership.offering_id = current_setting('ainigma_seed.offering_id')::uuid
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
  v_offering_id uuid := current_setting('ainigma_seed.offering_id')::uuid;
  v_owner_profile_id uuid;
  v_memberships jsonb := current_setting('ainigma_seed.offering_seed_memberships')::jsonb;
  v_persona_key text;
  v_profile_id uuid;
  v_requested_role private.offering_membership_role;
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
    v_requested_role := (v_membership ->> 'role')::private.offering_membership_role;

    if v_membership ->> 'existing_role' is null then
      perform private.add_offering_membership(
        v_offering_id,
        v_profile_id,
        v_requested_role,
        v_owner_profile_id,
        'local software and hardware security offering seed'
      );
    elsif v_membership ->> 'existing_role' = v_membership ->> 'role' then
      perform private.transition_offering_membership(
        v_offering_id,
        v_profile_id,
        v_requested_role,
        'active',
        v_owner_profile_id,
        'local software and hardware security offering seed'
      );
    else
      raise exception 'software_hardware_security_seed_membership_role_mismatch'
        using detail = v_persona_key;
    end if;
  end loop;
end
$seed$;

reset role;

-- Replaying the original release leaves existing Week 3 task identities,
-- versions, generations, and submission evidence untouched.
set role ainigma_publisher;
select case
when current_setting('ainigma_seed.track_release_id')
  = '60000000-0000-0000-0000-000000000003'
then private.publish_task_release(
  'software-hardware-security-local',
  '60000000-0000-0000-0000-000000000003',
  :'week3_tasks_json'::jsonb,
  '60000000-0000-0000-0000-000000000003'
)
end;
reset role;

-- Publish only Week 4 against a new immutable release. An omitted Week 3
-- mapping deliberately leaves its existing offering rows on release 003.
set role ainigma_publisher;
select case
when current_setting('ainigma_seed.track_release_id') in (
  '60000000-0000-0000-0000-000000000003',
  '60000000-0000-0000-0000-000000000004'
)
then private.publish_task_release(
  'software-hardware-security-local',
  '60000000-0000-0000-0000-000000000004',
  :'week4_tasks_json'::jsonb,
  current_setting('ainigma_seed.track_release_id')::uuid
)
end;
reset role;

revoke ainigma_maintenance from postgres;

commit;
