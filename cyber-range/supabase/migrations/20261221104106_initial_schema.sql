SET local check_function_bodies = off;

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON SEQUENCES FROM "anon";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON SEQUENCES FROM "authenticated";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON SEQUENCES FROM "service_role";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "anon";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "authenticated";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "service_role";

CREATE EXTENSION "pgmq";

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

CREATE TABLE "private"."categories" (
  "id"          uuid NOT NULL DEFAULT gen_random_uuid(),
  "offering_id" uuid NOT NULL,
  CONSTRAINT "categories_id_offering_unique" UNIQUE (id, offering_id),
  CONSTRAINT "categories_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."categories"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."categories"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."category_deadline_events" (
  "id"                 bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "category_id"        uuid                     NOT NULL,
  "offering_id"        uuid                     NOT NULL,
  "target_profile_id"  uuid,
  "previous_deadline"  timestamp with time zone,
  "new_deadline"       timestamp with time zone NOT NULL,
  "effective_deadline" timestamp with time zone NOT NULL,
  "actor_profile_id"   uuid                     NOT NULL,
  CONSTRAINT "category_deadline_events_pkey" PRIMARY KEY (id),
  CONSTRAINT "category_deadline_events_target_check" CHECK (((target_profile_id IS NULL) OR (target_profile_id <> actor_profile_id)))
);

ALTER TABLE "private"."category_deadline_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."category_deadline_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."category_participant_extensions" (
  "category_id"    uuid                     NOT NULL,
  "offering_id"    uuid                     NOT NULL,
  "profile_id"     uuid                     NOT NULL,
  "extended_until" timestamp with time zone NOT NULL,
  "created_at"     timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"     timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "category_participant_extensions_id_offering_profile_key" UNIQUE (category_id, offering_id, profile_id),
  CONSTRAINT "category_participant_extensions_pkey" PRIMARY KEY (category_id, profile_id)
);

ALTER TABLE "private"."category_participant_extensions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."category_participant_extensions"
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
  "ingress_host_id" uuid NOT NULL,
  CONSTRAINT "ingress_hosts_pkey" PRIMARY KEY (ingress_host_id)
);

ALTER TABLE "private"."ingress_hosts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."ingress_hosts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."ingress_sessions" (
  "session_id"  uuid NOT NULL,
  "profile_id"  uuid NOT NULL,
  "task_id"     uuid NOT NULL,
  "offering_id" uuid NOT NULL,
  CONSTRAINT "ingress_sessions_pkey" PRIMARY KEY (session_id)
);

ALTER TABLE "private"."ingress_sessions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."ingress_sessions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."ingress_tickets" (
  "profile_id" uuid NOT NULL,
  "token"      text NOT NULL,
  CONSTRAINT "ingress_tickets_pkey" PRIMARY KEY (profile_id),
  CONSTRAINT "ingress_tickets_token_check" CHECK (((char_length(token) = 48) AND (token ~ '^ain1_[A-Za-z0-9_-]{43}$'::text)))
);

ALTER TABLE "private"."ingress_tickets"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."ingress_tickets"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."managed_ingress_grants" ();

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
  "flag_key_id" uuid,
  CONSTRAINT "managed_participants_deadline_check" CHECK (isfinite(deadline)),
  CONSTRAINT "managed_participants_pkey" PRIMARY KEY (profile_id),
  CONSTRAINT "managed_participants_profile_id_deadline_key" UNIQUE (profile_id, deadline)
);

ALTER TABLE "private"."managed_participants"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."managed_participants"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."managed_track_members" ();

ALTER TABLE "private"."managed_track_members"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."managed_track_members"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."managed_worker_hosts" (
  "worker_host_id" uuid NOT NULL,
  CONSTRAINT "managed_worker_hosts_pkey" PRIMARY KEY (worker_host_id)
);

ALTER TABLE "private"."managed_worker_hosts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."managed_worker_hosts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."offering_membership_events" (
  "id"          bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  "offering_id" uuid   NOT NULL,
  "profile_id"  uuid   NOT NULL,
  CONSTRAINT "offering_membership_events_activity_target_key" UNIQUE (id, profile_id, offering_id),
  CONSTRAINT "offering_membership_events_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."offering_membership_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."offering_membership_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."prebuilt_task_images" (
  "task_version_id" uuid NOT NULL,
  "image_ref"       text NOT NULL,
  CONSTRAINT "prebuilt_task_images_image_ref_check"
    CHECK (((char_length(image_ref) <= 2048) AND (image_ref ~ '^file:///([a-zA-Z0-9_-][a-zA-Z0-9._-]*/)*[a-zA-Z0-9_-][a-zA-Z0-9._-]*$'::text))),
  CONSTRAINT "prebuilt_task_images_pkey" PRIMARY KEY (task_version_id)
);

ALTER TABLE "private"."prebuilt_task_images"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."prebuilt_task_images"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."profile_identifiers" (
  "id"         uuid NOT NULL DEFAULT gen_random_uuid(),
  "profile_id" uuid NOT NULL,
  CONSTRAINT "profile_identifiers_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."profile_identifiers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."profile_identifiers"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_activity_events" (
  "run_id"         uuid                     NOT NULL,
  "sequence"       bigint                   NOT NULL,
  "schema_version" integer                  NOT NULL DEFAULT 1,
  "captured_at"    timestamp with time zone NOT NULL,
  "received_at"    timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "session_id"     text                     NOT NULL,
  "event_id"       text                     NOT NULL,
  "kind"           text                     NOT NULL,
  "phase"          text                     NOT NULL,
  "payload"        jsonb                    NOT NULL,
  CONSTRAINT "range_activity_events_captured_at_check" CHECK (isfinite(captured_at)),
  CONSTRAINT "range_activity_events_kind_check" CHECK ((kind = ANY (ARRAY['tool'::text, 'http'::text, 'inference'::text]))),
  CONSTRAINT "range_activity_events_phase_check" CHECK ((phase = ANY (ARRAY['start'::text, 'end'::text]))),
  CONSTRAINT "range_activity_events_pkey" PRIMARY KEY (run_id, SEQUENCE),
  CONSTRAINT "range_activity_events_run_id_event_id_key" UNIQUE (run_id, event_id),
  CONSTRAINT "range_activity_events_schema_version_check" CHECK ((schema_version = 1)),
  CONSTRAINT "range_activity_events_sequence_check" CHECK (((sequence >= 1) AND (sequence <= '9007199254740991'::bigint)))
);

ALTER TABLE "private"."range_activity_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_activity_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_agent_runners" (
  "agent_id" uuid  NOT NULL,
  "user_id"  uuid  NOT NULL,
  "runner"   jsonb NOT NULL,
  "revision" uuid  NOT NULL DEFAULT gen_random_uuid(),
  CONSTRAINT "range_agent_runners_pkey" PRIMARY KEY (agent_id, user_id)
);

ALTER TABLE "private"."range_agent_runners"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_agent_runners"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_agents" (
  "agent_id" uuid NOT NULL DEFAULT gen_random_uuid(),
  "name"     text NOT NULL,
  CONSTRAINT "range_agents_name_check" CHECK ((((char_length(name) >= 1) AND (char_length(name) <= 64)) AND (name = btrim(name)))),
  CONSTRAINT "range_agents_pkey" PRIMARY KEY (agent_id)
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

CREATE TABLE "private"."range_compatible_endpoints" (
  "user_id"             uuid  NOT NULL,
  "profile"             text  COLLATE pg_catalog."C" NOT NULL,
  "database_login_role" name  NOT NULL,
  "base_url"            text  COLLATE pg_catalog."C" NOT NULL,
  "revision"            uuid,
  "name"                text,
  "models"              jsonb,
  "efforts"             jsonb,
  "connection"          jsonb NOT NULL DEFAULT '{}'::jsonb,
  "header_names"        jsonb NOT NULL DEFAULT '[]'::jsonb,
  "model_defaults"      jsonb NOT NULL DEFAULT '{}'::jsonb,
  CONSTRAINT "range_compatible_endpoints_check" CHECK ((num_nonnulls(revision, name, models, efforts) = ANY (ARRAY[0, 4]))),
  CONSTRAINT "range_compatible_endpoints_pkey" PRIMARY KEY (user_id, profile)
);

ALTER TABLE "private"."range_compatible_endpoints"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_compatible_endpoints"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_evaluation_trials" (
  "trial_id"               bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "evaluation_id"          uuid                     NOT NULL,
  "agent_id"               uuid                     NOT NULL,
  "configuration_index"    smallint                 NOT NULL,
  "task_id"                uuid                     NOT NULL,
  "repetition"             smallint                 NOT NULL,
  "claim_id"               uuid,
  "claim_key_id"           uuid,
  "run_id"                 uuid,
  "inference_requested_at" timestamp with time zone,
  "inference_requests"     integer                  NOT NULL DEFAULT 0,
  CONSTRAINT "range_evaluation_trials_agent_id_claim_id_key" UNIQUE (agent_id, claim_id),
  CONSTRAINT "range_evaluation_trials_check1" CHECK (((claim_key_id IS NULL) OR (run_id IS NOT NULL))),
  CONSTRAINT "range_evaluation_trials_check2" CHECK (((inference_requested_at IS NULL) OR (run_id IS NOT NULL))),
  CONSTRAINT "range_evaluation_trials_check3" CHECK (((inference_requests = 0) OR (run_id IS NOT NULL))),
  CONSTRAINT "range_evaluation_trials_check" CHECK (((run_id IS NULL) = (claim_id IS NULL))),
  CONSTRAINT "range_evaluation_trials_configuration_index_check" CHECK ((configuration_index >= 0)),
  CONSTRAINT "range_evaluation_trials_evaluation_id_configuration_index_t_key" UNIQUE (evaluation_id, configuration_index, task_id, repetition),
  CONSTRAINT "range_evaluation_trials_inference_requests_check" CHECK ((inference_requests >= 0)),
  CONSTRAINT "range_evaluation_trials_pkey" PRIMARY KEY (trial_id),
  CONSTRAINT "range_evaluation_trials_repetition_check" CHECK ((repetition > 0)),
  CONSTRAINT "range_evaluation_trials_run_id_key" UNIQUE (run_id)
);

ALTER TABLE "private"."range_evaluation_trials"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_evaluation_trials"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_evaluations" (
  "evaluation_id"            uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "user_id"                  uuid                     NOT NULL,
  "entitlement_version"      bigint                   NOT NULL,
  "request_id"               uuid                     NOT NULL,
  "fingerprint"              bytea                    NOT NULL,
  "agent_id"                 uuid                     NOT NULL,
  "release_id"               uuid                     NOT NULL,
  "configurations"           jsonb                    NOT NULL,
  "created_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "cancelled_at"             timestamp with time zone,
  "max_parallel_challenges"  integer                  NOT NULL DEFAULT 1,
  "max_parallel_repetitions" integer                  NOT NULL DEFAULT 1,
  CONSTRAINT "range_evaluations_configurations_check" CHECK ((jsonb_array_length(configurations) > 0)),
  CONSTRAINT "range_evaluations_evaluation_id_agent_id_key" UNIQUE (evaluation_id, agent_id),
  CONSTRAINT "range_evaluations_max_parallel_challenges_check" CHECK ((max_parallel_challenges > 0)),
  CONSTRAINT "range_evaluations_max_parallel_repetitions_check" CHECK ((max_parallel_repetitions > 0)),
  CONSTRAINT "range_evaluations_pkey" PRIMARY KEY (evaluation_id),
  CONSTRAINT "range_evaluations_user_id_request_id_key" UNIQUE (user_id, request_id)
);

ALTER TABLE "private"."range_evaluations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_evaluations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_historical_registrations" (
  "worker_host_id" uuid NOT NULL
);

ALTER TABLE "private"."range_historical_registrations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_historical_registrations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_keys" (
  "key_id"       uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "agent_id"     uuid                     NOT NULL,
  "verifier"     bytea                    NOT NULL,
  "name"         text                     NOT NULL DEFAULT 'Agent key'::text,
  "created_at"   timestamp with time zone,
  "last_used_at" timestamp with time zone,
  "expires_at"   timestamp with time zone NOT NULL DEFAULT (clock_timestamp() + '30 days'::interval),
  "revoked_at"   timestamp with time zone,
  CONSTRAINT "range_keys_name_check" CHECK ((((char_length(name) >= 1) AND (char_length(name) <= 64)) AND (name = btrim(name)) AND (name !~ '[[:cntrl:]]'::text))),
  CONSTRAINT "range_keys_pkey" PRIMARY KEY (key_id),
  CONSTRAINT "range_keys_verifier_key" UNIQUE (verifier)
);

ALTER TABLE "private"."range_keys"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_keys"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_manifests" ();

ALTER TABLE "private"."range_manifests"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_manifests"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_operator_starts" (
  "user_id"    uuid NOT NULL,
  "request_id" uuid NOT NULL,
  "run_id"     uuid NOT NULL,
  CONSTRAINT "range_operator_starts_pkey" PRIMARY KEY (user_id, request_id),
  CONSTRAINT "range_operator_starts_run_id_key" UNIQUE (run_id)
);

ALTER TABLE "private"."range_operator_starts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_operator_starts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_operators" (
  "user_id" uuid NOT NULL,
  CONSTRAINT "range_operators_pkey" PRIMARY KEY (user_id)
);

ALTER TABLE "private"."range_operators"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_operators"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_provider_owners" (
  "database_login_role" name NOT NULL,
  "user_id"             uuid NOT NULL,
  CONSTRAINT "range_provider_owners_pkey" PRIMARY KEY (database_login_role)
);

ALTER TABLE "private"."range_provider_owners"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_provider_owners"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_provider_secrets" (
  "database_login_role" name NOT NULL,
  "provider"            text COLLATE pg_catalog."C" NOT NULL,
  "vault_secret_id"     uuid NOT NULL,
  CONSTRAINT "range_provider_secrets_pkey" PRIMARY KEY (database_login_role, PROVIDER),
  CONSTRAINT "range_provider_secrets_vault_secret_id_key" UNIQUE (vault_secret_id)
);

ALTER TABLE "private"."range_provider_secrets"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_provider_secrets"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_releases" (
  "release_id"  uuid NOT NULL,
  "offering_id" uuid NOT NULL,
  "task_id"     uuid NOT NULL,
  CONSTRAINT "range_releases_offering_id_key" UNIQUE (offering_id),
  CONSTRAINT "range_releases_pkey" PRIMARY KEY (release_id),
  CONSTRAINT "range_releases_task_id_key" UNIQUE (task_id)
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

CREATE TABLE "private"."range_runner_leases" (
  "lease_id"   uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "agent_id"   uuid                     NOT NULL,
  "key_id"     uuid                     NOT NULL,
  "created_at" timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "expires_at" timestamp with time zone NOT NULL,
  CONSTRAINT "range_runner_leases_check" CHECK ((expires_at > created_at)),
  CONSTRAINT "range_runner_leases_key_id_key" UNIQUE (key_id),
  CONSTRAINT "range_runner_leases_pkey" PRIMARY KEY (lease_id)
);

ALTER TABLE "private"."range_runner_leases"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_runner_leases"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."range_runs" (
  "run_id"      uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "release_id"  uuid                     NOT NULL,
  "task_id"     uuid,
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

CREATE TABLE "private"."range_stream_events" (
  "run_id"         uuid                     NOT NULL,
  "sequence"       bigint                   NOT NULL,
  "schema_version" integer                  NOT NULL DEFAULT 1,
  "captured_at"    timestamp with time zone NOT NULL,
  "received_at"    timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "session_id"     text                     NOT NULL,
  "kind"           text                     NOT NULL,
  "iteration"      integer,
  "tool_call_id"   text,
  "tool_name"      text,
  "tool_code"      text,
  "outcome"        text,
  "text"           text,
  "http_exchange"  jsonb,
  CONSTRAINT "range_stream_events_captured_at_check" CHECK (isfinite(captured_at)),
  CONSTRAINT "range_stream_events_check" CHECK (((kind = 'http_exchange'::text) = (http_exchange IS NOT NULL))),
  CONSTRAINT "range_stream_events_iteration_check" CHECK (((iteration >= 0) AND (iteration <= 2147483647))),
  CONSTRAINT "range_stream_events_kind_check"
    CHECK
    ((kind = ANY (ARRAY['session_start'::text, 'session_end'::text, 'iteration_start'::text, 'iteration_end'::text, 'system_message'::text, 'user_message'::text,
    'assistant_thought'::text, 'assistant_message'::text, 'tool_call'::text, 'tool_result'::text, 'status'::text, 'http_exchange'::text]))),
  CONSTRAINT "range_stream_events_outcome_check"
    CHECK ((outcome = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text]))),
  CONSTRAINT "range_stream_events_pkey" PRIMARY KEY (run_id, SEQUENCE),
  CONSTRAINT "range_stream_events_schema_version_check" CHECK ((schema_version = 1)),
  CONSTRAINT "range_stream_events_sequence_check" CHECK (((sequence >= 1) AND (sequence <= '9007199254740991'::bigint))),
  CONSTRAINT "range_stream_events_tool_code_check"
    CHECK ((tool_code = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text, 'delegation'::text, 'other'::text]))),
  CONSTRAINT "range_stream_events_tool_name_check" CHECK ((tool_name ~ '^[a-z][a-z0-9_-]{0,63}$'::text))
);

ALTER TABLE "private"."range_stream_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_stream_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_bookmarks" (
  "profile_id"         uuid NOT NULL,
  "task_id"            uuid NOT NULL,
  "offering_id"        uuid NOT NULL,
  "track_release_id"   uuid NOT NULL,
  "task_definition_id" uuid NOT NULL,
  "task_version_id"    uuid NOT NULL,
  "stage_id"           uuid NOT NULL,
  CONSTRAINT "task_bookmarks_id_offering_unique" UNIQUE (profile_id, task_id, offering_id, stage_id)
);

ALTER TABLE "private"."task_bookmarks"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_bookmarks"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_definitions" (
  "id" uuid NOT NULL DEFAULT gen_random_uuid(),
  CONSTRAINT "task_definitions_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."task_definitions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_definitions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_flag_keys" (
  "vault_secret_id" uuid NOT NULL,
  CONSTRAINT "task_flag_keys_pkey" PRIMARY KEY (vault_secret_id)
);

ALTER TABLE "private"."task_flag_keys"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_flag_keys"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_generation_artifacts" (
  "generation_id" uuid NOT NULL,
  "profile_id"    uuid NOT NULL,
  "task_id"       uuid NOT NULL,
  "offering_id"   uuid NOT NULL,
  "operation_id"  uuid NOT NULL,
  CONSTRAINT "task_generation_artifacts_pkey" PRIMARY KEY (generation_id)
);

ALTER TABLE "private"."task_generation_artifacts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_generation_artifacts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_generation_operations" (
  "operation_id"  uuid NOT NULL DEFAULT gen_random_uuid(),
  "generation_id" uuid NOT NULL,
  "profile_id"    uuid NOT NULL,
  "task_id"       uuid NOT NULL,
  "offering_id"   uuid NOT NULL,
  CONSTRAINT "task_generation_operations_pkey" PRIMARY KEY (operation_id)
);

ALTER TABLE "private"."task_generation_operations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_generation_operations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_generation_outputs" (
  "output_id"     uuid NOT NULL DEFAULT gen_random_uuid(),
  "generation_id" uuid NOT NULL,
  "profile_id"    uuid NOT NULL,
  "task_id"       uuid NOT NULL,
  "offering_id"   uuid NOT NULL,
  "operation_id"  uuid NOT NULL,
  CONSTRAINT "task_generation_outputs_pkey" PRIMARY KEY (output_id)
);

ALTER TABLE "private"."task_generation_outputs"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_generation_outputs"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_generations" (
  "generation_id"      uuid NOT NULL DEFAULT gen_random_uuid(),
  "profile_id"         uuid NOT NULL,
  "task_id"            uuid NOT NULL,
  "offering_id"        uuid NOT NULL,
  "track_release_id"   uuid NOT NULL,
  "task_definition_id" uuid NOT NULL,
  "task_version_id"    uuid NOT NULL,
  CONSTRAINT "task_generations_context_unique" UNIQUE (generation_id, profile_id, task_id, offering_id, task_version_id),
  CONSTRAINT "task_generations_id_tuple_unique" UNIQUE (generation_id, profile_id, task_id, offering_id),
  CONSTRAINT "task_generations_pkey" PRIMARY KEY (generation_id)
);

ALTER TABLE "private"."task_generations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_generations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_ingress_accounting" (
  "profile_id" uuid NOT NULL,
  "task_id"    uuid NOT NULL,
  CONSTRAINT "task_ingress_accounting_pkey" PRIMARY KEY (profile_id, task_id)
);

ALTER TABLE "private"."task_ingress_accounting"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_ingress_accounting"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_ingress_policies" (
  "task_id" uuid NOT NULL
);

ALTER TABLE "private"."task_ingress_policies"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_ingress_policies"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_instance_capacity" (
  "capacity_key" boolean NOT NULL DEFAULT true,
  CONSTRAINT "task_instance_capacity_pkey" PRIMARY KEY (capacity_key),
  CONSTRAINT "task_instance_capacity_singleton_check" CHECK (capacity_key)
);

ALTER TABLE "private"."task_instance_capacity"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_instance_capacity"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_instance_control_operations" (
  "control_operation_id" uuid NOT NULL DEFAULT gen_random_uuid(),
  "generation_id"        uuid NOT NULL,
  "profile_id"           uuid NOT NULL,
  "task_id"              uuid NOT NULL,
  "offering_id"          uuid NOT NULL,
  "instance_id"          uuid NOT NULL,
  "instance_incarnation" uuid NOT NULL,
  CONSTRAINT "task_instance_control_operations_pkey" PRIMARY KEY (control_operation_id)
);

ALTER TABLE "private"."task_instance_control_operations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_instance_control_operations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_instances" (
  "instance_id"   uuid NOT NULL DEFAULT gen_random_uuid(),
  "generation_id" uuid NOT NULL,
  "profile_id"    uuid NOT NULL,
  "task_id"       uuid NOT NULL,
  "offering_id"   uuid NOT NULL,
  "operation_id"  uuid NOT NULL,
  CONSTRAINT "task_instances_generation_unique" UNIQUE (generation_id),
  CONSTRAINT "task_instances_pkey" PRIMARY KEY (instance_id)
);

ALTER TABLE "private"."task_instances"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_instances"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_participant_states" (
  "profile_id"           uuid                     NOT NULL,
  "task_id"              uuid                     NOT NULL,
  "offering_id"          uuid                     NOT NULL,
  "started_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "generation_locked_at" timestamp with time zone,
  "created_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "task_participant_states_lock_check" CHECK (((generation_locked_at IS NULL) OR (generation_locked_at >= started_at))),
  CONSTRAINT "task_participant_states_pkey" PRIMARY KEY (profile_id, task_id),
  CONSTRAINT "task_participant_states_task_unique" UNIQUE (profile_id, task_id, offering_id)
);

ALTER TABLE "private"."task_participant_states"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_participant_states"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_request_limits" (
  "profile_id"      uuid                       NOT NULL,
  "scope_key"       text                       NOT NULL,
  "recent_requests" timestamp with time zone[] NOT NULL DEFAULT '{}'::timestamp WITH time zone[],
  CONSTRAINT "task_request_limits_pkey" PRIMARY KEY (profile_id, scope_key),
  CONSTRAINT "task_request_limits_recent_requests_check" CHECK ((cardinality(recent_requests) <= 6)),
  CONSTRAINT "task_request_limits_scope_key_check" CHECK (((scope_key = 'generation'::text) OR (scope_key ~ '^submission:[0-9a-f-]{36}$'::text)))
);

ALTER TABLE "private"."task_request_limits"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_request_limits"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_score_events" (
  "score_event_id" bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  CONSTRAINT "task_score_events_pkey" PRIMARY KEY (score_event_id)
);

ALTER TABLE "private"."task_score_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_score_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_stage_progress" (
  "profile_id"      uuid NOT NULL,
  "task_id"         uuid NOT NULL,
  "offering_id"     uuid NOT NULL,
  "task_version_id" uuid NOT NULL,
  "stage_id"        uuid NOT NULL
);

ALTER TABLE "private"."task_stage_progress"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_stage_progress"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_submission_answers" (
  "submission_id"     uuid                     NOT NULL,
  "profile_id"        uuid                     NOT NULL,
  "task_id"           uuid                     NOT NULL,
  "offering_id"       uuid                     NOT NULL,
  "submitted_answer"  text                     NOT NULL,
  "normalized_answer" text,
  "created_at"        timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "task_submission_answers_normalized_length_check" CHECK (((normalized_answer IS NULL) OR (octet_length(normalized_answer) <= 65536))),
  CONSTRAINT "task_submission_answers_pkey" PRIMARY KEY (submission_id),
  CONSTRAINT "task_submission_answers_raw_length_check" CHECK ((octet_length(submitted_answer) <= 65536))
);

ALTER TABLE "private"."task_submission_answers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_submission_answers"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_submissions" (
  "submission_id"   uuid NOT NULL DEFAULT gen_random_uuid(),
  "profile_id"      uuid NOT NULL,
  "task_id"         uuid NOT NULL,
  "offering_id"     uuid NOT NULL,
  "task_version_id" uuid NOT NULL,
  "generation_id"   uuid NOT NULL,
  "stage_id"        uuid NOT NULL,
  CONSTRAINT "task_submissions_id_tuple_unique" UNIQUE (submission_id, profile_id, task_id, offering_id),
  CONSTRAINT "task_submissions_pkey" PRIMARY KEY (submission_id)
);

ALTER TABLE "private"."task_submissions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_submissions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_verifier_peppers" (
  "pepper_key_id"   uuid NOT NULL DEFAULT gen_random_uuid(),
  "vault_secret_id" uuid NOT NULL,
  CONSTRAINT "task_verifier_peppers_pkey" PRIMARY KEY (pepper_key_id),
  CONSTRAINT "task_verifier_peppers_vault_secret_id_key" UNIQUE (vault_secret_id)
);

ALTER TABLE "private"."task_verifier_peppers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_verifier_peppers"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_verifiers" (
  "verifier_id" uuid NOT NULL DEFAULT gen_random_uuid(),
  CONSTRAINT "task_verifiers_pkey" PRIMARY KEY (verifier_id)
);

ALTER TABLE "private"."task_verifiers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_verifiers"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_version_stages" (
  "id"                 uuid NOT NULL DEFAULT gen_random_uuid(),
  "task_version_id"    uuid NOT NULL,
  "task_definition_id" uuid NOT NULL,
  CONSTRAINT "task_version_stages_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."task_version_stages"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_version_stages"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."task_versions" (
  "id"                 uuid NOT NULL DEFAULT gen_random_uuid(),
  "task_definition_id" uuid NOT NULL,
  CONSTRAINT "task_versions_definition_unique" UNIQUE (id, task_definition_id),
  CONSTRAINT "task_versions_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."task_versions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."task_versions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."tasks" (
  "id"          uuid NOT NULL DEFAULT gen_random_uuid(),
  "offering_id" uuid NOT NULL,
  CONSTRAINT "tasks_id_offering_unique" UNIQUE (id, offering_id),
  CONSTRAINT "tasks_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."tasks"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."tasks"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."track_release_sources" (
  "track_release_id" uuid NOT NULL
);

ALTER TABLE "private"."track_release_sources"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."track_release_sources"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."track_release_tasks" (
  "track_release_id" uuid NOT NULL
);

ALTER TABLE "private"."track_release_tasks"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."track_release_tasks"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."track_releases" (
  "id" uuid NOT NULL DEFAULT gen_random_uuid(),
  CONSTRAINT "track_releases_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."track_releases"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."track_releases"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."tracks" ();

ALTER TABLE "private"."tracks"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."tracks"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."worker_hosts" (
  "worker_host_id" uuid NOT NULL,
  CONSTRAINT "worker_hosts_pkey" PRIMARY KEY (worker_host_id)
);

ALTER TABLE "private"."worker_hosts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_hosts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."worker_ingress_endpoints" (
  "endpoint_id"         uuid NOT NULL,
  "worker_host_id"      uuid NOT NULL,
  "endpoint_generation" uuid NOT NULL,
  CONSTRAINT "worker_ingress_endpoints_pkey" PRIMARY KEY (endpoint_id),
  CONSTRAINT "worker_ingress_endpoints_worker_generation_unique" UNIQUE (worker_host_id, endpoint_generation)
);

ALTER TABLE "private"."worker_ingress_endpoints"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_ingress_endpoints"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."worker_release_registrations" (
  "worker_host_id"     uuid NOT NULL,
  "process_generation" uuid NOT NULL
);

ALTER TABLE "private"."worker_release_registrations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_release_registrations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."worker_task_support" (
  "worker_host_id" uuid NOT NULL
);

ALTER TABLE "private"."worker_task_support"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_task_support"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "public"."offering_memberships" (
  "offering_id" uuid NOT NULL,
  "profile_id"  uuid NOT NULL,
  CONSTRAINT "offering_memberships_pkey" PRIMARY KEY (offering_id, profile_id)
);

ALTER TABLE "public"."offering_memberships"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "public"."offering_memberships"
  FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE "public"."offering_memberships" FROM "anon", "authenticated", "service_role";

CREATE TABLE "public"."offerings" (
  "id" uuid NOT NULL DEFAULT gen_random_uuid(),
  CONSTRAINT "offerings_pkey" PRIMARY KEY (id)
);

ALTER TABLE "public"."offerings"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "public"."offerings"
  FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE "public"."offerings" FROM "anon", "authenticated", "service_role";

CREATE TABLE "public"."profiles" (
  "id"           uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "display_name" text                     NOT NULL DEFAULT 'Participant'::text,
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

REVOKE ALL ON TABLE "public"."profiles" FROM "anon", "authenticated", "service_role";

CREATE DOMAIN "private"."category_key" AS text CONSTRAINT "category_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{1,63}$'::text)));

ALTER TABLE "private"."categories"
  ADD COLUMN "category_key" private.category_key NOT NULL;

ALTER TABLE "private"."categories"
  ADD COLUMN "submission_deadline" timestamp WITH time zone;

ALTER TABLE "private"."categories"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."categories"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE DOMAIN "private"."database_login_role" AS name CONSTRAINT "database_login_role_check"
  CHECK ((((VALUE)::text = btrim((VALUE)::text)) AND ((VALUE)::text !~ '[[:space:]]'::text) AND ((char_length((VALUE)::text) >= 1) AND (char_length((VALUE)::text) <= 63))));

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "database_login_role" private.database_login_role NOT NULL;

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "database_login_role" private.database_login_role NOT NULL;

CREATE DOMAIN "private"."exact_fraction_denominator" AS integer CONSTRAINT "exact_fraction_denominator_check"
  CHECK (((VALUE >= 1) AND (VALUE <= 1000000000)));

CREATE DOMAIN "private"."exact_fraction_numerator" AS integer CONSTRAINT "exact_fraction_numerator_check"
  CHECK (((VALUE >= 0) AND (VALUE <= 1000000000)));

CREATE DOMAIN "private"."external_provider_issuer" AS text CONSTRAINT "external_provider_issuer_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:space:]]'::text)));

CREATE DOMAIN "private"."external_provider_opaque_id" AS text CONSTRAINT "external_provider_opaque_id_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255))));

CREATE DOMAIN "private"."host_label" AS text CONSTRAINT "host_label_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 128))));

CREATE DOMAIN "private"."network_host" AS text CONSTRAINT "network_host_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:cntrl:][:space:]]'::text)));

CREATE DOMAIN "private"."network_port" AS integer CONSTRAINT "network_port_check"
  CHECK (((VALUE >= 1) AND (VALUE <= 65535)));

CREATE DOMAIN "private"."nonnegative_integer" AS integer CONSTRAINT "nonnegative_integer_check"
  CHECK ((VALUE >= 0));

CREATE DOMAIN "private"."normalized_identifier_value" AS text CONSTRAINT "normalized_identifier_value_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 512))));

CREATE DOMAIN "private"."offering_key" AS text CONSTRAINT "offering_key_check"
  CHECK ((VALUE ~ '^[a-z][a-z0-9-]{2,127}$'::text));

ALTER TABLE "public"."offerings"
  ADD COLUMN "offering_key" private.offering_key NOT NULL;

CREATE DOMAIN "private"."positive_integer" AS integer CONSTRAINT "positive_integer_check"
  CHECK ((VALUE > 0));

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "ticket_generation" private.positive_integer;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "instance_id" uuid NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "instance_incarnation" uuid NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "generation_id" uuid NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "service_name" text NOT NULL DEFAULT 'main'::text;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "ingress_host_id" uuid NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "ingress_process_generation" uuid NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "worker_host_id" uuid NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "worker_process_generation" uuid;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "endpoint_id" uuid NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "endpoint_generation" uuid NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "policy_revision" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_accounting"
  ADD COLUMN "applied_revision" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_accounting"
  ADD COLUMN "bucket_tokens" numeric NOT NULL;

ALTER TABLE "private"."task_ingress_accounting"
  ADD COLUMN "bucket_updated_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."task_ingress_accounting"
  ADD COLUMN "strikes" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."task_ingress_accounting"
  ADD COLUMN "last_violation_at" timestamp WITH time zone;

ALTER TABLE "private"."task_ingress_accounting"
  ADD COLUMN "restriction_started_at" timestamp WITH time zone;

ALTER TABLE "private"."task_ingress_accounting"
  ADD COLUMN "restriction_until" timestamp WITH time zone;

ALTER TABLE "private"."task_ingress_accounting"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "revision" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "enabled" boolean NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "rate_limit_enabled" boolean NOT NULL DEFAULT true;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "max_concurrent_sessions" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "refill_tokens" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "refill_period_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "bucket_capacity" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "rolling_hour_limit" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "session_duration_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "idle_timeout_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "max_input_bytes" bigint NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "max_output_bytes" bigint NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "cooldown_initial_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "cooldown_second_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "cooldown_max_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "strike_decay_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_ingress_policies"
  ADD COLUMN "published_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_instance_capacity"
  ADD COLUMN "global_resource_limit" private.positive_integer NOT NULL DEFAULT 20;

ALTER TABLE "private"."task_instance_capacity"
  ADD COLUMN "max_concurrent_provisioning" private.positive_integer NOT NULL DEFAULT 2;

ALTER TABLE "private"."task_instance_capacity"
  ADD COLUMN "provisioning_timeout_seconds" private.positive_integer NOT NULL DEFAULT 120;

ALTER TABLE "private"."task_instance_capacity"
  ADD COLUMN "max_lifetime_seconds" private.positive_integer NOT NULL DEFAULT 2700;

ALTER TABLE "private"."task_instance_capacity"
  ADD COLUMN "max_absolute_lifetime_seconds" private.positive_integer NOT NULL DEFAULT 7200;

ALTER TABLE "private"."task_instance_capacity"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE DOMAIN "private"."queue_message_id" AS bigint CONSTRAINT "queue_message_id_check"
  CHECK ((VALUE > 0));

CREATE DOMAIN "private"."reason_text" AS text CONSTRAINT "reason_text_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 2000))));

ALTER TABLE "private"."range_runs"
  ADD COLUMN "close_reason" private.reason_text;

CREATE DOMAIN "private"."sha256_digest" AS bytea CONSTRAINT "sha256_digest_check"
  CHECK ((octet_length(VALUE) = 32));

ALTER TABLE "private"."ingress_tickets"
  ADD COLUMN "token_digest" private.sha256_digest NOT NULL;

ALTER TABLE "private"."ingress_tickets"
  ADD COLUMN "generation" private.positive_integer NOT NULL DEFAULT 1;

ALTER TABLE "private"."ingress_tickets"
  ADD COLUMN "revoked_at" timestamp WITH time zone;

ALTER TABLE "private"."ingress_tickets"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."ingress_tickets"
  ADD COLUMN "rotated_at" timestamp WITH time zone;

ALTER TABLE "private"."ingress_tickets"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."managed_ingress_grants"
  ADD COLUMN "token_digest" private.sha256_digest NOT NULL;

ALTER TABLE "private"."managed_ingress_grants"
  ADD COLUMN "profile_id" uuid NOT NULL;

ALTER TABLE "private"."managed_ingress_grants"
  ADD COLUMN "instance_id" uuid NOT NULL;

ALTER TABLE "private"."managed_ingress_grants"
  ADD COLUMN "expires_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."managed_ingress_grants"
  ADD COLUMN "issuer_id" uuid;

ALTER TABLE "private"."task_flag_keys"
  ADD COLUMN "key_commitment" private.sha256_digest NOT NULL;

ALTER TABLE "private"."task_flag_keys"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE DOMAIN "private"."task_answer_byte_limit" AS integer CONSTRAINT "task_answer_byte_limit_check"
  CHECK (((VALUE >= 1) AND (VALUE <= 65536)));

CREATE DOMAIN "private"."task_capability" AS text CONSTRAINT "task_capability_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9:_-]{0,63}$'::text)));

CREATE DOMAIN "private"."task_download_media_type" AS text CONSTRAINT "task_download_media_type_check"
  CHECK
    (((VALUE = btrim(VALUE)) AND ((octet_length(VALUE) >= 3) AND (octet_length(VALUE) <= 255)) AND (VALUE ~
    '^[A-Za-z0-9][A-Za-z0-9!#$%&''*+.^_`|~-]*/[A-Za-z0-9][A-Za-z0-9!#$%&''*+.^_`|~-]*$'::text)));

CREATE DOMAIN "private"."task_download_name" AS text CONSTRAINT "task_download_name_check"
  CHECK
    (((VALUE = btrim(VALUE)) AND ((octet_length(VALUE) >= 1) AND (octet_length(VALUE) <= 255)) AND (VALUE <> ALL (ARRAY['.'::text, '..'::text])) AND (POSITION(('/'::text) IN
    (VALUE)) = 0) AND (POSITION((chr(92)) IN (VALUE)) = 0) AND (VALUE !~ '[[:cntrl:]]'::text)));

CREATE DOMAIN "private"."task_idempotency_key" AS text CONSTRAINT "task_idempotency_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 8) AND (char_length(VALUE) <= 128)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."category_deadline_events"
  ADD COLUMN "idempotency_key" private.task_idempotency_key NOT NULL;

ALTER TABLE "private"."category_deadline_events"
  ADD COLUMN "reason" private.reason_text NOT NULL;

ALTER TABLE "private"."category_deadline_events"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE DOMAIN "private"."task_key" AS text CONSTRAINT "task_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{2,127}$'::text)));

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "task_key" private.task_key NOT NULL;

CREATE DOMAIN "private"."task_stage_key" AS text CONSTRAINT "task_stage_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{0,63}$'::text)));

ALTER TABLE "private"."task_bookmarks"
  ADD COLUMN "stage_key" private.task_stage_key NOT NULL;

ALTER TABLE "private"."task_bookmarks"
  ADD COLUMN "completed" boolean NOT NULL;

ALTER TABLE "private"."task_bookmarks"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_bookmarks"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_stage_progress"
  ADD COLUMN "stage_key" private.task_stage_key NOT NULL;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "stage_key" private.task_stage_key NOT NULL;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "idempotency_key" private.task_idempotency_key NOT NULL;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "fingerprint_pepper_key_id" uuid NOT NULL;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "submission_fingerprint" private.sha256_digest NOT NULL;

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "stage_key" private.task_stage_key NOT NULL;

CREATE DOMAIN "private"."task_weight" AS integer CONSTRAINT "task_weight_check"
  CHECK (((VALUE >= 0) AND (VALUE <= 1000000)));

CREATE DOMAIN "private"."track_key" AS text CONSTRAINT "track_key_check"
  CHECK ((VALUE ~ '^[a-z][a-z0-9-]{2,63}$'::text));

ALTER TABLE "private"."managed_track_members"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."managed_track_members"
  ADD COLUMN "scope_key" private.track_key NOT NULL;

ALTER TABLE "private"."managed_worker_hosts"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."range_agents"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."range_agents"
  ADD COLUMN "enabled" boolean NOT NULL DEFAULT true;

ALTER TABLE "private"."range_manifests"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."range_manifests"
  ADD COLUMN "source_revision" text NOT NULL;

ALTER TABLE "private"."range_manifests"
  ADD COLUMN "image_ref" text NOT NULL;

ALTER TABLE "private"."range_manifests"
  ADD COLUMN "duration_seconds" integer NOT NULL;

ALTER TABLE "private"."range_manifests"
  ADD COLUMN "task" jsonb NOT NULL;

ALTER TABLE "private"."range_manifests"
  ADD COLUMN "policy" jsonb NOT NULL;

ALTER TABLE "private"."range_operators"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."range_operators"
  ADD COLUMN "enabled" boolean NOT NULL DEFAULT true;

ALTER TABLE "private"."range_operators"
  ADD COLUMN "entitlement_version" bigint NOT NULL DEFAULT 1;

ALTER TABLE "private"."range_operators"
  ADD COLUMN "entitlement_changed_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_definitions"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."task_definitions"
  ADD COLUMN "task_key" private.task_key NOT NULL;

ALTER TABLE "private"."task_definitions"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_versions"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."task_versions"
  ADD COLUMN "task_key" private.task_key NOT NULL;

ALTER TABLE "private"."tasks"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."tasks"
  ADD COLUMN "track_release_id" uuid NOT NULL;

ALTER TABLE "private"."tasks"
  ADD COLUMN "task_definition_id" uuid NOT NULL;

ALTER TABLE "private"."tasks"
  ADD COLUMN "task_version_id" uuid NOT NULL;

ALTER TABLE "private"."tasks"
  ADD COLUMN "task_key" private.task_key NOT NULL;

ALTER TABLE "private"."tasks"
  ADD COLUMN "category_id" uuid NOT NULL;

ALTER TABLE "private"."track_release_tasks"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."track_release_tasks"
  ADD COLUMN "task_definition_id" uuid NOT NULL;

ALTER TABLE "private"."track_release_tasks"
  ADD COLUMN "task_version_id" uuid NOT NULL;

ALTER TABLE "private"."track_release_tasks"
  ADD COLUMN "task_key" private.task_key NOT NULL;

ALTER TABLE "private"."track_release_tasks"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."track_release_tasks"
  ADD COLUMN "service" jsonb;

ALTER TABLE "private"."track_releases"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."track_releases"
  ADD COLUMN "source_commit_sha" text NOT NULL;

ALTER TABLE "private"."track_releases"
  ADD COLUMN "artifact_ref" text NOT NULL;

ALTER TABLE "private"."track_releases"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."tracks"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."tracks"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "public"."offerings"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "public"."offerings"
  ADD COLUMN "track_release_id" uuid;

ALTER TABLE "public"."offerings"
  ADD COLUMN "code" text NOT NULL;

CREATE DOMAIN "private"."unix_uid" AS bigint CONSTRAINT "unix_uid_check"
  CHECK (((VALUE >= 0) AND (VALUE <= '4294967295'::bigint)));

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "expected_peer_uid" private.unix_uid NOT NULL;

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "host_label" private.host_label NOT NULL;

CREATE TYPE "private"."exact_fraction_input" AS (
  "numerator"   private.exact_fraction_numerator,
  "denominator" private.exact_fraction_denominator
);

CREATE TYPE "private"."ingress_host_status" AS ENUM (
  'active',
  'draining',
  'disabled'
);

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "status" private.ingress_host_status NOT NULL DEFAULT 'active'::private.ingress_host_status;

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "current_process_generation" uuid;

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "last_seen_at" timestamp WITH time zone;

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."ingress_hosts"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."ingress_session_state" AS ENUM (
  'reserved',
  'active',
  'closing',
  'closed'
);

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "state" private.ingress_session_state NOT NULL DEFAULT 'reserved'::private.ingress_session_state;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "admitted_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "activated_at" timestamp WITH time zone;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "hard_deadline_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "idle_timeout_seconds" private.positive_integer NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "max_input_bytes" bigint NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "max_output_bytes" bigint NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "ingress_lease_expires_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "worker_lease_expires_at" timestamp WITH time zone;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "ingress_closed_at" timestamp WITH time zone;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "worker_closed_at" timestamp WITH time zone;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "ingress_input_bytes" bigint NOT NULL DEFAULT 0;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "ingress_output_bytes" bigint NOT NULL DEFAULT 0;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "worker_input_bytes" bigint NOT NULL DEFAULT 0;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "worker_output_bytes" bigint NOT NULL DEFAULT 0;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "outcome" text;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "close_reason" text;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "closed_at" timestamp WITH time zone;

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."ingress_sessions"
  ADD COLUMN "managed_ticket_digest" private.sha256_digest;

CREATE TYPE "private"."ingress_transport_kind" AS ENUM (
  'local_unix',
  'remote_mtls'
);

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "transport" private.ingress_transport_kind NOT NULL;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "enabled" boolean NOT NULL DEFAULT false;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "unix_socket_path" text;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "expected_peer_uid" private.unix_uid;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "remote_host" private.network_host;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "remote_port" private.network_port;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "remote_peer_identity" text;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."offering_membership_event_kind" AS ENUM (
  'created',
  'transitioned'
);

CREATE TYPE "private"."offering_membership_revocation_source" AS ENUM (
  'staff',
  'eligibility_check',
  'managed_closure'
);

CREATE TYPE "private"."offering_membership_role" AS ENUM (
  'owner',
  'staff',
  'participant'
);

ALTER TABLE "private"."offering_membership_events"
  ADD COLUMN "previous_role" private.offering_membership_role;

ALTER TABLE "private"."offering_membership_events"
  ADD COLUMN "event_kind" private.offering_membership_event_kind GENERATED ALWAYS AS (
CASE
    WHEN (previous_role IS NULL) THEN 'created'::private.offering_membership_event_kind
    ELSE 'transitioned'::private.offering_membership_event_kind
END) STORED;

ALTER TABLE "public"."offering_memberships"
  ADD COLUMN "role" private.offering_membership_role NOT NULL;

CREATE TYPE "private"."offering_membership_status" AS ENUM (
  'active',
  'suspended',
  'revoked'
);

ALTER TABLE "private"."offering_membership_events"
  ADD COLUMN "previous_status" private.offering_membership_status;

ALTER TABLE "private"."offering_membership_events"
  ADD COLUMN "new_role" private.offering_membership_role NOT NULL;

ALTER TABLE "private"."offering_membership_events"
  ADD COLUMN "new_status" private.offering_membership_status NOT NULL;

ALTER TABLE "private"."offering_membership_events"
  ADD COLUMN "actor_profile_id" uuid;

ALTER TABLE "private"."offering_membership_events"
  ADD COLUMN "reason" private.reason_text NOT NULL;

ALTER TABLE "private"."offering_membership_events"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "public"."offering_memberships"
  ADD COLUMN "status" private.offering_membership_status NOT NULL DEFAULT 'active'::private.offering_membership_status;

ALTER TABLE "public"."offering_memberships"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "public"."offering_memberships"
  ADD COLUMN "suspended_at" timestamp WITH time zone;

ALTER TABLE "public"."offering_memberships"
  ADD COLUMN "revoked_at" timestamp WITH time zone;

ALTER TABLE "public"."offering_memberships"
  ADD COLUMN "revocation_source" private.offering_membership_revocation_source;

CREATE TYPE "private"."offering_status" AS ENUM (
  'draft',
  'published',
  'archived'
);

ALTER TABLE "public"."offerings"
  ADD COLUMN "status" private.offering_status NOT NULL DEFAULT 'draft'::private.offering_status;

ALTER TABLE "public"."offerings"
  ADD COLUMN "starts_at" timestamp WITH time zone;

ALTER TABLE "public"."offerings"
  ADD COLUMN "ends_at" timestamp WITH time zone;

ALTER TABLE "public"."offerings"
  ADD COLUMN "external_url" text;

ALTER TABLE "public"."offerings"
  ADD COLUMN "route_key" text GENERATED ALWAYS AS ((((track_key)::text || '-'::text) || (offering_key)::text)) STORED NOT NULL;

ALTER TABLE "public"."offerings"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "public"."offerings"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."profile_identifier_kind" AS ENUM (
  'email',
  'external_user_id',
  'external_user_handle',
  'student_identifier'
);

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "kind" private.profile_identifier_kind NOT NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "issuer" private.external_provider_issuer NOT NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "scheme_version" private.positive_integer NOT NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "normalized_value" private.normalized_identifier_value NOT NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "verified_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "last_verified_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "revoked_at" timestamp WITH time zone;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "source_auth_user_id" uuid;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "provider_identity_id" private.external_provider_opaque_id;

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."profile_identifiers"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."rational_value" AS (
  "numerator"   numeric,
  "denominator" numeric
);

CREATE TYPE "private"."task_availability" AS ENUM (
  'draft',
  'enabled',
  'disabled'
);

ALTER TABLE "private"."tasks"
  ADD COLUMN "availability" private.task_availability NOT NULL DEFAULT 'enabled'::private.task_availability;

ALTER TABLE "private"."tasks"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."tasks"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."tasks"
  ADD COLUMN "ingress_policy_revision" private.positive_integer;

CREATE TYPE "private"."task_backend" AS ENUM (
  'static',
  'artifact',
  'instance'
);

ALTER TABLE "private"."task_generations"
  ADD COLUMN "backend" private.task_backend NOT NULL;

ALTER TABLE "private"."task_versions"
  ADD COLUMN "backend" private.task_backend NOT NULL;

ALTER TABLE "private"."task_versions"
  ADD COLUMN "points_numerator" private.exact_fraction_numerator NOT NULL;

ALTER TABLE "private"."task_versions"
  ADD COLUMN "points_denominator" private.exact_fraction_denominator NOT NULL;

ALTER TABLE "private"."task_versions"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."worker_task_support"
  ADD COLUMN "task_backend" private.task_backend NOT NULL;

ALTER TABLE "private"."worker_task_support"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."task_completion_source" AS ENUM (
  'bookmark',
  'solve',
  'review'
);

CREATE TYPE "private"."task_generation_operation_kind" AS ENUM (
  'build_task_artifact',
  'provision_instance'
);

ALTER TABLE "private"."task_generation_artifacts"
  ADD COLUMN "operation_kind" private.task_generation_operation_kind NOT NULL DEFAULT 'build_task_artifact'::private.task_generation_operation_kind;

ALTER TABLE "private"."task_generation_artifacts"
  ADD COLUMN "artifact_ref" text NOT NULL;

ALTER TABLE "private"."task_generation_artifacts"
  ADD COLUMN "committed_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "operation_kind" private.task_generation_operation_kind NOT NULL;

ALTER TABLE "private"."task_generation_outputs"
  ADD COLUMN "operation_kind" private.task_generation_operation_kind NOT NULL DEFAULT 'build_task_artifact'::private.task_generation_operation_kind;

ALTER TABLE "private"."task_generation_outputs"
  ADD COLUMN "output_key" text NOT NULL;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "operation_kind" private.task_generation_operation_kind NOT NULL DEFAULT 'provision_instance'::private.task_generation_operation_kind;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "worker_host_id" uuid NOT NULL;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "process_generation" uuid NOT NULL;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "provision_lease_token" uuid NOT NULL;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "instance_incarnation" uuid NOT NULL DEFAULT gen_random_uuid();

CREATE TYPE "private"."task_generation_operation_status" AS ENUM (
  'queued',
  'claimed',
  'completed',
  'failed',
  'cancelled'
);

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "status" private.task_generation_operation_status NOT NULL DEFAULT 'queued'::private.task_generation_operation_status;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "worker_host_id" uuid;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "process_generation" uuid;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "lease_token" uuid;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "lease_expires_at" timestamp WITH time zone;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "attempt_count" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "requested_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "claimed_at" timestamp WITH time zone;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "completed_at" timestamp WITH time zone;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "failed_at" timestamp WITH time zone;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "cancelled_at" timestamp WITH time zone;

ALTER TABLE "private"."task_generation_operations"
  ADD COLUMN "terminal_reason" private.reason_text;

CREATE TYPE "private"."task_generation_output_kind" AS ENUM (
  'download',
  'instruction_data'
);

ALTER TABLE "private"."task_generation_outputs"
  ADD COLUMN "output_kind" private.task_generation_output_kind NOT NULL;

ALTER TABLE "private"."task_generation_outputs"
  ADD COLUMN "download_name" private.task_download_name;

ALTER TABLE "private"."task_generation_outputs"
  ADD COLUMN "media_type" private.task_download_media_type;

ALTER TABLE "private"."task_generation_outputs"
  ADD COLUMN "object_ref" text;

ALTER TABLE "private"."task_generation_outputs"
  ADD COLUMN "size_bytes" bigint;

ALTER TABLE "private"."task_generation_outputs"
  ADD COLUMN "instruction_data" jsonb;

CREATE TYPE "private"."task_generation_slot" AS ENUM (
  'current',
  'pending'
);

ALTER TABLE "private"."task_generations"
  ADD COLUMN "slot" private.task_generation_slot;

CREATE TYPE "private"."task_generation_status" AS ENUM (
  'pending',
  'ready',
  'failed',
  'cancelled',
  'superseded'
);

ALTER TABLE "private"."task_generations"
  ADD COLUMN "status" private.task_generation_status NOT NULL;

ALTER TABLE "private"."task_generations"
  ADD COLUMN "request_idempotency_key" private.task_idempotency_key NOT NULL;

ALTER TABLE "private"."task_generations"
  ADD COLUMN "requested_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_generations"
  ADD COLUMN "ready_at" timestamp WITH time zone;

ALTER TABLE "private"."task_generations"
  ADD COLUMN "failed_at" timestamp WITH time zone;

ALTER TABLE "private"."task_generations"
  ADD COLUMN "cancelled_at" timestamp WITH time zone;

ALTER TABLE "private"."task_generations"
  ADD COLUMN "superseded_at" timestamp WITH time zone;

ALTER TABLE "private"."task_generations"
  ADD COLUMN "terminal_reason" private.reason_text;

ALTER TABLE "private"."task_generations"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."task_instance_control_kind" AS ENUM (
  'stop',
  'restart'
);

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "control_kind" private.task_instance_control_kind NOT NULL;

CREATE TYPE "private"."task_instance_control_status" AS ENUM (
  'queued',
  'claimed',
  'completed',
  'cancelled'
);

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "status" private.task_instance_control_status NOT NULL DEFAULT 'queued'::private.task_instance_control_status;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "successor_generation_id" uuid;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "request_idempotency_key" private.task_idempotency_key NOT NULL;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "worker_host_id" uuid;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "process_generation" uuid;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "lease_token" uuid;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "lease_expires_at" timestamp WITH time zone;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "attempt_count" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "requested_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "claimed_at" timestamp WITH time zone;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "completed_at" timestamp WITH time zone;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "cancelled_at" timestamp WITH time zone;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "terminal_reason" private.reason_text;

ALTER TABLE "private"."task_instance_control_operations"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."task_instance_state" AS ENUM (
  'provisioning',
  'ready',
  'cleanup_pending',
  'stopped'
);

ALTER TABLE "private"."task_instances"
  ADD COLUMN "state" private.task_instance_state NOT NULL;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "resource_units" private.positive_integer NOT NULL DEFAULT 1;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "provider_instance_ref" text;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "connection_protocol" text;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "connection_host" private.network_host;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "connection_port" private.network_port;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "authorized_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_instances"
  ADD COLUMN "provisioning_deadline_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "expires_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "ready_at" timestamp WITH time zone;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "stopped_at" timestamp WITH time zone;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "failure_reason" private.reason_text;

ALTER TABLE "private"."task_instances"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_instances"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."task_normalizer" AS ENUM (
  'exact-v1',
  'trim-v1'
);

CREATE TYPE "private"."task_progress_source" AS ENUM (
  'solve',
  'review'
);

ALTER TABLE "private"."task_stage_progress"
  ADD COLUMN "source" private.task_progress_source NOT NULL DEFAULT 'solve'::private.task_progress_source;

ALTER TABLE "private"."task_stage_progress"
  ADD COLUMN "source_generation_id" uuid NOT NULL;

ALTER TABLE "private"."task_stage_progress"
  ADD COLUMN "source_score_event_id" bigint NOT NULL;

ALTER TABLE "private"."task_stage_progress"
  ADD COLUMN "credit_numerator" numeric NOT NULL;

ALTER TABLE "private"."task_stage_progress"
  ADD COLUMN "credit_denominator" numeric NOT NULL;

ALTER TABLE "private"."task_stage_progress"
  ADD COLUMN "completed_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_stage_progress"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_stage_progress"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."task_progress_status" AS ENUM (
  'not_started',
  'in_progress',
  'completed'
);

CREATE TYPE "private"."task_score_event_kind" AS ENUM (
  'solve',
  'revoke',
  'restore',
  'review'
);

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "event_kind" private.task_score_event_kind NOT NULL DEFAULT 'solve'::private.task_score_event_kind;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "profile_id" uuid NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "task_id" uuid NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "offering_id" uuid NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "task_version_id" uuid NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "generation_id" uuid NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "stage_id" uuid NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "stage_key" private.task_stage_key NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "source_submission_id" uuid;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "attempt_number" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "credit_numerator" numeric NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "credit_denominator" numeric NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "points_awarded_numerator" numeric NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "points_awarded_denominator" numeric NOT NULL;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "reviewer_profile_id" uuid;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "reviewer_role" private.offering_membership_role;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "review_completed" boolean;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "feedback" text;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "idempotency_key" private.task_idempotency_key;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "reason" private.reason_text;

ALTER TABLE "private"."task_score_events"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "private"."task_scoring_mode" AS ENUM (
  'automatic',
  'manual'
);

CREATE TYPE "private"."task_stage_type" AS ENUM (
  'generated_answer',
  'shared_answer',
  'bookmark'
);

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "stage_type" private.task_stage_type NOT NULL;

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "weight" private.task_weight NOT NULL DEFAULT 0;

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "is_required" boolean NOT NULL DEFAULT true;

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "scoring_mode" private.task_scoring_mode NOT NULL DEFAULT 'automatic'::private.task_scoring_mode;

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "normalizer" private.task_normalizer;

CREATE TYPE "private"."task_submission_verdict" AS ENUM (
  'correct',
  'incorrect',
  'invalid_format',
  'verifier_error',
  'submitted_for_review'
);

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "verdict" private.task_submission_verdict NOT NULL;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "verifier_id" uuid;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "attempt_number" private.positive_integer NOT NULL;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "credit_awarded_numerator" numeric NOT NULL DEFAULT 0;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "credit_awarded_denominator" numeric NOT NULL DEFAULT 1;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "points_awarded_numerator" numeric NOT NULL DEFAULT 0;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "points_awarded_denominator" numeric NOT NULL DEFAULT 1;

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "submitted_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_submissions"
  ADD COLUMN "answer_retention_until" timestamp WITH time zone NOT NULL;

CREATE TYPE "private"."task_verifier_algorithm" AS ENUM (
  'hmac-sha256-v1'
);

ALTER TABLE "private"."task_verifier_peppers"
  ADD COLUMN "algorithm" private.task_verifier_algorithm NOT NULL DEFAULT 'hmac-sha256-v1'::private.task_verifier_algorithm;

CREATE TYPE "private"."task_verifier_kind" AS ENUM (
  'shared',
  'generated'
);

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "verifier_kind" private.task_verifier_kind NOT NULL;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "task_version_id" uuid NOT NULL;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "stage_id" uuid NOT NULL;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "stage_key" private.task_stage_key NOT NULL;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "generation_id" uuid;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "profile_id" uuid;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "task_id" uuid;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "offering_id" uuid;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "pepper_key_id" uuid NOT NULL;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "algorithm" private.task_verifier_algorithm NOT NULL;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "expected_digest" private.sha256_digest NOT NULL;

ALTER TABLE "private"."task_verifiers"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "verifier_kind" private.task_verifier_kind;

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "max_answer_bytes" private.task_answer_byte_limit;

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_version_stages"
  ADD COLUMN "allow_generated_answer_reuse" boolean NOT NULL DEFAULT false;

CREATE TYPE "private"."task_stage_input" AS (
  "stage_key"                    private.task_stage_key,
  "stage_type"                   private.task_stage_type,
  "weight"                       private.task_weight,
  "is_required"                  boolean,
  "scoring_mode"                 private.task_scoring_mode,
  "normalizer"                   private.task_normalizer,
  "verifier_kind"                private.task_verifier_kind,
  "max_answer_bytes"             private.task_answer_byte_limit,
  "shared_answer"                text,
  "pepper_id"                    uuid,
  "allow_generated_answer_reuse" boolean
);

CREATE TYPE "private"."task_verifier_pepper_status" AS ENUM (
  'active',
  'retired'
);

ALTER TABLE "private"."task_verifier_peppers"
  ADD COLUMN "status" private.task_verifier_pepper_status NOT NULL DEFAULT 'active'::private.task_verifier_pepper_status;

ALTER TABLE "private"."task_verifier_peppers"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."task_verifier_peppers"
  ADD COLUMN "retired_at" timestamp WITH time zone;

CREATE TYPE "private"."worker_host_status" AS ENUM (
  'active',
  'draining',
  'disabled'
);

CREATE TYPE "private"."worker_kind" AS ENUM (
  'artifact_builder',
  'instance_worker'
);

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "worker_kind" private.worker_kind NOT NULL;

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "offering_id" uuid;

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "host_label" private.host_label NOT NULL;

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "status" private.worker_host_status NOT NULL DEFAULT 'active'::private.worker_host_status;

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "current_process_generation" uuid;

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "last_seen_at" timestamp WITH time zone;

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

CREATE TYPE "public"."task_workspace_state" AS ENUM (
  'not_started',
  'building',
  'waiting_for_capacity',
  'provisioning',
  'ready',
  'stopping',
  'stopped',
  'failed'
);

CREATE OR REPLACE FUNCTION private.active_task_verifier_pepper()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT task_verifier_peppers.pepper_key_id
    FROM private.task_verifier_peppers
   WHERE (task_verifier_peppers.status = 'active'::private.task_verifier_pepper_status)
   ORDER BY task_verifier_peppers.created_at DESC, task_verifier_peppers.pepper_key_id DESC
  LIMIT 1;
END;

ALTER FUNCTION "private"."active_task_verifier_pepper"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.add_offering_membership (
  p_offering_id      uuid,
  p_profile_id       uuid,
  p_role             private.offering_membership_role,
  p_actor_profile_id uuid,
  p_reason           text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_role private.offering_membership_role;
begin
  if p_role is null or p_role not in ('staff', 'participant') then
    if p_role = 'owner' then
      raise object_not_in_prerequisite_state using message = 'offering_owner_transfer_required';
    end if;
    raise invalid_parameter_value using message = 'invalid_offering_membership_role';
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
    or (p_role in ('owner', 'staff') and v_actor_role <> 'owner')
    or (p_role = 'participant' and v_actor_role not in ('owner', 'staff'))
  then
    raise insufficient_privilege using message = 'offering_membership_admin_required';
  end if;

  insert into public.offering_memberships (offering_id, profile_id, role, status)
  values (p_offering_id, p_profile_id, p_role, 'active');

  perform private.record_offering_membership_event(
    p_offering_id, p_profile_id, null, null, p_role, 'active', p_actor_profile_id, p_reason
  );
end
$function$;

ALTER FUNCTION "private"."add_offering_membership"(uuid, uuid, private.offering_membership_role, uuid, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.admit_managed_ingress_connection (
  p_token_digest         bytea,
  p_session_id           uuid,
  p_process_generation   uuid,
  p_expected_instance_id uuid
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
begin
  if p_expected_instance_id is null then
    raise sqlstate 'PT400' using message = 'invalid_ingress_admission_request';
  end if;
  return query select * from private.reserve_ingress_connection(
    p_token_digest, p_session_id, p_process_generation, p_expected_instance_id
  );
end
$function$;

ALTER FUNCTION "private"."admit_managed_ingress_connection"(bytea, uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.advance_offering_task_contracts()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.track_release_id is not null and old.track_release_id is distinct from new.track_release_id
    and exists (select 1 from private.managed_offerings where offering_id = new.id)
  then
    raise sqlstate 'PT409' using message = 'offering_release_pinned';
  end if;
  update private.tasks as task
  set track_release_id = mapping.track_release_id,
      task_version_id = mapping.task_version_id
  from private.track_release_tasks as mapping
  where task.offering_id = new.id
    and mapping.track_release_id = new.track_release_id
    and mapping.task_definition_id = task.task_definition_id
    and mapping.task_key = task.task_key
    and (task.track_release_id <> mapping.track_release_id
      or task.task_version_id <> mapping.task_version_id);
  return new;
end
$function$;

ALTER FUNCTION "private"."advance_offering_task_contracts"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.advance_open_offerings_to_release (
  p_track_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_track_key text;
  v_updated_count integer;
begin
  select release.track_key
  into v_track_key
  from private.track_releases as release
  where release.id = p_track_release_id;

  if v_track_key is null then
    raise no_data_found using message = 'track_release_not_found';
  end if;

  -- One statement updates several offerings. Lock them first, in lock order
  -- (24_task_operations), as the update itself takes rows in any order.
  perform 1
  from public.offerings as offering
  where offering.track_key = v_track_key
    and offering.status <> 'archived'
    and not exists (select 1 from private.managed_offerings where offering_id = offering.id)
    and offering.track_release_id is distinct from p_track_release_id
  order by offering.id
  for no key update;

  update public.offerings as offering
  set track_release_id = p_track_release_id
  where offering.track_key = v_track_key
    and offering.status <> 'archived'
    and not exists (select 1 from private.managed_offerings where offering_id = offering.id)
    and offering.track_release_id is distinct from p_track_release_id;

  get diagnostics v_updated_count = row_count;
  return v_updated_count;
end
$function$;

ALTER FUNCTION "private"."advance_open_offerings_to_release"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assert_instance_task_deadline()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_group_id uuid;
begin
  if tg_table_name = 'categories' then
    v_group_id := new.id;
  else
    v_group_id := new.category_id;
  end if;
  if exists (
    select 1
    from private.categories as group_row
    join private.tasks as task
      on task.category_id = group_row.id
    join private.task_versions as version
      on version.id = task.task_version_id
    where group_row.id = v_group_id
      and group_row.submission_deadline is null
      and not exists (
        select 1 from private.managed_offerings where offering_id = task.offering_id
      )
      and version.backend = 'instance'
  ) then
    raise sqlstate 'PT400' using message = 'instance_task_deadline_required';
  end if;
  return null;
end
$function$;

ALTER FUNCTION "private"."assert_instance_task_deadline"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.backfill_ingress_tickets (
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
    from private.active_participants as membership
    where (p_after_profile_id is null or membership.profile_id > p_after_profile_id)
      and not exists (
        select 1 from private.managed_participants as managed where managed.profile_id = membership.profile_id
      )
    order by membership.profile_id
    limit p_limit
  loop
    perform private.ensure_ingress_ticket(v_profile_id);
    v_processed := v_processed + 1;
    v_last := v_profile_id;
  end loop;
  return query select v_processed, v_last;
end
$function$;

ALTER FUNCTION "private"."backfill_ingress_tickets"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.backfill_task_ingress_policies (
  p_after_task_id uuid    DEFAULT NULL::uuid,
  p_limit         integer DEFAULT 500
)
  RETURNS TABLE (
    processed    integer,
    last_task_id uuid
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_task_id uuid;
  v_processed integer := 0;
  v_last uuid;
begin
  if p_limit is null or p_limit not between 1 and 1000 then
    raise sqlstate 'PT400' using message = 'invalid_backfill_limit';
  end if;
  -- The page is the next tasks by ID. Publishing locks each one's
  -- offering, so the page is processed in lock order (24_task_operations).
  for v_task_id in
    select page.id from (
      select task.id, task.offering_id from private.tasks as task
      where task.ingress_policy_revision is null
        and (p_after_task_id is null or task.id > p_after_task_id)
      order by task.id limit p_limit
    ) as page
    order by page.offering_id, page.id
  loop
    perform private.publish_task_ingress_policy(v_task_id, '{}'::jsonb);
    v_processed := v_processed + 1;
    v_last := greatest(v_last, v_task_id);
  end loop;
  return query select v_processed, v_last;
end
$function$;

ALTER FUNCTION "private"."backfill_task_ingress_policies"(uuid, integer) OWNER TO "ainigma_function_owner";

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
  p_offering_id    uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker private.worker_hosts%rowtype;
begin
  if p_worker_host_id is null or p_offering_id is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if not exists (select 1 from public.offerings as offering where offering.id = p_offering_id) then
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

  if v_worker.offering_id = p_offering_id then
    return v_worker.worker_host_id;
  end if;

  if v_worker.offering_id is not null or exists (
    select 1 from private.managed_worker_hosts where worker_host_id = p_worker_host_id
  ) then
    raise sqlstate 'PT409' using message = 'worker_offering_binding_conflict';
  end if;

  if exists (
    select 1
    from private.task_instances as instance
    where instance.worker_host_id = p_worker_host_id
      and instance.offering_id <> p_offering_id
  ) then
    raise sqlstate 'PT409' using message = 'worker_owned_instance_scope_conflict';
  end if;

  update private.worker_hosts as host
  set offering_id = p_offering_id
  where host.worker_host_id = p_worker_host_id;

  return p_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."bind_instance_worker_offering"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.branch_offering (
  p_offering_key     text,
  p_track_release_id uuid,
  p_code             text,
  p_owner_profile_id uuid,
  p_starts_at        timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_ends_at          timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_external_url     text                     DEFAULT NULL::text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering_id uuid;
  v_track_key text;
begin
  select release.track_key
  into v_track_key
  from private.track_releases as release
  where release.id = p_track_release_id;

  if v_track_key is null then
    raise no_data_found using message = 'track_release_not_found';
  end if;

  if not exists (
    select 1 from public.profiles as profile where profile.id = p_owner_profile_id
  ) then
    raise no_data_found using message = 'owner_profile_not_found';
  end if;

  insert into public.offerings (
    offering_key,
    track_key,
    track_release_id,
    code,
    starts_at,
    ends_at,
    external_url
  )
  values (
    p_offering_key,
    v_track_key,
    p_track_release_id,
    p_code,
    p_starts_at,
    p_ends_at,
    p_external_url
  )
  returning id into v_offering_id;

  insert into public.offering_memberships (offering_id, profile_id, role, status)
  values (v_offering_id, p_owner_profile_id, 'owner', 'active');

  perform private.record_offering_membership_event(
    v_offering_id, p_owner_profile_id, null, null, 'owner', 'active', p_owner_profile_id,
    'initial offering owner'
  );

  return v_offering_id;
end
$function$;

ALTER FUNCTION "private"."branch_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.cancel_task_instance_generation (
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
  update private.task_generations as generation
  set slot = null, status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = v_reason
  where generation.generation_id = p_generation_id and generation.backend = 'instance'
    and generation.slot = 'pending' and generation.status = 'pending';
  if found then
    update private.task_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = v_reason
    where operation.generation_id = p_generation_id and operation.status in ('queued', 'claimed');
  end if;
end
$function$;

ALTER FUNCTION "private"."cancel_task_instance_generation"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_next_task_work (
  p_process_generation uuid,
  p_operation_kind     text,
  p_lease_seconds      integer DEFAULT 300,
  p_buildable          jsonb   DEFAULT NULL::jsonb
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
    or p_operation_kind not in ('build_task_artifact', 'provision_instance', 'cleanup_instance')
    or not private.valid_worker_lease_seconds(p_lease_seconds)
    or (case when p_operation_kind = 'build_task_artifact'
      then not private.valid_task_buildable(p_buildable)
      else p_buildable is not null end) then
    raise sqlstate 'PT400' using message = 'invalid_task_delivery_request';
  end if;
  select * into v_host from private.worker_hosts
  where worker_host_id = private.current_worker_host_id();
  if not found or v_host.status <> 'active'
    or (p_operation_kind = 'build_task_artifact' and v_host.worker_kind <> 'artifact_builder')
    or (p_operation_kind <> 'build_task_artifact' and v_host.worker_kind <> 'instance_worker') then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;

  -- A static-only contract has no builds. Its authenticated poll can finish
  -- without scanning the queue or taking a lease.
  if p_buildable = '[]'::jsonb then
    return;
  end if;

  for v_candidate in
    select operation.operation_id as id, operation.offering_id, operation.profile_id,
      operation.requested_at
    from private.task_generation_operations as operation
    join private.task_generations as generation using (generation_id)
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
        or (private.instance_worker_serves_generation(v_host.worker_host_id, generation.generation_id)
          and (operation.status = 'claimed' or not exists (select from private.managed_participants m
            where m.profile_id = generation.profile_id)
            or private.worker_route_ready(v_host.worker_host_id)))
      )
      and private.worker_supports_task_version(v_host.worker_host_id, generation.task_version_id)
      and (
        p_operation_kind <> 'build_task_artifact'
        or (private.worker_builds_release(v_host.worker_host_id, generation.track_release_id)
          and not exists (select 1 from private.managed_participants m
            where m.profile_id = generation.profile_id and m.deadline <= statement_timestamp())
          and case when not exists (select 1 from private.worker_release_registrations b
            where b.worker_host_id = v_host.worker_host_id and b.process_generation = p_process_generation) then
            private.task_version_buildable(generation.task_version_id, p_buildable)
          else exists (
            select 1 from private.task_versions v
            where v.id = generation.task_version_id and p_buildable @> jsonb_build_array(
              jsonb_build_object('track_key', v.track_key, 'task_key', v.task_key, 'version', v.task_version))
          ) end)
      )
    union all
    select control.control_operation_id, control.offering_id, control.profile_id,
      control.requested_at
    from private.task_instance_control_operations as control
    join private.task_instances as instance
      on instance.instance_id = control.instance_id
     and instance.instance_incarnation = control.instance_incarnation
    where p_operation_kind = 'cleanup_instance' and instance.worker_host_id = v_host.worker_host_id
      and private.instance_worker_serves_generation(v_host.worker_host_id, instance.generation_id)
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
      -- A busy participant is skipped, not waited for: the loop takes participants in
      -- delivery order, not lock order, so it never waits for one while it
      -- may hold another.
      if not private.try_lock_participant(v_candidate.offering_id, v_candidate.profile_id) then
        continue;
      end if;
      -- A new process generation has already fenced its predecessor in the
      -- domain rows. Release only that predecessor's PGMQ visibility before
      -- reading, so recovery is immediate instead of waiting for the old
      -- visibility timeout. A lease belonging to another host is never
      -- released here.
      if p_operation_kind = 'cleanup_instance' then
        if exists (
          select 1
          from private.task_instance_control_operations as control
          where control.control_operation_id = v_candidate.id
            and control.status = 'claimed'
            and control.worker_host_id = v_host.worker_host_id
            and control.process_generation is distinct from p_process_generation
        ) then
          perform private.task_queue_delivery(p_operation_kind, v_candidate.id, 'release');
        end if;
      elsif exists (
        select 1
        from private.task_generation_operations as operation
        where operation.operation_id = v_candidate.id
          and operation.status = 'claimed'
          and operation.worker_host_id = v_host.worker_host_id
          and operation.process_generation is distinct from p_process_generation
      ) then
        perform private.task_queue_delivery(p_operation_kind, v_candidate.id, 'release');
      end if;
      if not private.task_queue_delivery(p_operation_kind, v_candidate.id, 'read', p_lease_seconds) then
        continue;
      end if;
      if p_operation_kind = 'build_task_artifact' then
        select to_jsonb(result) into v_claim
        from private.claim_task_artifact_build(v_candidate.id, p_process_generation, p_lease_seconds) as result;
        -- One managed profile per run. Replacement builds need the same flag
        -- scope while normal teaching generations retain generation scope.
        if exists (select 1 from private.managed_participants as participant
                   where participant.profile_id = v_candidate.profile_id
                     and participant.offering_id = v_candidate.offering_id) then
          v_claim := v_claim || jsonb_build_object('managed_profile_id', v_candidate.profile_id);
        end if;
      elsif p_operation_kind = 'provision_instance' then
        -- Reclaims use the same immutable service even after the offering advances.
        select to_jsonb(result) || jsonb_strip_nulls(jsonb_build_object('service', mapping.service))
        into v_claim
        from private.claim_task_instance_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result
        join private.task_generations as generation using (generation_id)
        join private.track_release_tasks as mapping using (track_release_id, task_definition_id, task_version_id);
      else
        select to_jsonb(result) into v_claim
        from private.claim_task_instance_cleanup(v_candidate.id, p_process_generation, p_lease_seconds) as result;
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

ALTER FUNCTION "private"."claim_next_task_work"(uuid, text, integer, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_task_artifact_build (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    operation_id       uuid,
    generation_id      uuid,
    task_id            uuid,
    task_version       text,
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
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_task_version private.task_versions%rowtype;
  v_deadline timestamptz;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_claim';
  end if;

  v_host := private.lock_worker_host('artifact_builder', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact' then
    raise sqlstate 'PT403' using message = 'artifact_build_operation_required';
  end if;

  if v_operation.status not in ('queued', 'claimed') then
    raise sqlstate 'PT409' using message = 'task_operation_not_claimable';
  end if;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  select version.*
  into v_task_version
  from private.task_versions as version
  where version.id = v_generation.task_version_id
    and version.task_definition_id = v_generation.task_definition_id;

  if not found then
    raise sqlstate 'PT409' using message = 'task_version_not_found';
  end if;

  v_deadline := private.require_artifact_build_scope(v_worker_host_id, v_generation.generation_id);

  if v_operation.status = 'claimed' then
    if v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query
      select v_operation.operation_id,
             v_operation.generation_id,
             v_operation.task_id,
             v_task_version.task_version::text,
             v_generation.backend::text,
             v_operation.lease_token,
             v_operation.lease_expires_at,
             v_operation.process_generation;
      return;
    elsif v_operation.lease_expires_at > clock_timestamp()
      and v_operation.worker_host_id is distinct from v_worker_host_id then
      raise sqlstate 'PT409' using message = 'task_operation_leased';
    end if;
  end if;

  update private.task_generation_operations as operation
  set status = 'claimed',
      worker_host_id = v_worker_host_id,
      process_generation = p_process_generation,
      lease_token = gen_random_uuid(),
      lease_expires_at = least(v_deadline, clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)),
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
         v_operation.task_id,
         v_task_version.task_version::text,
         v_generation.backend::text,
         v_operation.lease_token,
         v_operation.lease_expires_at,
         v_operation.process_generation;
end
$function$;

ALTER FUNCTION "private"."claim_task_artifact_build"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_task_instance_cleanup (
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
  v_control private.task_instance_control_operations%rowtype;
  v_instance private.task_instances%rowtype;
begin
  perform private.lock_participant(target.offering_id, target.profile_id)
  from private.task_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_claim'; end if;
  v_host := private.lock_worker_host('instance_worker', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;
  select control.* into v_control from private.task_instance_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'instance_control_operation_not_found'; end if;
  select instance.* into v_instance from private.task_instances as instance
  where instance.instance_id = v_control.instance_id and instance.instance_incarnation = v_control.instance_incarnation
    and instance.worker_host_id = v_worker_host_id
    and private.instance_worker_serves_generation(v_worker_host_id, instance.generation_id)
  for update;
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
    and private.task_execution_eligible(
      v_instance.profile_id, v_instance.task_id, v_instance.offering_id, clock_timestamp()
    )
  then
    perform private.task_queue_delivery(
      'cleanup_instance', v_control.control_operation_id, 'renew',
      least(3600, greatest(1, ceil(extract(epoch from
        least(
          v_instance.expires_at,
          private.effective_task_deadline(
            v_instance.task_id, v_instance.offering_id, v_instance.profile_id
          )
        ) - clock_timestamp()
      ))::integer))
    );
    return;
  end if;
  if v_instance.state not in ('ready', 'cleanup_pending') then
    raise sqlstate 'PT409' using message = 'instance_cleanup_not_claimable';
  end if;
  update private.task_instance_control_operations as control
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = gen_random_uuid(), lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = control.attempt_count + 1, claimed_at = clock_timestamp(),
      completed_at = null, cancelled_at = null, terminal_reason = null
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  if v_instance.state = 'ready' then
    update private.task_instances as instance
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

ALTER FUNCTION "private"."claim_task_instance_cleanup"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_task_instance_provision (
  p_operation_id       uuid,
  p_process_generation uuid,
  p_lease_seconds      integer DEFAULT 300
)
  RETURNS TABLE (
    instance_id              uuid,
    operation_id             uuid,
    generation_id            uuid,
    task_id                  uuid,
    task_version             text,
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
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_task_version private.task_versions%rowtype;
  v_instance private.task_instances%rowtype;
  v_capacity private.task_instance_capacity%rowtype;
  v_reserved_units bigint;
  v_provisioning_count bigint;
  v_managed boolean;
  v_deadline timestamptz;
  v_terminal_reason text;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_lease_token uuid;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_process_generation is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_provision_claim'; end if;
  v_host := private.lock_worker_host('instance_worker', p_process_generation);
  v_worker_host_id := v_host.worker_host_id;
  v_operation := private.lock_task_operation(p_operation_id);
  if v_operation.operation_kind <> 'provision_instance' then
    raise sqlstate 'PT403' using message = 'instance_provision_operation_required';
  end if;
  if not private.instance_worker_serves_generation(v_host.worker_host_id, v_operation.generation_id) then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  select instance.* into v_instance from private.task_instances as instance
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
      update private.task_generations as generation
      set slot = null, status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where generation.generation_id = v_operation.generation_id
        and generation.status = 'pending';
      update private.task_generation_operations as operation
      set status = 'failed', failed_at = clock_timestamp(),
          terminal_reason = 'instance_provisioning_deadline_expired'
      where operation.operation_id = v_operation.operation_id;
      update private.task_instances as instance
      set state = 'cleanup_pending', failure_reason = 'instance_provisioning_deadline_expired'
      where instance.instance_id = v_instance.instance_id;
      return;
    end if;
    if v_operation.status = 'claimed' and v_operation.worker_host_id = v_worker_host_id
      and v_operation.process_generation = p_process_generation
      and v_operation.lease_expires_at > clock_timestamp()
    then
      return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
        v_operation.task_id, (select version.task_version::text from private.task_generations as generation
          join private.task_versions as version on version.id = generation.task_version_id
          where generation.generation_id = v_operation.generation_id),
        v_instance.instance_incarnation, v_instance.provision_lease_token,
        v_instance.provisioning_deadline_at, v_instance.expires_at;
      return;
    end if;
    if v_operation.status not in ('queued', 'claimed')
      or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
        and (v_operation.worker_host_id is distinct from v_worker_host_id
          or v_operation.process_generation = p_process_generation))
    then raise sqlstate 'PT409' using message = 'task_operation_not_claimable'; end if;
    v_lease_token := gen_random_uuid();
    update private.task_generation_operations as operation
    set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        lease_token = v_lease_token, lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds),
        attempt_count = operation.attempt_count + 1, claimed_at = clock_timestamp(),
        completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
    where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
    update private.task_instances as instance
    set worker_host_id = v_worker_host_id, process_generation = p_process_generation,
        provision_lease_token = v_lease_token
    where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.task_id, (select version.task_version::text from private.task_generations as generation
        join private.task_versions as version on version.id = generation.task_version_id
        where generation.generation_id = v_operation.generation_id),
      v_instance.instance_incarnation, v_instance.provision_lease_token,
      v_instance.provisioning_deadline_at, v_instance.expires_at;
    return;
  end if;

  if v_operation.status not in ('queued', 'claimed')
    or (v_operation.status = 'claimed' and v_operation.lease_expires_at > clock_timestamp()
      and (v_operation.worker_host_id is distinct from v_worker_host_id
        or v_operation.process_generation = p_process_generation))
  then raise sqlstate 'PT409' using message = 'task_operation_not_claimable'; end if;
  select state.* into v_state from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id and state.task_id = v_operation.task_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;
  select generation.* into v_generation from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found or v_generation.backend <> 'instance' or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'task_generation_not_pending'; end if;
  if not private.task_generation_instance_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'instance_generation_prerequisites_incomplete';
  end if;
  if not private.worker_supports_task_version(v_worker_host_id, v_generation.task_version_id) then
    raise sqlstate 'PT409' using message = 'worker_task_compatibility_mismatch';
  end if;
  v_managed := exists (select from private.managed_participants m where m.profile_id = v_generation.profile_id);
  if v_managed and not private.worker_route_ready(v_worker_host_id)
  then raise sqlstate 'PT409' using message = 'worker_route_unavailable'; end if;
  if exists (select 1 from private.task_instances as instance
    where instance.profile_id = v_generation.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending')) then
    raise sqlstate 'PT409' using message = 'participant_instance_instance_exists';
  end if;
  insert into private.task_instance_capacity (capacity_key) values (true)
  on conflict (capacity_key) do nothing;
  select capacity.* into v_capacity from private.task_instance_capacity as capacity
  where capacity.capacity_key for update;
  select coalesce(sum(instance.resource_units), 0)::bigint,
    coalesce(sum(case when instance.state = 'provisioning' then 1 else 0 end), 0)::bigint
  into v_reserved_units, v_provisioning_count
  from private.task_instances as instance
  where instance.state in ('provisioning', 'ready', 'cleanup_pending');
  if v_reserved_units + 1 > v_capacity.global_resource_limit then
    raise sqlstate 'PT409' using message = 'instance_capacity_unavailable';
  end if;
  if v_provisioning_count >= v_capacity.max_concurrent_provisioning then
    raise sqlstate 'PT409' using message = 'instance_provisioning_capacity_unavailable';
  end if;
  v_deadline := private.effective_task_deadline(v_generation.task_id, v_generation.offering_id, v_generation.profile_id);
  -- A sandbox lifetime is bounded by the task deadline, so a pending
  -- generation whose deadline is missing or already closed can never be
  -- provisioned.  Fail it terminally; a rejection here would only be skipped
  -- by the delivery loop and leave the participant waiting indefinitely.
  if v_deadline is null or v_deadline <= clock_timestamp() then
    v_terminal_reason := case when v_deadline is null
      then 'instance_execution_deadline_required'
      else 'task_deadline_closed'
    end;
    update private.task_generations as generation
    set slot = null, status = 'failed', failed_at = clock_timestamp(),
        terminal_reason = v_terminal_reason
    where generation.generation_id = v_operation.generation_id
      and generation.status = 'pending';
    -- A queued operation has never held a worker lease. Cancel its delivery
    -- instead of recording a failure attributed to a nonexistent claimant.
    update private.task_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(),
        terminal_reason = v_terminal_reason
    where operation.operation_id = v_operation.operation_id
      and operation.status in ('queued', 'claimed');
    return;
  end if;
  v_now := clock_timestamp();
  -- Managed instances cannot renew their lifetime. Reserve through the
  -- participant deadline, subject to the same absolute cap as renewable labs.
  v_expires_at := least(v_deadline, v_now + pg_catalog.make_interval(secs =>
    case when v_managed then v_capacity.max_absolute_lifetime_seconds
         else v_capacity.max_lifetime_seconds end));
  if v_expires_at <= v_now then raise sqlstate 'PT409' using message = 'instance_execution_window_closed'; end if;
  select version.* into v_task_version from private.task_versions as version
  where version.id = v_generation.task_version_id;
  if not found then raise sqlstate 'PT409' using message = 'task_version_not_found'; end if;
  v_lease_token := gen_random_uuid();
  update private.task_generation_operations as operation
  set status = 'claimed', worker_host_id = v_worker_host_id, process_generation = p_process_generation,
      lease_token = v_lease_token, lease_expires_at = v_now + pg_catalog.make_interval(secs => p_lease_seconds),
      attempt_count = operation.attempt_count + 1, claimed_at = v_now,
      completed_at = null, failed_at = null, cancelled_at = null, terminal_reason = null
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  insert into private.task_instances (
    generation_id, profile_id, task_id, offering_id, operation_id, operation_kind,
    worker_host_id, process_generation, provision_lease_token, state, resource_units,
    authorized_at, provisioning_deadline_at, expires_at
  ) values (
    v_generation.generation_id, v_generation.profile_id, v_generation.task_id, v_generation.offering_id,
    v_operation.operation_id, v_operation.operation_kind, v_worker_host_id, p_process_generation,
    v_lease_token, 'provisioning', 1, v_now,
    v_now + pg_catalog.make_interval(secs => v_capacity.provisioning_timeout_seconds), v_expires_at
  ) returning * into v_instance;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.task_id, v_task_version.task_version::text,
    v_instance.instance_incarnation, v_instance.provision_lease_token,
    v_instance.provisioning_deadline_at, v_instance.expires_at;
end
$function$;

ALTER FUNCTION "private"."claim_task_instance_provision"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.claim_worker_ingress_session (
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
    expected_ingress_peer_uid bigint,
    managed_image_digest      text,
    managed_deadline_epoch    bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz;
  v_worker private.worker_hosts%rowtype;
  v_session private.ingress_sessions%rowtype;
  v_instance private.task_instances%rowtype;
  v_route record;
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
  from private.ingress_sessions as session
  where session.session_id = p_session_id;
  if not found then
    raise sqlstate 'PT404' using message = 'ingress_session_not_found';
  end if;
  perform private.lock_participant(v_session.offering_id, v_session.profile_id);
  select session.* into strict v_session
  from private.ingress_sessions as session
  where session.session_id = p_session_id for update;
  if v_session.worker_host_id <> v_worker.worker_host_id then
    raise sqlstate 'PT403' using message = 'ingress_session_worker_mismatch';
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.instance_id = v_session.instance_id
    and instance.instance_incarnation = v_session.instance_incarnation
    and instance.worker_host_id = v_worker.worker_host_id
  for update;
  select * into strict v_route
  from private.lock_ingress_route(v_session.ingress_host_id, v_session.worker_host_id);
  if v_route.worker_caller is not true then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;
  if v_route.worker_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  if not private.instance_worker_serves_generation(v_worker.worker_host_id, v_session.generation_id) then
    raise sqlstate 'PT403' using message = 'ingress_session_worker_mismatch';
  end if;
  if v_session.state <> 'reserved' then
    return query select false, 'session_not_claimable'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint, null::text, null::bigint;
    return;
  end if;
  -- A recovered container must still match the generation admitted here.
  -- Never accept its self-reported labels as the source of authorization.
  if v_session.ticket_generation is null then
    select image.image_digest, floor(extract(epoch from v_instance.expires_at))::bigint
    into managed_image_digest, managed_deadline_epoch
    from private.task_instance_images as image
    where image.generation_id = v_instance.generation_id
      and image.image_ref = 'sha256:' || image.image_digest;
  end if;
  v_now := clock_timestamp();
  if v_session.ingress_lease_expires_at <= v_now or v_session.hard_deadline_at <= v_now
    or v_route.ingress_process_generation is distinct from v_session.ingress_process_generation
    or v_route.endpoint_id is distinct from v_session.endpoint_id
    or v_route.endpoint_generation is distinct from v_session.endpoint_generation
    or (v_session.ticket_generation is null and managed_image_digest is null)
    or not private.task_execution_eligible(
      v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
    )
    or not private.ingress_credential_valid(v_session.session_id)
    or v_instance.instance_id is null
    or v_instance.state <> 'ready'
    or v_instance.expires_at <= v_now
  then
    update private.ingress_sessions as session
    set state = 'closing', outcome = 'claim_denied', worker_closed_at = v_now,
        close_reason = 'session authorization changed before backend claim'
    where session.session_id = p_session_id;
    return query select false, 'authorization_expired'::text, null::uuid, null::uuid,
      null::text, null::timestamptz, null::integer, null::bigint, null::bigint,
      null::timestamptz, null::bigint, null::text, null::bigint;
    return;
  end if;

  update private.ingress_sessions as session
  set state = 'active', activated_at = v_now,
      worker_process_generation = p_process_generation,
      worker_lease_expires_at = least(
        v_now + interval '30 seconds', session.hard_deadline_at, v_instance.expires_at
      )
  where session.session_id = p_session_id
  returning session.* into v_session;
  return query select true, 'claimed'::text, v_session.instance_id,
    v_session.instance_incarnation, v_session.service_name,
    v_session.hard_deadline_at, v_session.idle_timeout_seconds::integer,
    v_session.max_input_bytes, v_session.max_output_bytes,
    v_session.worker_lease_expires_at, v_route.expected_ingress_peer_uid,
    managed_image_digest, managed_deadline_epoch;
end
$function$;

ALTER FUNCTION "private"."claim_worker_ingress_session"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_archived_offering_execution()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.status <> 'archived' and new.status = 'archived' then
    update private.ingress_sessions as session
    set state = 'closing', outcome = coalesce(session.outcome, 'offering_archived'),
        close_reason = coalesce(session.close_reason, 'offering archived')
    where session.offering_id = new.id
      and session.state in ('reserved', 'active');
    update private.task_instances as instance
    set state = 'cleanup_pending', failure_reason = 'offering archived'
    where instance.offering_id = new.id
      and instance.state in ('provisioning', 'ready');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."close_archived_offering_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_completed_task_execution()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.generation_locked_at is null and new.generation_locked_at is not null then
    perform private.end_task_execution(
      new.profile_id, new.task_id, 'task completed'
    );
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."close_completed_task_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_ingress_sessions (
  p_process_generation uuid,
  p_reports            jsonb
)
  RETURNS TABLE (
    session_id uuid,
    state      private.ingress_session_state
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
  v_locked_sessions uuid[];
  v_session_id uuid;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_outcome text;
  v_reason text;
  v_session private.ingress_sessions%rowtype;
  v_now timestamptz;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_closure_batch';
  end if;
  v_side := private.current_ingress_relay_side();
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

  if not private.valid_ingress_relay_reports(p_reports,
    '{"session_id":"string","input_bytes":"number","output_bytes":"number","outcome":"string","reason":"string"}')
    or exists (
      select 1
      from pg_catalog.jsonb_to_recordset(p_reports) as report(outcome text, reason text)
      where report.outcome <> pg_catalog.btrim(report.outcome)
        or pg_catalog.char_length(report.outcome) not between 1 and 64
        or report.reason <> pg_catalog.btrim(report.reason)
        or pg_catalog.char_length(report.reason) not between 1 and 255
    )
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_closure_report';
  end if;

  -- A draining process can still close its own sessions after a peer or
  -- route disappears. Fence only the reporting side after the batch lock.
  v_locked_sessions := private.lock_ingress_participants(p_reports);
  if v_side = 'ingress' then
    perform 1 from private.ingress_hosts as host
    where host.ingress_host_id = v_ingress_id and host.database_login_role = session_user::name
      and host.status <> 'disabled' and host.current_process_generation = p_process_generation
    for share;
  else
    perform 1 from private.worker_hosts as host
    where host.worker_host_id = v_worker_id and host.database_login_role = session_user::name
      and host.status <> 'disabled' and host.current_process_generation = p_process_generation
    for share;
  end if;
  if not found then
    raise sqlstate 'PT409' using message = 'relay_process_fenced';
  end if;
  for v_session_id, v_input_bytes, v_output_bytes, v_outcome, v_reason in
    select report.session_id, report.input_bytes, report.output_bytes, report.outcome, report.reason
    from pg_catalog.jsonb_to_recordset(p_reports)
      as report(session_id uuid, input_bytes bigint, output_bytes bigint, outcome text, reason text)
    join pg_catalog.unnest(v_locked_sessions) with ordinality as locked(session_id, position)
      on locked.session_id = report.session_id
    order by locked.position
  loop
    select session.* into v_session
    from private.ingress_sessions as session
    where session.session_id = v_session_id for update;
    if not found then
      continue;
    end if;
    if (v_side = 'ingress' and (
        v_session.ingress_host_id is distinct from v_ingress_id
        or v_session.ingress_process_generation is distinct from p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id is distinct from v_worker_id
        or v_session.worker_process_generation is distinct from p_process_generation
      ))
    then
      raise sqlstate 'PT403' using message = 'ingress_session_owner_mismatch';
    end if;
    if v_input_bytes > v_session.max_input_bytes or v_output_bytes > v_session.max_output_bytes
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
    then
      raise sqlstate 'PT400' using message = 'invalid_ingress_cumulative_counters';
    end if;
    v_now := clock_timestamp();
    if v_side = 'ingress' then
      update private.ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_closed_at = coalesce(session.ingress_closed_at, v_now),
          worker_closed_at = case
            when session.worker_process_generation is null then coalesce(session.worker_closed_at, v_now)
            else session.worker_closed_at end,
          state = case
            when session.worker_process_generation is null
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then 'closed'::private.ingress_session_state
            else 'closing'::private.ingress_session_state end,
          outcome = coalesce(session.outcome, v_outcome),
          close_reason = coalesce(session.close_reason, v_reason),
          closed_at = case
            when session.worker_process_generation is null
              or session.worker_closed_at is not null
              or session.worker_lease_expires_at <= v_now
            then coalesce(session.closed_at, v_now)
            else session.closed_at end
      where session.session_id = v_session_id
      returning session.* into v_session;
    else
      update private.ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_closed_at = coalesce(session.worker_closed_at, v_now),
          state = case
            when session.ingress_closed_at is not null
              or session.ingress_lease_expires_at <= v_now
            then 'closed'::private.ingress_session_state
            else 'closing'::private.ingress_session_state end,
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

ALTER FUNCTION "private"."close_ingress_sessions"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_managed_participant (
  p_offering_id uuid,
  p_profile_id  uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_status private.offering_membership_status;
begin
  perform 1 from public.offerings where id = p_offering_id for no key update;
  select membership.status into v_status
  from public.offering_memberships as membership
  join private.managed_participants as participant using (offering_id, profile_id)
  where membership.offering_id = p_offering_id and membership.profile_id = p_profile_id
    and membership.role = 'participant'
  for no key update of membership;
  if not found then
    raise sqlstate 'PT404' using message = 'managed_participant_not_found';
  end if;
  if v_status = 'revoked' then return; end if;
  -- The membership revocation triggers cancel work and release cleanup.
  update public.offering_memberships set status = 'revoked', revoked_at = clock_timestamp(),
    revocation_source = 'managed_closure', suspended_at = null
  where offering_id = p_offering_id and profile_id = p_profile_id;
  perform private.record_offering_membership_event(
    p_offering_id, p_profile_id, 'participant', v_status, 'participant', 'revoked', null, 'managed closure'
  );
end
$function$;

ALTER FUNCTION "private"."close_managed_participant"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.close_membership_ingress_sessions()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.role = 'participant' and old.status = 'active'
    and (new.role <> 'participant' or new.status <> 'active')
  then
    delete from private.managed_ingress_grants where profile_id = new.profile_id;
    update private.ingress_sessions as session
    set state = 'closing', outcome = coalesce(session.outcome, 'membership_revoked'),
        close_reason = coalesce(session.close_reason, 'active participant membership ended')
    where session.profile_id = new.profile_id
      and session.offering_id = new.offering_id
      and session.state in ('reserved', 'active');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."close_membership_ingress_sessions"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_task_artifact_build (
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
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_artifact private.task_generation_artifacts%rowtype;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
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

  v_host := private.lock_worker_host('artifact_builder');
  v_worker_host_id := v_host.worker_host_id;

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  if v_operation.status = 'completed' then
    select artifact.*
    into v_artifact
    from private.task_generation_artifacts as artifact
    where artifact.generation_id = v_operation.generation_id
      and artifact.profile_id = v_operation.profile_id
      and artifact.task_id = v_operation.task_id
      and artifact.offering_id = v_operation.offering_id;

    if not found
      or v_artifact.artifact_ref <> p_artifact_ref
      or v_artifact.artifact_digest <> p_artifact_digest
    then
      raise sqlstate 'PT409' using message = 'artifact_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.task_generations as generation
    where generation.generation_id = v_operation.generation_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_artifact.artifact_digest::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'task_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  if private.require_artifact_build_scope(v_worker_host_id, v_generation.generation_id) is not null then
    if p_artifact_ref is distinct from 'sha256:' || p_artifact_digest then
      raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
    end if;
    -- Serialize only managed commits of the same image. Completion retries
    -- already returned above. Teaching downloads and base layers may repeat.
    if not pg_try_advisory_xact_lock(hashtextextended('managed-image:' || p_artifact_digest, 0))
      or exists (select 1 from private.task_generation_artifacts a
        where a.artifact_digest = p_artifact_digest and a.artifact_ref = p_artifact_ref) then
      raise sqlstate 'PT409' using message = 'managed_image_reused';
    end if;
  end if;

  if exists (
    select 1
    from private.task_generation_artifacts as artifact
    where artifact.generation_id = v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'artifact_already_committed';
  end if;

  if exists (
    select 1
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer')
      and stage.scoring_mode = 'automatic'
      and not exists (
        select 1
        from private.task_verifiers as verifier
        where verifier.task_version_id = stage.task_version_id
          and verifier.stage_id = stage.id
          and verifier.stage_key = stage.stage_key
          and (
            (
              stage.verifier_kind = 'shared'
              and verifier.verifier_kind = 'shared'
              and verifier.generation_id is null
            )
            or (
              stage.verifier_kind = 'generated'
              and verifier.verifier_kind = 'generated'
              and verifier.generation_id = v_generation.generation_id
              and verifier.profile_id = v_generation.profile_id
              and verifier.task_id = v_generation.task_id
              and verifier.offering_id = v_generation.offering_id
            )
          )
      )
  ) then
    raise sqlstate 'PT409' using message = 'task_verifiers_incomplete';
  end if;

  if v_generation.backend = 'artifact'
    and not exists (
      select 1
      from private.task_generation_outputs as output
      where output.generation_id = v_generation.generation_id
        and output.profile_id = v_generation.profile_id
        and output.task_id = v_generation.task_id
        and output.offering_id = v_generation.offering_id
        and output.output_kind = 'download'
    )
  then
    raise sqlstate 'PT409' using message = 'task_download_output_required';
  end if;

  insert into private.task_generation_artifacts (
    generation_id,
    profile_id,
    task_id,
    offering_id,
    operation_id,
    operation_kind,
    artifact_ref,
    artifact_digest
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.task_id,
    v_generation.offering_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    p_artifact_ref,
    p_artifact_digest
  )
  returning * into v_artifact;

  if v_generation.backend = 'artifact' then
    update private.task_generations as generation
    set slot = null,
        status = 'superseded',
        superseded_at = clock_timestamp()
    where generation.profile_id = v_generation.profile_id
      and generation.task_id = v_generation.task_id
      and generation.slot = 'current';

    update private.task_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning generation.* into v_generation;
  end if;

  update private.task_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  if v_generation.backend = 'instance' then
    perform private.enqueue_task_operation(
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
         v_artifact.artifact_digest::text;
end
$function$;

ALTER FUNCTION "private"."complete_task_artifact_build"(uuid, uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_task_instance_cleanup (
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
  v_host private.worker_hosts%rowtype;
  v_control private.task_instance_control_operations%rowtype;
  v_instance private.task_instances%rowtype;
begin
  perform private.lock_participant(target.offering_id, target.profile_id)
  from private.task_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null or p_instance_id is null or p_instance_incarnation is null
  then raise sqlstate 'PT400' using message = 'instance_cleanup_completion_required'; end if;
  v_host := private.lock_worker_host('instance_worker');
  select control.* into v_control from private.task_instance_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found then raise sqlstate 'PT404' using message = 'instance_control_operation_not_found'; end if;
  if not private.instance_worker_serves_generation(v_host.worker_host_id, v_control.generation_id)
    or not private.holds_worker_lease(v_host, v_control, p_lease_token)
  then raise sqlstate 'PT409' using message = 'instance_cleanup_lease_conflict'; end if;
  select instance.* into v_instance from private.task_instances as instance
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
  update private.task_instances as instance
  set state = 'stopped', stopped_at = coalesce(instance.stopped_at, clock_timestamp()), failure_reason = null
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.task_instance_control_operations as control
  set status = 'completed', completed_at = clock_timestamp()
  where control.control_operation_id = v_control.control_operation_id returning control.* into v_control;
  return query select v_control.control_operation_id, v_instance.instance_id, v_instance.generation_id,
    v_control.control_kind::text, v_control.status::text, v_instance.state::text,
    v_control.successor_generation_id;
end
$function$;

ALTER FUNCTION "private"."complete_task_instance_cleanup"(uuid, uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_task_instance_provision (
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
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_instance private.task_instances%rowtype;
  v_active boolean;
begin
  select private.lock_participant(target.offering_id, target.profile_id) into v_active
  from private.task_generation_operations as target where target.operation_id = p_operation_id;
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
  v_host := private.lock_worker_host('instance_worker');
  v_operation := private.lock_task_operation(p_operation_id);
  if not private.instance_worker_serves_generation(v_host.worker_host_id, v_operation.generation_id) then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_instance'
    or not private.holds_worker_lease(v_host, v_operation, p_provision_lease_token)
  then raise sqlstate 'PT409' using message = 'task_operation_lease_conflict'; end if;
  -- Its lab ended (schedule_task_instance_cleanup): not a lost lease.
  if v_operation.status = 'cancelled' then
    raise sqlstate 'PT409' using message = 'instance_provision_superseded';
  end if;
  if not v_active then raise sqlstate 'PT403' using message = 'task_membership_inactive'; end if;
  select instance.* into v_instance from private.task_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
  select generation.* into v_generation from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'task_generation_not_pending'; end if;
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
      v_instance.connection_host::text, v_instance.connection_port::integer;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning' or v_instance.provision_lease_token <> p_provision_lease_token
  then raise sqlstate 'PT409' using message = 'task_operation_not_claimed'; end if;
  if v_instance.provisioning_deadline_at <= clock_timestamp() or v_instance.expires_at <= clock_timestamp()
  then raise sqlstate 'PT409' using message = 'instance_provisioning_deadline_expired'; end if;
  if v_generation.backend <> 'instance' or v_generation.slot <> 'pending' or v_generation.status <> 'pending'
  then raise sqlstate 'PT409' using message = 'task_generation_not_pending'; end if;
  if not private.task_generation_instance_prerequisites_complete(v_generation.generation_id) then
    raise sqlstate 'PT409' using message = 'instance_generation_prerequisites_incomplete';
  end if;
  select state.* into v_state from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id and state.task_id = v_operation.task_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;
  if not private.task_execution_eligible(
    v_operation.profile_id, v_operation.task_id, v_operation.offering_id, clock_timestamp()
  ) then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  update private.task_instances as instance
  set state = 'ready', provider_instance_ref = p_provider_instance_ref,
      connection_protocol = p_connection_protocol, connection_host = p_connection_host,
      connection_port = p_connection_port, ready_at = clock_timestamp(), failure_reason = null
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  update private.task_generations as generation
  set slot = null, status = 'superseded', superseded_at = clock_timestamp()
  where generation.profile_id = v_generation.profile_id and generation.task_id = v_generation.task_id
    and generation.slot = 'current';
  update private.task_generations as generation
  set slot = 'current', status = 'ready', ready_at = clock_timestamp()
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.task_generation_operations as operation
  set status = 'completed', completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_generation.slot::text,
    v_instance.state::text, v_instance.instance_incarnation, v_instance.expires_at,
    v_instance.provider_instance_ref, v_instance.connection_protocol,
    v_instance.connection_host::text, v_instance.connection_port::integer;
end
$function$;

ALTER FUNCTION "private"."complete_task_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.configure_task_instance_capacity (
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

  insert into private.task_instance_capacity (capacity_key)
  values (true) on conflict (capacity_key) do nothing;
  update private.task_instance_capacity as capacity
  set global_resource_limit = p_global_resource_limit,
      max_concurrent_provisioning = p_max_concurrent_provisioning,
      provisioning_timeout_seconds = p_provisioning_timeout_seconds,
      max_lifetime_seconds = p_max_lifetime_seconds,
      max_absolute_lifetime_seconds = p_max_absolute_lifetime_seconds,
      updated_at = clock_timestamp()
  where capacity.capacity_key;
end
$function$;

ALTER FUNCTION "private"."configure_task_instance_capacity"(integer, integer, integer, integer, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.consume_task_request_limit (
  p_profile_id uuid,
  p_task_id    uuid    DEFAULT NULL::uuid,
  p_consume    boolean DEFAULT true
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_scope text := case when p_task_id is null then 'generation'
    else 'submission:' || p_task_id::text end;
  v_limit integer := case when p_task_id is null then 6 else 2 end;
  v_window interval := case when p_task_id is null then interval '1 hour' else interval '1 minute' end;
  v_recent timestamptz[];
  v_now timestamptz;
begin
  insert into private.task_request_limits(profile_id, scope_key)
  values (p_profile_id, v_scope) on conflict do nothing;
  select recent_requests into v_recent from private.task_request_limits
  where profile_id = p_profile_id and scope_key = v_scope for update;
  v_now := clock_timestamp();
  select coalesce(array_agg(requested_at), '{}'::timestamptz[]) into v_recent
  from unnest(v_recent) as request(requested_at)
  where requested_at > v_now - v_window;
  if cardinality(v_recent) >= v_limit then
    raise sqlstate 'PT429' using message = 'task_request_rate_limited';
  end if;
  if p_consume then
    update private.task_request_limits
    set recent_requests = array_append(v_recent, v_now)
    where profile_id = p_profile_id and scope_key = v_scope;
  end if;
end
$function$;

ALTER FUNCTION "private"."consume_task_request_limit"(uuid, uuid, boolean) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.current_ingress_relay_side()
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
    raise sqlstate 'PT403' using message = 'ingress_relay_role_required';
  end if;
  return case when v_is_ingress then 'ingress' else 'worker' end;
end
$function$;

ALTER FUNCTION "private"."current_ingress_relay_side"() OWNER TO "ainigma_function_owner";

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
  where link.auth_user_id = v_auth_user_id
    and not exists (
      select 1 from private.managed_participants as managed
      where managed.profile_id = link.profile_id
    );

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
   WHERE (((host.database_login_role)::name = SESSION_USER) AND (host.status <> 'disabled'::private.worker_host_status));
END;

ALTER FUNCTION "private"."current_worker_host_id"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.effective_category_deadline (
  p_category_id uuid,
  p_offering_id uuid,
  p_profile_id  uuid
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
  from private.categories as group_row
  left join private.category_participant_extensions as extension_row
    on extension_row.category_id = group_row.id
   and extension_row.offering_id = group_row.offering_id
   and extension_row.profile_id = p_profile_id
  where group_row.id = p_category_id
    and group_row.offering_id = p_offering_id;

  return v_effective_deadline;
end
$function$;

ALTER FUNCTION "private"."effective_category_deadline"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.effective_task_deadline (
  p_task_id     uuid,
  p_offering_id uuid,
  p_profile_id  uuid
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (managed.offering_id IS NULL) THEN private.effective_category_deadline(task.category_id, task.offering_id, effective_task_deadline.p_profile_id)
             ELSE participant.deadline
         END
  AS deadline
    FROM ((private.tasks task
      LEFT JOIN private.managed_offerings managed ON ((managed.offering_id = task.offering_id)))
      LEFT JOIN private.managed_participants participant ON (((participant.offering_id = task.offering_id) AND (participant.profile_id = effective_task_deadline.p_profile_id))))
   WHERE ((task.id = effective_task_deadline.p_task_id) AND (task.offering_id = effective_task_deadline.p_offering_id));
END;

ALTER FUNCTION "private"."effective_task_deadline"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.emit_task_instance_cleanup (
  p_control_operation_id uuid,
  p_delay_seconds        integer DEFAULT 0
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_control private.task_instance_control_operations%rowtype;
begin
  if p_control_operation_id is null or p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_delivery';
  end if;
  select control.* into v_control from private.task_instance_control_operations as control
  where control.control_operation_id = p_control_operation_id for update;
  if not found or v_control.status not in ('queued', 'claimed') then return; end if;
  if not private.task_queue_delivery('cleanup_instance', v_control.control_operation_id, 'exists') then
    perform private.send_work('cleanup_instance', pg_catalog.jsonb_build_object(
      'queue_message_schema_version', 1,
      'control_operation_id', v_control.control_operation_id,
      'instance_id', v_control.instance_id,
      'instance_incarnation', v_control.instance_incarnation,
      'operation', 'cleanup_instance'
    ), p_delay_seconds);
  elsif p_delay_seconds = 0 and v_control.status = 'queued' then
    perform private.task_queue_delivery('cleanup_instance', v_control.control_operation_id, 'release');
  elsif p_delay_seconds > 0 and v_control.status = 'queued' then
    perform private.task_queue_delivery(
      'cleanup_instance', v_control.control_operation_id, 'renew',
      least(3600, greatest(1, p_delay_seconds))
    );
  end if;
end
$function$;

ALTER FUNCTION "private"."emit_task_instance_cleanup"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.end_task_execution (
  p_profile_id uuid,
  p_task_id    uuid,
  p_reason     text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_profile_id is null or p_task_id is null or p_reason is null
    or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 255
  then
    raise sqlstate 'PT400' using message = 'invalid_task_execution_end';
  end if;
  update private.ingress_sessions as session
  set state = 'closing', outcome = coalesce(session.outcome, 'access_closed'),
      close_reason = coalesce(session.close_reason, p_reason)
  where session.profile_id = p_profile_id
    and session.task_id = p_task_id
    and session.state in ('reserved', 'active');

  update private.task_instances as instance
  set state = 'cleanup_pending', failure_reason = p_reason
  where instance.profile_id = p_profile_id
    and instance.task_id = p_task_id
    and instance.state in ('provisioning', 'ready');
end
$function$;

ALTER FUNCTION "private"."end_task_execution"(uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.enqueue_task_generation_operation (
  p_generation_id uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  return private.enqueue_task_operation(p_generation_id, 'build_task_artifact');
end
$function$;

ALTER FUNCTION "private"."enqueue_task_generation_operation"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.enqueue_task_operation (
  p_generation_id  uuid,
  p_operation_kind private.task_generation_operation_kind
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_generation private.task_generations%rowtype;
  v_operation_id uuid;
  v_task_version text;
  v_inserted boolean := false;
  v_queue text;
begin
  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = p_generation_id
    and generation.slot = 'pending'
    and generation.status = 'pending';

  if not found then
    raise sqlstate 'PT404' using message = 'pending_generation_not_found';
  end if;

  if p_operation_kind = 'build_task_artifact'
    and v_generation.backend not in ('artifact', 'instance')
  then
    raise sqlstate 'PT400' using message = 'artifact_operation_backend_mismatch';
  elsif p_operation_kind = 'provision_instance'
    and v_generation.backend <> 'instance'
  then
    raise sqlstate 'PT400' using message = 'instance_operation_backend_mismatch';
  end if;

  v_queue := case p_operation_kind
    when 'build_task_artifact' then 'build_task_artifact'
    when 'provision_instance' then 'provision_instance'
  end;

  select version.task_version::text
  into v_task_version
  from private.task_versions as version
  where version.id = v_generation.task_version_id
    and version.task_definition_id = v_generation.task_definition_id;

  insert into private.task_generation_operations (
    generation_id,
    profile_id,
    task_id,
    offering_id,
    operation_kind
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.task_id,
    v_generation.offering_id,
    p_operation_kind
  )
  on conflict (generation_id, operation_kind) do nothing
  returning operation_id into v_operation_id;

  if v_operation_id is null then
    select operation.operation_id
    into strict v_operation_id
    from private.task_generation_operations as operation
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
        'task_id', v_generation.task_id,
        'task_version', v_task_version,
        'backend', v_generation.backend::text,
        'operation', p_operation_kind::text
      )
    );
  end if;

  return v_operation_id;
end
$function$;

ALTER FUNCTION "private"."enqueue_task_operation"(uuid, private.task_generation_operation_kind) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.enroll_managed_participant (
  p_offering_id uuid,
  p_deadline    timestamp with time zone
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
begin
  perform 1 from public.offerings as offering
  join private.managed_offerings as managed on managed.offering_id = offering.id
  where offering.id = p_offering_id and offering.status = 'published'
    and offering.track_release_id is not null
  for no key update of offering;
  if not found then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;
  if p_deadline is null or not isfinite(p_deadline) or p_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  -- Test the newest reference itself. Missing key material must not cause
  -- fallback to an older key, or leave a membership without usable scoring.
  if private.task_hmac_digest(private.active_task_verifier_pepper(), 'availability') is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;
  insert into public.profiles default values returning id into v_profile_id;
  insert into private.managed_participants (profile_id, offering_id, deadline)
  values (v_profile_id, p_offering_id, p_deadline);
  insert into public.offering_memberships (offering_id, profile_id, role)
  values (p_offering_id, v_profile_id, 'participant');
  perform private.record_offering_membership_event(
    p_offering_id, v_profile_id, null, null, 'participant', 'active', null, 'managed enrollment'
  );
  return v_profile_id;
end
$function$;

ALTER FUNCTION "private"."enroll_managed_participant"(uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.ensure_ingress_ticket (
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
    from private.active_participants as membership
    where membership.profile_id = p_profile_id
  ) or exists (select 1 from private.managed_participants where profile_id = p_profile_id) then
    raise sqlstate 'PT409' using message = 'active_participant_membership_required';
  end if;

  select generated.* into strict v_ticket
  from private.new_ingress_ticket() as generated;
  insert into private.ingress_tickets (
    profile_id, token, token_digest
  ) values (
    p_profile_id, v_ticket.token, v_ticket.token_digest
  )
  on conflict (profile_id) do nothing
  returning generation into v_generation;

  if v_generation is null then
    select ingress_ticket.generation into strict v_generation
    from private.ingress_tickets as ingress_ticket
    where ingress_ticket.profile_id = p_profile_id;
  end if;
  return v_generation;
end
$function$;

ALTER FUNCTION "private"."ensure_ingress_ticket"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.ensure_membership_ingress_ticket()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.role = 'participant' and new.status = 'active'
    and (tg_op = 'INSERT' or old.role is distinct from new.role or old.status is distinct from new.status)
    and not exists (select 1 from private.managed_participants where profile_id = new.profile_id)
  then
    perform private.ensure_ingress_ticket(new.profile_id);
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."ensure_membership_ingress_ticket"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.ensure_task_instance_cleanup (
  p_instance_id   uuid,
  p_delay_seconds integer DEFAULT 0
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_instance private.task_instances%rowtype;
  v_control private.task_instance_control_operations%rowtype;
  v_key private.task_idempotency_key;
begin
  if p_instance_id is null or p_delay_seconds is null or p_delay_seconds < 0 then
    raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_request';
  end if;
  select instance.* into v_instance from private.task_instances as instance
  where instance.instance_id = p_instance_id for update;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
  select control.* into v_control from private.task_instance_control_operations as control
  where control.instance_id = v_instance.instance_id
    and control.instance_incarnation = v_instance.instance_incarnation
    and control.status in ('queued', 'claimed')
  for update;
  if found then
    perform private.emit_task_instance_cleanup(v_control.control_operation_id, p_delay_seconds);
    return v_control.control_operation_id;
  end if;
  v_key := ('cleanup-' || pg_catalog.md5(
    v_instance.instance_id::text || ':' || v_instance.instance_incarnation::text
  ))::private.task_idempotency_key;
  insert into private.task_instance_control_operations (
    generation_id, profile_id, task_id, offering_id, instance_id, instance_incarnation,
    control_kind, status, request_idempotency_key
  ) values (
    v_instance.generation_id, v_instance.profile_id, v_instance.task_id, v_instance.offering_id,
    v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'queued', v_key
  ) returning * into v_control;
  perform private.emit_task_instance_cleanup(v_control.control_operation_id, p_delay_seconds);
  return v_control.control_operation_id;
end
$function$;

ALTER FUNCTION "private"."ensure_task_instance_cleanup"(uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.fail_task_artifact_build (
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
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_reason text;
begin
  perform private.lock_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null or p_reason is null then
    raise sqlstate 'PT400' using message = 'artifact_failure_request_required';
  end if;

  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_artifact_failure_reason';
  end if;

  v_host := private.lock_worker_host('artifact_builder');

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  if v_operation.status = 'failed' then
    select generation.*
    into v_generation
    from private.task_generations as generation
    where generation.generation_id = v_operation.generation_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'task_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_operation_lease_expired';
  end if;

  perform 1
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found or v_generation.slot <> 'pending' or v_generation.status <> 'pending' then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  perform private.require_artifact_build_scope(v_host.worker_host_id, v_generation.generation_id);
  update private.task_generations as generation
  set slot = null,
      status = 'failed',
      failed_at = clock_timestamp(),
      terminal_reason = v_reason
  where generation.generation_id = v_generation.generation_id;

  update private.task_generation_operations as operation
  set status = 'failed',
      failed_at = clock_timestamp(),
      terminal_reason = v_reason
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text;
end
$function$;

ALTER FUNCTION "private"."fail_task_artifact_build"(uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.fail_task_instance_provision (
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
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_instance private.task_instances%rowtype;
  v_reason text;
begin
  perform private.lock_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null or p_instance_id is null
    or p_instance_incarnation is null or p_reason is null
  then raise sqlstate 'PT400' using message = 'instance_provision_failure_required'; end if;
  v_reason := btrim(p_reason);
  if char_length(v_reason) not between 1 and 2000 then
    raise sqlstate 'PT400' using message = 'invalid_instance_failure_reason';
  end if;
  v_host := private.lock_worker_host('instance_worker');
  v_operation := private.lock_task_operation(p_operation_id);
  if not private.instance_worker_serves_generation(v_host.worker_host_id, v_operation.generation_id) then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  if v_operation.operation_kind <> 'provision_instance'
    or not private.holds_worker_lease(v_host, v_operation, p_provision_lease_token)
  then raise sqlstate 'PT409' using message = 'task_operation_lease_conflict'; end if;
  select instance.* into v_instance from private.task_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.operation_id = v_operation.operation_id for update;
  if not found then raise sqlstate 'PT409' using message = 'instance_instance_not_found'; end if;
  select generation.* into v_generation from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id for update;
  -- Its lab ended (schedule_task_instance_cleanup): not a lost lease.
  if v_operation.status = 'cancelled' then
    raise sqlstate 'PT409' using message = 'instance_provision_superseded';
  end if;
  if v_operation.status = 'failed' then
    return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
      v_operation.status::text, v_generation.status::text, v_instance.state::text;
    return;
  end if;
  if v_operation.status <> 'claimed' or v_operation.lease_expires_at <= clock_timestamp()
    or v_instance.state <> 'provisioning'
  then raise sqlstate 'PT409' using message = 'task_operation_not_claimed'; end if;
  update private.task_generations as generation
  set slot = null, status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where generation.generation_id = v_generation.generation_id returning generation.* into v_generation;
  update private.task_generation_operations as operation
  set status = 'failed', failed_at = clock_timestamp(), terminal_reason = v_reason
  where operation.operation_id = v_operation.operation_id returning operation.* into v_operation;
  update private.task_instances as instance
  set state = 'cleanup_pending', failure_reason = v_reason
  where instance.instance_id = v_instance.instance_id returning instance.* into v_instance;
  return query select v_instance.instance_id, v_operation.operation_id, v_operation.generation_id,
    v_operation.status::text, v_generation.status::text, v_instance.state::text;
end
$function$;

ALTER FUNCTION "private"."fail_task_instance_provision"(uuid, uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.get_task_instance_input (
  p_operation_id uuid,
  p_lease_token  uuid
)
  RETURNS TABLE (
    image_ref      text,
    image_digest   text,
    deadline_epoch bigint
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  select work.image_ref, work.image_digest,
    case when participant.profile_id is not null then floor(extract(epoch from instance.expires_at))::bigint end
  into image_ref, image_digest, deadline_epoch
  from private.get_task_work_input(p_operation_id, p_lease_token) as work
  join private.task_instances as instance on instance.generation_id = work.generation_id
  left join private.managed_participants as participant using (profile_id, offering_id)
  where work.image_ref is not null and instance.state = 'provisioning'
    and instance.operation_id = p_operation_id and instance.provision_lease_token = p_lease_token
    and instance.provisioning_deadline_at > clock_timestamp() and instance.expires_at > clock_timestamp();
  if not found then
    raise sqlstate 'PT404' using message = 'task_work_not_found';
  end if;
  if deadline_epoch is not null and image_ref is distinct from 'sha256:' || image_digest then
    raise sqlstate 'PT409' using message = 'invalid_managed_image';
  end if;
  return next;
end
$function$;

ALTER FUNCTION "private"."get_task_instance_input"(uuid, uuid) OWNER TO "ainigma_function_owner";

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

ALTER FUNCTION "private"."get_task_work_input"(uuid, uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.has_offering_role (
  p_offering_id uuid,
  p_roles       private.offering_membership_role[]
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
  if p_offering_id is null or coalesce(cardinality(p_roles), 0) = 0 then
    return false;
  end if;

  v_profile_id := private.current_profile_id();

  return exists (
    select 1
    from public.offering_memberships as membership
    where membership.offering_id = p_offering_id
      and membership.profile_id = v_profile_id
      and membership.status = 'active'
      and membership.role = any (p_roles)
  );
end
$function$;

ALTER FUNCTION "private"."has_offering_role"(uuid, private.offering_membership_role[]) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.heartbeat_ingress_process (
  p_process_generation uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  update private.ingress_hosts h set last_seen_at = clock_timestamp()
  where h.database_login_role = session_user::name and h.status = 'active'
    and h.current_process_generation = p_process_generation;
  if not found then
    if not exists (select from private.ingress_hosts h
      where h.database_login_role = session_user::name and h.status = 'active') then
      raise sqlstate 'PT403' using message = 'ingress_host_not_active';
    end if;
    raise sqlstate 'PT409' using message = 'ingress_process_fenced';
  end if;
end
$function$;

ALTER FUNCTION "private"."heartbeat_ingress_process"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.heartbeat_worker_process (
  p_process_generation uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  update private.worker_hosts h set last_seen_at = clock_timestamp()
  where h.database_login_role = session_user::name and h.status = 'active'
    and h.current_process_generation = p_process_generation;
  if not found then
    if not exists (select from private.worker_hosts h
      where h.database_login_role = session_user::name and h.status = 'active') then
      raise sqlstate 'PT403' using message = 'worker_host_not_active';
    end if;
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
end
$function$;

ALTER FUNCTION "private"."heartbeat_worker_process"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.holds_worker_lease (
  p_host        private.worker_hosts,
  p_leased      private.task_generation_operations,
  p_lease_token uuid
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
RETURN
  (((p_leased).worker_host_id = (p_host).worker_host_id) AND ((p_leased).process_generation = (p_host).current_process_generation) AND ((p_leased).lease_token = p_lease_token));

ALTER FUNCTION "private"."holds_worker_lease"(private.worker_hosts, private.task_generation_operations, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.holds_worker_lease (
  p_host        private.worker_hosts,
  p_leased      private.task_instance_control_operations,
  p_lease_token uuid
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
RETURN
  (((p_leased).worker_host_id = (p_host).worker_host_id) AND ((p_leased).process_generation = (p_host).current_process_generation) AND ((p_leased).lease_token = p_lease_token));

ALTER FUNCTION "private"."holds_worker_lease"(private.worker_hosts, private.task_instance_control_operations, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.ingress_credential_valid (
  p_session_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM private.ingress_sessions session
           WHERE ((session.session_id = ingress_credential_valid.p_session_id) AND
                 CASE
                     WHEN (session.ticket_generation IS NULL) THEN (EXISTS ( SELECT 1
                        FROM private.managed_ingress_grants managed
                       WHERE
                         (((managed.token_digest)::bytea = (session.managed_ticket_digest)::bytea) AND (managed.profile_id = session.profile_id) AND (managed.instance_id =
                         session.instance_id) AND (managed.issuer_id IS
                         NOT NULL) AND (managed.expires_at > clock_timestamp()) AND (session.hard_deadline_at <= managed.expires_at))))
                     ELSE (EXISTS ( SELECT 1
                        FROM private.ingress_tickets ticket
                       WHERE ((ticket.profile_id = session.profile_id) AND ((ticket.generation)::integer = (session.ticket_generation)::integer) AND (ticket.revoked_at IS NULL))))
                 END)))
  AS "exists";
END;

ALTER FUNCTION "private"."ingress_credential_valid"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.initialize_task_ingress_policy()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.publish_task_ingress_policy(new.id, '{}'::jsonb);
  return new;
end
$function$;

ALTER FUNCTION "private"."initialize_task_ingress_policy"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.issue_managed_ingress_ticket (
  p_profile_id uuid,
  p_task_id    uuid,
  p_issuer_id  uuid,
  p_expires_at timestamp with time zone
)
  RETURNS TABLE (
    ticket     text,
    expires_at timestamp with time zone
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_instance_id uuid;
  v_offering_id uuid;
  v_now timestamptz;
  v_ticket record;
begin
  perform private.lock_active_participant(managed.offering_id, managed.profile_id)
  from private.managed_participants as managed where managed.profile_id = p_profile_id;
  select instance.instance_id, instance.offering_id, least(p_expires_at, instance.expires_at, managed.deadline)
  into v_instance_id, v_offering_id, expires_at
  from private.task_instances as instance
  join private.managed_participants as managed using (profile_id, offering_id)
  where instance.profile_id = p_profile_id and instance.task_id = p_task_id
    and instance.state = 'ready'
  for no key update of instance;
  v_now := clock_timestamp();
  if not found or p_issuer_id is null or p_expires_at is null or expires_at <= v_now
    or not private.task_execution_eligible(p_profile_id, p_task_id, v_offering_id, v_now)
  then
    raise sqlstate 'PT404' using message = 'instance_not_available';
  end if;
  delete from private.managed_ingress_grants as managed
  where managed.profile_id = p_profile_id and managed.expires_at <= v_now;
  if (select count(*) from private.managed_ingress_grants
      where profile_id = p_profile_id and issuer_id <> p_issuer_id) >= 16 then
    raise sqlstate 'PT429' using message = 'ingress_grant_limit';
  end if;
  select * into strict v_ticket from private.new_ingress_ticket();
  insert into private.managed_ingress_grants (token_digest, profile_id, instance_id, issuer_id, expires_at)
  values (v_ticket.token_digest, p_profile_id, v_instance_id, p_issuer_id, expires_at)
  on conflict (issuer_id, profile_id) do update
  set token_digest = excluded.token_digest, instance_id = excluded.instance_id, expires_at = excluded.expires_at;
  ticket := v_ticket.token;
  return next;
end
$function$;

ALTER FUNCTION "private"."issue_managed_ingress_ticket"(uuid, uuid, uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.list_ready_task_instances (
  p_process_generation uuid
)
  RETURNS TABLE (
    instance_id          uuid,
    instance_incarnation uuid
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'worker_process_generation_required';
  end if;
  v_host := private.require_worker_host('instance_worker', p_process_generation);
  return query select instance.instance_id, instance.instance_incarnation
    from private.task_instances as instance
    where instance.worker_host_id = v_host.worker_host_id and instance.state = 'ready'
      and private.instance_worker_serves_generation(v_host.worker_host_id, instance.generation_id);
end
$function$;

ALTER FUNCTION "private"."list_ready_task_instances"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_active_participant (
  p_offering_id uuid,
  p_profile_id  uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if not private.lock_participant(p_offering_id, p_profile_id) then
    raise sqlstate 'PT403' using message = 'task_membership_inactive';
  end if;
end
$function$;

ALTER FUNCTION "private"."lock_active_participant"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_ingress_participants (
  p_reports jsonb
)
  RETURNS uuid[]
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_participant record;
  v_sessions uuid[] := array[]::uuid[];
begin
  for v_participant in
    select session.offering_id, session.profile_id,
      array_agg(distinct session.session_id order by session.session_id) as ids
    from pg_catalog.jsonb_to_recordset(p_reports) as report(session_id uuid)
    join private.ingress_sessions as session on session.session_id = report.session_id
    group by session.offering_id, session.profile_id
    order by session.offering_id, session.profile_id
  loop
    perform private.lock_participant(v_participant.offering_id, v_participant.profile_id);
    v_sessions := v_sessions || v_participant.ids;
  end loop;
  return v_sessions;
end
$function$;

ALTER FUNCTION "private"."lock_ingress_participants"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_ingress_route (
  p_ingress_host_id uuid,
  p_worker_host_id  uuid
)
  RETURNS TABLE (
    ingress_caller             boolean,
    ingress_process_generation uuid,
    expected_ingress_peer_uid  bigint,
    worker_caller              boolean,
    worker_process_generation  uuid,
    endpoint_id                uuid,
    endpoint_generation        uuid,
    unix_socket_path           text,
    expected_peer_uid          bigint
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  select host.database_login_role = session_user::name, host.current_process_generation,
    host.expected_peer_uid::bigint
  into ingress_caller, ingress_process_generation, expected_ingress_peer_uid
  from private.ingress_hosts as host
  where host.ingress_host_id = p_ingress_host_id and host.status = 'active'
  for share;

  select host.database_login_role = session_user::name, host.current_process_generation
  into worker_caller, worker_process_generation
  from private.worker_hosts as host
  where host.worker_host_id = p_worker_host_id and host.status = 'active'
    and host.worker_kind = 'instance_worker'
  for share;

  if ingress_process_generation is not null and worker_process_generation is not null then
    select endpoint.endpoint_id, endpoint.endpoint_generation, endpoint.unix_socket_path,
      endpoint.expected_peer_uid::bigint
    into endpoint_id, endpoint_generation, unix_socket_path, expected_peer_uid
    from private.worker_ingress_endpoints as endpoint
    join private.ingress_allowed_worker_endpoints as allowed
      on allowed.endpoint_id = endpoint.endpoint_id and allowed.ingress_host_id = p_ingress_host_id
    where endpoint.worker_host_id = p_worker_host_id
      and endpoint.enabled and endpoint.transport = 'local_unix'
    for share of endpoint, allowed;
  end if;
  return next;
end
$function$;

ALTER FUNCTION "private"."lock_ingress_route"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_offering_key (
  p_track_key    text,
  p_offering_key text
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
  AS $function$
  select pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('offering:' || p_track_key || ':' || p_offering_key, 0)
  );
$function$;

ALTER FUNCTION "private"."lock_offering_key"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_participant (
  p_offering_id uuid,
  p_profile_id  uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_active boolean;
begin
  perform 1 from public.offerings as offering where offering.id = p_offering_id for share;
  select membership.role = 'participant' and membership.status = 'active'
  into v_active
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id and membership.profile_id = p_profile_id
  for no key update;
  return coalesce(v_active, false);
end
$function$;

ALTER FUNCTION "private"."lock_participant"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.lock_task_operation (
  p_operation_id uuid
)
  RETURNS private.task_generation_operations
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operation private.task_generation_operations;
begin
  select operation.* into v_operation
  from private.task_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'task_operation_not_found';
  end if;
  return v_operation;
end
$function$;

ALTER FUNCTION "private"."lock_task_operation"(uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.lock_worker_host (
  p_kind               private.worker_kind,
  p_process_generation uuid                DEFAULT NULL::uuid
)
  RETURNS private.worker_hosts
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare v_host private.worker_hosts;
begin
  perform 1 from private.worker_hosts
  where worker_host_id = private.current_worker_host_id() for share;
  v_host := private.require_worker_host(p_kind, p_process_generation);
  perform 1 from private.worker_task_support
  where worker_host_id = v_host.worker_host_id for share;
  return v_host;
end
$function$;

ALTER FUNCTION "private"."lock_worker_host"(private.worker_kind, uuid) OWNER TO "ainigma_function_owner";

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

ALTER FUNCTION "private"."instance_worker_serves_generation"(uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."managed_track_allowed"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.new_ingress_ticket()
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

ALTER FUNCTION "private"."new_ingress_ticket"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.normalize_task_answer (
  p_normalizer private.task_normalizer,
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

ALTER FUNCTION "private"."normalize_task_answer"(private.task_normalizer, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.parse_task_stage_input (
  p_value jsonb
)
  RETURNS private.task_stage_input
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare v_part private.task_stage_input;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"stage_key":"string","stage_type":"string","weight":"number","is_required":"boolean"}',
    '{"scoring_mode":"string","normalizer":"string","verifier_kind":"string","max_answer_bytes":"number","shared_answer":"string","pepper_id":"string","allow_generated_answer_reuse":"boolean"}')
    or not private.jsonb_is_nonnegative_integer(p_value->'weight')
    or (
      p_value ? 'max_answer_bytes'
      and p_value->'max_answer_bytes' <> 'null'::jsonb
      and not private.jsonb_is_nonnegative_integer(p_value->'max_answer_bytes')
    ) then
    raise sqlstate 'PT400' using message = 'invalid_task_stage_input';
  end if;

  begin
    v_part := jsonb_populate_record(null::private.task_stage_input, p_value);
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_task_stage_input';
  end;
  v_part.scoring_mode := coalesce(v_part.scoring_mode, 'automatic');
  v_part.allow_generated_answer_reuse := coalesce(v_part.allow_generated_answer_reuse, false);
  if not private.valid_task_stage_contract(v_part.stage_type, v_part.weight,
    v_part.normalizer, v_part.verifier_kind, v_part.max_answer_bytes, v_part.scoring_mode)
    or (v_part.allow_generated_answer_reuse and (
      v_part.stage_type <> 'generated_answer'
      or v_part.scoring_mode <> 'automatic'
      or v_part.verifier_kind is distinct from 'generated'))
    or (v_part.scoring_mode = 'automatic' and v_part.verifier_kind = 'shared'
      and (v_part.shared_answer is null or v_part.pepper_id is null))
    or ((v_part.scoring_mode <> 'automatic' or v_part.verifier_kind is distinct from 'shared')
      and (v_part.shared_answer is not null or v_part.pepper_id is not null)) then
    raise sqlstate 'PT400' using message = 'invalid_task_stage_input';
  end if;
  return v_part;
end
$function$;

ALTER FUNCTION "private"."parse_task_stage_input"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.pin_managed_offering (
  p_offering_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform 1 from public.offerings as offering where offering.id = p_offering_id
    and offering.track_release_id is null and offering.status <> 'archived'
  for no key update;
  if not found then
    if exists (select 1 from private.managed_offerings where offering_id = p_offering_id) then
      return;
    end if;
    raise sqlstate 'PT409' using message = 'empty_offering_required';
  end if;
  insert into private.managed_offerings (offering_id) values (p_offering_id)
  on conflict do nothing;
end
$function$;

ALTER FUNCTION "private"."pin_managed_offering"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.provision_live_offering (
  p_offering_key       text,
  p_track_key          text,
  p_code               text,
  p_owner_auth_user_id uuid,
  p_starts_at          timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_ends_at            timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_external_url       text                     DEFAULT NULL::text,
  p_status             private.offering_status  DEFAULT 'published'::private.offering_status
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

  -- Serialize retries for one track and offering pair before checking and inserting the row.
  perform private.lock_offering_key(p_track_key, p_offering_key);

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
    external_url
  )
  values (
    p_offering_key,
    p_track_key,
    null,
    p_code,
    p_status,
    p_starts_at,
    p_ends_at,
    p_external_url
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

ALTER FUNCTION "private"."provision_live_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
  WITH time zone, text, private.offering_status) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_offering_tasks (
  p_offering_route_key text,
  p_tasks              jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering_id uuid;
  v_track_key text;
  v_release_id uuid;
  v_item jsonb;
  v_task_key private.task_key;
  v_category_key private.category_key;
  v_deadline timestamptz;
  v_group_id uuid;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing private.tasks%rowtype;
  v_ingress_policy jsonb;
  v_inserted integer := 0;
begin
  if p_offering_route_key is null or p_tasks is null
    or pg_catalog.jsonb_typeof(p_tasks) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_task_publication';
  end if;

  select offering.id,
         offering.track_key,
         offering.track_release_id
  into v_offering_id,
       v_track_key,
       v_release_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key
  for no key update;

  if v_offering_id is null then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  if v_release_id is null then
    raise sqlstate 'PT409' using message = 'offering_release_required_for_tasks';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_tasks) as item(value)
  loop
    if v_item->>'task_key' is null or v_item->>'category_key' is null then
      raise sqlstate 'PT400' using message = 'invalid_task_publication';
    end if;

    v_task_key := (v_item->>'task_key')::private.task_key;
    v_category_key := (v_item->>'category_key')::private.category_key;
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
    from private.categories as group_row
    where group_row.offering_id = v_offering_id
      and group_row.category_key = v_category_key
    for update;

    if v_group_id is null then
      insert into private.categories (
        offering_id,
        category_key,
        submission_deadline
      )
      values (v_offering_id, v_category_key, v_deadline)
      returning id into v_group_id;
    end if;
    -- Publication initializes new groups only. Existing deadlines belong to
    -- the audited staff API, so release retries cannot undo their extensions.

    select release_task.task_definition_id,
           release_task.task_version_id
    into v_definition_id,
         v_version_id
    from private.track_release_tasks as release_task
    where release_task.track_release_id = v_release_id
      and release_task.track_key = v_track_key
      and release_task.task_key = v_task_key;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'task_not_published_in_release';
    end if;

    insert into private.tasks (
      offering_id,
      track_key,
      track_release_id,
      task_definition_id,
      task_version_id,
      task_key,
      category_id
    )
    values (
      v_offering_id,
      v_track_key,
      v_release_id,
      v_definition_id,
      v_version_id,
      v_task_key,
      v_group_id
    )
    on conflict (offering_id, task_key) do nothing
    returning * into v_existing;

    if v_existing.id is null then
      select task.*
      into strict v_existing
      from private.tasks as task
      where task.offering_id = v_offering_id
        and task.task_key = v_task_key
      for update;

      if v_existing.task_definition_id <> v_definition_id
        or v_existing.category_id <> v_group_id
      then
        raise sqlstate 'PT409' using message = 'task_publication_conflict';
      end if;

      update private.tasks
      set track_release_id = v_release_id,
          task_version_id = v_version_id
      where id = v_existing.id
        and (track_release_id <> v_release_id
          or task_version_id <> v_version_id);
    else
      v_inserted := v_inserted + 1;
    end if;

    perform private.publish_task_ingress_policy(
      v_existing.id,
      v_ingress_policy
    );
  end loop;

  return v_inserted;
end
$function$;

ALTER FUNCTION "private"."publish_offering_tasks"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_task_ingress_policy (
  p_task_id  uuid,
  p_override jsonb DEFAULT '{}'::jsonb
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
  v_rate_limit_enabled boolean := true;
  v_max_concurrent integer := 8;
  v_refill_tokens integer := 60;
  v_refill_period integer := 60;
  v_bucket_capacity integer := 60;
  v_hour_limit integer := 1000;
  v_duration integer := 300;
  v_idle integer := 120;
  v_input bigint := 1048576;
  v_output bigint := 8388608;
  v_cooldown_initial integer := 5;
  v_cooldown_second integer := 15;
  v_cooldown_max integer := 60;
  v_strike_decay integer := 300;
begin
  if p_task_id is null
    or not private.jsonb_matches_object_shape(
      v_override,
      '{}'::jsonb,
      '{"enabled":"boolean","rate_limit_enabled":"boolean","max_concurrent_sessions":"number","refill_tokens":"number","refill_period_seconds":"number","bucket_capacity":"number","rolling_hour_limit":"number","session_duration_seconds":"number","idle_timeout_seconds":"number","max_input_bytes":"number","max_output_bytes":"number","cooldown_initial_seconds":"number","cooldown_second_seconds":"number","cooldown_max_seconds":"number","strike_decay_seconds":"number"}'::jsonb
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
    v_rate_limit_enabled := coalesce((v_override->>'rate_limit_enabled')::boolean, v_rate_limit_enabled);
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

  -- A policy is offering configuration: publishing it waits for, and then
  -- excludes, the offering's admissions and renewals.
  perform 1
  from public.offerings as offering
  join private.tasks as task on task.offering_id = offering.id
  where task.id = p_task_id
  for no key update of offering;
  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  select policy.revision::integer into v_revision
  from private.task_ingress_policies as policy
  where policy.task_id = p_task_id
    and policy.enabled = v_enabled
    and policy.rate_limit_enabled = v_rate_limit_enabled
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
    from private.task_ingress_policies as policy
    where policy.task_id = p_task_id;
    insert into private.task_ingress_policies (
      task_id, revision, enabled, rate_limit_enabled, max_concurrent_sessions,
      refill_tokens, refill_period_seconds, bucket_capacity, rolling_hour_limit,
      session_duration_seconds, idle_timeout_seconds, max_input_bytes, max_output_bytes,
      cooldown_initial_seconds, cooldown_second_seconds, cooldown_max_seconds,
      strike_decay_seconds
    ) values (
      p_task_id, v_revision, v_enabled, v_rate_limit_enabled, v_max_concurrent,
      v_refill_tokens, v_refill_period, v_bucket_capacity, v_hour_limit,
      v_duration, v_idle, v_input, v_output,
      v_cooldown_initial, v_cooldown_second, v_cooldown_max, v_strike_decay
    );
  end if;

  update private.tasks as task
  set ingress_policy_revision = v_revision
  where task.id = p_task_id
    and task.ingress_policy_revision is distinct from v_revision;
  return v_revision;
end
$function$;

ALTER FUNCTION "private"."publish_task_ingress_policy"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_task_release (
  p_offering_route_key  text,
  p_release_id          uuid,
  p_tasks               jsonb,
  p_expected_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering public.offerings%rowtype;
  v_item jsonb;
  v_part_json jsonb;
  v_part private.task_stage_input;
  v_points private.exact_fraction_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.task_capability[];
  v_mapping jsonb := '[]'::jsonb;
  v_offering_tasks jsonb := '[]'::jsonb;
  v_count integer;
begin
  if p_tasks is null or jsonb_typeof(p_tasks) <> 'array'
    or p_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_task_publication';
  end if;
  if jsonb_array_length(p_tasks) = 0 then
    raise sqlstate 'PT400' using message = 'empty_task_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_tasks) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"task_key":"string","task_version":"string","backend":"string","category_key":"string","points":"object","stages":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string","ingress_policy":"object","service":"object"}'))
    or (select count(*) <> count(distinct value->>'task_key') from jsonb_array_elements(p_tasks)) then
    raise sqlstate 'PT400' using message = 'invalid_task_publication';
  end if;
  select * into v_offering from public.offerings where route_key = p_offering_route_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'offering_not_found'; end if;
  if v_offering.status = 'archived' then
    raise sqlstate 'PT409' using message = 'offering_archived';
  end if;
  if v_offering.track_release_id is distinct from p_expected_release_id
    and v_offering.track_release_id is distinct from p_release_id then
    raise sqlstate 'PT409' using message = 'track_release_changed';
  end if;
  if not exists (select 1 from private.track_releases
    where id = p_release_id and track_key = v_offering.track_key) then
    raise sqlstate 'PT404' using message = 'track_release_not_found';
  end if;
  -- Match the lower-level release publisher's lock order before registering
  -- stages. Sort natural keys so multi-task publications also agree.
  perform pg_advisory_xact_lock(hashtextextended('task-release:' || p_release_id::text, 0));
  for v_item in select value from jsonb_array_elements(p_tasks) order by value->>'task_key'
  loop
    v_definition_id := private.register_task_definition(v_offering.track_key, v_item->>'task_key');
    v_points := private.parse_exact_fraction_input(v_item->'points');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_task_publication';
    end if;
    select coalesce(array_agg(value::private.task_capability), '{}'::private.task_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_task_version(v_definition_id, v_item->>'task_version',
      (v_item->>'backend')::private.task_backend, v_points.numerator,
      v_points.denominator, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'stages') as part(value)
      group by value->>'stage_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_task_stage';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'stages') order by value->>'stage_key'
    loop
      v_part := private.parse_task_stage_input(v_part_json);
      if v_item->>'backend' = 'static'
        and v_part.scoring_mode = 'automatic'
        and v_part.verifier_kind = 'generated'
      then
        raise sqlstate 'PT400' using message = 'static_task_requires_shared_verifier';
      end if;
      perform private.register_task_version_stage(v_version_id, v_part.stage_key,
        v_part.stage_type, v_part.weight, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes, v_part.scoring_mode,
        v_part.allow_generated_answer_reuse);
      if v_part.scoring_mode = 'automatic' and v_part.verifier_kind = 'shared' then
        perform private.register_shared_task_verifier(v_version_id, v_part.stage_key,
          v_part.shared_answer, v_part.pepper_id);
      end if;
    end loop;
    if (select count(*) from private.task_version_stages where task_version_id = v_version_id)
      <> jsonb_array_length(v_item->'stages') then
      raise sqlstate 'PT409' using message = 'task_stage_set_mismatch';
    end if;
    v_mapping := v_mapping || (jsonb_build_object('task_key', v_item->>'task_key',
      'task_version', v_item->>'task_version') || case when v_item ? 'service'
        then jsonb_build_object('service', v_item->'service') else '{}'::jsonb end);
    v_offering_tasks := v_offering_tasks || jsonb_build_object('task_key', v_item->>'task_key',
      'category_key', v_item->>'category_key', 'submission_deadline', v_item->>'submission_deadline',
      'ingress_policy', coalesce(nullif(v_item->'ingress_policy', 'null'::jsonb), '{}'::jsonb));
  end loop;
  perform private.publish_track_release_tasks(p_release_id, v_mapping);
  if (select count(*) from private.track_release_tasks where track_release_id = p_release_id)
    <> jsonb_array_length(p_tasks) then
    raise sqlstate 'PT409' using message = 'release_task_set_mismatch';
  end if;
  update public.offerings set track_release_id = p_release_id
  where id = v_offering.id and track_release_id is distinct from p_release_id;
  v_count := private.publish_offering_tasks(p_offering_route_key, v_offering_tasks);
  return v_count;
end
$function$;

ALTER FUNCTION "private"."publish_task_release"(text, uuid, jsonb, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_track_release_tasks (
  p_track_release_id uuid,
  p_tasks            jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_track_key text;
  v_item jsonb;
  v_task_key private.task_key;
  v_task_version private.task_semver;
  v_definition_id uuid;
  v_version_id uuid;
  v_points_numerator integer;
  v_total_weight bigint;
  v_inserted integer := 0;
  v_already_published boolean;
begin
  if p_track_release_id is null or p_tasks is null
    or pg_catalog.jsonb_typeof(p_tasks) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_release_task_publication';
  end if;

  -- One atomic mapping set per release; identical/subset retries are safe.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-release:' || p_track_release_id::text, 0
  ));
  select exists (
    select 1 from private.track_release_tasks
    where track_release_id = p_track_release_id
  ) into v_already_published;

  select release.track_key
  into v_track_key
  from private.track_releases as release
  where release.id = p_track_release_id;

  if v_track_key is null then
    raise sqlstate 'PT404' using message = 'track_release_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_tasks) as item(value)
    order by value->>'task_key'
  loop
    if not private.jsonb_matches_object_shape(v_item,
      '{"task_key":"string","task_version":"string"}', '{"service":"object"}') then
      raise sqlstate 'PT400' using message = 'invalid_release_task_publication';
    end if;

    v_task_key := (v_item->>'task_key')::private.task_key;
    v_task_version := (v_item->>'task_version')::private.task_semver;

    select definition.id
    into v_definition_id
    from private.task_definitions as definition
    where definition.track_key = v_track_key
      and definition.task_key = v_task_key;

    select version.id, version.points_numerator
    into v_version_id, v_points_numerator
    from private.task_versions as version
    where version.task_definition_id = v_definition_id
      and version.task_version = v_task_version;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'task_version_not_registered';
    end if;

    select coalesce(sum(stage.weight), 0)
    into v_total_weight
    from private.task_version_stages as stage
    where stage.task_version_id = v_version_id;

    if v_points_numerator > 0 and v_total_weight = 0 then
      raise sqlstate 'PT400' using message = 'invalid_task_weight_total';
    end if;

    if v_already_published and not exists (
      select 1 from private.track_release_tasks
      where track_release_id = p_track_release_id
        and task_key = v_task_key
    ) then
      raise sqlstate 'PT409' using message = 'release_task_set_published';
    end if;

    insert into private.track_release_tasks (
      track_release_id,
      track_key,
      task_definition_id,
      task_version_id,
      task_key,
      service
    )
    values (
      p_track_release_id,
      v_track_key,
      v_definition_id,
      v_version_id,
      v_task_key,
      v_item->'service'
    )
    on conflict (track_release_id, task_key) do nothing;

    if found then
      v_inserted := v_inserted + 1;
    elsif not exists (
      select 1
      from private.track_release_tasks as release_task
      where release_task.track_release_id = p_track_release_id
        and release_task.task_key = v_task_key
        and release_task.task_version_id = v_version_id
        and release_task.service is not distinct from v_item->'service'
    ) then
      raise sqlstate 'PT409' using message = 'release_task_mapping_conflict';
    end if;
  end loop;

  return v_inserted;
end
$function$;

ALTER FUNCTION "private"."publish_track_release_tasks"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.purge_task_submission_answers (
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
    from private.task_submission_answers as answer
    join private.task_submissions as submission
      on submission.submission_id = answer.submission_id
    left join lateral (
      select event_row.created_at
      from private.task_score_events as event_row
      where event_row.event_kind = 'review'
        and event_row.source_submission_id = submission.submission_id
      order by event_row.score_event_id desc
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
  delete from private.task_submission_answers as answer
  using candidates
  where answer.submission_id = candidates.submission_id;

  get diagnostics v_deleted = row_count;
  return v_deleted;
end
$function$;

ALTER FUNCTION "private"."purge_task_submission_answers"(integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_activity (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_events jsonb;
begin
  perform private.range_run_release(private.range_operator(p_credential), p_body);
  select jsonb_agg(jsonb_build_object(
    'occurred_at', occurred_at,
    'action', case action when 'operator_start' then 'start' when 'operator_cancelled' then 'cancelled'
      when 'issue_target' then 'issue_ingress_ticket' else action end,
    'actor', case action when 'operator_start' then 'operator' when 'operator_cancelled' then 'operator' when 'expired' then 'system' else 'agent' end
  ) order by occurred_at desc, event_id desc) into v_events
  from (
    select occurred_at, event_id, action from private.range_audit
    where resource_id = (p_body->>'run_id')::uuid
      and action in ('operator_start', 'start', 'target', 'issue_target', 'issue_ingress_ticket', 'submit', 'snapshot',
                     'completed', 'cancelled', 'operator_cancelled', 'expired')
    order by occurred_at desc, event_id desc limit 50
  ) recent;
  return jsonb_build_object('events', coalesce(v_events, '[]'::jsonb));
end
$function$;

ALTER FUNCTION "private"."range_activity"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_activity_events (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_run uuid := (p_body->>'run_id')::uuid;
  v_after bigint;
  v_before bigint;
  v_page jsonb;
  v_cursor bigint;
begin
  if p_body ? 'after' and (
    jsonb_typeof(p_body->'after') <> 'number'
    or not private.range_trace_count(p_body->'after')) then
    raise sqlstate 'PT400' using message = 'invalid_activity_query';
  end if;
  if p_body ? 'before' and (
    jsonb_typeof(p_body->'before') <> 'number'
    or not private.range_trace_count(p_body->'before')) then
    raise sqlstate 'PT400' using message = 'invalid_activity_query';
  end if;
  if p_body ? 'after' and p_body ? 'before' then
    raise sqlstate 'PT400' using message = 'invalid_activity_query';
  end if;
  v_after := (p_body->>'after')::bigint;
  v_before := (p_body->>'before')::bigint;
  perform private.range_run_release(v_operator, p_body - 'after' - 'before');
  if v_before is not null then
    with page as (
      select e.sequence, e.payload from private.range_activity_events e
      where e.run_id = v_run and e.sequence < v_before
      order by e.sequence desc limit 100
    )
    select coalesce(jsonb_agg(p.payload order by p.sequence), '[]'::jsonb), min(p.sequence)
    into v_page, v_cursor from page p;
    if v_cursor is not null and exists (
      select 1 from private.range_activity_events e
      where e.run_id = v_run and e.sequence < v_cursor
    ) then
      return jsonb_build_object('events', v_page, 'next_after', null,
        'next_before', v_cursor);
    end if;
    return jsonb_build_object('events', v_page, 'next_after', null);
  end if;
  v_after := coalesce(v_after, 0);
  with page as (
    select e.sequence, e.payload from private.range_activity_events e
    where e.run_id = v_run and e.sequence > v_after
    order by e.sequence limit 100
  )
  select coalesce(jsonb_agg(p.payload order by p.sequence), '[]'::jsonb), max(p.sequence)
  into v_page, v_after from page p;
  return jsonb_build_object('events', v_page, 'next_after', v_after);
end
$function$;

ALTER FUNCTION "private"."range_activity_events"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_agent (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent_id uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"name":"string"}', '{"runner":"object"}')
    or char_length(p_body->>'name') not between 1 and 64 or p_body->>'name' <> btrim(p_body->>'name')
    or p_body->>'name' ~ '[[:cntrl:]]'
  then raise sqlstate 'PT400' using message = 'invalid_agent'; end if;
  insert into private.range_agents (name, track_key) values (p_body->>'name', v_operator.track_key)
  on conflict do nothing returning agent_id into v_agent_id;
  if not found then raise sqlstate 'PT409' using message = 'name_taken'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('agent', v_operator.user_id, v_agent_id);
  if p_body ? 'runner' then
    perform private.range_save_agent_runner(p_credential,
      jsonb_build_object('agent_id', v_agent_id, 'runner', p_body->'runner'));
  end if;
  return jsonb_build_object('agent_id', v_agent_id);
end
$function$;

ALTER FUNCTION "private"."range_agent"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_agent_detail (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent private.range_agents;
  v_after uuid := (p_body->>'after')::uuid;
  v_created timestamptz;
  v_next uuid;
  v_keys jsonb;
  v_runs jsonb;
begin
  select * into v_agent from private.range_agents
  where agent_id = (p_body->>'agent_id')::uuid and track_key = v_operator.track_key
  for share;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if v_after is not null then
    select created_at into v_created from private.range_keys
    where key_id = v_after and agent_id = v_agent.agent_id;
    if not found then raise sqlstate 'PT404' using message = 'key_not_found'; end if;
  end if;
  select coalesce(jsonb_agg(page order by page.created_at desc nulls last, page.key_id desc),
    '[]'::jsonb) into v_keys
  from (
    select k.key_id, k.name, k.created_at, k.last_used_at, k.expires_at, k.revoked_at,
      case when k.revoked_at is not null then 'revoked'
           when k.expires_at <= statement_timestamp() then 'expired'
           else 'active' end as status
    from private.range_keys k
    where k.agent_id = v_agent.agent_id and (
      v_after is null or (coalesce(k.created_at, '-infinity'::timestamptz), k.key_id)
        < (coalesce(v_created, '-infinity'::timestamptz), v_after)
    )
    order by k.created_at desc nulls last, k.key_id desc limit 51
  ) page;
  if jsonb_array_length(v_keys) > 50 then
    v_next := (v_keys->49->>'key_id')::uuid;
    v_keys := v_keys - 50;
  end if;

  -- Catalog authority alone is insufficient to disclose run history.
  select coalesce(jsonb_agg(recent order by recent.started_at desc, recent.run_id desc), '[]'::jsonb)
  into v_runs
  from (
    select u.run_id, u.release_id, u.started_at, private.range_run_status(u) as status
    from private.range_runs u
    join private.range_releases r using (release_id)
    join public.offering_memberships m using (offering_id)
    join private.auth_user_links l on l.profile_id = m.profile_id
    where u.agent_id = v_agent.agent_id and l.auth_user_id = v_operator.user_id
      and m.status = 'active' and m.role in ('owner', 'staff')
    order by u.started_at desc, u.run_id desc limit 20
  ) recent;
  return jsonb_build_object('agent', private.range_agent_summary(v_agent, v_operator.user_id),
    'keys', v_keys, 'next_after', v_next, 'runs', v_runs);
end
$function$;

ALTER FUNCTION "private"."range_agent_detail"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_agent_summary (
  p_agent   private.range_agents,
  p_user_id uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (jsonb_build_object('agent_id', (p_agent).agent_id, 'name', (p_agent).name, 'enabled', (p_agent).enabled) || COALESCE(( SELECT jsonb_build_object('runner', r.runner,
   'runner_revision', r.revision) AS jsonb_build_object
            FROM private.range_agent_runners r
           WHERE ((r.agent_id = (range_agent_summary.p_agent).agent_id) AND (r.user_id = range_agent_summary.p_user_id))), '{}'::jsonb));
END;

ALTER FUNCTION "private"."range_agent_summary"(private.range_agents, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_assign_trial (
  p_trial   private.range_evaluation_trials,
  p_key_id  uuid,
  p_request uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_assigned jsonb;
begin
  update private.range_evaluation_trials
    set run_id = p_trial.run_id, claim_id = p_request, claim_key_id = p_key_id
  where trial_id = p_trial.trial_id and run_id is null;
  if not found then raise exception 'trial already assigned'; end if;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('start', p_key_id, p_trial.run_id);
  v_assigned := private.range_live_trial(p_trial.agent_id, p_trial.run_id);
  if v_assigned is null then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  return v_assigned;
end
$function$;

ALTER FUNCTION "private"."range_assign_trial"(private.range_evaluation_trials, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_begin_run (
  p_agent_id        uuid,
  p_release         private.range_releases,
  p_manifest        private.range_manifests,
  p_body            jsonb,
  p_timeout_seconds integer                 DEFAULT NULL::integer
)
  RETURNS private.range_runs
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_run private.range_runs;
  v_blocker text;
begin
  if not private.range_agent_has_capacity(p_agent_id)
  then raise sqlstate 'PT429' using message = 'active_run_limit'; end if;
  if p_body->>'task_id' is null and (p_body ? 'task_id' or p_manifest.task->1 is not null) then
    raise sqlstate 'PT400' using message = 'task_required';
  end if;
  v_run.task_id := coalesce((p_body->>'task_id')::uuid, p_release.task_id);
  v_blocker := private.range_task_blocker(p_release.release_id, v_run.task_id);
  if v_blocker is not null then
    case v_blocker
      when 'task_not_found', 'offering_not_found' then raise sqlstate 'PT404' using message = v_blocker;
      when 'builder_registration_required' then raise sqlstate 'PT409' using message = v_blocker;
      when 'range_workers_unavailable' then raise sqlstate 'PT503' using message = v_blocker;
    end case;
  end if;
  v_run.started_at := clock_timestamp();
  v_run.deadline_at := v_run.started_at
    + make_interval(secs => least(p_manifest.duration_seconds, p_timeout_seconds));
  v_run.profile_id := private.enroll_managed_participant(p_release.offering_id, v_run.deadline_at);
  insert into private.range_runs (release_id, task_id, agent_id, profile_id, started_at, deadline_at)
  values (p_release.release_id, v_run.task_id, p_agent_id, v_run.profile_id, v_run.started_at, v_run.deadline_at)
  returning run_id into v_run.run_id;
  return v_run;
end
$function$;

ALTER FUNCTION "private"."range_begin_run"(uuid, private.range_releases, private.range_manifests, jsonb, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_builder_history (
  p_process_generation uuid,
  p_after              uuid
)
  RETURNS TABLE (
    release_id      uuid,
    track_key       text,
    source_revision text,
    manifest_digest text,
    task_digests    jsonb
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'worker_process_generation_required';
  end if;
  v_host := private.require_worker_host('artifact_builder', p_process_generation);
  return query
    select src.* from private.range_builder_git_sources src
    where (p_after is null or src.release_id > p_after)
      and not private.worker_builds_release(v_host.worker_host_id, src.release_id)
    order by src.release_id limit 8;
end
$function$;

ALTER FUNCTION "private"."range_builder_history"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_cancel (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_release uuid := private.range_run_release(v_operator, p_body);
  v_run private.range_runs;
begin
  select * into strict v_run from private.range_runs
  where run_id = (p_body->>'run_id')::uuid and release_id = v_release for update;
  if v_run.status = 'running' and clock_timestamp() < v_run.deadline_at then
    perform private.range_finish(v_run, 'operator_cancelled', v_operator.user_id);
  elsif v_run.status <> 'cancelled' then
    raise sqlstate 'PT409' using message = 'run_closed';
  end if;
  return jsonb_build_object('run_id', v_run.run_id, 'status', 'cancelled');
end
$function$;

ALTER FUNCTION "private"."range_cancel"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_challenges (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_result jsonb;
begin
  if p_body is distinct from '{}'::jsonb and (
    p_body is null or not private.jsonb_matches_object_shape(p_body, '{"after":"string"}')
    or not private.valid_sha256_hex(p_body->>'after')
  ) then
    raise sqlstate 'PT400' using message = 'invalid_catalog_request';
  end if;
  with available as (
    select m.* from private.range_manifests m
    where m.digest > coalesce(p_body->>'after', '')
      and private.managed_track_allowed(v_operator.track_key, m.track_key)
      and private.range_manifest_registered(m.digest, m.track_key)
    order by m.digest limit 65
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'track_key', m.track_key,
    'manifest_digest', m.digest, 'source_revision', m.source_revision, 'duration_seconds', m.duration_seconds,
    'tasks', (select jsonb_agg(jsonb_build_object('key', value->>'task_key',
        'version', value->>'task_version', 'points', value#>'{points,numerator}', 'alias', value->>'alias')
        order by ordinality)
      from jsonb_array_elements(m.task) with ordinality)) order by m.digest), '[]'::jsonb)
  into v_result from available m;
  if jsonb_array_length(v_result) > 64 then
    return jsonb_build_object('manifests', v_result - 64, 'next_after', v_result->63->>'manifest_digest');
  end if;
  return jsonb_build_object('manifests', v_result);
end
$function$;

ALTER FUNCTION "private"."range_challenges"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_change_entitlement()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  new.entitlement_version := old.entitlement_version + 1;
  new.entitlement_changed_at := clock_timestamp();
  return new;
end
$function$;

ALTER FUNCTION "private"."range_change_entitlement"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_compatible_list (
  p_owner uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.range_require_provider_owner(p_owner);
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'profile', profile, 'name', name, 'base_url', base_url, 'revision', revision,
      'models', models, 'efforts', efforts
    ) || jsonb_strip_nulls(jsonb_build_object(
      'connection', nullif(connection, '{}'::jsonb),
      'header_names', nullif(header_names, '[]'::jsonb),
      'model_defaults', nullif(model_defaults, '{}'::jsonb)
    )) order by profile), '[]'::jsonb)
    from private.range_compatible_endpoints
    where user_id = p_owner and database_login_role = session_user and revision is not null
  );
end
$function$;

ALTER FUNCTION "private"."range_compatible_list"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_compatible_remove (
  p_owner             uuid,
  p_profile           text,
  p_expected_revision uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_previous text;
begin
  perform pg_advisory_xact_lock(hashtextextended('range-compatible:' || p_owner, 0));
  v_previous := private.range_provider_read(p_owner, 'compatible-' || p_profile);
  if not exists (
    select from private.range_compatible_endpoints where user_id = p_owner
      and database_login_role = session_user and profile = p_profile and revision = p_expected_revision
  ) then return false; end if;
  if v_previous is null then raise no_data_found using message = 'range_provider_secret_missing'; end if;

  -- Keep the Vault reference but erase the old credential. This marker cannot
  -- authorize even an unauthenticated provider if a reader races removal.
  if not private.range_provider_store(p_owner, 'compatible-' || p_profile, '{"removed":true}', v_previous)
  then return false; end if;
  update private.range_compatible_endpoints set revision = null, name = null, models = null, efforts = null,
    connection = default, header_names = default, model_defaults = default
  where user_id = p_owner and profile = p_profile;
  return true;
end
$function$;

ALTER FUNCTION "private"."range_compatible_remove"(uuid, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_compatible_save (
  p_owner             uuid,
  p_body              jsonb,
  p_secret            text,
  p_expected_revision uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile text := p_body->>'profile';
  v_base text := p_body->>'base_url';
  v_efforts jsonb := coalesce(p_body->'efforts', '{}');
  v_connection jsonb := coalesce(p_body->'connection', '{}');
  v_header_names jsonb := coalesce(p_body->'header_names', '[]');
  v_model_defaults jsonb := coalesce(p_body->'model_defaults', '{}');
  v_model_pattern constant text := '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$';
  v_header_pattern constant text := '^[a-z0-9][a-z0-9-]{0,63}$';
  v_entry private.range_compatible_endpoints;
  v_previous text;
  v_credential jsonb;
  v_headers jsonb;
  v_active integer;
  v_total integer;
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"profile":"string","base_url":"string","name":"string","models":"array"}',
      '{"efforts":"object","connection":"object","header_names":"array","model_defaults":"object"}')
    or octet_length(p_body::text) > 524288
    or jsonb_typeof(v_efforts) <> 'object'
    or jsonb_typeof(v_model_defaults) <> 'object'
    or not private.jsonb_matches_object_shape(v_connection, '{}', '{"org_id":"string","project_id":"string"}')
    or (v_connection->>'org_id') collate "C" !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
    or (v_connection->>'project_id') collate "C" !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
    or not private.range_compatible_tokens(v_header_names, 16, v_header_pattern)
    or octet_length(v_base) > 512
    or v_base collate "C" !~ '^https?://([a-z0-9._-]+|\[[a-f0-9:]+\])(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$'
    or (p_body->>'name') collate "C" !~ '^[A-Za-z0-9+._()-]([A-Za-z0-9 +._()-]{0,126}[A-Za-z0-9+._()-])?$'
  then raise invalid_parameter_value using message = 'invalid_range_endpoint'; end if;

  if not private.range_compatible_tokens(p_body->'models', 256, v_model_pattern)
    or (select count(*) from jsonb_object_keys(v_efforts)) > 256
    or (select count(*) from jsonb_object_keys(v_model_defaults)) > 256
    or exists (
      select from jsonb_each(v_efforts) where key collate "C" !~ v_model_pattern
        or not private.range_compatible_tokens(value, 16, '^[a-z0-9][a-z0-9_-]{0,31}$')
    )
    or exists (
      select from jsonb_each(v_model_defaults)
      where key collate "C" !~ v_model_pattern or jsonb_typeof(value) <> 'object'
    )
  then raise invalid_parameter_value using message = 'invalid_range_endpoint'; end if;

  -- Never let a malformed secret appear in a cast error or in endpoint data.
  if p_secret is not null then
    if octet_length(p_secret) > 16384 or not pg_input_is_valid(p_secret, 'jsonb') then
      raise invalid_parameter_value using message = 'invalid_range_endpoint_credential';
    end if;
    v_credential := p_secret::jsonb;
    v_headers := coalesce(v_credential->'headers', '{}');
    if not private.jsonb_matches_object_shape(v_credential, '{"base_url":"string"}',
        '{"api_key":"string","headers":"object"}')
      or not v_credential ? 'api_key'
      or jsonb_typeof(v_headers) <> 'object'
      or (v_credential->>'base_url') collate "C" <> v_base
      or octet_length(v_credential->>'api_key') not between 1 and 4096
      or (v_credential->>'api_key') collate "C" ~ '[^!-~]'
    then raise invalid_parameter_value using message = 'invalid_range_endpoint_credential'; end if;

    if v_header_names is distinct from (
      select coalesce(jsonb_agg(key order by key collate "C"), '[]'::jsonb) from jsonb_object_keys(v_headers) key
    ) or exists (
      select from jsonb_each(v_headers)
      where jsonb_typeof(value) <> 'string' or octet_length(value#>>'{}') not between 1 and 2048
        or (value#>>'{}') collate "C" ~ '[^ -~]'
    ) then raise invalid_parameter_value using message = 'invalid_range_endpoint_credential'; end if;
  end if;

  -- Serialize the quota and initial profile binding across all of this owner's
  -- logins. The Vault writer also serializes first use of a database login.
  perform pg_advisory_xact_lock(hashtextextended('range-compatible:' || p_owner, 0));
  v_previous := private.range_provider_read(p_owner, 'compatible-' || v_profile);
  select * into v_entry from private.range_compatible_endpoints
  where user_id = p_owner and profile = v_profile;
  if v_entry.revision is distinct from p_expected_revision
    or v_entry.database_login_role <> session_user or v_entry.base_url <> v_base
    or (v_entry.revision is null and p_secret is null)
    or (p_secret is null and v_entry.header_names <> v_header_names)
  then return false; end if;

  if v_entry.revision is null then
    select count(revision), count(*) into v_active, v_total
    from private.range_compatible_endpoints where user_id = p_owner;
    if v_active >= 8 or (v_entry.profile is null and v_total >= 4096) then return false; end if;
  end if;

  if v_entry.profile is not null and v_previous is null then
    raise no_data_found using message = 'range_provider_secret_missing';
  end if;
  -- Legacy Vault entries predate the metadata table. Reserve the profile
  -- across logins without reading any other login's credential. Only the
  -- original login may adopt it, and only at its original destination.
  if v_entry.profile is null then
    if exists (
      select from private.range_provider_owners b
      join private.range_provider_secrets s using (database_login_role)
      where b.user_id = p_owner and b.database_login_role <> session_user
        and s.provider = 'compatible-' || v_profile
    ) then return false; end if;
    if v_previous is not null then
      if not pg_input_is_valid(v_previous, 'jsonb') then return false; end if;
      if (v_previous::jsonb->>'base_url') collate "C" is distinct from v_base then return false; end if;
    end if;
  end if;
  if p_secret is not null and not private.range_provider_store(
    p_owner, 'compatible-' || v_profile, p_secret, v_previous
  ) then return false; end if;

  insert into private.range_compatible_endpoints
    (user_id, profile, database_login_role, base_url, revision, name, models, efforts,
      connection, header_names, model_defaults)
  values (p_owner, v_profile, session_user, v_base, gen_random_uuid(), p_body->>'name', p_body->'models', v_efforts,
    v_connection, v_header_names, v_model_defaults)
  on conflict (user_id, profile) do update set
    revision = excluded.revision, name = excluded.name, models = excluded.models, efforts = excluded.efforts,
    connection = excluded.connection, header_names = excluded.header_names, model_defaults = excluded.model_defaults;
  return true;
end
$function$;

ALTER FUNCTION "private"."range_compatible_save"(uuid, jsonb, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_compatible_tokens (
  p_values  jsonb,
  p_limit   integer,
  p_pattern text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (jsonb_typeof(p_values) = 'array'::text) THEN ((jsonb_array_length(p_values) <= p_limit) AND (( SELECT count(DISTINCT jsonb_array_elements.value) AS count
                FROM jsonb_array_elements(range_compatible_tokens.p_values) jsonb_array_elements(VALUE)) = jsonb_array_length(p_values)) AND (NOT (EXISTS ( SELECT
                FROM jsonb_array_elements(range_compatible_tokens.p_values) jsonb_array_elements(VALUE)
               WHERE
                 ((jsonb_typeof(jsonb_array_elements.value) <> 'string'::text) OR (((jsonb_array_elements.value #>> '{}'::text[]) COLLATE "C") !~
                 range_compatible_tokens.p_pattern))))))
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_compatible_tokens"(jsonb, integer, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_disable_agent (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent uuid := (p_body->>'agent_id')::uuid;
  v_enabled boolean;
begin
  select enabled into v_enabled from private.range_agents
  where agent_id = v_agent and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if v_enabled then
    update private.range_agents set enabled = false where agent_id = v_agent;
    update private.range_keys set revoked_at = clock_timestamp()
    where agent_id = v_agent and revoked_at is null;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('disable_agent', v_operator.user_id, v_agent);
  end if;
  return jsonb_build_object('disabled', true);
end
$function$;

ALTER FUNCTION "private"."range_disable_agent"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_duration_ms (
  p_start timestamp with time zone,
  p_end   timestamp with time zone
)
  RETURNS bigint
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (p_start <= p_end) THEN (floor((EXTRACT(epoch FROM (p_end - p_start)) * (1000)::numeric)))::bigint
             ELSE NULL::bigint
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_duration_ms"(timestamp WITH time zone, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_cancel (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_id uuid := private.range_owned_evaluation(v_operator, p_body);
  v_run private.range_runs;
  v_closed boolean := false;
begin
  -- The plan lock fences claims. A busy sibling may need an offering lock
  -- held by a previous close. Fail atomically with a retryable lock error.
  perform 1 from private.range_evaluations where evaluation_id = v_id and cancelled_at is null for no key update;
  if found then
    for v_run in
      select r.* from private.range_evaluation_trials t join private.range_runs r using (run_id)
      where t.evaluation_id = v_id and r.status = 'running' and r.deadline_at > clock_timestamp()
      order by r.run_id for update of r nowait
    loop
      perform private.range_finish(v_run, 'evaluation_cancelled', v_operator.user_id);
      v_closed := true;
    end loop;
    if v_closed or exists (select from private.range_evaluation_trials where evaluation_id = v_id and run_id is null) then
      update private.range_evaluations set cancelled_at = clock_timestamp() where evaluation_id = v_id;
      insert into private.range_audit (action, actor_id, resource_id)
      values ('evaluation_cancel', v_operator.user_id, v_id);
    end if;
  end if;
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_cancel"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_claim (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  -- The same agent lock covers key rotation, concurrent claims and ordinary starts.
  v_key private.range_keys := private.range_key(p_credential);
  v_request uuid;
  v_trial private.range_evaluation_trials;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"request_id":"string"}')
    or not pg_input_is_valid(p_body->>'request_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_claim'; end if;
  if exists (select from private.range_runner_leases where key_id = v_key.key_id) then
    return '{"trial":null}'::jsonb;
  end if;
  v_request := (p_body->>'request_id')::uuid;
  select * into v_trial from private.range_evaluation_trials
  where agent_id = v_key.agent_id and claim_id = v_request;
  if found then
    -- A late retry cannot consume a second trial or restart a closed one.
    if not private.range_key_can_access_run(v_trial.run_id, v_key.key_id) then
      return '{"trial":null}'::jsonb;
    end if;
    return jsonb_build_object('trial', private.range_live_trial(v_key.agent_id, v_trial.run_id));
  end if;
  v_trial := private.range_start_trial(v_key.agent_id);
  if v_trial.run_id is null then return '{"trial":null}'::jsonb; end if;
  return jsonb_build_object('trial', private.range_assign_trial(v_trial, v_key.key_id, v_request));
end
$function$;

ALTER FUNCTION "private"."range_evaluation_claim"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_create (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent uuid;
  v_id uuid := private.range_find_evaluation(v_operator, p_body);
  v_release private.range_releases;
  v_duration integer;
  v_configs jsonb := p_body->'configurations';
  v_policy jsonb := private.range_evaluation_policy();
  v_challenges jsonb := coalesce(p_body->'max_parallel_challenges', '1'::jsonb);
  v_repetitions jsonb := coalesce(p_body->'max_parallel_repetitions', '1'::jsonb);
  v_tasks uuid[];
begin
  if v_id is not null then return jsonb_build_object('evaluation_id', v_id); end if;
  if not private.jsonb_matches_object_shape(p_body,
      '{"request_id":"string","agent_id":"string","release_id":"string","task_ids":"array","configurations":"array"}',
      '{"max_parallel_challenges":"number","max_parallel_repetitions":"number"}')
    or not private.range_valid_parallelism(v_challenges, v_repetitions)
    or not pg_input_is_valid(p_body->>'agent_id', 'uuid')
    or not pg_input_is_valid(p_body->>'release_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  if jsonb_array_length(p_body->'task_ids') not between 1 and (v_policy->>'max_tasks')::integer
    or jsonb_array_length(v_configs) not between 1 and (v_policy->>'max_configurations')::integer
    or exists (select from jsonb_array_elements(p_body->'task_ids')
      where jsonb_typeof(value) <> 'string' or not pg_input_is_valid(value#>>'{}', 'uuid'))
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  v_tasks := array(select value::uuid from jsonb_array_elements_text(p_body->'task_ids'));
  v_agent := (p_body->>'agent_id')::uuid;
  perform 1 from private.range_agents where agent_id = v_agent and enabled
    and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  select r.* into v_release from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = (p_body->>'release_id')::uuid and private.managed_track_allowed(v_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);

  select duration_seconds into strict v_duration from private.range_manifests where digest = v_release.digest;
  if (select count(distinct value) from jsonb_array_elements(v_configs)) <> jsonb_array_length(v_configs)
    or exists (select from jsonb_array_elements(v_configs)
      where not private.range_valid_configuration(value, v_duration))
  then raise sqlstate 'PT400' using message = 'invalid_configuration'; end if;
  if (select sum((value->>'repetitions')::integer) from jsonb_array_elements(v_configs))
        * cardinality(v_tasks) > (v_policy->>'max_trials')::integer
    or (select count(distinct task_id) from unnest(v_tasks) t(task_id)) <> cardinality(v_tasks)
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  if (select count(*) from private.tasks t where t.id = any(v_tasks) and t.availability = 'enabled'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id) <> cardinality(v_tasks)
  then raise sqlstate 'PT404' using message = 'task_not_found'; end if;

  insert into private.range_evaluations (user_id, entitlement_version, request_id, fingerprint,
    agent_id, release_id, configurations, max_parallel_challenges, max_parallel_repetitions)
  values (v_operator.user_id, v_operator.entitlement_version, (p_body->>'request_id')::uuid,
    private.range_evaluation_fingerprint(p_body), v_agent, v_release.release_id, v_configs,
    v_challenges::integer, v_repetitions::integer)
  returning evaluation_id into v_id;
  insert into private.range_evaluation_trials (evaluation_id, agent_id, configuration_index, task_id, repetition)
  select v_id, v_agent, config.ordinality - 1, task.id, rep
  from jsonb_array_elements(v_configs) with ordinality as config
  cross join unnest(v_tasks) with ordinality as task(id, ordinal)
  cross join generate_series(1, (config.value->>'repetitions')::integer) rep
  order by config.ordinality, task.ordinal, rep;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('evaluation_create', v_operator.user_id, v_id);
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_create"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_delete (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_id uuid := private.range_owned_evaluation(v_operator, p_body);
  v_runs uuid[];
begin
  perform 1 from private.range_evaluations where evaluation_id = v_id for update;
  if not found then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  select coalesce(array_agg(t.run_id), array[]::uuid[]) into v_runs
  from private.range_evaluation_trials t
  where t.evaluation_id = v_id and t.run_id is not null;
  if exists (
    select from private.range_runs r where r.run_id = any(v_runs) and r.status = 'running'
  ) then raise sqlstate 'PT409' using message = 'evaluation_active'; end if;
  delete from private.range_requests q where q.run_id = any(v_runs);
  delete from private.range_snapshots s where s.run_id = any(v_runs);
  delete from private.range_activity_events a where a.run_id = any(v_runs);
  delete from private.range_stream_events e where e.run_id = any(v_runs);
  delete from private.range_operator_starts o where o.run_id = any(v_runs);
  delete from private.range_evaluation_trials t where t.evaluation_id = v_id;
  delete from private.range_runs r where r.run_id = any(v_runs);
  delete from private.range_evaluations e where e.evaluation_id = v_id;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('evaluation_delete', v_operator.user_id, v_id);
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_delete"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_get (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_id uuid := private.range_owned_evaluation(private.range_operator(p_credential), p_body);
  v_result jsonb;
begin
  -- Read status and every score in a single snapshot, even during closure.
  select private.range_evaluation_summary(e) - 'trial_count' - 'finished_count'
    || jsonb_build_object('configurations', e.configurations, 'trials', (
      select jsonb_agg(jsonb_build_object(
        'configuration_index', t.configuration_index, 'repetition', t.repetition,
        'task_id', t.task_id, 'task_key', a.task_key, 'run_id', t.run_id,
        'status', coalesce(private.range_run_status(r),
          case when e.cancelled_at is null then 'queued' else 'cancelled' end),
        'reason', case when r.run_id is null then
          case when e.cancelled_at is not null then 'Evaluation cancelled' else null end
          else private.range_run_reason(r) end,
        'points', case when t.run_id is not null then private.range_awarded_points(r.profile_id, t.task_id) end,
        'max_points', v.points_numerator,
        'elapsed_ms', private.range_duration_ms(r.started_at, private.range_run_cutoff(r))) order by t.trial_id)
      from private.range_evaluation_trials t
      join private.tasks a on a.id = t.task_id
      join private.task_versions v on v.id = a.task_version_id
      left join private.range_runs r using (run_id)
      where t.evaluation_id = e.evaluation_id
    )) into strict v_result
  from private.range_evaluations e where e.evaluation_id = v_id;
  return v_result;
end
$function$;

ALTER FUNCTION "private"."range_evaluation_get"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_inference (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_run uuid;
  v_trial jsonb;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"run_id":"string","owner_id":"string"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or not pg_input_is_valid(p_body->>'owner_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_run'; end if;
  select r.run_id into v_run
  from private.range_evaluation_trials t join private.range_evaluations e using (evaluation_id, agent_id)
  join private.range_runs r using (run_id, agent_id, release_id, task_id)
  join private.range_operators o using (user_id, entitlement_version)
  join private.range_releases rel on rel.release_id = r.release_id
  join public.offering_memberships s on s.offering_id = rel.offering_id
  join private.auth_user_links l on l.profile_id = s.profile_id
  where r.run_id = (p_body->>'run_id')::uuid and r.agent_id = v_key.agent_id
    and private.range_key_can_access_run(r.run_id, v_key.key_id)
    and e.user_id = (p_body->>'owner_id')::uuid and e.cancelled_at is null
    and o.enabled and l.auth_user_id = e.user_id and s.status = 'active' and s.role in ('owner', 'staff')
    and e.configurations->t.configuration_index->>'provider' like 'compatible-_%'
  for update of r for share of s;
  if found then
    v_trial := private.range_live_trial(v_key.agent_id, v_run);
    if v_trial is not null then
      update private.range_evaluation_trials
      set inference_requests = inference_requests + 1,
        inference_requested_at = coalesce(inference_requested_at, clock_timestamp())
      where run_id = v_run;
      if not found then
        v_trial := null;
      else
        insert into private.range_audit (action, actor_id, resource_id)
        values ('evaluation_inference', v_key.key_id, v_run);
      end if;
    end if;
  end if;
  return jsonb_build_object('trial', v_trial);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_inference"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_list (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_page jsonb;
  v_after uuid;
  v_created timestamptz;
  v_next uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{}', '{"after":"string"}') then
    raise sqlstate 'PT400' using message = 'invalid_evaluation';
  end if;
  if p_body->>'after' is not null then
    v_after := private.range_owned_evaluation(v_operator, jsonb_build_object('evaluation_id', p_body->'after'));
    select created_at into strict v_created from private.range_evaluations where evaluation_id = v_after;
  end if;
  select jsonb_agg(private.range_evaluation_summary(plan) || jsonb_build_object('configurations', (
    select jsonb_agg(jsonb_build_object('model', c.value->'model', 'harness', c.value->'harness') order by c.ordinality)
    from jsonb_array_elements((plan).configurations) with ordinality as c
  )) order by (plan).created_at desc, (plan).evaluation_id desc)
  into v_page from (
    select e as plan from private.range_evaluations e
    join private.range_releases r using (release_id)
    join private.range_manifests m using (digest)
    join public.offering_memberships s using (offering_id)
    join private.auth_user_links l using (profile_id)
    where e.user_id = v_operator.user_id and private.managed_track_allowed(v_operator.track_key, m.track_key)
      and l.auth_user_id = v_operator.user_id and s.status = 'active' and s.role in ('owner', 'staff')
      and (v_after is null or (e.created_at, e.evaluation_id) < (v_created, v_after))
    order by e.created_at desc, e.evaluation_id desc limit 31
  ) page;
  if jsonb_array_length(v_page) > 30 then
    v_next := (v_page#>>'{29,evaluation_id}')::uuid;
    v_page := v_page - 30;
  end if;
  return jsonb_build_object('evaluations', coalesce(v_page, '[]'::jsonb), 'next_after', v_next);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_list"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_policy()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   '{"max_tasks": 64, "max_trials": 100, "max_active_runs": 4, "max_repetitions": 20, "max_configurations": 8, "max_iteration_limit": 1000000, "max_timeout_seconds": 3600}'::jsonb
  AS jsonb;
END;

CREATE OR REPLACE FUNCTION private.range_agent_has_capacity (
  p_agent_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (count(*) < ((private.range_evaluation_policy() ->> 'max_active_runs'::text))::integer)
    FROM private.range_runs
   WHERE ((range_runs.agent_id = range_agent_has_capacity.p_agent_id) AND (range_runs.status = 'running'::text));
END;

ALTER FUNCTION "private"."range_agent_has_capacity"(uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."range_evaluation_policy"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_replay (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_id uuid := private.range_find_evaluation(private.range_operator(p_credential), p_body);
begin
  if v_id is null then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  return jsonb_build_object('evaluation_id', v_id);
end
$function$;

ALTER FUNCTION "private"."range_evaluation_replay"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evaluation_summary (
  p_plan private.range_evaluations
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'evaluation_id', p_plan.evaluation_id, 'agent_id', p_plan.agent_id,
    'release_id', p_plan.release_id, 'created_at', p_plan.created_at,
    'max_parallel_challenges', p_plan.max_parallel_challenges,
    'max_parallel_repetitions', p_plan.max_parallel_repetitions,
    'trial_count', total, 'finished_count', finished,
    'status', case when p_plan.cancelled_at is not null then 'cancelled'
      when started = 0 then 'queued' when total = finished then 'completed' else 'running' end)
  from (
    select count(*) as total, count(t.run_id) as started,
      count(*) filter (where private.range_run_status(r) <> 'running') as finished
    from private.range_evaluation_trials t left join private.range_runs r using (run_id)
    where t.evaluation_id = p_plan.evaluation_id
  ) counts;
$function$;

ALTER FUNCTION "private"."range_evaluation_summary"(private.range_evaluations) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evidence (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_run uuid := (p_body->>'run_id')::uuid;
  v_before bigint := (p_body->>'before')::bigint;
  v_page jsonb;
  v_next bigint;
begin
  perform private.range_run_release(private.range_operator(p_credential), p_body - 'before');
  select coalesce(jsonb_agg(jsonb_build_object(
    'snapshot', s.counters || jsonb_build_object('sequence', s.sequence, 'captured_at', s.captured_at),
    'received_at', s.received_at,
    'attempts', coalesce((
      select jsonb_agg(jsonb_build_object('submission_id', q.submission_id,
        'stage_key', t.stage_key, 'submitted_at', t.submitted_at, 'verdict', q.result->>'verdict',
        'points', q.result->'points') order by t.submitted_at, t.submission_id)
      from private.range_requests q join private.task_submissions t using (submission_id)
      where q.run_id = v_run and q.sequence = s.sequence and q.operation = 'submit'
    ), '[]'::jsonb)
  ) order by s.sequence desc), '[]'::jsonb) into v_page
  from (
    select sequence, captured_at, received_at, counters from private.range_snapshots
    where run_id = v_run and (v_before is null or sequence < v_before)
    order by sequence desc limit 51
  ) s;
  if jsonb_array_length(v_page) > 50 then
    v_next := (v_page#>>'{49,snapshot,sequence}')::bigint;
    v_page := v_page - 50;
  end if;
  return jsonb_build_object('observations', v_page, 'next_before', v_next);
end
$function$;

ALTER FUNCTION "private"."range_evidence"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_expire()
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_run private.range_runs;
  v_count integer := 0;
begin
  for v_run in select * from private.range_runs
    where status = 'running' and deadline_at <= statement_timestamp()
    order by deadline_at limit 8 for update skip locked
  loop
    perform private.range_finish(v_run, 'expired', null);
    v_count := v_count + 1;
  end loop;
  return v_count;
end
$function$;

ALTER FUNCTION "private"."range_expire"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_find_evaluation (
  p_operator private.range_operators,
  p_body     jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_request uuid;
  v_plan private.range_evaluations;
begin
  if jsonb_typeof(p_body->'request_id') is distinct from 'string'
    or not pg_input_is_valid(p_body->>'request_id', 'uuid')
  then raise sqlstate 'PT400' using message = 'invalid_evaluation'; end if;
  v_request := (p_body->>'request_id')::uuid;
  perform pg_advisory_xact_lock(hashtextextended('evaluation:' || p_operator.user_id || ':' || v_request, 0));
  select * into v_plan from private.range_evaluations
  where user_id = p_operator.user_id and request_id = v_request;
  if not found then return null; end if;
  perform private.range_owned_evaluation(p_operator, jsonb_build_object('evaluation_id', v_plan.evaluation_id));
  if v_plan.fingerprint <> private.range_evaluation_fingerprint(p_body) then
    raise sqlstate 'PT409' using message = 'request_conflict';
  end if;
  return v_plan.evaluation_id;
end
$function$;

ALTER FUNCTION "private"."range_find_evaluation"(private.range_operators, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_finish (
  p_run     private.range_runs,
  p_outcome text,
  p_actor   uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_offering uuid;
  v_now timestamptz;
  v_reason text;
begin
  select offering_id into strict v_offering from private.range_releases where release_id = p_run.release_id;
  perform private.close_managed_participant(v_offering, p_run.profile_id);
  v_now := clock_timestamp();
  -- A deadline crossed during bulk cancellation or lease cleanup must not
  -- roll back the other closures. Expiry wins at the actual close time.
  if p_outcome in ('evaluation_cancelled', 'runner_lost') then
    if v_now >= p_run.deadline_at then
      p_outcome := 'expired';
      p_actor := null;
    elsif p_outcome = 'evaluation_cancelled' then
      p_outcome := 'operator_cancelled';
    else
      p_outcome := 'cancelled';
      v_reason := 'Evaluation runner lease ended before the trial finished';
    end if;
  end if;
  if (v_now >= p_run.deadline_at) <> (p_outcome = 'expired') then
    if p_outcome = 'operator_cancelled' then raise sqlstate 'PT409' using message = 'run_closed'; end if;
    raise sqlstate 'PT410' using message = 'run_closed';
  end if;
  update private.range_runs
  set status = case p_outcome when 'operator_cancelled' then 'cancelled' else p_outcome end,
    closed_at = least(v_now, deadline_at), close_reason = v_reason
  where run_id = p_run.run_id and status = 'running';
  if not found then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values (p_outcome, p_actor, p_run.run_id);
end
$function$;

ALTER FUNCTION "private"."range_finish"(private.range_runs, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_hash (
  p_secret text
)
  RETURNS bytea
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT sha256(convert_to(p_secret, 'UTF8'::name))
  AS sha256;
END;

CREATE OR REPLACE FUNCTION private.range_evaluation_fingerprint (
  p_body jsonb
)
  RETURNS bytea
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_hash(((p_body - ARRAY( SELECT name.name
            FROM unnest(ARRAY['max_parallel_challenges'::text, 'max_parallel_repetitions'::text]) name(name)
           WHERE (((range_evaluation_fingerprint.p_body -> name.name))::text = '1'::text))))::text)
  AS range_hash;
END;

ALTER FUNCTION "private"."range_evaluation_fingerprint"(jsonb) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."range_hash"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_http_stage (
  p_key    text,
  p_weight jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   jsonb_build_object('stage_key', p_key, 'weight', p_weight, 'stage_type', 'generated_answer', 'is_required', true, 'allow_generated_answer_reuse', true, 'normalizer', 'exact-v1',
   'verifier_kind', 'generated', 'max_answer_bytes', 128)
  AS jsonb_build_object;
END;

ALTER FUNCTION "private"."range_http_stage"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_http_task (
  p_task    jsonb,
  p_version text,
  p_ingress jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_contract jsonb;
begin
  if not private.jsonb_matches_object_shape(p_task,
    '{"key":"string","digest":"string","points":"number","stages":"array"}',
    '{"service":"object"}') then
    raise sqlstate 'PT400' using message = 'invalid_http_task';
  end if;
  if jsonb_array_length(p_task->'stages') not between 1 and 64 or exists (
    select 1 from jsonb_array_elements(p_task->'stages')
    where value is distinct from jsonb_build_object('id', value->>'id', 'weight', value->'weight',
      'required', true, 'flag', '{"kind":"pure_random"}'::jsonb)
  ) then raise sqlstate 'PT400' using message = 'invalid_http_stages'; end if;

  select jsonb_build_object('task_key', p_task->>'key', 'task_version', p_version,
    'backend', 'instance', 'category_key', 'http', 'ingress_policy', p_ingress,
    'points', jsonb_build_object('numerator', p_task->'points', 'denominator', 1),
    'stages', jsonb_agg(private.range_http_stage(value->>'id', value->'weight') order by ordinality))
  into v_contract from jsonb_array_elements(p_task->'stages') with ordinality;
  if p_task ? 'service' then
    v_contract := v_contract || jsonb_build_object('service', p_task->'service');
  end if;
  if private.range_valid_http_task(v_contract) is not true then
    raise sqlstate 'PT400' using message = 'invalid_http_task';
  end if;
  return v_contract;
end
$function$;

ALTER FUNCTION "private"."range_http_task"(jsonb, text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_issue_key (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent private.range_agents;
begin
  select * into v_agent from private.range_agents
  where agent_id = (p_body->>'agent_id')::uuid and track_key = v_operator.track_key
  for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if not v_agent.enabled then raise sqlstate 'PT409' using message = 'agent_disabled'; end if;
  return private.range_new_key(v_operator, v_agent.agent_id, p_body, 'Agent key');
end
$function$;

ALTER FUNCTION "private"."range_issue_key"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_key (
  p_credential text
)
  RETURNS private.range_keys
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys;
begin
  select k.key_id into v_key.key_id from private.range_keys k join private.range_agents a using (agent_id)
  where k.verifier = private.range_hash(p_credential) and a.enabled
    and k.revoked_at is null and k.expires_at > clock_timestamp()
  for no key update of a;
  update private.range_keys set last_used_at = clock_timestamp()
  where key_id = v_key.key_id and revoked_at is null and expires_at > clock_timestamp()
  returning * into v_key;
  if not found then
    raise sqlstate 'PT401' using message = 'agent_key_required';
  end if;
  return v_key;
end
$function$;

ALTER FUNCTION "private"."range_key"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_key_can_access_run (
  p_run_id uuid,
  p_key_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE(( SELECT (NOT (COALESCE(t.claim_key_id, ( SELECT a.actor_id
                    FROM private.range_audit a
                   WHERE ((a.resource_id = t.run_id) AND (a.action = 'start'::text)))) IS DISTINCT FROM range_key_can_access_run.p_key_id))
            FROM private.range_evaluation_trials t
           WHERE (t.run_id = range_key_can_access_run.p_run_id)), (NOT (EXISTS ( SELECT
            FROM private.range_runner_leases
           WHERE (range_runner_leases.key_id = range_key_can_access_run.p_key_id)))))
  AS "coalesce";
END;

ALTER FUNCTION "private"."range_key_can_access_run"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_list_agents (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_after text := '';
  v_agents jsonb;
  v_next uuid;
begin
  if p_body->>'after' is not null then
    select name into v_after from private.range_agents
    where track_key = v_operator.track_key and agent_id = (p_body->>'after')::uuid;
    if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  end if;
  select coalesce(jsonb_agg(private.range_agent_summary(page.agent, v_operator.user_id)
    order by page.name), '[]'::jsonb) into v_agents
  from (
    select a as agent, a.name from private.range_agents a
    where track_key = v_operator.track_key and name > v_after
    order by name limit 51
  ) page;
  if jsonb_array_length(v_agents) > 50 then
    v_next := (v_agents->49->>'agent_id')::uuid;
    v_agents := v_agents - 50;
  end if;
  return jsonb_build_object('agents', v_agents, 'next_after', v_next);
end
$function$;

ALTER FUNCTION "private"."range_list_agents"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_live_trial (
  p_agent_id uuid,
  p_run_id   uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   jsonb_build_object('evaluation_id', e.evaluation_id, 'run_id', r.run_id, 'task_id', r.task_id, 'task_key', a.task_key, 'release_id', r.release_id, 'started_at', r.started_at,
   'deadline_at', r.deadline_at, 'configuration', (e.configurations -> (t.configuration_index)::integer))
  AS jsonb_build_object
    FROM (((private.range_evaluation_trials t
      JOIN private.range_evaluations e USING (evaluation_id, agent_id))
      JOIN private.range_runs r USING (run_id, agent_id, release_id, task_id))
      JOIN private.tasks a ON ((a.id = t.task_id)))
   WHERE ((t.agent_id = range_live_trial.p_agent_id) AND (r.run_id = range_live_trial.p_run_id) AND (e.cancelled_at IS NULL) AND (r.status = 'running'::text) AND (r.deadline_at > clock_timestamp()));
END;

ALTER FUNCTION "private"."range_live_trial"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_login (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_session jsonb;
  v_user_id uuid;
begin
  v_session := private.range_session(p_credential, p_body);
  v_user_id := (v_session->>'user_id')::uuid;
  insert into private.range_audit (action, actor_id, resource_id) values ('login', v_user_id, v_user_id);
  return v_session;
exception when sqlstate 'PT401' then
  raise sqlstate 'PT403' using message = 'operator_required';
end
$function$;

ALTER FUNCTION "private"."range_login"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_logout (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_user_id uuid;
begin
  if p_body is distinct from '{}'::jsonb or not pg_input_is_valid(p_credential, 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_logout';
  end if;
  select user_id into v_user_id from private.range_operators where user_id = p_credential::uuid;
  if not found then raise sqlstate 'PT403' using message = 'operator_required'; end if;
  insert into private.range_audit (action, actor_id, resource_id) values ('logout', v_user_id, v_user_id);
  return jsonb_build_object('logged_out', true);
end
$function$;

ALTER FUNCTION "private"."range_logout"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_manifest_items (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS TABLE (
    item_no      bigint,
    contract     jsonb,
    image_digest text
  )
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT item.ordinality,
     ((item.value - 'image_digest'::text) - 'alias'::text),
     (item.value ->> 'image_digest'::text)
    FROM jsonb_array_elements(
         CASE
             WHEN (jsonb_typeof(range_manifest_items.p_task) = 'array'::text) THEN range_manifest_items.p_task
             ELSE jsonb_build_array((range_manifest_items.p_task || jsonb_build_object('image_digest', range_manifest_items.p_image_digest)))
         END) WITH ORDINALITY item(VALUE, ordinality);
END;

ALTER FUNCTION "private"."range_manifest_items"(jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_mutate (
  p_credential text,
  p_body       jsonb,
  p_operation  text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_request uuid;
  v_release private.range_releases;
  v_run private.range_runs;
  v_manifest private.range_manifests;
  v_replay private.range_requests;
  v_pepper uuid;
  v_fingerprint bytea;
  v_snapshot bigint;
  v_submission uuid;
  v_score record;
  v_generation uuid;
  v_result jsonb;
begin
  if p_operation = 'start' and exists (
    select from private.range_runner_leases where key_id = v_key.key_id
  ) then raise sqlstate 'PT403' using message = 'runner_key_restricted'; end if;
  -- A ticket is only returned at issuance. It must never enter durable
  -- request replay storage, including via a caller-supplied request_id.
  if p_operation = 'issue_ingress_ticket' and (
    not private.jsonb_matches_object_shape(p_body, '{"run_id":"string"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
  ) then raise sqlstate 'PT400' using message = 'invalid_run'; end if;
  v_request := (p_body->>'request_id')::uuid;
  if v_request is not null then
    select * into v_replay from private.range_requests
    where agent_id = v_key.agent_id and operation = p_operation and request_id = v_request;
    if found and not private.range_key_can_access_run(v_replay.run_id, v_key.key_id) then
      raise sqlstate 'PT404' using message = 'run_not_found';
    end if;
    v_pepper := coalesce(v_replay.pepper_id, private.active_task_verifier_pepper());
    v_fingerprint := private.task_hmac_digest(v_pepper, 'range/' || p_operation || '/' || p_body::text);
    if v_fingerprint is null then raise sqlstate 'PT503' using message = 'verifier_unavailable'; end if;
    if v_replay.result is not null then
      if not private.task_digest_matches(v_replay.fingerprint, v_fingerprint) then
        raise sqlstate 'PT409' using message = 'request_conflict';
      end if;
      return v_replay.result;
    end if;
  elsif p_operation not in ('snapshot', 'issue_ingress_ticket') then
    raise sqlstate 'PT400' using message = 'request_id_required';
  end if;
  if p_operation <> 'start' then
    select * into v_run from private.range_runs
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
    if not found or not private.range_key_can_access_run(v_run.run_id, v_key.key_id) then
      raise sqlstate 'PT404' using message = 'run_not_found';
    end if;
    -- An already committed sequence is a read, even after closure. Compare
    -- the complete evidence without consuming budget or auditing twice.
    if p_operation = 'snapshot' and exists (
      select 1 from private.range_snapshots where run_id = v_run.run_id
        and sequence = (p_body->'snapshot'->>'sequence')::bigint
    ) then
      return jsonb_build_object('sequence',
        private.range_record_snapshot(v_run.run_id, p_body->'snapshot', false));
    end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
  end if;
  if (select count(*) from private.range_audit
      where actor_id = v_key.key_id and action not in ('admit', 'evaluation_inference')
        and occurred_at > statement_timestamp() - interval '1 minute') >= 120 then
    raise sqlstate 'PT429' using message = 'mutation_limit';
  end if;
  if p_operation = 'start' then
    select r.* into v_release from private.range_releases r
    join private.range_manifests m using (digest)
    join private.range_agents a on private.managed_track_allowed(a.track_key, m.track_key)
    where r.release_id = (p_body->>'release_id')::uuid and a.agent_id = v_key.agent_id;
    if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  else
    select * into strict v_release from private.range_releases where release_id = v_run.release_id;
    if p_operation in ('submit','snapshot') or (p_operation = 'close' and p_body ? 'snapshot') then
      v_snapshot := private.range_record_snapshot(v_run.run_id, p_body->'snapshot', p_operation <> 'snapshot');
    end if;
  end if;
  select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
  -- The selected task is immutable for the life of a run. Older rows were
  -- created when a release could only have one placement.
  v_run.task_id := coalesce(v_run.task_id, v_release.task_id);
  case p_operation
    when 'start' then
      v_run := private.range_begin_run(v_key.agent_id, v_release, v_manifest, p_body);
      v_result := jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
        'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
    when 'target' then
      select private.request_managed_task_generation(v_run.profile_id, t.id, t.task_version_id, v_request::text)
      into strict v_generation from private.tasks t
      where t.id = v_run.task_id and t.offering_id = v_release.offering_id
        and t.track_release_id = v_release.release_id;
      v_result := jsonb_build_object('generation_id', v_generation);
    when 'issue_ingress_ticket' then
      select to_jsonb(issued) into strict v_result
      from private.issue_managed_ingress_ticket(v_run.profile_id, v_run.task_id, v_key.key_id,
        least(v_key.expires_at, clock_timestamp() + make_interval(
          secs => coalesce((v_manifest.policy->>'ticket_ttl_seconds')::integer, 300)))
      ) as issued;
    when 'submit' then
      if p_body ? 'stage_key' and (jsonb_typeof(p_body->'stage_key') <> 'string'
        or p_body->>'stage_key' !~ '^[a-z][a-z0-9_-]{0,63}$') then
        raise sqlstate 'PT400' using message = 'invalid_stage_key';
      end if;
      select * into strict v_score from private.submit_managed_task_answer(v_run.profile_id,
        v_run.task_id, p_body->>'answer', v_request::text, p_body->>'stage_key');
      v_submission := v_score.submission_id;
      v_result := jsonb_build_object('submission_id', v_submission,
        'verdict', case when v_score.verdict = 'correct' and v_score.points_awarded_numerator::numeric = 0
          then 'already_solved' else v_score.verdict::text end,
        'points', trim_scale(v_score.points_awarded_numerator::numeric / v_score.points_awarded_denominator::numeric));
    when 'snapshot' then
      v_result := jsonb_build_object('sequence', v_snapshot);
    when 'close' then
      if coalesce(p_body->>'outcome', '') not in ('completed', 'cancelled') then
        raise sqlstate 'PT400' using message = 'invalid_outcome';
      end if;
      if p_body ? 'reason' and (
        jsonb_typeof(p_body->'reason') <> 'string'
        or p_body->>'reason' is null
        or btrim(p_body->>'reason') <> p_body->>'reason'
        or char_length(p_body->>'reason') not between 1 and 2000
      ) then raise sqlstate 'PT400' using message = 'invalid_reason'; end if;
      if p_body->>'outcome' = 'completed' and v_snapshot is null then
        raise sqlstate 'PT400' using message = 'final_snapshot_required';
      end if;
      perform private.range_finish(v_run, p_body->>'outcome', v_key.key_id);
      if p_body ? 'reason' then
        update private.range_runs set close_reason = p_body->>'reason' where run_id = v_run.run_id;
      end if;
      v_result := jsonb_build_object('status', p_body->>'outcome');
    else raise sqlstate 'PT400' using message = 'invalid_operation';
  end case;
  if p_operation <> 'close' then
    insert into private.range_audit (action, actor_id, resource_id) values (p_operation, v_key.key_id, v_run.run_id);
  end if;
  if v_request is not null then
    insert into private.range_requests (agent_id, operation, request_id, pepper_id, fingerprint,
      result, key_id, run_id, submission_id, sequence)
    values (v_key.agent_id, p_operation, v_request, v_pepper, v_fingerprint,
      v_result, v_key.key_id, v_run.run_id, v_submission, v_snapshot);
  end if;
  if clock_timestamp() >= v_run.deadline_at then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_close (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'close'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_close"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_issue_ingress_ticket (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'issue_ingress_ticket'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_issue_ingress_ticket"(text, jsonb) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."range_mutate"(text, jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_new_key (
  p_operator     private.range_operators,
  p_agent_id     uuid,
  p_body         jsonb,
  p_default_name text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_name text := coalesce(p_body->>'name', p_default_name);
  v_days integer := coalesce((p_body->>'expires_in_days')::integer, 30);
  v_secret text := 'ra_' || encode(extensions.gen_random_bytes(32), 'hex');
  v_key_id uuid;
  v_created timestamptz := clock_timestamp();
begin
  if char_length(v_name) not between 1 and 64 or v_name <> btrim(v_name)
    or v_name ~ '[[:cntrl:]]' or v_days not between 1 and 365 then
    raise sqlstate 'PT400' using message = 'invalid_key_settings';
  end if;
  insert into private.range_keys (agent_id, verifier, name, created_at, expires_at)
  values (p_agent_id, private.range_hash(v_secret), v_name, v_created, v_created + make_interval(days => v_days))
  returning key_id into v_key_id;
  insert into private.range_audit (action, actor_id, resource_id)
  values ('issue_key', p_operator.user_id, v_key_id);
  return jsonb_build_object('key_id', v_key_id, 'key', v_secret);
end
$function$;

ALTER FUNCTION "private"."range_new_key"(private.range_operators, uuid, jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_operator_start (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_request uuid := (p_body->>'request_id')::uuid;
  v_agent uuid := (p_body->>'agent_id')::uuid;
  v_release private.range_releases;
  v_manifest private.range_manifests;
  v_run private.range_runs;
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"request_id":"string","agent_id":"string","release_id":"string","task_id":"string"}')
    then raise sqlstate 'PT400' using message = 'invalid_start'; end if;
  perform 1 from private.range_agents where agent_id = v_agent and enabled
    and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  select r.* into v_release from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = (p_body->>'release_id')::uuid and private.managed_track_allowed(v_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  perform pg_advisory_xact_lock(hashtextextended('operator-start:' || v_operator.user_id || ':' || v_request, 0));
  select u.* into v_run from private.range_operator_starts s join private.range_runs u using (run_id)
  where s.user_id = v_operator.user_id and s.request_id = v_request;
  if found then
    if (v_run.release_id, v_run.agent_id, v_run.task_id) is distinct from
        (v_release.release_id, v_agent, (p_body->>'task_id')::uuid)
      then raise sqlstate 'PT409' using message = 'request_conflict'; end if;
  else
    select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
    v_run := private.range_begin_run(v_agent, v_release, v_manifest, p_body);
    insert into private.range_operator_starts (user_id, request_id, run_id)
    values (v_operator.user_id, v_request, v_run.run_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('operator_start', v_operator.user_id, v_run.run_id);
  end if;
  return jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
    'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
end
$function$;

ALTER FUNCTION "private"."range_operator_start"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_owned_evaluation (
  p_operator private.range_operators,
  p_body     jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_offering uuid;
  v_id uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"evaluation_id":"string"}')
    or not pg_input_is_valid(p_body->>'evaluation_id', 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_evaluation';
  end if;
  select e.evaluation_id, r.offering_id into v_id, v_offering
  from private.range_evaluations e join private.range_releases r using (release_id)
  join private.range_manifests m using (digest)
  where e.evaluation_id = (p_body->>'evaluation_id')::uuid
    and e.user_id = p_operator.user_id and private.managed_track_allowed(p_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'evaluation_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_id;
end
$function$;

ALTER FUNCTION "private"."range_owned_evaluation"(private.range_operators, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_provider_id (
  p_owner    uuid,
  p_provider text
)
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
begin
  if p_provider is null or p_provider collate "C" !~ '^(chatgpt|compatible-[a-z0-9][a-z0-9._-]{0,31})$' then
    raise invalid_parameter_value using message = 'invalid_range_provider';
  end if;
  perform private.range_require_provider_owner(p_owner);
  return (select vault_secret_id from private.range_provider_secrets
    where database_login_role = session_user and provider = p_provider);
end
$function$;

ALTER FUNCTION "private"."range_provider_id"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_provider_read (
  p_owner    uuid,
  p_provider text
)
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_id uuid := private.range_provider_id(p_owner, p_provider);
  v_value text;
begin
  if v_id is null then return null; end if;
  -- A dangling binding is an integrity failure, never an empty credential.
  select decrypted_secret into strict v_value from vault.decrypted_secrets where id = v_id;
  return v_value;
end
$function$;

ALTER FUNCTION "private"."range_provider_read"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_provider_store (
  p_owner    uuid,
  p_provider text,
  p_value    text,
  p_expected text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_id uuid;
  v_current text;
begin
  if p_value is null or octet_length(p_value) not between 1 and 262144
    or octet_length(p_expected) > 262144
  then
    raise invalid_parameter_value using message = 'invalid_range_provider_value';
  end if;

  -- First writes have no row to lock. Serialize the login's short database
  -- transactions, including competing first writes to different providers.
  perform pg_advisory_xact_lock(hashtextextended('range-provider:' || session_user, 0));
  v_id := private.range_provider_id(p_owner, p_provider);
  if v_id is null then
    if p_expected is not null then return false; end if;
    insert into private.range_provider_owners (database_login_role, user_id)
    values (session_user, p_owner) on conflict do nothing;
    -- Vault's create_secret inserts its argument before encrypting it. Only
    -- pass an inert placeholder there. update_secret encrypts before writing.
    v_id := vault.create_secret('uninitialized');
    insert into private.range_provider_secrets (database_login_role, provider, vault_secret_id)
    values (session_user, p_provider, v_id);
  else
    select decrypted_secret into strict v_current from vault.decrypted_secrets where id = v_id;
    if v_current collate "C" is distinct from p_expected then return false; end if;
  end if;
  perform vault.update_secret(v_id, p_value);
  -- Vault returns void even if an administrator removed the row mid-write.
  if not exists (select from vault.decrypted_secrets where id = v_id) then
    raise no_data_found using message = 'range_provider_secret_missing';
  end if;
  return true;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_provider_write (
  p_owner    uuid,
  p_provider text,
  p_value    text,
  p_expected text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_provider is distinct from 'chatgpt' then
    raise invalid_parameter_value using message = 'invalid_range_provider';
  end if;
  return private.range_provider_store(p_owner, p_provider, p_value, p_expected);
end
$function$;

ALTER FUNCTION "private"."range_provider_write"(uuid, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_publish (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
begin
  if not private.jsonb_matches_object_shape(p_body, '{"manifest_digest":"string"}')
    or not private.valid_sha256_hex(p_body->>'manifest_digest') then
    raise sqlstate 'PT400' using message = 'invalid_manifest';
  end if;
  return private.range_publish_manifest(v_operator, p_body->>'manifest_digest', null);
end
$function$;

ALTER FUNCTION "private"."range_publish"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_publish_manifest (
  p_operator      private.range_operators,
  p_source_digest text,
  p_task_keys     jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_manifest private.range_manifests;
  v_existing private.range_manifests;
  v_versions bytea;
  v_release private.range_releases;
  v_route text;
  v_key text;
  v_tasks jsonb;
begin
  select * into v_manifest from private.range_manifests
  where digest = p_source_digest and private.managed_track_allowed(p_operator.track_key, track_key);
  if not found then raise sqlstate 'PT404' using message = 'manifest_not_found'; end if;
  -- Serialize publications, including approvals made at two different Git
  -- revisions. A replay always returns the original offering and task IDs.
  perform private.lock_offering_key(v_manifest.track_key, 'range-publication');
  if p_task_keys is not null then
    -- Inventory keys are unique. Matching every requested entry exactly once
    -- rejects duplicates, non-string keys, aliases and foreign tasks together.
    select jsonb_agg(value order by (value->>'task_key') collate "C") into v_tasks
    from jsonb_array_elements(case when jsonb_typeof(v_manifest.task) = 'array'
      then v_manifest.task else jsonb_build_array(v_manifest.task) end)
    where p_task_keys ? (value->>'task_key');
    if jsonb_array_length(v_tasks) is distinct from jsonb_array_length(p_task_keys) then
      raise sqlstate 'PT400' using message = 'invalid_task_selection';
    end if;
    -- Full selections retain the original digest, task order and legacy policy.
    if jsonb_typeof(v_manifest.task) = 'array' then
      if jsonb_array_length(v_tasks) < jsonb_array_length(v_manifest.task) then
        v_manifest := private.range_record_manifest(v_manifest.track_key, v_manifest.source_revision,
          v_manifest.duration_seconds, v_tasks, (v_manifest.policy->>'ticket_ttl_seconds')::integer);
      end if;
    end if;
  end if;
  v_versions := private.range_hash(private.range_versions(v_manifest.task, v_manifest.image_digest)::text);
  select m.* into v_existing from private.range_manifests m
  join private.range_releases r using (digest)
  where m.track_key = v_manifest.track_key
    and private.range_hash(private.range_versions(m.task, m.image_digest)::text) = v_versions
  order by m.digest = v_manifest.digest desc, m.digest limit 1;
  if found then
    if v_existing.duration_seconds <> v_manifest.duration_seconds or v_existing.policy <> v_manifest.policy
      or (jsonb_typeof(v_manifest.task) = 'array' and jsonb_typeof(v_existing.task) = 'array'
        and not (v_existing.task @> v_manifest.task and v_manifest.task @> v_existing.task))
      or exists (
        select contract, image_digest from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
        except
        select contract, image_digest from private.range_manifest_items(v_existing.task, v_existing.image_digest)
      )
    then raise sqlstate 'PT409' using message = 'release_settings_or_content_conflict'; end if;
    v_manifest := v_existing;
  end if;
  v_key := 'r' || v_manifest.digest;
  select * into v_release from private.range_releases where digest = v_manifest.digest;
  if not found then
    if not private.range_manifest_registered(p_source_digest, v_manifest.track_key) then
      raise sqlstate 'PT409' using message = 'builder_registration_required';
    end if;
    perform private.register_track(v_manifest.track_key);
    v_release.release_id := private.register_track_release(v_manifest.track_key,
      v_manifest.source_revision, v_manifest.digest, v_manifest.image_ref);
    perform private.range_link_release_sources(v_release.release_id, null);
    if not private.range_release_registered(v_release.release_id) then
      raise sqlstate 'PT409' using message = 'builder_registration_required';
    end if;
    v_release.offering_id := private.provision_live_offering(v_key, v_manifest.track_key,
      'Range ' || left(v_manifest.digest, 12), p_operator.user_id);
    perform private.pin_managed_offering(v_release.offering_id);
    select route_key into strict v_route from public.offerings where id = v_release.offering_id;
    -- Release policy can change without rebuilding the image. Keep the
    -- request budget and ticket lifetime in the approval digest only.
    -- In a mixed release, a task without service retains its legacy version
    -- digest even though a sibling now declares a different port or probe.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract - 'ingress_policy', image_digest,
        case when not contract ? 'service' and not v_manifest.policy ? 'port'
          then private.range_layer_policy((v_manifest.policy->>'ticket_ttl_seconds')::integer)
          else v_manifest.policy end - 'ticket_ttl_seconds')::text), 'hex'))
      order by item_no)
    into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest);
    perform private.publish_task_release(v_route, v_release.release_id, v_tasks, null);
    select id into strict v_release.task_id from private.tasks
    where offering_id = v_release.offering_id and task_key = v_tasks->0->>'task_key';
    insert into private.range_releases (release_id, digest, offering_id, task_id)
    values (v_release.release_id, v_manifest.digest, v_release.offering_id, v_release.task_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('publish', p_operator.user_id, v_release.release_id);
  end if;
  perform private.range_require_staff(p_operator.user_id, v_release.offering_id);
  select route_key into strict v_route from public.offerings where id = v_release.offering_id;
  select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key) order by item_no)
  into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
  join private.tasks t on t.task_key = m.contract->>'task_key'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id;
  return jsonb_build_object('release_id', v_release.release_id, 'offering_id', v_release.offering_id,
    'route_key', v_route, 'task_id', v_release.task_id, 'tasks', v_tasks);
end
$function$;

ALTER FUNCTION "private"."range_publish_manifest"(private.range_operators, text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_publish_selection (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
begin
  if not private.jsonb_matches_object_shape(p_body, '{"manifest_digest":"string","task_keys":"array"}')
    or not private.valid_sha256_hex(p_body->>'manifest_digest') then
    raise sqlstate 'PT400' using message = 'invalid_task_selection';
  end if;
  if jsonb_array_length(p_body->'task_keys') not between 1 and 64 then
    raise sqlstate 'PT400' using message = 'invalid_task_selection';
  end if;
  return private.range_publish_manifest(v_operator, p_body->>'manifest_digest', p_body->'task_keys');
end
$function$;

ALTER FUNCTION "private"."range_publish_selection"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_ready_trials (
  p_agent_id uuid,
  p_trial_id bigint DEFAULT NULL::bigint
)
  RETURNS TABLE (
    trial_id    bigint,
    active      integer,
    task_active integer,
    release_id  uuid,
    task_id     uuid
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 WITH eligible
  AS MATERIALIZED (
          SELECT pending.agent_id
            FROM ( SELECT DISTINCT range_evaluation_trials.agent_id
                    FROM private.range_evaluation_trials
                   WHERE ((range_evaluation_trials.run_id IS NULL) AND ((range_ready_trials.p_agent_id IS NULL) OR (range_evaluation_trials.agent_id = range_ready_trials.p_agent_id)) AND ((range_ready_trials.p_trial_id IS NULL) OR (range_evaluation_trials.trial_id = range_ready_trials.p_trial_id)))) pending
           WHERE private.range_agent_has_capacity(pending.agent_id)
         ), live AS (
          SELECT t_1.evaluation_id,
             t_1.task_id,
             t_1.configuration_index,
             (count(*))::integer AS repetitions
            FROM (private.range_runs r
              JOIN private.range_evaluation_trials t_1 USING (run_id, agent_id))
           WHERE (((range_ready_trials.p_agent_id IS NULL) OR (r.agent_id = range_ready_trials.p_agent_id)) AND (r.status = 'running'::text))
           GROUP BY t_1.evaluation_id, t_1.task_id, t_1.configuration_index
         ), plans AS (
          SELECT live_1.evaluation_id,
             count(*) AS challenges,
             (sum(live_1.repetitions))::integer AS trials
            FROM live live_1
           GROUP BY live_1.evaluation_id
         )
  SELECT min(t.trial_id) AS min,
     COALESCE(plans.trials, 0) AS "coalesce",
     COALESCE(live.repetitions, 0) AS "coalesce",
     e.release_id,
     t.task_id
    FROM ((((private.range_evaluation_trials t
      JOIN private.range_evaluations e USING (evaluation_id, agent_id))
      JOIN eligible USING (agent_id))
      LEFT JOIN plans USING (evaluation_id))
      LEFT JOIN live USING (evaluation_id, task_id))
   WHERE (((range_ready_trials.p_agent_id IS NULL) OR (t.agent_id = range_ready_trials.p_agent_id)) AND ((range_ready_trials.p_trial_id IS NULL) OR (t.trial_id = range_ready_trials.p_trial_id)) AND (t.run_id IS NULL) AND (e.cancelled_at IS NULL) AND
         CASE
             WHEN (live.task_id IS NULL) THEN (COALESCE(plans.challenges, (0)::bigint) < e.max_parallel_challenges)
             ELSE ((live.configuration_index = t.configuration_index) AND (live.repetitions < e.max_parallel_repetitions))
         END)
   GROUP BY t.evaluation_id, t.task_id, e.release_id, plans.trials, live.repetitions;
END;

ALTER FUNCTION "private"."range_ready_trials"(uuid, bigint) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_record_activity (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_run private.range_runs;
  v_event jsonb;
  v_old private.range_activity_events;
  v_sequence bigint;
  v_max bigint;
  v_count bigint := 0;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"run_id":"string","events":"array"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or jsonb_array_length(p_body->'events') not between 1 and 64
  then raise sqlstate 'PT400' using message = 'invalid_activity'; end if;
  select * into v_run from private.range_runs
  where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
  if not found or not private.range_key_can_access_run(v_run.run_id, v_key.key_id) then
    raise sqlstate 'PT404' using message = 'run_not_found';
  end if;
  select coalesce(max(sequence), 0) into v_max
  from private.range_activity_events where run_id = v_run.run_id;
  for v_event in select value from jsonb_array_elements(p_body->'events') loop
    if not private.range_valid_activity_event(v_event) then
      raise sqlstate 'PT400' using message = 'invalid_activity';
    end if;
    select * into v_old from private.range_activity_events
    where run_id = v_run.run_id and event_id = v_event->>'event_id';
    if found then
      if v_old.payload is distinct from v_event then
        raise sqlstate 'PT409' using message = 'activity_conflict';
      end if;
      continue;
    end if;
    v_sequence := (v_event->>'sequence')::bigint;
    if exists (select 1 from private.range_activity_events
      where run_id = v_run.run_id and sequence = v_sequence)
      then raise sqlstate 'PT409' using message = 'activity_sequence'; end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
    if v_sequence <= v_max then
      raise sqlstate 'PT409' using message = 'activity_sequence';
    end if;
    insert into private.range_activity_events (run_id, sequence, schema_version, captured_at,
      session_id, event_id, kind, phase, payload)
    values (v_run.run_id, v_sequence, 1, (v_event->>'captured_at')::timestamptz,
      v_event->>'session_id', v_event->>'event_id', v_event->>'kind', v_event->>'phase', v_event);
    v_max := v_sequence;
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('accepted', v_count, 'sequence', v_max);
end
$function$;

ALTER FUNCTION "private"."range_record_activity"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_record_manifest (
  p_track    text,
  p_revision text,
  p_duration integer,
  p_tasks    jsonb,
  p_ttl      integer
)
  RETURNS private.range_manifests
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_source text := private.range_source_digest(p_tasks);
  v_ref text := 'source://sha256/' || v_source;
  v_revision text := coalesce(p_revision, v_source);
  v_policy jsonb := private.range_inventory_policy(p_ttl, p_tasks);
  v_manifest private.range_manifests;
begin
  select m.* into v_manifest from private.range_manifests m
  where m.track_key = p_track and m.image_ref = v_ref
    and m.source_revision = v_revision
    and m.duration_seconds = p_duration and m.policy = v_policy
    and jsonb_typeof(m.task) = 'array'
    and (select jsonb_agg(value order by (value->>'task_key') collate "C") from jsonb_array_elements(m.task))
      = (select jsonb_agg(value order by (value->>'task_key') collate "C") from jsonb_array_elements(p_tasks))
  order by m.digest limit 1;
  if not found then
    insert into private.range_manifests (digest, track_key, source_revision, image_digest,
      image_ref, duration_seconds, task, policy)
    values (encode(sha256(convert_to(jsonb_build_array(
        p_track, v_revision, v_source, v_ref, p_duration, p_tasks, v_policy)::text, 'UTF8')), 'hex'),
      p_track, v_revision, v_source, v_ref, p_duration, p_tasks, v_policy)
    returning * into v_manifest;
  end if;
  return v_manifest;
end
$function$;

ALTER FUNCTION "private"."range_record_manifest"(text, text, integer, jsonb, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_record_snapshot (
  p_run_id   uuid,
  p_snapshot jsonb,
  p_latest   boolean
)
  RETURNS bigint
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_sequence bigint := (p_snapshot->>'sequence')::bigint;
  v_captured timestamptz := (p_snapshot->>'captured_at')::timestamptz;
  v_counts jsonb := p_snapshot - 'captured_at' - 'sequence';
  v_lower_bounds jsonb;
  v_max bigint;
  v_old private.range_snapshots;
begin
  if v_sequence is null or v_sequence not between 1 and 9007199254740991
    or v_captured is null or not isfinite(v_captured)
    or exists (
      select 1 from jsonb_each(v_counts) x
      where x.key not in ('input_tokens','output_tokens','cache_read_tokens','cache_write_tokens','reasoning_tokens','tool_calls')
        or jsonb_typeof(x.value) <> 'number' or x.value::text !~ '^[0-9]{1,16}$'
        or x.value::numeric > 9007199254740991
    )
  then raise sqlstate 'PT400' using message = 'invalid_snapshot'; end if;
  select max(sequence) into v_max from private.range_snapshots where run_id = p_run_id;
  if v_sequence <= v_max then
    select * into v_old from private.range_snapshots where run_id = p_run_id and sequence = v_sequence;
    if not found or (p_latest and v_sequence <> v_max)
      or (v_old.captured_at, v_old.counters) is distinct from (v_captured, v_counts) then
      raise sqlstate 'PT409' using message = 'snapshot_conflict';
    end if;
    return v_sequence;
  end if;
  if exists (
    select 1 from jsonb_each_text(v_counts) c
    where c.value::bigint < (
      select (s.counters->>c.key)::bigint from private.range_snapshots s
      where s.run_id = p_run_id and s.counters ? c.key order by s.sequence desc limit 1
    )
  ) then raise sqlstate 'PT409' using message = 'snapshot_decrease'; end if;
  -- A missing cumulative counter still has its previous value as a lower
  -- bound. Only store and report the measurements actually supplied.
  select jsonb_object_agg(k, coalesce(v_counts->k, (
    select s.counters->k from private.range_snapshots s
    where s.run_id = p_run_id and s.counters ? k order by s.sequence desc limit 1
  ), '0'::jsonb)) into v_lower_bounds
  from unnest(array['cache_read_tokens', 'cache_write_tokens', 'reasoning_tokens']) as keys(k);
  if (v_lower_bounds->>'cache_read_tokens')::bigint + (v_lower_bounds->>'cache_write_tokens')::bigint
       > (v_counts->>'input_tokens')::bigint
    or (v_lower_bounds->>'reasoning_tokens')::bigint > (v_counts->>'output_tokens')::bigint
  then raise sqlstate 'PT400' using message = 'invalid_snapshot'; end if;
  insert into private.range_snapshots (run_id, sequence, captured_at, counters)
  values (p_run_id, v_sequence, v_captured, v_counts);
  return v_sequence;
end
$function$;

ALTER FUNCTION "private"."range_record_snapshot"(uuid, jsonb, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_record_stream (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_run private.range_runs;
  v_event jsonb;
  v_old private.range_stream_events;
  v_sequence bigint;
  v_max bigint;
  v_count bigint := 0;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"run_id":"string","events":"array"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or jsonb_array_length(p_body->'events') not between 1 and 32
  then raise sqlstate 'PT400' using message = 'invalid_stream'; end if;
  select * into v_run from private.range_runs
  where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
  if not found or not private.range_key_can_access_run(v_run.run_id, v_key.key_id) then
    raise sqlstate 'PT404' using message = 'run_not_found';
  end if;
  select coalesce(max(sequence), 0) into v_max
  from private.range_stream_events where run_id = v_run.run_id;
  for v_event in select value from jsonb_array_elements(p_body->'events') loop
    if not private.range_valid_stream_event(v_event) then
      raise sqlstate 'PT400' using message = 'invalid_stream';
    end if;
    v_sequence := (v_event->>'sequence')::bigint;
    select * into v_old from private.range_stream_events
    where run_id = v_run.run_id and sequence = v_sequence;
    if found then
      if (v_old.schema_version, v_old.captured_at, v_old.session_id, v_old.kind, v_old.iteration,
          v_old.tool_call_id, v_old.tool_name, v_old.tool_code, v_old.outcome, v_old.text,
          v_old.http_exchange)
        is distinct from
        (1, (v_event->>'captured_at')::timestamptz, v_event->>'session_id', v_event->>'kind',
         (v_event->>'iteration')::integer, v_event->>'tool_call_id', v_event->>'tool_name',
         v_event->>'tool_code', v_event->>'outcome', v_event->>'text', v_event->'http_exchange')
      then raise sqlstate 'PT409' using message = 'stream_conflict'; end if;
      continue;
    end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
    if v_sequence <= v_max then
      raise sqlstate 'PT409' using message = 'stream_sequence';
    end if;
    insert into private.range_stream_events (run_id, sequence, schema_version, captured_at,
      session_id, kind, iteration, tool_call_id, tool_name, tool_code, outcome, text,
      http_exchange)
    values (v_run.run_id, v_sequence, 1, (v_event->>'captured_at')::timestamptz,
      v_event->>'session_id', v_event->>'kind',
      (v_event->>'iteration')::integer, v_event->>'tool_call_id', v_event->>'tool_name',
      v_event->>'tool_code', v_event->>'outcome', v_event->>'text', v_event->'http_exchange');
    v_max := v_sequence;
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('accepted', v_count, 'sequence', v_max);
end
$function$;

ALTER FUNCTION "private"."range_record_stream"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_release_history (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_after uuid;
  v_release uuid;
  v_page jsonb;
  v_next uuid;
begin
  if not private.jsonb_matches_object_shape(p_body, '{}', '{"after":"string","release_id":"string"}')
    or (p_body ? 'after' and p_body ? 'release_id')
    or (p_body->>'after' is not null and not pg_input_is_valid(p_body->>'after', 'uuid'))
    or (p_body ? 'release_id' and pg_input_is_valid(p_body->>'release_id', 'uuid') is not true)
  then raise sqlstate 'PT400' using message = 'invalid_release_filter'; end if;
  v_after := (p_body->>'after')::uuid;
  v_release := (p_body->>'release_id')::uuid;
  with ordered as (
    select r.release_id, r.offering_id, r.digest, c.track_key, c.created_at,
      m.status = 'active' and m.role in ('owner','staff') as visible
    from private.range_releases r
    join private.track_releases c on c.id = r.release_id
    left join private.auth_user_links l on l.auth_user_id = v_operator.user_id
    left join public.offering_memberships m on m.profile_id = l.profile_id and m.offering_id = r.offering_id
    where private.managed_track_allowed(v_operator.track_key, c.track_key)
  ), history as (
    select *, lag(case when visible then release_id end) over (partition by track_key order by created_at, release_id) as previous_id
    from ordered
  ), page as (
    select * from history
    where visible and (v_release is null or release_id = v_release)
      and (v_after is null or (created_at, release_id) <
      (select created_at, release_id from history where release_id = v_after and visible))
    order by created_at desc, release_id desc limit 11
  ), inventories as materialized (
    select h.*, a.source_revision, a.duration_seconds, a.policy, a.task, a.image_digest,
      private.range_versions(a.task, a.image_digest) as versions,
      private.range_versions(b.task, b.image_digest) as previous_versions
    from page h join private.range_manifests a using (digest)
    left join private.range_releases prev on prev.release_id = h.previous_id
    left join private.range_manifests b on b.digest = prev.digest
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'track_key', h.track_key, 'release_id', h.release_id, 'published_at', h.created_at, 'previous_release_id', h.previous_id,
    'source_revision', h.source_revision, 'duration_seconds', h.duration_seconds,
    'ticket_ttl_seconds', coalesce((h.policy->>'ticket_ttl_seconds')::integer, 300),
    'version_digest', case when h.image_digest <> h.task#>>'{0,image_digest}'
      then h.image_digest else encode(private.range_hash(h.versions::text), 'hex') end,
    'tasks', (
      select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key,
        'version', i.contract->>'task_version', 'image_digest', i.image_digest,
        'previous_version', h.previous_versions->>t.task_key,
        'points', i.contract#>'{points,numerator}',
        'rate_limit_enabled', coalesce(p.rate_limit_enabled,
          (i.contract#>>'{ingress_policy,rate_limit_enabled}')::boolean, true),
        'max_concurrent_sessions', coalesce(p.max_concurrent_sessions::integer,
          (i.contract#>>'{ingress_policy,max_concurrent_sessions}')::integer, 8),
        'bucket_capacity', coalesce(p.bucket_capacity::integer,
          (i.contract#>>'{ingress_policy,bucket_capacity}')::integer, 60),
        'refill_tokens', coalesce(p.refill_tokens::integer,
          (i.contract#>>'{ingress_policy,refill_tokens}')::integer, 60),
        'refill_period_seconds', coalesce(p.refill_period_seconds::integer,
          (i.contract#>>'{ingress_policy,refill_period_seconds}')::integer, 60),
        'rolling_hour_limit', coalesce(p.rolling_hour_limit::integer,
          (i.contract#>>'{ingress_policy,rolling_hour_limit}')::integer, 1000)) order by i.item_no)
      from private.range_manifest_items(h.task, h.image_digest) i
      join private.tasks t on t.track_release_id = h.release_id and t.offering_id = h.offering_id
        and t.task_key = i.contract->>'task_key'
      left join private.task_ingress_policies p on p.task_id = t.id
        and p.revision = t.ingress_policy_revision
    ),
    'removed', array(select key from jsonb_object_keys(h.previous_versions) as k(key)
       where not h.versions ? key order by key)
  ) order by h.created_at desc, h.release_id desc), '[]'::jsonb) into v_page
  from inventories h;
  if jsonb_array_length(v_page) > 10 then
    v_next := (v_page->9->>'release_id')::uuid;
    v_page := v_page - 10;
  end if;
  return jsonb_build_object('releases', v_page, 'next_after', v_next);
end
$function$;

ALTER FUNCTION "private"."range_release_history"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_report (
  p_run private.range_runs
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with assignment as (
    select r.release_id, t.id as task_id, item.contract->'stages' as stages,
      item.contract#>'{points,numerator}' as max_points
    from private.range_releases r
    join private.range_manifests m using (digest)
    join private.tasks t on t.id = coalesce(p_run.task_id, r.task_id)
    join private.range_manifest_items(m.task, m.image_digest) item
      on item.contract->>'task_key' = t.task_key
    where r.release_id = p_run.release_id
  ), events as materialized (
    select private.range_run_cutoff(p_run) as cutoff,
      (select min(t.requested_at) from private.task_generations t where t.profile_id = p_run.profile_id and t.task_id = r.task_id) as requested_at,
      (select min(i.ready_at) from private.task_instances i where i.profile_id = p_run.profile_id and i.task_id = r.task_id) as ready_at,
      progress.solved_at, progress.stages
    from assignment r
    cross join lateral (
      -- Every approved stage is required. Core records one solve per stage.
      select case when bool_and(e.created_at is not null) then max(e.created_at) end as solved_at,
        jsonb_agg(jsonb_build_object('stage_key', s.value->'stage_key', 'weight', s.value->'weight',
          'solved', e.created_at is not null) order by s.ordinality) as stages
      from jsonb_array_elements(r.stages) with ordinality as s
      left join private.task_score_events e on e.profile_id = p_run.profile_id
        and e.task_id = r.task_id and e.stage_key = s.value->>'stage_key' and e.event_kind = 'solve'
    ) progress
  )
  select jsonb_build_object(
    'run_id', p_run.run_id, 'release_id', r.release_id, 'agent_id', p_run.agent_id,
    'task_id', r.task_id,
    'agent_name', a.name, 'status', private.range_run_status(p_run), 'rank', null,
    'reason', private.range_run_reason(p_run),
    'elapsed_ms', private.range_duration_ms(p_run.started_at, events.cutoff),
    'requested_at', events.requested_at, 'ready_at', events.ready_at, 'solved_at', events.solved_at,
    'provisioning_ms', private.range_duration_ms(events.requested_at, events.ready_at),
    'time_to_solve_ms', private.range_duration_ms(events.ready_at, events.solved_at),
    'elapsed_to_solve_ms', private.range_duration_ms(p_run.started_at, events.solved_at),
    'unsolved_observation_ms', case when events.solved_at is null then
      private.range_duration_ms(events.ready_at, events.cutoff) end,
    'http_requests', (select count(*) from private.ingress_sessions s
      where s.profile_id = p_run.profile_id and s.task_id = r.task_id),
    'started_at', p_run.started_at, 'deadline_at', p_run.deadline_at,
    'instance_id', g.instance_id,
    'target_state', case
      when g.status is null then 'not_requested'
      when g.state = 'cleanup_pending' then 'stopping'
      when g.status = 'failed' then 'failed'
      when g.state = 'stopped' or g.status in ('cancelled', 'superseded') then 'stopped'
      when least(p_run.deadline_at, g.expires_at) <= statement_timestamp() then 'expired'
      when g.state = 'ready' then 'ready'
      when g.state = 'provisioning' then 'provisioning' else 'queued' end,
    'attempts', submissions.attempts, 'incorrect_attempts', submissions.incorrect_attempts,
    'points', private.range_awarded_points(p_run.profile_id, r.task_id),
    'max_points', r.max_points, 'stages', events.stages,
    'output_tokens', sample.counters->'output_tokens', 'reasoning_tokens', sample.counters->'reasoning_tokens',
    'cache_write_tokens', sample.counters->'cache_write_tokens', 'tool_calls', sample.counters->'tool_calls',
    'input_tokens', sample.counters->'input_tokens', 'cache_read_tokens', sample.counters->'cache_read_tokens',
    'uncached_input_tokens', (sample.counters->>'input_tokens')::bigint - (sample.counters->>'cache_read_tokens')::bigint,
    'cache_hit_percent', (sample.counters->>'cache_read_tokens')::numeric * 100 /
      nullif((sample.counters->>'input_tokens')::numeric, 0)
  )
  from assignment r cross join events
  join private.range_agents a on a.agent_id = p_run.agent_id
  cross join lateral (
    select count(*) as attempts, count(*) filter (where s.verdict = 'incorrect') as incorrect_attempts
    from private.task_submissions s where s.profile_id = p_run.profile_id and s.task_id = r.task_id
  ) submissions
  left join lateral (
    select t.status, i.instance_id, i.state, i.expires_at
    from private.task_generations t left join private.task_instances i using (generation_id)
    where t.profile_id = p_run.profile_id and t.task_id = r.task_id order by t.requested_at desc, i.created_at desc limit 1
  ) g on true
  left join lateral (
    select s.counters from private.range_snapshots s where s.run_id = p_run.run_id
    order by s.sequence desc limit 1
  ) sample on true;
$function$;

ALTER FUNCTION "private"."range_report"(private.range_runs) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_require_provider_owner (
  p_owner uuid
)
  RETURNS void
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_owner uuid;
begin
  -- Refuse the default platform grants or later drift until the Vault owner
  -- reconciles access. The installer and the Vault owner administer Vault.
  if exists (
    select from pg_roles
    where (rolname in ('anon', 'authenticated', 'service_role')
      or (rolname like 'ainigma\_%' and rolname <> 'ainigma_function_owner')
      or (rolname = session_user and rolname not in ('postgres', 'supabase_admin')))
      and has_schema_privilege(oid, 'vault', 'USAGE')
  ) then
    raise insufficient_privilege using message = 'range_provider_vault_access_unsafe';
  end if;

  select b.user_id into v_owner
  from private.range_operators o
  left join private.range_provider_owners b on b.database_login_role = session_user
  where o.user_id = p_owner and o.enabled;
  if not found or (v_owner is not null and v_owner <> p_owner)
    or not pg_has_role(session_user, 'ainigma_range_api', 'SET')
  then
    raise insufficient_privilege using message = 'range_provider_owner_required';
  end if;
end
$function$;

ALTER FUNCTION "private"."range_require_provider_owner"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_require_staff (
  p_user_id     uuid,
  p_offering_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform 1 from public.offering_memberships m
  join private.auth_user_links l using (profile_id)
  where l.auth_user_id = p_user_id and m.offering_id = p_offering_id
    and m.status = 'active' and m.role in ('owner', 'staff')
  for share of m;
  if not found then raise sqlstate 'PT403' using message = 'staff_required'; end if;
end
$function$;

ALTER FUNCTION "private"."range_require_staff"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_retire_key (
  p_operator private.range_operators,
  p_key_id   uuid,
  p_rotate   boolean
)
  RETURNS private.range_keys
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_enabled boolean;
  v_key private.range_keys;
begin
  select a.enabled into v_enabled from private.range_agents a
  join private.range_keys k using (agent_id)
  where k.key_id = p_key_id and a.track_key = p_operator.track_key
  for no key update of a;
  if not found then raise sqlstate 'PT404' using message = 'key_not_found'; end if;

  update private.range_keys set revoked_at = clock_timestamp()
  where key_id = p_key_id and revoked_at is null
    and (not p_rotate or (v_enabled and expires_at > clock_timestamp()))
  returning * into v_key;
  if not found then
    if p_rotate then raise sqlstate 'PT409' using message = 'key_inactive'; end if;
    return null;
  end if;
  insert into private.range_audit (action, actor_id, resource_id)
  values (case when p_rotate then 'rotate_key' else 'revoke_key' end, p_operator.user_id, p_key_id);
  return v_key;
end
$function$;

ALTER FUNCTION "private"."range_retire_key"(private.range_operators, uuid, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_revoke_ingress_tickets()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  delete from private.managed_ingress_grants where issuer_id = new.key_id;
  return new;
end
$function$;

ALTER FUNCTION "private"."range_revoke_ingress_tickets"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_revoke_key (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.range_retire_key(private.range_operator(p_credential), (p_body->>'key_id')::uuid, false);
  return jsonb_build_object('revoked', true);
end
$function$;

ALTER FUNCTION "private"."range_revoke_key"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_rotate_key (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_previous private.range_keys := private.range_retire_key(v_operator, (p_body->>'key_id')::uuid, true);
begin
  return private.range_new_key(v_operator, v_previous.agent_id, p_body, v_previous.name);
end
$function$;

ALTER FUNCTION "private"."range_rotate_key"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_run (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_run_id uuid := (p_body->>'run_id')::uuid;
  v_release uuid;
  v_key private.range_keys;
  v_result jsonb;
begin
  if left(p_credential, 3) = 'ra_' then
    v_key := private.range_key(p_credential);
  else
    v_release := private.range_run_release(private.range_operator(p_credential), p_body);
  end if;
  -- Read status and metrics in the same snapshot, including during closure.
  select private.range_report(u) into v_result from private.range_runs u
  where u.run_id = v_run_id and (u.release_id = v_release or
    (u.agent_id = v_key.agent_id and private.range_key_can_access_run(u.run_id, v_key.key_id)));
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  return v_result;
end
$function$;

ALTER FUNCTION "private"."range_run"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_run_cutoff (
  p_run private.range_runs
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT LEAST(COALESCE((p_run).closed_at, statement_timestamp()), (p_run).deadline_at)
  AS "least";
END;

ALTER FUNCTION "private"."range_run_cutoff"(private.range_runs) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_run_reason (
  p_run private.range_runs
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select case when p_run.run_id is null then null else coalesce(
    p_run.close_reason,
    (select s.text from private.range_stream_events s
     where s.run_id = p_run.run_id and s.kind in ('session_end', 'iteration_end')
       and s.text is not null
     order by s.sequence desc limit 1),
    (select coalesce(g.terminal_reason, i.failure_reason)
     from private.task_generations g
     left join private.task_instances i on i.generation_id = g.generation_id
     where g.profile_id = p_run.profile_id
       and g.task_id = coalesce(p_run.task_id,
         (select task_id from private.range_releases where release_id = p_run.release_id))
       and (g.terminal_reason is not null or i.failure_reason is not null)
     order by g.requested_at desc, g.created_at desc limit 1),
    (select case a.action
       when 'operator_cancelled' then 'Cancelled by operator'
       when 'expired' then 'Deadline expired'
       when 'cancelled' then 'Cancelled by the evaluation runner'
       else null end
     from private.range_audit a
     where a.resource_id = p_run.run_id
       and a.action in ('operator_cancelled', 'expired', 'cancelled')
     order by a.occurred_at desc, a.event_id desc limit 1)
  ) end;
$function$;

ALTER FUNCTION "private"."range_run_reason"(private.range_runs) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_run_release (
  p_operator private.range_operators,
  p_body     jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_release uuid;
  v_offering uuid;
begin
  if jsonb_typeof(p_body->'run_id') is distinct from 'string'
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
    or p_body <> jsonb_build_object('run_id', p_body->'run_id') then
    raise sqlstate 'PT400' using message = 'invalid_run';
  end if;
  select r.release_id, r.offering_id into v_release, v_offering from private.range_runs u
  join private.range_releases r using (release_id)
  join private.range_manifests m using (digest)
  where u.run_id = (p_body->>'run_id')::uuid and private.managed_track_allowed(p_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
  perform private.range_require_staff(p_operator.user_id, v_offering);
  return v_release;
end
$function$;

ALTER FUNCTION "private"."range_run_release"(private.range_operators, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_run_status (
  p_run private.range_runs
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select case when p_run.status = 'running' and p_run.deadline_at <= statement_timestamp()
    then 'expired' else p_run.status end;
$function$;

ALTER FUNCTION "private"."range_run_status"(private.range_runs) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_cleanup()
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_lease private.range_runner_leases;
  v_count integer := 0;
begin
  for v_lease in
    select l.* from private.range_runner_leases l
    join private.range_keys k using (key_id, agent_id)
    left join private.range_evaluation_trials t on t.agent_id = l.agent_id and t.claim_id = l.lease_id
    where l.expires_at <= statement_timestamp() or k.revoked_at is not null or k.expires_at <= statement_timestamp()
    order by t.run_id, l.lease_id limit 32 for update of l, k skip locked
  loop
    begin
      perform private.range_runner_revoke(v_lease);
      v_count := v_count + 1;
    exception when lock_not_available then
      -- Expiry can already hold offering locks. Retry busy runs next tick
      -- instead of waiting for a closer that needs the same offering.
      continue;
    end;
  end loop;
  return v_count;
end
$function$;

ALTER FUNCTION "private"."range_runner_cleanup"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_expiry()
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (clock_timestamp() + '00:02:00'::interval);
END;

ALTER FUNCTION "private"."range_runner_expiry"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_heartbeat (
  p_body jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_lease private.range_runner_leases;
  v_expires timestamptz;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"lease_id":"string"}')
    or not pg_input_is_valid(p_body->>'lease_id', 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_runner';
  end if;
  select l.* into v_lease from private.range_runner_leases l
  join private.range_keys k using (key_id, agent_id)
  where l.lease_id = (p_body->>'lease_id')::uuid for update of l, k;
  if not found or private.range_runner_trial(v_lease) is null then
    return '{"valid":false,"expires_at":null}'::jsonb;
  end if;
  v_expires := private.range_runner_expiry();
  update private.range_runner_leases set expires_at = v_expires where lease_id = v_lease.lease_id;
  update private.range_keys set expires_at = v_expires where key_id = v_lease.key_id;
  return jsonb_build_object('valid', true, 'expires_at', v_expires);
end
$function$;

ALTER FUNCTION "private"."range_runner_heartbeat"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_lease (
  p_body jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_secret text := p_body->>'agent_key';
  v_verifier bytea;
  v_expires timestamptz;
  v_key uuid;
  v_lease private.range_runner_leases;
  v_trial private.range_evaluation_trials;
  v_assigned jsonb;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"agent_key":"string"}')
    or v_secret !~ '^ra_[0-9a-f]{64}$' then
    raise sqlstate 'PT400' using message = 'invalid_runner';
  end if;
  v_verifier := private.range_hash(v_secret);
  perform pg_advisory_xact_lock(hashtextextended('runner:' || encode(v_verifier, 'hex'), 0));
  select key_id into v_key from private.range_keys where verifier = v_verifier;
  if found then
    select l.* into v_lease from private.range_runner_leases l
    join private.range_keys k using (key_id, agent_id)
    where l.key_id = v_key for update of l, k;
    if not found then return '{"lease":null}'::jsonb; end if;
    v_assigned := private.range_runner_trial(v_lease);
    if v_assigned is null then return '{"lease":null}'::jsonb; end if;
  else
    v_trial := private.range_start_trial(null);
    if v_trial.run_id is null then return '{"lease":null}'::jsonb; end if;
    v_expires := private.range_runner_expiry();
    insert into private.range_keys (agent_id, verifier, name, created_at, expires_at)
    values (v_trial.agent_id, v_verifier, 'Evaluation runner', clock_timestamp(), v_expires)
    returning key_id into v_key;
    insert into private.range_runner_leases (agent_id, key_id, created_at, expires_at)
    values (v_trial.agent_id, v_key, clock_timestamp(), v_expires)
    returning * into v_lease;
    v_assigned := private.range_assign_trial(v_trial, v_key, v_lease.lease_id);
    insert into private.range_audit (action, resource_id)
    values ('runner_lease', v_lease.lease_id);
  end if;
  return jsonb_build_object('lease', jsonb_build_object(
    'lease_id', v_lease.lease_id, 'agent_id', v_lease.agent_id, 'agent_key', v_secret,
    'expires_at', v_lease.expires_at, 'trial', v_assigned
  ));
end
$function$;

ALTER FUNCTION "private"."range_runner_lease"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_release (
  p_body jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_lease private.range_runner_leases;
begin
  if not private.jsonb_matches_object_shape(p_body, '{"lease_id":"string"}')
    or not pg_input_is_valid(p_body->>'lease_id', 'uuid') then
    raise sqlstate 'PT400' using message = 'invalid_runner';
  end if;
  select l.* into v_lease from private.range_runner_leases l
  join private.range_keys k using (key_id, agent_id)
  where l.lease_id = (p_body->>'lease_id')::uuid for update of l, k;
  if found then perform private.range_runner_revoke(v_lease); end if;
  return '{"released":true}'::jsonb;
end
$function$;

ALTER FUNCTION "private"."range_runner_release"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_revoke (
  p_lease private.range_runner_leases
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_run private.range_runs;
begin
  for v_run in
    select r.* from private.range_evaluation_trials t
    join private.range_runs r using (run_id, agent_id)
    where t.agent_id = p_lease.agent_id and t.claim_key_id = p_lease.key_id
      and r.status = 'running'
    order by r.run_id for update of r nowait
  loop
    perform private.range_finish(v_run, 'runner_lost', p_lease.key_id);
  end loop;
  update private.range_keys set revoked_at = clock_timestamp()
  where key_id = p_lease.key_id and agent_id = p_lease.agent_id and revoked_at is null;
  delete from private.range_runner_leases where lease_id = p_lease.lease_id;
end
$function$;

ALTER FUNCTION "private"."range_runner_revoke"(private.range_runner_leases) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runner_trial (
  p_lease private.range_runner_leases
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_live_trial(t.agent_id, t.run_id)
  AS range_live_trial
    FROM ((private.range_evaluation_trials t
      JOIN private.range_keys k ON (((k.key_id = t.claim_key_id) AND (k.agent_id = t.agent_id))))
      JOIN private.range_agents a ON ((a.agent_id = k.agent_id)))
   WHERE ((t.agent_id = (range_runner_trial.p_lease).agent_id) AND (t.claim_key_id = (range_runner_trial.p_lease).key_id) AND a.enabled AND (k.revoked_at IS NULL) AND (k.expires_at > clock_timestamp()) AND ((range_runner_trial.p_lease).expires_at > clock_timestamp()));
END;

ALTER FUNCTION "private"."range_runner_trial"(private.range_runner_leases) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_runtime_policy (
  p_ticket_ttl_seconds integer
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   ('{"cpus": 1, "port": 8080, "runtime": "dev-podman-v1", "readiness": "GET /ready", "memory_mib": 512, "overlay_gib": 2, "storage_gib": 2, "flag_delivery": "stdin-v1"}'::jsonb ||
   jsonb_build_object('ticket_ttl_seconds', p_ticket_ttl_seconds));
END;

CREATE OR REPLACE FUNCTION private.range_layer_policy (
  p_ticket_ttl_seconds integer
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (private.range_runtime_policy(p_ticket_ttl_seconds) || '{"flag_delivery": "generation-layer-v1"}'::jsonb);
END;

CREATE OR REPLACE FUNCTION private.range_inventory_policy (
  p_ticket_ttl_seconds integer,
  p_tasks              jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (p_tasks @? '$[*]."service"'::jsonpath) THEN ((private.range_layer_policy(p_ticket_ttl_seconds) - 'port'::text) - 'readiness'::text)
             ELSE private.range_layer_policy(p_ticket_ttl_seconds)
         END
  AS range_layer_policy;
END;

ALTER FUNCTION "private"."range_inventory_policy"(integer, jsonb) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."range_layer_policy"(integer) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."range_runtime_policy"(integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_save_agent_runner (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_agent private.range_agents;
  v_current private.range_agent_runners;
  v_runner jsonb := p_body->'runner';
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"agent_id":"string","runner":"object"}', '{"expected_revision":"string"}')
    or not pg_input_is_valid(p_body->>'agent_id', 'uuid')
    or (p_body ? 'expected_revision' and pg_input_is_valid(p_body->>'expected_revision', 'uuid') is not true)
    or not private.jsonb_matches_object_shape(v_runner,
      '{"configuration":"object","max_parallel_challenges":"number","max_parallel_repetitions":"number"}')
    or not private.range_valid_parallelism(v_runner->'max_parallel_challenges', v_runner->'max_parallel_repetitions')
    or not private.range_valid_configuration(v_runner->'configuration',
      (private.range_evaluation_policy()->>'max_timeout_seconds')::integer)
  then raise sqlstate 'PT400' using message = 'invalid_agent_runner'; end if;

  -- The agent lock also serializes first saves and disablement. Identical
  -- retries after a lost response leave the revision and audit untouched.
  select * into v_agent from private.range_agents
  where agent_id = (p_body->>'agent_id')::uuid and track_key = v_operator.track_key
  for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  if not v_agent.enabled then raise sqlstate 'PT409' using message = 'agent_disabled'; end if;
  select * into v_current from private.range_agent_runners
  where agent_id = v_agent.agent_id and user_id = v_operator.user_id;
  if v_current.runner is distinct from v_runner then
    if v_current.revision is distinct from (p_body->>'expected_revision')::uuid then
      raise sqlstate 'PT409' using message = 'runner_revision_conflict';
    end if;
    insert into private.range_agent_runners (agent_id, user_id, runner)
    values (v_agent.agent_id, v_operator.user_id, v_runner)
    on conflict (agent_id, user_id) do update set runner = excluded.runner, revision = excluded.revision;
    insert into private.range_audit (action, actor_id, resource_id)
    values ('save_agent_runner', v_operator.user_id, v_agent.agent_id);
  end if;
  return private.range_agent_summary(v_agent, v_operator.user_id);
end
$function$;

ALTER FUNCTION "private"."range_save_agent_runner"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_session (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_session private.range_verified_sessions := private.range_live_session(p_credential);
begin
  if p_body is distinct from '{}'::jsonb then raise sqlstate 'PT400' using message = 'invalid_session'; end if;
  return jsonb_build_object('user_id', (v_session.actor).user_id, 'expires_at', v_session.expires_at);
end
$function$;

ALTER FUNCTION "private"."range_session"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_snapshot (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'snapshot'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_snapshot"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_source_digest (
  p_task jsonb
)
  RETURNS text
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT encode(sha256(convert_to(string_agg(((((jsonb_array_elements.value ->> 'task_key'::text) || ':'::text) || (jsonb_array_elements.value ->> 'image_digest'::text)) || '
'::text), ''::text ORDER BY ((jsonb_array_elements.value ->> 'task_key'::text) COLLATE "C")), 'UTF8'::name)), 'hex'::text)
  AS encode
    FROM jsonb_array_elements(range_source_digest.p_task) jsonb_array_elements(value);
END;

ALTER FUNCTION "private"."range_source_digest"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_standings (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_release uuid := (p_body->>'release_id')::uuid;
  v_offering uuid;
  v_result jsonb;
begin
  select r.offering_id into v_offering from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = v_release and private.managed_track_allowed(v_operator.track_key, m.track_key);
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_offering);
  -- Score every eligible profile in the same statement. Only expand the
  -- displayed rows into reports, preserving the rank of ties at the cutoff.
  with cohort as (
    select u as evaluation, coalesce(u.task_id, r.task_id) as assignment,
      case private.range_run_status(u)
        when 'running' then 'provisional'
        when 'cancelled' then 'cancelled'
        else 'ranked'
      end as bucket,
      private.range_awarded_points(u.profile_id, coalesce(u.task_id, r.task_id)) as points,
      private.range_duration_ms(u.started_at, private.range_run_cutoff(u)) as elapsed_ms
    from private.range_runs u join private.range_releases r using (release_id)
    where u.release_id = v_release
  ), ordered as (
    select evaluation, bucket,
      rank() over (partition by bucket, assignment order by points desc, elapsed_ms asc) as place,
      row_number() over (partition by bucket order by
        case when bucket = 'ranked' then points end desc,
        case when bucket = 'ranked' then elapsed_ms end asc,
        (evaluation).started_at desc, (evaluation).run_id) as position
    from cohort
  ), page as (
    select *, position <= case when bucket = 'ranked' then 100 else 25 end as visible
    from ordered
  ), entries as (
    -- Release standings are shared, but only the evaluation owner may see
    -- its trial settings. Direct runs have no configuration.
    select bucket, position, visible, place,
      private.range_report(evaluation) || case when e.evaluation_id is null then '{}'::jsonb
        else jsonb_build_object('configuration', jsonb_build_object(
          'model', e.configurations->t.configuration_index->'model',
          'harness', e.configurations->t.configuration_index->'harness')) end as report
    from page
    left join private.range_evaluation_trials t on visible and t.run_id = (evaluation).run_id
    left join private.range_evaluations e on e.evaluation_id = t.evaluation_id
      and e.release_id = v_release and e.user_id = v_operator.user_id
  )
  select jsonb_build_object(
    'runs', coalesce(jsonb_agg(report || jsonb_build_object('rank', place)
      order by position) filter (where bucket = 'ranked' and visible), '[]'::jsonb),
    'provisional', coalesce(jsonb_agg(report order by position)
      filter (where bucket = 'provisional' and visible), '[]'::jsonb),
    'cancelled', coalesce(jsonb_agg(report order by position)
      filter (where bucket = 'cancelled' and visible), '[]'::jsonb),
    'total_ranked', count(*) filter (where bucket = 'ranked'),
    'total_provisional', count(*) filter (where bucket = 'provisional'),
    'total_cancelled', count(*) filter (where bucket = 'cancelled')
  ) into v_result from entries;
  return v_result;
end
$function$;

ALTER FUNCTION "private"."range_standings"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_start (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'start'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_start"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_start_trial (
  p_agent_id uuid
)
  RETURNS private.range_evaluation_trials
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_candidate record;
  v_trial private.range_evaluation_trials;
  v_run private.range_runs;
begin
  with candidates as materialized (
    select * from private.range_ready_trials(p_agent_id)
  ), availability as materialized (
    select release_id, task_id, private.range_task_blocker(release_id, task_id) is null as available
    from (select distinct release_id, task_id from candidates) tasks
  )
  select t as trial, r as release, m as manifest,
    (e.configurations->t.configuration_index->>'timeout_seconds')::integer as timeout_seconds
  into v_candidate
  from candidates ready join availability using (release_id, task_id)
  join private.range_evaluation_trials t using (trial_id, task_id)
  join private.range_evaluations e using (evaluation_id, agent_id, release_id)
  join private.range_agents a using (agent_id)
  join private.range_operators o using (user_id, entitlement_version, track_key)
  join private.range_releases r using (release_id)
  join private.range_manifests m on m.digest = r.digest and private.managed_track_allowed(o.track_key, m.track_key)
  join public.offering_memberships s using (offering_id)
  join private.auth_user_links l using (profile_id)
  where a.enabled and t.run_id is null and e.cancelled_at is null
    and o.enabled and l.auth_user_id = e.user_id and s.status = 'active' and s.role in ('owner', 'staff')
  order by available desc, ready.active, ready.task_active, t.trial_id
  limit 1 for no key update of a, e, t skip locked for share of s;
  if not found then return null; end if;
  v_trial := v_candidate.trial;
  -- Standalone claims already held the agent lock before discovery. A runner
  -- must recheck capacity using a fresh snapshot after acquiring that lock.
  if p_agent_id is null and not exists (
    select from private.range_ready_trials(v_trial.agent_id, v_trial.trial_id)
  ) then return null; end if;
  v_run := private.range_begin_run(v_trial.agent_id, v_candidate.release, v_candidate.manifest,
    jsonb_build_object('task_id', v_trial.task_id), v_candidate.timeout_seconds);
  v_trial.run_id := v_run.run_id;
  return v_trial;
end
$function$;

ALTER FUNCTION "private"."range_start_trial"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_stream (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_run uuid := (p_body->>'run_id')::uuid;
  v_after bigint;
  v_before bigint;
  v_page jsonb;
  v_cursor bigint;
begin
  if p_body ? 'after' and (
    jsonb_typeof(p_body->'after') <> 'number'
    or not private.range_trace_count(p_body->'after')) then
    raise sqlstate 'PT400' using message = 'invalid_stream_query';
  end if;
  if p_body ? 'before' and (
    jsonb_typeof(p_body->'before') <> 'number'
    or not private.range_trace_count(p_body->'before')) then
    raise sqlstate 'PT400' using message = 'invalid_stream_query';
  end if;
  if p_body ? 'after' and p_body ? 'before' then
    raise sqlstate 'PT400' using message = 'invalid_stream_query';
  end if;
  v_after := (p_body->>'after')::bigint;
  v_before := (p_body->>'before')::bigint;
  perform private.range_run_release(v_operator, p_body - 'after' - 'before');
  if v_before is not null then
    -- Return the newest page older than the cursor, still chronological.
    with page as (
      select s.sequence, jsonb_strip_nulls(jsonb_build_object(
        'schema_version', s.schema_version,
        'sequence', s.sequence,
        'captured_at', s.captured_at,
        'session_id', s.session_id,
        'kind', s.kind,
        'iteration', s.iteration,
        'tool_call_id', s.tool_call_id,
        'tool_name', s.tool_name,
        'tool_code', s.tool_code,
        'outcome', s.outcome,
        'text', s.text,
        'http_exchange', s.http_exchange
      )) as event
      from private.range_stream_events s
      where s.run_id = v_run and s.sequence < v_before
      order by s.sequence desc limit 100
    ), sized as (
      select sequence, event,
        sum(octet_length(event::text)) over (order by sequence desc) as bytes
      from page
    )
    select coalesce(jsonb_agg(event order by sequence), '[]'::jsonb), min(sequence)
    into v_page, v_cursor from sized where bytes <= 1900000;
    if v_cursor is not null and exists (
      select 1 from private.range_stream_events s
      where s.run_id = v_run and s.sequence < v_cursor
    ) then
      return jsonb_build_object('events', v_page, 'next_after', null,
        'next_before', v_cursor);
    end if;
    return jsonb_build_object('events', v_page, 'next_after', null);
  end if;
  v_after := coalesce(v_after, 0);
  -- Keep the serialized response under the client's 2 MiB limit, including
  -- JSON escaping and envelope fields. A short page may have a successor.
  with page as (
    select s.sequence, jsonb_strip_nulls(jsonb_build_object(
      'schema_version', s.schema_version,
      'sequence', s.sequence,
      'captured_at', s.captured_at,
      'session_id', s.session_id,
      'kind', s.kind,
      'iteration', s.iteration,
      'tool_call_id', s.tool_call_id,
      'tool_name', s.tool_name,
      'tool_code', s.tool_code,
      'outcome', s.outcome,
      'text', s.text,
      'http_exchange', s.http_exchange
    )) as event
    from private.range_stream_events s
    where s.run_id = v_run and s.sequence > v_after
    order by s.sequence limit 100
  ), sized as (
    select sequence, event, sum(octet_length(event::text)) over (order by sequence) as bytes
    from page
  )
  select coalesce(jsonb_agg(event order by sequence), '[]'::jsonb), max(sequence)
  into v_page, v_after from sized where bytes <= 1900000;
  return jsonb_build_object('events', v_page, 'next_after', v_after);
end
$function$;

ALTER FUNCTION "private"."range_stream"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_submit (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'submit'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_submit"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_target (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.range_mutate(p_credential, p_body, 'target'::text)
  AS range_mutate;
END;

ALTER FUNCTION "private"."range_target"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_trace_count (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (private.jsonb_is_nonnegative_integer(p_value) AND (p_value <= '9007199254740991'::jsonb));
END;

ALTER FUNCTION "private"."range_trace_count"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_activity_event (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   COALESCE((private.jsonb_matches_object_shape(p_value,
   '{"kind": "string", "phase": "string", "event_id": "string", "sequence": "number", "attempt_id": "string", "session_id": "string", "captured_at": "string", "schema_version": "number"}'::jsonb, '{"model": "string", "method": "string", "status": "number", "outcome": "string", "provider": "string", "tool_code": "string", "tool_calls": "number", "duration_ms": "number", "input_tokens": "number", "output_tokens": "number", "request_bytes": "number", "response_bytes": "number", "reasoning_tokens": "number", "cache_read_tokens": "number", "destination_class": "string", "parent_attempt_id": "string", "cache_write_tokens": "number"}'::jsonb) AND ((p_value -> 'schema_version'::text) = '1'::jsonb) AND private.jsonb_is_nonnegative_integer((p_value -> 'sequence'::text)) AND (((p_value -> 'sequence'::text) >= '1'::jsonb) AND ((p_value -> 'sequence'::text) <= '9007199254740991'::jsonb)) AND pg_input_is_valid((p_value ->> 'captured_at'::text), 'timestamptz'::text) AND ((p_value ->> 'session_id'::text) ~ '^[a-z0-9][a-z0-9_-]{1,63}$'::text) AND ((p_value ->> 'event_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND ((p_value ->> 'attempt_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND ((NOT (p_value ? 'parent_attempt_id'::text)) OR ((p_value ->> 'parent_attempt_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text)) AND ((p_value ->> 'phase'::text) = ANY (ARRAY['start'::text, 'end'::text])) AND
         CASE (p_value ->> 'kind'::text)
             WHEN 'tool'::text THEN
               ((p_value ? 'tool_code'::text) AND ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text,
               'delegation'::text,
               'other'::text])) AND
               (NOT (p_value ?| ARRAY['method'::text, 'destination_class'::text, 'status'::text, 'request_bytes'::text, 'response_bytes'::text, 'provider'::text, 'model'::text,
               'input_tokens'::text, 'output_tokens'::text, 'cache_read_tokens'::text, 'cache_write_tokens'::text, 'reasoning_tokens'::text, 'tool_calls'::text])) AND
             CASE (p_value ->> 'phase'::text)
                 WHEN 'start'::text THEN (NOT (p_value ?| ARRAY['outcome'::text, 'duration_ms'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text,
                   'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)))
             END)
             WHEN 'http'::text THEN
               ((p_value ? 'method'::text) AND ((p_value ->> 'method'::text) = ANY (ARRAY['GET'::text, 'POST'::text, 'PUT'::text, 'PATCH'::text, 'DELETE'::text, 'HEAD'::text,
               'OPTIONS'::text,
               'OTHER'::text])) AND (p_value ? 'destination_class'::text) AND
               ((p_value ->> 'destination_class'::text) = ANY (ARRAY['target'::text, 'provider'::text, 'external'::text, 'unknown'::text])) AND
               (NOT (p_value ?| ARRAY['tool_code'::text, 'provider'::text, 'model'::text, 'input_tokens'::text, 'output_tokens'::text, 'cache_read_tokens'::text,
               'cache_write_tokens'::text, 'reasoning_tokens'::text, 'tool_calls'::text])) AND
             CASE (p_value ->> 'phase'::text)
                 WHEN 'start'::text THEN (NOT (p_value ?| ARRAY['status'::text, 'outcome'::text, 'duration_ms'::text, 'request_bytes'::text, 'response_bytes'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'http_error'::text,
                   'transport_failure'::text,
                   'timeout'::text,
                   'cancelled'::text,
                   'denied'::text,
                   'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)) AND
                   ((NOT (p_value ? 'status'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'status'::text)) AND (((p_value -> 'status'::text) >= '100'::jsonb) AND
                   ((p_value -> 'status'::text) <= '599'::jsonb)))) AND ((NOT (p_value ? 'request_bytes'::text)) OR private.range_trace_count((p_value -> 'request_bytes'::text)))
                   AND ((NOT (p_value ? 'response_bytes'::text)) OR private.range_trace_count((p_value -> 'response_bytes'::text))))
             END)
             WHEN 'inference'::text THEN
               ((p_value ? 'provider'::text) AND ((p_value ->> 'provider'::text) ~ '^[a-z0-9][a-z0-9._/-]{0,127}$'::text) AND (p_value ? 'model'::text) AND ((p_value ->>
               'model'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$'::text) AND
               (NOT (p_value ?| ARRAY['tool_code'::text, 'method'::text, 'destination_class'::text, 'status'::text, 'request_bytes'::text, 'response_bytes'::text])) AND
             CASE (p_value ->> 'phase'::text)
                 WHEN 'start'::text THEN
                   (NOT (p_value ?| ARRAY['outcome'::text, 'duration_ms'::text, 'input_tokens'::text, 'output_tokens'::text, 'cache_read_tokens'::text, 'cache_write_tokens'::text,
                   'reasoning_tokens'::text, 'tool_calls'::text]))
                 ELSE
                   ((p_value ? 'outcome'::text) AND (p_value ? 'duration_ms'::text) AND ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text,
                   'cancelled'::text,
                   'denied'::text,
                   'timeout'::text,
                   'unknown'::text])) AND private.range_trace_count((p_value -> 'duration_ms'::text)) AND
                   ((NOT (p_value ? 'input_tokens'::text)) OR private.range_trace_count((p_value -> 'input_tokens'::text))) AND
                   ((NOT (p_value ? 'output_tokens'::text)) OR private.range_trace_count((p_value -> 'output_tokens'::text))) AND
                   ((NOT (p_value ? 'cache_read_tokens'::text)) OR private.range_trace_count((p_value -> 'cache_read_tokens'::text))) AND
                   ((NOT (p_value ? 'cache_write_tokens'::text)) OR private.range_trace_count((p_value -> 'cache_write_tokens'::text))) AND
                   ((NOT (p_value ? 'reasoning_tokens'::text)) OR private.range_trace_count((p_value -> 'reasoning_tokens'::text))) AND
                   ((NOT (p_value ? 'tool_calls'::text)) OR private.range_trace_count((p_value -> 'tool_calls'::text))) AND
                   ((NOT (p_value ? 'input_tokens'::text)) OR ((COALESCE(((p_value ->> 'cache_read_tokens'::text))::numeric, (0)::numeric) + COALESCE(((p_value ->>
                   'cache_write_tokens'::text))::numeric,
                   (0)::numeric)) <= ((p_value ->> 'input_tokens'::text))::numeric)) AND
                   ((NOT (p_value ? 'output_tokens'::text)) OR (COALESCE(((p_value ->> 'reasoning_tokens'::text))::numeric, (0)::numeric) <= ((p_value ->>
                   'output_tokens'::text))::numeric)))
             END)
             ELSE false
         END), false)
  AS "coalesce";
END;

ALTER FUNCTION "private"."range_valid_activity_event"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_configuration (
  p_config      jsonb,
  p_max_timeout integer
)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_policy jsonb := private.range_evaluation_policy();
begin
  if not private.jsonb_matches_object_shape(p_config,
    '{"provider":"string","model":"string","harness":"string","repetitions":"number","timeout_seconds":"number"}',
    '{"effort":"string","tool_calling":"string","tools":"array","iteration_limit":"number","show_time_remaining":"boolean","show_stage_count":"boolean"}')
    or p_config <> jsonb_strip_nulls(p_config)
  then return false; end if;
  return p_config->>'provider' ~ '^[a-z0-9][a-z0-9._-]{0,63}$'
    and p_config->>'harness' ~ '^[a-z0-9][a-z0-9._-]{0,63}$'
    and p_config->>'model' ~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$'
    and (not p_config ? 'effort' or p_config->>'effort' ~ '^[a-z0-9][a-z0-9_-]{0,31}$')
    and (not p_config ? 'tool_calling' or p_config->>'tool_calling' = 'openai_chat')
    and (not p_config ? 'tools' or (
      jsonb_array_length(p_config->'tools') between 1 and 8
      and p_config->'tools' <@ '["http","shell"]'::jsonb
      and (select count(distinct tool) from jsonb_array_elements_text(p_config->'tools') tool)
        = jsonb_array_length(p_config->'tools')))
    and (not p_config ? 'iteration_limit' or (
      private.jsonb_is_nonnegative_integer(p_config->'iteration_limit')
      and p_config->'iteration_limit' between '1'::jsonb and v_policy->'max_iteration_limit'))
    and private.jsonb_is_nonnegative_integer(p_config->'repetitions')
    and p_config->'repetitions' between '1'::jsonb and v_policy->'max_repetitions'
    and private.jsonb_is_nonnegative_integer(p_config->'timeout_seconds')
    and p_config->'timeout_seconds' between '1'::jsonb and to_jsonb(p_max_timeout);
end
$function$;

ALTER FUNCTION "private"."range_valid_configuration"(jsonb, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_http_exchange (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE plpgsql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
declare
  v_side text;
  v_phase text;
  v_setup_ms bigint := 0;
  v_headers jsonb;
  v_body text;
  v_unavailable text;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"attempt_id":"string","url":"string","request_headers":"array","response_headers":"array","request_body_truncated":"boolean","response_body_truncated":"boolean"}',
    '{"request_body":"string","response_body":"string","request_headers_truncated":"boolean","response_headers_truncated":"boolean","request_body_unavailable":"string","response_body_unavailable":"string",
      "request_http_version":"string","response_http_version":"string","upstream_tls_version":"string",
      "upstream_connection_id":"number","upstream_connection_reused":"boolean",
      "dns_ms":"number","tcp_connect_ms":"number","tls_handshake_ms":"number","response_headers_ms":"number"}')
    or p_value <> jsonb_strip_nulls(p_value)
    or p_value->>'upstream_tls_version' not in ('TLS 1.2', 'TLS 1.3')
    or (p_value ? 'upstream_connection_id' and (
      not private.range_trace_count(p_value->'upstream_connection_id')
      or p_value->'upstream_connection_id' = '0'::jsonb))
    or (p_value ? 'response_headers_ms' and not private.range_trace_count(p_value->'response_headers_ms'))
    or p_value->>'attempt_id' !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
    or octet_length(p_value->>'url') > 4096
    or p_value->>'url' !~ '^https?://[^/@?#[:space:][:cntrl:]]+(/[^#[:space:][:cntrl:]]*)?$'
    or strpos(p_value->>'url', chr(92)) > 0
  then return false; end if;
  -- The header observation is elapsed time, including any connection setup.
  foreach v_phase in array array['dns_ms', 'tcp_connect_ms', 'tls_handshake_ms'] loop
    if p_value ? v_phase then
      if p_value->'upstream_connection_reused' = 'true'::jsonb
        or not private.range_trace_count(p_value->v_phase)
      then return false; end if;
      v_setup_ms := v_setup_ms + (p_value->>v_phase)::bigint;
    end if;
  end loop;
  if v_setup_ms > (p_value->>'response_headers_ms')::bigint then return false; end if;
  foreach v_side in array array['request', 'response'] loop
    v_body := p_value->>(v_side || '_body');
    v_unavailable := p_value->>(v_side || '_body_unavailable');
    v_headers := p_value->(v_side || '_headers');
    if p_value->>(v_side || '_http_version') not in ('HTTP/0.9', 'HTTP/1.0', 'HTTP/1.1', 'HTTP/2', 'HTTP/3')
      or octet_length(v_body) > 8192
      or (v_body is not null and v_unavailable is not null)
      or (v_body is null and p_value->(v_side || '_body_truncated') = 'true'::jsonb)
      or v_unavailable not in ('binary', 'encoded', 'incomplete', 'filtered')
      or jsonb_array_length(v_headers) > 32
      or exists (
        select 1 from jsonb_array_elements(v_headers) as h(item)
        where not private.jsonb_matches_object_shape(h.item, '{"name":"string","value":"string"}')
          or h.item->>'name' collate "C" !~ '^[a-z0-9!#$%&''*+.^_`|~-]{1,128}$'
          or h.item->>'name' = 'x-ainigma-ticket'
          or octet_length(h.item->>'value') > 512
          or h.item->>'value' ~ '[[:cntrl:]]'
          or (h.item->>'name' ~ '(auth|cookie|token|key|secret|session|signature|credential|ticket)'
            and h.item->>'value' <> '[redacted]')
      )
    then return false; end if;
  end loop;
  return true;
end
$function$;

ALTER FUNCTION "private"."range_valid_http_exchange"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_ingress_policy (
  p_policy jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (private.jsonb_matches_object_shape(p_policy, '{"bucket_capacity": "number", "max_concurrent_sessions": "number"}'::jsonb,
   '{"refill_tokens": "number", "rate_limit_enabled": "boolean", "rolling_hour_limit": "number", "cooldown_max_seconds": "number", "strike_decay_seconds": "number", "refill_period_seconds": "number", "cooldown_second_seconds": "number", "cooldown_initial_seconds": "number"}'::jsonb) AND private.jsonb_is_nonnegative_integer((p_policy -> 'max_concurrent_sessions'::text)) AND (((p_policy -> 'max_concurrent_sessions'::text) >= '1'::jsonb) AND ((p_policy -> 'max_concurrent_sessions'::text) <= '16'::jsonb)) AND private.jsonb_is_nonnegative_integer((p_policy -> 'bucket_capacity'::text)) AND (((p_policy -> 'bucket_capacity'::text) >= '1'::jsonb) AND ((p_policy -> 'bucket_capacity'::text) <= '60'::jsonb)) AND ((NOT (p_policy ? 'rate_limit_enabled'::text)) OR (jsonb_typeof((p_policy -> 'rate_limit_enabled'::text)) = 'boolean'::text)) AND ((NOT (p_policy ? 'refill_tokens'::text)) OR (private.jsonb_is_nonnegative_integer((p_policy -> 'refill_tokens'::text)) AND (((p_policy -> 'refill_tokens'::text) >= '1'::jsonb) AND ((p_policy -> 'refill_tokens'::text) <= '60'::jsonb)))) AND ((NOT (p_policy ? 'refill_period_seconds'::text)) OR (private.jsonb_is_nonnegative_integer((p_policy -> 'refill_period_seconds'::text)) AND (((p_policy -> 'refill_period_seconds'::text) >= '1'::jsonb) AND ((p_policy -> 'refill_period_seconds'::text) <= '3600'::jsonb)))) AND ((NOT (p_policy ? 'rolling_hour_limit'::text)) OR (private.jsonb_is_nonnegative_integer((p_policy -> 'rolling_hour_limit'::text)) AND (((p_policy -> 'rolling_hour_limit'::text) >= '1'::jsonb) AND ((p_policy -> 'rolling_hour_limit'::text) <= '1000'::jsonb)))) AND ((NOT (p_policy ? 'cooldown_initial_seconds'::text)) OR (private.jsonb_is_nonnegative_integer((p_policy -> 'cooldown_initial_seconds'::text)) AND (((p_policy -> 'cooldown_initial_seconds'::text) >= '1'::jsonb) AND ((p_policy -> 'cooldown_initial_seconds'::text) <= '3600'::jsonb)))) AND ((NOT (p_policy ? 'cooldown_second_seconds'::text)) OR (private.jsonb_is_nonnegative_integer((p_policy -> 'cooldown_second_seconds'::text)) AND (((p_policy -> 'cooldown_second_seconds'::text) >= '1'::jsonb) AND ((p_policy -> 'cooldown_second_seconds'::text) <= '7200'::jsonb)))) AND ((NOT (p_policy ? 'cooldown_max_seconds'::text)) OR (private.jsonb_is_nonnegative_integer((p_policy -> 'cooldown_max_seconds'::text)) AND (((p_policy -> 'cooldown_max_seconds'::text) >= '1'::jsonb) AND ((p_policy -> 'cooldown_max_seconds'::text) <= '86400'::jsonb)))) AND ((NOT (p_policy ? 'strike_decay_seconds'::text)) OR (private.jsonb_is_nonnegative_integer((p_policy -> 'strike_decay_seconds'::text)) AND (((p_policy -> 'strike_decay_seconds'::text) >= '60'::jsonb) AND ((p_policy -> 'strike_decay_seconds'::text) <= '86400'::jsonb)))) AND (COALESCE((p_policy -> 'cooldown_initial_seconds'::text), '5'::jsonb) <= COALESCE((p_policy -> 'cooldown_second_seconds'::text), '15'::jsonb)) AND (COALESCE((p_policy -> 'cooldown_second_seconds'::text), '15'::jsonb) <= COALESCE((p_policy -> 'cooldown_max_seconds'::text), '60'::jsonb)));
END;

ALTER FUNCTION "private"."range_valid_ingress_policy"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_parallelism (
  p_challenges  jsonb,
  p_repetitions jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (NOT (EXISTS ( SELECT
            FROM ( VALUES (range_valid_parallelism.p_challenges), (range_valid_parallelism.p_repetitions)) limits(VALUE)
           WHERE
             ((NOT private.jsonb_is_nonnegative_integer(limits.value)) OR ((limits.value < '1'::jsonb) OR (limits.value > (private.range_evaluation_policy() ->
             'max_active_runs'::text)))))));
END;

ALTER FUNCTION "private"."range_valid_parallelism"(jsonb, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_stream_event (
  p_value jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   COALESCE((private.jsonb_matches_object_shape(p_value,
   '{"kind": "string", "sequence": "number", "session_id": "string", "captured_at": "string", "schema_version": "number"}'::jsonb,
   '{"text": "string", "outcome": "string", "iteration": "number", "tool_code": "string", "tool_name": "string", "tool_call_id": "string", "http_exchange": "object"}'::jsonb) AND
   ((p_value -> 'schema_version'::text) = '1'::jsonb) AND private.jsonb_is_nonnegative_integer((p_value -> 'sequence'::text)) AND
   (((p_value -> 'sequence'::text) >= '1'::jsonb) AND ((p_value -> 'sequence'::text) <= '9007199254740991'::jsonb)) AND
   pg_input_is_valid((p_value ->> 'captured_at'::text), 'timestamptz'::text) AND ((p_value ->> 'session_id'::text) ~ '^[a-z0-9][a-z0-9_-]{1,63}$'::text) AND
   (((p_value ->> 'kind'::text) = 'http_exchange'::text) = (p_value ? 'http_exchange'::text)) AND
   ((NOT (p_value ? 'tool_name'::text)) OR ((p_value ->> 'tool_name'::text) ~ '^[a-z][a-z0-9_-]{0,63}$'::text)) AND
   ((NOT (p_value ? 'text'::text)) OR ((jsonb_typeof((p_value -> 'text'::text)) = 'string'::text) AND ((octet_length((p_value ->> 'text'::text)) >= 1) AND (octet_length((p_value
   ->> 'text'::text)) <= 32768)))) AND
         CASE (p_value ->> 'kind'::text)
             WHEN 'http_exchange'::text THEN
               ((NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text, 'text'::text])) AND
               private.range_valid_http_exchange((p_value -> 'http_exchange'::text)))
             WHEN 'session_start'::text THEN (NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text, 'text'::text]))
             WHEN 'session_end'::text THEN
               ((NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text])) AND ((NOT (p_value ? 'outcome'::text)) OR ((p_value ->>
               'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text]))))
             WHEN 'status'::text THEN (NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text, 'text'::text]))
             WHEN 'iteration_start'::text THEN
               ((p_value ? 'iteration'::text) AND private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb)
               AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text, 'text'::text])))
             WHEN 'iteration_end'::text THEN
               ((p_value ? 'iteration'::text) AND private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb)
               AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text])) AND
               ((NOT (p_value ? 'outcome'::text)) OR ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text,
               'unknown'::text]))))
             WHEN 'system_message'::text THEN
               ((p_value ? 'text'::text) AND (NOT (p_value ?| ARRAY['iteration'::text, 'tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text])))
             WHEN 'user_message'::text THEN
               ((p_value ? 'text'::text) AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text])) AND ((NOT (p_value ?
               'iteration'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb))))
             WHEN 'assistant_thought'::text THEN
               ((p_value ? 'text'::text) AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text])) AND ((NOT (p_value ?
               'iteration'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb))))
             WHEN 'assistant_message'::text THEN
               ((p_value ? 'text'::text) AND (NOT (p_value ?| ARRAY['tool_call_id'::text, 'tool_name'::text, 'tool_code'::text, 'outcome'::text])) AND ((NOT (p_value ?
               'iteration'::text)) OR (private.jsonb_is_nonnegative_integer((p_value -> 'iteration'::text)) AND ((p_value -> 'iteration'::text) <= '2147483647'::jsonb))))
             WHEN 'tool_call'::text THEN
               ((p_value ? 'tool_call_id'::text) AND ((p_value ->> 'tool_call_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND (p_value ? 'tool_code'::text) AND
               ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text, 'delegation'::text, 'other'::text])) AND
               (NOT (p_value ?| ARRAY['iteration'::text, 'outcome'::text])))
             WHEN 'tool_result'::text THEN
               ((p_value ? 'tool_call_id'::text) AND ((p_value ->> 'tool_call_id'::text) ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'::text) AND (p_value ? 'tool_code'::text) AND
               ((p_value ->> 'tool_code'::text) = ANY (ARRAY['shell'::text, 'file'::text, 'browser'::text, 'http'::text, 'mcp'::text, 'delegation'::text, 'other'::text])) AND
               (p_value ? 'outcome'::text) AND
               ((p_value ->> 'outcome'::text) = ANY (ARRAY['success'::text, 'error'::text, 'cancelled'::text, 'denied'::text, 'timeout'::text, 'unknown'::text])) AND
               (NOT (p_value ? 'iteration'::text)))
             ELSE false
         END), false)
  AS "coalesce";
END;

ALTER FUNCTION "private"."range_valid_stream_event"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_versions (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT jsonb_object_agg((range_manifest_items.contract ->> 'task_key'::text), (range_manifest_items.contract ->> 'task_version'::text))
  AS jsonb_object_agg
    FROM private.range_manifest_items(range_versions.p_task, range_versions.p_image_digest) range_manifest_items(item_no, contract, image_digest);
END;

ALTER FUNCTION "private"."range_versions"(jsonb, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.reap_ingress_sessions (
  p_profile_id uuid,
  p_task_id    uuid,
  p_now        timestamp with time zone DEFAULT clock_timestamp()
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
  update private.ingress_sessions as session
  set state = 'closed',
      ingress_closed_at = coalesce(session.ingress_closed_at, p_now),
      worker_closed_at = coalesce(session.worker_closed_at, p_now),
      outcome = coalesce(session.outcome, 'reservation_expired'),
      close_reason = coalesce(session.close_reason, 'reservation authorization lease expired'),
      closed_at = coalesce(session.closed_at, p_now)
  where session.profile_id = p_profile_id
    and session.task_id = p_task_id
    and session.state in ('reserved', 'closing')
    and session.worker_process_generation is null
    and least(session.ingress_lease_expires_at, session.hard_deadline_at) <= p_now;
  get diagnostics v_count = row_count;

  update private.ingress_sessions as session
  set state = case
        when (session.ingress_closed_at is not null or session.ingress_lease_expires_at <= p_now)
         and (session.worker_closed_at is not null or session.worker_lease_expires_at <= p_now)
        then 'closed'::private.ingress_session_state
        else 'closing'::private.ingress_session_state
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
    and session.task_id = p_task_id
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

ALTER FUNCTION "private"."reap_ingress_sessions"(uuid, uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.record_offering_membership_event (
  p_offering_id      uuid,
  p_profile_id       uuid,
  p_previous_role    private.offering_membership_role,
  p_previous_status  private.offering_membership_status,
  p_new_role         private.offering_membership_role,
  p_new_status       private.offering_membership_status,
  p_actor_profile_id uuid,
  p_reason           text
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
  AS $function$
  insert into private.offering_membership_events (
    offering_id, profile_id, previous_role, previous_status,
    new_role, new_status, actor_profile_id, reason
  ) values (
    p_offering_id, p_profile_id, p_previous_role, p_previous_status,
    p_new_role, p_new_status, p_actor_profile_id, p_reason
  );
$function$;

ALTER FUNCTION
  "private"."record_offering_membership_event"(uuid, uuid, private.offering_membership_role, private.offering_membership_status, private.offering_membership_role,
  private.offering_membership_status, uuid, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.refresh_task_generation_locks()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  -- A points-only edit preserves completion. New unfinished required answer
  -- parts unlock generation, while bookmarks never impose a generation lock.
  update private.task_participant_states as state
  set generation_locked_at = case
    when private.task_required_answers_complete(new.id, state.profile_id) then coalesce(state.generation_locked_at, clock_timestamp())
    else null end
  where state.task_id = new.id;
  return new;
end
$function$;

ALTER FUNCTION "private"."refresh_task_generation_locks"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_generated_task_verifier (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_stage_key       text,
  p_expected_answer text,
  p_pepper_key_id   uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_stage private.task_version_stages%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.task_verifiers%rowtype;
  v_verifier_id uuid;
  v_previous private.task_verifiers%rowtype;
  v_previous_digest bytea;
  v_managed boolean;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_stage_key is null or p_expected_answer is null or p_pepper_key_id is null
  then
    raise sqlstate 'PT400' using message = 'generated_verifier_request_required';
  end if;

  v_host := private.lock_worker_host('artifact_builder');

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact'
    or v_operation.status <> 'claimed'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_operation.profile_id
    and state.task_id = v_operation.task_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_state_not_found';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.generation_id = v_operation.generation_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'task_generation_not_pending';
  end if;

  v_managed := private.require_artifact_build_scope(v_host.worker_host_id, v_generation.generation_id) is not null;

  select stage.*
  into v_stage
  from private.task_version_stages as stage
  where stage.task_version_id = v_generation.task_version_id
    and stage.task_definition_id = v_generation.task_definition_id
    and stage.stage_key = p_stage_key
    and stage.stage_type in ('generated_answer', 'shared_answer')
    and stage.scoring_mode = 'automatic'
    and stage.verifier_kind = 'generated';

  if not found then
    raise sqlstate 'PT404' using message = 'generated_verifier_stage_not_found';
  end if;

  if octet_length(p_expected_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_task_answer(
    v_stage.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.task_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.task_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  if v_expected_digest <> private.task_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  -- The participant-task lock above serializes registration and promotion.
  -- A replacement must match the first verifier for its run even on another
  -- builder or after pepper rotation. Teaching replay checks use all answers.
  if v_managed or not v_stage.allow_generated_answer_reuse then
    for v_previous in
      select verifier.*
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.profile_id = v_generation.profile_id
        and verifier.task_id = v_generation.task_id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id <> v_generation.generation_id
      order by verifier.created_at, verifier.generation_id
      limit case when v_managed then 1 end
    loop
      v_previous_digest := private.task_hmac_digest(
        v_previous.pepper_key_id, v_normalized_answer
      );
      if v_previous_digest is null then
        raise sqlstate 'PT409' using message = 'verifier_history_unavailable';
      end if;
      if private.task_digest_matches(v_previous_digest, v_previous.expected_digest) then
        if not v_managed then raise sqlstate 'PT409' using message = 'generated_answer_reused'; end if;
      elsif v_managed then
        raise sqlstate 'PT409' using message = 'managed_flag_changed';
      end if;
    end loop;
  end if;

  insert into private.task_verifiers (
    verifier_kind,
    task_version_id,
    stage_id,
    stage_key,
    generation_id,
    profile_id,
    task_id,
    offering_id,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'generated',
    v_stage.task_version_id,
    v_stage.id,
    v_stage.stage_key,
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.task_id,
    v_generation.offering_id,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (generation_id, stage_id) where verifier_kind = 'generated'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.task_verifiers as verifier
    where verifier.verifier_kind = 'generated'
      and verifier.generation_id = v_generation.generation_id
      and verifier.profile_id = v_generation.profile_id
      and verifier.task_id = v_generation.task_id
      and verifier.offering_id = v_generation.offering_id
      and verifier.stage_id = v_stage.id;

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

ALTER FUNCTION "private"."register_generated_task_verifier"(uuid, uuid, text, text, uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.register_managed_worker_host (
  p_worker_host_id      uuid,
  p_database_login_role name,
  p_host_label          text,
  p_track_key           text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform private.register_track(p_track_key);
  return private.register_scoped_worker_host(
    p_worker_host_id, p_database_login_role, 'instance_worker', p_host_label, null, p_track_key
  );
end
$function$;

ALTER FUNCTION "private"."register_managed_worker_host"(uuid, name, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_range_historical_release (
  p_process_generation uuid,
  p_release_id         uuid,
  p_revision           text,
  p_task_digests       jsonb
)
  RETURNS text
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
  v_source private.range_builder_git_sources;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'worker_process_generation_required';
  end if;
  v_host := private.lock_worker_host('artifact_builder', p_process_generation);
  select src.* into v_source from private.range_builder_git_sources src
  where src.release_id = p_release_id;
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  if p_revision is distinct from v_source.source_revision
    or p_task_digests is distinct from v_source.task_digests then
    raise sqlstate 'PT409' using message = 'release_source_mismatch';
  end if;
  insert into private.worker_release_registrations (worker_host_id, process_generation, release_digest)
  values (v_host.worker_host_id, p_process_generation, v_source.manifest_digest)
  on conflict do nothing;
  if found then
    insert into private.range_historical_registrations (worker_host_id, release_digest)
    values (v_host.worker_host_id, v_source.manifest_digest);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('register_historical_release', v_host.worker_host_id, p_release_id);
  end if;
  return v_source.manifest_digest;
end
$function$;

ALTER FUNCTION "private"."register_range_historical_release"(uuid, uuid, text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_range_inventory (
  p_process_generation uuid,
  p_inventory          jsonb
)
  RETURNS text
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
  v_track text;
  v_labels jsonb;
  v_catalog text;
  v_ingress jsonb;
  v_tasks jsonb;
  v_digest text;
  v_registered text;
  v_registered_revision text;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  select h.* into v_host from private.worker_hosts h
  where h.worker_host_id = private.current_worker_host_id() for update;
  if not found or v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_capability_required';
  end if;
  if v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  if not private.jsonb_matches_object_shape(p_inventory,
      '{"track_key":"string","version":"string","duration_seconds":"number","ingress":"object","tasks":"array"}',
      '{"source_revision":"string"}')
    or octet_length(p_inventory::text) > 262144 then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  v_track := p_inventory->>'track_key';
  select s.labels into v_labels from private.worker_task_support s
  where s.worker_host_id = v_host.worker_host_id and s.task_backend = 'instance' for share;
  v_catalog := v_labels->>'source_catalog';
  if v_track !~ '^[a-z][a-z0-9-]{2,63}$' then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;
  if v_catalog is null and not coalesce(private.builder_supports_track(v_labels, v_track), false)
    or v_catalog is not null and (v_labels ? 'source_track' or v_catalog = v_track) then
    raise sqlstate 'PT403' using message = 'range_track_not_authorized';
  end if;

  v_ingress := p_inventory->'ingress';
  if not private.valid_task_semver(p_inventory->>'version')
    or not private.jsonb_is_nonnegative_integer(p_inventory->'duration_seconds')
    or p_inventory->'duration_seconds' not between '10'::jsonb and '3600'::jsonb
    or not private.jsonb_matches_object_shape(v_ingress,
      '{"ticket_ttl_seconds":"number"}',
      '{"max_concurrent_sessions":"number","bucket_capacity":"number","rate_limit_enabled":"boolean","refill_tokens":"number","refill_period_seconds":"number","rolling_hour_limit":"number","cooldown_initial_seconds":"number","cooldown_second_seconds":"number","cooldown_max_seconds":"number","strike_decay_seconds":"number"}')
    or not private.jsonb_is_nonnegative_integer(v_ingress->'ticket_ttl_seconds')
    or v_ingress->'ticket_ttl_seconds' not between '1'::jsonb and '3600'::jsonb
    or not private.range_valid_ingress_policy(v_ingress - 'ticket_ttl_seconds')
    or jsonb_array_length(p_inventory->'tasks') not between 1 and 64
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      where not private.jsonb_matches_object_shape(t,
        '{"key":"string","version":"string","points":"number","stages":"array","digest":"string"}',
        '{"alias":"string","service":"object"}')
        or t->>'key' !~ '^[a-z][a-z0-9_-]{2,127}$'
        or t->>'alias' !~ '^[a-z0-9_-]{1,128}$'
        or not private.valid_task_semver(t->>'version')
        or not private.valid_sha256_hex(t->>'digest')
    )
    or exists (
      select 1 from jsonb_array_elements(p_inventory->'tasks') as t
      cross join lateral (values (t->>'key'), (t->>'alias')) as names(name)
      where name is not null group by name having count(*) > 1
    )
  then raise sqlstate 'PT400' using message = 'invalid_range_inventory'; end if;

  select jsonb_agg(private.range_http_task(value - 'version' - 'alias', value->>'version',
      v_ingress - 'ticket_ttl_seconds') || jsonb_strip_nulls(jsonb_build_object(
        'image_digest', value->>'digest', 'alias', value->>'alias')) order by ordinality)
  into v_tasks from jsonb_array_elements(p_inventory->'tasks') with ordinality;
  if p_inventory->>'source_revision' !~ '^[0-9a-f]{40}([0-9a-f]{24})?$' then
    raise sqlstate 'PT400' using message = 'invalid_range_inventory';
  end if;

  perform private.lock_offering_key(v_track, 'range-publication');
  -- Only maintenance can delegate a catalog. Its builder can introduce new
  -- tracks but cannot adopt a previously independent track or another catalog.
  if v_catalog is not null and not private.builder_supports_track(v_labels, v_track) then
    if not exists (select from private.managed_worker_hosts where track_key = v_catalog)
      or exists (select from private.tracks where track_key = v_track)
      or exists (select from private.range_manifests where track_key = v_track)
      or exists (select from private.range_operators where track_key = v_track)
      or exists (select from private.range_agents where track_key = v_track)
      or exists (select from private.worker_task_support s where s.task_backend = 'instance'
        and v_track in (s.labels->>'source_track', s.labels->>'source_catalog'))
      or exists (select from private.managed_track_members where track_key = v_track)
    then raise sqlstate 'PT403' using message = 'range_track_not_authorized'; end if;
    insert into private.managed_track_members (scope_key, track_key) values (v_catalog, v_track);
  end if;
  select b.release_digest, m.source_revision into v_registered, v_registered_revision
  from private.range_current_inventories b
  join private.range_manifests m on m.digest = b.release_digest
  where b.worker_host_id = v_host.worker_host_id and b.process_generation = p_process_generation
    and m.track_key = v_track;
  -- The process already holds its original source. Source-only retries keep
  -- that registration, while a new process attests to the commit it loaded.
  v_digest := (private.range_record_manifest(v_track,
    coalesce(v_registered_revision, p_inventory->>'source_revision'),
    (p_inventory->>'duration_seconds')::integer, v_tasks, (v_ingress->>'ticket_ttl_seconds')::integer)).digest;
  if v_registered is null then
    -- An exact historical snapshot may also become the first current
    -- inventory. Only this full inventory validation can promote it.
    delete from private.range_historical_registrations
    where worker_host_id = v_host.worker_host_id and release_digest = v_digest;
    if not found then
      insert into private.worker_release_registrations (worker_host_id, process_generation, release_digest)
      values (v_host.worker_host_id, p_process_generation, v_digest);
    end if;
    perform private.range_link_release_sources(null, v_digest);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('register_inventory', v_host.worker_host_id, p_process_generation);
  elsif v_registered <> v_digest then
    raise sqlstate 'PT409' using message = 'builder_already_registered';
  end if;
  return v_digest;
end
$function$;

ALTER FUNCTION "private"."register_range_inventory"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_range_operator (
  p_user_id   uuid,
  p_track_key text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  insert into private.range_operators (user_id, track_key)
  values (p_user_id, p_track_key) on conflict (user_id) do nothing;
  if found then
    insert into private.range_audit (action, resource_id)
    values ('provision_operator', p_user_id);
  elsif not exists (
    select 1 from private.range_operators o
    where o.user_id = p_user_id and o.track_key = p_track_key and o.enabled
  ) then
    raise unique_violation using message = 'operator_entitlement_conflict';
  end if;
  return p_user_id;
end
$function$;

ALTER FUNCTION "private"."register_range_operator"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_scoped_worker_host (
  p_worker_host_id      uuid,
  p_database_login_role name,
  p_worker_kind         private.worker_kind,
  p_host_label          text,
  p_offering_id         uuid,
  p_managed_track       text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_role oid;
  v_capability_role name;
begin
  if p_worker_host_id is null or p_database_login_role is null or p_worker_kind is null
    or p_host_label is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_registration';
  end if;

  if (p_worker_kind = 'instance_worker' and num_nonnulls(p_offering_id, p_managed_track) <> 1)
    or (p_worker_kind = 'artifact_builder' and num_nonnulls(p_offering_id, p_managed_track) <> 0)
  then
    raise sqlstate 'PT400' using message = 'invalid_worker_offering_scope';
  end if;

  if p_offering_id is not null
    and not exists (select 1 from public.offerings as offering where offering.id = p_offering_id)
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
    offering_id,
    host_label
  )
  values (
    p_worker_host_id,
    p_database_login_role,
    p_worker_kind,
    p_offering_id,
    p_host_label
  )
  on conflict (worker_host_id) do nothing;

  if found then
    if p_managed_track is not null then
      insert into private.managed_worker_hosts (worker_host_id, track_key)
      values (p_worker_host_id, p_managed_track);
    end if;
  elsif not exists (
    select 1 from private.worker_hosts as host
    left join private.managed_worker_hosts as managed using (worker_host_id)
    where host.worker_host_id = p_worker_host_id
      and host.database_login_role = p_database_login_role
      and host.worker_kind = p_worker_kind
      and host.host_label = p_host_label
      and host.offering_id is not distinct from p_offering_id
      and managed.track_key is not distinct from p_managed_track
  ) then
    raise sqlstate 'PT409' using message = 'worker_registration_conflict';
  end if;

  return p_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."register_scoped_worker_host"(uuid, name, private.worker_kind, text, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_shared_task_verifier (
  p_task_version_id uuid,
  p_stage_key       text,
  p_expected_answer text,
  p_pepper_key_id   uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_stage private.task_version_stages%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.task_verifiers%rowtype;
  v_verifier_id uuid;
begin
  if p_expected_answer is null then
    raise sqlstate 'PT400' using message = 'expected_answer_required';
  end if;

  select stage.*
  into v_stage
  from private.task_version_stages as stage
  where stage.task_version_id = p_task_version_id
    and stage.stage_key = p_stage_key;

  if not found
    or v_stage.scoring_mode <> 'automatic'
    or v_stage.verifier_kind <> 'shared'
    or v_stage.stage_type = 'bookmark'
  then
    raise sqlstate 'PT404' using message = 'task_stage_not_found';
  end if;

  if octet_length(p_expected_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_task_answer(
    v_stage.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.task_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.task_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  -- Compute a second digest before publication so a malformed Vault or crypto
  -- result cannot create a verifier that can never be self-tested.
  if v_expected_digest <> private.task_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  insert into private.task_verifiers (
    verifier_kind,
    task_version_id,
    stage_id,
    stage_key,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'shared',
    v_stage.task_version_id,
    v_stage.id,
    v_stage.stage_key,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (task_version_id, stage_id) where verifier_kind = 'shared'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.task_verifiers as verifier
    where verifier.verifier_kind = 'shared'
      and verifier.task_version_id = v_stage.task_version_id
      and verifier.stage_id = v_stage.id;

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

ALTER FUNCTION "private"."register_shared_task_verifier"(uuid, text, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_task_definition (
  p_track_key text,
  p_task_key  text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_definition_id uuid;
  v_key private.task_key;
begin
  v_key := p_task_key::private.task_key;

  insert into private.task_definitions (
    track_key,
    task_key
  )
  values (
    p_track_key,
    v_key
  )
  on conflict (track_key, task_key) do nothing
  returning id into v_definition_id;

  if v_definition_id is null then
    select definition.id
    into strict v_definition_id
    from private.task_definitions as definition
    where definition.track_key = p_track_key
      and definition.task_key = v_key;
  end if;

  return v_definition_id;
end
$function$;

ALTER FUNCTION "private"."register_task_definition"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_task_generation_output (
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
  v_operation private.task_generation_operations%rowtype;
  v_output private.task_generation_outputs%rowtype;
  v_output_kind private.task_generation_output_kind;
  v_download_name private.task_download_name;
  v_media_type private.task_download_media_type;
  v_download_count integer;
  v_download_size bigint;
begin
  begin
    v_output_kind := p_output_kind::private.task_generation_output_kind;
  exception
    when invalid_text_representation then
      raise sqlstate 'PT400' using message = 'invalid_task_output';
  end;

  if v_output_kind is null
    or p_output_key is null
    or p_output_key !~ '^[a-z][a-z0-9_-]{0,63}$'
  then
    raise sqlstate 'PT400' using message = 'invalid_task_output';
  end if;

  perform 1 from private.get_task_work_input(p_operation_id, p_lease_token);
  select * into v_operation from private.task_generation_operations
  where operation_id = p_operation_id and operation_kind = 'build_task_artifact'
  for update;
  if not found then raise sqlstate 'PT404' using message = 'task_work_not_found'; end if;
  if exists (select from private.managed_participants m where m.profile_id = v_operation.profile_id)
  then raise sqlstate 'PT403' using message = 'managed_instance_output_only'; end if;

  if v_output_kind = 'download' then
    begin
      v_download_name := p_download_name::private.task_download_name;
      v_media_type := p_media_type::private.task_download_media_type;
    exception
      when check_violation then
        raise sqlstate 'PT400' using message = 'invalid_task_download_metadata';
    end;

    if v_download_name is null
      or v_media_type is null
      or p_object_digest is null
      or not private.valid_sha256_hex(p_object_digest)
      or p_object_ref is distinct from private.task_download_object_name(
        v_operation.generation_id, p_output_key, p_object_digest
      )
      or p_size_bytes is null
      or p_size_bytes not between 0 and 52428800
      or p_instruction_data is not null
    then
      raise sqlstate 'PT400' using message = 'invalid_task_download';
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
    raise sqlstate 'PT400' using message = 'invalid_task_instruction_output';
  end if;

  -- Matching retries remain successful even after the generation has reached
  -- its output limits. Conflicting retries cannot replace sealed metadata.
  select * into v_output
  from private.task_generation_outputs as output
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
      raise sqlstate 'PT409' using message = 'task_output_conflict';
    end if;
    return v_output.output_id;
  end if;

  if v_output_kind = 'download' then
    select count(*)::integer, coalesce(sum(output.size_bytes), 0)::bigint
    into v_download_count, v_download_size
    from private.task_generation_outputs as output
    where output.generation_id = v_operation.generation_id
      and output.output_kind = 'download';

    if v_download_count >= 16 then
      raise sqlstate 'PT400' using message = 'task_download_count_exceeded';
    end if;
    if v_download_size + p_size_bytes > 209715200 then
      raise sqlstate 'PT400' using message = 'task_download_total_size_exceeded';
    end if;
  end if;

  insert into private.task_generation_outputs (
    generation_id, profile_id, task_id, offering_id, operation_id,
    output_key, output_kind, download_name, media_type, object_ref, object_digest,
    size_bytes, instruction_data
  ) values (v_operation.generation_id, v_operation.profile_id, v_operation.task_id,
    v_operation.offering_id, v_operation.operation_id, p_output_key, v_output_kind,
    v_download_name, v_media_type, p_object_ref, p_object_digest, p_size_bytes,
    p_instruction_data)
  returning * into v_output;
  return v_output.output_id;
end
$function$;

ALTER FUNCTION "private"."register_task_generation_output"(uuid, uuid, text, text, text, text, text, text, bigint, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_task_verifier_pepper (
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
  perform pg_advisory_xact_lock(hashtextextended('task-key:' || p_vault_secret_id::text, 0));
  if exists (select 1 from private.task_flag_keys where vault_secret_id = p_vault_secret_id) then
    raise sqlstate 'PT409' using message = 'task_key_conflict';
  end if;
  if p_vault_secret_id is null
    or not exists (
      select 1
      from vault.decrypted_secrets as secret
      where secret.id = p_vault_secret_id
    )
  then
    raise sqlstate 'PT404' using message = 'vault_secret_not_found';
  end if;

  insert into private.task_verifier_peppers (vault_secret_id)
  values (p_vault_secret_id)
  on conflict (vault_secret_id) do nothing
  returning pepper_key_id into v_pepper_key_id;

  if v_pepper_key_id is null then
    select pepper.pepper_key_id
    into strict v_pepper_key_id
    from private.task_verifier_peppers as pepper
    where pepper.vault_secret_id = p_vault_secret_id;
  end if;

  return v_pepper_key_id;
end
$function$;

ALTER FUNCTION "private"."register_task_verifier_pepper"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_task_version (
  p_task_definition_id    uuid,
  p_task_version          text,
  p_backend               private.task_backend,
  p_points_numerator      integer,
  p_points_denominator    integer                   DEFAULT 1,
  p_required_capabilities private.task_capability[] DEFAULT '{}'::private.task_capability[],
  p_required_labels       jsonb                     DEFAULT '{}'::jsonb,
  p_content_digest        text                      DEFAULT NULL::text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_version_id uuid;
  v_version private.task_semver;
  v_points private.exact_fraction_input;
  v_definition private.task_definitions%rowtype;
  v_existing private.task_versions%rowtype;
begin
  v_version := p_task_version::private.task_semver;

  begin
    v_points := row(p_points_numerator, p_points_denominator)::private.exact_fraction_input;
  exception
    when numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_task_points';
  end;

  if not private.valid_reduced_fraction(v_points.numerator, v_points.denominator) then
    raise sqlstate 'PT400' using message = 'invalid_task_points';
  end if;

  select definition.*
  into v_definition
  from private.task_definitions as definition
  where definition.id = p_task_definition_id;

  if v_definition.id is null then
    raise sqlstate 'PT404' using message = 'task_definition_not_found';
  end if;

  insert into private.task_versions (
    task_definition_id,
    track_key,
    task_key,
    task_version,
    backend,
    points_numerator,
    points_denominator,
    required_capabilities,
    required_labels,
    content_digest
  )
  values (
    v_definition.id,
    v_definition.track_key,
    v_definition.task_key,
    v_version,
    p_backend,
    v_points.numerator,
    v_points.denominator,
    coalesce(p_required_capabilities, '{}'),
    coalesce(p_required_labels, '{}'),
    p_content_digest
  )
  on conflict (task_definition_id, task_version) do nothing
  returning id into v_version_id;

  if v_version_id is null then
    select version.*
    into strict v_existing
    from private.task_versions as version
    where version.task_definition_id = v_definition.id
      and version.task_version = v_version;

    if v_existing.backend <> p_backend
      or v_existing.points_numerator <> v_points.numerator
      or v_existing.points_denominator <> v_points.denominator
      or v_existing.required_capabilities <> coalesce(p_required_capabilities, '{}')
      or v_existing.required_labels <> coalesce(p_required_labels, '{}')
      or v_existing.content_digest is distinct from p_content_digest
    then
      raise sqlstate 'PT409' using message = 'task_version_metadata_mismatch';
    end if;

    v_version_id := v_existing.id;
  end if;

  return v_version_id;
end
$function$;

ALTER FUNCTION "private"."register_task_version"(uuid, text, private.task_backend, integer, integer, private.task_capability[], jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_task_version_stage (
  p_task_version_id              uuid,
  p_stage_key                    text,
  p_stage_type                   private.task_stage_type,
  p_weight                       integer                    DEFAULT 0,
  p_is_required                  boolean                    DEFAULT true,
  p_normalizer                   private.task_normalizer    DEFAULT NULL::private.task_normalizer,
  p_verifier_kind                private.task_verifier_kind DEFAULT NULL::private.task_verifier_kind,
  p_max_answer_bytes             integer                    DEFAULT NULL::integer,
  p_scoring_mode                 private.task_scoring_mode  DEFAULT 'automatic'::private.task_scoring_mode,
  p_allow_generated_answer_reuse boolean                    DEFAULT false
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_stage_id uuid;
  v_stage_key private.task_stage_key;
  v_version private.task_versions%rowtype;
  v_existing private.task_version_stages%rowtype;
begin
  v_stage_key := p_stage_key::private.task_stage_key;

  select version.*
  into v_version
  from private.task_versions as version
  where version.id = p_task_version_id;

  if v_version.id is null then
    raise sqlstate 'PT404' using message = 'task_version_not_found';
  end if;

  insert into private.task_version_stages (
    task_version_id,
    task_definition_id,
    task_key,
    stage_key,
    stage_type,
    weight,
    is_required,
    scoring_mode,
    normalizer,
    verifier_kind,
    max_answer_bytes,
    allow_generated_answer_reuse
  )
  values (
    v_version.id,
    v_version.task_definition_id,
    v_version.task_key,
    v_stage_key,
    p_stage_type,
    p_weight,
    p_is_required,
    p_scoring_mode,
    p_normalizer,
    p_verifier_kind,
    p_max_answer_bytes,
    p_allow_generated_answer_reuse
  )
  on conflict (task_version_id, stage_key) do nothing
  returning id into v_stage_id;

  if v_stage_id is null then
    select stage.*
    into strict v_existing
    from private.task_version_stages as stage
    where stage.task_version_id = v_version.id
      and stage.stage_key = v_stage_key;

    if v_existing.stage_type <> p_stage_type
      or v_existing.weight <> p_weight
      or v_existing.is_required <> p_is_required
      or v_existing.scoring_mode <> p_scoring_mode
      or v_existing.normalizer is distinct from p_normalizer
      or v_existing.verifier_kind is distinct from p_verifier_kind
      or v_existing.max_answer_bytes is distinct from p_max_answer_bytes
      or v_existing.allow_generated_answer_reuse is distinct from p_allow_generated_answer_reuse
    then
      raise sqlstate 'PT409' using message = 'task_stage_metadata_mismatch';
    end if;

    v_stage_id := v_existing.id;
  end if;

  return v_stage_id;
end
$function$;

ALTER FUNCTION
  "private"."register_task_version_stage"(uuid, text, private.task_stage_type, integer, boolean, private.task_normalizer, private.task_verifier_kind, integer,
  private.task_scoring_mode, boolean) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.register_track_release (
  p_track_key            text,
  p_source_commit_sha    text,
  p_track_release_digest text,
  p_artifact_ref         text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_release private.track_releases%rowtype;
begin
  insert into private.track_releases (
    track_key,
    source_commit_sha,
    track_release_digest,
    artifact_ref
  )
  values (
    p_track_key,
    p_source_commit_sha,
    p_track_release_digest,
    p_artifact_ref
  )
  on conflict (track_key, track_release_digest) do nothing
  returning * into v_release;

  if v_release.id is null then
    select release.*
    into strict v_release
    from private.track_releases as release
    where release.track_key = p_track_key
      and release.track_release_digest = p_track_release_digest;

    if v_release.source_commit_sha <> p_source_commit_sha
      or v_release.artifact_ref <> p_artifact_ref
    then
      raise exception 'track_release_metadata_mismatch';
    end if;
  end if;

  return v_release.id;
end
$function$;

ALTER FUNCTION "private"."register_track_release"(text, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_worker_host (
  p_worker_host_id      uuid,
  p_database_login_role name,
  p_worker_kind         private.worker_kind,
  p_host_label          text,
  p_offering_id         uuid                DEFAULT NULL::uuid
)
  RETURNS uuid
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.register_scoped_worker_host(p_worker_host_id, p_database_login_role, p_worker_kind, p_host_label, p_offering_id, NULL::text)
  AS register_scoped_worker_host;
END;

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
      and (host.offering_id is not null or exists (
        select 1 from private.managed_worker_hosts as scope
        where scope.worker_host_id = host.worker_host_id
      ))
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

CREATE OR REPLACE FUNCTION private.register_worker_task_support (
  p_worker_host_id uuid,
  p_task_backend   private.task_backend,
  p_capabilities   private.task_capability[] DEFAULT '{}'::private.task_capability[],
  p_labels         jsonb                     DEFAULT '{}'::jsonb
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_worker_host_id is null or p_task_backend is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_support';
  end if;

  if not exists (
    select 1 from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id
      and host.status <> 'disabled'
  ) then
    raise sqlstate 'PT404' using message = 'worker_host_not_found';
  end if;

  insert into private.worker_task_support (
    worker_host_id,
    task_backend,
    capabilities,
    labels
  )
  values (
    p_worker_host_id,
    p_task_backend,
    coalesce(p_capabilities, '{}'),
    coalesce(p_labels, '{}')
  )
  on conflict (worker_host_id, task_backend) do update
  set capabilities = excluded.capabilities,
      labels = excluded.labels;
end
$function$;

ALTER FUNCTION "private"."register_worker_task_support"(uuid, private.task_backend, private.task_capability[], jsonb) OWNER TO "ainigma_function_owner";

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

ALTER FUNCTION "private"."reject_mutation"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_ingress_sessions (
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
  v_locked_sessions uuid[];
  v_route record;
  v_session_id uuid;
  v_known boolean;
  v_input_bytes bigint;
  v_output_bytes bigint;
  v_session private.ingress_sessions%rowtype;
  v_instance private.task_instances%rowtype;
  v_policy private.task_ingress_policies%rowtype;
  v_now timestamptz;
  v_extended_expiry timestamptz;
  v_rank bigint;
begin
  if p_process_generation is null or p_reports is null
    or pg_catalog.jsonb_typeof(p_reports) <> 'array'
    or pg_catalog.jsonb_array_length(p_reports) not between 1 and 100
    or (select count(*) <> count(distinct value->>'session_id')
        from pg_catalog.jsonb_array_elements(p_reports))
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_renewal_batch';
  end if;
  v_side := private.current_ingress_relay_side();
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

  if not private.valid_ingress_relay_reports(p_reports,
    '{"session_id":"string","input_bytes":"number","output_bytes":"number"}')
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_renewal_report';
  end if;

  v_locked_sessions := private.lock_ingress_participants(p_reports);
  for v_session_id, v_known, v_input_bytes, v_output_bytes in
    select report.session_id, locked.session_id is not null, report.input_bytes, report.output_bytes
    from pg_catalog.jsonb_to_recordset(p_reports)
      as report(session_id uuid, input_bytes bigint, output_bytes bigint)
    left join pg_catalog.unnest(v_locked_sessions) with ordinality as locked(session_id, position)
      on locked.session_id = report.session_id
    order by locked.position, report.session_id
  loop
    if not v_known then
      return query select v_session_id, false, 'session_not_found'::text,
        null::timestamptz, null::timestamptz, null::integer, null::bigint, null::bigint;
      continue;
    end if;
    select session.* into strict v_session
    from private.ingress_sessions as session
    where session.session_id = v_session_id for update;
    -- A worker owns a session only once it has claimed it; an unclaimed
    -- reservation has no worker process, so it never matches.
    if (v_side = 'ingress' and (
        v_session.ingress_host_id is distinct from v_ingress_id
        or v_session.ingress_process_generation is distinct from p_process_generation
      )) or (v_side = 'worker' and (
        v_session.worker_host_id is distinct from v_worker_id
        or v_session.worker_process_generation is distinct from p_process_generation
      ))
    then
      return query select v_session_id, false, 'session_owner_mismatch'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Check both process generations after any wait for cleanup or another
    -- participant operation. Only the authenticated owner may close a session.
    select instance.* into v_instance
    from private.task_instances as instance
    where instance.instance_id = v_session.instance_id
      and instance.instance_incarnation = v_session.instance_incarnation
      and instance.worker_host_id = v_session.worker_host_id
    for update;
    select * into strict v_route
    from private.lock_ingress_route(v_session.ingress_host_id, v_session.worker_host_id);
    if (v_side = 'ingress' and (v_route.ingress_caller is not true
        or v_route.ingress_process_generation is distinct from p_process_generation))
      or (v_side = 'worker' and (v_route.worker_caller is not true
        or v_route.worker_process_generation is distinct from p_process_generation))
    then
      raise sqlstate 'PT409' using message = 'relay_process_fenced';
    end if;
    v_now := clock_timestamp();
    select policy.* into v_policy
    from private.tasks as task
    join private.task_ingress_policies as policy
      on policy.task_id = task.id
     and policy.revision = task.ingress_policy_revision
    where task.id = v_session.task_id;

    if v_session.state <> 'active'
      or v_route.ingress_process_generation is distinct from v_session.ingress_process_generation
      or v_route.worker_process_generation is distinct from v_session.worker_process_generation
      or v_route.endpoint_id is distinct from v_session.endpoint_id
      or v_route.endpoint_generation is distinct from v_session.endpoint_generation
      or (v_side = 'ingress' and v_session.ingress_lease_expires_at <= v_now)
      or (v_side = 'worker' and v_session.worker_lease_expires_at <= v_now)
      or v_session.hard_deadline_at <= v_now
      or not found
      or not v_policy.enabled
      or not private.task_execution_eligible(
        v_session.profile_id, v_session.task_id, v_session.offering_id, v_now
      )
      or not private.ingress_credential_valid(v_session.session_id)
      or not private.instance_worker_serves_generation(v_session.worker_host_id, v_session.generation_id)
      or v_instance.instance_id is null
      or v_instance.state <> 'ready'
      or v_instance.expires_at <= v_now
    then
      update private.ingress_sessions as session
      set state = case when session.state = 'closed' then session.state else 'closing' end,
          outcome = coalesce(session.outcome, 'authorization_expired'),
          close_reason = coalesce(session.close_reason, 'session authorization no longer valid')
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'authorization_expired'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Policy limits only tighten for a live session; relaxed limits never
    -- enlarge it. The task deadline is not a session limit: eligibility
    -- above rechecks it and the lab expiry caps every lease.
    v_session.hard_deadline_at := least(
      v_session.hard_deadline_at,
      v_session.admitted_at + pg_catalog.make_interval(secs => v_policy.session_duration_seconds)
    );
    v_session.idle_timeout_seconds := least(
      v_session.idle_timeout_seconds::integer, v_policy.idle_timeout_seconds::integer
    );
    v_session.max_input_bytes := least(v_session.max_input_bytes, v_policy.max_input_bytes);
    v_session.max_output_bytes := least(v_session.max_output_bytes, v_policy.max_output_bytes);

    select count(*) into v_rank
    from private.ingress_sessions as older
    where older.profile_id = v_session.profile_id
      and older.task_id = v_session.task_id
      and older.state in ('reserved', 'active', 'closing')
      and (older.admitted_at, older.session_id) <= (v_session.admitted_at, v_session.session_id);

    if (v_policy.rate_limit_enabled and v_rank > v_policy.max_concurrent_sessions)
      or v_input_bytes < (case when v_side = 'ingress' then v_session.ingress_input_bytes else v_session.worker_input_bytes end)
      or v_output_bytes < (case when v_side = 'ingress' then v_session.ingress_output_bytes else v_session.worker_output_bytes end)
      or v_input_bytes > v_session.max_input_bytes
      or v_output_bytes > v_session.max_output_bytes
      or v_session.hard_deadline_at <= v_now
    then
      update private.ingress_sessions as session
      set state = 'closing',
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes,
          outcome = coalesce(session.outcome,
            case when v_policy.rate_limit_enabled and v_rank > v_policy.max_concurrent_sessions then 'concurrency_tightened' else 'limit_reached' end),
          close_reason = coalesce(session.close_reason,
            case when v_policy.rate_limit_enabled and v_rank > v_policy.max_concurrent_sessions
              then 'newer session closed by tightened concurrency policy'
              else 'session limit reached or invalid cumulative counter' end)
      where session.session_id = v_session_id;
      return query select v_session_id, false, 'close_required'::text,
        null::timestamptz, v_session.hard_deadline_at,
        v_session.idle_timeout_seconds::integer, v_session.max_input_bytes, v_session.max_output_bytes;
      continue;
    end if;

    -- Only the authenticated sandbox relay extends a live lab. Recheck the
    -- threshold under the instance lock so retries and concurrent connections
    -- cannot stack extensions. The original authorization time anchors the cap.
    -- Managed instances receive an immutable deadline at launch. Only
    -- renewable profile tickets can request a longer teaching session.
    if v_side = 'worker' and v_session.ticket_generation is not null
      and v_instance.expires_at < v_now + interval '5 minutes' then
      select least(
        v_instance.expires_at + interval '15 minutes',
        v_instance.authorized_at + pg_catalog.make_interval(secs => capacity.max_absolute_lifetime_seconds),
        private.effective_task_deadline(
          v_instance.task_id, v_instance.offering_id, v_instance.profile_id
        )
      ) into v_extended_expiry
      from private.task_instance_capacity as capacity
      where capacity.capacity_key;
      if v_extended_expiry > v_instance.expires_at then
        update private.task_instances as instance
        set expires_at = v_extended_expiry
        where instance.instance_id = v_instance.instance_id
        returning instance.* into v_instance;
      end if;
    end if;

    if v_side = 'ingress' then
      update private.ingress_sessions as session
      set ingress_input_bytes = v_input_bytes,
          ingress_output_bytes = v_output_bytes,
          ingress_lease_expires_at = least(
            v_now + interval '30 seconds', v_session.hard_deadline_at, v_instance.expires_at
          ),
          hard_deadline_at = v_session.hard_deadline_at,
          idle_timeout_seconds = v_session.idle_timeout_seconds,
          max_input_bytes = v_session.max_input_bytes,
          max_output_bytes = v_session.max_output_bytes
      where session.session_id = v_session_id
      returning session.ingress_lease_expires_at into lease_expires_at;
    else
      update private.ingress_sessions as session
      set worker_input_bytes = v_input_bytes,
          worker_output_bytes = v_output_bytes,
          worker_lease_expires_at = least(
            v_now + interval '30 seconds', v_session.hard_deadline_at, v_instance.expires_at
          ),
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

ALTER FUNCTION "private"."renew_ingress_sessions"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_task_artifact_build (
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
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_lease_expires_at timestamptz;
  v_deadline timestamptz;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_build_renewal';
  end if;

  v_host := private.lock_worker_host('artifact_builder');

  v_operation := private.lock_task_operation(p_operation_id);

  if v_operation.operation_kind <> 'build_task_artifact'
    or v_operation.status <> 'claimed'
    or not private.holds_worker_lease(v_host, v_operation, p_lease_token)
  then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_operation_lease_expired';
  end if;

  v_deadline := private.require_artifact_build_scope(v_host.worker_host_id, v_operation.generation_id);
  update private.task_generation_operations as operation
  set lease_expires_at = least(v_deadline, clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds))
  where operation.operation_id = v_operation.operation_id
    and operation.status = 'claimed'
    and private.holds_worker_lease(v_host, operation, p_lease_token)
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;

  if not found then
    raise sqlstate 'PT409' using message = 'task_operation_lease_conflict';
  end if;

  return v_lease_expires_at;
end
$function$;

ALTER FUNCTION "private"."renew_task_artifact_build"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_task_instance_cleanup (
  p_control_operation_id uuid,
  p_lease_token          uuid,
  p_lease_seconds        integer DEFAULT 300
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_host private.worker_hosts%rowtype; v_expires_at timestamptz;
begin
  perform private.lock_participant(target.offering_id, target.profile_id)
  from private.task_instance_control_operations as target where target.control_operation_id = p_control_operation_id;
  if p_control_operation_id is null or p_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_cleanup_renewal'; end if;
  v_host := private.lock_worker_host('instance_worker');
  update private.task_instance_control_operations as control
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where control.control_operation_id = p_control_operation_id and control.status = 'claimed'
    and private.instance_worker_serves_generation(v_host.worker_host_id, control.generation_id)
    and private.holds_worker_lease(v_host, control, p_lease_token) and control.lease_expires_at > clock_timestamp()
  returning control.lease_expires_at into v_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'instance_cleanup_lease_conflict'; end if;
  return v_expires_at;
end
$function$;

ALTER FUNCTION "private"."renew_task_instance_cleanup"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.renew_task_instance_provision (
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
  v_active boolean;
  v_host private.worker_hosts%rowtype;
  v_operation private.task_generation_operations%rowtype;
  v_lease_expires_at timestamptz;
begin
  select private.lock_participant(target.offering_id, target.profile_id) into v_active
  from private.task_generation_operations as target where target.operation_id = p_operation_id;
  if p_operation_id is null or p_provision_lease_token is null
    or not private.valid_worker_lease_seconds(p_lease_seconds)
  then raise sqlstate 'PT400' using message = 'invalid_instance_provision_renewal'; end if;
  v_host := private.lock_worker_host('instance_worker');
  select operation.* into v_operation from private.task_generation_operations as operation
  where operation.operation_id = p_operation_id for update;
  if not private.instance_worker_serves_generation(v_host.worker_host_id, v_operation.generation_id) then
    raise sqlstate 'PT403' using message = 'worker_offering_mismatch';
  end if;
  -- Its lab ended (schedule_task_instance_cleanup): not a lost lease.
  if v_operation.status = 'cancelled' and private.holds_worker_lease(v_host, v_operation, p_provision_lease_token)
  then raise sqlstate 'PT409' using message = 'instance_provision_superseded'; end if;
  if not v_active then raise sqlstate 'PT403' using message = 'task_membership_inactive'; end if;
  update private.task_generation_operations as operation
  set lease_expires_at = clock_timestamp() + pg_catalog.make_interval(secs => p_lease_seconds)
  where operation.operation_id = p_operation_id and operation.operation_kind = 'provision_instance'
    and operation.status = 'claimed' and private.holds_worker_lease(v_host, operation, p_provision_lease_token)
    and operation.lease_expires_at > clock_timestamp()
  returning operation.lease_expires_at into v_lease_expires_at;
  if not found then raise sqlstate 'PT409' using message = 'task_operation_lease_conflict'; end if;
  return v_lease_expires_at;
end
$function$;

ALTER FUNCTION "private"."renew_task_instance_provision"(uuid, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.report_task_instance_lost (
  p_process_generation   uuid,
  p_instance_id          uuid,
  p_instance_incarnation uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts%rowtype;
  v_instance private.task_instances%rowtype;
begin
  if p_process_generation is null or p_instance_id is null or p_instance_incarnation is null
  then raise sqlstate 'PT400' using message = 'instance_loss_report_required'; end if;
  perform private.lock_participant(target.offering_id, target.profile_id)
  from private.task_instances as target where target.instance_id = p_instance_id;
  v_host := private.lock_worker_host('instance_worker', p_process_generation);
  select instance.* into v_instance from private.task_instances as instance
  where instance.instance_id = p_instance_id and instance.instance_incarnation = p_instance_incarnation
    and instance.worker_host_id = v_host.worker_host_id
    and private.instance_worker_serves_generation(v_host.worker_host_id, instance.generation_id)
  for update;
  if not found then return false; end if;
  if v_instance.state = 'ready' then
    update private.task_instances as instance set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
  end if;
  return v_instance.state in ('provisioning', 'ready', 'cleanup_pending');
end
$function$;

ALTER FUNCTION "private"."report_task_instance_lost"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.request_auth_user_id()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT auth.uid()
  AS uid;
END;

ALTER FUNCTION "private"."request_auth_user_id"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.request_managed_task_generation (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_task_version_id uuid,
  p_idempotency_key text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_task private.tasks%rowtype;
  v_generation_id uuid;
begin
  perform private.lock_active_participant(task.offering_id, p_profile_id)
  from private.tasks as task where task.id = p_task_id;
  select task.* into v_task from private.tasks as task
  join private.managed_participants as participant on participant.offering_id = task.offering_id
  join private.task_versions as version on version.id = task.task_version_id
  where participant.profile_id = p_profile_id and task.id = p_task_id
    and task.task_version_id = p_task_version_id and version.backend = 'instance'
    and version.points_numerator > 0 and version.points_denominator = 1;
  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;
  if p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'invalid_generation_request';
  end if;
  -- A committed request is replayable even after its generation ends. A
  -- different request for outstanding work joins that work until cleanup.
  select generation.generation_id into v_generation_id
  from private.task_generations as generation
  where generation.profile_id = p_profile_id and generation.task_id = p_task_id
    and generation.request_idempotency_key = p_idempotency_key;
  if found then return v_generation_id; end if;
  if not private.task_execution_eligible(p_profile_id, p_task_id, v_task.offering_id) then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  select generation.generation_id into v_generation_id
  from private.task_generations as generation
  left join private.task_instances as instance on instance.generation_id = generation.generation_id
  where generation.profile_id = p_profile_id and generation.task_id = p_task_id
    and (generation.slot = 'pending' or instance.state in ('provisioning', 'ready', 'cleanup_pending'));
  if found then return v_generation_id; end if;

  perform private.consume_task_request_limit(p_profile_id);

  insert into private.task_participant_states (profile_id, task_id, offering_id)
  values (p_profile_id, p_task_id, v_task.offering_id) on conflict do nothing;
  insert into private.task_generations (
    profile_id, task_id, offering_id, track_release_id, task_definition_id, task_version_id,
    backend, slot, status, request_idempotency_key
  ) values (
    p_profile_id, p_task_id, v_task.offering_id, v_task.track_release_id,
    v_task.task_definition_id, v_task.task_version_id, 'instance', 'pending', 'pending', p_idempotency_key
  ) returning generation_id into v_generation_id;
  perform private.enqueue_task_generation_operation(v_generation_id);
  return v_generation_id;
end
$function$;

ALTER FUNCTION "private"."request_managed_task_generation"(uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.require_artifact_build_scope (
  p_host_id       uuid,
  p_generation_id uuid
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_deadline timestamptz;
begin
  select m.deadline into v_deadline
  from private.task_generations g
  left join private.managed_participants m on m.profile_id = g.profile_id and m.offering_id = g.offering_id
  where g.generation_id = p_generation_id
    and private.worker_supports_task_version(p_host_id, g.task_version_id)
    and private.worker_builds_release(p_host_id, g.track_release_id);
  if not found then
    raise sqlstate 'PT409' using message = 'worker_task_compatibility_mismatch';
  end if;
  if v_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  return v_deadline;
end
$function$;

ALTER FUNCTION "private"."require_artifact_build_scope"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.require_offering (
  p_offering_route_key text,
  p_roles              private.offering_membership_role[]
)
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering_id uuid;
begin
  select offering.id into v_offering_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key;

  if not private.has_offering_role(v_offering_id, p_roles) then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;
  return v_offering_id;
end
$function$;

ALTER FUNCTION "private"."require_offering"(text, private.offering_membership_role[]) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.require_worker_host (
  p_worker_kind        private.worker_kind,
  p_process_generation uuid                DEFAULT NULL::uuid
)
  RETURNS private.worker_hosts
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_host private.worker_hosts;
begin
  select host.* into v_host
  from private.worker_hosts as host
  where host.worker_host_id = private.current_worker_host_id();

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  elsif v_host.status <> 'active' or v_host.worker_kind <> p_worker_kind then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  elsif p_process_generation is not null
    and v_host.current_process_generation is distinct from p_process_generation then
    raise sqlstate 'PT409' using message = 'worker_process_fenced';
  end if;
  return v_host;
end
$function$;

ALTER FUNCTION "private"."require_worker_host"(private.worker_kind, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.reserve_ingress_connection (
  p_token_digest         bytea,
  p_session_id           uuid,
  p_process_generation   uuid,
  p_expected_instance_id uuid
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
  SET search_path TO ''
  AS $function$
declare
  v_now timestamptz;
  v_ingress private.ingress_hosts%rowtype;
  v_profile_id uuid;
  v_ticket_generation integer;
  v_grant private.managed_ingress_grants%rowtype;
  v_instance private.task_instances%rowtype;
  v_task private.tasks%rowtype;
  v_policy private.task_ingress_policies%rowtype;
  v_route record;
  v_account private.task_ingress_accounting%rowtype;
  v_old_policy private.task_ingress_policies%rowtype;
  v_existing private.ingress_sessions%rowtype;
  v_active_count bigint;
  v_hour_count bigint;
  v_hour_retry timestamptz;
  v_rate_retry timestamptz;
  v_cooldown_seconds integer;
  v_elapsed_seconds numeric;
  v_hard_deadline timestamptz;
begin
  if p_token_digest is null or octet_length(p_token_digest) <> 32
    or p_session_id is null or p_process_generation is null
  then
    raise sqlstate 'PT400' using message = 'invalid_ingress_admission_request';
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

  -- These first reads discover the participant to lock. They establish no
  -- authority; every value is re-read after the participant is locked.
  if p_expected_instance_id is not null then
    select managed.profile_id into v_profile_id from private.managed_ingress_grants as managed
    where managed.token_digest = p_token_digest and managed.instance_id = p_expected_instance_id
      and managed.issuer_id is not null and managed.expires_at > clock_timestamp();
  else
    select ticket.profile_id into v_profile_id from private.ingress_tickets as ticket
    where ticket.token_digest = p_token_digest and ticket.revoked_at is null
      and not exists (
        select 1 from private.managed_participants as managed where managed.profile_id = ticket.profile_id
      );
  end if;
  if not found then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.profile_id = v_profile_id and instance.state = 'ready'
    and (p_expected_instance_id is null or instance.instance_id = p_expected_instance_id);
  if not found then
    admitted := false;
    result_code := case when p_expected_instance_id is null then 'backend_unavailable' else 'access_closed' end;
    return next; return;
  end if;

  perform private.lock_participant(v_instance.offering_id, v_profile_id);
  if p_expected_instance_id is not null then
    select managed.* into v_grant from private.managed_ingress_grants as managed
    where managed.token_digest = p_token_digest and managed.profile_id = v_profile_id
      and managed.instance_id = p_expected_instance_id and managed.issuer_id is not null
      and managed.expires_at > clock_timestamp()
    for share;
  else
    select ticket.generation into v_ticket_generation from private.ingress_tickets as ticket
    where ticket.profile_id = v_profile_id and ticket.token_digest = p_token_digest
      and ticket.revoked_at is null
    for update;
  end if;
  if not found then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  select instance.* into v_instance
  from private.task_instances as instance
  where instance.instance_id = v_instance.instance_id
    and instance.profile_id = v_profile_id and instance.state = 'ready'
  for update;
  if found then
    select session.* into v_existing
    from private.ingress_sessions as session
    where session.session_id = p_session_id
    for update;
    select * into strict v_route
    from private.lock_ingress_route(v_ingress.ingress_host_id, v_instance.worker_host_id);
    if v_route.ingress_caller is not true then
      raise sqlstate 'PT403' using message = 'ingress_host_not_active';
    end if;
    if v_route.ingress_process_generation is distinct from p_process_generation then
      raise sqlstate 'PT409' using message = 'ingress_process_fenced';
    end if;
  end if;
  v_now := clock_timestamp();
  if v_instance.instance_id is null or v_instance.expires_at <= v_now then
    admitted := false;
    result_code := case when p_expected_instance_id is null then 'backend_unavailable' else 'access_closed' end;
    return next; return;
  end if;
  if v_grant.expires_at <= v_now then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;

  select task.* into strict v_task
  from private.tasks as task
  where task.id = v_instance.task_id
    and task.offering_id = v_instance.offering_id;
  if not private.task_execution_eligible(
    v_profile_id, v_task.id, v_task.offering_id, v_now
  ) then
    admitted := false; result_code := 'access_closed'; return next; return;
  end if;
  select policy.* into v_policy
  from private.task_ingress_policies as policy
  where policy.task_id = v_task.id
    and policy.revision = v_task.ingress_policy_revision;
  if not found or not v_policy.enabled then
    admitted := false; result_code := 'ingress_disabled'; return next; return;
  end if;

  -- A routable local endpoint is required before accounting is touched.
  if v_route.endpoint_id is null
    or not private.instance_worker_serves_generation(v_instance.worker_host_id, v_instance.generation_id)
  then
    admitted := false; result_code := 'route_unavailable'; return next; return;
  end if;

  if v_existing.session_id is not null then
    if v_existing.profile_id <> v_profile_id
      or v_existing.ticket_generation is distinct from v_ticket_generation
      or v_existing.managed_ticket_digest is distinct from v_grant.token_digest
      or v_existing.instance_id <> v_instance.instance_id
      or v_existing.ingress_host_id <> v_ingress.ingress_host_id
      or v_existing.ingress_process_generation <> p_process_generation
    then
      admitted := false; result_code := 'connection_id_conflict'; return next; return;
    end if;
    if v_existing.worker_host_id <> v_instance.worker_host_id
      or v_existing.endpoint_id <> v_route.endpoint_id
      or v_existing.endpoint_generation <> v_route.endpoint_generation
      or (v_existing.worker_process_generation is not null
        and v_existing.worker_process_generation is distinct from v_route.worker_process_generation)
    then
      admitted := false; result_code := 'route_unavailable'; return next; return;
    end if;
    return query select v_existing.state in ('reserved', 'active'),
      case when v_existing.state in ('reserved', 'active') then 'admitted' else 'session_closed' end,
      null::timestamptz, v_existing.session_id, v_existing.endpoint_id,
      v_existing.endpoint_generation, v_route.unix_socket_path, v_route.expected_peer_uid,
      v_existing.hard_deadline_at, v_existing.idle_timeout_seconds::integer,
      v_existing.max_input_bytes, v_existing.max_output_bytes,
      v_existing.policy_revision::integer;
    return;
  end if;

  perform private.reap_ingress_sessions(
    v_profile_id, v_task.id, v_now
  );
  if v_policy.rate_limit_enabled then
    insert into private.task_ingress_accounting (
      profile_id, task_id, applied_revision, bucket_tokens, bucket_updated_at
    ) values (
      v_profile_id, v_task.id, v_policy.revision,
      v_policy.bucket_capacity, v_now
    ) on conflict (profile_id, task_id) do nothing;
    select accounting.* into strict v_account
    from private.task_ingress_accounting as accounting
    where accounting.profile_id = v_profile_id
      and accounting.task_id = v_task.id
    for update;

    select policy.* into strict v_old_policy
    from private.task_ingress_policies as policy
    where policy.task_id = v_account.task_id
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
      update private.task_ingress_accounting as accounting
      set bucket_tokens = v_account.bucket_tokens,
          bucket_updated_at = v_account.bucket_updated_at,
          applied_revision = v_account.applied_revision
      where accounting.profile_id = v_account.profile_id
        and accounting.task_id = v_account.task_id;
      return query select false, 'admission_restricted'::text, v_account.restriction_until,
        null::uuid, null::uuid, null::uuid, null::text, null::bigint,
        null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
      return;
    end if;

    select count(*) into v_active_count
    from private.ingress_sessions as session
    where session.profile_id = v_profile_id
      and session.task_id = v_task.id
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
      update private.task_ingress_accounting as accounting
      set bucket_tokens = v_account.bucket_tokens,
          bucket_updated_at = v_account.bucket_updated_at,
          applied_revision = v_account.applied_revision
      where accounting.profile_id = v_account.profile_id
        and accounting.task_id = v_account.task_id;
      return query select false, 'session_limit'::text, null::timestamptz,
        null::uuid, null::uuid, null::uuid, null::text, null::bigint,
        null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
      return;
    end if;

    select count(*), min(session.admitted_at) + interval '1 hour'
    into v_hour_count, v_hour_retry
    from private.ingress_sessions as session
    where session.profile_id = v_profile_id
      and session.task_id = v_task.id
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
      update private.task_ingress_accounting as accounting
      set applied_revision = v_account.applied_revision,
          bucket_tokens = v_account.bucket_tokens,
          bucket_updated_at = v_account.bucket_updated_at,
          strikes = v_account.strikes,
          last_violation_at = v_account.last_violation_at,
          restriction_started_at = v_account.restriction_started_at,
          restriction_until = v_account.restriction_until
      where accounting.profile_id = v_account.profile_id
        and accounting.task_id = v_account.task_id;
      return query select false, 'admission_restricted'::text, v_account.restriction_until,
        null::uuid, null::uuid, null::uuid, null::text, null::bigint,
        null::timestamptz, null::integer, null::bigint, null::bigint, v_policy.revision::integer;
      return;
    end if;

    v_account.bucket_tokens := v_account.bucket_tokens - 1;
    update private.task_ingress_accounting as accounting
    set applied_revision = v_account.applied_revision,
        bucket_tokens = v_account.bucket_tokens,
        bucket_updated_at = v_account.bucket_updated_at,
        restriction_started_at = null,
        restriction_until = null
    where accounting.profile_id = v_account.profile_id
      and accounting.task_id = v_account.task_id;
  end if;

  -- A session lasts its policy duration. The task deadline is enforced
  -- live instead: the lab never outlives it, leases never outlive the lab, and
  -- every renewal rechecks eligibility. An extension thus reaches live sessions;
  -- a deadline moved earlier ends them at their next renewal, within one lease.
  -- A reusable managed ticket can span many requests. Bound each relay to
  -- the revocation window even if the next lease renewal would happen later.
  v_hard_deadline := least(v_now + pg_catalog.make_interval(secs => v_policy.session_duration_seconds),
                           v_grant.expires_at,
                           case when p_expected_instance_id is not null then v_now + interval '5 seconds' end);
  if v_hard_deadline <= clock_timestamp() then
    admitted := false; result_code := 'invalid_ticket'; return next; return;
  end if;
  insert into private.ingress_sessions (
    session_id, profile_id, task_id, offering_id, ticket_generation, managed_ticket_digest,
    instance_id, instance_incarnation, generation_id, ingress_host_id, ingress_process_generation,
    worker_host_id, endpoint_id, endpoint_generation, policy_revision,
    admitted_at, hard_deadline_at, idle_timeout_seconds,
    max_input_bytes, max_output_bytes, ingress_lease_expires_at
  ) values (
    p_session_id, v_profile_id, v_task.id, v_task.offering_id,
    v_ticket_generation, v_grant.token_digest, v_instance.instance_id, v_instance.instance_incarnation,
    v_instance.generation_id,
    v_ingress.ingress_host_id, p_process_generation, v_instance.worker_host_id,
    v_route.endpoint_id, v_route.endpoint_generation, v_policy.revision,
    v_now, v_hard_deadline, v_policy.idle_timeout_seconds,
    v_policy.max_input_bytes, v_policy.max_output_bytes,
    least(v_now + interval '30 seconds', v_hard_deadline, v_instance.expires_at)
  );

  return query select true, 'admitted'::text, null::timestamptz,
    p_session_id, v_route.endpoint_id, v_route.endpoint_generation,
    v_route.unix_socket_path, v_route.expected_peer_uid, v_hard_deadline,
    v_policy.idle_timeout_seconds::integer, v_policy.max_input_bytes,
    v_policy.max_output_bytes, v_policy.revision::integer;
end
$function$;

CREATE OR REPLACE FUNCTION private.admit_ingress_connection (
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
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT reserve_ingress_connection.admitted,
     reserve_ingress_connection.result_code,
     reserve_ingress_connection.retry_at,
     reserve_ingress_connection.session_id,
     reserve_ingress_connection.endpoint_id,
     reserve_ingress_connection.endpoint_generation,
     reserve_ingress_connection.unix_socket_path,
     reserve_ingress_connection.expected_peer_uid,
     reserve_ingress_connection.hard_deadline_at,
     reserve_ingress_connection.idle_timeout_seconds,
     reserve_ingress_connection.max_input_bytes,
     reserve_ingress_connection.max_output_bytes,
     reserve_ingress_connection.policy_revision
    FROM
      private.reserve_ingress_connection(admit_ingress_connection.p_token_digest, admit_ingress_connection.p_session_id, admit_ingress_connection.p_process_generation, NULL::uuid)
      reserve_ingress_connection(admitted, result_code, retry_at, session_id, endpoint_id, endpoint_generation, unix_socket_path, expected_peer_uid, hard_deadline_at,
      idle_timeout_seconds, max_input_bytes, max_output_bytes, policy_revision);
END;

ALTER FUNCTION "private"."admit_ingress_connection"(bytea, uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."reserve_ingress_connection"(bytea, uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.revoke_task_execution()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if old.role = 'participant' and old.status = 'active'
    and (new.role <> 'participant' or new.status <> 'active')
  then
    with cancelled as (
      update private.task_generations as generation
      set slot = null, status = 'cancelled', cancelled_at = clock_timestamp(),
          terminal_reason = 'task membership revoked'
      where generation.offering_id = new.offering_id and generation.profile_id = new.profile_id
        and generation.slot = 'pending'
      returning generation.generation_id
    )
    update private.task_generation_operations as operation
    set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'task membership revoked'
    where operation.generation_id in (select generation_id from cancelled)
      and operation.status in ('queued', 'claimed');
    update private.task_instances as instance
    set state = 'cleanup_pending', failure_reason = 'task membership revoked'
    where instance.offering_id = new.offering_id and instance.profile_id = new.profile_id
      and instance.state in ('provisioning', 'ready', 'cleanup_pending');
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."revoke_task_execution"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.schedule_task_instance_cleanup()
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
    v_effective_deadline := private.effective_task_deadline(
      new.task_id, new.offering_id, new.profile_id
    );
    v_delay_seconds := greatest(1, ceil(extract(epoch from
      least(new.expires_at, coalesce(v_effective_deadline, new.expires_at))
      - clock_timestamp()
    ))::integer);
    perform private.ensure_task_instance_cleanup(new.instance_id, v_delay_seconds);
  elsif new.state = 'cleanup_pending' and old.state is distinct from 'cleanup_pending' then
    -- Whatever ended the lab, its provision ends with it, so its worker learns
    -- the provision was superseded rather than fenced. A path that fails the
    -- provision does so first, and this then changes nothing.
    if old.state = 'provisioning' then
      perform private.cancel_task_instance_generation(
        new.generation_id, coalesce(new.failure_reason, 'instance stopped')
      );
    end if;
    perform private.ensure_task_instance_cleanup(new.instance_id, 0);
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."schedule_task_instance_cleanup"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.score_task_answer (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text,
  p_stage_key       text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_managed boolean;
  v_requested_stage_key private.task_stage_key;
  v_idempotency_key private.task_idempotency_key;
  v_task private.tasks%rowtype;
  v_generation private.task_generations%rowtype;
  v_stage private.task_version_stages%rowtype;
  v_existing_submission private.task_submissions%rowtype;
  v_existing_answer private.task_submission_answers%rowtype;
  v_verifier private.task_verifiers%rowtype;
  v_fingerprint_pepper_key_id uuid;
  v_submission_fingerprint bytea;
  v_normalized_answer text;
  v_computed_digest bytea;
  v_submission_verdict private.task_submission_verdict;
  v_submitted_verifier_id uuid;
  v_credit_awarded_numerator integer := 0;
  v_credit_awarded_denominator integer := 1;
  v_points_awarded private.rational_value;
  v_attempt_number integer;
  v_answer_stage_count integer;
  v_already_completed boolean := false;
  v_has_staff_review boolean := false;
  v_score_event_id bigint;
  v_deadline timestamptz;
  v_retention_until timestamptz;
  v_submission private.task_submissions%rowtype;
begin
  perform private.lock_participant(task.offering_id, p_profile_id)
  from private.tasks as task where task.id = p_task_id;

  -- Task and active participant membership are resolved before validating
  -- any answer, idempotency, or stage input.
  select task.*
  into v_task
  from private.tasks as task
  join private.active_participants as membership
    on membership.offering_id = task.offering_id
   and membership.profile_id = p_profile_id
  where task.id = p_task_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  if p_answer is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'submission_required';
  end if;

  select exists (
    select 1 from private.managed_participants as managed
    where managed.profile_id = p_profile_id and managed.offering_id = v_task.offering_id
  ) into v_managed;
  if v_managed then
    if octet_length(p_answer) > 65536 then
      raise sqlstate 'PT400' using message = 'answer_too_large';
    end if;
    p_answer := btrim(p_answer, E' \t\n\r\f\013');
    if p_answer = '' then
      raise sqlstate 'PT400' using message = 'submission_required';
    end if;
  end if;
  v_idempotency_key := p_idempotency_key::private.task_idempotency_key;
  if p_stage_key is not null then
    v_requested_stage_key := p_stage_key::private.task_stage_key;
  end if;

  -- All mutable scoring operations serialize on this row. A missing row means
  -- the participant has not requested a generation, so no answer can be graded.
  perform 1
  from private.task_participant_states as state
  where state.profile_id = p_profile_id
    and state.task_id = v_task.id
    and state.offering_id = v_task.offering_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_generation_required';
  end if;

  -- Matching retries are authorized first and returned before generation,
  -- deadline, or verifier checks. This preserves the original outcome after
  -- a supersession or a closed deadline.
  select submission.*
  into v_existing_submission
  from private.task_submissions as submission
  where submission.profile_id = p_profile_id
    and submission.task_id = v_task.id
    and submission.idempotency_key = v_idempotency_key;

  if found then
    if v_requested_stage_key is not null
      and v_existing_submission.stage_key <> v_requested_stage_key
    then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    select answer.*
    into v_existing_answer
    from private.task_submission_answers as answer
    where answer.submission_id = v_existing_submission.submission_id;

    if found then
      if v_existing_answer.submitted_answer is distinct from p_answer then
        raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
      end if;
    elsif private.task_digest_matches(private.task_submission_fingerprint(
      v_existing_submission.fingerprint_pepper_key_id,
      v_existing_submission.task_id::text || ':' || v_existing_submission.stage_id::text,
      p_answer
    ), v_existing_submission.submission_fingerprint) is not true then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    return query
    select v_existing_submission.submission_id,
         v_existing_submission.task_id,
         v_existing_submission.stage_key::text,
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
  from private.task_generations as generation
  where generation.profile_id = p_profile_id
    and generation.task_id = v_task.id
    and generation.offering_id = v_task.offering_id
    and generation.slot = 'current'
    and generation.status = 'ready'
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_generation_required';
  end if;

  if v_requested_stage_key is null then
    select count(*)::integer
    into v_answer_stage_count
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer');

    if v_answer_stage_count <> 1 then
      raise sqlstate 'PT400' using message = 'answer_stage_required';
    end if;

    select stage.*
    into v_stage
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_type in ('generated_answer', 'shared_answer');
  else
    select stage.*
    into v_stage
    from private.task_version_stages as stage
    where stage.task_version_id = v_generation.task_version_id
      and stage.task_definition_id = v_generation.task_definition_id
      and stage.stage_key = v_requested_stage_key
      and stage.stage_type in ('generated_answer', 'shared_answer');

    if not found then
      raise sqlstate 'PT404' using message = 'task_stage_not_found';
    end if;
  end if;

  v_deadline := private.effective_task_deadline(
    v_task.id,
    v_task.offering_id,
    p_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  -- Reject every new answer while locked out, before checking correctness.
  -- Otherwise correct-vs-429 responses would allow unlimited guesses at the
  -- verifier even after the failed-attempt budget is exhausted.
  perform private.consume_task_request_limit(
    p_profile_id, v_task.id, p_consume => false
  );

  if octet_length(p_answer) > 65536 then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_fingerprint_pepper_key_id := private.active_task_verifier_pepper();
  if v_fingerprint_pepper_key_id is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  if v_managed and octet_length(p_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;
  if octet_length(p_answer) > v_stage.max_answer_bytes then
    v_submission_verdict := 'invalid_format';
  elsif v_stage.scoring_mode = 'manual' then
    v_submission_verdict := 'submitted_for_review';
  else
    v_normalized_answer := private.normalize_task_answer(
      v_stage.normalizer,
      p_answer
    );

    if octet_length(v_normalized_answer) > v_stage.max_answer_bytes then
      v_submission_verdict := 'invalid_format';
    elsif v_stage.verifier_kind = 'shared' then
      select verifier.*
      into v_verifier
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'shared'
        and verifier.task_version_id = v_generation.task_version_id
        and verifier.stage_id = v_stage.id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id is null;
    else
      select verifier.*
      into v_verifier
      from private.task_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.task_version_id = v_generation.task_version_id
        and verifier.stage_id = v_stage.id
        and verifier.stage_key = v_stage.stage_key
        and verifier.generation_id = v_generation.generation_id
        and verifier.profile_id = p_profile_id
        and verifier.task_id = v_task.id
        and verifier.offering_id = v_task.offering_id;
    end if;

    if v_submission_verdict = 'invalid_format' then
      null;
    elsif not found then
      v_submission_verdict := 'verifier_error';
    else
      v_computed_digest := private.task_hmac_digest(
        v_verifier.pepper_key_id,
        v_normalized_answer
      );

      if v_computed_digest is null then
        v_submission_verdict := 'verifier_error';
      elsif private.task_digest_matches(v_computed_digest, v_verifier.expected_digest) then
        v_submission_verdict := 'correct';
        v_submitted_verifier_id := v_verifier.verifier_id;
      else
        v_submission_verdict := 'incorrect';
        v_submitted_verifier_id := v_verifier.verifier_id;
      end if;
    end if;
  end if;

  if v_managed and v_submission_verdict not in ('correct', 'incorrect') then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;

  -- Correct answers remain durable attempts but do not consume rate-limit
  -- budget. The participant-state and limiter row locks cover both admission and
  -- accounting, so concurrent submissions cannot overspend the window.
  if v_submission_verdict is distinct from 'correct' then
    perform private.consume_task_request_limit(p_profile_id, v_task.id);
  end if;

  /*
   * Manual review is authoritative once present. A later automatic retry may
   * still record its immutable verdict, but it cannot silently replace the
   * staff member's current projection.
   */
  select exists (
    select 1
    from private.task_score_events as event_row
    where event_row.event_kind = 'review'
      and event_row.profile_id = p_profile_id
      and event_row.task_id = v_task.id
      and event_row.stage_key = v_stage.stage_key
  )
  into v_has_staff_review;

  v_submission_fingerprint := private.task_submission_fingerprint(
    v_fingerprint_pepper_key_id,
    v_task.id::text || ':' || v_stage.id::text,
    p_answer
  );

  if v_submission_fingerprint is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  select coalesce(max(submission.attempt_number), 0) + 1
  into v_attempt_number
  from private.task_submissions as submission
  where submission.profile_id = p_profile_id
    and submission.task_id = v_task.id
    and submission.stage_key = v_stage.stage_key;

  select exists (
    select 1
    from private.task_stage_progress as progress
    where progress.profile_id = p_profile_id
      and progress.task_id = v_task.id
      and progress.stage_key = v_stage.stage_key
  )
  into v_already_completed;

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_credit_awarded_numerator := 1;
  end if;

  v_points_awarded := private.task_version_stage_points(
    v_generation.task_version_id,
    v_stage.id,
    v_credit_awarded_numerator,
    v_credit_awarded_denominator
  );

  v_retention_until := case when v_managed then clock_timestamp()
    else coalesce(v_deadline, clock_timestamp()) + interval '90 days' end;
  if v_managed and (v_deadline is null or clock_timestamp() >= v_deadline) then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  insert into private.task_submissions (
    profile_id,
    task_id,
    offering_id,
    task_version_id,
    generation_id,
    stage_id,
    stage_key,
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
    p_profile_id,
    v_task.id,
    v_task.offering_id,
    v_generation.task_version_id,
    v_generation.generation_id,
    v_stage.id,
    v_stage.stage_key,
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

  if not v_managed then
    insert into private.task_submission_answers (
      submission_id,
      profile_id,
      task_id,
      offering_id,
      submitted_answer,
      normalized_answer
    )
    values (
      v_submission.submission_id,
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      p_answer,
      v_normalized_answer
    );
  end if;

  if v_submission_verdict = 'correct'
    and not v_already_completed
    and not v_has_staff_review
  then
    v_score_event_id := null;

    insert into private.task_score_events (
      event_kind,
      profile_id,
      task_id,
      offering_id,
      task_version_id,
      generation_id,
      stage_id,
      stage_key,
      source_submission_id,
      attempt_number,
      credit_numerator,
      credit_denominator,
      points_awarded_numerator,
      points_awarded_denominator
    )
    values (
      'solve',
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      v_generation.task_version_id,
      v_generation.generation_id,
      v_stage.id,
      v_stage.stage_key,
      v_submission.submission_id,
      v_attempt_number,
      1,
      1,
      (v_points_awarded).numerator,
      (v_points_awarded).denominator
    )
    on conflict do nothing
    returning score_event_id into v_score_event_id;

    if v_score_event_id is null then
      select event_row.score_event_id
      into strict v_score_event_id
      from private.task_score_events as event_row
      where event_row.event_kind = 'solve'
        and event_row.profile_id = p_profile_id
        and event_row.task_id = v_task.id
        and event_row.stage_key = v_stage.stage_key;
    end if;

    insert into private.task_stage_progress (
      profile_id,
      task_id,
      offering_id,
      task_version_id,
      stage_id,
      stage_key,
      source_generation_id,
      source_score_event_id,
      credit_numerator,
      credit_denominator
    )
    values (
      p_profile_id,
      v_task.id,
      v_task.offering_id,
      v_generation.task_version_id,
      v_stage.id,
      v_stage.stage_key,
      v_generation.generation_id,
      v_score_event_id,
      1,
      1
    )
    on conflict on constraint task_stage_progress_pkey do nothing;

    if private.task_required_answers_complete(v_task.id, p_profile_id) then
      update private.task_participant_states as state
      set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
      where state.profile_id = p_profile_id
        and state.task_id = v_task.id
        and state.offering_id = v_task.offering_id;

      with cancelled as (
        update private.task_generations as generation
        set slot = null,
            status = 'cancelled',
            cancelled_at = clock_timestamp(),
            terminal_reason = 'required_stages_verified'
        where generation.profile_id = p_profile_id
          and generation.task_id = v_task.id
          and generation.slot = 'pending'
        returning generation.generation_id
      )
      update private.task_generation_operations as operation
      set status = 'cancelled', cancelled_at = clock_timestamp(), terminal_reason = 'required_stages_verified'
      where operation.generation_id in (select cancelled.generation_id from cancelled)
        and operation.status in ('queued', 'claimed');
    end if;
  end if;

  return query
  select v_submission.submission_id,
         v_submission.task_id,
         v_submission.stage_key::text,
         v_submission.verdict,
         v_submission.points_awarded_numerator::text,
         v_submission.points_awarded_denominator::text,
         v_submission.attempt_number::integer,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

ALTER FUNCTION "private"."score_task_answer"(uuid, uuid, text, text, text) OWNER TO "ainigma_function_owner";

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

ALTER FUNCTION "private"."set_updated_at"() OWNER TO "ainigma_function_owner";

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
      last_seen_at = null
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
      last_seen_at = null
  where host.worker_host_id = v_worker_host_id
    and host.status = 'active';

  if not found then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  delete from private.worker_release_registrations
  where worker_host_id = v_worker_host_id and process_generation <> p_process_generation;
  return v_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."start_worker_process"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.submit_managed_task_answer (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text,
  p_stage_key       text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if not exists (
    select 1 from private.managed_participants as managed
    join private.tasks as task on task.offering_id = managed.offering_id
    where managed.profile_id = p_profile_id and task.id = p_task_id
  ) then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;
  return query select * from private.score_task_answer(
    p_profile_id, p_task_id, p_answer, p_idempotency_key, p_stage_key
  );
end
$function$;

CREATE OR REPLACE FUNCTION private.submit_managed_task_answer (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 SELECT submit_managed_task_answer.submission_id,
     submit_managed_task_answer.task_id,
     submit_managed_task_answer.stage_key,
     submit_managed_task_answer.verdict,
     submit_managed_task_answer.points_awarded_numerator,
     submit_managed_task_answer.points_awarded_denominator,
     submit_managed_task_answer.attempt_number,
     submit_managed_task_answer.generation_id,
     submit_managed_task_answer.submitted_at
    FROM
      private.submit_managed_task_answer(submit_managed_task_answer.p_profile_id, submit_managed_task_answer.p_task_id, submit_managed_task_answer.p_answer,
      submit_managed_task_answer.p_idempotency_key,
      NULL::text)
      submit_managed_task_answer(submission_id, task_id, stage_key, verdict, points_awarded_numerator, points_awarded_denominator, attempt_number, generation_id, submitted_at);
END;

ALTER FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.sync_task_queue_delivery()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_queue text;
  v_id uuid;
begin
  if tg_table_name = 'task_instance_control_operations' then
    v_queue := 'cleanup_instance';
    v_id := new.control_operation_id;
  else
    v_queue := new.operation_kind::text;
    v_id := new.operation_id;
  end if;
  if new.status::text in ('completed', 'failed', 'cancelled') then
    perform private.task_queue_delivery(v_queue, v_id, 'archive');
  elsif new.status::text = 'claimed' then
    perform private.task_queue_delivery(v_queue, v_id, 'renew',
      greatest(1, least(3600, ceil(extract(epoch from new.lease_expires_at - clock_timestamp()))::integer)));
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."sync_task_queue_delivery"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_digest_matches (
  p_left  private.sha256_digest,
  p_right private.sha256_digest
)
  RETURNS boolean
  LANGUAGE plpgsql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
declare
  v_difference integer := 0;
begin
  for i in 0..31 loop
    v_difference := v_difference | (get_byte(p_left, i) # get_byte(p_right, i));
  end loop;
  return v_difference = 0;
end
$function$;

ALTER FUNCTION "private"."task_digest_matches"(private.sha256_digest, private.sha256_digest) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_download_object_name (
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

CREATE OR REPLACE FUNCTION private.can_upload_task_download_object (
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
   COALESCE(((p_bucket_id = 'task-downloads'::text) AND (p_object_name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[a-z][a-z0-9_-]{0,63}/[0-9a-f]{64}$'::text)
   AND (EXISTS ( SELECT 1
            FROM ((private.task_generation_operations operation
              JOIN private.task_generations generation
                ON
                (((generation.generation_id = operation.generation_id) AND (generation.profile_id = operation.profile_id) AND (generation.task_id = operation.task_id) AND
                (generation.offering_id = operation.offering_id))))
              JOIN private.worker_hosts host ON ((host.worker_host_id = operation.worker_host_id)))
           WHERE
             ((operation.operation_kind = 'build_task_artifact'::private.task_generation_operation_kind) AND (operation.status =
             'claimed'::private.task_generation_operation_status) AND (operation.lease_expires_at > statement_timestamp()) AND
             (operation.process_generation = host.current_process_generation) AND (host.status = 'active'::private.worker_host_status) AND
             (host.worker_kind = 'artifact_builder'::private.worker_kind) AND ((host.database_login_role)::text = (auth.jwt() ->> 'worker_login'::text)) AND
             (generation.slot = 'pending'::private.task_generation_slot) AND (generation.status = 'pending'::private.task_generation_status) AND
             (can_upload_task_download_object.p_object_name = private.task_download_object_name(generation.generation_id, split_part(can_upload_task_download_object.p_object_name,
             '/'::text, 2), split_part(can_upload_task_download_object.p_object_name, '/'::text, 3))))))), false)
  AS "coalesce";
END;

ALTER FUNCTION "private"."can_upload_task_download_object"(text, text) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."task_download_object_name"(uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_execution_eligible (
  p_profile_id  uuid,
  p_task_id     uuid,
  p_offering_id uuid,
  p_now         timestamp with time zone DEFAULT clock_timestamp()
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select exists (
    select 1
    from private.tasks as task
    join public.offerings as offering
      on offering.id = task.offering_id
    join private.active_participants as membership
      on membership.offering_id = task.offering_id
     and membership.profile_id = p_profile_id
    where task.id = p_task_id
      and task.offering_id = p_offering_id
      and task.availability = 'enabled'
      and offering.status = 'published'
      and private.effective_task_deadline(
        task.id, task.offering_id, p_profile_id
      ) > p_now
      and not private.task_required_answers_complete(
        task.id, p_profile_id
      )
  )
$function$;

ALTER FUNCTION "private"."task_execution_eligible"(uuid, uuid, uuid, timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_hmac_digest (
  p_pepper_key_id     uuid,
  p_normalized_answer text
)
  RETURNS bytea
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT extensions.hmac(task_hmac_digest.p_normalized_answer, secret.decrypted_secret, 'sha256'::text)
  AS hmac
    FROM (private.task_verifier_peppers pepper
      JOIN vault.decrypted_secrets secret ON ((secret.id = pepper.vault_secret_id)))
   WHERE ((pepper.pepper_key_id = task_hmac_digest.p_pepper_key_id) AND (pepper.algorithm = 'hmac-sha256-v1'::private.task_verifier_algorithm));
END;

ALTER FUNCTION "private"."task_hmac_digest"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_instance_control_result (
  p_control_operation_id uuid,
  p_profile_id           uuid
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                private.task_instance_control_kind,
    control_status              private.task_instance_control_status,
    successor_generation_id     uuid,
    successor_generation_status private.task_generation_status,
    instance_state              private.task_instance_state,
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
    FROM ((private.task_instance_control_operations control
      JOIN private.task_instances instance ON (((instance.instance_id = control.instance_id) AND (instance.instance_incarnation = control.instance_incarnation))))
      LEFT JOIN private.task_generations successor ON ((successor.generation_id = control.successor_generation_id)))
   WHERE ((control.control_operation_id = task_instance_control_result.p_control_operation_id) AND (control.profile_id = task_instance_control_result.p_profile_id));
END;

ALTER FUNCTION "private"."task_instance_control_result"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_progress_status (
  p_required_total     integer,
  p_required_completed integer,
  p_has_activity       boolean
)
  RETURNS private.task_progress_status
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select case
    when p_required_total > 0 and p_required_completed = p_required_total then 'completed'
    when p_has_activity then 'in_progress'
    else 'not_started'
  end::private.task_progress_status;
$function$;

ALTER FUNCTION "private"."task_progress_status"(integer, integer, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_queue_delivery (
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
  if p_queue not in ('build_task_artifact', 'provision_instance', 'cleanup_instance')
    or p_action not in ('read', 'exists', 'renew', 'release', 'archive')
    or p_operation_id is null or p_visibility is null or p_visibility not between 1 and 3600
  then
    raise sqlstate 'PT400' using message = 'invalid_task_queue_operation';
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

CREATE OR REPLACE FUNCTION private.task_stage_scores (
  p_profile_id  uuid,
  p_offering_id uuid,
  p_task_id     uuid DEFAULT NULL::uuid
)
  RETURNS TABLE (
    task_id                      uuid,
    stage_id                     uuid,
    stage_key                    private.task_stage_key,
    stage_type                   private.task_stage_type,
    is_required                  boolean,
    weight                       integer,
    available_points_numerator   numeric,
    available_points_denominator numeric,
    earned_points_numerator      numeric,
    earned_points_denominator    numeric,
    completed                    boolean,
    completion_source            private.task_completion_source,
    bookmarked                   boolean,
    generation_locked            boolean,
    has_activity                 boolean
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with contracts as (
    select task.id as task_id,
           task.offering_id,
           task.task_definition_id,
           task.task_key,
           version.points_numerator,
           version.points_denominator,
           stage.id as stage_id,
           stage.stage_key,
           stage.stage_type,
           stage.is_required,
           stage.weight,
           sum(stage.weight) over (partition by task.id) as total_weight
    from private.tasks as task
    join private.task_versions as version
      on version.id = task.task_version_id
     and version.task_definition_id = task.task_definition_id
     and version.task_key = task.task_key
    join private.task_version_stages as stage
      on stage.task_version_id = task.task_version_id
     and stage.task_definition_id = task.task_definition_id
     and stage.task_key = task.task_key
    where task.offering_id = p_offering_id
      and (p_task_id is null or task.id = p_task_id)
  )
  select contract.task_id, contract.stage_id, contract.stage_key,
    contract.stage_type, contract.is_required, contract.weight::integer,
    (available).numerator, (available).denominator,
    (earned).numerator, (earned).denominator,
    case when contract.stage_type = 'bookmark' then coalesce(bookmark.completed, false)
      else progress.profile_id is not null end,
    (case when contract.stage_type = 'bookmark' and bookmark.completed then 'bookmark'
      when contract.stage_type <> 'bookmark' and progress.profile_id is not null
        then progress.source::text end)::private.task_completion_source,
    coalesce(bookmark.completed, false), state.generation_locked_at is not null,
    state.started_at is not null or progress.profile_id is not null or bookmark.profile_id is not null
  from contracts as contract
  left join private.task_stage_progress as progress
    on progress.profile_id = p_profile_id and progress.task_id = contract.task_id
   and progress.stage_key = contract.stage_key
  left join private.task_bookmarks as bookmark
    on bookmark.profile_id = p_profile_id and bookmark.task_id = contract.task_id
   and bookmark.stage_key = contract.stage_key
   and bookmark.task_definition_id = contract.task_definition_id
  left join private.task_participant_states as state
    on state.profile_id = p_profile_id and state.task_id = contract.task_id
   and state.offering_id = contract.offering_id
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

CREATE OR REPLACE FUNCTION private.task_required_answers_complete (
  p_task_id    uuid,
  p_profile_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((count(*) > 0) AND bool_and(score.completed))
    FROM (private.tasks task
      CROSS JOIN LATERAL private.task_stage_scores(task_required_answers_complete.p_profile_id, task.offering_id, task.id)
        score(task_id, stage_id, stage_key, stage_type, is_required, weight, available_points_numerator, available_points_denominator, earned_points_numerator,
        earned_points_denominator, completed, completion_source, bookmarked, generation_locked, has_activity))
   WHERE
     ((task.id = task_required_answers_complete.p_task_id) AND score.is_required AND (score.stage_type = ANY (ARRAY['generated_answer'::private.task_stage_type,
     'shared_answer'::private.task_stage_type])));
END;

ALTER FUNCTION "private"."task_required_answers_complete"(uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."task_stage_scores"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_submission_fingerprint (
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
 SELECT private.task_hmac_digest(p_pepper_key_id, ((p_context || chr(31)) || p_answer))
  AS task_hmac_digest;
END;

ALTER FUNCTION "private"."task_submission_fingerprint"(uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.task_version_stage_points (
  p_task_version_id    uuid,
  p_stage_id           uuid,
  p_credit_numerator   numeric,
  p_credit_denominator numeric
)
  RETURNS private.rational_value
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select private.weighted_points(
    version.points_numerator,
    version.points_denominator,
    stage.weight,
    weights.total_weight,
    p_credit_numerator,
    p_credit_denominator
  )
  from private.task_versions as version
  join private.task_version_stages as stage
    on stage.task_version_id = version.id
   and stage.task_definition_id = version.task_definition_id
   and stage.task_key = version.task_key
   and stage.id = p_stage_id
  cross join lateral (
    select sum(weight)::numeric as total_weight
    from private.task_version_stages
    where task_version_id = version.id
  ) as weights
  where version.id = p_task_version_id;
$function$;

ALTER FUNCTION "private"."task_version_stage_points"(uuid, uuid, numeric, numeric) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.transfer_offering_ownership (
  p_offering_id          uuid,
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
  v_target_membership public.offering_memberships%rowtype;
begin
  if p_offering_id is null or p_new_owner_profile_id is null or p_actor_profile_id is null then
    raise null_value_not_allowed using message = 'offering_ownership_transfer_arguments_required';
  end if;

  if p_reason is null or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000 then
    raise invalid_parameter_value using message = 'invalid_offering_membership_reason';
  end if;

  -- All membership mutations lock the offering row, so ownership changes are
  -- serialized with staff and participant membership changes.
  perform 1
  from public.offerings as offering
  where offering.id = p_offering_id
  for no key update;

  if not found then
    raise no_data_found using message = 'offering_not_found';
  end if;

  select membership.profile_id
  into v_current_owner_profile_id
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id
    and membership.role = 'owner'
    and membership.status = 'active'
  for update;

  if not found then
    raise object_not_in_prerequisite_state using message = 'offering_requires_active_owner';
  end if;

  if p_actor_profile_id <> v_current_owner_profile_id then
    raise insufficient_privilege using message = 'offering_owner_required';
  end if;

  if p_new_owner_profile_id = v_current_owner_profile_id then
    return;
  end if;

  select membership.*
  into v_target_membership
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id
    and membership.profile_id = p_new_owner_profile_id
    and membership.status = 'active'
  for update;

  if not found then
    raise no_data_found using message = 'offering_owner_target_membership_not_found';
  end if;

  if v_target_membership.role <> 'staff' then
    raise object_not_in_prerequisite_state using message = 'offering_owner_target_must_be_staff';
  end if;

  -- Demote first so the partial unique index can enforce one active owner
  -- throughout the transaction, then promote the selected staff member.
  update public.offering_memberships
  set role = 'staff'
  where offering_id = p_offering_id
    and profile_id = v_current_owner_profile_id;

  perform private.record_offering_membership_event(
    p_offering_id, v_current_owner_profile_id, 'owner', 'active', 'staff', 'active',
    p_actor_profile_id, p_reason
  );

  update public.offering_memberships
  set role = 'owner'
  where offering_id = p_offering_id
    and profile_id = p_new_owner_profile_id;

  perform private.record_offering_membership_event(
    p_offering_id, v_target_membership.profile_id, v_target_membership.role,
    v_target_membership.status, 'owner', 'active', p_actor_profile_id, p_reason
  );
end
$function$;

ALTER FUNCTION "private"."transfer_offering_ownership"(uuid, uuid, uuid, text) OWNER TO "ainigma_function_owner";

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
  if p_new_role is null or p_new_role not in ('owner', 'staff', 'participant') then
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
      p_new_role in ('owner', 'staff')
      and v_actor_role <> 'owner'
    )
    or (
      p_new_role = 'participant'
      and v_actor_role not in ('owner', 'staff')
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

  if v_actor_role = 'staff' and v_membership.role <> 'participant' then
    raise insufficient_privilege using message = 'offering_staff_admin_required';
  end if;

  -- Revoking a membership an eligibility check already ended still changes it:
  -- the revocation becomes the staff's decision, which a request cannot undo.
  if v_membership.role = p_new_role and v_membership.status = p_new_status
    and (p_new_status <> 'revoked' or v_membership.revocation_source = 'staff')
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
      -- Every caller acts for an active owner or staff member of the offering.
      revocation_source = case when p_new_status = 'revoked' then 'staff'::private.offering_membership_revocation_source end
  where offering_id = p_offering_id
    and profile_id = p_profile_id;

  perform private.record_offering_membership_event(
    p_offering_id, p_profile_id, v_membership.role, v_membership.status,
    p_new_role, p_new_status, p_actor_profile_id, p_reason
  );
end
$function$;

ALTER FUNCTION "private"."transition_offering_membership"(uuid, uuid, private.offering_membership_role, private.offering_membership_status, uuid, text) OWNER TO
  "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.try_lock_participant (
  p_offering_id uuid,
  p_profile_id  uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform 1 from public.offerings as offering where offering.id = p_offering_id for share skip locked;
  if not found then
    return false;
  end if;
  perform 1 from public.offering_memberships as membership
  where membership.offering_id = p_offering_id and membership.profile_id = p_profile_id
  for no key update skip locked;
  return found;
end
$function$;

ALTER FUNCTION "private"."try_lock_participant"(uuid, uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.valid_ingress_relay_reports (
  p_reports jsonb,
  p_shape   jsonb
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select coalesce(pg_catalog.bool_and(
    private.jsonb_matches_object_shape(report.value, p_shape)
    and private.jsonb_is_nonnegative_integer(report.value->'input_bytes')
    and private.jsonb_is_nonnegative_integer(report.value->'output_bytes')
    and pg_catalog.pg_input_is_valid(report.value->>'session_id', 'uuid')
    and pg_catalog.pg_input_is_valid(report.value->>'input_bytes', 'bigint')
    and pg_catalog.pg_input_is_valid(report.value->>'output_bytes', 'bigint')
  ), false)
  from pg_catalog.jsonb_array_elements(p_reports) as report(value)
$function$;

ALTER FUNCTION "private"."valid_ingress_relay_reports"(jsonb, jsonb) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.valid_task_capabilities (
  p_capabilities private.task_capability[]
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((cardinality(p_capabilities) <= 32) AND (array_position(p_capabilities, (NULL::text)::private.task_capability) IS NULL) AND (( SELECT count(*) AS count
            FROM unnest(valid_task_capabilities.p_capabilities) capability(VALUE)) = ( SELECT count(DISTINCT capability.value) AS count
            FROM unnest(valid_task_capabilities.p_capabilities) capability(VALUE))));
END;

ALTER FUNCTION "private"."valid_task_capabilities"(private.task_capability[]) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_task_labels (
  p_labels jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((jsonb_typeof(p_labels) = 'object'::text) AND (( SELECT count(*) AS count
            FROM jsonb_object_keys(valid_task_labels.p_labels) label(key)) <= 64) AND (NOT (EXISTS ( SELECT 1
            FROM jsonb_each(valid_task_labels.p_labels) label(key, VALUE)
           WHERE
             ((label.key !~ '^[a-z][a-z0-9_.:-]{0,63}$'::text) OR (jsonb_typeof(label.value) <> 'string'::text) OR ((label.value #>> '{}'::text[]) = ''::text) OR ((label.value #>>
             '{}'::text[]) <> btrim((label.value #>> '{}'::text[]))) OR (char_length((label.value #>> '{}'::text[])) > 128))))));
END;

ALTER FUNCTION "private"."valid_task_labels"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_task_semver (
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
    and p_value ~ '^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$',
    false
  );
$function$;

CREATE OR REPLACE FUNCTION private.valid_task_buildable (
  p_buildable jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN (jsonb_typeof(p_buildable) IS DISTINCT FROM 'array'::text) THEN false
             ELSE ((jsonb_array_length(p_buildable) <= 256) AND (NOT (EXISTS ( SELECT 1
                FROM jsonb_array_elements(valid_task_buildable.p_buildable) declared(VALUE)
               WHERE
                 ((NOT private.jsonb_matches_object_shape(declared.value, '{"version": "string", "task_key": "string", "track_key": "string"}'::jsonb)) OR (NOT
                 private.valid_task_semver((declared.value ->> 'version'::text))))))))
         END
  AS "case";
END;

ALTER FUNCTION "private"."valid_task_buildable"(jsonb) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."valid_task_semver"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_task_service (
  p_service jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (private.jsonb_matches_object_shape(p_service, '{"port": "number", "readiness": "object"}'::jsonb) AND private.jsonb_is_nonnegative_integer((p_service -> 'port'::text)) AND
   (((p_service -> 'port'::text) >= '1'::jsonb) AND ((p_service -> 'port'::text) <= '65535'::jsonb)) AND
         CASE
             WHEN ((p_service #>> '{readiness,type}'::text[]) = 'http'::text) THEN
               (private.jsonb_matches_object_shape((p_service -> 'readiness'::text), '{"path": "string", "type": "string", "status": "number"}'::jsonb) AND
               private.jsonb_is_nonnegative_integer((p_service #> '{readiness,status}'::text[])) AND
               (((p_service #> '{readiness,status}'::text[]) >= '200'::jsonb) AND ((p_service #> '{readiness,status}'::text[]) <= '299'::jsonb)) AND
               ((octet_length((p_service #>> '{readiness,path}'::text[])) >= 1) AND (octet_length((p_service #>> '{readiness,path}'::text[])) <= 256)) AND
               (((p_service #>> '{readiness,path}'::text[]) COLLATE "C") ~ '^/([a-zA-Z0-9._~-]+/)*[a-zA-Z0-9._~-]*$'::text) AND
               ((p_service #>> '{readiness,path}'::text[]) !~ '/[.]{1,2}(/|$)'::text))
             ELSE ((p_service -> 'readiness'::text) = ANY (ARRAY['{"type": "tcp"}'::jsonb, '{"type": "ssh"}'::jsonb]))
         END);
END;

CREATE OR REPLACE FUNCTION private.range_valid_http_task (
  p_task jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN
               private.jsonb_matches_object_shape(p_task,
               '{"points": "object", "stages": "array", "backend": "string", "task_key": "string", "category_key": "string", "task_version": "string"}'::jsonb,
               '{"service": "object", "ingress_policy": "object"}'::jsonb) THEN
               (((p_task ->> 'backend'::text) = 'instance'::text) AND ((p_task ->> 'category_key'::text) = 'http'::text) AND ((NOT (p_task ? 'service'::text)) OR
               private.valid_task_service((p_task -> 'service'::text))) AND private.jsonb_is_nonnegative_integer((p_task #> '{points,numerator}'::text[])) AND
               (((p_task #> '{points,numerator}'::text[]) >= '1'::jsonb) AND ((p_task #> '{points,numerator}'::text[]) <= '1000000'::jsonb)) AND
               (((p_task -> 'points'::text) - 'numerator'::text) = '{"denominator": 1}'::jsonb) AND private.jsonb_is_nonnegative_integer((p_task #> '{points,denominator}'::text[]))
               AND ((NOT (p_task ? 'ingress_policy'::text)) OR private.range_valid_ingress_policy((p_task -> 'ingress_policy'::text))) AND
             CASE
                 WHEN ((jsonb_array_length((p_task -> 'stages'::text)) >= 1) AND (jsonb_array_length((p_task -> 'stages'::text)) <= 64)) THEN
                   ( SELECT ((count(*) = count(DISTINCT (jsonb_array_elements.value ->> 'stage_key'::text))) AND bool_and((((jsonb_array_elements.value ->> 'stage_key'::text) ~
                   '^[a-z][a-z0-9_-]{0,63}$'::text) AND private.jsonb_is_nonnegative_integer((jsonb_array_elements.value -> 'weight'::text)) AND
                   private.jsonb_is_nonnegative_integer((jsonb_array_elements.value -> 'max_answer_bytes'::text)) AND
                   (((jsonb_array_elements.value -> 'weight'::text) >= '1'::jsonb) AND ((jsonb_array_elements.value -> 'weight'::text) <= '1000000'::jsonb)) AND
                   (jsonb_array_elements.value = private.range_http_stage((jsonb_array_elements.value ->> 'stage_key'::text), (jsonb_array_elements.value -> 'weight'::text))))))
                    FROM jsonb_array_elements((range_valid_http_task.p_task -> 'stages'::text)) jsonb_array_elements(VALUE))
                 ELSE false
             END)
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_valid_http_task"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_valid_manifest (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE jsonb_typeof(p_task)
             WHEN 'object'::text THEN private.range_valid_http_task(p_task)
             WHEN 'array'::text THEN
             CASE
                 WHEN ((jsonb_array_length(p_task) >= 1) AND (jsonb_array_length(p_task) <= 64)) THEN
                   ( SELECT ((count(*) = count(DISTINCT (range_manifest_items.contract ->> 'task_key'::text))) AND
                   bool_and(COALESCE((private.range_valid_http_task(range_manifest_items.contract) AND (jsonb_typeof(((range_valid_manifest.p_task ->
                   ((range_manifest_items.item_no)::integer - 1)) -> 'image_digest'::text)) = 'string'::text) AND (range_manifest_items.image_digest ~ '^[0-9a-f]{64}$'::text)),
                   false)) AND
                   ((range_valid_manifest.p_image_digest = (range_valid_manifest.p_task #>> '{0,image_digest}'::text[])) OR (range_valid_manifest.p_image_digest =
                   private.range_source_digest(range_valid_manifest.p_task))))
                    FROM private.range_manifest_items(range_valid_manifest.p_task, range_valid_manifest.p_image_digest) range_manifest_items(item_no, contract, image_digest))
                 ELSE false
             END
             ELSE false
         END
  AS "case";
END;

ALTER FUNCTION "private"."range_valid_manifest"(jsonb, text) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."valid_task_service"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_task_stage_contract (
  p_type             private.task_stage_type,
  p_weight           integer,
  p_normalizer       private.task_normalizer,
  p_verifier_kind    private.task_verifier_kind,
  p_max_answer_bytes integer,
  p_scoring_mode     private.task_scoring_mode  DEFAULT 'automatic'::private.task_scoring_mode
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(p_weight >= 0 and (
    (p_type = 'bookmark' and p_weight = 0 and p_normalizer is null
      and p_verifier_kind is null and p_max_answer_bytes is null
      and p_scoring_mode = 'automatic')
    or (p_scoring_mode = 'automatic'
      and p_type in ('generated_answer', 'shared_answer')
      and (p_type <> 'shared_answer' or p_weight = 0)
      and p_normalizer is not null and p_verifier_kind is not null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
    or (p_scoring_mode = 'manual'
      and p_type = 'generated_answer'
      and p_normalizer is null and p_verifier_kind is null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
  ), false);
$function$;

ALTER FUNCTION "private"."valid_task_stage_contract"(private.task_stage_type, integer, private.task_normalizer, private.task_verifier_kind, integer, private.task_scoring_mode)
  OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.validate_task_bookmark_stage()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_stage_type private.task_stage_type;
begin
  select stage.stage_type
  into v_stage_type
  from private.task_version_stages as stage
  where stage.id = new.stage_id
    and stage.task_version_id = new.task_version_id
    and stage.stage_key = new.stage_key;

  if v_stage_type is distinct from 'bookmark' then
    raise check_violation using message = 'bookmark_stage_required';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_task_bookmark_stage"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_task_release_publication()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if new.service is not null and (not private.valid_task_service(new.service) or not exists (
    select 1 from private.task_versions where id = new.task_version_id and backend = 'instance'
  )) then
    raise sqlstate 'PT400' using message = 'invalid_task_service';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-contract:' || new.task_definition_id::text, 0
  ));
  -- The first publication pins the service for this version, including
  -- legacy absence. A publisher may omit the optional content digest.
  if exists (
    select 1 from private.track_release_tasks as mapping
    where mapping.task_definition_id = new.task_definition_id
      and mapping.task_version_id = new.task_version_id
      and mapping.service is distinct from new.service
  ) then
    raise sqlstate 'PT409' using message = 'release_task_mapping_conflict';
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."validate_task_release_publication"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_task_score_event()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_submission private.task_submissions%rowtype;
  v_reviewer_role private.offering_membership_role;
  v_reviewer_status private.offering_membership_status;
  v_offering_status private.offering_status;
  v_current_task_version_id uuid;
  v_current_stage_id uuid;
  v_current_max_points private.rational_value;
  v_expected_credit private.rational_value;
begin
  if new.event_kind <> 'review' then
    return new;
  end if;

  select submission.*
  into v_submission
  from private.task_submissions as submission
  where submission.submission_id = new.source_submission_id;

  if not found or row(
    new.profile_id,
    new.task_id,
    new.offering_id,
    new.task_version_id,
    new.generation_id,
    new.stage_id,
    new.stage_key,
    new.attempt_number
  ) is distinct from row(
    v_submission.profile_id,
    v_submission.task_id,
    v_submission.offering_id,
    v_submission.task_version_id,
    v_submission.generation_id,
    v_submission.stage_id,
    v_submission.stage_key,
    v_submission.attempt_number
  ) then
    raise check_violation using message = 'task_review_submission_mismatch';
  end if;

  select membership.role,
         membership.status,
         offering.status,
         task.task_version_id,
         current_stage.id
  into v_reviewer_role,
       v_reviewer_status,
       v_offering_status,
       v_current_task_version_id,
       v_current_stage_id
  from public.offerings as offering
  join public.offering_memberships as membership
    on membership.offering_id = offering.id
   and membership.profile_id = new.reviewer_profile_id
  join private.tasks as task
    on task.id = new.task_id
   and task.offering_id = offering.id
  join private.task_version_stages as current_stage
    on current_stage.task_version_id = task.task_version_id
   and current_stage.task_definition_id = task.task_definition_id
   and current_stage.task_key = task.task_key
   and current_stage.stage_key = new.stage_key
  where offering.id = new.offering_id;

  if not found
    or v_reviewer_status <> 'active'
    or v_reviewer_role not in ('owner', 'staff')
    or new.reviewer_role <> v_reviewer_role
    or v_offering_status = 'archived'
  then
    raise check_violation using message = 'task_review_contract_mismatch';
  end if;

  v_current_max_points := private.task_version_stage_points(
    v_current_task_version_id,
    v_current_stage_id,
    1,
    1
  );

  if new.points_awarded_numerator * (v_current_max_points).denominator
    > (v_current_max_points).numerator * new.points_awarded_denominator
  then
    raise check_violation using message = 'task_review_contract_mismatch';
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
    raise check_violation using message = 'task_review_contract_mismatch';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_task_score_event"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_task_stage_publication()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-contract:' || new.task_definition_id::text, 0
  ));
  if exists (
    select 1 from private.task_version_stages as stage
    where stage.task_version_id = new.task_version_id
      and stage.stage_key = new.stage_key
  ) then
    return new; -- Registration retries still validate all metadata in the RPC.
  end if;
  if exists (
    select 1 from private.track_release_tasks
    where task_version_id = new.task_version_id
  ) then
    raise sqlstate 'PT409' using message = 'task_version_published';
  end if;
  if exists (
    select 1 from private.task_version_stages as stage
    where stage.task_definition_id = new.task_definition_id
      and stage.stage_key = new.stage_key
      and (stage.stage_type is distinct from new.stage_type
        or stage.scoring_mode is distinct from new.scoring_mode
        or stage.normalizer is distinct from new.normalizer
        or stage.verifier_kind is distinct from new.verifier_kind
        or stage.allow_generated_answer_reuse is distinct from new.allow_generated_answer_reuse)
  ) then
    raise sqlstate 'PT409' using message = 'task_stage_identity_conflict';
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."validate_task_stage_publication"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.validate_task_submission_scoring_mode()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_scoring_mode private.task_scoring_mode;
begin
  select stage.scoring_mode
  into v_scoring_mode
  from private.task_version_stages as stage
  where stage.id = new.stage_id
    and stage.task_version_id = new.task_version_id
    and stage.stage_key = new.stage_key;

  if not found then
    return new;
  end if;

  if (
    v_scoring_mode = 'manual'
    and new.verdict not in ('submitted_for_review', 'invalid_format')
  ) or (
    v_scoring_mode = 'automatic'
    and new.verdict = 'submitted_for_review'
  ) then
    raise check_violation using message = 'task_submission_scoring_mode_mismatch';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_task_submission_scoring_mode"() OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.worker_recent (
  p_last_seen timestamp with time zone
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT COALESCE((p_last_seen >= (statement_timestamp() - '00:00:35'::interval)), false)
  AS "coalesce";
END;

ALTER FUNCTION "private"."worker_recent"(timestamp WITH time zone) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_route_ready (
  p_worker_host_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT
            FROM (((private.worker_hosts h
              JOIN private.worker_ingress_endpoints e USING (worker_host_id))
              JOIN private.ingress_allowed_worker_endpoints route USING (endpoint_id))
              JOIN private.ingress_hosts i USING (ingress_host_id))
           WHERE
             ((h.worker_host_id = worker_route_ready.p_worker_host_id) AND (h.worker_kind = 'instance_worker'::private.worker_kind) AND (h.status =
             'active'::private.worker_host_status) AND (i.status = 'active'::private.ingress_host_status) AND e.enabled AND
             (e.transport = 'local_unix'::private.ingress_transport_kind) AND (h.current_process_generation IS NOT NULL) AND (i.current_process_generation IS
             NOT NULL) AND private.worker_recent(h.last_seen_at) AND private.worker_recent(i.last_seen_at))))
  AS "exists";
END;

ALTER FUNCTION "private"."worker_route_ready"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.extend_category_deadline (
  p_offering_route_key text,
  p_category_key       text,
  p_new_deadline       timestamp with time zone,
  p_reason             text,
  p_idempotency_key    text,
  p_target_profile_id  uuid                     DEFAULT NULL::uuid
)
  RETURNS TABLE (
    offering_key       text,
    category_key       text,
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
  v_category_key private.category_key;
  v_idempotency_key private.task_idempotency_key;
  v_offering_id uuid;
  v_group_id uuid;
  v_group_deadline timestamptz;
  v_old_extension timestamptz;
  v_previous_deadline timestamptz;
  v_effective_deadline timestamptz;
  v_event private.category_deadline_events%rowtype;
  v_membership_role private.offering_membership_role;
  v_membership_status private.offering_membership_status;
  v_instance record;
  v_cleanup_delay integer;
begin
  v_category_key := p_category_key::private.category_key;
  v_idempotency_key := p_idempotency_key::private.task_idempotency_key;

  if p_new_deadline is null or p_new_deadline <= clock_timestamp() then
    raise sqlstate 'PT400' using message = 'deadline_must_be_in_the_future';
  end if;

  if p_reason is null
    or p_reason <> btrim(p_reason)
    or char_length(p_reason) not between 1 and 2000
  then
    raise sqlstate 'PT400' using message = 'invalid_deadline_extension_reason';
  end if;

  -- Lock in offering -> group order, matching membership and publication paths.
  select offering.id,
         group_row.id,
         group_row.submission_deadline
  into v_offering_id,
       v_group_id,
       v_group_deadline
  from public.offerings as offering
  join private.categories as group_row
    on group_row.offering_id = offering.id
   and group_row.category_key = v_category_key
  where offering.route_key = p_offering_route_key
  for no key update of offering, group_row;

  if v_offering_id is null
    or not private.has_offering_role(
      v_offering_id,
      array['owner', 'staff']::private.offering_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  if p_target_profile_id is not null then
    select membership.role, membership.status
    into v_membership_role, v_membership_status
    from public.offering_memberships as membership
    where membership.offering_id = v_offering_id
      and membership.profile_id = p_target_profile_id
    for share;

    if v_membership_role is distinct from 'participant'
      or v_membership_status is distinct from 'active'
    then
      raise sqlstate 'PT404' using message = 'offering_not_found';
    end if;

    select extension_row.extended_until
    into v_old_extension
    from private.category_participant_extensions as extension_row
    where extension_row.category_id = v_group_id
      and extension_row.offering_id = v_offering_id
      and extension_row.profile_id = p_target_profile_id
    for update;
  end if;

  select event_row.*
  into v_event
  from private.category_deadline_events as event_row
  where event_row.category_id = v_group_id
    and event_row.offering_id = v_offering_id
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
    select (select offering.offering_key::text from public.offerings as offering where offering.id = v_offering_id),
           v_category_key::text,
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
    update private.categories as group_row
    set submission_deadline = p_new_deadline
    where group_row.id = v_group_id
      and group_row.offering_id = v_offering_id;
  else
    v_previous_deadline := case
      when v_group_deadline is null then v_old_extension
      when v_old_extension is null then v_group_deadline
      else greatest(v_group_deadline, v_old_extension)
    end;

    if v_old_extension is not null and p_new_deadline <= v_old_extension then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    insert into private.category_participant_extensions (
      category_id,
      offering_id,
      profile_id,
      extended_until
    )
    values (
      v_group_id,
      v_offering_id,
      p_target_profile_id,
      p_new_deadline
    )
    on conflict (category_id, profile_id) do update
    set extended_until = excluded.extended_until;
  end if;

  v_effective_deadline := private.effective_category_deadline(
    v_group_id,
    v_offering_id,
    p_target_profile_id
  );

  insert into private.category_deadline_events (
    category_id,
    offering_id,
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
    v_offering_id,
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
      task.id as task_id, instance.profile_id
    from private.task_instances as instance
    join private.tasks as task
      on task.id = instance.task_id
     and task.offering_id = instance.offering_id
    where task.category_id = v_group_id
      and instance.offering_id = v_offering_id
      and instance.state = 'ready'
      and (p_target_profile_id is null or instance.profile_id = p_target_profile_id)
  loop
    v_cleanup_delay := greatest(1, ceil(extract(epoch from
      least(
        v_instance.expires_at,
        private.effective_task_deadline(
          v_instance.task_id, v_offering_id, v_instance.profile_id
        )
      ) - clock_timestamp()
    ))::integer);
    perform private.ensure_task_instance_cleanup(v_instance.instance_id, v_cleanup_delay);
  end loop;

  return query
  select (select offering.offering_key::text from public.offerings as offering where offering.id = v_offering_id),
         v_category_key::text,
         v_event.target_profile_id,
         v_event.effective_deadline,
         v_event.id,
         v_event.created_at;
end
$function$;

REVOKE ALL ON FUNCTION "public"."extend_category_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."extend_category_deadline"(text, text, timestamp WITH time zone, text, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_ingress_connection_status()
  RETURNS TABLE (
    task_id                  uuid,
    task_key                 text,
    instance_state           private.task_instance_state,
    connection_host          text,
    connection_port          integer,
    ingress_enabled          boolean,
    rate_limit_enabled       boolean,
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
    task.id,
    task.task_key::text,
    instance.state,
    instance.connection_host,
    instance.connection_port,
    policy.enabled,
    policy.rate_limit_enabled,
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
  from private.task_instances as instance
  join private.tasks as task
    on task.id = instance.task_id
   and task.offering_id = instance.offering_id
  join private.task_ingress_policies as policy
    on policy.task_id = task.id
   and policy.revision = task.ingress_policy_revision
  join private.active_participants as membership
    on membership.offering_id = instance.offering_id
   and membership.profile_id = instance.profile_id
  left join private.task_ingress_accounting as accounting
    on accounting.profile_id = instance.profile_id
   and accounting.task_id = instance.task_id
  left join lateral (
    select count(*) as admissions, min(session.admitted_at) + interval '1 hour' as retry_at
    from private.ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.task_id = instance.task_id
      and session.admitted_at > clock_timestamp() - interval '1 hour'
  ) as recent on true
  left join lateral (
    select session.outcome, session.updated_at
    from private.ingress_sessions as session
    where session.profile_id = instance.profile_id
      and session.task_id = instance.task_id
      and session.outcome is not null
    order by session.admitted_at desc, session.session_id
    limit 1
  ) as latest on true
  where instance.profile_id = private.current_profile_id()
    and instance.state in ('provisioning', 'ready', 'cleanup_pending')
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_ingress_connection_status"() FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_ingress_connection_status"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_ingress_ticket()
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
  select ingress_ticket.token, ingress_ticket.generation::integer,
    ingress_ticket.created_at, ingress_ticket.rotated_at
  from private.ingress_tickets as ingress_ticket
  where ingress_ticket.profile_id = private.current_profile_id()
    and ingress_ticket.revoked_at is null
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_ingress_ticket"() FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_ingress_ticket"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_offering_progress (
  p_offering_route_key text
)
  RETURNS TABLE (
    offering_key                 text,
    required_stages_completed    integer,
    required_stages_total        integer,
    earned_points_numerator      text,
    earned_points_denominator    text,
    available_points_numerator   text,
    available_points_denominator text,
    progress_percent             integer,
    progress_status              private.task_progress_status,
    locked_tasks                 integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  v_offering_id := private.require_offering(p_offering_route_key, '{participant}');

  return query
  with stage_rows as (
    select * from private.task_stage_scores(v_actor_profile_id, v_offering_id)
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
           count(distinct rows.task_id) filter (where rows.generation_locked)::integer as locked_count
    from stage_rows as rows
  )
  select (select offering.offering_key::text from public.offerings as offering where offering.id = v_offering_id),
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
         private.task_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
         summary.locked_count
  from summary;
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_offering_progress"(text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_offering_progress"(text) OWNER TO "ainigma_function_owner";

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

REVOKE ALL ON FUNCTION "public"."get_my_profile"() FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_profile"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_task_download (
  p_task_id   uuid,
  p_output_id uuid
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
         output.object_digest::text,
         output.size_bytes
  from private.task_generation_outputs as output
  join private.task_generations as generation
    on generation.generation_id = output.generation_id
  join private.task_generation_artifacts as artifact
    on artifact.generation_id = output.generation_id
  join private.tasks as task
    on task.id = output.task_id
   and task.task_version_id = generation.task_version_id
   and task.availability = 'enabled'
  join public.offerings as offering
    on offering.id = output.offering_id
   and offering.status = 'published'
  join private.active_participants as membership
    on membership.offering_id = output.offering_id
   and membership.profile_id = v_profile_id
  where output.output_id = p_output_id
    and output.task_id = p_task_id
    and output.output_kind = 'download'
    and output.profile_id = v_profile_id
    and generation.slot = 'current'
    and generation.status = 'ready';

  if not found then
    raise sqlstate 'PT404' using message = 'task_output_not_found';
  end if;
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_task_download"(uuid, uuid) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_task_download"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_task_generation (
  p_task_id uuid
)
  RETURNS TABLE (
    task_id               uuid,
    task_key              text,
    current_generation_id uuid,
    current_status        private.task_generation_status,
    current_task_version  text,
    current_backend       private.task_backend,
    pending_generation_id uuid,
    pending_status        private.task_generation_status,
    pending_task_version  text,
    pending_backend       private.task_backend,
    generation_locked     boolean,
    started_at            timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
  v_task_key private.task_key;
begin
  v_actor_profile_id := private.current_profile_id();

  select task.offering_id, task.task_key
  into v_offering_id, v_task_key
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where task.id = p_task_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  return query
  select p_task_id,
         v_task_key::text,
         current_generation.generation_id,
         current_generation.status,
         current_version.task_version::text,
         current_generation.backend,
         pending_generation.generation_id,
         pending_generation.status,
         pending_version.task_version::text,
         pending_generation.backend,
         state.generation_locked_at is not null,
         state.started_at
  from (select 1) as anchor
  left join private.task_participant_states as state
    on state.profile_id = v_actor_profile_id
   and state.task_id = p_task_id
   and state.offering_id = v_offering_id
  left join private.task_generations as current_generation
    on current_generation.profile_id = v_actor_profile_id
   and current_generation.task_id = p_task_id
   and current_generation.slot = 'current'
  left join private.task_versions as current_version
    on current_version.id = current_generation.task_version_id
   and current_version.task_definition_id = current_generation.task_definition_id
  left join private.task_generations as pending_generation
    on pending_generation.profile_id = v_actor_profile_id
   and pending_generation.task_id = p_task_id
   and pending_generation.slot = 'pending'
  left join private.task_versions as pending_version
    on pending_version.id = pending_generation.task_version_id
   and pending_version.task_definition_id = pending_generation.task_definition_id;
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_task_generation"(uuid) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_task_generation"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_task_instance (
  p_instance_id uuid
)
  RETURNS TABLE (
    instance_id              uuid,
    task_id                  uuid,
    task_key                 text,
    task_version             text,
    state                    private.task_instance_state,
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
  select instance.instance_id, instance.task_id, task.task_key::text,
    version.task_version::text, instance.state, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host::text, instance.connection_port::integer
  from private.task_instances as instance
  join private.tasks as task on task.id = instance.task_id and task.offering_id = instance.offering_id
  join private.task_versions as version on version.id = task.task_version_id
  join private.active_participants as membership on membership.offering_id = instance.offering_id
    and membership.profile_id = instance.profile_id
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_task_instance"(uuid) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_task_instance"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_task_outputs (
  p_task_id uuid
)
  RETURNS TABLE (
    generation_id    uuid,
    output_id        uuid,
    output_key       text,
    output_kind      private.task_generation_output_kind,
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
    select 1 from private.tasks as task
    join private.active_participants as membership on membership.offering_id = task.offering_id
      and membership.profile_id = v_profile_id
    where task.id = p_task_id
  ) then raise sqlstate 'PT404' using message = 'task_not_found'; end if;
  return query
  select output.generation_id, output.output_id, output.output_key, output.output_kind,
    case when output.output_kind = 'download'
      then coalesce(output.download_name::text, output.output_key)
    end,
    case when output.output_kind = 'download'
      then coalesce(output.media_type::text, 'application/octet-stream')
    end,
    output.object_digest::text, output.size_bytes, output.instruction_data
  from private.task_generation_outputs as output
  join private.task_generations as generation on generation.generation_id = output.generation_id
  join private.task_generation_artifacts as artifact on artifact.generation_id = output.generation_id
  join private.tasks as task
    on task.id = output.task_id
   and task.task_version_id = generation.task_version_id
   and task.availability = 'enabled'
  join public.offerings as offering
    on offering.id = output.offering_id
   and offering.status = 'published'
  where output.profile_id = v_profile_id and output.task_id = p_task_id
    and generation.slot = 'current' and generation.status = 'ready'
  order by output.output_key;
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_task_outputs"(uuid) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_task_outputs"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_task_progress (
  p_offering_route_key text,
  p_task_key           text
)
  RETURNS TABLE (
    task_id                            uuid,
    task_key                           text,
    task_version                       text,
    stage_key                          text,
    stage_type                         private.task_stage_type,
    required                           boolean,
    weight                             integer,
    available_points_numerator         text,
    available_points_denominator       text,
    earned_points_numerator            text,
    earned_points_denominator          text,
    completed                          boolean,
    completion_source                  private.task_completion_source,
    bookmarked                         boolean,
    effective_deadline                 timestamp with time zone,
    generation_locked                  boolean,
    progress_status                    private.task_progress_status,
    required_stages_completed          integer,
    required_stages_total              integer,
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
  v_offering_id uuid;
  v_task_id uuid;
  v_task_key private.task_key;
  v_task_version private.task_semver;
  v_effective_deadline timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();

  select offering.id,
         task.id,
         task.task_key,
         version.task_version
  into v_offering_id,
       v_task_id,
       v_task_key,
       v_task_version
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
   and task.task_key = p_task_key
  join private.task_versions as version
    on version.id = task.task_version_id
   and version.task_definition_id = task.task_definition_id
   and version.task_key = task.task_key
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where offering.route_key = p_offering_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  v_effective_deadline := private.effective_task_deadline(
    v_task_id,
    v_offering_id,
    v_actor_profile_id
  );

  return query
  with stage_rows as (
    select * from private.task_stage_scores(v_actor_profile_id, v_offering_id, v_task_id)
  ),
  activity as (
    select coalesce(state.started_at is not null, false)
      or exists (
        select 1
        from private.task_stage_progress as progress
        where progress.profile_id = v_actor_profile_id
          and progress.task_id = v_task_id
      )
      or exists (
        select 1
        from private.task_bookmarks as bookmark
        where bookmark.profile_id = v_actor_profile_id
          and bookmark.task_id = v_task_id
      ) as has_activity
    from private.task_participant_states as state
    where state.profile_id = v_actor_profile_id
      and state.task_id = v_task_id
      and state.offering_id = v_offering_id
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
    from stage_rows as rows
  )
  select v_task_id,
         v_task_key::text,
         v_task_version::text,
         rows.stage_key::text,
         rows.stage_type,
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
         private.task_progress_status(summary.required_total, summary.required_completed, summary.has_activity),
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
  from stage_rows as rows
  cross join summary
  left join private.task_participant_states as state
    on state.profile_id = v_actor_profile_id
   and state.task_id = v_task_id
   and state.offering_id = v_offering_id;
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_task_progress"(text, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_task_progress"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_task_submission (
  p_submission_id uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    task_id                              uuid,
    task_key                             text,
    task_version                         text,
    stage_key                            text,
    scoring_mode                         private.task_scoring_mode,
    verdict                              private.task_submission_verdict,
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
    completion_source                    private.task_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_role                        private.offering_membership_role,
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
         detail.task_id,
         detail.task_key::text,
         detail.task_version::text,
         detail.stage_key::text,
         detail.scoring_mode,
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
  from private.task_submission_details as detail
  join private.active_participants as membership
    on membership.offering_id = detail.offering_id
   and membership.profile_id = detail.profile_id
  where detail.submission_id = p_submission_id
    and detail.profile_id = v_actor_profile_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_submission_not_found';
  end if;
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_task_submission"(uuid) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_task_submission"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_task_workspace_status (
  p_task_id uuid
)
  RETURNS TABLE (
    task_id           uuid,
    task_key          text,
    task_version      text,
    has_instance      boolean,
    workspace_state   public.task_workspace_state,
    generation_id     uuid,
    instance_id       uuid,
    requested_at      timestamp with time zone,
    failure_code      text,
    support_reference text
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_task record;
  v_generation private.task_generations%rowtype;
  v_instance private.task_instances%rowtype;
  v_build_status private.task_generation_operation_status;
  v_provision_status private.task_generation_operation_status;
  v_workspace_state public.task_workspace_state;
  v_failure_code text;
begin
  select task.id,
         task.task_key,
         task.task_version_id,
         version.task_version,
         version.backend
  into v_task
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
   and task.availability = 'enabled'
  join private.task_versions as version
    on version.id = task.task_version_id
   and version.task_definition_id = task.task_definition_id
   and version.task_key = task.task_key
   and version.backend in ('artifact', 'instance')
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where task.id = p_task_id
    and offering.status = 'published';

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  -- A pending replacement is what the participant is waiting for. Otherwise the
  -- current usable generation wins over historical terminal attempts.
  select generation.*
  into v_generation
  from private.task_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.task_id = v_task.id
    and generation.task_version_id = v_task.task_version_id
    and generation.backend = v_task.backend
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
      v_task.id,
      v_task.task_key::text,
      v_task.task_version::text,
      v_task.backend = 'instance',
      'not_started'::public.task_workspace_state,
      null::uuid,
      null::uuid,
      null::timestamptz,
      null::text,
      null::text;
    return;
  end if;

  select operation.status
  into v_build_status
  from private.task_generation_operations as operation
  where operation.generation_id = v_generation.generation_id
    and operation.operation_kind = 'build_task_artifact';

  if v_task.backend = 'artifact' then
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
    from private.task_instances as instance
    where instance.generation_id = v_generation.generation_id;

    select operation.status
    into v_provision_status
    from private.task_generation_operations as operation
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
    v_task.id,
    v_task.task_key::text,
    v_task.task_version::text,
    v_task.backend = 'instance',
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

REVOKE ALL ON FUNCTION "public"."get_my_task_workspace_status"(uuid) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_task_workspace_status"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_offering_task_submission (
  p_offering_route_key text,
  p_submission_id      uuid
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    participant_display_name             text,
    task_id                              uuid,
    task_key                             text,
    task_version                         text,
    stage_key                            text,
    scoring_mode                         private.task_scoring_mode,
    verdict                              private.task_submission_verdict,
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
    completion_source                    private.task_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_profile_id                  uuid,
    reviewer_display_name                text,
    reviewer_role                        private.offering_membership_role,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering_id uuid;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,staff}');

  return query
  select detail.submission_id,
         detail.profile_id,
         participant.display_name,
         detail.task_id,
         detail.task_key::text,
         detail.task_version::text,
         detail.stage_key::text,
         detail.scoring_mode,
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
  from private.task_submission_details as detail
  join public.profiles as participant on participant.id = detail.profile_id
  left join public.profiles as reviewer on reviewer.id = detail.reviewer_profile_id
  where detail.submission_id = p_submission_id
    and detail.offering_id = v_offering_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_submission_not_found';
  end if;
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_offering_task_submission"(text, uuid) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_offering_task_submission"(text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_task_instances (
  p_offering_route_key text,
  p_task_key           text DEFAULT NULL::text
)
  RETURNS TABLE (
    instance_id              uuid,
    task_id                  uuid,
    task_key                 text,
    task_version             text,
    state                    private.task_instance_state,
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
declare v_profile_id uuid; v_offering_id uuid; v_task_key private.task_key;
begin
  if p_offering_route_key is null then raise sqlstate 'PT400' using message = 'offering_key_required'; end if;
  v_profile_id := private.current_profile_id();
  v_offering_id := private.require_offering(p_offering_route_key, '{participant}');
  if p_task_key is not null then v_task_key := p_task_key::private.task_key; end if;
  return query
  select instance.instance_id, instance.task_id, task.task_key::text,
    version.task_version::text, instance.state, instance.authorized_at,
    instance.provisioning_deadline_at, instance.expires_at, instance.ready_at, instance.stopped_at,
    instance.connection_protocol, instance.connection_host::text, instance.connection_port::integer
  from private.task_instances as instance
  join private.tasks as task on task.id = instance.task_id and task.offering_id = instance.offering_id
  join private.task_versions as version on version.id = task.task_version_id
  where instance.profile_id = v_profile_id and instance.offering_id = v_offering_id
    and (v_task_key is null or task.task_key = v_task_key)
  order by instance.created_at desc, instance.instance_id;
end
$function$;

REVOKE ALL ON FUNCTION "public"."list_my_task_instances"(text, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."list_my_task_instances"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_task_submissions (
  p_offering_route_key   text,
  p_task_key             text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id                        uuid,
    task_id                              uuid,
    task_key                             text,
    task_version                         text,
    stage_key                            text,
    scoring_mode                         private.task_scoring_mode,
    verdict                              private.task_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.task_completion_source,
    review_event_id                      bigint,
    review_completed                     boolean,
    review_credit_numerator              text,
    review_credit_denominator            text,
    review_points_awarded_numerator      text,
    review_points_awarded_denominator    text,
    review_feedback                      text,
    reviewer_role                        private.offering_membership_role,
    reviewed_at                          timestamp with time zone
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
  v_task_id uuid;
  v_limit integer;
begin
  v_actor_profile_id := private.current_profile_id();

  select offering.id, task.id
  into v_offering_id, v_task_id
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
   and task.task_key = p_task_key
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where offering.route_key = p_offering_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select detail.submission_id,
         detail.task_id,
         detail.task_key::text,
         detail.task_version::text,
         detail.stage_key::text,
         detail.scoring_mode,
         detail.verdict,
         detail.automatic_points_awarded_numerator::text,
         detail.automatic_points_awarded_denominator::text,
         detail.attempt_number,
         detail.generation_id,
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
  from private.task_submission_details as detail
  where detail.profile_id = v_actor_profile_id
    and detail.offering_id = v_offering_id
    and detail.task_id = v_task_id
    and (
      p_cursor_submitted_at is null
      or detail.submitted_at < p_cursor_submitted_at
      or (
        detail.submitted_at = p_cursor_submitted_at
        and p_cursor_submission_id is not null
        and detail.submission_id < p_cursor_submission_id
      )
    )
  order by detail.submitted_at desc, detail.submission_id desc
  limit v_limit;
end
$function$;

REVOKE ALL ON FUNCTION "public"."list_my_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."list_my_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_offering_task_scores (
  p_offering_route_key text,
  p_task_key           text    DEFAULT NULL::text,
  p_cursor_event_id    bigint  DEFAULT NULL::bigint,
  p_limit              integer DEFAULT 50
)
  RETURNS TABLE (
    profile_id                   uuid,
    participant_display_name     text,
    task_id                      uuid,
    task_key                     text,
    task_version                 text,
    stage_key                    text,
    required                     boolean,
    weight                       integer,
    available_points_numerator   text,
    available_points_denominator text,
    earned_points_numerator      text,
    earned_points_denominator    text,
    credit_numerator             text,
    credit_denominator           text,
    completion_source            private.task_completion_source,
    generation_id                uuid,
    score_event_id               bigint,
    attempt_number               integer,
    completed_at                 timestamp with time zone,
    effective_deadline           timestamp with time zone,
    generation_locked            boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering_id uuid;
  v_limit integer;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,staff}');

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select progress.profile_id,
         profile.display_name,
         progress.task_id,
         task.task_key::text,
         version.task_version::text,
         progress.stage_key::text,
         stage.is_required,
         stage.weight::integer,
         available_points.numerator::text,
         available_points.denominator::text,
         earned_points.numerator::text,
         earned_points.denominator::text,
         progress.credit_numerator::text,
         progress.credit_denominator::text,
         progress.source::text::private.task_completion_source,
         progress.source_generation_id,
         event_row.score_event_id,
         event_row.attempt_number::integer,
         progress.completed_at,
         private.effective_task_deadline(
           progress.task_id,
           progress.offering_id,
           progress.profile_id
         ),
         state.generation_locked_at is not null
  from private.task_stage_progress as progress
  join public.profiles as profile
    on profile.id = progress.profile_id
  join private.tasks as task
    on task.id = progress.task_id
   and task.offering_id = progress.offering_id
  join private.task_versions as version
    on version.id = task.task_version_id
  join private.task_version_stages as stage
    on stage.task_version_id = task.task_version_id
   and stage.stage_key = progress.stage_key
  cross join lateral private.task_version_stage_points(
    task.task_version_id,
    stage.id,
    1,
    1
  ) as available_points
  cross join lateral private.task_version_stage_points(
    task.task_version_id,
    stage.id,
    progress.credit_numerator,
    progress.credit_denominator
  ) as earned_points
  join private.task_score_events as event_row
    on event_row.score_event_id = progress.source_score_event_id
  left join private.task_participant_states as state
    on state.profile_id = progress.profile_id
   and state.task_id = progress.task_id
   and state.offering_id = progress.offering_id
  where progress.offering_id = v_offering_id
    and (
      p_task_key is null
      or task.task_key::text = p_task_key
    )
    and (
      p_cursor_event_id is null
      or event_row.score_event_id < p_cursor_event_id
    )
  order by event_row.score_event_id desc
  limit v_limit;
end
$function$;

REVOKE ALL ON FUNCTION "public"."list_offering_task_scores"(text, text, bigint, integer) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."list_offering_task_scores"(text, text, bigint, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_offering_task_submissions (
  p_offering_route_key   text,
  p_task_key             text                     DEFAULT NULL::text,
  p_cursor_submitted_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_cursor_submission_id uuid                     DEFAULT NULL::uuid,
  p_limit                integer                  DEFAULT 50
)
  RETURNS TABLE (
    submission_id                        uuid,
    profile_id                           uuid,
    participant_display_name             text,
    task_id                              uuid,
    task_key                             text,
    task_version                         text,
    stage_key                            text,
    scoring_mode                         private.task_scoring_mode,
    verdict                              private.task_submission_verdict,
    automatic_points_awarded_numerator   text,
    automatic_points_awarded_denominator text,
    attempt_number                       integer,
    generation_id                        uuid,
    submitted_at                         timestamp with time zone,
    current_completed                    boolean,
    current_points_awarded_numerator     text,
    current_points_awarded_denominator   text,
    completion_source                    private.task_completion_source,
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
  v_offering_id uuid;
  v_limit integer;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,staff}');

  v_limit := coalesce(p_limit, 50);
  if v_limit < 1 or v_limit > 100 then
    raise sqlstate 'PT400' using message = 'invalid_page_limit';
  end if;

  return query
  select detail.submission_id,
         detail.profile_id,
         participant.display_name,
         detail.task_id,
         detail.task_key::text,
         detail.task_version::text,
         detail.stage_key::text,
         detail.scoring_mode,
         detail.verdict,
         detail.automatic_points_awarded_numerator::text,
         detail.automatic_points_awarded_denominator::text,
         detail.attempt_number,
         detail.generation_id,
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
         detail.reviewed_at
  from private.task_submission_details as detail
  join public.profiles as participant on participant.id = detail.profile_id
  where detail.offering_id = v_offering_id
    and (
      p_task_key is null
      or detail.task_key::text = p_task_key
    )
    and (
      p_cursor_submitted_at is null
      or detail.submitted_at < p_cursor_submitted_at
      or (
        detail.submitted_at = p_cursor_submitted_at
        and p_cursor_submission_id is not null
        and detail.submission_id < p_cursor_submission_id
      )
    )
  order by detail.submitted_at desc, detail.submission_id desc
  limit v_limit;
end
$function$;

REVOKE ALL ON FUNCTION "public"."list_offering_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."list_offering_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_task_generation (
  p_task_id         uuid,
  p_task_version    text,
  p_idempotency_key text
)
  RETURNS TABLE (
    task_id       uuid,
    task_key      text,
    task_version  text,
    backend       private.task_backend,
    generation_id uuid,
    status        private.task_generation_status,
    slot          private.task_generation_slot,
    requested_at  timestamp with time zone,
    ready_at      timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_requested_version private.task_semver;
  v_idempotency_key private.task_idempotency_key;
  v_task private.tasks%rowtype;
  v_task_version private.task_semver;
  v_backend private.task_backend;
  v_state private.task_participant_states%rowtype;
  v_existing_generation private.task_generations%rowtype;
  v_current_generation private.task_generations%rowtype;
  v_deadline timestamptz;
  v_generation private.task_generations%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_participant(task.offering_id, v_actor_profile_id)
  from private.tasks as task where task.id = p_task_id;

  -- Resolve membership before validating caller-supplied version/key domains.
  -- An unauthorized task therefore has one stable outward error.
  select task.*
  into v_task
  from private.tasks as task
  join private.active_participants as membership
    on membership.offering_id = task.offering_id
   and membership.profile_id = v_actor_profile_id
  where task.id = p_task_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  if p_task_version is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'generation_request_required';
  end if;

  v_requested_version := p_task_version::private.task_semver;
  v_idempotency_key := p_idempotency_key::private.task_idempotency_key;

  select version.task_version, version.backend
  into v_task_version, v_backend
  from private.task_versions as version
  where version.id = v_task.task_version_id
    and version.task_definition_id = v_task.task_definition_id
    and version.task_key = v_task.task_key;

  -- This row is the serialization point for current/pending replacement
  -- requests and the future scoring/promotion transaction.
  insert into private.task_participant_states (
    profile_id,
    task_id,
    offering_id
  )
  values (
    v_actor_profile_id,
    v_task.id,
    v_task.offering_id
  )
  on conflict on constraint task_participant_states_pkey do nothing;

  select state.*
  into v_state
  from private.task_participant_states as state
  where state.profile_id = v_actor_profile_id
    and state.task_id = v_task.id
  for update;

  -- Matching retries are returned after current authorization, even when the
  -- original generation is now superseded or the deadline has passed.
  select generation.*
  into v_existing_generation
  from private.task_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.task_id = v_task.id
    and generation.request_idempotency_key = v_idempotency_key;

  if found then
    if not exists (
      select 1
      from private.task_versions as version
      where version.id = v_existing_generation.task_version_id
        and version.task_definition_id = v_existing_generation.task_definition_id
        and version.task_version = v_requested_version
    ) then
      raise sqlstate 'PT409' using message = 'generation_idempotency_conflict';
    end if;

    return query
    select v_existing_generation.task_id,
           v_task.task_key::text,
           version.task_version::text,
           v_existing_generation.backend,
           v_existing_generation.generation_id,
           v_existing_generation.status,
           v_existing_generation.slot,
           v_existing_generation.requested_at,
           v_existing_generation.ready_at
    from private.task_versions as version
    where version.id = v_existing_generation.task_version_id
      and version.task_definition_id = v_existing_generation.task_definition_id;
    return;
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;

  if v_task.availability <> 'enabled' then
    raise sqlstate 'PT409' using message = 'task_unavailable';
  end if;

  if v_requested_version <> v_task_version then
    raise sqlstate 'PT409' using message = 'task_version_mismatch';
  end if;

  v_deadline := private.effective_task_deadline(
    v_task.id,
    v_task.offering_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  if exists (
    select 1
    from private.task_generations as generation
    where generation.profile_id = v_actor_profile_id
      and generation.task_id = v_task.id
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
      from private.task_generations as generation
      where generation.profile_id = v_actor_profile_id
        and generation.backend = 'instance'
        and generation.slot = 'pending'
    ) then
      raise sqlstate 'PT409' using message = 'instance_generation_already_pending';
    end if;
  end if;

  select generation.*
  into v_current_generation
  from private.task_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.task_id = v_task.id
    and generation.slot = 'current'
  for update;

  -- Downloadable tasks have one ready file set per published version.
  -- A fresh request key must not let participants replace their files/answers.
  -- Failed builds (no ready current generation) and newly published versions
  -- can still be generated. Instance-backed labs retain their lifecycle.
  if v_backend = 'artifact'
     and v_current_generation.status = 'ready'
     and v_current_generation.task_version_id = v_task.task_version_id then
    return query
    select v_current_generation.task_id,
           v_task.task_key::text,
           v_task_version::text,
           v_current_generation.backend,
           v_current_generation.generation_id,
           v_current_generation.status,
           v_current_generation.slot,
           v_current_generation.requested_at,
           v_current_generation.ready_at;
    return;
  end if;

  perform private.consume_task_request_limit(v_actor_profile_id);

  insert into private.task_generations (
    profile_id,
    task_id,
    offering_id,
    track_release_id,
    task_definition_id,
    task_version_id,
    backend,
    slot,
    status,
    request_idempotency_key
  )
  values (
    v_actor_profile_id,
    v_task.id,
    v_task.offering_id,
    v_task.track_release_id,
    v_task.task_definition_id,
    v_task.task_version_id,
    v_backend,
    'pending',
    'pending',
    v_idempotency_key
  )
  returning * into v_generation;

  -- Static tasks have no external work, so their candidate is
  -- completed and promoted within this same transaction. Artifact and instance
  -- candidates remain pending until the orchestration stage completes them.
  if v_backend = 'static' then
    if v_current_generation.generation_id is not null then
      update private.task_generations as generation
      set slot = null,
          status = 'superseded',
          superseded_at = clock_timestamp()
      where generation.generation_id = v_current_generation.generation_id;
    end if;

    update private.task_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning * into v_generation;
  else
    perform private.enqueue_task_generation_operation(v_generation.generation_id);
  end if;

  return query
  select v_generation.task_id,
         v_task.task_key::text,
         v_task_version::text,
         v_generation.backend,
         v_generation.generation_id,
         v_generation.status,
         v_generation.slot,
         v_generation.requested_at,
         v_generation.ready_at;
end
$function$;

REVOKE ALL ON FUNCTION "public"."request_task_generation"(uuid, text, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."request_task_generation"(uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_task_instance_restart (
  p_instance_id     uuid,
  p_idempotency_key text
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                private.task_instance_control_kind,
    control_status              private.task_instance_control_status,
    successor_generation_id     uuid,
    successor_generation_status private.task_generation_status,
    instance_state              private.task_instance_state,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_key private.task_idempotency_key;
  v_instance private.task_instances%rowtype;
  v_generation private.task_generations%rowtype;
  v_state private.task_participant_states%rowtype;
  v_control private.task_instance_control_operations%rowtype;
  v_existing private.task_instance_control_operations%rowtype;
  v_version text;
  v_successor_generation_id uuid;
  v_successor_key private.task_idempotency_key;
begin
  perform private.lock_active_participant(target.offering_id, target.profile_id)
  from private.task_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_restart_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.task_idempotency_key;
  select instance.* into v_instance from private.task_instances as instance
  join private.active_participants as membership on membership.offering_id = instance.offering_id
    and membership.profile_id = instance.profile_id
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
  select control.* into v_existing from private.task_instance_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'restart' then
      raise sqlstate 'PT409' using message = 'instance_control_idempotency_conflict';
    end if;
    return query select * from private.task_instance_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  select generation.* into v_generation from private.task_generations as generation
  where generation.generation_id = v_instance.generation_id for update;
  if not found or v_generation.status <> 'ready' or v_generation.slot <> 'current' then
    raise sqlstate 'PT409' using message = 'instance_instance_not_current';
  end if;
  select state.* into v_state from private.task_participant_states as state
  where state.profile_id = v_profile_id and state.task_id = v_instance.task_id
    and state.offering_id = v_instance.offering_id for update;
  if not found or v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'task_generation_locked';
  end if;
  if v_instance.state = 'cleanup_pending' then
    raise sqlstate 'PT409' using message = 'instance_cleanup_pending';
  end if;
  if exists (select 1 from private.task_generations as generation
    where generation.profile_id = v_profile_id and generation.backend = 'instance' and generation.slot = 'pending') then
    raise sqlstate 'PT409' using message = 'instance_generation_already_pending';
  end if;
  select version.task_version::text into v_version from private.task_versions as version
  where version.id = v_generation.task_version_id;
  v_successor_key := ('restart-' || pg_catalog.md5(v_key::text || ':' || v_instance.instance_id::text))::private.task_idempotency_key;
  select successor.generation_id into v_successor_generation_id
  from public.request_task_generation(v_instance.task_id, v_version, v_successor_key::text) as successor;
  if v_instance.state = 'stopped' then
    insert into private.task_instance_control_operations (
      generation_id, profile_id, task_id, offering_id, instance_id, instance_incarnation,
      control_kind, status, successor_generation_id, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.task_id, v_instance.offering_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'restart', 'completed',
      v_successor_generation_id, v_key, clock_timestamp()
    ) returning * into v_control;
  else
    -- A ready lab's one cleanup is queued for its expiry. The restart takes it
    -- over and makes it due now; the successor waits for it to finish.
    update private.task_instances as instance set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id;
    v_control.control_operation_id := private.ensure_task_instance_cleanup(v_instance.instance_id, 0);
    update private.task_instance_control_operations as control
    set control_kind = 'restart', successor_generation_id = v_successor_generation_id,
        request_idempotency_key = v_key
    where control.control_operation_id = v_control.control_operation_id;
  end if;
  return query select * from private.task_instance_control_result(v_control.control_operation_id, v_profile_id);
end
$function$;

REVOKE ALL ON FUNCTION "public"."request_task_instance_restart"(uuid, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."request_task_instance_restart"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_task_instance_stop (
  p_instance_id     uuid,
  p_idempotency_key text
)
  RETURNS TABLE (
    control_operation_id        uuid,
    instance_id                 uuid,
    generation_id               uuid,
    control_kind                private.task_instance_control_kind,
    control_status              private.task_instance_control_status,
    successor_generation_id     uuid,
    successor_generation_status private.task_generation_status,
    instance_state              private.task_instance_state,
    requested_at                timestamp with time zone,
    completed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_key private.task_idempotency_key;
  v_instance private.task_instances%rowtype;
  v_control private.task_instance_control_operations%rowtype;
  v_existing private.task_instance_control_operations%rowtype;
  v_pending_generation_id uuid;
begin
  perform private.lock_participant(target.offering_id, target.profile_id)
  from private.task_instances as target where target.instance_id = p_instance_id;
  if p_instance_id is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'instance_stop_request_required';
  end if;
  v_profile_id := private.current_profile_id();
  v_key := p_idempotency_key::private.task_idempotency_key;
  select instance.* into v_instance from private.task_instances as instance
  join private.active_participants as membership on membership.offering_id = instance.offering_id
    and membership.profile_id = instance.profile_id
  where instance.instance_id = p_instance_id and instance.profile_id = v_profile_id for update of instance;
  if not found then raise sqlstate 'PT404' using message = 'instance_instance_not_found'; end if;
  select control.* into v_existing from private.task_instance_control_operations as control
  where control.profile_id = v_profile_id and control.request_idempotency_key = v_key;
  if found then
    if v_existing.instance_id <> v_instance.instance_id or v_existing.control_kind <> 'stop' then
      raise sqlstate 'PT409' using message = 'instance_control_idempotency_conflict';
    end if;
    return query select * from private.task_instance_control_result(v_existing.control_operation_id, v_profile_id);
    return;
  end if;
  for v_pending_generation_id in select generation.generation_id from private.task_generations as generation
    where generation.profile_id = v_profile_id and generation.task_id = v_instance.task_id
      and generation.offering_id = v_instance.offering_id and generation.backend = 'instance'
      and generation.slot = 'pending' for update
  loop perform private.cancel_task_instance_generation(v_pending_generation_id, 'stop requested'); end loop;
  if v_instance.state = 'stopped' then
    insert into private.task_instance_control_operations (
      generation_id, profile_id, task_id, offering_id, instance_id, instance_incarnation,
      control_kind, status, request_idempotency_key, completed_at
    ) values (
      v_instance.generation_id, v_instance.profile_id, v_instance.task_id, v_instance.offering_id,
      v_instance.instance_id, v_instance.instance_incarnation, 'stop', 'completed', v_key, clock_timestamp()
    ) returning * into v_control;
  else
    -- A stop joins the lab's one cleanup, due now, and never replaces it: a
    -- worker that holds it finishes it. A restart in flight becomes a plain
    -- stop, as its successor was cancelled above.
    update private.task_instances as instance set state = 'cleanup_pending'
    where instance.instance_id = v_instance.instance_id and instance.state <> 'cleanup_pending';
    v_control.control_operation_id := private.ensure_task_instance_cleanup(v_instance.instance_id, 0);
    update private.task_instance_control_operations as control
    set control_kind = 'stop', successor_generation_id = null
    where control.control_operation_id = v_control.control_operation_id and control.control_kind = 'restart';
  end if;
  return query select * from private.task_instance_control_result(v_control.control_operation_id, v_profile_id);
end
$function$;

REVOKE ALL ON FUNCTION "public"."request_task_instance_stop"(uuid, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."request_task_instance_stop"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.review_task_submission (
  p_offering_route_key         text,
  p_submission_id              uuid,
  p_completed                  boolean,
  p_points_awarded_numerator   integer,
  p_points_awarded_denominator integer,
  p_feedback                   text,
  p_idempotency_key            text
)
  RETURNS TABLE (
    score_event_id             bigint,
    submission_id              uuid,
    profile_id                 uuid,
    task_id                    uuid,
    stage_key                  text,
    completed                  boolean,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    credit_numerator           text,
    credit_denominator         text,
    feedback                   text,
    reviewer_profile_id        uuid,
    reviewer_role              private.offering_membership_role,
    reviewed_at                timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
  v_offering_status private.offering_status;
  v_reviewer_role private.offering_membership_role;
  v_idempotency_key private.task_idempotency_key;
  v_feedback text;
  v_submission private.task_submissions%rowtype;
  v_current_task_version_id uuid;
  v_current_stage_id uuid;
  v_requested_points private.rational_value;
  v_current_max_points private.rational_value;
  v_credit private.rational_value;
  v_existing_review private.task_score_events%rowtype;
  v_review private.task_score_events%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();

  if p_completed is null
    or p_points_awarded_numerator is null
    or p_points_awarded_denominator is null
    or p_idempotency_key is null
  then
    raise sqlstate 'PT400' using message = 'task_review_required';
  end if;
  if p_points_awarded_numerator < 0
    or p_points_awarded_denominator <= 0
    or (not p_completed and p_points_awarded_numerator <> 0)
  then
    raise sqlstate 'PT400' using message = 'invalid_task_review_points';
  end if;

  v_requested_points := private.reduce_rational(
    p_points_awarded_numerator,
    p_points_awarded_denominator
  );

  v_idempotency_key := p_idempotency_key::private.task_idempotency_key;
  v_feedback := nullif(pg_catalog.btrim(p_feedback), '');
  if v_feedback is not null and (
    pg_catalog.char_length(v_feedback) > 10000
    or pg_catalog.octet_length(v_feedback) > 65536
  ) then
    raise sqlstate 'PT400' using message = 'task_review_feedback_too_large';
  end if;

  select offering.id
  into v_offering_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  -- Reviews are offering-wide: they serialize with each other, so a retried
  -- idempotency key replays, and with the reviewer's own membership changes.
  perform 1 from public.offerings as offering where offering.id = v_offering_id for no key update;

  select offering.status, membership.role
  into v_offering_status, v_reviewer_role
  from public.offerings as offering
  join public.offering_memberships as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
   and membership.status = 'active'
   and membership.role in ('owner', 'staff')
  where offering.id = v_offering_id;

  if not found then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  -- Matching retries remain stable after archival, but no new review may
  -- mutate the projection of an archived offering.
  select event_row.*
  into v_existing_review
  from private.task_score_events as event_row
  where event_row.event_kind = 'review'
    and event_row.reviewer_profile_id = v_actor_profile_id
    and event_row.offering_id = v_offering_id
    and event_row.idempotency_key = v_idempotency_key;

  if found then
    if v_existing_review.source_submission_id <> p_submission_id
      or v_existing_review.review_completed <> p_completed
      or v_existing_review.points_awarded_numerator <> (v_requested_points).numerator
      or v_existing_review.points_awarded_denominator <> (v_requested_points).denominator
      or v_existing_review.feedback is distinct from v_feedback
    then
      raise sqlstate 'PT409' using message = 'task_review_idempotency_conflict';
    end if;

    return query
    select v_existing_review.score_event_id,
           v_existing_review.source_submission_id,
           v_existing_review.profile_id,
           v_existing_review.task_id,
           v_existing_review.stage_key::text,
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

  if v_offering_status = 'archived' then
    raise sqlstate 'PT409' using message = 'offering_archived_read_only';
  end if;

  select submission.*
  into v_submission
  from private.task_submissions as submission
  where submission.submission_id = p_submission_id
    and submission.offering_id = v_offering_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_submission_not_found';
  end if;

  select task.task_version_id,
         current_stage.id
  into v_current_task_version_id,
       v_current_stage_id
  from private.tasks as task
  join private.task_version_stages as current_stage
    on current_stage.task_version_id = task.task_version_id
   and current_stage.task_definition_id = task.task_definition_id
   and current_stage.task_key = task.task_key
   and current_stage.stage_key = v_submission.stage_key
  where task.id = v_submission.task_id
    and task.offering_id = v_submission.offering_id;

  if not found then
    raise sqlstate 'PT404' using message = 'task_submission_not_found';
  end if;

  v_current_max_points := private.task_version_stage_points(
    v_current_task_version_id,
    v_current_stage_id,
    1,
    1
  );

  if (v_requested_points).numerator * (v_current_max_points).denominator
    > (v_current_max_points).numerator * (v_requested_points).denominator
  then
    raise sqlstate 'PT400' using message = 'task_review_points_exceed_maximum';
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
  from private.task_participant_states as state
  where state.profile_id = v_submission.profile_id
    and state.task_id = v_submission.task_id
    and state.offering_id = v_submission.offering_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'task_participant_state_missing';
  end if;

  insert into private.task_score_events (
    event_kind,
    profile_id,
    task_id,
    offering_id,
    task_version_id,
    generation_id,
    stage_id,
    stage_key,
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
    v_submission.task_id,
    v_submission.offering_id,
    v_submission.task_version_id,
    v_submission.generation_id,
    v_submission.stage_id,
    v_submission.stage_key,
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
    insert into private.task_stage_progress (
      profile_id,
      task_id,
      offering_id,
      task_version_id,
      stage_id,
      stage_key,
      source,
      source_generation_id,
      source_score_event_id,
      credit_numerator,
      credit_denominator,
      completed_at
    )
    values (
      v_submission.profile_id,
      v_submission.task_id,
      v_submission.offering_id,
      v_submission.task_version_id,
      v_submission.stage_id,
      v_submission.stage_key,
      'review',
      v_submission.generation_id,
      v_review.score_event_id,
      (v_credit).numerator,
      (v_credit).denominator,
      v_review.created_at
    )
    on conflict on constraint task_stage_progress_pkey do update
    set offering_id = excluded.offering_id,
        task_version_id = excluded.task_version_id,
        stage_id = excluded.stage_id,
        source = excluded.source,
        source_generation_id = excluded.source_generation_id,
        source_score_event_id = excluded.source_score_event_id,
        credit_numerator = excluded.credit_numerator,
        credit_denominator = excluded.credit_denominator,
        completed_at = excluded.completed_at;
  else
    delete from private.task_stage_progress as progress
    where progress.profile_id = v_submission.profile_id
      and progress.task_id = v_submission.task_id
      and progress.stage_key = v_submission.stage_key;
  end if;

  if private.task_required_answers_complete(
    v_submission.task_id,
    v_submission.profile_id
  ) then
    update private.task_participant_states as state
    set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
    where state.profile_id = v_submission.profile_id
      and state.task_id = v_submission.task_id
      and state.offering_id = v_submission.offering_id;

    update private.task_generations as generation
    set slot = null,
        status = 'cancelled',
        cancelled_at = clock_timestamp(),
        terminal_reason = 'required_stages_reviewed'
    where generation.profile_id = v_submission.profile_id
      and generation.task_id = v_submission.task_id
      and generation.slot = 'pending';
  else
    update private.task_participant_states as state
    set generation_locked_at = null
    where state.profile_id = v_submission.profile_id
      and state.task_id = v_submission.task_id
      and state.offering_id = v_submission.offering_id;
  end if;

  return query
  select v_review.score_event_id,
         v_review.source_submission_id,
         v_review.profile_id,
         v_review.task_id,
         v_review.stage_key::text,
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

REVOKE ALL ON FUNCTION "public"."review_task_submission"(text, uuid, boolean, integer, integer, text, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."review_task_submission"(text, uuid, boolean, integer, integer, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.rotate_my_ingress_ticket (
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
  v_ingress_ticket private.ingress_tickets%rowtype;
  v_ticket record;
  v_offering_id uuid;
begin
  if p_expected_generation is null or p_expected_generation < 1 then
    raise sqlstate 'PT400' using message = 'invalid_ingress_ticket_generation';
  end if;
  -- Rotation closes the profile's live sessions in every offering, so it locks
  -- those participants first, in lock order (24_task_operations), and the
  -- ticket after them, as admission does. An admission that then waits
  -- for the ticket sees it rotated.
  for v_offering_id in
    select distinct session.offering_id
    from private.ingress_sessions as session
    where session.profile_id = v_profile_id
      and session.state in ('reserved', 'active')
    order by session.offering_id
  loop
    perform private.lock_participant(v_offering_id, v_profile_id);
  end loop;
  select ingress_ticket.* into v_ingress_ticket
  from private.ingress_tickets as ingress_ticket
  where ingress_ticket.profile_id = v_profile_id
  for update;
  if not found then
    raise sqlstate 'PT404' using message = 'ingress_ticket_not_found';
  end if;

  if v_ingress_ticket.generation = p_expected_generation + 1 then
    return query select v_ingress_ticket.token, v_ingress_ticket.generation::integer,
      v_ingress_ticket.created_at, v_ingress_ticket.rotated_at;
    return;
  end if;
  if v_ingress_ticket.generation <> p_expected_generation then
    raise sqlstate 'PT409' using message = 'ingress_ticket_generation_conflict';
  end if;

  select generated.* into strict v_ticket
  from private.new_ingress_ticket() as generated;
  update private.ingress_tickets as ingress_ticket
  set token = v_ticket.token,
      token_digest = v_ticket.token_digest,
      generation = ingress_ticket.generation + 1,
      revoked_at = null,
      rotated_at = clock_timestamp()
  where ingress_ticket.profile_id = v_profile_id
  returning ingress_ticket.* into v_ingress_ticket;

  update private.ingress_sessions as session
  set state = 'closing', outcome = 'ticket_rotated', close_reason = 'challenge ticket rotated'
  where session.profile_id = v_profile_id
    and session.state in ('reserved', 'active');

  return query select v_ingress_ticket.token, v_ingress_ticket.generation::integer,
    v_ingress_ticket.created_at, v_ingress_ticket.rotated_at;
end
$function$;

REVOKE ALL ON FUNCTION "public"."rotate_my_ingress_ticket"(integer) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."rotate_my_ingress_ticket"(integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.set_my_task_bookmark (
  p_offering_route_key text,
  p_task_key           text,
  p_task_version       text,
  p_stage_key          text,
  p_completed          boolean
)
  RETURNS TABLE (
    offering_key text,
    task_key     text,
    task_version text,
    stage_key    text,
    completed    boolean,
    updated_at   timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_offering_id uuid;
  v_task_id uuid;
  v_track_release_id uuid;
  v_task_definition_id uuid;
  v_task_version_id uuid;
  v_task_key private.task_key;
  v_task_version private.task_semver;
  v_stage_id uuid;
  v_stage_key private.task_stage_key;
  v_updated_at timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();
  perform private.lock_participant(offering.id, v_actor_profile_id)
  from public.offerings as offering where offering.route_key = p_offering_route_key;

  if p_completed is null then
    raise sqlstate 'PT400' using message = 'bookmark_completion_required';
  end if;

  -- Task/version/stage resolution and participant membership are one
  -- predicate, so staff, revoked participants, stale versions, and answer
  -- stages receive the same not-found response.
  select offering.id,
         task.id,
         task.track_release_id,
         task.task_definition_id,
         task.task_version_id,
         task.task_key,
         version.task_version,
         stage.id,
         stage.stage_key
  into v_offering_id,
       v_task_id,
       v_track_release_id,
       v_task_definition_id,
       v_task_version_id,
       v_task_key,
       v_task_version,
       v_stage_id,
       v_stage_key
  from public.offerings as offering
  join private.tasks as task
    on task.offering_id = offering.id
   and task.task_key = p_task_key
   and task.availability = 'enabled'
  join private.task_versions as version
    on version.id = task.task_version_id
   and version.task_definition_id = task.task_definition_id
   and version.task_key = task.task_key
   and version.task_version = p_task_version
  join private.task_version_stages as stage
    on stage.task_version_id = version.id
   and stage.task_definition_id = version.task_definition_id
   and stage.task_key = version.task_key
   and stage.stage_key = p_stage_key
   and stage.stage_type = 'bookmark'
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_actor_profile_id
  where offering.route_key = p_offering_route_key;

  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;

  insert into private.task_bookmarks (
    profile_id,
    task_id,
    offering_id,
    track_release_id,
    task_definition_id,
    task_version_id,
    stage_id,
    stage_key,
    completed
  )
  values (
    v_actor_profile_id,
    v_task_id,
    v_offering_id,
    v_track_release_id,
    v_task_definition_id,
    v_task_version_id,
    v_stage_id,
    v_stage_key,
    p_completed
  )
  on conflict on constraint task_bookmarks_pkey do update
  set completed = excluded.completed
  returning task_bookmarks.updated_at into v_updated_at;

  return query
  select (select offering.offering_key::text from public.offerings as offering where offering.id = v_offering_id),
         v_task_key::text,
         v_task_version::text,
         v_stage_key::text,
         p_completed,
         v_updated_at;
end
$function$;

REVOKE ALL ON FUNCTION "public"."set_my_task_bookmark"(text, text, text, text, boolean) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."set_my_task_bookmark"(text, text, text, text, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.submit_task_answer (
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text,
  p_stage_key       text DEFAULT NULL::text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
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
begin
  return query select * from private.score_task_answer(
    private.current_profile_id(), p_task_id, p_answer, p_idempotency_key, p_stage_key
  );
end
$function$;

REVOKE ALL ON FUNCTION "public"."submit_task_answer"(uuid, text, text, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."submit_task_answer"(uuid, text, text, text) OWNER TO "ainigma_function_owner";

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
 UPDATE public.profiles
  AS profile SET display_name = update_my_profile.p_display_name
   WHERE (profile.id = private.current_profile_id())
   RETURNING profile.display_name,
     profile.created_at,
     profile.updated_at;
END;

REVOKE ALL ON FUNCTION "public"."update_my_profile"(text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."update_my_profile"(text) OWNER TO "ainigma_function_owner";

CREATE AGGREGATE "private"."rational_sum"(numeric, numeric) (
  SFUNC    = private.add_rational,
  STYPE    = private.rational_value,
  INITCOND = '(0,1)',
  PARALLEL = SAFE
);

CREATE OR REPLACE FUNCTION private.range_awarded_points (
  p_profile_id uuid,
  p_task_id    uuid
)
  RETURNS numeric
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT trim_scale(((awards.points).numerator / (awards.points).denominator))
  AS trim_scale
    FROM ( SELECT private.rational_sum(e.points_awarded_numerator, e.points_awarded_denominator) AS points
            FROM private.task_score_events e
           WHERE ((e.profile_id = range_awarded_points.p_profile_id) AND (e.task_id = range_awarded_points.p_task_id) AND (e.event_kind = 'solve'::private.task_score_event_kind))) awards;
END;

ALTER FUNCTION "private"."range_awarded_points"(uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER AGGREGATE "private"."rational_sum"(numeric, numeric) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."auth_user_links"
  ADD CONSTRAINT "auth_user_links_auth_user_id_fkey" FOREIGN KEY (auth_user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE "private"."categories"
  ADD CONSTRAINT "categories_offering_key_unique" UNIQUE (offering_id, category_key);

ALTER TABLE "private"."category_deadline_events"
  ADD CONSTRAINT "category_deadline_events_group_fkey" FOREIGN KEY (category_id, offering_id) REFERENCES private.categories(id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."category_participant_extensions"
  ADD CONSTRAINT "category_participant_extensions_group_fkey" FOREIGN KEY (category_id, offering_id) REFERENCES private.categories(id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_hosts"
  ADD CONSTRAINT "ingress_hosts_database_login_role_key" UNIQUE (database_login_role);

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  ADD CONSTRAINT "ingress_allowed_worker_endpoints_ingress_host_id_fkey" FOREIGN KEY (ingress_host_id) REFERENCES private.ingress_hosts(ingress_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_ingress_host_id_fkey" FOREIGN KEY (ingress_host_id) REFERENCES private.ingress_hosts(ingress_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_lifecycle_check"
    CHECK
    ((((state = 'reserved'::private.ingress_session_state) AND (activated_at IS NULL) AND (worker_process_generation IS NULL) AND (worker_lease_expires_at IS NULL) AND
    (ingress_closed_at IS NULL) AND (worker_closed_at IS NULL) AND (closed_at IS NULL)) OR ((state = 'active'::private.ingress_session_state) AND (activated_at IS
    NOT NULL) AND (worker_process_generation IS NOT NULL) AND (worker_lease_expires_at IS
    NOT NULL) AND (ingress_closed_at IS NULL) AND (worker_closed_at IS NULL) AND (closed_at IS NULL)) OR
    ((state = 'closing'::private.ingress_session_state) AND (closed_at IS NULL)) OR ((state = 'closed'::private.ingress_session_state) AND (closed_at IS NOT NULL))));

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_limits_check"
    CHECK
    (((max_input_bytes > 0) AND (max_output_bytes > 0) AND ((ingress_input_bytes >= 0) AND (ingress_input_bytes <= max_input_bytes)) AND ((ingress_output_bytes >= 0) AND
    (ingress_output_bytes <= max_output_bytes)) AND ((worker_input_bytes >= 0) AND (worker_input_bytes <= max_input_bytes)) AND
    ((worker_output_bytes >= 0) AND (worker_output_bytes <= max_output_bytes))));

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_reason_check"
    CHECK
    ((((outcome IS NULL) OR ((outcome = btrim(outcome)) AND ((char_length(outcome) >= 1) AND (char_length(outcome) <= 64)))) AND ((close_reason IS NULL) OR ((close_reason =
    btrim(close_reason)) AND ((char_length(close_reason) >= 1) AND (char_length(close_reason) <= 255))))));

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_service_check" CHECK ((service_name = 'main'::text));

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_ticket_check" CHECK (((ticket_generation IS NULL) OR (managed_ticket_digest IS NULL)));

ALTER TABLE "private"."ingress_tickets"
  ADD CONSTRAINT "ingress_tickets_rotation_check" CHECK (((((generation)::integer = 1) AND (rotated_at IS NULL)) OR (((generation)::integer > 1) AND (rotated_at IS NOT NULL))));

ALTER TABLE "private"."ingress_tickets"
  ADD CONSTRAINT "ingress_tickets_token_digest_key" UNIQUE (token_digest);

ALTER TABLE "private"."managed_ingress_grants"
  ADD CONSTRAINT "managed_ingress_grants_issuer_id_profile_id_key" UNIQUE (issuer_id, profile_id);

ALTER TABLE "private"."managed_ingress_grants"
  ADD CONSTRAINT "managed_ingress_grants_pkey" PRIMARY KEY (token_digest);

ALTER TABLE "private"."managed_participants"
  ADD CONSTRAINT "managed_participants_offering_fkey" FOREIGN KEY (offering_id) REFERENCES private.managed_offerings(offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_ingress_grants"
  ADD CONSTRAINT "managed_ingress_grants_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES private.managed_participants(profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_track_members"
  ADD CONSTRAINT "managed_track_members_check" CHECK (((track_key)::text <> (scope_key)::text));

ALTER TABLE "private"."managed_track_members"
  ADD CONSTRAINT "managed_track_members_pkey" PRIMARY KEY (track_key);

ALTER TABLE "private"."offering_membership_events"
  ADD CONSTRAINT "offering_membership_events_previous_state_check" CHECK (((previous_role IS NULL) = (previous_status IS NULL)));

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_source_auth_user_id_fkey" FOREIGN KEY (source_auth_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_verification_window_check" CHECK (((last_verified_at >= verified_at) AND ((revoked_at IS NULL) OR (revoked_at >= verified_at))));

ALTER TABLE "private"."range_agent_runners"
  ADD CONSTRAINT "range_agent_runners_user_id_fkey" FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE "private"."range_agent_runners"
  ADD CONSTRAINT "range_agent_runners_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_agents"
  ADD CONSTRAINT "range_agents_track_key_name_key" UNIQUE (track_key, name);

ALTER TABLE "private"."range_evaluations"
  ADD CONSTRAINT "range_evaluations_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_evaluation_id_agent_id_fkey" FOREIGN KEY (evaluation_id, agent_id) REFERENCES private.range_evaluations(evaluation_id, agent_id);

ALTER TABLE "private"."range_keys"
  ADD CONSTRAINT "range_keys_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_claim_key_id_fkey" FOREIGN KEY (claim_key_id) REFERENCES private.range_keys(key_id);

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_duration_seconds_check" CHECK (((duration_seconds >= 10) AND (duration_seconds <= 3600)));

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_source_revision_check" CHECK ((source_revision ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'::text));

ALTER TABLE "private"."range_operators"
  ADD CONSTRAINT "range_operators_user_id_fkey" FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE "private"."range_compatible_endpoints"
  ADD CONSTRAINT "range_compatible_endpoints_database_login_role_fkey" FOREIGN KEY (database_login_role) REFERENCES private.range_provider_owners(database_login_role);

ALTER TABLE "private"."range_provider_secrets"
  ADD CONSTRAINT "range_provider_secrets_database_login_role_fkey" FOREIGN KEY (database_login_role) REFERENCES private.range_provider_owners(database_login_role);

ALTER TABLE "private"."range_releases"
  ADD CONSTRAINT "range_releases_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES private.managed_offerings(offering_id);

ALTER TABLE "private"."range_evaluations"
  ADD CONSTRAINT "range_evaluations_release_id_fkey" FOREIGN KEY (release_id) REFERENCES private.range_releases(release_id);

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_key_id_fkey" FOREIGN KEY (key_id) REFERENCES private.range_keys(key_id);

ALTER TABLE "private"."range_runner_leases"
  ADD CONSTRAINT "range_runner_leases_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_runner_leases"
  ADD CONSTRAINT "range_runner_leases_key_id_fkey" FOREIGN KEY (key_id) REFERENCES private.range_keys(key_id);

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_agent_id_fkey" FOREIGN KEY (agent_id) REFERENCES private.range_agents(agent_id);

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_check2" CHECK (((close_reason IS NULL) OR (closed_at IS NOT NULL)));

ALTER TABLE "private"."range_activity_events"
  ADD CONSTRAINT "range_activity_events_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."range_operator_starts"
  ADD CONSTRAINT "range_operator_starts_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_profile_id_deadline_at_fkey" FOREIGN KEY (profile_id, deadline_at) REFERENCES private.managed_participants(profile_id, deadline);

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_release_id_fkey" FOREIGN KEY (release_id) REFERENCES private.range_releases(release_id);

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_run_id_sequence_fkey" FOREIGN KEY (run_id, SEQUENCE) REFERENCES private.range_snapshots(run_id, SEQUENCE);

ALTER TABLE "private"."range_snapshots"
  ADD CONSTRAINT "range_snapshots_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."range_stream_events"
  ADD CONSTRAINT "range_stream_events_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

ALTER TABLE "private"."task_bookmarks"
  ADD CONSTRAINT "task_bookmarks_pkey" PRIMARY KEY (profile_id, task_id, stage_key);

ALTER TABLE "private"."task_definitions"
  ADD CONSTRAINT "task_definitions_id_tuple_unique" UNIQUE (id, track_key, task_key);

ALTER TABLE "private"."task_definitions"
  ADD CONSTRAINT "task_definitions_key_unique" UNIQUE (track_key, task_key);

ALTER TABLE "private"."managed_participants"
  ADD CONSTRAINT "managed_participants_flag_key_fkey" FOREIGN KEY (flag_key_id) REFERENCES private.task_flag_keys(vault_secret_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_generation_artifacts"
  ADD CONSTRAINT "task_generation_artifacts_operation_kind_check" CHECK ((operation_kind = 'build_task_artifact'::private.task_generation_operation_kind));

ALTER TABLE "private"."task_generation_artifacts"
  ADD CONSTRAINT "task_generation_artifacts_ref_check"
    CHECK (((artifact_ref = btrim(artifact_ref)) AND ((char_length(artifact_ref) >= 1) AND (char_length(artifact_ref) <= 2048)) AND (artifact_ref !~ '[[:cntrl:]]'::text)));

ALTER TABLE "private"."task_generation_operations"
  ADD CONSTRAINT "task_generation_operations_generation_kind_unique" UNIQUE (generation_id, operation_kind);

ALTER TABLE "private"."task_generation_operations"
  ADD CONSTRAINT "task_generation_operations_identity_unique" UNIQUE (operation_id, generation_id, profile_id, task_id, offering_id, operation_kind);

ALTER TABLE "private"."task_generation_artifacts"
  ADD CONSTRAINT "task_generation_artifacts_operation_fkey" FOREIGN KEY (operation_id, generation_id, profile_id, task_id, offering_id, operation_kind)
    REFERENCES private.task_generation_operations(operation_id, generation_id, profile_id, task_id, offering_id, operation_kind) ON DELETE RESTRICT;

ALTER TABLE "private"."task_generation_operations"
  ADD CONSTRAINT "task_generation_operations_lifecycle_check"
    CHECK
    ((((status = 'queued'::private.task_generation_operation_status) AND (worker_host_id IS NULL) AND (process_generation IS NULL) AND (lease_token IS NULL) AND (lease_expires_at
    IS NULL) AND (claimed_at IS NULL) AND (completed_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'claimed'::private.task_generation_operation_status) AND (worker_host_id IS NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS
    NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS
    NOT NULL) AND (completed_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'completed'::private.task_generation_operation_status) AND (worker_host_id IS NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS
    NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS NOT NULL) AND (completed_at IS
    NOT NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'failed'::private.task_generation_operation_status) AND (worker_host_id IS NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS
    NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS NOT NULL) AND (completed_at IS NULL) AND (failed_at IS
    NOT NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS
    NOT NULL)) OR ((status = 'cancelled'::private.task_generation_operation_status) AND (completed_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS
    NOT NULL) AND (terminal_reason IS
    NOT NULL) AND
    (((worker_host_id IS NULL) AND (process_generation IS NULL) AND (lease_token IS NULL) AND (lease_expires_at IS NULL) AND (claimed_at IS NULL)) OR ((worker_host_id IS
    NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS NOT NULL))))));

ALTER TABLE "private"."task_generation_outputs"
  ADD CONSTRAINT "task_generation_outputs_generation_id_output_key_key" UNIQUE (generation_id, output_key);

ALTER TABLE "private"."task_generation_outputs"
  ADD CONSTRAINT "task_generation_outputs_operation_id_generation_id_profile_fkey" FOREIGN KEY (operation_id, generation_id, profile_id, task_id, offering_id, operation_kind)
    REFERENCES private.task_generation_operations(operation_id, generation_id, profile_id, task_id, offering_id, operation_kind) ON DELETE RESTRICT;

ALTER TABLE "private"."task_generation_outputs"
  ADD CONSTRAINT "task_generation_outputs_operation_kind_check" CHECK ((operation_kind = 'build_task_artifact'::private.task_generation_operation_kind));

ALTER TABLE "private"."task_generation_outputs"
  ADD CONSTRAINT "task_generation_outputs_output_key_check" CHECK ((output_key ~ '^[a-z][a-z0-9_-]{0,63}$'::text));

ALTER TABLE "private"."task_generation_artifacts"
  ADD CONSTRAINT "task_generation_artifacts_generation_fkey" FOREIGN KEY (generation_id, profile_id, task_id, offering_id)
    REFERENCES private.task_generations(generation_id, profile_id, task_id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_generation_operations"
  ADD CONSTRAINT "task_generation_operations_generation_fkey" FOREIGN KEY (generation_id, profile_id, task_id, offering_id)
    REFERENCES private.task_generations(generation_id, profile_id, task_id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_generations"
  ADD CONSTRAINT "task_generations_lifecycle_check"
    CHECK
    ((((status = 'pending'::private.task_generation_status) AND (slot = 'pending'::private.task_generation_slot) AND (ready_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS
    NULL) AND (superseded_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'ready'::private.task_generation_status) AND (slot = 'current'::private.task_generation_slot) AND (ready_at IS
    NOT NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (superseded_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'failed'::private.task_generation_status) AND (slot IS NULL) AND (ready_at IS NULL) AND (failed_at IS
    NOT NULL) AND (cancelled_at IS NULL) AND (superseded_at IS NULL) AND (terminal_reason IS
    NOT NULL)) OR ((status = 'cancelled'::private.task_generation_status) AND (slot IS NULL) AND (ready_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS
    NOT NULL) AND (superseded_at IS NULL) AND (terminal_reason IS NOT NULL)) OR ((status = 'superseded'::private.task_generation_status) AND (slot IS NULL) AND (ready_at IS
    NOT NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (superseded_at IS NOT NULL) AND (terminal_reason IS NULL))));

ALTER TABLE "private"."task_generations"
  ADD CONSTRAINT "task_generations_request_unique" UNIQUE (profile_id, task_id, request_idempotency_key);

ALTER TABLE "private"."task_ingress_accounting"
  ADD CONSTRAINT "task_ingress_accounting_bucket_check" CHECK ((bucket_tokens >= (0)::numeric));

ALTER TABLE "private"."task_ingress_accounting"
  ADD CONSTRAINT "task_ingress_accounting_restriction_check" CHECK ((((restriction_started_at IS NULL) AND (restriction_until IS NULL)) OR ((restriction_started_at IS
    NOT NULL) AND (restriction_until IS NOT NULL) AND (restriction_until > restriction_started_at))));

ALTER TABLE "private"."task_ingress_policies"
  ADD CONSTRAINT "task_ingress_policies_limits_check"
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

ALTER TABLE "private"."task_ingress_policies"
  ADD CONSTRAINT "task_ingress_policies_pkey" PRIMARY KEY (task_id, revision);

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_policy_fkey" FOREIGN KEY (task_id, policy_revision) REFERENCES private.task_ingress_policies(task_id, revision) ON DELETE RESTRICT;

ALTER TABLE "private"."task_ingress_accounting"
  ADD CONSTRAINT "task_ingress_accounting_policy_fkey" FOREIGN KEY (task_id, applied_revision) REFERENCES private.task_ingress_policies(task_id, revision) ON DELETE RESTRICT;

ALTER TABLE "private"."task_instance_capacity"
  ADD CONSTRAINT "task_instance_capacity_global_limit_check" CHECK ((((global_resource_limit)::integer >= 1) AND ((global_resource_limit)::integer <= 1000)));

ALTER TABLE "private"."task_instance_capacity"
  ADD CONSTRAINT "task_instance_capacity_lifetime_check"
    CHECK
    ((((max_lifetime_seconds)::integer >= 60) AND ((max_lifetime_seconds)::integer <= 7200) AND ((max_absolute_lifetime_seconds)::integer >= 60) AND
    ((max_absolute_lifetime_seconds)::integer <= 7200) AND ((max_lifetime_seconds)::integer <= (max_absolute_lifetime_seconds)::integer)));

ALTER TABLE "private"."task_instance_capacity"
  ADD CONSTRAINT "task_instance_capacity_provisioning_limit_check"
    CHECK
    ((((max_concurrent_provisioning)::integer >= 1) AND ((max_concurrent_provisioning)::integer <= 20) AND ((max_concurrent_provisioning)::integer <=
    (global_resource_limit)::integer)));

ALTER TABLE "private"."task_instance_capacity"
  ADD CONSTRAINT "task_instance_capacity_provisioning_timeout_check" CHECK ((((provisioning_timeout_seconds)::integer >= 30) AND ((provisioning_timeout_seconds)::integer <= 900)));

ALTER TABLE "private"."task_instance_control_operations"
  ADD CONSTRAINT "task_instance_control_lifecycle_check"
    CHECK
    ((((status = 'queued'::private.task_instance_control_status) AND (worker_host_id IS NULL) AND (process_generation IS NULL) AND (lease_token IS NULL) AND (lease_expires_at IS
    NULL) AND (claimed_at IS NULL) AND (completed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'claimed'::private.task_instance_control_status) AND (worker_host_id IS NOT NULL) AND (process_generation IS NOT NULL) AND (lease_token IS
    NOT NULL) AND (lease_expires_at IS NOT NULL) AND (claimed_at IS
    NOT NULL) AND (completed_at IS NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'completed'::private.task_instance_control_status) AND (completed_at IS
    NOT NULL) AND (cancelled_at IS NULL) AND (terminal_reason IS NULL)) OR ((status = 'cancelled'::private.task_instance_control_status) AND (cancelled_at IS
    NOT NULL) AND (completed_at IS NULL) AND (terminal_reason IS NOT NULL))));

ALTER TABLE "private"."task_instance_control_operations"
  ADD CONSTRAINT "task_instance_control_request_unique" UNIQUE (profile_id, request_idempotency_key);

ALTER TABLE "private"."task_instance_control_operations"
  ADD CONSTRAINT "task_instance_control_successor_generation_fkey" FOREIGN KEY (successor_generation_id) REFERENCES private.task_generations(generation_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_instance_control_operations"
  ADD CONSTRAINT "task_instance_control_successor_kind_check"
    CHECK
    ((((control_kind = 'stop'::private.task_instance_control_kind) AND (successor_generation_id IS NULL)) OR ((control_kind = 'restart'::private.task_instance_control_kind) AND
    (successor_generation_id IS NOT NULL))));

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_connection_check"
    CHECK
    ((((connection_protocol IS NULL) AND (connection_host IS NULL) AND (connection_port IS NULL)) OR ((connection_protocol = btrim(connection_protocol)) AND
    ((char_length(connection_protocol) >= 1) AND (char_length(connection_protocol) <= 32)) AND (connection_protocol ~ '^[A-Za-z][A-Za-z0-9+.-]*$'::text) AND (connection_host IS
    NOT NULL) AND (connection_port IS NOT NULL))));

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_expiry_check" CHECK (((provisioning_deadline_at > authorized_at) AND (expires_at > authorized_at)));

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_failure_reason_check" CHECK (((failure_reason IS NULL) OR (state = 'cleanup_pending'::private.task_instance_state)));

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_generation_fkey" FOREIGN KEY (generation_id, profile_id, task_id, offering_id)
    REFERENCES private.task_generations(generation_id, profile_id, task_id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_identity_unique" UNIQUE (instance_id, instance_incarnation, generation_id, profile_id, task_id, offering_id);

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_instance_fkey" FOREIGN KEY (instance_id, instance_incarnation, generation_id, profile_id, task_id, offering_id)
    REFERENCES private.task_instances(instance_id, instance_incarnation, generation_id, profile_id, task_id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_instance_control_operations"
  ADD CONSTRAINT "task_instance_control_instance_fkey" FOREIGN KEY (instance_id, instance_incarnation, generation_id, profile_id, task_id, offering_id)
    REFERENCES private.task_instances(instance_id, instance_incarnation, generation_id, profile_id, task_id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_lifecycle_check"
    CHECK
    ((((state = 'provisioning'::private.task_instance_state) AND (provider_instance_ref IS NULL) AND (connection_protocol IS NULL) AND (connection_host IS NULL) AND
    (connection_port IS NULL) AND (ready_at IS NULL) AND (stopped_at IS NULL)) OR ((state = 'ready'::private.task_instance_state) AND (provider_instance_ref IS
    NOT NULL) AND (ready_at IS
    NOT NULL) AND (stopped_at IS NULL)) OR ((state = 'cleanup_pending'::private.task_instance_state) AND (stopped_at IS NULL)) OR
    ((state = 'stopped'::private.task_instance_state) AND (stopped_at IS NOT NULL))));

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_operation_fkey" FOREIGN KEY (operation_id, generation_id, profile_id, task_id, offering_id, operation_kind)
    REFERENCES private.task_generation_operations(operation_id, generation_id, profile_id, task_id, offering_id, operation_kind) ON DELETE RESTRICT;

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_operation_kind_check" CHECK ((operation_kind = 'provision_instance'::private.task_generation_operation_kind));

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_operation_unique" UNIQUE (operation_id, generation_id, profile_id, task_id, offering_id, operation_kind);

ALTER TABLE "private"."managed_ingress_grants"
  ADD CONSTRAINT "managed_ingress_grants_instance_id_fkey" FOREIGN KEY (instance_id) REFERENCES private.task_instances(instance_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_provider_ref_check"
    CHECK
    (((provider_instance_ref IS NULL) OR ((provider_instance_ref = btrim(provider_instance_ref)) AND ((char_length(provider_instance_ref) >= 1) AND
    (char_length(provider_instance_ref) <= 255)) AND (provider_instance_ref !~ '[[:cntrl:]]'::text))));

ALTER TABLE "private"."task_generations"
  ADD CONSTRAINT "task_generations_state_fkey" FOREIGN KEY (profile_id, task_id, offering_id) REFERENCES private.task_participant_states(profile_id, task_id, offering_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."task_score_events"
  ADD CONSTRAINT "task_score_events_feedback_check"
    CHECK (((feedback IS NULL) OR ((btrim(feedback) <> ''::text) AND (char_length(feedback) <= 10000) AND (octet_length(feedback) <= 65536))));

ALTER TABLE "private"."task_score_events"
  ADD CONSTRAINT "task_score_events_generation_fkey" FOREIGN KEY (generation_id, profile_id, task_id, offering_id, task_version_id)
    REFERENCES private.task_generations(generation_id, profile_id, task_id, offering_id, task_version_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_score_events"
  ADD CONSTRAINT "task_score_events_review_shape_check" CHECK ((((event_kind = 'review'::private.task_score_event_kind) AND (source_submission_id IS
    NOT NULL) AND (reviewer_profile_id IS
    NOT NULL) AND (reviewer_role = ANY (ARRAY['owner'::private.offering_membership_role, 'staff'::private.offering_membership_role])) AND (review_completed IS
    NOT NULL) AND (idempotency_key IS
    NOT NULL) AND (reason IS NULL)) OR
    ((event_kind <> 'review'::private.task_score_event_kind) AND (reviewer_profile_id IS NULL) AND (reviewer_role IS NULL) AND (review_completed IS NULL) AND (feedback IS NULL) AND
    (idempotency_key IS NULL))));

ALTER TABLE "private"."task_stage_progress"
  ADD CONSTRAINT "task_stage_progress_generation_fkey" FOREIGN KEY (source_generation_id, profile_id, task_id, offering_id, task_version_id)
    REFERENCES private.task_generations(generation_id, profile_id, task_id, offering_id, task_version_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_stage_progress"
  ADD CONSTRAINT "task_stage_progress_pkey" PRIMARY KEY (profile_id, task_id, stage_key);

ALTER TABLE "private"."task_stage_progress"
  ADD CONSTRAINT "task_stage_progress_score_event_fkey" FOREIGN KEY (source_score_event_id) REFERENCES private.task_score_events(score_event_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_submissions"
  ADD CONSTRAINT "task_submissions_generation_fkey" FOREIGN KEY (generation_id, profile_id, task_id, offering_id, task_version_id)
    REFERENCES private.task_generations(generation_id, profile_id, task_id, offering_id, task_version_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_score_events"
  ADD CONSTRAINT "task_score_events_submission_fkey" FOREIGN KEY (source_submission_id, profile_id, task_id, offering_id)
    REFERENCES private.task_submissions(submission_id, profile_id, task_id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_submission_answers"
  ADD CONSTRAINT "task_submission_answers_submission_fkey" FOREIGN KEY (submission_id, profile_id, task_id, offering_id)
    REFERENCES private.task_submissions(submission_id, profile_id, task_id, offering_id) ON DELETE CASCADE;

ALTER TABLE "private"."task_submissions"
  ADD CONSTRAINT "task_submissions_idempotency_unique" UNIQUE (profile_id, task_id, idempotency_key);

ALTER TABLE "private"."range_requests"
  ADD CONSTRAINT "range_requests_submission_id_fkey" FOREIGN KEY (submission_id) REFERENCES private.task_submissions(submission_id);

ALTER TABLE "private"."task_submissions"
  ADD CONSTRAINT "task_submissions_verdict_shape_check"
    CHECK ((((verdict = ANY (ARRAY['correct'::private.task_submission_verdict, 'incorrect'::private.task_submission_verdict])) AND (verifier_id IS
    NOT NULL)) OR
    ((verdict = ANY (ARRAY['invalid_format'::private.task_submission_verdict, 'verifier_error'::private.task_submission_verdict,
    'submitted_for_review'::private.task_submission_verdict])) AND (verifier_id IS NULL))));

ALTER TABLE "private"."task_verifier_peppers"
  ADD CONSTRAINT "task_verifier_peppers_lifecycle_check"
    CHECK ((((status = 'active'::private.task_verifier_pepper_status) AND (retired_at IS NULL)) OR ((status = 'retired'::private.task_verifier_pepper_status) AND (retired_at IS
    NOT NULL))));

ALTER TABLE "private"."task_submissions"
  ADD CONSTRAINT "task_submissions_fingerprint_pepper_fkey" FOREIGN KEY (fingerprint_pepper_key_id) REFERENCES private.task_verifier_peppers(pepper_key_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_verifiers"
  ADD CONSTRAINT "task_verifiers_generation_fkey" FOREIGN KEY (generation_id, profile_id, task_id, offering_id, task_version_id)
    REFERENCES private.task_generations(generation_id, profile_id, task_id, offering_id, task_version_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_verifiers"
  ADD CONSTRAINT "task_verifiers_id_tuple_unique" UNIQUE (verifier_id, stage_id);

ALTER TABLE "private"."task_submissions"
  ADD CONSTRAINT "task_submissions_verifier_fkey" FOREIGN KEY (verifier_id, stage_id) REFERENCES private.task_verifiers(verifier_id, stage_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_verifiers"
  ADD CONSTRAINT "task_verifiers_pepper_fkey" FOREIGN KEY (pepper_key_id) REFERENCES private.task_verifier_peppers(pepper_key_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_verifiers"
  ADD CONSTRAINT "task_verifiers_scope_check"
    CHECK
    ((((verifier_kind = 'shared'::private.task_verifier_kind) AND (generation_id IS NULL) AND (profile_id IS NULL) AND (task_id IS NULL) AND (offering_id IS NULL)) OR
    ((verifier_kind = 'generated'::private.task_verifier_kind) AND (generation_id IS NOT NULL) AND (profile_id IS NOT NULL) AND (task_id IS NOT NULL) AND (offering_id IS
    NOT NULL))));

ALTER TABLE "private"."task_version_stages"
  ADD CONSTRAINT "task_version_stages_key_unique" UNIQUE (task_version_id, stage_key);

ALTER TABLE "private"."task_version_stages"
  ADD CONSTRAINT "task_version_stages_reuse_check"
    CHECK
    (((NOT allow_generated_answer_reuse) OR ((stage_type = 'generated_answer'::private.task_stage_type) AND (scoring_mode = 'automatic'::private.task_scoring_mode) AND
    (verifier_kind = 'generated'::private.task_verifier_kind))));

ALTER TABLE "private"."task_version_stages"
  ADD CONSTRAINT "task_version_stages_version_key_unique" UNIQUE (id, task_version_id, stage_key);

ALTER TABLE "private"."task_bookmarks"
  ADD CONSTRAINT "task_bookmarks_stage_fkey" FOREIGN KEY (stage_id, task_version_id, stage_key) REFERENCES private.task_version_stages(id, task_version_id, stage_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."task_score_events"
  ADD CONSTRAINT "task_score_events_stage_fkey" FOREIGN KEY (stage_id, task_version_id, stage_key) REFERENCES private.task_version_stages(id, task_version_id, stage_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."task_stage_progress"
  ADD CONSTRAINT "task_stage_progress_stage_fkey" FOREIGN KEY (stage_id, task_version_id, stage_key) REFERENCES private.task_version_stages(id, task_version_id, stage_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."task_submissions"
  ADD CONSTRAINT "task_submissions_stage_fkey" FOREIGN KEY (stage_id, task_version_id, stage_key) REFERENCES private.task_version_stages(id, task_version_id, stage_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."task_verifiers"
  ADD CONSTRAINT "task_verifiers_stage_fkey" FOREIGN KEY (stage_id, task_version_id, stage_key) REFERENCES private.task_version_stages(id, task_version_id, stage_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."task_versions"
  ADD CONSTRAINT "task_versions_definition_fkey" FOREIGN KEY (task_definition_id, track_key, task_key) REFERENCES private.task_definitions(id, track_key, task_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."task_generations"
  ADD CONSTRAINT "task_generations_version_fkey" FOREIGN KEY (task_version_id, task_definition_id) REFERENCES private.task_versions(id, task_definition_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_versions"
  ADD CONSTRAINT "task_versions_id_tuple_unique" UNIQUE (id, task_definition_id, task_key);

ALTER TABLE "private"."task_version_stages"
  ADD CONSTRAINT "task_version_stages_version_fkey" FOREIGN KEY (task_version_id, task_definition_id, task_key) REFERENCES private.task_versions(id, task_definition_id, task_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."prebuilt_task_images"
  ADD CONSTRAINT "prebuilt_task_images_task_version_id_fkey" FOREIGN KEY (task_version_id) REFERENCES private.task_versions(id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_verifiers"
  ADD CONSTRAINT "task_verifiers_version_fkey" FOREIGN KEY (task_version_id) REFERENCES private.task_versions(id) ON DELETE RESTRICT;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_definition_fkey" FOREIGN KEY (task_definition_id, track_key, task_key) REFERENCES private.task_definitions(id, track_key, task_key) ON DELETE RESTRICT;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_generation_parent_unique" UNIQUE (id, offering_id, task_definition_id);

ALTER TABLE "private"."task_bookmarks"
  ADD CONSTRAINT "task_bookmarks_task_fkey" FOREIGN KEY (task_id, offering_id, task_definition_id) REFERENCES private.tasks(id, offering_id, task_definition_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_generations"
  ADD CONSTRAINT "task_generations_task_fkey" FOREIGN KEY (task_id, offering_id, task_definition_id) REFERENCES private.tasks(id, offering_id, task_definition_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_group_fkey" FOREIGN KEY (category_id, offering_id) REFERENCES private.categories(id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_task_fkey" FOREIGN KEY (task_id, offering_id) REFERENCES private.tasks(id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_participant_states"
  ADD CONSTRAINT "task_participant_states_task_fkey" FOREIGN KEY (task_id, offering_id) REFERENCES private.tasks(id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_ingress_policy_fkey" FOREIGN KEY (id, ingress_policy_revision) REFERENCES private.task_ingress_policies(task_id, revision) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_offering_key_unique" UNIQUE (offering_id, task_key);

ALTER TABLE "private"."range_evaluation_trials"
  ADD CONSTRAINT "range_evaluation_trials_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id);

ALTER TABLE "private"."range_releases"
  ADD CONSTRAINT "range_releases_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id);

ALTER TABLE "private"."range_runs"
  ADD CONSTRAINT "range_runs_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id);

ALTER TABLE "private"."task_ingress_accounting"
  ADD CONSTRAINT "task_ingress_accounting_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_ingress_policies"
  ADD CONSTRAINT "task_ingress_policies_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id) ON DELETE RESTRICT;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_version_fkey" FOREIGN KEY (task_version_id, task_definition_id, task_key) REFERENCES private.task_versions(id, task_definition_id, task_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."track_release_tasks"
  ADD CONSTRAINT "track_release_tasks_definition_fkey" FOREIGN KEY (task_definition_id, track_key, task_key) REFERENCES private.task_definitions(id, track_key, task_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."track_release_tasks"
  ADD CONSTRAINT "track_release_tasks_key_unique" UNIQUE (track_release_id, task_key);

ALTER TABLE "private"."track_release_tasks"
  ADD CONSTRAINT "track_release_tasks_pkey" PRIMARY KEY (track_release_id, task_definition_id);

ALTER TABLE "private"."track_release_tasks"
  ADD CONSTRAINT "track_release_tasks_tuple_unique" UNIQUE (track_release_id, track_key, task_definition_id, task_version_id, task_key);

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_release_mapping_fkey" FOREIGN KEY (track_release_id, track_key, task_definition_id, task_version_id, task_key)
    REFERENCES private.track_release_tasks(track_release_id, track_key, task_definition_id, task_version_id, task_key) ON DELETE RESTRICT;

ALTER TABLE "private"."track_release_tasks"
  ADD CONSTRAINT "track_release_tasks_version_fkey" FOREIGN KEY (task_version_id, task_definition_id, task_key) REFERENCES private.task_versions(id, task_definition_id, task_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."track_release_tasks"
  ADD CONSTRAINT "track_release_tasks_version_unique" UNIQUE (track_release_id, task_definition_id, task_version_id);

ALTER TABLE "private"."task_bookmarks"
  ADD CONSTRAINT "task_bookmarks_release_mapping_fkey" FOREIGN KEY (track_release_id, task_definition_id, task_version_id)
    REFERENCES private.track_release_tasks(track_release_id, task_definition_id, task_version_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_generations"
  ADD CONSTRAINT "task_generations_release_mapping_fkey" FOREIGN KEY (track_release_id, task_definition_id, task_version_id)
    REFERENCES private.track_release_tasks(track_release_id, task_definition_id, task_version_id) ON DELETE RESTRICT;

ALTER TABLE "private"."track_releases"
  ADD CONSTRAINT "track_releases_artifact_ref_check" CHECK (((artifact_ref = btrim(artifact_ref)) AND ((char_length(artifact_ref) >= 1) AND (char_length(artifact_ref) <= 2048))));

ALTER TABLE "private"."track_releases"
  ADD CONSTRAINT "track_releases_id_track_key_unique" UNIQUE (id, track_key);

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_release_fkey" FOREIGN KEY (track_release_id, track_key) REFERENCES private.track_releases(id, track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."track_release_tasks"
  ADD CONSTRAINT "track_release_tasks_release_fkey" FOREIGN KEY (track_release_id, track_key) REFERENCES private.track_releases(id, track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."range_releases"
  ADD CONSTRAINT "range_releases_release_id_fkey" FOREIGN KEY (release_id) REFERENCES private.track_releases(id);

ALTER TABLE "private"."track_release_sources"
  ADD CONSTRAINT "track_release_sources_track_release_id_fkey" FOREIGN KEY (track_release_id) REFERENCES private.track_releases(id) ON DELETE RESTRICT;

ALTER TABLE "private"."track_releases"
  ADD CONSTRAINT "track_releases_source_commit_sha_check" CHECK ((source_commit_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'::text));

ALTER TABLE "private"."tracks"
  ADD CONSTRAINT "tracks_pkey" PRIMARY KEY (track_key);

ALTER TABLE "private"."managed_track_members"
  ADD CONSTRAINT "managed_track_members_scope_key_fkey" FOREIGN KEY (scope_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_worker_hosts"
  ADD CONSTRAINT "managed_worker_hosts_track_key_fkey" FOREIGN KEY (track_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."task_definitions"
  ADD CONSTRAINT "task_definitions_track_fkey" FOREIGN KEY (track_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."track_releases"
  ADD CONSTRAINT "track_releases_track_fkey" FOREIGN KEY (track_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_hosts"
  ADD CONSTRAINT "worker_hosts_database_login_role_key" UNIQUE (database_login_role);

ALTER TABLE "private"."worker_hosts"
  ADD CONSTRAINT "worker_hosts_offering_scope_check"
    CHECK (((worker_kind = 'instance_worker'::private.worker_kind) OR ((worker_kind = 'artifact_builder'::private.worker_kind) AND (offering_id IS NULL))));

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_worker_hosts"
  ADD CONSTRAINT "managed_worker_hosts_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_generation_operations"
  ADD CONSTRAINT "task_generation_operations_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_instance_control_operations"
  ADD CONSTRAINT "task_instance_control_operations_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_instances"
  ADD CONSTRAINT "task_instances_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_allowed_worker_endpoints"
  ADD CONSTRAINT "ingress_allowed_worker_endpoints_endpoint_id_fkey" FOREIGN KEY (endpoint_id) REFERENCES private.worker_ingress_endpoints(endpoint_id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_endpoint_id_fkey" FOREIGN KEY (endpoint_id) REFERENCES private.worker_ingress_endpoints(endpoint_id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD CONSTRAINT "worker_ingress_endpoints_transport_check" CHECK ((((transport = 'local_unix'::private.ingress_transport_kind) AND (unix_socket_path IS
    NOT NULL) AND (unix_socket_path ~ '^/'::text) AND (unix_socket_path = btrim(unix_socket_path)) AND
    ((char_length(unix_socket_path) >= 2) AND (char_length(unix_socket_path) <= 255)) AND (unix_socket_path !~ '[[:cntrl:]]'::text) AND (expected_peer_uid IS
    NOT NULL) AND (remote_host IS NULL) AND (remote_port IS NULL) AND (remote_peer_identity IS NULL)) OR
    ((transport = 'remote_mtls'::private.ingress_transport_kind) AND (NOT enabled) AND (unix_socket_path IS NULL) AND (expected_peer_uid IS NULL) AND (remote_host IS
    NOT NULL) AND (remote_port IS NOT NULL) AND (remote_peer_identity IS
    NOT NULL) AND (remote_peer_identity = btrim(remote_peer_identity)) AND ((char_length(remote_peer_identity) >= 1) AND (char_length(remote_peer_identity) <= 255)))));

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_endpoint_fkey" FOREIGN KEY (worker_host_id, endpoint_generation) REFERENCES private.worker_ingress_endpoints(worker_host_id, endpoint_generation)
    ON DELETE RESTRICT;

ALTER TABLE "private"."worker_ingress_endpoints"
  ADD CONSTRAINT "worker_ingress_endpoints_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_release_registrations"
  ADD CONSTRAINT "worker_release_registrations_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_task_support"
  ADD CONSTRAINT "worker_task_support_pkey" PRIMARY KEY (worker_host_id, task_backend);

ALTER TABLE "private"."worker_task_support"
  ADD CONSTRAINT "worker_task_support_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

ALTER TABLE "public"."offering_memberships"
  ADD CONSTRAINT "offering_memberships_owner_status_check" CHECK (((role <> 'owner'::private.offering_membership_role) OR (status = 'active'::private.offering_membership_status)));

ALTER TABLE "private"."category_deadline_events"
  ADD CONSTRAINT "category_deadline_events_target_membership_fkey" FOREIGN KEY (offering_id, target_profile_id) REFERENCES public.offering_memberships(offering_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."category_participant_extensions"
  ADD CONSTRAINT "category_participant_extensions_membership_fkey" FOREIGN KEY (offering_id, profile_id) REFERENCES public.offering_memberships(offering_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."managed_participants"
  ADD CONSTRAINT "managed_participants_membership_fkey" FOREIGN KEY (offering_id, profile_id) REFERENCES public.offering_memberships(offering_id, profile_id) ON DELETE RESTRICT
    DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE "private"."task_bookmarks"
  ADD CONSTRAINT "task_bookmarks_membership_fkey" FOREIGN KEY (offering_id, profile_id) REFERENCES public.offering_memberships(offering_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_generations"
  ADD CONSTRAINT "task_generations_membership_fkey" FOREIGN KEY (offering_id, profile_id) REFERENCES public.offering_memberships(offering_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_participant_states"
  ADD CONSTRAINT "task_participant_states_membership_fkey" FOREIGN KEY (offering_id, profile_id) REFERENCES public.offering_memberships(offering_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_score_events"
  ADD CONSTRAINT "task_score_events_membership_fkey" FOREIGN KEY (offering_id, profile_id) REFERENCES public.offering_memberships(offering_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_score_events"
  ADD CONSTRAINT "task_score_events_reviewer_membership_fkey" FOREIGN KEY (offering_id, reviewer_profile_id) REFERENCES public.offering_memberships(offering_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."task_stage_progress"
  ADD CONSTRAINT "task_stage_progress_membership_fkey" FOREIGN KEY (offering_id, profile_id) REFERENCES public.offering_memberships(offering_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_submissions"
  ADD CONSTRAINT "task_submissions_membership_fkey" FOREIGN KEY (offering_id, profile_id) REFERENCES public.offering_memberships(offering_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "public"."offering_memberships"
  ADD CONSTRAINT "offering_memberships_status_check"
    CHECK
    ((((status = 'active'::private.offering_membership_status) AND (suspended_at IS NULL) AND (revoked_at IS NULL) AND (revocation_source IS NULL)) OR ((status =
    'suspended'::private.offering_membership_status) AND (suspended_at IS
    NOT NULL) AND (revoked_at IS NULL) AND (revocation_source IS NULL)) OR ((status = 'revoked'::private.offering_membership_status) AND (revoked_at IS
    NOT NULL) AND (revocation_source IS NOT NULL))));

ALTER TABLE "public"."offerings"
  ADD CONSTRAINT "offerings_code_check" CHECK (((code = btrim(code)) AND ((char_length(code) >= 1) AND (char_length(code) <= 32))));

ALTER TABLE "public"."offerings"
  ADD CONSTRAINT "offerings_external_url_check" CHECK (((external_url IS NULL) OR ((char_length(external_url) <= 2048) AND (external_url ~ '^https?://'::text))));

ALTER TABLE "public"."offerings"
  ADD CONSTRAINT "offerings_id_track_key_unique" UNIQUE (id, track_key);

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_offering_fkey" FOREIGN KEY (offering_id, track_key) REFERENCES public.offerings(id, track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."categories"
  ADD CONSTRAINT "categories_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_offerings"
  ADD CONSTRAINT "managed_offerings_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_membership_events"
  ADD CONSTRAINT "offering_membership_events_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_hosts"
  ADD CONSTRAINT "worker_hosts_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "public"."offering_memberships"
  ADD CONSTRAINT "offering_memberships_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "public"."offerings"
  ADD CONSTRAINT "offerings_route_key_unique" UNIQUE (route_key);

ALTER TABLE "public"."offerings"
  ADD CONSTRAINT "offerings_time_window_check" CHECK (((ends_at IS NULL) OR (starts_at IS NULL) OR (ends_at > starts_at)));

ALTER TABLE "public"."offerings"
  ADD CONSTRAINT "offerings_track_fkey" FOREIGN KEY (track_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

ALTER TABLE "public"."offerings"
  ADD CONSTRAINT "offerings_track_offering_unique" UNIQUE (track_key, offering_key);

ALTER TABLE "public"."offerings"
  ADD CONSTRAINT "offerings_track_release_fkey" FOREIGN KEY (track_release_id, track_key) REFERENCES private.track_releases(id, track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."auth_user_links"
  ADD CONSTRAINT "auth_user_links_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."category_deadline_events"
  ADD CONSTRAINT "category_deadline_events_actor_profile_id_fkey" FOREIGN KEY (actor_profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_tickets"
  ADD CONSTRAINT "ingress_tickets_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_participants"
  ADD CONSTRAINT "managed_participants_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_membership_events"
  ADD CONSTRAINT "offering_membership_events_actor_profile_id_fkey" FOREIGN KEY (actor_profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_membership_events"
  ADD CONSTRAINT "offering_membership_events_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_ingress_accounting"
  ADD CONSTRAINT "task_ingress_accounting_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_request_limits"
  ADD CONSTRAINT "task_request_limits_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "public"."offering_memberships"
  ADD CONSTRAINT "offering_memberships_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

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
 SELECT COALESCE(((p_bucket_id = 'task-downloads'::text) AND (EXISTS ( SELECT 1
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
   WHERE ((NOT (EXISTS ( SELECT 1
            FROM private.auth_user_links link
           WHERE (link.profile_id = profile.id)))) AND (NOT (EXISTS ( SELECT 1
            FROM private.managed_participants managed
           WHERE (managed.profile_id = profile.id)))))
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

CREATE VIEW "private"."range_verified_sessions" AS  SELECT s.id AS session_id,
    o.*::private.range_operators AS actor,
    LEAST(s.not_after, (s.created_at + '08:00:00'::interval), (COALESCE((s.refreshed_at AT TIME ZONE 'UTC'::text), s.created_at) + '00:30:00'::interval)) AS expires_at
   FROM (((auth.sessions s
     JOIN private.range_operators o ON ((o.user_id = s.user_id)))
     JOIN auth.users u ON ((u.id = s.user_id)))
     JOIN auth.mfa_factors f ON (((f.user_id = s.user_id) AND (f.id = s.factor_id))))
  WHERE ((s.aal = 'aal2'::auth.aal_level) AND (f.factor_type = 'totp'::auth.factor_type) AND (f.status = 'verified'::auth.factor_status) AND o.enabled AND (s.created_at > o.entitlement_changed_at) AND (u.deleted_at IS NULL) AND (u.email_confirmed_at IS NOT NULL) AND ((u.banned_until IS NULL) OR (u.banned_until <= clock_timestamp())));

CREATE OR REPLACE FUNCTION private.range_live_session (
  p_credential text
)
  RETURNS private.range_verified_sessions
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_session private.range_verified_sessions;
begin
  if not pg_input_is_valid(p_credential, 'uuid') then
    raise sqlstate 'PT401' using message = 'session_required';
  end if;
  select s.* into v_session from private.range_verified_sessions s
  where s.session_id = p_credential::uuid and s.session_id::text = p_credential
    and s.expires_at > clock_timestamp();
  if not found then raise sqlstate 'PT401' using message = 'session_required'; end if;
  return v_session;
end
$function$;

ALTER FUNCTION "private"."range_live_session"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_operator (
  p_credential text
)
  RETURNS private.range_operators
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (private.range_live_session(p_credential)).actor
  AS actor;
END;

ALTER FUNCTION "private"."range_operator"(text) OWNER TO "ainigma_function_owner";

CREATE INDEX auth_user_links_profile_id_idx ON private.auth_user_links USING btree (profile_id);

CREATE INDEX categories_offering_idx ON private.categories USING btree (offering_id, category_key);

CREATE UNIQUE INDEX category_deadline_events_idempotency_uidx ON private.category_deadline_events USING btree (category_id, offering_id, actor_profile_id, idempotency_key);

CREATE INDEX category_deadline_events_offering_idx ON private.category_deadline_events USING btree (offering_id, created_at DESC, id DESC);

CREATE INDEX category_deadline_events_target_idx ON private.category_deadline_events USING btree (offering_id, target_profile_id, created_at DESC, id DESC);

CREATE INDEX category_extensions_profile_idx ON private.category_participant_extensions USING btree (offering_id, profile_id, category_id);

CREATE INDEX ingress_sessions_ingress_lease_idx ON private.ingress_sessions USING btree (ingress_host_id, state, ingress_lease_expires_at)
  WHERE (state = ANY (ARRAY['reserved'::private.ingress_session_state, 'active'::private.ingress_session_state, 'closing'::private.ingress_session_state]));

CREATE INDEX ingress_sessions_instance_state_idx ON private.ingress_sessions USING btree (instance_id, instance_incarnation, state);

CREATE INDEX ingress_sessions_profile_task_admitted_idx ON private.ingress_sessions USING btree (profile_id, task_id, admitted_at DESC);

CREATE INDEX ingress_sessions_worker_lease_idx ON private.ingress_sessions USING btree (worker_host_id, state, worker_lease_expires_at)
  WHERE (state = ANY (ARRAY['active'::private.ingress_session_state, 'closing'::private.ingress_session_state]));

CREATE INDEX managed_ingress_grants_profile_idx ON private.managed_ingress_grants USING btree (profile_id);

CREATE INDEX offering_membership_events_offering_created_idx ON private.offering_membership_events USING btree (offering_id, created_at DESC);

CREATE INDEX offering_membership_events_profile_created_idx ON private.offering_membership_events USING btree (profile_id, created_at DESC);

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

CREATE INDEX range_activity_events_run_idx ON private.range_activity_events USING btree (run_id, SEQUENCE);

CREATE INDEX range_agent_runners_user_idx ON private.range_agent_runners USING btree (user_id);

CREATE INDEX range_audit_activity_idx ON private.range_audit USING btree (resource_id, occurred_at DESC, event_id DESC)
  WHERE (action <> 'admit'::text);

CREATE INDEX range_audit_actor_time_idx ON private.range_audit USING btree (actor_id, occurred_at);

CREATE INDEX range_evaluation_claim_key_idx ON private.range_evaluation_trials USING btree (claim_key_id)
  WHERE (claim_key_id IS NOT NULL);

CREATE INDEX range_evaluation_queue_idx ON private.range_evaluation_trials USING btree (agent_id, trial_id)
  WHERE (run_id IS NULL);

CREATE INDEX range_evaluations_recent_idx ON private.range_evaluations USING btree (user_id, created_at DESC, evaluation_id DESC);

CREATE INDEX range_keys_agent_idx ON private.range_keys USING btree (agent_id, created_at DESC NULLS LAST, key_id DESC);

CREATE INDEX range_requests_evidence_idx ON private.range_requests USING btree (run_id, SEQUENCE)
  WHERE (operation = 'submit'::text);

CREATE INDEX range_runs_agent_idx ON private.range_runs USING btree (agent_id, started_at DESC, run_id DESC);

CREATE INDEX range_runs_expiry_idx ON private.range_runs USING btree (deadline_at)
  WHERE (status = 'running'::text);

CREATE INDEX range_runs_live_agent_idx ON private.range_runs USING btree (agent_id)
  WHERE (status = 'running'::text);

CREATE INDEX range_runs_release_idx ON private.range_runs USING btree (release_id);

CREATE INDEX range_runs_task_idx ON private.range_runs USING btree (task_id);

CREATE INDEX range_stream_events_run_idx ON private.range_stream_events USING btree (run_id, SEQUENCE);

CREATE INDEX task_bookmarks_offering_profile_idx ON private.task_bookmarks USING btree (offering_id, profile_id, task_id, stage_key);

CREATE INDEX task_generation_artifacts_offering_idx ON private.task_generation_artifacts USING btree (offering_id, task_id, committed_at DESC);

CREATE INDEX task_generation_operations_claim_idx ON private.task_generation_operations USING btree (operation_kind, status, requested_at, operation_id);

CREATE INDEX task_generation_operations_worker_idx ON private.task_generation_operations USING btree (worker_host_id, status, lease_expires_at);

CREATE UNIQUE INDEX task_generation_outputs_download_object_ref_key ON private.task_generation_outputs USING btree (object_ref)
  WHERE (output_kind = 'download'::private.task_generation_output_kind);

CREATE UNIQUE INDEX task_generations_current_uidx ON private.task_generations USING btree (profile_id, task_id)
  WHERE (slot = 'current'::private.task_generation_slot);

CREATE INDEX task_generations_offering_profile_idx ON private.task_generations USING btree (offering_id, profile_id, created_at DESC);

CREATE INDEX task_generations_pending_instance_profile_idx ON private.task_generations USING btree (profile_id, created_at DESC)
  WHERE ((backend = 'instance'::private.task_backend) AND (slot = 'pending'::private.task_generation_slot));

CREATE UNIQUE INDEX task_generations_pending_instance_profile_uidx ON private.task_generations USING btree (profile_id)
  WHERE ((backend = 'instance'::private.task_backend) AND (slot = 'pending'::private.task_generation_slot));

CREATE UNIQUE INDEX task_generations_pending_uidx ON private.task_generations USING btree (profile_id, task_id)
  WHERE (slot = 'pending'::private.task_generation_slot);

CREATE INDEX task_generations_task_profile_idx ON private.task_generations USING btree (task_id, profile_id, created_at DESC);

CREATE INDEX task_instance_control_instance_idx ON private.task_instance_control_operations USING btree (instance_id, instance_incarnation, requested_at DESC);

CREATE UNIQUE INDEX task_instance_control_open_instance_uidx ON private.task_instance_control_operations USING btree (instance_id, instance_incarnation)
  WHERE (status = ANY (ARRAY['queued'::private.task_instance_control_status, 'claimed'::private.task_instance_control_status]));

CREATE INDEX task_instance_control_worker_idx ON private.task_instance_control_operations USING btree (worker_host_id, status, lease_expires_at);

CREATE INDEX task_instances_generation_idx ON private.task_instances USING btree (generation_id, created_at DESC);

CREATE UNIQUE INDEX task_instances_open_profile_uidx ON private.task_instances USING btree (profile_id)
  WHERE (state = ANY (ARRAY['provisioning'::private.task_instance_state, 'ready'::private.task_instance_state, 'cleanup_pending'::private.task_instance_state]));

CREATE UNIQUE INDEX task_instances_provider_ref_uidx ON private.task_instances USING btree (provider_instance_ref)
  WHERE (provider_instance_ref IS NOT NULL);

CREATE INDEX task_instances_worker_state_idx ON private.task_instances USING btree (worker_host_id, state, expires_at);

CREATE INDEX task_participant_states_offering_profile_idx ON private.task_participant_states USING btree (offering_id, profile_id, task_id);

CREATE INDEX task_score_events_offering_created_idx ON private.task_score_events USING btree (offering_id, created_at DESC, score_event_id DESC);

CREATE INDEX task_score_events_participant_task_idx ON private.task_score_events USING btree (profile_id, task_id, stage_id, score_event_id);

CREATE UNIQUE INDEX task_score_events_review_idempotency_uidx ON private.task_score_events USING btree (reviewer_profile_id, offering_id, idempotency_key)
  WHERE (event_kind = 'review'::private.task_score_event_kind);

CREATE INDEX task_score_events_reviewer_membership_idx ON private.task_score_events USING btree (offering_id, reviewer_profile_id)
  WHERE (reviewer_profile_id IS NOT NULL);

CREATE UNIQUE INDEX task_score_events_solve_uidx ON private.task_score_events USING btree (profile_id, task_id, stage_key)
  WHERE (event_kind = 'solve'::private.task_score_event_kind);

CREATE INDEX task_score_events_stage_review_idx ON private.task_score_events USING btree (profile_id, task_id, stage_key, score_event_id DESC)
  WHERE (event_kind = 'review'::private.task_score_event_kind);

CREATE INDEX task_score_events_submission_review_idx ON private.task_score_events USING btree (source_submission_id, score_event_id DESC)
  WHERE (event_kind = 'review'::private.task_score_event_kind);

CREATE INDEX task_stage_progress_offering_profile_idx ON private.task_stage_progress USING btree (offering_id, profile_id, task_id, stage_key);

CREATE INDEX task_submission_answers_retention_idx ON private.task_submission_answers USING btree (created_at, submission_id);

CREATE INDEX task_submissions_answer_retention_idx ON private.task_submissions USING btree (answer_retention_until, submission_id);

CREATE INDEX task_submissions_offering_created_idx ON private.task_submissions USING btree (offering_id, submitted_at DESC, submission_id DESC);

CREATE INDEX task_submissions_participant_task_idx ON private.task_submissions USING btree (profile_id, task_id, stage_key, attempt_number DESC);

CREATE INDEX task_verifier_peppers_active_idx ON private.task_verifier_peppers USING btree (status, created_at DESC);

CREATE UNIQUE INDEX task_verifiers_generated_uidx ON private.task_verifiers USING btree (generation_id, stage_id)
  WHERE (verifier_kind = 'generated'::private.task_verifier_kind);

CREATE INDEX task_verifiers_history_idx ON private.task_verifiers USING btree (profile_id, task_id, stage_key)
  WHERE (verifier_kind = 'generated'::private.task_verifier_kind);

CREATE UNIQUE INDEX task_verifiers_shared_uidx ON private.task_verifiers USING btree (task_version_id, stage_id)
  WHERE (verifier_kind = 'shared'::private.task_verifier_kind);

CREATE INDEX task_verifiers_stage_idx ON private.task_verifiers USING btree (task_version_id, stage_key);

CREATE INDEX tasks_definition_idx ON private.tasks USING btree (task_definition_id, offering_id);

CREATE INDEX tasks_offering_group_idx ON private.tasks USING btree (offering_id, category_id, task_key);

CREATE INDEX tasks_release_idx ON private.tasks USING btree (track_release_id, offering_id, task_key);

CREATE INDEX track_release_tasks_definition_idx ON private.track_release_tasks USING btree (task_definition_id, track_release_id);

CREATE INDEX track_releases_latest_idx ON private.track_releases USING btree (track_key, created_at DESC, id);

CREATE INDEX worker_hosts_offering_status_idx ON private.worker_hosts USING btree (offering_id, status, worker_host_id)
  WHERE (worker_kind = 'instance_worker'::private.worker_kind);

CREATE INDEX worker_hosts_status_idx ON private.worker_hosts USING btree (status, worker_host_id);

CREATE UNIQUE INDEX worker_ingress_endpoints_enabled_worker_uidx ON private.worker_ingress_endpoints USING btree (worker_host_id)
  WHERE enabled;

CREATE INDEX offering_memberships_offering_role_status_idx ON public.offering_memberships USING btree (offering_id, ROLE, status);

CREATE UNIQUE INDEX offering_memberships_one_active_owner_uidx ON public.offering_memberships USING btree (offering_id)
  WHERE ((ROLE = 'owner'::private.offering_membership_role) AND (status = 'active'::private.offering_membership_status));

CREATE INDEX offering_memberships_profile_status_role_idx ON public.offering_memberships USING btree (profile_id, status, ROLE, offering_id);

CREATE INDEX offerings_status_window_idx ON public.offerings USING btree (status, starts_at, ends_at);

CREATE INDEX offerings_track_key_idx ON public.offerings USING btree (track_key);

CREATE INDEX offerings_track_release_id_idx ON public.offerings USING btree (track_release_id);

CREATE TRIGGER on_auth_identity_changed
  AFTER INSERT OR UPDATE OF provider_id, identity_data, PROVIDER ON auth.identities
  FOR EACH ROW
  EXECUTE FUNCTION private.handle_auth_identity_changed();

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION private.handle_auth_user_created();

CREATE TRIGGER categories_require_instance_deadline
  AFTER INSERT OR UPDATE ON private.categories
  FOR EACH ROW
  EXECUTE FUNCTION private.assert_instance_task_deadline();

CREATE TRIGGER categories_set_updated_at
  BEFORE UPDATE ON private.categories
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER category_deadline_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.category_deadline_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER category_participant_extensions_set_updated_at
  BEFORE UPDATE ON private.category_participant_extensions
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER ingress_hosts_set_updated_at
  BEFORE UPDATE ON private.ingress_hosts
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER ingress_sessions_set_updated_at
  BEFORE UPDATE ON private.ingress_sessions
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER ingress_tickets_set_updated_at
  BEFORE UPDATE ON private.ingress_tickets
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER managed_track_members_reject_mutation
  BEFORE DELETE OR UPDATE ON private.managed_track_members
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER managed_worker_hosts_reject_mutation
  BEFORE DELETE OR UPDATE ON private.managed_worker_hosts
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER offering_membership_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.offering_membership_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER prebuilt_task_images_reject_mutation
  BEFORE DELETE OR UPDATE ON private.prebuilt_task_images
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER profile_identifiers_set_updated_at
  BEFORE UPDATE ON private.profile_identifiers
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER range_keys_revoke_ingress_tickets
  AFTER UPDATE OF revoked_at, expires_at ON private.range_keys
  FOR EACH ROW
  WHEN (((new.revoked_at IS NOT NULL) OR (new.expires_at < old.expires_at)))
  EXECUTE FUNCTION private.range_revoke_ingress_tickets();

CREATE TRIGGER range_manifests_immutable
  BEFORE DELETE OR UPDATE ON private.range_manifests
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER range_change_entitlement
  BEFORE UPDATE OF enabled, track_key ON private.range_operators
  FOR EACH ROW
  WHEN (((old.enabled IS DISTINCT FROM new.enabled) OR ((old.track_key)::text IS DISTINCT FROM (new.track_key)::text)))
  EXECUTE FUNCTION private.range_change_entitlement();

CREATE TRIGGER range_releases_immutable
  BEFORE DELETE OR UPDATE ON private.range_releases
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER task_bookmarks_set_updated_at
  BEFORE UPDATE ON private.task_bookmarks
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER task_bookmarks_validate_stage
  BEFORE INSERT OR UPDATE ON private.task_bookmarks
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_task_bookmark_stage();

CREATE TRIGGER task_definitions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.task_definitions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER task_operations_sync_delivery
  AFTER UPDATE OF status, lease_expires_at ON private.task_generation_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.sync_task_queue_delivery();

CREATE TRIGGER task_generation_outputs_immutable
  BEFORE DELETE OR UPDATE ON private.task_generation_outputs
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER task_ingress_policies_reject_mutation
  BEFORE DELETE OR UPDATE ON private.task_ingress_policies
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER task_controls_sync_delivery
  AFTER UPDATE OF status, lease_expires_at ON private.task_instance_control_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.sync_task_queue_delivery();

CREATE TRIGGER task_instance_control_operations_set_updated_at
  BEFORE UPDATE ON private.task_instance_control_operations
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER task_instances_schedule_cleanup
  AFTER UPDATE OF state ON private.task_instances
  FOR EACH ROW
  EXECUTE FUNCTION private.schedule_task_instance_cleanup();

CREATE TRIGGER task_instances_set_updated_at
  BEFORE UPDATE ON private.task_instances
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER task_participant_states_close_completed_execution
  AFTER UPDATE OF generation_locked_at ON private.task_participant_states
  FOR EACH ROW
  EXECUTE FUNCTION private.close_completed_task_execution();

CREATE TRIGGER task_participant_states_set_updated_at
  BEFORE UPDATE ON private.task_participant_states
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER task_score_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.task_score_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER task_score_events_validate
  BEFORE INSERT ON private.task_score_events
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_task_score_event();

CREATE TRIGGER task_stage_progress_set_updated_at
  BEFORE UPDATE ON private.task_stage_progress
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER task_submissions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.task_submissions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER task_submissions_validate_scoring_mode
  BEFORE INSERT ON private.task_submissions
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_task_submission_scoring_mode();

CREATE TRIGGER task_stages_validate_publication
  BEFORE INSERT ON private.task_version_stages
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_task_stage_publication();

CREATE TRIGGER task_version_stages_reject_mutation
  BEFORE DELETE OR UPDATE ON private.task_version_stages
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER task_versions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.task_versions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER tasks_initialize_ingress_policy
  AFTER INSERT ON private.tasks
  FOR EACH ROW
  EXECUTE FUNCTION private.initialize_task_ingress_policy();

CREATE TRIGGER tasks_refresh_generation_locks
  AFTER UPDATE OF task_version_id ON private.tasks
  FOR EACH ROW
  WHEN ((old.task_version_id IS DISTINCT FROM new.task_version_id))
  EXECUTE FUNCTION private.refresh_task_generation_locks();

CREATE TRIGGER tasks_require_instance_deadline
  AFTER INSERT OR UPDATE ON private.tasks
  FOR EACH ROW
  EXECUTE FUNCTION private.assert_instance_task_deadline();

CREATE TRIGGER tasks_set_updated_at
  BEFORE UPDATE ON private.tasks
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER track_release_sources_reject_mutation
  BEFORE DELETE OR UPDATE ON private.track_release_sources
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER task_releases_validate_publication
  BEFORE INSERT ON private.track_release_tasks
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_task_release_publication();

CREATE TRIGGER track_release_tasks_reject_mutation
  BEFORE DELETE OR UPDATE ON private.track_release_tasks
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER track_releases_reject_mutation
  BEFORE DELETE OR UPDATE ON private.track_releases
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER tracks_reject_mutation
  BEFORE DELETE OR UPDATE ON private.tracks
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER worker_hosts_set_updated_at
  BEFORE UPDATE ON private.worker_hosts
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER worker_ingress_endpoints_set_updated_at
  BEFORE UPDATE ON private.worker_ingress_endpoints
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER offering_memberships_close_ingress_sessions
  AFTER UPDATE OF ROLE, status ON public.offering_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.close_membership_ingress_sessions();

CREATE TRIGGER offering_memberships_ensure_ingress_ticket
  AFTER INSERT OR UPDATE OF ROLE, status ON public.offering_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.ensure_membership_ingress_ticket();

CREATE TRIGGER offering_memberships_revoke_task_execution
  AFTER UPDATE OF ROLE, status ON public.offering_memberships
  FOR EACH ROW
  EXECUTE FUNCTION private.revoke_task_execution();

CREATE TRIGGER offerings_advance_task_contracts
  AFTER UPDATE OF track_release_id ON public.offerings
  FOR EACH ROW
  EXECUTE FUNCTION private.advance_offering_task_contracts();

CREATE TRIGGER offerings_close_archived_task_execution
  AFTER UPDATE OF status ON public.offerings
  FOR EACH ROW
  EXECUTE FUNCTION private.close_archived_offering_execution();

CREATE TRIGGER offerings_set_updated_at
  BEFORE UPDATE ON public.offerings
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER profiles_set_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE POLICY "auth_user_links_function_access" ON "private"."auth_user_links"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "categories_function_access" ON "private"."categories"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "category_deadline_events_function_access" ON "private"."category_deadline_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "category_participant_extensions_function_access" ON "private"."category_participant_extensions"
  FOR ALL
  TO "ainigma_function_owner"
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

CREATE POLICY "ingress_sessions_function_access" ON "private"."ingress_sessions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "ingress_tickets_function_access" ON "private"."ingress_tickets"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "managed_ingress_grants_function_access" ON "private"."managed_ingress_grants"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "managed_offerings_function_access" ON "private"."managed_offerings"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "managed_participants_function_access" ON "private"."managed_participants"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "managed_track_members_function_access" ON "private"."managed_track_members"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "managed_worker_hosts_function_access" ON "private"."managed_worker_hosts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offering_membership_events_function_access" ON "private"."offering_membership_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "prebuilt_task_images_function_access" ON "private"."prebuilt_task_images"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "profile_identifiers_function_access" ON "private"."profile_identifiers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_activity_events_function_access" ON "private"."range_activity_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_agent_runners_function_access" ON "private"."range_agent_runners"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_agents_function_access" ON "private"."range_agents"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_audit_function_access" ON "private"."range_audit"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_compatible_endpoints_function_access" ON "private"."range_compatible_endpoints"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_evaluation_trials_function_access" ON "private"."range_evaluation_trials"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_evaluations_function_access" ON "private"."range_evaluations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_historical_registrations_function_access" ON "private"."range_historical_registrations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_keys_function_access" ON "private"."range_keys"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_manifests_function_access" ON "private"."range_manifests"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_operator_starts_function_access" ON "private"."range_operator_starts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_operators_function_access" ON "private"."range_operators"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_provider_owners_function_access" ON "private"."range_provider_owners"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_provider_secrets_function_access" ON "private"."range_provider_secrets"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_releases_function_access" ON "private"."range_releases"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_requests_function_access" ON "private"."range_requests"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_runner_leases_function_access" ON "private"."range_runner_leases"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_runs_function_access" ON "private"."range_runs"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_snapshots_function_access" ON "private"."range_snapshots"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "range_stream_events_function_access" ON "private"."range_stream_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_bookmarks_function_access" ON "private"."task_bookmarks"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_definitions_function_access" ON "private"."task_definitions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_flag_keys_function_access" ON "private"."task_flag_keys"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_generation_artifacts_function_access" ON "private"."task_generation_artifacts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_generation_operations_function_access" ON "private"."task_generation_operations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_generation_outputs_function_access" ON "private"."task_generation_outputs"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_generations_function_access" ON "private"."task_generations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_ingress_accounting_function_access" ON "private"."task_ingress_accounting"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_ingress_policies_function_access" ON "private"."task_ingress_policies"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_instance_capacity_function_access" ON "private"."task_instance_capacity"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_instance_control_operations_function_access" ON "private"."task_instance_control_operations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_instances_function_access" ON "private"."task_instances"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_participant_states_function_access" ON "private"."task_participant_states"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_request_limits_function_access" ON "private"."task_request_limits"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_score_events_function_access" ON "private"."task_score_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_stage_progress_function_access" ON "private"."task_stage_progress"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_submission_answers_function_access" ON "private"."task_submission_answers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_submissions_function_access" ON "private"."task_submissions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_verifier_peppers_function_access" ON "private"."task_verifier_peppers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_verifiers_function_access" ON "private"."task_verifiers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_version_stages_function_access" ON "private"."task_version_stages"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_versions_function_access" ON "private"."task_versions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "tasks_function_access" ON "private"."tasks"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "track_release_sources_function_access" ON "private"."track_release_sources"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "track_release_tasks_function_access" ON "private"."track_release_tasks"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "track_releases_function_access" ON "private"."track_releases"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "tracks_function_access" ON "private"."tracks"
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

CREATE POLICY "worker_release_registrations_function_access" ON "private"."worker_release_registrations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "worker_task_support_function_access" ON "private"."worker_task_support"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offering_memberships_function_access" ON "public"."offering_memberships"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offerings_function_access" ON "public"."offerings"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "profiles_function_access" ON "public"."profiles"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "task_downloads_participant_download" ON "storage"."objects"
  FOR SELECT
  TO "authenticated"
  USING
    (((bucket_id = 'task-downloads'::text) AND storage.allow_any_operation(ARRAY['object.get_authenticated_info'::text, 'object.get_authenticated'::text, 'object.sign'::text]) AND
    private.can_download_task_object(bucket_id, name)));

CREATE POLICY "task_downloads_worker_upload" ON "storage"."objects"
  FOR INSERT
  TO "ainigma_artifact_storage_uploader"
  WITH CHECK (((bucket_id = 'task-downloads'::text) AND private.can_upload_task_download_object(bucket_id, name)));

COMMENT ON COLUMN "private"."track_releases"."artifact_ref" IS 'Immutable deployable artifact reference resolved by the compiler and deployment system.';

COMMENT ON COLUMN "public"."offerings"."offering_key" IS 'Immutable term or cohort key, unique within a track. Web routes append it to the track key; the stored value stays separate.';

COMMENT ON COLUMN "public"."offerings"."track_key" IS 'Immutable key of the reusable Git-authored track rendered for this offering.';

COMMENT ON COLUMN "public"."offerings"."track_release_id" IS 'Latest compiler release reached by this rolling offering. NULL means no compiler release has been published since the offering was created, so the web app follows deployed content by track_key. Non-archived offerings advance from NULL and between releases; archived offerings retain their final pointer. Task publication and scoring require a non-null value.';

COMMENT ON EXTENSION "pgmq" IS 'A lightweight message queue. Like AWS SQS and RSMQ but on Postgres.';

COMMENT ON FUNCTION "private"."claim_task_artifact_build"(uuid, uuid, integer) IS 'Claim a queued artifact build using the session-bound builder host and process lease.';

COMMENT ON FUNCTION "private"."claim_task_instance_cleanup"(uuid, uuid, integer) IS 'Claim one cleanup event on the worker that owns the resource.';

COMMENT ON FUNCTION "private"."claim_task_instance_provision"(uuid, uuid, integer) IS 'Claim or recover one fenced, idempotent instance provision operation.';

COMMENT ON FUNCTION "private"."complete_task_artifact_build"(uuid, uuid, text, text) IS 'Commit build provenance and promote only complete download-only generations; instance candidates remain pending.';

COMMENT ON FUNCTION "private"."complete_task_instance_cleanup"(uuid, uuid, uuid, uuid) IS 'Commit idempotent instance destruction; an already-missing instance is a worker success.';

COMMENT ON FUNCTION "private"."complete_task_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) IS 'Commit one verified instance readiness event and a non-secret connection descriptor.';

COMMENT ON FUNCTION "private"."configure_task_instance_capacity"(integer, integer, integer, integer, integer) IS 'Set bounded instance fleet capacity, provisioning timeout, and execution lifetime.';

COMMENT ON FUNCTION "private"."current_worker_host_id"() IS 'Resolve worker authority from session_user; caller-supplied host IDs are not accepted.';

COMMENT ON FUNCTION "private"."emit_task_instance_cleanup"(uuid, integer) IS 'Create or release exactly one PGMQ cleanup delivery for one control operation.';

COMMENT ON FUNCTION "private"."enqueue_task_generation_operation"(uuid) IS 'Create one durable artifact-build operation and enqueue a versioned PGMQ envelope for a pending non-static generation.';

COMMENT ON FUNCTION "private"."enqueue_task_operation"(uuid, private.task_generation_operation_kind) IS 'Create one durable generation operation and enqueue its derived capability-specific PGMQ envelope.';

COMMENT ON FUNCTION "private"."ensure_task_instance_cleanup"(uuid, integer) IS 'Persist one idempotent automatic cleanup control and its delayed PGMQ delivery.';

COMMENT ON FUNCTION "private"."fail_task_artifact_build"(uuid, uuid, text) IS 'Fence and fail one claimed artifact build while preserving any current generation.';

COMMENT ON FUNCTION "private"."fail_task_instance_provision"(uuid, uuid, uuid, uuid, text) IS 'Record a terminal provisioning failure; a later event trigger queues cleanup.';

COMMENT ON FUNCTION "private"."provision_live_offering"(text, text, text, uuid, timestamp with time zone, timestamp
  with time zone, text, private.offering_status) IS 'Publisher-only, retry-safe registration of a rolling offering and its initial owner. A new offering starts without a synthetic release, follows deployed web content, and advances when a real compiler release is published. Auth user creation remains outside SQL, and task publication remains release-backed.';

COMMENT ON FUNCTION "private"."publish_offering_tasks"(text, jsonb) IS 'Publisher-only idempotent publication of release tasks into one offering.';

COMMENT ON FUNCTION "private"."publish_task_release"(text, uuid, jsonb, uuid) IS 'Publisher-only atomic task release. The expected release is a compare-and-swap fence and may be NULL only for an offering awaiting its first release.';

COMMENT ON FUNCTION "private"."purge_task_submission_answers"(integer) IS 'Bounded answer purge that retains unreviewed manual work and extends retention after the latest review; immutable evidence survives.';

COMMENT ON FUNCTION "private"."register_generated_task_verifier"(uuid, uuid, text, text, uuid) IS 'Store only a Vault-backed HMAC digest for one claimed generated-answer stage.';

COMMENT ON FUNCTION "private"."register_shared_task_verifier"(uuid, text, text, uuid) IS 'Publisher-only shared verifier registration with Vault-backed HMAC self-test.';

COMMENT ON FUNCTION "private"."register_task_verifier_pepper"(uuid) IS 'Register an opaque Vault secret reference without exposing Vault access to callers.';

COMMENT ON FUNCTION "private"."register_track"(text) IS 'Retry-safe track registration. Deployments call it through their own provider setup; it has no direct grant.';

COMMENT ON FUNCTION "private"."renew_task_artifact_build"(uuid, uuid, integer) IS 'Renew an active artifact-build lease without accepting a caller-supplied host identity.';

COMMENT ON FUNCTION "private"."renew_task_instance_cleanup"(uuid, uuid, integer) IS 'Renew a running cleanup operation lease; this is not instance health reporting.';

COMMENT ON FUNCTION "private"."renew_task_instance_provision"(uuid, uuid, integer) IS 'Renew an active provisioning lease; this is not instance health reporting.';

COMMENT ON FUNCTION "private"."schedule_task_instance_cleanup"() IS 'Schedule expiry cleanup or immediately release cleanup after an explicit event.';

COMMENT ON FUNCTION "private"."start_worker_process"(uuid) IS 'Install a host-local process fencing epoch. This is not a health lease: a newer epoch fences and may recover only that host''s in-flight work; per-operation leases remain authoritative.';

COMMENT ON FUNCTION "private"."unique_active_profile_identifier"(uuid, private.profile_identifier_kind, text) IS 'Returns one active profile identifier only when the requested provider fact is unambiguous.';

COMMENT ON FUNCTION "private"."validate_task_bookmark_stage"() IS 'Defensive trigger validation preventing answer stages from being stored as bookmarks.';

COMMENT ON FUNCTION "public"."extend_category_deadline"(text, text, timestamp with time zone, text, text, uuid) IS 'Owner/staff-only audited deadline extension; caller identity is derived from Auth.';

COMMENT ON FUNCTION "public"."get_my_offering_progress"(text) IS 'Return current offering totals, repricing stable completed stages using published points without rewriting award history.';

COMMENT ON FUNCTION "public"."get_my_task_download"(uuid, uuid) IS 'Authorize one participant-owned download from the current ready generation and return its private storage locator to the delivery layer.';

COMMENT ON FUNCTION "public"."get_my_task_generation"(uuid) IS 'Return only the authenticated participant current/pending generation summary.';

COMMENT ON FUNCTION "public"."get_my_task_instance"(uuid) IS 'Return one authorized instance record and a non-secret connection descriptor.';

COMMENT ON FUNCTION "public"."get_my_task_progress"(text, text) IS 'Return the task identity, current participant stage completion, points, bookmark state, deadline, and generation-lock summary.';

COMMENT ON FUNCTION "public"."get_my_task_submission"(uuid) IS 'Return one active participant own retained answer payload and latest review outcome.';

COMMENT ON FUNCTION "public"."get_my_task_workspace_status"(uuid) IS 'Return the authenticated participant lifecycle for generated files and an optional remote instance without exposing worker errors.';

COMMENT ON FUNCTION "public"."get_offering_task_submission"(text, uuid) IS 'Return one retained answer and latest review to an active owner/staff of the same offering.';

COMMENT ON FUNCTION "public"."list_my_task_instances"(text, text) IS 'List participant-owned instance records and their non-secret connection descriptors.';

COMMENT ON FUNCTION "public"."list_my_task_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'List the active participant own submission outcomes and latest review metadata without returning answer payloads.';

COMMENT ON FUNCTION "public"."list_offering_task_scores"(text, text, bigint, integer) IS 'Owner/staff offering-scoped progress review with an event-id keyset cursor; no answer or verifier material.';

COMMENT ON FUNCTION "public"."list_offering_task_submissions"(text, text, timestamp with time zone, uuid, integer) IS 'Owner/staff offering-scoped submission verdict review with a timestamp/UUID keyset cursor; no answer payload.';

COMMENT ON FUNCTION "public"."request_task_generation"(uuid, text, text) IS 'Participant-owned generation request with exact-version, deadline, lock, and idempotency enforcement.';

COMMENT ON FUNCTION "public"."request_task_instance_restart"(uuid, text) IS 'Persist a replacement generation and an immediate cleanup event.';

COMMENT ON FUNCTION "public"."request_task_instance_stop"(uuid, text) IS 'Persist an immediate stop event and release any scheduled cleanup delivery.';

COMMENT ON FUNCTION "public"."review_task_submission"(text, uuid, boolean, integer, integer, text, text) IS 'Append one offering-scoped owner/staff review and atomically replace the current score/completion projection.';

COMMENT ON FUNCTION "public"."set_my_task_bookmark"(text, text, text, text, boolean) IS 'Set one authenticated participant bookmark without affecting scoring or generation locks.';

COMMENT ON FUNCTION "public"."submit_task_answer"(uuid, text, text, text) IS 'Participant-only current-generation submission with manual-review routing or Vault-backed HMAC verification, durable attempts, and atomic automatic awards.';

COMMENT ON TABLE "private"."categories" IS 'Offering-specific categories and their shared submission deadlines.';

COMMENT ON TABLE "private"."category_deadline_events" IS 'Append-only audit evidence for global and participant-specific deadline extensions.';

COMMENT ON TABLE "private"."category_participant_extensions" IS 'Current participant-specific deadline extensions constrained to the same offering membership.';

COMMENT ON TABLE "private"."ingress_hosts" IS 'Operator-managed ingress identities derived from dedicated PostgreSQL logins.';

COMMENT ON TABLE "private"."ingress_sessions" IS 'Durable idempotent admission reservations and independently leased relay observations.';

COMMENT ON TABLE "private"."ingress_tickets" IS 'One reusable opaque account ticket; plaintext is available only through owner-scoped HTTPS RPCs.';

COMMENT ON TABLE "private"."managed_worker_hosts" IS 'Immutable sandbox scope for managed participants on a track or its catalog and pinned source releases.';

COMMENT ON TABLE "private"."task_bookmarks" IS 'Participant-controlled completion projection restricted to bookmark stages; it does not affect grades or generation locks.';

COMMENT ON TABLE "private"."task_definitions" IS 'Stable authored task identities within a reusable track.';

COMMENT ON TABLE "private"."task_generation_artifacts" IS 'Private artifact provenance committed before artifact generations are promoted or instance provisioning is admitted.';

COMMENT ON TABLE "private"."task_generation_operations" IS 'Fenced generation work operations; PGMQ delivery does not grant authority by itself.';

COMMENT ON TABLE "private"."task_generations" IS 'Durable participant generation history pinned to one exact offering release and task version.';

COMMENT ON TABLE "private"."task_ingress_accounting" IS 'Durable teaching admission state keyed only by participant profile and task.';

COMMENT ON TABLE "private"."task_ingress_policies" IS 'Immutable resolved ingress policy revisions for offering tasks.';

COMMENT ON TABLE "private"."task_instance_capacity" IS 'Operator-managed instance capacity, provisioning timeout, and bounded lifetime.';

COMMENT ON TABLE "private"."task_instance_control_operations" IS 'Durable stop/restart requests and fenced cleanup outcomes.';

COMMENT ON TABLE "private"."task_instances" IS 'Fenced instance reservations; ready means verified during provisioning only.';

COMMENT ON TABLE "private"."task_participant_states" IS 'One serialized participant-task state row; generation requests, promotion, and scoring lock this row.';

COMMENT ON TABLE "private"."task_score_events" IS 'Append-only solve and staff review evidence; it contains no submitted or expected answer.';

COMMENT ON TABLE "private"."task_stage_progress" IS 'Current completion and score projection; append-only scoring evidence remains authoritative history.';

COMMENT ON TABLE "private"."task_submission_answers" IS 'Separately retained raw/normalized answer payloads subject to bounded cleanup.';

COMMENT ON TABLE "private"."task_submissions" IS 'Immutable non-answer verdict and context evidence with durable idempotency and keyed fingerprint.';

COMMENT ON TABLE "private"."task_verifier_peppers" IS 'Opaque references to Vault secrets; plaintext pepper values never enter the application schema.';

COMMENT ON TABLE "private"."task_verifiers" IS 'HMAC verifier material scoped to one shared version/stage or one generated participant generation.';

COMMENT ON TABLE "private"."task_version_stages" IS 'Immutable version-scoped interaction and scoring contracts.';

COMMENT ON TABLE "private"."task_versions" IS 'Immutable exact-SemVer task contracts. A version is not a content digest.';

COMMENT ON TABLE "private"."tasks" IS 'Stable offering task identities with current release/version pointers; evidence is independently pinned. A rolling offering with a NULL track release cannot publish tasks until its first release is published.';

COMMENT ON TABLE "private"."track_release_tasks" IS 'Exact task-version mappings included in one compiler release.';

COMMENT ON TABLE "private"."track_releases" IS 'Immutable Ainigma compiler outputs for reusable tracks.';

COMMENT ON TABLE "private"."tracks" IS 'Registered reusable tracks; the anchor for releases, task definitions and offerings.';

COMMENT ON TABLE "private"."worker_hosts" IS 'Dedicated worker logins. Instance workers need one offering or an explicit managed track binding.';

COMMENT ON TABLE "private"."worker_ingress_endpoints" IS 'Versioned worker transport endpoints; remote mTLS rows are disabled metadata only.';

COMMENT ON TABLE "public"."offerings" IS 'Operational offerings. Titles, navigation, and authored content remain in Git. Non-archived offerings follow successive compiler releases; a new offering may start without one and render the deployed web definition until the first release is published. Task publication still requires a concrete release.';

COMMENT ON TABLE "public"."profiles" IS 'Provider-neutral application identities. Authorization claims remain private.';

REVOKE ALL ON FUNCTION "private"."rational_sum"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."active_task_verifier_pepper"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."add_offering_membership"(uuid, uuid, private.offering_membership_role, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."add_offering_membership"(uuid, uuid, private.offering_membership_role, uuid, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."add_rational"(private.rational_value, numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."admit_ingress_connection"(bytea, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."admit_ingress_connection"(bytea, uuid, uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "private"."admit_managed_ingress_connection"(bytea, uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."admit_managed_ingress_connection"(bytea, uuid, uuid, uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "private"."advance_offering_task_contracts"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."advance_open_offerings_to_release"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."advance_open_offerings_to_release"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."assert_instance_task_deadline"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."backfill_ingress_tickets"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."backfill_ingress_tickets"(uuid, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."backfill_task_ingress_policies"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."backfill_task_ingress_policies"(uuid, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."bind_ingress_worker_endpoint"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."bind_ingress_worker_endpoint"(uuid, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."bind_instance_worker_offering"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."bind_instance_worker_offering"(uuid, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."branch_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."branch_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."builder_supports_track"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."can_download_task_object"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_download_task_object"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."can_upload_task_download_object"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_upload_task_download_object"(text, text) TO "ainigma_artifact_storage_uploader";

REVOKE ALL ON FUNCTION "private"."cancel_task_instance_generation"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."claim_next_task_work"(uuid, text, integer, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_next_task_work"(uuid, text, integer, jsonb) TO "ainigma_artifact_builder", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."claim_task_artifact_build"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_task_artifact_build"(uuid, uuid, integer) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."claim_task_instance_cleanup"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_task_instance_cleanup"(uuid, uuid, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."claim_task_instance_provision"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_task_instance_provision"(uuid, uuid, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."claim_worker_ingress_session"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_worker_ingress_session"(uuid, uuid) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."close_archived_offering_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."close_completed_task_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."close_ingress_sessions"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."close_ingress_sessions"(uuid, jsonb) TO "ainigma_ingress", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."close_managed_participant"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."close_membership_ingress_sessions"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."complete_task_artifact_build"(uuid, uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_task_artifact_build"(uuid, uuid, text, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."complete_task_instance_cleanup"(uuid, uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_task_instance_cleanup"(uuid, uuid, uuid, uuid) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."complete_task_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_task_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."configure_task_instance_capacity"(integer, integer, integer, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."configure_task_instance_capacity"(integer, integer, integer, integer, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."consume_task_request_limit"(uuid, uuid, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_ingress_host_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_ingress_relay_side"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_profile_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_worker_host_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_category_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_task_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."emit_task_instance_cleanup"(uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."end_task_execution"(uuid, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enqueue_task_generation_operation"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enqueue_task_operation"(uuid, private.task_generation_operation_kind) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enroll_managed_participant"(uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."ensure_auth_user_profile"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."ensure_auth_user_profile"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."ensure_ingress_ticket"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."ensure_membership_ingress_ticket"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."ensure_task_instance_cleanup"(uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."fail_task_artifact_build"(uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."fail_task_artifact_build"(uuid, uuid, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."fail_task_instance_provision"(uuid, uuid, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."fail_task_instance_provision"(uuid, uuid, uuid, uuid, text) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."get_task_instance_input"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."get_task_instance_input"(uuid, uuid) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."get_task_work_input"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."get_task_work_input"(uuid, uuid) TO "ainigma_artifact_builder", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."handle_auth_identity_changed"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."handle_auth_user_created"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."has_offering_role"(uuid, private.offering_membership_role[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."heartbeat_ingress_process"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."heartbeat_ingress_process"(uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "private"."heartbeat_worker_process"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."heartbeat_worker_process"(uuid) TO "ainigma_artifact_builder", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."holds_worker_lease"(private.worker_hosts, private.task_generation_operations, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."holds_worker_lease"(private.worker_hosts, private.task_instance_control_operations, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."ingress_credential_valid"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."initialize_task_ingress_policy"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."instance_worker_serves_generation"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."issue_managed_ingress_ticket"(uuid, uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."jsonb_is_nonnegative_integer"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."jsonb_matches_object_shape"(jsonb, jsonb, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."list_ready_task_instances"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."list_ready_task_instances"(uuid) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."lock_active_participant"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_ingress_participants"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_ingress_route"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_offering_key"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_participant"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_task_operation"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."lock_work"(text, bigint, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."lock_work"(text, bigint, integer) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."lock_worker_host"(private.worker_kind, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."managed_track_allowed"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."new_ingress_ticket"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."normalize_task_answer"(private.task_normalizer, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."parse_exact_fraction_input"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."parse_task_stage_input"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."pin_managed_offering"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."provision_live_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.offering_status) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."provision_live_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.offering_status)
  TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_offering_tasks"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_offering_tasks"(text, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_task_ingress_policy"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_task_ingress_policy"(uuid, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_task_release"(text, uuid, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_task_release"(text, uuid, jsonb, uuid) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_track_release_tasks"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_track_release_tasks"(uuid, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."purge_task_submission_answers"(integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."purge_task_submission_answers"(integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."range_activity"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_activity"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_activity_events"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_activity_events"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_agent"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_agent"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_agent_detail"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_agent_detail"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_agent_has_capacity"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_agent_summary"(private.range_agents, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_assign_trial"(private.range_evaluation_trials, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_awarded_points"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_begin_run"(uuid, private.range_releases, private.range_manifests, jsonb, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_builder_history"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_builder_history"(uuid, uuid) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."range_cancel"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_cancel"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_challenges"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_challenges"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_change_entitlement"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_close"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_close"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_compatible_list"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_compatible_list"(uuid) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_compatible_remove"(uuid, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_compatible_remove"(uuid, text, uuid) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_compatible_save"(uuid, jsonb, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_compatible_save"(uuid, jsonb, text, uuid) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_compatible_tokens"(jsonb, integer, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_disable_agent"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_disable_agent"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_duration_ms"(timestamp WITH time zone, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_evaluation_cancel"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_cancel"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_claim"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_claim"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_create"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_create"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_delete"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_delete"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_fingerprint"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_evaluation_get"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_get"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_inference"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_inference"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_list"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_list"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_policy"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_policy"() TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_replay"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evaluation_replay"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_evaluation_summary"(private.range_evaluations) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_evidence"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evidence"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_expire"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_expire"() TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_find_evaluation"(private.range_operators, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_finish"(private.range_runs, text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_hash"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_http_stage"(text, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_http_task"(jsonb, text, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_inventory_policy"(integer, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_issue_ingress_ticket"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_issue_ingress_ticket"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_issue_key"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_issue_key"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_key"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_key_can_access_run"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_layer_policy"(integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_list_agents"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_list_agents"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_live_session"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_live_trial"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_login"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_login"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_logout"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_logout"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_manifest_items"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_mutate"(text, jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_new_key"(private.range_operators, uuid, jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_operator"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_operator_start"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_operator_start"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_owned_evaluation"(private.range_operators, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_provider_id"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_provider_read"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_provider_read"(uuid, text) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_provider_store"(uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_provider_store"(uuid, text, text, text) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_provider_write"(uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_provider_write"(uuid, text, text, text) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_publish"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_publish"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_publish_manifest"(private.range_operators, text, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_publish_selection"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_publish_selection"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_ready_trials"(uuid, bigint) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_record_activity"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_record_activity"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_record_manifest"(text, text, integer, jsonb, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_record_snapshot"(uuid, jsonb, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_record_stream"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_record_stream"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_release_history"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_release_history"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_report"(private.range_runs) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_require_provider_owner"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_require_staff"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_retire_key"(private.range_operators, uuid, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_revoke_ingress_tickets"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_revoke_key"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_revoke_key"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_rotate_key"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_rotate_key"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_run"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_run"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_run_cutoff"(private.range_runs) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_run_reason"(private.range_runs) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_run_release"(private.range_operators, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_run_status"(private.range_runs) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_runner_cleanup"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_runner_cleanup"() TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_runner_expiry"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_runner_heartbeat"(jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_runner_heartbeat"(jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_runner_lease"(jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_runner_lease"(jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_runner_release"(jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_runner_release"(jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_runner_revoke"(private.range_runner_leases) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_runner_trial"(private.range_runner_leases) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_runtime_policy"(integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_save_agent_runner"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_save_agent_runner"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_session"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_session"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_snapshot"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_snapshot"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_source_digest"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_standings"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_standings"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_start"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_start"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_start_trial"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_stream"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_stream"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_submit"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_submit"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_target"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_target"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_trace_count"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_activity_event"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_configuration"(jsonb, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_http_exchange"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_http_task"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_ingress_policy"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_manifest"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_parallelism"(jsonb, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_valid_stream_event"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_versions"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."read_work"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."read_work"(text, jsonb) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."reap_ingress_sessions"(uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reconcile_auth_identities"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reconcile_auth_identities"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."reconcile_auth_users"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reconcile_auth_users"() TO "ainigma_maintenance";

REVOKE ALL
  ON FUNCTION
    "private"."record_offering_membership_event"(uuid, uuid, private.offering_membership_role, private.offering_membership_status, private.offering_membership_role,
    private.offering_membership_status, uuid, text)
  FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reduce_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."refresh_task_generation_locks"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_generated_task_verifier"(uuid, uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_generated_task_verifier"(uuid, uuid, text, text, uuid) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_managed_worker_host"(uuid, name, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_managed_worker_host"(uuid, name, text, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_range_historical_release"(uuid, uuid, text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_range_historical_release"(uuid, uuid, text, jsonb) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_range_inventory"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_range_inventory"(uuid, jsonb) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_range_operator"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_range_operator"(uuid, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_scoped_worker_host"(uuid, name, private.worker_kind, text, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_shared_task_verifier"(uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_shared_task_verifier"(uuid, text, text, uuid) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_task_definition"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_task_definition"(text, text) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_task_generation_output"(uuid, uuid, text, text, text, text, text, text, bigint, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_task_generation_output"(uuid, uuid, text, text, text, text, text, text, bigint, jsonb) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_task_verifier_pepper"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_task_verifier_pepper"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_task_version"(uuid, text, private.task_backend, integer, integer, private.task_capability[], jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_task_version"(uuid, text, private.task_backend, integer, integer, private.task_capability[], jsonb, text) TO "ainigma_publisher";

REVOKE ALL
  ON FUNCTION
    "private"."register_task_version_stage"(uuid, text, private.task_stage_type, integer, boolean, private.task_normalizer, private.task_verifier_kind, integer,
    private.task_scoring_mode, boolean)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION
    "private"."register_task_version_stage"(uuid, text, private.task_stage_type, integer, boolean, private.task_normalizer, private.task_verifier_kind, integer,
    private.task_scoring_mode, boolean)
  TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_track"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_track_release"(text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_track_release"(text, text, text, text) TO "ainigma_maintenance", "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_worker_ingress_endpoint"(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."register_worker_ingress_endpoint"(uuid, uuid, uuid, private.ingress_transport_kind, text, bigint, text, integer, text, boolean)
  TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_worker_task_support"(uuid, private.task_backend, private.task_capability[], jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_task_support"(uuid, private.task_backend, private.task_capability[], jsonb) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."reject_mutation"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."renew_ingress_sessions"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_ingress_sessions"(uuid, jsonb) TO "ainigma_ingress", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."renew_task_artifact_build"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_task_artifact_build"(uuid, uuid, integer) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."renew_task_instance_cleanup"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_task_instance_cleanup"(uuid, uuid, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."renew_task_instance_provision"(uuid, uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."renew_task_instance_provision"(uuid, uuid, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."report_identity_anomalies"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."report_identity_anomalies"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."report_task_instance_lost"(uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."report_task_instance_lost"(uuid, uuid, uuid) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."request_auth_user_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."request_managed_task_generation"(uuid, uuid, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."require_artifact_build_scope"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."require_offering"(text, private.offering_membership_role[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."require_worker_host"(private.worker_kind, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reserve_ingress_connection"(bytea, uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."revoke_task_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_task_instance_cleanup"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."score_task_answer"(uuid, uuid, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."send_work"(text, jsonb, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."send_work"(text, jsonb, integer) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."set_updated_at"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."start_ingress_process"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."start_ingress_process"(uuid) TO "ainigma_ingress";

REVOKE ALL ON FUNCTION "private"."start_worker_process"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."start_worker_process"(uuid) TO "ainigma_artifact_builder", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."sync_auth_identity"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."sync_auth_identity"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."sync_task_queue_delivery"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_digest_matches"(private.sha256_digest, private.sha256_digest) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_download_object_name"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."task_download_object_name"(uuid, text, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."task_execution_eligible"(uuid, uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_hmac_digest"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_instance_control_result"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_progress_status"(integer, integer, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_queue_delivery"(text, uuid, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."task_queue_delivery"(text, uuid, text, integer) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."task_required_answers_complete"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_stage_scores"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_submission_fingerprint"(uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."task_version_stage_points"(uuid, uuid, numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."transfer_offering_ownership"(uuid, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."transfer_offering_ownership"(uuid, uuid, uuid, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."transition_offering_membership"(uuid, uuid, private.offering_membership_role, private.offering_membership_status, uuid, text) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."transition_offering_membership"(uuid, uuid, private.offering_membership_role, private.offering_membership_status, uuid, text)
  TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."try_lock_participant"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."unique_active_profile_identifier"(uuid, private.profile_identifier_kind, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."upsert_verified_identifier"(uuid, private.profile_identifier_kind, text, integer, text, timestamp WITH time zone, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_credit_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_ingress_relay_reports"(jsonb, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_reduced_fraction"(integer, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_reduced_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_sha256_hex"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_task_buildable"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_task_capabilities"(private.task_capability[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_task_labels"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_task_semver"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_task_service"(jsonb) FROM PUBLIC;

REVOKE ALL
  ON FUNCTION "private"."valid_task_stage_contract"(private.task_stage_type, integer, private.task_normalizer, private.task_verifier_kind, integer, private.task_scoring_mode)
  FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_worker_lease_seconds"(integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_task_bookmark_stage"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_task_release_publication"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_task_score_event"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_task_stage_publication"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."validate_task_submission_scoring_mode"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."weighted_points"(numeric, numeric, numeric, numeric, numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_recent"(timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_route_ready"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."extend_category_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_category_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_category_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_ingress_connection_status"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_connection_status"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_connection_status"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_ingress_ticket"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_ticket"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_ticket"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_offering_progress"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_progress"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_progress"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_profile"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_profile"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_profile"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_task_download"(uuid, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_download"(uuid, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_download"(uuid, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_task_generation"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_generation"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_generation"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_task_instance"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_instance"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_instance"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_task_outputs"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_outputs"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_outputs"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_task_progress"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_progress"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_progress"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_task_submission"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_submission"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_submission"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_task_workspace_status"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_workspace_status"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_task_workspace_status"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_offering_task_submission"(text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_offering_task_submission"(text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_offering_task_submission"(text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_task_instances"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_task_instances"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_task_instances"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_offering_task_scores"(text, text, bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_task_scores"(text, text, bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_task_scores"(text, text, bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_offering_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_task_generation"(uuid, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_task_generation"(uuid, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_task_generation"(uuid, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_task_instance_restart"(uuid, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_task_instance_restart"(uuid, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_task_instance_restart"(uuid, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_task_instance_stop"(uuid, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_task_instance_stop"(uuid, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_task_instance_stop"(uuid, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."review_task_submission"(text, uuid, boolean, integer, integer, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_task_submission"(text, uuid, boolean, integer, integer, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."review_task_submission"(text, uuid, boolean, integer, integer, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."rotate_my_ingress_ticket"(integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."rotate_my_ingress_ticket"(integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."rotate_my_ingress_ticket"(integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."set_my_task_bookmark"(text, text, text, text, boolean) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_my_task_bookmark"(text, text, text, text, boolean) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_my_task_bookmark"(text, text, text, text, boolean) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."submit_task_answer"(uuid, text, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_task_answer"(uuid, text, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_task_answer"(uuid, text, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."update_my_profile"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."update_my_profile"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."update_my_profile"(text) TO "authenticated";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_artifact_builder";

GRANT USAGE ON SCHEMA "private" TO "ainigma_artifact_builder";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_artifact_storage_uploader";

GRANT USAGE ON SCHEMA "private" TO "ainigma_artifact_storage_uploader";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_ingress";

GRANT USAGE ON SCHEMA "private" TO "ainigma_ingress";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_instance_worker";

GRANT USAGE ON SCHEMA "private" TO "ainigma_instance_worker";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_maintenance";

GRANT USAGE ON SCHEMA "private" TO "ainigma_maintenance";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_publisher";

GRANT USAGE ON SCHEMA "private" TO "ainigma_publisher";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_range_api";

GRANT USAGE ON SCHEMA "private" TO "ainigma_range_api";

GRANT SELECT, USAGE ON SEQUENCE "private"."category_deadline_events_id_seq" TO "ainigma_function_owner";

GRANT SELECT, USAGE ON SEQUENCE "private"."offering_membership_events_id_seq" TO "ainigma_function_owner";

GRANT SELECT, USAGE ON SEQUENCE "private"."range_evaluation_trials_trial_id_seq" TO "ainigma_function_owner";

GRANT SELECT, USAGE ON SEQUENCE "private"."task_score_events_score_event_id_seq" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."auth_user_links" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."categories" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."category_deadline_events" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."category_participant_extensions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."ingress_allowed_worker_endpoints" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."ingress_hosts" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."ingress_sessions" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."ingress_tickets" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."managed_ingress_grants" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."managed_offerings" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."managed_participants" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."managed_track_members" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."managed_worker_hosts" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."offering_membership_events" TO "ainigma_function_owner";

GRANT SELECT ("task_version_id") ON TABLE "private"."prebuilt_task_images" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."profile_identifiers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_activity_events" TO "ainigma_function_owner";

GRANT UPDATE ("revision") ON TABLE "private"."range_agent_runners" TO "ainigma_function_owner";

GRANT UPDATE ("runner") ON TABLE "private"."range_agent_runners" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_agent_runners" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."range_agents" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_audit" TO "ainigma_function_owner";

GRANT UPDATE ("connection") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("efforts") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("header_names") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("model_defaults") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("models") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("name") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("revision") ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_compatible_endpoints" TO "ainigma_function_owner";

GRANT UPDATE ("claim_id") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT UPDATE ("claim_key_id") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT UPDATE ("inference_requested_at") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT UPDATE ("inference_requests") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT UPDATE ("run_id") ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_evaluation_trials" TO "ainigma_function_owner";

GRANT UPDATE ("cancelled_at") ON TABLE "private"."range_evaluations" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_evaluations" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_historical_registrations" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."range_keys" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_manifests" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_operator_starts" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_operators" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."range_provider_owners" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."range_provider_secrets" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."range_releases" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_requests" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."range_runner_leases" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."range_runs" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_snapshots" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."range_stream_events" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."task_bookmarks" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_definitions" TO "ainigma_function_owner";

GRANT SELECT ("vault_secret_id") ON TABLE "private"."task_flag_keys" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_generation_artifacts" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."task_generation_operations" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_generation_outputs" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."task_generations" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."task_ingress_accounting" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_ingress_policies" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."task_instance_capacity" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."task_instance_control_operations" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."task_instances" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."task_participant_states" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."task_request_limits" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_score_events" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."task_stage_progress" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."task_submission_answers" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_submissions" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_verifier_peppers" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_verifiers" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_version_stages" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."task_versions" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."tasks" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."track_release_sources" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."track_release_tasks" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."track_releases" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."tracks" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_hosts" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_ingress_endpoints" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."worker_release_registrations" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_task_support" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."offering_memberships" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."offerings" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."profiles" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."active_participants" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."auth_identities" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."auth_users" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."range_verified_sessions" TO "ainigma_function_owner";

CREATE DOMAIN "private"."sha256_hex" AS text CONSTRAINT "sha256_hex_check"
  CHECK (((VALUE IS NULL) OR private.valid_sha256_hex(VALUE)));

ALTER TABLE "private"."prebuilt_task_images"
  ADD COLUMN "image_digest" private.sha256_hex NOT NULL;

ALTER TABLE "private"."range_historical_registrations"
  ADD COLUMN "release_digest" private.sha256_hex NOT NULL;

ALTER TABLE "private"."range_manifests"
  ADD COLUMN "digest" private.sha256_hex NOT NULL;

ALTER TABLE "private"."range_manifests"
  ADD COLUMN "image_digest" private.sha256_hex NOT NULL;

ALTER TABLE "private"."range_releases"
  ADD COLUMN "digest" private.sha256_hex NOT NULL;

ALTER TABLE "private"."task_generation_artifacts"
  ADD COLUMN "artifact_digest" private.sha256_hex NOT NULL;

CREATE VIEW "private"."task_instance_images" WITH (security_invoker=true) AS  SELECT artifact.generation_id,
    artifact.artifact_ref AS image_ref,
    artifact.artifact_digest AS image_digest
   FROM (private.task_generation_artifacts artifact
     JOIN private.task_generation_operations builder ON (((builder.operation_id = artifact.operation_id) AND (builder.generation_id = artifact.generation_id) AND (builder.operation_kind = 'build_task_artifact'::private.task_generation_operation_kind) AND (builder.status = 'completed'::private.task_generation_operation_status))));

CREATE OR REPLACE FUNCTION private.task_generation_instance_prerequisites_complete (
  p_generation_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (private.task_generations generation
              JOIN private.task_instance_images image USING (generation_id))
           WHERE
             ((generation.generation_id = task_generation_instance_prerequisites_complete.p_generation_id) AND (generation.backend = 'instance'::private.task_backend) AND
             (generation.slot = 'pending'::private.task_generation_slot) AND (generation.status = 'pending'::private.task_generation_status) AND (NOT (EXISTS ( SELECT 1
                    FROM private.task_version_stages stage
                   WHERE
                     ((stage.task_version_id = generation.task_version_id) AND (stage.task_definition_id = generation.task_definition_id) AND (stage.stage_type = ANY
                     (ARRAY['generated_answer'::private.task_stage_type, 'shared_answer'::private.task_stage_type])) AND
                     (stage.scoring_mode = 'automatic'::private.task_scoring_mode) AND (NOT (EXISTS ( SELECT 1
                            FROM private.task_verifiers verifier
                           WHERE
                             ((verifier.task_version_id = stage.task_version_id) AND (verifier.stage_id = stage.id) AND ((verifier.stage_key)::text = (stage.stage_key)::text) AND
                             (((stage.verifier_kind = 'shared'::private.task_verifier_kind) AND (verifier.verifier_kind = 'shared'::private.task_verifier_kind) AND
                             (verifier.generation_id IS NULL)) OR
                             ((stage.verifier_kind = 'generated'::private.task_verifier_kind) AND (verifier.verifier_kind = 'generated'::private.task_verifier_kind) AND
                             (verifier.generation_id = generation.generation_id) AND (verifier.profile_id = generation.profile_id) AND (verifier.task_id = generation.task_id) AND
                             (verifier.offering_id = generation.offering_id))))))))))))))
  AS "exists";
END;

ALTER FUNCTION "private"."task_generation_instance_prerequisites_complete"(uuid) OWNER TO "ainigma_function_owner";

COMMENT ON FUNCTION "private"."task_generation_instance_prerequisites_complete"(uuid) IS 'Check that a pending instance generation has committed artifact provenance and every verifier.';

REVOKE ALL ON FUNCTION "private"."task_generation_instance_prerequisites_complete"(uuid) FROM PUBLIC;

GRANT SELECT ON TABLE "private"."task_instance_images" TO "ainigma_function_owner";

ALTER TABLE "private"."task_generation_outputs"
  ADD COLUMN "object_digest" private.sha256_hex;

ALTER TABLE "private"."task_versions"
  ADD COLUMN "content_digest" private.sha256_hex;

ALTER TABLE "private"."track_release_sources"
  ADD COLUMN "inventory_digest" private.sha256_hex NOT NULL;

ALTER TABLE "private"."track_releases"
  ADD COLUMN "track_release_digest" private.sha256_hex NOT NULL;

ALTER TABLE "private"."worker_release_registrations"
  ADD COLUMN "release_digest" private.sha256_hex NOT NULL;

CREATE VIEW "private"."range_current_inventories" WITH (security_invoker=true) AS  SELECT worker_host_id,
    process_generation,
    release_digest
   FROM private.worker_release_registrations b
  WHERE (NOT (EXISTS ( SELECT
           FROM private.range_historical_registrations h
          WHERE ((h.worker_host_id = b.worker_host_id) AND ((h.release_digest)::text = (b.release_digest)::text)))));

CREATE OR REPLACE FUNCTION private.range_link_release_sources (
  p_release_id       uuid,
  p_inventory_digest text
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 INSERT INTO private.track_release_sources (track_release_id, inventory_digest)  SELECT r.id,
             inventory.digest
            FROM ((private.track_releases r
              JOIN private.range_manifests selected
                ON ((((selected.digest)::text = (r.track_release_digest)::text) AND ((selected.track_key)::text = (r.track_key)::text) AND (selected.image_ref = r.artifact_ref))))
              JOIN private.range_manifests inventory ON ((((inventory.track_key)::text = (selected.track_key)::text) AND ((inventory.digest)::text <> (selected.digest)::text))))
           WHERE (((r.id = range_link_release_sources.p_release_id) OR ((inventory.digest)::text = range_link_release_sources.p_inventory_digest)) AND (EXISTS ( SELECT
                    FROM private.range_current_inventories b
                   WHERE ((b.release_digest)::text = (inventory.digest)::text))) AND (selected.image_ref ~~ 'source://%'::text) AND (inventory.image_ref ~~ 'source://%'::text) AND
                     (selected.duration_seconds = inventory.duration_seconds) AND
                     (selected.policy = private.range_inventory_policy(((inventory.policy ->> 'ticket_ttl_seconds'::text))::integer, selected.task)) AND
                 CASE
                     WHEN ((jsonb_typeof(selected.task) = 'array'::text) AND (jsonb_typeof(inventory.task) = 'array'::text)) THEN (NOT (EXISTS ( SELECT jsonb_array_elements.value
                        FROM jsonb_array_elements(selected.task) jsonb_array_elements(VALUE)
                     EXCEPT
                      SELECT jsonb_array_elements.value
                        FROM jsonb_array_elements(inventory.task) jsonb_array_elements(VALUE))))
                     ELSE false
                 END) ON CONFLICT DO NOTHING;
END;

ALTER FUNCTION "private"."range_link_release_sources"(uuid, text) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."range_link_release_sources"(uuid, text) FROM PUBLIC;

GRANT SELECT ON TABLE "private"."range_current_inventories" TO "ainigma_function_owner";

CREATE DOMAIN "private"."task_capability_set" AS private.task_capability[] CONSTRAINT "task_capability_set_check"
  CHECK (private.valid_task_capabilities(VALUE));

ALTER TABLE "private"."task_versions"
  ADD COLUMN "required_capabilities" private.task_capability_set NOT NULL DEFAULT '{}'::private.task_capability[];

ALTER TABLE "private"."worker_task_support"
  ADD COLUMN "capabilities" private.task_capability_set NOT NULL DEFAULT '{}'::private.task_capability[];

CREATE DOMAIN "private"."task_label_map" AS jsonb CONSTRAINT "task_label_map_check"
  CHECK (private.valid_task_labels(VALUE));

ALTER TABLE "private"."task_versions"
  ADD COLUMN "required_labels" private.task_label_map NOT NULL DEFAULT '{}'::jsonb;

ALTER TABLE "private"."worker_task_support"
  ADD COLUMN "labels" private.task_label_map NOT NULL DEFAULT '{}'::jsonb;

CREATE OR REPLACE FUNCTION private.range_manifest_registered (
  p_digest    text,
  p_track_key text
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM ((private.worker_hosts h
              JOIN private.worker_task_support s USING (worker_host_id))
              JOIN private.range_current_inventories b USING (worker_host_id))
           WHERE
             ((h.worker_kind = 'artifact_builder'::private.worker_kind) AND (h.status = 'active'::private.worker_host_status) AND private.worker_recent(h.last_seen_at) AND
             (b.process_generation = h.current_process_generation) AND ((b.release_digest)::text = range_manifest_registered.p_digest) AND
             (s.task_backend = 'instance'::private.task_backend) AND private.builder_supports_track((s.labels)::jsonb, range_manifest_registered.p_track_key))))
  AS "exists";
END;

ALTER FUNCTION "private"."range_manifest_registered"(text, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.range_release_registered (
  p_release_id uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT
            FROM (private.worker_hosts h
              JOIN private.track_releases r ON (((r.id = range_release_registered.p_release_id) AND (r.artifact_ref ~~ 'source://%'::text))))
           WHERE ((h.worker_kind = 'artifact_builder'::private.worker_kind) AND private.worker_recent(h.last_seen_at) AND private.worker_builds_release(h.worker_host_id, r.id))))
  AS "exists";
END;

ALTER FUNCTION "private"."range_release_registered"(uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."worker_builds_release"(uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."worker_release_source"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.worker_supports_task_version (
  p_worker_host_id uuid,
  p_version_id     uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (private.task_versions VERSION
              JOIN private.worker_task_support SUPPORT
                ON
                (((support.worker_host_id = worker_supports_task_version.p_worker_host_id) AND (support.task_backend = version.backend) AND
                ((support.capabilities)::private.task_capability[] @> (version.required_capabilities)::private.task_capability[]) AND
                ((support.labels)::jsonb @> (version.required_labels)::jsonb))))
           WHERE (version.id = worker_supports_task_version.p_version_id)))
  AS "exists";
END;

CREATE OR REPLACE FUNCTION private.range_task_blocker (
  p_release_id uuid,
  p_task_id    uuid
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
         CASE
             WHEN ((t.id IS NULL) OR (t.availability <> 'enabled'::private.task_availability)) THEN 'task_not_found'::text
             WHEN (NOT private.range_release_registered(r.release_id)) THEN 'builder_registration_required'::text
             WHEN ((o.status <> 'published'::private.offering_status) OR (o.track_release_id IS NULL)) THEN 'offering_not_found'::text
             WHEN (NOT (EXISTS ( SELECT
                FROM (private.worker_hosts h
                  LEFT JOIN private.managed_worker_hosts scope USING (worker_host_id))
               WHERE
                 (((h.offering_id = r.offering_id) OR private.managed_track_allowed((scope.track_key)::text, (m.track_key)::text)) AND
                 private.worker_supports_task_version(h.worker_host_id, t.task_version_id) AND private.worker_route_ready(h.worker_host_id))))) THEN
                 'range_workers_unavailable'::text
             ELSE NULL::text
         END
  AS "case"
    FROM (((private.range_releases r
      JOIN private.range_manifests m USING (digest))
      JOIN public.offerings o ON ((o.id = r.offering_id)))
      LEFT JOIN private.tasks t ON (((t.id = range_task_blocker.p_task_id) AND (t.offering_id = r.offering_id) AND (t.track_release_id = r.release_id))))
   WHERE (r.release_id = range_task_blocker.p_release_id);
END;

ALTER FUNCTION "private"."range_task_blocker"(uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."worker_supports_task_version"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE VIEW "private"."range_builder_git_sources" WITH (security_invoker=true) AS  SELECT r.release_id,
    (m.track_key)::text AS track_key,
    m.source_revision,
    (m.digest)::text AS manifest_digest,
    ( SELECT jsonb_object_agg((item.contract ->> 'task_key'::text), item.image_digest) AS jsonb_object_agg
           FROM private.range_manifest_items(m.task, (m.image_digest)::text) item(item_no, contract, image_digest)) AS task_digests
   FROM (((private.range_releases r
     JOIN private.range_manifests m USING (digest))
     JOIN private.track_releases t ON (((t.id = r.release_id) AND ((t.track_key)::text = (m.track_key)::text) AND ((t.track_release_digest)::text = (m.digest)::text) AND (t.artifact_ref = m.image_ref) AND (t.source_commit_sha = m.source_revision))))
     JOIN private.worker_task_support s ON (((s.worker_host_id = private.current_worker_host_id()) AND (s.task_backend = 'instance'::private.task_backend) AND private.builder_supports_track((s.labels)::jsonb, (m.track_key)::text))))
  WHERE ((m.image_ref ~~ 'source://%'::text) AND (NOT (EXISTS ( SELECT
           FROM private.range_manifests parent
          WHERE (((parent.track_key)::text = (m.track_key)::text) AND (parent.source_revision = m.source_revision) AND (parent.source_revision = (parent.image_digest)::text))))));

REVOKE ALL ON FUNCTION "private"."range_manifest_registered"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_release_registered"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_task_blocker"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_builds_release"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_release_source"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_supports_task_version"(uuid, uuid) FROM PUBLIC;

GRANT SELECT ON TABLE "private"."range_builder_git_sources" TO "ainigma_function_owner";

CREATE DOMAIN "private"."task_semver" AS text CONSTRAINT "task_semver_check"
  CHECK (((VALUE IS NULL) OR private.valid_task_semver(VALUE)));

CREATE OR REPLACE FUNCTION private.task_version_compatible (
  p_version  private.task_semver,
  p_declared private.task_semver
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   (((split_part((p_version)::text, '.'::text, 1))::numeric = (split_part((p_declared)::text, '.'::text, 1))::numeric) AND ((string_to_array((p_version)::text,
   '.'::text))::numeric[] <= (string_to_array((p_declared)::text, '.'::text))::numeric[]));
END;

ALTER FUNCTION "private"."task_version_compatible"(private.task_semver, private.task_semver) OWNER TO "ainigma_function_owner";

COMMENT ON FUNCTION "private"."task_version_compatible"(private.task_semver, private.task_semver) IS 'True when a build declared at the second version serves the first: same major, not newer.';

REVOKE ALL ON FUNCTION "private"."task_version_compatible"(private.task_semver, private.task_semver) FROM PUBLIC;

ALTER TABLE "private"."task_versions"
  ADD COLUMN "task_version" private.task_semver NOT NULL;

CREATE OR REPLACE FUNCTION private.task_version_buildable (
  p_version_id uuid,
  p_buildable  jsonb
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT (EXISTS ( SELECT 1
            FROM (private.task_versions VERSION
              CROSS JOIN LATERAL jsonb_to_recordset(task_version_buildable.p_buildable) declared(track_key text, task_key text, VERSION text))
           WHERE
             ((version.id = task_version_buildable.p_version_id) AND (declared.track_key = (version.track_key)::text) AND (declared.task_key = (version.task_key)::text) AND
             private.task_version_compatible(version.task_version, (declared.version)::private.task_semver))))
  AS "exists";
END;

ALTER FUNCTION "private"."task_version_buildable"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE VIEW "private"."task_submission_details" WITH (security_invoker=true) AS  SELECT submission.submission_id,
    submission.profile_id,
    submission.task_id,
    submission.offering_id,
    task.task_key,
    version.task_version,
    submission.stage_key,
    submitted_stage.scoring_mode,
    submission.verdict,
    submission.points_awarded_numerator AS automatic_points_awarded_numerator,
    submission.points_awarded_denominator AS automatic_points_awarded_denominator,
    (submission.attempt_number)::integer AS attempt_number,
    submission.generation_id,
    answer.submitted_answer,
    (answer.submission_id IS NOT NULL) AS answer_available,
    submission.submitted_at,
    (progress.profile_id IS NOT NULL) AS current_completed,
    COALESCE(current_points.numerator, (0)::numeric) AS current_points_awarded_numerator,
    COALESCE(current_points.denominator, (1)::numeric) AS current_points_awarded_denominator,
    ((progress.source)::text)::private.task_completion_source AS completion_source,
    review.score_event_id AS review_event_id,
    review.review_completed,
    review.credit_numerator AS review_credit_numerator,
    review.credit_denominator AS review_credit_denominator,
    review.points_awarded_numerator AS review_points_awarded_numerator,
    review.points_awarded_denominator AS review_points_awarded_denominator,
    review.feedback AS review_feedback,
    review.reviewer_profile_id,
    review.reviewer_role,
    review.created_at AS reviewed_at
   FROM ((((((((private.task_submissions submission
     JOIN private.task_versions version ON ((version.id = submission.task_version_id)))
     JOIN private.task_version_stages submitted_stage ON (((submitted_stage.id = submission.stage_id) AND (submitted_stage.task_version_id = submission.task_version_id) AND ((submitted_stage.stage_key)::text = (submission.stage_key)::text))))
     JOIN private.tasks task ON (((task.id = submission.task_id) AND (task.offering_id = submission.offering_id))))
     LEFT JOIN private.task_version_stages current_stage ON (((current_stage.task_version_id = task.task_version_id) AND (current_stage.task_definition_id = task.task_definition_id) AND ((current_stage.task_key)::text = (task.task_key)::text) AND ((current_stage.stage_key)::text = (submission.stage_key)::text))))
     LEFT JOIN private.task_submission_answers answer ON (((answer.submission_id = submission.submission_id) AND (answer.profile_id = submission.profile_id) AND (answer.task_id = submission.task_id) AND (answer.offering_id = submission.offering_id))))
     LEFT JOIN private.task_stage_progress progress ON (((progress.profile_id = submission.profile_id) AND (progress.task_id = submission.task_id) AND (progress.offering_id = submission.offering_id) AND ((progress.stage_key)::text = (submission.stage_key)::text))))
     LEFT JOIN LATERAL private.task_version_stage_points(task.task_version_id, current_stage.id, COALESCE(progress.credit_numerator, (0)::numeric), COALESCE(progress.credit_denominator, (1)::numeric)) current_points(numerator, denominator) ON (true))
     LEFT JOIN LATERAL ( SELECT event_row.score_event_id,
            event_row.event_kind,
            event_row.profile_id,
            event_row.task_id,
            event_row.offering_id,
            event_row.task_version_id,
            event_row.generation_id,
            event_row.stage_id,
            event_row.stage_key,
            event_row.source_submission_id,
            event_row.attempt_number,
            event_row.credit_numerator,
            event_row.credit_denominator,
            event_row.points_awarded_numerator,
            event_row.points_awarded_denominator,
            event_row.reviewer_profile_id,
            event_row.reviewer_role,
            event_row.review_completed,
            event_row.feedback,
            event_row.idempotency_key,
            event_row.reason,
            event_row.created_at
           FROM private.task_score_events event_row
          WHERE ((event_row.event_kind = 'review'::private.task_score_event_kind) AND (event_row.source_submission_id = submission.submission_id))
          ORDER BY event_row.score_event_id DESC
         LIMIT 1) review ON (true));

REVOKE ALL ON FUNCTION "private"."task_version_buildable"(uuid, jsonb) FROM PUBLIC;

GRANT SELECT ON TABLE "private"."task_submission_details" TO "ainigma_function_owner";

ALTER TABLE "private"."range_agent_runners"
  ADD CONSTRAINT "range_agent_runners_runner_check"
    CHECK (private.jsonb_matches_object_shape(runner, '{"configuration": "object", "max_parallel_challenges": "number", "max_parallel_repetitions": "number"}'::jsonb));

ALTER TABLE "private"."range_historical_registrations"
  ADD CONSTRAINT "range_historical_registrations_pkey" PRIMARY KEY (worker_host_id, release_digest);

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_check1"
    CHECK
    (((digest)::text = encode(sha256(convert_to((jsonb_build_array(track_key, source_revision, image_digest, image_ref, duration_seconds, task, policy))::text, 'UTF8'::name)),
    'hex'::text)));

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_check"
    CHECK
    (((image_ref = (('file:///var/lib/ainigma-artifacts/'::text || (image_digest)::text) || '.tar'::text)) OR (image_ref = ('source://sha256/'::text || (image_digest)::text))));

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_contract_check" CHECK ((private.range_valid_manifest(task, (image_digest)::text) IS TRUE));

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_pkey" PRIMARY KEY (digest);

ALTER TABLE "private"."range_manifests"
  ADD CONSTRAINT "range_manifests_policy_check" CHECK (
CASE
    WHEN ((task @? '$[*]."service"'::jsonpath) AND (policy ? 'port'::text)) THEN false
    WHEN ((policy ->> 'ticket_ttl_seconds'::text) ~ '^[0-9]{1,4}$'::text) THEN
      (((((policy ->> 'ticket_ttl_seconds'::text))::integer >= 1) AND (((policy ->> 'ticket_ttl_seconds'::text))::integer <= 3600)) AND ((policy =
      private.range_runtime_policy(((policy ->> 'ticket_ttl_seconds'::text))::integer)) OR
      (policy = private.range_inventory_policy(((policy ->> 'ticket_ttl_seconds'::text))::integer, task))))
    WHEN ((jsonb_typeof((policy -> 'description'::text)) = 'string'::text) AND (jsonb_typeof((policy -> 'difficulty'::text)) = 'string'::text)) THEN
      (((policy - 'description'::text) - 'difficulty'::text) = (private.range_runtime_policy(300) - 'ticket_ttl_seconds'::text))
    ELSE false
END);

ALTER TABLE "private"."range_releases"
  ADD CONSTRAINT "range_releases_digest_fkey" FOREIGN KEY (digest) REFERENCES private.range_manifests(digest);

ALTER TABLE "private"."range_releases"
  ADD CONSTRAINT "range_releases_digest_key" UNIQUE (digest);

ALTER TABLE "private"."range_historical_registrations"
  ADD CONSTRAINT "range_historical_registrations_release_digest_fkey" FOREIGN KEY (release_digest) REFERENCES private.range_releases(digest);

ALTER TABLE "private"."task_generation_outputs"
  ADD CONSTRAINT "task_generation_outputs_check" CHECK ((((output_kind = 'download'::private.task_generation_output_kind) AND (object_ref IS
    NOT NULL) AND (object_ref = btrim(object_ref)) AND ((char_length(object_ref) >= 1) AND (char_length(object_ref) <= 2048)) AND (object_ref !~ '[[:cntrl:]]'::text) AND
    (object_ref = private.task_download_object_name(generation_id, output_key, (object_digest)::text)) AND (object_digest IS
    NOT NULL) AND ((size_bytes >= 0) AND (size_bytes <= 52428800)) AND (((download_name IS NULL) AND (media_type IS NULL)) OR ((download_name IS NOT NULL) AND (media_type IS
    NOT NULL))) AND (instruction_data IS NULL)) OR
    ((output_kind = 'instruction_data'::private.task_generation_output_kind) AND (object_ref IS NULL) AND (object_digest IS NULL) AND (size_bytes IS NULL) AND (download_name IS
    NULL) AND (media_type IS NULL) AND (instruction_data IS NOT NULL) AND (jsonb_typeof(instruction_data) = 'object'::text) AND (octet_length((instruction_data)::text) <= 65536))));

ALTER TABLE "private"."task_score_events"
  ADD CONSTRAINT "task_score_events_credit_check"
    CHECK
    ((private.valid_credit_rational(credit_numerator, credit_denominator) AND ((event_kind <> 'solve'::private.task_score_event_kind) OR ((credit_numerator = (1)::numeric) AND
    (credit_denominator = (1)::numeric))) AND ((event_kind <> 'review'::private.task_score_event_kind) OR review_completed OR (credit_numerator = (0)::numeric))));

ALTER TABLE "private"."task_score_events"
  ADD CONSTRAINT "task_score_events_points_check"
    CHECK
    ((private.valid_reduced_rational(points_awarded_numerator, points_awarded_denominator) AND ((event_kind <> 'review'::private.task_score_event_kind) OR review_completed OR
    (points_awarded_numerator = (0)::numeric))));

ALTER TABLE "private"."task_stage_progress"
  ADD CONSTRAINT "task_stage_progress_credit_check"
    CHECK
    ((private.valid_credit_rational(credit_numerator, credit_denominator) AND ((source = 'review'::private.task_progress_source) OR ((credit_numerator = (1)::numeric) AND
    (credit_denominator = (1)::numeric)))));

ALTER TABLE "private"."task_submissions"
  ADD CONSTRAINT "task_submissions_credit_check"
    CHECK
    ((private.valid_credit_rational(credit_awarded_numerator, credit_awarded_denominator) AND ((verdict = 'correct'::private.task_submission_verdict) OR (credit_awarded_numerator =
    (0)::numeric))));

ALTER TABLE "private"."task_submissions"
  ADD CONSTRAINT "task_submissions_points_check"
    CHECK
    ((private.valid_reduced_rational(points_awarded_numerator, points_awarded_denominator) AND ((verdict = 'correct'::private.task_submission_verdict) OR (points_awarded_numerator
    = (0)::numeric))));

ALTER TABLE "private"."task_version_stages"
  ADD CONSTRAINT "task_version_stages_contract_check"
    CHECK (private.valid_task_stage_contract(stage_type, (weight)::integer, normalizer, verifier_kind, (max_answer_bytes)::integer, scoring_mode));

ALTER TABLE "private"."task_versions"
  ADD CONSTRAINT "task_versions_definition_version_unique" UNIQUE (task_definition_id, task_version);

ALTER TABLE "private"."task_versions"
  ADD CONSTRAINT "task_versions_points_check" CHECK (private.valid_reduced_fraction((points_numerator)::integer, (points_denominator)::integer));

ALTER TABLE "private"."track_release_sources"
  ADD CONSTRAINT "track_release_sources_pkey" PRIMARY KEY (track_release_id, inventory_digest);

ALTER TABLE "private"."track_releases"
  ADD CONSTRAINT "track_releases_track_digest_unique" UNIQUE (track_key, track_release_digest);

ALTER TABLE "private"."worker_release_registrations"
  ADD CONSTRAINT "worker_release_registrations_pkey" PRIMARY KEY (worker_host_id, release_digest);

ALTER TABLE "private"."range_historical_registrations"
  ADD CONSTRAINT "range_historical_registration_worker_host_id_release_diges_fkey" FOREIGN KEY (worker_host_id, release_digest)
    REFERENCES private.worker_release_registrations(worker_host_id, release_digest) ON DELETE CASCADE;

CREATE INDEX range_filesystem_revisions_idx ON private.range_manifests USING btree (track_key, source_revision)
  WHERE (source_revision = (image_digest)::text);

CREATE INDEX range_manifest_versions_idx ON private.range_manifests USING btree (track_key, private.range_hash((private.range_versions(task, (image_digest)::text))::text));

CREATE INDEX task_generation_artifacts_digest_idx ON private.task_generation_artifacts USING btree (artifact_digest);

CREATE INDEX worker_release_registrations_digest_idx ON private.worker_release_registrations USING btree (release_digest);
