-- Compiler-controlled course release and offering lifecycle operations.

-- A release digest is immutable: replay may reuse it only when commit and artifact metadata still match.
create function private.register_course_definition_release(
  p_course_definition_key text,
  p_source_commit_sha text,
  p_course_release_digest text,
  p_artifact_ref text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_release private.course_definition_releases%rowtype;
begin
  insert into private.course_definition_releases (
    course_definition_key,
    source_commit_sha,
    course_release_digest,
    artifact_ref
  )
  values (
    p_course_definition_key,
    p_source_commit_sha,
    p_course_release_digest,
    p_artifact_ref
  )
  on conflict (course_definition_key, course_release_digest) do nothing
  returning * into v_release;

  if v_release.id is null then
    select release.*
    into strict v_release
    from private.course_definition_releases as release
    where release.course_definition_key = p_course_definition_key
      and release.course_release_digest = p_course_release_digest;

    if v_release.source_commit_sha <> p_source_commit_sha
      or v_release.artifact_ref <> p_artifact_ref
    then
      raise exception 'course_definition_release_metadata_mismatch';
    end if;
  end if;

  return v_release.id;
end
$function$;

-- The Ainigma publisher calls this after admitting and deploying a release. Every non-archived
-- offering follows the definition's releases, including the transition from no release to the
-- first real one. Archived offerings deliberately retain their final release pointer.
create function private.advance_open_course_offerings_to_release(
  p_course_definition_release_id uuid
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_course_definition_key text;
  v_updated_count integer;
begin
  select release.course_definition_key
  into v_course_definition_key
  from private.course_definition_releases as release
  where release.id = p_course_definition_release_id;

  if v_course_definition_key is null then
    raise no_data_found using message = 'course_definition_release_not_found';
  end if;

  -- One statement updates several offerings. Lock them first, in lock order
  -- (24_assignment_operations), as the update itself takes rows in any order.
  perform 1
  from public.courses as course
  where course.course_definition_key = v_course_definition_key
    and course.status <> 'archived'
    and course.course_definition_release_id is distinct from p_course_definition_release_id
  order by course.id
  for no key update;

  update public.courses as course
  set course_definition_release_id = p_course_definition_release_id
  where course.course_definition_key = v_course_definition_key
    and course.status <> 'archived'
    and course.course_definition_release_id is distinct from p_course_definition_release_id;

  get diagnostics v_updated_count = row_count;
  return v_updated_count;
end
$function$;

-- Admit the GitHub adapter configuration for one course definition. The persisted identifiers
-- remain provider-neutral because the external-access workflow consumes them through its adapter
-- contract. The provider target is immutable through this bootstrap operation: an exact replay
-- is a no-op, while a mismatch requires a future explicit reconfiguration workflow. An optional
-- invitation domain is an additive allowlist entry in the definition's separate domain set.
create function private.configure_github_course_definition(
  p_course_definition_key text,
  p_external_group_id text,
  p_external_group_handle text,
  p_repository_template_owner text,
  p_repository_template_name text,
  p_invitation_email_domain text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_definition private.course_definition_external_groups%rowtype;
begin
  if p_course_definition_key is null or p_course_definition_key = '' then
    raise sqlstate 'PT400' using message = 'course_definition_key_required';
  end if;

  if num_nulls(
    p_external_group_id,
    p_external_group_handle,
    p_repository_template_owner,
    p_repository_template_name
  ) > 0 then
    raise sqlstate 'PT400' using message = 'github_configuration_incomplete';
  end if;

  if p_external_group_id !~ '^[1-9][0-9]*$' then
    raise sqlstate 'PT400' using message = 'github_external_group_id_invalid';
  end if;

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
    p_course_definition_key,
    'github',
    'https://api.github.com',
    p_external_group_id,
    p_external_group_handle,
    p_repository_template_owner,
    p_repository_template_name
  )
  on conflict (course_definition_key) do nothing;

  select definition.*
  into strict v_definition
  from private.course_definition_external_groups as definition
  where definition.course_definition_key = p_course_definition_key;

  if v_definition.provider_kind <> 'github'
    or v_definition.provider_issuer <> 'https://api.github.com'
    or v_definition.external_group_id <> p_external_group_id
    or v_definition.external_group_handle <> p_external_group_handle
    or v_definition.repository_template_owner <> p_repository_template_owner
    or v_definition.repository_template_name <> p_repository_template_name
  then
    raise sqlstate 'PT409' using message = 'course_definition_external_configuration_conflict';
  end if;

  if p_invitation_email_domain is not null then
    insert into private.course_definition_external_email_domains (
      course_definition_key,
      domain_suffix
    )
    values (
      p_course_definition_key,
      lower(btrim(p_invitation_email_domain))
    )
    on conflict (course_definition_key, domain_suffix) do nothing;
  end if;
end
$function$;

comment on function private.configure_github_course_definition(text, text, text, text, text, text) is
  'Publisher-only, retry-safe admission of GitHub adapter configuration into the provider-neutral course-definition target. The identity issuer is the exact Supabase GitHub issuer https://api.github.com. Exact retries are no-ops and this operation never retargets an existing definition.';

-- Bootstrap an offering that follows the deployed web content and future compiler releases.
-- Auth owns user creation; this function only resolves an already-existing Auth user to the
-- application profile and creates the offering plus its initial owner atomically. It is private
-- and publisher-only so browser and general maintenance callers cannot manufacture course owners.
create function private.provision_live_course_offering(
  p_offering_key text,
  p_course_definition_key text,
  p_code text,
  p_owner_auth_user_id uuid,
  p_starts_at timestamptz default null,
  p_ends_at timestamptz default null,
  p_external_url text default null,
  p_membership_verification private.course_membership_verification default 'approval_only',
  p_status private.course_offering_status default 'published'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_course public.courses%rowtype;
  v_course_id uuid;
  v_owner_profile_id uuid;
  v_existing_owner_profile_id uuid;
begin
  if p_offering_key is null or p_offering_key = '' then
    raise sqlstate 'PT400' using message = 'offering_key_required';
  end if;

  if p_course_definition_key is null or p_course_definition_key = '' then
    raise sqlstate 'PT400' using message = 'course_definition_key_required';
  end if;

  if p_owner_auth_user_id is null then
    raise sqlstate 'PT400' using message = 'owner_auth_user_id_required';
  end if;

  -- Serialize retries for one definition and offering pair before checking and inserting the row.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('course-offering:' || p_course_definition_key || ':' || p_offering_key, 0)
  );

  if not exists (
    select 1
    from private.course_definition_external_groups as definition
    where definition.course_definition_key = p_course_definition_key
  ) then
    raise sqlstate 'PT404' using message = 'course_definition_not_found';
  end if;

  v_owner_profile_id := private.ensure_auth_user_profile(p_owner_auth_user_id);

  select course.*
  into v_course
  from public.courses as course
  where course.offering_key = p_offering_key
    and course.course_definition_key = p_course_definition_key
  for no key update;

  if found then
    select membership.profile_id
    into v_existing_owner_profile_id
    from public.course_memberships as membership
    where membership.course_id = v_course.id
      and membership.role = 'owner'
      and membership.status = 'active';

    if v_existing_owner_profile_id is null then
      raise sqlstate 'PT409' using message = 'course_offering_owner_missing';
    end if;

    if v_existing_owner_profile_id <> v_owner_profile_id then
      raise sqlstate 'PT409' using message = 'course_offering_owner_conflict';
    end if;

    return v_course.id;
  end if;

  insert into public.courses (
    offering_key,
    course_definition_key,
    course_definition_release_id,
    code,
    status,
    starts_at,
    ends_at,
    external_url,
    membership_verification
  )
  values (
    p_offering_key,
    p_course_definition_key,
    null,
    p_code,
    p_status,
    p_starts_at,
    p_ends_at,
    p_external_url,
    p_membership_verification
  )
  returning id into v_course_id;

  insert into public.course_memberships (course_id, profile_id, role, status)
  values (v_course_id, v_owner_profile_id, 'owner', 'active');

  perform private.record_course_membership_event(
    v_course_id, v_owner_profile_id, null, null, 'owner', 'active', v_owner_profile_id,
    'initial rolling course owner'
  );

  return v_course_id;
end
$function$;

comment on function private.provision_live_course_offering(text, text, text, uuid, timestamptz, timestamptz, text, private.course_membership_verification, private.course_offering_status) is
  'Publisher-only, retry-safe registration of a rolling offering and its initial owner. A new offering starts without a synthetic release, follows deployed web content, and advances when a real compiler release is published. Auth user creation remains outside SQL, and assignment publication remains release-backed.';

-- Branching is a compiler/control-plane operation. It creates a new operational space and owner
-- membership from an exact existing definition release; it never copies the source directory.
create function private.branch_course_offering(
  p_offering_key text,
  p_course_definition_release_id uuid,
  p_code text,
  p_owner_profile_id uuid,
  p_starts_at timestamptz default null,
  p_ends_at timestamptz default null,
  p_external_url text default null,
  p_membership_verification private.course_membership_verification default 'external_membership'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_course_id uuid;
  v_course_definition_key text;
begin
  select release.course_definition_key
  into v_course_definition_key
  from private.course_definition_releases as release
  where release.id = p_course_definition_release_id;

  if v_course_definition_key is null then
    raise no_data_found using message = 'course_definition_release_not_found';
  end if;

  if not exists (
    select 1 from public.profiles as profile where profile.id = p_owner_profile_id
  ) then
    raise no_data_found using message = 'owner_profile_not_found';
  end if;

  insert into public.courses (
    offering_key,
    course_definition_key,
    course_definition_release_id,
    code,
    membership_verification,
    starts_at,
    ends_at,
    external_url
  )
  values (
    p_offering_key,
    v_course_definition_key,
    p_course_definition_release_id,
    p_code,
    p_membership_verification,
    p_starts_at,
    p_ends_at,
    p_external_url
  )
  returning id into v_course_id;

  insert into public.course_memberships (course_id, profile_id, role, status)
  values (v_course_id, p_owner_profile_id, 'owner', 'active');

  perform private.record_course_membership_event(
    v_course_id, p_owner_profile_id, null, null, 'owner', 'active', p_owner_profile_id,
    'initial course owner'
  );

  return v_course_id;
end
$function$;
