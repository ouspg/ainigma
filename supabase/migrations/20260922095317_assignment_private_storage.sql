SET local check_function_bodies = off;

ALTER TABLE "private"."assignment_generation_outputs"
  DROP CONSTRAINT "assignment_generation_outputs_check";

CREATE OR REPLACE FUNCTION private.assignment_download_object_name (
  p_generation_id uuid,
  p_output_key    text,
  p_object_digest text
)
  RETURNS text
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (((((p_generation_id)::text || '/'::text) || p_output_key) || '/'::text) || p_object_digest);
END;

ALTER FUNCTION "private"."assignment_download_object_name"(uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.can_download_assignment_object (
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
            FROM ((((private.assignment_generation_outputs output
              JOIN private.assignment_generations generation
                ON
                (((generation.generation_id = output.generation_id) AND (generation.profile_id = output.profile_id) AND (generation.assignment_id = output.assignment_id) AND
                (generation.course_id = output.course_id))))
              JOIN private.assignment_generation_artifacts artifact
                ON
                (((artifact.generation_id = output.generation_id) AND (artifact.profile_id = output.profile_id) AND (artifact.assignment_id = output.assignment_id) AND
                (artifact.course_id = output.course_id))))
              JOIN private.auth_user_links auth_link ON (((auth_link.profile_id = output.profile_id) AND (auth_link.auth_user_id = private.request_auth_user_id()))))
              JOIN public.course_memberships membership
                ON
                (((membership.course_id = output.course_id) AND (membership.profile_id = output.profile_id) AND (membership.role = 'learner'::private.course_membership_role) AND
                (membership.status = 'active'::private.course_membership_status))))
           WHERE
             ((output.output_kind = 'download'::private.assignment_generation_output_kind) AND (output.object_ref = can_download_assignment_object.p_object_name) AND
             (generation.slot = 'current'::private.assignment_generation_slot) AND (generation.status = 'ready'::private.assignment_generation_status))))), false)
  AS "coalesce";
END;

