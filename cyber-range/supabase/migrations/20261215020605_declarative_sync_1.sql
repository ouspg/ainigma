SET local check_function_bodies = off;

CREATE TABLE "private"."managed_ingress_grants" (
  "token_digest" private.sha256_digest    NOT NULL,
  "profile_id"   uuid                     NOT NULL,
  "instance_id"  uuid                     NOT NULL,
  "expires_at"   timestamp with time zone NOT NULL,
  CONSTRAINT "managed_ingress_grants_pkey" PRIMARY KEY (token_digest)
);

ALTER TABLE "private"."managed_ingress_grants"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."managed_ingress_grants"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."managed_offerings" (
  "offering_id" uuid NOT NULL,
  CONSTRAINT "managed_offerings_pkey" PRIMARY KEY (offering_id)
);

ALTER TABLE "private"."managed_offerings"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."managed_offerings"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."managed_participants" (
  "profile_id"  uuid                     NOT NULL,
  "offering_id" uuid                     NOT NULL,
  "deadline"    timestamp with time zone NOT NULL,
  "flag_key_id" uuid                     NOT NULL,
  CONSTRAINT "managed_participants_deadline_check" CHECK (isfinite(deadline)),
  CONSTRAINT "managed_participants_pkey" PRIMARY KEY (profile_id),
  CONSTRAINT "managed_participants_profile_id_deadline_key" UNIQUE (profile_id, deadline)
);

ALTER TABLE "private"."managed_participants"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."managed_participants"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."prebuilt_task_images" (
  "task_version_id" uuid               NOT NULL,
  "image_ref"       text               NOT NULL,
  CONSTRAINT "prebuilt_task_images_image_ref_check"
    CHECK ((((char_length(image_ref) >= 1) AND (char_length(image_ref) <= 2048)) AND (image_ref ~ '^file:///([a-zA-Z0-9_-][a-zA-Z0-9._-]*/)*[a-zA-Z0-9_-][a-zA-Z0-9._-]*$'::text))),
  CONSTRAINT "prebuilt_task_images_pkey" PRIMARY KEY (task_version_id),
  "image_digest"    private.sha256_hex NOT NULL
);

ALTER TABLE "private"."prebuilt_task_images"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."prebuilt_task_images"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_agents" (
  "agent_id"  uuid              NOT NULL DEFAULT gen_random_uuid(),
  "name"      text              NOT NULL,
  "track_key" private.track_key NOT NULL,
  "enabled"   boolean           NOT NULL DEFAULT true,
  CONSTRAINT "range_agents_name_check" CHECK ((((char_length(name) >= 1) AND (char_length(name) <= 64)) AND (name = btrim(name)))),
  CONSTRAINT "range_agents_pkey" PRIMARY KEY (agent_id),
  CONSTRAINT "range_agents_track_key_name_key" UNIQUE (track_key, name)
);

ALTER TABLE "private"."range_agents"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_agents"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_audit" (
  "event_id"    uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "occurred_at" timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "action"      text                     NOT NULL,
  "actor_id"    uuid,
  "resource_id" uuid                     NOT NULL,
  CONSTRAINT "range_audit_pkey" PRIMARY KEY (event_id)
);

ALTER TABLE "private"."range_audit"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_audit"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_keys" (
  "key_id"     uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "agent_id"   uuid                     NOT NULL,
  "verifier"   bytea                    NOT NULL,
  "expires_at" timestamp with time zone NOT NULL DEFAULT (clock_timestamp() + '30 days'::interval),
  "revoked_at" timestamp with time zone,
  CONSTRAINT "range_keys_pkey" PRIMARY KEY (key_id),
  CONSTRAINT "range_keys_verifier_key" UNIQUE (verifier)
);

