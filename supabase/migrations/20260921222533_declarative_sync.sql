SET local check_function_bodies = off;

DROP FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
  WITH time zone, text, private.course_membership_verification, private.course_offering_status, text, text, text, text, text);

CREATE OR REPLACE FUNCTION private.configure_github_course_definition (
  p_course_definition_key     text,
  p_external_group_id         text,
  p_external_group_handle     text,
  p_repository_template_owner text,
  p_repository_template_name  text,
  p_invitation_email_domain   text DEFAULT NULL::text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
    'github',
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
    or v_definition.provider_issuer <> 'github'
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

ALTER FUNCTION "private"."configure_github_course_definition"(text, text, text, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.provision_live_course_offering (
  p_offering_key            text,
  p_course_definition_key   text,
  p_code                    text,
  p_owner_auth_user_id      uuid,
  p_starts_at               timestamp with time zone               DEFAULT NULL::timestamp WITH time zone,
  p_ends_at                 timestamp with time zone               DEFAULT NULL::timestamp WITH time zone,
  p_external_url            text                                   DEFAULT NULL::text,
  p_membership_verification private.course_membership_verification DEFAULT 'approval_only'::private.course_membership_verification,
  p_status                  private.course_offering_status         DEFAULT 'published'::private.course_offering_status
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

  -- Serialize retries for one offering key before checking and inserting the row.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('course-offering:' || p_offering_key, 0)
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
  WITH time zone, text, private.course_membership_verification, private.course_offering_status) OWNER TO "ainigma_function_owner";

COMMENT ON FUNCTION "private"."configure_github_course_definition"(text, text, text, text, text, text) IS 'Publisher-only, retry-safe admission of GitHub adapter configuration into the provider-neutral course-definition target. Exact retries are no-ops and this operation never retargets an existing definition.';

COMMENT ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp with time zone, timestamp
  with time zone, text, private.course_membership_verification, private.course_offering_status) IS 'Publisher-only, retry-safe registration of a rolling offering and its initial owner. A new offering starts without a synthetic release, follows deployed web content, and advances when a real compiler release is published. Auth user creation remains outside SQL, and assignment publication remains release-backed.';

REVOKE ALL ON FUNCTION "private"."configure_github_course_definition"(text, text, text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."configure_github_course_definition"(text, text, text, text, text, text) TO "ainigma_publisher";

REVOKE ALL
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status)
  TO "ainigma_publisher";

REVOKE ALL ON TABLE "private"."course_definition_external_groups" FROM "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."course_definition_external_groups" TO "ainigma_function_owner";
