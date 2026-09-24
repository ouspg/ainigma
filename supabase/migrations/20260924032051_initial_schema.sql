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
  "object_ref"       text,
  "object_digest"    text,
  "size_bytes"       bigint,
  "instruction_data" jsonb,
  CONSTRAINT "assignment_generation_outputs_generation_id_output_key_key" UNIQUE (generation_id, output_key),
  CONSTRAINT "assignment_generation_outputs_output_key_check" CHECK ((output_key ~ '^[a-z][a-z0-9_-]{0,63}$'::text)),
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
  "credit_numerator"             numeric                  NOT NULL,
  "credit_denominator"           numeric                  NOT NULL,
  "points_awarded_numerator"     numeric                  NOT NULL,
  "points_awarded_denominator"   numeric                  NOT NULL,
  "reviewer_profile_id"          uuid,
  "review_completed"             boolean,
  "feedback"                     text,
  "reason"                       text,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_grading_events_feedback_check"
    CHECK (((feedback IS NULL) OR ((btrim(feedback) <> ''::text) AND (char_length(feedback) <= 10000) AND (octet_length(feedback) <= 65536)))),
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

CREATE TABLE "private"."assignment_ingress_accounting" (
  "profile_id"             uuid                     NOT NULL,
  "assignment_id"          uuid                     NOT NULL,
  "bucket_tokens"          numeric                  NOT NULL,
  "bucket_updated_at"      timestamp with time zone NOT NULL,
  "last_violation_at"      timestamp with time zone,
  "restriction_started_at" timestamp with time zone,
  "restriction_until"      timestamp with time zone,
  "updated_at"             timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_ingress_accounting_bucket_check" CHECK ((bucket_tokens >= (0)::numeric)),
  CONSTRAINT "assignment_ingress_accounting_pkey" PRIMARY KEY (profile_id, assignment_id),
  CONSTRAINT "assignment_ingress_accounting_restriction_check" CHECK ((((restriction_started_at IS NULL) AND (restriction_until IS NULL)) OR ((restriction_started_at IS
    NOT NULL) AND (restriction_until IS NOT NULL) AND (restriction_until > restriction_started_at))))
);

ALTER TABLE "private"."assignment_ingress_accounting"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_ingress_accounting"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_ingress_policies" (
  "assignment_id"    uuid                     NOT NULL,
  "enabled"          boolean                  NOT NULL,
  "max_input_bytes"  bigint                   NOT NULL,
  "max_output_bytes" bigint                   NOT NULL,
  "published_at"     timestamp with time zone NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE "private"."assignment_ingress_policies"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_ingress_policies"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_instance_capacity" (
  "capacity_key" boolean                  NOT NULL DEFAULT true,
  "updated_at"   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_instance_capacity_pkey" PRIMARY KEY (capacity_key),
  CONSTRAINT "assignment_instance_capacity_singleton_check" CHECK (capacity_key)
);

ALTER TABLE "private"."assignment_instance_capacity"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_instance_capacity"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_instance_control_operations" (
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
  CONSTRAINT "assignment_instance_control_operations_pkey" PRIMARY KEY (control_operation_id),
  CONSTRAINT "assignment_instance_control_reason_check"
    CHECK (((terminal_reason IS NULL) OR ((terminal_reason = btrim(terminal_reason)) AND ((char_length(terminal_reason) >= 1) AND (char_length(terminal_reason) <= 2000)))))
);

ALTER TABLE "private"."assignment_instance_control_operations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_instance_control_operations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_instances" (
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
  CONSTRAINT "assignment_instances_connection_check"
    CHECK
    ((((connection_protocol IS NULL) AND (connection_host IS NULL) AND (connection_port IS NULL)) OR ((connection_protocol = btrim(connection_protocol)) AND
    ((char_length(connection_protocol) >= 1) AND (char_length(connection_protocol) <= 32)) AND (connection_protocol ~ '^[A-Za-z][A-Za-z0-9+.-]*$'::text) AND
    (connection_host = btrim(connection_host)) AND ((char_length(connection_host) >= 1) AND (char_length(connection_host) <= 255)) AND
    (connection_host !~ '[[:cntrl:][:space:]]'::text) AND ((connection_port >= 1) AND (connection_port <= 65535))))),
  CONSTRAINT "assignment_instances_expiry_check" CHECK (((provisioning_deadline_at > authorized_at) AND (expires_at > authorized_at))),
  CONSTRAINT "assignment_instances_failure_reason_check"
    CHECK (((failure_reason IS NULL) OR ((failure_reason = btrim(failure_reason)) AND ((char_length(failure_reason) >= 1) AND (char_length(failure_reason) <= 2000))))),
  CONSTRAINT "assignment_instances_generation_unique" UNIQUE (generation_id),
  CONSTRAINT "assignment_instances_identity_unique" UNIQUE (instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id),
  CONSTRAINT "assignment_instances_pkey" PRIMARY KEY (instance_id),
  CONSTRAINT "assignment_instances_provider_ref_check"
    CHECK
    (((provider_instance_ref IS NULL) OR ((provider_instance_ref = btrim(provider_instance_ref)) AND ((char_length(provider_instance_ref) >= 1) AND
    (char_length(provider_instance_ref) <= 255)) AND (provider_instance_ref !~ '[[:cntrl:]]'::text))))
);

ALTER TABLE "private"."assignment_instances"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_instances"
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
  "credit_awarded_numerator"     numeric                  NOT NULL DEFAULT 0,
  "credit_awarded_denominator"   numeric                  NOT NULL DEFAULT 1,
  "points_awarded_numerator"     numeric                  NOT NULL DEFAULT 0,
  "points_awarded_denominator"   numeric                  NOT NULL DEFAULT 1,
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
  "credit_numerator"             numeric                  NOT NULL,
  "credit_denominator"           numeric                  NOT NULL,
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
  CONSTRAINT "assignment_versions_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignment_versions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_versions"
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

ALTER TABLE "private"."auth_user_links"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."auth_user_links"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."challenge_ingress_sessions" (
  "session_id"                 uuid                     NOT NULL,
  "profile_id"                 uuid                     NOT NULL,
  "assignment_id"              uuid                     NOT NULL,
  "course_id"                  uuid                     NOT NULL,
  "instance_id"                uuid                     NOT NULL,
  "instance_incarnation"       uuid                     NOT NULL,
  "generation_id"              uuid                     NOT NULL,
  "service_name"               text                     NOT NULL DEFAULT 'main'::text,
  "ingress_host_id"            uuid                     NOT NULL,
  "ingress_process_generation" uuid                     NOT NULL,
  "worker_host_id"             uuid                     NOT NULL,
  "worker_process_generation"  uuid,
  "endpoint_id"                uuid                     NOT NULL,
  "endpoint_generation"        uuid                     NOT NULL,
  "admitted_at"                timestamp with time zone NOT NULL,
  "activated_at"               timestamp with time zone,
  "hard_deadline_at"           timestamp with time zone NOT NULL,
  "max_input_bytes"            bigint                   NOT NULL,
  "max_output_bytes"           bigint                   NOT NULL,
  "ingress_lease_expires_at"   timestamp with time zone NOT NULL,
  "worker_lease_expires_at"    timestamp with time zone,
  "ingress_closed_at"          timestamp with time zone,
  "worker_closed_at"           timestamp with time zone,
  "ingress_input_bytes"        bigint                   NOT NULL DEFAULT 0,
  "ingress_output_bytes"       bigint                   NOT NULL DEFAULT 0,
  "worker_input_bytes"         bigint                   NOT NULL DEFAULT 0,
  "worker_output_bytes"        bigint                   NOT NULL DEFAULT 0,
  "outcome"                    text,
  "close_reason"               text,
  "closed_at"                  timestamp with time zone,
  "updated_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "challenge_ingress_sessions_limits_check"
    CHECK
    (((max_input_bytes > 0) AND (max_output_bytes > 0) AND ((ingress_input_bytes >= 0) AND (ingress_input_bytes <= max_input_bytes)) AND ((ingress_output_bytes >= 0) AND
    (ingress_output_bytes <= max_output_bytes)) AND ((worker_input_bytes >= 0) AND (worker_input_bytes <= max_input_bytes)) AND
    ((worker_output_bytes >= 0) AND (worker_output_bytes <= max_output_bytes)))),
  CONSTRAINT "challenge_ingress_sessions_pkey" PRIMARY KEY (session_id),
  CONSTRAINT "challenge_ingress_sessions_reason_check"
    CHECK
    ((((outcome IS NULL) OR ((outcome = btrim(outcome)) AND ((char_length(outcome) >= 1) AND (char_length(outcome) <= 64)))) AND ((close_reason IS NULL) OR ((close_reason =
    btrim(close_reason)) AND ((char_length(close_reason) >= 1) AND (char_length(close_reason) <= 255)))))),
  CONSTRAINT "challenge_ingress_sessions_service_check" CHECK ((service_name = 'main'::text))
);

ALTER TABLE "private"."challenge_ingress_sessions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."challenge_ingress_sessions"
  FORCE ROW LEVEL SECURITY;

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

CREATE TABLE "private"."course_announcements" (
  "id"               uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_id"        uuid                     NOT NULL,
  "announcement_key" text                     NOT NULL,
  "title"            text                     NOT NULL,
  "published_at"     timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "created_at"       timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_announcements_course_key_unique" UNIQUE (course_id, announcement_key),
  CONSTRAINT "course_announcements_key_check" CHECK ((announcement_key ~ '^[a-z][a-z0-9-]{2,127}$'::text)),
  CONSTRAINT "course_announcements_pkey" PRIMARY KEY (id),
  CONSTRAINT "course_announcements_title_check" CHECK (((title = btrim(title)) AND ((char_length(title) >= 1) AND (char_length(title) <= 240)) AND (title !~ '[[:cntrl:]]'::text)))
);

ALTER TABLE "private"."course_announcements"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_announcements"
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

ALTER TABLE "private"."course_definition_external_email_domains"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_definition_external_email_domains"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."course_definition_external_groups" (
  "course_definition_key"     text                     NOT NULL,
  "provider_kind"             text                     NOT NULL,
  "email_domain_enforced"     boolean                  NOT NULL DEFAULT true,
  "invitation_retention_days" integer                  NOT NULL DEFAULT 7,
  "created_at"                timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_definition_external_grou_invitation_retention_days_check" CHECK (((invitation_retention_days >= 1) AND (invitation_retention_days <= 365))),
  CONSTRAINT "course_definition_external_groups_pkey" PRIMARY KEY (course_definition_key)
);

ALTER TABLE "private"."course_definition_external_groups"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_definition_external_groups"
  FORCE ROW LEVEL SECURITY;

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
  CONSTRAINT "course_definition_releases_id_definition_key_unique" UNIQUE (id, course_definition_key),
  CONSTRAINT "course_definition_releases_pkey" PRIMARY KEY (id),
  CONSTRAINT "course_definition_releases_source_commit_sha_check" CHECK ((source_commit_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'::text))
);

ALTER TABLE "private"."course_definition_releases"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_definition_releases"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."course_membership_events" (
  "id"               bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "course_id"        uuid                     NOT NULL,
  "profile_id"       uuid                     NOT NULL,
  "actor_profile_id" uuid,
  "reason"           text                     NOT NULL,
  "created_at"       timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_membership_events_activity_target_key" UNIQUE (id, profile_id, course_id),
  CONSTRAINT "course_membership_events_pkey" PRIMARY KEY (id),
  CONSTRAINT "course_membership_events_reason_check" CHECK (((reason = btrim(reason)) AND ((char_length(reason) >= 1) AND (char_length(reason) <= 2000))))
);

ALTER TABLE "private"."course_membership_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_membership_events"
  FORCE ROW LEVEL SECURITY;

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

CREATE TABLE "private"."ingress_allowed_worker_endpoints" (
  "ingress_host_id" uuid                     NOT NULL,
  "endpoint_id"     uuid                     NOT NULL,
  "created_at"      timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "ingress_allowed_worker_endpoints_pkey" PRIMARY KEY (ingress_host_id, endpoint_id)
);

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."ingress_hosts" (
  "ingress_host_id"            uuid                     NOT NULL,
  "database_login_role"        name                     NOT NULL,
  "expected_peer_uid"          bigint                   NOT NULL,
  "host_label"                 text                     NOT NULL,
  "current_process_generation" uuid,
  "last_seen_at"               timestamp with time zone,
  "created_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "ingress_hosts_database_login_role_key" UNIQUE (database_login_role),
  CONSTRAINT "ingress_hosts_label_check" CHECK (((host_label = btrim(host_label)) AND ((char_length(host_label) >= 1) AND (char_length(host_label) <= 128)))),
  CONSTRAINT "ingress_hosts_peer_uid_check" CHECK (((expected_peer_uid >= 0) AND (expected_peer_uid <= '4294967295'::bigint))),
  CONSTRAINT "ingress_hosts_pkey" PRIMARY KEY (ingress_host_id),
  CONSTRAINT "ingress_hosts_role_name_check"
    CHECK
    ((((database_login_role)::text = btrim((database_login_role)::text)) AND ((database_login_role)::text !~ '[[:space:]]'::text) AND ((char_length((database_login_role)::text) >=
    1) AND (char_length((database_login_role)::text) <= 63))))
);

ALTER TABLE "private"."ingress_hosts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."ingress_hosts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."learner_activity_events" (
  "event_id"                   bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "profile_id"                 uuid                     NOT NULL,
  "assignment_id"              uuid,
  "course_id"                  uuid                     NOT NULL,
  "generation_id"              uuid,
  "repository_profile_id"      uuid,
  "occurred_at"                timestamp with time zone NOT NULL,
  "created_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "course_membership_event_id" bigint,
  CONSTRAINT "learner_activity_events_course_membership_event_key" UNIQUE (course_membership_event_id),
  CONSTRAINT "learner_activity_events_generation_key" UNIQUE (generation_id),
  CONSTRAINT "learner_activity_events_pkey" PRIMARY KEY (event_id),
  CONSTRAINT "learner_activity_events_profile_event_key" UNIQUE (profile_id, event_id),
  CONSTRAINT "learner_activity_events_time_check" CHECK ((created_at >= occurred_at))
);

ALTER TABLE "private"."learner_activity_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."learner_activity_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."learner_activity_inbox_states" (
  "profile_id"               uuid                     NOT NULL,
  "cleared_through_event_id" bigint                   NOT NULL,
  "created_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "learner_activity_inbox_states_pkey" PRIMARY KEY (profile_id)
);

ALTER TABLE "private"."learner_activity_inbox_states"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."learner_activity_inbox_states"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."learner_challenge_credentials" (
  "profile_id"   uuid                     NOT NULL,
  "token"        text                     NOT NULL,
  "token_digest" bytea                    NOT NULL,
  "revoked_at"   timestamp with time zone,
  "created_at"   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "rotated_at"   timestamp with time zone,
  "updated_at"   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "learner_challenge_credentials_digest_check" CHECK ((octet_length(token_digest) = 32)),
  CONSTRAINT "learner_challenge_credentials_pkey" PRIMARY KEY (profile_id),
  CONSTRAINT "learner_challenge_credentials_token_check" CHECK (((char_length(token) = 48) AND (token ~ '^ain1_[A-Za-z0-9_-]{43}$'::text))),
  CONSTRAINT "learner_challenge_credentials_token_digest_key" UNIQUE (token_digest)
);

ALTER TABLE "private"."learner_challenge_credentials"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."learner_challenge_credentials"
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

ALTER TABLE "private"."profile_identifiers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."profile_identifiers"
  FORCE ROW LEVEL SECURITY;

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
  "course_id"                  uuid,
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

CREATE TABLE "private"."worker_ingress_endpoints" (
  "endpoint_id"          uuid                     NOT NULL,
  "worker_host_id"       uuid                     NOT NULL,
  "endpoint_generation"  uuid                     NOT NULL,
  "enabled"              boolean                  NOT NULL DEFAULT false,
  "unix_socket_path"     text,
  "expected_peer_uid"    bigint,
  "remote_host"          text,
  "remote_port"          integer,
  "remote_peer_identity" text,
  "created_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "worker_ingress_endpoints_pkey" PRIMARY KEY (endpoint_id),
  CONSTRAINT "worker_ingress_endpoints_worker_generation_unique" UNIQUE (worker_host_id, endpoint_generation)
);

ALTER TABLE "private"."worker_ingress_endpoints"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_ingress_endpoints"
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
  "course_definition_release_id" uuid,
  "code"                         text                     NOT NULL,
  "starts_at"                    timestamp with time zone,
  "ends_at"                      timestamp with time zone,
  "external_url"                 text,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "courses_code_check" CHECK (((code = btrim(code)) AND ((char_length(code) >= 1) AND (char_length(code) <= 32)))),
  CONSTRAINT "courses_definition_offering_unique" UNIQUE (course_definition_key, offering_key),
  CONSTRAINT "courses_external_url_check" CHECK (((external_url IS NULL) OR ((char_length(external_url) <= 2048) AND (external_url ~ '^https?://'::text)))),
  CONSTRAINT "courses_id_definition_key_unique" UNIQUE (id, course_definition_key),
  CONSTRAINT "courses_offering_key_check" CHECK ((offering_key ~ '^[a-z][a-z0-9-]{2,127}$'::text)),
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

CREATE DOMAIN "private"."assignment_download_media_type" AS text CONSTRAINT "assignment_download_media_type_check"
  CHECK
    (((VALUE = btrim(VALUE)) AND ((octet_length(VALUE) >= 3) AND (octet_length(VALUE) <= 255)) AND (VALUE ~
    '^[A-Za-z0-9][A-Za-z0-9!#$%&''*+.^_`|~-]*/[A-Za-z0-9][A-Za-z0-9!#$%&''*+.^_`|~-]*$'::text)));

ALTER TABLE "private"."assignment_generation_outputs"
  ADD COLUMN "media_type" private.assignment_download_media_type;

CREATE DOMAIN "private"."assignment_download_name" AS text CONSTRAINT "assignment_download_name_check"
  CHECK
    (((VALUE = btrim(VALUE)) AND ((octet_length(VALUE) >= 1) AND (octet_length(VALUE) <= 255)) AND (VALUE <> ALL (ARRAY['.'::text, '..'::text])) AND (POSITION(('/'::text) IN
    (VALUE)) = 0) AND (POSITION((chr(92)) IN (VALUE)) = 0) AND (VALUE !~ '[[:cntrl:]]'::text)));

ALTER TABLE "private"."assignment_generation_outputs"
  ADD COLUMN "download_name" private.assignment_download_name;

CREATE DOMAIN "private"."assignment_group_key" AS text CONSTRAINT "assignment_group_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{1,63}$'::text)));

ALTER TABLE "private"."assignment_groups"
  ADD COLUMN "group_key" private.assignment_group_key NOT NULL;

CREATE DOMAIN "private"."assignment_idempotency_key" AS text CONSTRAINT "assignment_idempotency_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 8) AND (char_length(VALUE) <= 128)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."assignment_generations"
  ADD COLUMN "request_idempotency_key" private.assignment_idempotency_key NOT NULL;

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "idempotency_key" private.assignment_idempotency_key;

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD COLUMN "idempotency_key" private.assignment_idempotency_key NOT NULL;

ALTER TABLE "private"."assignment_instance_control_operations"
  ADD COLUMN "request_idempotency_key" private.assignment_idempotency_key NOT NULL;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "idempotency_key" private.assignment_idempotency_key NOT NULL;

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

CREATE DOMAIN "private"."assignment_weight" AS integer CONSTRAINT "assignment_weight_check"
  CHECK (((VALUE >= 0) AND (VALUE <= 1000000)));

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "weight" private.assignment_weight NOT NULL DEFAULT 0;

CREATE DOMAIN "private"."course_definition_key" AS text CONSTRAINT "course_definition_key_check"
  CHECK ((VALUE ~ '^[a-z][a-z0-9-]{2,63}$'::text));

CREATE DOMAIN "private"."exact_fraction_denominator" AS integer CONSTRAINT "exact_fraction_denominator_check"
  CHECK (((VALUE >= 1) AND (VALUE <= 1000000000)));

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "points_denominator" private.exact_fraction_denominator NOT NULL;

CREATE DOMAIN "private"."exact_fraction_numerator" AS integer CONSTRAINT "exact_fraction_numerator_check"
  CHECK (((VALUE >= 0) AND (VALUE <= 1000000000)));

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "points_numerator" private.exact_fraction_numerator NOT NULL;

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

ALTER TABLE "private"."assignment_ingress_accounting"
  ADD COLUMN "strikes" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."assignment_instance_control_operations"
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

ALTER TABLE "private"."assignment_ingress_accounting"
  ADD COLUMN "applied_revision" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "revision" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "max_concurrent_sessions" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "refill_tokens" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "refill_period_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "bucket_capacity" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "rolling_hour_limit" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "session_duration_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "idle_timeout_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "cooldown_initial_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "cooldown_second_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "cooldown_max_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD COLUMN "strike_decay_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignment_instance_capacity"
  ADD COLUMN "global_resource_limit" private.positive_integer NOT NULL DEFAULT 20;

ALTER TABLE "private"."assignment_instance_capacity"
  ADD COLUMN "max_concurrent_provisioning" private.positive_integer NOT NULL DEFAULT 2;

ALTER TABLE "private"."assignment_instance_capacity"
  ADD COLUMN "provisioning_timeout_seconds" private.positive_integer NOT NULL DEFAULT 120;

ALTER TABLE "private"."assignment_instance_capacity"
  ADD COLUMN "max_lifetime_seconds" private.positive_integer NOT NULL DEFAULT 2700;

ALTER TABLE "private"."assignment_instance_capacity"
  ADD COLUMN "max_absolute_lifetime_seconds" private.positive_integer NOT NULL DEFAULT 7200;

ALTER TABLE "private"."assignment_instances"
  ADD COLUMN "resource_units" private.positive_integer NOT NULL DEFAULT 1;

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "attempt_number" private.positive_integer NOT NULL;

ALTER TABLE "private"."assignments"
  ADD COLUMN "ingress_policy_revision" private.positive_integer;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD COLUMN "credential_generation" private.positive_integer NOT NULL;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD COLUMN "policy_revision" private.positive_integer NOT NULL;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD COLUMN "idle_timeout_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."course_roster_allowlist"
  ADD COLUMN "identifier_scheme_version" private.positive_integer NOT NULL;

ALTER TABLE "private"."learner_challenge_credentials"
  ADD COLUMN "generation" private.positive_integer NOT NULL DEFAULT 1;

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
  'instance'
);

ALTER TABLE "private"."assignment_generations"
  ADD COLUMN "backend" private.assignment_backend NOT NULL;

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "backend" private.assignment_backend NOT NULL;

ALTER TABLE "private"."worker_assignment_support"
  ADD COLUMN "assignment_backend" private.assignment_backend NOT NULL;

CREATE TYPE "private"."assignment_completion_source" AS ENUM (
  'bookmark',
  'verification',
  'manual_review'
);

CREATE TYPE "private"."assignment_generation_operation_kind" AS ENUM (
  'build_assignment_artifact',
  'provision_instance'
);

ALTER TABLE "private"."assignment_generation_artifacts"
  ADD COLUMN "operation_kind" private.assignment_generation_operation_kind NOT NULL DEFAULT 'build_assignment_artifact'::private.assignment_generation_operation_kind;

ALTER TABLE "private"."assignment_generation_operations"
  ADD COLUMN "operation_kind" private.assignment_generation_operation_kind NOT NULL;

ALTER TABLE "private"."assignment_generation_outputs"
  ADD COLUMN "operation_kind" private.assignment_generation_operation_kind NOT NULL DEFAULT 'build_assignment_artifact'::private.assignment_generation_operation_kind;

ALTER TABLE "private"."assignment_instances"
  ADD COLUMN "operation_kind" private.assignment_generation_operation_kind NOT NULL DEFAULT 'provision_instance'::private.assignment_generation_operation_kind;

CREATE TYPE "private"."assignment_generation_operation_status" AS ENUM (
  'queued',
  'claimed',
  'completed',
  'failed',
  'cancelled'
);

ALTER TABLE "private"."assignment_generation_operations"
  ADD COLUMN "status" private.assignment_generation_operation_status NOT NULL DEFAULT 'queued'::private.assignment_generation_operation_status;

CREATE TYPE "private"."assignment_generation_output_kind" AS ENUM (
  'download',
  'instruction_data'
);

ALTER TABLE "private"."assignment_generation_outputs"
  ADD COLUMN "output_kind" private.assignment_generation_output_kind NOT NULL;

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
  'restore',
  'review'
);

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "event_kind" private.assignment_grading_event_kind NOT NULL DEFAULT 'award'::private.assignment_grading_event_kind;

CREATE TYPE "private"."assignment_grading_mode" AS ENUM (
  'automatic',
  'manual'
);

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "grading_mode" private.assignment_grading_mode NOT NULL DEFAULT 'automatic'::private.assignment_grading_mode;

CREATE TYPE "private"."assignment_instance_control_kind" AS ENUM (
  'stop',
  'restart'
);

ALTER TABLE "private"."assignment_instance_control_operations"
  ADD COLUMN "control_kind" private.assignment_instance_control_kind NOT NULL;

CREATE TYPE "private"."assignment_instance_control_status" AS ENUM (
  'queued',
  'claimed',
  'completed',
  'cancelled'
);

ALTER TABLE "private"."assignment_instance_control_operations"
  ADD COLUMN "status" private.assignment_instance_control_status NOT NULL DEFAULT 'queued'::private.assignment_instance_control_status;

CREATE TYPE "private"."assignment_instance_state" AS ENUM (
  'provisioning',
  'ready',
  'cleanup_pending',
  'stopped'
);

ALTER TABLE "private"."assignment_instances"
  ADD COLUMN "state" private.assignment_instance_state NOT NULL;

CREATE TYPE "private"."assignment_normalizer" AS ENUM (
  'exact-v1',
  'trim-v1'
);

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "normalizer" private.assignment_normalizer;

CREATE TYPE "private"."assignment_progress_source" AS ENUM (
  'verification',
  'manual_review'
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
  'verifier_error',
  'submitted_for_review'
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
  "weight"           private.assignment_weight,
  "is_required"      boolean,
  "grading_mode"     private.assignment_grading_mode,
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

CREATE TYPE "private"."challenge_ingress_session_state" AS ENUM (
  'reserved',
  'active',
  'closing',
  'closed'
);

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD COLUMN "state" private.challenge_ingress_session_state NOT NULL DEFAULT 'reserved'::private.challenge_ingress_session_state;

CREATE TYPE "private"."course_access_authorization_status" AS ENUM (
  'preauthorized',
  'not_preauthorized',
  'unverified'
);

CREATE TYPE "private"."course_access_decision_source" AS ENUM (
  'owner',
  'allowlist'
);

ALTER TABLE "private"."course_access_requests"
  ADD COLUMN "decision_source" private.course_access_decision_source NOT NULL DEFAULT 'owner'::private.course_access_decision_source;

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

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "reviewer_role" private.course_membership_role;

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

CREATE TYPE "private"."exact_fraction_input" AS (
  "numerator"   private.exact_fraction_numerator,
  "denominator" private.exact_fraction_denominator
);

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

CREATE TYPE "private"."ingress_host_status" AS ENUM (
  'active',
  'draining',
  'disabled'
);

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "status" private.ingress_host_status NOT NULL DEFAULT 'active'::private.ingress_host_status;

CREATE TYPE "private"."ingress_transport_kind" AS ENUM (
  'local_unix',
  'remote_mtls'
);

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "transport" private.ingress_transport_kind NOT NULL;

CREATE TYPE "private"."learner_activity_kind" AS ENUM (
  'artifact_ready',
  'instance_ready',
  'repository_ready',
  'course_access_granted',
  'assignment_completed'
);

ALTER TABLE "private"."learner_activity_events"
  ADD COLUMN "event_kind" private.learner_activity_kind NOT NULL;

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

CREATE TYPE "private"."rational_value" AS (
  "numerator"   numeric,
  "denominator" numeric
);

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
  'instance_worker'
);

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "worker_kind" private.worker_kind NOT NULL;

CREATE TYPE "public"."assignment_workspace_state" AS ENUM (
  'not_started',
  'building',
  'waiting_for_capacity',
  'provisioning',
  'ready',
  'stopping',
  'stopped',
  'failed'
);

CREATE TYPE "public"."course_access_request_status" AS ENUM (
  'pending',
  'approved',
  'rejected',
  'cancelled'
);

ALTER TABLE "private"."course_access_requests"
  ADD COLUMN "status" public.course_access_request_status NOT NULL DEFAULT 'pending'::public.course_access_request_status;

CREATE TYPE "public"."course_enrollment_mode" AS ENUM (
  'approval_required',
  'allowlist_auto',
  'closed'
);

ALTER TABLE "public"."courses"
  ADD COLUMN "enrollment_mode" public.course_enrollment_mode NOT NULL DEFAULT 'approval_required'::public.course_enrollment_mode;

CREATE TYPE "public"."course_roster_identifier_kind" AS ENUM (
  'email',
  'external_user_id',
  'student_identifier'
);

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
    raise null_value_not_allowed using message = 'access_request_id_required';
  end if;

  if p_reason is null or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000 then
    raise invalid_parameter_value using message = 'invalid_course_membership_reason';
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
    raise no_data_found using message = 'access_request_not_found';
  end if;

  if v_request.status <> 'approved' then
    raise object_not_in_prerequisite_state using message = 'course_access_not_approved';
  end if;

  if v_request.requested_role <> 'learner' then
    raise invalid_parameter_value using message = 'requested_role_not_supported';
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
      raise object_not_in_prerequisite_state using message = 'course_owner_transfer_required';
    end if;
    raise invalid_parameter_value using message = 'invalid_course_membership_role';
  end if;

  perform 1 from public.courses as course where course.id = p_course_id for update;
  if not found then
    raise no_data_found using message = 'course_not_found';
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
    raise insufficient_privilege using message = 'course_membership_admin_required';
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

CREATE OR REPLACE FUNCTION private.add_rational (
  p_state       private.rational_value,
  p_numerator   numeric,
  p_denominator numeric
)
  RETURNS private.rational_value
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
  select private.reduce_rational(
    (p_state).numerator * p_denominator
      + p_numerator * (p_state).denominator,
    (p_state).denominator * p_denominator
  );
$function$;

