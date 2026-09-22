SET local check_function_bodies = off;

DROP FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
  WITH time zone, text, private.course_membership_verification, private.course_offering_status);

CREATE OR REPLACE FUNCTION private.provision_live_course_offering (
  p_offering_key               text,
  p_course_definition_key      text,
  p_code                       text,
  p_owner_auth_user_id         uuid,
  p_starts_at                  timestamp with time zone               DEFAULT NULL::timestamp WITH time zone,
  p_ends_at                    timestamp with time zone               DEFAULT NULL::timestamp WITH time zone,
  p_external_url               text                                   DEFAULT NULL::text,
  p_membership_verification    private.course_membership_verification DEFAULT 'approval_only'::private.course_membership_verification,
  p_status                     private.course_offering_status         DEFAULT 'published'::private.course_offering_status,
  p_github_organization_id     text                                   DEFAULT NULL::text,
  p_github_organization_handle text                                   DEFAULT NULL::text,
  p_github_template_owner      text                                   DEFAULT NULL::text,
  p_github_template_repository text                                   DEFAULT NULL::text,
  p_github_email_domain        text                                   DEFAULT NULL::text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course public.courses%rowtype;
  v_definition private.course_definition_external_groups%rowtype;
  v_course_id uuid;
  v_owner_profile_id uuid;
  v_existing_owner_profile_id uuid;
  v_github_configuration_supplied boolean;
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

  v_github_configuration_supplied := num_nonnulls(
    p_github_organization_id,
    p_github_organization_handle,
    p_github_template_owner,
    p_github_template_repository
  ) > 0;

  if num_nonnulls(
    p_github_organization_id,
    p_github_organization_handle,
    p_github_template_owner,
    p_github_template_repository
  ) not in (0, 4)
    or (p_github_email_domain is not null and not v_github_configuration_supplied)
  then
    raise sqlstate 'PT400' using message = 'github_configuration_incomplete';
  end if;

  -- Serialize definition admission and offering creation independently. The
  -- fixed lock order also makes concurrent creation of offerings for one
  -- definition safe.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('course-definition:' || p_course_definition_key, 0)
  );
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('course-offering:' || p_offering_key, 0)
  );

  select definition.*
  into v_definition
  from private.course_definition_external_groups as definition
  where definition.course_definition_key = p_course_definition_key
  for update;

  if v_github_configuration_supplied and not found then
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
      'github',
      p_github_organization_id,
      p_github_organization_handle,
      p_github_template_owner,
      p_github_template_repository
    )
    returning * into v_definition;
  elsif v_github_configuration_supplied
    and (
      v_definition.provider_kind <> 'github'
      or v_definition.provider_issuer <> 'github'
      or v_definition.external_group_id <> p_github_organization_id
      or v_definition.external_group_handle <> p_github_organization_handle
      or v_definition.repository_template_owner <> p_github_template_owner
      or v_definition.repository_template_name <> p_github_template_repository
    )
  then
    if exists (
      select 1
      from public.courses as course
      join private.external_course_access as access_row on access_row.course_id = course.id
      where course.course_definition_key = p_course_definition_key
    ) or exists (
      select 1
      from public.courses as course
      join private.course_repository_provisioning as repository on repository.course_id = course.id
      where course.course_definition_key = p_course_definition_key
    ) then
      raise sqlstate 'PT409' using message = 'course_definition_github_configuration_in_use';
    end if;

    update private.course_definition_external_groups as definition
    set provider_kind = 'github',
        provider_issuer = 'github',
        external_group_id = p_github_organization_id,
        external_group_handle = p_github_organization_handle,
        repository_template_owner = p_github_template_owner,
        repository_template_name = p_github_template_repository
    where definition.course_definition_key = p_course_definition_key
    returning * into v_definition;
  end if;

  if v_definition.course_definition_key is null then
    raise sqlstate 'PT404' using message = 'course_definition_not_found';
  end if;

  if p_github_email_domain is not null then
    insert into private.course_definition_external_email_domains (
      course_definition_key,
      domain_suffix
    )
    values (
      p_course_definition_key,
      lower(btrim(p_github_email_domain))
    )
    on conflict (course_definition_key, domain_suffix) do nothing;
  end if;

  v_owner_profile_id := private.ensure_auth_user_profile(p_owner_auth_user_id);

  select course.*
  into v_course
  from public.courses as course
  where course.offering_key = p_offering_key
  for update;

  if found then
    if v_course.course_definition_key <> p_course_definition_key then
      raise sqlstate 'PT409' using message = 'offering_key_definition_conflict';
    end if;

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

  insert into private.course_membership_events (
    course_id,
    profile_id,
    event_kind,
    new_role,
    new_status,
    actor_profile_id,
    reason
  )
  values (
    v_course_id,
    v_owner_profile_id,
    'created',
    'owner',
    'active',
    v_owner_profile_id,
    'initial rolling course owner'
  );

  return v_course_id;
end
$function$;