ALTER FUNCTION "private"."can_download_assignment_object"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.can_upload_assignment_download_object (
  p_bucket_id   text,
  p_object_name text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   COALESCE(((p_bucket_id = 'assignment-downloads'::text) AND (p_object_name ~
   '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[a-z][a-z0-9_-]{0,63}/[0-9a-f]{64}$'::text) AND (EXISTS ( SELECT 1
            FROM ((private.assignment_generation_operations operation
              JOIN private.assignment_generations generation
                ON
                (((generation.generation_id = operation.generation_id) AND (generation.profile_id = operation.profile_id) AND (generation.assignment_id = operation.assignment_id)
                AND (generation.course_id = operation.course_id))))
              JOIN private.worker_hosts host ON ((host.worker_host_id = operation.worker_host_id)))
           WHERE
             ((operation.operation_kind = 'build_assignment_artifact'::private.assignment_generation_operation_kind) AND (operation.status =
             'claimed'::private.assignment_generation_operation_status) AND (operation.lease_expires_at > statement_timestamp()) AND
             (operation.process_generation = host.current_process_generation) AND (host.status = 'active'::private.worker_host_status) AND
             (host.worker_kind = 'artifact_builder'::private.worker_kind) AND ((host.database_login_role)::text = (auth.jwt() ->> 'worker_login'::text)) AND
             (generation.slot = 'pending'::private.assignment_generation_slot) AND (generation.status = 'pending'::private.assignment_generation_status) AND
             (can_upload_assignment_download_object.p_object_name = private.assignment_download_object_name(generation.generation_id,
             split_part(can_upload_assignment_download_object.p_object_name, '/'::text, 2),
             split_part(can_upload_assignment_download_object.p_object_name, '/'::text, 3))))))), false)
  AS "coalesce";
END;

ALTER FUNCTION "private"."can_upload_assignment_download_object"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_generation_output (
  p_operation_id     uuid,
  p_lease_token      uuid,
  p_output_key       text,
  p_output_kind      text,
  p_object_ref       text   DEFAULT NULL::text,
  p_object_digest    text   DEFAULT NULL::text,
  p_size_bytes       bigint DEFAULT NULL::bigint,
  p_instruction_data jsonb  DEFAULT NULL::jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.assignment_generation_operations%rowtype;
  v_output private.assignment_generation_outputs%rowtype;
  v_output_kind private.assignment_generation_output_kind;
begin
  begin
    v_output_kind := p_output_kind::private.assignment_generation_output_kind;
  exception
    when invalid_text_representation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_output';
  end;

  perform 1 from private.get_assignment_work_input(p_operation_id, p_lease_token);
  select * into v_operation from private.assignment_generation_operations
  where operation_id = p_operation_id and operation_kind = 'build_assignment_artifact';
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;

  if v_output_kind = 'download'
    and (
      p_output_key is null
      or p_output_key !~ '^[a-z][a-z0-9_-]{0,63}$'
      or not private.valid_sha256_hex(p_object_digest)
      or p_object_ref is distinct from private.assignment_download_object_name(
        v_operation.generation_id, p_output_key, p_object_digest
      )
    )
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_download_object_ref';
  end if;

  insert into private.assignment_generation_outputs (
    generation_id, profile_id, assignment_id, course_id, operation_id,
    output_key, output_kind, object_ref, object_digest, size_bytes, instruction_data
  ) values (v_operation.generation_id, v_operation.profile_id, v_operation.assignment_id,
    v_operation.course_id, v_operation.operation_id, p_output_key, v_output_kind,
    p_object_ref, p_object_digest, p_size_bytes, p_instruction_data)
  on conflict (generation_id, output_key) do nothing returning * into v_output;
  if not found then
    select * into strict v_output from private.assignment_generation_outputs
    where generation_id = v_operation.generation_id and output_key = p_output_key;
    if v_output.output_kind is distinct from v_output_kind or v_output.object_ref is distinct from p_object_ref
      or v_output.object_digest is distinct from p_object_digest or v_output.size_bytes is distinct from p_size_bytes
      or v_output.instruction_data is distinct from p_instruction_data then
      raise sqlstate 'PT409' using message = 'assignment_output_conflict';
    end if;
  end if;
  return v_output.output_id;
end
$function$;

CREATE POLICY "assignment_downloads_learner_download" ON "storage"."objects"
  FOR SELECT
  TO "authenticated"
  USING
    (((bucket_id = 'assignment-downloads'::text) AND storage.allow_any_operation(ARRAY['object.get_authenticated_info'::text, 'object.get_authenticated'::text]) AND
    private.can_download_assignment_object(bucket_id, name)));

CREATE POLICY "assignment_downloads_worker_upload" ON "storage"."objects"
  FOR INSERT
  TO "ainigma_artifact_storage_uploader"
  WITH CHECK (((bucket_id = 'assignment-downloads'::text) AND private.can_upload_assignment_download_object(bucket_id, name)));

REVOKE ALL ON FUNCTION "private"."assignment_download_object_name"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."assignment_download_object_name"(uuid, text, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."can_download_assignment_object"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_download_assignment_object"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."can_upload_assignment_download_object"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_upload_assignment_download_object"(text, text) TO "ainigma_artifact_storage_uploader";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_artifact_storage_uploader";

GRANT USAGE ON SCHEMA "private" TO "ainigma_artifact_storage_uploader";

ALTER TABLE "private"."assignment_generation_outputs"
  ADD CONSTRAINT "assignment_generation_outputs_check" CHECK ((((output_kind = 'download'::private.assignment_generation_output_kind) AND (object_ref IS
    NOT NULL) AND (object_ref = btrim(object_ref)) AND ((char_length(object_ref) >= 1) AND (char_length(object_ref) <= 2048)) AND (object_ref !~ '[[:cntrl:]]'::text) AND
    private.valid_sha256_hex(object_digest) AND (object_ref = private.assignment_download_object_name(generation_id, output_key, object_digest)) AND (object_digest IS
    NOT NULL) AND (size_bytes IS
    NOT NULL) AND (size_bytes >= 0) AND (instruction_data IS NULL)) OR
    ((output_kind = 'instruction_data'::private.assignment_generation_output_kind) AND (object_ref IS NULL) AND (object_digest IS NULL) AND (size_bytes IS NULL) AND
    (instruction_data IS NOT NULL) AND (jsonb_typeof(instruction_data) = 'object'::text) AND (octet_length((instruction_data)::text) <= 65536))));
