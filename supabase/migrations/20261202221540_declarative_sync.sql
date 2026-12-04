SET local check_function_bodies = off;

DROP POLICY "task_downloads_participant_download" ON "storage"."objects";

ALTER TABLE "private"."task_definitions"
  DROP CONSTRAINT "task_definitions_external_group_fkey";

ALTER TABLE "private"."track_releases"
  DROP CONSTRAINT "track_releases_external_group_fkey";

ALTER TABLE "public"."offerings"
  DROP CONSTRAINT "offerings_track_external_group_fkey";

DROP FUNCTION "private"."can_download_task_object"(text, text);

DROP VIEW "private"."active_participants";

CREATE TABLE "private"."tracks" (
  "track_key"  private.track_key        NOT NULL,
  "created_at" timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "tracks_pkey" PRIMARY KEY (track_key)
);

ALTER TABLE "private"."tracks"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."tracks"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.configure_github_track (
  p_track_key                 text,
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
  v_definition private.track_external_groups%rowtype;
begin
  perform private.register_track(p_track_key);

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
    p_track_key,
    'github',
    'https://api.github.com',
    p_external_group_id,
    p_external_group_handle,
    p_repository_template_owner,
    p_repository_template_name
  )
  on conflict (track_key) do nothing;

  select definition.*
  into strict v_definition
  from private.track_external_groups as definition
  where definition.track_key = p_track_key;

  if v_definition.provider_kind <> 'github'
    or v_definition.provider_issuer <> 'https://api.github.com'
    or v_definition.external_group_id <> p_external_group_id
    or v_definition.external_group_handle <> p_external_group_handle
    or v_definition.repository_template_owner <> p_repository_template_owner
    or v_definition.repository_template_name <> p_repository_template_name
  then
    raise sqlstate 'PT409' using message = 'track_external_configuration_conflict';
  end if;

  if p_invitation_email_domain is not null then
    insert into private.track_external_email_domains (
      track_key,
      domain_suffix
    )
    values (
      p_track_key,
      lower(btrim(p_invitation_email_domain))
    )
    on conflict (track_key, domain_suffix) do nothing;
  end if;
end
$function$;

