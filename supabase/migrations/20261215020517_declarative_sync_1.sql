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

