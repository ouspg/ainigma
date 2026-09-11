SET local check_function_bodies = off;

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_group_id_check";

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_org_slug_check";

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_provider_issuer_check";

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_repository_template_name_chec";

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_repository_template_owner_che";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_attempt_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_group_handle_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_group_id_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_repository_id_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_repository_template_name_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_repository_template_owner_check";

ALTER TABLE "private"."course_roster_allowlist"
  DROP CONSTRAINT "course_roster_allowlist_issuer_check";

ALTER TABLE "private"."course_roster_allowlist"
  DROP CONSTRAINT "course_roster_allowlist_scheme_check";

ALTER TABLE "private"."course_roster_allowlist"
  DROP CONSTRAINT "course_roster_allowlist_value_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_group_handle_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_group_id_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_invitation_id_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_invitation_target_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_membership_absences_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_user_id_check";

ALTER TABLE "private"."external_platform_webhook_events"
  DROP CONSTRAINT "external_platform_webhook_attempt_check";

ALTER TABLE "private"."profile_identifiers"
  DROP CONSTRAINT "profile_identifiers_issuer_check";

ALTER TABLE "private"."profile_identifiers"
  DROP CONSTRAINT "profile_identifiers_normalized_value_check";

ALTER TABLE "private"."profile_identifiers"
  DROP CONSTRAINT "profile_identifiers_provider_identity_id_check";

ALTER TABLE "private"."profile_identifiers"
  DROP CONSTRAINT "profile_identifiers_scheme_version_check";

DROP FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text);

DROP FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind);

DROP FUNCTION "private"."list_external_course_access_to_reconcile"();

DROP FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid);

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "external_group_handle" DROP DEFAULT;

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "external_group_handle" TYPE private.external_provider_group_handle USING "external_group_handle"::private.external_provider_group_handle;

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "external_group_id" DROP DEFAULT;

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "external_group_id" TYPE private.external_provider_opaque_id USING "external_group_id"::private.external_provider_opaque_id;

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "provider_issuer" DROP DEFAULT;

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "provider_issuer" TYPE private.external_provider_issuer USING "provider_issuer"::private.external_provider_issuer;

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "repository_template_name" DROP DEFAULT;

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "repository_template_name" TYPE private.repository_template_name USING "repository_template_name"::private.repository_template_name;

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "repository_template_owner" DROP DEFAULT;

ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "repository_template_owner" TYPE private.repository_template_owner USING "repository_template_owner"::private.repository_template_owner;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "attempt_count" DROP DEFAULT;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "attempt_count" TYPE private.nonnegative_integer USING "attempt_count"::private.nonnegative_integer;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "attempt_count" SET DEFAULT 0;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "external_group_handle" DROP DEFAULT;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "external_group_handle" TYPE private.external_provider_group_handle USING "external_group_handle"::private.external_provider_group_handle;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "external_group_id" DROP DEFAULT;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "external_group_id" TYPE private.external_provider_opaque_id USING "external_group_id"::private.external_provider_opaque_id;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "external_repository_id" DROP DEFAULT;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "external_repository_id" TYPE private.external_provider_opaque_id USING "external_repository_id"::private.external_provider_opaque_id;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "repository_template_name" DROP DEFAULT;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "repository_template_name" TYPE private.repository_template_name USING "repository_template_name"::private.repository_template_name;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "repository_template_owner" DROP DEFAULT;

ALTER TABLE "private"."course_repository_provisioning"
  ALTER COLUMN "repository_template_owner" TYPE private.repository_template_owner USING "repository_template_owner"::private.repository_template_owner;

ALTER TABLE "private"."course_roster_allowlist"
  ALTER COLUMN "identifier_issuer" DROP DEFAULT;

ALTER TABLE "private"."course_roster_allowlist"
  ALTER COLUMN "identifier_issuer" TYPE private.external_provider_issuer USING "identifier_issuer"::private.external_provider_issuer;

ALTER TABLE "private"."course_roster_allowlist"
  ALTER COLUMN "identifier_scheme_version" DROP DEFAULT;

ALTER TABLE "private"."course_roster_allowlist"
  ALTER COLUMN "identifier_scheme_version" TYPE private.positive_integer USING "identifier_scheme_version"::private.positive_integer;

ALTER TABLE "private"."course_roster_allowlist"
  ALTER COLUMN "normalized_identifier_value" DROP DEFAULT;

