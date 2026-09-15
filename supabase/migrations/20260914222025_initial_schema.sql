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

CREATE OR REPLACE FUNCTION private.request_auth_user_id()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT auth.uid()
  AS uid;
END;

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
  p_queue   text,
  p_message jsonb
)
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || p_queue)) is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('queue:' || p_queue, 0));
    perform pgmq.create(p_queue);
  end if;
  return pgmq.send(p_queue, p_message);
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

ALTER TABLE "private"."course_membership_events"
  ADD CONSTRAINT "course_membership_events_shape_check"
    CHECK
    ((((event_kind = 'created'::private.course_membership_event_kind) AND (previous_role IS NULL) AND (previous_status IS NULL)) OR ((event_kind =
    'transitioned'::private.course_membership_event_kind) AND (previous_role IS NOT NULL) AND (previous_status IS NOT NULL))));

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

ALTER TABLE "public"."course_memberships"
  ADD CONSTRAINT "course_memberships_access_request_fk" FOREIGN KEY (created_from_access_request_id) REFERENCES private.course_access_requests(id) ON DELETE RESTRICT;

ALTER TABLE "public"."course_memberships"
  ADD CONSTRAINT "course_memberships_owner_status_check" CHECK (((role <> 'owner'::private.course_membership_role) OR (status = 'active'::private.course_membership_status)));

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

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_course_definition_fkey" FOREIGN KEY (course_id, course_definition_key) REFERENCES public.courses(id, course_definition_key)
    ON DELETE RESTRICT;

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

CREATE INDEX auth_user_links_profile_id_idx ON private.auth_user_links USING btree (profile_id);

CREATE INDEX course_access_requests_course_status_idx ON private.course_access_requests USING btree (course_id, status, requested_at);

CREATE UNIQUE INDEX course_access_requests_pending_uidx ON private.course_access_requests USING btree (course_id, requester_profile_id)
  WHERE (status = 'pending'::private.course_access_request_status);

CREATE INDEX course_definition_external_groups_group_id_idx ON private.course_definition_external_groups USING btree (external_group_id);

CREATE INDEX course_definition_releases_latest_idx ON private.course_definition_releases USING btree (course_definition_key, created_at DESC, id);

CREATE INDEX course_membership_events_course_created_idx ON private.course_membership_events USING btree (course_id, created_at DESC);

CREATE INDEX course_membership_events_profile_created_idx ON private.course_membership_events USING btree (profile_id, created_at DESC);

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

CREATE TRIGGER course_definition_releases_reject_mutation
  BEFORE DELETE OR UPDATE ON private.course_definition_releases
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER course_membership_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.course_membership_events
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

CREATE TRIGGER courses_set_updated_at
  BEFORE UPDATE ON public.courses
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER profiles_set_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE POLICY "course_access_requests_function_access" ON "private"."course_access_requests"
  FOR ALL
  TO "ainigma_function_owner", "ainigma_maintenance"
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

COMMENT ON FUNCTION "private"."unique_active_profile_identifier"(uuid, private.profile_identifier_kind, text) IS 'Returns one active profile identifier only when the requested provider fact is unambiguous.';

COMMENT ON TABLE "private"."course_definition_external_email_domains" IS 'Allowed email domain suffixes for invitations to a course definition.';

COMMENT ON TABLE "private"."course_definition_external_groups" IS 'The trusted external provider group configured for each reusable course definition.';

COMMENT ON TABLE "private"."course_definition_releases" IS 'Immutable Ainigma compiler outputs for reusable course definitions.';

COMMENT ON TABLE "private"."course_repository_provisioning" IS 'Durable idempotent outbox for one external submissions repository per offering and profile.';

COMMENT ON TABLE "private"."external_platform_webhook_events" IS 'Durable, deduplicated provider webhook inbox; payloads are hints and never direct authorization.';

COMMENT ON TABLE "public"."courses" IS 'Operational course offerings. Titles, navigation, and authored content remain in Git.';

COMMENT ON TABLE "public"."profiles" IS 'Provider-neutral application identities. Authorization claims remain private.';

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

REVOKE ALL ON FUNCTION "private"."advance_open_course_offerings_to_release"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."advance_open_course_offerings_to_release"(uuid) TO "ainigma_maintenance";