ALTER FUNCTION "private"."add_rational"(private.rational_value, numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.admit_challenge_connection (
  p_token_digest       bytea,
  p_session_id         uuid,
  p_process_generation uuid
)
  RETURNS TABLE (
    admitted             boolean,
    result_code          text,
    retry_at             timestamp with time zone,
    session_id           uuid,
    endpoint_id          uuid,
    endpoint_generation  uuid,
    unix_socket_path     text,
    expected_peer_uid    bigint,
    hard_deadline_at     timestamp with time zone,
    idle_timeout_seconds integer,
    max_input_bytes      bigint,
    max_output_bytes     bigint,
    policy_revision      integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz;
  v_ingress private.ingress_hosts%rowtype;
  v_credential private.learner_challenge_credentials%rowtype;
  v_instance private.assignment_instances%rowtype;
  v_assignment private.assignments%rowtype;
  v_policy private.assignment_ingress_policies%rowtype;
  v_endpoint private.worker_ingress_endpoints%rowtype;
  v_account private.assignment_ingress_accounting%rowtype;
  v_old_policy private.assignment_ingress_policies%rowtype;
  v_existing private.challenge_ingress_sessions%rowtype;
  v_active_count bigint;
  v_hour_count bigint;
  v_hour_retry timestamptz;
  v_rate_retry timestamptz;
  v_cooldown_seconds integer;
  v_elapsed_seconds numeric;
  v_deadline timestamptz;
begin
  if p_token_digest is null or octet_length(p_token_digest) <> 32
    or p_session_id is null or p_process_generation is null
  then
    raise sqlstate 'PT400' using message = 'invalid_challenge_admission_request';
  end if;

  select host.* into v_ingress
  from private.ingress_hosts as host
  where host.ingress_host_id = private.current_ingress_host_id();
  if not found or v_ingress.status <> 'active' then
    raise sqlstate 'PT403' using message = 'ingress_host_not_active';
  end if;
  if v_ingress.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'ingress_process_fenced';
  end if;

  -- These first reads discover the course lock. They establish no authority;
  -- every value is re-read after the course row is locked.
  select credential.* into v_credential
  from private.learner_challenge_credentials as credential
  where credential.token_digest = p_token_digest
    and credential.revoked_at is null;
  if not found then
    return query select false, 'invalid_ticket'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;
  select instance.* into v_instance
  from private.assignment_instances as instance
  where instance.profile_id = v_credential.profile_id
    and instance.state = 'ready';
  if not found then
    return query select false, 'backend_unavailable'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;

  perform 1 from public.courses as course
  where course.id = v_instance.course_id for update;
  v_now := clock_timestamp();
  select credential.* into v_credential
  from private.learner_challenge_credentials as credential
  where credential.profile_id = v_credential.profile_id
    and credential.token_digest = p_token_digest
    and credential.revoked_at is null
  for update;
  if not found then
    return query select false, 'invalid_ticket'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;
  select instance.* into v_instance
  from private.assignment_instances as instance
  where instance.profile_id = v_credential.profile_id
    and instance.state = 'ready'
  for update;
  if not found or v_instance.expires_at <= v_now then
    return query select false, 'backend_unavailable'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;

  select assignment.* into strict v_assignment
  from private.assignments as assignment
  where assignment.id = v_instance.assignment_id
    and assignment.course_id = v_instance.course_id
  for update;
  if not private.challenge_execution_eligible(
    v_credential.profile_id, v_assignment.id, v_assignment.course_id, v_now
  ) then
    return query select false, 'access_closed'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;
  select policy.* into v_policy
  from private.assignment_ingress_policies as policy
  where policy.assignment_id = v_assignment.id
    and policy.revision = v_assignment.ingress_policy_revision;
  if not found or not v_policy.enabled then
    return query select false, 'challenge_disabled'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;

  -- A routable local endpoint is required before accounting is touched.
  select endpoint.* into v_endpoint
  from private.worker_ingress_endpoints as endpoint
  join private.ingress_allowed_worker_endpoints as allowed
    on allowed.endpoint_id = endpoint.endpoint_id
   and allowed.ingress_host_id = v_ingress.ingress_host_id
  join private.worker_hosts as worker
    on worker.worker_host_id = endpoint.worker_host_id
  where endpoint.worker_host_id = v_instance.worker_host_id
    and endpoint.enabled
    and endpoint.transport = 'local_unix'
    and worker.worker_kind = 'instance_worker'
    and worker.status = 'active'
    and worker.course_id = v_instance.course_id;
  if not found then
    return query select false, 'route_unavailable'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
    return;
  end if;

  select session.* into v_existing
  from private.challenge_ingress_sessions as session
  where session.session_id = p_session_id
  for update;
  if found then
    if v_existing.profile_id <> v_credential.profile_id
      or v_existing.credential_generation <> v_credential.generation
      or v_existing.ingress_host_id <> v_ingress.ingress_host_id
      or v_existing.ingress_process_generation <> p_process_generation
    then
      return query select false, 'connection_id_conflict'::text, null::timestamptz,
        null::uuid, null::uuid, null::uuid, null::text, null::bigint,
        null::timestamptz, null::integer, null::bigint, null::bigint, null::integer;
      return;
    end if;
    return query select v_existing.state in ('reserved', 'active'),
      case when v_existing.state in ('reserved', 'active') then 'admitted' else 'session_closed' end,
      null::timestamptz, v_existing.session_id, v_existing.endpoint_id,
      v_existing.endpoint_generation, v_endpoint.unix_socket_path, v_endpoint.expected_peer_uid,
      v_existing.hard_deadline_at, v_existing.idle_timeout_seconds::integer,
      v_existing.max_input_bytes, v_existing.max_output_bytes,
      v_existing.policy_revision::integer;
    return;
  end if;

  perform private.reap_challenge_ingress_sessions(
    v_credential.profile_id, v_assignment.id, v_now
  );
  insert into private.assignment_ingress_accounting (
    profile_id, assignment_id, applied_revision, bucket_tokens, bucket_updated_at
  ) values (
    v_credential.profile_id, v_assignment.id, v_policy.revision,
    v_policy.bucket_capacity, v_now
  ) on conflict (profile_id, assignment_id) do nothing;
  select accounting.* into strict v_account
  from private.assignment_ingress_accounting as accounting
  where accounting.profile_id = v_credential.profile_id
    and accounting.assignment_id = v_assignment.id
  for update;

  select policy.* into strict v_old_policy
  from private.assignment_ingress_policies as policy
  where policy.assignment_id = v_account.assignment_id
    and policy.revision = v_account.applied_revision;
  v_elapsed_seconds := greatest(
    0::numeric,
    extract(epoch from v_now - v_account.bucket_updated_at)
  );
  v_account.bucket_tokens := least(
    v_old_policy.bucket_capacity::numeric,
    v_account.bucket_tokens
      + (v_elapsed_seconds * v_old_policy.refill_tokens::numeric
        / v_old_policy.refill_period_seconds::numeric)
  );
  -- A larger new capacity never manufactures credit; a smaller one clamps it.
  v_account.bucket_tokens := least(v_account.bucket_tokens, v_policy.bucket_capacity::numeric);
  v_account.bucket_updated_at := v_now;
  v_account.applied_revision := v_policy.revision;

  if v_account.restriction_until is not null and v_account.restriction_until > v_now then
    update private.assignment_ingress_accounting as accounting
    set bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        applied_revision = v_account.applied_revision
    where accounting.profile_id = v_account.profile_id
      and accounting.assignment_id = v_account.assignment_id;
    return query select false, 'admission_restricted'::text, v_account.restriction_until,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  select count(*) into v_active_count
  from private.challenge_ingress_sessions as session
  where session.profile_id = v_credential.profile_id
    and session.assignment_id = v_assignment.id
    and session.state in ('reserved', 'active', 'closing')
    and not (
      (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= v_now)
      and (
        session.worker_closed_at is not null
        or session.worker_lease_expires_at is null
        or session.worker_lease_expires_at <= v_now
      )
    );
  if v_active_count >= v_policy.max_concurrent_sessions then
    update private.assignment_ingress_accounting as accounting
    set bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        applied_revision = v_account.applied_revision
    where accounting.profile_id = v_account.profile_id
      and accounting.assignment_id = v_account.assignment_id;
    return query select false, 'session_limit'::text, null::timestamptz,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  select count(*), min(session.admitted_at) + interval '1 hour'
  into v_hour_count, v_hour_retry
  from private.challenge_ingress_sessions as session
  where session.profile_id = v_credential.profile_id
    and session.assignment_id = v_assignment.id
    and session.admitted_at > v_now - interval '1 hour';

  if v_account.bucket_tokens < 1 or v_hour_count >= v_policy.rolling_hour_limit then
    if v_account.last_violation_at is null
      or v_account.last_violation_at + pg_catalog.make_interval(secs => v_policy.strike_decay_seconds) <= v_now
    then
      v_account.strikes := 0;
    end if;
    v_account.strikes := v_account.strikes + 1;
    v_cooldown_seconds := case
      when v_account.strikes = 1 then v_policy.cooldown_initial_seconds
      when v_account.strikes = 2 then v_policy.cooldown_second_seconds
      else v_policy.cooldown_max_seconds
    end;
    if v_account.bucket_tokens < 1 then
      v_rate_retry := v_now + pg_catalog.make_interval(
        secs => ceil(
          (1 - v_account.bucket_tokens)
          * v_policy.refill_period_seconds::numeric
          / v_policy.refill_tokens::numeric
        )::integer
      );
    end if;
    v_account.restriction_started_at := v_now;
    v_account.restriction_until := greatest(
      v_now + pg_catalog.make_interval(secs => v_cooldown_seconds),
      coalesce(v_rate_retry, v_now),
      case when v_hour_count >= v_policy.rolling_hour_limit then v_hour_retry else v_now end
    );
    v_account.last_violation_at := v_now;
    update private.assignment_ingress_accounting as accounting
    set applied_revision = v_account.applied_revision,
        bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        strikes = v_account.strikes,
        last_violation_at = v_account.last_violation_at,
        restriction_started_at = v_account.restriction_started_at,
        restriction_until = v_account.restriction_until
    where accounting.profile_id = v_account.profile_id
      and accounting.assignment_id = v_account.assignment_id;
    return query select false, 'admission_restricted'::text, v_account.restriction_until,
      null::uuid, null::uuid, null::uuid, null::text, null::bigint,
      null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
    return;
  end if;

  v_account.bucket_tokens := v_account.bucket_tokens - 1;
  update private.assignment_ingress_accounting as accounting
  set applied_revision = v_account.applied_revision,
      bucket_tokens = v_account.bucket_tokens,
      bucket_updated_at = v_account.bucket_updated_at,
      restriction_started_at = null,
      restriction_until = null
  where accounting.profile_id = v_account.profile_id
    and accounting.assignment_id = v_account.assignment_id;

  v_deadline := least(
    v_now + pg_catalog.make_interval(secs => v_policy.session_duration_seconds),
    v_instance.expires_at,
    private.effective_assignment_deadline(v_assignment.id, v_assignment.course_id, v_credential.profile_id)
  );
  insert into private.challenge_ingress_sessions (
    session_id, profile_id, assignment_id, course_id, credential_generation,
    instance_id, instance_incarnation, generation_id, ingress_host_id, ingress_process_generation,
    worker_host_id, endpoint_id, endpoint_generation, policy_revision,
    admitted_at, hard_deadline_at, idle_timeout_seconds,
    max_input_bytes, max_output_bytes, ingress_lease_expires_at
  ) values (
    p_session_id, v_credential.profile_id, v_assignment.id, v_assignment.course_id,
    v_credential.generation, v_instance.instance_id, v_instance.instance_incarnation,
    v_instance.generation_id,
    v_ingress.ingress_host_id, p_process_generation, v_instance.worker_host_id,
    v_endpoint.endpoint_id, v_endpoint.endpoint_generation, v_policy.revision,
    v_now, v_deadline, v_policy.idle_timeout_seconds,
    v_policy.max_input_bytes, v_policy.max_output_bytes,
    least(v_now + interval '30 seconds', v_deadline)
  );

  return query select true, 'admitted'::text, null::timestamptz,
    p_session_id, v_endpoint.endpoint_id, v_endpoint.endpoint_generation,
    v_endpoint.unix_socket_path, v_endpoint.expected_peer_uid, v_deadline,
    v_policy.idle_timeout_seconds::integer, v_policy.max_input_bytes,
    v_policy.max_output_bytes, v_policy.revision::integer;
end
$function$;

ALTER FUNCTION "private"."admit_challenge_connection"(bytea, uuid, uuid) OWNER TO "ainigma_function_owner";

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
    raise no_data_found using message = 'course_definition_release_not_found';
  end if;

  update public.courses as course
  set course_definition_release_id = p_course_definition_release_id
  where course.course_definition_key = v_course_definition_key
    and course.status <> 'archived'
    and course.course_definition_release_id is distinct from p_course_definition_release_id;

  get diagnostics v_updated_count = row_count;
  return v_updated_count;
end
$function$;

ALTER FUNCTION "private"."advance_open_course_offerings_to_release"(uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.assignment_generation_instance_prerequisites_complete (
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
             ((generation.generation_id = assignment_generation_instance_prerequisites_complete.p_generation_id) AND (generation.backend = 'instance'::private.assignment_backend)
             AND (generation.slot = 'pending'::private.assignment_generation_slot) AND (generation.status = 'pending'::private.assignment_generation_status) AND
             (NOT (EXISTS ( SELECT 1
                    FROM private.assignment_version_subparts subpart
                   WHERE
                     ((subpart.assignment_version_id = generation.assignment_version_id) AND (subpart.assignment_definition_id = generation.assignment_definition_id) AND
                     ((subpart.assignment_key)::text = (generation.assignment_key)::text) AND
                     (subpart.subpart_type = ANY (ARRAY['learner_answer'::private.assignment_subpart_type, 'shared_answer'::private.assignment_subpart_type])) AND
                     (subpart.grading_mode = 'automatic'::private.assignment_grading_mode) AND (NOT (EXISTS ( SELECT 1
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

ALTER FUNCTION "private"."assignment_generation_instance_prerequisites_complete"(uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.assignment_instance_control_result (
  p_control_operation_id uuid,
  p_profile_id           uuid
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                private.assignment_instance_control_kind,
    control_status              private.assignment_instance_control_status,
    successor_generation_id     uuid,
    successor_generation_status private.assignment_generation_status,
    instance_state              private.assignment_instance_state,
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
     control.control_kind,
     control.status,
     control.successor_generation_id,
     successor.status,
     instance.state,
     control.requested_at,
     control.completed_at
    FROM ((private.assignment_instance_control_operations control
      JOIN private.assignment_instances instance ON (((instance.instance_id = control.instance_id) AND (instance.instance_incarnation = control.instance_incarnation))))
      LEFT JOIN private.assignment_generations successor ON ((successor.generation_id = control.successor_generation_id)))
   WHERE ((control.control_operation_id = assignment_instance_control_result.p_control_operation_id) AND (control.profile_id = assignment_instance_control_result.p_profile_id));
END;

ALTER FUNCTION "private"."assignment_instance_control_result"(uuid, uuid) OWNER TO "ainigma_function_owner";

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
  v_key text := case when p_queue = 'cleanup_instance' then 'control_operation_id' else 'operation_id' end;
  v_message_id bigint;
  v_found boolean := false;
begin
  if p_queue not in ('build_assignment_artifact', 'provision_instance', 'cleanup_instance')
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
  -- `release` makes a retry immediately visible.  Wake listeners after the
  -- visibility transition is part of the enclosing transaction; PostgreSQL
  -- emits the notification only if that transaction commits.
  if p_action = 'release' and v_found then
    perform pg_catalog.pg_notify(
      'ainigma_assignment_work',
      jsonb_build_object('queue', p_queue)::text
    );
  end if;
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
    assignment_id                uuid,
    subpart_id                   uuid,
    subpart_key                  private.assignment_subpart_key,
    subpart_type                 private.assignment_subpart_type,
    is_required                  boolean,
    weight                       integer,
    available_points_numerator   numeric,
    available_points_denominator numeric,
    earned_points_numerator      numeric,
    earned_points_denominator    numeric,
    completed                    boolean,
    completion_source            private.assignment_completion_source,
    bookmarked                   boolean,
    generation_locked            boolean,
    has_activity                 boolean
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with contracts as (
    select assignment.id as assignment_id,
           assignment.course_id,
           assignment.assignment_definition_id,
           assignment.assignment_key,
           version.points_numerator,
           version.points_denominator,
           subpart.id as subpart_id,
           subpart.subpart_key,
           subpart.subpart_type,
           subpart.is_required,
           subpart.weight,
           sum(subpart.weight) over (partition by assignment.id) as total_weight
    from private.assignments as assignment
    join private.assignment_versions as version
      on version.id = assignment.assignment_version_id
     and version.assignment_definition_id = assignment.assignment_definition_id
     and version.assignment_key = assignment.assignment_key
    join private.assignment_version_subparts as subpart
      on subpart.assignment_version_id = assignment.assignment_version_id
     and subpart.assignment_definition_id = assignment.assignment_definition_id
     and subpart.assignment_key = assignment.assignment_key
    where assignment.course_id = p_course_id
      and (p_assignment_id is null or assignment.id = p_assignment_id)
  )
  select contract.assignment_id, contract.subpart_id, contract.subpart_key,
    contract.subpart_type, contract.is_required, contract.weight::integer,
    (available).numerator, (available).denominator,
    (earned).numerator, (earned).denominator,
    case when contract.subpart_type = 'bookmark' then coalesce(bookmark.completed, false)
      else progress.profile_id is not null end,
    (case when contract.subpart_type = 'bookmark' and bookmark.completed then 'bookmark'
      when contract.subpart_type <> 'bookmark' and progress.profile_id is not null
        then progress.source::text end)::private.assignment_completion_source,
    coalesce(bookmark.completed, false), state.generation_locked_at is not null,
    state.started_at is not null or progress.profile_id is not null or bookmark.profile_id is not null
  from contracts as contract
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = p_profile_id and progress.assignment_id = contract.assignment_id
   and progress.subpart_key = contract.subpart_key
   and progress.assignment_definition_id = contract.assignment_definition_id
   and progress.assignment_key = contract.assignment_key
  left join private.assignment_bookmarks as bookmark
    on bookmark.profile_id = p_profile_id and bookmark.assignment_id = contract.assignment_id
   and bookmark.subpart_key = contract.subpart_key
   and bookmark.assignment_definition_id = contract.assignment_definition_id
   and bookmark.assignment_key = contract.assignment_key
  left join private.assignment_learner_states as state
    on state.profile_id = p_profile_id and state.assignment_id = contract.assignment_id
   and state.course_id = contract.course_id
  cross join lateral private.weighted_points(
    contract.points_numerator,
    contract.points_denominator,
    contract.weight,
    contract.total_weight,
    1,
    1
  ) as available
  cross join lateral private.weighted_points(
    contract.points_numerator,
    contract.points_denominator,
    contract.weight,
    contract.total_weight,
    coalesce(progress.credit_numerator, 0),
    coalesce(progress.credit_denominator, 1)
  ) as earned;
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
        score(assignment_id, subpart_id, subpart_key, subpart_type, is_required, weight, available_points_numerator, available_points_denominator, earned_points_numerator,
        earned_points_denominator, completed, completion_source, bookmarked, generation_locked, has_activity))
   WHERE
     ((assignment.id = assignment_required_answers_complete.p_assignment_id) AND score.is_required AND (score.subpart_type = ANY
     (ARRAY['learner_answer'::private.assignment_subpart_type, 'shared_answer'::private.assignment_subpart_type])));
END;

ALTER FUNCTION "private"."assignment_required_answers_complete"(uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_version_subpart_points (
  p_assignment_version_id uuid,
  p_subpart_id            uuid,
  p_credit_numerator      numeric,
  p_credit_denominator    numeric
)
  RETURNS private.rational_value
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select private.weighted_points(
    version.points_numerator,
    version.points_denominator,
    subpart.weight,
    weights.total_weight,
    p_credit_numerator,
    p_credit_denominator
  )
  from private.assignment_versions as version
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = version.id
   and subpart.assignment_definition_id = version.assignment_definition_id
   and subpart.assignment_key = version.assignment_key
   and subpart.id = p_subpart_id
  cross join lateral (
    select sum(weight)::numeric as total_weight
    from private.assignment_version_subparts
    where assignment_version_id = version.id
  ) as weights
  where version.id = p_assignment_version_id;
$function$;

ALTER FUNCTION "private"."assignment_version_subpart_points"(uuid, uuid, numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.backfill_assignment_ingress_policies (
  p_after_assignment_id uuid    DEFAULT NULL::uuid,
  p_limit               integer DEFAULT 500
)
  RETURNS TABLE (
    processed          integer,
    last_assignment_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_assignment_id uuid;
  v_processed integer := 0;
  v_last uuid;
begin
  if p_limit is null or p_limit not between 1 and 1000 then
    raise sqlstate 'PT400' using message = 'invalid_backfill_limit';
  end if;
  for v_assignment_id in
    select assignment.id from private.assignments as assignment
    where assignment.ingress_policy_revision is null
      and (p_after_assignment_id is null or assignment.id > p_after_assignment_id)
    order by assignment.id limit p_limit
  loop
    perform private.publish_assignment_ingress_policy(v_assignment_id, '{}'::jsonb);
    v_processed := v_processed + 1;
    v_last := v_assignment_id;
  end loop;
  return query select v_processed, v_last;
end
$function$;

ALTER FUNCTION "private"."backfill_assignment_ingress_policies"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.backfill_learner_challenge_credentials (
  p_after_profile_id uuid    DEFAULT NULL::uuid,
  p_limit            integer DEFAULT 500
)
  RETURNS TABLE (
    processed       integer,
    last_profile_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_processed integer := 0;
  v_last uuid;
begin
  if p_limit is null or p_limit not between 1 and 1000 then
    raise sqlstate 'PT400' using message = 'invalid_backfill_limit';
  end if;
  for v_profile_id in
    select distinct membership.profile_id
    from public.course_memberships as membership
    where membership.role = 'learner'
      and membership.status = 'active'
      and (p_after_profile_id is null or membership.profile_id > p_after_profile_id)
    order by membership.profile_id
    limit p_limit
  loop
    perform private.ensure_learner_challenge_credential(v_profile_id);
    v_processed := v_processed + 1;
    v_last := v_profile_id;
  end loop;
  return query select v_processed, v_last;
end
$function$;

ALTER FUNCTION "private"."backfill_learner_challenge_credentials"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.bind_ingress_worker_endpoint (
  p_ingress_host_id uuid,
  p_endpoint_id     uuid
)
  RETURNS void
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  insert into private.ingress_allowed_worker_endpoints (ingress_host_id, endpoint_id)
  values (p_ingress_host_id, p_endpoint_id)
  on conflict (ingress_host_id, endpoint_id) do nothing
$function$;

ALTER FUNCTION "private"."bind_ingress_worker_endpoint"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.bind_instance_worker_offering (
  p_worker_host_id uuid,
  p_course_id      uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker private.worker_hosts%rowtype;
begin
  if p_worker_host_id is null or p_course_id is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if not exists (select 1 from public.courses as course where course.id = p_course_id) then
    raise sqlstate 'PT404' using message = 'worker_offering_not_found';
  end if;

  select host.*
  into v_worker
  from private.worker_hosts as host
  where host.worker_host_id = p_worker_host_id
  for update;

  if not found or v_worker.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT404' using message = 'instance_worker_not_found';
  end if;

  if v_worker.course_id = p_course_id then
    return v_worker.worker_host_id;
  end if;

  if v_worker.course_id is not null then
    raise sqlstate 'PT409' using message = 'worker_offering_binding_conflict';
  end if;

  if exists (
    select 1
    from private.assignment_instances as instance
    where instance.worker_host_id = p_worker_host_id
      and instance.course_id <> p_course_id
  ) then
    raise sqlstate 'PT409' using message = 'worker_owned_instance_scope_conflict';
  end if;

  update private.worker_hosts as host
  set course_id = p_course_id
  where host.worker_host_id = p_worker_host_id;

  return p_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."bind_instance_worker_offering"(uuid, uuid) OWNER TO "ainigma_function_owner";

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
    raise no_data_found using message = 'course_definition_release_not_found';
  end if;

  if not exists (
    select 1 from public.profiles as profile where profile.id = p_owner_profile_id
  ) then
    raise no_data_found using message = 'owner_profile_not_found';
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

CREATE OR REPLACE FUNCTION private.build_course_repository_name (
  p_offering_key text,
  p_user_handle  text
)
  RETURNS text
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
  select case
    when char_length('submissions-' || p_offering_key || '-' || p_user_handle) <= 100
      then 'submissions-' || p_offering_key || '-' || p_user_handle
    else 'submissions-' || left(p_offering_key, 58) || '-' ||
      right(encode(extensions.digest(p_offering_key || ':' || p_user_handle, 'sha256'), 'hex'), 8) || '-' ||
      left(p_user_handle, 20)
  end
$function$;

ALTER FUNCTION "private"."build_course_repository_name"(text, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.cancel_assignment_instance_generation (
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
    raise sqlstate 'PT400' using message = 'instance_generation_cancellation_required';
  end if;
  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_instance_generation_cancellation_reason';
  end if;
  update private.assignment_generations as generation
  set slot = null, status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = v_reason
  where generation.generation_id = p_generation_id and generation.backend = 'instance'
    and generation.slot = 'pending' and generation.status = 'pending';
  if found then
    update private.assignment_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = v_reason
    where operation.generation_id = p_generation_id and operation.status in ('queued', 'claimed');
  end if;
end
$function$;

ALTER FUNCTION "private"."cancel_assignment_instance_generation"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.challenge_execution_eligible (
  p_profile_id    uuid,
  p_assignment_id uuid,
  p_course_id     uuid,
  p_now           timestamp with time zone DEFAULT clock_timestamp()
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select exists (
    select 1
    from private.assignments as assignment
    join public.courses as course
      on course.id = assignment.course_id
    join public.course_memberships as membership
      on membership.course_id = assignment.course_id
     and membership.profile_id = p_profile_id
     and membership.role = 'learner'
     and membership.status = 'active'
    where assignment.id = p_assignment_id
      and assignment.course_id = p_course_id
      and assignment.availability = 'enabled'
      and course.status = 'published'
      and private.effective_assignment_deadline(
        assignment.id, assignment.course_id, p_profile_id
      ) > p_now
      and not private.assignment_required_answers_complete(
        assignment.id, p_profile_id
      )
  )
$function$;

ALTER FUNCTION "private"."challenge_execution_eligible"(uuid, uuid, uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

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
    or not private.valid_worker_lease_seconds(p_lease_seconds)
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

CREATE OR REPLACE FUNCTION private.claim_assignment_instance_cleanup (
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
  v_control private.assignment_instance_control_operations%rowtype;
  v_instance private.assignment_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_claim'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  select control.* into v_control from private.assignment_instance_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'instance_control_operation_not_found'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = v_control.instance_id and instance.instance_incarnation = v_control.instance_incarnation
    and instance.worker_host_id = v_worker_host_id for update;
  if not found then raise sqlstate 'PT403' using message = 'instance_cleanup_host_mismatch'; end if;
  if v_control.status = 'claimed' and v_control.worker_host_id = v_worker_host_id
    and v_control.process_generation = p_process_generation and v_control.lease_expires_at > clock_timestamp()
  then
    return query select v_control.control_operation_id, v_control.generation_id, v_instance.instance_id,
      v_instance.instance_incarnation, v_control.lease_token, v_control.lease_expires_at,
      v_control.process_generation, v_control.control_kind::text, v_control.successor_generation_id;
    return;
  end if;
  if v_control.status not in ('queued', 'claimed')
    or (v_control.status = 'claimed' and v_control.lease_expires_at > clock_timestamp()
      and (v_control.worker_host_id is distinct from v_worker_host_id
        or v_control.process_generation = p_process_generation))
  then raise sqlstate 'PT409' using message = 'instance_cleanup_not_claimable'; end if;
  if v_instance.state = 'ready'
    and v_instance.expires_at > clock_timestamp()
    and private.challenge_execution_eligible(
      v_instance.profile_id, v_instance.assignment_id, v_instance.course_id, clock_timestamp()
    )
  then
    perform private.assignment_queue_delivery(
      'cleanup_instance', v_control.control_operation_id, 'renew',
      least(3600, greatest(1, ceil(extract(epoch from
        least(
          v_instance.expires_at,
          private.effective_assignment_deadline(
            v_instance.assignment_id, v_instance.course_id, v_instance.profile_id
          )
        ) - clock_timestamp()
      ))::integer))
    );
    return;
  end if;
  if v_instance.state not in ('ready', 'cleanup_pending') then
    raise sqlstate 'PT409' using message = 'instance_cleanup_not_claimable';
  end if;
  update private.assignment_instance_control_operations as control
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = gen_random_uuid(), lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = control.attempt_count + 1, claimed_at = clock_timestamp(),
      completed_at = null, cancelled_at = null, terminal_reason = null
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  if v_instance.state = 'ready' then
    update private.assignment_instances as instance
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

ALTER FUNCTION "private"."claim_assignment_instance_cleanup"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_assignment_instance_provision (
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
  v_instance private.assignment_instances%rowtype;
  v_capacity private.assignment_instance_capacity%rowtype;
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
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_provision_claim'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.current_process_generation <> p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_operation.operation_kind <> 'provision_instance' then
    raise sqlstate 'PT403' using message = 'instance_provision_operation_required';
  end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.operation_id = v_operation.operation_id for update;

  if found then
    if v_instance.worker_host_id <> v_worker_host_id then
      raise sqlstate 'PT409' using message = 'instance_instance_host_conflict';
    end if;
    if v_instance.state <> 'provisioning' then
      raise sqlstate 'PT409' using message = 'instance_instance_state_conflict';
    end if;
    -- A provision has a hard deadline independent of its renewable lease.
    -- Retire an expired reservation instead of giving a new process a claim
    -- that can never complete. This also schedules cleanup of a stray sandbox.
    if v_instance.provisioning_deadline_at <= clock_timestamp()
      or v_instance.expires_at <= clock_timestamp()
    then
      update private.assignment_instances as instance
      set state = 'cleanup_pending', failure_reason = 'instance_provisioning_deadline_expired'
      where instance.instance_id = v_instance.instance_id;
      update private.assignment_generations as generation
      set slot = null, status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where generation.generation_id = v_operation.generation_id
        and generation.status = 'pending';
      update private.assignment_generation_operations as operation
      set status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where operation.operation_id = v_operation.operation_id;
      return;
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
      or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
        and (v_operation.worker_host_id is distinct from v_worker_host_id
          or v_operation.process_generation = p_process_generation))
    then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable'; end if;
    v_lease_token := gen_random_uuid();
    update private.assignment_generation_operations as operation
    set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        lease_token = v_lease_token, lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
        attempt_count = operation.attempt_count + 1, claimed_at = clock_timestamp(),
        completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
    where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
    update private.assignment_instances as instance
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
    or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
      and (v_operation.worker_host_id is distinct from v_worker_host_id
        or v_operation.process_generation = p_process_generation))
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimable'; end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found or v_generation.backend <> 'instance' or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_instance_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'instance_generation_prerequisites_incomplete';
  end if;
  if not private.worker_supports_assignment_version(v_worker_host_id, v_generation.assignment_version_id) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;
  if exists (select 1 from private.assignment_instances as instance
    where instance.profile_id = v_generation.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending')) then
    raise sqlstate 'PT409' using message = 'learner_instance_instance_exists';
  end if;
  insert into private.assignment_instance_capacity (capacity_key) values (true)
  on conflict (capacity_key) do nothing;
  select capacity.* into v_capacity from private.assignment_instance_capacity as capacity
  where capacity.capacity_key for update;
  select coalesce(sum(instance.resource_units), 0)::bigint,
    coalesce(sum(case when instance.state = 'provisioning' then 1 else 0 end), 0)::bigint
  into v_reserved_units, v_provisioning_count
  from private.assignment_instances as instance
  where instance.state in ('provisioning', 'ready', 'cleanup_pending');
  if v_reserved_units + 1 > v_capacity.global_resource_limit then
    raise sqlstate 'PT409' using message = 'instance_capacity_unavailable';
  end if;
  if v_provisioning_count >= v_capacity.max_concurrent_provisioning then
    raise sqlstate 'PT409' using message = 'instance_provisioning_capacity_unavailable';
  end if;
  v_deadline := private.effective_assignment_deadline(v_generation.assignment_id, v_generation.course_id, v_generation.profile_id);
  if v_deadline is null or v_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'instance_execution_deadline_required';
  end if;
  v_now := clock_timestamp();
  v_expires_at := least(v_now + pg_catalog.make_interval(secs => v_capacity.max_lifetime_seconds),
    v_now + pg_catalog.make_interval(secs => v_capacity.max_absolute_lifetime_seconds), v_deadline);
  if v_expires_at <= v_now then raise sqlstate 'PT409' using message = 'instance_execution_window_closed'; end if;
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
  insert into private.assignment_instances (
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

ALTER FUNCTION "private"."claim_assignment_instance_provision"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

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
    raise invalid_parameter_value using message = 'invalid_repository_claim_limit';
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
      repository_name = coalesce(
        r.repository_name,
        private.build_course_repository_name(v_context.offering_key, v_context.user_handle)
      )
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
    raise invalid_parameter_value using message = 'invalid_external_provider_kind';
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
    or p_operation_kind not in ('build_assignment_artifact', 'provision_instance', 'cleanup_instance')
    or not private.valid_worker_lease_seconds(p_lease_seconds) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_delivery_request';
  end if;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  if not found or v_host.status <> 'active'
    or (p_operation_kind = 'build_assignment_artifact' and v_host.worker_kind <> 'artifact_builder')
    or (p_operation_kind <> 'build_assignment_artifact' and v_host.worker_kind <> 'instance_worker') then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  for v_candidate in
    select operation.operation_id as id, operation.course_id, operation.requested_at
    from private.assignment_generation_operations as operation
    join private.assignment_generations as generation using (generation_id)
    where p_operation_kind <> 'cleanup_instance'
      and operation.operation_kind::text = p_operation_kind
      and (operation.status = 'queued' or
        (operation.status = 'claimed' and (
          operation.lease_expires_at <= clock_timestamp()
          -- A new process generation on this *same host* fences its
          -- predecessor.  It may recover that predecessor's operation
          -- immediately; it never steals a live lease from another host.
          or (operation.worker_host_id = v_host.worker_host_id
              and operation.process_generation is distinct from p_process_generation)
        )))
      and generation.slot = 'pending' and generation.status = 'pending'
      and (
        p_operation_kind <> 'provision_instance'
        or generation.course_id = v_host.course_id
      )
      and private.worker_supports_assignment_version(v_host.worker_host_id, generation.assignment_version_id)
    union all
    select control.control_operation_id, control.course_id, control.requested_at
    from private.assignment_instance_control_operations as control
    join private.assignment_instances as instance
      on instance.instance_id = control.instance_id
     and instance.instance_incarnation = control.instance_incarnation
    where p_operation_kind = 'cleanup_instance' and instance.worker_host_id = v_host.worker_host_id
      and (control.status = 'queued' or
        (control.status = 'claimed' and (
          control.lease_expires_at <= clock_timestamp()
          or (control.worker_host_id = v_host.worker_host_id
              and control.process_generation is distinct from p_process_generation)
        )))
    order by requested_at, id
    limit 100
  loop
    begin
      perform 1 from public.courses where id = v_candidate.course_id for update skip locked;
      if not found then continue; end if;
      -- A new process generation has already fenced its predecessor in the
      -- domain rows. Release only that predecessor's PGMQ visibility before
      -- reading, so recovery is immediate instead of waiting for the old
      -- visibility timeout. A lease belonging to another host is never
      -- released here.
      if p_operation_kind = 'cleanup_instance' then
        if exists (
          select 1
          from private.assignment_instance_control_operations as control
          where control.control_operation_id = v_candidate.id
            and control.status = 'claimed'
            and control.worker_host_id = v_host.worker_host_id
            and control.process_generation is distinct from p_process_generation
        ) then
          perform private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'release');
        end if;
      elsif exists (
        select 1
        from private.assignment_generation_operations as operation
        where operation.operation_id = v_candidate.id
          and operation.status = 'claimed'
          and operation.worker_host_id = v_host.worker_host_id
          and operation.process_generation is distinct from p_process_generation
      ) then
        perform private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'release');
      end if;
      if not private.assignment_queue_delivery(p_operation_kind, v_candidate.id, 'read', p_lease_seconds) then
        continue;
      end if;
      if p_operation_kind = 'build_assignment_artifact' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_artifact_build(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      elsif p_operation_kind = 'provision_instance' then
        select to_jsonb(result) into v_claim
        from private.claim_assignment_instance_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      else
        select to_jsonb(result) into v_claim
        from private.claim_assignment_instance_cleanup(v_candidate.id, p_process_generation, p_lease_seconds) as result;
      end if;
      if v_claim is null then
        continue;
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

CREATE OR REPLACE FUNCTION private.claim_worker_challenge_session (
  p_session_id         uuid,
  p_process_generation uuid
)
  RETURNS TABLE (
    claimed                   boolean,
    result_code               text,
    instance_id               uuid,
    instance_incarnation      uuid,
    service_name              text,
    hard_deadline_at          timestamp with time zone,
    idle_timeout_seconds      integer,
    max_input_bytes           bigint,
    max_output_bytes          bigint,
    worker_lease_expires_at   timestamp with time zone,
    expected_ingress_peer_uid bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz;
  v_worker private.worker_hosts%rowtype;
  v_session private.challenge_ingress_sessions%rowtype;
begin
  if p_session_id is null or p_process_generation is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_session_claim';
  end if;
  select host.* into v_worker from private.worker_hosts as host
  where host.worker_host_id = private.current_worker_host_id();
  if not found or v_worker.status <> 'active' or v_worker.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_worker.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  select session.* into v_session
  from private.challenge_ingress_sessions as session
  where session.session_id = p_session_id;
  if not found then
    raise sqlstate 'PT404' using message = 'challenge_session_not_found';
  end if;
  perform 1 from public.courses as course
  where course.id = v_session.course_id for update;
  v_now := clock_timestamp();
  select session.* into strict v_session
  from private.challenge_ingress_sessions as session
  where session.session_id = p_session_id for update;

  if v_session.worker_host_id <> v_worker.worker_host_id
    or v_session.course_id <> v_worker.course_id
  then
    raise sqlstate 'PT403' using message = 'challenge_session_worker_mismatch';
  end if;
  if v_session.state <> 'reserved' then
    return query select false, 'session_not_claimable'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint;
    return;
  end if;
  if v_session.ingress_lease_expires_at <= v_now or v_session.hard_deadline_at <= v_now
    or not private.challenge_execution_eligible(
      v_session.profile_id, v_session.assignment_id, v_session.course_id, v_now
    )
    or not exists (
      select 1 from private.learner_challenge_credentials as credential
      where credential.profile_id = v_session.profile_id
        and credential.generation = v_session.credential_generation
        and credential.revoked_at is null
    )
    or not exists (
      select 1 from private.assignment_instances as instance
      where instance.instance_id = v_session.instance_id
        and instance.instance_incarnation = v_session.instance_incarnation
        and instance.worker_host_id = v_worker.worker_host_id
        and instance.state = 'ready'
        and instance.expires_at > v_now
    )
  then
    update private.challenge_ingress_sessions as session
    set state = 'closing', outcome = 'claim_denied',
        close_reason = 'session authorization changed before backend claim'
    where session.session_id = p_session_id;
    return query select false, 'authorization_expired'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint;
    return;
  end if;

  update private.challenge_ingress_sessions as session
  set state = 'active', activated_at = v_now,
      worker_process_generation = p_process_generation,
      worker_lease_expires_at = least(v_now + interval '30 seconds', session.hard_deadline_at)
  where session.session_id = p_session_id
  returning session.* into v_session;
  return query select true, 'claimed'::text, v_session.instance_id,
    v_session.instance_incarnation, v_session.service_name,
    v_session.hard_deadline_at, v_session.idle_timeout_seconds::integer,
    v_session.max_input_bytes, v_session.max_output_bytes,
    v_session.worker_lease_expires_at,
    (select ingress.expected_peer_uid
     from private.ingress_hosts as ingress
     where ingress.ingress_host_id = v_session.ingress_host_id);
end
$function$;

ALTER FUNCTION "private"."claim_worker_challenge_session"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_archived_offering_execution()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.status <> 'archived' and new.status = 'archived' then
    update private.challenge_ingress_sessions as session
    set state = 'closing', outcome = coalesce(session.outcome, 'offering_archived'),
        close_reason = coalesce(session.close_reason, 'course offering archived')
    where session.course_id = new.id
      and session.state in ('reserved', 'active');
    update private.assignment_instances as instance
    set state = 'cleanup_pending', failure_reason = 'course offering archived'
    where instance.course_id = new.id
      and instance.state in ('provisioning', 'ready');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."close_archived_offering_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_challenge_sessions (
  p_process_generation uuid,
  p_reports            jsonb
)
  RETURNS TABLE (
    session_id uuid,
    state      private.challenge_ingress_session_state
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_side text;
  v_ingress_id uuid;
  v_worker_id uuid;
  v_current_generation uuid;
  v_report jsonb;
  v_session_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_outcome text;
  v_reason text;
  v_session private.challenge_ingress_sessions%rowtype;
  v_now timestamptz;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_challenge_closure_batch';
  end if;
  v_side := private.current_challenge_relay_side();
  if v_side = 'ingress' then
    v_ingress_id := private.current_ingress_host_id();
    select host.current_process_generation into v_current_generation
    from private.ingress_hosts as host where host.ingress_host_id = v_ingress_id;
  else
    v_worker_id := private.current_worker_host_id();
    select host.current_process_generation into v_current_generation
    from private.worker_hosts as host where host.worker_host_id = v_worker_id;
  end if;
  if v_current_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'relay_process_fenced';
  end if;

  for v_report in
    select value from pg_catalog.jsonb_array_elements(p_reports) as report(value)
  loop
    if not private.jsonb_matches_object_shape(
      v_report,
      '{"session_id":"string","input_bytes":"number","output_bytes":"number","outcome":"string","reason":"string"}'::jsonb
    ) or not private.jsonb_is_nonnegative_integer(v_report->'input_bytes')
      or not private.jsonb_is_nonnegative_integer(v_report->'output_bytes')
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_closure_report';
    end if;
    begin
      v_session_id := (v_report->>'session_id')::uuid;
      v_input_bytes := (v_report->>'input_bytes')::bigint;
      v_output_bytes := (v_report->>'output_bytes')::bigint;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise sqlstate 'PT400' using message = 'invalid_challenge_closure_report';
    end;
    v_outcome := v_report->>'outcome';
    v_reason := v_report->>'reason';
    if v_outcome <> btrim(v_outcome) or char_length(v_outcome) not between 1 and 64
      or v_reason <> btrim(v_reason) or char_length(v_reason) not between 1 and 255
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_closure_report';
    end if;

    select session.* into v_session
    from private.challenge_ingress_sessions as session
    where session.session_id = v_session_id for update;
    if not found then
      continue;
    end if;
    if (v_side = 'ingress' and (
        v_session.ingress_host_id <> v_ingress_id
        or v_session.ingress_process_generation <> p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id <> v_worker_id
        or v_session.worker_process_generation is distinct from p_process_generation
      ))
    then
      raise sqlstate 'PT403' using message = 'challenge_session_owner_mismatch';
    end if;
    if v_input_bytes > v_session.max_input_bytes or v_output_bytes > v_session.max_output_bytes
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_cumulative_counters';
    end if;
    v_now := clock_timestamp();
    if v_side = 'ingress' then
      update private.challenge_ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_closed_at = coalesce(session.ingress_closed_at, v_now),
          worker_closed_at = case
            when session.state = 'reserved' then coalesce(session.worker_closed_at, v_now)
            else session.worker_closed_at end,
          state = case
            when session.state = 'reserved'
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then 'closed'::private.challenge_ingress_session_state
            else 'closing'::private.challenge_ingress_session_state end,
          outcome = coalesce(session.outcome, v_outcome),
          close_reason = coalesce(session.close_reason, v_reason),
          closed_at = case
            when session.state = 'reserved'
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then coalesce(session.closed_at, v_now)
            else session.closed_at end
      where session.session_id = v_session_id
      returning session.* into v_session;
    else
      update private.challenge_ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_closed_at = coalesce(session.worker_closed_at, v_now),
          state = case
            when session.ingress_closed_at is not null
              or session.ingress_lease_expires_at <= v_now
            then 'closed'::private.challenge_ingress_session_state
            else 'closing'::private.challenge_ingress_session_state end,
          outcome = coalesce(session.outcome, v_outcome),
          close_reason = coalesce(session.close_reason, v_reason),
          closed_at = case
            when session.ingress_closed_at is not null
              or session.ingress_lease_expires_at <= v_now
            then coalesce(session.closed_at, v_now)
            else session.closed_at end
      where session.session_id = v_session_id
      returning session.* into v_session;
    end if;
    return query select v_session.session_id, v_session.state;
  end loop;
end
$function$;

ALTER FUNCTION "private"."close_challenge_sessions"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_completed_challenge_execution()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.generation_locked_at is null and new.generation_locked_at is not null then
    perform private.end_challenge_assignment_execution(
      new.profile_id, new.assignment_id, 'assignment completed'
    );
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."close_completed_challenge_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_membership_challenge_sessions()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.role = 'learner' and old.status = 'active'
    and (new.role <> 'learner' or new.status <> 'active')
  then
    update private.challenge_ingress_sessions as session
    set state = 'closing', outcome = coalesce(session.outcome, 'membership_revoked'),
        close_reason = coalesce(session.close_reason, 'active learner membership ended')
    where session.profile_id = new.profile_id
      and session.course_id = new.course_id
      and session.state in ('reserved', 'active');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."close_membership_challenge_sessions"() OWNER TO "ainigma_function_owner";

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
    or not private.valid_sha256_hex(p_artifact_digest)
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
      and subpart.grading_mode = 'automatic'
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

  if v_generation.backend = 'artifact'
    and not exists (
      select 1
      from private.assignment_generation_outputs as output
      where output.generation_id = v_generation.generation_id
        and output.profile_id = v_generation.profile_id
        and output.assignment_id = v_generation.assignment_id
        and output.course_id = v_generation.course_id
        and output.output_kind = 'download'
    )
  then
    raise sqlstate 'PT409' using message = 'assignment_download_output_required';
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

  if v_generation.backend = 'instance' then
    perform private.enqueue_assignment_operation(
      v_generation.generation_id,
      'provision_instance'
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

CREATE OR REPLACE FUNCTION private.complete_assignment_instance_cleanup (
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
  v_control private.assignment_instance_control_operations%rowtype;
  v_instance private.assignment_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null or p_instance_id is null or p_instance_incarnation is null
  then raise sqlstate 'PT400' using message = 'instance_cleanup_completion_required'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select control.* into v_control from private.assignment_instance_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'instance_control_operation_not_found'; end if;
  if v_control.worker_host_id <> v_worker_host_id or v_control.process_generation <> v_host.current_process_generation
    or v_control.lease_token <> p_lease_token
  then raise sqlstate 'PT409' using message = 'instance_cleanup_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.instance_id = v_control.instance_id and instance.instance_incarnation = v_control.instance_incarnation
  for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
  if v_control.status = 'completed' then
    if v_instance.state <> 'stopped' then raise sqlstate 'PT409' using message = 'instance_cleanup_completion_conflict'; end if;
    return query select v_control.control_operation_id, v_instance.instance_id, v_instance.generation_id,
      v_control.control_kind::text, v_control.status::text, v_instance.state::text,
      v_control.successor_generation_id;
    return;
  end if;
  if v_control.status <> 'claimed' or v_control.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'cleanup_pending'
  then raise sqlstate 'PT409' using message = 'instance_cleanup_lease_expired'; end if;
  update private.assignment_instances as instance
  set state = 'stopped', stopped_at = coalesce(instance.stopped_at, clock_timestamp()), failure_reason = null
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.assignment_instance_control_operations as control
  set status = 'completed', completed_at = clock_timestamp()
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  return query select v_control.control_operation_id, v_instance.instance_id, v_instance.generation_id,
    v_control.control_kind::text, v_control.status::text, v_instance.state::text,
    v_control.successor_generation_id;
end
$function$;

ALTER FUNCTION "private"."complete_assignment_instance_cleanup"(uuid, uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_assignment_instance_provision (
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
  v_instance private.assignment_instances%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_provider_instance_ref is null
  then raise sqlstate 'PT400' using message = 'instance_provision_completion_required'; end if;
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
  then raise sqlstate 'PT400' using message = 'invalid_instance_connection_descriptor'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_instance' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if v_operation.status = 'completed' then
    if v_instance.provider_instance_ref <> p_provider_instance_ref or v_instance.state <> 'ready'
      or v_instance.connection_protocol is distinct from p_connection_protocol
      or v_instance.connection_host is distinct from p_connection_host
      or v_instance.connection_port is distinct from p_connection_port
    then raise sqlstate 'PT409' using message = 'instance_completion_conflict'; end if;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_generation.slot::text,
      v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
      v_instance.provider_instance_ref, v_instance.connection_protocol,
      v_instance.connection_host, v_instance.connection_port;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning' or v_instance.provision_lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed'; end if;
  if v_instance.provisioning_deadline_at <= clock_timestamp() or v_instance.expires_at <= clock_timestamp()
  then raise sqlstate 'PT409' using message = 'instance_provisioning_deadline_expired'; end if;
  if v_generation.backend <> 'instance' or v_generation.slot <> 'pending' or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'assignment_generation_not_pending'; end if;
  if not private.assignment_generation_instance_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'instance_generation_prerequisites_incomplete';
  end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  if not private.challenge_execution_eligible(
    v_operation.profile_id, v_operation.assignment_id, v_operation.course_id, clock_timestamp()
  ) then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  update private.assignment_instances as instance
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

ALTER FUNCTION "private"."complete_assignment_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) OWNER TO "ainigma_function_owner";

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
    raise invalid_parameter_value using message = 'invalid_external_repository';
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
    raise no_data_found using message = 'repository_provisioning_not_started';
  end if;

  if v_repository.state = 'ready' then
    if v_repository.external_repository_id = p_external_repository_id
      and v_repository.repository_name = p_repository_name
      and v_repository.external_repository_url = p_external_repository_url
    then
      return;
    end if;
    raise object_not_in_prerequisite_state using message = 'repository_already_bound';
  end if;

  if v_repository.state <> 'provisioning'
    or v_repository.lease_token is distinct from p_lease_token
    or not private.lock_work('course_repositories', v_repository.work_message_id, v_repository.work_receipt)
  then
    raise object_not_in_prerequisite_state using message = 'repository_lease_invalid';
  end if;

  if v_repository.repository_name is distinct from p_repository_name then
    raise object_not_in_prerequisite_state using message = 'repository_name_mismatch';
  end if;

  -- A local revocation after claim must not publish a successful result.
  if private.repository_provisioning_identity(p_course_id, p_profile_id, p_lease_token) is null then
    raise object_not_in_prerequisite_state using message = 'course_membership_revoked';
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

CREATE OR REPLACE FUNCTION private.configure_assignment_instance_capacity (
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
    raise sqlstate 'PT400' using message = 'invalid_instance_capacity_configuration';
  end if;

  insert into private.assignment_instance_capacity (capacity_key)
  values (true) on conflict (capacity_key) do nothing;
  update private.assignment_instance_capacity as capacity
  set global_resource_limit = p_global_resource_limit,
      max_concurrent_provisioning = p_max_concurrent_provisioning,
      provisioning_timeout_seconds = p_provisioning_timeout_seconds,
      max_lifetime_seconds = p_max_lifetime_seconds,
      max_absolute_lifetime_seconds = p_max_absolute_lifetime_seconds,
      updated_at = clock_timestamp()
  where capacity.capacity_key;
end
$function$;

ALTER FUNCTION "private"."configure_assignment_instance_capacity"(integer, integer, integer, integer, integer) OWNER TO "ainigma_function_owner";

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

ALTER FUNCTION "private"."configure_github_course_definition"(text, text, text, text, text, text) OWNER TO "ainigma_function_owner";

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
    raise invalid_parameter_value using message = 'invalid_external_membership_identity';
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
    raise object_not_in_prerequisite_state using message = 'course_offering_not_reconcilable';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise object_not_in_prerequisite_state using message = 'external_access_not_required';
  end if;

  select access_row.* into v_access
  from private.external_course_access as access_row
  where access_row.course_id = p_course_id and access_row.profile_id = p_profile_id
  for update;

  if not found then raise no_data_found using message = 'external_access_not_started'; end if;

  if v_access.state = 'revoked' then return; end if;

  select request_row.* into v_request
  from private.course_access_requests as request_row
  where request_row.id = v_access.access_request_id and request_row.status = 'approved';
  if not found then raise object_not_in_prerequisite_state using message = 'course_access_not_approved'; end if;

  if p_external_group_id is distinct from v_expected_external_group_id
    or p_external_group_handle is distinct from v_expected_external_group_handle
  then
    raise insufficient_privilege using message = 'external_group_mismatch';
  end if;

  if v_access.external_invitation_id is distinct from p_external_invitation_id
  then
    raise insufficient_privilege using message = 'external_invitation_mismatch';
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
      raise insufficient_privilege using message = 'external_identity_mismatch';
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

CREATE OR REPLACE FUNCTION private.current_challenge_relay_side()
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_is_ingress boolean := pg_catalog.pg_has_role(session_user, 'ainigma_ingress', 'MEMBER');
  v_is_worker boolean := pg_catalog.pg_has_role(session_user, 'ainigma_instance_worker', 'MEMBER');
begin
  if v_is_ingress = v_is_worker then
    raise sqlstate 'PT403' using message = 'challenge_relay_role_required';
  end if;
  return case when v_is_ingress then 'ingress' else 'worker' end;
end
$function$;

ALTER FUNCTION "private"."current_challenge_relay_side"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.current_ingress_host_id()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select host.ingress_host_id
  from private.ingress_hosts as host
  where host.database_login_role = session_user::name
    and host.status <> 'disabled'
$function$;

ALTER FUNCTION "private"."current_ingress_host_id"() OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.emit_assignment_instance_cleanup (
  p_control_operation_id uuid,
  p_delay_seconds        integer DEFAULT 0
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_control private.assignment_instance_control_operations%rowtype;
begin
  if p_control_operation_id is null or p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_delivery';
  end if;
  select control.* into v_control from private.assignment_instance_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found or v_control.status not in ('queued', 'claimed') then return; end if;
  if not private.assignment_queue_delivery('cleanup_instance', v_control.control_operation_id, 'exists') then
    perform private.send_work('cleanup_instance', pg_catalog.jsonb_build_object(
      'queue_message_schema_version', 1,
      'control_operation_id', v_control.control_operation_id,
      'instance_id', v_control.instance_id,
      'instance_incarnation', v_control.instance_incarnation,
      'operation', 'cleanup_instance'
    ), p_delay_seconds);
  elsif p_delay_seconds = 0 and v_control.status = 'queued' then
    perform private.assignment_queue_delivery('cleanup_instance', v_control.control_operation_id, 'release');
  elsif p_delay_seconds > 0 and v_control.status = 'queued' then
    perform private.assignment_queue_delivery(
      'cleanup_instance', v_control.control_operation_id, 'renew',
      least(3600, greatest(1, p_delay_seconds))
    );
  end if;
end
$function$;

ALTER FUNCTION "private"."emit_assignment_instance_cleanup"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.end_challenge_assignment_execution (
  p_profile_id    uuid,
  p_assignment_id uuid,
  p_reason        text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_profile_id is null or p_assignment_id is null or p_reason is null
    or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 255
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_execution_end';
  end if;
  update private.challenge_ingress_sessions as session
  set state = 'closing', outcome = coalesce(session.outcome, 'access_closed'),
      close_reason = coalesce(session.close_reason, p_reason)
  where session.profile_id = p_profile_id
    and session.assignment_id = p_assignment_id
    and session.state in ('reserved', 'active');

  update private.assignment_instances as instance
  set state = 'cleanup_pending', failure_reason = p_reason
  where instance.profile_id = p_profile_id
    and instance.assignment_id = p_assignment_id
    and instance.state in ('provisioning', 'ready');
end
$function$;

ALTER FUNCTION "private"."end_challenge_assignment_execution"(uuid, uuid, text) OWNER TO "ainigma_function_owner";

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
    and v_generation.backend not in ('artifact', 'instance')
  then
    raise sqlstate 'PT400' using message = 'artifact_operation_backend_mismatch';
  elsif p_operation_kind = 'provision_instance'
    and v_generation.backend <> 'instance'
  then
    raise sqlstate 'PT400' using message = 'instance_operation_backend_mismatch';
  end if;

  v_queue := case p_operation_kind
    when 'build_assignment_artifact' then 'build_assignment_artifact'
    when 'provision_instance' then 'provision_instance'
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

CREATE OR REPLACE FUNCTION private.ensure_assignment_instance_cleanup (
  p_instance_id   uuid,
  p_delay_seconds integer DEFAULT 0
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_instance private.assignment_instances%rowtype;
  v_control private.assignment_instance_control_operations%rowtype;
  v_key private.assignment_idempotency_key;
begin
  if p_instance_id is null or p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_request';
  end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id for update;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
  select control.* into v_control from private.assignment_instance_control_operations as control
  where control.instance_id = v_instance.instance_id
    and control.instance_incarnation = v_instance.instance_incarnation
    and control.status in ('queued', 'claimed')
  for update;
  if found then
    perform private.emit_assignment_instance_cleanup(v_control.control_operation_id, p_delay_seconds);
    return v_control.control_operation_id;
  end if;
  v_key := ('cleanup-' || pg_catalog.md5(
    v_instance.instance_id::text || ':' || v_instance.instance_incarnation::text
  ))::private.assignment_idempotency_key;
  insert into private.assignment_instance_control_operations (
    generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
    control_kind, status, request_idempotency_key
  ) values (
    v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
    v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'queued', v_key
  ) returning * into v_control;
  perform private.emit_assignment_instance_cleanup(v_control.control_operation_id, p_delay_seconds);
  return v_control.control_operation_id;
end
$function$;

ALTER FUNCTION "private"."ensure_assignment_instance_cleanup"(uuid, integer) OWNER TO "ainigma_function_owner";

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
    raise null_value_not_allowed using message = 'auth_user_id_required';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_auth_user_id::text, 0)
  );

  perform 1
  from private.auth_users as auth_user
  where auth_user.id = p_auth_user_id;

  if not found then
    raise no_data_found using message = 'auth_user_not_found';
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

CREATE OR REPLACE FUNCTION private.ensure_learner_challenge_credential (
  p_profile_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_ticket record;
  v_generation integer;
begin
  if p_profile_id is null then
    raise sqlstate 'PT400' using message = 'profile_id_required';
  end if;
  if not exists (
    select 1
    from public.course_memberships as membership
    where membership.profile_id = p_profile_id
      and membership.role = 'learner'
      and membership.status = 'active'
  ) then
    raise sqlstate 'PT409' using message = 'active_learner_membership_required';
  end if;

  select generated.* into strict v_ticket
  from private.new_challenge_ticket() as generated;
  insert into private.learner_challenge_credentials (
    profile_id, token, token_digest
  ) values (
    p_profile_id, v_ticket.token, v_ticket.token_digest
  )
  on conflict (profile_id) do nothing
  returning generation into v_generation;

  if v_generation is null then
    select credential.generation into strict v_generation
    from private.learner_challenge_credentials as credential
    where credential.profile_id = p_profile_id;
  end if;
  return v_generation;
end
$function$;

ALTER FUNCTION "private"."ensure_learner_challenge_credential"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.ensure_membership_challenge_credential()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.role = 'learner' and new.status = 'active'
    and (tg_op = 'INSERT' or old.role is distinct from new.role or old.status is distinct from new.status)
  then
    perform private.ensure_learner_challenge_credential(new.profile_id);
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."ensure_membership_challenge_credential"() OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.fail_assignment_instance_provision (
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
  v_instance private.assignment_instances%rowtype;
  v_reason text;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_reason is null
  then raise sqlstate 'PT400' using message = 'instance_provision_failure_required'; end if;
  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_instance_failure_reason';
  end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  select operation.* into v_operation from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_operation_not_found'; end if;
  if v_host.course_id is distinct from v_operation.course_id then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_instance' or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.assignment_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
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
  update private.assignment_instances as instance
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

ALTER FUNCTION "private"."fail_assignment_instance_provision"(uuid, uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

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
    input_schema_version  integer,
    generation_id         uuid,
    assignment_key        text,
    assignment_version    text,
    backend               text,
    source_ref            text,
    source_digest         text,
    image_ref             text,
    image_digest          text,
    course_definition_key text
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
      or (v_host.worker_kind = 'instance_worker' and operation.operation_kind = 'provision_instance'));
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;
  return query
  select 1, generation.generation_id, generation.assignment_key::text,
    version.assignment_version::text, generation.backend::text,
    case when v_host.worker_kind = 'artifact_builder' then release.artifact_ref end,
    case when v_host.worker_kind = 'artifact_builder' then release.course_release_digest end,
    case when v_host.worker_kind = 'instance_worker' then artifact.artifact_ref end,
    case when v_host.worker_kind = 'instance_worker' then artifact.artifact_digest end,
    generation.course_definition_key
  from private.assignment_generations as generation
  join private.assignment_versions as version on version.id = generation.assignment_version_id
  join private.course_definition_releases as release on release.id = generation.course_definition_release_id
  left join private.assignment_generation_artifacts as artifact on artifact.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and (
      v_host.worker_kind <> 'instance_worker'
      or generation.course_id = v_host.course_id
    )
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

CREATE OR REPLACE FUNCTION private.initialize_assignment_ingress_policy()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.publish_assignment_ingress_policy(new.id, '{}'::jsonb);
  return new;
end
$function$;

ALTER FUNCTION "private"."initialize_assignment_ingress_policy"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.jsonb_is_nonnegative_integer (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(
    pg_catalog.jsonb_typeof(p_value) = 'number'
    and p_value::text ~ '^(0|[1-9][0-9]*)$',
    false
  );
$function$;

ALTER FUNCTION "private"."jsonb_is_nonnegative_integer"(jsonb) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.new_challenge_ticket()
  RETURNS TABLE (
    token        text,
    token_digest bytea
  )
  LANGUAGE sql
  SET search_path TO ''
  AS $function$
  with secret as (
    select extensions.gen_random_bytes(32) as value
  )
  select
    'ain1_' || pg_catalog.translate(
      pg_catalog.rtrim(pg_catalog.encode(secret.value, 'base64'), '='),
      '+/',
      '-_'
    ),
    extensions.digest(secret.value, 'sha256')
  from secret
$function$;

ALTER FUNCTION "private"."new_challenge_ticket"() OWNER TO "ainigma_function_owner";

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
    '{"subpart_key":"string","subpart_type":"string","weight":"number","is_required":"boolean"}',
    '{"grading_mode":"string","normalizer":"string","verifier_kind":"string","max_answer_bytes":"number","shared_answer":"string","pepper_id":"string"}')
    or not private.jsonb_is_nonnegative_integer(p_value->'weight')
    or (
      p_value ? 'max_answer_bytes'
      and p_value->'max_answer_bytes' <> 'null'::jsonb
      and not private.jsonb_is_nonnegative_integer(p_value->'max_answer_bytes')
    ) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;

  begin
    v_part := jsonb_populate_record(null::private.assignment_subpart_input, p_value);
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end;
  v_part.grading_mode := coalesce(v_part.grading_mode, 'automatic');
  if not private.valid_assignment_subpart_contract(v_part.subpart_type, v_part.weight,
    v_part.normalizer, v_part.verifier_kind, v_part.max_answer_bytes, v_part.grading_mode)
    or (v_part.grading_mode = 'automatic' and v_part.verifier_kind = 'shared'
      and (v_part.shared_answer is null or v_part.pepper_id is null))
    or ((v_part.grading_mode <> 'automatic' or v_part.verifier_kind is distinct from 'shared')
      and (v_part.shared_answer is not null or v_part.pepper_id is not null)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;
  return v_part;
end
$function$;

ALTER FUNCTION "private"."parse_assignment_subpart_input"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.parse_exact_fraction_input (
  p_value jsonb
)
  RETURNS private.exact_fraction_input
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_fraction private.exact_fraction_input;
begin
  if not private.jsonb_matches_object_shape(
    p_value,
    '{"numerator":"number","denominator":"number"}'
  )
    or not private.jsonb_is_nonnegative_integer(p_value->'numerator')
    or not private.jsonb_is_nonnegative_integer(p_value->'denominator')
    or p_value->>'denominator' = '0'
  then
    raise sqlstate 'PT400' using message = 'invalid_exact_fraction';
  end if;

  begin
    v_fraction := jsonb_populate_record(null::private.exact_fraction_input, p_value);
  exception
    when numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_exact_fraction';
  end;

  if not private.valid_reduced_fraction(v_fraction.numerator, v_fraction.denominator) then
    raise sqlstate 'PT400' using message = 'invalid_exact_fraction';
  end if;

  return v_fraction;
end
$function$;

ALTER FUNCTION "private"."parse_exact_fraction_input"(jsonb) OWNER TO "ainigma_function_owner";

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

  -- Serialize retries for one definition and offering pair before checking and inserting the row.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('course-offering:' || p_course_definition_key || ':' || p_offering_key, 0)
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
    and course.course_definition_key = p_course_definition_key
  for update;

  if found then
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

CREATE OR REPLACE FUNCTION private.publish_assignment_ingress_policy (
  p_assignment_id uuid,
  p_override      jsonb DEFAULT '{}'::jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_override jsonb := coalesce(p_override, '{}'::jsonb);
  v_revision integer;
  v_enabled boolean := true;
  v_max_concurrent integer := 1;
  v_refill_tokens integer := 6;
  v_refill_period integer := 60;
  v_bucket_capacity integer := 3;
  v_hour_limit integer := 60;
  v_duration integer := 300;
  v_idle integer := 120;
  v_input bigint := 1048576;
  v_output bigint := 8388608;
  v_cooldown_initial integer := 30;
  v_cooldown_second integer := 120;
  v_cooldown_max integer := 600;
  v_strike_decay integer := 3600;
begin
  if p_assignment_id is null
    or not private.jsonb_matches_object_shape(
      v_override,
      '{}'::jsonb,
      '{"enabled":"boolean","max_concurrent_sessions":"number","refill_tokens":"number","refill_period_seconds":"number","bucket_capacity":"number","rolling_hour_limit":"number","session_duration_seconds":"number","idle_timeout_seconds":"number","max_input_bytes":"number","max_output_bytes":"number","cooldown_initial_seconds":"number","cooldown_second_seconds":"number","cooldown_max_seconds":"number","strike_decay_seconds":"number"}'::jsonb
    )
    or exists (
      select 1
      from pg_catalog.jsonb_each(v_override) as field(key, value)
      where pg_catalog.jsonb_typeof(field.value) = 'number'
        and not private.jsonb_is_nonnegative_integer(field.value)
    )
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_policy';
  end if;

  begin
    v_enabled := coalesce((v_override->>'enabled')::boolean, v_enabled);
    v_max_concurrent := coalesce((v_override->>'max_concurrent_sessions')::integer, v_max_concurrent);
    v_refill_tokens := coalesce((v_override->>'refill_tokens')::integer, v_refill_tokens);
    v_refill_period := coalesce((v_override->>'refill_period_seconds')::integer, v_refill_period);
    v_bucket_capacity := coalesce((v_override->>'bucket_capacity')::integer, v_bucket_capacity);
    v_hour_limit := coalesce((v_override->>'rolling_hour_limit')::integer, v_hour_limit);
    v_duration := coalesce((v_override->>'session_duration_seconds')::integer, v_duration);
    v_idle := coalesce((v_override->>'idle_timeout_seconds')::integer, v_idle);
    v_input := coalesce((v_override->>'max_input_bytes')::bigint, v_input);
    v_output := coalesce((v_override->>'max_output_bytes')::bigint, v_output);
    v_cooldown_initial := coalesce((v_override->>'cooldown_initial_seconds')::integer, v_cooldown_initial);
    v_cooldown_second := coalesce((v_override->>'cooldown_second_seconds')::integer, v_cooldown_second);
    v_cooldown_max := coalesce((v_override->>'cooldown_max_seconds')::integer, v_cooldown_max);
    v_strike_decay := coalesce((v_override->>'strike_decay_seconds')::integer, v_strike_decay);
  exception when invalid_text_representation or numeric_value_out_of_range then
    raise sqlstate 'PT400' using message = 'invalid_ingress_policy';
  end;

  if v_max_concurrent not between 1 and 16
    or v_refill_tokens not between 1 and 60
    or v_refill_period not between 1 and 3600
    or v_bucket_capacity not between 1 and 60
    or v_hour_limit not between 1 and 1000
    or v_duration not between 30 and 7200
    or v_idle not between 10 and least(1800, v_duration)
    or v_input not between 1024 and 67108864
    or v_output not between 1024 and 268435456
    or v_cooldown_initial not between 1 and 3600
    or v_cooldown_second not between v_cooldown_initial and 7200
    or v_cooldown_max not between v_cooldown_second and 86400
    or v_strike_decay not between 60 and 86400
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_policy';
  end if;

  perform 1 from private.assignments as assignment
  where assignment.id = p_assignment_id for update;
  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  select policy.revision::integer into v_revision
  from private.assignment_ingress_policies as policy
  where policy.assignment_id = p_assignment_id
    and policy.enabled = v_enabled
    and policy.max_concurrent_sessions = v_max_concurrent
    and policy.refill_tokens = v_refill_tokens
    and policy.refill_period_seconds = v_refill_period
    and policy.bucket_capacity = v_bucket_capacity
    and policy.rolling_hour_limit = v_hour_limit
    and policy.session_duration_seconds = v_duration
    and policy.idle_timeout_seconds = v_idle
    and policy.max_input_bytes = v_input
    and policy.max_output_bytes = v_output
    and policy.cooldown_initial_seconds = v_cooldown_initial
    and policy.cooldown_second_seconds = v_cooldown_second
    and policy.cooldown_max_seconds = v_cooldown_max
    and policy.strike_decay_seconds = v_strike_decay
  order by policy.revision desc
  limit 1;

  if v_revision is null then
    select coalesce(max(policy.revision::integer), 0) + 1 into v_revision
    from private.assignment_ingress_policies as policy
    where policy.assignment_id = p_assignment_id;
    insert into private.assignment_ingress_policies (
      assignment_id, revision, enabled, max_concurrent_sessions,
      refill_tokens, refill_period_seconds, bucket_capacity, rolling_hour_limit,
      session_duration_seconds, idle_timeout_seconds, max_input_bytes, max_output_bytes,
      cooldown_initial_seconds, cooldown_second_seconds, cooldown_max_seconds,
      strike_decay_seconds
    ) values (
      p_assignment_id, v_revision, v_enabled, v_max_concurrent,
      v_refill_tokens, v_refill_period, v_bucket_capacity, v_hour_limit,
      v_duration, v_idle, v_input, v_output,
      v_cooldown_initial, v_cooldown_second, v_cooldown_max, v_strike_decay
    );
  end if;

  update private.assignments as assignment
  set ingress_policy_revision = v_revision
  where assignment.id = p_assignment_id
    and assignment.ingress_policy_revision is distinct from v_revision;
  return v_revision;
end
$function$;

ALTER FUNCTION "private"."publish_assignment_ingress_policy"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_assignment_release (
  p_course_route_key    text,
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
  v_points private.exact_fraction_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.assignment_capability[];
  v_mapping jsonb := '[]'::jsonb;
  v_offering jsonb := '[]'::jsonb;
  v_count integer;
begin
  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array'
    or p_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  if jsonb_array_length(p_assignments) = 0 then
    raise sqlstate 'PT400' using message = 'empty_assignment_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_assignments) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"assignment_key":"string","assignment_version":"string","backend":"string","group_key":"string","points":"object","subparts":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string","ingress_policy":"object"}'))
    or (select count(*) <> count(distinct value->>'assignment_key') from jsonb_array_elements(p_assignments)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  select * into v_course from public.courses where (course_definition_key || '-' || offering_key) = p_course_route_key for update;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if v_course.status = 'archived' then
    raise sqlstate 'PT409' using message = 'course_offering_archived';
  end if;
  if v_course.course_definition_release_id is distinct from p_expected_release_id
    and v_course.course_definition_release_id is distinct from p_release_id then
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
    v_points := private.parse_exact_fraction_input(v_item->'points');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;
    select coalesce(array_agg(value::private.assignment_capability), '{}'::private.assignment_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_assignment_version(v_definition_id, v_item->>'assignment_version',
      (v_item->>'backend')::private.assignment_backend, v_points.numerator,
      v_points.denominator, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'subparts') as part(value)
      group by value->>'subpart_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_assignment_subpart';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'subparts') order by value->>'subpart_key'
    loop
      v_part := private.parse_assignment_subpart_input(v_part_json);
      if v_item->>'backend' = 'static'
        and v_part.grading_mode = 'automatic'
        and v_part.verifier_kind = 'generated'
      then
        raise sqlstate 'PT400' using message = 'static_assignment_requires_shared_verifier';
      end if;
      perform private.register_assignment_version_subpart(v_version_id, v_part.subpart_key,
        v_part.subpart_type, v_part.weight, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes, v_part.grading_mode);
      if v_part.grading_mode = 'automatic' and v_part.verifier_kind = 'shared' then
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
      'group_key', v_item->>'group_key', 'submission_deadline', v_item->>'submission_deadline',
      'ingress_policy', coalesce(nullif(v_item->'ingress_policy', 'null'::jsonb), '{}'::jsonb));
  end loop;
  perform private.publish_course_release_assignments(p_release_id, v_mapping);
  if (select count(*) from private.course_release_assignments where course_definition_release_id = p_release_id)
    <> jsonb_array_length(p_assignments) then
    raise sqlstate 'PT409' using message = 'release_assignment_set_mismatch';
  end if;
  update public.courses set course_definition_release_id = p_release_id
  where id = v_course.id and course_definition_release_id is distinct from p_release_id;
  v_count := private.publish_course_offering_assignments(p_course_route_key, v_offering);
  return v_count;
end
$function$;

ALTER FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_course_offering_assignments (
  p_course_route_key text,
  p_assignments      jsonb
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
  v_ingress_policy jsonb;
  v_inserted integer := 0;
begin
  if p_course_route_key is null or p_assignments is null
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update;

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if v_release_id is null then
    raise sqlstate 'PT409' using message = 'course_offering_release_required_for_assignments';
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
    v_ingress_policy := coalesce(
      nullif(v_item->'ingress_policy', 'null'::jsonb),
      '{}'::jsonb
    );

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

    perform private.publish_assignment_ingress_policy(
      v_existing.id,
      v_ingress_policy
    );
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
  v_points_numerator integer;
  v_total_weight bigint;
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

    select version.id, version.points_numerator
    into v_version_id, v_points_numerator
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition_id
      and version.assignment_version = v_assignment_version;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_version_not_registered';
    end if;

    select coalesce(sum(subpart.weight), 0)
    into v_total_weight
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_version_id;

    if v_points_numerator > 0 and v_total_weight = 0 then
      raise sqlstate 'PT400' using message = 'invalid_assignment_weight_total';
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
    left join lateral (
      select event_row.created_at
      from private.assignment_grading_events as event_row
      where event_row.event_kind = 'review'
        and event_row.source_submission_id = submission.submission_id
      order by event_row.grading_event_id desc
      limit 1
    ) as latest_review on true
    where submission.answer_retention_until <= clock_timestamp()
      and (
        submission.verdict <> 'submitted_for_review'
        or latest_review.created_at is not null
      )
      and greatest(
        submission.answer_retention_until,
        coalesce(
          latest_review.created_at + interval '90 days',
          submission.answer_retention_until
        )
      ) <= clock_timestamp()
    order by greatest(
      submission.answer_retention_until,
      coalesce(
        latest_review.created_at + interval '90 days',
        submission.answer_retention_until
      )
    ), answer.submission_id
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
    raise invalid_parameter_value using message = 'invalid_webhook_retention';
  end if;

  delete from private.external_platform_webhook_events
  where state in ('processed', 'blocked')
    and updated_at < clock_timestamp() - p_retention;

  get diagnostics v_purged = row_count;
  return v_purged;
end
$function$;

ALTER FUNCTION "private"."purge_external_platform_webhook_events"(interval) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.reap_challenge_ingress_sessions (
  p_profile_id    uuid,
  p_assignment_id uuid,
  p_now           timestamp with time zone DEFAULT clock_timestamp()
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_count integer;
  v_updated integer;
begin
  update private.challenge_ingress_sessions as session
  set state = 'closed',
      ingress_closed_at = coalesce(session.ingress_closed_at, p_now),
      worker_closed_at = coalesce(session.worker_closed_at, p_now),
      outcome = coalesce(session.outcome, 'reservation_expired'),
      close_reason = coalesce(session.close_reason, 'reservation authorization lease expired'),
      closed_at = coalesce(session.closed_at, p_now)
  where session.profile_id = p_profile_id
    and session.assignment_id = p_assignment_id
    and session.state = 'reserved'
    and least(session.ingress_lease_expires_at, session.hard_deadline_at) <= p_now;
  get diagnostics v_count = row_count;

  update private.challenge_ingress_sessions as session
  set state = case
        when (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= p_now)
         and (session.worker_closed_at is not null or session.worker_lease_expires_at <= p_now)
        then 'closed'::private.challenge_ingress_session_state
        else 'closing'::private.challenge_ingress_session_state
      end,
      outcome = coalesce(session.outcome, 'authorization_expired'),
      close_reason = coalesce(session.close_reason, 'session authorization ended'),
      closed_at = case
        when (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= p_now)
         and (session.worker_closed_at is not null or session.worker_lease_expires_at <= p_now)
        then coalesce(session.closed_at, p_now)
        else session.closed_at
      end
  where session.profile_id = p_profile_id
    and session.assignment_id = p_assignment_id
    and session.state in ('active', 'closing')
    and (
      session.hard_deadline_at <= p_now
      or session.ingress_lease_expires_at <= p_now
      or session.worker_lease_expires_at <= p_now
    );
  get diagnostics v_updated = row_count;
  v_count := v_count + v_updated;
  return v_count;
end
$function$;

ALTER FUNCTION "private"."reap_challenge_ingress_sessions"(uuid, uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.record_completed_assignment_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
  v_required_total integer;
  v_required_completed integer;
begin
  select count(*) filter (where score.is_required),
         count(*) filter (where score.is_required and score.completed)
  into v_required_total, v_required_completed
  from private.assignment_subpart_scores(new.profile_id, new.course_id, new.assignment_id) as score;

  if v_required_total = 0 or v_required_completed <> v_required_total then
    return new;
  end if;

  insert into private.learner_activity_events (
    profile_id, assignment_id, course_id, event_kind, occurred_at
  ) values (
    new.profile_id, new.assignment_id, new.course_id,
    'assignment_completed', clock_timestamp()
  )
  on conflict (profile_id, assignment_id)
    where event_kind = 'assignment_completed' do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_learner_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_completed_assignment_activity"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_course_access_granted_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
begin
  insert into private.learner_activity_events (
    profile_id,
    course_id,
    event_kind,
    occurred_at,
    course_membership_event_id
  )
  values (
    new.profile_id,
    new.course_id,
    'course_access_granted',
    new.created_at,
    new.id
  )
  on conflict on constraint learner_activity_events_course_membership_event_key do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_learner_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_course_access_granted_activity"() OWNER TO "ainigma_function_owner";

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
    raise invalid_parameter_value using message = 'invalid_repository_failure';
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
    raise no_data_found using message = 'repository_provisioning_not_started';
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
    raise object_not_in_prerequisite_state using message = 'repository_lease_invalid';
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
    raise invalid_parameter_value using message = 'invalid_external_access_failure_code';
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
    raise no_data_found using message = 'external_access_not_reconcilable';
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
    raise invalid_parameter_value using message = 'invalid_external_invitation_target';
  end if;

  if p_invitation_method = 'email' then
    p_invitation_target := lower(p_invitation_target);
    v_email_domain := split_part(p_invitation_target, '@', 2);
    if p_invitation_target !~ '^[^@[:space:]]+@[^@[:space:]]+$'
      or v_email_domain ~ '(^[.]|[.]$|[.][.])' then
      raise invalid_parameter_value using message = 'email_domain_not_allowed';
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
      raise invalid_parameter_value using message = 'email_domain_not_allowed';
    end if;
  end if;

  select course.membership_verification
  into v_membership_verification
  from public.courses as course
  where course.id = p_course_id
  for update;

  if not found then
    raise no_data_found using message = 'course_not_found';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise object_not_in_prerequisite_state using message = 'external_access_not_required';
  end if;

  select access_row.*
  into v_access
  from private.external_course_access as access_row
  where access_row.course_id = p_course_id
    and access_row.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'external_access_not_started';
  end if;

  perform 1
  from private.course_access_requests as request_row
  where request_row.id = v_access.access_request_id
    and request_row.course_id = p_course_id
    and request_row.requester_profile_id = p_profile_id
    and request_row.status = 'approved';

  if not found then
    raise object_not_in_prerequisite_state using message = 'course_access_not_approved';
  end if;

  if p_invitation_method <> 'email' then
    v_expected_target := v_access.external_user_id;
    if v_expected_target is null or v_expected_target <> p_invitation_target then
      raise insufficient_privilege using message = 'external_invitation_identity_mismatch';
    end if;
  end if;

  select organization.external_group_id, organization.external_group_handle
  into v_expected_external_group_id, v_expected_external_group_handle
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.id = p_course_id;

  if not found then
    raise no_data_found using message = 'external_group_not_configured';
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
    raise no_data_found using message = 'published_course_not_found';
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
    raise no_data_found using message = 'active_external_access_not_reconcilable';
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
    raise invalid_parameter_value using message = 'invalid_external_course_access_state';
  end if;

  if p_state = 'failed' and v_failure_code is null then
    raise invalid_parameter_value using message = 'external_access_failure_code_required';
  end if;

  perform 1
  from public.courses as course
  where course.id = p_course_id
  for update;

  if not found then
    raise no_data_found using message = 'course_not_found';
  end if;

  select access_row.*
  into v_access
  from private.external_course_access as access_row
  where access_row.course_id = p_course_id
    and access_row.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'external_access_not_started';
  end if;

  select request_row.*
  into v_request
  from private.course_access_requests as request_row
  where request_row.id = v_access.access_request_id
    and request_row.course_id = p_course_id
    and request_row.requester_profile_id = p_profile_id
    and request_row.status = 'approved';

  if not found then
    raise object_not_in_prerequisite_state using message = 'course_access_not_approved';
  end if;

  select organization.external_group_id, organization.external_group_handle
  into v_expected_external_group_id, v_expected_external_group_handle
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where course.id = p_course_id;

  if not found then
    raise no_data_found using message = 'external_group_not_configured';
  end if;

  if v_access.state = 'active' and p_state <> 'revoked' then
    raise object_not_in_prerequisite_state using message = 'active_external_access_requires_confirmation';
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

CREATE OR REPLACE FUNCTION private.record_ready_assignment_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
  v_event_kind private.learner_activity_kind;
begin
  v_event_kind := case new.backend
    when 'artifact' then 'artifact_ready'::private.learner_activity_kind
    when 'instance' then 'instance_ready'::private.learner_activity_kind
  end;

  insert into private.learner_activity_events (
    profile_id,
    assignment_id,
    course_id,
    generation_id,
    event_kind,
    occurred_at
  )
  values (
    new.profile_id,
    new.assignment_id,
    new.course_id,
    new.generation_id,
    v_event_kind,
    new.ready_at
  )
  on conflict on constraint learner_activity_events_generation_key do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_learner_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_ready_assignment_activity"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_ready_repository_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
begin
  insert into private.learner_activity_events (
    profile_id,
    course_id,
    repository_profile_id,
    event_kind,
    occurred_at
  )
  values (
    new.profile_id,
    new.course_id,
    new.profile_id,
    'repository_ready',
    new.updated_at
  )
  on conflict (course_id, repository_profile_id)
    where repository_profile_id is not null
    do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_learner_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_ready_repository_activity"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.reduce_rational (
  p_numerator   numeric,
  p_denominator numeric
)
  RETURNS private.rational_value
  LANGUAGE plpgsql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
declare
  v_divisor numeric;
begin
  if p_numerator < 0
    or p_denominator <= 0
    or p_numerator <> pg_catalog.trunc(p_numerator)
    or p_denominator <> pg_catalog.trunc(p_denominator)
  then
    raise invalid_parameter_value using message = 'invalid_rational';
  end if;

  v_divisor := pg_catalog.gcd(p_numerator, p_denominator);
  return row(
    pg_catalog.div(p_numerator, v_divisor),
    pg_catalog.div(p_denominator, v_divisor)
  )::private.rational_value;
end
$function$;

ALTER FUNCTION "private"."reduce_rational"(numeric, numeric) OWNER TO "ainigma_function_owner";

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
  p_download_name    text   DEFAULT NULL::text,
  p_media_type       text   DEFAULT NULL::text,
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
  v_download_name private.assignment_download_name;
  v_media_type private.assignment_download_media_type;
  v_download_count integer;
  v_download_size bigint;
begin
  begin
    v_output_kind := p_output_kind::private.assignment_generation_output_kind;
  exception
    when invalid_text_representation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_output';
  end;

  if v_output_kind is null
    or p_output_key is null
    or p_output_key !~ '^[a-z][a-z0-9_-]{0,63}$'
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_output';
  end if;

  perform 1 from private.get_assignment_work_input(p_operation_id, p_lease_token);
  select * into v_operation from private.assignment_generation_operations
  where operation_id = p_operation_id and operation_kind = 'build_assignment_artifact'
  for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;

  if v_output_kind = 'download' then
    begin
      v_download_name := p_download_name::private.assignment_download_name;
      v_media_type := p_media_type::private.assignment_download_media_type;
    exception
      when check_violation then
        raise sqlstate 'PT400' using message = 'invalid_assignment_download_metadata';
    end;

    if v_download_name is null
      or v_media_type is null
      or p_object_digest is null
      or not private.valid_sha256_hex(p_object_digest)
      or p_object_ref is distinct from private.assignment_download_object_name(
        v_operation.generation_id, p_output_key, p_object_digest
      )
      or p_size_bytes is null
      or p_size_bytes not between 0 and 52428800
      or p_instruction_data is not null
    then
      raise sqlstate 'PT400' using message = 'invalid_assignment_download';
    end if;
  elsif p_download_name is not null
    or p_media_type is not null
    or p_object_ref is not null
    or p_object_digest is not null
    or p_size_bytes is not null
    or p_instruction_data is null
    or jsonb_typeof(p_instruction_data) <> 'object'
    or octet_length(p_instruction_data::text) > 65536
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_instruction_output';
  end if;

  -- Matching retries remain successful even after the generation has reached
  -- its output limits. Conflicting retries cannot replace sealed metadata.
  select * into v_output
  from private.assignment_generation_outputs as output
  where output.generation_id = v_operation.generation_id
    and output.output_key = p_output_key;
  if found then
    if v_output.output_kind is distinct from v_output_kind
      or v_output.download_name is distinct from v_download_name
      or v_output.media_type is distinct from v_media_type
      or v_output.object_ref is distinct from p_object_ref
      or v_output.object_digest is distinct from p_object_digest
      or v_output.size_bytes is distinct from p_size_bytes
      or v_output.instruction_data is distinct from p_instruction_data
    then
      raise sqlstate 'PT409' using message = 'assignment_output_conflict';
    end if;
    return v_output.output_id;
  end if;

  if v_output_kind = 'download' then
    select count(*)::integer, coalesce(sum(output.size_bytes), 0)::bigint
    into v_download_count, v_download_size
    from private.assignment_generation_outputs as output
    where output.generation_id = v_operation.generation_id
      and output.output_kind = 'download';

    if v_download_count >= 16 then
      raise sqlstate 'PT400' using message = 'assignment_download_count_exceeded';
    end if;
    if v_download_size + p_size_bytes > 209715200 then
      raise sqlstate 'PT400' using message = 'assignment_download_total_size_exceeded';
    end if;
  end if;

  insert into private.assignment_generation_outputs (
    generation_id, profile_id, assignment_id, course_id, operation_id,
    output_key, output_kind, download_name, media_type, object_ref, object_digest,
    size_bytes, instruction_data
  ) values (v_operation.generation_id, v_operation.profile_id, v_operation.assignment_id,
    v_operation.course_id, v_operation.operation_id, p_output_key, v_output_kind,
    v_download_name, v_media_type, p_object_ref, p_object_digest, p_size_bytes,
    p_instruction_data)
  returning * into v_output;
  return v_output.output_id;
end
$function$;

ALTER FUNCTION "private"."register_assignment_generation_output"(uuid, uuid, text, text, text, text, text, text, bigint, jsonb) OWNER TO "ainigma_function_owner";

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
  p_points_numerator         integer,
  p_points_denominator       integer                         DEFAULT 1,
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
  v_points private.exact_fraction_input;
  v_definition private.assignment_definitions%rowtype;
  v_existing private.assignment_versions%rowtype;
begin
  v_version := p_assignment_version::private.assignment_semver;

  begin
    v_points := row(p_points_numerator, p_points_denominator)::private.exact_fraction_input;
  exception
    when numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_points';
  end;

  if not private.valid_reduced_fraction(v_points.numerator, v_points.denominator) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_points';
  end if;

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
    points_numerator,
    points_denominator,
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
    v_points.numerator,
    v_points.denominator,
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
      or v_existing.points_numerator <> v_points.numerator
      or v_existing.points_denominator <> v_points.denominator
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

ALTER FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, integer, integer, private.assignment_capability[], jsonb, text) OWNER TO
  "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_version_subpart (
  p_assignment_version_id uuid,
  p_subpart_key           text,
  p_subpart_type          private.assignment_subpart_type,
  p_weight                integer                          DEFAULT 0,
  p_is_required           boolean                          DEFAULT true,
  p_normalizer            private.assignment_normalizer    DEFAULT NULL::private.assignment_normalizer,
  p_verifier_kind         private.assignment_verifier_kind DEFAULT NULL::private.assignment_verifier_kind,
  p_max_answer_bytes      integer                          DEFAULT NULL::integer,
  p_grading_mode          private.assignment_grading_mode  DEFAULT 'automatic'::private.assignment_grading_mode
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
    weight,
    is_required,
    grading_mode,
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
    p_weight,
    p_is_required,
    p_grading_mode,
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
      or v_existing.weight <> p_weight
      or v_existing.is_required <> p_is_required
      or v_existing.grading_mode <> p_grading_mode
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
  integer, private.assignment_grading_mode) OWNER TO "ainigma_function_owner";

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
      raise exception 'course_definition_release_metadata_mismatch';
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
    and subpart.grading_mode = 'automatic'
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

CREATE OR REPLACE FUNCTION private.register_ingress_host (
  p_ingress_host_id     uuid,
  p_database_login_role name,
  p_host_label          text,
  p_expected_peer_uid   bigint
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_ingress_host_id uuid;
  v_role oid;
begin
  if p_ingress_host_id is null or p_database_login_role is null
    or p_expected_peer_uid is null or p_expected_peer_uid not between 0 and 4294967295
    or p_host_label is null or p_host_label <> btrim(p_host_label)
    or char_length(p_host_label) not between 1 and 128
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_registration';
  end if;
  select role_row.oid into v_role
  from pg_catalog.pg_roles as role_row
  where role_row.rolname = p_database_login_role
    and role_row.rolcanlogin
    and not role_row.rolsuper
    and not role_row.rolbypassrls
    and not role_row.rolcreaterole
    and not role_row.rolcreatedb
    and not role_row.rolreplication
    and pg_catalog.pg_has_role(role_row.oid, 'ainigma_ingress', 'MEMBER');
  if v_role is null then
    raise sqlstate 'PT400' using message = 'ingress_login_role_not_eligible';
  end if;
  insert into private.ingress_hosts (
    ingress_host_id, database_login_role, expected_peer_uid, host_label
  )
  values (p_ingress_host_id, p_database_login_role, p_expected_peer_uid, p_host_label)
  on conflict (ingress_host_id) do nothing
  returning ingress_host_id into v_ingress_host_id;
  if v_ingress_host_id is null then
    select host.ingress_host_id into strict v_ingress_host_id
    from private.ingress_hosts as host
    where host.ingress_host_id = p_ingress_host_id
      and host.database_login_role = p_database_login_role
      and host.expected_peer_uid = p_expected_peer_uid
      and host.host_label = p_host_label;
  end if;
  return v_ingress_host_id;
exception when no_data_found then
  raise sqlstate 'PT409' using message = 'ingress_registration_conflict';
end
$function$;

ALTER FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) OWNER TO "ainigma_function_owner";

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
    or v_subpart.grading_mode <> 'automatic'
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
  p_host_label          text,
  p_course_id           uuid                DEFAULT NULL::uuid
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

  if (p_worker_kind = 'instance_worker' and p_course_id is null)
    or (p_worker_kind = 'artifact_builder' and p_course_id is not null)
  then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if p_course_id is not null
    and not exists (select 1 from public.courses as course where course.id = p_course_id)
  then
    raise sqlstate 'PT404' using message = 'worker_offering_not_found';
  end if;

  v_capability_role := case p_worker_kind
    when 'artifact_builder' then 'ainigma_artifact_builder'
    when 'instance_worker' then 'ainigma_instance_worker'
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
    course_id,
    host_label
  )
  values (
    p_worker_host_id,
    p_database_login_role,
    p_worker_kind,
    p_course_id,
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
          or host.course_id is distinct from p_course_id
          or host.host_label <> p_host_label
        )
    ) then
      raise sqlstate 'PT409' using message = 'worker_registration_conflict';
    end if;
  end if;

  return v_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_worker_ingress_endpoint (
  p_endpoint_id          uuid,
  p_worker_host_id       uuid,
  p_endpoint_generation  uuid,
  p_transport            private.ingress_transport_kind,
  p_unix_socket_path     text                           DEFAULT NULL::text,
  p_expected_peer_uid    bigint                         DEFAULT NULL::bigint,
  p_remote_host          text                           DEFAULT NULL::text,
  p_remote_port          integer                        DEFAULT NULL::integer,
  p_remote_peer_identity text                           DEFAULT NULL::text,
  p_enabled              boolean                        DEFAULT false
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_endpoint_id uuid;
begin
  if p_endpoint_id is null or p_worker_host_id is null or p_endpoint_generation is null
    or p_transport is null
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_endpoint';
  end if;
  if not exists (
    select 1 from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id
      and host.worker_kind = 'instance_worker'
      and host.course_id is not null
      and host.status <> 'disabled'
  ) then
    raise sqlstate 'PT404' using message = 'instance_worker_not_found';
  end if;
  insert into private.worker_ingress_endpoints (
    endpoint_id, worker_host_id, endpoint_generation, transport, enabled,
    unix_socket_path, expected_peer_uid, remote_host, remote_port, remote_peer_identity
  ) values (
    p_endpoint_id, p_worker_host_id, p_endpoint_generation, p_transport, p_enabled,
    p_unix_socket_path, p_expected_peer_uid, p_remote_host, p_remote_port, p_remote_peer_identity
  )
  on conflict (endpoint_id) do nothing
  returning endpoint_id into v_endpoint_id;
  if v_endpoint_id is null then
    select endpoint.endpoint_id into strict v_endpoint_id
    from private.worker_ingress_endpoints as endpoint
    where endpoint.endpoint_id = p_endpoint_id
      and endpoint.worker_host_id = p_worker_host_id
      and endpoint.endpoint_generation = p_endpoint_generation
      and endpoint.transport = p_transport
      and endpoint.unix_socket_path is not distinct from p_unix_socket_path
      and endpoint.expected_peer_uid is not distinct from p_expected_peer_uid
      and endpoint.remote_host is not distinct from p_remote_host
      and endpoint.remote_port is not distinct from p_remote_port
      and endpoint.remote_peer_identity is not distinct from p_remote_peer_identity;
  end if;
  return v_endpoint_id;
exception when check_violation then
  raise sqlstate 'PT400' using message = 'invalid_ingress_endpoint';
when no_data_found then
  raise sqlstate 'PT409' using message = 'ingress_endpoint_conflict';
end
$function$;

ALTER FUNCTION "private"."register_worker_ingress_endpoint"(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean) OWNER TO
  "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.reject_mutation()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  raise object_not_in_prerequisite_state using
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
    or not private.valid_worker_lease_seconds(p_lease_seconds)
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

CREATE OR REPLACE FUNCTION private.renew_assignment_instance_cleanup (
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
  from private.assignment_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_renewal'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  update private.assignment_instance_control_operations as control
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where control.control_operation_id = p_control_operation_id and control.status = 'claimed'
    and control.worker_host_id = v_worker_host_id and control.process_generation = v_host.current_process_generation
    and control.lease_token = p_lease_token and control.lease_expires_at > clock_timestamp()
  returning control.lease_expires_at into v_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'instance_cleanup_lease_conflict'; end if;
  return v_expires_at;
end
$function$;

ALTER FUNCTION "private"."renew_assignment_instance_cleanup"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_assignment_instance_provision (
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
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_provision_renewal'; end if;
  v_worker_host_id := private.current_worker_host_id();
  select host.* into v_host from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'instance_worker' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_host.course_id is distinct from (
    select operation.course_id
    from private.assignment_generation_operations as operation
    where operation.operation_id = p_operation_id
  ) then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  update private.assignment_generation_operations as operation
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where operation.operation_id = p_operation_id and operation.operation_kind = 'provision_instance'
    and operation.status = 'claimed' and operation.worker_host_id = v_worker_host_id
    and operation.process_generation = v_host.current_process_generation
    and operation.lease_token = p_provision_lease_token
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict'; end if;
  return v_lease_expires_at;
end
$function$;

ALTER FUNCTION "private"."renew_assignment_instance_provision"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_challenge_sessions (
  p_process_generation uuid,
  p_reports            jsonb
)
  RETURNS TABLE (
    session_id           uuid,
    renewed              boolean,
    result_code          text,
    lease_expires_at     timestamp with time zone,
    hard_deadline_at     timestamp with time zone,
    idle_timeout_seconds integer,
    max_input_bytes      bigint,
    max_output_bytes     bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_side text;
  v_ingress_id uuid;
  v_worker_id uuid;
  v_current_generation uuid;
  v_report jsonb;
  v_session_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_session private.challenge_ingress_sessions%rowtype;
  v_policy private.assignment_ingress_policies%rowtype;
  v_now timestamptz;
  v_rank bigint;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_challenge_renewal_batch';
  end if;
  v_side := private.current_challenge_relay_side();
  if v_side = 'ingress' then
    v_ingress_id := private.current_ingress_host_id();
    select host.current_process_generation into v_current_generation
    from private.ingress_hosts as host where host.ingress_host_id = v_ingress_id;
  else
    v_worker_id := private.current_worker_host_id();
    select host.current_process_generation into v_current_generation
    from private.worker_hosts as host where host.worker_host_id = v_worker_id;
  end if;
  if v_current_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'relay_process_fenced';
  end if;

  for v_report in
    select value from pg_catalog.jsonb_array_elements(p_reports) as report(value)
  loop
    if not private.jsonb_matches_object_shape(
      v_report,
      '{"session_id":"string","input_bytes":"number","output_bytes":"number"}'::jsonb
    ) or not private.jsonb_is_nonnegative_integer(v_report->'input_bytes')
      or not private.jsonb_is_nonnegative_integer(v_report->'output_bytes')
    then
      raise sqlstate 'PT400' using message = 'invalid_challenge_renewal_report';
    end if;
    begin
      v_session_id := (v_report->>'session_id')::uuid;
      v_input_bytes := (v_report->>'input_bytes')::bigint;
      v_output_bytes := (v_report->>'output_bytes')::bigint;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise sqlstate 'PT400' using message = 'invalid_challenge_renewal_report';
    end;

    select session.* into v_session
    from private.challenge_ingress_sessions as session
    where session.session_id = v_session_id;
    if not found then
      return query select v_session_id, false, 'session_not_found'::text,
        null::timestamptz, null::timestamptz, null::integer, null::bigint, null::bigint;
      continue;
    end if;
    perform 1 from public.courses as course where course.id = v_session.course_id for update;
    v_now := clock_timestamp();
    select session.* into strict v_session
    from private.challenge_ingress_sessions as session
    where session.session_id = v_session_id for update;

    if (v_side = 'ingress' and (
        v_session.ingress_host_id <> v_ingress_id
        or v_session.ingress_process_generation <> p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id <> v_worker_id
        or v_session.worker_process_generation <> p_process_generation
      ))
    then
      return query select v_session_id, false, 'session_owner_mismatch'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    select policy.* into v_policy
    from private.assignments as assignment
    join private.assignment_ingress_policies as policy
      on policy.assignment_id = assignment.id
     and policy.revision = assignment.ingress_policy_revision
    where assignment.id = v_session.assignment_id;

    if v_session.state <> 'active'
      or (v_side = 'ingress' and v_session.ingress_lease_expires_at <= v_now)
      or (v_side = 'worker' and v_session.worker_lease_expires_at <= v_now)
      or v_session.hard_deadline_at <= v_now
      or not found
      or not v_policy.enabled
      or not private.challenge_execution_eligible(
        v_session.profile_id, v_session.assignment_id, v_session.course_id, v_now
      )
      or not exists (
        select 1 from private.learner_challenge_credentials as credential
        where credential.profile_id = v_session.profile_id
          and credential.generation = v_session.credential_generation
          and credential.revoked_at is null
      )
      or not exists (
        select 1 from private.assignment_instances as instance
        where instance.instance_id = v_session.instance_id
          and instance.instance_incarnation = v_session.instance_incarnation
          and instance.state = 'ready'
          and instance.expires_at > v_now
      )
    then
      update private.challenge_ingress_sessions as session
      set state = case when session.state = 'closed' then session.state else 'closing' end,
          outcome = coalesce(session.outcome, 'authorization_expired'),
          close_reason = coalesce(session.close_reason, 'session authorization no longer valid')
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'authorization_expired'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Tightening is monotonic for a live session. Relaxed limits never enlarge it.
    v_session.hard_deadline_at := least(
      v_session.hard_deadline_at,
      v_session.admitted_at + pg_catalog.make_interval(secs => v_policy.session_duration_seconds),
      private.effective_assignment_deadline(
        v_session.assignment_id, v_session.course_id, v_session.profile_id
      )
    );
    v_session.idle_timeout_seconds := least(
      v_session.idle_timeout_seconds::integer, v_policy.idle_timeout_seconds::integer
    );
    v_session.max_input_bytes := least(v_session.max_input_bytes, v_policy.max_input_bytes);
    v_session.max_output_bytes := least(v_session.max_output_bytes, v_policy.max_output_bytes);

    select count(*) into v_rank
    from private.challenge_ingress_sessions as older
    where older.profile_id = v_session.profile_id
      and older.assignment_id = v_session.assignment_id
      and older.state in ('reserved', 'active', 'closing')
      and (older.admitted_at, older.session_id) <= (v_session.admitted_at, v_session.session_id);

    if v_rank > v_policy.max_concurrent_sessions
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
      or v_input_bytes > v_session.max_input_bytes
      or v_output_bytes > v_session.max_output_bytes
      or v_session.hard_deadline_at <= v_now
    then
      update private.challenge_ingress_sessions as session
      set state = 'closing',
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes,
          outcome = coalesce(session.outcome,
            case when v_rank > v_policy.max_concurrent_sessions then 'concurrency_tightened' else 'limit_reached' end),
          close_reason = coalesce(session.close_reason,
            case when v_rank > v_policy.max_concurrent_sessions
              then 'newer session closed by tightened concurrency policy'
              else 'session limit reached or invalid cumulative counter' end)
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'close_required'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    if v_side = 'ingress' then
      update private.challenge_ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_lease_expires_at = least(v_now + interval '30 seconds', v_session.hard_deadline_at),
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes
      where session.session_id = v_session_id
      returning session.ingress_lease_expires_at into lease_expires_at;
    else
      update private.challenge_ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_lease_expires_at = least(v_now + interval '30 seconds', v_session.hard_deadline_at),
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes
      where session.session_id = v_session_id
      returning session.worker_lease_expires_at into lease_expires_at;
    end if;
    return query select v_session_id, true, 'renewed'::text, lease_expires_at,
      v_session.hard_deadline_at, v_session.idle_timeout_seconds::integer,
      v_session.max_input_bytes, v_session.max_output_bytes;
  end loop;
end
$function$;

ALTER FUNCTION "private"."renew_challenge_sessions"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.request_auth_user_id()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT auth.uid()
  AS uid;
END;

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
            FROM ((((((private.assignment_generation_outputs output
              JOIN private.assignment_generations generation
                ON
                (((generation.generation_id = output.generation_id) AND (generation.profile_id = output.profile_id) AND (generation.assignment_id = output.assignment_id) AND
                (generation.course_id = output.course_id))))
              JOIN private.assignment_generation_artifacts artifact
                ON
                (((artifact.generation_id = output.generation_id) AND (artifact.profile_id = output.profile_id) AND (artifact.assignment_id = output.assignment_id) AND
                (artifact.course_id = output.course_id))))
              JOIN private.assignments assignment
                ON
                (((assignment.id = output.assignment_id) AND (assignment.assignment_version_id = generation.assignment_version_id) AND (assignment.availability =
                'enabled'::private.assignment_availability))))
              JOIN public.courses course ON (((course.id = output.course_id) AND (course.status = 'published'::private.course_offering_status))))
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
    update private.assignment_instances as instance
    set state = 'cleanup_pending', failure_reason = 'assignment membership revoked'
    where instance.course_id = new.course_id and instance.profile_id = new.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."revoke_assignment_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.schedule_assignment_instance_cleanup()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_delay_seconds integer;
  v_effective_deadline timestamptz;
begin
  if new.state = 'ready' and old.state is distinct from 'ready' then
    v_effective_deadline := private.effective_assignment_deadline(
      new.assignment_id, new.course_id, new.profile_id
    );
    v_delay_seconds := greatest(1, ceil(extract(epoch from
      least(new.expires_at, coalesce(v_effective_deadline, new.expires_at))
      - clock_timestamp()
    ))::integer);
    perform private.ensure_assignment_instance_cleanup(new.instance_id, v_delay_seconds);
  elsif new.state = 'cleanup_pending' and old.state is distinct from 'cleanup_pending' then
    perform private.ensure_assignment_instance_cleanup(new.instance_id, 0);
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."schedule_assignment_instance_cleanup"() OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.send_learner_activity_broadcast (
  p_profile_id uuid,
  p_event_id   bigint
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_auth_user_id uuid;
begin
  for v_auth_user_id in
    select link.auth_user_id
    from private.auth_user_links as link
    where link.profile_id = p_profile_id
    order by link.auth_user_id
  loop
    begin
      perform realtime.send(
        jsonb_build_object('event_id', p_event_id),
        'activity_changed',
        'user:' || v_auth_user_id::text,
        true
      );
    exception
      when others then
        raise warning 'best-effort learner activity broadcast failed for event %: %',
          p_event_id,
          sqlerrm;
    end;
  end loop;
end
$function$;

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
declare
  v_message_id bigint;
begin
  if p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_work_delay';
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('queue:' || p_queue, 0));
    perform pgmq.create(p_queue);
  end if;
  v_message_id := pgmq.send(p_queue, p_message, p_delay_seconds);
  -- A notification is only a wake-up hint.  The committed PGMQ message and
  -- fenced domain claim remain the source of truth, including after a missed
  -- notification or listener reconnect.
  perform pg_catalog.pg_notify(
    'ainigma_assignment_work',
    jsonb_build_object('queue', p_queue)::text
  );
  return v_message_id;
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

CREATE OR REPLACE FUNCTION private.set_worker_ingress_endpoint_enabled (
  p_endpoint_id         uuid,
  p_expected_generation uuid,
  p_enabled             boolean
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_endpoint private.worker_ingress_endpoints%rowtype;
begin
  if p_endpoint_id is null or p_expected_generation is null or p_enabled is null then
    raise sqlstate 'PT400' using message = 'invalid_ingress_endpoint_state';
  end if;

  select endpoint.* into strict v_endpoint
  from private.worker_ingress_endpoints as endpoint
  where endpoint.endpoint_id = p_endpoint_id
  for update;

  if v_endpoint.endpoint_generation <> p_expected_generation then
    raise sqlstate 'PT409' using message = 'ingress_endpoint_generation_conflict';
  end if;
  if p_enabled and v_endpoint.transport = 'remote_mtls' then
    raise sqlstate 'PT400' using message = 'remote_ingress_transport_unavailable';
  end if;

  update private.worker_ingress_endpoints as endpoint
  set enabled = p_enabled
  where endpoint.endpoint_id = p_endpoint_id
    and endpoint.enabled is distinct from p_enabled;
  return p_endpoint_id;
exception
when no_data_found then
  raise sqlstate 'PT404' using message = 'ingress_endpoint_not_found';
when unique_violation then
  raise sqlstate 'PT409' using message = 'worker_ingress_endpoint_already_enabled';
end
$function$;

ALTER FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) OWNER TO "ainigma_function_owner";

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
  if v_request.requested_role <> 'learner' then
    raise invalid_parameter_value using message = 'requested_role_not_supported';
  end if;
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

CREATE OR REPLACE FUNCTION private.start_ingress_process (
  p_process_generation uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_ingress_host_id uuid;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'ingress_process_generation_required';
  end if;
  v_ingress_host_id := private.current_ingress_host_id();
  update private.ingress_hosts as host
  set current_process_generation = p_process_generation,
      last_seen_at = clock_timestamp()
  where host.ingress_host_id = v_ingress_host_id
    and host.status = 'active';
  if not found then
    raise sqlstate 'PT403' using message = 'ingress_host_not_active';
  end if;
  return v_ingress_host_id;
end
$function$;

ALTER FUNCTION "private"."start_ingress_process"(uuid) OWNER TO "ainigma_function_owner";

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
  if tg_table_name = 'assignment_instance_control_operations' then
    v_queue := 'cleanup_instance';
    v_id := new.control_operation_id;
  else
    v_queue := new.operation_kind::text;
    v_id := new.operation_id;
  end if;
  if new.status::text in ('completed', 'failed', 'cancelled') then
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
  v_display_name text;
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
    raise no_data_found using message = 'auth_identity_not_found';
  end if;

  v_profile_id := private.ensure_auth_user_profile(v_identity.user_id);

  v_external_user_id := btrim(coalesce(v_identity.provider_id, ''));
  if v_external_user_id = '' then
    raise invalid_parameter_value using message = 'external_subject_required';
  end if;

  v_provider_issuer := btrim(coalesce(
    nullif(btrim(v_identity.identity_data ->> 'iss'), ''),
    v_identity.provider
  ));
  if v_provider_issuer = '' then
    raise invalid_parameter_value using message = 'identity_issuer_required';
  end if;

  select candidate
  into v_display_name
  from unnest(array[
    v_identity.identity_data ->> 'name',
    v_identity.identity_data ->> 'full_name',
    v_identity.identity_data ->> 'preferred_username',
    v_identity.identity_data ->> 'user_name',
    v_identity.identity_data ->> 'login',
    v_identity.identity_data ->> 'username'
  ]) with ordinality as candidates(candidate, position)
  where nullif(btrim(candidate), '') is not null
    and char_length(btrim(candidate)) between 1 and 100
  order by position
  limit 1;

  if v_display_name is not null then
    update public.profiles
    set display_name = btrim(v_display_name)
    where id = v_profile_id
      and display_name is distinct from btrim(v_display_name);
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
    raise invalid_parameter_value using message = 'ambiguous_external_user_handle';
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
    raise null_value_not_allowed using message = 'course_ownership_transfer_arguments_required';
  end if;

  if p_reason is null or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000 then
    raise invalid_parameter_value using message = 'invalid_course_membership_reason';
  end if;

  -- All membership mutations lock the course row, so ownership changes are
  -- serialized with staff and learner membership changes.
  perform 1
  from public.courses as course
  where course.id = p_course_id
  for update;

  if not found then
    raise no_data_found using message = 'course_not_found';
  end if;

  select membership.profile_id
  into v_current_owner_profile_id
  from public.course_memberships as membership
  where membership.course_id = p_course_id
    and membership.role = 'owner'
    and membership.status = 'active'
  for update;

  if not found then
    raise object_not_in_prerequisite_state using message = 'course_requires_active_owner';
  end if;

  if p_actor_profile_id <> v_current_owner_profile_id then
    raise insufficient_privilege using message = 'course_owner_required';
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
    raise no_data_found using message = 'course_owner_target_membership_not_found';
  end if;

  if v_target_membership.role <> 'instructor' then
    raise object_not_in_prerequisite_state using message = 'course_owner_target_must_be_instructor';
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
    raise invalid_parameter_value using message = 'invalid_course_membership_role';
  end if;

  if p_new_role = 'owner' then
    raise object_not_in_prerequisite_state using message = 'course_owner_transfer_required';
  end if;

  perform 1 from public.courses as course where course.id = p_course_id for update;
  if not found then
    raise no_data_found using message = 'course_not_found';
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
    raise insufficient_privilege using message = 'course_membership_admin_required';
  end if;

  select membership.*
  into v_membership
  from public.course_memberships as membership
  where membership.course_id = p_course_id
    and membership.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'course_membership_not_found';
  end if;

  if v_actor_role = 'instructor' and v_membership.role <> 'learner' then
    raise insufficient_privilege using message = 'course_staff_admin_required';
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
      raise object_not_in_prerequisite_state using message = 'course_requires_active_owner';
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
   WHERE ((request_row.status = 'approved'::public.course_access_request_status) AND (course.status = 'published'::private.course_offering_status) AND (course.membership_verification = 'external_membership'::private.course_membership_verification) AND (access_row.state <> 'revoked'::private.external_course_access_state) AND (access_row.failure_code IS DISTINCT FROM 'invitation_expired'::text) AND (NOT (EXISTS ( SELECT 1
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
      JOIN private.course_access_requests r ON (((r.id = j.access_request_id) AND (r.status = 'approved'::public.course_access_request_status))))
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
    raise unique_violation using message = 'verified_identifier_conflict';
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
      raise unique_violation using message = 'verified_identifier_conflict';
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

CREATE OR REPLACE FUNCTION private.valid_assignment_semver (
  p_value text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(
    p_value = pg_catalog.btrim(p_value)
    and pg_catalog.char_length(p_value) between 5 and 255
    and p_value ~ '^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?$',
    false
  );
$function$;

ALTER FUNCTION "private"."valid_assignment_semver"(text) OWNER TO "ainigma_function_owner";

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
           WHERE (NOT private.valid_assignment_semver(regexp_replace(range_part.value, '^(\^|~|>=|<=|>|<|=)?'::text, ''::text)))))));
END;

ALTER FUNCTION "private"."valid_assignment_semver_range"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_subpart_contract (
  p_type             private.assignment_subpart_type,
  p_weight           integer,
  p_normalizer       private.assignment_normalizer,
  p_verifier_kind    private.assignment_verifier_kind,
  p_max_answer_bytes integer,
  p_grading_mode     private.assignment_grading_mode  DEFAULT 'automatic'::private.assignment_grading_mode
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(p_weight >= 0 and (
    (p_type = 'bookmark' and p_weight = 0 and p_normalizer is null
      and p_verifier_kind is null and p_max_answer_bytes is null
      and p_grading_mode = 'automatic')
    or (p_grading_mode = 'automatic'
      and p_type in ('learner_answer', 'shared_answer')
      and (p_type <> 'shared_answer' or p_weight = 0)
      and p_normalizer is not null and p_verifier_kind is not null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
    or (p_grading_mode = 'manual'
      and p_type = 'learner_answer'
      and p_normalizer is null and p_verifier_kind is null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
  ), false);
$function$;

ALTER FUNCTION
  "private"."valid_assignment_subpart_contract"(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer,
  private.assignment_grading_mode) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_credit_rational (
  p_numerator   numeric,
  p_denominator numeric
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select private.valid_reduced_rational(p_numerator, p_denominator)
    and p_numerator <= p_denominator;
$function$;

ALTER FUNCTION "private"."valid_credit_rational"(numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_reduced_fraction (
  p_numerator   integer,
  p_denominator integer
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(
    p_numerator >= 0
    and p_denominator > 0
    and pg_catalog.gcd(p_numerator, p_denominator) = 1,
    false
  );
$function$;

ALTER FUNCTION "private"."valid_reduced_fraction"(integer, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_reduced_rational (
  p_numerator   numeric,
  p_denominator numeric
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(
    p_numerator >= 0
    and p_denominator > 0
    and p_numerator = pg_catalog.trunc(p_numerator)
    and p_denominator = pg_catalog.trunc(p_denominator)
    and pg_catalog.gcd(p_numerator, p_denominator) = 1,
    false
  );
$function$;

ALTER FUNCTION "private"."valid_reduced_rational"(numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_sha256_hex (
  p_value text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(p_value ~ '^[0-9a-f]{64}$', false);
$function$;

ALTER FUNCTION "private"."valid_sha256_hex"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_worker_lease_seconds (
  p_lease_seconds integer
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(p_lease_seconds between 30 and 3600, false);
$function$;

ALTER FUNCTION "private"."valid_worker_lease_seconds"(integer) OWNER TO "ainigma_function_owner";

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
    raise check_violation using message = 'bookmark_subpart_required';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_bookmark_subpart"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_assignment_grading_event()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_submission private.assignment_submissions%rowtype;
  v_reviewer_role private.course_membership_role;
  v_reviewer_status private.course_membership_status;
  v_course_status private.course_offering_status;
  v_current_assignment_version_id uuid;
  v_current_subpart_id uuid;
  v_current_max_points private.rational_value;
  v_expected_credit private.rational_value;
begin
  if new.event_kind <> 'review' then
    return new;
  end if;

  select submission.*
  into v_submission
  from private.assignment_submissions as submission
  where submission.submission_id = new.source_submission_id;

  if not found or row(
    new.profile_id,
    new.assignment_id,
    new.course_id,
    new.course_definition_key,
    new.course_definition_release_id,
    new.assignment_definition_id,
    new.assignment_version_id,
    new.assignment_key,
    new.generation_id,
    new.subpart_id,
    new.subpart_key,
    new.attempt_number
  ) is distinct from row(
    v_submission.profile_id,
    v_submission.assignment_id,
    v_submission.course_id,
    v_submission.course_definition_key,
    v_submission.course_definition_release_id,
    v_submission.assignment_definition_id,
    v_submission.assignment_version_id,
    v_submission.assignment_key,
    v_submission.generation_id,
    v_submission.subpart_id,
    v_submission.subpart_key,
    v_submission.attempt_number
  ) then
    raise check_violation using message = 'assignment_review_submission_mismatch';
  end if;

  select membership.role,
         membership.status,
         course.status,
         assignment.assignment_version_id,
         current_subpart.id
  into v_reviewer_role,
       v_reviewer_status,
       v_course_status,
       v_current_assignment_version_id,
       v_current_subpart_id
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = new.reviewer_profile_id
  join private.assignments as assignment
    on assignment.id = new.assignment_id
   and assignment.course_id = course.id
  join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = new.subpart_key
  where course.id = new.course_id;

  if not found
    or v_reviewer_status <> 'active'
    or v_reviewer_role not in ('owner', 'instructor')
    or new.reviewer_role <> v_reviewer_role
    or v_course_status = 'archived'
  then
    raise check_violation using message = 'assignment_review_contract_mismatch';
  end if;

  v_current_max_points := private.assignment_version_subpart_points(
    v_current_assignment_version_id,
    v_current_subpart_id,
    1,
    1
  );

  if new.points_awarded_numerator * (v_current_max_points).denominator
    > (v_current_max_points).numerator * new.points_awarded_denominator
  then
    raise check_violation using message = 'assignment_review_contract_mismatch';
  end if;

  v_expected_credit := case
    when not new.review_completed
      then row(0::numeric, 1::numeric)::private.rational_value
    when (v_current_max_points).numerator = 0
      then row(1::numeric, 1::numeric)::private.rational_value
    else private.reduce_rational(
      new.points_awarded_numerator * (v_current_max_points).denominator,
      new.points_awarded_denominator * (v_current_max_points).numerator
    )
  end;

  if new.credit_numerator <> (v_expected_credit).numerator
    or new.credit_denominator <> (v_expected_credit).denominator
  then
    raise check_violation using message = 'assignment_review_contract_mismatch';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_grading_event"() OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.validate_assignment_submission_grading_mode()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_grading_mode private.assignment_grading_mode;
begin
  select subpart.grading_mode
  into v_grading_mode
  from private.assignment_version_subparts as subpart
  where subpart.id = new.subpart_id
    and subpart.assignment_version_id = new.assignment_version_id
    and subpart.assignment_definition_id = new.assignment_definition_id
    and subpart.assignment_key = new.assignment_key
    and subpart.subpart_key = new.subpart_key;

  if not found then
    return new;
  end if;

  if (
    v_grading_mode = 'manual'
    and new.verdict not in ('submitted_for_review', 'invalid_format')
  ) or (
    v_grading_mode = 'automatic'
    and new.verdict = 'submitted_for_review'
  ) then
    raise check_violation using message = 'assignment_submission_grading_mode_mismatch';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_submission_grading_mode"() OWNER TO "ainigma_function_owner";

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
        or subpart.grading_mode is distinct from new.grading_mode
        or subpart.normalizer is distinct from new.normalizer
        or subpart.verifier_kind is distinct from new.verifier_kind)
  ) then
    raise sqlstate 'PT409' using message = 'assignment_subpart_identity_conflict';
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_subpart_publication"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.weighted_points (
  p_points_numerator   numeric,
  p_points_denominator numeric,
  p_weight             numeric,
  p_total_weight       numeric,
  p_credit_numerator   numeric,
  p_credit_denominator numeric
)
  RETURNS private.rational_value
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
  select case
    when p_points_numerator = 0 or p_weight = 0 or p_credit_numerator = 0
      then row(0::numeric, 1::numeric)::private.rational_value
    else private.reduce_rational(
      p_points_numerator * p_weight * p_credit_numerator,
      p_points_denominator * p_total_weight * p_credit_denominator
    )
  end;
$function$;

ALTER FUNCTION "private"."weighted_points"(numeric, numeric, numeric, numeric, numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.add_course_roster_allowlist_entry (
  p_course_route_key text,
  p_identifier_kind  public.course_roster_identifier_kind,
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
  v_enrollment_mode public.course_enrollment_mode;
  v_membership_verification private.course_membership_verification;
  v_identifier_kind private.course_roster_identifier_kind;
  v_identifier_value private.normalized_identifier_value;
  v_allowlist_id uuid;
  v_auto_approved_request_ids uuid[] := '{}'::uuid[];
  v_skipped_request_count integer := 0;
  v_pending record;
begin
  if p_identifier_kind is null then
    raise sqlstate 'PT400' using message = 'invalid_allowlist_identifier_kind';
  end if;

  if p_identifier_value is null then
    raise sqlstate 'PT400' using message = 'allowlist_identifier_required';
  end if;

  v_identifier_kind := p_identifier_kind::text::private.course_roster_identifier_kind;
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update of course;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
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
    'staff_api',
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
          'Course access request approved from staff-managed allowlist'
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
    'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
    'identifier_kind', v_identifier_kind::text,
    'identifier_issuer', v_provider_issuer::text,
    'identifier_scheme_version', 1,
    'auto_approved_request_ids', to_jsonb(v_auto_approved_request_ids),
    'auto_approved_request_count', cardinality(v_auto_approved_request_ids),
    'skipped_request_count', v_skipped_request_count
  );
end
$function$;

ALTER FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.approve_course_access_requests (
  p_course_route_key text,
  p_request_ids      uuid[] DEFAULT NULL::uuid[]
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update of course;
  if v_course_id is null or not private.has_course_role(v_course_id, array['owner', 'instructor']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_request_ids is not null and exists (
    select 1 from private.course_access_requests as request_row
    where request_row.id = any (p_request_ids) and request_row.course_id <> v_course_id
  ) then
    raise sqlstate 'PT400' using message = 'request_course_mismatch';
  end if;

  if p_request_ids is not null and exists (
    select 1
    from private.course_access_requests as request_row
    where request_row.id = any (p_request_ids)
      and request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and request_row.requested_role <> 'learner'
  ) then
    raise sqlstate 'PT403' using message = 'learner_access_requests_only';
  end if;

  if v_membership_verification = 'external_membership'
    and exists (
    select 1
    from private.course_access_requests as request_row
    where request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and request_row.requested_role = 'learner'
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
      and request_row.requested_role = 'learner'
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
        'Course access request approved by course staff'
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

CREATE OR REPLACE FUNCTION public.clear_my_activity (
  p_through_event_id bigint
)
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_cleared_through_event_id bigint;
begin
  if p_through_event_id is null or p_through_event_id <= 0 then
    raise sqlstate 'PT400' using message = 'invalid_activity_cursor';
  end if;

  perform 1
  from private.learner_activity_events as activity
  where activity.profile_id = v_profile_id
    and activity.event_id = p_through_event_id;

  if not found then
    raise sqlstate 'PT404' using message = 'activity_not_found';
  end if;

  insert into private.learner_activity_inbox_states as inbox (
    profile_id,
    cleared_through_event_id
  )
  values (v_profile_id, p_through_event_id)
  on conflict (profile_id) do update
  set cleared_through_event_id = greatest(
    inbox.cleared_through_event_id,
    excluded.cleared_through_event_id
  )
  where inbox.cleared_through_event_id < excluded.cleared_through_event_id
  returning inbox.cleared_through_event_id into v_cleared_through_event_id;

  if found then
    perform private.send_learner_activity_broadcast(
      v_profile_id,
      v_cleared_through_event_id
    );
  else
    select inbox.cleared_through_event_id
    into strict v_cleared_through_event_id
    from private.learner_activity_inbox_states as inbox
    where inbox.profile_id = v_profile_id;
  end if;

  return v_cleared_through_event_id;
end
$function$;

ALTER FUNCTION "public"."clear_my_activity"(bigint) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.extend_assignment_group_deadline (
  p_course_route_key  text,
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
  v_instance record;
  v_cleanup_delay integer;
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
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
    select (select course.offering_key from public.courses as course where course.id = v_course_id),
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

  -- Preserve one durable cleanup delivery per incarnation while moving its
  -- visibility to the earlier of the hard instance lifetime and extended deadline.
  for v_instance in
    select instance.instance_id, instance.expires_at,
      assignment.id as assignment_id, instance.profile_id
    from private.assignment_instances as instance
    join private.assignments as assignment
      on assignment.id = instance.assignment_id
     and assignment.course_id = instance.course_id
    where assignment.assignment_group_id = v_group_id
      and instance.course_id = v_course_id
      and instance.state = 'ready'
      and (p_target_profile_id is null or instance.profile_id = p_target_profile_id)
  loop
    v_cleanup_delay := greatest(1, ceil(extract(epoch from
      least(
        v_instance.expires_at,
        private.effective_assignment_deadline(
          v_instance.assignment_id, v_course_id, v_instance.profile_id
        )
      ) - clock_timestamp()
    ))::integer);
    perform private.ensure_assignment_instance_cleanup(v_instance.instance_id, v_cleanup_delay);
  end loop;

  return query
  select (select course.offering_key from public.courses as course where course.id = v_course_id),
         v_group_key::text,
         v_event.target_profile_id,
         v_event.effective_deadline,
         v_event.id,
         v_event.created_at;
end
$function$;

ALTER FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_course_assignment_submission (
  p_course_route_key text,
  p_submission_id    uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    learner_display_name                 text,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_answer                     text,
    answer_available                     boolean,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_profile_id                  uuid,
    reviewer_display_name                text,
    reviewer_role                        private.course_membership_role,
    reviewed_at                          timestamp with time zone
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  select detail.submission_id,
         detail.profile_id,
         learner.display_name,
         detail.assignment_id,
         detail.assignment_key::text,
         detail.assignment_version::text,
         detail.subpart_key::text,
         detail.grading_mode,
         detail.verdict,
         detail.automatic_points_awarded_numerator::text,
         detail.automatic_points_awarded_denominator::text,
         detail.attempt_number,
         detail.generation_id,
         detail.submitted_answer,
         detail.answer_available,
         detail.submitted_at,
         detail.current_completed,
         detail.current_points_awarded_numerator::text,
         detail.current_points_awarded_denominator::text,
         detail.completion_source,
         detail.review_event_id,
         detail.review_completed,
         detail.review_credit_numerator::text,
         detail.review_credit_denominator::text,
         detail.review_points_awarded_numerator::text,
         detail.review_points_awarded_denominator::text,
         detail.review_feedback,
         detail.reviewer_profile_id,
         reviewer.display_name,
         detail.reviewer_role,
         detail.reviewed_at
  from private.assignment_submission_detail(p_submission_id) as detail
  join public.profiles as learner on learner.id = detail.profile_id
  left join public.profiles as reviewer on reviewer.id = detail.reviewer_profile_id
  where detail.course_id = v_course_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;
end
$function$;

ALTER FUNCTION "public"."get_course_assignment_submission"(text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_download (
  p_assignment_id uuid,
  p_output_id     uuid
)
  RETURNS TABLE (
    output_id     uuid,
    output_key    text,
    download_name text,
    media_type    text,
    object_ref    text,
    object_digest text,
    size_bytes    bigint
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
begin
  return query
  select output.output_id,
         output.output_key,
         coalesce(output.download_name::text, output.output_key),
         coalesce(output.media_type::text, 'application/octet-stream'),
         output.object_ref,
         output.object_digest,
         output.size_bytes
  from private.assignment_generation_outputs as output
  join private.assignment_generations as generation
    on generation.generation_id = output.generation_id
  join private.assignment_generation_artifacts as artifact
    on artifact.generation_id = output.generation_id
  join private.assignments as assignment
    on assignment.id = output.assignment_id
   and assignment.assignment_version_id = generation.assignment_version_id
   and assignment.availability = 'enabled'
  join public.courses as course
    on course.id = output.course_id
   and course.status = 'published'
  join public.course_memberships as membership
    on membership.course_id = output.course_id
   and membership.profile_id = v_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where output.output_id = p_output_id
    and output.assignment_id = p_assignment_id
    and output.output_kind = 'download'
    and output.profile_id = v_profile_id
    and generation.slot = 'current'
    and generation.status = 'ready';

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_output_not_found';
  end if;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_download"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_generation (
  p_assignment_id uuid
)
  RETURNS TABLE (
    assignment_id              uuid,
    assignment_key             text,
    current_generation_id      uuid,
    current_status             private.assignment_generation_status,
    current_assignment_version text,
    current_backend            private.assignment_backend,
    pending_generation_id      uuid,
    pending_status             private.assignment_generation_status,
    pending_assignment_version text,
    pending_backend            private.assignment_backend,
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
         current_generation.status,
         current_version.assignment_version::text,
         current_generation.backend,
         pending_generation.generation_id,
         pending_generation.status,
         pending_version.assignment_version::text,
         pending_generation.backend,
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
    state                    private.assignment_instance_state,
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
    version.assignment_version::text, instance.state, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host, instance.connection_port
  from private.assignment_instances as instance
  join private.assignments as assignment on assignment.id = instance.assignment_id and assignment.course_id = instance.course_id
  join private.assignment_versions as version on version.id = assignment.assignment_version_id
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_instance"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_outputs (
  p_assignment_id uuid
)
  RETURNS TABLE (
    generation_id    uuid,
    output_id        uuid,
    output_key       text,
    output_kind      private.assignment_generation_output_kind,
    download_name    text,
    media_type       text,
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
  select output.generation_id, output.output_id, output.output_key, output.output_kind,
    case when output.output_kind = 'download'
      then coalesce(output.download_name::text, output.output_key)
    end,
    case when output.output_kind = 'download'
      then coalesce(output.media_type::text, 'application/octet-stream')
    end,
    output.object_digest, output.size_bytes, output.instruction_data
  from private.assignment_generation_outputs as output
  join private.assignment_generations as generation on generation.generation_id = output.generation_id
  join private.assignment_generation_artifacts as artifact on artifact.generation_id = output.generation_id
  join private.assignments as assignment
    on assignment.id = output.assignment_id
   and assignment.assignment_version_id = generation.assignment_version_id
   and assignment.availability = 'enabled'
  join public.courses as course
    on course.id = output.course_id
   and course.status = 'published'
  where output.profile_id = v_profile_id and output.assignment_id = p_assignment_id
    and generation.slot = 'current' and generation.status = 'ready'
  order by output.output_key;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_outputs"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_progress (
  p_course_route_key text,
  p_assignment_key   text
)
  RETURNS TABLE (
    assignment_id                      uuid,
    assignment_key                     text,
    assignment_version                 text,
    subpart_key                        text,
    subpart_type                       private.assignment_subpart_type,
    required                           boolean,
    weight                             integer,
    available_points_numerator         text,
    available_points_denominator       text,
    earned_points_numerator            text,
    earned_points_denominator          text,
    completed                          boolean,
    completion_source                  private.assignment_completion_source,
    bookmarked                         boolean,
    effective_deadline                 timestamp with time zone,
    generation_locked                  boolean,
    progress_status                    private.assignment_progress_status,
    required_subparts_completed        integer,
    required_subparts_total            integer,
    earned_points_total_numerator      text,
    earned_points_total_denominator    text,
    available_points_total_numerator   text,
    available_points_total_denominator text,
    required_progress_percent          integer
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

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
           private.rational_sum(
             rows.earned_points_numerator,
             rows.earned_points_denominator
           ) as earned_total,
           private.rational_sum(
             rows.available_points_numerator,
             rows.available_points_denominator
           ) as available_total,
           coalesce((select activity.has_activity from activity), false) as has_activity
    from subpart_rows as rows
  )
  select v_assignment_id,
         v_assignment_key::text,
         v_assignment_version::text,
         rows.subpart_key::text,
         rows.subpart_type,
         rows.is_required,
         rows.weight,
         rows.available_points_numerator::text,
         rows.available_points_denominator::text,
         rows.earned_points_numerator::text,
         rows.earned_points_denominator::text,
         rows.completed,
         rows.completion_source,
         rows.bookmarked,
         v_effective_deadline,
         coalesce(state.generation_locked_at is not null, false),
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
         summary.required_completed,
         summary.required_total,
         (summary.earned_total).numerator::text,
         (summary.earned_total).denominator::text,
         (summary.available_total).numerator::text,
         (summary.available_total).denominator::text,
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

CREATE OR REPLACE FUNCTION public.get_my_assignment_submission (
  p_submission_id uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_answer                     text,
    answer_available                     boolean,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_role                        private.course_membership_role,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  return query
  select detail.submission_id,
         detail.assignment_id,
         detail.assignment_key::text,
         detail.assignment_version::text,
         detail.subpart_key::text,
         detail.grading_mode,
         detail.verdict,
         detail.automatic_points_awarded_numerator::text,
         detail.automatic_points_awarded_denominator::text,
         detail.attempt_number,
         detail.generation_id,
         detail.submitted_answer,
         detail.answer_available,
         detail.submitted_at,
         detail.current_completed,
         detail.current_points_awarded_numerator::text,
         detail.current_points_awarded_denominator::text,
         detail.completion_source,
         detail.review_event_id,
         detail.review_completed,
         detail.review_credit_numerator::text,
         detail.review_credit_denominator::text,
         detail.review_points_awarded_numerator::text,
         detail.review_points_awarded_denominator::text,
         detail.review_feedback,
         detail.reviewer_role,
         detail.reviewed_at
  from private.assignment_submission_detail(p_submission_id) as detail
  join public.course_memberships as membership
    on membership.course_id = detail.course_id
   and membership.profile_id = detail.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where detail.profile_id = v_actor_profile_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_submission"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_workspace_status (
  p_assignment_id uuid
)
  RETURNS TABLE (
    assignment_id      uuid,
    assignment_key     text,
    assignment_version text,
    has_instance       boolean,
    workspace_state    public.assignment_workspace_state,
    generation_id      uuid,
    instance_id        uuid,
    requested_at       timestamp with time zone,
    failure_code       text,
    support_reference  text
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_assignment record;
  v_generation private.assignment_generations%rowtype;
  v_instance private.assignment_instances%rowtype;
  v_build_status private.assignment_generation_operation_status;
  v_provision_status private.assignment_generation_operation_status;
  v_workspace_state public.assignment_workspace_state;
  v_failure_code text;
begin
  select assignment.id,
         assignment.assignment_key,
         assignment.assignment_version_id,
         version.assignment_version,
         version.backend
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.availability = 'enabled'
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
   and version.backend in ('artifact', 'instance')
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id
    and course.status = 'published';

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  -- A pending replacement is what the learner is waiting for. Otherwise the
  -- current usable generation wins over historical terminal attempts.
  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.assignment_version_id = v_assignment.assignment_version_id
    and generation.backend = v_assignment.backend
  order by case generation.slot
      when 'pending' then 0
      when 'current' then 1
      else 2
    end,
    generation.requested_at desc,
    generation.generation_id desc
  limit 1;

  if not found then
    return query select
      v_assignment.id,
      v_assignment.assignment_key::text,
      v_assignment.assignment_version::text,
      v_assignment.backend = 'instance',
      'not_started'::public.assignment_workspace_state,
      null::uuid,
      null::uuid,
      null::timestamptz,
      null::text,
      null::text;
    return;
  end if;

  select operation.status
  into v_build_status
  from private.assignment_generation_operations as operation
  where operation.generation_id = v_generation.generation_id
    and operation.operation_kind = 'build_assignment_artifact';

  if v_assignment.backend = 'artifact' then
    if v_generation.status = 'ready' and v_generation.slot = 'current' then
      v_workspace_state := 'ready';
    elsif v_generation.status = 'failed' then
      v_workspace_state := 'failed';
      v_failure_code := 'artifact_build_failed';
    elsif v_generation.status in ('cancelled', 'superseded') then
      v_workspace_state := 'stopped';
    else
      v_workspace_state := 'building';
    end if;
  else
    select instance.*
    into v_instance
    from private.assignment_instances as instance
    where instance.generation_id = v_generation.generation_id;

    select operation.status
    into v_provision_status
    from private.assignment_generation_operations as operation
    where operation.generation_id = v_generation.generation_id
      and operation.operation_kind = 'provision_instance';

    if v_instance.state = 'ready' and v_instance.expires_at > statement_timestamp() then
      v_workspace_state := 'ready';
    elsif v_instance.state = 'cleanup_pending'
      or (v_instance.state = 'ready' and v_instance.expires_at <= statement_timestamp())
    then
      v_workspace_state := 'stopping';
    elsif v_instance.state = 'provisioning' or v_provision_status = 'claimed' then
      v_workspace_state := 'provisioning';
    elsif v_generation.status = 'failed' then
      v_workspace_state := 'failed';
      v_failure_code := case
        when v_provision_status = 'failed' then 'instance_provision_failed'
        when v_build_status = 'failed' then 'artifact_build_failed'
        else 'workspace_failed'
      end;
    elsif v_generation.status in ('cancelled', 'superseded')
      or v_instance.state = 'stopped'
      or v_generation.status = 'ready'
    then
      v_workspace_state := 'stopped';
    elsif v_provision_status = 'queued' or v_build_status = 'completed' then
      v_workspace_state := 'waiting_for_capacity';
    else
      v_workspace_state := 'building';
    end if;
  end if;

  return query select
    v_assignment.id,
    v_assignment.assignment_key::text,
    v_assignment.assignment_version::text,
    v_assignment.backend = 'instance',
    v_workspace_state,
    v_generation.generation_id,
    v_instance.instance_id,
    v_generation.requested_at,
    v_failure_code,
    case when v_workspace_state = 'failed'
      then v_generation.generation_id::text
      else null
    end;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_workspace_status"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_challenge_connection_status()
  RETURNS TABLE (
    assignment_id            uuid,
    assignment_key           text,
    instance_state           private.assignment_instance_state,
    connection_host          text,
    connection_port          integer,
    challenge_enabled        boolean,
    max_concurrent_sessions  integer,
    remaining_admissions     integer,
    retry_at                 timestamp with time zone,
    session_duration_seconds integer,
    idle_timeout_seconds     integer,
    max_input_bytes          bigint,
    max_output_bytes         bigint,
    last_outcome             text,
    last_outcome_at          timestamp with time zone,
    bucket_capacity          integer,
    refill_tokens            integer,
    refill_period_seconds    integer,
    rolling_hour_limit       integer
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select
    assignment.id,
    assignment.assignment_key::text,
    instance.state,
    instance.connection_host,
    instance.connection_port,
    policy.enabled,
    policy.max_concurrent_sessions::integer,
    greatest(0, least(
      policy.rolling_hour_limit::integer - coalesce(recent.admissions, 0)::integer,
      floor(least(
        policy.bucket_capacity::numeric,
        coalesce(accounting.bucket_tokens, policy.bucket_capacity::numeric)
          + greatest(0::numeric, extract(epoch from clock_timestamp() - coalesce(
              accounting.bucket_updated_at, clock_timestamp()
            )))
            * policy.refill_tokens::numeric / policy.refill_period_seconds::numeric
      ))::integer
    )),
    case
      when accounting.restriction_until > clock_timestamp() then accounting.restriction_until
      when coalesce(recent.admissions, 0) >= policy.rolling_hour_limit then recent.retry_at
      else null
    end,
    policy.session_duration_seconds::integer,
    policy.idle_timeout_seconds::integer,
    policy.max_input_bytes,
    policy.max_output_bytes,
    latest.outcome,
    latest.updated_at,
    policy.bucket_capacity::integer,
    policy.refill_tokens::integer,
    policy.refill_period_seconds::integer,
    policy.rolling_hour_limit::integer
  from private.assignment_instances as instance
  join private.assignments as assignment
    on assignment.id = instance.assignment_id
   and assignment.course_id = instance.course_id
  join private.assignment_ingress_policies as policy
    on policy.assignment_id = assignment.id
   and policy.revision = assignment.ingress_policy_revision
  join public.course_memberships as membership
    on membership.course_id = instance.course_id
   and membership.profile_id = instance.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  left join private.assignment_ingress_accounting as accounting
    on accounting.profile_id = instance.profile_id
   and accounting.assignment_id = instance.assignment_id
  left join lateral (
    select count(*) as admissions, min(session.admitted_at) + interval '1 hour' as retry_at
    from private.challenge_ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.assignment_id = instance.assignment_id
      and session.admitted_at > clock_timestamp() - interval '1 hour'
  ) as recent on true
  left join lateral (
    select session.outcome, session.updated_at
    from private.challenge_ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.assignment_id = instance.assignment_id
      and session.outcome is not null
    order by session.admitted_at desc, session.session_id
    limit 1
  ) as latest on true
  where instance.profile_id = private.current_profile_id()
    and instance.state in ('provisioning', 'ready', 'cleanup_pending')
$function$;

ALTER FUNCTION "public"."get_my_challenge_connection_status"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_challenge_ticket()
  RETURNS TABLE (
    ticket     text,
    generation integer,
    created_at timestamp with time zone,
    rotated_at timestamp with time zone
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select credential.token, credential.generation::integer,
    credential.created_at, credential.rotated_at
  from private.learner_challenge_credentials as credential
  where credential.profile_id = private.current_profile_id()
    and credential.revoked_at is null
$function$;

ALTER FUNCTION "public"."get_my_challenge_ticket"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_course_progress (
  p_course_route_key text
)
  RETURNS TABLE (
    offering_key                 text,
    required_subparts_completed  integer,
    required_subparts_total      integer,
    earned_points_numerator      text,
    earned_points_denominator    text,
    available_points_numerator   text,
    available_points_denominator text,
    progress_percent             integer,
    progress_status              private.assignment_progress_status,
    locked_assignments           integer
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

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
           private.rational_sum(
             rows.earned_points_numerator,
             rows.earned_points_denominator
           ) as earned_total,
           private.rational_sum(
             rows.available_points_numerator,
             rows.available_points_denominator
           ) as available_total,
           coalesce(bool_or(rows.has_activity), false) as has_activity,
           count(distinct rows.assignment_id) filter (where rows.generation_locked)::integer as locked_count
    from subpart_rows as rows
  )
  select (select course.offering_key from public.courses as course where course.id = v_course_id),
         summary.required_completed,
         summary.required_total,
         (summary.earned_total).numerator::text,
         (summary.earned_total).denominator::text,
         (summary.available_total).numerator::text,
         (summary.available_total).denominator::text,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end,
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
         summary.locked_count
  from summary;
end
$function$;

ALTER FUNCTION "public"."get_my_course_progress"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_course_repository (
  p_course_route_key text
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
  v_course_status private.course_offering_status;
  v_repository_available boolean;
  v_repository private.course_repository_provisioning%rowtype;
begin
  select
    course.id,
    course.status,
    exists (
      select 1
      from private.course_definition_external_groups as external_group
      where external_group.course_definition_key = course.course_definition_key
    )
  into v_course_id, v_course_status, v_repository_available
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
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
      'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
      'state', case
        when v_course_status = 'published' and v_repository_available then 'not_requested'
        else 'unavailable'
      end
    );
  end if;

  return jsonb_strip_nulls(jsonb_build_object(
    'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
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

CREATE OR REPLACE FUNCTION public.get_my_learning_workspace()
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_result jsonb;
begin
  with enrolled_courses as (
    select
      course.id,
      course.offering_key,
      course.course_definition_key,
      course.course_definition_release_id,
      course.starts_at,
      course.ends_at,
      course.status,
      membership.role
    from public.courses as course
    join public.course_memberships as membership
      on membership.course_id = course.id
     and membership.profile_id = v_profile_id
     and membership.status = 'active'
    where course.status in ('published', 'archived')
      or membership.role in ('owner', 'instructor')
  ),
  subpart_scores as (
    select course.id as course_id, score.*
    from enrolled_courses as course
    cross join lateral private.assignment_subpart_scores(v_profile_id, course.id) as score
  ),
  course_progress as (
    select
      course.id as course_id,
      count(*) filter (where score.is_required)::integer as required_total,
      count(*) filter (where score.is_required and score.completed)::integer as required_completed,
      private.rational_sum(
        score.earned_points_numerator,
        score.earned_points_denominator
      ) as earned_points,
      private.rational_sum(
        score.available_points_numerator,
        score.available_points_denominator
      ) as available_points,
      coalesce(bool_or(score.has_activity), false) as has_activity
    from enrolled_courses as course
    left join subpart_scores as score on score.course_id = course.id
    group by course.id
  ),
  assignment_progress as (
    select
      score.assignment_id,
      count(*) filter (where score.is_required)::integer as required_total,
      count(*) filter (where score.is_required and score.completed)::integer as required_completed,
      coalesce(bool_or(score.has_activity), false) as has_activity
    from subpart_scores as score
    group by score.assignment_id
  ),
  available_assignments as (
    select
      assignment.id,
      assignment.assignment_key,
      course.offering_key,
      course.course_definition_key,
      private.effective_assignment_deadline(
        assignment.id,
        course.id,
        v_profile_id
      ) as effective_deadline,
      private.assignment_progress_status(
        coalesce(progress.required_total, 0),
        coalesce(progress.required_completed, 0),
        coalesce(progress.has_activity, false)
      ) as progress_status
    from enrolled_courses as course
    join private.assignments as assignment on assignment.course_id = course.id
    left join assignment_progress as progress on progress.assignment_id = assignment.id
    where course.status = 'published'
      and course.role = 'learner'
      and assignment.availability = 'enabled'
  )
  select jsonb_build_object(
    'as_of', current_timestamp,
    'courses', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', course.offering_key,
            'course_definition_key', course.course_definition_key,
            'course_definition_release_id', course.course_definition_release_id,
            'starts_at', course.starts_at,
            'ends_at', course.ends_at,
            'required_activities_completed', progress.required_completed,
            'required_activities_total', progress.required_total,
            'earned_points_numerator', (progress.earned_points).numerator::text,
            'earned_points_denominator', (progress.earned_points).denominator::text,
            'available_points_numerator', (progress.available_points).numerator::text,
            'available_points_denominator', (progress.available_points).denominator::text,
            'progress_percent', case
              when progress.required_total = 0 then null
              else (progress.required_completed::bigint * 100 / progress.required_total)::integer
            end,
            'progress_status', private.assignment_progress_status(
              progress.required_total,
              progress.required_completed,
              progress.has_activity
            )
          )
          order by course.offering_key
        )
        from enrolled_courses as course
        join course_progress as progress on progress.course_id = course.id
      ),
      '[]'::jsonb
    ),
    'announcements', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', announcement.id,
            'offering_key', announcement.offering_key,
            'course_definition_key', announcement.course_definition_key,
            'title', announcement.title,
            'published_at', announcement.published_at
          )
          order by announcement.published_at desc, announcement.id desc
        )
        from (
          select
            announcement.id,
            course.offering_key,
            course.course_definition_key,
            announcement.title,
            announcement.published_at
          from private.course_announcements as announcement
          join enrolled_courses as course on course.id = announcement.course_id
          order by announcement.published_at desc, announcement.id desc
          limit 20
        ) as announcement
      ),
      '[]'::jsonb
    ),
    'assignments', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', assignment.id,
            'offering_key', assignment.offering_key,
            'course_definition_key', assignment.course_definition_key,
            'assignment_key', assignment.assignment_key,
            'effective_deadline', assignment.effective_deadline,
            'progress_status', assignment.progress_status
          )
          order by assignment.effective_deadline nulls last,
            assignment.offering_key, assignment.assignment_key
        )
        from available_assignments as assignment
      ),
      '[]'::jsonb
    ),
    'activity', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'event_id', activity.event_id,
            'offering_key', activity.offering_key,
            'course_definition_key', activity.course_definition_key,
            'assignment_id', activity.assignment_id,
            'assignment_key', activity.assignment_key,
            'activity_kind', activity.activity_kind,
            'occurred_at', activity.occurred_at,
            'is_cleared', activity.is_cleared
          )
          order by activity.event_id desc
        )
        from public.list_my_activity(null, 50) as activity
      ),
      '[]'::jsonb
    )
  )
  into v_result;

  return v_result;
end
$function$;

ALTER FUNCTION "public"."get_my_learning_workspace"() OWNER TO "ainigma_function_owner";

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
    enrollment_mode              public.course_enrollment_mode,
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
    course.enrollment_mode,
    course.starts_at,
    course.ends_at,
    course.external_url
  from public.courses as course
  where course.status = 'published';
$function$;

ALTER FUNCTION "public"."list_available_courses"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_access_requests (
  p_course_route_key     text,
  p_status               public.course_access_request_status DEFAULT 'pending'::public.course_access_request_status,
  p_authorization_filter text                                DEFAULT NULL::text
)
  RETURNS TABLE (
    request_id            uuid,
    offering_key          text,
    display_name          text,
    external_user_id      text,
    external_user_handle  text,
    verified_email        text,
    reason                text,
    status                public.course_access_request_status,
    authorization_status  private.course_access_authorization_status,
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
  v_authorization_filter private.course_access_authorization_status;
begin
  select course.id, organization.provider_issuer
  into v_course_id, v_provider_issuer
  from public.courses as course
  join private.course_definition_external_groups as organization
    on organization.course_definition_key = course.course_definition_key
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if v_course_id is null or not private.has_course_role(v_course_id, array['owner', 'instructor']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_authorization_filter is not null then
    begin
      v_authorization_filter := p_authorization_filter::private.course_access_authorization_status;
    exception
      when invalid_text_representation then
        raise sqlstate 'PT400' using message = 'invalid_authorization_filter';
    end;
  end if;

  return query
  select
    request_row.id,
    course.offering_key,
    profile.display_name,
    private.unique_active_profile_identifier(
      request_row.requester_profile_id,
      'external_user_id',
      v_provider_issuer
    ),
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
    authz.status,
    request_row.requested_at,
    request_row.decided_at,
    access_row.state
  from private.course_access_requests as request_row
  join public.courses as course on course.id = request_row.course_id
  join public.profiles as profile on profile.id = request_row.requester_profile_id
  left join private.external_course_access as access_row on access_row.access_request_id = request_row.id
  cross join lateral (
    select case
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
    end::private.course_access_authorization_status as status
  ) as authz
  where request_row.course_id = v_course_id
    and request_row.requested_role = 'learner'
    and (p_status is null or request_row.status = p_status)
    and (
      v_authorization_filter is null
      or v_authorization_filter = authz.status
    )
  order by request_row.requested_at;
end
$function$;

ALTER FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_course_assignment_grades (
  p_course_route_key text,
  p_assignment_key   text    DEFAULT NULL::text,
  p_cursor_event_id  bigint  DEFAULT NULL::bigint,
  p_limit            integer DEFAULT 50
)
  RETURNS TABLE (
    profile_id                   uuid,
    learner_display_name         text,
    assignment_id                uuid,
    assignment_key               text,
    assignment_version           text,
    subpart_key                  text,
    required                     boolean,
    weight                       integer,
    available_points_numerator   text,
    available_points_denominator text,
    earned_points_numerator      text,
    earned_points_denominator    text,
    credit_numerator             text,
    credit_denominator           text,
    completion_source            private.assignment_completion_source,
    generation_id                uuid,
    grading_event_id             bigint,
    attempt_number               integer,
    verified_at                  timestamp with time zone,
    effective_deadline           timestamp with time zone,
    generation_locked            boolean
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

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
         subpart.weight::integer,
         available_points.numerator::text,
         available_points.denominator::text,
         earned_points.numerator::text,
         earned_points.denominator::text,
         progress.credit_numerator::text,
         progress.credit_denominator::text,
         progress.source::text::private.assignment_completion_source,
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
  cross join lateral private.assignment_version_subpart_points(
    assignment.assignment_version_id,
    subpart.id,
    1,
    1
  ) as available_points
  cross join lateral private.assignment_version_subpart_points(
    assignment.assignment_version_id,
    subpart.id,
    progress.credit_numerator,
    progress.credit_denominator
  ) as earned_points
  join private.assignment_grading_events as event_row
    on event_row.grading_event_id = progress.source_grading_event_id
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
  p_course_route_key     text,
  p_assignment_key       text                     DEFAULT NULL::text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    learner_display_name                 text,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    reviewed_at                          timestamp with time zone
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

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
         submitted_subpart.grading_mode,
         submission.verdict,
         submission.points_awarded_numerator::text,
         submission.points_awarded_denominator::text,
         submission.attempt_number::integer,
         submission.generation_id,
         submission.submitted_at,
         progress.profile_id is not null,
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).numerator::text, '0'),
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).denominator::text, '1'),
         progress.source::text::private.assignment_completion_source,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator::text,
         review.credit_denominator::text,
         review.points_awarded_numerator::text,
         review.points_awarded_denominator::text,
         review.created_at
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
  join private.assignment_version_subparts as submitted_subpart
    on submitted_subpart.id = submission.subpart_id
   and submitted_subpart.assignment_version_id = submission.assignment_version_id
   and submitted_subpart.assignment_definition_id = submission.assignment_definition_id
   and submitted_subpart.assignment_key = submission.assignment_key
   and submitted_subpart.subpart_key = submission.subpart_key
  left join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = submission.subpart_key
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = submission.profile_id
   and progress.assignment_id = submission.assignment_id
   and progress.course_id = submission.course_id
   and progress.subpart_key = submission.subpart_key
  left join lateral (
    select event_row.*
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.source_submission_id = submission.submission_id
    order by event_row.grading_event_id desc
    limit 1
  ) as review on true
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
  p_course_route_key text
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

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

CREATE OR REPLACE FUNCTION public.list_my_activity (
  p_before_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    event_id              bigint,
    offering_key          text,
    course_definition_key text,
    assignment_id         uuid,
    assignment_key        text,
    activity_kind         private.learner_activity_kind,
    occurred_at           timestamp with time zone,
    is_cleared            boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
begin
  if p_limit is null or p_limit not between 1 and 100 then
    raise sqlstate 'PT400' using message = 'invalid_activity_page_size';
  end if;

  if p_before_event_id is not null and p_before_event_id <= 0 then
    raise sqlstate 'PT400' using message = 'invalid_activity_cursor';
  end if;

  return query
  select
    activity.event_id,
    course.offering_key,
    course.course_definition_key,
    activity.assignment_id,
    coalesce(generation.assignment_key, assignment.assignment_key)::text,
    activity.event_kind,
    activity.occurred_at,
    activity.event_id <= coalesce(inbox.cleared_through_event_id, 0)
  from private.learner_activity_events as activity
  left join private.assignment_generations as generation
    on generation.generation_id = activity.generation_id
   and generation.profile_id = activity.profile_id
   and generation.assignment_id = activity.assignment_id
   and generation.course_id = activity.course_id
  left join private.assignments as assignment
    on assignment.id = activity.assignment_id
   and assignment.course_id = activity.course_id
  join public.courses as course
    on course.id = activity.course_id
  join public.course_memberships as membership
    on membership.course_id = activity.course_id
   and membership.profile_id = activity.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  left join private.learner_activity_inbox_states as inbox
    on inbox.profile_id = activity.profile_id
  where activity.profile_id = v_profile_id
    and (p_before_event_id is null or activity.event_id < p_before_event_id)
  order by activity.event_id desc
  limit p_limit;
end
$function$;

ALTER FUNCTION "public"."list_my_activity"(bigint, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_assignment_instances (
  p_course_route_key text,
  p_assignment_key   text DEFAULT NULL::text
)
  RETURNS TABLE (
    instance_id              uuid,
    assignment_id            uuid,
    assignment_key           text,
    assignment_version       text,
    state                    private.assignment_instance_state,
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
  if p_course_route_key is null then raise sqlstate 'PT400' using message = 'offering_key_required'; end if;
  v_profile_id := private.current_profile_id();
  select course.id into v_course_id from public.courses as course
  join public.course_memberships as membership on membership.course_id = course.id
    and membership.profile_id = v_profile_id and membership.role = 'learner' and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if p_assignment_key is not null then v_assignment_key := p_assignment_key::private.assignment_key; end if;
  return query
  select instance.instance_id, instance.assignment_id, assignment.assignment_key::text,
    version.assignment_version::text, instance.state, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host, instance.connection_port
  from private.assignment_instances as instance
  join private.assignments as assignment on assignment.id = instance.assignment_id and assignment.course_id = instance.course_id
  join private.assignment_versions as version on version.id = assignment.assignment_version_id
  where instance.profile_id = v_profile_id and instance.course_id = v_course_id
    and (v_assignment_key is null or assignment.assignment_key = v_assignment_key)
  order by instance.created_at desc, instance.instance_id;
end
$function$;

ALTER FUNCTION "public"."list_my_assignment_instances"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_assignment_submissions (
  p_course_route_key     text,
  p_assignment_key       text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id                        uuid,
    assignment_id                        uuid,
    assignment_key                       text,
    assignment_version                   text,
    subpart_key                          text,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_role                        private.course_membership_role,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_limit integer;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id, assignment.id
  into v_course_id, v_assignment_id
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select submission.submission_id,
         submission.assignment_id,
         submission.assignment_key::text,
         version.assignment_version::text,
         submission.subpart_key::text,
         submitted_subpart.grading_mode,
         submission.verdict,
         submission.points_awarded_numerator::text,
         submission.points_awarded_denominator::text,
         submission.attempt_number::integer,
         submission.generation_id,
         submission.submitted_at,
         progress.profile_id is not null,
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).numerator::text, '0'),
         coalesce((private.assignment_version_subpart_points(
           assignment.assignment_version_id,
           current_subpart.id,
           coalesce(progress.credit_numerator, 0),
           coalesce(progress.credit_denominator, 1)
         )).denominator::text, '1'),
         progress.source::text::private.assignment_completion_source,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator::text,
         review.credit_denominator::text,
         review.points_awarded_numerator::text,
         review.points_awarded_denominator::text,
         review.feedback,
         review.reviewer_role,
         review.created_at
  from private.assignment_submissions as submission
  join private.assignment_versions as version
    on version.id = submission.assignment_version_id
   and version.assignment_definition_id = submission.assignment_definition_id
   and version.assignment_key = submission.assignment_key
  join private.assignment_version_subparts as submitted_subpart
    on submitted_subpart.id = submission.subpart_id
   and submitted_subpart.assignment_version_id = submission.assignment_version_id
   and submitted_subpart.assignment_definition_id = submission.assignment_definition_id
   and submitted_subpart.assignment_key = submission.assignment_key
   and submitted_subpart.subpart_key = submission.subpart_key
  join private.assignments as assignment
    on assignment.id = submission.assignment_id
   and assignment.course_id = submission.course_id
  left join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = submission.subpart_key
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = submission.profile_id
   and progress.assignment_id = submission.assignment_id
   and progress.course_id = submission.course_id
   and progress.subpart_key = submission.subpart_key
  left join lateral (
    select event_row.*
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.source_submission_id = submission.submission_id
    order by event_row.grading_event_id desc
    limit 1
  ) as review on true
  where submission.profile_id = v_actor_profile_id
    and submission.course_id = v_course_id
    and submission.assignment_id = v_assignment_id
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

ALTER FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_course_access_requests()
  RETURNS TABLE (
    offering_key          text,
    course_definition_key text,
    request_id            uuid,
    status                public.course_access_request_status,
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
     course.course_definition_key,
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
    raise invalid_parameter_value using message = 'invalid_external_platform_webhook';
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
  p_course_route_key text,
  p_request_ids      uuid[] DEFAULT NULL::uuid[],
  p_decision_reason  text   DEFAULT NULL::text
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;
  if v_course_id is null or not private.has_course_role(v_course_id, array['owner', 'instructor']::private.course_membership_role[]) then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_request_ids is not null and exists (
    select 1
    from private.course_access_requests as request_row
    where request_row.id = any (p_request_ids)
      and request_row.course_id = v_course_id
      and request_row.status = 'pending'
      and request_row.requested_role <> 'learner'
  ) then
    raise sqlstate 'PT403' using message = 'learner_access_requests_only';
  end if;

  update private.course_access_requests as request_row
  set status = 'rejected', decided_at = clock_timestamp(), decided_by = v_actor_profile_id,
      decision_reason = nullif(btrim(p_decision_reason), '')
  where request_row.course_id = v_course_id
    and request_row.status = 'pending'
    and request_row.requested_role = 'learner'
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
    backend            private.assignment_backend,
    generation_id      uuid,
    status             private.assignment_generation_status,
    slot               private.assignment_generation_slot,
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
           v_existing_generation.backend,
           v_existing_generation.generation_id,
           v_existing_generation.status,
           v_existing_generation.slot,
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

  if v_backend = 'instance' then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(
        'pending-instance-generation:' || v_actor_profile_id::text,
        0
      )
    );

    if exists (
      select 1
      from private.assignment_generations as generation
      where generation.profile_id = v_actor_profile_id
        and generation.backend = 'instance'
        and generation.slot = 'pending'
    ) then
      raise sqlstate 'PT409' using message = 'instance_generation_already_pending';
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
  -- completed and promoted within this same transaction. Artifact and instance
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
         v_generation.backend,
         v_generation.generation_id,
         v_generation.status,
         v_generation.slot,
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
    control_kind                private.assignment_instance_control_kind,
    control_status              private.assignment_instance_control_status,
    successor_generation_id     uuid,
    successor_generation_status private.assignment_generation_status,
    instance_state              private.assignment_instance_state,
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
  v_instance private.assignment_instances%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_control private.assignment_instance_control_operations%rowtype;
  v_existing private.assignment_instance_control_operations%rowtype;
  v_version text;
  v_successor_generation_id uuid;
  v_successor_key private.assignment_idempotency_key;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_restart_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.assignment_idempotency_key;
  select instance.* into v_instance from private.assignment_instances as instance
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
  select control.* into v_existing from private.assignment_instance_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'restart' then
      raise sqlstate 'PT409' using message = 'instance_control_idempotency_conflict';
    end if;
    return query select * from private.assignment_instance_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  select generation.* into v_generation from private.assignment_generations as generation
  where generation.generation_id = v_instance.generation_id for update;
  if not found or v_generation.status <> 'ready' or v_generation.slot <> 'current' then
    raise sqlstate 'PT409' using message = 'instance_instance_not_current';
  end if;
  select state.* into v_state from private.assignment_learner_states as state
  where state.profile_id = v_profile_id and state.assignment_id = v_instance.assignment_id
    and state.course_id = v_instance.course_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;
  if v_instance.state = 'cleanup_pending' then
    raise sqlstate 'PT409' using message = 'instance_cleanup_pending';
  end if;
  if exists (select 1 from private.assignment_generations as generation
    where generation.profile_id = v_profile_id and generation.backend = 'instance' and generation.slot = 'pending') then
    raise sqlstate 'PT409' using message = 'instance_generation_already_pending';
  end if;
  select version.assignment_version::text into v_version from private.assignment_versions as version
  where version.id = v_generation.assignment_version_id;
  v_successor_key := ('restart-' || pg_catalog.md5(v_key::text || ':' || v_instance.instance_id::text))::private.assignment_idempotency_key;
  select successor.generation_id into v_successor_generation_id
  from public.request_assignment_generation(v_instance.assignment_id, v_version, v_successor_key::text) as successor;
  if v_instance.state = 'stopped' then
    insert into private.assignment_instance_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, successor_generation_id, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'restart', 'completed',
      v_successor_generation_id, v_key, clock_timestamp()
    ) returning * into v_control;
  else
    for v_existing in select control.* from private.assignment_instance_control_operations as control
      where control.instance_id = v_instance.instance_id and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed') for update
    loop
      update private.assignment_instance_control_operations as control
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'superseded by restart request'
      where control.control_operation_id = v_existing.control_operation_id;
    end loop;
    insert into private.assignment_instance_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, successor_generation_id, request_idempotency_key
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'restart', 'queued',
      v_successor_generation_id, v_key
    ) returning * into v_control;
    update private.assignment_instances as instance set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
    perform private.emit_assignment_instance_cleanup(v_control.control_operation_id, 0);
  end if;
  return query select * from private.assignment_instance_control_result(v_control.control_operation_id, v_profile_id);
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
    control_kind                private.assignment_instance_control_kind,
    control_status              private.assignment_instance_control_status,
    successor_generation_id     uuid,
    successor_generation_status private.assignment_generation_status,
    instance_state              private.assignment_instance_state,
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
  v_instance private.assignment_instances%rowtype;
  v_control private.assignment_instance_control_operations%rowtype;
  v_existing private.assignment_instance_control_operations%rowtype;
  v_pending_generation_id uuid;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, false)
  from private.assignment_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_stop_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.assignment_idempotency_key;
  select instance.* into v_instance from private.assignment_instances as instance
  join public.course_memberships as membership on membership.course_id = instance.course_id
    and membership.profile_id = instance.profile_id and membership.role = 'learner' and membership.status = 'active'
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
  select control.* into v_existing from private.assignment_instance_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'stop' then
      raise sqlstate 'PT409' using message = 'instance_control_idempotency_conflict';
    end if;
    return query select * from private.assignment_instance_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  for v_pending_generation_id in select generation.generation_id from private.assignment_generations as generation
    where generation.profile_id = v_profile_id and generation.assignment_id = v_instance.assignment_id
      and generation.course_id = v_instance.course_id and generation.backend = 'instance'
      and generation.slot = 'pending' for update
  loop perform private.cancel_assignment_instance_generation(v_pending_generation_id, 'stop requested'); end loop;
  if v_instance.state = 'stopped' then
    insert into private.assignment_instance_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'completed', v_key, clock_timestamp()
    ) returning * into v_control;
  else
    for v_existing in select control.* from private.assignment_instance_control_operations as control
      where control.instance_id = v_instance.instance_id and control.instance_incarnation = v_instance.instance_incarnation
        and control.status in ('queued', 'claimed') for update
    loop
      if v_existing.successor_generation_id is not null then
        perform private.cancel_assignment_instance_generation(v_existing.successor_generation_id, 'superseded by stop request');
      end if;
      update private.assignment_instance_control_operations as control
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'superseded by stop request'
      where control.control_operation_id = v_existing.control_operation_id;
    end loop;
    insert into private.assignment_instance_control_operations (
      generation_id, profile_id, assignment_id, course_id, instance_id, instance_incarnation,
      control_kind, status, request_idempotency_key
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.assignment_id, v_instance.course_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'queued', v_key
    ) returning * into v_control;
    update private.assignment_instances as instance
    set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
    perform private.emit_assignment_instance_cleanup(v_control.control_operation_id, 0);
  end if;
  return query select * from private.assignment_instance_control_result(v_control.control_operation_id, v_profile_id);
end
$function$;

ALTER FUNCTION "public"."request_assignment_instance_stop"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_course_access (
  p_course_route_key text,
  p_reason           text DEFAULT NULL::text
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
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
    return jsonb_build_object('state', 'active', 'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id));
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
      'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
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
    case when v_auto_approved then 'approved'::public.course_access_request_status
         else 'pending'::public.course_access_request_status end,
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
        'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
        'request_id', v_request.id
      );
    end if;

    perform private.start_external_course_access(v_request.id);

    return jsonb_build_object(
      'state', 'awaiting_external_access',
      'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
      'request_id', v_request.id
    );
  end if;

  return jsonb_build_object(
    'state', 'pending',
    'offering_key', (select course.offering_key from public.courses as course where course.id = v_course_id),
    'request_id', v_request.id
  );
end
$function$;

ALTER FUNCTION "public"."request_course_access"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_my_course_repository (
  p_course_route_key text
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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update;

  if v_course_id is null then
    raise sqlstate 'PT403' using message = 'course_repository_request_not_allowed';
  end if;

  if not private.enqueue_course_repository_provisioning(v_course_id, v_profile_id) then
    raise sqlstate 'PT403' using message = 'course_repository_request_not_allowed';
  end if;

  return public.get_my_course_repository(p_course_route_key);
end
$function$;

ALTER FUNCTION "public"."request_my_course_repository"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.review_assignment_submission (
  p_course_route_key           text,
  p_submission_id              uuid,
  p_completed                  boolean,
  p_points_awarded_numerator   integer,
  p_points_awarded_denominator integer,
  p_feedback                   text,
  p_idempotency_key            text
)
  RETURNS TABLE (
    grading_event_id           bigint,
    submission_id              uuid,
    profile_id                 uuid,
    assignment_id              uuid,
    subpart_key                text,
    completed                  boolean,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    credit_numerator           text,
    credit_denominator         text,
    feedback                   text,
    reviewer_profile_id        uuid,
    reviewer_role              private.course_membership_role,
    reviewed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_course_status private.course_offering_status;
  v_reviewer_role private.course_membership_role;
  v_idempotency_key private.assignment_idempotency_key;
  v_feedback text;
  v_submission private.assignment_submissions%rowtype;
  v_current_assignment_version_id uuid;
  v_current_subpart_id uuid;
  v_requested_points private.rational_value;
  v_current_max_points private.rational_value;
  v_credit private.rational_value;
  v_existing_review private.assignment_grading_events%rowtype;
  v_review private.assignment_grading_events%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();

  if p_completed is null
    or p_points_awarded_numerator is null
    or p_points_awarded_denominator is null
    or p_idempotency_key is null
  then
    raise sqlstate 'PT400' using message = 'assignment_review_required';
  end if;
  if p_points_awarded_numerator < 0
    or p_points_awarded_denominator <= 0
    or (not p_completed and p_points_awarded_numerator <> 0)
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_review_points';
  end if;

  v_requested_points := private.reduce_rational(
    p_points_awarded_numerator,
    p_points_awarded_denominator
  );

  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;
  v_feedback := nullif(pg_catalog.btrim(p_feedback), '');
  if v_feedback is not null and (
    pg_catalog.char_length(v_feedback) > 10000
    or pg_catalog.octet_length(v_feedback) > 65536
  ) then
    raise sqlstate 'PT400' using message = 'assignment_review_feedback_too_large';
  end if;

  select course.id
  into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  perform private.lock_assignment_execution(v_course_id, v_actor_profile_id, false);

  select course.status, membership.role
  into v_course_status, v_reviewer_role
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.status = 'active'
   and membership.role in ('owner', 'instructor')
  where course.id = v_course_id;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  -- Matching retries remain stable after archival, but no new review may
  -- mutate the projection of an archived offering.
  select event_row.*
  into v_existing_review
  from private.assignment_grading_events as event_row
  where event_row.event_kind = 'review'
    and event_row.reviewer_profile_id = v_actor_profile_id
    and event_row.course_id = v_course_id
    and event_row.idempotency_key = v_idempotency_key;

  if found then
    if v_existing_review.source_submission_id <> p_submission_id
      or v_existing_review.review_completed <> p_completed
      or v_existing_review.points_awarded_numerator <> (v_requested_points).numerator
      or v_existing_review.points_awarded_denominator <> (v_requested_points).denominator
      or v_existing_review.feedback is distinct from v_feedback
    then
      raise sqlstate 'PT409' using message = 'assignment_review_idempotency_conflict';
    end if;

    return query
    select v_existing_review.grading_event_id,
           v_existing_review.source_submission_id,
           v_existing_review.profile_id,
           v_existing_review.assignment_id,
           v_existing_review.subpart_key::text,
           v_existing_review.review_completed,
           v_existing_review.points_awarded_numerator::text,
           v_existing_review.points_awarded_denominator::text,
           v_existing_review.credit_numerator::text,
           v_existing_review.credit_denominator::text,
           v_existing_review.feedback,
           v_existing_review.reviewer_profile_id,
           v_existing_review.reviewer_role,
           v_existing_review.created_at;
    return;
  end if;

  if v_course_status = 'archived' then
    raise sqlstate 'PT409' using message = 'course_archived_read_only';
  end if;

  select submission.*
  into v_submission
  from private.assignment_submissions as submission
  where submission.submission_id = p_submission_id
    and submission.course_id = v_course_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;

  select assignment.assignment_version_id,
         current_subpart.id
  into v_current_assignment_version_id,
       v_current_subpart_id
  from private.assignments as assignment
  join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = v_submission.subpart_key
  where assignment.id = v_submission.assignment_id
    and assignment.course_id = v_submission.course_id
    and assignment.assignment_definition_id = v_submission.assignment_definition_id
    and assignment.assignment_key = v_submission.assignment_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_submission_not_found';
  end if;

  v_current_max_points := private.assignment_version_subpart_points(
    v_current_assignment_version_id,
    v_current_subpart_id,
    1,
    1
  );

  if (v_requested_points).numerator * (v_current_max_points).denominator
    > (v_current_max_points).numerator * (v_requested_points).denominator
  then
    raise sqlstate 'PT400' using message = 'assignment_review_points_exceed_maximum';
  end if;

  v_credit := case
    when not p_completed then row(0::numeric, 1::numeric)::private.rational_value
    when (v_current_max_points).numerator = 0
      then row(1::numeric, 1::numeric)::private.rational_value
    else private.reduce_rational(
      (v_requested_points).numerator * (v_current_max_points).denominator,
      (v_requested_points).denominator * (v_current_max_points).numerator
    )
  end;

  perform 1
  from private.assignment_learner_states as state
  where state.profile_id = v_submission.profile_id
    and state.assignment_id = v_submission.assignment_id
    and state.course_id = v_submission.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_learner_state_missing';
  end if;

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
    credit_numerator,
    credit_denominator,
    points_awarded_numerator,
    points_awarded_denominator,
    reviewer_profile_id,
    reviewer_role,
    review_completed,
    feedback,
    idempotency_key
  )
  values (
    'review',
    v_submission.profile_id,
    v_submission.assignment_id,
    v_submission.course_id,
    v_submission.course_definition_key,
    v_submission.course_definition_release_id,
    v_submission.assignment_definition_id,
    v_submission.assignment_version_id,
    v_submission.assignment_key,
    v_submission.generation_id,
    v_submission.subpart_id,
    v_submission.subpart_key,
    v_submission.submission_id,
    v_submission.attempt_number,
    (v_credit).numerator,
    (v_credit).denominator,
    (v_requested_points).numerator,
    (v_requested_points).denominator,
    v_actor_profile_id,
    v_reviewer_role,
    p_completed,
    v_feedback,
    v_idempotency_key
  )
  returning * into v_review;

  if p_completed then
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
      source,
      source_generation_id,
      source_grading_event_id,
      credit_numerator,
      credit_denominator,
      verified_at
    )
    values (
      v_submission.profile_id,
      v_submission.assignment_id,
      v_submission.course_id,
      v_submission.course_definition_key,
      v_submission.course_definition_release_id,
      v_submission.assignment_definition_id,
      v_submission.assignment_version_id,
      v_submission.assignment_key,
      v_submission.subpart_id,
      v_submission.subpart_key,
      'manual_review',
      v_submission.generation_id,
      v_review.grading_event_id,
      (v_credit).numerator,
      (v_credit).denominator,
      v_review.created_at
    )
    on conflict on constraint assignment_subpart_progress_pkey do update
    set course_id = excluded.course_id,
        course_definition_key = excluded.course_definition_key,
        course_definition_release_id = excluded.course_definition_release_id,
        assignment_definition_id = excluded.assignment_definition_id,
        assignment_version_id = excluded.assignment_version_id,
        assignment_key = excluded.assignment_key,
        subpart_id = excluded.subpart_id,
        source = excluded.source,
        source_generation_id = excluded.source_generation_id,
        source_grading_event_id = excluded.source_grading_event_id,
        credit_numerator = excluded.credit_numerator,
        credit_denominator = excluded.credit_denominator,
        verified_at = excluded.verified_at;
  else
    delete from private.assignment_subpart_progress as progress
    where progress.profile_id = v_submission.profile_id
      and progress.assignment_id = v_submission.assignment_id
      and progress.subpart_key = v_submission.subpart_key;
  end if;

  if private.assignment_required_answers_complete(
    v_submission.assignment_id,
    v_submission.profile_id
  ) then
    update private.assignment_learner_states as state
    set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
    where state.profile_id = v_submission.profile_id
      and state.assignment_id = v_submission.assignment_id
      and state.course_id = v_submission.course_id;

    update private.assignment_generations as generation
    set slot = null,
        status = 'cancelled',
        cancelled_at = clock_timestamp(),
        terminal_reason = 'required_subparts_reviewed'
    where generation.profile_id = v_submission.profile_id
      and generation.assignment_id = v_submission.assignment_id
      and generation.slot = 'pending';
  else
    update private.assignment_learner_states as state
    set generation_locked_at = null
    where state.profile_id = v_submission.profile_id
      and state.assignment_id = v_submission.assignment_id
      and state.course_id = v_submission.course_id;
  end if;

  return query
  select v_review.grading_event_id,
         v_review.source_submission_id,
         v_review.profile_id,
         v_review.assignment_id,
         v_review.subpart_key::text,
         v_review.review_completed,
         v_review.points_awarded_numerator::text,
         v_review.points_awarded_denominator::text,
         v_review.credit_numerator::text,
         v_review.credit_denominator::text,
         v_review.feedback,
         v_review.reviewer_profile_id,
         v_review.reviewer_role,
         v_review.created_at;
end
$function$;

ALTER FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.rotate_my_challenge_ticket (
  p_expected_generation integer
)
  RETURNS TABLE (
    ticket     text,
    generation integer,
    created_at timestamp with time zone,
    rotated_at timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_credential private.learner_challenge_credentials%rowtype;
  v_ticket record;
begin
  if p_expected_generation is null or p_expected_generation < 1 then
    raise sqlstate 'PT400' using message = 'invalid_challenge_ticket_generation';
  end if;
  select credential.* into v_credential
  from private.learner_challenge_credentials as credential
  where credential.profile_id = v_profile_id
  for update;
  if not found then
    raise sqlstate 'PT404' using message = 'challenge_ticket_not_found';
  end if;

  if v_credential.generation = p_expected_generation + 1 then
    return query select v_credential.token, v_credential.generation::integer,
      v_credential.created_at, v_credential.rotated_at;
    return;
  end if;
  if v_credential.generation <> p_expected_generation then
    raise sqlstate 'PT409' using message = 'challenge_ticket_generation_conflict';
  end if;

  select generated.* into strict v_ticket
  from private.new_challenge_ticket() as generated;
  update private.learner_challenge_credentials as credential
  set token = v_ticket.token,
      token_digest = v_ticket.token_digest,
      generation = credential.generation + 1,
      revoked_at = null,
      rotated_at = clock_timestamp()
  where credential.profile_id = v_profile_id
  returning credential.* into v_credential;

  update private.challenge_ingress_sessions as session
  set state = 'closing', outcome = 'credential_rotated', close_reason = 'challenge credential rotated'
  where session.profile_id = v_profile_id
    and session.state in ('reserved', 'active');

  return query select v_credential.token, v_credential.generation::integer,
    v_credential.created_at, v_credential.rotated_at;
end
$function$;

ALTER FUNCTION "public"."rotate_my_challenge_ticket"(integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.set_course_enrollment_mode (
  p_course_route_key text,
  p_enrollment_mode  public.course_enrollment_mode
)
  RETURNS public.course_enrollment_mode
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
begin
  if p_enrollment_mode is null then
    raise sqlstate 'PT400' using message = 'enrollment_mode_required';
  end if;

  select course.id
  into v_course_id
  from public.courses as course
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
  for update;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  update public.courses as course
  set enrollment_mode = p_enrollment_mode
  where course.id = v_course_id;

  return p_enrollment_mode;
end
$function$;

ALTER FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.set_my_assignment_bookmark (
  p_course_route_key   text,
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
  from public.courses as course where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key;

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
  where (course.course_definition_key || '-' || course.offering_key) = p_course_route_key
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
  select (select course.offering_key from public.courses as course where course.id = v_course_id),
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
    submission_id              uuid,
    assignment_id              uuid,
    subpart_key                text,
    verdict                    private.assignment_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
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
  v_credit_awarded_numerator integer := 0;
  v_credit_awarded_denominator integer := 1;
  v_points_awarded private.rational_value;
  v_attempt_number integer;
  v_answer_subpart_count integer;
  v_already_completed boolean := false;
  v_has_staff_review boolean := false;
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
         v_existing_submission.verdict,
         v_existing_submission.points_awarded_numerator::text,
         v_existing_submission.points_awarded_denominator::text,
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

  if octet_length(p_answer) > v_subpart.max_answer_bytes then
    v_submission_verdict := 'invalid_format';
  elsif v_subpart.grading_mode = 'manual' then
    v_submission_verdict := 'submitted_for_review';
  else
    v_normalized_answer := private.normalize_assignment_answer(
      v_subpart.normalizer,
      p_answer
    );

    if octet_length(v_normalized_answer) > v_subpart.max_answer_bytes then
      v_submission_verdict := 'invalid_format';
    elsif v_subpart.verifier_kind = 'shared' then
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

    if v_submission_verdict = 'invalid_format' then
      null;
    elsif not found then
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

  /*
   * Manual review is authoritative once present. A later automatic retry may
   * still record its immutable verdict, but it cannot silently replace the
   * instructor's current projection.
   */
  select exists (
    select 1
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.profile_id = v_actor_profile_id
      and event_row.assignment_id = v_assignment.id
      and event_row.subpart_key = v_subpart.subpart_key
  )
  into v_has_staff_review;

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

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_credit_awarded_numerator := 1;
  end if;

  v_points_awarded := private.assignment_version_subpart_points(
    v_generation.assignment_version_id,
    v_subpart.id,
    v_credit_awarded_numerator,
    v_credit_awarded_denominator
  );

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
    credit_awarded_numerator,
    credit_awarded_denominator,
    points_awarded_numerator,
    points_awarded_denominator,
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
    v_credit_awarded_numerator,
    v_credit_awarded_denominator,
    (v_points_awarded).numerator,
    (v_points_awarded).denominator,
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

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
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
      credit_numerator,
      credit_denominator,
      points_awarded_numerator,
      points_awarded_denominator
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
      1,
      1,
      (v_points_awarded).numerator,
      (v_points_awarded).denominator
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
      credit_numerator,
      credit_denominator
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
      1,
      1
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
         v_submission.verdict,
         v_submission.points_awarded_numerator::text,
         v_submission.points_awarded_denominator::text,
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

CREATE AGGREGATE "private"."rational_sum"(numeric, numeric) (
  SFUNC    = private.add_rational,
  STYPE    = private.rational_value,
  INITCOND = '(0,1)',
  PARALLEL = SAFE
);

ALTER AGGREGATE "private"."rational_sum"(numeric, numeric) OWNER TO "ainigma_function_owner";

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

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_review_shape_check" CHECK ((((event_kind = 'review'::private.assignment_grading_event_kind) AND (source_submission_id IS
    NOT NULL) AND (reviewer_profile_id IS
    NOT NULL) AND (reviewer_role = ANY (ARRAY['owner'::private.course_membership_role, 'instructor'::private.course_membership_role])) AND (review_completed IS
    NOT NULL) AND (idempotency_key IS
    NOT NULL) AND (reason IS NULL)) OR
    ((event_kind <> 'review'::private.assignment_grading_event_kind) AND (reviewer_profile_id IS NULL) AND (reviewer_role IS NULL) AND (review_completed IS NULL) AND (feedback IS
    NULL) AND (idempotency_key IS NULL))));

ALTER TABLE "private"."assignment_groups"
  ADD CONSTRAINT "assignment_groups_course_key_unique" UNIQUE (course_id, group_key);

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD CONSTRAINT "assignment_group_deadline_events_group_fkey" FOREIGN KEY (assignment_group_id, course_id) REFERENCES private.assignment_groups(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_group_learner_extensions"
  ADD CONSTRAINT "assignment_group_learner_extensions_group_fkey" FOREIGN KEY (assignment_group_id, course_id) REFERENCES private.assignment_groups(id, course_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD CONSTRAINT "assignment_ingress_policies_limits_check"
    CHECK
    ((((max_concurrent_sessions)::integer >= 1) AND ((max_concurrent_sessions)::integer <= 16) AND ((refill_tokens)::integer >= 1) AND ((refill_tokens)::integer <= 60) AND
    ((refill_period_seconds)::integer >= 1) AND ((refill_period_seconds)::integer <= 3600) AND ((bucket_capacity)::integer >= 1) AND ((bucket_capacity)::integer <= 60) AND
    ((rolling_hour_limit)::integer >= 1) AND ((rolling_hour_limit)::integer <= 1000) AND ((session_duration_seconds)::integer >= 30) AND
    ((session_duration_seconds)::integer <= 7200) AND ((idle_timeout_seconds)::integer >= 10) AND ((idle_timeout_seconds)::integer <= 1800) AND
    ((idle_timeout_seconds)::integer <= (session_duration_seconds)::integer) AND (max_input_bytes >= 1024) AND (max_input_bytes <= 67108864) AND (max_output_bytes >= 1024) AND
    (max_output_bytes <= 268435456) AND ((cooldown_initial_seconds)::integer >= 1) AND ((cooldown_initial_seconds)::integer <= 3600) AND
    ((cooldown_second_seconds)::integer >= (cooldown_initial_seconds)::integer) AND ((cooldown_second_seconds)::integer <= 7200) AND
    ((cooldown_max_seconds)::integer >= (cooldown_second_seconds)::integer) AND ((cooldown_max_seconds)::integer <= 86400) AND ((strike_decay_seconds)::integer >= 60) AND
    ((strike_decay_seconds)::integer <= 86400)));

ALTER TABLE "private"."assignment_ingress_policies"
  ADD CONSTRAINT "assignment_ingress_policies_pkey" PRIMARY KEY (assignment_id, revision);

ALTER TABLE "private"."assignment_ingress_accounting"
  ADD CONSTRAINT "assignment_ingress_accounting_policy_fkey" FOREIGN KEY (assignment_id, applied_revision) REFERENCES private.assignment_ingress_policies(assignment_id, revision)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_instance_capacity"
  ADD CONSTRAINT "assignment_instance_capacity_global_limit_check" CHECK ((((global_resource_limit)::integer >= 1) AND ((global_resource_limit)::integer <= 1000)));

ALTER TABLE "private"."assignment_instance_capacity"
  ADD CONSTRAINT "assignment_instance_capacity_lifetime_check"
    CHECK
    ((((max_lifetime_seconds)::integer >= 60) AND ((max_lifetime_seconds)::integer <= 7200) AND ((max_absolute_lifetime_seconds)::integer >= 60) AND
    ((max_absolute_lifetime_seconds)::integer <= 7200) AND ((max_lifetime_seconds)::integer <= (max_absolute_lifetime_seconds)::integer)));

ALTER TABLE "private"."assignment_instance_capacity"
  ADD CONSTRAINT "assignment_instance_capacity_provisioning_limit_check"
    CHECK
    ((((max_concurrent_provisioning)::integer >= 1) AND ((max_concurrent_provisioning)::integer <= 20) AND ((max_concurrent_provisioning)::integer <=
    (global_resource_limit)::integer)));

ALTER TABLE "private"."assignment_instance_capacity"
  ADD CONSTRAINT "assignment_instance_capacity_provisioning_timeout_check"
    CHECK ((((provisioning_timeout_seconds)::integer >= 30) AND ((provisioning_timeout_seconds)::integer <= 900)));

ALTER TABLE "private"."assignment_instance_control_operations"
  ADD CONSTRAINT "assignment_instance_control_lifecycle_check"
    CHECK
    ((((status = 'queued'::private.assignment_instance_control_status) AND (worker_host_id IS NULL) AND (process_generation IS NULL) AND (lease_token IS NULL) AND (lease_expires_at
    IS NULL) AND (claimed_at IS NULL) AND (completed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'claimed'::private.assignment_instance_control_status) AND (worker_host_id IS NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS
    NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS
    NOT NULL) AND (completed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'completed'::private.assignment_instance_control_status) AND (completed_at IS
    NOT NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR ((status = 'cancelled'::private.assignment_instance_control_status) AND (cancelled_at IS
    NOT NULL) AND (completed_at IS NULL) AND (terminal_reason IS NOT NULL))));

ALTER TABLE "private"."assignment_instance_control_operations"
  ADD CONSTRAINT "assignment_instance_control_request_unique" UNIQUE (profile_id, request_idempotency_key);

ALTER TABLE "private"."assignment_instance_control_operations"
  ADD CONSTRAINT "assignment_instance_control_successor_generation_fkey" FOREIGN KEY (successor_generation_id) REFERENCES private.assignment_generations(generation_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_instance_control_operations"
  ADD CONSTRAINT "assignment_instance_control_successor_kind_check"
    CHECK
    ((((control_kind = 'stop'::private.assignment_instance_control_kind) AND (successor_generation_id IS NULL)) OR ((control_kind =
    'restart'::private.assignment_instance_control_kind) AND (successor_generation_id IS NOT NULL))));

ALTER TABLE "private"."assignment_instances"
  ADD CONSTRAINT "assignment_instances_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_instance_control_operations"
  ADD CONSTRAINT "assignment_instance_control_instance_fkey" FOREIGN KEY (instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_instances(instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_instances"
  ADD CONSTRAINT "assignment_instances_lifecycle_check"
    CHECK
    ((((state = 'provisioning'::private.assignment_instance_state) AND (provider_instance_ref IS NULL) AND (connection_protocol IS NULL) AND (connection_host IS NULL) AND
    (connection_port IS NULL) AND (ready_at IS NULL) AND (stopped_at IS NULL)) OR ((state = 'ready'::private.assignment_instance_state) AND (provider_instance_ref IS
    NOT NULL) AND (ready_at IS
    NOT NULL) AND (stopped_at IS NULL)) OR ((state = 'cleanup_pending'::private.assignment_instance_state) AND (stopped_at IS NULL)) OR
    ((state = 'stopped'::private.assignment_instance_state) AND (stopped_at IS NOT NULL))));

ALTER TABLE "private"."assignment_instances"
  ADD CONSTRAINT "assignment_instances_operation_fkey" FOREIGN KEY (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind)
    REFERENCES private.assignment_generation_operations(operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_instances"
  ADD CONSTRAINT "assignment_instances_operation_kind_check" CHECK ((operation_kind = 'provision_instance'::private.assignment_generation_operation_kind));

ALTER TABLE "private"."assignment_instances"
  ADD CONSTRAINT "assignment_instances_operation_unique" UNIQUE (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind);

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

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_submission_fkey" FOREIGN KEY (source_submission_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_submissions(submission_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submission_answers"
  ADD CONSTRAINT "assignment_submission_answers_submission_fkey" FOREIGN KEY (submission_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_submissions(submission_id, profile_id, assignment_id, course_id) ON DELETE CASCADE;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_idempotency_unique" UNIQUE (profile_id, assignment_id, idempotency_key);

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_verdict_shape_check"
    CHECK ((((verdict = ANY (ARRAY['correct'::private.assignment_submission_verdict, 'incorrect'::private.assignment_submission_verdict])) AND (verifier_id IS
    NOT NULL)) OR
    ((verdict = ANY (ARRAY['invalid_format'::private.assignment_submission_verdict, 'verifier_error'::private.assignment_submission_verdict,
    'submitted_for_review'::private.assignment_submission_verdict])) AND (verifier_id IS NULL))));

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
  ADD CONSTRAINT "assignments_ingress_policy_fkey" FOREIGN KEY (id, ingress_policy_revision) REFERENCES private.assignment_ingress_policies(assignment_id, revision) DEFERRABLE
    INITIALLY DEFERRED;

ALTER TABLE "private"."assignment_ingress_accounting"
  ADD CONSTRAINT "assignment_ingress_accounting_assignment_id_fkey" FOREIGN KEY (assignment_id) REFERENCES private.assignments(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_ingress_policies"
  ADD CONSTRAINT "assignment_ingress_policies_assignment_id_fkey" FOREIGN KEY (assignment_id) REFERENCES private.assignments(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."auth_user_links"
  ADD CONSTRAINT "auth_user_links_auth_user_id_fkey" FOREIGN KEY (auth_user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_assignment_fkey" FOREIGN KEY (assignment_id, course_id) REFERENCES private.assignments(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_instance_fkey" FOREIGN KEY (instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_instances(instance_id, instance_incarnation, generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_lifecycle_check"
    CHECK
    ((((state = 'reserved'::private.challenge_ingress_session_state) AND (activated_at IS NULL) AND (worker_process_generation IS NULL) AND (worker_lease_expires_at IS NULL) AND
    (ingress_closed_at IS NULL) AND (worker_closed_at IS NULL) AND (closed_at IS NULL)) OR ((state = 'active'::private.challenge_ingress_session_state) AND (activated_at IS
    NOT NULL) AND (worker_process_generation IS NOT NULL) AND (worker_lease_expires_at IS
    NOT NULL) AND (ingress_closed_at IS NULL) AND (worker_closed_at IS NULL) AND (closed_at IS NULL)) OR
    ((state = 'closing'::private.challenge_ingress_session_state) AND (closed_at IS NULL)) OR ((state = 'closed'::private.challenge_ingress_session_state) AND (closed_at IS
    NOT NULL))));

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_policy_fkey" FOREIGN KEY (assignment_id, policy_revision) REFERENCES private.assignment_ingress_policies(assignment_id, revision)
    ON DELETE RESTRICT;

ALTER TABLE "private"."course_access_requests"
  ADD CONSTRAINT "course_access_requests_decision_shape_check"
    CHECK
    ((((status = ANY (ARRAY['pending'::public.course_access_request_status, 'cancelled'::public.course_access_request_status])) AND (decided_at IS NULL) AND (decided_by IS NULL))
    OR ((status = 'approved'::public.course_access_request_status) AND (decided_at IS NOT NULL) AND ((decided_by IS
    NOT NULL) OR (decision_source = 'allowlist'::private.course_access_decision_source))) OR ((status = 'rejected'::public.course_access_request_status) AND (decided_at IS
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

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_ingress_host_id_fkey" FOREIGN KEY (ingress_host_id) REFERENCES private.ingress_hosts(ingress_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  ADD CONSTRAINT "ingress_allowed_worker_endpoints_ingress_host_id_fkey" FOREIGN KEY (ingress_host_id) REFERENCES private.ingress_hosts(ingress_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_assignment_fkey" FOREIGN KEY (assignment_id, course_id) REFERENCES private.assignments(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_course_membership_event_fkey" FOREIGN KEY (course_membership_event_id, profile_id, course_id)
    REFERENCES private.course_membership_events(id, profile_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_repository_fkey" FOREIGN KEY (course_id, repository_profile_id) REFERENCES private.course_repository_provisioning(course_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_target_check"
    CHECK ((((event_kind = ANY (ARRAY['artifact_ready'::private.learner_activity_kind, 'instance_ready'::private.learner_activity_kind])) AND (assignment_id IS
    NOT NULL) AND (generation_id IS
    NOT NULL) AND (repository_profile_id IS NULL) AND (course_membership_event_id IS NULL)) OR
    ((event_kind = 'repository_ready'::private.learner_activity_kind) AND (assignment_id IS NULL) AND (generation_id IS NULL) AND (repository_profile_id IS
    NOT NULL) AND (repository_profile_id = profile_id) AND (course_membership_event_id IS NULL)) OR
    ((event_kind = 'course_access_granted'::private.learner_activity_kind) AND (assignment_id IS NULL) AND (generation_id IS NULL) AND (repository_profile_id IS NULL) AND
    (course_membership_event_id IS NOT NULL)) OR ((event_kind = 'assignment_completed'::private.learner_activity_kind) AND (assignment_id IS
    NOT NULL) AND (generation_id IS NULL) AND (repository_profile_id IS NULL) AND (course_membership_event_id IS NULL))));

ALTER TABLE "private"."learner_activity_inbox_states"
  ADD CONSTRAINT "learner_activity_inbox_states_cursor_fkey" FOREIGN KEY (profile_id, cleared_through_event_id) REFERENCES private.learner_activity_events(profile_id, event_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."learner_challenge_credentials"
  ADD CONSTRAINT "learner_challenge_credentials_rotation_check" CHECK (((((generation)::integer = 1) AND (rotated_at IS NULL)) OR (((generation)::integer > 1) AND (rotated_at IS
    NOT NULL))));

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_source_auth_user_id_fkey" FOREIGN KEY (source_auth_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_pkey" PRIMARY KEY (worker_host_id, assignment_backend, assignment_version_range);

ALTER TABLE "private"."worker_hosts"
  ADD CONSTRAINT "worker_hosts_offering_scope_check"
    CHECK (((worker_kind = 'instance_worker'::private.worker_kind) OR ((worker_kind = 'artifact_builder'::private.worker_kind) AND (course_id IS NULL))));

ALTER TABLE "private"."assignment_generation_operations"
  ADD CONSTRAINT "assignment_generation_operations_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_instance_control_operations"
  ADD CONSTRAINT "assignment_instance_control_operations_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_instances"
  ADD CONSTRAINT "assignment_instances_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_endpoint_id_fkey" FOREIGN KEY (endpoint_id) REFERENCES private.worker_ingress_endpoints(endpoint_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  ADD CONSTRAINT "ingress_allowed_worker_endpoints_endpoint_id_fkey" FOREIGN KEY (endpoint_id) REFERENCES private.worker_ingress_endpoints(endpoint_id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD CONSTRAINT "worker_ingress_endpoints_transport_check" CHECK ((((transport = 'local_unix'::private.ingress_transport_kind) AND (unix_socket_path IS
    NOT NULL) AND (unix_socket_path ~ '^/'::text) AND (unix_socket_path = btrim(unix_socket_path)) AND
    ((char_length(unix_socket_path) >= 2) AND (char_length(unix_socket_path) <= 255)) AND (unix_socket_path !~ '[[:cntrl:]]'::text) AND (expected_peer_uid IS
    NOT NULL) AND ((expected_peer_uid >= 0) AND (expected_peer_uid <= '4294967295'::bigint)) AND (remote_host IS NULL) AND (remote_port IS NULL) AND (remote_peer_identity IS NULL))
    OR ((transport = 'remote_mtls'::private.ingress_transport_kind) AND (NOT enabled) AND (unix_socket_path IS NULL) AND (expected_peer_uid IS NULL) AND (remote_host IS
    NOT NULL) AND (remote_host = btrim(remote_host)) AND ((char_length(remote_host) >= 1) AND (char_length(remote_host) <= 255)) AND ((remote_port >= 1) AND (remote_port <= 65535))
    AND (remote_peer_identity IS
    NOT NULL) AND (remote_peer_identity = btrim(remote_peer_identity)) AND ((char_length(remote_peer_identity) >= 1) AND (char_length(remote_peer_identity) <= 255)))));

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_endpoint_fkey" FOREIGN KEY (worker_host_id, endpoint_generation)
    REFERENCES private.worker_ingress_endpoints(worker_host_id, endpoint_generation) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD CONSTRAINT "worker_ingress_endpoints_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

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

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_reviewer_membership_fkey" FOREIGN KEY (course_id, reviewer_profile_id) REFERENCES public.course_memberships(course_id, profile_id)
    ON DELETE RESTRICT;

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

ALTER TABLE "private"."course_announcements"
  ADD CONSTRAINT "course_announcements_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_membership_events"
  ADD CONSTRAINT "course_membership_events_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."course_roster_allowlist"
  ADD CONSTRAINT "course_roster_allowlist_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_hosts"
  ADD CONSTRAINT "worker_hosts_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "public"."course_memberships"
  ADD CONSTRAINT "course_memberships_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD CONSTRAINT "assignment_group_deadline_events_actor_profile_id_fkey" FOREIGN KEY (actor_profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_ingress_accounting"
  ADD CONSTRAINT "assignment_ingress_accounting_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_request_limits"
  ADD CONSTRAINT "assignment_request_limits_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."auth_user_links"
  ADD CONSTRAINT "auth_user_links_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."challenge_ingress_sessions"
  ADD CONSTRAINT "challenge_ingress_sessions_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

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

ALTER TABLE "private"."learner_activity_inbox_states"
  ADD CONSTRAINT "learner_activity_inbox_states_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."learner_challenge_credentials"
  ADD CONSTRAINT "learner_challenge_credentials_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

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

CREATE UNIQUE INDEX assignment_generation_outputs_download_object_ref_key ON private.assignment_generation_outputs USING btree (object_ref)
  WHERE (output_kind = 'download'::private.assignment_generation_output_kind);

CREATE INDEX assignment_generations_assignment_profile_idx ON private.assignment_generations USING btree (assignment_id, profile_id, created_at DESC);

CREATE INDEX assignment_generations_course_profile_idx ON private.assignment_generations USING btree (course_id, profile_id, created_at DESC);

CREATE UNIQUE INDEX assignment_generations_current_uidx ON private.assignment_generations USING btree (profile_id, assignment_id)
  WHERE (slot = 'current'::private.assignment_generation_slot);

CREATE INDEX assignment_generations_pending_instance_profile_idx ON private.assignment_generations USING btree (profile_id, created_at DESC)
  WHERE ((backend = 'instance'::private.assignment_backend) AND (slot = 'pending'::private.assignment_generation_slot));

CREATE UNIQUE INDEX assignment_generations_pending_instance_profile_uidx ON private.assignment_generations USING btree (profile_id)
  WHERE ((backend = 'instance'::private.assignment_backend) AND (slot = 'pending'::private.assignment_generation_slot));

CREATE UNIQUE INDEX assignment_generations_pending_uidx ON private.assignment_generations USING btree (profile_id, assignment_id)
  WHERE (slot = 'pending'::private.assignment_generation_slot);

CREATE UNIQUE INDEX assignment_grading_events_award_uidx ON private.assignment_grading_events USING btree (profile_id, assignment_id, subpart_key)
  WHERE (event_kind = 'award'::private.assignment_grading_event_kind);

CREATE INDEX assignment_grading_events_course_created_idx ON private.assignment_grading_events USING btree (course_id, created_at DESC, grading_event_id DESC);

CREATE INDEX assignment_grading_events_learner_assignment_idx ON private.assignment_grading_events USING btree (profile_id, assignment_id, subpart_id, grading_event_id);

CREATE UNIQUE INDEX assignment_grading_events_review_idempotency_uidx ON private.assignment_grading_events USING btree (reviewer_profile_id, course_id, idempotency_key)
  WHERE (event_kind = 'review'::private.assignment_grading_event_kind);

CREATE INDEX assignment_grading_events_reviewer_membership_idx ON private.assignment_grading_events USING btree (course_id, reviewer_profile_id)
  WHERE (reviewer_profile_id IS NOT NULL);

CREATE INDEX assignment_grading_events_submission_review_idx ON private.assignment_grading_events USING btree (source_submission_id, grading_event_id DESC)
  WHERE (event_kind = 'review'::private.assignment_grading_event_kind);

CREATE INDEX assignment_grading_events_subpart_review_idx ON private.assignment_grading_events USING btree (profile_id, assignment_id, subpart_key, grading_event_id DESC)
  WHERE (event_kind = 'review'::private.assignment_grading_event_kind);

CREATE INDEX assignment_group_deadline_events_course_idx ON private.assignment_group_deadline_events USING btree (course_id, created_at DESC, id DESC);

CREATE UNIQUE INDEX assignment_group_deadline_events_idempotency_uidx ON private.assignment_group_deadline_events
  USING btree (assignment_group_id, course_id, actor_profile_id, idempotency_key);

CREATE INDEX assignment_group_deadline_events_target_idx ON private.assignment_group_deadline_events USING btree (course_id, target_profile_id, created_at DESC, id DESC);

CREATE INDEX assignment_group_extensions_profile_idx ON private.assignment_group_learner_extensions USING btree (course_id, profile_id, assignment_group_id);

CREATE INDEX assignment_groups_course_idx ON private.assignment_groups USING btree (course_id, group_key);

CREATE INDEX assignment_instance_control_instance_idx ON private.assignment_instance_control_operations USING btree (instance_id, instance_incarnation, requested_at DESC);

CREATE UNIQUE INDEX assignment_instance_control_open_instance_uidx ON private.assignment_instance_control_operations USING btree (instance_id, instance_incarnation)
  WHERE (status = ANY (ARRAY['queued'::private.assignment_instance_control_status, 'claimed'::private.assignment_instance_control_status]));

CREATE INDEX assignment_instance_control_worker_idx ON private.assignment_instance_control_operations USING btree (worker_host_id, status, lease_expires_at);

CREATE INDEX assignment_instances_generation_idx ON private.assignment_instances USING btree (generation_id, created_at DESC);

CREATE UNIQUE INDEX assignment_instances_open_profile_uidx ON private.assignment_instances USING btree (profile_id)
  WHERE (state = ANY (ARRAY['provisioning'::private.assignment_instance_state, 'ready'::private.assignment_instance_state, 'cleanup_pending'::private.assignment_instance_state]));

CREATE UNIQUE INDEX assignment_instances_provider_ref_uidx ON private.assignment_instances USING btree (provider_instance_ref)
  WHERE (provider_instance_ref IS NOT NULL);

CREATE INDEX assignment_instances_worker_state_idx ON private.assignment_instances USING btree (worker_host_id, state, expires_at);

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

CREATE INDEX assignments_course_group_idx ON private.assignments USING btree (course_id, assignment_group_id, assignment_key);

CREATE INDEX assignments_definition_idx ON private.assignments USING btree (assignment_definition_id, course_id);

CREATE INDEX assignments_release_idx ON private.assignments USING btree (course_definition_release_id, course_id, assignment_key);

CREATE INDEX auth_user_links_profile_id_idx ON private.auth_user_links USING btree (profile_id);

CREATE INDEX challenge_ingress_sessions_ingress_lease_idx ON private.challenge_ingress_sessions USING btree (ingress_host_id, state, ingress_lease_expires_at)
  WHERE
    (state = ANY (ARRAY['reserved'::private.challenge_ingress_session_state, 'active'::private.challenge_ingress_session_state,
    'closing'::private.challenge_ingress_session_state]));

CREATE INDEX challenge_ingress_sessions_instance_state_idx ON private.challenge_ingress_sessions USING btree (instance_id, instance_incarnation, state);

CREATE INDEX challenge_ingress_sessions_profile_assignment_admitted_idx ON private.challenge_ingress_sessions USING btree (profile_id, assignment_id, admitted_at DESC);

CREATE INDEX challenge_ingress_sessions_worker_lease_idx ON private.challenge_ingress_sessions USING btree (worker_host_id, state, worker_lease_expires_at)
  WHERE (state = ANY (ARRAY['active'::private.challenge_ingress_session_state, 'closing'::private.challenge_ingress_session_state]));

CREATE INDEX course_access_requests_course_status_idx ON private.course_access_requests USING btree (course_id, status, requested_at);

CREATE UNIQUE INDEX course_access_requests_pending_uidx ON private.course_access_requests USING btree (course_id, requester_profile_id)
  WHERE (status = 'pending'::public.course_access_request_status);

CREATE INDEX course_announcements_course_published_idx ON private.course_announcements USING btree (course_id, published_at DESC, id DESC);

CREATE UNIQUE INDEX course_definition_external_groups_github_org_uidx ON private.course_definition_external_groups USING btree (provider_issuer, external_group_id)
  WHERE (provider_kind = 'github'::text);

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

CREATE UNIQUE INDEX learner_activity_events_assignment_completion_key ON private.learner_activity_events USING btree (profile_id, assignment_id)
  WHERE (event_kind = 'assignment_completed'::private.learner_activity_kind);

CREATE UNIQUE INDEX learner_activity_events_repository_key ON private.learner_activity_events USING btree (course_id, repository_profile_id)
  WHERE (repository_profile_id IS NOT NULL);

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

CREATE INDEX worker_hosts_course_status_idx ON private.worker_hosts USING btree (course_id, status, worker_host_id)
  WHERE (worker_kind = 'instance_worker'::private.worker_kind);

CREATE INDEX worker_hosts_status_idx ON private.worker_hosts USING btree (status, worker_host_id);

CREATE UNIQUE INDEX worker_ingress_endpoints_enabled_worker_uidx ON private.worker_ingress_endpoints USING btree (worker_host_id)
  WHERE enabled;

CREATE UNIQUE INDEX course_memberships_access_request_uidx ON public.course_memberships USING btree (created_from_access_request_id)
  WHERE (created_from_access_request_id IS NOT NULL);

CREATE INDEX course_memberships_course_role_status_idx ON public.course_memberships USING btree (course_id, ROLE, status);

CREATE UNIQUE INDEX course_memberships_one_active_owner_uidx ON public.course_memberships USING btree (course_id)
  WHERE ((ROLE = 'owner'::private.course_membership_role) AND (status = 'active'::private.course_membership_status));

CREATE INDEX course_memberships_profile_status_role_idx ON public.course_memberships USING btree (profile_id, status, ROLE, course_id);

CREATE INDEX courses_course_definition_key_idx ON public.courses USING btree (course_definition_key);

CREATE INDEX courses_course_definition_release_id_idx ON public.courses USING btree (course_definition_release_id);

CREATE UNIQUE INDEX courses_route_key_unique ON public.courses USING btree ((((course_definition_key || '-'::text) || offering_key)));

CREATE INDEX courses_status_window_idx ON public.courses USING btree (status, starts_at, ends_at);

CREATE TRIGGER on_auth_identity_changed
  AFTER INSERT OR UPDATE OF provider_id, identity_data, PROVIDER ON auth.identities
  FOR EACH ROW
  EXECUTE FUNCTION private.handle_auth_identity_changed();

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION private.handle_auth_user_created();

CREATE TRIGGER assignment_bookmarks_record_completed_activity
  AFTER INSERT OR UPDATE ON private.assignment_bookmarks
  FOR EACH ROW
  EXECUTE FUNCTION private.record_completed_assignment_activity();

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

CREATE TRIGGER assignment_generations_record_ready_activity
  AFTER UPDATE OF status ON private.assignment_generations
  FOR EACH ROW
  WHEN
    (((old.status = 'pending'::private.assignment_generation_status) AND (new.status = 'ready'::private.assignment_generation_status) AND (new.backend = ANY
    (ARRAY['artifact'::private.assignment_backend, 'instance'::private.assignment_backend]))))
  EXECUTE FUNCTION private.record_ready_assignment_activity();

CREATE TRIGGER assignment_grading_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_grading_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_grading_events_validate
  BEFORE INSERT ON private.assignment_grading_events
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_grading_event();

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

CREATE TRIGGER assignment_ingress_policies_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_ingress_policies
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_controls_sync_delivery
  AFTER UPDATE OF status, lease_expires_at ON private.assignment_instance_control_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.sync_assignment_queue_delivery();

CREATE TRIGGER assignment_instance_control_operations_set_updated_at
  BEFORE UPDATE ON private.assignment_instance_control_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_instances_schedule_cleanup
  AFTER UPDATE OF state ON private.assignment_instances
  FOR EACH ROW
  EXECUTE FUNCTION private.schedule_assignment_instance_cleanup();

CREATE TRIGGER assignment_instances_set_updated_at
  BEFORE UPDATE ON private.assignment_instances
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_learner_states_close_completed_execution
  AFTER UPDATE OF generation_locked_at ON private.assignment_learner_states
  FOR EACH ROW
  EXECUTE FUNCTION private.close_completed_challenge_execution();

CREATE TRIGGER assignment_learner_states_set_updated_at
  BEFORE UPDATE ON private.assignment_learner_states
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_submissions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_submissions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_submissions_validate_grading_mode
  BEFORE INSERT ON private.assignment_submissions
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_submission_grading_mode();

CREATE TRIGGER assignment_subpart_progress_record_completed_activity
  AFTER INSERT OR UPDATE ON private.assignment_subpart_progress
  FOR EACH ROW
  EXECUTE FUNCTION private.record_completed_assignment_activity();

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

CREATE TRIGGER assignments_initialize_ingress_policy
  AFTER INSERT ON private.assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.initialize_assignment_ingress_policy();

CREATE TRIGGER assignments_refresh_generation_locks
  AFTER UPDATE OF assignment_version_id ON private.assignments
  FOR EACH ROW
  WHEN ((old.assignment_version_id IS DISTINCT FROM new.assignment_version_id))
  EXECUTE FUNCTION private.refresh_assignment_generation_locks();

CREATE TRIGGER assignments_set_updated_at
  BEFORE UPDATE ON private.assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER challenge_ingress_sessions_set_updated_at
  BEFORE UPDATE ON private.challenge_ingress_sessions
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER course_announcements_reject_mutation
  BEFORE DELETE OR UPDATE ON private.course_announcements
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER course_definition_releases_reject_mutation
  BEFORE DELETE OR UPDATE ON private.course_definition_releases
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER course_membership_events_record_access_granted_activity
  AFTER INSERT ON private.course_membership_events
  FOR EACH ROW
  WHEN
    (((new.new_role = 'learner'::private.course_membership_role) AND (new.new_status = 'active'::private.course_membership_status) AND ((new.previous_status IS NULL) OR
    (new.previous_status <> 'active'::private.course_membership_status))))
  EXECUTE FUNCTION private.record_course_access_granted_activity();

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

CREATE TRIGGER course_repository_provisioning_record_ready_activity
  AFTER UPDATE OF state ON private.course_repository_provisioning
  FOR EACH ROW
  WHEN (((old.state <> 'ready'::private.repository_provisioning_state) AND (new.state = 'ready'::private.repository_provisioning_state)))
  EXECUTE FUNCTION private.record_ready_repository_activity();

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

CREATE TRIGGER ingress_hosts_set_updated_at
  BEFORE UPDATE ON private.ingress_hosts
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER learner_activity_events_immutable
  BEFORE DELETE OR UPDATE ON private.learner_activity_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER learner_activity_inbox_states_set_updated_at
  BEFORE UPDATE ON private.learner_activity_inbox_states
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER learner_challenge_credentials_set_updated_at
  BEFORE UPDATE ON private.learner_challenge_credentials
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

CREATE TRIGGER worker_ingress_endpoints_set_updated_at
  BEFORE UPDATE ON private.worker_ingress_endpoints
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER course_memberships_close_challenge_sessions
  AFTER UPDATE OF ROLE, status ON public.course_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.close_membership_challenge_sessions();

CREATE TRIGGER course_memberships_ensure_challenge_credential
  AFTER INSERT OR UPDATE OF ROLE, status ON public.course_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.ensure_membership_challenge_credential();

CREATE TRIGGER course_memberships_revoke_assignment_execution
  AFTER UPDATE OF ROLE, status ON public.course_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.revoke_assignment_execution();

CREATE TRIGGER courses_advance_assignment_contracts
  AFTER UPDATE OF course_definition_release_id ON public.courses
  FOR EACH ROW
  EXECUTE FUNCTION private.advance_offering_assignment_contracts();

CREATE TRIGGER courses_close_archived_challenge_execution
  AFTER UPDATE OF status ON public.courses
  FOR EACH ROW
  EXECUTE FUNCTION private.close_archived_offering_execution();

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

CREATE POLICY "assignment_ingress_accounting_function_access" ON "private"."assignment_ingress_accounting"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_ingress_policies_function_access" ON "private"."assignment_ingress_policies"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_instance_capacity_function_access" ON "private"."assignment_instance_capacity"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_instance_control_operations_function_access" ON "private"."assignment_instance_control_operations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_instances_function_access" ON "private"."assignment_instances"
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

CREATE POLICY "assignments_function_access" ON "private"."assignments"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "auth_user_links_function_access" ON "private"."auth_user_links"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "challenge_ingress_sessions_function_access" ON "private"."challenge_ingress_sessions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_access_requests_function_access" ON "private"."course_access_requests"
  FOR ALL
  TO "ainigma_function_owner", "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_announcements_function_access" ON "private"."course_announcements"
  FOR SELECT
  TO "ainigma_function_owner"
  USING (true);

CREATE POLICY "course_definition_external_email_domains_function_access" ON "private"."course_definition_external_email_domains"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_definition_external_email_domains_worker_read" ON "private"."course_definition_external_email_domains"
  FOR SELECT
  TO "ainigma_external_provisioning_worker"
  USING (true);

CREATE POLICY "course_definition_external_groups_function_access" ON "private"."course_definition_external_groups"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_definition_external_groups_worker_read" ON "private"."course_definition_external_groups"
  FOR SELECT
  TO "ainigma_external_provisioning_worker"
  USING (true);

CREATE POLICY "course_definition_releases_function_access" ON "private"."course_definition_releases"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_membership_events_function_access" ON "private"."course_membership_events"
  FOR ALL
  TO "ainigma_function_owner"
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

CREATE POLICY "ingress_allowed_worker_endpoints_function_access" ON "private"."ingress_allowed_worker_endpoints"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "ingress_hosts_function_access" ON "private"."ingress_hosts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "learner_activity_events_function_access" ON "private"."learner_activity_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "learner_activity_inbox_states_function_access" ON "private"."learner_activity_inbox_states"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "learner_challenge_credentials_function_access" ON "private"."learner_challenge_credentials"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "profile_identifiers_function_access" ON "private"."profile_identifiers"
  FOR ALL
  TO "ainigma_function_owner"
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

CREATE POLICY "worker_ingress_endpoints_function_access" ON "private"."worker_ingress_endpoints"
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

CREATE POLICY "learner_activity_broadcast_receive" ON "realtime"."messages"
  FOR SELECT
  TO "authenticated"
  USING (((EXTENSION = 'broadcast'::text) AND (( SELECT realtime.topic() AS topic) = ('user:'::text || (( SELECT auth.uid() AS uid))::text))));

CREATE POLICY "assignment_downloads_learner_download" ON "storage"."objects"
  FOR SELECT
  TO "authenticated"
  USING
    (((bucket_id = 'assignment-downloads'::text) AND storage.allow_any_operation(ARRAY['object.get_authenticated_info'::text, 'object.get_authenticated'::text,
    'object.sign'::text]) AND private.can_download_assignment_object(bucket_id, name)));

CREATE POLICY "assignment_downloads_worker_upload" ON "storage"."objects"
  FOR INSERT
  TO "ainigma_artifact_storage_uploader"
  WITH CHECK (((bucket_id = 'assignment-downloads'::text) AND private.can_upload_assignment_download_object(bucket_id, name)));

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

COMMENT ON COLUMN "public"."courses"."course_definition_release_id" IS 'Latest compiler release reached by this rolling offering. NULL means no compiler release has been published since the offering was created, so the web app follows deployed content by course_definition_key. Non-archived offerings advance from NULL and between releases; archived offerings retain their final pointer. Assignment publication and grading require a non-null value.';

COMMENT ON COLUMN "public"."courses"."membership_verification" IS 'Post-approval course membership gate: external_membership requires the configured provider group; approval_only relies on first-party identity and request approval.';

COMMENT ON COLUMN "public"."courses"."offering_key" IS 'Immutable term or cohort key, unique within a course definition. Web routes append it to the course definition key; the stored value stays separate.';

COMMENT ON EXTENSION "pg_cron" IS 'Job scheduler for PostgreSQL';

COMMENT ON EXTENSION "pgmq" IS 'A lightweight message queue. Like AWS SQS and RSMQ but on Postgres.';

COMMENT ON FUNCTION "private"."assignment_generation_instance_prerequisites_complete"(uuid) IS 'Check that a pending instance generation has committed artifact provenance and every verifier.';

COMMENT ON FUNCTION "private"."claim_assignment_artifact_build"(uuid, uuid, integer) IS 'Claim a queued artifact build using the session-bound builder host and process lease.';

COMMENT ON FUNCTION "private"."claim_assignment_instance_cleanup"(uuid, uuid, integer) IS 'Claim one cleanup event on the worker that owns the resource.';

COMMENT ON FUNCTION "private"."claim_assignment_instance_provision"(uuid, uuid, integer) IS 'Claim or recover one fenced, idempotent instance provision operation.';

COMMENT ON FUNCTION "private"."complete_assignment_artifact_build"(uuid, uuid, text, text) IS 'Commit build provenance and promote only complete download-only generations; instance candidates remain pending.';

COMMENT ON FUNCTION "private"."complete_assignment_instance_cleanup"(uuid, uuid, uuid, uuid) IS 'Commit idempotent instance destruction; an already-missing instance is a worker success.';

COMMENT ON FUNCTION "private"."complete_assignment_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) IS 'Commit one verified instance readiness event and a non-secret connection descriptor.';

COMMENT ON FUNCTION "private"."configure_assignment_instance_capacity"(integer, integer, integer, integer, integer) IS 'Set bounded instance fleet capacity, provisioning timeout, and execution lifetime.';

COMMENT ON FUNCTION "private"."configure_github_course_definition"(text, text, text, text, text, text) IS 'Publisher-only, retry-safe admission of GitHub adapter configuration into the provider-neutral course-definition target. The identity issuer is the exact Supabase GitHub issuer https://api.github.com. Exact retries are no-ops and this operation never retargets an existing definition.';

COMMENT ON FUNCTION "private"."current_worker_host_id"() IS 'Resolve worker authority from session_user; caller-supplied host IDs are not accepted.';

COMMENT ON FUNCTION "private"."emit_assignment_instance_cleanup"(uuid, integer) IS 'Create or release exactly one PGMQ cleanup delivery for one control operation.';

COMMENT ON FUNCTION "private"."enqueue_assignment_generation_operation"(uuid) IS 'Create one durable artifact-build operation and enqueue a versioned PGMQ envelope for a pending non-static generation.';

COMMENT ON FUNCTION "private"."enqueue_assignment_operation"(uuid, private.assignment_generation_operation_kind) IS 'Create one durable generation operation and enqueue its derived capability-specific PGMQ envelope.';

COMMENT ON FUNCTION "private"."ensure_assignment_instance_cleanup"(uuid, integer) IS 'Persist one idempotent automatic cleanup control and its delayed PGMQ delivery.';

COMMENT ON FUNCTION "private"."fail_assignment_artifact_build"(uuid, uuid, text) IS 'Fence and fail one claimed artifact build while preserving any current generation.';

COMMENT ON FUNCTION "private"."fail_assignment_instance_provision"(uuid, uuid, uuid, uuid, text) IS 'Record a terminal provisioning failure; a later event trigger queues cleanup.';

COMMENT ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp with time zone, timestamp
  with time zone, text, private.course_membership_verification, private.course_offering_status) IS 'Publisher-only, retry-safe registration of a rolling offering and its initial owner. A new offering starts without a synthetic release, follows deployed web content, and advances when a real compiler release is published. Auth user creation remains outside SQL, and assignment publication remains release-backed.';

COMMENT ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) IS 'Publisher-only atomic assignment release. The expected release is a compare-and-swap fence and may be NULL only for an offering awaiting its first release.';

COMMENT ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) IS 'Publisher-only idempotent publication of release assignments into one offering.';

COMMENT ON FUNCTION "private"."purge_assignment_submission_answers"(integer) IS 'Bounded answer purge that retains unreviewed manual work and extends retention after the latest review; immutable evidence survives.';

COMMENT ON FUNCTION "private"."register_assignment_verifier_pepper"(uuid) IS 'Register an opaque Vault secret reference without exposing Vault access to callers.';

COMMENT ON FUNCTION "private"."register_generated_assignment_verifier"(uuid, uuid, text, text, uuid) IS 'Store only a Vault-backed HMAC digest for one claimed generated-answer subpart.';

COMMENT ON FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) IS 'Publisher-only shared verifier registration with Vault-backed HMAC self-test.';

COMMENT ON FUNCTION "private"."renew_assignment_artifact_build"(uuid, uuid, integer) IS 'Renew an active artifact-build lease without accepting a caller-supplied host identity.';

COMMENT ON FUNCTION "private"."renew_assignment_instance_cleanup"(uuid, uuid, integer) IS 'Renew a running cleanup operation lease; this is not instance health reporting.';

COMMENT ON FUNCTION "private"."renew_assignment_instance_provision"(uuid, uuid, integer) IS 'Renew an active provisioning lease; this is not instance health reporting.';

COMMENT ON FUNCTION "private"."schedule_assignment_instance_cleanup"() IS 'Schedule expiry cleanup or immediately release cleanup after an explicit event.';

COMMENT ON FUNCTION "private"."start_worker_process"(uuid) IS 'Install a host-local process fencing epoch. This is not a health lease: a newer epoch fences and may recover only that host''s in-flight work; per-operation leases remain authoritative.';

COMMENT ON FUNCTION "private"."unique_active_profile_identifier"(uuid, private.profile_identifier_kind, text) IS 'Returns one active profile identifier only when the requested provider fact is unambiguous.';

COMMENT ON FUNCTION "private"."validate_assignment_bookmark_subpart"() IS 'Defensive trigger validation preventing answer subparts from being stored as bookmarks.';

COMMENT ON FUNCTION "public"."clear_my_activity"(bigint) IS 'Advance the authenticated learner clear cursor through one owned activity event.';

COMMENT ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp with time zone, text, text, uuid) IS 'Owner/instructor-only audited deadline extension; caller identity is derived from Auth.';

COMMENT ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) IS 'Return one retained answer and latest review to an active owner/instructor of the same offering.';

COMMENT ON FUNCTION "public"."get_my_assignment_download"(uuid, uuid) IS 'Authorize one learner-owned download from the current ready generation and return its private storage locator to the delivery layer.';

COMMENT ON FUNCTION "public"."get_my_assignment_generation"(uuid) IS 'Return only the authenticated learner current/pending generation summary.';

COMMENT ON FUNCTION "public"."get_my_assignment_instance"(uuid) IS 'Return one authorized instance record and a non-secret connection descriptor.';

COMMENT ON FUNCTION "public"."get_my_assignment_progress"(text, text) IS 'Return the assignment identity, current learner subpart completion, points, bookmark state, deadline, and generation-lock summary.';

COMMENT ON FUNCTION "public"."get_my_assignment_submission"(uuid) IS 'Return one active learner own retained answer payload and latest review outcome.';

COMMENT ON FUNCTION "public"."get_my_assignment_workspace_status"(uuid) IS 'Return the authenticated learner lifecycle for generated files and an optional remote instance without exposing worker errors.';

COMMENT ON FUNCTION "public"."get_my_course_progress"(text) IS 'Return current offering totals, repricing stable completed subparts using published points without rewriting award history.';

COMMENT ON FUNCTION "public"."get_my_learning_workspace"() IS 'Return the authenticated learner workspace projection without authored course content or verifier material.';

COMMENT ON FUNCTION "public"."list_course_assignment_grades"(text, text, bigint, integer) IS 'Owner/instructor offering-scoped progress review with an event-id keyset cursor; no answer or verifier material.';

COMMENT ON FUNCTION "public"."list_course_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'Owner/instructor offering-scoped submission verdict review with a timestamp/UUID keyset cursor; no answer payload.';

COMMENT ON FUNCTION "public"."list_my_activity"(bigint, integer) IS 'Return one bounded keyset page of the authenticated learner activity history.';

COMMENT ON FUNCTION "public"."list_my_assignment_instances"(text, text) IS 'List learner-owned instance records and their non-secret connection descriptors.';

COMMENT ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'List the active learner own submission outcomes and latest review metadata without returning answer payloads.';

COMMENT ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) IS 'Learner-owned generation request with exact-version, deadline, lock, and idempotency enforcement.';

COMMENT ON FUNCTION "public"."request_assignment_instance_restart"(uuid, text) IS 'Persist a replacement generation and an immediate cleanup event.';

COMMENT ON FUNCTION "public"."request_assignment_instance_stop"(uuid, text) IS 'Persist an immediate stop event and release any scheduled cleanup delivery.';

COMMENT ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) IS 'Append one offering-scoped owner/instructor review and atomically replace the current score/completion projection.';

COMMENT ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) IS 'Set one authenticated learner bookmark without affecting grading or generation locks.';

COMMENT ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) IS 'Learner-only current-generation submission with manual-review routing or Vault-backed HMAC verification, durable attempts, and atomic automatic awards.';

COMMENT ON TABLE "private"."assignment_bookmarks" IS 'Learner-controlled completion projection restricted to bookmark subparts; it does not affect grades or generation locks.';

COMMENT ON TABLE "private"."assignment_definitions" IS 'Stable authored assignment identities within a reusable course definition.';

COMMENT ON TABLE "private"."assignment_generation_artifacts" IS 'Private artifact provenance committed before artifact generations are promoted or instance provisioning is admitted.';

COMMENT ON TABLE "private"."assignment_generation_operations" IS 'Fenced generation work operations; PGMQ delivery does not grant authority by itself.';

COMMENT ON TABLE "private"."assignment_generations" IS 'Durable learner generation history pinned to one exact offering release and assignment version.';

COMMENT ON TABLE "private"."assignment_grading_events" IS 'Append-only automatic award and staff review evidence; it contains no submitted or expected answer.';

COMMENT ON TABLE "private"."assignment_group_deadline_events" IS 'Append-only audit evidence for global and learner-specific deadline extensions.';

COMMENT ON TABLE "private"."assignment_group_learner_extensions" IS 'Current learner-specific deadline extensions constrained to the same offering membership.';

COMMENT ON TABLE "private"."assignment_groups" IS 'Offering-specific assignment groups and their shared submission deadlines.';

COMMENT ON TABLE "private"."assignment_ingress_accounting" IS 'Durable teaching admission state keyed only by learner profile and assignment.';

COMMENT ON TABLE "private"."assignment_ingress_policies" IS 'Immutable resolved challenge-ingress policy revisions for offering assignments.';

COMMENT ON TABLE "private"."assignment_instance_capacity" IS 'Operator-managed instance capacity, provisioning timeout, and bounded lifetime.';

COMMENT ON TABLE "private"."assignment_instance_control_operations" IS 'Durable stop/restart requests and fenced cleanup outcomes.';

COMMENT ON TABLE "private"."assignment_instances" IS 'Fenced instance reservations; ready means verified during provisioning only.';

COMMENT ON TABLE "private"."assignment_learner_states" IS 'One serialized learner-assignment state row; generation requests, promotion, and grading lock this row.';

COMMENT ON TABLE "private"."assignment_submission_answers" IS 'Separately retained raw/normalized answer payloads subject to bounded cleanup.';

COMMENT ON TABLE "private"."assignment_submissions" IS 'Immutable non-answer verdict and context evidence with durable idempotency and keyed fingerprint.';

COMMENT ON TABLE "private"."assignment_subpart_progress" IS 'Current completion and score projection; append-only grading evidence remains authoritative history.';

COMMENT ON TABLE "private"."assignment_verifier_peppers" IS 'Opaque references to Vault secrets; plaintext pepper values never enter the application schema.';

COMMENT ON TABLE "private"."assignment_verifiers" IS 'HMAC verifier material scoped to one shared version/subpart or one generated learner generation.';

COMMENT ON TABLE "private"."assignment_version_subparts" IS 'Immutable version-scoped interaction and scoring contracts.';

COMMENT ON TABLE "private"."assignment_versions" IS 'Immutable exact-SemVer assignment contracts. A version is not a content digest.';

COMMENT ON TABLE "private"."assignments" IS 'Stable offering assignment identities with current release/version pointers; evidence is independently pinned. A rolling offering with a NULL course release cannot publish assignments until its first release is published.';

COMMENT ON TABLE "private"."challenge_ingress_sessions" IS 'Durable idempotent admission reservations and independently leased relay observations.';

COMMENT ON TABLE "private"."course_announcements" IS 'Append-only dated announcements shown to active members of one course offering.';

COMMENT ON TABLE "private"."course_definition_external_email_domains" IS 'Allowed email domain suffixes for invitations to a course definition.';

COMMENT ON TABLE "private"."course_definition_external_groups" IS 'The trusted external provider group configured for each reusable course definition.';

COMMENT ON TABLE "private"."course_definition_releases" IS 'Immutable Ainigma compiler outputs for reusable course definitions.';

COMMENT ON TABLE "private"."course_release_assignments" IS 'Exact assignment-version mappings included in one compiler release.';

COMMENT ON TABLE "private"."course_repository_provisioning" IS 'Durable idempotent outbox for one external submissions repository per offering and profile.';

COMMENT ON TABLE "private"."external_platform_webhook_events" IS 'Durable, deduplicated provider webhook inbox; payloads are hints and never direct authorization.';

COMMENT ON TABLE "private"."ingress_hosts" IS 'Operator-managed ingress identities derived from dedicated PostgreSQL logins.';

COMMENT ON TABLE "private"."learner_activity_events" IS 'Immutable learner-visible course and readiness history. Each event kind has a constrained relational target; Broadcast is derived delivery only.';

COMMENT ON TABLE "private"."learner_activity_inbox_states" IS 'One monotonic per-profile cursor hiding recent notifications without deleting activity history.';

COMMENT ON TABLE "private"."learner_challenge_credentials" IS 'One reusable opaque account ticket; plaintext is available only through owner-scoped HTTPS RPCs.';

COMMENT ON TABLE "private"."worker_hosts" IS 'Operator-managed bindings between worker hosts, dedicated database login roles, and one offering per active instance worker; legacy unbound instance workers are denied new work until bound.';

COMMENT ON TABLE "private"."worker_ingress_endpoints" IS 'Versioned worker transport endpoints; remote mTLS rows are disabled metadata only.';

COMMENT ON TABLE "public"."courses" IS 'Operational course offerings. Titles, navigation, and authored content remain in Git. Non-archived offerings follow successive compiler releases; a new offering may start without one and render the deployed web definition until the first release is published. Assignment publication still requires a concrete release.';

COMMENT ON TABLE "public"."profiles" IS 'Provider-neutral application identities. Authorization claims remain private.';

REVOKE ALL ON FUNCTION "private"."rational_sum"(numeric, numeric) FROM PUBLIC;

GRANT USAGE ON TYPE "private"."assignment_answer_byte_limit" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_capability" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_download_media_type" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_download_name" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_group_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_idempotency_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_semver_range" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_subpart_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_weight" TO "postgres";

GRANT USAGE ON TYPE "private"."course_definition_key" TO "postgres";

GRANT USAGE ON TYPE "private"."course_roster_identifier_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."exact_fraction_denominator" TO "postgres";

GRANT USAGE ON TYPE "private"."exact_fraction_numerator" TO "postgres";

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

REVOKE ALL ON FUNCTION "private"."add_rational"(private.rational_value, numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."admit_challenge_connection"(bytea, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."admit_challenge_connection"(bytea, uuid, uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "private"."advance_offering_assignment_contracts"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."advance_open_course_offerings_to_release"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."advance_open_course_offerings_to_release"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."assignment_download_object_name"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."assignment_download_object_name"(uuid, text, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."assignment_generation_instance_prerequisites_complete"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_hmac_digest"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_instance_control_result"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_progress_status"(integer, integer, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_queue_delivery"(text, uuid, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."assignment_queue_delivery"(text, uuid, text, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."assignment_required_answers_complete"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_submission_fingerprint"(uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_version_subpart_points"(uuid, uuid, numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."backfill_assignment_ingress_policies"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."backfill_assignment_ingress_policies"(uuid, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."backfill_learner_challenge_credentials"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."backfill_learner_challenge_credentials"(uuid, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."bind_ingress_worker_endpoint"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."bind_ingress_worker_endpoint"(uuid, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."bind_instance_worker_offering"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."bind_instance_worker_offering"(uuid, uuid) TO "ainigma_maintenance";

REVOKE ALL
  ON FUNCTION "private"."branch_course_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.course_membership_verification)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."branch_course_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.course_membership_verification)
  TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."build_course_repository_name"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."can_download_assignment_object"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_download_assignment_object"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."can_upload_assignment_download_object"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_upload_assignment_download_object"(text, text) TO "ainigma_artifact_storage_uploader";

REVOKE ALL ON FUNCTION "private"."can_view_profile"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_view_profile"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."cancel_assignment_instance_generation"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."challenge_execution_eligible"(uuid, uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."claim_assignment_artifact_build"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_assignment_artifact_build"(uuid, uuid, integer) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."claim_assignment_instance_cleanup"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_assignment_instance_cleanup"(uuid, uuid, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."claim_assignment_instance_provision"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_assignment_instance_provision"(uuid, uuid, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_next_assignment_work"(uuid, text, integer) TO "ainigma_artifact_builder", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."claim_worker_challenge_session"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_worker_challenge_session"(uuid, uuid) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."close_archived_offering_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."close_challenge_sessions"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."close_challenge_sessions"(uuid, jsonb) TO "ainigma_ingress", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."close_completed_challenge_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."close_membership_challenge_sessions"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."complete_assignment_artifact_build"(uuid, uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_assignment_artifact_build"(uuid, uuid, text, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."complete_assignment_instance_cleanup"(uuid, uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_assignment_instance_cleanup"(uuid, uuid, uuid, uuid) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."complete_assignment_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_assignment_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."complete_course_repository_provisioning"(uuid, uuid, uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_course_repository_provisioning"(uuid, uuid, uuid, text, text, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."complete_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, uuid) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."complete_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, uuid)
  TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."configure_assignment_instance_capacity"(integer, integer, integer, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."configure_assignment_instance_capacity"(integer, integer, integer, integer, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."configure_github_course_definition"(text, text, text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."configure_github_course_definition"(text, text, text, text, text, text) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."confirm_external_course_access"(uuid, uuid, text, text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."confirm_external_course_access"(uuid, uuid, text, text, text, text, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."consume_assignment_request_limit"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_challenge_relay_side"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_ingress_host_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_profile_id"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."current_profile_id"() TO "authenticated";

REVOKE ALL ON FUNCTION "private"."current_worker_host_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_assignment_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_assignment_group_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."emit_assignment_instance_cleanup"(uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."end_challenge_assignment_execution"(uuid, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enqueue_assignment_generation_operation"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enqueue_assignment_operation"(uuid, private.assignment_generation_operation_kind) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enqueue_course_repository_provisioning"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."enqueue_course_repository_provisioning"(uuid, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."ensure_assignment_instance_cleanup"(uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."ensure_auth_user_profile"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."ensure_auth_user_profile"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."ensure_learner_challenge_credential"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."ensure_membership_challenge_credential"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."fail_assignment_artifact_build"(uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."fail_assignment_artifact_build"(uuid, uuid, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."fail_assignment_instance_provision"(uuid, uuid, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."fail_assignment_instance_provision"(uuid, uuid, uuid, uuid, text) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."get_assignment_work_input"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."get_assignment_work_input"(uuid, uuid) TO "ainigma_artifact_builder", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."handle_auth_identity_changed"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."handle_auth_user_created"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."has_course_role"(uuid, private.course_membership_role[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."has_course_role"(uuid, private.course_membership_role[]) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."initialize_assignment_ingress_policy"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."jsonb_is_nonnegative_integer"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."jsonb_matches_object_shape"(jsonb, jsonb, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."list_external_course_access_to_reconcile"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."list_external_course_access_to_reconcile"() TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."lock_assignment_execution"(uuid, uuid, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_work"(text, bigint, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."lock_work"(text, bigint, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."new_challenge_ticket"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."normalize_assignment_answer"(private.assignment_normalizer, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."parse_assignment_subpart_input"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."parse_exact_fraction_input"(jsonb) FROM PUBLIC;

REVOKE ALL
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status)
  TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_assignment_ingress_policy"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_assignment_ingress_policy"(uuid, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_course_release_assignments"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_course_release_assignments"(uuid, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."purge_assignment_submission_answers"(integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."purge_assignment_submission_answers"(integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."read_work"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."read_work"(text, jsonb) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."reap_challenge_ingress_sessions"(uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reconcile_auth_identities"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reconcile_auth_identities"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."reconcile_auth_users"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reconcile_auth_users"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_completed_assignment_activity"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."record_course_access_granted_activity"() FROM PUBLIC;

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

REVOKE ALL ON FUNCTION "private"."record_ready_assignment_activity"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."record_ready_repository_activity"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reduce_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."refresh_assignment_generation_locks"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_assignment_definition"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_definition"(text, text) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_assignment_generation_output"(uuid, uuid, text, text, text, text, text, text, bigint, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_generation_output"(uuid, uuid, text, text, text, text, text, text, bigint, jsonb) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_assignment_verifier_pepper"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_verifier_pepper"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, integer, integer, private.assignment_capability[], jsonb, text) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, integer, integer, private.assignment_capability[], jsonb, text)
  TO "ainigma_publisher";

REVOKE ALL
  ON FUNCTION
    "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
    integer, private.assignment_grading_mode)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION
    "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
    integer, private.assignment_grading_mode)
  TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_course_definition_release"(text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_course_definition_release"(text, text, text, text) TO "ainigma_maintenance", "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_generated_assignment_verifier"(uuid, uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_generated_assignment_verifier"(uuid, uuid, text, text, uuid) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_worker_ingress_endpoint"(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."register_worker_ingress_endpoint"(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean)
  TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."reject_mutation"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reject_mutation"() TO "postgres";

REVOKE ALL ON FUNCTION "private"."renew_assignment_artifact_build"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_assignment_artifact_build"(uuid, uuid, integer) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."renew_assignment_instance_cleanup"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_assignment_instance_cleanup"(uuid, uuid, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."renew_assignment_instance_provision"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_assignment_instance_provision"(uuid, uuid, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."renew_challenge_sessions"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_challenge_sessions"(uuid, jsonb) TO "ainigma_ingress", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."report_identity_anomalies"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."report_identity_anomalies"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."request_auth_user_id"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."request_auth_user_id"() TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."revoke_assignment_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_assignment_instance_cleanup"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_course_repository"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_external_invitation"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."send_learner_activity_broadcast"(uuid, bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."send_learner_activity_broadcast"(uuid, bigint) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."send_work"(text, jsonb, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."send_work"(text, jsonb, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."set_updated_at"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."set_updated_at"() TO "postgres";

REVOKE ALL ON FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."start_external_course_access"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."start_ingress_process"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."start_ingress_process"(uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "private"."start_worker_process"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."start_worker_process"(uuid) TO "ainigma_artifact_builder", "ainigma_instance_worker";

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

REVOKE ALL ON FUNCTION "private"."valid_assignment_semver"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_assignment_semver_range"(text) FROM PUBLIC;

REVOKE ALL
  ON FUNCTION
    "private"."valid_assignment_subpart_contract"(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer,
    private.assignment_grading_mode)
  FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_credit_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_reduced_fraction"(integer, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_reduced_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_sha256_hex"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_worker_lease_seconds"(integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_bookmark_subpart"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_grading_event"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_release_publication"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_submission_grading_mode"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_assignment_subpart_publication"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."weighted_points"(numeric, numeric, numeric, numeric, numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, public.course_roster_identifier_kind, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."clear_my_activity"(bigint) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."clear_my_activity"(bigint) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."clear_my_activity"(bigint) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."clear_my_activity"(bigint) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_course_assignment_submission"(text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_download"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_download"(uuid, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_download"(uuid, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_download"(uuid, uuid) TO "authenticated";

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

REVOKE ALL ON FUNCTION "public"."get_my_assignment_submission"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_submission"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_submission"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_submission"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_workspace_status"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_workspace_status"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_workspace_status"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_workspace_status"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_challenge_connection_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_challenge_connection_status"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_connection_status"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_connection_status"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_challenge_ticket"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_challenge_ticket"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_ticket"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_challenge_ticket"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_course_repository"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_course_repository"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_repository"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_repository"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_learning_workspace"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_learning_workspace"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_learning_workspace"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_learning_workspace"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_profile"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_profile"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_profile"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_profile"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_available_courses"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_available_courses"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_available_courses"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_available_courses"() TO "anon", "authenticated";

REVOKE ALL ON FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_access_requests"(text, public.course_access_request_status, text) TO "authenticated";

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

REVOKE ALL ON FUNCTION "public"."list_my_activity"(bigint, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_activity"(bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_activity"(bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_activity"(bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_assignment_instances"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_assignment_instances"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_instances"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_instances"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_assignment_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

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

REVOKE ALL ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_assignment_submission"(text, uuid, boolean, integer, integer, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."rotate_my_challenge_ticket"(integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."rotate_my_challenge_ticket"(integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."rotate_my_challenge_ticket"(integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."rotate_my_challenge_ticket"(integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_course_enrollment_mode"(text, public.course_enrollment_mode) TO "authenticated";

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

REVOKE ALL ON SCHEMA "private" FROM "ainigma_artifact_storage_uploader";

GRANT USAGE ON SCHEMA "private" TO "ainigma_artifact_storage_uploader";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_external_provisioning_worker";

GRANT USAGE ON SCHEMA "private" TO "ainigma_external_provisioning_worker";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_ingress";

GRANT USAGE ON SCHEMA "private" TO "ainigma_ingress";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_instance_worker";

GRANT USAGE ON SCHEMA "private" TO "ainigma_instance_worker";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_maintenance";

GRANT USAGE ON SCHEMA "private" TO "ainigma_maintenance";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_publisher";

GRANT USAGE ON SCHEMA "private" TO "ainigma_publisher";

REVOKE ALL ON SCHEMA "private" FROM "service_role";

GRANT USAGE ON SCHEMA "private" TO "service_role";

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

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_ingress_accounting" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_ingress_accounting" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_ingress_policies" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_ingress_policies" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_instance_capacity" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_instance_capacity" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_instance_control_operations" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_instance_control_operations" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_instances" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_instances" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_learner_states" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_learner_states" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_request_limits" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_request_limits" TO "postgres";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."assignment_submission_answers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_submission_answers" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_submissions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_submissions" TO "postgres";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."assignment_subpart_progress" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_subpart_progress" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_verifier_peppers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_verifier_peppers" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_verifiers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_verifiers" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_version_subparts" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_version_subparts" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_versions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_versions" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignments" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignments" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."auth_user_links" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."auth_user_links" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."challenge_ingress_sessions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."challenge_ingress_sessions" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."course_access_requests" TO "ainigma_function_owner", "ainigma_maintenance";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_access_requests" TO "postgres";

GRANT SELECT ON TABLE "private"."course_announcements" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_announcements" TO "postgres";

GRANT SELECT ("course_definition_key") ON TABLE "private"."course_definition_external_email_domains" TO "ainigma_external_provisioning_worker";

GRANT SELECT ("domain_suffix") ON TABLE "private"."course_definition_external_email_domains" TO "ainigma_external_provisioning_worker";

GRANT INSERT, SELECT ON TABLE "private"."course_definition_external_email_domains" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_definition_external_email_domains" TO "postgres";

GRANT SELECT ("course_definition_key") ON TABLE "private"."course_definition_external_groups" TO "ainigma_external_provisioning_worker";

GRANT SELECT ("email_domain_enforced") ON TABLE "private"."course_definition_external_groups" TO "ainigma_external_provisioning_worker";

GRANT INSERT, SELECT ON TABLE "private"."course_definition_external_groups" TO "ainigma_function_owner";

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

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."external_platform_webhook_events" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."external_platform_webhook_events" TO "ainigma_maintenance";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."external_platform_webhook_events" TO "postgres";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."ingress_allowed_worker_endpoints" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."ingress_allowed_worker_endpoints" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."ingress_hosts" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."ingress_hosts" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."learner_activity_events" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."learner_activity_events" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."learner_activity_inbox_states" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."learner_activity_inbox_states" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."learner_challenge_credentials" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."learner_challenge_credentials" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."profile_identifiers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."profile_identifiers" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_assignment_support" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."worker_assignment_support" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_hosts" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."worker_hosts" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_ingress_endpoints" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."worker_ingress_endpoints" TO "postgres";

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

GRANT USAGE ON TYPE "private"."assignment_completion_source" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_operation_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_operation_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_output_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_slot" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_grading_event_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_grading_mode" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_instance_control_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_instance_control_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_instance_state" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_normalizer" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_progress_source" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_progress_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_submission_verdict" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_subpart_input" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_subpart_type" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_verifier_algorithm" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_verifier_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_verifier_pepper_status" TO "postgres";

GRANT USAGE ON TYPE "private"."challenge_ingress_session_state" TO "postgres";

GRANT USAGE ON TYPE "private"."course_access_authorization_status" TO "postgres";

GRANT USAGE ON TYPE "private"."course_access_decision_source" TO "postgres";

GRANT USAGE ON TYPE "private"."course_membership_event_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."course_membership_role" TO "postgres";

GRANT USAGE ON TYPE "private"."course_membership_status" TO "postgres";

GRANT USAGE ON TYPE "private"."course_membership_verification" TO "postgres";

GRANT USAGE ON TYPE "private"."course_offering_status" TO "postgres";

GRANT USAGE ON TYPE "private"."course_roster_allowlist_status" TO "postgres";

GRANT USAGE ON TYPE "private"."exact_fraction_input" TO "postgres";

GRANT USAGE ON TYPE "private"."external_course_access_state" TO "postgres";

GRANT USAGE ON TYPE "private"."external_invitation_method" TO "postgres";

GRANT USAGE ON TYPE "private"."external_platform_webhook_state" TO "postgres";

GRANT USAGE ON TYPE "private"."ingress_host_status" TO "postgres";

GRANT USAGE ON TYPE "private"."ingress_transport_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."learner_activity_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."profile_identifier_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."rational_value" TO "postgres";

GRANT USAGE ON TYPE "private"."repository_provisioning_state" TO "postgres";

GRANT USAGE ON TYPE "private"."worker_host_status" TO "postgres";

GRANT USAGE ON TYPE "private"."worker_kind" TO "postgres";

GRANT USAGE ON TYPE "public"."assignment_workspace_state" TO "postgres";

GRANT USAGE ON TYPE "public"."course_access_request_status" TO "postgres";

GRANT USAGE ON TYPE "public"."course_enrollment_mode" TO "postgres";

REVOKE ALL ON TYPE "public"."course_roster_identifier_kind" FROM PUBLIC;

GRANT USAGE ON TYPE "public"."course_roster_identifier_kind" TO "authenticated", "postgres";

GRANT SELECT ON TABLE "private"."auth_identities" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."auth_identities" TO "postgres";

GRANT SELECT ON TABLE "private"."auth_users" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."auth_users" TO "postgres";

SELECT cron.schedule_in_database('purge-external-platform-webhooks', '0 3 * * *', 'select private.purge_external_platform_webhook_events()', 'postgres', NULL, true);

CREATE DOMAIN "private"."assignment_semver" AS text CONSTRAINT "assignment_semver_check"
  CHECK (((VALUE IS NULL) OR private.valid_assignment_semver(VALUE)));

CREATE OR REPLACE FUNCTION private.assignment_submission_detail (
  p_submission_id uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    assignment_id                        uuid,
    course_id                            uuid,
    assignment_key                       private.assignment_key,
    assignment_version                   private.assignment_semver,
    subpart_key                          private.assignment_subpart_key,
    grading_mode                         private.assignment_grading_mode,
    verdict                              private.assignment_submission_verdict,
    automatic_points_awarded_numerator   numeric,
    automatic_points_awarded_denominator numeric,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_answer                     text,
    answer_available                     boolean,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     numeric,
    current_points_awarded_denominator   numeric,
    completion_source                    private.assignment_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              numeric,
    review_credit_denominator            numeric,
    review_points_awarded_numerator      numeric,
    review_points_awarded_denominator    numeric,
    review_feedback                      text,
    reviewer_profile_id                  uuid,
    reviewer_role                        private.course_membership_role,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select submission.submission_id,
         submission.profile_id,
         submission.assignment_id,
         submission.course_id,
         submission.assignment_key,
         version.assignment_version,
         submission.subpart_key,
         submitted_subpart.grading_mode,
         submission.verdict,
         submission.points_awarded_numerator::numeric,
         submission.points_awarded_denominator::numeric,
         submission.attempt_number::integer,
         submission.generation_id,
         answer.submitted_answer,
         answer.submission_id is not null,
         submission.submitted_at,
         progress.profile_id is not null,
         coalesce(current_points.numerator, 0),
         coalesce(current_points.denominator, 1),
         progress.source::text::private.assignment_completion_source,
         review.grading_event_id,
         review.review_completed,
         review.credit_numerator,
         review.credit_denominator,
         review.points_awarded_numerator,
         review.points_awarded_denominator,
         review.feedback,
         review.reviewer_profile_id,
         review.reviewer_role,
         review.created_at
  from private.assignment_submissions as submission
  join private.assignment_versions as version
    on version.id = submission.assignment_version_id
   and version.assignment_definition_id = submission.assignment_definition_id
   and version.assignment_key = submission.assignment_key
  join private.assignment_version_subparts as submitted_subpart
    on submitted_subpart.id = submission.subpart_id
   and submitted_subpart.assignment_version_id = submission.assignment_version_id
   and submitted_subpart.assignment_definition_id = submission.assignment_definition_id
   and submitted_subpart.assignment_key = submission.assignment_key
   and submitted_subpart.subpart_key = submission.subpart_key
  join private.assignments as assignment
    on assignment.id = submission.assignment_id
   and assignment.course_id = submission.course_id
  left join private.assignment_versions as current_version
    on current_version.id = assignment.assignment_version_id
   and current_version.assignment_definition_id = assignment.assignment_definition_id
   and current_version.assignment_key = assignment.assignment_key
  left join private.assignment_version_subparts as current_subpart
    on current_subpart.assignment_version_id = assignment.assignment_version_id
   and current_subpart.assignment_definition_id = assignment.assignment_definition_id
   and current_subpart.assignment_key = assignment.assignment_key
   and current_subpart.subpart_key = submission.subpart_key
  left join lateral (
    select sum(subpart.weight)::numeric as total_weight
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = assignment.assignment_version_id
  ) as current_weights on true
  left join private.assignment_submission_answers as answer
    on answer.submission_id = submission.submission_id
   and answer.profile_id = submission.profile_id
   and answer.assignment_id = submission.assignment_id
   and answer.course_id = submission.course_id
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = submission.profile_id
   and progress.assignment_id = submission.assignment_id
   and progress.course_id = submission.course_id
   and progress.subpart_key = submission.subpart_key
  left join lateral private.weighted_points(
    current_version.points_numerator,
    current_version.points_denominator,
    current_subpart.weight,
    current_weights.total_weight,
    coalesce(progress.credit_numerator, 0),
    coalesce(progress.credit_denominator, 1)
  ) as current_points on true
  left join lateral (
    select event_row.*
    from private.assignment_grading_events as event_row
    where event_row.event_kind = 'review'
      and event_row.source_submission_id = submission.submission_id
    order by event_row.grading_event_id desc
    limit 1
  ) as review on true
  where submission.submission_id = p_submission_id;
$function$;

ALTER FUNCTION "private"."assignment_submission_detail"(uuid) OWNER TO "ainigma_function_owner";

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
  v_operator_match text[];
  v_operator text;
  v_range_version text;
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
    v_operator_match := pg_catalog.regexp_match(v_token, '^(\^|~|>=|<=|>|<|=)');
    v_operator := coalesce(v_operator_match[1], '');
    v_range_version := pg_catalog.regexp_replace(
      v_token,
      '^(\^|~|>=|<=|>|<|=)?',
      ''
    );

    if not private.valid_assignment_semver(v_range_version) then
      return false;
    end if;

    if v_operator in ('', '=') then
      if p_version::text <> v_range_version then
        return false;
      end if;
      continue;
    end if;

    v_range_core := array[
      pg_catalog.split_part(v_range_version, '.', 1)::bigint,
      pg_catalog.split_part(v_range_version, '.', 2)::bigint,
      pg_catalog.split_part(
        pg_catalog.split_part(pg_catalog.split_part(v_range_version, '.', 3), '-', 1),
        '+',
        1
      )::bigint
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

COMMENT ON FUNCTION "private"."assignment_submission_detail"(uuid) IS 'Internal raw-answer and latest-review projection used only by authorized learner/staff wrappers.';

COMMENT ON FUNCTION "private"."assignment_version_satisfies_range"(private.assignment_semver, private.assignment_semver_range) IS 'Evaluate the supported worker SemVer range against one exact assignment version.';

GRANT USAGE ON TYPE "private"."assignment_semver" TO "postgres";

REVOKE ALL ON FUNCTION "private"."assignment_submission_detail"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_version_satisfies_range"(private.assignment_semver, private.assignment_semver_range) FROM PUBLIC;

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "assignment_version" private.assignment_semver NOT NULL;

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

REVOKE ALL ON FUNCTION "private"."worker_supports_assignment_version"(uuid, uuid) FROM PUBLIC;

ALTER TABLE "private"."assignment_generation_artifacts"
  ADD CONSTRAINT "assignment_generation_artifacts_digest_check" CHECK (private.valid_sha256_hex(artifact_digest));

ALTER TABLE "private"."assignment_generation_outputs"
  ADD CONSTRAINT "assignment_generation_outputs_check" CHECK ((((output_kind = 'download'::private.assignment_generation_output_kind) AND (object_ref IS
    NOT NULL) AND (object_ref = btrim(object_ref)) AND ((char_length(object_ref) >= 1) AND (char_length(object_ref) <= 2048)) AND (object_ref !~ '[[:cntrl:]]'::text) AND
    private.valid_sha256_hex(object_digest) AND (object_ref = private.assignment_download_object_name(generation_id, output_key, object_digest)) AND (object_digest IS
    NOT NULL) AND ((size_bytes >= 0) AND (size_bytes <= 52428800)) AND (((download_name IS NULL) AND (media_type IS NULL)) OR ((download_name IS NOT NULL) AND (media_type IS
    NOT NULL))) AND (instruction_data IS NULL)) OR
    ((output_kind = 'instruction_data'::private.assignment_generation_output_kind) AND (object_ref IS NULL) AND (object_digest IS NULL) AND (size_bytes IS NULL) AND (download_name
    IS NULL) AND (media_type IS NULL) AND (instruction_data IS
    NOT NULL) AND (jsonb_typeof(instruction_data) = 'object'::text) AND (octet_length((instruction_data)::text) <= 65536))));

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_credit_check"
    CHECK
    ((private.valid_credit_rational(credit_numerator, credit_denominator) AND ((event_kind <> 'award'::private.assignment_grading_event_kind) OR ((credit_numerator = (1)::numeric)
    AND (credit_denominator = (1)::numeric))) AND ((event_kind <> 'review'::private.assignment_grading_event_kind) OR review_completed OR (credit_numerator = (0)::numeric))));

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_points_check"
    CHECK
    ((private.valid_reduced_rational(points_awarded_numerator, points_awarded_denominator) AND ((event_kind <> 'review'::private.assignment_grading_event_kind) OR review_completed
    OR (points_awarded_numerator = (0)::numeric))));

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_credit_check"
    CHECK
    ((private.valid_credit_rational(credit_awarded_numerator, credit_awarded_denominator) AND ((verdict = 'correct'::private.assignment_submission_verdict) OR
    (credit_awarded_numerator = (0)::numeric))));

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_points_check"
    CHECK
    ((private.valid_reduced_rational(points_awarded_numerator, points_awarded_denominator) AND ((verdict = 'correct'::private.assignment_submission_verdict) OR
    (points_awarded_numerator = (0)::numeric))));

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_credit_check"
    CHECK
    ((private.valid_credit_rational(credit_numerator, credit_denominator) AND ((source = 'manual_review'::private.assignment_progress_source) OR ((credit_numerator = (1)::numeric)
    AND (credit_denominator = (1)::numeric)))));

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_contract_check"
    CHECK (private.valid_assignment_subpart_contract(subpart_type, (weight)::integer, normalizer, verifier_kind, (max_answer_bytes)::integer, grading_mode));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_capabilities_check" CHECK (private.valid_assignment_capabilities(required_capabilities));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_content_digest_check" CHECK (((content_digest IS NULL) OR private.valid_sha256_hex(content_digest)));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_definition_version_unique" UNIQUE (assignment_definition_id, assignment_version);

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_labels_check" CHECK (private.valid_assignment_labels(required_labels));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_points_check" CHECK (private.valid_reduced_fraction((points_numerator)::integer, (points_denominator)::integer));

ALTER TABLE "private"."course_definition_releases"
  ADD CONSTRAINT "course_definition_releases_digest_check" CHECK (private.valid_sha256_hex(course_release_digest));

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_capabilities_check" CHECK (private.valid_assignment_capabilities(capabilities));

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_labels_check" CHECK (private.valid_assignment_labels(labels));

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_range_check" CHECK (private.valid_assignment_semver_range((assignment_version_range)::text));
