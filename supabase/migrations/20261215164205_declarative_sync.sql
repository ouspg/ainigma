SET local check_function_bodies = off;

ALTER TABLE "private"."worker_release_registrations"
  DROP CONSTRAINT "worker_release_registrations_pkey";

CREATE TABLE "private"."managed_track_members" (
  "track_key" private.track_key NOT NULL,
  "scope_key" private.track_key NOT NULL,
  CONSTRAINT "managed_track_members_check" CHECK (((track_key)::text <> (scope_key)::text)),
  CONSTRAINT "managed_track_members_pkey" PRIMARY KEY (track_key)
);

ALTER TABLE "private"."managed_track_members"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."managed_track_members"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.builder_supports_track (
  p_labels jsonb,
  p_track  text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (p_labels ? 'source_catalog'::text) THEN ((NOT (p_labels ? 'source_track'::text)) AND (EXISTS ( SELECT
                FROM private.managed_track_members
               WHERE
                 (((managed_track_members.track_key)::text = builder_supports_track.p_track) AND ((managed_track_members.scope_key)::text = (builder_supports_track.p_labels ->>
                 'source_catalog'::text))))))
             ELSE COALESCE(((p_labels ->> 'source_track'::text) = p_track), false)
         END
  AS "coalesce";
END;

ALTER FUNCTION "private"."builder_supports_track"(jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.managed_track_allowed (
  p_scope text,
  p_track text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((p_scope = p_track) OR (EXISTS ( SELECT
            FROM private.managed_track_members
           WHERE (((managed_track_members.track_key)::text = managed_track_allowed.p_track) AND ((managed_track_members.scope_key)::text = managed_track_allowed.p_scope)))));
END;

CREATE OR REPLACE FUNCTION private.instance_worker_serves_generation (
  p_worker_host_id uuid,
  p_generation_id  uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.worker_hosts host
              JOIN private.task_generations generation ON ((generation.generation_id = instance_worker_serves_generation.p_generation_id)))
              LEFT JOIN private.managed_worker_hosts scope USING (worker_host_id))
           WHERE
             ((host.worker_host_id = instance_worker_serves_generation.p_worker_host_id) AND (host.worker_kind = 'instance_worker'::private.worker_kind) AND (generation.backend =
             'instance'::private.task_backend) AND
             (((scope.worker_host_id IS NULL) AND (host.offering_id = generation.offering_id)) OR ((host.offering_id IS NULL) AND (EXISTS ( SELECT 1
                    FROM ((private.managed_participants participant
                      JOIN public.offerings offering ON ((offering.id = participant.offering_id)))
                      JOIN private.track_releases release ON ((release.id = offering.track_release_id)))
                   WHERE
                     ((participant.offering_id = generation.offering_id) AND (participant.profile_id = generation.profile_id) AND
                     private.managed_track_allowed((scope.track_key)::text, (offering.track_key)::text) AND (offering.track_release_id = generation.track_release_id) AND
                     (release.artifact_ref ~ '^source://sha256/[0-9a-f]{64}$'::text)))))))))
  AS "exists";
END;

ALTER FUNCTION "private"."managed_track_allowed"(text, text) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."managed_track_members"
  ADD CONSTRAINT "managed_track_members_scope_key_fkey" FOREIGN KEY (scope_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

CREATE TRIGGER managed_track_members_reject_mutation
  BEFORE DELETE OR UPDATE ON private.managed_track_members
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE POLICY "managed_track_members_function_access" ON "private"."managed_track_members"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

COMMENT ON TABLE "private"."managed_worker_hosts" IS 'Immutable sandbox scope for managed participants on a track or its catalog and pinned source releases.';

REVOKE ALL ON FUNCTION "private"."builder_supports_track"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."managed_track_allowed"(text, text) FROM PUBLIC;

GRANT SELECT ON TABLE "private"."managed_track_members" TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_builds_release (
  p_host_id    uuid,
  p_release_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (((private.worker_hosts h
              JOIN private.track_releases r ON ((r.id = worker_builds_release.p_release_id)))
              LEFT JOIN private.worker_release_registrations b ON (((b.worker_host_id = h.worker_host_id) AND (b.process_generation = h.current_process_generation))))
              LEFT JOIN private.worker_task_support s ON (((s.worker_host_id = h.worker_host_id) AND (s.task_backend = 'instance'::private.task_backend))))
           WHERE
             ((h.worker_host_id = worker_builds_release.p_host_id) AND (h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status =
             'active'::private.worker_host_status) AND
                 CASE
                     WHEN (r.artifact_ref ~~ 'source://%'::text) THEN
                       (((b.release_digest)::text = (r.track_release_digest)::text) AND private.builder_supports_track((s.labels)::jsonb, (r.track_key)::text))
                     ELSE ((b.release_digest IS NULL) AND (NOT COALESCE(((s.labels)::jsonb ?| ARRAY['source_track'::text, 'source_catalog'::text]), false)))
                 END)))
  AS "exists";
END;

ALTER TABLE "private"."worker_release_registrations"
  ADD CONSTRAINT "worker_release_registrations_pkey" PRIMARY KEY (worker_host_id, release_digest);
