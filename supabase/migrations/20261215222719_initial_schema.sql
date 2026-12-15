SET local check_function_bodies = off;

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON SEQUENCES FROM "anon";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON SEQUENCES FROM "authenticated";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON SEQUENCES FROM "service_role";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "anon";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "authenticated";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "service_role";

CREATE EXTENSION "pg_cron";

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

CREATE TABLE "private"."external_offering_access" (
  "offering_id"       uuid NOT NULL,
  "profile_id"        uuid NOT NULL,
  "access_request_id" uuid NOT NULL,
  CONSTRAINT "external_offering_access_pkey" PRIMARY KEY (offering_id, profile_id)
);

ALTER TABLE "private"."external_offering_access"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."external_offering_access"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."external_platform_webhook_events" ();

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

CREATE TABLE "private"."offering_access_requests" (
  "id"                   uuid NOT NULL DEFAULT gen_random_uuid(),
  "offering_id"          uuid NOT NULL,
  "requester_profile_id" uuid NOT NULL,
  CONSTRAINT "offering_access_requests_id_offering_profile_unique" UNIQUE (id, offering_id, requester_profile_id),
  CONSTRAINT "offering_access_requests_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."offering_access_requests"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."offering_access_requests"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."offering_access_settings" (
  "offering_id" uuid NOT NULL,
  CONSTRAINT "offering_access_settings_pkey" PRIMARY KEY (offering_id)
);

ALTER TABLE "private"."offering_access_settings"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."offering_access_settings"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."offering_announcements" (
  "id"               uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "offering_id"      uuid                     NOT NULL,
  "announcement_key" text                     NOT NULL,
  "title"            text                     NOT NULL,
  "published_at"     timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "created_at"       timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "offering_announcements_key_check" CHECK ((announcement_key ~ '^[a-z][a-z0-9-]{2,127}$'::text)),
  CONSTRAINT "offering_announcements_offering_key_unique" UNIQUE (offering_id, announcement_key),
  CONSTRAINT "offering_announcements_pkey" PRIMARY KEY (id),
  CONSTRAINT "offering_announcements_title_check"
    CHECK (((title = btrim(title)) AND ((char_length(title) >= 1) AND (char_length(title) <= 240)) AND (title !~ '[[:cntrl:]]'::text)))
);

ALTER TABLE "private"."offering_announcements"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."offering_announcements"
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

CREATE TABLE "private"."offering_repository_provisioning" (
  "offering_id" uuid NOT NULL,
  "profile_id"  uuid NOT NULL,
  CONSTRAINT "offering_repository_provisioning_pkey" PRIMARY KEY (offering_id, profile_id)
);

ALTER TABLE "private"."offering_repository_provisioning"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."offering_repository_provisioning"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."offering_roster_allowlist" (
  "id"          uuid NOT NULL DEFAULT gen_random_uuid(),
  "offering_id" uuid NOT NULL,
  CONSTRAINT "offering_roster_allowlist_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."offering_roster_allowlist"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."offering_roster_allowlist"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."participant_activity_events" (
  "event_id"              bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  "profile_id"            uuid   NOT NULL,
  "task_id"               uuid,
  "offering_id"           uuid   NOT NULL,
  "generation_id"         uuid,
  "repository_profile_id" uuid,
  CONSTRAINT "participant_activity_events_generation_key" UNIQUE (generation_id),
  CONSTRAINT "participant_activity_events_pkey" PRIMARY KEY (event_id),
  CONSTRAINT "participant_activity_events_profile_event_key" UNIQUE (profile_id, event_id)
);

ALTER TABLE "private"."participant_activity_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."participant_activity_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."participant_activity_inbox_states" (
  "profile_id"               uuid                     NOT NULL,
  "cleared_through_event_id" bigint                   NOT NULL,
  "created_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "participant_activity_inbox_states_pkey" PRIMARY KEY (profile_id)
);

ALTER TABLE "private"."participant_activity_inbox_states"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."participant_activity_inbox_states"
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

CREATE TABLE "private"."track_external_email_domains" ();

ALTER TABLE "private"."track_external_email_domains"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."track_external_email_domains"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."track_external_groups" ();

ALTER TABLE "private"."track_external_groups"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."track_external_groups"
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

CREATE DOMAIN "private"."external_provider_group_handle" AS text CONSTRAINT "external_provider_group_handle_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255))));

CREATE DOMAIN "private"."external_provider_issuer" AS text CONSTRAINT "external_provider_issuer_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:space:]]'::text)));

CREATE DOMAIN "private"."external_provider_kind" AS text CONSTRAINT "external_provider_kind_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{0,63}$'::text)));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "provider_kind" private.external_provider_kind NOT NULL;

CREATE DOMAIN "private"."external_provider_opaque_id" AS text CONSTRAINT "external_provider_opaque_id_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255))));

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "external_group_id" private.external_provider_opaque_id;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "external_group_handle" private.external_provider_group_handle;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "external_user_id" private.external_provider_opaque_id;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "external_user_handle" text;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "external_invitation_id" private.external_provider_opaque_id;

CREATE DOMAIN "private"."external_webhook_action" AS text CONSTRAINT "external_webhook_action_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 100))));

CREATE DOMAIN "private"."external_webhook_delivery_id" AS text CONSTRAINT "external_webhook_delivery_id_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "delivery_id" private.external_webhook_delivery_id NOT NULL;

CREATE DOMAIN "private"."external_webhook_event_name" AS text CONSTRAINT "external_webhook_event_name_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 100)) AND (VALUE ~ '^[A-Za-z0-9_.-]+$'::text)));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "event_name" private.external_webhook_event_name NOT NULL;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "action" private.external_webhook_action;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "payload" jsonb NOT NULL;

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

CREATE DOMAIN "private"."repository_template_name" AS text CONSTRAINT "repository_template_name_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 100)) AND (VALUE !~ '[[:space:]]'::text)));

CREATE DOMAIN "private"."repository_template_owner" AS text CONSTRAINT "repository_template_owner_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:space:]]'::text)));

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

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "access_request_id" uuid NOT NULL;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "external_group_id" private.external_provider_opaque_id NOT NULL;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "external_group_handle" private.external_provider_group_handle NOT NULL;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "repository_template_owner" private.repository_template_owner NOT NULL;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "repository_template_name" private.repository_template_name NOT NULL;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "repository_name" text;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "external_repository_id" private.external_provider_opaque_id;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "external_repository_url" text;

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

ALTER TABLE "private"."track_external_email_domains"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."track_external_email_domains"
  ADD COLUMN "domain_suffix" text NOT NULL;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "track_key" private.track_key NOT NULL;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "provider_kind" private.external_provider_kind NOT NULL;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "provider_issuer" private.external_provider_issuer NOT NULL;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "external_group_id" private.external_provider_opaque_id NOT NULL;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "external_group_handle" private.external_provider_group_handle NOT NULL;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "repository_template_owner" private.repository_template_owner NOT NULL;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "repository_template_name" private.repository_template_name NOT NULL;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "email_domain_enforced" boolean NOT NULL DEFAULT true;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "invitation_retention_days" integer NOT NULL DEFAULT 7;

ALTER TABLE "private"."track_external_groups"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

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

CREATE TYPE "private"."external_invitation_method" AS ENUM (
  'email',
  'external_user_id'
);

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "invitation_method" private.external_invitation_method NOT NULL DEFAULT 'external_user_id'::private.external_invitation_method;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "invitation_target" private.normalized_identifier_value;

CREATE TYPE "private"."external_offering_access_state" AS ENUM (
  'not_started',
  'invitation_pending',
  'sso_required',
  'active',
  'failed',
  'revoked'
);

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "state" private.external_offering_access_state NOT NULL DEFAULT 'not_started'::private.external_offering_access_state;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "invited_at" timestamp WITH time zone;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "accepted_at" timestamp WITH time zone;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "last_checked_at" timestamp WITH time zone;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "failure_code" text;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "consecutive_membership_absences" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."external_offering_access"
  ADD COLUMN "work_message_id" private.queue_message_id;

CREATE TYPE "private"."external_platform_webhook_state" AS ENUM (
  'queued',
  'processing',
  'processed',
  'blocked'
);

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "state" private.external_platform_webhook_state NOT NULL DEFAULT 'queued'::private.external_platform_webhook_state;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "attempt_count" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "lease_token" uuid;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "work_message_id" private.queue_message_id;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "work_receipt" private.positive_integer;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "processed_at" timestamp WITH time zone;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "last_error" text;

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."external_platform_webhook_events"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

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

CREATE TYPE "private"."offering_access_authorization_status" AS ENUM (
  'preauthorized',
  'not_preauthorized',
  'unverified'
);

CREATE TYPE "private"."offering_access_decision_source" AS ENUM (
  'owner',
  'allowlist'
);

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

ALTER TABLE "private"."offering_access_requests"
  ADD COLUMN "requested_role" private.offering_membership_role NOT NULL DEFAULT 'participant'::private.offering_membership_role;

ALTER TABLE "private"."offering_access_requests"
  ADD COLUMN "reason" private.reason_text;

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

ALTER TABLE "public"."offering_memberships"
  ADD COLUMN "created_from_access_request_id" uuid;

CREATE TYPE "private"."offering_membership_verification" AS ENUM (
  'external_membership',
  'approval_only'
);

CREATE TYPE "private"."offering_roster_allowlist_status" AS ENUM (
  'active',
  'revoked'
);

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

CREATE TYPE "private"."participant_activity_kind" AS ENUM (
  'artifact_ready',
  'instance_ready',
  'repository_ready',
  'offering_access_granted',
  'task_completed'
);

ALTER TABLE "private"."participant_activity_events"
  ADD COLUMN "event_kind" private.participant_activity_kind NOT NULL;

ALTER TABLE "private"."participant_activity_events"
  ADD COLUMN "occurred_at" timestamp WITH time zone NOT NULL;

ALTER TABLE "private"."participant_activity_events"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."participant_activity_events"
  ADD COLUMN "offering_membership_event_id" bigint;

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

CREATE DOMAIN "private"."offering_roster_identifier_kind" AS private.profile_identifier_kind CONSTRAINT "offering_roster_identifier_kind_check"
  CHECK
    ((VALUE = ANY (ARRAY['email'::private.profile_identifier_kind, 'external_user_id'::private.profile_identifier_kind, 'student_identifier'::private.profile_identifier_kind])));

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "identifier_kind" private.offering_roster_identifier_kind NOT NULL;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "identifier_issuer" private.external_provider_issuer NOT NULL;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "identifier_scheme_version" private.positive_integer NOT NULL;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "normalized_identifier_value" private.normalized_identifier_value NOT NULL;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "role" private.offering_membership_role NOT NULL DEFAULT 'participant'::private.offering_membership_role;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "source" text NOT NULL;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "status" private.offering_roster_allowlist_status NOT NULL DEFAULT 'active'::private.offering_roster_allowlist_status;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "imported_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "imported_by" uuid;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD COLUMN "revoked_at" timestamp WITH time zone;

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

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "state" private.repository_provisioning_state NOT NULL DEFAULT 'queued'::private.repository_provisioning_state;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "attempt_count" private.nonnegative_integer NOT NULL DEFAULT 0;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "lease_token" uuid;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "work_message_id" private.queue_message_id;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "work_receipt" private.positive_integer;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "last_error" text;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "created_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."offering_repository_provisioning"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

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

CREATE TYPE "public"."offering_access_request_status" AS ENUM (
  'pending',
  'approved',
  'rejected',
  'cancelled'
);

ALTER TABLE "private"."offering_access_requests"
  ADD COLUMN "status" public.offering_access_request_status NOT NULL DEFAULT 'pending'::public.offering_access_request_status;

ALTER TABLE "private"."offering_access_requests"
  ADD COLUMN "decision_source" private.offering_access_decision_source NOT NULL DEFAULT 'owner'::private.offering_access_decision_source;

ALTER TABLE "private"."offering_access_requests"
  ADD COLUMN "requested_at" timestamp WITH time zone NOT NULL DEFAULT clock_timestamp();

ALTER TABLE "private"."offering_access_requests"
  ADD COLUMN "decided_at" timestamp WITH time zone;

ALTER TABLE "private"."offering_access_requests"
  ADD COLUMN "decided_by" uuid;

ALTER TABLE "private"."offering_access_requests"
  ADD COLUMN "decision_reason" private.reason_text;

CREATE TYPE "public"."offering_access_state" AS ENUM (
  'requestable',
  'enrollment_closed',
  'pending',
  'awaiting_external_access',
  'active',
  'suspended',
  'revoked'
);

CREATE TYPE "public"."offering_enrollment_mode" AS ENUM (
  'approval_required',
  'allowlist_auto',
  'closed'
);

ALTER TABLE "private"."offering_access_settings"
  ADD COLUMN "enrollment_mode" public.offering_enrollment_mode NOT NULL DEFAULT 'approval_required'::public.offering_enrollment_mode;

ALTER TABLE "private"."offering_access_settings"
  ADD COLUMN "membership_verification" private.offering_membership_verification NOT NULL DEFAULT 'external_membership'::private.offering_membership_verification;

CREATE TYPE "public"."offering_roster_identifier_kind" AS ENUM (
  'email',
  'external_user_id',
  'student_identifier'
);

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