ALTER FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
  WITH time zone, text, private.course_membership_verification, private.course_offering_status, text, text, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.sync_auth_identity (
  p_identity_id uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_identity record;
  v_profile_id uuid;
  v_provider_issuer text;
  v_external_user_id text;
  v_username text;
  v_username_candidates text[];
  v_display_name text;
  v_email text;
begin
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_identity_id::text, 0)
  );

  select identity_row.*
  into v_identity
  from private.auth_identities as identity_row
  where identity_row.id = p_identity_id;

  if not found then
    raise no_data_found using message = 'auth_identity_not_found';
  end if;

  v_profile_id := private.ensure_auth_user_profile(v_identity.user_id);

  v_external_user_id := btrim(coalesce(v_identity.provider_id, ''));
  if v_external_user_id = '' then
    raise invalid_parameter_value using message = 'external_subject_required';
  end if;

  v_provider_issuer := btrim(coalesce(
    nullif(btrim(v_identity.identity_data ->> 'iss'), ''),
    v_identity.provider
  ));
  if v_provider_issuer = '' then
    raise invalid_parameter_value using message = 'identity_issuer_required';
  end if;

  select candidate
  into v_display_name
  from unnest(array[
    v_identity.identity_data ->> 'name',
    v_identity.identity_data ->> 'full_name',
    v_identity.identity_data ->> 'preferred_username',
    v_identity.identity_data ->> 'user_name',
    v_identity.identity_data ->> 'login',
    v_identity.identity_data ->> 'username'
  ]) with ordinality as candidates(candidate, position)
  where nullif(btrim(candidate), '') is not null
    and char_length(btrim(candidate)) between 1 and 100
  order by position
  limit 1;

  if v_display_name is not null then
    update public.profiles
    set display_name = btrim(v_display_name)
    where id = v_profile_id
      and display_name = 'Learner';
  end if;

  perform private.upsert_verified_identifier(
    v_profile_id,
    'external_user_id',
    v_provider_issuer,
    1,
    v_external_user_id,
    coalesce(v_identity.created_at, clock_timestamp()),
    v_identity.user_id,
    v_identity.id::text
  );

  select array_agg(distinct lower(btrim(candidate)))
  into v_username_candidates
  from unnest(array[
    v_identity.identity_data ->> 'preferred_username',
    v_identity.identity_data ->> 'user_name',
    v_identity.identity_data ->> 'login',
    v_identity.identity_data ->> 'username'
  ]) as candidate(candidate)
  where nullif(btrim(candidate), '') is not null
    and btrim(candidate) !~ '[[:space:]]';

  if cardinality(v_username_candidates) > 1 then
    raise invalid_parameter_value using message = 'ambiguous_external_user_handle';
  end if;

  v_username := v_username_candidates[1];

  if nullif(v_username, '') is not null and v_username !~ '[[:space:]]' then
    update private.profile_identifiers
    set revoked_at = clock_timestamp(),
        last_verified_at = clock_timestamp()
    where profile_id = v_profile_id
      and kind = 'external_user_handle'
      and issuer = v_provider_issuer
      and scheme_version = 1
      and normalized_value <> v_username
      and revoked_at is null;

    perform private.upsert_verified_identifier(
      v_profile_id,
      'external_user_handle',
      v_provider_issuer,
      1,
      v_username,
      coalesce(v_identity.created_at, clock_timestamp()),
      v_identity.user_id,
      v_identity.id::text
    );
  end if;

  if lower(coalesce(v_identity.identity_data ->> 'email_verified', 'false')) = 'true' then
    v_email := lower(btrim(v_identity.identity_data ->> 'email'));

    if nullif(v_email, '') is not null then
      update private.profile_identifiers
      set revoked_at = clock_timestamp(),
          last_verified_at = clock_timestamp()
      where profile_id = v_profile_id
        and kind = 'email'
        and issuer = v_provider_issuer
        and scheme_version = 1
        and normalized_value <> v_email
        and revoked_at is null;

      perform private.upsert_verified_identifier(
        v_profile_id,
        'email',
        v_provider_issuer,
        1,
        v_email,
        coalesce(v_identity.created_at, clock_timestamp()),
        v_identity.user_id,
        v_identity.id::text
      );
    end if;
  end if;

  return v_profile_id;
end
$function$;

COMMENT ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp with time zone, timestamp
  with time zone, text, private.course_membership_verification, private.course_offering_status, text, text, text, text, text) IS 'Publisher-only, retry-safe admission of optional GitHub course-definition configuration plus registration of a rolling offering and its initial owner. Existing configuration may be retargeted only before external access or repository work exists. Auth user creation remains outside SQL, and assignment publication remains release-backed.';

REVOKE ALL
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status, text, text, text, text, text)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status, text, text, text, text, text)
  TO "ainigma_publisher";

REVOKE ALL ON TABLE "private"."course_definition_external_email_domains" FROM "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."course_definition_external_email_domains" TO "ainigma_function_owner";

REVOKE ALL ON TABLE "private"."course_definition_external_groups" FROM "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."course_definition_external_groups" TO "ainigma_function_owner";