REVOKE ALL
  ON FUNCTION "private"."branch_course_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.course_membership_verification)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."branch_course_offering"(text, uuid, text, uuid, timestamp WITH time zone, timestamp WITH time zone, text, private.course_membership_verification)
  TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."can_view_profile"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."can_view_profile"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_course_repository_provisioning"(integer, uuid, uuid, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_invitation"(text, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."complete_course_repository_provisioning"(uuid, uuid, uuid, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_course_repository_provisioning"(uuid, uuid, uuid, text, text, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."complete_external_invitation"(uuid, uuid, bigint, integer, text, text, text, boolean) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."complete_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, uuid) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "private"."complete_external_platform_webhook"(private.external_provider_kind, private.external_webhook_delivery_id, uuid)
  TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."confirm_external_course_access"(uuid, uuid, text, text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."confirm_external_course_access"(uuid, uuid, text, text, text, text, text) TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."current_profile_id"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."current_profile_id"() TO "authenticated";

REVOKE ALL ON FUNCTION "private"."enqueue_course_repository_provisioning"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."enqueue_course_repository_provisioning"(uuid, uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."ensure_auth_user_profile"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."ensure_auth_user_profile"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."finish_work"(text, bigint, integer, integer) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."handle_auth_identity_changed"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."handle_auth_user_created"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."has_course_role"(uuid, private.course_membership_role[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."has_course_role"(uuid, private.course_membership_role[]) TO "authenticated";

REVOKE ALL ON FUNCTION "private"."list_external_course_access_to_reconcile"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."list_external_course_access_to_reconcile"() TO "ainigma_external_provisioning_worker", "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."lock_work"(text, bigint, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."lock_work"(text, bigint, integer) TO "ainigma_function_owner", "postgres";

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

REVOKE ALL ON FUNCTION "private"."register_course_definition_release"(text, text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_course_definition_release"(text, text, text, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."reject_mutation"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."reject_mutation"() TO "postgres";

REVOKE ALL ON FUNCTION "private"."report_identity_anomalies"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."report_identity_anomalies"() TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."repository_provisioning_identity"(uuid, uuid, uuid) TO "ainigma_external_provisioning_worker";

REVOKE ALL ON FUNCTION "private"."request_auth_user_id"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."request_auth_user_id"() TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."schedule_course_repository"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."schedule_external_invitation"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."send_work"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."send_work"(text, jsonb) TO "ainigma_function_owner", "postgres";

REVOKE ALL ON FUNCTION "private"."set_updated_at"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."set_updated_at"() TO "postgres";

REVOKE ALL ON FUNCTION "private"."start_external_course_access"(uuid) FROM PUBLIC;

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

REVOKE ALL ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."add_course_roster_allowlist_entry"(text, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."approve_course_access_requests"(text, uuid[]) TO "authenticated";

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

REVOKE ALL ON FUNCTION "public"."list_course_roster"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_course_roster"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_roster"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_course_roster"(text) TO "authenticated";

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

REVOKE ALL ON FUNCTION "public"."request_course_access"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_course_access"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_course_access"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_course_access"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_my_course_repository"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_my_course_repository"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_my_course_repository"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_my_course_repository"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."update_my_profile"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."update_my_profile"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."update_my_profile"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."update_my_profile"(text) TO "authenticated";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_external_provisioning_worker";

GRANT USAGE ON SCHEMA "private" TO "ainigma_external_provisioning_worker";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_maintenance";

GRANT USAGE ON SCHEMA "private" TO "ainigma_maintenance";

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

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."course_memberships" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "public"."course_memberships" TO "postgres";

GRANT SELECT ("course_definition_key") ON TABLE "public"."courses" TO "ainigma_external_provisioning_worker";

GRANT SELECT ("id") ON TABLE "public"."courses" TO "ainigma_external_provisioning_worker";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."courses" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "public"."courses" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "public"."profiles" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "public"."profiles" TO "postgres";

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

GRANT SELECT ON TABLE "private"."auth_identities" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."auth_identities" TO "postgres";

GRANT SELECT ON TABLE "private"."auth_users" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."auth_users" TO "postgres";

SELECT cron.schedule_in_database('purge-external-platform-webhooks', '0 3 * * *', 'select private.purge_external_platform_webhook_events()', 'postgres', NULL, true);