CREATE OR REPLACE FUNCTION private.activate_offering_membership_from_request (
  p_access_request_id uuid,
  p_reason            text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_request private.offering_access_requests%rowtype;
  v_previous public.offering_memberships%rowtype;
begin
  if p_access_request_id is null then
    raise null_value_not_allowed using message = 'access_request_id_required';
  end if;

  if p_reason is null or p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000 then
    raise invalid_parameter_value using message = 'invalid_offering_membership_reason';
  end if;

  perform 1
  from public.offerings as offering
  join private.offering_access_requests as request_row
    on request_row.offering_id = offering.id
  where request_row.id = p_access_request_id
  for no key update of offering;

  select request_row.*
  into v_request
  from private.offering_access_requests as request_row
  where request_row.id = p_access_request_id
  for update;

  if not found then
    raise no_data_found using message = 'access_request_not_found';
  end if;

  if v_request.status <> 'approved' then
    raise object_not_in_prerequisite_state using message = 'offering_access_not_approved';
  end if;

  if v_request.requested_role <> 'participant' then
    raise invalid_parameter_value using message = 'requested_role_not_supported';
  end if;

  select * into v_previous from public.offering_memberships
  where offering_id = v_request.offering_id and profile_id = v_request.requester_profile_id for update;

  insert into public.offering_memberships (
    offering_id, profile_id, role, status, created_from_access_request_id
  ) values (
    v_request.offering_id, v_request.requester_profile_id, 'participant', 'active', v_request.id
  )
  on conflict (offering_id, profile_id) do update
  set status = 'active', revoked_at = null, suspended_at = null, revocation_source = null,
      created_from_access_request_id = excluded.created_from_access_request_id
  -- Only a NEW approved request can restore a membership, and only one the
  -- external group ended. Replaying an old GitHub confirmation or approving a
  -- request must never undo offering staff's revocation.
  where offering_memberships.status = 'revoked'
    and offering_memberships.revocation_source = 'eligibility_check'
    and offering_memberships.created_from_access_request_id is distinct from excluded.created_from_access_request_id;

  if not found then
    return;
  end if;

  perform private.record_offering_membership_event(
    v_request.offering_id, v_request.requester_profile_id, v_previous.role, v_previous.status,
    coalesce(v_previous.role, 'participant'), 'active', null, p_reason
  );
end
$function$;

ALTER FUNCTION "private"."activate_offering_membership_from_request"(uuid, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.build_offering_repository_name (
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

ALTER FUNCTION "private"."build_offering_repository_name"(text, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.claim_external_invitation (
  p_provider_kind text,
  p_offering_id   uuid DEFAULT NULL::uuid,
  p_profile_id    uuid DEFAULT NULL::uuid
)
  RETURNS TABLE (
    offering_id       uuid,
    profile_id        uuid,
    invitation_method text,
    message_id        bigint,
    receipt           integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_work record; v_access private.external_offering_access%rowtype;
begin
  for i in 1..25 loop
    select * into v_work from private.read_work('offering_invitations', jsonb_strip_nulls(jsonb_build_object(
      'provider_kind', p_provider_kind, 'offering_id', p_offering_id, 'profile_id', p_profile_id)));
    if not found then return; end if;
    -- Match the outcome RPC's queue -> offering -> access lock order.
    perform 1 from public.offerings where id = (v_work.payload->>'offering_id')::uuid for no key update;
    select a.* into v_access from private.external_offering_access a
      join private.offering_access_requests r on r.id = a.access_request_id and r.status = 'approved'
      join public.offerings c on c.id = a.offering_id and c.status = 'published'
      join private.offering_access_settings s on s.offering_id = c.id and s.membership_verification = 'external_membership'
      where a.work_message_id = v_work.message_id
        and a.state in ('not_started', 'failed') and a.external_invitation_id is null
        and not exists (select 1 from public.offering_memberships m where m.offering_id = a.offering_id
          and m.profile_id = a.profile_id and m.status <> 'active'
          and m.created_from_access_request_id = a.access_request_id)
      for update of a;
    if not found then
      perform private.finish_work('offering_invitations', v_work.message_id, v_work.receipt);
      continue;
    end if;
    if v_work.receipt > 8 then
      perform private.record_external_offering_access_status(v_access.offering_id, v_access.profile_id, 'failed', 'invitation_attempts_exhausted');
      perform private.finish_work('offering_invitations', v_work.message_id, v_work.receipt);
      continue;
    end if;
    return query select v_access.offering_id, v_access.profile_id, v_access.invitation_method::text, v_work.message_id, v_work.receipt;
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
        select to_jsonb(result) into v_claim
        from private.claim_task_instance_provision(v_candidate.id, p_process_generation, p_lease_seconds) as result;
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

CREATE OR REPLACE FUNCTION private.claim_offering_repository_provisioning (
  p_limit         integer DEFAULT 25,
  p_offering_id   uuid    DEFAULT NULL::uuid,
  p_profile_id    uuid    DEFAULT NULL::uuid,
  p_provider_kind text    DEFAULT NULL::text
)
  RETURNS TABLE (
    offering_id               uuid,
    profile_id                uuid,
    access_request_id         uuid,
    offering_key              private.offering_key,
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
  v_job private.offering_repository_provisioning%rowtype;
  v_context record;
  v_filter jsonb := jsonb_strip_nulls(jsonb_build_object(
    'offering_id', p_offering_id, 'profile_id', p_profile_id, 'provider_kind', p_provider_kind));
begin
  if p_limit is null or p_limit < 1 or p_limit > 100 then
    raise invalid_parameter_value using message = 'invalid_repository_claim_limit';
  end if;

  for i in 1..p_limit loop
    select * into v_work from private.read_work('offering_repositories', v_filter);
    if not found then return; end if;
    select r.* into v_job from private.offering_repository_provisioning r
    where r.work_message_id = v_work.message_id for update;
    if not found then
      perform private.finish_work('offering_repositories', v_work.message_id, v_work.receipt);
      continue;
    end if;

    select c.offering_key, c.status as offering_status, s.membership_verification,
      g.provider_kind, g.provider_issuer,
      m.status as membership_status, a.state as access_state,
      a.failure_code, a.last_checked_at,
      case when s.membership_verification = 'external_membership' then a.external_user_id
        else private.unique_active_profile_identifier(v_job.profile_id, 'external_user_id', g.provider_issuer)
      end as user_id,
      case when s.membership_verification = 'external_membership' then a.external_user_handle
        else private.unique_active_profile_identifier(v_job.profile_id, 'external_user_handle', g.provider_issuer)
      end as user_handle
    into v_context
    from public.offerings c
    join private.offering_access_settings s on s.offering_id = c.id
    join private.track_external_groups g on g.track_key = c.track_key
    join private.offering_access_requests r on r.id = v_job.access_request_id and r.status = 'approved'
    join public.offering_memberships m on m.offering_id = c.id and m.profile_id = v_job.profile_id
      and m.created_from_access_request_id = r.id
    left join private.external_offering_access a on a.offering_id = c.id and a.profile_id = v_job.profile_id
      and a.access_request_id = r.id
      and a.external_group_id = v_job.external_group_id
      and a.external_group_handle = v_job.external_group_handle
    where c.id = v_job.offering_id;

    if not found or v_context.membership_status <> 'active' or v_context.offering_status <> 'published'
      or (v_context.membership_verification = 'external_membership' and v_context.access_state = 'revoked')
      or v_job.attempt_count >= 8
      or v_job.state in ('ready', 'blocked') then
      if v_job.state not in ('ready', 'blocked') then
        update private.offering_repository_provisioning r
        set state = 'blocked', last_error = 'repository_access_or_attempts_exhausted', lease_token = null
        where r.offering_id = v_job.offering_id and r.profile_id = v_job.profile_id;
      end if;
      perform private.finish_work('offering_repositories', v_work.message_id, v_work.receipt);
      continue;
    end if;
    if v_context.user_id is null or v_context.user_handle is null
      or (v_context.membership_verification = 'external_membership' and
        (v_context.access_state is distinct from 'active' or v_context.failure_code is not null
         or v_context.last_checked_at is null
         or v_context.last_checked_at < clock_timestamp() - interval '5 minutes')) then
      -- Waiting for identity/reconciliation is not a provisioning attempt.
      perform private.finish_work('offering_repositories', v_work.message_id, v_work.receipt, 30);
      continue;
    end if;

    update private.offering_repository_provisioning r
    set state = 'provisioning', lease_token = gen_random_uuid(), work_receipt = v_work.receipt,
      attempt_count = r.attempt_count + 1, last_error = null,
      repository_name = coalesce(
        r.repository_name,
        private.build_offering_repository_name(v_context.offering_key, v_context.user_handle)
      )
    where r.offering_id = v_job.offering_id and r.profile_id = v_job.profile_id
    returning r.* into v_job;

    return query select v_job.offering_id, v_job.profile_id, v_job.access_request_id,
      v_context.offering_key, v_context.provider_kind::text, v_context.provider_issuer,
      v_job.external_group_id, v_job.external_group_handle,
      v_job.repository_template_owner, v_job.repository_template_name,
      v_job.repository_name, v_job.external_repository_id, v_job.external_repository_url,
      v_context.user_handle, v_context.user_id::private.external_provider_opaque_id,
      v_job.lease_token, v_job.attempt_count;
  end loop;
end
$function$;

ALTER FUNCTION "private"."claim_offering_repository_provisioning"(integer, uuid, uuid, text) OWNER TO "ainigma_function_owner";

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
  if exists (select from private.managed_participants m where m.profile_id = v_generation.profile_id)
    and not private.worker_route_ready(v_worker_host_id)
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
  v_expires_at := least(v_now + pg_catalog.make_interval(secs => v_capacity.max_lifetime_seconds),
    v_now + pg_catalog.make_interval(secs => v_capacity.max_absolute_lifetime_seconds), v_deadline);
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

CREATE OR REPLACE FUNCTION private.complete_external_invitation (
  p_offering_id   uuid,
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
declare v_access private.external_offering_access%rowtype; v_group record;
begin
  if not private.lock_work('offering_invitations', p_message_id, p_receipt) then return; end if;
  perform 1 from public.offerings where id = p_offering_id for no key update;
  select * into v_access from private.external_offering_access
    where offering_id = p_offering_id and profile_id = p_profile_id for update;
  if not found or v_access.work_message_id is distinct from p_message_id
    or not private.lock_work('offering_invitations', p_message_id, p_receipt) then return; end if;
  if v_access.state in ('active', 'revoked') or exists (
    select 1 from public.offering_memberships where offering_id = p_offering_id and profile_id = p_profile_id and status <> 'active'
      and created_from_access_request_id = v_access.access_request_id
  ) then
    perform private.finish_work('offering_invitations', p_message_id, p_receipt);
    return;
  end if;
  select g.* into strict v_group from public.offerings c
    join private.track_external_groups g on g.track_key = c.track_key where c.id = p_offering_id;
  if p_error is not null then
    perform private.record_external_offering_access_status(p_offering_id, p_profile_id, 'failed', p_error);
  elsif p_member_login is not null then
    perform private.confirm_external_offering_access(p_offering_id, p_profile_id, v_group.external_group_id,
      v_group.external_group_handle, v_access.external_invitation_id, v_access.external_user_id, p_member_login);
  else
    perform private.record_external_offering_access_invitation(p_offering_id, p_profile_id, v_access.invitation_method,
      case when v_access.invitation_method = 'external_user_id' then v_access.external_user_id else v_access.invitation_target end,
      p_invitation_id);
  end if;
  perform private.finish_work('offering_invitations', p_message_id, p_receipt,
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

CREATE OR REPLACE FUNCTION private.complete_offering_repository_provisioning (
  p_offering_id             uuid,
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
  v_repository private.offering_repository_provisioning%rowtype;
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
  perform private.lock_work('offering_repositories', r.work_message_id, r.work_receipt)
  from private.offering_repository_provisioning r
  where r.offering_id = p_offering_id and r.profile_id = p_profile_id;

  select repository.*
  into v_repository
  from private.offering_repository_provisioning as repository
  where repository.offering_id = p_offering_id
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
    or not private.lock_work('offering_repositories', v_repository.work_message_id, v_repository.work_receipt)
  then
    raise object_not_in_prerequisite_state using message = 'repository_lease_invalid';
  end if;

  if v_repository.repository_name is distinct from p_repository_name then
    raise object_not_in_prerequisite_state using message = 'repository_name_mismatch';
  end if;

  -- A local revocation after claim must not publish a successful result.
  if private.repository_provisioning_identity(p_offering_id, p_profile_id, p_lease_token) is null then
    raise object_not_in_prerequisite_state using message = 'offering_membership_revoked';
  end if;
  perform private.finish_work('offering_repositories', v_repository.work_message_id, v_repository.work_receipt);
  update private.offering_repository_provisioning
  set state = 'ready',
      external_repository_id = p_external_repository_id,
      external_repository_url = p_external_repository_url,
      lease_token = null,
      last_error = null,
      updated_at = clock_timestamp()
  where offering_id = p_offering_id and profile_id = p_profile_id;
end
$function$;

ALTER FUNCTION "private"."complete_offering_repository_provisioning"(uuid, uuid, uuid, text, text, text) OWNER TO "ainigma_function_owner";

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
  v_external_group private.track_external_groups%rowtype;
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

  select external_group.*
  into strict v_external_group
  from private.track_external_groups as external_group
  where external_group.track_key = p_track_key;

  if v_external_group.provider_kind <> 'github'
    or v_external_group.provider_issuer <> 'https://api.github.com'
    or v_external_group.external_group_id <> p_external_group_id
    or v_external_group.external_group_handle <> p_external_group_handle
    or v_external_group.repository_template_owner <> p_repository_template_owner
    or v_external_group.repository_template_name <> p_repository_template_name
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

ALTER FUNCTION "private"."configure_github_track"(text, text, text, text, text, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.confirm_external_offering_access (
  p_offering_id            uuid,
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
  v_access private.external_offering_access%rowtype;
  v_request private.offering_access_requests%rowtype;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_provider_issuer text;
  v_membership_verification private.offering_membership_verification;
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
         settings.membership_verification
  into v_expected_external_group_id,
       v_expected_external_group_handle,
       v_provider_issuer,
       v_membership_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.id = p_offering_id
    and offering.status = 'published'
  for no key update of offering;

  if not found then
    raise object_not_in_prerequisite_state using message = 'offering_not_reconcilable';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise object_not_in_prerequisite_state using message = 'external_access_not_required';
  end if;

  select access_row.* into v_access
  from private.external_offering_access as access_row
  where access_row.offering_id = p_offering_id and access_row.profile_id = p_profile_id
  for update;

  if not found then raise no_data_found using message = 'external_access_not_started'; end if;

  if v_access.state = 'revoked' then return; end if;

  select request_row.* into v_request
  from private.offering_access_requests as request_row
  where request_row.id = v_access.access_request_id and request_row.status = 'approved';
  if not found then raise object_not_in_prerequisite_state using message = 'offering_access_not_approved'; end if;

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
      update private.external_offering_access
      set state = 'failed',
          last_checked_at = clock_timestamp(),
          failure_code = 'external_identity_conflict'
      where offering_id = p_offering_id and profile_id = p_profile_id;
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

  update private.external_offering_access
  set external_group_id = p_external_group_id,
      external_group_handle = v_expected_external_group_handle,
      external_user_id = p_external_user_id,
      external_user_handle = p_external_user_handle,
      state = 'active',
      accepted_at = coalesce(accepted_at, clock_timestamp()),
      last_checked_at = clock_timestamp(),
      failure_code = null,
      consecutive_membership_absences = 0
  where offering_id = p_offering_id and profile_id = p_profile_id;

  perform private.activate_offering_membership_from_request(
    v_request.id,
    case when p_external_invitation_id is null
      then 'Existing platform organization membership confirmed'
      else 'Platform organization invitation and membership confirmed'
    end
  );

end
$function$;

ALTER FUNCTION "private"."confirm_external_offering_access"(uuid, uuid, text, text, text, text, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.create_offering_access_settings()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  insert into private.offering_access_settings (offering_id) values (new.id);
  return null;
end
$function$;

ALTER FUNCTION "private"."create_offering_access_settings"() OWNER TO "ainigma_function_owner";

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
  join private.offering_access_settings as settings on settings.offering_id = offering.id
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
      settings.membership_verification = 'approval_only'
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

ALTER FUNCTION "private"."enqueue_offering_repository_provisioning"(uuid, uuid) OWNER TO "ainigma_function_owner";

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
    case when v_host.worker_kind = 'artifact_builder' then release.track_release_digest end,
    case when v_host.worker_kind = 'instance_worker' then image.image_ref end,
    case when v_host.worker_kind = 'instance_worker' then image.image_digest end,
    task.track_key::text
  from private.task_generations as generation
  join private.tasks as task on task.id = generation.task_id
  join private.task_versions as version on version.id = generation.task_version_id
  join private.track_releases as release on release.id = generation.track_release_id
  left join private.task_instance_images as image on image.generation_id = generation.generation_id
  where generation.generation_id = v_operation.generation_id
    and generation.slot = 'pending' and generation.status = 'pending'
    and (v_host.worker_kind <> 'artifact_builder'
      or (private.worker_builds_release(v_host.worker_host_id, generation.track_release_id)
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

CREATE OR REPLACE FUNCTION private.offering_access_state (
  p_offering_id uuid,
  p_profile_id  uuid
)
  RETURNS public.offering_access_state
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering public.offerings%rowtype;
  v_settings private.offering_access_settings%rowtype;
  v_membership public.offering_memberships%rowtype;
  v_request private.offering_access_requests%rowtype;
begin
  select offering.* into strict v_offering from public.offerings as offering where offering.id = p_offering_id;
  select settings.* into strict v_settings
  from private.offering_access_settings as settings where settings.offering_id = p_offering_id;

  select membership.* into v_membership
  from public.offering_memberships as membership
  where membership.offering_id = p_offering_id and membership.profile_id = p_profile_id;

  if v_membership.status = 'active' then
    return 'active'::public.offering_access_state;
  elsif v_membership.status = 'suspended' then
    return 'suspended'::public.offering_access_state;
  elsif v_membership.revocation_source = 'staff' then
    return 'revoked'::public.offering_access_state;
  end if;

  select request_row.* into v_request
  from private.offering_access_requests as request_row
  where request_row.offering_id = p_offering_id and request_row.requester_profile_id = p_profile_id
  order by request_row.requested_at desc
  limit 1;

  if v_request.status = 'pending' then
    return 'pending'::public.offering_access_state;
  end if;

  -- An approved request waits for the external group until that membership
  -- lapses or the invitation expires; then the participant may ask again.
  if v_request.status = 'approved'
    and v_settings.membership_verification = 'external_membership'
    and v_membership.status is distinct from 'revoked'
    and not exists (
      select 1 from private.external_offering_access as access_row
      where access_row.offering_id = p_offering_id and access_row.profile_id = p_profile_id
        and (access_row.state = 'revoked' or access_row.failure_code = 'invitation_expired')
    )
  then
    return 'awaiting_external_access'::public.offering_access_state;
  end if;

  if v_offering.status <> 'published' or v_settings.enrollment_mode = 'closed' then
    return 'enrollment_closed'::public.offering_access_state;
  end if;
  return 'requestable'::public.offering_access_state;
end
$function$;

ALTER FUNCTION "private"."offering_access_state"(uuid, uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.provision_teaching_offering (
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
  v_existing_verification private.offering_membership_verification;
  v_offering_id uuid;
begin
  if p_membership_verification is null then
    raise sqlstate 'PT400' using message = 'membership_verification_required';
  end if;

  -- Core provisioning takes the same lock, so no other attempt can create the
  -- offering between this read and the call below.
  perform private.lock_offering_key(p_track_key, p_offering_key);

  select settings.membership_verification
  into v_existing_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  where offering.track_key = p_track_key
    and offering.offering_key = p_offering_key;

  v_offering_id := private.provision_live_offering(
    p_offering_key => p_offering_key,
    p_track_key => p_track_key,
    p_code => p_code,
    p_owner_auth_user_id => p_owner_auth_user_id,
    p_starts_at => p_starts_at,
    p_ends_at => p_ends_at,
    p_external_url => p_external_url,
    p_status => p_status
  );

  if v_existing_verification is null then
    update private.offering_access_settings
    set membership_verification = p_membership_verification
    where offering_id = v_offering_id;
  elsif v_existing_verification <> p_membership_verification then
    raise sqlstate 'PT409' using message = 'offering_membership_verification_conflict';
  end if;

  return v_offering_id;
end
$function$;

ALTER FUNCTION "private"."provision_teaching_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
  WITH time zone, text, private.offering_membership_verification, private.offering_status) OWNER TO "ainigma_function_owner";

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
  if p_task_id is null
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
      task_id, revision, enabled, max_concurrent_sessions,
      refill_tokens, refill_period_seconds, bucket_capacity, rolling_hour_limit,
      session_duration_seconds, idle_timeout_seconds, max_input_bytes, max_output_bytes,
      cooldown_initial_seconds, cooldown_second_seconds, cooldown_max_seconds,
      strike_decay_seconds
    ) values (
      p_task_id, v_revision, v_enabled, v_max_concurrent,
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
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string","ingress_policy":"object"}'))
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
    v_mapping := v_mapping || jsonb_build_object('task_key', v_item->>'task_key',
      'task_version', v_item->>'task_version');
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
  v_existing_version_id uuid;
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
    if v_item->>'task_key' is null or v_item->>'task_version' is null then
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
      task_key
    )
    values (
      p_track_release_id,
      v_track_key,
      v_definition_id,
      v_version_id,
      v_task_key
    )
    on conflict (track_release_id, task_key) do nothing
    returning task_version_id into v_existing_version_id;

    if v_existing_version_id is null then
      select release_task.task_version_id
      into strict v_existing_version_id
      from private.track_release_tasks as release_task
      where release_task.track_release_id = p_track_release_id
        and release_task.task_key = v_task_key;

      if v_existing_version_id <> v_version_id then
        raise sqlstate 'PT409' using message = 'release_task_mapping_conflict';
      end if;
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return v_inserted;
end
$function$;

ALTER FUNCTION "private"."publish_track_release_tasks"(uuid, jsonb) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.record_completed_task_activity()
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
  from private.task_stage_scores(new.profile_id, new.offering_id, new.task_id) as score;

  if v_required_total = 0 or v_required_completed <> v_required_total then
    return new;
  end if;

  insert into private.participant_activity_events (
    profile_id, task_id, offering_id, event_kind, occurred_at
  ) values (
    new.profile_id, new.task_id, new.offering_id,
    'task_completed', clock_timestamp()
  )
  on conflict (profile_id, task_id)
    where event_kind = 'task_completed' do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_participant_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_completed_task_activity"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_external_offering_access_check_failure (
  p_offering_id  uuid,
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

  update private.external_offering_access as access_row
  set last_checked_at = clock_timestamp(),
      failure_code = v_failure_code
  from private.offering_access_requests as request_row,
       public.offerings as offering
  where access_row.offering_id = p_offering_id
    and access_row.profile_id = p_profile_id
    and request_row.id = access_row.access_request_id
    and request_row.offering_id = access_row.offering_id
    and request_row.requester_profile_id = access_row.profile_id
    and request_row.status = 'approved'
    and offering.id = access_row.offering_id
    and offering.status = 'published'
    and access_row.state <> 'revoked';

  if not found then
    raise no_data_found using message = 'external_access_not_reconcilable';
  end if;
end
$function$;

ALTER FUNCTION "private"."record_external_offering_access_check_failure"(uuid, uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_external_offering_access_invitation (
  p_offering_id            uuid,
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
  v_access private.external_offering_access%rowtype;
  v_expected_target text;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_email_domain text;
  v_email_domain_enforced boolean;
  v_email_domain_allowed boolean;
  v_membership_verification private.offering_membership_verification;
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
             from private.track_external_email_domains as domain
             where domain.track_key = organization.track_key
               and (v_email_domain = domain.domain_suffix
                 or v_email_domain like '%.' || domain.domain_suffix)
           )
    into v_email_domain_enforced, v_email_domain_allowed
    from public.offerings as offering
    join private.track_external_groups as organization
      on organization.track_key = offering.track_key
    where offering.id = p_offering_id;

    if coalesce(v_email_domain_enforced, true)
      and not coalesce(v_email_domain_allowed, false) then
      raise invalid_parameter_value using message = 'email_domain_not_allowed';
    end if;
  end if;

  select settings.membership_verification
  into v_membership_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  where offering.id = p_offering_id
  for no key update of offering;

  if not found then
    raise no_data_found using message = 'offering_not_found';
  end if;

  if v_membership_verification <> 'external_membership' then
    raise object_not_in_prerequisite_state using message = 'external_access_not_required';
  end if;

  select access_row.*
  into v_access
  from private.external_offering_access as access_row
  where access_row.offering_id = p_offering_id
    and access_row.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'external_access_not_started';
  end if;

  perform 1
  from private.offering_access_requests as request_row
  where request_row.id = v_access.access_request_id
    and request_row.offering_id = p_offering_id
    and request_row.requester_profile_id = p_profile_id
    and request_row.status = 'approved';

  if not found then
    raise object_not_in_prerequisite_state using message = 'offering_access_not_approved';
  end if;

  if p_invitation_method <> 'email' then
    v_expected_target := v_access.external_user_id;
    if v_expected_target is null or v_expected_target <> p_invitation_target then
      raise insufficient_privilege using message = 'external_invitation_identity_mismatch';
    end if;
  end if;

  select organization.external_group_id, organization.external_group_handle
  into v_expected_external_group_id, v_expected_external_group_handle
  from public.offerings as offering
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.id = p_offering_id;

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

  update private.external_offering_access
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
  where offering_id = p_offering_id and profile_id = p_profile_id;
end
$function$;

ALTER FUNCTION "private"."record_external_offering_access_invitation"(uuid, uuid, private.external_invitation_method, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_external_offering_access_membership_absence (
  p_offering_id uuid,
  p_profile_id  uuid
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
  from public.offerings as offering
  where offering.id = p_offering_id
    and offering.status = 'published'
  for no key update;

  if not found then
    raise no_data_found using message = 'published_offering_not_found';
  end if;

  update private.external_offering_access as access_row
  set consecutive_membership_absences = access_row.consecutive_membership_absences + 1,
      last_checked_at = clock_timestamp(),
      failure_code = 'external_membership_temporarily_missing'
  from private.offering_access_requests as request_row
  where access_row.offering_id = p_offering_id
    and access_row.profile_id = p_profile_id
    and access_row.state = 'active'
    and request_row.id = access_row.access_request_id
    and request_row.offering_id = access_row.offering_id
    and request_row.requester_profile_id = access_row.profile_id
    and request_row.status = 'approved'
  returning access_row.consecutive_membership_absences into v_absence_count;

  if not found then
    raise no_data_found using message = 'active_external_access_not_reconcilable';
  end if;

  if v_absence_count < 3 then
    return false;
  end if;

  perform private.record_external_offering_access_status(
    p_offering_id,
    p_profile_id,
    'revoked',
    null
  );
  return true;
end
$function$;

ALTER FUNCTION "private"."record_external_offering_access_membership_absence"(uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_external_offering_access_status (
  p_offering_id  uuid,
  p_profile_id   uuid,
  p_state        private.external_offering_access_state,
  p_failure_code text                                   DEFAULT NULL::text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_access private.external_offering_access%rowtype;
  v_request private.offering_access_requests%rowtype;
  v_expected_external_group_id text;
  v_expected_external_group_handle text;
  v_failure_code text := nullif(btrim(p_failure_code), '');
  v_revoked_role private.offering_membership_role;
begin
  if p_state not in ('invitation_pending', 'sso_required', 'failed', 'revoked') then
    raise invalid_parameter_value using message = 'invalid_external_offering_access_state';
  end if;

  if p_state = 'failed' and v_failure_code is null then
    raise invalid_parameter_value using message = 'external_access_failure_code_required';
  end if;

  perform 1
  from public.offerings as offering
  where offering.id = p_offering_id
  for no key update;

  if not found then
    raise no_data_found using message = 'offering_not_found';
  end if;

  select access_row.*
  into v_access
  from private.external_offering_access as access_row
  where access_row.offering_id = p_offering_id
    and access_row.profile_id = p_profile_id
  for update;

  if not found then
    raise no_data_found using message = 'external_access_not_started';
  end if;

  select request_row.*
  into v_request
  from private.offering_access_requests as request_row
  where request_row.id = v_access.access_request_id
    and request_row.offering_id = p_offering_id
    and request_row.requester_profile_id = p_profile_id
    and request_row.status = 'approved';

  if not found then
    raise object_not_in_prerequisite_state using message = 'offering_access_not_approved';
  end if;

  select organization.external_group_id, organization.external_group_handle
  into v_expected_external_group_id, v_expected_external_group_handle
  from public.offerings as offering
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.id = p_offering_id;

  if not found then
    raise no_data_found using message = 'external_group_not_configured';
  end if;

  if v_access.state = 'active' and p_state <> 'revoked' then
    raise object_not_in_prerequisite_state using message = 'active_external_access_requires_confirmation';
  end if;

  if v_access.state = p_state and v_access.failure_code is not distinct from v_failure_code then
    update private.external_offering_access
    set last_checked_at = clock_timestamp()
    where offering_id = p_offering_id and profile_id = p_profile_id;
    return;
  end if;

  update private.external_offering_access
  set external_group_id = v_expected_external_group_id,
      external_group_handle = v_expected_external_group_handle,
      state = p_state,
      invited_at = case
        when p_state in ('invitation_pending', 'sso_required') then coalesce(invited_at, clock_timestamp())
        else invited_at
      end,
      last_checked_at = clock_timestamp(),
      failure_code = v_failure_code
  where offering_id = p_offering_id and profile_id = p_profile_id;

  -- Each revocation is recorded exactly when it happens, so a participant who
  -- returns and lapses again gets a second event.
  if p_state = 'revoked' then
    update public.offering_memberships
    set status = 'revoked',
        revoked_at = clock_timestamp(),
        suspended_at = null,
        revocation_source = 'eligibility_check'
    where offering_id = p_offering_id
      and profile_id = p_profile_id
      and created_from_access_request_id = v_request.id
      and status = 'active'
    returning role into v_revoked_role;

    if found then
      perform private.record_offering_membership_event(
        p_offering_id, p_profile_id, v_revoked_role, 'active', v_revoked_role, 'revoked', null,
        'External provider group membership no longer active'
      );
    end if;
  end if;
end
$function$;

ALTER FUNCTION "private"."record_external_offering_access_status"(uuid, uuid, private.external_offering_access_state, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_offering_access_granted_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
begin
  insert into private.participant_activity_events (
    profile_id,
    offering_id,
    event_kind,
    occurred_at,
    offering_membership_event_id
  )
  values (
    new.profile_id,
    new.offering_id,
    'offering_access_granted',
    new.created_at,
    new.id
  )
  on conflict on constraint participant_activity_events_offering_membership_event_key do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_participant_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_offering_access_granted_activity"() OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.record_offering_repository_provisioning_failure (
  p_offering_id uuid,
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
  v_repository private.offering_repository_provisioning%rowtype;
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
  perform private.lock_work('offering_repositories', r.work_message_id, r.work_receipt)
  from private.offering_repository_provisioning r
  where r.offering_id = p_offering_id and r.profile_id = p_profile_id;

  select repository.*
  into v_repository
  from private.offering_repository_provisioning as repository
  where repository.offering_id = p_offering_id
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
    or not private.lock_work('offering_repositories', v_repository.work_message_id, v_repository.work_receipt)
  then
    raise object_not_in_prerequisite_state using message = 'repository_lease_invalid';
  end if;

  v_retry_after_seconds := least(
    3600,
    30 * (2 ^ least(greatest(v_repository.attempt_count - 1, 0), 7))::integer
  );

  perform private.finish_work('offering_repositories', v_repository.work_message_id, v_repository.work_receipt,
    case when p_retryable and v_repository.attempt_count < 8 then v_retry_after_seconds else null end);
  update private.offering_repository_provisioning
  set state = (
        case
          when p_retryable and v_repository.attempt_count < 8 then 'retry_wait'
          else 'blocked'
        end
      )::private.repository_provisioning_state,
      lease_token = null,
      last_error = p_error_code,
      updated_at = clock_timestamp()
  where offering_id = p_offering_id and profile_id = p_profile_id;
end
$function$;

ALTER FUNCTION "private"."record_offering_repository_provisioning_failure"(uuid, uuid, uuid, text, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_ready_repository_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
begin
  insert into private.participant_activity_events (
    profile_id,
    offering_id,
    repository_profile_id,
    event_kind,
    occurred_at
  )
  values (
    new.profile_id,
    new.offering_id,
    new.profile_id,
    'repository_ready',
    new.updated_at
  )
  on conflict (offering_id, repository_profile_id)
    where repository_profile_id is not null
    do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_participant_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_ready_repository_activity"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.record_ready_task_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
  v_event_kind private.participant_activity_kind;
begin
  v_event_kind := case new.backend
    when 'artifact' then 'artifact_ready'::private.participant_activity_kind
    when 'instance' then 'instance_ready'::private.participant_activity_kind
  end;

  insert into private.participant_activity_events (
    profile_id,
    task_id,
    offering_id,
    generation_id,
    event_kind,
    occurred_at
  )
  values (
    new.profile_id,
    new.task_id,
    new.offering_id,
    new.generation_id,
    v_event_kind,
    new.ready_at
  )
  on conflict on constraint participant_activity_events_generation_key do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.send_participant_activity_broadcast(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_ready_task_activity"() OWNER TO "ainigma_function_owner";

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

    if v_rank > v_policy.max_concurrent_sessions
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

CREATE OR REPLACE FUNCTION private.schedule_external_invitation()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.state = 'not_started' then
    update private.external_offering_access set work_message_id = private.send_work('offering_invitations', jsonb_build_object(
      'offering_id', new.offering_id, 'profile_id', new.profile_id,
      'provider_kind', (select g.provider_kind from public.offerings c
        join private.track_external_groups g on g.track_key = c.track_key
        where c.id = new.offering_id)))
      where offering_id = new.offering_id and profile_id = new.profile_id;
  end if;
  return new;
end
$function$;

ALTER FUNCTION "private"."schedule_external_invitation"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.schedule_offering_repository()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if new.state = 'ready' then return new; end if;
  update private.offering_repository_provisioning set work_message_id = private.send_work('offering_repositories', jsonb_build_object(
    'offering_id', new.offering_id, 'profile_id', new.profile_id,
    'provider_kind', (select provider_kind from private.track_external_groups
                      where track_key = new.track_key)))
    where offering_id = new.offering_id and profile_id = new.profile_id;
  return new;
end
$function$;

ALTER FUNCTION "private"."schedule_offering_repository"() OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.send_participant_activity_broadcast (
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
        raise warning 'best-effort participant activity broadcast failed for event %: %',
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

CREATE OR REPLACE FUNCTION private.start_external_offering_access (
  p_request_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare v_request private.offering_access_requests%rowtype; v_user_id text;
begin
  select * into strict v_request from private.offering_access_requests where id = p_request_id and status = 'approved';
  if v_request.requested_role <> 'participant' then
    raise invalid_parameter_value using message = 'requested_role_not_supported';
  end if;
  select private.unique_active_profile_identifier(v_request.requester_profile_id, 'external_user_id', g.provider_issuer)
    into v_user_id from public.offerings c join private.track_external_groups g
    on g.track_key = c.track_key where c.id = v_request.offering_id;
  if v_user_id is null then raise sqlstate 'PT403' using message = 'external_identity_not_provisioned'; end if;
  insert into private.external_offering_access(offering_id, profile_id, access_request_id, external_user_id)
  values(v_request.offering_id, v_request.requester_profile_id, v_request.id, v_user_id)
  on conflict(offering_id, profile_id) do update set access_request_id = excluded.access_request_id,
    external_user_id = excluded.external_user_id, external_user_handle = null,
    invitation_method = 'external_user_id', invitation_target = null, external_invitation_id = null,
    external_group_id = null, external_group_handle = null, state = 'not_started',
    invited_at = null, accepted_at = null, last_checked_at = null, failure_code = null,
    consecutive_membership_absences = 0
  where external_offering_access.access_request_id <> excluded.access_request_id;
end
$function$;

ALTER FUNCTION "private"."start_external_offering_access"(uuid) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION private.list_external_offering_access_to_reconcile()
  RETURNS TABLE (
    offering_id                    uuid,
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
    state                          private.external_offering_access_state,
    invitation_expired             boolean
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT access_row.offering_id,
     access_row.profile_id,
     access_row.access_request_id,
     offering.offering_key,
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
    FROM (((((private.external_offering_access access_row
      JOIN private.offering_access_requests request_row ON (((request_row.id = access_row.access_request_id) AND (request_row.offering_id = access_row.offering_id) AND (request_row.requester_profile_id = access_row.profile_id))))
      JOIN public.offerings offering ON ((offering.id = access_row.offering_id)))
      JOIN private.offering_access_settings settings ON ((settings.offering_id = offering.id)))
      JOIN private.track_external_groups organization ON (((organization.track_key)::text = (offering.track_key)::text)))
      LEFT JOIN LATERAL ( SELECT private.unique_active_profile_identifier(access_row.profile_id, 'email'::private.profile_identifier_kind, (organization.provider_issuer)::text) AS normalized_value) email ON (true))
   WHERE ((request_row.status = 'approved'::public.offering_access_request_status) AND (offering.status = 'published'::private.offering_status) AND (settings.membership_verification = 'external_membership'::private.offering_membership_verification) AND (access_row.state <> 'revoked'::private.external_offering_access_state) AND (access_row.failure_code IS DISTINCT FROM 'invitation_expired'::text) AND (NOT (EXISTS ( SELECT 1
            FROM public.offering_memberships m
           WHERE ((m.offering_id = access_row.offering_id) AND (m.profile_id = access_row.profile_id) AND (m.status <> 'active'::private.offering_membership_status) AND (m.created_from_access_request_id = access_row.access_request_id))))));
END;

ALTER FUNCTION "private"."list_external_offering_access_to_reconcile"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.repository_provisioning_identity (
  p_offering_id uuid,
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
    FROM (((((private.offering_repository_provisioning j
      JOIN public.offerings c ON (((c.id = j.offering_id) AND (c.status = 'published'::private.offering_status))))
      JOIN private.offering_access_settings s ON ((s.offering_id = c.id)))
      JOIN private.track_external_groups g ON (((g.track_key)::text = (c.track_key)::text)))
      JOIN public.offering_memberships m ON (((m.offering_id = j.offering_id) AND (m.profile_id = j.profile_id) AND (m.status = 'active'::private.offering_membership_status) AND (m.created_from_access_request_id = j.access_request_id))))
      JOIN private.offering_access_requests r ON (((r.id = j.access_request_id) AND (r.status = 'approved'::public.offering_access_request_status))))
   WHERE ((j.offering_id = repository_provisioning_identity.p_offering_id) AND (j.profile_id = repository_provisioning_identity.p_profile_id) AND (j.state = 'provisioning'::private.repository_provisioning_state) AND (j.lease_token = repository_provisioning_identity.p_lease_token) AND private.lock_work('offering_repositories'::text, (j.work_message_id)::bigint, (j.work_receipt)::integer) AND ((s.membership_verification = 'approval_only'::private.offering_membership_verification) OR (EXISTS ( SELECT 1
            FROM private.external_offering_access a
           WHERE ((a.offering_id = j.offering_id) AND (a.profile_id = j.profile_id) AND (a.access_request_id = j.access_request_id) AND (a.state = 'active'::private.external_offering_access_state) AND (a.failure_code IS NULL))))));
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
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'task-contract:' || new.task_definition_id::text, 0
  ));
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

CREATE OR REPLACE FUNCTION public.add_offering_roster_allowlist_entry (
  p_offering_route_key text,
  p_identifier_kind    public.offering_roster_identifier_kind,
  p_identifier_value   text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_offering_id uuid;
  v_provider_issuer private.external_provider_issuer;
  v_enrollment_mode public.offering_enrollment_mode;
  v_membership_verification private.offering_membership_verification;
  v_identifier_kind private.offering_roster_identifier_kind;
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

  v_identifier_kind := p_identifier_kind::text::private.offering_roster_identifier_kind;
  v_identifier_value := (
    case when v_identifier_kind::text = 'email'
      then lower(btrim(p_identifier_value))
      else btrim(p_identifier_value)
    end
  )::private.normalized_identifier_value;

  select offering.id,
         organization.provider_issuer,
         settings.enrollment_mode,
         settings.membership_verification
  into v_offering_id,
       v_provider_issuer,
       v_enrollment_mode,
       v_membership_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.route_key = p_offering_route_key
  for no key update of offering;

  if v_offering_id is null
    or not private.has_offering_role(
      v_offering_id,
      array['owner', 'staff']::private.offering_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  insert into private.offering_roster_allowlist (
    offering_id,
    identifier_kind,
    identifier_issuer,
    identifier_scheme_version,
    normalized_identifier_value,
    source,
    imported_by
  )
  values (
    v_offering_id,
    v_identifier_kind,
    v_provider_issuer,
    1,
    v_identifier_value,
    'staff_api',
    v_actor_profile_id
  )
  on conflict (
    offering_id,
    identifier_kind,
    identifier_issuer,
    identifier_scheme_version,
    normalized_identifier_value
  ) where status = 'active' do nothing
  returning id into v_allowlist_id;

  if v_allowlist_id is null then
    select allowlist.id
    into v_allowlist_id
    from private.offering_roster_allowlist as allowlist
    where allowlist.offering_id = v_offering_id
      and allowlist.identifier_kind::private.profile_identifier_kind = v_identifier_kind::private.profile_identifier_kind
      and allowlist.identifier_issuer = v_provider_issuer
      and allowlist.identifier_scheme_version = 1
      and allowlist.normalized_identifier_value = v_identifier_value
      and allowlist.status = 'active';
  end if;

  if v_enrollment_mode = 'allowlist_auto' then
    for v_pending in
      select request_row.id, request_row.requester_profile_id
      from private.offering_access_requests as request_row
      join private.profile_identifiers as identifier
        on identifier.profile_id = request_row.requester_profile_id
       and identifier.kind = v_identifier_kind::private.profile_identifier_kind
       and identifier.issuer = v_provider_issuer
       and identifier.scheme_version = 1
       and identifier.normalized_value = v_identifier_value
       and identifier.revoked_at is null
      where request_row.offering_id = v_offering_id
        and request_row.status = 'pending'
        and request_row.requested_role = 'participant'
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

      update private.offering_access_requests as request_row
      set status = 'approved',
          decision_source = 'allowlist',
          decided_at = clock_timestamp(),
          decided_by = null
      where request_row.id = v_pending.id
        and request_row.status = 'pending';

      if v_membership_verification = 'approval_only' then
        perform private.activate_offering_membership_from_request(
          v_pending.id,
          'Offering access request approved from staff-managed allowlist'
        );
      else
        perform private.start_external_offering_access(v_pending.id);
      end if;

      v_auto_approved_request_ids := array_append(
        v_auto_approved_request_ids,
        v_pending.id
      );
    end loop;
  end if;

  return jsonb_build_object(
    'allowlist_entry_id', v_allowlist_id,
    'offering_key', (select offering.offering_key from public.offerings as offering where offering.id = v_offering_id),
    'identifier_kind', v_identifier_kind::text,
    'identifier_issuer', v_provider_issuer::text,
    'identifier_scheme_version', 1,
    'auto_approved_request_ids', to_jsonb(v_auto_approved_request_ids),
    'auto_approved_request_count', cardinality(v_auto_approved_request_ids),
    'skipped_request_count', v_skipped_request_count
  );
end
$function$;

REVOKE ALL ON FUNCTION "public"."add_offering_roster_allowlist_entry"(text, public.offering_roster_identifier_kind, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."add_offering_roster_allowlist_entry"(text, public.offering_roster_identifier_kind, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.approve_offering_access_requests (
  p_offering_route_key text,
  p_request_ids        uuid[] DEFAULT NULL::uuid[]
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering_id uuid;
  v_actor_profile_id uuid := private.current_profile_id();
  v_count integer;
  v_provider_issuer text;
  v_membership_verification private.offering_membership_verification;
  v_changed_request_ids uuid[];
  v_request_id uuid;
begin
  select offering.id, organization.provider_issuer, settings.membership_verification
  into v_offering_id, v_provider_issuer, v_membership_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.route_key = p_offering_route_key
  for no key update of offering;
  if v_offering_id is null or not private.has_offering_role(v_offering_id, array['owner', 'staff']::private.offering_membership_role[]) then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  if p_request_ids is not null and exists (
    select 1
    from private.offering_access_requests as request_row
    where request_row.id = any (p_request_ids)
      and request_row.offering_id = v_offering_id
      and request_row.status = 'pending'
      and request_row.requested_role <> 'participant'
  ) then
    raise sqlstate 'PT403' using message = 'participant_access_requests_only';
  end if;

  if v_membership_verification = 'external_membership'
    and exists (
    select 1
    from private.offering_access_requests as request_row
    where request_row.offering_id = v_offering_id
      and request_row.status = 'pending'
      and request_row.requested_role = 'participant'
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
    from private.offering_access_requests as request_row
    where request_row.offering_id = v_offering_id
      and request_row.status = 'pending'
      and request_row.requested_role = 'participant'
      and (p_request_ids is null or request_row.id = any (p_request_ids))
    for update
  ), changed as (
    update private.offering_access_requests as request_row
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
      perform private.activate_offering_membership_from_request(
        v_request_id,
        'Offering access request approved by offering staff'
      );
    end loop;
  else
    foreach v_request_id in array v_changed_request_ids loop
      perform private.start_external_offering_access(v_request_id);
    end loop;
  end if;

  return v_count;
end
$function$;

REVOKE ALL ON FUNCTION "public"."approve_offering_access_requests"(text, uuid[]) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."approve_offering_access_requests"(text, uuid[]) OWNER TO "ainigma_function_owner";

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
  from private.participant_activity_events as activity
  where activity.profile_id = v_profile_id
    and activity.event_id = p_through_event_id;

  if not found then
    raise sqlstate 'PT404' using message = 'activity_not_found';
  end if;

  insert into private.participant_activity_inbox_states as inbox (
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
    perform private.send_participant_activity_broadcast(
      v_profile_id,
      v_cleared_through_event_id
    );
  else
    select inbox.cleared_through_event_id
    into strict v_cleared_through_event_id
    from private.participant_activity_inbox_states as inbox
    where inbox.profile_id = v_profile_id;
  end if;

  return v_cleared_through_event_id;
end
$function$;

REVOKE ALL ON FUNCTION "public"."clear_my_activity"(bigint) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."clear_my_activity"(bigint) OWNER TO "ainigma_function_owner";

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
  with enrolled_offerings as (
    select
      offering.id,
      offering.offering_key,
      offering.track_key,
      offering.track_release_id,
      offering.starts_at,
      offering.ends_at,
      offering.status,
      membership.role
    from public.offerings as offering
    join public.offering_memberships as membership
      on membership.offering_id = offering.id
     and membership.profile_id = v_profile_id
     and membership.status = 'active'
    where offering.status in ('published', 'archived')
      or membership.role in ('owner', 'staff')
  ),
  stage_scores as (
    select offering.id as offering_id, score.*
    from enrolled_offerings as offering
    cross join lateral private.task_stage_scores(v_profile_id, offering.id) as score
  ),
  offering_progress as (
    select
      offering.id as offering_id,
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
    from enrolled_offerings as offering
    left join stage_scores as score on score.offering_id = offering.id
    group by offering.id
  ),
  task_progress as (
    select
      score.task_id,
      count(*) filter (where score.is_required)::integer as required_total,
      count(*) filter (where score.is_required and score.completed)::integer as required_completed,
      coalesce(bool_or(score.has_activity), false) as has_activity
    from stage_scores as score
    group by score.task_id
  ),
  available_tasks as (
    select
      task.id,
      task.task_key,
      offering.offering_key,
      offering.track_key,
      private.effective_task_deadline(
        task.id,
        offering.id,
        v_profile_id
      ) as effective_deadline,
      private.task_progress_status(
        coalesce(progress.required_total, 0),
        coalesce(progress.required_completed, 0),
        coalesce(progress.has_activity, false)
      ) as progress_status
    from enrolled_offerings as offering
    join private.tasks as task on task.offering_id = offering.id
    left join task_progress as progress on progress.task_id = task.id
    where offering.status = 'published'
      and offering.role = 'participant'
      and task.availability = 'enabled'
  ),
  recent_activity as materialized (
    select * from public.list_my_activity(null, 51)
  )
  select jsonb_build_object(
    'as_of', current_timestamp,
    'offerings', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', offering.offering_key,
            'track_key', offering.track_key,
            'track_release_id', offering.track_release_id,
            'starts_at', offering.starts_at,
            'ends_at', offering.ends_at,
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
            'progress_status', private.task_progress_status(
              progress.required_total,
              progress.required_completed,
              progress.has_activity
            )
          )
          order by offering.offering_key
        )
        from enrolled_offerings as offering
        join offering_progress as progress on progress.offering_id = offering.id
      ),
      '[]'::jsonb
    ),
    'announcements', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', announcement.id,
            'offering_key', announcement.offering_key,
            'track_key', announcement.track_key,
            'title', announcement.title,
            'published_at', announcement.published_at
          )
          order by announcement.published_at desc, announcement.id desc
        )
        from (
          select
            announcement.id,
            offering.offering_key,
            offering.track_key,
            announcement.title,
            announcement.published_at
          from private.offering_announcements as announcement
          join enrolled_offerings as offering on offering.id = announcement.offering_id
          order by announcement.published_at desc, announcement.id desc
          limit 20
        ) as announcement
      ),
      '[]'::jsonb
    ),
    'tasks', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', task.id,
            'offering_key', task.offering_key,
            'track_key', task.track_key,
            'task_key', task.task_key,
            'effective_deadline', task.effective_deadline,
            'progress_status', task.progress_status
          )
          order by task.effective_deadline nulls last,
            task.offering_key, task.task_key
        )
        from available_tasks as task
      ),
      '[]'::jsonb
    ),
    'activity', coalesce(
      (
        select jsonb_agg(to_jsonb(activity) order by activity.event_id desc)
        from (select * from recent_activity order by event_id desc limit 50) as activity
      ),
      '[]'::jsonb
    ),
    'activity_has_more', (select count(*) > 50 from recent_activity)
  )
  into v_result;

  return v_result;
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_learning_workspace"() FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_learning_workspace"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_offering_access_state (
  p_offering_route_key text
)
  RETURNS public.offering_access_state
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_offering public.offerings%rowtype;
begin
  select offering.* into v_offering from public.offerings as offering where offering.route_key = p_offering_route_key;
  if v_offering.id is null or (
    v_offering.status = 'draft'
    and not private.has_offering_role(v_offering.id, array['owner', 'staff']::private.offering_membership_role[])
  ) then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;
  return private.offering_access_state(v_offering.id, v_profile_id);
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_offering_access_state"(text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_offering_access_state"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_offering_membership (
  p_offering_route_key text
)
  RETURNS TABLE (
    offering_key     text,
    track_key        text,
    track_release_id uuid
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
  select offering.offering_key::text, offering.track_key::text, offering.track_release_id
  from public.offerings as offering
  join public.offering_memberships as membership on membership.offering_id = offering.id
  where membership.profile_id = v_profile_id
    and membership.status = 'active'
    and offering.route_key = p_offering_route_key
    and (
      offering.status in ('published', 'archived')
      or (offering.status = 'draft' and membership.role in ('owner', 'staff'))
    );
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_offering_membership"(text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_offering_membership"(text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION public.get_my_offering_repository (
  p_offering_route_key text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_offering_id uuid;
  v_offering_status private.offering_status;
  v_repository_available boolean;
  v_repository private.offering_repository_provisioning%rowtype;
begin
  select
    offering.id,
    offering.status,
    exists (
      select 1
      from private.track_external_groups as external_group
      where external_group.track_key = offering.track_key
    )
  into v_offering_id, v_offering_status, v_repository_available
  from public.offerings as offering
  join private.active_participants as membership
    on membership.offering_id = offering.id
   and membership.profile_id = v_profile_id
  where offering.route_key = p_offering_route_key
    and offering.status in ('published', 'archived');

  if v_offering_id is null then
    raise sqlstate 'PT404' using message = 'offering_membership_not_found';
  end if;

  select repository.*
  into v_repository
  from private.offering_repository_provisioning as repository
  where repository.offering_id = v_offering_id
    and repository.profile_id = v_profile_id;

  if not found then
    return jsonb_build_object(
      'offering_key', (select offering.offering_key from public.offerings as offering where offering.id = v_offering_id),
      'state', case
        when v_offering_status = 'published' and v_repository_available then 'not_requested'
        else 'unavailable'
      end
    );
  end if;

  return jsonb_strip_nulls(jsonb_build_object(
    'offering_key', (select offering.offering_key from public.offerings as offering where offering.id = v_offering_id),
    'state', v_repository.state,
    'repository_name', v_repository.repository_name,
    'repository_url', v_repository.external_repository_url,
    'failure_code', v_repository.last_error,
    'requested_at', v_repository.created_at,
    'updated_at', v_repository.updated_at
  ));
end
$function$;

REVOKE ALL ON FUNCTION "public"."get_my_offering_repository"(text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."get_my_offering_repository"(text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION public.list_available_offerings()
  RETURNS TABLE (
    offering_key     text,
    track_key        text,
    track_release_id uuid,
    code             text,
    enrollment_mode  public.offering_enrollment_mode,
    starts_at        timestamp with time zone,
    ends_at          timestamp with time zone,
    external_url     text
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select
    offering.offering_key,
    offering.track_key,
    offering.track_release_id,
    offering.code,
    settings.enrollment_mode,
    offering.starts_at,
    offering.ends_at,
    offering.external_url
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  where offering.status = 'published';
$function$;

REVOKE ALL ON FUNCTION "public"."list_available_offerings"() FROM PUBLIC, "service_role";

ALTER FUNCTION "public"."list_available_offerings"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_activity (
  p_before_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    event_id      bigint,
    offering_key  text,
    track_key     text,
    task_id       uuid,
    task_key      text,
    activity_kind private.participant_activity_kind,
    occurred_at   timestamp with time zone,
    is_cleared    boolean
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
    offering.offering_key::text,
    offering.track_key::text,
    activity.task_id,
    task.task_key::text,
    activity.event_kind,
    activity.occurred_at,
    activity.event_id <= coalesce(inbox.cleared_through_event_id, 0)
  from private.participant_activity_events as activity
  left join private.task_generations as generation
    on generation.generation_id = activity.generation_id
   and generation.profile_id = activity.profile_id
   and generation.task_id = activity.task_id
   and generation.offering_id = activity.offering_id
  left join private.tasks as task
    on task.id = activity.task_id
   and task.offering_id = activity.offering_id
  join public.offerings as offering
    on offering.id = activity.offering_id
  join private.active_participants as membership
    on membership.offering_id = activity.offering_id
   and membership.profile_id = activity.profile_id
  left join private.participant_activity_inbox_states as inbox
    on inbox.profile_id = activity.profile_id
  where activity.profile_id = v_profile_id
    and (p_before_event_id is null or activity.event_id < p_before_event_id)
  order by activity.event_id desc
  limit p_limit;
end
$function$;

REVOKE ALL ON FUNCTION "public"."list_my_activity"(bigint, integer) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."list_my_activity"(bigint, integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_offering_access_requests()
  RETURNS TABLE (
    offering_key          text,
    track_key             text,
    request_id            uuid,
    status                public.offering_access_request_status,
    reason                text,
    requested_at          timestamp with time zone,
    decided_at            timestamp with time zone,
    external_access_state private.external_offering_access_state
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT offering.offering_key,
     offering.track_key,
     request_row.id,
     request_row.status,
     request_row.reason,
     request_row.requested_at,
     request_row.decided_at,
     access_row.state
    FROM ((private.offering_access_requests request_row
      JOIN public.offerings offering ON ((offering.id = request_row.offering_id)))
      LEFT JOIN private.external_offering_access access_row ON ((access_row.access_request_id = request_row.id)))
   WHERE (request_row.requester_profile_id = private.current_profile_id())
   ORDER BY request_row.requested_at DESC;
END;

REVOKE ALL ON FUNCTION "public"."list_my_offering_access_requests"() FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."list_my_offering_access_requests"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_my_offerings()
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   jsonb_build_object('offerings', COALESCE(( SELECT jsonb_agg(jsonb_build_object('offering_key', offering.offering_key, 'track_key', offering.track_key, 'track_release_id',
   offering.track_release_id,
   'code',
   offering.code,
   'offering_status',
   offering.status,
   'membership_role',
   membership.role,
   'membership_status',
   membership.status,
   'starts_at',
   offering.starts_at,
   'ends_at',
   offering.ends_at, 'external_url', offering.external_url, 'created_at', offering.created_at, 'updated_at', offering.updated_at) ORDER BY offering.offering_key) AS jsonb_agg
            FROM (public.offerings offering
              JOIN public.offering_memberships membership ON ((membership.offering_id = offering.id)))
           WHERE
             ((membership.profile_id = private.current_profile_id()) AND (membership.status = 'active'::private.offering_membership_status) AND ((offering.status = ANY
             (ARRAY['published'::private.offering_status, 'archived'::private.offering_status])) OR
             ((offering.status = 'draft'::private.offering_status) AND (membership.role = ANY (ARRAY['owner'::private.offering_membership_role,
             'staff'::private.offering_membership_role])))))),
             '[]'::jsonb),
             'inactive_memberships',
             COALESCE(( SELECT jsonb_agg(jsonb_build_object('offering_key', offering.offering_key, 'track_release_id', offering.track_release_id, 'offering_status',
             offering.status,
             'membership_role',
             membership.role,
             'membership_status',
             membership.status,
             'created_at', membership.created_at, 'suspended_at', membership.suspended_at, 'revoked_at', membership.revoked_at) ORDER BY offering.offering_key) AS jsonb_agg
            FROM (public.offerings offering
              JOIN public.offering_memberships membership ON ((membership.offering_id = offering.id)))
           WHERE
             ((membership.profile_id = private.current_profile_id()) AND (NOT ((membership.status = 'active'::private.offering_membership_status) AND ((offering.status = ANY
             (ARRAY['published'::private.offering_status, 'archived'::private.offering_status])) OR
             ((offering.status = 'draft'::private.offering_status) AND (membership.role = ANY (ARRAY['owner'::private.offering_membership_role,
             'staff'::private.offering_membership_role])))))))), '[]'::jsonb))
  AS jsonb_build_object;
END;

REVOKE ALL ON FUNCTION "public"."list_my_offerings"() FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."list_my_offerings"() OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION public.list_offering_access_requests (
  p_offering_route_key   text,
  p_status               public.offering_access_request_status DEFAULT 'pending'::public.offering_access_request_status,
  p_authorization_filter text                                  DEFAULT NULL::text
)
  RETURNS TABLE (
    request_id            uuid,
    offering_key          text,
    display_name          text,
    external_user_id      text,
    external_user_handle  text,
    verified_email        text,
    reason                text,
    status                public.offering_access_request_status,
    authorization_status  private.offering_access_authorization_status,
    requested_at          timestamp with time zone,
    decided_at            timestamp with time zone,
    external_access_state private.external_offering_access_state
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering_id uuid;
  v_provider_issuer text;
  v_authorization_filter private.offering_access_authorization_status;
begin
  select offering.id, organization.provider_issuer
  into v_offering_id, v_provider_issuer
  from public.offerings as offering
  join private.track_external_groups as organization
    on organization.track_key = offering.track_key
  where offering.route_key = p_offering_route_key;

  if v_offering_id is null or not private.has_offering_role(v_offering_id, array['owner', 'staff']::private.offering_membership_role[]) then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  if p_authorization_filter is not null then
    begin
      v_authorization_filter := p_authorization_filter::private.offering_access_authorization_status;
    exception
      when invalid_text_representation then
        raise sqlstate 'PT400' using message = 'invalid_authorization_filter';
    end;
  end if;

  return query
  select
    request_row.id,
    offering.offering_key::text,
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
    request_row.reason::text,
    request_row.status,
    authz.status,
    request_row.requested_at,
    request_row.decided_at,
    access_row.state
  from private.offering_access_requests as request_row
  join public.offerings as offering on offering.id = request_row.offering_id
  join public.profiles as profile on profile.id = request_row.requester_profile_id
  left join private.external_offering_access as access_row on access_row.access_request_id = request_row.id
  cross join lateral (
    select case
      when exists (
        select 1
        from private.offering_roster_allowlist as allowlist
        join private.profile_identifiers as identifier
          on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
         and identifier.issuer = allowlist.identifier_issuer
         and identifier.scheme_version = allowlist.identifier_scheme_version
         and identifier.normalized_value = allowlist.normalized_identifier_value
         and identifier.profile_id = request_row.requester_profile_id
         and identifier.revoked_at is null
        where allowlist.offering_id = v_offering_id
          and allowlist.status = 'active'
      ) then 'preauthorized'
      when exists (
        select 1 from private.profile_identifiers as identifier
        where identifier.profile_id = request_row.requester_profile_id
          and identifier.revoked_at is null
      ) then 'not_preauthorized'
      else 'unverified'
    end::private.offering_access_authorization_status as status
  ) as authz
  where request_row.offering_id = v_offering_id
    and request_row.requested_role = 'participant'
    and (p_status is null or request_row.status = p_status)
    and (
      v_authorization_filter is null
      or v_authorization_filter = authz.status
    )
  order by request_row.requested_at;
end
$function$;

REVOKE ALL ON FUNCTION "public"."list_offering_access_requests"(text, public.offering_access_request_status, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."list_offering_access_requests"(text, public.offering_access_request_status, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.list_offering_roster (
  p_offering_route_key text
)
  RETURNS TABLE (
    display_name text,
    role         private.offering_membership_role,
    status       private.offering_membership_status,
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
  v_offering_id uuid;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,staff}');

  return query
  select
    profile.display_name,
    membership.role,
    membership.status,
    membership.created_at,
    membership.suspended_at,
    membership.revoked_at
  from public.offering_memberships as membership
  join public.profiles as profile
    on profile.id = membership.profile_id
  where membership.offering_id = v_offering_id
  order by membership.created_at, profile.id;
end
$function$;

REVOKE ALL ON FUNCTION "public"."list_offering_roster"(text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."list_offering_roster"(text) OWNER TO "ainigma_function_owner";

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

REVOKE ALL
  ON FUNCTION
    "public"."receive_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name,
    private.external_webhook_action, jsonb)
  FROM PUBLIC, "anon", "authenticated";

ALTER FUNCTION
  "public"."receive_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, private.external_webhook_event_name,
  private.external_webhook_action, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.reject_offering_access_requests (
  p_offering_route_key text,
  p_request_ids        uuid[] DEFAULT NULL::uuid[],
  p_decision_reason    text   DEFAULT NULL::text
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering_id uuid;
  v_actor_profile_id uuid := private.current_profile_id();
  v_count integer;
begin
  v_offering_id := private.require_offering(p_offering_route_key, '{owner,staff}');

  if p_request_ids is not null and exists (
    select 1
    from private.offering_access_requests as request_row
    where request_row.id = any (p_request_ids)
      and request_row.offering_id = v_offering_id
      and request_row.status = 'pending'
      and request_row.requested_role <> 'participant'
  ) then
    raise sqlstate 'PT403' using message = 'participant_access_requests_only';
  end if;

  if char_length(btrim(p_decision_reason)) > 2000 then
    raise sqlstate 'PT400' using message = 'decision_reason_too_long';
  end if;

  update private.offering_access_requests as request_row
  set status = 'rejected', decided_at = clock_timestamp(), decided_by = v_actor_profile_id,
      decision_reason = nullif(btrim(p_decision_reason), '')
  where request_row.offering_id = v_offering_id
    and request_row.status = 'pending'
    and request_row.requested_role = 'participant'
    and (p_request_ids is null or request_row.id = any (p_request_ids));

  get diagnostics v_count = row_count;
  return v_count;
end
$function$;

REVOKE ALL ON FUNCTION "public"."reject_offering_access_requests"(text, uuid[], text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."reject_offering_access_requests"(text, uuid[], text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_my_offering_repository (
  p_offering_route_key text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_offering_id uuid;
begin
  select offering.id
  into v_offering_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key
  for no key update;

  if v_offering_id is null then
    raise sqlstate 'PT403' using message = 'offering_repository_request_not_allowed';
  end if;

  if not private.enqueue_offering_repository_provisioning(v_offering_id, v_profile_id) then
    raise sqlstate 'PT403' using message = 'offering_repository_request_not_allowed';
  end if;

  return public.get_my_offering_repository(p_offering_route_key);
end
$function$;

REVOKE ALL ON FUNCTION "public"."request_my_offering_repository"(text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."request_my_offering_repository"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_offering_access (
  p_offering_route_key text,
  p_reason             text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_offering public.offerings%rowtype;
  v_settings private.offering_access_settings%rowtype;
  v_state public.offering_access_state;
  v_auto_approved boolean;
  v_request private.offering_access_requests%rowtype;
begin
  if p_reason is not null and (p_reason <> btrim(p_reason) or char_length(p_reason) not between 1 and 2000) then
    raise sqlstate 'PT400' using message = 'invalid_request_reason';
  end if;

  select offering.* into v_offering
  from public.offerings as offering
  where offering.route_key = p_offering_route_key
    and offering.status = 'published'
  for no key update of offering;

  if v_offering.id is null then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  select settings.* into strict v_settings
  from private.offering_access_settings as settings where settings.offering_id = v_offering.id;

  v_state := private.offering_access_state(v_offering.id, v_profile_id);
  case v_state
    when 'requestable' then
      null;
    when 'enrollment_closed' then
      raise sqlstate 'PT403' using message = 'offering_enrollment_closed';
    when 'suspended' then
      raise sqlstate 'PT403' using message = 'offering_membership_suspended';
    when 'revoked' then
      raise sqlstate 'PT403' using message = 'offering_membership_revoked';
    when 'active' then
      return jsonb_build_object('state', v_state, 'offering_key', v_offering.offering_key);
    when 'pending', 'awaiting_external_access' then
      return jsonb_build_object(
        'state', v_state,
        'offering_key', v_offering.offering_key,
        'request_id', (
          select request_row.id from private.offering_access_requests as request_row
          where request_row.offering_id = v_offering.id and request_row.requester_profile_id = v_profile_id
          order by request_row.requested_at desc
          limit 1
        )
      );
  end case;

  -- A requestable caller has no membership, or one the external group ended;
  -- a participant whose external access lapsed waits for staff, not the allowlist.
  select
      v_settings.enrollment_mode = 'allowlist_auto'
    and not exists (
      select 1 from public.offering_memberships as membership
      where membership.offering_id = v_offering.id and membership.profile_id = v_profile_id
        and membership.status = 'revoked'
    )
    and not exists (select 1 from private.external_offering_access a where a.offering_id = v_offering.id
      and a.profile_id = v_profile_id and a.state = 'revoked')
    and exists (
      select 1
      from private.offering_roster_allowlist as allowlist
      join private.profile_identifiers as identifier
        on identifier.kind = allowlist.identifier_kind::private.profile_identifier_kind
       and identifier.issuer = allowlist.identifier_issuer
       and identifier.scheme_version = allowlist.identifier_scheme_version
       and identifier.normalized_value = allowlist.normalized_identifier_value
       and identifier.profile_id = v_profile_id
       and identifier.revoked_at is null
      where allowlist.offering_id = v_offering.id and allowlist.status = 'active'
    )
  into v_auto_approved;

  insert into private.offering_access_requests (
    offering_id,
    requester_profile_id,
    reason,
    status,
    decision_source,
    decided_at
  )
  values (
    v_offering.id,
    v_profile_id,
    nullif(btrim(p_reason), ''),
    case when v_auto_approved then 'approved'::public.offering_access_request_status
         else 'pending'::public.offering_access_request_status end,
    (
      case when v_auto_approved then 'allowlist' else 'owner' end
    )::private.offering_access_decision_source,
    case when v_auto_approved then clock_timestamp() else null end
  )
  returning * into v_request;

  if v_auto_approved then
    if v_settings.membership_verification = 'approval_only' then
      perform private.activate_offering_membership_from_request(
        v_request.id,
        'Offering access request approved from allowlist'
      );

      return jsonb_build_object(
        'state', 'active',
        'offering_key', v_offering.offering_key,
        'request_id', v_request.id
      );
    end if;

    perform private.start_external_offering_access(v_request.id);

    return jsonb_build_object(
      'state', 'awaiting_external_access',
      'offering_key', v_offering.offering_key,
      'request_id', v_request.id
    );
  end if;

  return jsonb_build_object(
    'state', 'pending',
    'offering_key', v_offering.offering_key,
    'request_id', v_request.id
  );
end
$function$;

REVOKE ALL ON FUNCTION "public"."request_offering_access"(text, text) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."request_offering_access"(text, text) OWNER TO "ainigma_function_owner";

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

CREATE OR REPLACE FUNCTION public.set_offering_enrollment_mode (
  p_offering_route_key text,
  p_enrollment_mode    public.offering_enrollment_mode
)
  RETURNS public.offering_enrollment_mode
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_offering_id uuid;
begin
  if p_enrollment_mode is null then
    raise sqlstate 'PT400' using message = 'enrollment_mode_required';
  end if;

  select offering.id
  into v_offering_id
  from public.offerings as offering
  where offering.route_key = p_offering_route_key
  for no key update;

  if v_offering_id is null
    or not private.has_offering_role(
      v_offering_id,
      array['owner', 'staff']::private.offering_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;

  -- The offering row lock above orders this change with access requests.
  update private.offering_access_settings as settings
  set enrollment_mode = p_enrollment_mode
  where settings.offering_id = v_offering_id;

  return p_enrollment_mode;
end
$function$;

REVOKE ALL ON FUNCTION "public"."set_offering_enrollment_mode"(text, public.offering_enrollment_mode) FROM PUBLIC, "anon", "service_role";

ALTER FUNCTION "public"."set_offering_enrollment_mode"(text, public.offering_enrollment_mode) OWNER TO "ainigma_function_owner";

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

ALTER AGGREGATE "private"."rational_sum"(numeric, numeric) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."auth_user_links"
  ADD CONSTRAINT "auth_user_links_auth_user_id_fkey" FOREIGN KEY (auth_user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE "private"."categories"
  ADD CONSTRAINT "categories_offering_key_unique" UNIQUE (offering_id, category_key);

ALTER TABLE "private"."category_deadline_events"
  ADD CONSTRAINT "category_deadline_events_group_fkey" FOREIGN KEY (category_id, offering_id) REFERENCES private.categories(id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."category_participant_extensions"
  ADD CONSTRAINT "category_participant_extensions_group_fkey" FOREIGN KEY (category_id, offering_id) REFERENCES private.categories(id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."external_offering_access"
  ADD CONSTRAINT "external_offering_access_failure_check"
    CHECK (((failure_code IS NULL) OR ((failure_code = btrim(failure_code)) AND ((char_length(failure_code) >= 1) AND (char_length(failure_code) <= 255)))));

ALTER TABLE "private"."external_offering_access"
  ADD CONSTRAINT "external_offering_access_group_shape_check"
    CHECK
    ((((state = 'not_started'::private.external_offering_access_state) AND (external_group_id IS NULL) AND (external_group_handle IS NULL)) OR ((state <>
    'not_started'::private.external_offering_access_state) AND (external_group_id IS NOT NULL) AND (external_group_handle IS NOT NULL))));

ALTER TABLE "private"."external_offering_access"
  ADD CONSTRAINT "external_offering_access_identity_shape_check" CHECK (((external_user_id IS
    NOT NULL) OR ((invitation_method = 'email'::private.external_invitation_method) AND (state <> 'active'::private.external_offering_access_state))));

ALTER TABLE "private"."external_offering_access"
  ADD CONSTRAINT "external_offering_access_repository_identity_unique" UNIQUE (offering_id, profile_id, access_request_id, external_group_id, external_group_handle);

ALTER TABLE "private"."external_offering_access"
  ADD CONSTRAINT "external_offering_access_state_evidence_check"
    CHECK ((((state <> ALL (ARRAY['invitation_pending'::private.external_offering_access_state, 'sso_required'::private.external_offering_access_state])) OR (invited_at IS
    NOT NULL)) AND ((state <> 'active'::private.external_offering_access_state) OR (accepted_at IS
    NOT NULL)) AND ((state <> 'failed'::private.external_offering_access_state) OR (failure_code IS NOT NULL)) AND ((external_invitation_id IS NULL) OR (invited_at IS NOT NULL))));

ALTER TABLE "private"."external_offering_access"
  ADD CONSTRAINT "external_offering_access_user_handle_check"
    CHECK
    (((external_user_handle IS NULL) OR ((external_user_handle = btrim(external_user_handle)) AND ((char_length(external_user_handle) >= 1) AND (char_length(external_user_handle)
    <= 255)) AND (external_user_handle !~ '[[:space:]]'::text))));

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
  ADD CONSTRAINT "external_platform_webhook_payload_check" CHECK ((pg_column_size(payload) <= 1048576));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD CONSTRAINT "external_platform_webhook_processed_check" CHECK ((((state = 'processed'::private.external_platform_webhook_state) AND (processed_at IS
    NOT NULL)) OR ((state <> 'processed'::private.external_platform_webhook_state) AND (processed_at IS NULL))));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD CONSTRAINT "external_platform_webhook_work_check" CHECK (((work_receipt IS NULL) OR (work_message_id IS NOT NULL)));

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

ALTER TABLE "private"."offering_access_requests"
  ADD CONSTRAINT "offering_access_requests_decision_reason_check" CHECK (((decision_reason IS NULL) OR (status = 'rejected'::public.offering_access_request_status)));

ALTER TABLE "private"."offering_access_requests"
  ADD CONSTRAINT "offering_access_requests_decision_shape_check"
    CHECK
    ((((status = ANY (ARRAY['pending'::public.offering_access_request_status, 'cancelled'::public.offering_access_request_status])) AND (decided_at IS NULL) AND (decided_by IS
    NULL)) OR ((status = 'approved'::public.offering_access_request_status) AND (decided_at IS NOT NULL) AND ((decided_by IS
    NOT NULL) OR (decision_source = 'allowlist'::private.offering_access_decision_source))) OR ((status = 'rejected'::public.offering_access_request_status) AND (decided_at IS
    NOT NULL) AND (decided_by IS NOT NULL) AND (decision_source = 'owner'::private.offering_access_decision_source))));

ALTER TABLE "private"."external_offering_access"
  ADD CONSTRAINT "external_offering_access_request_offering_profile_fk" FOREIGN KEY (access_request_id, offering_id, profile_id)
    REFERENCES private.offering_access_requests(id, offering_id, requester_profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_membership_events"
  ADD CONSTRAINT "offering_membership_events_previous_state_check" CHECK (((previous_role IS NULL) = (previous_status IS NULL)));

ALTER TABLE "private"."offering_repository_provisioning"
  ADD CONSTRAINT "offering_repository_provisioning_access_request_fkey" FOREIGN KEY (access_request_id, offering_id, profile_id)
    REFERENCES private.offering_access_requests(id, offering_id, requester_profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_repository_provisioning"
  ADD CONSTRAINT "offering_repository_provisioning_error_check"
    CHECK ((((state = ANY (ARRAY['retry_wait'::private.repository_provisioning_state, 'blocked'::private.repository_provisioning_state])) AND (last_error IS
    NOT NULL) AND (last_error = btrim(last_error)) AND ((char_length(last_error) >= 1) AND (char_length(last_error) <= 1000))) OR
    ((state <> ALL (ARRAY['retry_wait'::private.repository_provisioning_state, 'blocked'::private.repository_provisioning_state])) AND (last_error IS NULL))));

ALTER TABLE "private"."offering_repository_provisioning"
  ADD CONSTRAINT "offering_repository_provisioning_lease_check" CHECK ((((state = 'provisioning'::private.repository_provisioning_state) AND (lease_token IS
    NOT NULL)) OR ((state <> 'provisioning'::private.repository_provisioning_state) AND (lease_token IS NULL))));

ALTER TABLE "private"."offering_repository_provisioning"
  ADD CONSTRAINT "offering_repository_provisioning_name_check"
    CHECK (((repository_name IS NULL) OR ((repository_name = btrim(repository_name)) AND ((char_length(repository_name) >= 1) AND (char_length(repository_name) <= 100)))));

ALTER TABLE "private"."offering_repository_provisioning"
  ADD CONSTRAINT "offering_repository_provisioning_ready_shape_check" CHECK ((((state = 'ready'::private.repository_provisioning_state) AND (repository_name IS
    NOT NULL) AND (external_repository_id IS NOT NULL) AND (external_repository_url IS NOT NULL)) OR (state <> 'ready'::private.repository_provisioning_state)));

ALTER TABLE "private"."offering_repository_provisioning"
  ADD CONSTRAINT "offering_repository_provisioning_url_check"
    CHECK
    (((external_repository_url IS NULL) OR ((external_repository_url = btrim(external_repository_url)) AND ((char_length(external_repository_url) >= 1) AND
    (char_length(external_repository_url) <= 2048)))));

ALTER TABLE "private"."offering_repository_provisioning"
  ADD CONSTRAINT "offering_repository_provisioning_work_check" CHECK (((work_receipt IS NULL) OR (work_message_id IS NOT NULL)));

ALTER TABLE "private"."offering_roster_allowlist"
  ADD CONSTRAINT "offering_roster_allowlist_revoked_shape_check"
    CHECK
    ((((status = 'active'::private.offering_roster_allowlist_status) AND (revoked_at IS NULL)) OR ((status = 'revoked'::private.offering_roster_allowlist_status) AND (revoked_at IS
    NOT NULL))));

ALTER TABLE "private"."offering_roster_allowlist"
  ADD CONSTRAINT "offering_roster_allowlist_source_check" CHECK (((source = btrim(source)) AND ((char_length(source) >= 1) AND (char_length(source) <= 255))));

ALTER TABLE "private"."participant_activity_events"
  ADD CONSTRAINT "participant_activity_events_offering_membership_event_fkey" FOREIGN KEY (offering_membership_event_id, profile_id, offering_id)
    REFERENCES private.offering_membership_events(id, profile_id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."participant_activity_events"
  ADD CONSTRAINT "participant_activity_events_offering_membership_event_key" UNIQUE (offering_membership_event_id);

ALTER TABLE "private"."participant_activity_events"
  ADD CONSTRAINT "participant_activity_events_repository_fkey" FOREIGN KEY (offering_id, repository_profile_id)
    REFERENCES private.offering_repository_provisioning(offering_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."participant_activity_events"
  ADD CONSTRAINT "participant_activity_events_target_check"
    CHECK ((((event_kind = ANY (ARRAY['artifact_ready'::private.participant_activity_kind, 'instance_ready'::private.participant_activity_kind])) AND (task_id IS
    NOT NULL) AND (generation_id IS
    NOT NULL) AND (repository_profile_id IS NULL) AND (offering_membership_event_id IS NULL)) OR
    ((event_kind = 'repository_ready'::private.participant_activity_kind) AND (task_id IS NULL) AND (generation_id IS NULL) AND (repository_profile_id IS
    NOT NULL) AND (repository_profile_id = profile_id) AND (offering_membership_event_id IS NULL)) OR
    ((event_kind = 'offering_access_granted'::private.participant_activity_kind) AND (task_id IS NULL) AND (generation_id IS NULL) AND (repository_profile_id IS NULL) AND
    (offering_membership_event_id IS NOT NULL)) OR ((event_kind = 'task_completed'::private.participant_activity_kind) AND (task_id IS
    NOT NULL) AND (generation_id IS NULL) AND (repository_profile_id IS NULL) AND (offering_membership_event_id IS NULL))));

ALTER TABLE "private"."participant_activity_events"
  ADD CONSTRAINT "participant_activity_events_time_check" CHECK ((created_at >= occurred_at));

ALTER TABLE "private"."participant_activity_inbox_states"
  ADD CONSTRAINT "participant_activity_inbox_states_cursor_fkey" FOREIGN KEY (profile_id, cleared_through_event_id)
    REFERENCES private.participant_activity_events(profile_id, event_id) ON DELETE RESTRICT;

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_source_auth_user_id_fkey" FOREIGN KEY (source_auth_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_verification_window_check" CHECK (((last_verified_at >= verified_at) AND ((revoked_at IS NULL) OR (revoked_at >= verified_at))));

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

ALTER TABLE "private"."participant_activity_events"
  ADD CONSTRAINT "participant_activity_events_generation_fkey" FOREIGN KEY (generation_id, profile_id, task_id, offering_id)
    REFERENCES private.task_generations(generation_id, profile_id, task_id, offering_id) ON DELETE RESTRICT;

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

ALTER TABLE "private"."participant_activity_events"
  ADD CONSTRAINT "participant_activity_events_task_fkey" FOREIGN KEY (task_id, offering_id) REFERENCES private.tasks(id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_participant_states"
  ADD CONSTRAINT "task_participant_states_task_fkey" FOREIGN KEY (task_id, offering_id) REFERENCES private.tasks(id, offering_id) ON DELETE RESTRICT;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_ingress_policy_fkey" FOREIGN KEY (id, ingress_policy_revision) REFERENCES private.task_ingress_policies(task_id, revision) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_offering_key_unique" UNIQUE (offering_id, task_key);

ALTER TABLE "private"."task_ingress_accounting"
  ADD CONSTRAINT "task_ingress_accounting_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id) ON DELETE RESTRICT;

ALTER TABLE "private"."task_ingress_policies"
  ADD CONSTRAINT "task_ingress_policies_task_id_fkey" FOREIGN KEY (task_id) REFERENCES private.tasks(id) ON DELETE RESTRICT;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_version_fkey" FOREIGN KEY (task_version_id, task_definition_id, task_key) REFERENCES private.task_versions(id, task_definition_id, task_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."track_external_email_domains"
  ADD CONSTRAINT "track_external_email_domains_pkey" PRIMARY KEY (track_key, domain_suffix);

ALTER TABLE "private"."track_external_email_domains"
  ADD CONSTRAINT "track_external_email_domains_suffix_check"
    CHECK
    (((domain_suffix = lower(btrim(domain_suffix))) AND (domain_suffix !~ '[[:space:]@]'::text) AND (domain_suffix !~ '(^[.]|[.]$|[.][.])'::text) AND (domain_suffix ~
    '^[a-z0-9-]+([.][a-z0-9-]+)*$'::text)));

ALTER TABLE "private"."track_external_groups"
  ADD CONSTRAINT "track_external_groups_invitation_retention_days_check" CHECK (((invitation_retention_days >= 1) AND (invitation_retention_days <= 365)));

ALTER TABLE "private"."track_external_groups"
  ADD CONSTRAINT "track_external_groups_pkey" PRIMARY KEY (track_key);

ALTER TABLE "private"."track_external_email_domains"
  ADD CONSTRAINT "track_external_email_domains_track_key_fkey" FOREIGN KEY (track_key) REFERENCES private.track_external_groups(track_key) ON DELETE CASCADE;

ALTER TABLE "private"."track_external_groups"
  ADD CONSTRAINT "track_external_groups_repository_target_unique" UNIQUE (track_key, external_group_id, external_group_handle);

ALTER TABLE "private"."offering_repository_provisioning"
  ADD CONSTRAINT "offering_repository_provisioning_repository_target_fkey" FOREIGN KEY (track_key, external_group_id, external_group_handle)
    REFERENCES private.track_external_groups(track_key, external_group_id, external_group_handle) ON DELETE RESTRICT;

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

ALTER TABLE "private"."track_external_groups"
  ADD CONSTRAINT "track_external_groups_track_key_fkey" FOREIGN KEY (track_key) REFERENCES private.tracks(track_key) ON DELETE RESTRICT;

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
  ADD CONSTRAINT "offering_memberships_access_request_fk" FOREIGN KEY (created_from_access_request_id) REFERENCES private.offering_access_requests(id) ON DELETE RESTRICT;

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

ALTER TABLE "private"."offering_repository_provisioning"
  ADD CONSTRAINT "offering_repository_provisioning_track_fkey" FOREIGN KEY (offering_id, track_key) REFERENCES public.offerings(id, track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."tasks"
  ADD CONSTRAINT "tasks_offering_fkey" FOREIGN KEY (offering_id, track_key) REFERENCES public.offerings(id, track_key) ON DELETE RESTRICT;

ALTER TABLE "private"."categories"
  ADD CONSTRAINT "categories_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."external_offering_access"
  ADD CONSTRAINT "external_offering_access_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_offerings"
  ADD CONSTRAINT "managed_offerings_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_access_requests"
  ADD CONSTRAINT "offering_access_requests_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_access_settings"
  ADD CONSTRAINT "offering_access_settings_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_announcements"
  ADD CONSTRAINT "offering_announcements_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_membership_events"
  ADD CONSTRAINT "offering_membership_events_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD CONSTRAINT "offering_roster_allowlist_offering_id_fkey" FOREIGN KEY (offering_id) REFERENCES public.offerings(id) ON DELETE RESTRICT;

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

ALTER TABLE "private"."external_offering_access"
  ADD CONSTRAINT "external_offering_access_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_sessions"
  ADD CONSTRAINT "ingress_sessions_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."ingress_tickets"
  ADD CONSTRAINT "ingress_tickets_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."managed_participants"
  ADD CONSTRAINT "managed_participants_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_access_requests"
  ADD CONSTRAINT "offering_access_requests_decided_by_fkey" FOREIGN KEY (decided_by) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_access_requests"
  ADD CONSTRAINT "offering_access_requests_requester_profile_id_fkey" FOREIGN KEY (requester_profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_membership_events"
  ADD CONSTRAINT "offering_membership_events_actor_profile_id_fkey" FOREIGN KEY (actor_profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_membership_events"
  ADD CONSTRAINT "offering_membership_events_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."offering_roster_allowlist"
  ADD CONSTRAINT "offering_roster_allowlist_imported_by_fkey" FOREIGN KEY (imported_by) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."participant_activity_inbox_states"
  ADD CONSTRAINT "participant_activity_inbox_states_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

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

CREATE INDEX auth_user_links_profile_id_idx ON private.auth_user_links USING btree (profile_id);

CREATE INDEX categories_offering_idx ON private.categories USING btree (offering_id, category_key);

CREATE UNIQUE INDEX category_deadline_events_idempotency_uidx ON private.category_deadline_events USING btree (category_id, offering_id, actor_profile_id, idempotency_key);

CREATE INDEX category_deadline_events_offering_idx ON private.category_deadline_events USING btree (offering_id, created_at DESC, id DESC);

CREATE INDEX category_deadline_events_target_idx ON private.category_deadline_events USING btree (offering_id, target_profile_id, created_at DESC, id DESC);

CREATE INDEX category_extensions_profile_idx ON private.category_participant_extensions USING btree (offering_id, profile_id, category_id);

CREATE UNIQUE INDEX external_offering_access_request_uidx ON private.external_offering_access USING btree (access_request_id);

CREATE UNIQUE INDEX external_offering_access_work_uidx ON private.external_offering_access USING btree (work_message_id);

CREATE UNIQUE INDEX external_platform_webhook_work_uidx ON private.external_platform_webhook_events USING btree (work_message_id);

CREATE INDEX ingress_sessions_ingress_lease_idx ON private.ingress_sessions USING btree (ingress_host_id, state, ingress_lease_expires_at)
  WHERE (state = ANY (ARRAY['reserved'::private.ingress_session_state, 'active'::private.ingress_session_state, 'closing'::private.ingress_session_state]));

CREATE INDEX ingress_sessions_instance_state_idx ON private.ingress_sessions USING btree (instance_id, instance_incarnation, state);

CREATE INDEX ingress_sessions_profile_task_admitted_idx ON private.ingress_sessions USING btree (profile_id, task_id, admitted_at DESC);

CREATE INDEX ingress_sessions_worker_lease_idx ON private.ingress_sessions USING btree (worker_host_id, state, worker_lease_expires_at)
  WHERE (state = ANY (ARRAY['active'::private.ingress_session_state, 'closing'::private.ingress_session_state]));

CREATE INDEX managed_ingress_grants_profile_idx ON private.managed_ingress_grants USING btree (profile_id);

CREATE INDEX offering_access_requests_offering_status_idx ON private.offering_access_requests USING btree (offering_id, status, requested_at);

CREATE UNIQUE INDEX offering_access_requests_pending_uidx ON private.offering_access_requests USING btree (offering_id, requester_profile_id)
  WHERE (status = 'pending'::public.offering_access_request_status);

CREATE INDEX offering_announcements_offering_published_idx ON private.offering_announcements USING btree (offering_id, published_at DESC, id DESC);

CREATE INDEX offering_membership_events_offering_created_idx ON private.offering_membership_events USING btree (offering_id, created_at DESC);

CREATE INDEX offering_membership_events_profile_created_idx ON private.offering_membership_events USING btree (profile_id, created_at DESC);

CREATE UNIQUE INDEX offering_repository_provisioning_org_name_uidx ON private.offering_repository_provisioning USING btree (external_group_id, repository_name)
  WHERE (repository_name IS NOT NULL);

CREATE UNIQUE INDEX offering_repository_provisioning_repository_id_uidx ON private.offering_repository_provisioning USING btree (external_repository_id)
  WHERE (external_repository_id IS NOT NULL);

CREATE UNIQUE INDEX offering_repository_provisioning_work_uidx ON private.offering_repository_provisioning USING btree (work_message_id);

CREATE UNIQUE INDEX offering_roster_allowlist_active_uidx ON private.offering_roster_allowlist
  USING btree (offering_id, identifier_kind, identifier_issuer, identifier_scheme_version, normalized_identifier_value)
  WHERE (status = 'active'::private.offering_roster_allowlist_status);

CREATE INDEX offering_roster_allowlist_offering_idx ON private.offering_roster_allowlist USING btree (offering_id, status);

CREATE UNIQUE INDEX participant_activity_events_repository_key ON private.participant_activity_events USING btree (offering_id, repository_profile_id)
  WHERE (repository_profile_id IS NOT NULL);

CREATE UNIQUE INDEX participant_activity_events_task_completion_key ON private.participant_activity_events USING btree (profile_id, task_id)
  WHERE (event_kind = 'task_completed'::private.participant_activity_kind);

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

CREATE UNIQUE INDEX track_external_groups_github_org_uidx ON private.track_external_groups USING btree (provider_issuer, external_group_id)
  WHERE ((provider_kind)::text = 'github'::text);

CREATE INDEX track_external_groups_group_id_idx ON private.track_external_groups USING btree (external_group_id);

CREATE INDEX track_release_tasks_definition_idx ON private.track_release_tasks USING btree (task_definition_id, track_release_id);

CREATE INDEX track_releases_latest_idx ON private.track_releases USING btree (track_key, created_at DESC, id);

CREATE INDEX worker_hosts_offering_status_idx ON private.worker_hosts USING btree (offering_id, status, worker_host_id)
  WHERE (worker_kind = 'instance_worker'::private.worker_kind);

CREATE INDEX worker_hosts_status_idx ON private.worker_hosts USING btree (status, worker_host_id);

CREATE UNIQUE INDEX worker_ingress_endpoints_enabled_worker_uidx ON private.worker_ingress_endpoints USING btree (worker_host_id)
  WHERE enabled;

CREATE UNIQUE INDEX offering_memberships_access_request_uidx ON public.offering_memberships USING btree (created_from_access_request_id)
  WHERE (created_from_access_request_id IS NOT NULL);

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

CREATE TRIGGER external_invitation_enqueue
  AFTER INSERT OR UPDATE OF access_request_id ON private.external_offering_access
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

CREATE TRIGGER offering_announcements_reject_mutation
  BEFORE DELETE OR UPDATE ON private.offering_announcements
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER offering_membership_events_record_access_granted_activity
  AFTER INSERT ON private.offering_membership_events
  FOR EACH ROW
  WHEN
    (((new.new_role = 'participant'::private.offering_membership_role) AND (new.new_status = 'active'::private.offering_membership_status) AND ((new.previous_status IS NULL) OR
    (new.previous_status <> 'active'::private.offering_membership_status))))
  EXECUTE FUNCTION private.record_offering_access_granted_activity();

CREATE TRIGGER offering_membership_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.offering_membership_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER offering_membership_events_reject_pending_access_requests
  AFTER INSERT ON private.offering_membership_events
  FOR EACH ROW
  WHEN (((new.new_status <> 'active'::private.offering_membership_status) AND (new.actor_profile_id IS NOT NULL)))
  EXECUTE FUNCTION private.reject_pending_access_requests();

CREATE TRIGGER offering_repository_enqueue
  AFTER INSERT OR UPDATE OF access_request_id ON private.offering_repository_provisioning
  FOR EACH ROW
  EXECUTE FUNCTION private.schedule_offering_repository();

CREATE TRIGGER offering_repository_provisioning_record_ready_activity
  AFTER UPDATE OF state ON private.offering_repository_provisioning
  FOR EACH ROW
  WHEN (((old.state <> 'ready'::private.repository_provisioning_state) AND (new.state = 'ready'::private.repository_provisioning_state)))
  EXECUTE FUNCTION private.record_ready_repository_activity();

CREATE TRIGGER offering_repository_provisioning_set_updated_at
  BEFORE UPDATE ON private.offering_repository_provisioning
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER participant_activity_events_immutable
  BEFORE DELETE OR UPDATE ON private.participant_activity_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER participant_activity_inbox_states_set_updated_at
  BEFORE UPDATE ON private.participant_activity_inbox_states
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER prebuilt_task_images_reject_mutation
  BEFORE DELETE OR UPDATE ON private.prebuilt_task_images
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER profile_identifiers_set_updated_at
  BEFORE UPDATE ON private.profile_identifiers
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER task_bookmarks_record_completed_activity
  AFTER INSERT OR UPDATE ON private.task_bookmarks
  FOR EACH ROW
  EXECUTE FUNCTION private.record_completed_task_activity();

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

CREATE TRIGGER task_generations_record_ready_activity
  AFTER UPDATE OF status ON private.task_generations
  FOR EACH ROW
  WHEN
    (((old.status = 'pending'::private.task_generation_status) AND (new.status = 'ready'::private.task_generation_status) AND (new.backend = ANY
    (ARRAY['artifact'::private.task_backend, 'instance'::private.task_backend]))))
  EXECUTE FUNCTION private.record_ready_task_activity();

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

CREATE TRIGGER task_stage_progress_record_completed_activity
  AFTER INSERT OR UPDATE ON private.task_stage_progress
  FOR EACH ROW
  EXECUTE FUNCTION private.record_completed_task_activity();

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

CREATE TRIGGER offerings_create_access_settings
  AFTER INSERT ON public.offerings
  FOR EACH ROW
  EXECUTE FUNCTION private.create_offering_access_settings();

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

CREATE POLICY "external_offering_access_function_access" ON "private"."external_offering_access"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "external_offering_access_maintenance_access" ON "private"."external_offering_access"
  FOR ALL
  TO "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "external_platform_webhook_events_function_access" ON "private"."external_platform_webhook_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "external_platform_webhook_events_maintenance_access" ON "private"."external_platform_webhook_events"
  FOR ALL
  TO "ainigma_maintenance"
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

CREATE POLICY "offering_access_requests_function_access" ON "private"."offering_access_requests"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offering_access_requests_maintenance_access" ON "private"."offering_access_requests"
  FOR ALL
  TO "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offering_access_settings_function_access" ON "private"."offering_access_settings"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offering_announcements_function_access" ON "private"."offering_announcements"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offering_membership_events_function_access" ON "private"."offering_membership_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offering_repository_provisioning_function_access" ON "private"."offering_repository_provisioning"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offering_roster_allowlist_function_access" ON "private"."offering_roster_allowlist"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "offering_roster_allowlist_maintenance_access" ON "private"."offering_roster_allowlist"
  FOR ALL
  TO "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "participant_activity_events_function_access" ON "private"."participant_activity_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "participant_activity_inbox_states_function_access" ON "private"."participant_activity_inbox_states"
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

CREATE POLICY "track_external_email_domains_function_access" ON "private"."track_external_email_domains"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "track_external_email_domains_worker_read" ON "private"."track_external_email_domains"
  FOR SELECT
  TO "ainigma_external_provisioning_worker"
  USING (true);

CREATE POLICY "track_external_groups_function_access" ON "private"."track_external_groups"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "track_external_groups_worker_read" ON "private"."track_external_groups"
  FOR SELECT
  TO "ainigma_external_provisioning_worker"
  USING (true);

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

CREATE POLICY "offerings_select_external_provisioning" ON "public"."offerings"
  FOR SELECT
  TO "ainigma_external_provisioning_worker"
  USING ((EXISTS ( SELECT 1
   FROM private.track_external_groups organization
  WHERE ((organization.track_key)::text = (offerings.track_key)::text))));

CREATE POLICY "profiles_function_access" ON "public"."profiles"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "participant_activity_broadcast_receive" ON "realtime"."messages"
  FOR SELECT
  TO "authenticated"
  USING
    (((EXTENSION = 'broadcast'::text) AND (topic = ( SELECT realtime.topic() AS topic)) AND (( SELECT realtime.topic() AS topic) = ('user:'::text || (( SELECT auth.uid() AS
    uid))::text))));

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

COMMENT ON COLUMN "private"."external_offering_access"."external_invitation_id" IS 'Provider invitation ID for the current invitation attempt; acceptance must match this ID.';

COMMENT ON COLUMN "private"."external_offering_access"."external_user_handle" IS 'Current provider login or handle cached from verified membership (e.g. GitHub username). It may change and is not an identity key.';

COMMENT ON COLUMN "private"."external_offering_access"."external_user_id" IS 'Stable external provider account ID. It is bound after the invitation is accepted and is the identity key thereafter.';

COMMENT ON COLUMN "private"."external_platform_webhook_events"."payload" IS 'Parsed signed provider payload retained for audit and future event-specific handling; the worker re-fetches authoritative state.';

COMMENT ON COLUMN "private"."offering_access_settings"."enrollment_mode" IS 'How access requests are decided: staff approval, the roster allowlist, or closed.';

COMMENT ON COLUMN "private"."offering_access_settings"."membership_verification" IS 'Post-approval offering membership gate: external_membership requires the configured provider group; approval_only relies on first-party identity and request approval.';

COMMENT ON COLUMN "private"."offering_repository_provisioning"."external_repository_id" IS 'Stable provider repository ID; used instead of the mutable repository name for reconciliation.';

COMMENT ON COLUMN "private"."offering_repository_provisioning"."repository_name" IS 'Deterministic offering-specific repository name, normally submissions-<offering_key>-<user_handle>.';

COMMENT ON COLUMN "private"."offering_repository_provisioning"."repository_template_name" IS 'Snapshot of the public repository template name used for this job.';

COMMENT ON COLUMN "private"."offering_repository_provisioning"."repository_template_owner" IS 'Snapshot of the public repository template owner used for this job; it may differ from the target group.';

COMMENT ON COLUMN "private"."track_external_groups"."email_domain_enforced" IS 'Whether email invitation targets must match the configured domain suffixes.';

COMMENT ON COLUMN "private"."track_external_groups"."external_group_handle" IS 'Current provider group handle for diagnostics and display; external_group_id is authoritative.';

COMMENT ON COLUMN "private"."track_external_groups"."external_group_id" IS 'Stable provider group ID used for external membership verification when configured; the handle is only a display snapshot.';

COMMENT ON COLUMN "private"."track_external_groups"."invitation_retention_days" IS 'How long an unaccepted provider invitation remains locally recoverable.';

COMMENT ON COLUMN "private"."track_external_groups"."provider_issuer" IS 'Trusted identity namespace used to select verified profile facts for this provider target.';

COMMENT ON COLUMN "private"."track_external_groups"."provider_kind" IS 'Opaque provider adapter key used to route external membership and repository operations.';

COMMENT ON COLUMN "private"."track_external_groups"."repository_template_name" IS 'Provider repository name of the public template used for participant repositories.';

COMMENT ON COLUMN "private"."track_external_groups"."repository_template_owner" IS 'Provider owner of the public repository template; it may differ from the access group.';

COMMENT ON COLUMN "private"."track_releases"."artifact_ref" IS 'Immutable deployable artifact reference resolved by the compiler and deployment system.';

COMMENT ON COLUMN "public"."offerings"."offering_key" IS 'Immutable term or cohort key, unique within a track. Web routes append it to the track key; the stored value stays separate.';

COMMENT ON COLUMN "public"."offerings"."track_key" IS 'Immutable key of the reusable Git-authored track rendered for this offering.';

COMMENT ON COLUMN "public"."offerings"."track_release_id" IS 'Latest compiler release reached by this rolling offering. NULL means no compiler release has been published since the offering was created, so the web app follows deployed content by track_key. Non-archived offerings advance from NULL and between releases; archived offerings retain their final pointer. Task publication and scoring require a non-null value.';

COMMENT ON EXTENSION "pg_cron" IS 'Job scheduler for PostgreSQL';

COMMENT ON EXTENSION "pgmq" IS 'A lightweight message queue. Like AWS SQS and RSMQ but on Postgres.';

COMMENT ON FUNCTION "private"."claim_task_artifact_build"(uuid, uuid, integer) IS 'Claim a queued artifact build using the session-bound builder host and process lease.';

COMMENT ON FUNCTION "private"."claim_task_instance_cleanup"(uuid, uuid, integer) IS 'Claim one cleanup event on the worker that owns the resource.';

COMMENT ON FUNCTION "private"."claim_task_instance_provision"(uuid, uuid, integer) IS 'Claim or recover one fenced, idempotent instance provision operation.';

COMMENT ON FUNCTION "private"."complete_task_artifact_build"(uuid, uuid, text, text) IS 'Commit build provenance and promote only complete download-only generations; instance candidates remain pending.';

COMMENT ON FUNCTION "private"."complete_task_instance_cleanup"(uuid, uuid, uuid, uuid) IS 'Commit idempotent instance destruction; an already-missing instance is a worker success.';

COMMENT ON FUNCTION "private"."complete_task_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) IS 'Commit one verified instance readiness event and a non-secret connection descriptor.';

COMMENT ON FUNCTION "private"."configure_github_track"(text, text, text, text, text, text) IS 'Publisher-only, retry-safe admission of GitHub adapter configuration into the provider-neutral track target. The identity issuer is the exact Supabase GitHub issuer https://api.github.com. Exact retries are no-ops and this operation never retargets an existing configuration.';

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

COMMENT ON FUNCTION "private"."provision_teaching_offering"(text, text, text, uuid, timestamp with time zone, timestamp
  with time zone, text, private.offering_membership_verification, private.offering_status) IS 'Publisher-only, retry-safe registration of a course offering: private.provision_live_offering plus the membership verification chosen at creation. A retry with a different verification fails instead of changing it.';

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

COMMENT ON FUNCTION "public"."clear_my_activity"(bigint) IS 'Advance the authenticated participant clear cursor through one owned activity event.';

COMMENT ON FUNCTION "public"."extend_category_deadline"(text, text, timestamp with time zone, text, text, uuid) IS 'Owner/staff-only audited deadline extension; caller identity is derived from Auth.';

COMMENT ON FUNCTION "public"."get_my_learning_workspace"() IS 'Return the authenticated participant workspace projection without authored track content or verifier material.';

COMMENT ON FUNCTION "public"."get_my_offering_progress"(text) IS 'Return current offering totals, repricing stable completed stages using published points without rewriting award history.';

COMMENT ON FUNCTION "public"."get_my_task_download"(uuid, uuid) IS 'Authorize one participant-owned download from the current ready generation and return its private storage locator to the delivery layer.';

COMMENT ON FUNCTION "public"."get_my_task_generation"(uuid) IS 'Return only the authenticated participant current/pending generation summary.';

COMMENT ON FUNCTION "public"."get_my_task_instance"(uuid) IS 'Return one authorized instance record and a non-secret connection descriptor.';

COMMENT ON FUNCTION "public"."get_my_task_progress"(text, text) IS 'Return the task identity, current participant stage completion, points, bookmark state, deadline, and generation-lock summary.';

COMMENT ON FUNCTION "public"."get_my_task_submission"(uuid) IS 'Return one active participant own retained answer payload and latest review outcome.';

COMMENT ON FUNCTION "public"."get_my_task_workspace_status"(uuid) IS 'Return the authenticated participant lifecycle for generated files and an optional remote instance without exposing worker errors.';

COMMENT ON FUNCTION "public"."get_offering_task_submission"(text, uuid) IS 'Return one retained answer and latest review to an active owner/staff of the same offering.';

COMMENT ON FUNCTION "public"."list_my_activity"(bigint, integer) IS 'Return one bounded keyset page of the authenticated participant activity history.';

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

COMMENT ON TABLE "private"."external_platform_webhook_events" IS 'Durable, deduplicated provider webhook inbox; payloads are hints and never direct authorization.';

COMMENT ON TABLE "private"."ingress_hosts" IS 'Operator-managed ingress identities derived from dedicated PostgreSQL logins.';

COMMENT ON TABLE "private"."ingress_sessions" IS 'Durable idempotent admission reservations and independently leased relay observations.';

COMMENT ON TABLE "private"."ingress_tickets" IS 'One reusable opaque account ticket; plaintext is available only through owner-scoped HTTPS RPCs.';

COMMENT ON TABLE "private"."managed_worker_hosts" IS 'Immutable sandbox scope for managed participants on a track or its catalog and pinned source releases.';

COMMENT ON TABLE "private"."offering_access_settings" IS 'Teaching admission policy for one offering, created with the offering.';

COMMENT ON TABLE "private"."offering_announcements" IS 'Append-only dated announcements shown to active members of one offering.';

COMMENT ON TABLE "private"."offering_repository_provisioning" IS 'Durable idempotent outbox for one external submissions repository per offering and profile.';

COMMENT ON TABLE "private"."participant_activity_events" IS 'Immutable participant-visible offering and readiness history. Each event kind has a constrained relational target; Broadcast is derived delivery only.';

COMMENT ON TABLE "private"."participant_activity_inbox_states" IS 'One monotonic per-profile cursor hiding recent notifications without deleting activity history.';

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

COMMENT ON TABLE "private"."track_external_email_domains" IS 'Allowed email domain suffixes for invitations to a track.';

COMMENT ON TABLE "private"."track_external_groups" IS 'The trusted external provider group configured for each reusable track.';

COMMENT ON TABLE "private"."track_release_tasks" IS 'Exact task-version mappings included in one compiler release.';

COMMENT ON TABLE "private"."track_releases" IS 'Immutable Ainigma compiler outputs for reusable tracks.';

COMMENT ON TABLE "private"."tracks" IS 'Registered reusable tracks; the anchor for releases, task definitions and offerings.';

COMMENT ON TABLE "private"."worker_hosts" IS 'Dedicated worker logins. Instance workers need one offering or an explicit managed track binding.';

COMMENT ON TABLE "private"."worker_ingress_endpoints" IS 'Versioned worker transport endpoints; remote mTLS rows are disabled metadata only.';

COMMENT ON TABLE "public"."offerings" IS 'Operational offerings. Titles, navigation, and authored content remain in Git. Non-archived offerings follow successive compiler releases; a new offering may start without one and render the deployed web definition until the first release is published. Task publication still requires a concrete release.';

COMMENT ON TABLE "public"."profiles" IS 'Provider-neutral application identities. Authorization claims remain private.';

REVOKE ALL ON FUNCTION "private"."rational_sum"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."activate_offering_membership_from_request"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."activate_offering_membership_from_request"(uuid, text) TO "ainigma_maintenance";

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

REVOKE ALL ON FUNCTION "private"."build_offering_repository_name"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."builder_supports_track"(jsonb, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."can_download_task_object"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_download_task_object"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."can_upload_task_download_object"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_upload_task_download_object"(text, text) TO "ainigma_artifact_storage_uploader";

REVOKE ALL ON FUNCTION "private"."cancel_task_instance_generation"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."claim_next_task_work"(uuid, text, integer, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_next_task_work"(uuid, text, integer, jsonb) TO "ainigma_artifact_builder", "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."claim_offering_repository_provisioning"(integer, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_offering_repository_provisioning"(integer, uuid, uuid, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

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

REVOKE ALL ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."complete_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, uuid) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."complete_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, uuid)
  TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."complete_offering_repository_provisioning"(uuid, uuid, uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_offering_repository_provisioning"(uuid, uuid, uuid, text, text, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."complete_task_artifact_build"(uuid, uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_task_artifact_build"(uuid, uuid, text, text) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."complete_task_instance_cleanup"(uuid, uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_task_instance_cleanup"(uuid, uuid, uuid, uuid) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."complete_task_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_task_instance_provision"(uuid, uuid, uuid, uuid, text, text, text, integer) TO "ainigma_instance_worker";

REVOKE ALL ON FUNCTION "private"."configure_github_track"(text, text, text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."configure_github_track"(text, text, text, text, text, text) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."configure_task_instance_capacity"(integer, integer, integer, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."configure_task_instance_capacity"(integer, integer, integer, integer, integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."confirm_external_offering_access"(uuid, uuid, text, text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."confirm_external_offering_access"(uuid, uuid, text, text, text, text, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."consume_task_request_limit"(uuid, uuid, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."create_offering_access_settings"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_ingress_host_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_ingress_relay_side"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_profile_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."current_worker_host_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_category_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_task_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."emit_task_instance_cleanup"(uuid, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."end_task_execution"(uuid, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."enqueue_offering_repository_provisioning"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."enqueue_offering_repository_provisioning"(uuid, uuid) TO "ainigma_maintenance";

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

REVOKE ALL ON FUNCTION "private"."list_external_offering_access_to_reconcile"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."list_external_offering_access_to_reconcile"() TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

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

REVOKE ALL ON FUNCTION "private"."offering_access_state"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."parse_exact_fraction_input"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."parse_task_stage_input"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."pin_managed_offering"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."provision_live_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.offering_status) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."provision_live_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.offering_status)
  TO "ainigma_publisher";

REVOKE ALL
  ON FUNCTION "private"."provision_teaching_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.offering_membership_verification, private.offering_status)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."provision_teaching_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.offering_membership_verification, private.offering_status)
  TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_offering_tasks"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_offering_tasks"(text, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_task_ingress_policy"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_task_ingress_policy"(uuid, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_task_release"(text, uuid, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_task_release"(text, uuid, jsonb, uuid) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_track_release_tasks"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_track_release_tasks"(uuid, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."purge_task_submission_answers"(integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."purge_task_submission_answers"(integer) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."read_work"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."read_work"(text, jsonb) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."reap_ingress_sessions"(uuid, uuid, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reconcile_auth_identities"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reconcile_auth_identities"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."reconcile_auth_users"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reconcile_auth_users"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_completed_task_activity"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."record_external_offering_access_check_failure"(uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."record_external_offering_access_check_failure"(uuid, uuid, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_external_offering_access_invitation"(uuid, uuid, private.external_invitation_method, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."record_external_offering_access_invitation"(uuid, uuid, private.external_invitation_method, text, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_external_offering_access_membership_absence"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."record_external_offering_access_membership_absence"(uuid, uuid) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_external_offering_access_status"(uuid, uuid, private.external_offering_access_state, text) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."record_external_offering_access_status"(uuid, uuid, private.external_offering_access_state, text)
  TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_offering_access_granted_activity"() FROM PUBLIC;

REVOKE ALL
  ON FUNCTION
    "private"."record_offering_membership_event"(uuid, uuid, private.offering_membership_role, private.offering_membership_status, private.offering_membership_role,
    private.offering_membership_status, uuid, text)
  FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."record_offering_repository_provisioning_failure"(uuid, uuid, uuid, text, boolean) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."record_offering_repository_provisioning_failure"(uuid, uuid, uuid, text, boolean)
  TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."record_ready_repository_activity"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."record_ready_task_activity"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reduce_rational"(numeric, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."refresh_task_generation_locks"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_generated_task_verifier"(uuid, uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_generated_task_verifier"(uuid, uuid, text, text, uuid) TO "ainigma_artifact_builder";

REVOKE ALL ON FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_ingress_host"(uuid, name, text, bigint) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_managed_worker_host"(uuid, name, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_managed_worker_host"(uuid, name, text, text) TO "ainigma_maintenance";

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

REVOKE ALL ON FUNCTION "private"."reject_pending_access_requests"() FROM PUBLIC;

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

REVOKE ALL ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."request_auth_user_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."request_managed_task_generation"(uuid, uuid, uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."require_artifact_build_scope"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."require_offering"(text, private.offering_membership_role[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."require_worker_host"(private.worker_kind, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."reserve_ingress_connection"(bytea, uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."revoke_task_execution"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_external_invitation"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_offering_repository"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_task_instance_cleanup"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."score_task_answer"(uuid, uuid, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."send_participant_activity_broadcast"(uuid, bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."send_participant_activity_broadcast"(uuid, bigint) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."send_work"(text, jsonb, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."send_work"(text, jsonb, integer) TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."set_updated_at"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."set_worker_ingress_endpoint_enabled"(uuid, uuid, boolean) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."start_external_offering_access"(uuid) FROM PUBLIC;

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

REVOKE ALL ON FUNCTION "public"."add_offering_roster_allowlist_entry"(text, public.offering_roster_identifier_kind, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_offering_roster_allowlist_entry"(text, public.offering_roster_identifier_kind, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_offering_roster_allowlist_entry"(text, public.offering_roster_identifier_kind, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."approve_offering_access_requests"(text, uuid[]) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_offering_access_requests"(text, uuid[]) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_offering_access_requests"(text, uuid[]) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."clear_my_activity"(bigint) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."clear_my_activity"(bigint) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."clear_my_activity"(bigint) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."extend_category_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_category_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_category_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_ingress_connection_status"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_connection_status"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_connection_status"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_ingress_ticket"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_ticket"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_ingress_ticket"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_learning_workspace"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_learning_workspace"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_learning_workspace"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_offering_access_state"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_access_state"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_access_state"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_offering_membership"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_membership"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_membership"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_offering_progress"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_progress"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_progress"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_offering_repository"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_repository"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_offering_repository"(text) TO "authenticated";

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

REVOKE ALL ON FUNCTION "public"."list_available_offerings"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_available_offerings"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_available_offerings"() TO "anon", "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_activity"(bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_activity"(bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_activity"(bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_offering_access_requests"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_offering_access_requests"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_offering_access_requests"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_offerings"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_offerings"() TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_offerings"() TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_task_instances"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_task_instances"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_task_instances"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_offering_access_requests"(text, public.offering_access_request_status, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_access_requests"(text, public.offering_access_request_status, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_access_requests"(text, public.offering_access_request_status, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_offering_roster"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_roster"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_roster"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_offering_task_scores"(text, text, bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_task_scores"(text, text, bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_task_scores"(text, text, bigint, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_offering_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_offering_task_submissions"(text, text, timestamp WITH time zone, uuid, integer) TO "authenticated";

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

REVOKE ALL ON FUNCTION "public"."reject_offering_access_requests"(text, uuid[], text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."reject_offering_access_requests"(text, uuid[], text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."reject_offering_access_requests"(text, uuid[], text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_my_offering_repository"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_my_offering_repository"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_my_offering_repository"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_offering_access"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_offering_access"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_offering_access"(text, text) TO "authenticated";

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

REVOKE ALL ON FUNCTION "public"."set_offering_enrollment_mode"(text, public.offering_enrollment_mode) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_offering_enrollment_mode"(text, public.offering_enrollment_mode) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_offering_enrollment_mode"(text, public.offering_enrollment_mode) TO "authenticated";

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

GRANT SELECT, USAGE ON SEQUENCE "private"."category_deadline_events_id_seq" TO "ainigma_function_owner";

GRANT SELECT, USAGE ON SEQUENCE "private"."offering_membership_events_id_seq" TO "ainigma_function_owner";

GRANT SELECT, USAGE ON SEQUENCE "private"."participant_activity_events_event_id_seq" TO "ainigma_function_owner";

GRANT SELECT, USAGE ON SEQUENCE "private"."task_score_events_score_event_id_seq" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."auth_user_links" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."categories" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."category_deadline_events" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."category_participant_extensions" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."external_offering_access" TO "ainigma_function_owner", "ainigma_maintenance";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."external_platform_webhook_events" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."external_platform_webhook_events" TO "ainigma_maintenance";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."ingress_allowed_worker_endpoints" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."ingress_hosts" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."ingress_sessions" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."ingress_tickets" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."managed_ingress_grants" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."managed_offerings" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."managed_participants" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."managed_track_members" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."managed_worker_hosts" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."offering_access_requests" TO "ainigma_function_owner", "ainigma_maintenance";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."offering_access_settings" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."offering_announcements" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."offering_membership_events" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."offering_repository_provisioning" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."offering_roster_allowlist" TO "ainigma_function_owner", "ainigma_maintenance";

GRANT INSERT, SELECT ON TABLE "private"."participant_activity_events" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."participant_activity_inbox_states" TO "ainigma_function_owner";

GRANT SELECT ("task_version_id") ON TABLE "private"."prebuilt_task_images" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."profile_identifiers" TO "ainigma_function_owner";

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

GRANT SELECT ("domain_suffix") ON TABLE "private"."track_external_email_domains" TO "ainigma_external_provisioning_worker";

GRANT SELECT ("track_key") ON TABLE "private"."track_external_email_domains" TO "ainigma_external_provisioning_worker";

GRANT INSERT, SELECT ON TABLE "private"."track_external_email_domains" TO "ainigma_function_owner";

GRANT SELECT ("email_domain_enforced") ON TABLE "private"."track_external_groups" TO "ainigma_external_provisioning_worker";

GRANT SELECT ("track_key") ON TABLE "private"."track_external_groups" TO "ainigma_external_provisioning_worker";

GRANT INSERT, SELECT ON TABLE "private"."track_external_groups" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."track_release_tasks" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."track_releases" TO "ainigma_function_owner";

GRANT INSERT, SELECT ON TABLE "private"."tracks" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_hosts" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_ingress_endpoints" TO "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT ON TABLE "private"."worker_release_registrations" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_task_support" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."offering_memberships" TO "ainigma_function_owner";

GRANT SELECT ("id") ON TABLE "public"."offerings" TO "ainigma_external_provisioning_worker";

GRANT SELECT ("track_key") ON TABLE "public"."offerings" TO "ainigma_external_provisioning_worker";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."offerings" TO "ainigma_function_owner";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."profiles" TO "ainigma_function_owner";

REVOKE ALL ON TYPE "public"."offering_roster_identifier_kind" FROM PUBLIC;

GRANT USAGE ON TYPE "public"."offering_roster_identifier_kind" TO "authenticated";

GRANT SELECT ON TABLE "private"."active_participants" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."auth_identities" TO "ainigma_function_owner";

GRANT SELECT ON TABLE "private"."auth_users" TO "ainigma_function_owner";

SELECT cron.schedule_in_database('purge-external-platform-webhooks', '0 3 * * *', 'select private.purge_external_platform_webhook_events()', 'postgres', NULL, true);

CREATE DOMAIN "private"."sha256_hex" AS text CONSTRAINT "sha256_hex_check"
  CHECK (((VALUE IS NULL) OR private.valid_sha256_hex(VALUE)));

ALTER TABLE "private"."prebuilt_task_images"
  ADD COLUMN "image_digest" private.sha256_hex NOT NULL;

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

ALTER TABLE "private"."track_releases"
  ADD COLUMN "track_release_digest" private.sha256_hex NOT NULL;

ALTER TABLE "private"."worker_release_registrations"
  ADD COLUMN "release_digest" private.sha256_hex NOT NULL;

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

ALTER FUNCTION "private"."worker_builds_release"(uuid, uuid) OWNER TO "ainigma_function_owner";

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

ALTER FUNCTION "private"."worker_supports_task_version"(uuid, uuid) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."worker_builds_release"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."worker_supports_task_version"(uuid, uuid) FROM PUBLIC;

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

ALTER TABLE "private"."track_releases"
  ADD CONSTRAINT "track_releases_track_digest_unique" UNIQUE (track_key, track_release_digest);

ALTER TABLE "private"."worker_release_registrations"
  ADD CONSTRAINT "worker_release_registrations_pkey" PRIMARY KEY (worker_host_id, release_digest);

CREATE INDEX task_generation_artifacts_digest_idx ON private.task_generation_artifacts USING btree (artifact_digest);

CREATE INDEX worker_release_registrations_digest_idx ON private.worker_release_registrations USING btree (release_digest);