ALTER TABLE "private"."range_keys"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_keys"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_manifests" (
  "track_key"        private.track_key  NOT NULL,
  "source_revision"  text               NOT NULL,
  "image_ref"        text               NOT NULL,
  "duration_seconds" integer            NOT NULL,
  "task"             jsonb              NOT NULL,
  "policy"           jsonb              NOT NULL,
  CONSTRAINT "range_manifests_duration_seconds_check" CHECK (((duration_seconds >= 10) AND (duration_seconds <= 3600))),
  CONSTRAINT "range_manifests_source_revision_check" CHECK ((source_revision ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'::text)),
  "digest"           private.sha256_hex NOT NULL,
  "image_digest"     private.sha256_hex NOT NULL,
  CONSTRAINT "range_manifests_check1"
    CHECK
    (((digest)::text = encode(sha256(convert_to((jsonb_build_array(track_key, source_revision, image_digest, image_ref, duration_seconds, task, policy))::text, 'UTF8'::name)),
    'hex'::text))),
  CONSTRAINT "range_manifests_check" CHECK ((image_ref = (('file:///var/lib/ainigma-artifacts/'::text || (image_digest)::text) || '.tar'::text))),
  CONSTRAINT "range_manifests_pkey" PRIMARY KEY (digest)
);

ALTER TABLE "private"."range_manifests"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_manifests"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_operators" (
  "user_id"   uuid              NOT NULL,
  "track_key" private.track_key NOT NULL,
  "enabled"   boolean           NOT NULL DEFAULT true,
  CONSTRAINT "range_operators_pkey" PRIMARY KEY (user_id)
);

ALTER TABLE "private"."range_operators"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_operators"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_releases" (
  "release_id"  uuid               NOT NULL,
  "offering_id" uuid               NOT NULL,
  "task_id"     uuid               NOT NULL,
  CONSTRAINT "range_releases_offering_id_key" UNIQUE (offering_id),
  CONSTRAINT "range_releases_pkey" PRIMARY KEY (release_id),
  CONSTRAINT "range_releases_task_id_key" UNIQUE (task_id),
  "digest"      private.sha256_hex NOT NULL,
  CONSTRAINT "range_releases_digest_key" UNIQUE (digest)
);

ALTER TABLE "private"."range_releases"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_releases"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_requests" (
  "agent_id"      uuid   NOT NULL,
  "operation"     text   NOT NULL,
  "request_id"    uuid   NOT NULL,
  "pepper_id"     uuid   NOT NULL,
  "fingerprint"   bytea  NOT NULL,
  "result"        jsonb  NOT NULL,
  "key_id"        uuid   NOT NULL,
  "run_id"        uuid   NOT NULL,
  "submission_id" uuid,
  "sequence"      bigint,
  CONSTRAINT "range_requests_check1" CHECK (((submission_id IS NULL) OR (sequence IS NOT NULL))),
  CONSTRAINT "range_requests_check" CHECK (((operation = 'submit'::text) = (submission_id IS NOT NULL))),
  CONSTRAINT "range_requests_operation_check" CHECK ((operation = ANY (ARRAY['start'::text, 'target'::text, 'submit'::text, 'close'::text]))),
  CONSTRAINT "range_requests_pkey" PRIMARY KEY (agent_id, operation, request_id),
  CONSTRAINT "range_requests_submission_id_key" UNIQUE (submission_id)
);

ALTER TABLE "private"."range_requests"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_requests"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_runs" (
  "run_id"      uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "release_id"  uuid                     NOT NULL,
  "agent_id"    uuid                     NOT NULL,
  "profile_id"  uuid                     NOT NULL,
  "started_at"  timestamp with time zone NOT NULL,
  "deadline_at" timestamp with time zone NOT NULL,
  "status"      text                     NOT NULL DEFAULT 'running'::text,
  "closed_at"   timestamp with time zone,
  CONSTRAINT "range_runs_check1" CHECK (((closed_at IS NULL) = (status = 'running'::text))),
  CONSTRAINT "range_runs_check" CHECK ((deadline_at > started_at)),
  CONSTRAINT "range_runs_pkey" PRIMARY KEY (run_id),
  CONSTRAINT "range_runs_profile_id_key" UNIQUE (profile_id),
  CONSTRAINT "range_runs_status_check" CHECK ((status = ANY (ARRAY['running'::text, 'completed'::text, 'cancelled'::text, 'expired'::text])))
);

ALTER TABLE "private"."range_runs"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_runs"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_sessions" (
  "verifier"         bytea                    NOT NULL,
  "user_id"          uuid                     NOT NULL,
  "session_id"       uuid                     NOT NULL,
  "factor_id"        uuid                     NOT NULL,
  "password_version" bytea                    NOT NULL,
  "created_at"       timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "last_seen"        timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "range_sessions_pkey" PRIMARY KEY (verifier),
  CONSTRAINT "range_sessions_session_id_key" UNIQUE (session_id)
);

ALTER TABLE "private"."range_sessions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_sessions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_snapshots" (
  "run_id"         uuid                     NOT NULL,
  "sequence"       bigint                   NOT NULL,
  "schema_version" integer                  NOT NULL DEFAULT 1,
  "captured_at"    timestamp with time zone NOT NULL,
  "received_at"    timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "counters"       jsonb                    NOT NULL,
  CONSTRAINT "range_snapshots_captured_at_check" CHECK (isfinite(captured_at)),
  CONSTRAINT "range_snapshots_pkey" PRIMARY KEY (run_id, SEQUENCE),
  CONSTRAINT "range_snapshots_sequence_check" CHECK (((sequence >= 1) AND (sequence <= '9007199254740991'::bigint)))
);

ALTER TABLE "private"."range_snapshots"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_snapshots"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_target_tokens" (
  "run_id"     uuid                     NOT NULL,
  "key_id"     uuid                     NOT NULL,
  "verifier"   bytea                    NOT NULL,
  "expires_at" timestamp with time zone NOT NULL,
  CONSTRAINT "range_target_tokens_pkey" PRIMARY KEY (run_id, key_id),
  CONSTRAINT "range_target_tokens_verifier_key" UNIQUE (verifier)
);

ALTER TABLE "private"."range_target_tokens"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_target_tokens"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_flag_keys" (
  "vault_secret_id" uuid                     NOT NULL,
  "key_commitment"  private.sha256_digest    NOT NULL,
  "created_at"      timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "task_flag_keys_pkey" PRIMARY KEY (vault_secret_id)
);

ALTER TABLE "private"."task_flag_keys"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_flag_keys"
  FORCE ROW LEVEL SECURITY;

ALTER TABLE "private"."ingress_sessions"
  ALTER COLUMN "ticket_generation" DROP NOT NULL;

ALTER TYPE "private"."offering_membership_revocation_source" ADD VALUE 'managed_closure' AFTER 'eligibility_check';

