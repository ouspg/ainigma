SET local check_function_bodies = off;

CREATE TABLE "private"."track_release_sources" (
  "track_release_id" uuid               NOT NULL,
  "inventory_digest" private.sha256_hex NOT NULL,
  CONSTRAINT "track_release_sources_pkey" PRIMARY KEY (track_release_id, inventory_digest)
);

ALTER TABLE "private"."track_release_sources"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."track_release_sources"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.get_task_work_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    input_schema_version integer,
    generation_id        uuid,
    task_key             text,
    task_version         text,
    backend              text,
    source_ref           text,
    source_digest        text,
    image_ref            text,
    image_digest         text,
    track_key            text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.task_generation_operations%rowtype;
  v_host private.worker_hosts%rowtype;
begin
  perform private.lock_active_participant(operation.offering_id, operation.profile_id)
  from private.task_generation_operations as operation where operation.operation_id = p_operation_id;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  select * into v_operation from private.task_generation_operations as operation
  where operation.operation_id = p_operation_id and operation.status = 'claimed'
    and private.holds_worker_lease(v_host, operation, p_lease_token) and operation.lease_expires_at > clock_timestamp()
    and v_host.status = 'active'
    and ((v_host.worker_kind = 'artifact_builder' and operation.operation_kind = 'build_task_artifact')
      or (v_host.worker_kind = 'instance_worker' and operation.operation_kind = 'provision_instance'));
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
  return query
  select 1, generation.generation_id, task.task_key::text,
    version.task_version::text, generation.backend::text,
    case when v_host.worker_kind = 'artifact_builder' then release.artifact_ref end,
    source.digest,
    case when v_host.worker_kind = 'instance_worker' then image.image_ref end,
    case when v_host.worker_kind = 'instance_worker' then image.image_digest end,
    task.track_key::text
  from private.task_generations as generation
  join private.tasks as task on task.id = generation.task_id
  join private.task_versions as version on version.id = generation.task_version_id
  join private.track_releases as release on release.id = generation.track_release_id
  left join lateral (
    select private.worker_release_source(v_host.worker_host_id, generation.track_release_id) as digest
    where v_host.worker_kind = 'artifact_builder'
  ) as source on true
  left join private.task_instance_images as image on image.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and (v_host.worker_kind <> 'artifact_builder'
      or (source.digest is not null
        and not exists (select 1 from private.managed_participants m
          where m.profile_id = generation.profile_id and m.deadline <= clock_timestamp())))
    and (
      v_host.worker_kind <> 'instance_worker'
      or (image.generation_id is not null
        and private.instance_worker_serves_generation(v_host.worker_host_id, generation.generation_id))
    )
    and private.worker_supports_task_version(v_host.worker_host_id, version.id);
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
end
$function$;

ALTER TABLE "private"."track_release_sources"
  ADD CONSTRAINT "track_release_sources_track_release_id_fkey" FOREIGN KEY (track_release_id) REFERENCES private.track_releases(id) ON DELETE RESTRICT;

CREATE TRIGGER track_release_sources_reject_mutation
  BEFORE DELETE OR UPDATE ON private.track_release_sources
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE POLICY "track_release_sources_function_access" ON "private"."track_release_sources"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

GRANT SELECT ON TABLE "private"."track_release_sources" TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_release_source (
  p_host_id    uuid,
  p_release_id uuid
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE(b.release_digest, r.track_release_digest)
  AS "coalesce"
    FROM (((private.worker_hosts h
      JOIN private.track_releases r ON ((r.id = worker_release_source.p_release_id)))
      LEFT JOIN private.worker_release_registrations b ON (((b.worker_host_id = h.worker_host_id) AND (b.process_generation = h.current_process_generation))))
      LEFT JOIN private.worker_task_support s ON (((s.worker_host_id = h.worker_host_id) AND (s.task_backend = 'instance'::private.task_backend))))
   WHERE ((h.worker_host_id = worker_release_source.p_host_id) AND (h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status = 'active'::private.worker_host_status) AND
         CASE
             WHEN (r.artifact_ref ~~ 'source://%'::text) THEN (private.builder_supports_track((s.labels)::jsonb, (r.track_key)::text) AND (((b.release_digest)::text = (r.track_release_digest)::text) OR (EXISTS ( SELECT
                FROM private.track_release_sources source
               WHERE ((source.track_release_id = r.id) AND ((source.inventory_digest)::text = (b.release_digest)::text))))))
             ELSE ((b.release_digest IS NULL) AND (NOT COALESCE(((s.labels)::jsonb ?| ARRAY['source_track'::text, 'source_catalog'::text]), false)))
         END)
   ORDER BY ((b.release_digest)::text = (r.track_release_digest)::text) DESC, b.release_digest
  LIMIT 1;
END;

CREATE OR REPLACE FUNCTION private.worker_builds_release (
  p_host_id    uuid,
  p_release_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (private.worker_release_source(p_host_id, p_release_id) IS NOT NULL);
END;

ALTER FUNCTION "private"."worker_release_source"(uuid, uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."worker_release_source"(uuid, uuid) FROM PUBLIC;