ALTER TABLE "private"."course_roster_allowlist"
  ALTER COLUMN "normalized_identifier_value" TYPE private.normalized_identifier_value USING "normalized_identifier_value"::private.normalized_identifier_value;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "consecutive_membership_absences" DROP DEFAULT;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "consecutive_membership_absences" TYPE private.nonnegative_integer USING "consecutive_membership_absences"::private.nonnegative_integer;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "consecutive_membership_absences" SET DEFAULT 0;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "external_group_handle" DROP DEFAULT;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "external_group_handle" TYPE private.external_provider_group_handle USING "external_group_handle"::private.external_provider_group_handle;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "external_group_id" DROP DEFAULT;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "external_group_id" TYPE private.external_provider_opaque_id USING "external_group_id"::private.external_provider_opaque_id;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "external_invitation_id" DROP DEFAULT;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "external_invitation_id" TYPE private.external_provider_opaque_id USING "external_invitation_id"::private.external_provider_opaque_id;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "external_user_id" DROP DEFAULT;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "external_user_id" TYPE private.external_provider_opaque_id USING "external_user_id"::private.external_provider_opaque_id;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "invitation_target" DROP DEFAULT;

ALTER TABLE "private"."external_course_access"
  ALTER COLUMN "invitation_target" TYPE private.normalized_identifier_value USING "invitation_target"::private.normalized_identifier_value;

ALTER TABLE "private"."external_platform_webhook_events"
  ALTER COLUMN "attempt_count" DROP DEFAULT;

ALTER TABLE "private"."external_platform_webhook_events"
  ALTER COLUMN "attempt_count" TYPE private.nonnegative_integer USING "attempt_count"::private.nonnegative_integer;

ALTER TABLE "private"."external_platform_webhook_events"
  ALTER COLUMN "attempt_count" SET DEFAULT 0;

ALTER TABLE "private"."profile_identifiers"
  ALTER COLUMN "issuer" DROP DEFAULT;

ALTER TABLE "private"."profile_identifiers"
  ALTER COLUMN "issuer" TYPE private.external_provider_issuer USING "issuer"::private.external_provider_issuer;

ALTER TABLE "private"."profile_identifiers"
  ALTER COLUMN "normalized_value" DROP DEFAULT;

ALTER TABLE "private"."profile_identifiers"
  ALTER COLUMN "normalized_value" TYPE private.normalized_identifier_value USING "normalized_value"::private.normalized_identifier_value;

ALTER TABLE "private"."profile_identifiers"
  ALTER COLUMN "provider_identity_id" DROP DEFAULT;

ALTER TABLE "private"."profile_identifiers"
  ALTER COLUMN "provider_identity_id" TYPE private.external_provider_opaque_id USING "provider_identity_id"::private.external_provider_opaque_id;

ALTER TABLE "private"."profile_identifiers"
  ALTER COLUMN "scheme_version" DROP DEFAULT;

ALTER TABLE "private"."profile_identifiers"
  ALTER COLUMN "scheme_version" TYPE private.positive_integer USING "scheme_version"::private.positive_integer;

