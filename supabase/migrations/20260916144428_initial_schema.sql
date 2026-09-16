SET local check_function_bodies = off;

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON SEQUENCES FROM "anon";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON SEQUENCES FROM "authenticated";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON SEQUENCES FROM "service_role";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "anon";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "authenticated";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "service_role";

CREATE EXTENSION "pg_cron";

CREATE EXTENSION "pgmq";

CREATE TABLE "private"."assignment_bookmarks" (
  "profile_id"                   uuid                     NOT NULL,
  "assignment_id"                uuid                     NOT NULL,
  "course_id"                    uuid                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "course_definition_release_id" uuid                     NOT NULL,
  "assignment_definition_id"     uuid                     NOT NULL,
  "assignment_version_id"        uuid                     NOT NULL,
  "subpart_id"                   uuid                     NOT NULL,
  "completed"                    boolean                  NOT NULL,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_bookmarks_id_course_unique" UNIQUE (profile_id, assignment_id, course_id, subpart_id)
);

ALTER TABLE "private"."assignment_bookmarks"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_bookmarks"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_definitions" (
  "id"                    uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_definition_key" text                     NOT NULL,
  "created_at"            timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_definitions_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignment_definitions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_definitions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_generation_artifacts" (
  "generation_id"   uuid                     NOT NULL,
  "profile_id"      uuid                     NOT NULL,
  "assignment_id"   uuid                     NOT NULL,
  "course_id"       uuid                     NOT NULL,
  "operation_id"    uuid                     NOT NULL,
  "artifact_ref"    text                     NOT NULL,
  "artifact_digest" text                     NOT NULL,
  "committed_at"    timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_generation_artifacts_digest_check" CHECK ((artifact_digest ~ '^[0-9a-f]{64}$'::text)),
  CONSTRAINT "assignment_generation_artifacts_pkey" PRIMARY KEY (generation_id),
  CONSTRAINT "assignment_generation_artifacts_ref_check"
    CHECK (((artifact_ref = btrim(artifact_ref)) AND ((char_length(artifact_ref) >= 1) AND (char_length(artifact_ref) <= 2048)) AND (artifact_ref !~ '[[:cntrl:]]'::text)))
);

ALTER TABLE "private"."assignment_generation_artifacts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_generation_artifacts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_generation_operations" (
  "operation_id"       uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "generation_id"      uuid                     NOT NULL,
  "profile_id"         uuid                     NOT NULL,
  "assignment_id"      uuid                     NOT NULL,
  "course_id"          uuid                     NOT NULL,
  "worker_host_id"     uuid,
  "process_generation" uuid,
  "lease_token"        uuid,
  "lease_expires_at"   timestamp with time zone,
  "requested_at"       timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "claimed_at"         timestamp with time zone,
  "completed_at"       timestamp with time zone,
  "failed_at"          timestamp with time zone,
  "cancelled_at"       timestamp with time zone,
  "terminal_reason"    text,
  CONSTRAINT "assignment_generation_operations_pkey" PRIMARY KEY (operation_id),
  CONSTRAINT "assignment_generation_operations_reason_check"
    CHECK (((terminal_reason IS NULL) OR ((terminal_reason = btrim(terminal_reason)) AND ((char_length(terminal_reason) >= 1) AND (char_length(terminal_reason) <= 2000)))))
);

ALTER TABLE "private"."assignment_generation_operations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_generation_operations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_generation_outputs" (
  "output_id"        uuid   NOT NULL DEFAULT gen_random_uuid(),
  "generation_id"    uuid   NOT NULL,
  "profile_id"       uuid   NOT NULL,
  "assignment_id"    uuid   NOT NULL,
  "course_id"        uuid   NOT NULL,
  "operation_id"     uuid   NOT NULL,
  "output_key"       text   NOT NULL,
  "output_kind"      text   NOT NULL,
  "object_ref"       text,
  "object_digest"    text,
  "size_bytes"       bigint,
  "instruction_data" jsonb,
  CONSTRAINT "assignment_generation_outputs_check" CHECK ((((output_kind = 'download'::text) AND (object_ref IS
    NOT NULL) AND (object_ref = btrim(object_ref)) AND ((char_length(object_ref) >= 1) AND (char_length(object_ref) <= 2048)) AND (object_ref !~ '[[:cntrl:]]'::text) AND
    (object_digest ~ '^[0-9a-f]{64}$'::text) AND (object_digest IS NOT NULL) AND (size_bytes IS
    NOT NULL) AND (size_bytes >= 0) AND (instruction_data IS NULL)) OR
    ((output_kind = 'instruction_data'::text) AND (object_ref IS NULL) AND (object_digest IS NULL) AND (size_bytes IS NULL) AND (instruction_data IS
    NOT NULL) AND (jsonb_typeof(instruction_data) = 'object'::text) AND (octet_length((instruction_data)::text) <= 65536)))),
  CONSTRAINT "assignment_generation_outputs_generation_id_output_key_key" UNIQUE (generation_id, output_key),
  CONSTRAINT "assignment_generation_outputs_output_key_check" CHECK ((output_key ~ '^[a-z][a-z0-9_-]{0,63}$'::text)),
  CONSTRAINT "assignment_generation_outputs_output_kind_check" CHECK ((output_kind = ANY (ARRAY['download'::text, 'instruction_data'::text]))),
  CONSTRAINT "assignment_generation_outputs_pkey" PRIMARY KEY (output_id)
);

ALTER TABLE "private"."assignment_generation_outputs"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_generation_outputs"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_generations" (
  "generation_id"                uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "profile_id"                   uuid                     NOT NULL,
  "assignment_id"                uuid                     NOT NULL,
  "course_id"                    uuid                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "course_definition_release_id" uuid                     NOT NULL,
  "assignment_definition_id"     uuid                     NOT NULL,
  "assignment_version_id"        uuid                     NOT NULL,
  "requested_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "ready_at"                     timestamp with time zone,
  "failed_at"                    timestamp with time zone,
  "cancelled_at"                 timestamp with time zone,
  "superseded_at"                timestamp with time zone,
  "terminal_reason"              text,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_generations_id_tuple_unique" UNIQUE (generation_id, profile_id, assignment_id, course_id),
  CONSTRAINT "assignment_generations_pkey" PRIMARY KEY (generation_id),
  CONSTRAINT "assignment_generations_reason_check"
    CHECK (((terminal_reason IS NULL) OR ((terminal_reason = btrim(terminal_reason)) AND ((char_length(terminal_reason) >= 1) AND (char_length(terminal_reason) <= 2000)))))
);

ALTER TABLE "private"."assignment_generations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_generations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_grading_events" (
  "grading_event_id"             bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "profile_id"                   uuid                     NOT NULL,
  "assignment_id"                uuid                     NOT NULL,
  "course_id"                    uuid                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "course_definition_release_id" uuid                     NOT NULL,
  "assignment_definition_id"     uuid                     NOT NULL,
  "assignment_version_id"        uuid                     NOT NULL,
  "generation_id"                uuid                     NOT NULL,
  "subpart_id"                   uuid                     NOT NULL,
  "source_submission_id"         uuid,
  "reason"                       text,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_grading_events_pkey" PRIMARY KEY (grading_event_id),
  CONSTRAINT "assignment_grading_events_reason_check" CHECK (((reason IS NULL) OR ((reason = btrim(reason)) AND ((char_length(reason) >= 1) AND (char_length(reason) <= 2000)))))
);

ALTER TABLE "private"."assignment_grading_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_grading_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_group_deadline_events" (
  "id"                  bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "assignment_group_id" uuid                     NOT NULL,
  "course_id"           uuid                     NOT NULL,
  "target_profile_id"   uuid,
  "previous_deadline"   timestamp with time zone,
  "new_deadline"        timestamp with time zone NOT NULL,
  "effective_deadline"  timestamp with time zone NOT NULL,
  "actor_profile_id"    uuid                     NOT NULL,
  "reason"              text                     NOT NULL,
  "created_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_group_deadline_events_pkey" PRIMARY KEY (id),
  CONSTRAINT "assignment_group_deadline_events_reason_check" CHECK (((reason = btrim(reason)) AND ((char_length(reason) >= 1) AND (char_length(reason) <= 2000)))),
  CONSTRAINT "assignment_group_deadline_events_target_check" CHECK (((target_profile_id IS NULL) OR (target_profile_id <> actor_profile_id)))
);

ALTER TABLE "private"."assignment_group_deadline_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_group_deadline_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_group_learner_extensions" (
  "assignment_group_id" uuid                     NOT NULL,
  "course_id"           uuid                     NOT NULL,
  "profile_id"          uuid                     NOT NULL,
  "extended_until"      timestamp with time zone NOT NULL,
  "created_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_group_learner_extensions_id_course_profile_unique" UNIQUE (assignment_group_id, course_id, profile_id),
  CONSTRAINT "assignment_group_learner_extensions_pkey" PRIMARY KEY (assignment_group_id, profile_id)
);

ALTER TABLE "private"."assignment_group_learner_extensions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_group_learner_extensions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_groups" (
  "id"                  uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_id"           uuid                     NOT NULL,
  "submission_deadline" timestamp with time zone,
  "created_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_groups_id_course_unique" UNIQUE (id, course_id),
  CONSTRAINT "assignment_groups_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignment_groups"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_groups"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_learner_states" (
  "profile_id"           uuid                     NOT NULL,
  "assignment_id"        uuid                     NOT NULL,
  "course_id"            uuid                     NOT NULL,
  "started_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "generation_locked_at" timestamp with time zone,
  "created_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_learner_states_assignment_unique" UNIQUE (profile_id, assignment_id, course_id),
  CONSTRAINT "assignment_learner_states_lock_check" CHECK (((generation_locked_at IS NULL) OR (generation_locked_at >= started_at))),
  CONSTRAINT "assignment_learner_states_pkey" PRIMARY KEY (profile_id, assignment_id)
);

ALTER TABLE "private"."assignment_learner_states"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_learner_states"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_request_limits" (
  "profile_id"      uuid                       NOT NULL,
  "scope_key"       text                       NOT NULL,
  "recent_requests" timestamp with time zone[] NOT NULL DEFAULT '{}'::timestamp WITH time zone[],
  CONSTRAINT "assignment_request_limits_pkey" PRIMARY KEY (profile_id, scope_key),
  CONSTRAINT "assignment_request_limits_recent_requests_check" CHECK ((cardinality(recent_requests) <= 6)),
  CONSTRAINT "assignment_request_limits_scope_key_check" CHECK (((scope_key = 'generation'::text) OR (scope_key ~ '^submission:[0-9a-f-]{36}$'::text)))
);

ALTER TABLE "private"."assignment_request_limits"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_request_limits"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_submission_answers" (
  "submission_id"     uuid                     NOT NULL,
  "profile_id"        uuid                     NOT NULL,
  "assignment_id"     uuid                     NOT NULL,
  "course_id"         uuid                     NOT NULL,
  "submitted_answer"  text                     NOT NULL,
  "normalized_answer" text,
  "created_at"        timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_submission_answers_normalized_length_check" CHECK (((normalized_answer IS NULL) OR (octet_length(normalized_answer) <= 65536))),
  CONSTRAINT "assignment_submission_answers_pkey" PRIMARY KEY (submission_id),
  CONSTRAINT "assignment_submission_answers_raw_length_check" CHECK ((octet_length(submitted_answer) <= 65536))
);

ALTER TABLE "private"."assignment_submission_answers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_submission_answers"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_submissions" (
  "submission_id"                uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "profile_id"                   uuid                     NOT NULL,
  "assignment_id"                uuid                     NOT NULL,
  "course_id"                    uuid                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "course_definition_release_id" uuid                     NOT NULL,
  "assignment_definition_id"     uuid                     NOT NULL,
  "assignment_version_id"        uuid                     NOT NULL,
  "generation_id"                uuid                     NOT NULL,
  "subpart_id"                   uuid                     NOT NULL,
  "fingerprint_pepper_key_id"    uuid                     NOT NULL,
  "submission_fingerprint"       bytea                    NOT NULL,
  "verifier_id"                  uuid,
  "submitted_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "answer_retention_until"       timestamp with time zone NOT NULL,
  CONSTRAINT "assignment_submissions_fingerprint_check" CHECK ((octet_length(submission_fingerprint) = 32)),
  CONSTRAINT "assignment_submissions_id_tuple_unique" UNIQUE (submission_id, profile_id, assignment_id, course_id),
  CONSTRAINT "assignment_submissions_pkey" PRIMARY KEY (submission_id)
);

ALTER TABLE "private"."assignment_submissions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_submissions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_subpart_progress" (
  "profile_id"                   uuid                     NOT NULL,
  "assignment_id"                uuid                     NOT NULL,
  "course_id"                    uuid                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "course_definition_release_id" uuid                     NOT NULL,
  "assignment_definition_id"     uuid                     NOT NULL,
  "assignment_version_id"        uuid                     NOT NULL,
  "subpart_id"                   uuid                     NOT NULL,
  "source_generation_id"         uuid                     NOT NULL,
  "source_grading_event_id"      bigint                   NOT NULL,
  "verified_at"                  timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE "private"."assignment_subpart_progress"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_subpart_progress"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_verifier_peppers" (
  "pepper_key_id"   uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "vault_secret_id" uuid                     NOT NULL,
  "created_at"      timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "retired_at"      timestamp with time zone,
  CONSTRAINT "assignment_verifier_peppers_pkey" PRIMARY KEY (pepper_key_id),
  CONSTRAINT "assignment_verifier_peppers_vault_secret_id_key" UNIQUE (vault_secret_id)
);

ALTER TABLE "private"."assignment_verifier_peppers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_verifier_peppers"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_verifiers" (
  "verifier_id"              uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "assignment_version_id"    uuid                     NOT NULL,
  "assignment_definition_id" uuid                     NOT NULL,
  "subpart_id"               uuid                     NOT NULL,
  "generation_id"            uuid,
  "profile_id"               uuid,
  "assignment_id"            uuid,
  "course_id"                uuid,
  "pepper_key_id"            uuid                     NOT NULL,
  "expected_digest"          bytea                    NOT NULL,
  "created_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_verifiers_digest_check" CHECK ((octet_length(expected_digest) = 32)),
  CONSTRAINT "assignment_verifiers_pkey" PRIMARY KEY (verifier_id)
);

ALTER TABLE "private"."assignment_verifiers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_verifiers"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_version_subparts" (
  "id"                       uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "assignment_version_id"    uuid                     NOT NULL,
  "assignment_definition_id" uuid                     NOT NULL,
  "is_required"              boolean                  NOT NULL DEFAULT true,
  "created_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_version_subparts_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignment_version_subparts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_version_subparts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_versions" (
  "id"                       uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "assignment_definition_id" uuid                     NOT NULL,
  "course_definition_key"    text                     NOT NULL,
  "required_labels"          jsonb                    NOT NULL DEFAULT '{}'::jsonb,
  "content_digest"           text,
  "created_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_versions_content_digest_check" CHECK (((content_digest IS NULL) OR (content_digest ~ '^[0-9a-f]{64}$'::text))),
  CONSTRAINT "assignment_versions_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignment_versions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_versions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_vm_capacity" (
  "capacity_key" boolean                  NOT NULL DEFAULT true,
  "updated_at"   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_vm_capacity_pkey" PRIMARY KEY (capacity_key),
  CONSTRAINT "assignment_vm_capacity_singleton_check" CHECK (capacity_key)
);

ALTER TABLE "private"."assignment_vm_capacity"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_vm_capacity"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_vm_control_operations" (
  "control_operation_id"    uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "generation_id"           uuid                     NOT NULL,
  "profile_id"              uuid                     NOT NULL,
  "assignment_id"           uuid                     NOT NULL,
  "course_id"               uuid                     NOT NULL,
  "instance_id"             uuid                     NOT NULL,
  "instance_incarnation"    uuid                     NOT NULL,
  "successor_generation_id" uuid,
  "worker_host_id"          uuid,
  "process_generation"      uuid,
  "lease_token"             uuid,
  "lease_expires_at"        timestamp with time zone,
  "requested_at"            timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "claimed_at"              timestamp with time zone,
  "completed_at"            timestamp with time zone,
  "cancelled_at"            timestamp with time zone,
  "terminal_reason"         text,
  "updated_at"              timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_vm_control_operations_pkey" PRIMARY KEY (control_operation_id),
  CONSTRAINT "assignment_vm_control_reason_check"
    CHECK (((terminal_reason IS NULL) OR ((terminal_reason = btrim(terminal_reason)) AND ((char_length(terminal_reason) >= 1) AND (char_length(terminal_reason) <= 2000)))))
);

ALTER TABLE "private"."assignment_vm_control_operations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_vm_control_operations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_vm_instances" (
  "instance_id"              uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "generation_id"            uuid                     NOT NULL,
  "profile_id"               uuid                     NOT NULL,
  "assignment_id"            uuid                     NOT NULL,
  "course_id"                uuid                     NOT NULL,
  "operation_id"             uuid                     NOT NULL,
  "worker_host_id"           uuid                     NOT NULL,
  "process_generation"       uuid                     NOT NULL,
  "provision_lease_token"    uuid                     NOT NULL,
  "instance_incarnation"     uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "provider_instance_ref"    text,
  "connection_protocol"      text,
  "connection_host"          text,
  "connection_port"          integer,
  "authorized_at"            timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "provisioning_deadline_at" timestamp with time zone NOT NULL,
  "expires_at"               timestamp with time zone NOT NULL,
  "ready_at"                 timestamp with time zone,
  "stopped_at"               timestamp with time zone,
  "failure_reason"           text,
  "created_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_vm_instances_connection_check"
    CHECK
    ((((connection_protocol IS NULL) AND (connection_host IS NULL) AND (connection_port IS NULL)) OR ((connection_protocol = btrim(connection_protocol)) AND
    ((char_length(connection_protocol) >= 1) AND (char_length(connection_protocol) <= 32)) AND (connection_protocol ~ '^[A-Za-z][A-Za-z0-9+.-]*$'::text) AND
    (connection_host = btrim(connection_host)) AND ((char_length(connection_host) >= 1) AND (char_length(connection_host) <= 255)) AND
    (connection_host !~ '[[:cntrl:][:space:]]'::text) AND ((connection_port >= 1) AND (connection_port <= 65535))))),
  CONSTRAINT "assignment_vm_instances_expiry_check" CHECK (((provisioning_deadline_at > authorized_at) AND (expires_at > authorized_at))),
  CONSTRAINT "assignment_vm_instances_failure_reason_check"
    CHECK (((failure_reason IS NULL) OR ((failure_reason = btrim(failure_reason)) AND ((char_length(failure_reason) >= 1) AND (char_length(failure_reason) <= 2000))))),
  CONSTRAINT "assignment_vm_instances_generation_unique" UNIQUE (generation_id),
  CONSTRAINT "assignment_vm_instances_identity_unique" UNIQUE (instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id),
  CONSTRAINT "assignment_vm_instances_pkey" PRIMARY KEY (instance_id),
  CONSTRAINT "assignment_vm_instances_provider_ref_check"
    CHECK
    (((provider_instance_ref IS NULL) OR ((provider_instance_ref = btrim(provider_instance_ref)) AND ((char_length(provider_instance_ref) >= 1) AND
    (char_length(provider_instance_ref) <= 255)) AND (provider_instance_ref !~ '[[:cntrl:]]'::text))))
);

ALTER TABLE "private"."assignment_vm_instances"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_vm_instances"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignments" (
  "id"                           uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_id"                    uuid                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "course_definition_release_id" uuid                     NOT NULL,
  "assignment_definition_id"     uuid                     NOT NULL,
  "assignment_version_id"        uuid                     NOT NULL,
  "assignment_group_id"          uuid                     NOT NULL,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignments_id_course_unique" UNIQUE (id, course_id),
  CONSTRAINT "assignments_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignments"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignments"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."auth_user_links" (
  "auth_user_id" uuid                     NOT NULL,
  "profile_id"   uuid                     NOT NULL,
  "created_at"   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "auth_user_links_pkey" PRIMARY KEY (auth_user_id)
);

CREATE TABLE "private"."course_access_requests" (
  "id"                   uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_id"            uuid                     NOT NULL,
  "requester_profile_id" uuid                     NOT NULL,
  "reason"               text,
  "requested_at"         timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "decided_at"           timestamp with time zone,
  "decided_by"           uuid,
  "decision_reason"      text,
  CONSTRAINT "course_access_requests_id_course_profile_unique" UNIQUE (id, course_id, requester_profile_id),
  CONSTRAINT "course_access_requests_pkey" PRIMARY KEY (id),
  CONSTRAINT "course_access_requests_reason_check" CHECK (((reason IS NULL) OR ((reason = btrim(reason)) AND ((char_length(reason) >= 1) AND (char_length(reason) <= 2000)))))
);

ALTER TABLE "private"."course_access_requests"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_access_requests"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."course_definition_external_email_domains" (
  "course_definition_key" text NOT NULL,
  "domain_suffix"         text NOT NULL,
  CONSTRAINT "course_definition_external_email_domains_pkey" PRIMARY KEY (course_definition_key, domain_suffix),
  CONSTRAINT "course_definition_external_email_domains_suffix_check"
    CHECK
    (((domain_suffix = lower(btrim(domain_suffix))) AND (domain_suffix !~ '[[:space:]@]'::text) AND (domain_suffix !~ '(^[.]|[.]$|[.][.])'::text) AND (domain_suffix ~
    '^[a-z0-9-]+([.][a-z0-9-]+)*$'::text)))
);

CREATE TABLE "private"."course_definition_external_groups" (
  "course_definition_key"     text                     NOT NULL,
  "provider_kind"             text                     NOT NULL,
  "email_domain_enforced"     boolean                  NOT NULL DEFAULT true,
  "invitation_retention_days" integer                  NOT NULL DEFAULT 7,
  "created_at"                timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_definition_external_grou_invitation_retention_days_check" CHECK (((invitation_retention_days >= 1) AND (invitation_retention_days <= 365))),
  CONSTRAINT "course_definition_external_groups_pkey" PRIMARY KEY (course_definition_key)
);

CREATE TABLE "private"."course_definition_releases" (
  "id"                    uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_definition_key" text                     NOT NULL,
  "source_commit_sha"     text                     NOT NULL,
  "course_release_digest" text                     NOT NULL,
  "artifact_ref"          text                     NOT NULL,
  "created_at"            timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_definition_releases_artifact_ref_check"
    CHECK (((artifact_ref = btrim(artifact_ref)) AND ((char_length(artifact_ref) >= 1) AND (char_length(artifact_ref) <= 2048)))),
  CONSTRAINT "course_definition_releases_definition_digest_unique" UNIQUE (course_definition_key, course_release_digest),
  CONSTRAINT "course_definition_releases_digest_check" CHECK ((course_release_digest ~ '^[0-9a-f]{64}$'::text)),
  CONSTRAINT "course_definition_releases_id_definition_key_unique" UNIQUE (id, course_definition_key),
  CONSTRAINT "course_definition_releases_pkey" PRIMARY KEY (id),
  CONSTRAINT "course_definition_releases_source_commit_sha_check" CHECK ((source_commit_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'::text))
);

CREATE TABLE "private"."course_membership_events" (
  "id"               bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "course_id"        uuid                     NOT NULL,
  "profile_id"       uuid                     NOT NULL,
  "actor_profile_id" uuid,
  "reason"           text                     NOT NULL,
  "created_at"       timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_membership_events_pkey" PRIMARY KEY (id),
  CONSTRAINT "course_membership_events_reason_check" CHECK (((reason = btrim(reason)) AND ((char_length(reason) >= 1) AND (char_length(reason) <= 2000))))
);

CREATE TABLE "private"."course_release_assignments" (
  "course_definition_release_id" uuid                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "assignment_definition_id"     uuid                     NOT NULL,
  "assignment_version_id"        uuid                     NOT NULL,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_release_assignments_pkey" PRIMARY KEY (course_definition_release_id, assignment_definition_id)
);

ALTER TABLE "private"."course_release_assignments"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_release_assignments"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."course_repository_provisioning" (
  "course_id"               uuid                     NOT NULL,
  "profile_id"              uuid                     NOT NULL,
  "course_definition_key"   text                     NOT NULL,
  "access_request_id"       uuid                     NOT NULL,
  "repository_name"         text,
  "external_repository_url" text,
  "lease_token"             uuid,
  "work_message_id"         bigint,
  "work_receipt"            integer,
  "last_error"              text,
  "created_at"              timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"              timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_repository_provisioning_name_check"
    CHECK (((repository_name IS NULL) OR ((repository_name = btrim(repository_name)) AND ((char_length(repository_name) >= 1) AND (char_length(repository_name) <= 100))))),
  CONSTRAINT "course_repository_provisioning_pkey" PRIMARY KEY (course_id, profile_id),
  CONSTRAINT "course_repository_provisioning_url_check"
    CHECK
    (((external_repository_url IS NULL) OR ((external_repository_url = btrim(external_repository_url)) AND ((char_length(external_repository_url) >= 1) AND
    (char_length(external_repository_url) <= 2048)))))
);

ALTER TABLE "private"."course_repository_provisioning"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_repository_provisioning"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."course_roster_allowlist" (
  "id"          uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_id"   uuid                     NOT NULL,
  "source"      text                     NOT NULL,
  "imported_at" timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "imported_by" uuid,
  "revoked_at"  timestamp with time zone,
  CONSTRAINT "course_roster_allowlist_pkey" PRIMARY KEY (id),
  CONSTRAINT "course_roster_allowlist_source_check" CHECK (((source = btrim(source)) AND ((char_length(source) >= 1) AND (char_length(source) <= 255))))
);

ALTER TABLE "private"."course_roster_allowlist"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_roster_allowlist"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."external_course_access" (
  "course_id"            uuid                     NOT NULL,
  "profile_id"           uuid                     NOT NULL,
  "access_request_id"    uuid                     NOT NULL,
  "external_user_handle" text,
  "invited_at"           timestamp with time zone,
  "accepted_at"          timestamp with time zone,
  "last_checked_at"      timestamp with time zone,
  "failure_code"         text,
  "work_message_id"      bigint,
  CONSTRAINT "external_course_access_failure_check"
    CHECK (((failure_code IS NULL) OR ((failure_code = btrim(failure_code)) AND ((char_length(failure_code) >= 1) AND (char_length(failure_code) <= 255))))),
  CONSTRAINT "external_course_access_pkey" PRIMARY KEY (course_id, profile_id),
  CONSTRAINT "external_course_access_user_handle_check"
    CHECK
    (((external_user_handle IS NULL) OR ((external_user_handle = btrim(external_user_handle)) AND ((char_length(external_user_handle) >= 1) AND (char_length(external_user_handle)
    <= 255)) AND (external_user_handle !~ '[[:space:]]'::text))))
);

ALTER TABLE "private"."external_course_access"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."external_course_access"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."external_platform_webhook_events" (
  "payload"         jsonb                    NOT NULL,
  "lease_token"     uuid,
  "work_message_id" bigint,
  "work_receipt"    integer,
  "processed_at"    timestamp with time zone,
  "last_error"      text,
  "created_at"      timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"      timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "external_platform_webhook_payload_check" CHECK ((pg_column_size(payload) <= 1048576))
);

ALTER TABLE "private"."external_platform_webhook_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."external_platform_webhook_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."profile_identifiers" (
  "id"                  uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "profile_id"          uuid                     NOT NULL,
  "verified_at"         timestamp with time zone NOT NULL,
  "last_verified_at"    timestamp with time zone NOT NULL,
  "revoked_at"          timestamp with time zone,
  "source_auth_user_id" uuid,
  "created_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "profile_identifiers_pkey" PRIMARY KEY (id),
  CONSTRAINT "profile_identifiers_verification_window_check" CHECK (((last_verified_at >= verified_at) AND ((revoked_at IS NULL) OR (revoked_at >= verified_at))))
);

CREATE TABLE "private"."worker_assignment_support" (
  "worker_host_id" uuid                     NOT NULL,
  "labels"         jsonb                    NOT NULL DEFAULT '{}'::jsonb,
  "created_at"     timestamp with time zone NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE "private"."worker_assignment_support"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_assignment_support"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."worker_hosts" (
  "worker_host_id"             uuid                     NOT NULL,
  "database_login_role"        name                     NOT NULL,
  "host_label"                 text                     NOT NULL,
  "current_process_generation" uuid,
  "last_seen_at"               timestamp with time zone,
  "created_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "worker_hosts_database_login_role_key" UNIQUE (database_login_role),
  CONSTRAINT "worker_hosts_label_check" CHECK (((host_label = btrim(host_label)) AND ((char_length(host_label) >= 1) AND (char_length(host_label) <= 128)))),
  CONSTRAINT "worker_hosts_pkey" PRIMARY KEY (worker_host_id),
  CONSTRAINT "worker_hosts_role_name_check"
    CHECK
    ((((database_login_role)::text = btrim((database_login_role)::text)) AND ((database_login_role)::text !~ '[[:space:]]'::text) AND ((char_length((database_login_role)::text) >=
    1) AND (char_length((database_login_role)::text) <= 63))))
);

ALTER TABLE "private"."worker_hosts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_hosts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "public"."course_memberships" (
  "course_id"                      uuid                     NOT NULL,
  "profile_id"                     uuid                     NOT NULL,
  "created_at"                     timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "suspended_at"                   timestamp with time zone,
  "revoked_at"                     timestamp with time zone,
  "created_from_access_request_id" uuid,
  CONSTRAINT "course_memberships_pkey" PRIMARY KEY (course_id, profile_id)
);

ALTER TABLE "public"."course_memberships"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "public"."course_memberships"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "public"."courses" (
  "id"                           uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "offering_key"                 text                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "course_definition_release_id" uuid                     NOT NULL,
  "code"                         text                     NOT NULL,
  "starts_at"                    timestamp with time zone,
  "ends_at"                      timestamp with time zone,
  "external_url"                 text,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "courses_code_check" CHECK (((code = btrim(code)) AND ((char_length(code) >= 1) AND (char_length(code) <= 32)))),
  CONSTRAINT "courses_external_url_check" CHECK (((external_url IS NULL) OR ((char_length(external_url) <= 2048) AND (external_url ~ '^https?://'::text)))),
  CONSTRAINT "courses_id_definition_key_unique" UNIQUE (id, course_definition_key),
  CONSTRAINT "courses_offering_key_check" CHECK ((offering_key ~ '^[a-z][a-z0-9-]{2,127}$'::text)),
  CONSTRAINT "courses_offering_key_key" UNIQUE (offering_key),
  CONSTRAINT "courses_pkey" PRIMARY KEY (id),
  CONSTRAINT "courses_time_window_check" CHECK (((ends_at IS NULL) OR (starts_at IS NULL) OR (ends_at > starts_at)))
);

ALTER TABLE "public"."courses"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "public"."courses"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "public"."profiles" (
  "id"           uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "display_name" text                     NOT NULL DEFAULT 'Learner'::text,
  "created_at"   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "profiles_display_name_check"
    CHECK (((display_name IS NULL) OR ((display_name = btrim(display_name)) AND ((char_length(display_name) >= 1) AND (char_length(display_name) <= 100))))),
  CONSTRAINT "profiles_pkey" PRIMARY KEY (id)
);

ALTER TABLE "public"."profiles"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "public"."profiles"
  FORCE ROW LEVEL SECURITY;

CREATE DOMAIN "private"."assignment_answer_byte_limit" AS integer CONSTRAINT "assignment_answer_byte_limit_check"
  CHECK (((VALUE >= 1) AND (VALUE <= 65536)));

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "max_answer_bytes" private.assignment_answer_byte_limit;

CREATE DOMAIN "private"."assignment_capability" AS text CONSTRAINT "assignment_capability_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9:_-]{0,63}$'::text)));

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "required_capabilities" private.assignment_capability[] NOT NULL DEFAULT '{}'::private.assignment_capability[];

ALTER TABLE "private"."worker_assignment_support"
  ADD COLUMN "capabilities" private.assignment_capability[] NOT NULL DEFAULT '{}'::private.assignment_capability[];

CREATE DOMAIN "private"."assignment_group_key" AS text CONSTRAINT "assignment_group_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{1,63}$'::text)));

ALTER TABLE "private"."assignment_groups"
  ADD COLUMN "group_key" private.assignment_group_key NOT NULL;

CREATE DOMAIN "private"."assignment_idempotency_key" AS text CONSTRAINT "assignment_idempotency_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 8) AND (char_length(VALUE) <= 128)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."assignment_generations"
  ADD COLUMN "request_idempotency_key" private.assignment_idempotency_key NOT NULL;

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD COLUMN "idempotency_key" private.assignment_idempotency_key NOT NULL;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "idempotency_key" private.assignment_idempotency_key NOT NULL;

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD COLUMN "request_idempotency_key" private.assignment_idempotency_key NOT NULL;

CREATE DOMAIN "private"."assignment_key" AS text CONSTRAINT "assignment_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{2,127}$'::text)));

ALTER TABLE "private"."assignment_bookmarks"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_definitions"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_generations"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_verifiers"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignments"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."course_release_assignments"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

CREATE DOMAIN "private"."assignment_semver_range" AS text CONSTRAINT "assignment_semver_range_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:cntrl:]]'::text)));

ALTER TABLE "private"."worker_assignment_support"
  ADD COLUMN "assignment_version_range" private.assignment_semver_range NOT NULL;

CREATE DOMAIN "private"."assignment_semver" AS text CONSTRAINT "assignment_semver_check"
  CHECK
    (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 5) AND (char_length(VALUE) <= 255)) AND (VALUE ~
    '^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?$'::text)));

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "assignment_version" private.assignment_semver NOT NULL;

CREATE DOMAIN "private"."assignment_subpart_key" AS text CONSTRAINT "assignment_subpart_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{0,63}$'::text)));

ALTER TABLE "private"."assignment_bookmarks"
  ADD COLUMN "subpart_key" private.assignment_subpart_key NOT NULL;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "subpart_key" private.assignment_subpart_key NOT NULL;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "subpart_key" private.assignment_subpart_key NOT NULL;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD COLUMN "subpart_key" private.assignment_subpart_key NOT NULL;

ALTER TABLE "private"."assignment_verifiers"
  ADD COLUMN "subpart_key" private.assignment_subpart_key NOT NULL;

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "subpart_key" private.assignment_subpart_key NOT NULL;

CREATE DOMAIN "private"."course_definition_key" AS text CONSTRAINT "course_definition_key_check"
  CHECK ((VALUE ~ '^[a-z][a-z0-9-]{2,63}$'::text));

CREATE DOMAIN "private"."external_provider_group_handle" AS text CONSTRAINT "external_provider_group_handle_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255))));

ALTER TABLE "private"."course_definition_external_groups"
  ADD COLUMN "external_group_handle" private.external_provider_group_handle NOT NULL;

ALTER TABLE "private"."course_repository_provisioning"
  ADD COLUMN "external_group_handle" private.external_provider_group_handle NOT NULL;

ALTER TABLE "private"."external_course_access"
  ADD COLUMN "external_group_handle" private.external_provider_group_handle;

CREATE DOMAIN "private"."external_provider_issuer" AS text CONSTRAINT "external_provider_issuer_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."course_definition_external_groups"
  ADD COLUMN "provider_issuer" private.external_provider_issuer NOT NULL;

ALTER TABLE "private"."course_roster_allowlist"
  ADD COLUMN "identifier_issuer" private.external_provider_issuer NOT NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "issuer" private.external_provider_issuer NOT NULL;

CREATE DOMAIN "private"."external_provider_kind" AS text CONSTRAINT "external_provider_kind_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{0,63}$'::text)));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "provider_kind" private.external_provider_kind NOT NULL;

CREATE DOMAIN "private"."external_provider_opaque_id" AS text CONSTRAINT "external_provider_opaque_id_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255))));

ALTER TABLE "private"."course_definition_external_groups"
  ADD COLUMN "external_group_id" private.external_provider_opaque_id NOT NULL;

ALTER TABLE "private"."course_repository_provisioning"
  ADD COLUMN "external_group_id" private.external_provider_opaque_id NOT NULL;

ALTER TABLE "private"."course_repository_provisioning"
  ADD COLUMN "external_repository_id" private.external_provider_opaque_id;

ALTER TABLE "private"."external_course_access"
  ADD COLUMN "external_group_id" private.external_provider_opaque_id;

ALTER TABLE "private"."external_course_access"
  ADD COLUMN "external_user_id" private.external_provider_opaque_id;

ALTER TABLE "private"."external_course_access"
  ADD COLUMN "external_invitation_id" private.external_provider_opaque_id;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "provider_identity_id" private.external_provider_opaque_id;

CREATE DOMAIN "private"."external_webhook_action" AS text CONSTRAINT "external_webhook_action_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 100))));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "action" private.external_webhook_action;

CREATE DOMAIN "private"."external_webhook_delivery_id" AS text CONSTRAINT "external_webhook_delivery_id_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "delivery_id" private.external_webhook_delivery_id NOT NULL;

CREATE DOMAIN "private"."external_webhook_event_name" AS text CONSTRAINT "external_webhook_event_name_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 100)) AND (VALUE ~ '^[A-Za-z0-9_.-]+$'::text)));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "event_name" private.external_webhook_event_name NOT NULL;

CREATE DOMAIN "private"."nonnegative_integer" AS integer CONSTRAINT "nonnegative_integer_check"
  CHECK ((VALUE >= 0));

ALTER TABLE "private"."assignment_generation_operations"
  ADD COLUMN "attempt_count" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "points_awarded" private.nonnegative_integer NOT NULL;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "points_awarded" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD COLUMN "points_earned" private.nonnegative_integer NOT NULL;

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "points" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD COLUMN "attempt_count" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."course_repository_provisioning"
  ADD COLUMN "attempt_count" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."external_course_access"
  ADD COLUMN "consecutive_membership_absences" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "attempt_count" private.nonnegative_integer NOT NULL DEFAULT 0;

CREATE DOMAIN "private"."normalized_identifier_value" AS text CONSTRAINT "normalized_identifier_value_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 512))));

ALTER TABLE "private"."course_roster_allowlist"
  ADD COLUMN "normalized_identifier_value" private.normalized_identifier_value NOT NULL;

ALTER TABLE "private"."external_course_access"
  ADD COLUMN "invitation_target" private.normalized_identifier_value;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "normalized_value" private.normalized_identifier_value NOT NULL;

CREATE DOMAIN "private"."positive_integer" AS integer CONSTRAINT "positive_integer_check"
  CHECK ((VALUE > 0));

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "attempt_number" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "attempt_number" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_vm_capacity"
  ADD COLUMN "global_resource_limit" private.positive_integer NOT NULL DEFAULT 20;

ALTER TABLE "private"."assignment_vm_capacity"
  ADD COLUMN "max_concurrent_provisioning" private.positive_integer NOT NULL DEFAULT 2;

ALTER TABLE "private"."assignment_vm_capacity"
  ADD COLUMN "provisioning_timeout_seconds" private.positive_integer NOT NULL DEFAULT 120;

ALTER TABLE "private"."assignment_vm_capacity"
  ADD COLUMN "max_lifetime_seconds" private.positive_integer NOT NULL DEFAULT 2700;

ALTER TABLE "private"."assignment_vm_capacity"
  ADD COLUMN "max_absolute_lifetime_seconds" private.positive_integer NOT NULL DEFAULT 7200;

ALTER TABLE "private"."assignment_vm_instances"
  ADD COLUMN "resource_units" private.positive_integer NOT NULL DEFAULT 1;

ALTER TABLE "private"."course_roster_allowlist"
  ADD COLUMN "identifier_scheme_version" private.positive_integer NOT NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "scheme_version" private.positive_integer NOT NULL;

CREATE DOMAIN "private"."repository_template_name" AS text CONSTRAINT "repository_template_name_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 100)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."course_definition_external_groups"
  ADD COLUMN "repository_template_name" private.repository_template_name NOT NULL;

ALTER TABLE "private"."course_repository_provisioning"
  ADD COLUMN "repository_template_name" private.repository_template_name NOT NULL;

CREATE DOMAIN "private"."repository_template_owner" AS text CONSTRAINT "repository_template_owner_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."course_definition_external_groups"
  ADD COLUMN "repository_template_owner" private.repository_template_owner NOT NULL;

ALTER TABLE "private"."course_repository_provisioning"
  ADD COLUMN "repository_template_owner" private.repository_template_owner NOT NULL;

CREATE TYPE "private"."assignment_availability" AS ENUM (
  'draft',
  'enabled',
  'disabled'
);

ALTER TABLE "private"."assignments"
  ADD COLUMN "availability" private.assignment_availability NOT NULL DEFAULT 'enabled'::private.assignment_availability;

CREATE TYPE "private"."assignment_backend" AS ENUM (
  'static',
  'artifact',
  'vm'
);

ALTER TABLE "private"."assignment_generations"
  ADD COLUMN "backend" private.assignment_backend NOT NULL;

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "backend" private.assignment_backend NOT NULL;

ALTER TABLE "private"."worker_assignment_support"
  ADD COLUMN "assignment_backend" private.assignment_backend NOT NULL;

CREATE TYPE "private"."assignment_generation_operation_kind" AS ENUM (
  'build_assignment_artifact',
  'provision_vm'
);

ALTER TABLE "private"."assignment_generation_artifacts"
  ADD COLUMN "operation_kind" private.assignment_generation_operation_kind NOT NULL DEFAULT 'build_assignment_artifact'::private.assignment_generation_operation_kind;

ALTER TABLE "private"."assignment_generation_operations"
  ADD COLUMN "operation_kind" private.assignment_generation_operation_kind NOT NULL;

ALTER TABLE "private"."assignment_generation_outputs"
  ADD COLUMN "operation_kind" private.assignment_generation_operation_kind NOT NULL DEFAULT 'build_assignment_artifact'::private.assignment_generation_operation_kind;

ALTER TABLE "private"."assignment_vm_instances"
  ADD COLUMN "operation_kind" private.assignment_generation_operation_kind NOT NULL DEFAULT 'provision_vm'::private.assignment_generation_operation_kind;

CREATE TYPE "private"."assignment_generation_operation_status" AS ENUM (
  'queued',
  'claimed',
  'completed',
  'failed',
  'cancelled'
);

ALTER TABLE "private"."assignment_generation_operations"
  ADD COLUMN "status" private.assignment_generation_operation_status NOT NULL DEFAULT 'queued'::private.assignment_generation_operation_status;

CREATE TYPE "private"."assignment_generation_slot" AS ENUM (
  'current',
  'pending'
);

ALTER TABLE "private"."assignment_generations"
  ADD COLUMN "slot" private.assignment_generation_slot;

CREATE TYPE "private"."assignment_generation_status" AS ENUM (
  'pending',
  'ready',
  'failed',
  'cancelled',
  'superseded'
);

ALTER TABLE "private"."assignment_generations"
  ADD COLUMN "status" private.assignment_generation_status NOT NULL;

CREATE TYPE "private"."assignment_grading_event_kind" AS ENUM (
  'award',
  'revoke',
  'restore'
);

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "event_kind" private.assignment_grading_event_kind NOT NULL DEFAULT 'award'::private.assignment_grading_event_kind;

CREATE TYPE "private"."assignment_normalizer" AS ENUM (
  'exact-v1',
  'trim-v1'
);

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "normalizer" private.assignment_normalizer;

CREATE TYPE "private"."assignment_progress_source" AS ENUM (
  'verification'
);

ALTER TABLE "private"."assignment_subpart_progress"
  ADD COLUMN "source" private.assignment_progress_source NOT NULL DEFAULT 'verification'::private.assignment_progress_source;

CREATE TYPE "private"."assignment_progress_status" AS ENUM (
  'not_started',
  'in_progress',
  'completed'
);

CREATE TYPE "private"."assignment_submission_verdict" AS ENUM (
  'correct',
  'incorrect',
  'invalid_format',
  'verifier_error'
);

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "verdict" private.assignment_submission_verdict NOT NULL;

CREATE TYPE "private"."assignment_subpart_type" AS ENUM (
  'learner_answer',
  'shared_answer',
  'bookmark'
);

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "subpart_type" private.assignment_subpart_type NOT NULL;

CREATE TYPE "private"."assignment_verifier_algorithm" AS ENUM (
  'hmac-sha256-v1'
);

ALTER TABLE "private"."assignment_verifier_peppers"
  ADD COLUMN "algorithm" private.assignment_verifier_algorithm NOT NULL DEFAULT 'hmac-sha256-v1'::private.assignment_verifier_algorithm;

ALTER TABLE "private"."assignment_verifiers"
  ADD COLUMN "algorithm" private.assignment_verifier_algorithm NOT NULL;

CREATE TYPE "private"."assignment_verifier_kind" AS ENUM (
  'shared',
  'generated'
);

ALTER TABLE "private"."assignment_verifiers"
  ADD COLUMN "verifier_kind" private.assignment_verifier_kind NOT NULL;

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "verifier_kind" private.assignment_verifier_kind;

CREATE TYPE "private"."assignment_subpart_input" AS (
  "subpart_key"      private.assignment_subpart_key,
  "subpart_type"     private.assignment_subpart_type,
  "points"           private.nonnegative_integer,
  "is_required"      boolean,
  "normalizer"       private.assignment_normalizer,
  "verifier_kind"    private.assignment_verifier_kind,
  "max_answer_bytes" private.assignment_answer_byte_limit,
  "shared_answer"    text,
  "pepper_id"        uuid
);

CREATE TYPE "private"."assignment_verifier_pepper_status" AS ENUM (
  'active',
  'retired'
);

ALTER TABLE "private"."assignment_verifier_peppers"
  ADD COLUMN "status" private.assignment_verifier_pepper_status NOT NULL DEFAULT 'active'::private.assignment_verifier_pepper_status;

CREATE TYPE "private"."assignment_vm_control_kind" AS ENUM (
  'stop',
  'restart'
);

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD COLUMN "control_kind" private.assignment_vm_control_kind NOT NULL;

CREATE TYPE "private"."assignment_vm_control_status" AS ENUM (
  'queued',
  'claimed',
  'completed',
  'cancelled'
);

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD COLUMN "status" private.assignment_vm_control_status NOT NULL DEFAULT 'queued'::private.assignment_vm_control_status;

CREATE TYPE "private"."assignment_vm_instance_state" AS ENUM (
  'provisioning',
  'ready',
  'cleanup_pending',
  'stopped'
);

ALTER TABLE "private"."assignment_vm_instances"
  ADD COLUMN "state" private.assignment_vm_instance_state NOT NULL;

CREATE TYPE "private"."course_access_decision_source" AS ENUM (
  'owner',
  'allowlist'
);

ALTER TABLE "private"."course_access_requests"
  ADD COLUMN "decision_source" private.course_access_decision_source NOT NULL DEFAULT 'owner'::private.course_access_decision_source;

CREATE TYPE "private"."course_access_request_status" AS ENUM (
  'pending',
  'approved',
  'rejected',
  'cancelled'
);

ALTER TABLE "private"."course_access_requests"
  ADD COLUMN "status" private.course_access_request_status NOT NULL DEFAULT 'pending'::private.course_access_request_status;

CREATE TYPE "private"."course_enrollment_mode" AS ENUM (
  'approval_required',
  'allowlist_auto',
  'closed'
);

ALTER TABLE "public"."courses"
  ADD COLUMN "enrollment_mode" private.course_enrollment_mode NOT NULL DEFAULT 'approval_required'::private.course_enrollment_mode;

CREATE TYPE "private"."course_membership_event_kind" AS ENUM (
  'created',
  'transitioned'
);

ALTER TABLE "private"."course_membership_events"
  ADD COLUMN "event_kind" private.course_membership_event_kind NOT NULL;

CREATE TYPE "private"."course_membership_role" AS ENUM (
  'owner',
  'instructor',
  'learner'
);

ALTER TABLE "private"."course_access_requests"
  ADD COLUMN "requested_role" private.course_membership_role NOT NULL DEFAULT 'learner'::private.course_membership_role;

ALTER TABLE "private"."course_membership_events"
  ADD COLUMN "previous_role" private.course_membership_role;

ALTER TABLE "private"."course_membership_events"
  ADD COLUMN "new_role" private.course_membership_role NOT NULL;

ALTER TABLE "private"."course_roster_allowlist"
  ADD COLUMN "role" private.course_membership_role NOT NULL DEFAULT 'learner'::private.course_membership_role;

ALTER TABLE "public"."course_memberships"
  ADD COLUMN "role" private.course_membership_role NOT NULL;

CREATE TYPE "private"."course_membership_status" AS ENUM (
  'active',
  'suspended',
  'revoked'
);

ALTER TABLE "private"."course_membership_events"
  ADD COLUMN "previous_status" private.course_membership_status;

ALTER TABLE "private"."course_membership_events"
  ADD COLUMN "new_status" private.course_membership_status NOT NULL;

ALTER TABLE "public"."course_memberships"
  ADD COLUMN "status" private.course_membership_status NOT NULL DEFAULT 'active'::private.course_membership_status;

CREATE TYPE "private"."course_membership_verification" AS ENUM (
  'external_membership',
  'approval_only'
);

ALTER TABLE "public"."courses"
  ADD COLUMN "membership_verification" private.course_membership_verification NOT NULL DEFAULT 'external_membership'::private.course_membership_verification;

CREATE TYPE "private"."course_offering_status" AS ENUM (
  'draft',
  'published',
  'archived'
);

ALTER TABLE "public"."courses"
  ADD COLUMN "status" private.course_offering_status NOT NULL DEFAULT 'draft'::private.course_offering_status;

CREATE TYPE "private"."course_roster_allowlist_status" AS ENUM (
  'active',
  'revoked'
);

ALTER TABLE "private"."course_roster_allowlist"
  ADD COLUMN "status" private.course_roster_allowlist_status NOT NULL DEFAULT 'active'::private.course_roster_allowlist_status;

CREATE TYPE "private"."external_course_access_state" AS ENUM (
  'not_started',
  'invitation_pending',
  'sso_required',
  'active',
  'failed',
  'revoked'
);

ALTER TABLE "private"."external_course_access"
  ADD COLUMN "state" private.external_course_access_state NOT NULL DEFAULT 'not_started'::private.external_course_access_state;

CREATE TYPE "private"."external_invitation_method" AS ENUM (
  'email',
  'external_user_id'
);

ALTER TABLE "private"."external_course_access"
  ADD COLUMN "invitation_method" private.external_invitation_method NOT NULL DEFAULT 'external_user_id'::private.external_invitation_method;

CREATE TYPE "private"."external_platform_webhook_state" AS ENUM (
  'queued',
  'processing',
  'processed',
  'blocked'
);

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "state" private.external_platform_webhook_state NOT NULL DEFAULT 'queued'::private.external_platform_webhook_state;

CREATE TYPE "private"."profile_identifier_kind" AS ENUM (
  'email',
  'external_user_id',
  'external_user_handle',
  'student_identifier'
);

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "kind" private.profile_identifier_kind NOT NULL;

CREATE DOMAIN "private"."course_roster_identifier_kind" AS private.profile_identifier_kind CONSTRAINT "course_roster_identifier_kind_check"
  CHECK
    ((VALUE = ANY (ARRAY['email'::private.profile_identifier_kind, 'external_user_id'::private.profile_identifier_kind, 'student_identifier'::private.profile_identifier_kind])));

ALTER TABLE "private"."course_roster_allowlist"
  ADD COLUMN "identifier_kind" private.course_roster_identifier_kind NOT NULL;

CREATE TYPE "private"."repository_provisioning_state" AS ENUM (
  'queued',
  'provisioning',
  'retry_wait',
  'ready',
  'blocked'
);

ALTER TABLE "private"."course_repository_provisioning"
  ADD COLUMN "state" private.repository_provisioning_state NOT NULL DEFAULT 'queued'::private.repository_provisioning_state;

CREATE TYPE "private"."worker_host_status" AS ENUM (
  'active',
  'draining',
  'disabled'
);

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "status" private.worker_host_status NOT NULL DEFAULT 'active'::private.worker_host_status;

CREATE TYPE "private"."worker_kind" AS ENUM (
  'artifact_builder',
  'vm_worker'
);

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "worker_kind" private.worker_kind NOT NULL;

CREATE OR REPLACE FUNCTION private.activate_course_membership_from_request (
  p_access_request_id uuid,
  p_reason            text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_request private.course_access_requests%rowtype;
  v_previous public.course_memberships%rowtype;
begin
  if p_access_request_id is null then
    raise exception using errcode = 'null_value_not_allowed', message = 'access_request_id_required';
  end if;

  if p_reason is null or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000 then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_course_membership_reason';
  end if;

  perform 1
  from public.courses as course
  join private.course_access_requests as request_row
    on request_row.course_id = course.id
  where request_row.id = p_access_request_id
  for update of course;

  select request_row.*
  into v_request
  from private.course_access_requests as request_row
  where request_row.id = p_access_request_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'access_request_not_found';
  end if;

  if v_request.status <> 'approved' then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_access_not_approved';
  end if;

  if v_request.requested_role <> 'learner' then
    raise exception using errcode = 'invalid_parameter_value', message = 'requested_role_not_supported';
  end if;

  select * into v_previous from public.course_memberships
  where course_id = v_request.course_id and profile_id = v_request.requester_profile_id for update;

  insert into public.course_memberships (
    course_id, profile_id, role, status, created_from_access_request_id
  ) values (
    v_request.course_id, v_request.requester_profile_id, 'learner', 'active', v_request.id
  )
  on conflict (course_id, profile_id) do update
  set status = 'active', revoked_at = null, suspended_at = null,
      created_from_access_request_id = excluded.created_from_access_request_id
  -- Only a NEW approved request can restore revoked membership. Replaying an
  -- old GitHub confirmation must never undo an instructor's revocation.
  where course_memberships.status = 'revoked'
    and course_memberships.created_from_access_request_id is distinct from excluded.created_from_access_request_id;

  if not found then
    return;
  end if;

  insert into private.course_membership_events (
    course_id, profile_id, event_kind, previous_role, previous_status,
    new_role, new_status, actor_profile_id, reason
  ) values (
    v_request.course_id,
    v_request.requester_profile_id,
    (
      case when v_previous.profile_id is null then 'created'
        else 'transitioned' end
    )::private.course_membership_event_kind,
    v_previous.role,
    v_previous.status,
    coalesce(v_previous.role, 'learner'),
    'active',
    null,
    p_reason
  );
end
$function$;

ALTER FUNCTION "private"."activate_course_membership_from_request"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.add_course_membership (
  p_course_id        uuid,
  p_profile_id       uuid,
  p_role             private.course_membership_role,
  p_actor_profile_id uuid,
  p_reason           text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_role private.course_membership_role;
begin
  if p_role is null or p_role not in ('instructor', 'learner') then
    if p_role = 'owner' then
      raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_owner_transfer_required';
    end if;
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_course_membership_role';
  end if;

  perform 1 from public.courses as course where course.id = p_course_id for update;
  if not found then
    raise exception using errcode = 'no_data_found', message = 'course_not_found';
  end if;

  select membership.role
  into v_actor_role
  from public.course_memberships as membership
  where membership.course_id = p_course_id
    and membership.profile_id = p_actor_profile_id
    and membership.status = 'active'
  for share;

  if v_actor_role is null
    or (p_role in ('owner', 'instructor') and v_actor_role <> 'owner')
    or (p_role = 'learner' and v_actor_role not in ('owner', 'instructor'))
  then
    raise exception using errcode = 'insufficient_privilege', message = 'course_membership_admin_required';
  end if;

  insert into public.course_memberships (course_id, profile_id, role, status)
  values (p_course_id, p_profile_id, p_role, 'active');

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
    p_course_id,
    p_profile_id,
    'created',
    p_role,
    'active',
    p_actor_profile_id,
    p_reason
  );
end
$function$;

ALTER FUNCTION "private"."add_course_membership"(uuid, uuid, private.course_membership_role, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.advance_offering_assignment_contracts()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  update private.assignments as assignment
  set course_definition_release_id = mapping.course_definition_release_id,
      assignment_version_id = mapping.assignment_version_id
  from private.course_release_assignments as mapping
  where assignment.course_id = new.id
    and mapping.course_definition_release_id = new.course_definition_release_id
    and mapping.assignment_definition_id = assignment.assignment_definition_id
    and mapping.assignment_key = assignment.assignment_key
    and (assignment.course_definition_release_id <> mapping.course_definition_release_id
      or assignment.assignment_version_id <> mapping.assignment_version_id);
  return new;
end
$function$;

ALTER FUNCTION "private"."advance_offering_assignment_contracts"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.advance_open_course_offerings_to_release (
  p_course_definition_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_definition_key text;
  v_updated_count integer;
begin
  select release.course_definition_key
  into v_course_definition_key
  from private.course_definition_releases as release
  where release.id = p_course_definition_release_id;

  if v_course_definition_key is null then
    raise exception using errcode = 'no_data_found', message = 'course_definition_release_not_found';
  end if;

  update public.courses as course
  set course_definition_release_id = p_course_definition_release_id
  where course.course_definition_key = v_course_definition_key
    and course.status <> 'archived'
    and course.course_definition_release_id <> p_course_definition_release_id;

  get diagnostics v_updated_count = row_count;
  return v_updated_count;
end
$function$;

ALTER FUNCTION "private"."advance_open_course_offerings_to_release"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_generation_vm_prerequisites_complete (
  p_generation_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.assignment_generations generation
              JOIN private.assignment_generation_artifacts artifact
                ON
                (((artifact.generation_id = generation.generation_id) AND (artifact.profile_id = generation.profile_id) AND (artifact.assignment_id = generation.assignment_id) AND
                (artifact.course_id = generation.course_id))))
              JOIN private.assignment_generation_operations builder_operation
                ON
                (((builder_operation.operation_id = artifact.operation_id) AND (builder_operation.operation_kind =
                'build_assignment_artifact'::private.assignment_generation_operation_kind) AND
                (builder_operation.status = 'completed'::private.assignment_generation_operation_status))))
           WHERE
             ((generation.generation_id = assignment_generation_vm_prerequisites_complete.p_generation_id) AND (generation.backend = 'vm'::private.assignment_backend) AND
             (generation.slot = 'pending'::private.assignment_generation_slot) AND (generation.status = 'pending'::private.assignment_generation_status) AND (NOT (EXISTS ( SELECT 1
                    FROM private.assignment_version_subparts subpart
                   WHERE
                     ((subpart.assignment_version_id = generation.assignment_version_id) AND (subpart.assignment_definition_id = generation.assignment_definition_id) AND
                     ((subpart.assignment_key)::text = (generation.assignment_key)::text) AND
                     (subpart.subpart_type = ANY (ARRAY['learner_answer'::private.assignment_subpart_type, 'shared_answer'::private.assignment_subpart_type])) AND
                     (NOT (EXISTS ( SELECT 1
                            FROM private.assignment_verifiers verifier
                           WHERE
                             ((verifier.assignment_version_id = subpart.assignment_version_id) AND (verifier.assignment_definition_id = subpart.assignment_definition_id) AND
                             ((verifier.assignment_key)::text = (subpart.assignment_key)::text) AND (verifier.subpart_id = subpart.id) AND
                             ((verifier.subpart_key)::text = (subpart.subpart_key)::text) AND
                             (((subpart.verifier_kind = 'shared'::private.assignment_verifier_kind) AND (verifier.verifier_kind = 'shared'::private.assignment_verifier_kind) AND
                             (verifier.generation_id IS NULL)) OR
                             ((subpart.verifier_kind = 'generated'::private.assignment_verifier_kind) AND (verifier.verifier_kind = 'generated'::private.assignment_verifier_kind)
                             AND (verifier.generation_id = generation.generation_id) AND (verifier.profile_id = generation.profile_id) AND
                             (verifier.assignment_id = generation.assignment_id) AND (verifier.course_id = generation.course_id))))))))))))))
  AS "exists";
END;

ALTER FUNCTION "private"."assignment_generation_vm_prerequisites_complete"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_hmac_digest (
  p_pepper_key_id     uuid,
  p_normalized_answer text
)
  RETURNS bytea
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT extensions.hmac(assignment_hmac_digest.p_normalized_answer, secret.decrypted_secret, 'sha256'::text)
  AS hmac
    FROM (private.assignment_verifier_peppers pepper
      JOIN vault.decrypted_secrets secret ON ((secret.id = pepper.vault_secret_id)))
   WHERE ((pepper.pepper_key_id = assignment_hmac_digest.p_pepper_key_id) AND (pepper.algorithm = 'hmac-sha256-v1'::private.assignment_verifier_algorithm));
END;

ALTER FUNCTION "private"."assignment_hmac_digest"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_progress_status (
  p_required_total     integer,
  p_required_completed integer,
  p_has_activity       boolean
)
  RETURNS private.assignment_progress_status
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select case
    when p_required_total > 0 and p_required_completed = p_required_total then 'completed'
    when p_has_activity then 'in_progress'
    else 'not_started'
  end::private.assignment_progress_status;
$function$;

ALTER FUNCTION "private"."assignment_progress_status"(integer, integer, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_queue_delivery (
  p_queue        text,
  p_operation_id uuid,
  p_action       text,
  p_visibility   integer DEFAULT 300
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_key text := case when p_queue = 'cleanup_vm' then 'control_operation_id' else 'operation_id' end;
  v_message_id bigint;
  v_found boolean := false;
begin
  if p_queue not in ('build_assignment_artifact', 'provision_vm', 'cleanup_vm')
    or p_action not in ('read', 'exists', 'renew', 'release', 'archive')
    or p_operation_id is null or p_visibility is null or p_visibility not between 1 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_queue_operation';
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    return false;
  end if;
  if p_action = 'read' then
    select msg.msg_id into v_message_id
    from pgmq.read(p_queue, p_visibility, 1, jsonb_build_object(v_key, p_operation_id)) as msg;
    return found;
  end if;
  for v_message_id in execute format(
    'select msg_id from pgmq.%I where message->>$1 = $2 order by msg_id', 'q_' || p_queue
  ) using v_key, p_operation_id::text loop
    v_found := true;
    if p_action = 'archive' then
      perform pgmq.archive(p_queue, v_message_id);
    elsif p_action = 'renew' then
      perform pgmq.set_vt(p_queue, v_message_id, p_visibility);
    elsif p_action = 'release' then
      perform pgmq.set_vt(p_queue, v_message_id, 0);
    end if;
  end loop;
  return v_found;
end
$function$;

CREATE OR REPLACE FUNCTION private.assignment_submission_fingerprint (
  p_pepper_key_id uuid,
  p_context       text,
  p_answer        text
)
  RETURNS bytea
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.assignment_hmac_digest(p_pepper_key_id, ((p_context || chr(31)) || p_answer))
  AS assignment_hmac_digest;
END;

ALTER FUNCTION "private"."assignment_submission_fingerprint"(uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_subpart_scores (
  p_profile_id    uuid,
  p_course_id     uuid,
  p_assignment_id uuid DEFAULT NULL::uuid
)
  RETURNS TABLE (
    assignment_id     uuid,
    subpart_id        uuid,
    subpart_key       private.assignment_subpart_key,
    subpart_type      private.assignment_subpart_type,
    is_required       boolean,
    available_points  integer,
    earned_points     integer,
    completed         boolean,
    completion_source text,
    bookmarked        boolean,
    generation_locked boolean,
    has_activity      boolean
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select assignment.id, subpart.id, subpart.subpart_key, subpart.subpart_type,
    subpart.is_required, subpart.points::integer,
    case when progress.profile_id is not null then subpart.points else 0 end::integer,
    case when subpart.subpart_type = 'bookmark' then coalesce(bookmark.completed, false)
      else progress.profile_id is not null end,
    case when subpart.subpart_type = 'bookmark' and bookmark.completed then 'bookmark'
      when subpart.subpart_type <> 'bookmark' and progress.profile_id is not null then 'verification' end,
    coalesce(bookmark.completed, false), state.generation_locked_at is not null,
    state.started_at is not null or progress.profile_id is not null or bookmark.profile_id is not null
  from private.assignments as assignment
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = assignment.assignment_version_id
   and subpart.assignment_definition_id = assignment.assignment_definition_id
   and subpart.assignment_key = assignment.assignment_key
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = p_profile_id and progress.assignment_id = assignment.id
   and progress.subpart_key = subpart.subpart_key
   and progress.assignment_definition_id = subpart.assignment_definition_id
   and progress.assignment_key = subpart.assignment_key
  left join private.assignment_bookmarks as bookmark
    on bookmark.profile_id = p_profile_id and bookmark.assignment_id = assignment.id
   and bookmark.subpart_key = subpart.subpart_key
   and bookmark.assignment_definition_id = subpart.assignment_definition_id
   and bookmark.assignment_key = subpart.assignment_key
  left join private.assignment_learner_states as state
    on state.profile_id = p_profile_id and state.assignment_id = assignment.id
   and state.course_id = assignment.course_id
  where assignment.course_id = p_course_id
    and (p_assignment_id is null or assignment.id = p_assignment_id);
$function$;

CREATE OR REPLACE FUNCTION private.assignment_required_answers_complete (
  p_assignment_id uuid,
  p_profile_id    uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((count(*) > 0) AND bool_and(score.completed))
    FROM (private.assignments assignment
      CROSS JOIN LATERAL private.assignment_subpart_scores(assignment_required_answers_complete.p_profile_id, assignment.course_id, assignment.id)
        score(assignment_id, subpart_id, subpart_key, subpart_type, is_required, available_points, earned_points, completed, completion_source, bookmarked, generation_locked,
        has_activity))
   WHERE
     ((assignment.id = assignment_required_answers_complete.p_assignment_id) AND score.is_required AND (score.subpart_type = ANY
     (ARRAY['learner_answer'::private.assignment_subpart_type, 'shared_answer'::private.assignment_subpart_type])));
END;

ALTER FUNCTION "private"."assignment_required_answers_complete"(uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_version_satisfies_range (
  p_version private.assignment_semver,
  p_range   private.assignment_semver_range
)
  RETURNS boolean
  LANGUAGE plpgsql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
declare
  v_version_core bigint[];
  v_range_core bigint[];
  v_token text;
  v_match text[];
  v_operator text;
  v_compare integer;
  v_upper_core bigint[];
begin
  if p_range = '*' then
    return true;
  end if;

  v_version_core := array[
    split_part(p_version::text, '.', 1)::bigint,
    split_part(p_version::text, '.', 2)::bigint,
    split_part(
      split_part(split_part(p_version::text, '.', 3), '-', 1),
      '+',
      1
    )::bigint
  ];

  foreach v_token in array pg_catalog.regexp_split_to_array(
    pg_catalog.btrim(p_range::text),
    '[[:space:]]+'
  ) loop
    v_match := pg_catalog.regexp_match(
      v_token,
      '^(\^|~|>=|<=|>|<|=)?((0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?)$'
    );

    if v_match is null then
      return false;
    end if;

    v_operator := coalesce(v_match[1], '');
    if v_operator in ('', '=') then
      if p_version::text <> v_match[2] then
        return false;
      end if;
      continue;
    end if;

    v_range_core := array[
      v_match[3]::bigint,
      v_match[4]::bigint,
      v_match[5]::bigint
    ];

    if v_version_core[1] < v_range_core[1]
      or (
        v_version_core[1] = v_range_core[1]
        and v_version_core[2] < v_range_core[2]
      )
      or (
        v_version_core[1] = v_range_core[1]
        and v_version_core[2] = v_range_core[2]
        and v_version_core[3] < v_range_core[3]
      )
    then
      v_compare := -1;
    elsif v_version_core = v_range_core then
      v_compare := 0;
    else
      v_compare := 1;
    end if;

    if v_operator = '>' and v_compare <= 0 then
      return false;
    elsif v_operator = '>=' and v_compare < 0 then
      return false;
    elsif v_operator = '<' and v_compare >= 0 then
      return false;
    elsif v_operator = '<=' and v_compare > 0 then
      return false;
    elsif v_operator in ('^', '~') then
      if v_compare < 0 then
        return false;
      end if;

      if v_operator = '^' then
        if v_range_core[1] > 0 then
          v_upper_core := array[v_range_core[1] + 1, 0, 0];
        elsif v_range_core[2] > 0 then
          v_upper_core := array[0, v_range_core[2] + 1, 0];
        else
          v_upper_core := array[0, 0, v_range_core[3] + 1];
        end if;
      else
        v_upper_core := array[v_range_core[1], v_range_core[2] + 1, 0];
      end if;

      if v_version_core[1] > v_upper_core[1]
        or (
          v_version_core[1] = v_upper_core[1]
          and v_version_core[2] > v_upper_core[2]
        )
        or (
          v_version_core[1] = v_upper_core[1]
          and v_version_core[2] = v_upper_core[2]
          and v_version_core[3] >= v_upper_core[3]
        )
      then
        return false;
      end if;
    end if;
  end loop;

  return true;
end
$function$;

ALTER FUNCTION "private"."assignment_version_satisfies_range"(private.assignment_semver, private.assignment_semver_range) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_vm_control_result (
  p_control_operation_id uuid,
  p_profile_id           uuid
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                text,
    control_status              text,
    successor_generation_id     uuid,
    successor_generation_status text,
    instance_state              text,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT control.control_operation_id,
     control.instance_id,
     control.generation_id,
     (control.control_kind)::text
  AS control_kind,
     (control.status)::text AS status,
     control.successor_generation_id,
     (successor.status)::text AS status,
     (instance.state)::text AS state,
     control.requested_at,
     control.completed_at
    FROM ((private.assignment_vm_control_operations control
      JOIN private.assignment_vm_instances instance ON (((instance.instance_id = control.instance_id) AND (instance.instance_incarnation = control.instance_incarnation))))
      LEFT JOIN private.assignment_generations successor ON ((successor.generation_id = control.successor_generation_id)))
   WHERE ((control.control_operation_id = assignment_vm_control_result.p_control_operation_id) AND (control.profile_id = assignment_vm_control_result.p_profile_id));
END;

ALTER FUNCTION "private"."assignment_vm_control_result"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.branch_course_offering (
  p_offering_key                 text,
  p_course_definition_release_id uuid,
  p_code                         text,
  p_owner_profile_id             uuid,
  p_starts_at                    timestamp with time zone               DEFAULT NULL::timestamp WITH time zone,
  p_ends_at                      timestamp with time zone               DEFAULT NULL::timestamp WITH time zone,
  p_external_url                 text                                   DEFAULT NULL::text,
  p_membership_verification      private.course_membership_verification DEFAULT 'external_membership'::private.course_membership_verification
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_course_definition_key text;
begin
  select release.course_definition_key
  into v_course_definition_key
  from private.course_definition_releases as release
  where release.id = p_course_definition_release_id;

  if v_course_definition_key is null then
    raise exception using errcode = 'no_data_found', message = 'course_definition_release_not_found';
  end if;

  if not exists (
    select 1 from public.profiles as profile where profile.id = p_owner_profile_id
  ) then
    raise exception using errcode = 'no_data_found', message = 'owner_profile_not_found';
  end if;

  insert into public.courses (
    offering_key,
    course_definition_key,
    course_definition_release_id,
    code,
    membership_verification,
    starts_at,
    ends_at,
    external_url
  )
  values (
    p_offering_key,
    v_course_definition_key,
    p_course_definition_release_id,
    p_code,
    p_membership_verification,
    p_starts_at,
    p_ends_at,
    p_external_url
  )
  returning id into v_course_id;

  insert into public.course_memberships (course_id, profile_id, role, status)
  values (v_course_id, p_owner_profile_id, 'owner', 'active');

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
    p_owner_profile_id,
    'created',
    'owner',
    'active',
    p_owner_profile_id,
    'initial course owner'
  );

  return v_course_id;
end
$function$;

ALTER FUNCTION "private"."branch_course_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp
  WITH time zone, text, private.course_membership_verification) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.can_view_profile (
  p_profile_id uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
begin
  if p_profile_id is null then
    return false;
  end if;

  v_profile_id := private.current_profile_id();

  if p_profile_id = v_profile_id then
    return true;
  end if;

  return exists (
    select 1
    from public.course_memberships as staff_membership
    join public.course_memberships as roster_membership
      on roster_membership.course_id = staff_membership.course_id
    where staff_membership.profile_id = v_profile_id
      and staff_membership.status = 'active'
      and staff_membership.role in ('owner', 'instructor')
      and roster_membership.profile_id = p_profile_id
  );
end
$function$;

ALTER FUNCTION "private"."can_view_profile"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.cancel_assignment_vm_generation (
  p_generation_id uuid,
  p_reason        text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_reason text;
begin
  if p_generation_id is null or p_reason is null then
    raise sqlstate 'PT400' using message = 'vm_generation_cancellation_required';
  end if;
  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_vm_generation_cancellation_reason';
  end if;
  update private.assignment_generations as generation
  set slot = null, status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = v_reason
  where generation.generation_id = p_generation_id and generation.backend = 'vm'
    and generation.slot = 'pending' and generation.status = 'pending';
  if found then
    update private.assignment_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = v_reason
    where operation.generation_id = p_generation_id and operation.status in ('queued', 'claimed');
  end if;
end
$function$;

ALTER FUNCTION "private"."cancel_assignment_vm_generation"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_assignment_artifact_build (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    operation_id       uuid,
    generation_id      uuid,
    assignment_id      uuid,
    assignment_version text,
    backend            text,
    lease_token        uuid,
    lease_expires_at   timestamp with time zone,
    process_generation uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_assignment_version private.assignment_versions%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_process_generation is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_claim';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact' then
    raise sqlstate 'PT403' using message = 'artifact_build_operation_required';
  end if;

  if v_operation.status not in ('queued', 'claimed') then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  select version.*
  into v_assignment_version
  from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id
    and version.assignment_definition_id = v_generation.assignment_definition_id
    and version.assignment_key = v_generation.assignment_key;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_version_not_found';
  end if;

  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;

  if v_operation.status = 'claimed' then
    if v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query
      select v_operation.operation_id,
             v_operation.generation_id,
             v_operation.assignment_id,
             v_assignment_version.assignment_version::text,
             v_generation.backend::text,
             v_operation.lease_token,
             v_operation.lease_expires_at,
             v_operation.process_generation;
      return;
    elsif v_operation.lease_expires_at > clock_timestamp() then
      raise sqlstate 'PT409' using message = 'assignment_operation_leased';
    end if;
  end if;

  update private.assignment_generation_operations as operation
  set status = 'claimed',
      worker_host_id = v_worker_host_id,
      process_generation = p_process_generation,
      lease_token = gen_random_uuid(),
      lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = operation.attempt_count + 1,
      claimed_at = clock_timestamp(),
      completed_at = null,
      failed_at = null,
      cancelled_at = null,
      terminal_reason = null
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.assignment_id,
         v_assignment_version.assignment_version::text,
         v_generation.backend::text,
         v_operation.lease_token,
         v_operation.lease_expires_at,
         v_operation.process_generation;
end
$function$;

ALTER FUNCTION "private"."claim_assignment_artifact_build"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_process_generation   uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS TABLE (
    control_operation_id    uuid,
    generation_id           uuid,
    instance_id             uuid,
    instance_incarnation    uuid,
    lease_token             uuid,
    lease_expires_at        timestamp with time zone,
    process_generation      uuid,
    control_kind            text,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid; v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_process_generation is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_claim'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  select control.* into v_control from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'vm_control_operation_not_found'; end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.instance_id = v_control.instance_id and instance.instance_incarnation = v_control.instance_incarnation
    and instance.worker_host_id = v_worker_host_id for update;
  if not found then raise sqlstate 'PT403' using message = 'vm_cleanup_host_mismatch'; end if;
  if v_control.status = 'claimed' and v_control.worker_host_id = v_worker_host_id
    and v_control.process_generation = p_process_generation and v_control.lease_expires_at > clock_timestamp()
  then
    return query select v_control.control_operation_id, v_control.generation_id, v_instance.instance_id,
      v_instance.instance_incarnation, v_control.lease_token, v_control.lease_expires_at,
      v_control.process_generation, v_control.control_kind::text, v_control.successor_generation_id;
    return;
  end if;
  if v_control.status not in ('queued', 'claimed')
    or (v_control.status = 'claimed' and v_control.lease_expires_at > clock_timestamp())
  then raise sqlstate 'PT409' using message = 'vm_cleanup_not_claimable'; end if;
  if v_instance.state = 'ready' and v_instance.expires_at > clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_cleanup_not_due';
  end if;
  if v_instance.state not in ('ready', 'cleanup_pending') then
    raise sqlstate 'PT409' using message = 'vm_cleanup_not_claimable';
  end if;
  update private.assignment_vm_control_operations as control
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = gen_random_uuid(), lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = control.attempt_count + 1, claimed_at = clock_timestamp(),
      completed_at = null, cancelled_at = null, terminal_reason = null
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  if v_instance.state = 'ready' then
    update private.assignment_vm_instances as instance
    set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id
      and instance.instance_incarnation = v_instance.instance_incarnation
    returning instance.* into v_instance;
  end if;
  return query select v_control.control_operation_id, v_control.generation_id, v_instance.instance_id,
    v_instance.instance_incarnation, v_control.lease_token, v_control.lease_expires_at,
    v_control.process_generation, v_control.control_kind::text, v_control.successor_generation_id;
end
$function$;

ALTER FUNCTION "private"."claim_assignment_vm_cleanup"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_assignment_vm_provision (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    instance_id              uuid,
    operation_id             uuid,
    generation_id            uuid,
    assignment_id            uuid,
    assignment_version       text,
    instance_incarnation     uuid,
    provision_lease_token    uuid,
    provisioning_deadline_at timestamp with time zone,
    expires_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_assignment_version private.assignment_versions%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_capacity private.assignment_vm_capacity%rowtype;
  v_reserved_units bigint;
  v_provisioning_count bigint;
  v_deadline timestamptz;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_lease_token uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_process_generation is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then raise sqlstate 'PT400' using message = 'invalid_vm_provision_claim'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_operation.operation_kind <> 'provision_vm' then
    raise sqlstate 'PT403' using message = 'vm_provision_operation_required';
  end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.operation_id = v_operation.operation_id for update;

  if found then
    if v_instance.state <> 'provisioning' then
      raise sqlstate 'PT409' using message = 'vm_instance_state_conflict';
    end if;
    if v_operation.status = 'claimed' and v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
        v_operation.assignment_id, (select version.assignment_version::text from private.assignment_generations as generation
          join private.assignment_versions as version on version.id = generation.assignment_version_id
          where generation.generation_id = v_operation.generation_id),
        v_instance.instance_incarnation, v_instance.provision_lease_token,
        v_instance.provisioning_deadline_at, v_instance.expires_at;
      return;
    end if;
    if v_operation.status not in ('queued', 'claimed')
      or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp())
    then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable'; end if;
    v_lease_token := gen_random_uuid();
    update private.assignment_generation_operations as operation
    set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        lease_token = v_lease_token, lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
        attempt_count = operation.attempt_count + 1, claimed_at = clock_timestamp(),
        completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
    where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
    update private.assignment_vm_instances as instance
    set worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        provision_lease_token = v_lease_token
    where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.assignment_id, (select version.assignment_version::text from private.assignment_generations as generation
        join private.assignment_versions as version on version.id = generation.assignment_version_id
        where generation.generation_id = v_operation.generation_id),
      v_instance.instance_incarnation, v_instance.provision_lease_token,
      v_instance.provisioning_deadline_at, v_instance.expires_at;
    return;
  end if;

  if v_operation.status not in ('queued', 'claimed')
    or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp())
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable'; end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found or v_generation.backend <> 'vm' or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_vm_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'vm_generation_prerequisites_incomplete';
  end if;
  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;
  if exists (select 1 from private.assignment_vm_instances as instance
    where instance.profile_id = v_generation.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending')) then
    raise sqlstate 'PT409' using message = 'learner_vm_instance_exists';
  end if;
  insert into private.assignment_vm_capacity (capacity_key) values (true)
  on conflict (capacity_key) do nothing;
  select capacity.* into v_capacity from private.assignment_vm_capacity as capacity
  where capacity.capacity_key for update;
  select coalesce(sum(instance.resource_units), 0)::bigint,
    coalesce(sum(case when instance.state = 'provisioning' then 1 else 0 end), 0)::bigint
  into v_reserved_units, v_provisioning_count
  from private.assignment_vm_instances as instance
  where instance.state in ('provisioning', 'ready', 'cleanup_pending');
  if v_reserved_units + 1 > v_capacity.global_resource_limit then
    raise sqlstate 'PT409' using message = 'vm_capacity_unavailable';
  end if;
  if v_provisioning_count >= v_capacity.max_concurrent_provisioning then
    raise sqlstate 'PT409' using message = 'vm_provisioning_capacity_unavailable';
  end if;
  v_deadline := private.effective_assignment_deadline(v_generation.assignment_id, v_generation.course_id, v_generation.profile_id);
  if v_deadline is null or v_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'vm_execution_deadline_required';
  end if;
  v_now := clock_timestamp();
  v_expires_at := least(v_now + pg_catalog.make_interval(secs => v_capacity.max_lifetime_seconds),
    v_now + pg_catalog.make_interval(secs => v_capacity.max_absolute_lifetime_seconds), v_deadline);
  if v_expires_at <= v_now then raise sqlstate 'PT409' using message = 'vm_execution_window_closed'; end if;
  select version.* into v_assignment_version from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id;
  if not found then raise sqlstate 'PT409' using message = 'assignment_version_not_found'; end if;
  v_lease_token := gen_random_uuid();
  update private.assignment_generation_operations as operation
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = v_lease_token, lease_expires_at = v_now + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = operation.attempt_count + 1, claimed_at = v_now,
      completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  insert into private.assignment_vm_instances (
    generation_id, profile_id, assignment_id, course_id, operation_id, operation_kind,
    worker_host_id, process_generation, provision_lease_token, state, resource_units,
    authorized_at, provisioning_deadline_at, expires_at
  ) values (
    v_generation.generation_id, v_generation.profile_id, v_generation.assignment_id, v_generation.course_id,
    v_operation.operation_id, v_operation.operation_kind, v_worker_host_id, p_process_generation,
    v_lease_token, 'provisioning', 1, v_now,
    v_now + pg_catalog.make_interval(secs => v_capacity.provisioning_timeout_seconds), v_expires_at
  ) returning * into v_instance;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.assignment_id, v_assignment_version.assignment_version::text,
    v_instance.instance_incarnation, v_instance.provision_lease_token,
    v_instance.provisioning_deadline_at, v_instance.expires_at;
end
$function$;

ALTER FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.claim_external_invitation (
  p_provider_kind text,
  p_course_id     uuid DEFAULT NULL::uuid,
  p_profile_id    uuid DEFAULT NULL::uuid
)
  RETURNS TABLE (
    course_id         uuid,
    profile_id        uuid,
    invitation_method text,
    message_id        bigint,
    receipt           integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_work record; v_access private.external_course_access%rowtype;
begin
  for i in 1..25 loop
    select * into v_work from private.read_work('course_invitations', jsonb_strip_nulls(jsonb_build_object(
      'provider_kind', p_provider_kind, 'course_id', p_course_id, 'profile_id', p_profile_id)));
    if not found then return; end if;
    -- Match the outcome RPC's queue -> course -> access lock order.
    perform 1 from public.courses where id = (v_work.payload->>'course_id')::uuid for update;
    select a.* into v_access from private.external_course_access a
      join private.course_access_requests r on r.id = a.access_request_id and r.status = 'approved'
      join public.courses c on c.id = a.course_id and c.status = 'published' and c.membership_verification = 'external_membership'
      where a.work_message_id = v_work.message_id
        and a.state in ('not_started', 'failed') and a.external_invitation_id is null
        and not exists (select 1 from public.course_memberships m where m.course_id = a.course_id
          and m.profile_id = a.profile_id and m.status <> 'active'
          and m.created_from_access_request_id = a.access_request_id)
      for update of a;
    if not found then
      perform private.finish_work('course_invitations', v_work.message_id, v_work.receipt);
      continue;
    end if;
    if v_work.receipt > 8 then
      perform private.record_external_course_access_status(v_access.course_id, v_access.profile_id, 'failed', 'invitation_attempts_exhausted');
      perform private.finish_work('course_invitations', v_work.message_id, v_work.receipt);
      continue;
    end if;
    return query select v_access.course_id, v_access.profile_id, v_access.invitation_method::text, v_work.message_id, v_work.receipt;
    return;
  end loop;
end
$function$;

ALTER FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.claim_next_assignment_work (
  p_process_generation uuid,
  p_operation_kind     text,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    operation_id   uuid,
    operation_kind text,
    claim          jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts%rowtype;
  v_candidate record;
  v_claim jsonb;
begin
  if p_process_generation is null or p_operation_kind is null
    or p_operation_kind not in ('build_assignment_artifact', 'provision_vm', 'cleanup_vm')
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600 then
    raise sqlstate 'PT400' using message = 'invalid_assignment_delivery_request';
  end if;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  if not found or v_host.status <> 'active'
    or (p_operation_kind = 'build_assignment_artifact' and v_host.worker_kind <> 'artifact_builder')
    or (p_operation_kind <> 'build_assignment_artifact' and v_host.worker_kind <> 'vm_worker') then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  for v_candidate in
    select operation.operation_id as id, operation.course_id, operation.requested_at
    from private.assignment_generation_operations as operation
    join private.assignment_generations as generation using (generation_id)
    where p_operation_kind <> 'cleanup_vm'
      and operation.operation_kind::text = p_operation_kind
      and (operation.status = 'queued' or
        (operation.status = 'claimed' and operation.lease_expires_at <= clock_timestamp()))
      and generation.slot = 'pending' and generation.status = 'pending'
      and private.worker_supports_assignment_version(v_host.worker_host_id, generation.assignment_version_id)
    union all
    select control.control_operation_id, control.course_id, control.requested_at
    from private.assignment_vm_control_operations as control
    join private.assignment_vm_instances as instance
      on instance.instance_id = control.instance_id
     and instance.instance_incarnation = control.instance_incarnation
    where p_operation_kind = 'cleanup_vm' and instance.worker_host_id = v_host.worker_host_id
      and (control.status = 'queued' or
        (control.status = 'claimed' and control.lease_expires_at <= clock_timestamp()))
    order by requested_at, id
    limit 100
  loop
    begin
      perform 1 from public.courses where id = v_candidate.course_id for update skip locked;
      if not found then continue; end if;
      if not private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'read', p_lease_seconds) then
        continue;
      end if;
      if p_operation_kind = 'build_assignment_artifact' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_artifact_build(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      elsif p_operation_kind = 'provision_vm' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_vm_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      else
        select to_jsonb(result) into v_claim
        from private.claim_assignment_vm_cleanup(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      end if;
      return query select v_candidate.id, p_operation_kind, v_claim;
      return;
    exception when sqlstate 'PT409' or sqlstate 'PT403' then
      -- Capacity/authorization may change between discovery and claim. The
      -- subtransaction rolls back visibility as well as partial reservations.
      continue;
    end;
  end loop;
end
$function$;

ALTER FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_assignment_artifact_build (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_artifact_ref    text,
  p_artifact_digest text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    slot              text,
    artifact_digest   text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_artifact private.assignment_generation_artifacts%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_artifact_ref is null or p_artifact_digest is null
  then
    raise sqlstate 'PT400' using message = 'artifact_completion_request_required';
  end if;

  if p_artifact_ref <> btrim(p_artifact_ref)
    or char_length(p_artifact_ref) not between 1 and 2048
    or p_artifact_ref ~ '[[:cntrl:]]'
    or p_artifact_digest !~ '^[0-9a-f]{64}$'
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.status = 'completed' then
    select artifact.*
    into v_artifact
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_operation.generation_id
      and artifact.profile_id = v_operation.profile_id
      and artifact.assignment_id = v_operation.assignment_id
      and artifact.course_id = v_operation.course_id;

    if not found
      or v_artifact.artifact_ref <> p_artifact_ref
      or v_artifact.artifact_digest <> p_artifact_digest
    then
      raise sqlstate 'PT409' using message = 'artifact_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id
      and generation.profile_id = v_operation.profile_id
      and generation.assignment_id = v_operation.assignment_id
      and generation.course_id = v_operation.course_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_artifact.artifact_digest;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if not exists (
    select 1
    from private.assignment_versions as version
    join private.worker_assignment_support as support
      on support.worker_host_id = v_worker_host_id
     and support.assignment_backend = v_generation.backend
     and private.assignment_version_satisfies_range(
       version.assignment_version,
       support.assignment_version_range
     )
     and support.capabilities @> version.required_capabilities
     and support.labels @> version.required_labels
    where version.id = v_generation.assignment_version_id
      and version.assignment_definition_id = v_generation.assignment_definition_id
      and version.assignment_key = v_generation.assignment_key
  ) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;

  if exists (
    select 1
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'artifact_already_committed';
  end if;

  if exists (
    select 1
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer')
      and not exists (
        select 1
        from private.assignment_verifiers as verifier
        where verifier.assignment_version_id = subpart.assignment_version_id
          and verifier.assignment_definition_id = subpart.assignment_definition_id
          and verifier.assignment_key = subpart.assignment_key
          and verifier.subpart_id = subpart.id
          and verifier.subpart_key = subpart.subpart_key
          and (
            (
              subpart.verifier_kind = 'shared'
              and verifier.verifier_kind = 'shared'
              and verifier.generation_id is null
            )
            or (
              subpart.verifier_kind = 'generated'
              and verifier.verifier_kind = 'generated'
              and verifier.generation_id = v_generation.generation_id
              and verifier.profile_id = v_generation.profile_id
              and verifier.assignment_id = v_generation.assignment_id
              and verifier.course_id = v_generation.course_id
            )
          )
      )
  ) then
    raise sqlstate 'PT409' using message = 'assignment_verifiers_incomplete';
  end if;

  insert into private.assignment_generation_artifacts (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_id,
    operation_kind,
    artifact_ref,
    artifact_digest
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    p_artifact_ref,
    p_artifact_digest
  )
  returning * into v_artifact;

  if v_generation.backend = 'artifact' then
    update private.assignment_generations as generation
    set slot = null,
        status = 'superseded',
        superseded_at = clock_timestamp()
    where generation.profile_id = v_generation.profile_id
      and generation.assignment_id = v_generation.assignment_id
      and generation.slot = 'current';

    update private.assignment_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning generation.* into v_generation;
  end if;

  update private.assignment_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  if v_generation.backend = 'vm' then
    perform private.enqueue_assignment_operation(
      v_generation.generation_id,
      'provision_vm'
    );
  end if;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text,
         v_generation.slot::text,
         v_artifact.artifact_digest;
end
$function$;

ALTER FUNCTION "private"."complete_assignment_artifact_build"(uuid, uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_instance_id          uuid,
  p_instance_incarnation uuid
)
  RETURNS TABLE (
    control_operation_id    uuid,
    instance_id             uuid,
    generation_id           uuid,
    control_kind            text,
    control_status          text,
    instance_state          text,
    successor_generation_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid; v_host private.worker_hosts%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null or p_instance_id is null or p_instance_incarnation is null
  then raise sqlstate 'PT400' using message = 'vm_cleanup_completion_required'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select control.* into v_control from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'vm_control_operation_not_found'; end if;
  if v_control.worker_host_id <> v_worker_host_id or v_control.process_generation <> v_host.current_process_generation
    or v_control.lease_token <> p_lease_token
  then raise sqlstate 'PT409' using message = 'vm_cleanup_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.instance_id = v_control.instance_id and instance.instance_incarnation = v_control.instance_incarnation
  for update;
  if not found then raise sqlstate 'PT409' using message = 'vm_instance_not_found'; end if;
  if v_control.status = 'completed' then
    if v_instance.state <> 'stopped' then raise sqlstate 'PT409' using message = 'vm_cleanup_completion_conflict'; end if;
    return query select v_control.control_operation_id, v_instance.instance_id, v_instance.generation_id,
      v_control.control_kind::text, v_control.status::text, v_instance.state::text,
      v_control.successor_generation_id;
    return;
  end if;
  if v_control.status <> 'claimed' or v_control.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'cleanup_pending'
  then raise sqlstate 'PT409' using message = 'vm_cleanup_lease_expired'; end if;
  update private.assignment_vm_instances as instance
  set state = 'stopped', stopped_at = coalesce(instance.stopped_at, clock_timestamp()), failure_reason = null
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_vm_control_operations as control
  set status = 'completed', completed_at = clock_timestamp()
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  return query select v_control.control_operation_id, v_instance.instance_id, v_instance.generation_id,
    v_control.control_kind::text, v_control.status::text, v_instance.state::text,
    v_control.successor_generation_id;
end
$function$;

ALTER FUNCTION "private"."complete_assignment_vm_cleanup"(uuid, uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_assignment_vm_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_instance_id           uuid,
  p_instance_incarnation  uuid,
  p_provider_instance_ref text,
  p_connection_protocol   text    DEFAULT NULL::text,
  p_connection_host       text    DEFAULT NULL::text,
  p_connection_port       integer DEFAULT NULL::integer
)
  RETURNS TABLE (
    instance_id           uuid,
    operation_id          uuid,
    generation_id         uuid,
    operation_status      text,
    generation_status     text,
    slot                  text,
    instance_state        text,
    instance_incarnation  uuid,
    expires_at            timestamp with time zone,
    provider_instance_ref text,
    connection_protocol   text,
    connection_host       text,
    connection_port       integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_provider_instance_ref is null
  then raise sqlstate 'PT400' using message = 'vm_provision_completion_required'; end if;
  if p_provider_instance_ref <> btrim(p_provider_instance_ref)
    or char_length(p_provider_instance_ref) not between 1 and 255
    or p_provider_instance_ref ~ '[[:cntrl:]]'
  then raise sqlstate 'PT400' using message = 'invalid_provider_instance_ref'; end if;
  if (p_connection_protocol is null) <> (p_connection_host is null)
    or (p_connection_protocol is null) <> (p_connection_port is null)
    or (p_connection_protocol is not null and (
      p_connection_protocol <> btrim(p_connection_protocol)
      or p_connection_protocol !~ '^[A-Za-z][A-Za-z0-9+.-]*$'
      or p_connection_host <> btrim(p_connection_host)
      or p_connection_host ~ '[[:cntrl:][:space:]]'
      or p_connection_port not between 1 and 65535
    ))
  then raise sqlstate 'PT400' using message = 'invalid_vm_connection_descriptor'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_operation.operation_kind <> 'provision_vm' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'vm_instance_not_found'; end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if v_operation.status = 'completed' then
    if v_instance.provider_instance_ref <> p_provider_instance_ref or v_instance.state <> 'ready'
      or v_instance.connection_protocol is distinct from p_connection_protocol
      or v_instance.connection_host is distinct from p_connection_host
      or v_instance.connection_port is distinct from p_connection_port
    then raise sqlstate 'PT409' using message = 'vm_completion_conflict'; end if;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_generation.slot::text,
      v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
      v_instance.provider_instance_ref, v_instance.connection_protocol,
      v_instance.connection_host, v_instance.connection_port;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning' or v_instance.provision_lease_token <> p_provision_lease_token
    or v_instance.provisioning_deadline_at <= clock_timestamp() or v_instance.expires_at <= clock_timestamp()
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed'; end if;
  if v_generation.backend <> 'vm' or v_generation.slot <> 'pending' or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_vm_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'vm_generation_prerequisites_incomplete';
  end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  update private.assignment_vm_instances as instance
  set state = 'ready', provider_instance_ref = p_provider_instance_ref,
      connection_protocol = p_connection_protocol, connection_host = p_connection_host,
      connection_port = p_connection_port, ready_at = clock_timestamp(), failure_reason = null
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_generations as generation
  set slot = null, status = 'superseded', superseded_at = clock_timestamp()
  where generation.profile_id = v_generation.profile_id and generation.assignment_id = v_generation.assignment_id
    and generation.slot = 'current';
  update private.assignment_generations as generation
  set slot = 'current', status = 'ready', ready_at = clock_timestamp()
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.assignment_generation_operations as operation
  set status = 'completed', completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_generation.slot::text,
    v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
    v_instance.provider_instance_ref, v_instance.connection_protocol,
    v_instance.connection_host, v_instance.connection_port;
end
$function$;

ALTER FUNCTION "private"."complete_assignment_vm_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_course_repository_provisioning (
  p_course_id               uuid,
  p_profile_id              uuid,
  p_lease_token             uuid,
  p_external_repository_id  text,
  p_repository_name         text,
  p_external_repository_url text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_repository private.course_repository_provisioning%rowtype;
begin
  if p_external_repository_id is null
    or p_external_repository_id <> btrim(p_external_repository_id)
    or char_length(p_external_repository_id) not between 1 and 255
    or p_repository_name is null
    or p_repository_name <> btrim(p_repository_name)
    or char_length(p_repository_name) not between 1 and 100
    or p_external_repository_url is null
    or p_external_repository_url <> btrim(p_external_repository_url)
    or char_length(p_external_repository_url) not between 1 and 2048
  then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_repository';
  end if;

  -- Use the same queue-before-domain lock order as claim.
  perform private.lock_work('course_repositories', r.work_message_id, r.work_receipt)
  from private.course_repository_provisioning r
  where r.course_id = p_course_id and r.profile_id = p_profile_id;

  select repository.*
  into v_repository
  from private.course_repository_provisioning as repository
  where repository.course_id = p_course_id
    and repository.profile_id = p_profile_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'repository_provisioning_not_started';
  end if;

  if v_repository.state = 'ready' then
    if v_repository.external_repository_id = p_external_repository_id
      and v_repository.repository_name = p_repository_name
      and v_repository.external_repository_url = p_external_repository_url
    then
      return;
    end if;
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'repository_already_bound';
  end if;

  if v_repository.state <> 'provisioning'
    or v_repository.lease_token is distinct from p_lease_token
    or not private.lock_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt)
  then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'repository_lease_invalid';
  end if;

  if v_repository.repository_name is distinct from p_repository_name then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'repository_name_mismatch';
  end if;

  -- A local revocation after claim must not publish a successful result.
  if private.repository_provisioning_identity(p_course_id, p_profile_id, p_lease_token) is null then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_membership_revoked';
  end if;
  perform private.finish_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt);
  update private.course_repository_provisioning
  set state = 'ready',
      external_repository_id = p_external_repository_id,
      external_repository_url = p_external_repository_url,
      lease_token = null,
      last_error = null,
      updated_at = clock_timestamp()
  where course_id = p_course_id and profile_id = p_profile_id;
end
$function$;

ALTER FUNCTION "private"."complete_course_repository_provisioning"(uuid, uuid, uuid, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_external_invitation (
  p_course_id     uuid,
  p_profile_id    uuid,
  p_message_id    bigint,
  p_receipt       integer,
  p_invitation_id text,
  p_member_login  text,
  p_error         text,
  p_retryable     boolean
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_access private.external_course_access%rowtype; v_group record;
begin
  if not private.lock_work('course_invitations', p_message_id, p_receipt) then return; end if;
  perform 1 from public.courses where id = p_course_id for update;
  select * into v_access from private.external_course_access
    where course_id = p_course_id and profile_id = p_profile_id for update;
  if not found or v_access.work_message_id is distinct from p_message_id
    or not private.lock_work('course_invitations', p_message_id, p_receipt) then return; end if;
  if v_access.state in ('active', 'revoked') or exists (
    select 1 from public.course_memberships where course_id = p_course_id and profile_id = p_profile_id and status <> 'active'
      and created_from_access_request_id = v_access.access_request_id
  ) then
    perform private.finish_work('course_invitations', p_message_id, p_receipt);
    return;
  end if;
  select g.* into strict v_group from public.courses c
    join private.course_definition_external_groups g on g.course_definition_key = c.course_definition_key where c.id = p_course_id;
  if p_error is not null then
    perform private.record_external_course_access_status(p_course_id, p_profile_id, 'failed', p_error);
  elsif p_member_login is not null then
    perform private.confirm_external_course_access(p_course_id, p_profile_id, v_group.external_group_id,
      v_group.external_group_handle, v_access.external_invitation_id, v_access.external_user_id, p_member_login);
  else
    perform private.record_external_course_access_invitation(p_course_id, p_profile_id, v_access.invitation_method,
      case when v_access.invitation_method = 'external_user_id' then v_access.external_user_id else v_access.invitation_target end,
      p_invitation_id);
  end if;
  perform private.finish_work('course_invitations', p_message_id, p_receipt,
    case when p_error is not null and p_retryable and p_receipt < 8 then least(3600, 30 * (2 ^ (p_receipt - 1))::integer) else null end);
end
$function$;

ALTER FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_external_platform_webhook (
  p_provider_kind private.external_provider_kind,
  p_delivery_id   private.external_webhook_delivery_id,
  p_lease_token   uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_event private.external_platform_webhook_events%rowtype;
begin
  perform private.lock_work('external_webhooks', e.work_message_id, e.work_receipt)
  from private.external_platform_webhook_events e
  where e.provider_kind = p_provider_kind and e.delivery_id = p_delivery_id;
  select * into v_event from private.external_platform_webhook_events
  where provider_kind = p_provider_kind and delivery_id = p_delivery_id for update;
  if not found or v_event.state <> 'processing'
    or v_event.lease_token is distinct from p_lease_token then return; end if;
  if not private.finish_work('external_webhooks', v_event.work_message_id, v_event.work_receipt) then return; end if;
  update private.external_platform_webhook_events
  set state = 'processed', lease_token = null, processed_at = clock_timestamp()
  where provider_kind = p_provider_kind and delivery_id = p_delivery_id;
end
$function$;

ALTER FUNCTION "private"."complete_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.configure_assignment_vm_capacity (
  p_global_resource_limit         integer,
  p_max_concurrent_provisioning   integer,
  p_provisioning_timeout_seconds  integer,
  p_max_lifetime_seconds          integer,
  p_max_absolute_lifetime_seconds integer
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_global_resource_limit is null or p_max_concurrent_provisioning is null
    or p_provisioning_timeout_seconds is null or p_max_lifetime_seconds is null
    or p_max_absolute_lifetime_seconds is null
    or p_global_resource_limit not between 1 and 1000
    or p_max_concurrent_provisioning not between 1 and 20
    or p_max_concurrent_provisioning > p_global_resource_limit
    or p_provisioning_timeout_seconds not between 30 and 900
    or p_max_lifetime_seconds not between 60 and 7200
    or p_max_absolute_lifetime_seconds not between 60 and 7200
    or p_max_lifetime_seconds > p_max_absolute_lifetime_seconds
  then
    raise sqlstate 'PT400' using message = 'invalid_vm_capacity_configuration';
  end if;

  insert into private.assignment_vm_capacity (capacity_key)
  values (true) on conflict (capacity_key) do nothing;
  update private.assignment_vm_capacity as capacity
  set global_resource_limit = p_global_resource_limit,
      max_concurrent_provisioning = p_max_concurrent_provisioning,
      provisioning_timeout_seconds = p_provisioning_timeout_seconds,
      max_lifetime_seconds = p_max_lifetime_seconds,
      max_absolute_lifetime_seconds = p_max_absolute_lifetime_seconds,
      updated_at = clock_timestamp()
  where capacity.capacity_key;
end
$function$;

ALTER FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.confirm_external_course_access (
  p_course_id              uuid,
  p_profile_id             uuid,
  p_external_group_id      text,
  p_external_group_handle  text,
  p_external_invitation_id text,
  p_external_user_id       text,
  p_external_user_handle   text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_access private.external_course_access%rowtype;
  v_request private.course_access_requests%rowtype;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_provider_issuer text;
  v_membership_verification private.course_membership_verification;
begin
  if p_external_group_id is null
    or p_external_group_id <> btrim(p_external_group_id)
    or char_length(p_external_group_id) not between 1 and 255
    or p_external_group_handle is null
    or p_external_group_handle <> btrim(p_external_group_handle)
    or char_length(p_external_group_handle) not between 1 and 255
    or (p_external_invitation_id is not null and (
      p_external_invitation_id <> btrim(p_external_invitation_id)
      or char_length(p_external_invitation_id) not between 1 and 255
    ))
    or p_external_user_id is null
    or p_external_user_id <> btrim(p_external_user_id)
    or char_length(p_external_user_id) not between 1 and 255
    or p_external_user_handle is null
    or p_external_user_handle <> btrim(p_external_user_handle)
    or char_length(p_external_user_handle) not between 1 and 255
    or p_external_user_handle ~ '[[:space:]]'
  then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_membership_identity';
  end if;

  select organization.external_group_id,
         organization.external_group_handle,
         organization.provider_issuer,
         course.membership_verification
  into v_expected_external_group_id,
       v_expected_external_group_handle,
       v_provider_issuer,
       v_membership_verification
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.id = p_course_id
    and course.status = 'published'
  for update of course;

  if not found then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_offering_not_reconcilable';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'external_access_not_required';
  end if;

  select access_row.* into v_access
  from private.external_course_access as access_row
  where access_row.course_id = p_course_id and access_row.profile_id = p_profile_id
  for update;

  if not found then raise exception using errcode = 'no_data_found', message = 'external_access_not_started'; end if;

  if v_access.state = 'revoked' then return; end if;

  select request_row.* into v_request
  from private.course_access_requests as request_row
  where request_row.id = v_access.access_request_id and request_row.status = 'approved';
  if not found then raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_access_not_approved'; end if;

  if p_external_group_id is distinct from v_expected_external_group_id
    or p_external_group_handle is distinct from v_expected_external_group_handle
  then
    raise exception using errcode = 'insufficient_privilege', message = 'external_group_mismatch';
  end if;

  if v_access.external_invitation_id is distinct from p_external_invitation_id
  then
    raise exception using errcode = 'insufficient_privilege', message = 'external_invitation_mismatch';
  end if;

  if not exists (
    select 1 from private.profile_identifiers as identifier
    where identifier.profile_id = p_profile_id
      and identifier.kind = 'external_user_id'
      and identifier.issuer = v_provider_issuer
      and identifier.normalized_value = p_external_user_id
      and identifier.revoked_at is null
  ) then
    if v_access.external_user_id is not null
      or v_access.invitation_method <> 'email'
      or p_external_invitation_id is null
    then
      raise exception using errcode = 'insufficient_privilege', message = 'external_identity_mismatch';
    end if;

    if exists (
      select 1
      from private.profile_identifiers as identifier
      where identifier.kind = 'external_user_id'
        and identifier.issuer = v_provider_issuer
        and identifier.scheme_version = 1
        and identifier.normalized_value = p_external_user_id
        and identifier.profile_id <> p_profile_id
        and identifier.revoked_at is null
    ) or exists (
      select 1
      from private.profile_identifiers as identifier
      where identifier.profile_id = p_profile_id
        and identifier.kind = 'external_user_id'
        and identifier.issuer = v_provider_issuer
        and identifier.scheme_version = 1
        and identifier.normalized_value <> p_external_user_id
        and identifier.revoked_at is null
    ) then
      update private.external_course_access
      set state = 'failed',
          last_checked_at = clock_timestamp(),
          failure_code = 'external_identity_conflict'
      where course_id = p_course_id and profile_id = p_profile_id;
      return;
    end if;

    -- Email invitations may discover the provider identity only after
    -- acceptance. The trusted worker has already matched this accepted
    -- invitation ID to p_external_user_id.
    perform private.upsert_verified_identifier(
      p_profile_id,
      'external_user_id',
      v_provider_issuer,
      1,
      p_external_user_id,
      clock_timestamp(),
      null,
      null
    );
  end if;

  update private.profile_identifiers
  set revoked_at = clock_timestamp(),
      last_verified_at = clock_timestamp()
  where profile_id = p_profile_id
    and kind = 'external_user_handle'
    and issuer = v_provider_issuer
    and scheme_version = 1
    and normalized_value <> p_external_user_handle
    and revoked_at is null;

  perform private.upsert_verified_identifier(
    p_profile_id,
    'external_user_handle',
    v_provider_issuer,
    1,
    p_external_user_handle,
    clock_timestamp(),
    null,
    null
  );

  update private.external_course_access
  set external_group_id = p_external_group_id,
      external_group_handle = v_expected_external_group_handle,
      external_user_id = p_external_user_id,
      external_user_handle = p_external_user_handle,
      state = 'active',
      accepted_at = coalesce(accepted_at, clock_timestamp()),
      last_checked_at = clock_timestamp(),
      failure_code = null,
      consecutive_membership_absences = 0
  where course_id = p_course_id and profile_id = p_profile_id;

  perform private.activate_course_membership_from_request(
    v_request.id,
    case when p_external_invitation_id is null
      then 'Existing platform organization membership confirmed'
      else 'Platform organization invitation and membership confirmed'
    end
  );

end
$function$;

ALTER FUNCTION "private"."confirm_external_course_access"(uuid, uuid, text, text, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.consume_assignment_request_limit (
  p_profile_id    uuid,
  p_assignment_id uuid DEFAULT NULL::uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_scope text := case when p_assignment_id is null then 'generation'
    else 'submission:' || p_assignment_id::text end;
  v_limit integer := case when p_assignment_id is null then 6 else 2 end;
  v_window interval := case when p_assignment_id is null then interval '1 hour' else interval '1 minute' end;
  v_recent timestamptz[];
  v_now timestamptz;
begin
  insert into private.assignment_request_limits(profile_id, scope_key)
  values (p_profile_id, v_scope) on conflict do nothing;
  select recent_requests into v_recent from private.assignment_request_limits
  where profile_id = p_profile_id and scope_key = v_scope for update;
  v_now := clock_timestamp();
  select coalesce(array_agg(requested_at), '{}'::timestamptz[]) into v_recent
  from unnest(v_recent) as request(requested_at)
  where requested_at > v_now - v_window;
  if cardinality(v_recent) >= v_limit then
    raise sqlstate 'PT429' using message = 'assignment_request_rate_limited';
  end if;
  update private.assignment_request_limits
  set recent_requests = array_append(v_recent, v_now)
  where profile_id = p_profile_id and scope_key = v_scope;
end
$function$;

ALTER FUNCTION "private"."consume_assignment_request_limit"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.current_profile_id()
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_auth_user_id uuid := private.request_auth_user_id();
  v_profile_id uuid;
begin
  if v_auth_user_id is null then
    raise sqlstate 'PT401' using message = 'authentication_required';
  end if;

  select link.profile_id
  into v_profile_id
  from private.auth_user_links as link
  where link.auth_user_id = v_auth_user_id;

  if v_profile_id is null then
    raise sqlstate 'PT403' using message = 'profile_not_provisioned';
  end if;

  return v_profile_id;
end
$function$;

ALTER FUNCTION "private"."current_profile_id"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.current_worker_host_id()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT host.worker_host_id
    FROM private.worker_hosts host
   WHERE ((host.database_login_role = SESSION_USER) AND (host.status <> 'disabled'::private.worker_host_status));
END;

ALTER FUNCTION "private"."current_worker_host_id"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.effective_assignment_group_deadline (
  p_assignment_group_id uuid,
  p_course_id           uuid,
  p_profile_id          uuid
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_effective_deadline timestamptz;
begin
  select case
    when group_row.submission_deadline is null then extension_row.extended_until
    when extension_row.extended_until is null then group_row.submission_deadline
    else greatest(group_row.submission_deadline, extension_row.extended_until)
  end
  into v_effective_deadline
  from private.assignment_groups as group_row
  left join private.assignment_group_learner_extensions as extension_row
    on extension_row.assignment_group_id = group_row.id
   and extension_row.course_id = group_row.course_id
   and extension_row.profile_id = p_profile_id
  where group_row.id = p_assignment_group_id
    and group_row.course_id = p_course_id;

  return v_effective_deadline;
end
$function$;

CREATE OR REPLACE FUNCTION private.effective_assignment_deadline (
  p_assignment_id uuid,
  p_course_id     uuid,
  p_profile_id    uuid
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.effective_assignment_group_deadline(assignment.assignment_group_id, assignment.course_id, effective_assignment_deadline.p_profile_id)
  AS effective_assignment_group_deadline
    FROM private.assignments assignment
   WHERE ((assignment.id = effective_assignment_deadline.p_assignment_id) AND (assignment.course_id = effective_assignment_deadline.p_course_id));
END;

ALTER FUNCTION "private"."effective_assignment_deadline"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."effective_assignment_group_deadline"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.emit_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_delay_seconds        integer DEFAULT 0
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_control private.assignment_vm_control_operations%rowtype;
begin
  if p_control_operation_id is null or p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_delivery';
  end if;
  select control.* into v_control from private.assignment_vm_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found or v_control.status not in ('queued', 'claimed') then return; end if;
  if not private.assignment_queue_delivery('cleanup_vm', v_control.control_operation_id, 'exists') then
    perform private.send_work('cleanup_vm', pg_catalog.jsonb_build_object(
      'queue_message_schema_version', 1,
      'control_operation_id', v_control.control_operation_id,
      'instance_id', v_control.instance_id,
      'instance_incarnation', v_control.instance_incarnation,
      'operation', 'cleanup_vm'
    ), p_delay_seconds);
  elsif p_delay_seconds = 0 and v_control.status = 'queued' then
    perform private.assignment_queue_delivery('cleanup_vm', v_control.control_operation_id, 'release');
  end if;
end
$function$;

ALTER FUNCTION "private"."emit_assignment_vm_cleanup"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.enqueue_assignment_generation_operation (
  p_generation_id uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  return private.enqueue_assignment_operation(p_generation_id, 'build_assignment_artifact');
end
$function$;

ALTER FUNCTION "private"."enqueue_assignment_generation_operation"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.enqueue_assignment_operation (
  p_generation_id  uuid,
  p_operation_kind private.assignment_generation_operation_kind
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_generation private.assignment_generations%rowtype;
  v_operation_id uuid;
  v_assignment_version text;
  v_inserted boolean := false;
  v_queue text;
begin
  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = p_generation_id
    and generation.slot = 'pending'
    and generation.status = 'pending';

  if not found then
    raise sqlstate 'PT404' using message = 'pending_generation_not_found';
  end if;

  if p_operation_kind = 'build_assignment_artifact'
    and v_generation.backend not in ('artifact', 'vm')
  then
    raise sqlstate 'PT400' using message = 'artifact_operation_backend_mismatch';
  elsif p_operation_kind = 'provision_vm'
    and v_generation.backend <> 'vm'
  then
    raise sqlstate 'PT400' using message = 'vm_operation_backend_mismatch';
  end if;

  v_queue := case p_operation_kind
    when 'build_assignment_artifact' then 'build_assignment_artifact'
    when 'provision_vm' then 'provision_vm'
  end;

  select version.assignment_version::text
  into v_assignment_version
  from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id
    and version.assignment_definition_id = v_generation.assignment_definition_id
    and version.assignment_key = v_generation.assignment_key;

  insert into private.assignment_generation_operations (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_kind
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    p_operation_kind
  )
  on conflict (generation_id, operation_kind) do nothing
  returning operation_id into v_operation_id;

  if v_operation_id is null then
    select operation.operation_id
    into strict v_operation_id
    from private.assignment_generation_operations as operation
    where operation.generation_id = v_generation.generation_id
      and operation.operation_kind = p_operation_kind;
  else
    v_inserted := true;
  end if;

  if v_inserted then
    perform private.send_work(
      v_queue,
      pg_catalog.jsonb_build_object(
        'queue_message_schema_version', 1,
        'operation_id', v_operation_id,
        'generation_id', v_generation.generation_id,
        'assignment_id', v_generation.assignment_id,
        'assignment_version', v_assignment_version,
        'backend', v_generation.backend::text,
        'operation', p_operation_kind::text
      )
    );
  end if;

  return v_operation_id;
end
$function$;

ALTER FUNCTION "private"."enqueue_assignment_operation"(uuid, private.assignment_generation_operation_kind) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.enqueue_course_repository_provisioning (
  p_course_id  uuid,
  p_profile_id uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_definition_key text;
  v_access_request_id uuid;
  v_external_group_id text;
  v_external_group_handle text;
  v_repository_template_owner text;
  v_repository_template_name text;
begin
  select
    course.course_definition_key,
    request_row.id,
    organization.external_group_id,
    organization.external_group_handle,
    organization.repository_template_owner,
    organization.repository_template_name
  into
    v_course_definition_key,
    v_access_request_id,
    v_external_group_id,
    v_external_group_handle,
    v_repository_template_owner,
    v_repository_template_name
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = p_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  join private.course_access_requests as request_row
    on request_row.course_id = course.id
   and request_row.requester_profile_id = p_profile_id
   and request_row.id = membership.created_from_access_request_id
   and request_row.status = 'approved'
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.id = p_course_id
    and course.status = 'published'
    and (
      course.membership_verification = 'approval_only'
      or exists (
        select 1
        from private.external_course_access as access_row
        where access_row.course_id = course.id
          and access_row.profile_id = p_profile_id
          and access_row.state = 'active'
          and access_row.external_group_id = organization.external_group_id
          and access_row.external_group_handle = organization.external_group_handle
      )
    )
  for update of course;

  if v_access_request_id is null then
    return false;
  end if;

  insert into private.course_repository_provisioning (
    course_id,
    profile_id,
    course_definition_key,
    access_request_id,
    external_group_id,
    external_group_handle,
    repository_template_owner,
    repository_template_name
  ) values (
    p_course_id,
    p_profile_id,
    v_course_definition_key,
    v_access_request_id,
    v_external_group_id,
    v_external_group_handle,
    v_repository_template_owner,
    v_repository_template_name
  )
  on conflict (course_id, profile_id) do update
  set access_request_id = excluded.access_request_id,
      state = (
        case when course_repository_provisioning.state = 'ready' then 'ready' else 'queued' end
      )::private.repository_provisioning_state,
      lease_token = null, attempt_count = 0, last_error = null
  where course_repository_provisioning.access_request_id <> excluded.access_request_id;

  return true;
end
$function$;

ALTER FUNCTION "private"."enqueue_course_repository_provisioning"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.ensure_assignment_vm_cleanup (
  p_instance_id   uuid,
  p_delay_seconds integer DEFAULT 0
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_instance private.assignment_vm_instances%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_key private.assignment_idempotency_key;
begin
  if p_instance_id is null or p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_request';
  end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id for update;
  if not found then raise sqlstate 'PT404' using message = 'vm_instance_not_found'; end if;
  select control.* into v_control from private.assignment_vm_control_operations as control
  where control.instance_id = v_instance.instance_id
    and control.instance_incarnation = v_instance.instance_incarnation
    and control.status in ('queued', 'claimed')
  for update;
  if found then
    perform private.emit_assignment_vm_cleanup(v_control.control_operation_id, p_delay_seconds);
    return v_control.control_operation_id;
  end if;
  v_key := ('cleanup-' || pg_catalog.md5(
    v_instance.instance_id::text || ':' || v_instance.instance_incarnation::text
  ))::private.assignment_idempotency_key;
  insert into private.assignment_vm_control_operations (
    generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
    control_kind, status, request_idempotency_key
  ) values (
    v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
    v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'queued', v_key
  ) returning * into v_control;
  perform private.emit_assignment_vm_cleanup(v_control.control_operation_id, p_delay_seconds);
  return v_control.control_operation_id;
end
$function$;

ALTER FUNCTION "private"."ensure_assignment_vm_cleanup"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.ensure_auth_user_profile (
  p_auth_user_id uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
begin
  if p_auth_user_id is null then
    raise exception using errcode = 'null_value_not_allowed', message = 'auth_user_id_required';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_auth_user_id::text, 0)
  );

  perform 1
  from private.auth_users as auth_user
  where auth_user.id = p_auth_user_id;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'auth_user_not_found';
  end if;

  select link.profile_id
  into v_profile_id
  from private.auth_user_links as link
  where link.auth_user_id = p_auth_user_id;

  if v_profile_id is not null then
    return v_profile_id;
  end if;

  insert into public.profiles default values
  returning id into v_profile_id;

  insert into private.auth_user_links (auth_user_id, profile_id)
  values (p_auth_user_id, v_profile_id);

  return v_profile_id;
end
$function$;

ALTER FUNCTION "private"."ensure_auth_user_profile"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.fail_assignment_artifact_build (
  p_operation_id uuid,
  p_lease_token  uuid,
  p_reason       text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null or p_reason is null then
    raise sqlstate 'PT400' using message = 'artifact_failure_request_required';
  end if;

  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_artifact_failure_reason';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.status = 'failed' then
    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id
      and generation.profile_id = v_operation.profile_id
      and generation.assignment_id = v_operation.assignment_id
      and generation.course_id = v_operation.course_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  perform 1
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found or v_generation.slot <> 'pending' or v_generation.status <> 'pending' then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  update private.assignment_generations as generation
  set slot = null,
      status = 'failed',
      failed_at = clock_timestamp(),
      terminal_reason = v_reason
  where generation.generation_id = v_generation.generation_id;

  update private.assignment_generation_operations as operation
  set status = 'failed',
      failed_at = clock_timestamp(),
      terminal_reason = v_reason
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text;
end
$function$;

ALTER FUNCTION "private"."fail_assignment_artifact_build"(uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.fail_assignment_vm_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_instance_id           uuid,
  p_instance_incarnation  uuid,
  p_reason                text
)
  RETURNS TABLE (
    instance_id       uuid,
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    instance_state    text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_instance private.assignment_vm_instances%rowtype;
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_reason is null
  then raise sqlstate 'PT400' using message = 'vm_provision_failure_required'; end if;
  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_vm_failure_reason';
  end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_operation.operation_kind <> 'provision_vm' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'vm_instance_not_found'; end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if v_operation.status = 'failed' then
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_instance.state::text;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning'
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed'; end if;
  update private.assignment_vm_instances as instance
  set state = 'cleanup_pending', failure_reason = v_reason
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_generations as generation
  set slot = null, status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.assignment_generation_operations as operation
  set status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_instance.state::text;
end
$function$;

ALTER FUNCTION "private"."fail_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.finish_work (
  p_queue      text,
  p_message_id bigint,
  p_receipt    integer,
  p_delay      integer DEFAULT NULL::integer
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not private.lock_work(p_queue, p_message_id, p_receipt) then return false; end if;
  if p_delay is null then
    perform pgmq.delete(p_queue, p_message_id);
  else
    perform pgmq.set_vt(p_queue, p_message_id, greatest(1, p_delay));
  end if;
  return true;
end
$function$;

CREATE OR REPLACE FUNCTION private.get_assignment_work_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    input_schema_version integer,
    generation_id        uuid,
    assignment_key       text,
    assignment_version   text,
    backend              text,
    source_ref           text,
    source_digest        text,
    image_ref            text,
    image_digest         text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.assignment_generation_operations%rowtype;
  v_host private.worker_hosts%rowtype;
begin
  perform private.lock_assignment_execution(operation.course_id, operation.profile_id, true)
  from private.assignment_generation_operations as operation where operation.operation_id = p_operation_id;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  select * into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id and operation.status = 'claimed'
    and operation.worker_host_id = v_host.worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_lease_token and operation.lease_expires_at > clock_timestamp()
    and v_host.status = 'active'
    and ((v_host.worker_kind = 'artifact_builder' and operation.operation_kind = 'build_assignment_artifact')
      or (v_host.worker_kind = 'vm_worker' and operation.operation_kind = 'provision_vm'));
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
  return query
  select 1, generation.generation_id, generation.assignment_key::text,
    version.assignment_version::text, generation.backend::text,
    case when v_host.worker_kind = 'artifact_builder' then release.artifact_ref end,
    case when v_host.worker_kind = 'artifact_builder' then release.course_release_digest end,
    case when v_host.worker_kind = 'vm_worker' then artifact.artifact_ref end,
    case when v_host.worker_kind = 'vm_worker' then artifact.artifact_digest end
  from private.assignment_generations as generation
  join private.assignment_versions as version on version.id = generation.assignment_version_id
  join private.course_definition_releases as release on release.id = generation.course_definition_release_id
  left join private.assignment_generation_artifacts as artifact on artifact.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and private.worker_supports_assignment_version(v_host.worker_host_id, version.id);
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
end
$function$;

ALTER FUNCTION "private"."get_assignment_work_input"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.handle_auth_identity_changed()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.sync_auth_identity(new.id);
  return new;
end
$function$;

ALTER FUNCTION "private"."handle_auth_identity_changed"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.handle_auth_user_created()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.ensure_auth_user_profile(new.id);
  return new;
end
$function$;

ALTER FUNCTION "private"."handle_auth_user_created"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.has_course_role (
  p_course_id uuid,
  p_roles     private.course_membership_role[]
)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
begin
  if p_course_id is null or coalesce(cardinality(p_roles), 0) = 0 then
    return false;
  end if;

  v_profile_id := private.current_profile_id();

  return exists (
    select 1
    from public.course_memberships as membership
    where membership.course_id = p_course_id
      and membership.profile_id = v_profile_id
      and membership.status = 'active'
      and membership.role = any (p_roles)
  );
end
$function$;

ALTER FUNCTION "private"."has_course_role"(uuid, private.course_membership_role[]) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.jsonb_matches_object_shape (
  p_value    jsonb,
  p_required jsonb,
  p_optional jsonb DEFAULT '{}'::jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select case when jsonb_typeof(p_value) is distinct from 'object' then false else
    p_value ?& array(select jsonb_object_keys(p_required))
    and not exists (
      select 1 from jsonb_each(p_value) as field(key, value)
      where not ((p_required || p_optional) ? field.key)
        or (jsonb_typeof(field.value) is distinct from (p_required || p_optional)->>field.key
          and not (p_optional ? field.key and field.value = 'null'::jsonb))
    ) end;
$function$;

ALTER FUNCTION "private"."jsonb_matches_object_shape"(jsonb, jsonb, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_assignment_execution (
  p_course_id      uuid,
  p_profile_id     uuid,
  p_require_active boolean DEFAULT true
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if p_course_id is null then
    return;
  end if;
  perform 1 from public.courses where id = p_course_id for update;
  if p_require_active and not exists (
    select 1 from public.course_memberships
    where course_id = p_course_id and profile_id = p_profile_id
      and role = 'learner' and status = 'active'
  ) then
    raise sqlstate 'PT403' using message = 'assignment_membership_inactive';
  end if;
end
$function$;

ALTER FUNCTION "private"."lock_assignment_execution"(uuid, uuid, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_work (
  p_queue      text,
  p_message_id bigint,
  p_receipt    integer
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_current boolean;
begin
  execute format('select true from pgmq.%I where msg_id = $1 and read_ct = $2 and vt > clock_timestamp() for update', 'q_' || p_queue)
    into v_current using p_message_id, p_receipt;
  return coalesce(v_current, false);
end
$function$;

CREATE OR REPLACE FUNCTION private.normalize_assignment_answer (
  p_normalizer private.assignment_normalizer,
  p_answer     text
)
  RETURNS text
  LANGUAGE plpgsql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
begin
  return case p_normalizer
    when 'exact-v1' then p_answer
    when 'trim-v1' then btrim(p_answer)
  end;
end
$function$;

ALTER FUNCTION "private"."normalize_assignment_answer"(private.assignment_normalizer, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.parse_assignment_subpart_input (
  p_value jsonb
)
  RETURNS private.assignment_subpart_input
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare v_part private.assignment_subpart_input;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"subpart_key":"string","subpart_type":"string","points":"number","is_required":"boolean"}',
    '{"normalizer":"string","verifier_kind":"string","max_answer_bytes":"number","shared_answer":"string","pepper_id":"string"}')
    or (p_value->>'points') !~ '^[0-9]+$'
    or (p_value->>'max_answer_bytes') !~ '^[0-9]+$' then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;
  v_part := jsonb_populate_record(null::private.assignment_subpart_input, p_value);
  if not private.valid_assignment_subpart_contract(v_part.subpart_type, v_part.points,
    v_part.normalizer, v_part.verifier_kind, v_part.max_answer_bytes)
    or (v_part.verifier_kind = 'shared' and (v_part.shared_answer is null or v_part.pepper_id is null))
    or (v_part.verifier_kind is distinct from 'shared' and (v_part.shared_answer is not null or v_part.pepper_id is not null)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;
  return v_part;
end
$function$;

ALTER FUNCTION "private"."parse_assignment_subpart_input"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_assignment_release (
  p_offering_key        text,
  p_release_id          uuid,
  p_assignments         jsonb,
  p_expected_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course public.courses%rowtype;
  v_item jsonb;
  v_part_json jsonb;
  v_part private.assignment_subpart_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.assignment_capability[];
  v_mapping jsonb := '[]'::jsonb;
  v_offering jsonb := '[]'::jsonb;
  v_count integer;
begin
  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array'
    or p_release_id is null or p_expected_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  if jsonb_array_length(p_assignments) = 0 then
    raise sqlstate 'PT400' using message = 'empty_assignment_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_assignments) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"assignment_key":"string","assignment_version":"string","backend":"string","group_key":"string","subparts":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string"}'))
    or (select count(*) <> count(distinct value->>'assignment_key') from jsonb_array_elements(p_assignments)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  select * into v_course from public.courses where offering_key = p_offering_key for update;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if v_course.status = 'archived' then
    raise sqlstate 'PT409' using message = 'course_offering_archived';
  end if;
  if v_course.course_definition_release_id not in (p_expected_release_id, p_release_id) then
    raise sqlstate 'PT409' using message = 'course_release_changed';
  end if;
  if not exists (select 1 from private.course_definition_releases
    where id = p_release_id and course_definition_key = v_course.course_definition_key) then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;
  -- Match the lower-level release publisher's lock order before registering
  -- subparts. Sort natural keys so multi-assignment publications also agree.
  perform pg_advisory_xact_lock(hashtextextended('assignment-release:' || p_release_id::text, 0));
  for v_item in select value from jsonb_array_elements(p_assignments) order by value->>'assignment_key'
  loop
    v_definition_id := private.register_assignment_definition(v_course.course_definition_key, v_item->>'assignment_key');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;
    select coalesce(array_agg(value::private.assignment_capability), '{}'::private.assignment_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_assignment_version(v_definition_id, v_item->>'assignment_version',
      (v_item->>'backend')::private.assignment_backend, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'subparts') as part(value)
      group by value->>'subpart_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_assignment_subpart';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'subparts') order by value->>'subpart_key'
    loop
      v_part := private.parse_assignment_subpart_input(v_part_json);
      if v_item->>'backend' = 'static' and v_part.verifier_kind = 'generated' then
        raise sqlstate 'PT400' using message = 'static_assignment_requires_shared_verifier';
      end if;
      perform private.register_assignment_version_subpart(v_version_id, v_part.subpart_key,
        v_part.subpart_type, v_part.points, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes);
      if v_part.verifier_kind = 'shared' then
        perform private.register_shared_assignment_verifier(v_version_id, v_part.subpart_key,
          v_part.shared_answer, v_part.pepper_id);
      end if;
    end loop;
    if (select count(*) from private.assignment_version_subparts where assignment_version_id = v_version_id)
      <> jsonb_array_length(v_item->'subparts') then
      raise sqlstate 'PT409' using message = 'assignment_subpart_set_mismatch';
    end if;
    v_mapping := v_mapping || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'assignment_version', v_item->>'assignment_version');
    v_offering := v_offering || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'group_key', v_item->>'group_key', 'submission_deadline', v_item->>'submission_deadline');
  end loop;
  perform private.publish_course_release_assignments(p_release_id, v_mapping);
  if (select count(*) from private.course_release_assignments where course_definition_release_id = p_release_id)
    <> jsonb_array_length(p_assignments) then
    raise sqlstate 'PT409' using message = 'release_assignment_set_mismatch';
  end if;
  update public.courses set course_definition_release_id = p_release_id
  where id = v_course.id and course_definition_release_id <> p_release_id;
  v_count := private.publish_course_offering_assignments(p_offering_key, v_offering);
  return v_count;
end
$function$;

ALTER FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_course_offering_assignments (
  p_offering_key text,
  p_assignments  jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_course_definition_key text;
  v_release_id uuid;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_group_key private.assignment_group_key;
  v_deadline timestamptz;
  v_group_id uuid;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing private.assignments%rowtype;
  v_inserted integer := 0;
begin
  if p_offering_key is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;

  select course.id,
         course.course_definition_key,
         course.course_definition_release_id
  into v_course_id,
       v_course_definition_key,
       v_release_id
  from public.courses as course
  where course.offering_key = p_offering_key
  for update;

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
  loop
    if v_item->>'assignment_key' is null or v_item->>'group_key' is null then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_group_key := (v_item->>'group_key')::private.assignment_group_key;
    v_deadline := case
      when v_item ? 'submission_deadline'
        and v_item->>'submission_deadline' is not null
      then (v_item->>'submission_deadline')::timestamptz
      else null
    end;

    select group_row.id
    into v_group_id
    from private.assignment_groups as group_row
    where group_row.course_id = v_course_id
      and group_row.group_key = v_group_key
    for update;

    if v_group_id is null then
      insert into private.assignment_groups (
        course_id,
        group_key,
        submission_deadline
      )
      values (v_course_id, v_group_key, v_deadline)
      returning id into v_group_id;
    end if;
    -- Publication initializes new groups only. Existing deadlines belong to
    -- the audited staff API, so release retries cannot undo their extensions.

    select release_assignment.assignment_definition_id,
           release_assignment.assignment_version_id
    into v_definition_id,
         v_version_id
    from private.course_release_assignments as release_assignment
    where release_assignment.course_definition_release_id = v_release_id
      and release_assignment.course_definition_key = v_course_definition_key
      and release_assignment.assignment_key = v_assignment_key;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_not_published_in_release';
    end if;

    insert into private.assignments (
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      assignment_group_id
    )
    values (
      v_course_id,
      v_course_definition_key,
      v_release_id,
      v_definition_id,
      v_version_id,
      v_assignment_key,
      v_group_id
    )
    on conflict (course_id, assignment_key) do nothing
    returning * into v_existing;

    if v_existing.id is null then
      select assignment.*
      into strict v_existing
      from private.assignments as assignment
      where assignment.course_id = v_course_id
        and assignment.assignment_key = v_assignment_key
      for update;

      if v_existing.assignment_definition_id <> v_definition_id
        or v_existing.assignment_group_id <> v_group_id
      then
        raise sqlstate 'PT409' using message = 'assignment_publication_conflict';
      end if;

      update private.assignments
      set course_definition_release_id = v_release_id,
          assignment_version_id = v_version_id
      where id = v_existing.id
        and (course_definition_release_id <> v_release_id
          or assignment_version_id <> v_version_id);
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return v_inserted;
end
$function$;

ALTER FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_course_release_assignments (
  p_course_definition_release_id uuid,
  p_assignments                  jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_definition_key text;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing_version_id uuid;
  v_inserted integer := 0;
  v_already_published boolean;
begin
  if p_course_definition_release_id is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
  end if;

  -- One atomic mapping set per release; identical/subset retries are safe.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'assignment-release:' || p_course_definition_release_id::text, 0
  ));
  select exists (
    select 1 from private.course_release_assignments
    where course_definition_release_id = p_course_definition_release_id
  ) into v_already_published;

  select release.course_definition_key
  into v_course_definition_key
  from private.course_definition_releases as release
  where release.id = p_course_definition_release_id;

  if v_course_definition_key is null then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
    order by value->>'assignment_key'
  loop
    if v_item->>'assignment_key' is null or v_item->>'assignment_version' is null then
      raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_assignment_version := (v_item->>'assignment_version')::private.assignment_semver;

    select definition.id
    into v_definition_id
    from private.assignment_definitions as definition
    where definition.course_definition_key = v_course_definition_key
      and definition.assignment_key = v_assignment_key;

    select version.id
    into v_version_id
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition_id
      and version.assignment_version = v_assignment_version;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_version_not_registered';
    end if;

    if v_already_published and not exists (
      select 1 from private.course_release_assignments
      where course_definition_release_id = p_course_definition_release_id
        and assignment_key = v_assignment_key
    ) then
      raise sqlstate 'PT409' using message = 'release_assignment_set_published';
    end if;

    insert into private.course_release_assignments (
      course_definition_release_id,
      course_definition_key,
      assignment_definition_id,
      assignment_version_id,
      assignment_key
    )
    values (
      p_course_definition_release_id,
      v_course_definition_key,
      v_definition_id,
      v_version_id,
      v_assignment_key
    )
    on conflict (course_definition_release_id, assignment_key) do nothing
    returning assignment_version_id into v_existing_version_id;

    if v_existing_version_id is null then
      select release_assignment.assignment_version_id
      into strict v_existing_version_id
      from private.course_release_assignments as release_assignment
      where release_assignment.course_definition_release_id = p_course_definition_release_id
        and release_assignment.assignment_key = v_assignment_key;

      if v_existing_version_id <> v_version_id then
        raise sqlstate 'PT409' using message = 'release_assignment_mapping_conflict';
      end if;
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return v_inserted;
end
$function$;

ALTER FUNCTION "private"."publish_course_release_assignments"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.purge_assignment_submission_answers (
  p_limit integer DEFAULT 1000
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_limit integer;
  v_deleted integer;
begin
  v_limit := coalesce(p_limit, 1000);
  if v_limit < 1 or v_limit > 10000 then
    raise sqlstate 'PT400' using message = 'invalid_retention_batch_size';
  end if;

  with candidates as (
    select answer.submission_id
    from private.assignment_submission_answers as answer
    join private.assignment_submissions as submission
      on submission.submission_id = answer.submission_id
    where submission.answer_retention_until <= clock_timestamp()
    order by submission.answer_retention_until, answer.submission_id
    limit v_limit
  )
  delete from private.assignment_submission_answers as answer
  using candidates
  where answer.submission_id = candidates.submission_id;

  get diagnostics v_deleted = row_count;
  return v_deleted;
end
$function$;

ALTER FUNCTION "private"."purge_assignment_submission_answers"(integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.purge_external_platform_webhook_events (
  p_retention interval DEFAULT '7 days'::interval
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_purged integer;
begin
  if p_retention is null or p_retention <= interval '0' then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_webhook_retention';
  end if;

  delete from private.external_platform_webhook_events
  where state in ('processed', 'blocked')
    and updated_at < clock_timestamp() - p_retention;

  get diagnostics v_purged = row_count;
  return v_purged;
end
$function$;

CREATE OR REPLACE FUNCTION private.read_work (
  p_queue  text,
  p_filter jsonb DEFAULT '{}'::jsonb
)
  RETURNS TABLE (
    message_id bigint,
    receipt    integer,
    payload    jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then return; end if;
  return query select msg.msg_id, msg.read_ct, msg.message
    from pgmq.read(p_queue, 300, 1, p_filter) msg;
end
$function$;

CREATE OR REPLACE FUNCTION private.reconcile_auth_identities()
  RETURNS TABLE (
    auth_identity_id uuid,
    status           text,
    detail           text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_identity_id uuid;
begin
  for v_identity_id in
    select identity_row.id
    from private.auth_identities as identity_row
    order by identity_row.created_at, identity_row.id
  loop
    auth_identity_id := v_identity_id;

    begin
      perform private.sync_auth_identity(v_identity_id);
      status := 'synced';
      detail := null;
    exception when others then
      status := 'error';
      detail := sqlstate || ':' || sqlerrm;
    end;

    return next;
  end loop;
end
$function$;

ALTER FUNCTION "private"."reconcile_auth_identities"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.reconcile_auth_users()
  RETURNS TABLE (
    auth_user_id uuid,
    profile_id   uuid,
    action       text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_auth_user_id uuid;
begin
  for v_auth_user_id in
    select auth_user.id
    from private.auth_users as auth_user
    left join private.auth_user_links as link
      on link.auth_user_id = auth_user.id
    where link.auth_user_id is null
      and auth_user.deleted_at is null
    order by auth_user.created_at, auth_user.id
  loop
    auth_user_id := v_auth_user_id;
    profile_id := private.ensure_auth_user_profile(v_auth_user_id);
    action := 'created_profile_link';
    return next;
  end loop;
end
$function$;

ALTER FUNCTION "private"."reconcile_auth_users"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_course_repository_provisioning_failure (
  p_course_id   uuid,
  p_profile_id  uuid,
  p_lease_token uuid,
  p_error_code  text,
  p_retryable   boolean
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_repository private.course_repository_provisioning%rowtype;
  v_retry_after_seconds integer;
begin
  if p_error_code is null
    or p_error_code <> btrim(p_error_code)
    or char_length(p_error_code) not between 1 and 255
    or p_retryable is null
  then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_repository_failure';
  end if;

  -- Use the same queue-before-domain lock order as claim.
  perform private.lock_work('course_repositories', r.work_message_id, r.work_receipt)
  from private.course_repository_provisioning r
  where r.course_id = p_course_id and r.profile_id = p_profile_id;

  select repository.*
  into v_repository
  from private.course_repository_provisioning as repository
  where repository.course_id = p_course_id
    and repository.profile_id = p_profile_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'repository_provisioning_not_started';
  end if;

  if v_repository.state in ('retry_wait', 'blocked')
    and v_repository.last_error = p_error_code
  then
    return;
  end if;

  if v_repository.state <> 'provisioning'
    or v_repository.lease_token is distinct from p_lease_token
    or not private.lock_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt)
  then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'repository_lease_invalid';
  end if;

  v_retry_after_seconds := least(
    3600,
    30 * (2 ^ least(greatest(v_repository.attempt_count - 1, 0), 7))::integer
  );

  perform private.finish_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt,
    case when p_retryable and v_repository.attempt_count < 8 then v_retry_after_seconds else null end);
  update private.course_repository_provisioning
  set state = (
        case
          when p_retryable and v_repository.attempt_count < 8 then 'retry_wait'
          else 'blocked'
        end
      )::private.repository_provisioning_state,
      lease_token = null,
      last_error = p_error_code,
      updated_at = clock_timestamp()
  where course_id = p_course_id and profile_id = p_profile_id;
end
$function$;

ALTER FUNCTION "private"."record_course_repository_provisioning_failure"(uuid, uuid, uuid, text, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_external_course_access_check_failure (
  p_course_id    uuid,
  p_profile_id   uuid,
  p_failure_code text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_failure_code text := nullif(btrim(p_failure_code), '');
begin
  if v_failure_code is null or char_length(v_failure_code) > 255 then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_access_failure_code';
  end if;

  update private.external_course_access as access_row
  set last_checked_at = clock_timestamp(),
      failure_code = v_failure_code
  from private.course_access_requests as request_row,
       public.courses as course
  where access_row.course_id = p_course_id
    and access_row.profile_id = p_profile_id
    and request_row.id = access_row.access_request_id
    and request_row.course_id = access_row.course_id
    and request_row.requester_profile_id = access_row.profile_id
    and request_row.status = 'approved'
    and course.id = access_row.course_id
    and course.status = 'published'
    and access_row.state <> 'revoked';

  if not found then
    raise exception using errcode = 'no_data_found', message = 'external_access_not_reconcilable';
  end if;
end
$function$;

ALTER FUNCTION "private"."record_external_course_access_check_failure"(uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_external_course_access_invitation (
  p_course_id              uuid,
  p_profile_id             uuid,
  p_invitation_method      private.external_invitation_method,
  p_invitation_target      text,
  p_external_invitation_id text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_access private.external_course_access%rowtype;
  v_expected_target text;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_email_domain text;
  v_email_domain_enforced boolean;
  v_email_domain_allowed boolean;
  v_membership_verification private.course_membership_verification;
begin
  if p_invitation_method not in ('email', 'external_user_id')
    or p_invitation_target is null
    or p_invitation_target <> btrim(p_invitation_target)
    or char_length(p_invitation_target) not between 1 and 512
    or p_external_invitation_id is null
    or p_external_invitation_id <> btrim(p_external_invitation_id)
    or char_length(p_external_invitation_id) not between 1 and 255
  then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_invitation_target';
  end if;

  if p_invitation_method = 'email' then
    p_invitation_target := lower(p_invitation_target);
    v_email_domain := split_part(p_invitation_target, '@', 2);
    if p_invitation_target !~ '^[^@[:space:]]+@[^@[:space:]]+$'
      or v_email_domain ~ '(^[.]|[.]$|[.][.])' then
      raise exception using errcode = 'invalid_parameter_value', message = 'email_domain_not_allowed';
    end if;

    select organization.email_domain_enforced,
           exists (
             select 1
             from private.course_definition_external_email_domains as domain
             where domain.course_definition_key = organization.course_definition_key
               and (v_email_domain = domain.domain_suffix
                 or v_email_domain like '%.' || domain.domain_suffix)
           )
    into v_email_domain_enforced, v_email_domain_allowed
    from public.courses as course
    join private.course_definition_external_groups as organization
      on organization.course_definition_key = course.course_definition_key
    where course.id = p_course_id;

    if coalesce(v_email_domain_enforced, true)
      and not coalesce(v_email_domain_allowed, false) then
      raise exception using errcode = 'invalid_parameter_value', message = 'email_domain_not_allowed';
    end if;
  end if;

  select course.membership_verification
  into v_membership_verification
  from public.courses as course
  where course.id = p_course_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'course_not_found';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'external_access_not_required';
  end if;

  select access_row.*
  into v_access
  from private.external_course_access as access_row
  where access_row.course_id = p_course_id
    and access_row.profile_id = p_profile_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'external_access_not_started';
  end if;

  perform 1
  from private.course_access_requests as request_row
  where request_row.id = v_access.access_request_id
    and request_row.course_id = p_course_id
    and request_row.requester_profile_id = p_profile_id
    and request_row.status = 'approved';

  if not found then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_access_not_approved';
  end if;

  if p_invitation_method <> 'email' then
    v_expected_target := v_access.external_user_id;
    if v_expected_target is null or v_expected_target <> p_invitation_target then
      raise exception using errcode = 'insufficient_privilege', message = 'external_invitation_identity_mismatch';
    end if;
  end if;

  select organization.external_group_id, organization.external_group_handle
  into v_expected_external_group_id, v_expected_external_group_handle
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.id = p_course_id;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'external_group_not_configured';
  end if;

  if v_access.state in ('active', 'revoked') then
    return;
  end if;

  if v_access.state = 'invitation_pending'
    and v_access.external_invitation_id = p_external_invitation_id
    and v_access.invitation_method = p_invitation_method
    and v_access.invitation_target = p_invitation_target
  then
    return;
  end if;

  update private.external_course_access
  set external_group_id = v_expected_external_group_id,
      external_group_handle = v_expected_external_group_handle,
      external_invitation_id = p_external_invitation_id,
      invitation_method = p_invitation_method,
      invitation_target = p_invitation_target,
      state = 'invitation_pending',
      invited_at = case
        when external_invitation_id is distinct from p_external_invitation_id
          then clock_timestamp()
        else coalesce(invited_at, clock_timestamp())
      end,
      accepted_at = null,
      last_checked_at = clock_timestamp(),
      failure_code = null,
      consecutive_membership_absences = 0
  where course_id = p_course_id and profile_id = p_profile_id;
end
$function$;

ALTER FUNCTION "private"."record_external_course_access_invitation"(uuid, uuid, private.external_invitation_method, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_external_course_access_membership_absence (
  p_course_id  uuid,
  p_profile_id uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_absence_count integer;
begin
  perform 1
  from public.courses as course
  where course.id = p_course_id
    and course.status = 'published'
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'published_course_not_found';
  end if;

  update private.external_course_access as access_row
  set consecutive_membership_absences = access_row.consecutive_membership_absences + 1,
      last_checked_at = clock_timestamp(),
      failure_code = 'external_membership_temporarily_missing'
  from private.course_access_requests as request_row
  where access_row.course_id = p_course_id
    and access_row.profile_id = p_profile_id
    and access_row.state = 'active'
    and request_row.id = access_row.access_request_id
    and request_row.course_id = access_row.course_id
    and request_row.requester_profile_id = access_row.profile_id
    and request_row.status = 'approved'
  returning access_row.consecutive_membership_absences into v_absence_count;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'active_external_access_not_reconcilable';
  end if;

  if v_absence_count < 3 then
    return false;
  end if;

  perform private.record_external_course_access_status(
    p_course_id,
    p_profile_id,
    'revoked',
    null
  );
  return true;
end
$function$;

ALTER FUNCTION "private"."record_external_course_access_membership_absence"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_external_course_access_status (
  p_course_id    uuid,
  p_profile_id   uuid,
  p_state        private.external_course_access_state,
  p_failure_code text                                 DEFAULT NULL::text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_access private.external_course_access%rowtype;
  v_request private.course_access_requests%rowtype;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_failure_code text := nullif(btrim(p_failure_code), '');
begin
  if p_state not in ('invitation_pending', 'sso_required', 'failed', 'revoked') then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_course_access_state';
  end if;

  if p_state = 'failed' and v_failure_code is null then
    raise exception using errcode = 'invalid_parameter_value', message = 'external_access_failure_code_required';
  end if;

  perform 1
  from public.courses as course
  where course.id = p_course_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'course_not_found';
  end if;

  select access_row.*
  into v_access
  from private.external_course_access as access_row
  where access_row.course_id = p_course_id
    and access_row.profile_id = p_profile_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'external_access_not_started';
  end if;

  select request_row.*
  into v_request
  from private.course_access_requests as request_row
  where request_row.id = v_access.access_request_id
    and request_row.course_id = p_course_id
    and request_row.requester_profile_id = p_profile_id
    and request_row.status = 'approved';

  if not found then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_access_not_approved';
  end if;

  select organization.external_group_id, organization.external_group_handle
  into v_expected_external_group_id, v_expected_external_group_handle
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.id = p_course_id;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'external_group_not_configured';
  end if;

  if v_access.state = 'active' and p_state <> 'revoked' then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'active_external_access_requires_confirmation';
  end if;

  if v_access.state = p_state and v_access.failure_code is not distinct from v_failure_code then
    update private.external_course_access
    set last_checked_at = clock_timestamp()
    where course_id = p_course_id and profile_id = p_profile_id;
    return;
  end if;

  update private.external_course_access
  set external_group_id = v_expected_external_group_id,
      external_group_handle = v_expected_external_group_handle,
      state = p_state,
      invited_at = case
        when p_state in ('invitation_pending', 'sso_required') then coalesce(invited_at, clock_timestamp())
        else invited_at
      end,
      last_checked_at = clock_timestamp(),
      failure_code = v_failure_code
  where course_id = p_course_id and profile_id = p_profile_id;

  if p_state = 'revoked' then
    update public.course_memberships
    set status = 'revoked',
        revoked_at = coalesce(revoked_at, clock_timestamp()),
        suspended_at = null
    where course_id = p_course_id
      and profile_id = p_profile_id
      and created_from_access_request_id = v_request.id
      and status = 'active';

    insert into private.course_membership_events (
      course_id, profile_id, event_kind, previous_role, previous_status,
      new_role, new_status, actor_profile_id, reason
    )
    select
      p_course_id, p_profile_id, 'transitioned', membership.role, 'active',
      membership.role, 'revoked', null,
      'External provider group membership no longer active'
    from public.course_memberships as membership
    where membership.course_id = p_course_id
      and membership.profile_id = p_profile_id
      and membership.created_from_access_request_id = v_request.id
      and membership.status = 'revoked'
      and membership.revoked_at is not null
      and not exists (
        select 1
        from private.course_membership_events as event_row
        where event_row.course_id = p_course_id
          and event_row.profile_id = p_profile_id
          and event_row.event_kind = 'transitioned'
          and event_row.new_status = 'revoked'
          and event_row.reason = 'External provider group membership no longer active'
      );
  end if;
end
$function$;

ALTER FUNCTION "private"."record_external_course_access_status"(uuid, uuid, private.external_course_access_state, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.refresh_assignment_generation_locks()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  -- A points-only edit preserves completion. New unfinished required answer
  -- parts unlock generation, while bookmarks never impose a generation lock.
  update private.assignment_learner_states as state
  set generation_locked_at = case
    when private.assignment_required_answers_complete(new.id, state.profile_id) then coalesce(state.generation_locked_at, clock_timestamp())
    else null end
  where state.assignment_id = new.id;
  return new;
end
$function$;

ALTER FUNCTION "private"."refresh_assignment_generation_locks"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_definition (
  p_course_definition_key text,
  p_assignment_key        text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_definition_id uuid;
  v_key private.assignment_key;
begin
  v_key := p_assignment_key::private.assignment_key;

  insert into private.assignment_definitions (
    course_definition_key,
    assignment_key
  )
  values (
    p_course_definition_key,
    v_key
  )
  on conflict (course_definition_key, assignment_key) do nothing
  returning id into v_definition_id;

  if v_definition_id is null then
    select definition.id
    into strict v_definition_id
    from private.assignment_definitions as definition
    where definition.course_definition_key = p_course_definition_key
      and definition.assignment_key = v_key;
  end if;

  return v_definition_id;
end
$function$;

ALTER FUNCTION "private"."register_assignment_definition"(text, text) OWNER TO "ainigma_function_owner";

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
begin
  perform 1 from private.get_assignment_work_input(p_operation_id, p_lease_token);
  select * into v_operation from private.assignment_generation_operations
  where operation_id = p_operation_id and operation_kind = 'build_assignment_artifact';
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
  insert into private.assignment_generation_outputs (
    generation_id, profile_id, assignment_id, course_id, operation_id,
    output_key, output_kind, object_ref, object_digest, size_bytes, instruction_data
  ) values (v_operation.generation_id, v_operation.profile_id, v_operation.assignment_id,
    v_operation.course_id, v_operation.operation_id, p_output_key, p_output_kind,
    p_object_ref, p_object_digest, p_size_bytes, p_instruction_data)
  on conflict (generation_id, output_key) do nothing returning * into v_output;
  if not found then
    select * into strict v_output from private.assignment_generation_outputs
    where generation_id = v_operation.generation_id and output_key = p_output_key;
    if v_output.output_kind is distinct from p_output_kind or v_output.object_ref is distinct from p_object_ref
      or v_output.object_digest is distinct from p_object_digest or v_output.size_bytes is distinct from p_size_bytes
      or v_output.instruction_data is distinct from p_instruction_data then
      raise sqlstate 'PT409' using message = 'assignment_output_conflict';
    end if;
  end if;
  return v_output.output_id;
end
$function$;

ALTER FUNCTION "private"."register_assignment_generation_output"(uuid, uuid, text, text, text, text, bigint, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_verifier_pepper (
  p_vault_secret_id uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_pepper_key_id uuid;
begin
  if p_vault_secret_id is null
    or not exists (
      select 1
      from vault.decrypted_secrets as secret
      where secret.id = p_vault_secret_id
    )
  then
    raise sqlstate 'PT404' using message = 'vault_secret_not_found';
  end if;

  insert into private.assignment_verifier_peppers (vault_secret_id)
  values (p_vault_secret_id)
  on conflict (vault_secret_id) do nothing
  returning pepper_key_id into v_pepper_key_id;

  if v_pepper_key_id is null then
    select pepper.pepper_key_id
    into strict v_pepper_key_id
    from private.assignment_verifier_peppers as pepper
    where pepper.vault_secret_id = p_vault_secret_id;
  end if;

  return v_pepper_key_id;
end
$function$;

ALTER FUNCTION "private"."register_assignment_verifier_pepper"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_version (
  p_assignment_definition_id uuid,
  p_assignment_version       text,
  p_backend                  private.assignment_backend,
  p_required_capabilities    private.assignment_capability[] DEFAULT '{}'::private.assignment_capability[],
  p_required_labels          jsonb                           DEFAULT '{}'::jsonb,
  p_content_digest           text                            DEFAULT NULL::text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_version_id uuid;
  v_version private.assignment_semver;
  v_definition private.assignment_definitions%rowtype;
  v_existing private.assignment_versions%rowtype;
begin
  v_version := p_assignment_version::private.assignment_semver;

  select definition.*
  into v_definition
  from private.assignment_definitions as definition
  where definition.id = p_assignment_definition_id;

  if v_definition.id is null then
    raise sqlstate 'PT404' using message = 'assignment_definition_not_found';
  end if;

  insert into private.assignment_versions (
    assignment_definition_id,
    course_definition_key,
    assignment_key,
    assignment_version,
    backend,
    required_capabilities,
    required_labels,
    content_digest
  )
  values (
    v_definition.id,
    v_definition.course_definition_key,
    v_definition.assignment_key,
    v_version,
    p_backend,
    coalesce(p_required_capabilities, '{}'),
    coalesce(p_required_labels, '{}'),
    p_content_digest
  )
  on conflict (assignment_definition_id, assignment_version) do nothing
  returning id into v_version_id;

  if v_version_id is null then
    select version.*
    into strict v_existing
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition.id
      and version.assignment_version = v_version;

    if v_existing.backend <> p_backend
      or v_existing.required_capabilities <> coalesce(p_required_capabilities, '{}')
      or v_existing.required_labels <> coalesce(p_required_labels, '{}')
      or v_existing.content_digest is distinct from p_content_digest
    then
      raise sqlstate 'PT409' using message = 'assignment_version_metadata_mismatch';
    end if;

    v_version_id := v_existing.id;
  end if;

  return v_version_id;
end
$function$;

ALTER FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, private.assignment_capability[], jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_version_subpart (
  p_assignment_version_id uuid,
  p_subpart_key           text,
  p_subpart_type          private.assignment_subpart_type,
  p_points                integer                          DEFAULT 0,
  p_is_required           boolean                          DEFAULT true,
  p_normalizer            private.assignment_normalizer    DEFAULT NULL::private.assignment_normalizer,
  p_verifier_kind         private.assignment_verifier_kind DEFAULT NULL::private.assignment_verifier_kind,
  p_max_answer_bytes      integer                          DEFAULT NULL::integer
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_subpart_id uuid;
  v_subpart_key private.assignment_subpart_key;
  v_version private.assignment_versions%rowtype;
  v_existing private.assignment_version_subparts%rowtype;
begin
  v_subpart_key := p_subpart_key::private.assignment_subpart_key;

  select version.*
  into v_version
  from private.assignment_versions as version
  where version.id = p_assignment_version_id;

  if v_version.id is null then
    raise sqlstate 'PT404' using message = 'assignment_version_not_found';
  end if;

  insert into private.assignment_version_subparts (
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key,
    subpart_type,
    points,
    is_required,
    normalizer,
    verifier_kind,
    max_answer_bytes
  )
  values (
    v_version.id,
    v_version.assignment_definition_id,
    v_version.assignment_key,
    v_subpart_key,
    p_subpart_type,
    p_points,
    p_is_required,
    p_normalizer,
    p_verifier_kind,
    p_max_answer_bytes
  )
  on conflict (assignment_version_id, subpart_key) do nothing
  returning id into v_subpart_id;

  if v_subpart_id is null then
    select subpart.*
    into strict v_existing
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_version.id
      and subpart.subpart_key = v_subpart_key;

    if v_existing.subpart_type <> p_subpart_type
      or v_existing.points <> p_points
      or v_existing.is_required <> p_is_required
      or v_existing.normalizer is distinct from p_normalizer
      or v_existing.verifier_kind is distinct from p_verifier_kind
      or v_existing.max_answer_bytes is distinct from p_max_answer_bytes
    then
      raise sqlstate 'PT409' using message = 'assignment_subpart_metadata_mismatch';
    end if;

    v_subpart_id := v_existing.id;
  end if;

  return v_subpart_id;
end
$function$;

ALTER FUNCTION
  "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
  integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_course_definition_release (
  p_course_definition_key text,
  p_source_commit_sha     text,
  p_course_release_digest text,
  p_artifact_ref          text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_release private.course_definition_releases%rowtype;
begin
  insert into private.course_definition_releases (
    course_definition_key,
    source_commit_sha,
    course_release_digest,
    artifact_ref
  )
  values (
    p_course_definition_key,
    p_source_commit_sha,
    p_course_release_digest,
    p_artifact_ref
  )
  on conflict (course_definition_key, course_release_digest) do nothing
  returning * into v_release;

  if v_release.id is null then
    select release.*
    into strict v_release
    from private.course_definition_releases as release
    where release.course_definition_key = p_course_definition_key
      and release.course_release_digest = p_course_release_digest;

    if v_release.source_commit_sha <> p_source_commit_sha
      or v_release.artifact_ref <> p_artifact_ref
    then
      raise exception using
        errcode = 'raise_exception',
        message = 'course_definition_release_metadata_mismatch';
    end if;
  end if;

  return v_release.id;
end
$function$;

ALTER FUNCTION "private"."register_course_definition_release"(text, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_generated_assignment_verifier (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_subpart_key     text,
  p_expected_answer text,
  p_pepper_key_id   uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_subpart private.assignment_version_subparts%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.assignment_verifiers%rowtype;
  v_verifier_id uuid;
  v_previous private.assignment_verifiers%rowtype;
  v_previous_digest bytea;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_subpart_key is null or p_expected_answer is null or p_pepper_key_id is null
  then
    raise sqlstate 'PT400' using message = 'generated_verifier_request_required';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.status <> 'claimed'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  select subpart.*
  into v_subpart
  from private.assignment_version_subparts as subpart
  where subpart.assignment_version_id = v_generation.assignment_version_id
    and subpart.assignment_definition_id = v_generation.assignment_definition_id
    and subpart.assignment_key = v_generation.assignment_key
    and subpart.subpart_key = p_subpart_key
    and subpart.subpart_type in ('learner_answer', 'shared_answer')
    and subpart.verifier_kind = 'generated';

  if not found then
    raise sqlstate 'PT404' using message = 'generated_verifier_subpart_not_found';
  end if;

  if octet_length(p_expected_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.assignment_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  if v_expected_digest <> private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  -- The learner-assignment lock above serializes registration and promotion.
  -- Compare using each historical pepper so rotation cannot permit flag reuse.
  -- A missing historical key fails closed rather than silently skipping history.
  for v_previous in
    select verifier.*
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'generated'
      and verifier.profile_id = v_generation.profile_id
      and verifier.assignment_id = v_generation.assignment_id
      and verifier.subpart_key = v_subpart.subpart_key
      and verifier.generation_id <> v_generation.generation_id
  loop
    v_previous_digest := private.assignment_hmac_digest(
      v_previous.pepper_key_id, v_normalized_answer
    );
    if v_previous_digest is null then
      raise sqlstate 'PT409' using message = 'verifier_history_unavailable';
    end if;
    if v_previous_digest = v_previous.expected_digest then
      raise sqlstate 'PT409' using message = 'generated_answer_reused';
    end if;
  end loop;

  insert into private.assignment_verifiers (
    verifier_kind,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_id,
    subpart_key,
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'generated',
    v_subpart.assignment_version_id,
    v_subpart.assignment_definition_id,
    v_subpart.assignment_key,
    v_subpart.id,
    v_subpart.subpart_key,
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (generation_id, subpart_id) where verifier_kind = 'generated'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'generated'
      and verifier.generation_id = v_generation.generation_id
      and verifier.profile_id = v_generation.profile_id
      and verifier.assignment_id = v_generation.assignment_id
      and verifier.course_id = v_generation.course_id
      and verifier.subpart_id = v_subpart.id;

    if v_existing.pepper_key_id <> p_pepper_key_id
      or v_existing.algorithm <> 'hmac-sha256-v1'
      or v_existing.expected_digest <> v_expected_digest
    then
      raise sqlstate 'PT409' using message = 'generated_verifier_conflict';
    end if;

    v_verifier_id := v_existing.verifier_id;
  end if;

  return v_verifier_id;
end
$function$;

ALTER FUNCTION "private"."register_generated_assignment_verifier"(uuid, uuid, text, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_shared_assignment_verifier (
  p_assignment_version_id uuid,
  p_subpart_key           text,
  p_expected_answer       text,
  p_pepper_key_id         uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_subpart private.assignment_version_subparts%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.assignment_verifiers%rowtype;
  v_verifier_id uuid;
begin
  if p_expected_answer is null then
    raise sqlstate 'PT400' using message = 'expected_answer_required';
  end if;

  select subpart.*
  into v_subpart
  from private.assignment_version_subparts as subpart
  where subpart.assignment_version_id = p_assignment_version_id
    and subpart.subpart_key = p_subpart_key;

  if not found
    or v_subpart.verifier_kind <> 'shared'
    or v_subpart.subpart_type = 'bookmark'
  then
    raise sqlstate 'PT404' using message = 'assignment_subpart_not_found';
  end if;

  if octet_length(p_expected_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.assignment_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  -- Compute a second digest before publication so a malformed Vault or crypto
  -- result cannot create a verifier that can never be self-tested.
  if v_expected_digest <> private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  insert into private.assignment_verifiers (
    verifier_kind,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_id,
    subpart_key,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'shared',
    v_subpart.assignment_version_id,
    v_subpart.assignment_definition_id,
    v_subpart.assignment_key,
    v_subpart.id,
    v_subpart.subpart_key,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (assignment_version_id, subpart_id) where verifier_kind = 'shared'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'shared'
      and verifier.assignment_version_id = v_subpart.assignment_version_id
      and verifier.subpart_id = v_subpart.id;

    if v_existing.pepper_key_id <> p_pepper_key_id
      or v_existing.algorithm <> 'hmac-sha256-v1'
      or v_existing.expected_digest <> v_expected_digest
    then
      raise sqlstate 'PT409' using message = 'shared_verifier_conflict';
    end if;

    v_verifier_id := v_existing.verifier_id;
  end if;

  return v_verifier_id;
end
$function$;

ALTER FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_worker_assignment_support (
  p_worker_host_id           uuid,
  p_assignment_backend       private.assignment_backend,
  p_assignment_version_range text,
  p_capabilities             private.assignment_capability[] DEFAULT '{}'::private.assignment_capability[],
  p_labels                   jsonb                           DEFAULT '{}'::jsonb
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_range private.assignment_semver_range;
begin
  v_range := p_assignment_version_range::private.assignment_semver_range;

  if p_worker_host_id is null or p_assignment_backend is null
    or not private.valid_assignment_semver_range(v_range::text)
  then
    raise sqlstate 'PT400' using message = 'invalid_worker_support';
  end if;

  if not exists (
    select 1 from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id
      and host.status <> 'disabled'
  ) then
    raise sqlstate 'PT404' using message = 'worker_host_not_found';
  end if;

  insert into private.worker_assignment_support (
    worker_host_id,
    assignment_backend,
    assignment_version_range,
    capabilities,
    labels
  )
  values (
    p_worker_host_id,
    p_assignment_backend,
    v_range,
    coalesce(p_capabilities, '{}'),
    coalesce(p_labels, '{}')
  )
  on conflict (worker_host_id, assignment_backend, assignment_version_range) do update
  set capabilities = excluded.capabilities,
      labels = excluded.labels;
end
$function$;

ALTER FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_worker_host (
  p_worker_host_id      uuid,
  p_database_login_role name,
  p_worker_kind         private.worker_kind,
  p_host_label          text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_role oid;
  v_capability_role name;
begin
  if p_worker_host_id is null or p_database_login_role is null or p_worker_kind is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_registration';
  end if;

  v_capability_role := case p_worker_kind
    when 'artifact_builder' then 'ainigma_artifact_builder'
    when 'vm_worker' then 'ainigma_vm_worker'
  end;

  select role_row.oid
  into v_role
  from pg_catalog.pg_roles as role_row
  where role_row.rolname = p_database_login_role
    and role_row.rolcanlogin
    and not role_row.rolsuper
    and not role_row.rolbypassrls
    and not role_row.rolcreaterole
    and not role_row.rolcreatedb
    and not role_row.rolreplication;

  if v_role is null then
    raise sqlstate 'PT400' using message = 'worker_login_role_not_eligible';
  end if;

  if not exists (
    select 1
    from pg_catalog.pg_auth_members as membership
    join pg_catalog.pg_roles as member_role on member_role.oid = membership.member
    join pg_catalog.pg_roles as capability_role on capability_role.oid = membership.roleid
    where member_role.oid = v_role
      and capability_role.rolname = v_capability_role
  ) then
    raise sqlstate 'PT400' using message = 'worker_login_role_capability_missing';
  end if;

  insert into private.worker_hosts (
    worker_host_id,
    database_login_role,
    worker_kind,
    host_label
  )
  values (
    p_worker_host_id,
    p_database_login_role,
    p_worker_kind,
    p_host_label
  )
  on conflict (worker_host_id) do nothing
  returning worker_host_id into v_worker_host_id;

  if v_worker_host_id is null then
    select host.worker_host_id
    into strict v_worker_host_id
    from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id;

    if exists (
      select 1
      from private.worker_hosts as host
      where host.worker_host_id = v_worker_host_id
        and (
          host.database_login_role <> p_database_login_role
          or host.worker_kind <> p_worker_kind
          or host.host_label <> p_host_label
        )
    ) then
      raise sqlstate 'PT409' using message = 'worker_registration_conflict';
    end if;
  end if;

  return v_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.reject_mutation()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  raise exception using
    errcode = 'object_not_in_prerequisite_state',
    message = format('%I.%I is append-only', tg_table_schema, tg_table_name);
end
$function$;

CREATE OR REPLACE FUNCTION private.renew_assignment_artifact_build (
  p_operation_id  uuid,
  p_lease_token   uuid,
  p_lease_seconds integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_lease_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_renewal';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.status <> 'claimed'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  update private.assignment_generation_operations as operation
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where operation.operation_id = v_operation.operation_id
    and operation.status = 'claimed'
    and operation.worker_host_id = v_worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_lease_token
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  return v_lease_expires_at;
end
$function$;

ALTER FUNCTION "private"."renew_assignment_artifact_build"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_assignment_vm_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_worker_host_id uuid; v_host private.worker_hosts%rowtype; v_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then raise sqlstate 'PT400' using message = 'invalid_vm_cleanup_renewal'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  update private.assignment_vm_control_operations as control
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where control.control_operation_id = p_control_operation_id and control.status = 'claimed'
    and control.worker_host_id = v_worker_host_id and control.process_generation = v_host.current_process_generation
    and control.lease_token = p_lease_token and control.lease_expires_at > clock_timestamp()
  returning control.lease_expires_at into v_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'vm_cleanup_lease_conflict'; end if;
  return v_expires_at;
end
$function$;

ALTER FUNCTION "private"."renew_assignment_vm_cleanup"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_assignment_vm_provision (
  p_operation_id          uuid,
  p_provision_lease_token uuid,
  p_lease_seconds         integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_lease_expires_at timestamptz;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null
    or p_lease_seconds is null or p_lease_seconds not between 30 and 3600
  then raise sqlstate 'PT400' using message = 'invalid_vm_provision_renewal'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'vm_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  update private.assignment_generation_operations as operation
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where operation.operation_id = p_operation_id and operation.operation_kind = 'provision_vm'
    and operation.status = 'claimed' and operation.worker_host_id = v_worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_provision_lease_token
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  return v_lease_expires_at;
end
$function$;

ALTER FUNCTION "private"."renew_assignment_vm_provision"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.request_auth_user_id()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT auth.uid()
  AS uid;
END;

CREATE OR REPLACE FUNCTION private.revoke_assignment_execution()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.role = 'learner' and old.status = 'active'
    and (new.role <> 'learner' or new.status <> 'active')
  then
    perform private.lock_assignment_execution(new.course_id, new.profile_id, false);
    with cancelled as (
      update private.assignment_generations as generation
      set slot = null, status = 'cancelled', cancelled_at = clock_timestamp(),
          terminal_reason = 'assignment membership revoked'
      where generation.course_id = new.course_id and generation.profile_id = new.profile_id
        and generation.slot = 'pending'
      returning generation.generation_id
    )
    update private.assignment_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'assignment membership revoked'
    where operation.generation_id in (select generation_id from cancelled)
      and operation.status in ('queued', 'claimed');
    update private.assignment_vm_instances as instance
    set state = 'cleanup_pending', failure_reason = 'assignment membership revoked'
    where instance.course_id = new.course_id and instance.profile_id = new.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."revoke_assignment_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.schedule_assignment_vm_cleanup()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_delay_seconds integer;
begin
  if new.state = 'ready' and old.state is distinct from 'ready' then
    v_delay_seconds := greatest(1, ceil(extract(epoch from new.expires_at - clock_timestamp()))::integer);
    perform private.ensure_assignment_vm_cleanup(new.instance_id, v_delay_seconds);
  elsif new.state = 'cleanup_pending' and old.state is distinct from 'cleanup_pending' then
    perform private.ensure_assignment_vm_cleanup(new.instance_id, 0);
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."schedule_assignment_vm_cleanup"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.schedule_course_repository()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.state = 'ready' then return new; end if;
  update private.course_repository_provisioning set work_message_id = private.send_work('course_repositories', jsonb_build_object(
    'course_id', new.course_id, 'profile_id', new.profile_id,
    'provider_kind', (select provider_kind from private.course_definition_external_groups
                      where course_definition_key = new.course_definition_key)))
    where course_id = new.course_id and profile_id = new.profile_id;
  return new;
end
$function$;

ALTER FUNCTION "private"."schedule_course_repository"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.schedule_external_invitation()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.state = 'not_started' then
    update private.external_course_access set work_message_id = private.send_work('course_invitations', jsonb_build_object(
      'course_id', new.course_id, 'profile_id', new.profile_id,
      'provider_kind', (select g.provider_kind from public.courses c
        join private.course_definition_external_groups g on g.course_definition_key = c.course_definition_key
        where c.id = new.course_id)))
      where course_id = new.course_id and profile_id = new.profile_id;
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."schedule_external_invitation"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.send_work (
  p_queue         text,
  p_message       jsonb,
  p_delay_seconds integer DEFAULT 0
)
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_work_delay';
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('queue:' || p_queue, 0));
    perform pgmq.create(p_queue);
  end if;
  return pgmq.send(p_queue, p_message, p_delay_seconds);
end
$function$;

CREATE OR REPLACE FUNCTION private.set_updated_at()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  new.updated_at := clock_timestamp();
  return new;
end
$function$;

CREATE OR REPLACE FUNCTION private.start_external_course_access (
  p_request_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_request private.course_access_requests%rowtype; v_user_id text;
begin
  select * into strict v_request from private.course_access_requests where id = p_request_id and status = 'approved';
  select private.unique_active_profile_identifier(v_request.requester_profile_id, 'external_user_id', g.provider_issuer)
    into v_user_id from public.courses c join private.course_definition_external_groups g
    on g.course_definition_key = c.course_definition_key where c.id = v_request.course_id;
  if v_user_id is null then raise sqlstate 'PT403' using message = 'external_identity_not_provisioned'; end if;
  insert into private.external_course_access(course_id, profile_id, access_request_id, external_user_id)
  values(v_request.course_id, v_request.requester_profile_id, v_request.id, v_user_id)
  on conflict(course_id, profile_id) do update set access_request_id = excluded.access_request_id,
    external_user_id = excluded.external_user_id, external_user_handle = null,
    invitation_method = 'external_user_id', invitation_target = null, external_invitation_id = null,
    external_group_id = null, external_group_handle = null, state = 'not_started',
    invited_at = null, accepted_at = null, last_checked_at = null, failure_code = null,
    consecutive_membership_absences = 0
  where external_course_access.access_request_id <> excluded.access_request_id;
end
$function$;

ALTER FUNCTION "private"."start_external_course_access"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.start_worker_process (
  p_process_generation uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'worker_process_generation_required';
  end if;

  v_worker_host_id := private.current_worker_host_id();
  if v_worker_host_id is null then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  update private.worker_hosts as host
  set current_process_generation = p_process_generation,
      last_seen_at = clock_timestamp()
  where host.worker_host_id = v_worker_host_id
    and host.status = 'active';

  if not found then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  return v_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."start_worker_process"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.sync_assignment_queue_delivery()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_queue text;
  v_id uuid;
begin
  if tg_table_name = 'assignment_vm_control_operations' then
    v_queue := 'cleanup_vm';
    v_id := new.control_operation_id;
  else
    v_queue := new.operation_kind::text;
    v_id := new.operation_id;
  end if;
  if new.status::text in ('completed', 'cancelled') then
    perform private.assignment_queue_delivery(v_queue, v_id, 'archive');
  elsif new.status::text = 'claimed' then
    perform private.assignment_queue_delivery(v_queue, v_id, 'renew',
      greatest(1, least(3600, ceil(extract(epoch from new.lease_expires_at - clock_timestamp()))::integer)));
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."sync_assignment_queue_delivery"() OWNER TO "ainigma_function_owner";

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
    raise exception using errcode = 'no_data_found', message = 'auth_identity_not_found';
  end if;

  v_profile_id := private.ensure_auth_user_profile(v_identity.user_id);

  v_external_user_id := btrim(coalesce(v_identity.provider_id, ''));
  if v_external_user_id = '' then
    raise exception using errcode = 'invalid_parameter_value', message = 'external_subject_required';
  end if;

  v_provider_issuer := btrim(coalesce(
    nullif(btrim(v_identity.identity_data ->> 'iss'), ''),
    v_identity.provider
  ));
  if v_provider_issuer = '' then
    raise exception using errcode = 'invalid_parameter_value', message = 'identity_issuer_required';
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
    raise exception using errcode = 'invalid_parameter_value', message = 'ambiguous_external_user_handle';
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

ALTER FUNCTION "private"."sync_auth_identity"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.transfer_course_ownership (
  p_course_id            uuid,
  p_new_owner_profile_id uuid,
  p_actor_profile_id     uuid,
  p_reason               text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_current_owner_profile_id uuid;
  v_target_membership public.course_memberships%rowtype;
begin
  if p_course_id is null or p_new_owner_profile_id is null or p_actor_profile_id is null then
    raise exception using errcode = 'null_value_not_allowed', message = 'course_ownership_transfer_arguments_required';
  end if;

  if p_reason is null or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000 then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_course_membership_reason';
  end if;

  -- All membership mutations lock the course row, so ownership changes are
  -- serialized with staff and learner membership changes.
  perform 1
  from public.courses as course
  where course.id = p_course_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'course_not_found';
  end if;

  select membership.profile_id
  into v_current_owner_profile_id
  from public.course_memberships as membership
  where membership.course_id = p_course_id
    and membership.role = 'owner'
    and membership.status = 'active'
  for update;

  if not found then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_requires_active_owner';
  end if;

  if p_actor_profile_id <> v_current_owner_profile_id then
    raise exception using errcode = 'insufficient_privilege', message = 'course_owner_required';
  end if;

  if p_new_owner_profile_id = v_current_owner_profile_id then
    return;
  end if;

  select membership.*
  into v_target_membership
  from public.course_memberships as membership
  where membership.course_id = p_course_id
    and membership.profile_id = p_new_owner_profile_id
    and membership.status = 'active'
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'course_owner_target_membership_not_found';
  end if;

  if v_target_membership.role <> 'instructor' then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_owner_target_must_be_instructor';
  end if;

  -- Demote first so the partial unique index can enforce one active owner
  -- throughout the transaction, then promote the selected instructor.
  update public.course_memberships
  set role = 'instructor'
  where course_id = p_course_id
    and profile_id = v_current_owner_profile_id;

  insert into private.course_membership_events (
    course_id,
    profile_id,
    event_kind,
    previous_role,
    previous_status,
    new_role,
    new_status,
    actor_profile_id,
    reason
  )
  values (
    p_course_id,
    v_current_owner_profile_id,
    'transitioned',
    'owner',
    'active',
    'instructor',
    'active',
    p_actor_profile_id,
    p_reason
  );

  update public.course_memberships
  set role = 'owner'
  where course_id = p_course_id
    and profile_id = p_new_owner_profile_id;

  insert into private.course_membership_events (
    course_id,
    profile_id,
    event_kind,
    previous_role,
    previous_status,
    new_role,
    new_status,
    actor_profile_id,
    reason
  )
  values (
    p_course_id,
    v_target_membership.profile_id,
    'transitioned',
    v_target_membership.role,
    v_target_membership.status,
    'owner',
    'active',
    p_actor_profile_id,
    p_reason
  );
end
$function$;

ALTER FUNCTION "private"."transfer_course_ownership"(uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.transition_course_membership (
  p_course_id        uuid,
  p_profile_id       uuid,
  p_new_role         private.course_membership_role,
  p_new_status       private.course_membership_status,
  p_actor_profile_id uuid,
  p_reason           text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_membership public.course_memberships%rowtype;
  v_actor_role private.course_membership_role;
  v_active_owner_count integer;
begin
  if p_new_role is null or p_new_role not in ('owner', 'instructor', 'learner') then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_course_membership_role';
  end if;

  if p_new_role = 'owner' then
    raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_owner_transfer_required';
  end if;

  perform 1 from public.courses as course where course.id = p_course_id for update;
  if not found then
    raise exception using errcode = 'no_data_found', message = 'course_not_found';
  end if;

  select membership.role
  into v_actor_role
  from public.course_memberships as membership
  where membership.course_id = p_course_id
    and membership.profile_id = p_actor_profile_id
    and membership.status = 'active'
  for share;

  if v_actor_role is null
    or (
      p_new_role in ('owner', 'instructor')
      and v_actor_role <> 'owner'
    )
    or (
      p_new_role = 'learner'
      and v_actor_role not in ('owner', 'instructor')
    )
  then
    raise exception using errcode = 'insufficient_privilege', message = 'course_membership_admin_required';
  end if;

  select membership.*
  into v_membership
  from public.course_memberships as membership
  where membership.course_id = p_course_id
    and membership.profile_id = p_profile_id
  for update;

  if not found then
    raise exception using errcode = 'no_data_found', message = 'course_membership_not_found';
  end if;

  if v_actor_role = 'instructor' and v_membership.role <> 'learner' then
    raise exception using errcode = 'insufficient_privilege', message = 'course_staff_admin_required';
  end if;

  if v_membership.role = p_new_role and v_membership.status = p_new_status then
    return;
  end if;

  if v_membership.role = 'owner'
    and v_membership.status = 'active'
    and (p_new_role <> 'owner' or p_new_status <> 'active')
  then
    select count(*)
    into v_active_owner_count
    from public.course_memberships as membership
    where membership.course_id = p_course_id
      and membership.role = 'owner'
      and membership.status = 'active';

    if v_active_owner_count <= 1 then
      raise exception using errcode = 'object_not_in_prerequisite_state', message = 'course_requires_active_owner';
    end if;
  end if;

  update public.course_memberships
  set role = p_new_role,
      status = p_new_status,
      suspended_at = case when p_new_status = 'suspended' then clock_timestamp() else null end,
      revoked_at = case when p_new_status = 'revoked' then clock_timestamp() else null end
  where course_id = p_course_id
    and profile_id = p_profile_id;

  insert into private.course_membership_events (
    course_id,
    profile_id,
    event_kind,
    previous_role,
    previous_status,
    new_role,
    new_status,
    actor_profile_id,
    reason
  )
  values (
    p_course_id,
    p_profile_id,
    'transitioned',
    v_membership.role,
    v_membership.status,
    p_new_role,
    p_new_status,
    p_actor_profile_id,
    p_reason
  );
end
$function$;

ALTER FUNCTION "private"."transition_course_membership"(uuid, uuid, private.course_membership_role, private.course_membership_status, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.unique_active_profile_identifier (
  p_profile_id uuid,
  p_kind       private.profile_identifier_kind,
  p_issuer     text
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select min(identifier.normalized_value)
  from private.profile_identifiers as identifier
  where identifier.profile_id = p_profile_id
    and identifier.kind = p_kind
    and (p_issuer is null or identifier.issuer = p_issuer)
    and identifier.revoked_at is null
  having count(*) = 1
$function$;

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
      LEFT JOIN LATERAL ( SELECT private.unique_active_profile_identifier(access_row.profile_id, 'email'::private.profile_identifier_kind, (organization.provider_issuer)::text) AS normalized_value) email ON (true))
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
  RETURNS text
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.unique_active_profile_identifier(repository_provisioning_identity.p_profile_id, 'external_user_id'::private.profile_identifier_kind, (g.provider_issuer)::text)
  AS unique_active_profile_identifier
    FROM ((((private.course_repository_provisioning j
      JOIN public.courses c ON (((c.id = j.course_id) AND (c.status = 'published'::private.course_offering_status))))
      JOIN private.course_definition_external_groups g ON ((g.course_definition_key = c.course_definition_key)))
      JOIN public.course_memberships m ON (((m.course_id = j.course_id) AND (m.profile_id = j.profile_id) AND (m.status = 'active'::private.course_membership_status) AND (m.created_from_access_request_id = j.access_request_id))))
      JOIN private.course_access_requests r ON (((r.id = j.access_request_id) AND (r.status = 'approved'::private.course_access_request_status))))
   WHERE ((j.course_id = repository_provisioning_identity.p_course_id) AND (j.profile_id = repository_provisioning_identity.p_profile_id) AND (j.state = 'provisioning'::private.repository_provisioning_state) AND (j.lease_token = repository_provisioning_identity.p_lease_token) AND private.lock_work('course_repositories'::text, j.work_message_id, j.work_receipt) AND ((c.membership_verification = 'approval_only'::private.course_membership_verification) OR (EXISTS ( SELECT 1
            FROM private.external_course_access a
           WHERE ((a.course_id = j.course_id) AND (a.profile_id = j.profile_id) AND (a.access_request_id = j.access_request_id) AND (a.state = 'active'::private.external_course_access_state) AND (a.failure_code IS NULL))))));
END;

ALTER FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."unique_active_profile_identifier"(uuid, private.profile_identifier_kind, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.upsert_verified_identifier (
  p_profile_id           uuid,
  p_kind                 private.profile_identifier_kind,
  p_issuer               text,
  p_scheme_version       integer,
  p_normalized_value     text,
  p_verified_at          timestamp with time zone,
  p_source_auth_user_id  uuid,
  p_provider_identity_id text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_identifier_id uuid;
  v_existing_profile_id uuid;
begin
  if p_kind = 'external_user_id'
    and exists (
      select 1
      from private.profile_identifiers as identifier
      where identifier.profile_id = p_profile_id
        and identifier.kind = p_kind
        and identifier.issuer = p_issuer
        and identifier.scheme_version = p_scheme_version
        and identifier.normalized_value <> p_normalized_value
        and identifier.revoked_at is null
    )
  then
    raise exception using errcode = 'unique_violation', message = 'verified_identifier_conflict';
  end if;

  select identifier.id, identifier.profile_id
  into v_identifier_id, v_existing_profile_id
  from private.profile_identifiers as identifier
  where identifier.kind = p_kind
    and identifier.issuer = p_issuer
    and identifier.scheme_version = p_scheme_version
    and identifier.normalized_value = p_normalized_value
    and identifier.revoked_at is null
  for update;

  if v_identifier_id is not null then
    if v_existing_profile_id <> p_profile_id then
      raise exception using errcode = 'unique_violation', message = 'verified_identifier_conflict';
    end if;

    update private.profile_identifiers
    set last_verified_at = clock_timestamp(),
        source_auth_user_id = p_source_auth_user_id,
        provider_identity_id = p_provider_identity_id
    where id = v_identifier_id;

    return v_identifier_id;
  end if;

  insert into private.profile_identifiers (
    profile_id,
    kind,
    issuer,
    scheme_version,
    normalized_value,
    verified_at,
    last_verified_at,
    source_auth_user_id,
    provider_identity_id
  )
  values (
    p_profile_id,
    p_kind,
    p_issuer,
    p_scheme_version,
    p_normalized_value,
    p_verified_at,
    clock_timestamp(),
    p_source_auth_user_id,
    p_provider_identity_id
  )
  returning id into v_identifier_id;

  return v_identifier_id;
end
$function$;

ALTER FUNCTION "private"."upsert_verified_identifier"(uuid, private.profile_identifier_kind, text, integer, text, timestamp
  WITH time zone, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_capabilities (
  p_capabilities private.assignment_capability[]
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((cardinality(p_capabilities) <= 32) AND (array_position(p_capabilities, (NULL::text)::private.assignment_capability) IS NULL) AND (( SELECT count(*) AS count
            FROM unnest(valid_assignment_capabilities.p_capabilities) capability(VALUE)) = ( SELECT count(DISTINCT capability.value) AS count
            FROM unnest(valid_assignment_capabilities.p_capabilities) capability(VALUE))));
END;

ALTER FUNCTION "private"."valid_assignment_capabilities"(private.assignment_capability[]) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_labels (
  p_labels jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((jsonb_typeof(p_labels) = 'object'::text) AND (( SELECT count(*) AS count
            FROM jsonb_object_keys(valid_assignment_labels.p_labels) label(key)) <= 64) AND (NOT (EXISTS ( SELECT 1
            FROM jsonb_each(valid_assignment_labels.p_labels) label(key, VALUE)
           WHERE
             ((label.key !~ '^[a-z][a-z0-9_.:-]{0,63}$'::text) OR (jsonb_typeof(label.value) <> 'string'::text) OR ((label.value #>> '{}'::text[]) = ''::text) OR ((label.value #>>
             '{}'::text[]) <> btrim((label.value #>> '{}'::text[]))) OR (char_length((label.value #>> '{}'::text[])) > 128))))));
END;

ALTER FUNCTION "private"."valid_assignment_labels"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_semver_range (
  p_range text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((btrim(p_range) = '*'::text) OR (NOT (EXISTS ( SELECT 1
            FROM unnest(regexp_split_to_array(btrim(valid_assignment_semver_range.p_range), '[[:space:]]+'::text)) range_part(VALUE)
           WHERE
             (range_part.value !~
             '^(\^|~|>=|<=|>|<|=)?(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?$'::text)))));
END;

ALTER FUNCTION "private"."valid_assignment_semver_range"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_subpart_contract (
  p_type             private.assignment_subpart_type,
  p_points           integer,
  p_normalizer       private.assignment_normalizer,
  p_verifier_kind    private.assignment_verifier_kind,
  p_max_answer_bytes integer
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(p_points >= 0 and (
    (p_type = 'bookmark' and p_points = 0 and p_normalizer is null
      and p_verifier_kind is null and p_max_answer_bytes is null)
    or (p_type in ('learner_answer', 'shared_answer')
      and (p_type <> 'shared_answer' or p_points = 0)
      and p_normalizer is not null and p_verifier_kind is not null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
  ), false);
$function$;

ALTER FUNCTION "private"."valid_assignment_subpart_contract"(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer)
  OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_assignment_bookmark_subpart()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_subpart_type private.assignment_subpart_type;
begin
  select subpart.subpart_type
  into v_subpart_type
  from private.assignment_version_subparts as subpart
  where subpart.id = new.subpart_id
    and subpart.assignment_version_id = new.assignment_version_id
    and subpart.assignment_definition_id = new.assignment_definition_id
    and subpart.assignment_key = new.assignment_key
    and subpart.subpart_key = new.subpart_key;

  if v_subpart_type is distinct from 'bookmark' then
    raise exception using
      errcode = 'check_violation',
      message = 'bookmark_subpart_required';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_bookmark_subpart"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_assignment_release_publication()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'assignment-contract:' || new.assignment_definition_id::text, 0
  ));
  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_release_publication"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_assignment_subpart_publication()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'assignment-contract:' || new.assignment_definition_id::text, 0
  ));
  if exists (
    select 1 from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = new.assignment_version_id
      and subpart.subpart_key = new.subpart_key
  ) then
    return new; -- Registration retries still validate all metadata in the RPC.
  end if;
  if exists (
    select 1 from private.course_release_assignments
    where assignment_version_id = new.assignment_version_id
  ) then
    raise sqlstate 'PT409' using message = 'assignment_version_published';
  end if;
  if exists (
    select 1 from private.assignment_version_subparts as subpart
    where subpart.assignment_definition_id = new.assignment_definition_id
      and subpart.subpart_key = new.subpart_key
      and (subpart.subpart_type is distinct from new.subpart_type
        or subpart.normalizer is distinct from new.normalizer
        or subpart.verifier_kind is distinct from new.verifier_kind)
  ) then
    raise sqlstate 'PT409' using message = 'assignment_subpart_identity_conflict';
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_subpart_publication"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_supports_assignment_version (
  p_worker_host_id uuid,
  p_version_id     uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (private.assignment_versions VERSION
              JOIN private.worker_assignment_support SUPPORT
                ON
                (((support.worker_host_id = worker_supports_assignment_version.p_worker_host_id) AND (support.assignment_backend = version.backend) AND
                private.assignment_version_satisfies_range(version.assignment_version, support.assignment_version_range) AND (support.capabilities @> version.required_capabilities)
                AND (support.labels @> version.required_labels))))
           WHERE (version.id = worker_supports_assignment_version.p_version_id)))
  AS "exists";
END;

ALTER FUNCTION "private"."worker_supports_assignment_version"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.add_course_roster_allowlist_entry (
  p_offering_key     text,
  p_identifier_kind  text,
  p_identifier_value text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_course_id uuid;
  v_provider_issuer private.external_provider_issuer;
  v_enrollment_mode private.course_enrollment_mode;
  v_membership_verification private.course_membership_verification;
  v_identifier_kind private.course_roster_identifier_kind;
  v_identifier_value private.normalized_identifier_value;
  v_allowlist_id uuid;
  v_auto_approved_request_ids uuid[] := '{}'::uuid[];
  v_skipped_request_count integer := 0;
  v_pending record;
begin
  if p_identifier_kind is null
    or p_identifier_kind not in ('email', 'external_user_id', 'student_identifier')
  then
    raise sqlstate 'PT400' using message = 'invalid_allowlist_identifier_kind';
  end if;

  if p_identifier_value is null then
    raise sqlstate 'PT400' using message = 'allowlist_identifier_required';
  end if;

  v_identifier_kind := p_identifier_kind::private.course_roster_identifier_kind;
  v_identifier_value := (
    case when v_identifier_kind::text = 'email'
      then lower(btrim(p_identifier_value))
      else btrim(p_identifier_value)
    end
  )::private.normalized_identifier_value;

  select course.id,
         organization.provider_issuer,
         course.enrollment_mode,
         course.membership_verification
  into v_course_id,
       v_provider_issuer,
       v_enrollment_mode,
       v_membership_verification
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.offering_key = p_offering_key
  for update of course;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  insert into private.course_roster_allowlist (
    course_id,
    identifier_kind,
    identifier_issuer,
    identifier_scheme_version,
    normalized_identifier_value,
    source,
    imported_by
  )
  values (
    v_course_id,
    v_identifier_kind,
    v_provider_issuer,
    1,
    v_identifier_value,
    'owner_api',
    v_actor_profile_id
  )
  on conflict (
    course_id,
    identifier_kind,
    identifier_issuer,
    identifier_scheme_version,
    normalized_identifier_value
  ) where status = 'active' do nothing
  returning id into v_allowlist_id;

  if v_allowlist_id is null then
    select allowlist.id
    into v_allowlist_id
    from private.course_roster_allowlist as allowlist
    where allowlist.course_id = v_course_id
      and allowlist.identifier_kind::private.profile_identifier_kind = v_identifier_kind::private.profile_identifier_kind
      and allowlist.identifier_issuer = v_provider_issuer
      and allowlist.identifier_scheme_version = 1
      and allowlist.normalized_identifier_value = v_identifier_value
      and allowlist.status = 'active';
  end if;

  if v_enrollment_mode = 'allowlist_auto' then
    for v_pending in
      select request_row.id, request_row.requester_profile_id
      from private.course_access_requests as request_row
      join private.profile_identifiers as identifier
        on identifier.profile_id = request_row.requester_profile_id
       and identifier.kind = v_identifier_kind::private.profile_identifier_kind
       and identifier.issuer = v_provider_issuer
       and identifier.scheme_version = 1
       and identifier.normalized_value = v_identifier_value
       and identifier.revoked_at is null
      where request_row.course_id = v_course_id
        and request_row.status = 'pending'
        and request_row.requested_role = 'learner'
      order by request_row.requested_at, request_row.id
      for update of request_row
    loop
      -- External-provider access still requires the stable provider identity.
      -- An email allowlist entry may match a profile before GitHub identity
      -- synchronization has provided that identity; leave that request
      -- pending rather than creating an unusable approved access record.
      if v_membership_verification = 'external_membership'
        and private.unique_active_profile_identifier(
          v_pending.requester_profile_id,
          'external_user_id',
          v_provider_issuer
        ) is null
      then
        v_skipped_request_count := v_skipped_request_count + 1;
        continue;
      end if;

      update private.course_access_requests as request_row
      set status = 'approved',
          decision_source = 'allowlist',
          decided_at = clock_timestamp(),
          decided_by = null
      where request_row.id = v_pending.id
        and request_row.status = 'pending';

      if v_membership_verification = 'approval_only' then
        perform private.activate_course_membership_from_request(
          v_pending.id,
          'Course access request approved from owner-managed allowlist'
        );
      else
        perform private.start_external_course_access(v_pending.id);
      end if;

      v_auto_approved_request_ids := array_append(
        v_auto_approved_request_ids,
        v_pending.id
      );
    end loop;
  end if;

  return jsonb_build_object(
    'allowlist_entry_id', v_allowlist_id,
    'offering_key', p_offering_key,
    'identifier_kind', v_identifier_kind::text,
    'identifier_issuer', v_provider_issuer::text,
    'identifier_scheme_version', 1,
    'auto_approved_request_ids', to_jsonb(v_auto_approved_request_ids),
    'auto_approved_request_count', cardinality(v_auto_approved_request_ids),
    'skipped_request_count', v_skipped_request_count
  );
end
$function$;

ALTER FUNCTION "public"."add_course_roster_allowlist_entry"(text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.approve_course_access_requests (
  p_offering_key text,
  p_request_ids  uuid[] DEFAULT NULL::uuid[]
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_actor_profile_id uuid := private.current_profile_id();
  v_count integer;
  v_provider_issuer text;
  v_membership_verification private.course_membership_verification;
  v_changed_request_ids uuid[];
  v_request_id uuid;
begin
  select course.id, organization.provider_issuer, course.membership_verification
  into v_course_id, v_provider_issuer, v_membership_verification
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.offering_key = p_offering_key
  for update of course;
  if v_course_id is null or not private.has_course_role(v_course_id, array['owner']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_request_ids is not null and exists (
    select 1 from private.course_access_requests as request_row
    where request_row.id = any (p_request_ids) and request_row.course_id <> v_course_id
  ) then
    raise sqlstate 'PT400' using message = 'request_course_mismatch';
  end if;

  if v_membership_verification = 'external_membership'
    and exists (
    select 1
    from private.course_access_requests as request_row
    where request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and (p_request_ids is null or request_row.id = any (p_request_ids))
      and not exists (
        select 1 from private.profile_identifiers as identifier
        where identifier.profile_id = request_row.requester_profile_id
          and identifier.kind = 'external_user_id'
          and identifier.issuer = v_provider_issuer
          and identifier.revoked_at is null
      )
  ) then
    raise sqlstate 'PT403' using message = 'external_identity_not_provisioned';
  end if;

  with selected as (
    select request_row.id
    from private.course_access_requests as request_row
    where request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and (p_request_ids is null or request_row.id = any (p_request_ids))
    for update
  ), changed as (
    update private.course_access_requests as request_row
    set status = 'approved', decided_at = clock_timestamp(), decided_by = v_actor_profile_id
    from selected
    where request_row.id = selected.id
    returning request_row.*
  )
  select coalesce(array_agg(changed.id), '{}'::uuid[])
  into v_changed_request_ids
  from changed;

  v_count := cardinality(v_changed_request_ids);

  if v_membership_verification = 'approval_only' then
    foreach v_request_id in array v_changed_request_ids loop
      perform private.activate_course_membership_from_request(
        v_request_id,
        'Course access request approved by owner'
      );
    end loop;
  else
    foreach v_request_id in array v_changed_request_ids loop
      perform private.start_external_course_access(v_request_id);
    end loop;
  end if;

  return v_count;
end
$function$;

ALTER FUNCTION "public"."approve_course_access_requests"(text, uuid[]) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.extend_assignment_group_deadline (
  p_offering_key      text,
  p_group_key         text,
  p_new_deadline      timestamp with time zone,
  p_reason            text,
  p_idempotency_key   text,
  p_target_profile_id uuid                     DEFAULT NULL::uuid
)
  RETURNS TABLE (
    offering_key       text,
    group_key          text,
    target_profile_id  uuid,
    effective_deadline timestamp with time zone,
    event_id           bigint,
    extended_at        timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_group_key private.assignment_group_key;
  v_idempotency_key private.assignment_idempotency_key;
  v_course_id uuid;
  v_group_id uuid;
  v_group_deadline timestamptz;
  v_old_extension timestamptz;
  v_previous_deadline timestamptz;
  v_effective_deadline timestamptz;
  v_event private.assignment_group_deadline_events%rowtype;
  v_membership_role private.course_membership_role;
  v_membership_status private.course_membership_status;
begin
  v_group_key := p_group_key::private.assignment_group_key;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  if p_new_deadline is null or p_new_deadline <= clock_timestamp() then
    raise sqlstate 'PT400' using message = 'deadline_must_be_in_the_future';
  end if;

  if p_reason is null
    or p_reason <> btrim(p_reason)
    or char_length(p_reason) not between 1 and 2000
  then
    raise sqlstate 'PT400' using message = 'invalid_deadline_extension_reason';
  end if;

  -- Lock in course -> group order, matching membership and publication paths.
  select course.id,
         group_row.id,
         group_row.submission_deadline
  into v_course_id,
       v_group_id,
       v_group_deadline
  from public.courses as course
  join private.assignment_groups as group_row
    on group_row.course_id = course.id
   and group_row.group_key = v_group_key
  where course.offering_key = p_offering_key
  for update of course, group_row;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_target_profile_id is not null then
    select membership.role, membership.status
    into v_membership_role, v_membership_status
    from public.course_memberships as membership
    where membership.course_id = v_course_id
      and membership.profile_id = p_target_profile_id
    for share;

    if v_membership_role is distinct from 'learner'
      or v_membership_status is distinct from 'active'
    then
      raise sqlstate 'PT404' using message = 'course_not_found';
    end if;

    select extension_row.extended_until
    into v_old_extension
    from private.assignment_group_learner_extensions as extension_row
    where extension_row.assignment_group_id = v_group_id
      and extension_row.course_id = v_course_id
      and extension_row.profile_id = p_target_profile_id
    for update;
  end if;

  select event_row.*
  into v_event
  from private.assignment_group_deadline_events as event_row
  where event_row.assignment_group_id = v_group_id
    and event_row.course_id = v_course_id
    and event_row.actor_profile_id = v_actor_profile_id
    and event_row.idempotency_key = v_idempotency_key;

  if v_event.id is not null then
    if v_event.target_profile_id is distinct from p_target_profile_id
      or v_event.new_deadline <> p_new_deadline
      or v_event.reason <> p_reason
    then
      raise sqlstate 'PT409' using message = 'deadline_extension_idempotency_conflict';
    end if;

    return query
    select p_offering_key,
           v_group_key::text,
           v_event.target_profile_id,
           v_event.effective_deadline,
           v_event.id,
           v_event.created_at;
    return;
  end if;

  if p_target_profile_id is null then
    if v_group_deadline is not null and p_new_deadline <= v_group_deadline then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    v_previous_deadline := v_group_deadline;
    update private.assignment_groups as group_row
    set submission_deadline = p_new_deadline
    where group_row.id = v_group_id
      and group_row.course_id = v_course_id;
  else
    v_previous_deadline := case
      when v_group_deadline is null then v_old_extension
      when v_old_extension is null then v_group_deadline
      else greatest(v_group_deadline, v_old_extension)
    end;

    if v_old_extension is not null and p_new_deadline <= v_old_extension then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    insert into private.assignment_group_learner_extensions (
      assignment_group_id,
      course_id,
      profile_id,
      extended_until
    )
    values (
      v_group_id,
      v_course_id,
      p_target_profile_id,
      p_new_deadline
    )
    on conflict (assignment_group_id, profile_id) do update
    set extended_until = excluded.extended_until;
  end if;

  v_effective_deadline := private.effective_assignment_group_deadline(
    v_group_id,
    v_course_id,
    p_target_profile_id
  );

  insert into private.assignment_group_deadline_events (
    assignment_group_id,
    course_id,
    target_profile_id,
    previous_deadline,
    new_deadline,
    effective_deadline,
    actor_profile_id,
    idempotency_key,
    reason
  )
  values (
    v_group_id,
    v_course_id,
    p_target_profile_id,
    v_previous_deadline,
    p_new_deadline,
    v_effective_deadline,
    v_actor_profile_id,
    v_idempotency_key,
    p_reason
  )
  returning * into v_event;

  return query
  select p_offering_key,
         v_group_key::text,
         v_event.target_profile_id,
         v_event.effective_deadline,
         v_event.id,
         v_event.created_at;
end
$function$;

ALTER FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_generation (
  p_assignment_id uuid
)
  RETURNS TABLE (
    assignment_id              uuid,
    assignment_key             text,
    current_generation_id      uuid,
    current_status             text,
    current_assignment_version text,
    current_backend            text,
    pending_generation_id      uuid,
    pending_status             text,
    pending_assignment_version text,
    pending_backend            text,
    generation_locked          boolean,
    started_at                 timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_key private.assignment_key;
begin
  v_actor_profile_id := private.current_profile_id();

  select assignment.course_id, assignment.assignment_key
  into v_course_id, v_assignment_key
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  return query
  select p_assignment_id,
         v_assignment_key::text,
         current_generation.generation_id,
         current_generation.status::text,
         current_version.assignment_version::text,
         current_generation.backend::text,
         pending_generation.generation_id,
         pending_generation.status::text,
         pending_version.assignment_version::text,
         pending_generation.backend::text,
         state.generation_locked_at is not null,
         state.started_at
  from (select 1) as anchor
  left join private.assignment_learner_states as state
    on state.profile_id = v_actor_profile_id
   and state.assignment_id = p_assignment_id
   and state.course_id = v_course_id
  left join private.assignment_generations as current_generation
    on current_generation.profile_id = v_actor_profile_id
   and current_generation.assignment_id = p_assignment_id
   and current_generation.slot = 'current'
  left join private.assignment_versions as current_version
    on current_version.id = current_generation.assignment_version_id
   and current_version.assignment_definition_id = current_generation.assignment_definition_id
   and current_version.assignment_key = current_generation.assignment_key
  left join private.assignment_generations as pending_generation
    on pending_generation.profile_id = v_actor_profile_id
   and pending_generation.assignment_id = p_assignment_id
   and pending_generation.slot = 'pending'
  left join private.assignment_versions as pending_version
    on pending_version.id = pending_generation.assignment_version_id
   and pending_version.assignment_definition_id = pending_generation.assignment_definition_id
   and pending_version.assignment_key = pending_generation.assignment_key;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_generation"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_instance (
  p_instance_id uuid
)
  RETURNS TABLE (
    instance_id              uuid,
    assignment_id            uuid,
    assignment_key           text,
    assignment_version       text,
    state                    text,
    authorized_at            timestamp with time zone,
    provisioning_deadline_at timestamp with time zone,
    expires_at               timestamp with time zone,
    ready_at                 timestamp with time zone,
    stopped_at               timestamp with time zone,
    connection_protocol      text,
    connection_host          text,
    connection_port          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_profile_id uuid;
begin
  if p_instance_id is null then raise sqlstate 'PT400' using message = 'instance_id_required'; end if;
  v_profile_id := private.current_profile_id();
  return query
  select instance.instance_id, instance.assignment_id, assignment.assignment_key::text,
    version.assignment_version::text, instance.state::text, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host, instance.connection_port
  from private.assignment_vm_instances as instance
  join private.assignments as assignment on assignment.id = instance.assignment_id and assignment.course_id = instance.course_id
  join private.assignment_versions as version on version.id = assignment.assignment_version_id
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id;
  if not found then raise sqlstate 'PT404' using message = 'vm_instance_not_found'; end if;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_instance"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_outputs (
  p_assignment_id uuid
)
  RETURNS TABLE (
    output_id        uuid,
    output_key       text,
    output_kind      text,
    object_digest    text,
    size_bytes       bigint,
    instruction_data jsonb
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_profile_id uuid := private.current_profile_id();
begin
  if not exists (
    select 1 from private.assignments as assignment
    join public.course_memberships as membership on membership.course_id = assignment.course_id
      and membership.profile_id = v_profile_id and membership.role = 'learner' and membership.status = 'active'
    where assignment.id = p_assignment_id
  ) then raise sqlstate 'PT404' using message = 'assignment_not_found'; end if;
  return query
  select output.output_id, output.output_key, output.output_kind,
    output.object_digest, output.size_bytes, output.instruction_data
  from private.assignment_generation_outputs as output
  join private.assignment_generations as generation on generation.generation_id = output.generation_id
  join private.assignment_generation_artifacts as artifact on artifact.generation_id = output.generation_id
  where output.profile_id = v_profile_id and output.assignment_id = p_assignment_id
    and generation.slot = 'current' and generation.status = 'ready'
  order by output.output_key;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_outputs"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_progress (
  p_offering_key   text,
  p_assignment_key text
)
  RETURNS TABLE (
    assignment_key              text,
    assignment_version          text,
    subpart_key                 text,
    subpart_type                text,
    required                    boolean,
    available_points            integer,
    earned_points               integer,
    completed                   boolean,
    completion_source           text,
    bookmarked                  boolean,
    effective_deadline          timestamp with time zone,
    generation_locked           boolean,
    progress_status             text,
    required_subparts_completed integer,
    required_subparts_total     integer,
    earned_points_total         integer,
    available_points_total      integer,
    required_progress_percent   integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_effective_deadline timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id,
         assignment.id,
         assignment.assignment_key,
         version.assignment_version
  into v_course_id,
       v_assignment_id,
       v_assignment_key,
       v_assignment_version
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  v_effective_deadline := private.effective_assignment_deadline(
    v_assignment_id,
    v_course_id,
    v_actor_profile_id
  );

  return query
  with subpart_rows as (
    select * from private.assignment_subpart_scores(v_actor_profile_id, v_course_id, v_assignment_id)
  ),
  activity as (
    select coalesce(state.started_at is not null, false)
      or exists (
        select 1
        from private.assignment_subpart_progress as progress
        where progress.profile_id = v_actor_profile_id
          and progress.assignment_id = v_assignment_id
      )
      or exists (
        select 1
        from private.assignment_bookmarks as bookmark
        where bookmark.profile_id = v_actor_profile_id
          and bookmark.assignment_id = v_assignment_id
      ) as has_activity
    from private.assignment_learner_states as state
    where state.profile_id = v_actor_profile_id
      and state.assignment_id = v_assignment_id
      and state.course_id = v_course_id
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           coalesce(sum(rows.earned_points), 0)::integer as earned_total,
           coalesce(sum(rows.available_points), 0)::integer as available_total,
           coalesce((select activity.has_activity from activity), false) as has_activity
    from subpart_rows as rows
  )
  select v_assignment_key::text,
         v_assignment_version::text,
         rows.subpart_key::text,
         rows.subpart_type::text,
         rows.is_required,
         rows.available_points,
         rows.earned_points,
         rows.completed,
         rows.completion_source,
         rows.bookmarked,
         v_effective_deadline,
         coalesce(state.generation_locked_at is not null, false),
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity)::text,
         summary.required_completed,
         summary.required_total,
         summary.earned_total,
         summary.available_total,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end
  from subpart_rows as rows
  cross join summary
  left join private.assignment_learner_states as state
    on state.profile_id = v_actor_profile_id
   and state.assignment_id = v_assignment_id
   and state.course_id = v_course_id;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_progress"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_course_progress (
  p_offering_key text
)
  RETURNS TABLE (
    offering_key                text,
    required_subparts_completed integer,
    required_subparts_total     integer,
    earned_points               integer,
    available_points            integer,
    progress_percent            integer,
    progress_status             text,
    locked_assignments          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id
  into v_course_id
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  with subpart_rows as (
    select * from private.assignment_subpart_scores(v_actor_profile_id, v_course_id)
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           coalesce(sum(rows.earned_points), 0)::integer as earned_total,
           coalesce(sum(rows.available_points), 0)::integer as available_total,
           coalesce(bool_or(rows.has_activity), false) as has_activity,
           count(distinct rows.assignment_id) filter (where rows.generation_locked)::integer as locked_count
    from subpart_rows as rows
  )
  select p_offering_key,
         summary.required_completed,
         summary.required_total,
         summary.earned_total,
         summary.available_total,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end,
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity)::text,
         summary.locked_count
  from summary;
end
$function$;

ALTER FUNCTION "public"."get_my_course_progress"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_course_repository (
  p_offering_key text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_course_id uuid;
  v_repository private.course_repository_provisioning%rowtype;
begin
  select course.id
  into v_course_id
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key
    and course.status in ('published', 'archived');

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_membership_not_found';
  end if;

  select repository.*
  into v_repository
  from private.course_repository_provisioning as repository
  where repository.course_id = v_course_id
    and repository.profile_id = v_profile_id;

  if not found then
    return jsonb_build_object(
      'offering_key', p_offering_key,
      'state', 'not_requested'
    );
  end if;

  return jsonb_strip_nulls(jsonb_build_object(
    'offering_key', p_offering_key,
    'state', v_repository.state,
    'repository_name', v_repository.repository_name,
    'repository_url', v_repository.external_repository_url,
    'failure_code', v_repository.last_error,
    'requested_at', v_repository.created_at,
    'updated_at', v_repository.updated_at
  ));
end
$function$;

ALTER FUNCTION "public"."get_my_course_repository"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_profile()
  RETURNS TABLE (
    display_name text,
    created_at   timestamp with time zone,
    updated_at   timestamp with time zone
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT profile.display_name,
     profile.created_at,
     profile.updated_at
    FROM public.profiles profile
   WHERE (profile.id = private.current_profile_id());
END;

ALTER FUNCTION "public"."get_my_profile"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_available_courses()
  RETURNS TABLE (
    offering_key                 text,
    course_definition_key        text,
    course_definition_release_id uuid,
    code                         text,
    enrollment_mode              text,
    starts_at                    timestamp with time zone,
    ends_at                      timestamp with time zone,
    external_url                 text
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select
    course.offering_key,
    course.course_definition_key,
    course.course_definition_release_id,
    course.code,
    course.enrollment_mode::text,
    course.starts_at,
    course.ends_at,
    course.external_url
  from public.courses as course
  where course.status = 'published';
$function$;

ALTER FUNCTION "public"."list_available_courses"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_access_requests (
  p_offering_key         text,
  p_status               private.course_access_request_status DEFAULT 'pending'::private.course_access_request_status,
  p_authorization_filter text                                 DEFAULT NULL::text
)
  RETURNS TABLE (
    request_id            uuid,
    offering_key          text,
    display_name          text,
    external_user_handle  text,
    verified_email        text,
    reason                text,
    status                private.course_access_request_status,
    authorization_status  text,
    requested_at          timestamp with time zone,
    decided_at            timestamp with time zone,
    external_access_state private.external_course_access_state
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_provider_issuer text;
begin
  select course.id, organization.provider_issuer
  into v_course_id, v_provider_issuer
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.offering_key = p_offering_key;

  if v_course_id is null or not private.has_course_role(v_course_id, array['owner']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  select
    request_row.id,
    course.offering_key,
    profile.display_name,
    private.unique_active_profile_identifier(
      request_row.requester_profile_id,
      'external_user_handle',
      v_provider_issuer
    ),
    private.unique_active_profile_identifier(
      request_row.requester_profile_id,
      'email',
      null
    ),
    request_row.reason,
    request_row.status,
    case
      when exists (
        select 1
        from private.course_roster_allowlist as allowlist
        join private.profile_identifiers as identifier
          on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
         and identifier.issuer = allowlist.identifier_issuer
         and identifier.scheme_version = allowlist.identifier_scheme_version
         and identifier.normalized_value = allowlist.normalized_identifier_value
         and identifier.profile_id = request_row.requester_profile_id
         and identifier.revoked_at is null
        where allowlist.course_id = v_course_id
          and allowlist.status = 'active'
      ) then 'preauthorized'
      when exists (
        select 1 from private.profile_identifiers as identifier
        where identifier.profile_id = request_row.requester_profile_id
          and identifier.revoked_at is null
      ) then 'not_preauthorized'
      else 'unverified'
    end,
    request_row.requested_at,
    request_row.decided_at,
    access_row.state
  from private.course_access_requests as request_row
  join public.courses as course on course.id = request_row.course_id
  join public.profiles as profile on profile.id = request_row.requester_profile_id
  left join private.external_course_access as access_row on access_row.access_request_id = request_row.id
  where request_row.course_id = v_course_id
    and (p_status is null or request_row.status = p_status)
    and (
      p_authorization_filter is null
      or p_authorization_filter = case
        when exists (
          select 1
          from private.course_roster_allowlist as allowlist
          join private.profile_identifiers as identifier
            on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
           and identifier.issuer = allowlist.identifier_issuer
           and identifier.scheme_version = allowlist.identifier_scheme_version
           and identifier.normalized_value = allowlist.normalized_identifier_value
           and identifier.profile_id = request_row.requester_profile_id
           and identifier.revoked_at is null
          where allowlist.course_id = v_course_id and allowlist.status = 'active'
        ) then 'preauthorized'
        when exists (
          select 1 from private.profile_identifiers as identifier
          where identifier.profile_id = request_row.requester_profile_id
            and identifier.revoked_at is null
        ) then 'not_preauthorized'
        else 'unverified'
      end
    )
  order by request_row.requested_at;
end
$function$;

ALTER FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_assignment_grades (
  p_offering_key    text,
  p_assignment_key  text    DEFAULT NULL::text,
  p_cursor_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    profile_id           uuid,
    learner_display_name text,
    assignment_id        uuid,
    assignment_key       text,
    assignment_version   text,
    subpart_key          text,
    required             boolean,
    available_points     integer,
    earned_points        integer,
    completion_source    text,
    generation_id        uuid,
    grading_event_id     bigint,
    attempt_number       integer,
    verified_at          timestamp with time zone,
    effective_deadline   timestamp with time zone,
    generation_locked    boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_limit integer;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select progress.profile_id,
         profile.display_name,
         progress.assignment_id,
         progress.assignment_key::text,
         version.assignment_version::text,
         progress.subpart_key::text,
         subpart.is_required,
         subpart.points::integer,
         subpart.points::integer,
         progress.source::text,
         progress.source_generation_id,
         event_row.grading_event_id,
         event_row.attempt_number::integer,
         progress.verified_at,
         private.effective_assignment_deadline(
           progress.assignment_id,
           progress.course_id,
           progress.profile_id
         ),
         state.generation_locked_at is not null
  from private.assignment_subpart_progress as progress
  join public.profiles as profile
    on profile.id = progress.profile_id
  join private.assignments as assignment
    on assignment.id = progress.assignment_id
   and assignment.course_id = progress.course_id
   and assignment.assignment_key = progress.assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = progress.assignment_definition_id
   and version.assignment_key = progress.assignment_key
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = assignment.assignment_version_id
   and subpart.assignment_definition_id = progress.assignment_definition_id
   and subpart.assignment_key = progress.assignment_key
   and subpart.subpart_key = progress.subpart_key
  join private.assignment_grading_events as event_row
    on event_row.grading_event_id = progress.source_grading_event_id
   and event_row.event_kind = 'award'
  left join private.assignment_learner_states as state
    on state.profile_id = progress.profile_id
   and state.assignment_id = progress.assignment_id
   and state.course_id = progress.course_id
  where progress.course_id = v_course_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_event_id is null
      or event_row.grading_event_id < p_cursor_event_id
    )
  order by event_row.grading_event_id desc
  limit v_limit;
end
$function$;

ALTER FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_assignment_submissions (
  p_offering_key         text,
  p_assignment_key       text                     DEFAULT NULL::text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id        uuid,
    profile_id           uuid,
    learner_display_name text,
    assignment_id        uuid,
    assignment_key       text,
    assignment_version   text,
    subpart_key          text,
    verdict              text,
    points_awarded       integer,
    attempt_number       integer,
    generation_id        uuid,
    submitted_at         timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_limit integer;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select submission.submission_id,
         submission.profile_id,
         profile.display_name,
         submission.assignment_id,
         submission.assignment_key::text,
         version.assignment_version::text,
         submission.subpart_key::text,
         submission.verdict::text,
         submission.points_awarded::integer,
         submission.attempt_number::integer,
         submission.generation_id,
         submission.submitted_at
  from private.assignment_submissions as submission
  join public.profiles as profile
    on profile.id = submission.profile_id
  join private.assignments as assignment
    on assignment.id = submission.assignment_id
   and assignment.course_id = submission.course_id
   and assignment.assignment_key = submission.assignment_key
  join private.assignment_versions as version
    on version.id = submission.assignment_version_id
   and version.assignment_definition_id = submission.assignment_definition_id
   and version.assignment_key = submission.assignment_key
  where submission.course_id = v_course_id
    and (
      p_assignment_key is null
      or assignment.assignment_key::text = p_assignment_key
    )
    and (
      p_cursor_submitted_at is null
      or submission.submitted_at < p_cursor_submitted_at
      or (
        submission.submitted_at = p_cursor_submitted_at
        and p_cursor_submission_id is not null
        and submission.submission_id < p_cursor_submission_id
      )
    )
  order by submission.submitted_at desc, submission.submission_id desc
  limit v_limit;
end
$function$;

ALTER FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_roster (
  p_offering_key text
)
  RETURNS TABLE (
    display_name text,
    role         private.course_membership_role,
    status       private.course_membership_status,
    created_at   timestamp with time zone,
    suspended_at timestamp with time zone,
    revoked_at   timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key;

  if v_course_id is null
    or not private.has_course_role(v_course_id, array['owner', 'instructor']::private.course_membership_role[])
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  select
    profile.display_name,
    membership.role,
    membership.status,
    membership.created_at,
    membership.suspended_at,
    membership.revoked_at
  from public.course_memberships as membership
  join public.profiles as profile
    on profile.id = membership.profile_id
  where membership.course_id = v_course_id
  order by membership.created_at, profile.id;
end
$function$;

ALTER FUNCTION "public"."list_course_roster"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_assignment_instances (
  p_offering_key   text,
  p_assignment_key text DEFAULT NULL::text
)
  RETURNS TABLE (
    instance_id              uuid,
    assignment_id            uuid,
    assignment_key           text,
    assignment_version       text,
    state                    text,
    authorized_at            timestamp with time zone,
    provisioning_deadline_at timestamp with time zone,
    expires_at               timestamp with time zone,
    ready_at                 timestamp with time zone,
    stopped_at               timestamp with time zone,
    connection_protocol      text,
    connection_host          text,
    connection_port          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_profile_id uuid; v_course_id uuid; v_assignment_key private.assignment_key;
begin
  if p_offering_key is null then raise sqlstate 'PT400' using message = 'offering_key_required'; end if;
  v_profile_id := private.current_profile_id();
  select course.id into v_course_id from public.courses as course
  join public.course_memberships as membership on membership.course_id = course.id
    and membership.profile_id = v_profile_id and membership.role = 'learner' and membership.status = 'active'
  where course.offering_key = p_offering_key;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if p_assignment_key is not null then v_assignment_key := p_assignment_key::private.assignment_key; end if;
  return query
  select instance.instance_id, instance.assignment_id, assignment.assignment_key::text,
    version.assignment_version::text, instance.state::text, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host, instance.connection_port
  from private.assignment_vm_instances as instance
  join private.assignments as assignment on assignment.id = instance.assignment_id and assignment.course_id = instance.course_id
  join private.assignment_versions as version on version.id = assignment.assignment_version_id
  where instance.profile_id = v_profile_id and instance.course_id = v_course_id
    and (v_assignment_key is null or assignment.assignment_key = v_assignment_key)
  order by instance.created_at desc, instance.instance_id;
end
$function$;

ALTER FUNCTION "public"."list_my_assignment_instances"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_course_access_requests()
  RETURNS TABLE (
    offering_key          text,
    request_id            uuid,
    status                private.course_access_request_status,
    reason                text,
    requested_at          timestamp with time zone,
    decided_at            timestamp with time zone,
    external_access_state private.external_course_access_state
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT course.offering_key,
     request_row.id,
     request_row.status,
     request_row.reason,
     request_row.requested_at,
     request_row.decided_at,
     access_row.state
    FROM ((private.course_access_requests request_row
      JOIN public.courses course ON ((course.id = request_row.course_id)))
      LEFT JOIN private.external_course_access access_row ON ((access_row.access_request_id = request_row.id)))
   WHERE (request_row.requester_profile_id = private.current_profile_id())
   ORDER BY request_row.requested_at DESC;
END;

ALTER FUNCTION "public"."list_my_course_access_requests"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_courses()
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   jsonb_build_object('courses', COALESCE(( SELECT jsonb_agg(jsonb_build_object('offering_key', course.offering_key, 'course_definition_key', course.course_definition_key,
   'course_definition_release_id',
   course.course_definition_release_id,
   'code',
   course.code,
   'course_status',
   course.status,
   'membership_role',
   membership.role,
   'membership_status',
   membership.status,
   'starts_at',
   course.starts_at,
   'ends_at', course.ends_at, 'external_url', course.external_url, 'created_at', course.created_at, 'updated_at', course.updated_at) ORDER BY course.offering_key) AS jsonb_agg
            FROM (public.courses course
              JOIN public.course_memberships membership ON ((membership.course_id = course.id)))
           WHERE
             ((membership.profile_id = private.current_profile_id()) AND (membership.status = 'active'::private.course_membership_status) AND ((course.status = ANY
             (ARRAY['published'::private.course_offering_status, 'archived'::private.course_offering_status])) OR
             ((course.status = 'draft'::private.course_offering_status) AND (membership.role = ANY (ARRAY['owner'::private.course_membership_role,
             'instructor'::private.course_membership_role])))))),
             '[]'::jsonb),
             'inactive_memberships',
             COALESCE(( SELECT jsonb_agg(jsonb_build_object('offering_key', course.offering_key, 'course_definition_release_id', course.course_definition_release_id,
             'course_status',
             course.status,
             'membership_role',
             membership.role,
             'membership_status',
             membership.status,
             'created_at', membership.created_at, 'suspended_at', membership.suspended_at, 'revoked_at', membership.revoked_at) ORDER BY course.offering_key) AS jsonb_agg
            FROM (public.courses course
              JOIN public.course_memberships membership ON ((membership.course_id = course.id)))
           WHERE
             ((membership.profile_id = private.current_profile_id()) AND (NOT ((membership.status = 'active'::private.course_membership_status) AND ((course.status = ANY
             (ARRAY['published'::private.course_offering_status, 'archived'::private.course_offering_status])) OR
             ((course.status = 'draft'::private.course_offering_status) AND (membership.role = ANY (ARRAY['owner'::private.course_membership_role,
             'instructor'::private.course_membership_role])))))))), '[]'::jsonb))
  AS jsonb_build_object;
END;

ALTER FUNCTION "public"."list_my_courses"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.receive_external_platform_webhook (
  p_provider_kind private.external_provider_kind,
  p_delivery_id   private.external_webhook_delivery_id,
  p_event_name    private.external_webhook_event_name,
  p_action        private.external_webhook_action,
  p_payload       jsonb
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_inserted integer;
begin
  if p_provider_kind is null
    or p_delivery_id is null
    or p_event_name is null
    or p_payload is null
    or p_payload = 'null'::jsonb
    or pg_column_size(p_payload) > 1048576
  then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_platform_webhook';
  end if;

  insert into private.external_platform_webhook_events (
    provider_kind,
    delivery_id,
    event_name,
    action,
    payload
  ) values (
    p_provider_kind,
    p_delivery_id,
    p_event_name,
    p_action,
    p_payload
  )
  on conflict (provider_kind, delivery_id) do nothing;

  get diagnostics v_inserted = row_count;
  if v_inserted = 1 then
    update private.external_platform_webhook_events
    set work_message_id = private.send_work('external_webhooks', jsonb_build_object('provider_kind', p_provider_kind))
    where provider_kind = p_provider_kind and delivery_id = p_delivery_id;
  end if;
  return v_inserted = 1;
end
$function$;

ALTER FUNCTION
  "public"."receive_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name,
  private.external_webhook_action, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.reject_course_access_requests (
  p_offering_key    text,
  p_request_ids     uuid[] DEFAULT NULL::uuid[],
  p_decision_reason text   DEFAULT NULL::text
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_actor_profile_id uuid := private.current_profile_id();
  v_count integer;
begin
  select course.id into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key;
  if v_course_id is null or not private.has_course_role(v_course_id, array['owner']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  update private.course_access_requests as request_row
  set status = 'rejected', decided_at = clock_timestamp(), decided_by = v_actor_profile_id,
      decision_reason = nullif(btrim(p_decision_reason), '')
  where request_row.course_id = v_course_id
    and request_row.status = 'pending'
    and (p_request_ids is null or request_row.id = any (p_request_ids));

  get diagnostics v_count = row_count;
  return v_count;
end
$function$;

ALTER FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_assignment_generation (
  p_assignment_id      uuid,
  p_assignment_version text,
  p_idempotency_key    text
)
  RETURNS TABLE (
    assignment_id      uuid,
    assignment_key     text,
    assignment_version text,
    backend            text,
    generation_id      uuid,
    status             text,
    slot               text,
    requested_at       timestamp with time zone,
    ready_at           timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_requested_version private.assignment_semver;
  v_idempotency_key private.assignment_idempotency_key;
  v_assignment private.assignments%rowtype;
  v_assignment_version private.assignment_semver;
  v_backend private.assignment_backend;
  v_state private.assignment_learner_states%rowtype;
  v_existing_generation private.assignment_generations%rowtype;
  v_current_generation private.assignment_generations%rowtype;
  v_deadline timestamptz;
  v_generation private.assignment_generations%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_assignment_execution(assignment.course_id, v_actor_profile_id, false)
  from private.assignments as assignment where assignment.id = p_assignment_id;

  -- Resolve membership before validating caller-supplied version/key domains.
  -- An unauthorized assignment therefore has one stable outward error.
  select assignment.*
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id
  for update of course, assignment;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  if p_assignment_version is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'generation_request_required';
  end if;

  v_requested_version := p_assignment_version::private.assignment_semver;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  select version.assignment_version, version.backend
  into v_assignment_version, v_backend
  from private.assignment_versions as version
  where version.id = v_assignment.assignment_version_id
    and version.assignment_definition_id = v_assignment.assignment_definition_id
    and version.assignment_key = v_assignment.assignment_key;

  -- This row is the serialization point for current/pending replacement
  -- requests and the future grading/promotion transaction.
  insert into private.assignment_learner_states (
    profile_id,
    assignment_id,
    course_id
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id
  )
  on conflict on constraint assignment_learner_states_pkey do nothing;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_actor_profile_id
    and state.assignment_id = v_assignment.id
  for update;

  -- Matching retries are returned after current authorization, even when the
  -- original generation is now superseded or the deadline has passed.
  select generation.*
  into v_existing_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.request_idempotency_key = v_idempotency_key;

  if found then
    if not exists (
      select 1
      from private.assignment_versions as version
      where version.id = v_existing_generation.assignment_version_id
        and version.assignment_definition_id = v_existing_generation.assignment_definition_id
        and version.assignment_key = v_existing_generation.assignment_key
        and version.assignment_version = v_requested_version
    ) then
      raise sqlstate 'PT409' using message = 'generation_idempotency_conflict';
    end if;

    return query
    select v_existing_generation.assignment_id,
           v_existing_generation.assignment_key::text,
           version.assignment_version::text,
           v_existing_generation.backend::text,
           v_existing_generation.generation_id,
           v_existing_generation.status::text,
           v_existing_generation.slot::text,
           v_existing_generation.requested_at,
           v_existing_generation.ready_at
    from private.assignment_versions as version
    where version.id = v_existing_generation.assignment_version_id
      and version.assignment_definition_id = v_existing_generation.assignment_definition_id
      and version.assignment_key = v_existing_generation.assignment_key;
    return;
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if v_assignment.availability <> 'enabled' then
    raise sqlstate 'PT409' using message = 'assignment_unavailable';
  end if;

  if v_requested_version <> v_assignment_version then
    raise sqlstate 'PT409' using message = 'assignment_version_mismatch';
  end if;

  v_deadline := private.effective_assignment_deadline(
    v_assignment.id,
    v_assignment.course_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'assignment_deadline_closed';
  end if;

  if exists (
    select 1
    from private.assignment_generations as generation
    where generation.profile_id = v_actor_profile_id
      and generation.assignment_id = v_assignment.id
      and generation.slot = 'pending'
  ) then
    raise sqlstate 'PT409' using message = 'generation_already_pending';
  end if;

  if v_backend = 'vm' then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(
        'pending-vm-generation:' || v_actor_profile_id::text,
        0
      )
    );

    if exists (
      select 1
      from private.assignment_generations as generation
      where generation.profile_id = v_actor_profile_id
        and generation.backend = 'vm'
        and generation.slot = 'pending'
    ) then
      raise sqlstate 'PT409' using message = 'vm_generation_already_pending';
    end if;
  end if;

  select generation.*
  into v_current_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.slot = 'current'
  for update;

  perform private.consume_assignment_request_limit(v_actor_profile_id);

  insert into private.assignment_generations (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    backend,
    slot,
    status,
    request_idempotency_key
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    v_assignment.course_definition_key,
    v_assignment.course_definition_release_id,
    v_assignment.assignment_definition_id,
    v_assignment.assignment_version_id,
    v_assignment.assignment_key,
    v_backend,
    'pending',
    'pending',
    v_idempotency_key
  )
  returning * into v_generation;

  -- Static assignments have no external work, so their candidate is
  -- completed and promoted within this same transaction. Artifact and VM
  -- candidates remain pending until the orchestration stage completes them.
  if v_backend = 'static' then
    if v_current_generation.generation_id is not null then
      update private.assignment_generations as generation
      set slot = null,
          status = 'superseded',
          superseded_at = clock_timestamp()
      where generation.generation_id = v_current_generation.generation_id;
    end if;

    update private.assignment_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning * into v_generation;
  else
    perform private.enqueue_assignment_generation_operation(v_generation.generation_id);
  end if;

  return query
  select v_generation.assignment_id,
         v_generation.assignment_key::text,
         v_assignment_version::text,
         v_generation.backend::text,
         v_generation.generation_id,
         v_generation.status::text,
         v_generation.slot::text,
         v_generation.requested_at,
         v_generation.ready_at;
end
$function$;

ALTER FUNCTION "public"."request_assignment_generation"(uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_assignment_instance_restart (
  p_instance_id     uuid,
  p_idempotency_key text
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                text,
    control_status              text,
    successor_generation_id     uuid,
    successor_generation_status text,
    instance_state              text,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_key private.assignment_idempotency_key;
  v_instance private.assignment_vm_instances%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_existing private.assignment_vm_control_operations%rowtype;
  v_version text;
  v_successor_generation_id uuid;
  v_successor_key private.assignment_idempotency_key;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_vm_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_restart_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.assignment_idempotency_key;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'vm_instance_not_found'; end if;
  select control.* into v_existing from private.assignment_vm_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'restart' then
      raise sqlstate 'PT409' using message = 'vm_control_idempotency_conflict';
    end if;
    return query select * from private.assignment_vm_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_instance.generation_id for update;
  if not found or v_generation.status <> 'ready' or v_generation.slot <> 'current' then
    raise sqlstate 'PT409' using message = 'vm_instance_not_current';
  end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_profile_id and state.assignment_id = v_instance.assignment_id
    and state.course_id = v_instance.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  if v_instance.state = 'cleanup_pending' then
    raise sqlstate 'PT409' using message = 'vm_cleanup_pending';
  end if;
  if exists (select 1 from private.assignment_generations as generation
    where generation.profile_id = v_profile_id and generation.backend = 'vm' and generation.slot = 'pending') then
    raise sqlstate 'PT409' using message = 'vm_generation_already_pending';
  end if;
  select version.assignment_version::text into v_version from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id;
  v_successor_key := ('restart-' || pg_catalog.md5(v_key::text || ':' || v_instance.instance_id::text))::private.assignment_idempotency_key;
  select successor.generation_id into v_successor_generation_id
  from public.request_assignment_generation(v_instance.assignment_id, v_version, v_successor_key::text) as successor;
  if v_instance.state = 'stopped' then
    insert into private.assignment_vm_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, successor_generation_id, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'restart', 'completed',
      v_successor_generation_id, v_key, clock_timestamp()
    ) returning * into v_control;
  else
    for v_existing in select control.* from private.assignment_vm_control_operations as control
      where control.instance_id = v_instance.instance_id and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed') for update
    loop
      update private.assignment_vm_control_operations as control
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'superseded by restart request'
      where control.control_operation_id = v_existing.control_operation_id;
    end loop;
    insert into private.assignment_vm_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, successor_generation_id, request_idempotency_key
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'restart', 'queued',
      v_successor_generation_id, v_key
    ) returning * into v_control;
    update private.assignment_vm_instances as instance set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
    perform private.emit_assignment_vm_cleanup(v_control.control_operation_id, 0);
  end if;
  return query select * from private.assignment_vm_control_result(v_control.control_operation_id, v_profile_id);
end
$function$;

ALTER FUNCTION "public"."request_assignment_instance_restart"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_assignment_instance_stop (
  p_instance_id     uuid,
  p_idempotency_key text
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                text,
    control_status              text,
    successor_generation_id     uuid,
    successor_generation_status text,
    instance_state              text,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_key private.assignment_idempotency_key;
  v_instance private.assignment_vm_instances%rowtype;
  v_control private.assignment_vm_control_operations%rowtype;
  v_existing private.assignment_vm_control_operations%rowtype;
  v_pending_generation_id uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_vm_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_stop_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.assignment_idempotency_key;
  select instance.* into v_instance from private.assignment_vm_instances as instance
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'vm_instance_not_found'; end if;
  select control.* into v_existing from private.assignment_vm_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'stop' then
      raise sqlstate 'PT409' using message = 'vm_control_idempotency_conflict';
    end if;
    return query select * from private.assignment_vm_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  for v_pending_generation_id in select generation.generation_id from private.assignment_generations as generation
    where generation.profile_id = v_profile_id and generation.assignment_id = v_instance.assignment_id
      and generation.course_id = v_instance.course_id and generation.backend = 'vm'
      and generation.slot = 'pending' for update
  loop perform private.cancel_assignment_vm_generation(v_pending_generation_id, 'stop requested'); end loop;
  if v_instance.state = 'stopped' then
    insert into private.assignment_vm_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'completed', v_key, clock_timestamp()
    ) returning * into v_control;
  else
    for v_existing in select control.* from private.assignment_vm_control_operations as control
      where control.instance_id = v_instance.instance_id and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed') for update
    loop
      if v_existing.successor_generation_id is not null then
        perform private.cancel_assignment_vm_generation(v_existing.successor_generation_id, 'superseded by stop request');
      end if;
      update private.assignment_vm_control_operations as control
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'superseded by stop request'
      where control.control_operation_id = v_existing.control_operation_id;
    end loop;
    insert into private.assignment_vm_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, request_idempotency_key
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'queued', v_key
    ) returning * into v_control;
    update private.assignment_vm_instances as instance
    set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
    perform private.emit_assignment_vm_cleanup(v_control.control_operation_id, 0);
  end if;
  return query select * from private.assignment_vm_control_result(v_control.control_operation_id, v_profile_id);
end
$function$;

ALTER FUNCTION "public"."request_assignment_instance_stop"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_course_access (
  p_offering_key text,
  p_reason       text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_course_id uuid;
  v_enrollment_mode text;
  v_membership_verification private.course_membership_verification;
  v_auto_approved boolean;
  v_request private.course_access_requests%rowtype;
  v_membership public.course_memberships%rowtype;
begin
  if p_reason is not null and (p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000) then
    raise sqlstate 'PT400' using message = 'invalid_request_reason';
  end if;

  select course.id,
         course.enrollment_mode::text,
         course.membership_verification
  into v_course_id, v_enrollment_mode, v_membership_verification
  from public.courses as course
  where course.offering_key = p_offering_key
    and course.status = 'published'
  for update of course;

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if v_enrollment_mode = 'closed' then
    raise sqlstate 'PT403' using message = 'course_enrollment_closed';
  end if;

  select membership.*
  into v_membership
  from public.course_memberships as membership
  where membership.course_id = v_course_id
    and membership.profile_id = v_profile_id;

  if found and v_membership.status = 'active' then
    return jsonb_build_object('state', 'active', 'offering_key', p_offering_key);
  end if;

  select request_row.*
  into v_request
  from private.course_access_requests as request_row
  where request_row.course_id = v_course_id
    and request_row.requester_profile_id = v_profile_id
  order by request_row.requested_at desc
  limit 1;

  if v_membership.status = 'suspended' then
    raise sqlstate 'PT403' using message = 'course_membership_suspended';
  end if;

  if found and (v_request.status = 'pending' or (v_request.status = 'approved'
    and v_membership.status is distinct from 'revoked'
    and not exists (select 1 from private.external_course_access a
      where a.course_id = v_course_id and a.profile_id = v_profile_id
        and (a.state = 'revoked' or a.failure_code = 'invitation_expired')))) then
    return jsonb_build_object(
      'state', case
        when v_request.status = 'approved'
          and v_membership_verification = 'external_membership'
          then 'awaiting_external_access'
        when v_request.status = 'approved' then 'active'
        else 'pending'
      end,
      'offering_key', p_offering_key,
      'request_id', v_request.id
    );
  end if;

  select
      v_enrollment_mode = 'allowlist_auto'
    and v_membership.status is distinct from 'revoked'
    and not exists (select 1 from private.external_course_access a where a.course_id = v_course_id
      and a.profile_id = v_profile_id and a.state = 'revoked')
    and exists (
      select 1
      from private.course_roster_allowlist as allowlist
      join private.profile_identifiers as identifier
        on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
       and identifier.issuer = allowlist.identifier_issuer
       and identifier.scheme_version = allowlist.identifier_scheme_version
       and identifier.normalized_value = allowlist.normalized_identifier_value
       and identifier.profile_id = v_profile_id
       and identifier.revoked_at is null
      where allowlist.course_id = v_course_id and allowlist.status = 'active'
    )
  into v_auto_approved;

  insert into private.course_access_requests (
    course_id,
    requester_profile_id,
    reason,
    status,
    decision_source,
    decided_at
  )
  values (
    v_course_id,
    v_profile_id,
    nullif(btrim(p_reason), ''),
    case when v_auto_approved then 'approved'::private.course_access_request_status
         else 'pending'::private.course_access_request_status end,
    (
      case when v_auto_approved then 'allowlist' else 'owner' end
    )::private.course_access_decision_source,
    case when v_auto_approved then clock_timestamp() else null end
  )
  returning * into v_request;

  if v_auto_approved then
    if v_membership_verification = 'approval_only' then
      perform private.activate_course_membership_from_request(
        v_request.id,
        'Course access request approved from allowlist'
      );

      return jsonb_build_object(
        'state', 'active',
        'offering_key', p_offering_key,
        'request_id', v_request.id
      );
    end if;

    perform private.start_external_course_access(v_request.id);

    return jsonb_build_object(
      'state', 'awaiting_external_access',
      'offering_key', p_offering_key,
      'request_id', v_request.id
    );
  end if;

  return jsonb_build_object(
    'state', 'pending',
    'offering_key', p_offering_key,
    'request_id', v_request.id
  );
end
$function$;

ALTER FUNCTION "public"."request_course_access"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_my_course_repository (
  p_offering_key text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_course_id uuid;
begin
  select course.id
  into v_course_id
  from public.courses as course
  where course.offering_key = p_offering_key
  for update;

  if v_course_id is null then
    raise sqlstate 'PT403' using message = 'course_repository_request_not_allowed';
  end if;

  if not private.enqueue_course_repository_provisioning(v_course_id, v_profile_id) then
    raise sqlstate 'PT403' using message = 'course_repository_request_not_allowed';
  end if;

  return public.get_my_course_repository(p_offering_key);
end
$function$;

ALTER FUNCTION "public"."request_my_course_repository"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.set_my_assignment_bookmark (
  p_offering_key       text,
  p_assignment_key     text,
  p_assignment_version text,
  p_subpart_key        text,
  p_completed          boolean
)
  RETURNS TABLE (
    offering_key       text,
    assignment_key     text,
    assignment_version text,
    subpart_key        text,
    completed          boolean,
    updated_at         timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_course_definition_key text;
  v_course_definition_release_id uuid;
  v_assignment_definition_id uuid;
  v_assignment_version_id uuid;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_subpart_id uuid;
  v_subpart_key private.assignment_subpart_key;
  v_updated_at timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_assignment_execution(course.id, v_actor_profile_id, false)
  from public.courses as course where course.offering_key = p_offering_key;

  if p_completed is null then
    raise sqlstate 'PT400' using message = 'bookmark_completion_required';
  end if;

  -- Assignment/version/subpart resolution and learner membership are one
  -- predicate, so staff, revoked learners, stale versions, and answer
  -- subparts receive the same not-found response.
  select course.id,
         assignment.id,
         assignment.course_definition_key,
         assignment.course_definition_release_id,
         assignment.assignment_definition_id,
         assignment.assignment_version_id,
         assignment.assignment_key,
         version.assignment_version,
         subpart.id,
         subpart.subpart_key
  into v_course_id,
       v_assignment_id,
       v_course_definition_key,
       v_course_definition_release_id,
       v_assignment_definition_id,
       v_assignment_version_id,
       v_assignment_key,
       v_assignment_version,
       v_subpart_id,
       v_subpart_key
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
   and assignment.availability = 'enabled'
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
   and version.assignment_version = p_assignment_version
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = version.id
   and subpart.assignment_definition_id = version.assignment_definition_id
   and subpart.assignment_key = version.assignment_key
   and subpart.subpart_key = p_subpart_key
   and subpart.subpart_type = 'bookmark'
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key
  for update of course;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  insert into private.assignment_bookmarks (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    subpart_id,
    subpart_key,
    completed
  )
  values (
    v_actor_profile_id,
    v_assignment_id,
    v_course_id,
    v_course_definition_key,
    v_course_definition_release_id,
    v_assignment_definition_id,
    v_assignment_version_id,
    v_assignment_key,
    v_subpart_id,
    v_subpart_key,
    p_completed
  )
  on conflict on constraint assignment_bookmarks_pkey do update
  set completed = excluded.completed
  returning assignment_bookmarks.updated_at into v_updated_at;

  return query
  select p_offering_key,
         v_assignment_key::text,
         v_assignment_version::text,
         v_subpart_key::text,
         p_completed,
         v_updated_at;
end
$function$;

ALTER FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.submit_assignment_answer (
  p_assignment_id   uuid,
  p_answer          text,
  p_idempotency_key text,
  p_subpart_key     text DEFAULT NULL::text
)
  RETURNS TABLE (
    submission_id  uuid,
    assignment_id  uuid,
    subpart_key    text,
    verdict        text,
    points_awarded integer,
    attempt_number integer,
    generation_id  uuid,
    submitted_at   timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_requested_subpart_key private.assignment_subpart_key;
  v_idempotency_key private.assignment_idempotency_key;
  v_assignment private.assignments%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_subpart private.assignment_version_subparts%rowtype;
  v_existing_submission private.assignment_submissions%rowtype;
  v_existing_answer private.assignment_submission_answers%rowtype;
  v_verifier private.assignment_verifiers%rowtype;
  v_fingerprint_pepper_key_id uuid;
  v_submission_fingerprint bytea;
  v_normalized_answer text;
  v_computed_digest bytea;
  v_submission_verdict private.assignment_submission_verdict;
  v_submitted_verifier_id uuid;
  v_points_awarded integer := 0;
  v_attempt_number integer;
  v_answer_subpart_count integer;
  v_already_completed boolean := false;
  v_grading_event_id bigint;
  v_deadline timestamptz;
  v_retention_until timestamptz;
  v_submission private.assignment_submissions%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_assignment_execution(assignment.course_id, v_actor_profile_id, false)
  from private.assignments as assignment where assignment.id = p_assignment_id;

  -- Assignment and active learner membership are resolved before validating
  -- any answer, idempotency, or subpart input.
  select assignment.*
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id
  for update of course, assignment;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  if p_answer is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'submission_required';
  end if;

  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;
  if p_subpart_key is not null then
    v_requested_subpart_key := p_subpart_key::private.assignment_subpart_key;
  end if;

  -- All mutable grading operations serialize on this row. A missing row means
  -- the learner has not requested a generation, so no answer can be graded.
  perform 1
  from private.assignment_learner_states as state
  where state.profile_id = v_actor_profile_id
    and state.assignment_id = v_assignment.id
    and state.course_id = v_assignment.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_generation_required';
  end if;

  -- Matching retries are authorized first and returned before generation,
  -- deadline, or verifier checks. This preserves the original outcome after
  -- a supersession or a closed deadline.
  select submission.*
  into v_existing_submission
  from private.assignment_submissions as submission
  where submission.profile_id = v_actor_profile_id
    and submission.assignment_id = v_assignment.id
    and submission.idempotency_key = v_idempotency_key;

  if found then
    if v_requested_subpart_key is not null
      and v_existing_submission.subpart_key <> v_requested_subpart_key
    then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    select answer.*
    into v_existing_answer
    from private.assignment_submission_answers as answer
    where answer.submission_id = v_existing_submission.submission_id;

    if found then
      if v_existing_answer.submitted_answer is distinct from p_answer then
        raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
      end if;
    elsif private.assignment_submission_fingerprint(
      v_existing_submission.fingerprint_pepper_key_id,
      v_existing_submission.assignment_id::text || ':' || v_existing_submission.subpart_id::text,
      p_answer
    ) is distinct from v_existing_submission.submission_fingerprint then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    return query
    select v_existing_submission.submission_id,
         v_existing_submission.assignment_id,
         v_existing_submission.subpart_key::text,
         v_existing_submission.verdict::text,
         v_existing_submission.points_awarded::integer,
         v_existing_submission.attempt_number::integer,
           v_existing_submission.generation_id,
           v_existing_submission.submitted_at;
    return;
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.course_id = v_assignment.course_id
    and generation.slot = 'current'
    and generation.status = 'ready'
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_generation_required';
  end if;

  if v_requested_subpart_key is null then
    select count(*)::integer
    into v_answer_subpart_count
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if v_answer_subpart_count <> 1 then
      raise sqlstate 'PT400' using message = 'answer_subpart_required';
    end if;

    select subpart.*
    into v_subpart
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');
  else
    select subpart.*
    into v_subpart
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_key = v_requested_subpart_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if not found then
      raise sqlstate 'PT404' using message = 'assignment_subpart_not_found';
    end if;
  end if;

  v_deadline := private.effective_assignment_deadline(
    v_assignment.id,
    v_assignment.course_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'assignment_deadline_closed';
  end if;

  perform private.consume_assignment_request_limit(v_actor_profile_id, v_assignment.id);

  if octet_length(p_answer) > 65536 then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  select pepper.pepper_key_id
  into v_fingerprint_pepper_key_id
  from private.assignment_verifier_peppers as pepper
  where pepper.status = 'active'
  order by pepper.created_at desc, pepper.pepper_key_id desc
  limit 1;

  if not found then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_answer
  );

  if octet_length(p_answer) > v_subpart.max_answer_bytes
    or octet_length(v_normalized_answer) > v_subpart.max_answer_bytes
  then
    v_submission_verdict := 'invalid_format';
  else
    if v_subpart.verifier_kind = 'shared' then
      select verifier.*
      into v_verifier
      from private.assignment_verifiers as verifier
      where verifier.verifier_kind = 'shared'
        and verifier.assignment_version_id = v_generation.assignment_version_id
        and verifier.assignment_definition_id = v_generation.assignment_definition_id
        and verifier.assignment_key = v_generation.assignment_key
        and verifier.subpart_id = v_subpart.id
        and verifier.subpart_key = v_subpart.subpart_key
        and verifier.generation_id is null;
    else
      select verifier.*
      into v_verifier
      from private.assignment_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.assignment_version_id = v_generation.assignment_version_id
        and verifier.assignment_definition_id = v_generation.assignment_definition_id
        and verifier.assignment_key = v_generation.assignment_key
        and verifier.subpart_id = v_subpart.id
        and verifier.subpart_key = v_subpart.subpart_key
        and verifier.generation_id = v_generation.generation_id
        and verifier.profile_id = v_actor_profile_id
        and verifier.assignment_id = v_assignment.id
        and verifier.course_id = v_assignment.course_id;
    end if;

    if not found then
      v_submission_verdict := 'verifier_error';
    else
      v_computed_digest := private.assignment_hmac_digest(
        v_verifier.pepper_key_id,
        v_normalized_answer
      );

      if v_computed_digest is null then
        v_submission_verdict := 'verifier_error';
      elsif v_computed_digest = v_verifier.expected_digest then
        v_submission_verdict := 'correct';
        v_submitted_verifier_id := v_verifier.verifier_id;
      else
        v_submission_verdict := 'incorrect';
        v_submitted_verifier_id := v_verifier.verifier_id;
      end if;
    end if;
  end if;

  v_submission_fingerprint := private.assignment_submission_fingerprint(
    v_fingerprint_pepper_key_id,
    v_assignment.id::text || ':' || v_subpart.id::text,
    p_answer
  );

  if v_submission_fingerprint is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  select coalesce(max(submission.attempt_number), 0) + 1
  into v_attempt_number
  from private.assignment_submissions as submission
  where submission.profile_id = v_actor_profile_id
    and submission.assignment_id = v_assignment.id
    and submission.subpart_key = v_subpart.subpart_key;

  select exists (
    select 1
    from private.assignment_subpart_progress as progress
    where progress.profile_id = v_actor_profile_id
      and progress.assignment_id = v_assignment.id
      and progress.subpart_key = v_subpart.subpart_key
  )
  into v_already_completed;

  if v_submission_verdict = 'correct' and not v_already_completed then
    v_points_awarded := v_subpart.points;
  end if;

  v_retention_until := coalesce(v_deadline, clock_timestamp()) + interval '90 days';

  insert into private.assignment_submissions (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    generation_id,
    subpart_id,
    subpart_key,
    idempotency_key,
    fingerprint_pepper_key_id,
    submission_fingerprint,
    verdict,
    verifier_id,
    attempt_number,
    points_awarded,
    answer_retention_until
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    v_assignment.course_definition_key,
    v_generation.course_definition_release_id,
    v_assignment.assignment_definition_id,
    v_generation.assignment_version_id,
    v_assignment.assignment_key,
    v_generation.generation_id,
    v_subpart.id,
    v_subpart.subpart_key,
    v_idempotency_key,
    v_fingerprint_pepper_key_id,
    v_submission_fingerprint,
    v_submission_verdict,
    case
      when v_submission_verdict in ('correct', 'incorrect') then v_submitted_verifier_id
      else null
    end,
    v_attempt_number,
    v_points_awarded,
    v_retention_until
  )
  returning * into v_submission;

  insert into private.assignment_submission_answers (
    submission_id,
    profile_id,
    assignment_id,
    course_id,
    submitted_answer,
    normalized_answer
  )
  values (
    v_submission.submission_id,
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    p_answer,
    v_normalized_answer
  );

  if v_submission_verdict = 'correct' and not v_already_completed then
    v_grading_event_id := null;

    insert into private.assignment_grading_events (
      event_kind,
      profile_id,
      assignment_id,
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      generation_id,
      subpart_id,
      subpart_key,
      source_submission_id,
      attempt_number,
      points_awarded
    )
    values (
      'award',
      v_actor_profile_id,
      v_assignment.id,
      v_assignment.course_id,
      v_assignment.course_definition_key,
      v_generation.course_definition_release_id,
      v_assignment.assignment_definition_id,
      v_generation.assignment_version_id,
      v_assignment.assignment_key,
      v_generation.generation_id,
      v_subpart.id,
      v_subpart.subpart_key,
      v_submission.submission_id,
      v_attempt_number,
      v_subpart.points
    )
    on conflict do nothing
    returning grading_event_id into v_grading_event_id;

    if v_grading_event_id is null then
      select event_row.grading_event_id
      into strict v_grading_event_id
      from private.assignment_grading_events as event_row
      where event_row.event_kind = 'award'
        and event_row.profile_id = v_actor_profile_id
        and event_row.assignment_id = v_assignment.id
        and event_row.subpart_key = v_subpart.subpart_key;
    end if;

    insert into private.assignment_subpart_progress (
      profile_id,
      assignment_id,
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      subpart_id,
      subpart_key,
      source_generation_id,
      source_grading_event_id,
      points_earned
    )
    values (
      v_actor_profile_id,
      v_assignment.id,
      v_assignment.course_id,
      v_assignment.course_definition_key,
      v_generation.course_definition_release_id,
      v_assignment.assignment_definition_id,
      v_generation.assignment_version_id,
      v_assignment.assignment_key,
      v_subpart.id,
      v_subpart.subpart_key,
      v_generation.generation_id,
      v_grading_event_id,
      v_subpart.points
    )
    on conflict on constraint assignment_subpart_progress_pkey do nothing;

    if private.assignment_required_answers_complete(v_assignment.id, v_actor_profile_id) then
      update private.assignment_learner_states as state
      set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
      where state.profile_id = v_actor_profile_id
        and state.assignment_id = v_assignment.id
        and state.course_id = v_assignment.course_id;

      update private.assignment_generations as generation
      set slot = null,
          status = 'cancelled',
          cancelled_at = clock_timestamp(),
          terminal_reason = 'required_subparts_verified'
      where generation.profile_id = v_actor_profile_id
        and generation.assignment_id = v_assignment.id
        and generation.slot = 'pending';
    end if;
  end if;

  return query
  select v_submission.submission_id,
         v_submission.assignment_id,
         v_submission.subpart_key::text,
         v_submission.verdict::text,
         v_submission.points_awarded::integer,
         v_submission.attempt_number::integer,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

ALTER FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.update_my_profile (
  p_display_name text
)
  RETURNS TABLE (
    display_name text,
    created_at   timestamp with time zone,
    updated_at   timestamp with time zone
  )
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 UPDATE public.profiles profile
  SET display_name = update_my_profile.p_display_name
   WHERE (profile.id = private.current_profile_id())
   RETURNING profile.display_name,
     profile.created_at,
     profile.updated_at;
END;

ALTER FUNCTION "public"."update_my_profile"(text) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_pkey" PRIMARY KEY (profile_id, assignment_id, subpart_key);

ALTER TABLE "private"."assignment_definitions"
  ADD CONSTRAINT "assignment_definitions_definition_key_check" CHECK (((course_definition_key)::private.course_definition_key IS NOT NULL));

ALTER TABLE "private"."assignment_definitions"
  ADD CONSTRAINT "assignment_definitions_id_tuple_unique" UNIQUE (id, course_definition_key, assignment_key);

ALTER TABLE "private"."assignment_definitions"
  ADD CONSTRAINT "assignment_definitions_key_unique" UNIQUE (course_definition_key, assignment_key);

ALTER TABLE "private"."assignment_generation_artifacts"
  ADD CONSTRAINT "assignment_generation_artifacts_operation_kind_check" CHECK ((operation_kind = 'build_assignment_artifact'::private.assignment_generation_operation_kind));

ALTER TABLE "private"."assignment_generation_operations"
  ADD CONSTRAINT "assignment_generation_operations_generation_kind_unique" UNIQUE (generation_id, operation_kind);

ALTER TABLE "private"."assignment_generation_operations"
  ADD CONSTRAINT "assignment_generation_operations_identity_unique" UNIQUE (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind);

ALTER TABLE "private"."assignment_generation_artifacts"
  ADD CONSTRAINT "assignment_generation_artifacts_operation_fkey" FOREIGN KEY (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind)
    REFERENCES private.assignment_generation_operations(operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generation_operations"
  ADD CONSTRAINT "assignment_generation_operations_lifecycle_check"
    CHECK
    ((((status = 'queued'::private.assignment_generation_operation_status) AND (worker_host_id IS NULL) AND (process_generation IS NULL) AND (lease_token IS NULL) AND
    (lease_expires_at IS NULL) AND (claimed_at IS NULL) AND (completed_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'claimed'::private.assignment_generation_operation_status) AND (worker_host_id IS NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS
    NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS
    NOT NULL) AND (completed_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'completed'::private.assignment_generation_operation_status) AND (worker_host_id IS NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS
    NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS NOT NULL) AND (completed_at IS
    NOT NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'failed'::private.assignment_generation_operation_status) AND (worker_host_id IS NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS
    NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS NOT NULL) AND (completed_at IS NULL) AND (failed_at IS
    NOT NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS
    NOT NULL)) OR ((status = 'cancelled'::private.assignment_generation_operation_status) AND (completed_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS
    NOT NULL) AND (terminal_reason IS
    NOT NULL) AND
    (((worker_host_id IS NULL) AND (process_generation IS NULL) AND (lease_token IS NULL) AND (lease_expires_at IS NULL) AND (claimed_at IS NULL)) OR ((worker_host_id IS
    NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS NOT NULL))))));

ALTER TABLE "private"."assignment_generation_outputs"
  ADD CONSTRAINT "assignment_generation_outputs_operation_id_generation_id_p_fkey" FOREIGN KEY (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind)
    REFERENCES private.assignment_generation_operations(operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generation_outputs"
  ADD CONSTRAINT "assignment_generation_outputs_operation_kind_check" CHECK ((operation_kind = 'build_assignment_artifact'::private.assignment_generation_operation_kind));

ALTER TABLE "private"."assignment_generations"
  ADD
    CONSTRAINT "assignment_generations_context_unique" UNIQUE
    (generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key);

ALTER TABLE "private"."assignment_generation_artifacts"
  ADD CONSTRAINT "assignment_generation_artifacts_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generation_operations"
  ADD CONSTRAINT "assignment_generation_operations_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_lifecycle_check"
    CHECK
    ((((status = 'pending'::private.assignment_generation_status) AND (slot = 'pending'::private.assignment_generation_slot) AND (ready_at IS NULL) AND (failed_at IS NULL) AND
    (cancelled_at IS NULL) AND (superseded_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'ready'::private.assignment_generation_status) AND (slot = 'current'::private.assignment_generation_slot) AND (ready_at IS
    NOT NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (superseded_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'failed'::private.assignment_generation_status) AND (slot IS NULL) AND (ready_at IS NULL) AND (failed_at IS
    NOT NULL) AND (cancelled_at IS NULL) AND (superseded_at IS NULL) AND (terminal_reason IS
    NOT NULL)) OR ((status = 'cancelled'::private.assignment_generation_status) AND (slot IS NULL) AND (ready_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS
    NOT NULL) AND (superseded_at IS NULL) AND (terminal_reason IS NOT NULL)) OR ((status = 'superseded'::private.assignment_generation_status) AND (slot IS NULL) AND (ready_at IS
    NOT NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (superseded_at IS NOT NULL) AND (terminal_reason IS NULL))));

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_request_unique" UNIQUE (profile_id, assignment_id, request_idempotency_key);

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_generation_fkey"
    FOREIGN KEY
    (generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES
    private.assignment_generations(generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id,
    assignment_version_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_groups"
  ADD CONSTRAINT "assignment_groups_course_key_unique" UNIQUE (course_id, group_key);

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD CONSTRAINT "assignment_group_deadline_events_group_fkey" FOREIGN KEY (assignment_group_id, course_id) REFERENCES private.assignment_groups(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_group_learner_extensions"
  ADD CONSTRAINT "assignment_group_learner_extensions_group_fkey" FOREIGN KEY (assignment_group_id, course_id) REFERENCES private.assignment_groups(id, course_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_state_fkey" FOREIGN KEY (profile_id, assignment_id, course_id)
    REFERENCES private.assignment_learner_states(profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_generation_fkey"
    FOREIGN KEY
    (generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES
    private.assignment_generations(generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id,
    assignment_version_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submission_answers"
  ADD CONSTRAINT "assignment_submission_answers_submission_fkey" FOREIGN KEY (submission_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_submissions(submission_id, profile_id, assignment_id, course_id) ON DELETE CASCADE;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_idempotency_unique" UNIQUE (profile_id, assignment_id, idempotency_key);

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_points_shape_check" CHECK (((verdict = 'correct'::private.assignment_submission_verdict) OR ((points_awarded)::integer = 0)));

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_verdict_shape_check"
    CHECK ((((verdict = ANY (ARRAY['correct'::private.assignment_submission_verdict, 'incorrect'::private.assignment_submission_verdict])) AND (verifier_id IS
    NOT NULL)) OR
    ((verdict = ANY (ARRAY['invalid_format'::private.assignment_submission_verdict, 'verifier_error'::private.assignment_submission_verdict])) AND (verifier_id IS NULL))));

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_generation_fkey"
    FOREIGN KEY
    (source_generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id,
    assignment_key)
    REFERENCES
    private.assignment_generations(generation_id, profile_id, assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id,
    assignment_version_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_grading_event_fkey" FOREIGN KEY (source_grading_event_id) REFERENCES private.assignment_grading_events(grading_event_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_pkey" PRIMARY KEY (profile_id, assignment_id, subpart_key);

ALTER TABLE "private"."assignment_verifier_peppers"
  ADD CONSTRAINT "assignment_verifier_peppers_lifecycle_check"
    CHECK
    ((((status = 'active'::private.assignment_verifier_pepper_status) AND (retired_at IS NULL)) OR ((status = 'retired'::private.assignment_verifier_pepper_status) AND (retired_at
    IS NOT NULL))));

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_fingerprint_pepper_fkey" FOREIGN KEY (fingerprint_pepper_key_id) REFERENCES private.assignment_verifier_peppers(pepper_key_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_id_tuple_unique" UNIQUE (verifier_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_id, subpart_key);

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_verifier_fkey" FOREIGN KEY (verifier_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_id, subpart_key)
    REFERENCES private.assignment_verifiers(verifier_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_id, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_pepper_fkey" FOREIGN KEY (pepper_key_id) REFERENCES private.assignment_verifier_peppers(pepper_key_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_scope_check"
    CHECK
    ((((verifier_kind = 'shared'::private.assignment_verifier_kind) AND (generation_id IS NULL) AND (profile_id IS NULL) AND (assignment_id IS NULL) AND (course_id IS NULL)) OR
    ((verifier_kind = 'generated'::private.assignment_verifier_kind) AND (generation_id IS NOT NULL) AND (profile_id IS NOT NULL) AND (assignment_id IS NOT NULL) AND (course_id IS
    NOT NULL))));

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_id_tuple_unique" UNIQUE (id, assignment_version_id, assignment_definition_id, subpart_key);

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_key_unique" UNIQUE (assignment_version_id, subpart_key);

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_definition_fkey" FOREIGN KEY (assignment_definition_id, course_definition_key, assignment_key)
    REFERENCES private.assignment_definitions(id, course_definition_key, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_definition_version_unique" UNIQUE (assignment_definition_id, assignment_version);

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_id_tuple_unique" UNIQUE (id, assignment_definition_id, assignment_key);

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_global_limit_check" CHECK ((((global_resource_limit)::integer >= 1) AND ((global_resource_limit)::integer <= 1000)));

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_lifetime_check"
    CHECK
    ((((max_lifetime_seconds)::integer >= 60) AND ((max_lifetime_seconds)::integer <= 7200) AND ((max_absolute_lifetime_seconds)::integer >= 60) AND
    ((max_absolute_lifetime_seconds)::integer <= 7200) AND ((max_lifetime_seconds)::integer <= (max_absolute_lifetime_seconds)::integer)));

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_provisioning_limit_check"
    CHECK
    ((((max_concurrent_provisioning)::integer >= 1) AND ((max_concurrent_provisioning)::integer <= 20) AND ((max_concurrent_provisioning)::integer <=
    (global_resource_limit)::integer)));

ALTER TABLE "private"."assignment_vm_capacity"
  ADD CONSTRAINT "assignment_vm_capacity_provisioning_timeout_check" CHECK ((((provisioning_timeout_seconds)::integer >= 30) AND ((provisioning_timeout_seconds)::integer <= 900)));

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD CONSTRAINT "assignment_vm_control_lifecycle_check"
    CHECK
    ((((status = 'queued'::private.assignment_vm_control_status) AND (worker_host_id IS NULL) AND (process_generation IS NULL) AND (lease_token IS NULL) AND (lease_expires_at IS
    NULL) AND (claimed_at IS NULL) AND (completed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'claimed'::private.assignment_vm_control_status) AND (worker_host_id IS NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS
    NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS
    NOT NULL) AND (completed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'completed'::private.assignment_vm_control_status) AND (completed_at IS
    NOT NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR ((status = 'cancelled'::private.assignment_vm_control_status) AND (cancelled_at IS
    NOT NULL) AND (completed_at IS NULL) AND (terminal_reason IS NOT NULL))));

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD CONSTRAINT "assignment_vm_control_request_unique" UNIQUE (profile_id, request_idempotency_key);

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD CONSTRAINT "assignment_vm_control_successor_generation_fkey" FOREIGN KEY (successor_generation_id) REFERENCES private.assignment_generations(generation_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD CONSTRAINT "assignment_vm_control_successor_kind_check"
    CHECK
    ((((control_kind = 'stop'::private.assignment_vm_control_kind) AND (successor_generation_id IS NULL)) OR ((control_kind = 'restart'::private.assignment_vm_control_kind) AND
    (successor_generation_id IS NOT NULL))));

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD CONSTRAINT "assignment_vm_control_instance_fkey" FOREIGN KEY (instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_vm_instances(instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_lifecycle_check"
    CHECK
    ((((state = 'provisioning'::private.assignment_vm_instance_state) AND (provider_instance_ref IS NULL) AND (connection_protocol IS NULL) AND (connection_host IS NULL) AND
    (connection_port IS NULL) AND (ready_at IS NULL) AND (stopped_at IS NULL)) OR ((state = 'ready'::private.assignment_vm_instance_state) AND (provider_instance_ref IS
    NOT NULL) AND (ready_at IS
    NOT NULL) AND (stopped_at IS NULL)) OR ((state = 'cleanup_pending'::private.assignment_vm_instance_state) AND (stopped_at IS NULL)) OR
    ((state = 'stopped'::private.assignment_vm_instance_state) AND (stopped_at IS NOT NULL))));

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_operation_fkey" FOREIGN KEY (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind)
    REFERENCES private.assignment_generation_operations(operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_operation_kind_check" CHECK ((operation_kind = 'provision_vm'::private.assignment_generation_operation_kind));

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_operation_unique" UNIQUE (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind);

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_course_key_unique" UNIQUE (course_id, assignment_key);

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_definition_fkey" FOREIGN KEY (assignment_definition_id, course_definition_key, assignment_key)
    REFERENCES private.assignment_definitions(id, course_definition_key, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_generation_parent_unique" UNIQUE (id, course_id, course_definition_key, assignment_definition_id, assignment_key);

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_assignment_fkey" FOREIGN KEY (assignment_id, course_id, course_definition_key, assignment_definition_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_group_fkey" FOREIGN KEY (assignment_group_id, course_id) REFERENCES private.assignment_groups(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_id_course_key_unique" UNIQUE (id, course_id, assignment_key);

ALTER TABLE "private"."assignment_learner_states"
  ADD CONSTRAINT "assignment_learner_states_assignment_fkey" FOREIGN KEY (assignment_id, course_id) REFERENCES private.assignments(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."auth_user_links"
  ADD CONSTRAINT "auth_user_links_auth_user_id_fkey" FOREIGN KEY (auth_user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE "private"."course_access_requests"
  ADD CONSTRAINT "course_access_requests_decision_shape_check"
    CHECK
    ((((status = ANY (ARRAY['pending'::private.course_access_request_status, 'cancelled'::private.course_access_request_status])) AND (decided_at IS NULL) AND (decided_by IS NULL))
    OR ((status = 'approved'::private.course_access_request_status) AND (decided_at IS NOT NULL) AND ((decided_by IS
    NOT NULL) OR (decision_source = 'allowlist'::private.course_access_decision_source))) OR ((status = 'rejected'::private.course_access_request_status) AND (decided_at IS
    NOT NULL) AND (decided_by IS NOT NULL) AND (decision_source = 'owner'::private.course_access_decision_source))));

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_groups_definition_key_check" CHECK (((course_definition_key)::private.course_definition_key IS NOT NULL));

ALTER TABLE "private"."assignment_definitions"
  ADD CONSTRAINT "assignment_definitions_external_group_fkey" FOREIGN KEY (course_definition_key) REFERENCES private.course_definition_external_groups(course_definition_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."course_definition_external_email_domains"
  ADD CONSTRAINT "course_definition_external_email_dom_course_definition_key_fkey" FOREIGN KEY (course_definition_key)
    REFERENCES private.course_definition_external_groups(course_definition_key) ON DELETE CASCADE;

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_groups_provider_kind_check" CHECK (((provider_kind)::private.external_provider_kind IS NOT NULL));

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_groups_repository_target_unique" UNIQUE (course_definition_key, external_group_id, external_group_handle);

ALTER TABLE "private"."course_definition_releases"
  ADD CONSTRAINT "course_definition_releases_definition_key_check" CHECK (((course_definition_key)::private.course_definition_key IS NOT NULL));

ALTER TABLE "private"."course_definition_releases"
  ADD CONSTRAINT "course_definition_releases_external_group_fkey" FOREIGN KEY (course_definition_key) REFERENCES private.course_definition_external_groups(course_definition_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_release_fkey" FOREIGN KEY (course_definition_release_id, course_definition_key)
    REFERENCES private.course_definition_releases(id, course_definition_key) ON DELETE RESTRICT;

ALTER TABLE "private"."course_membership_events"
  ADD CONSTRAINT "course_membership_events_shape_check"
    CHECK
    ((((event_kind = 'created'::private.course_membership_event_kind) AND (previous_role IS NULL) AND (previous_status IS NULL)) OR ((event_kind =
    'transitioned'::private.course_membership_event_kind) AND (previous_role IS NOT NULL) AND (previous_status IS NOT NULL))));

ALTER TABLE "private"."course_release_assignments"
  ADD CONSTRAINT "course_release_assignments_definition_fkey" FOREIGN KEY (assignment_definition_id, course_definition_key, assignment_key)
    REFERENCES private.assignment_definitions(id, course_definition_key, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."course_release_assignments"
  ADD CONSTRAINT "course_release_assignments_key_unique" UNIQUE (course_definition_release_id, assignment_key);

ALTER TABLE "private"."course_release_assignments"
  ADD CONSTRAINT "course_release_assignments_release_fkey" FOREIGN KEY (course_definition_release_id, course_definition_key)
    REFERENCES private.course_definition_releases(id, course_definition_key) ON DELETE RESTRICT;

ALTER TABLE "private"."course_release_assignments"
  ADD
    CONSTRAINT "course_release_assignments_tuple_unique" UNIQUE
    (course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key);

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_release_mapping_fkey"
    FOREIGN KEY (course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.course_release_assignments(course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_release_mapping_fkey"
    FOREIGN KEY (course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.course_release_assignments(course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_release_mapping_fkey"
    FOREIGN KEY (course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.course_release_assignments(course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."course_release_assignments"
  ADD CONSTRAINT "course_release_assignments_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_access_request_fkey" FOREIGN KEY (access_request_id, course_id, profile_id)
    REFERENCES private.course_access_requests(id, course_id, requester_profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_error_check"
    CHECK ((((state = ANY (ARRAY['retry_wait'::private.repository_provisioning_state, 'blocked'::private.repository_provisioning_state])) AND (last_error IS
    NOT NULL) AND (last_error = btrim(last_error)) AND ((char_length(last_error) >= 1) AND (char_length(last_error) <= 1000))) OR
    ((state <> ALL (ARRAY['retry_wait'::private.repository_provisioning_state, 'blocked'::private.repository_provisioning_state])) AND (last_error IS NULL))));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_lease_check" CHECK ((((state = 'provisioning'::private.repository_provisioning_state) AND (lease_token IS
    NOT NULL)) OR ((state <> 'provisioning'::private.repository_provisioning_state) AND (lease_token IS NULL))));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_ready_shape_check" CHECK ((((state = 'ready'::private.repository_provisioning_state) AND (repository_name IS
    NOT NULL) AND (external_repository_id IS NOT NULL) AND (external_repository_url IS NOT NULL)) OR (state <> 'ready'::private.repository_provisioning_state)));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_repository_target_fkey" FOREIGN KEY (course_definition_key, external_group_id, external_group_handle)
    REFERENCES private.course_definition_external_groups(course_definition_key, external_group_id, external_group_handle) ON DELETE RESTRICT;

ALTER TABLE "private"."course_roster_allowlist"
  ADD CONSTRAINT "course_roster_allowlist_revoked_shape_check"
    CHECK
    ((((status = 'active'::private.course_roster_allowlist_status) AND (revoked_at IS NULL)) OR ((status = 'revoked'::private.course_roster_allowlist_status) AND (revoked_at IS
    NOT NULL))));

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_group_shape_check"
    CHECK
    ((((state = 'not_started'::private.external_course_access_state) AND (external_group_id IS NULL) AND (external_group_handle IS NULL)) OR ((state <>
    'not_started'::private.external_course_access_state) AND (external_group_id IS NOT NULL) AND (external_group_handle IS NOT NULL))));

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_identity_shape_check" CHECK (((external_user_id IS
    NOT NULL) OR ((invitation_method = 'email'::private.external_invitation_method) AND (state <> 'active'::private.external_course_access_state))));

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_repository_identity_unique" UNIQUE (course_id, profile_id, access_request_id, external_group_id, external_group_handle);

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_request_course_profile_fk" FOREIGN KEY (access_request_id, course_id, profile_id)
    REFERENCES private.course_access_requests(id, course_id, requester_profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD CONSTRAINT "external_platform_webhook_error_check" CHECK ((((state = 'blocked'::private.external_platform_webhook_state) AND (last_error IS
    NOT NULL) AND (last_error = btrim(last_error)) AND ((char_length(last_error) >= 1) AND (char_length(last_error) <= 255))) OR
    ((state <> 'blocked'::private.external_platform_webhook_state) AND (last_error IS NULL))));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD CONSTRAINT "external_platform_webhook_events_pkey" PRIMARY KEY (provider_kind, delivery_id);

ALTER TABLE "private"."external_platform_webhook_events"
  ADD CONSTRAINT "external_platform_webhook_lease_check" CHECK ((((state = 'processing'::private.external_platform_webhook_state) AND (lease_token IS
    NOT NULL)) OR ((state <> 'processing'::private.external_platform_webhook_state) AND (lease_token IS NULL))));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD CONSTRAINT "external_platform_webhook_processed_check" CHECK ((((state = 'processed'::private.external_platform_webhook_state) AND (processed_at IS
    NOT NULL)) OR ((state <> 'processed'::private.external_platform_webhook_state) AND (processed_at IS NULL))));

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_source_auth_user_id_fkey" FOREIGN KEY (source_auth_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_pkey" PRIMARY KEY (worker_host_id, assignment_backend, assignment_version_range);

ALTER TABLE "private"."assignment_generation_operations"
  ADD CONSTRAINT "assignment_generation_operations_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_vm_control_operations"
  ADD CONSTRAINT "assignment_vm_control_operations_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_vm_instances"
  ADD CONSTRAINT "assignment_vm_instances_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "public"."course_memberships"
  ADD CONSTRAINT "course_memberships_access_request_fk" FOREIGN KEY (created_from_access_request_id) REFERENCES private.course_access_requests(id) ON DELETE RESTRICT;

ALTER TABLE "public"."course_memberships"
  ADD CONSTRAINT "course_memberships_owner_status_check" CHECK (((role <> 'owner'::private.course_membership_role) OR (status = 'active'::private.course_membership_status)));

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD CONSTRAINT "assignment_group_deadline_events_target_membership_fkey" FOREIGN KEY (course_id, target_profile_id) REFERENCES public.course_memberships(course_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_group_learner_extensions"
  ADD CONSTRAINT "assignment_group_learner_extensions_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_learner_states"
  ADD CONSTRAINT "assignment_learner_states_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "public"."course_memberships"
  ADD CONSTRAINT "course_memberships_status_timestamps_check"
    CHECK
    ((((status = 'active'::private.course_membership_status) AND (suspended_at IS NULL) AND (revoked_at IS NULL)) OR ((status = 'suspended'::private.course_membership_status) AND
    (suspended_at IS NOT NULL) AND (revoked_at IS NULL)) OR ((status = 'revoked'::private.course_membership_status) AND (revoked_at IS NOT NULL))));

ALTER TABLE "public"."courses"
  ADD CONSTRAINT "courses_course_definition_external_group_fkey" FOREIGN KEY (course_definition_key) REFERENCES private.course_definition_external_groups(course_definition_key)
    ON DELETE RESTRICT;

ALTER TABLE "public"."courses"
  ADD CONSTRAINT "courses_course_definition_key_check" CHECK (((course_definition_key)::private.course_definition_key IS NOT NULL));

ALTER TABLE "public"."courses"
  ADD CONSTRAINT "courses_course_definition_release_fkey" FOREIGN KEY (course_definition_release_id, course_definition_key)
    REFERENCES private.course_definition_releases(id, course_definition_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_course_fkey" FOREIGN KEY (course_id, course_definition_key) REFERENCES public.courses(id, course_definition_key) ON DELETE RESTRICT;

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_course_definition_fkey" FOREIGN KEY (course_id, course_definition_key) REFERENCES public.courses(id, course_definition_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_groups"
  ADD CONSTRAINT "assignment_groups_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_access_requests"
  ADD CONSTRAINT "course_access_requests_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_membership_events"
  ADD CONSTRAINT "course_membership_events_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_roster_allowlist"
  ADD CONSTRAINT "course_roster_allowlist_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "public"."course_memberships"
  ADD CONSTRAINT "course_memberships_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD CONSTRAINT "assignment_group_deadline_events_actor_profile_id_fkey" FOREIGN KEY (actor_profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_request_limits"
  ADD CONSTRAINT "assignment_request_limits_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."auth_user_links"
  ADD CONSTRAINT "auth_user_links_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_access_requests"
  ADD CONSTRAINT "course_access_requests_decided_by_fkey" FOREIGN KEY (decided_by) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_access_requests"
  ADD CONSTRAINT "course_access_requests_requester_profile_id_fkey" FOREIGN KEY (requester_profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_membership_events"
  ADD CONSTRAINT "course_membership_events_actor_profile_id_fkey" FOREIGN KEY (actor_profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_membership_events"
  ADD CONSTRAINT "course_membership_events_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_roster_allowlist"
  ADD CONSTRAINT "course_roster_allowlist_imported_by_fkey" FOREIGN KEY (imported_by) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "public"."course_memberships"
  ADD CONSTRAINT "course_memberships_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

CREATE VIEW "private"."auth_identities" AS  SELECT id,
    user_id,
    provider_id,
    provider,
    identity_data,
    created_at,
    updated_at
   FROM auth.identities identity_row;

CREATE OR REPLACE FUNCTION private.report_identity_anomalies()
  RETURNS TABLE (
    anomaly          text,
    profile_id       uuid,
    auth_user_id     uuid,
    auth_identity_id uuid,
    detail           text
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT 'orphan_profile'::text
  AS text,
     profile.id,
     NULL::uuid AS uuid,
     NULL::uuid AS uuid,
     'profile has no Auth user link'::text AS text
    FROM public.profiles profile
   WHERE (NOT (EXISTS ( SELECT 1
            FROM private.auth_user_links link
           WHERE (link.profile_id = profile.id))))
 UNION ALL
  SELECT 'unlinked_auth_identity'::text AS text,
     NULL::uuid AS uuid,
     identity_row.user_id,
     identity_row.id,
     'Auth identity user has no application profile link'::text AS text
    FROM private.auth_identities identity_row
   WHERE (NOT (EXISTS ( SELECT 1
            FROM private.auth_user_links link
           WHERE (link.auth_user_id = identity_row.user_id))));
END;

ALTER FUNCTION "private"."report_identity_anomalies"() OWNER TO "ainigma_function_owner";

CREATE VIEW "private"."auth_users" AS  SELECT id,
    created_at,
    deleted_at
   FROM auth.users auth_user;

CREATE INDEX assignment_bookmarks_course_profile_idx ON private.assignment_bookmarks USING btree (course_id, profile_id, assignment_id, subpart_key);

CREATE INDEX assignment_generation_artifacts_course_idx ON private.assignment_generation_artifacts USING btree (course_id, assignment_id, committed_at DESC);

CREATE INDEX assignment_generation_operations_claim_idx ON private.assignment_generation_operations USING btree (operation_kind, status, requested_at, operation_id);

CREATE INDEX assignment_generation_operations_worker_idx ON private.assignment_generation_operations USING btree (worker_host_id, status, lease_expires_at);

CREATE INDEX assignment_generations_assignment_profile_idx ON private.assignment_generations USING btree (assignment_id, profile_id, created_at DESC);

CREATE INDEX assignment_generations_course_profile_idx ON private.assignment_generations USING btree (course_id, profile_id, created_at DESC);

CREATE UNIQUE INDEX assignment_generations_current_uidx ON private.assignment_generations USING btree (profile_id, assignment_id)
  WHERE (slot = 'current'::private.assignment_generation_slot);

CREATE UNIQUE INDEX assignment_generations_pending_uidx ON private.assignment_generations USING btree (profile_id, assignment_id)
  WHERE (slot = 'pending'::private.assignment_generation_slot);

CREATE INDEX assignment_generations_pending_vm_profile_idx ON private.assignment_generations USING btree (profile_id, created_at DESC)
  WHERE ((backend = 'vm'::private.assignment_backend) AND (slot = 'pending'::private.assignment_generation_slot));

CREATE UNIQUE INDEX assignment_generations_pending_vm_profile_uidx ON private.assignment_generations USING btree (profile_id)
  WHERE ((backend = 'vm'::private.assignment_backend) AND (slot = 'pending'::private.assignment_generation_slot));

CREATE UNIQUE INDEX assignment_grading_events_award_uidx ON private.assignment_grading_events USING btree (profile_id, assignment_id, subpart_key)
  WHERE (event_kind = 'award'::private.assignment_grading_event_kind);

CREATE INDEX assignment_grading_events_course_created_idx ON private.assignment_grading_events USING btree (course_id, created_at DESC, grading_event_id DESC);

CREATE INDEX assignment_grading_events_learner_assignment_idx ON private.assignment_grading_events USING btree (profile_id, assignment_id, subpart_id, grading_event_id);

CREATE INDEX assignment_group_deadline_events_course_idx ON private.assignment_group_deadline_events USING btree (course_id, created_at DESC, id DESC);

CREATE UNIQUE INDEX assignment_group_deadline_events_idempotency_uidx ON private.assignment_group_deadline_events
  USING btree (assignment_group_id, course_id, actor_profile_id, idempotency_key);

CREATE INDEX assignment_group_deadline_events_target_idx ON private.assignment_group_deadline_events USING btree (course_id, target_profile_id, created_at DESC, id DESC);

CREATE INDEX assignment_group_extensions_profile_idx ON private.assignment_group_learner_extensions USING btree (course_id, profile_id, assignment_group_id);

CREATE INDEX assignment_groups_course_idx ON private.assignment_groups USING btree (course_id, group_key);

CREATE INDEX assignment_learner_states_course_profile_idx ON private.assignment_learner_states USING btree (course_id, profile_id, assignment_id);

CREATE INDEX assignment_submission_answers_retention_idx ON private.assignment_submission_answers USING btree (created_at, submission_id);

CREATE INDEX assignment_submissions_answer_retention_idx ON private.assignment_submissions USING btree (answer_retention_until, submission_id);

CREATE INDEX assignment_submissions_course_created_idx ON private.assignment_submissions USING btree (course_id, submitted_at DESC, submission_id DESC);

CREATE INDEX assignment_submissions_learner_assignment_idx ON private.assignment_submissions USING btree (profile_id, assignment_id, subpart_key, attempt_number DESC);

CREATE INDEX assignment_subpart_progress_course_profile_idx ON private.assignment_subpart_progress USING btree (course_id, profile_id, assignment_id, subpart_key);

CREATE INDEX assignment_verifier_peppers_active_idx ON private.assignment_verifier_peppers USING btree (status, created_at DESC);

CREATE UNIQUE INDEX assignment_verifiers_generated_uidx ON private.assignment_verifiers USING btree (generation_id, subpart_id)
  WHERE (verifier_kind = 'generated'::private.assignment_verifier_kind);

CREATE INDEX assignment_verifiers_history_idx ON private.assignment_verifiers USING btree (profile_id, assignment_id, subpart_key)
  WHERE (verifier_kind = 'generated'::private.assignment_verifier_kind);

CREATE UNIQUE INDEX assignment_verifiers_shared_uidx ON private.assignment_verifiers USING btree (assignment_version_id, subpart_id)
  WHERE (verifier_kind = 'shared'::private.assignment_verifier_kind);

CREATE INDEX assignment_verifiers_subpart_idx ON private.assignment_verifiers USING btree (assignment_version_id, subpart_key);

CREATE UNIQUE INDEX assignment_version_subparts_id_tuple_key_unique ON private.assignment_version_subparts
  USING btree (id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key);

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

CREATE INDEX assignment_vm_control_instance_idx ON private.assignment_vm_control_operations USING btree (instance_id, instance_incarnation, requested_at DESC);

CREATE UNIQUE INDEX assignment_vm_control_open_instance_uidx ON private.assignment_vm_control_operations USING btree (instance_id, instance_incarnation)
  WHERE (status = ANY (ARRAY['queued'::private.assignment_vm_control_status, 'claimed'::private.assignment_vm_control_status]));

CREATE INDEX assignment_vm_control_worker_idx ON private.assignment_vm_control_operations USING btree (worker_host_id, status, lease_expires_at);

CREATE INDEX assignment_vm_instances_generation_idx ON private.assignment_vm_instances USING btree (generation_id, created_at DESC);

CREATE UNIQUE INDEX assignment_vm_instances_open_profile_uidx ON private.assignment_vm_instances USING btree (profile_id)
  WHERE
    (state = ANY (ARRAY['provisioning'::private.assignment_vm_instance_state, 'ready'::private.assignment_vm_instance_state,
    'cleanup_pending'::private.assignment_vm_instance_state]));

CREATE UNIQUE INDEX assignment_vm_instances_provider_ref_uidx ON private.assignment_vm_instances USING btree (provider_instance_ref)
  WHERE (provider_instance_ref IS NOT NULL);

CREATE INDEX assignment_vm_instances_worker_state_idx ON private.assignment_vm_instances USING btree (worker_host_id, state, expires_at);

CREATE INDEX assignments_course_group_idx ON private.assignments USING btree (course_id, assignment_group_id, assignment_key);

CREATE INDEX assignments_definition_idx ON private.assignments USING btree (assignment_definition_id, course_id);

CREATE INDEX assignments_release_idx ON private.assignments USING btree (course_definition_release_id, course_id, assignment_key);

CREATE INDEX auth_user_links_profile_id_idx ON private.auth_user_links USING btree (profile_id);

CREATE INDEX course_access_requests_course_status_idx ON private.course_access_requests USING btree (course_id, status, requested_at);

CREATE UNIQUE INDEX course_access_requests_pending_uidx ON private.course_access_requests USING btree (course_id, requester_profile_id)
  WHERE (status = 'pending'::private.course_access_request_status);

CREATE INDEX course_definition_external_groups_group_id_idx ON private.course_definition_external_groups USING btree (external_group_id);

CREATE INDEX course_definition_releases_latest_idx ON private.course_definition_releases USING btree (course_definition_key, created_at DESC, id);

CREATE INDEX course_membership_events_course_created_idx ON private.course_membership_events USING btree (course_id, created_at DESC);

CREATE INDEX course_membership_events_profile_created_idx ON private.course_membership_events USING btree (profile_id, created_at DESC);

CREATE INDEX course_release_assignments_definition_idx ON private.course_release_assignments USING btree (assignment_definition_id, course_definition_release_id);

CREATE UNIQUE INDEX course_repository_provisioning_org_name_uidx ON private.course_repository_provisioning USING btree (external_group_id, repository_name)
  WHERE (repository_name IS NOT NULL);

CREATE UNIQUE INDEX course_repository_provisioning_repository_id_uidx ON private.course_repository_provisioning USING btree (external_repository_id)
  WHERE (external_repository_id IS NOT NULL);

CREATE UNIQUE INDEX course_repository_provisioning_work_uidx ON private.course_repository_provisioning USING btree (work_message_id);

CREATE UNIQUE INDEX course_roster_allowlist_active_uidx ON private.course_roster_allowlist
  USING btree (course_id, identifier_kind, identifier_issuer, identifier_scheme_version, normalized_identifier_value)
  WHERE (status = 'active'::private.course_roster_allowlist_status);

CREATE INDEX course_roster_allowlist_course_idx ON private.course_roster_allowlist USING btree (course_id, status);

CREATE UNIQUE INDEX external_course_access_request_uidx ON private.external_course_access USING btree (access_request_id);

CREATE UNIQUE INDEX external_course_access_work_uidx ON private.external_course_access USING btree (work_message_id);

CREATE UNIQUE INDEX external_platform_webhook_work_uidx ON private.external_platform_webhook_events USING btree (work_message_id);

CREATE UNIQUE INDEX profile_identifiers_active_external_user_uidx ON private.profile_identifiers USING btree (profile_id, issuer, scheme_version)
  WHERE ((kind = 'external_user_id'::private.profile_identifier_kind) AND (revoked_at IS NULL));

CREATE UNIQUE INDEX profile_identifiers_active_identity_uidx ON private.profile_identifiers USING btree (kind, issuer, scheme_version, normalized_value)
  WHERE (revoked_at IS NULL);

CREATE UNIQUE INDEX profile_identifiers_active_provider_fact_uidx ON private.profile_identifiers USING btree (profile_id, kind, issuer, scheme_version)
  WHERE ((kind = ANY (ARRAY['email'::private.profile_identifier_kind, 'external_user_handle'::private.profile_identifier_kind])) AND (revoked_at IS NULL));

CREATE INDEX profile_identifiers_profile_active_idx ON private.profile_identifiers USING btree (profile_id, kind, issuer, scheme_version)
  WHERE (revoked_at IS NULL);

CREATE INDEX profile_identifiers_source_auth_user_idx ON private.profile_identifiers USING btree (source_auth_user_id)
  WHERE (source_auth_user_id IS NOT NULL);

CREATE INDEX worker_assignment_support_backend_idx ON private.worker_assignment_support USING btree (assignment_backend, worker_host_id);

CREATE INDEX worker_hosts_status_idx ON private.worker_hosts USING btree (status, worker_host_id);

CREATE UNIQUE INDEX course_memberships_access_request_uidx ON public.course_memberships USING btree (created_from_access_request_id)
  WHERE (created_from_access_request_id IS NOT NULL);

CREATE INDEX course_memberships_course_role_status_idx ON public.course_memberships USING btree (course_id, ROLE, status);

CREATE UNIQUE INDEX course_memberships_one_active_owner_uidx ON public.course_memberships USING btree (course_id)
  WHERE ((ROLE = 'owner'::private.course_membership_role) AND (status = 'active'::private.course_membership_status));

CREATE INDEX course_memberships_profile_status_role_idx ON public.course_memberships USING btree (profile_id, status, ROLE, course_id);

CREATE INDEX courses_course_definition_key_idx ON public.courses USING btree (course_definition_key);

CREATE INDEX courses_course_definition_release_id_idx ON public.courses USING btree (course_definition_release_id);

CREATE INDEX courses_status_window_idx ON public.courses USING btree (status, starts_at, ends_at);

CREATE TRIGGER on_auth_identity_changed
  AFTER INSERT OR UPDATE OF provider_id, identity_data, PROVIDER ON auth.identities
  FOR EACH ROW
  EXECUTE FUNCTION private.handle_auth_identity_changed();

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION private.handle_auth_user_created();

CREATE TRIGGER assignment_bookmarks_set_updated_at
  BEFORE UPDATE ON private.assignment_bookmarks
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_bookmarks_validate_subpart
  BEFORE INSERT OR UPDATE ON private.assignment_bookmarks
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_bookmark_subpart();

CREATE TRIGGER assignment_definitions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_definitions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_operations_sync_delivery
  AFTER UPDATE OF status, lease_expires_at ON private.assignment_generation_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.sync_assignment_queue_delivery();

CREATE TRIGGER assignment_generation_outputs_immutable
  BEFORE DELETE OR UPDATE ON private.assignment_generation_outputs
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_grading_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_grading_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_group_deadline_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_group_deadline_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_group_learner_extensions_set_updated_at
  BEFORE UPDATE ON private.assignment_group_learner_extensions
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_groups_set_updated_at
  BEFORE UPDATE ON private.assignment_groups
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_learner_states_set_updated_at
  BEFORE UPDATE ON private.assignment_learner_states
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_submissions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_submissions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_subpart_progress_set_updated_at
  BEFORE UPDATE ON private.assignment_subpart_progress
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_subparts_validate_publication
  BEFORE INSERT ON private.assignment_version_subparts
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_subpart_publication();

CREATE TRIGGER assignment_version_subparts_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_version_subparts
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_versions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_versions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_controls_sync_delivery
  AFTER UPDATE OF status, lease_expires_at ON private.assignment_vm_control_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.sync_assignment_queue_delivery();

CREATE TRIGGER assignment_vm_control_operations_set_updated_at
  BEFORE UPDATE ON private.assignment_vm_control_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_vm_instances_schedule_cleanup
  AFTER UPDATE OF state ON private.assignment_vm_instances
  FOR EACH ROW
  EXECUTE FUNCTION private.schedule_assignment_vm_cleanup();

CREATE TRIGGER assignment_vm_instances_set_updated_at
  BEFORE UPDATE ON private.assignment_vm_instances
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignments_refresh_generation_locks
  AFTER UPDATE OF assignment_version_id ON private.assignments
  FOR EACH ROW
  WHEN ((old.assignment_version_id IS DISTINCT FROM new.assignment_version_id))
  EXECUTE FUNCTION private.refresh_assignment_generation_locks();

CREATE TRIGGER assignments_set_updated_at
  BEFORE UPDATE ON private.assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER course_definition_releases_reject_mutation
  BEFORE DELETE OR UPDATE ON private.course_definition_releases
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER course_membership_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.course_membership_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_releases_validate_publication
  BEFORE INSERT ON private.course_release_assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_release_publication();

CREATE TRIGGER course_release_assignments_reject_mutation
  BEFORE DELETE OR UPDATE ON private.course_release_assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER course_repository_enqueue
  AFTER INSERT OR UPDATE OF access_request_id ON private.course_repository_provisioning
  FOR EACH ROW
  EXECUTE FUNCTION private.schedule_course_repository();

CREATE TRIGGER course_repository_provisioning_set_updated_at
  BEFORE UPDATE ON private.course_repository_provisioning
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER external_invitation_enqueue
  AFTER INSERT OR UPDATE OF access_request_id ON private.external_course_access
  FOR EACH ROW
  EXECUTE FUNCTION private.schedule_external_invitation();

CREATE TRIGGER external_platform_webhook_set_updated_at
  BEFORE UPDATE ON private.external_platform_webhook_events
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER profile_identifiers_set_updated_at
  BEFORE UPDATE ON private.profile_identifiers
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER worker_hosts_set_updated_at
  BEFORE UPDATE ON private.worker_hosts
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER course_memberships_revoke_assignment_execution
  AFTER UPDATE OF ROLE, status ON public.course_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.revoke_assignment_execution();

CREATE TRIGGER courses_advance_assignment_contracts
  AFTER UPDATE OF course_definition_release_id ON public.courses
  FOR EACH ROW
  EXECUTE FUNCTION private.advance_offering_assignment_contracts();

CREATE TRIGGER courses_set_updated_at
  BEFORE UPDATE ON public.courses
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER profiles_set_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE POLICY "assignment_bookmarks_function_access" ON "private"."assignment_bookmarks"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_definitions_function_access" ON "private"."assignment_definitions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_generation_artifacts_function_access" ON "private"."assignment_generation_artifacts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_generation_operations_function_access" ON "private"."assignment_generation_operations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_generation_outputs_function_access" ON "private"."assignment_generation_outputs"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_generations_function_access" ON "private"."assignment_generations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_grading_events_function_access" ON "private"."assignment_grading_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_group_deadline_events_function_access" ON "private"."assignment_group_deadline_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_group_learner_extensions_function_access" ON "private"."assignment_group_learner_extensions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_groups_function_access" ON "private"."assignment_groups"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_learner_states_function_access" ON "private"."assignment_learner_states"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_request_limits_function_access" ON "private"."assignment_request_limits"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_submission_answers_function_access" ON "private"."assignment_submission_answers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_submissions_function_access" ON "private"."assignment_submissions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_subpart_progress_function_access" ON "private"."assignment_subpart_progress"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_verifier_peppers_function_access" ON "private"."assignment_verifier_peppers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_verifiers_function_access" ON "private"."assignment_verifiers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_version_subparts_function_access" ON "private"."assignment_version_subparts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_versions_function_access" ON "private"."assignment_versions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_vm_capacity_function_access" ON "private"."assignment_vm_capacity"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_vm_control_operations_function_access" ON "private"."assignment_vm_control_operations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_vm_instances_function_access" ON "private"."assignment_vm_instances"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignments_function_access" ON "private"."assignments"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_access_requests_function_access" ON "private"."course_access_requests"
  FOR ALL
  TO "ainigma_function_owner", "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_release_assignments_function_access" ON "private"."course_release_assignments"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_repository_provisioning_function_access" ON "private"."course_repository_provisioning"
  FOR ALL
  TO "ainigma_function_owner", "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_roster_allowlist_function_access" ON "private"."course_roster_allowlist"
  FOR ALL
  TO "ainigma_function_owner", "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "external_course_access_function_access" ON "private"."external_course_access"
  FOR ALL
  TO "ainigma_function_owner", "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "external_platform_webhook_function_access" ON "private"."external_platform_webhook_events"
  FOR ALL
  TO "ainigma_function_owner", "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "worker_assignment_support_function_access" ON "private"."worker_assignment_support"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "worker_hosts_function_access" ON "private"."worker_hosts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_memberships_function_owner_access" ON "public"."course_memberships"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_memberships_select_authorized" ON "public"."course_memberships"
  FOR SELECT
  TO "authenticated"
  USING
    (((profile_id = ( SELECT private.current_profile_id() AS current_profile_id)) OR ( SELECT private.has_course_role(course_memberships.course_id,
    ARRAY['owner'::private.course_membership_role, 'instructor'::private.course_membership_role]) AS has_course_role)));

CREATE POLICY "courses_function_owner_access" ON "public"."courses"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "courses_select_enrolled" ON "public"."courses"
  FOR SELECT
  TO "authenticated"
  USING
    ((((status = 'published'::private.course_offering_status) AND ( SELECT private.has_course_role(courses.id, ARRAY['owner'::private.course_membership_role,
    'instructor'::private.course_membership_role,
    'learner'::private.course_membership_role]) AS has_course_role)) OR
    ((status = 'draft'::private.course_offering_status) AND ( SELECT private.has_course_role(courses.id, ARRAY['owner'::private.course_membership_role,
    'instructor'::private.course_membership_role]) AS has_course_role))));

CREATE POLICY "courses_select_external_provisioning" ON "public"."courses"
  FOR SELECT
  TO "ainigma_external_provisioning_worker"
  USING ((EXISTS ( SELECT 1
   FROM private.course_definition_external_groups organization
  WHERE (organization.course_definition_key = courses.course_definition_key))));

CREATE POLICY "profiles_function_owner_access" ON "public"."profiles"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "profiles_select_authorized" ON "public"."profiles"
  FOR SELECT
  TO "authenticated"
  USING (( SELECT private.can_view_profile(profiles.id) AS can_view_profile));

CREATE POLICY "profiles_update_own_display_name" ON "public"."profiles"
  FOR UPDATE
  TO "authenticated"
  USING ((id = ( SELECT private.current_profile_id() AS current_profile_id)))
  WITH CHECK ((id = ( SELECT private.current_profile_id() AS current_profile_id)));

COMMENT ON COLUMN "private"."course_definition_external_groups"."email_domain_enforced" IS 'Whether email invitation targets must match the configured domain suffixes.';

COMMENT ON COLUMN "private"."course_definition_external_groups"."external_group_handle" IS 'Current provider group handle for diagnostics and display; external_group_id is authoritative.';

COMMENT ON COLUMN "private"."course_definition_external_groups"."external_group_id" IS 'Stable provider group ID used for external membership verification when configured; the handle is only a display snapshot.';

COMMENT ON COLUMN "private"."course_definition_external_groups"."invitation_retention_days" IS 'How long an unaccepted provider invitation remains locally recoverable.';

COMMENT ON COLUMN "private"."course_definition_external_groups"."provider_issuer" IS 'Trusted identity namespace used to select verified profile facts for this provider target.';

COMMENT ON COLUMN "private"."course_definition_external_groups"."provider_kind" IS 'Opaque provider adapter key used to route external membership and repository operations.';

COMMENT ON COLUMN "private"."course_definition_external_groups"."repository_template_name" IS 'Provider repository name of the public template used for student repositories.';

COMMENT ON COLUMN "private"."course_definition_external_groups"."repository_template_owner" IS 'Provider owner of the public repository template; it may differ from the access group.';

COMMENT ON COLUMN "private"."course_definition_releases"."artifact_ref" IS 'Immutable deployable artifact reference resolved by the compiler and deployment system.';

COMMENT ON COLUMN "private"."course_repository_provisioning"."external_repository_id" IS 'Stable provider repository ID; used instead of the mutable repository name for reconciliation.';

COMMENT ON COLUMN "private"."course_repository_provisioning"."repository_name" IS 'Deterministic offering-specific repository name, normally submissions-<offering_key>-<user_handle>.';

COMMENT ON COLUMN "private"."course_repository_provisioning"."repository_template_name" IS 'Snapshot of the public repository template name used for this job.';

COMMENT ON COLUMN "private"."course_repository_provisioning"."repository_template_owner" IS 'Snapshot of the public repository template owner used for this job; it may differ from the target group.';

COMMENT ON COLUMN "private"."external_course_access"."external_invitation_id" IS 'Provider invitation ID for the current invitation attempt; acceptance must match this ID.';

COMMENT ON COLUMN "private"."external_course_access"."external_user_handle" IS 'Current provider login or handle cached from verified membership (e.g. GitHub username). It may change and is not an identity key.';

COMMENT ON COLUMN "private"."external_course_access"."external_user_id" IS 'Stable external provider account ID. It is bound after the invitation is accepted and is the identity key thereafter.';

COMMENT ON COLUMN "private"."external_platform_webhook_events"."payload" IS 'Parsed signed provider payload retained for audit and future event-specific handling; the worker re-fetches authoritative state.';

COMMENT ON COLUMN "public"."courses"."course_definition_key" IS 'Immutable key of the reusable Git-authored course definition rendered for this offering.';

COMMENT ON COLUMN "public"."courses"."course_definition_release_id" IS 'Exact compiler release currently rendered for this offering; ended offerings stop advancing.';

COMMENT ON COLUMN "public"."courses"."membership_verification" IS 'Post-approval course membership gate: external_membership requires the configured provider group; approval_only relies on first-party identity and request approval.';

COMMENT ON COLUMN "public"."courses"."offering_key" IS 'Globally unique immutable key for one term, cohort, or operational course space.';

COMMENT ON EXTENSION "pg_cron" IS 'Job scheduler for PostgreSQL';

COMMENT ON EXTENSION "pgmq" IS 'A lightweight message queue. Like AWS SQS and RSMQ but on Postgres.';

COMMENT ON FUNCTION "private"."assignment_generation_vm_prerequisites_complete"(uuid) IS 'Check that a pending VM generation has committed artifact provenance and every verifier.';

COMMENT ON FUNCTION "private"."assignment_version_satisfies_range"(private.assignment_semver, private.assignment_semver_range) IS 'Evaluate the supported worker SemVer range against one exact assignment version.';

COMMENT ON FUNCTION "private"."claim_assignment_artifact_build"(uuid, uuid, integer) IS 'Claim a queued artifact build using the session-bound builder host and process lease.';

COMMENT ON FUNCTION "private"."claim_assignment_vm_cleanup"(uuid, uuid, integer) IS 'Claim one cleanup event on the worker that owns the resource.';

COMMENT ON FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) IS 'Claim or recover one fenced, idempotent VM provision operation.';

COMMENT ON FUNCTION "private"."complete_assignment_artifact_build"(uuid, uuid, text, text) IS 'Commit artifact provenance and promote only complete artifact generations; VM candidates remain pending.';

COMMENT ON FUNCTION "private"."complete_assignment_vm_cleanup"(uuid, uuid, uuid, uuid) IS 'Commit idempotent VM destruction; an already-missing VM is a worker success.';

COMMENT ON FUNCTION "private"."complete_assignment_vm_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) IS 'Commit one verified VM readiness event and a non-secret connection descriptor.';

COMMENT ON FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer) IS 'Set bounded VM fleet capacity, provisioning timeout, and execution lifetime.';

COMMENT ON FUNCTION "private"."current_worker_host_id"() IS 'Resolve worker authority from session_user; caller-supplied host IDs are not accepted.';

COMMENT ON FUNCTION "private"."emit_assignment_vm_cleanup"(uuid, integer) IS 'Create or release exactly one PGMQ cleanup delivery for one control operation.';

COMMENT ON FUNCTION "private"."enqueue_assignment_generation_operation"(uuid) IS 'Create one durable artifact-build operation and enqueue a versioned PGMQ envelope for a pending non-static generation.';

COMMENT ON FUNCTION "private"."enqueue_assignment_operation"(uuid, private.assignment_generation_operation_kind) IS 'Create one durable generation operation and enqueue its derived capability-specific PGMQ envelope.';

COMMENT ON FUNCTION "private"."ensure_assignment_vm_cleanup"(uuid, integer) IS 'Persist one idempotent automatic cleanup control and its delayed PGMQ delivery.';

COMMENT ON FUNCTION "private"."fail_assignment_artifact_build"(uuid, uuid, text) IS 'Fence and fail one claimed artifact build while preserving any current generation.';

COMMENT ON FUNCTION "private"."fail_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) IS 'Record a terminal provisioning failure; a later event trigger queues cleanup.';

COMMENT ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) IS 'Publisher-only idempotent publication of release assignments into one offering.';

COMMENT ON FUNCTION "private"."purge_assignment_submission_answers"(integer) IS 'Bounded maintenance purge of raw/normalized answer payloads; immutable grading evidence survives.';

COMMENT ON FUNCTION "private"."register_assignment_verifier_pepper"(uuid) IS 'Register an opaque Vault secret reference without exposing Vault access to callers.';

COMMENT ON FUNCTION "private"."register_generated_assignment_verifier"(uuid, uuid, text, text, uuid) IS 'Store only a Vault-backed HMAC digest for one claimed generated-answer subpart.';

COMMENT ON FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) IS 'Publisher-only shared verifier registration with Vault-backed HMAC self-test.';

COMMENT ON FUNCTION "private"."renew_assignment_artifact_build"(uuid, uuid, integer) IS 'Renew an active artifact-build lease without accepting a caller-supplied host identity.';

COMMENT ON FUNCTION "private"."renew_assignment_vm_cleanup"(uuid, uuid, integer) IS 'Renew a running cleanup operation lease; this is not VM health reporting.';

COMMENT ON FUNCTION "private"."renew_assignment_vm_provision"(uuid, uuid, integer) IS 'Renew an active provisioning lease; this is not VM health reporting.';

COMMENT ON FUNCTION "private"."schedule_assignment_vm_cleanup"() IS 'Schedule expiry cleanup or immediately release cleanup after an explicit event.';

COMMENT ON FUNCTION "private"."unique_active_profile_identifier"(uuid, private.profile_identifier_kind, text) IS 'Returns one active profile identifier only when the requested provider fact is unambiguous.';

COMMENT ON FUNCTION "private"."validate_assignment_bookmark_subpart"() IS 'Defensive trigger validation preventing answer subparts from being stored as bookmarks.';

COMMENT ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp with time zone, text, text, uuid) IS 'Owner/instructor-only audited deadline extension; caller identity is derived from Auth.';

COMMENT ON FUNCTION "public"."get_my_assignment_generation"(uuid) IS 'Return only the authenticated learner current/pending generation summary.';

COMMENT ON FUNCTION "public"."get_my_assignment_instance"(uuid) IS 'Return one authorized VM record and a non-secret connection descriptor.';

COMMENT ON FUNCTION "public"."get_my_assignment_progress"(text, text) IS 'Return current learner subpart completion, points, bookmark state, deadline, and generation-lock summary.';

COMMENT ON FUNCTION "public"."get_my_course_progress"(text) IS 'Return current offering totals, repricing stable completed subparts using published points without rewriting award history.';

COMMENT ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) IS 'Owner/instructor offering-scoped progress review with an event-id keyset cursor; no answer or verifier material.';

COMMENT ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'Owner/instructor offering-scoped submission verdict review with a timestamp/UUID keyset cursor; no answer payload.';

COMMENT ON FUNCTION "public"."list_my_assignment_instances"(text, text) IS 'List learner-owned VM records and their non-secret connection descriptors.';

COMMENT ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) IS 'Learner-owned generation request with exact-version, deadline, lock, and idempotency enforcement.';

COMMENT ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) IS 'Persist a replacement generation and an immediate cleanup event.';

COMMENT ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) IS 'Persist an immediate stop event and release any scheduled cleanup delivery.';

COMMENT ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) IS 'Set one authenticated learner bookmark without affecting grading or generation locks.';

COMMENT ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) IS 'Learner-only current-generation submission with Vault-backed HMAC verification, durable attempts, and atomic award/progress updates.';

COMMENT ON TABLE "private"."assignment_bookmarks" IS 'Learner-controlled completion projection restricted to bookmark subparts; it does not affect grades or generation locks.';

COMMENT ON TABLE "private"."assignment_definitions" IS 'Stable authored assignment identities within a reusable course definition.';

COMMENT ON TABLE "private"."assignment_generation_artifacts" IS 'Private artifact provenance committed before artifact generations are promoted or VM provisioning is admitted.';

COMMENT ON TABLE "private"."assignment_generation_operations" IS 'Fenced generation work operations; PGMQ delivery does not grant authority by itself.';

COMMENT ON TABLE "private"."assignment_generations" IS 'Durable learner generation history pinned to one exact offering release and assignment version.';

COMMENT ON TABLE "private"."assignment_grading_events" IS 'Append-only successful verification and point-award evidence; it contains no submitted or expected answer.';

COMMENT ON TABLE "private"."assignment_group_deadline_events" IS 'Append-only audit evidence for global and learner-specific deadline extensions.';

COMMENT ON TABLE "private"."assignment_group_learner_extensions" IS 'Current learner-specific deadline extensions constrained to the same offering membership.';

COMMENT ON TABLE "private"."assignment_groups" IS 'Offering-specific assignment groups and their shared submission deadlines.';

COMMENT ON TABLE "private"."assignment_learner_states" IS 'One serialized learner-assignment state row; generation requests, promotion, and grading lock this row.';

COMMENT ON TABLE "private"."assignment_submission_answers" IS 'Separately retained raw/normalized answer payloads subject to bounded cleanup.';

COMMENT ON TABLE "private"."assignment_submissions" IS 'Immutable non-answer verdict and context evidence with durable idempotency and keyed fingerprint.';

COMMENT ON TABLE "private"."assignment_subpart_progress" IS 'Current projection of first successful verification for each learner assignment subpart.';

COMMENT ON TABLE "private"."assignment_verifier_peppers" IS 'Opaque references to Vault secrets; plaintext pepper values never enter the application schema.';

COMMENT ON TABLE "private"."assignment_verifiers" IS 'HMAC verifier material scoped to one shared version/subpart or one generated learner generation.';

COMMENT ON TABLE "private"."assignment_version_subparts" IS 'Immutable version-scoped interaction and scoring contracts.';

COMMENT ON TABLE "private"."assignment_versions" IS 'Immutable exact-SemVer assignment contracts. A version is not a content digest.';

COMMENT ON TABLE "private"."assignment_vm_capacity" IS 'Operator-managed VM capacity, provisioning timeout, and bounded lifetime.';

COMMENT ON TABLE "private"."assignment_vm_control_operations" IS 'Durable stop/restart requests and fenced cleanup outcomes.';

COMMENT ON TABLE "private"."assignment_vm_instances" IS 'Fenced VM reservations; ready means verified during provisioning only.';

COMMENT ON TABLE "private"."assignments" IS 'Stable offering assignment identities with current release/version pointers; evidence is independently pinned.';

COMMENT ON TABLE "private"."course_definition_external_email_domains" IS 'Allowed email domain suffixes for invitations to a course definition.';

COMMENT ON TABLE "private"."course_definition_external_groups" IS 'The trusted external provider group configured for each reusable course definition.';

COMMENT ON TABLE "private"."course_definition_releases" IS 'Immutable Ainigma compiler outputs for reusable course definitions.';

COMMENT ON TABLE "private"."course_release_assignments" IS 'Exact assignment-version mappings included in one compiler release.';

COMMENT ON TABLE "private"."course_repository_provisioning" IS 'Durable idempotent outbox for one external submissions repository per offering and profile.';

COMMENT ON TABLE "private"."external_platform_webhook_events" IS 'Durable, deduplicated provider webhook inbox; payloads are hints and never direct authorization.';

COMMENT ON TABLE "private"."worker_hosts" IS 'Operator-managed bindings between worker hosts and dedicated database login roles.';

COMMENT ON TABLE "public"."courses" IS 'Operational course offerings. Titles, navigation, and authored content remain in Git.';

COMMENT ON TABLE "public"."profiles" IS 'Provider-neutral application identities. Authorization claims remain private.';

GRANT USAGE ON TYPE "private"."assignment_answer_byte_limit" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_capability" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_group_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_idempotency_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_semver" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_semver_range" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_subpart_key" TO "postgres";

GRANT USAGE ON TYPE "private"."course_definition_key" TO "postgres";

GRANT USAGE ON TYPE "private"."course_roster_identifier_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."external_provider_group_handle" TO "postgres";

GRANT USAGE ON TYPE "private"."external_provider_issuer" TO "postgres";

GRANT USAGE ON TYPE "private"."external_provider_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."external_provider_opaque_id" TO "postgres";

GRANT USAGE ON TYPE "private"."external_webhook_action" TO "postgres";

GRANT USAGE ON TYPE "private"."external_webhook_delivery_id" TO "postgres";

GRANT USAGE ON TYPE "private"."external_webhook_event_name" TO "postgres";

GRANT USAGE ON TYPE "private"."nonnegative_integer" TO "postgres";

GRANT USAGE ON TYPE "private"."normalized_identifier_value" TO "postgres";

GRANT USAGE ON TYPE "private"."positive_integer" TO "postgres";

GRANT USAGE ON TYPE "private"."repository_template_name" TO "postgres";

GRANT USAGE ON TYPE "private"."repository_template_owner" TO "postgres";

REVOKE ALL ON FUNCTION "private"."activate_course_membership_from_request"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."activate_course_membership_from_request"(uuid, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."add_course_membership"(uuid, uuid, private.course_membership_role, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."add_course_membership"(uuid, uuid, private.course_membership_role, uuid, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."advance_offering_assignment_contracts"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."advance_open_course_offerings_to_release"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."advance_open_course_offerings_to_release"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."assignment_generation_vm_prerequisites_complete"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_hmac_digest"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_progress_status"(integer, integer, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_queue_delivery"(text, uuid, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."assignment_queue_delivery"(text, uuid, text, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."assignment_required_answers_complete"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_submission_fingerprint"(uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_version_satisfies_range"(private.assignment_semver, private.assignment_semver_range) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_vm_control_result"(uuid, uuid) FROM PUBLIC;

REVOKE ALL
  ON FUNCTION "private"."branch_course_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.course_membership_verification)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."branch_course_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.course_membership_verification)
  TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."can_view_profile"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_view_profile"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."cancel_assignment_vm_generation"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."claim_assignment_artifact_build"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_assignment_artifact_build"(uuid, uuid, integer) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."claim_assignment_vm_cleanup"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_assignment_vm_cleanup"(uuid, uuid, integer) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_assignment_vm_provision"(uuid, uuid, integer) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer) TO "ainigma_artifact_builder", "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."complete_assignment_artifact_build"(uuid, uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_assignment_artifact_build"(uuid, uuid, text, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."complete_assignment_vm_cleanup"(uuid, uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_assignment_vm_cleanup"(uuid, uuid, uuid, uuid) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."complete_assignment_vm_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_assignment_vm_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."complete_course_repository_provisioning"(uuid, uuid, uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_course_repository_provisioning"(uuid, uuid, uuid, text, text, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."complete_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, uuid) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."complete_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, uuid)
  TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."configure_assignment_vm_capacity"(integer, integer, integer, integer, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."confirm_external_course_access"(uuid, uuid, text, text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."confirm_external_course_access"(uuid, uuid, text, text, text, text, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."consume_assignment_request_limit"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_profile_id"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."current_profile_id"() TO "authenticated";

REVOKE ALL ON FUNCTION "private"."current_worker_host_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_assignment_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_assignment_group_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."emit_assignment_vm_cleanup"(uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enqueue_assignment_generation_operation"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enqueue_assignment_operation"(uuid, private.assignment_generation_operation_kind) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enqueue_course_repository_provisioning"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."enqueue_course_repository_provisioning"(uuid, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."ensure_assignment_vm_cleanup"(uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."ensure_auth_user_profile"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."ensure_auth_user_profile"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."fail_assignment_artifact_build"(uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."fail_assignment_artifact_build"(uuid, uuid, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."fail_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."fail_assignment_vm_provision"(uuid, uuid, uuid, uuid, text) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."get_assignment_work_input"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."get_assignment_work_input"(uuid, uuid) TO "ainigma_artifact_builder", "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."handle_auth_identity_changed"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."handle_auth_user_created"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."has_course_role"(uuid, private.course_membership_role[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."has_course_role"(uuid, private.course_membership_role[]) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."jsonb_matches_object_shape"(jsonb, jsonb, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."list_external_course_access_to_reconcile"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."list_external_course_access_to_reconcile"() TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."lock_assignment_execution"(uuid, uuid, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_work"(text, bigint, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."lock_work"(text, bigint, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."normalize_assignment_answer"(private.assignment_normalizer, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."parse_assignment_subpart_input"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_course_release_assignments"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_course_release_assignments"(uuid, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."purge_assignment_submission_answers"(integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."purge_assignment_submission_answers"(integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) TO "ainigma_maintenance", "postgres";

REVOKE ALL ON FUNCTION "private"."read_work"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."read_work"(text, jsonb) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."reconcile_auth_identities"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reconcile_auth_identities"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."reconcile_auth_users"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reconcile_auth_users"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_course_repository_provisioning_failure"(uuid, uuid, uuid, text, boolean) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."record_course_repository_provisioning_failure"(uuid, uuid, uuid, text, boolean)
  TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_external_course_access_check_failure"(uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."record_external_course_access_check_failure"(uuid, uuid, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_external_course_access_invitation"(uuid, uuid, private.external_invitation_method, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."record_external_course_access_invitation"(uuid, uuid, private.external_invitation_method, text, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_external_course_access_membership_absence"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."record_external_course_access_membership_absence"(uuid, uuid) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_external_course_access_status"(uuid, uuid, private.external_course_access_state, text) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."record_external_course_access_status"(uuid, uuid, private.external_course_access_state, text)
  TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."refresh_assignment_generation_locks"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_assignment_definition"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_definition"(text, text) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_assignment_generation_output"(uuid, uuid, text, text, text, text, bigint, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_generation_output"(uuid, uuid, text, text, text, text, bigint, jsonb) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_assignment_verifier_pepper"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_verifier_pepper"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, private.assignment_capability[], jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, private.assignment_capability[], jsonb, text) TO "ainigma_publisher";

REVOKE ALL
  ON FUNCTION
    "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
    integer)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION
    "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
    integer)
  TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_course_definition_release"(text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_course_definition_release"(text, text, text, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_generated_assignment_verifier"(uuid, uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_generated_assignment_verifier"(uuid, uuid, text, text, uuid) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."reject_mutation"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reject_mutation"() TO "postgres";

REVOKE ALL ON FUNCTION "private"."renew_assignment_artifact_build"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_assignment_artifact_build"(uuid, uuid, integer) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."renew_assignment_vm_cleanup"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_assignment_vm_cleanup"(uuid, uuid, integer) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."renew_assignment_vm_provision"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_assignment_vm_provision"(uuid, uuid, integer) TO "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."report_identity_anomalies"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."report_identity_anomalies"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."request_auth_user_id"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."request_auth_user_id"() TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."revoke_assignment_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_assignment_vm_cleanup"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_course_repository"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_external_invitation"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."send_work"(text, jsonb, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."send_work"(text, jsonb, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."set_updated_at"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."set_updated_at"() TO "postgres";

REVOKE ALL ON FUNCTION "private"."start_external_course_access"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."start_worker_process"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."start_worker_process"(uuid) TO "ainigma_artifact_builder", "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."sync_assignment_queue_delivery"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."sync_auth_identity"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."sync_auth_identity"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."transfer_course_ownership"(uuid, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."transfer_course_ownership"(uuid, uuid, uuid, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."transition_course_membership"(uuid, uuid, private.course_membership_role, private.course_membership_status, uuid, text) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."transition_course_membership"(uuid, uuid, private.course_membership_role, private.course_membership_status, uuid, text)
  TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."unique_active_profile_identifier"(uuid, private.profile_identifier_kind, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."upsert_verified_identifier"(uuid, private.profile_identifier_kind, text, integer, text, timestamp WITH time zone, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_assignment_capabilities"(private.assignment_capability[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_assignment_labels"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_assignment_semver_range"(text) FROM PUBLIC;

REVOKE ALL
  ON FUNCTION "private"."valid_assignment_subpart_contract"(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer)
  FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_bookmark_subpart"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_release_publication"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_subpart_publication"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_supports_assignment_version"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_generation"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_generation"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_generation"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_generation"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_instance"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_instance"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_instance"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_instance"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_outputs"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_outputs"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_outputs"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_outputs"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_course_repository"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_course_repository"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_repository"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_repository"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_profile"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_profile"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_profile"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_profile"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_available_courses"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_available_courses"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_available_courses"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_available_courses"() TO "anon", "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_access_requests"(text, private.course_access_request_status, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_roster"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_roster"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_roster"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_roster"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_assignment_instances"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_assignment_instances"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_instances"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_instances"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_course_access_requests"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_course_access_requests"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_course_access_requests"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_course_access_requests"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_courses"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_courses"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_courses"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_courses"() TO "authenticated";

REVOKE ALL
  ON FUNCTION
    "public"."receive_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name,
    private.external_webhook_action, jsonb)
  FROM PUBLIC;

REVOKE ALL
  ON FUNCTION
    "public"."receive_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name,
    private.external_webhook_action, jsonb)
  FROM "ainigma_function_owner";

GRANT EXECUTE
  ON FUNCTION
    "public"."receive_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name,
    private.external_webhook_action, jsonb)
  TO "ainigma_function_owner";

GRANT EXECUTE
  ON FUNCTION
    "public"."receive_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name,
    private.external_webhook_action, jsonb)
  TO "service_role";

REVOKE ALL ON FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."reject_course_access_requests"(text, uuid[], text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_course_access"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_course_access"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_course_access"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_course_access"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_my_course_repository"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_my_course_repository"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_my_course_repository"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_my_course_repository"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."update_my_profile"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."update_my_profile"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."update_my_profile"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."update_my_profile"(text) TO "authenticated";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_artifact_builder";

GRANT USAGE ON SCHEMA "private" TO "ainigma_artifact_builder";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_external_provisioning_worker";

GRANT USAGE ON SCHEMA "private" TO "ainigma_external_provisioning_worker";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_maintenance";

GRANT USAGE ON SCHEMA "private" TO "ainigma_maintenance";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_publisher";

GRANT USAGE ON SCHEMA "private" TO "ainigma_publisher";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_vm_worker";

GRANT USAGE ON SCHEMA "private" TO "ainigma_vm_worker";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_bookmarks" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_bookmarks" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_definitions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_definitions" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_generation_artifacts" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_generation_artifacts" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_generation_operations" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_generation_operations" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_generation_outputs" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_generation_outputs" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_generations" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_generations" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_grading_events" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_grading_events" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_group_deadline_events" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_group_deadline_events" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_group_learner_extensions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_group_learner_extensions" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_groups" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_groups" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_learner_states" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_learner_states" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_request_limits" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_request_limits" TO "postgres";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."assignment_submission_answers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_submission_answers" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_submissions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_submissions" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_subpart_progress" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_subpart_progress" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_verifier_peppers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_verifier_peppers" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_verifiers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_verifiers" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_version_subparts" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_version_subparts" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_versions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_versions" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_vm_capacity" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_vm_capacity" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_vm_control_operations" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_vm_control_operations" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_vm_instances" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_vm_instances" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignments" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignments" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."auth_user_links" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."auth_user_links" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."course_access_requests" TO "ainigma_function_owner", "ainigma_maintenance";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_access_requests" TO "postgres";

GRANT SELECT ("course_definition_key") ON TABLE "private"."course_definition_external_email_domains" TO "ainigma_external_provisioning_worker";

GRANT SELECT ("domain_suffix") ON TABLE "private"."course_definition_external_email_domains" TO "ainigma_external_provisioning_worker";

GRANT SELECT ON TABLE "private"."course_definition_external_email_domains" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_definition_external_email_domains" TO "postgres";

GRANT SELECT ("course_definition_key") ON TABLE "private"."course_definition_external_groups" TO "ainigma_external_provisioning_worker";

GRANT SELECT ("email_domain_enforced") ON TABLE "private"."course_definition_external_groups" TO "ainigma_external_provisioning_worker";

GRANT SELECT ON TABLE "private"."course_definition_external_groups" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_definition_external_groups" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."course_definition_releases" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_definition_releases" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."course_membership_events" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_membership_events" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."course_release_assignments" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_release_assignments" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."course_repository_provisioning" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_repository_provisioning" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."course_roster_allowlist" TO "ainigma_function_owner", "ainigma_maintenance";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_roster_allowlist" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."external_course_access" TO "ainigma_function_owner", "ainigma_maintenance";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."external_course_access" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."external_platform_webhook_events" TO "ainigma_function_owner", "ainigma_maintenance";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."external_platform_webhook_events" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."profile_identifiers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."profile_identifiers" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_assignment_support" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."worker_assignment_support" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_hosts" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."worker_hosts" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."course_memberships" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "public"."course_memberships" TO "postgres";

GRANT SELECT ("course_definition_key") ON TABLE "public"."courses" TO "ainigma_external_provisioning_worker";

GRANT SELECT ("id") ON TABLE "public"."courses" TO "ainigma_external_provisioning_worker";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."courses" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "public"."courses" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."profiles" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "public"."profiles" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_availability" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_backend" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_operation_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_operation_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_slot" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_grading_event_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_normalizer" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_progress_source" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_progress_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_submission_verdict" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_subpart_input" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_subpart_type" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_verifier_algorithm" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_verifier_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_verifier_pepper_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_vm_control_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_vm_control_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_vm_instance_state" TO "postgres";

GRANT USAGE ON TYPE "private"."course_access_decision_source" TO "postgres";

GRANT USAGE ON TYPE "private"."course_access_request_status" TO "postgres";

GRANT USAGE ON TYPE "private"."course_enrollment_mode" TO "postgres";

GRANT USAGE ON TYPE "private"."course_membership_event_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."course_membership_role" TO "postgres";

GRANT USAGE ON TYPE "private"."course_membership_status" TO "postgres";

GRANT USAGE ON TYPE "private"."course_membership_verification" TO "postgres";

GRANT USAGE ON TYPE "private"."course_offering_status" TO "postgres";

GRANT USAGE ON TYPE "private"."course_roster_allowlist_status" TO "postgres";

GRANT USAGE ON TYPE "private"."external_course_access_state" TO "postgres";

GRANT USAGE ON TYPE "private"."external_invitation_method" TO "postgres";

GRANT USAGE ON TYPE "private"."external_platform_webhook_state" TO "postgres";

GRANT USAGE ON TYPE "private"."profile_identifier_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."repository_provisioning_state" TO "postgres";

GRANT USAGE ON TYPE "private"."worker_host_status" TO "postgres";

GRANT USAGE ON TYPE "private"."worker_kind" TO "postgres";

GRANT SELECT ON TABLE "private"."auth_identities" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."auth_identities" TO "postgres";

GRANT SELECT ON TABLE "private"."auth_users" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."auth_users" TO "postgres";

SELECT cron.schedule_in_database('purge-external-platform-webhooks', '0 3 * * *', 'select private.purge_external_platform_webhook_events()', 'postgres', NULL, true);

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_contract_check"
    CHECK (private.valid_assignment_subpart_contract(subpart_type, (points)::integer, normalizer, verifier_kind, (max_answer_bytes)::integer));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_capabilities_check" CHECK (private.valid_assignment_capabilities(required_capabilities));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_labels_check" CHECK (private.valid_assignment_labels(required_labels));

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_capabilities_check" CHECK (private.valid_assignment_capabilities(capabilities));

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_labels_check" CHECK (private.valid_assignment_labels(labels));

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_range_check" CHECK (private.valid_assignment_semver_range((assignment_version_range)::text));