CREATE OR REPLACE FUNCTION private.enqueue_offering_repository_provisioning (
  p_offering_id uuid,
  p_profile_id  uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_track_key text;
  v_access_request_id uuid;
  v_external_group_id text;
  v_external_group_handle text;
  v_repository_template_owner text;
  v_repository_template_name text;
begin
  select
    offering.track_key,
    request_row.id,
    organization.external_group_id,
    organization.external_group_handle,
    organization.repository_template_owner,
    organization.repository_template_name
  into
    v_track_key,
    v_access_request_id,
    v_external_group_id,
    v_external_group_handle,
    v_repository_template_owner,
    v_repository_template_name
  from public.offerings as offering
  join private.active_participants as participant
    on participant.offering_id = offering.id
   and participant.profile_id = p_profile_id
  join public.offering_memberships as membership
    on membership.offering_id = participant.offering_id
   and membership.profile_id = participant.profile_id
  join private.offering_access_requests as request_row
    on request_row.offering_id = offering.id
   and request_row.requester_profile_id = p_profile_id
   and request_row.id = membership.created_from_access_request_id
   and request_row.status = 'approved'
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.id = p_offering_id
    and offering.status = 'published'
    and (
      offering.membership_verification = 'approval_only'
      or exists (
        select 1
        from private.external_offering_access as access_row
        where access_row.offering_id = offering.id
          and access_row.profile_id = p_profile_id
          and access_row.state = 'active'
          and access_row.external_group_id = organization.external_group_id
          and access_row.external_group_handle = organization.external_group_handle
      )
    )
  for no key update of offering;

  if v_access_request_id is null then
    return false;
  end if;

  insert into private.offering_repository_provisioning (
    offering_id,
    profile_id,
    track_key,
    access_request_id,
    external_group_id,
    external_group_handle,
    repository_template_owner,
    repository_template_name
  ) values (
    p_offering_id,
    p_profile_id,
    v_track_key,
    v_access_request_id,
    v_external_group_id,
    v_external_group_handle,
    v_repository_template_owner,
    v_repository_template_name
  )
  on conflict (offering_id, profile_id) do update
  set access_request_id = excluded.access_request_id,
      state = (
        case when offering_repository_provisioning.state = 'ready' then 'ready' else 'queued' end
      )::private.repository_provisioning_state,
      lease_token = null, attempt_count = 0, last_error = null
  -- A new approved request starts over, and so does a job a revocation
  -- blocked once staff restore the membership: the lookup above admits only
  -- active, approved access. Other blocked jobs, such as exhausted ones, stay.
  where offering_repository_provisioning.access_request_id <> excluded.access_request_id
    or (offering_repository_provisioning.state = 'blocked'
      and offering_repository_provisioning.last_error = 'offering_membership_revoked');

  return true;
end
$function$;

CREATE OR REPLACE FUNCTION private.provision_live_offering (
  p_offering_key            text,
  p_track_key               text,
  p_code                    text,
  p_owner_auth_user_id      uuid,
  p_starts_at               timestamp with time zone                 DEFAULT NULL::timestamp WITH time zone,
  p_ends_at                 timestamp with time zone                 DEFAULT NULL::timestamp WITH time zone,
  p_external_url            text                                     DEFAULT NULL::text,
  p_membership_verification private.offering_membership_verification DEFAULT 'approval_only'::private.offering_membership_verification,
  p_status                  private.offering_status                  DEFAULT 'published'::private.offering_status
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering public.offerings%rowtype;
  v_offering_id uuid;
  v_owner_profile_id uuid;
  v_existing_owner_profile_id uuid;
begin
  if p_offering_key is null or p_offering_key = '' then
    raise sqlstate 'PT400' using message = 'offering_key_required';
  end if;

  if p_track_key is null or p_track_key = '' then
    raise sqlstate 'PT400' using message = 'track_key_required';
  end if;

  if p_owner_auth_user_id is null then
    raise sqlstate 'PT400' using message = 'owner_auth_user_id_required';
  end if;

  -- Serialize retries for one definition and offering pair before checking and inserting the row.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('offering:' || p_track_key || ':' || p_offering_key, 0)
  );

  if not exists (
    select 1
    from private.tracks as track
    where track.track_key = p_track_key
  ) then
    raise sqlstate 'PT404' using message = 'track_not_found';
  end if;

  v_owner_profile_id := private.ensure_auth_user_profile(p_owner_auth_user_id);

  select offering.*
  into v_offering
  from public.offerings as offering
  where offering.offering_key = p_offering_key
    and offering.track_key = p_track_key
  for no key update;

  if found then
    select membership.profile_id
    into v_existing_owner_profile_id
    from public.offering_memberships as membership
    where membership.offering_id = v_offering.id
      and membership.role = 'owner'
      and membership.status = 'active';

    if v_existing_owner_profile_id is null then
      raise sqlstate 'PT409' using message = 'offering_owner_missing';
    end if;

    if v_existing_owner_profile_id <> v_owner_profile_id then
      raise sqlstate 'PT409' using message = 'offering_owner_conflict';
    end if;

    return v_offering.id;
  end if;

  insert into public.offerings (
    offering_key,
    track_key,
    track_release_id,
    code,
    status,
    starts_at,
    ends_at,
    external_url,
    membership_verification
  )
  values (
    p_offering_key,
    p_track_key,
    null,
    p_code,
    p_status,
    p_starts_at,
    p_ends_at,
    p_external_url,
    p_membership_verification
  )
  returning id into v_offering_id;

  insert into public.offering_memberships (offering_id, profile_id, role, status)
  values (v_offering_id, v_owner_profile_id, 'owner', 'active');

  perform private.record_offering_membership_event(
    v_offering_id, v_owner_profile_id, null, null, 'owner', 'active', v_owner_profile_id,
    'initial rolling offering owner'
  );

  return v_offering_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.register_track (
  p_track_key text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_track_key is null or p_track_key = '' then
    raise sqlstate 'PT400' using message = 'track_key_required';
  end if;

  insert into private.tracks (track_key)
  values (p_track_key)
  on conflict (track_key) do nothing;
end
$function$;

ALTER FUNCTION "private"."register_track"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.reject_pending_access_requests()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  update private.offering_access_requests as request_row
  set status = 'rejected', decision_source = 'owner', decided_at = clock_timestamp(),
      decided_by = new.actor_profile_id,
      decision_reason = 'Offering membership ' || new.new_status::text || ' by offering staff'
  where request_row.offering_id = new.offering_id
    and request_row.requester_profile_id = new.profile_id
    and request_row.status = 'pending';
  return null;
end
$function$;

ALTER FUNCTION "private"."reject_pending_access_requests"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.transition_offering_membership (
  p_offering_id      uuid,
  p_profile_id       uuid,
  p_new_role         private.offering_membership_role,
  p_new_status       private.offering_membership_status,
  p_actor_profile_id uuid,
  p_reason           text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_membership public.offering_memberships%rowtype;
  v_actor_role private.offering_membership_role;
  v_active_owner_count integer;
begin
  if p_new_role is null or p_new_role not in ('owner', 'instructor', 'participant') then
    raise invalid_parameter_value using message = 'invalid_offering_membership_role';
  end if;

  if p_new_role = 'owner' then
    raise object_not_in_prerequisite_state using message = 'offering_owner_transfer_required';
  end if;

  perform 1 from public.offerings as offering where offering.id = p_offering_id for no key update;
  if not found then
    raise no_data_found using message = 'offering_not_found';
  end if;

  select membership.role
  into v_actor_role
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id
    and membership.profile_id = p_actor_profile_id
    and membership.status = 'active'
  for share;

  if v_actor_role is null
    or (
      p_new_role in ('owner', 'instructor')
      and v_actor_role <> 'owner'
    )
    or (
      p_new_role = 'participant'
      and v_actor_role not in ('owner', 'instructor')
    )
  then
    raise insufficient_privilege using message = 'offering_membership_admin_required';
  end if;

  select membership.*
  into v_membership
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id
    and membership.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'offering_membership_not_found';
  end if;

  if v_actor_role = 'instructor' and v_membership.role <> 'participant' then
    raise insufficient_privilege using message = 'offering_staff_admin_required';
  end if;

  -- Revoking a membership the external group already ended still changes it:
  -- the revocation becomes the staff's decision, which a request cannot undo.
  if v_membership.role = p_new_role and v_membership.status = p_new_status
    and (p_new_status <> 'revoked' or v_membership.revocation_source = 'offering_staff')
  then
    return;
  end if;

  if v_membership.role = 'owner'
    and v_membership.status = 'active'
    and (p_new_role <> 'owner' or p_new_status <> 'active')
  then
    select count(*)
    into v_active_owner_count
    from public.offering_memberships as membership
    where membership.offering_id = p_offering_id
      and membership.role = 'owner'
      and membership.status = 'active';

    if v_active_owner_count <= 1 then
      raise object_not_in_prerequisite_state using message = 'offering_requires_active_owner';
    end if;
  end if;

  update public.offering_memberships
  set role = p_new_role,
      status = p_new_status,
      suspended_at = case when p_new_status = 'suspended' then clock_timestamp() else null end,
      revoked_at = case when p_new_status = 'revoked' then clock_timestamp() else null end,
      -- Every caller acts for an active owner or instructor of the offering.
      revocation_source = case when p_new_status = 'revoked' then 'offering_staff'::private.offering_membership_revocation_source end
  where offering_id = p_offering_id
    and profile_id = p_profile_id;

  perform private.record_offering_membership_event(
    p_offering_id, p_profile_id, v_membership.role, v_membership.status,
    p_new_role, p_new_status, p_actor_profile_id, p_reason
  );
end
$function$;

ALTER TABLE "private"."task_definitions"
  ADD CONSTRAINT "task_definitions_track_fkey" FOREIGN KEY (track_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."track_external_groups"
  ADD CONSTRAINT "track_external_groups_track_key_fkey" FOREIGN KEY (track_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."track_releases"
  ADD CONSTRAINT "track_releases_track_fkey" FOREIGN KEY (track_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

ALTER TABLE "public"."offerings"
  ADD CONSTRAINT "offerings_track_fkey" FOREIGN KEY (track_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

CREATE VIEW "private"."active_participants" WITH (security_invoker=true) AS  SELECT offering_id,
    profile_id
   FROM public.offering_memberships membership
  WHERE ((role = 'participant'::private.offering_membership_role) AND (status = 'active'::private.offering_membership_status));

CREATE OR REPLACE FUNCTION private.can_download_task_object (
  p_bucket_id   text,
  p_object_name text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE(((p_bucket_id = 'assignment-downloads'::text) AND (EXISTS ( SELECT 1
            FROM ((((((private.task_generation_outputs output
              JOIN private.task_generations generation
                ON
                (((generation.generation_id = output.generation_id) AND (generation.profile_id = output.profile_id) AND (generation.task_id = output.task_id) AND
                (generation.offering_id = output.offering_id))))
              JOIN private.task_generation_artifacts artifact
                ON
                (((artifact.generation_id = output.generation_id) AND (artifact.profile_id = output.profile_id) AND (artifact.task_id = output.task_id) AND (artifact.offering_id =
                output.offering_id))))
              JOIN private.tasks task
                ON (((task.id = output.task_id) AND (task.task_version_id = generation.task_version_id) AND (task.availability = 'enabled'::private.task_availability))))
              JOIN public.offerings offering ON (((offering.id = output.offering_id) AND (offering.status = 'published'::private.offering_status))))
              JOIN private.auth_user_links auth_link ON (((auth_link.profile_id = output.profile_id) AND (auth_link.auth_user_id = private.request_auth_user_id()))))
              JOIN private.active_participants membership ON (((membership.offering_id = output.offering_id) AND (membership.profile_id = output.profile_id))))
           WHERE
             ((output.output_kind = 'download'::private.task_generation_output_kind) AND (output.object_ref = can_download_task_object.p_object_name) AND (generation.slot =
             'current'::private.task_generation_slot) AND (generation.status = 'ready'::private.task_generation_status))))), false)
  AS "coalesce";
END;

ALTER FUNCTION "private"."can_download_task_object"(text, text) OWNER TO "ainigma_function_owner";

CREATE TRIGGER offering_membership_events_reject_pending_access_requests
  AFTER INSERT ON private.offering_membership_events
  FOR EACH ROW
  WHEN (((new.new_status <> 'active'::private.offering_membership_status) AND (new.actor_profile_id IS NOT NULL)))
  EXECUTE FUNCTION private.reject_pending_access_requests();

CREATE TRIGGER tracks_reject_mutation
  BEFORE DELETE OR UPDATE ON private.tracks
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE POLICY "tracks_function_access" ON "private"."tracks"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_downloads_participant_download" ON "storage"."objects"
  FOR SELECT
  TO "authenticated"
  USING
    (((bucket_id = 'assignment-downloads'::text) AND storage.allow_any_operation(ARRAY['object.get_authenticated_info'::text, 'object.get_authenticated'::text,
    'object.sign'::text]) AND private.can_download_task_object(bucket_id, name)));

COMMENT ON FUNCTION "private"."register_track"(text) IS 'Retry-safe track registration. Deployments call it through their own provider setup; it has no direct grant.';

COMMENT ON TABLE "private"."tracks" IS 'Registered reusable tracks; the anchor for releases, task definitions and offerings.';

REVOKE ALL ON FUNCTION "private"."can_download_task_object"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_download_task_object"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."register_track"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reject_pending_access_requests"() FROM PUBLIC;

GRANT INSERT, SELECT ON TABLE "private"."tracks" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."active_participants" TO "ainigma_function_owner";
