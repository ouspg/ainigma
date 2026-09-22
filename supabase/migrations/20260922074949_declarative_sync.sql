SET local check_function_bodies = off;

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

COMMENT ON FUNCTION "private"."configure_github_course_definition"(text, text, text, text, text, text) IS 'Publisher-only, retry-safe admission of GitHub adapter configuration into the provider-neutral course-definition target. The identity issuer is the exact Supabase GitHub issuer https://api.github.com. Exact retries are no-ops and this operation never retargets an existing definition.';