CREATE OR REPLACE FUNCTION private.claim_course_repository_provisioning (
  p_limit         integer DEFAULT 25,
  p_course_id     uuid    DEFAULT NULL::uuid,
  p_profile_id    uuid    DEFAULT NULL::uuid,
  p_provider_kind text    DEFAULT NULL::text
)
  RETURNS TABLE (
    course_id                 uuid,
    profile_id                uuid,
    access_request_id         uuid,
    offering_key              text,
    provider_kind             text,
    provider_issuer           private.external_provider_issuer,
    external_group_id         private.external_provider_opaque_id,
    external_group_handle     private.external_provider_group_handle,
    repository_template_owner private.repository_template_owner,
    repository_template_name  private.repository_template_name,
    repository_name           text,
    external_repository_id    private.external_provider_opaque_id,
    external_repository_url   text,
    external_user_handle      text,
    external_user_id          private.external_provider_opaque_id,
    lease_token               uuid,
    attempt_count             private.nonnegative_integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_work record;
  v_job private.course_repository_provisioning%rowtype;
  v_context record;
  v_filter jsonb := jsonb_strip_nulls(jsonb_build_object(
    'course_id', p_course_id, 'profile_id', p_profile_id, 'provider_kind', p_provider_kind));
begin
  if p_limit is null or p_limit < 1 or p_limit > 100 then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_repository_claim_limit';
  end if;

  for i in 1..p_limit loop
    select * into v_work from private.read_work('course_repositories', v_filter);
    if not found then return; end if;
    select r.* into v_job from private.course_repository_provisioning r
    where r.work_message_id = v_work.message_id for update;
    if not found then
      perform private.finish_work('course_repositories', v_work.message_id, v_work.receipt);
      continue;
    end if;

    select c.offering_key, c.status as course_status, c.membership_verification,
      g.provider_kind, g.provider_issuer,
      m.status as membership_status, a.state as access_state,
      a.failure_code, a.last_checked_at,
      case when c.membership_verification = 'external_membership' then a.external_user_id
        else private.unique_active_profile_identifier(v_job.profile_id, 'external_user_id', g.provider_issuer)
      end as user_id,
      case when c.membership_verification = 'external_membership' then a.external_user_handle
        else private.unique_active_profile_identifier(v_job.profile_id, 'external_user_handle', g.provider_issuer)
      end as user_handle
    into v_context
    from public.courses c
    join private.course_definition_external_groups g on g.course_definition_key = c.course_definition_key
    join private.course_access_requests r on r.id = v_job.access_request_id and r.status = 'approved'
    join public.course_memberships m on m.course_id = c.id and m.profile_id = v_job.profile_id
      and m.created_from_access_request_id = r.id
    left join private.external_course_access a on a.course_id = c.id and a.profile_id = v_job.profile_id
      and a.access_request_id = r.id
      and a.external_group_id = v_job.external_group_id
      and a.external_group_handle = v_job.external_group_handle
    where c.id = v_job.course_id;

    if not found or v_context.membership_status <> 'active' or v_context.course_status <> 'published'
      or (v_context.membership_verification = 'external_membership' and v_context.access_state = 'revoked')
      or v_job.attempt_count >= 8
      or v_job.state in ('ready', 'blocked') then
      if v_job.state not in ('ready', 'blocked') then
        update private.course_repository_provisioning r
        set state = 'blocked', last_error = 'repository_access_or_attempts_exhausted', lease_token = null
        where r.course_id = v_job.course_id and r.profile_id = v_job.profile_id;
      end if;
      perform private.finish_work('course_repositories', v_work.message_id, v_work.receipt);
      continue;
    end if;
    if v_context.user_id is null or v_context.user_handle is null
      or (v_context.membership_verification = 'external_membership' and
        (v_context.access_state is distinct from 'active' or v_context.failure_code is not null
         or v_context.last_checked_at is null
         or v_context.last_checked_at < clock_timestamp() - interval '5 minutes')) then
      -- Waiting for identity/reconciliation is not a provisioning attempt.
      perform private.finish_work('course_repositories', v_work.message_id, v_work.receipt, 30);
      continue;
    end if;

    update private.course_repository_provisioning r
    set state = 'provisioning', lease_token = gen_random_uuid(), work_receipt = v_work.receipt,
      attempt_count = r.attempt_count + 1, last_error = null,
      repository_name = coalesce(r.repository_name,
        case when char_length('submissions-' || v_context.offering_key || '-' || v_context.user_handle) <= 100
          then 'submissions-' || v_context.offering_key || '-' || v_context.user_handle
          else 'submissions-' || left(v_context.offering_key, 58) || '-' ||
            right(encode(extensions.digest(v_context.offering_key || ':' || v_context.user_handle, 'sha256'), 'hex'), 8) || '-' ||
            left(v_context.user_handle, 20) end)
    where r.course_id = v_job.course_id and r.profile_id = v_job.profile_id
    returning r.* into v_job;

    return query select v_job.course_id, v_job.profile_id, v_job.access_request_id,
      v_context.offering_key, v_context.provider_kind::text, v_context.provider_issuer,
      v_job.external_group_id, v_job.external_group_handle,
      v_job.repository_template_owner, v_job.repository_template_name,
      v_job.repository_name, v_job.external_repository_id, v_job.external_repository_url,
      v_context.user_handle, v_context.user_id::private.external_provider_opaque_id,
      v_job.lease_token, v_job.attempt_count;
  end loop;
end
$function$;

ALTER FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_external_platform_webhook (
  p_provider_kind private.external_provider_kind
)
  RETURNS TABLE (
    provider_kind text,
    delivery_id   text,
    event_name    text,
    action        text,
    lease_token   uuid,
    attempt_count private.nonnegative_integer,
    payload       jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_work record;
begin
  if p_provider_kind is null then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_provider_kind';
  end if;
  for i in 1..25 loop
    select * into v_work from private.read_work('external_webhooks',
      jsonb_build_object('provider_kind', p_provider_kind));
    if not found then return; end if;
    if v_work.receipt > 8 then
      update private.external_platform_webhook_events w
      set state = 'blocked', lease_token = null, last_error = 'webhook_attempts_exhausted'
      where w.work_message_id = v_work.message_id;
      perform private.finish_work('external_webhooks', v_work.message_id, v_work.receipt);
      continue;
    end if;
    return query update private.external_platform_webhook_events w
      set state = 'processing', lease_token = gen_random_uuid(),
          attempt_count = v_work.receipt, work_receipt = v_work.receipt
      where w.work_message_id = v_work.message_id
      returning w.provider_kind::text, w.delivery_id::text, w.event_name::text,
        w.action::text, w.lease_token, w.attempt_count, w.payload;
    if found then return; end if;
    perform private.finish_work('external_webhooks', v_work.message_id, v_work.receipt);
  end loop;
end
$function$;

ALTER FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.list_external_course_access_to_reconcile()
  RETURNS TABLE (
    course_id                      uuid,
    profile_id                     uuid,
    access_request_id              uuid,
    offering_key                   text,
    provider_kind                  text,
    provider_issuer                private.external_provider_issuer,
    expected_external_group_id     private.external_provider_opaque_id,
    expected_external_group_handle private.external_provider_group_handle,
    external_user_id               private.external_provider_opaque_id,
    external_user_handle           text,
    external_invitation_id         private.external_provider_opaque_id,
    external_email                 private.normalized_identifier_value,
    invitation_method              private.external_invitation_method,
    invitation_target              private.normalized_identifier_value,
    state                          private.external_course_access_state,
    invitation_expired             boolean
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT access_row.course_id,
     access_row.profile_id,
     access_row.access_request_id,
     course.offering_key,
     organization.provider_kind,
     organization.provider_issuer,
     organization.external_group_id,
     organization.external_group_handle,
     access_row.external_user_id,
     access_row.external_user_handle,
     access_row.external_invitation_id,
     email.normalized_value,
     access_row.invitation_method,
     access_row.invitation_target,
     access_row.state,
     COALESCE(((access_row.invited_at + make_interval(days => organization.invitation_retention_days)) <= clock_timestamp()), false)
  AS "coalesce"
    FROM ((((private.external_course_access access_row
      JOIN private.course_access_requests request_row ON (((request_row.id = access_row.access_request_id) AND (request_row.course_id = access_row.course_id) AND (request_row.requester_profile_id = access_row.profile_id))))
      JOIN public.courses course ON ((course.id = access_row.course_id)))
      JOIN private.course_definition_external_groups organization ON ((organization.course_definition_key = course.course_definition_key)))
      LEFT JOIN LATERAL ( SELECT private.unique_active_profile_identifier(access_row.profile_id, 'email'::text, (organization.provider_issuer)::text) AS normalized_value) email ON (true))
   WHERE ((request_row.status = 'approved'::private.course_access_request_status) AND (course.status = 'published'::private.course_offering_status) AND (course.membership_verification = 'external_membership'::private.course_membership_verification) AND (access_row.state <> 'revoked'::private.external_course_access_state) AND (access_row.failure_code IS DISTINCT FROM 'invitation_expired'::text) AND (NOT (EXISTS ( SELECT 1
            FROM public.course_memberships m
           WHERE ((m.course_id = access_row.course_id) AND (m.profile_id = access_row.profile_id) AND (m.status <> 'active'::private.course_membership_status) AND (m.created_from_access_request_id = access_row.access_request_id))))));
END;

ALTER FUNCTION "private"."list_external_course_access_to_reconcile"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.repository_provisioning_identity (
  p_course_id   uuid,
  p_profile_id  uuid,
  p_lease_token uuid
)
  RETURNS private.external_provider_opaque_id
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (private.unique_active_profile_identifier(repository_provisioning_identity.p_profile_id, 'external_user_id'::text,
   (g.provider_issuer)::text))::private.external_provider_opaque_id
  AS unique_active_profile_identifier
    FROM ((((private.course_repository_provisioning j
      JOIN public.courses c ON (((c.id = j.course_id) AND (c.status = 'published'::private.course_offering_status))))
      JOIN private.course_definition_external_groups g ON ((g.course_definition_key = c.course_definition_key)))
      JOIN public.course_memberships m ON (((m.course_id = j.course_id) AND (m.profile_id = j.profile_id) AND (m.status = 'active'::private.course_membership_status) AND (m.created_from_access_request_id = j.access_request_id))))
      JOIN private.course_access_requests r ON (((r.id = j.access_request_id) AND (r.status = 'approved'::private.course_access_request_status))))
   WHERE ((j.course_id = repository_provisioning_identity.p_course_id) AND (j.profile_id = repository_provisioning_identity.p_profile_id) AND (j.state = 'provisioning'::text) AND (j.lease_token = repository_provisioning_identity.p_lease_token) AND private.lock_work('course_repositories'::text, j.work_message_id, j.work_receipt) AND ((c.membership_verification = 'approval_only'::private.course_membership_verification) OR (EXISTS ( SELECT 1
            FROM private.external_course_access a
           WHERE ((a.course_id = j.course_id) AND (a.profile_id = j.profile_id) AND (a.access_request_id = j.access_request_id) AND (a.state = 'active'::private.external_course_access_state) AND (a.failure_code IS NULL))))));
END;

ALTER FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."list_external_course_access_to_reconcile"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."list_external_course_access_to_reconcile"() TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) TO "ainigma_external_provisioning_worker";
