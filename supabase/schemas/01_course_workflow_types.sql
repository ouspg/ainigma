-- Stable offering states are database types so every write path shares one
-- definition. Provider-specific values remain text for extensibility.
create type private.course_offering_status as enum (
  'draft',
  'published',
  'archived'
);

-- Public contract types are also authoritative for private storage. Keeping
-- one enum lets PostgREST decode typed RPC arguments without granting browser
-- roles access to the private schema.
create type public.course_enrollment_mode as enum (
  'approval_required',
  'allowlist_auto',
  'closed'
);

-- Controls whether an approved request still needs a membership proof from
-- the configured external platform. First-party SSO uses the approval-only
-- path; the default preserves the existing external-membership gate.
create type private.course_membership_verification as enum (
  'external_membership',
  'approval_only'
);

create type public.course_access_request_status as enum (
  'pending',
  'approved',
  'rejected',
  'cancelled'
);

-- What a person may do about one offering. The access request RPC and the
-- course page both read it from private.course_access_state, so the browser
-- never derives it from memberships and requests itself.
create type public.course_access_state as enum (
  'requestable',
  'enrollment_closed',
  'pending',
  'awaiting_external_access',
  'active',
  'suspended',
  'revoked'
);

-- The authenticated allowlist RPC accepts only identifier kinds that can
-- establish course-roster membership. Keep this narrower than the private
-- profile identifier enum, which also contains display-only provider handles.
create type public.course_roster_identifier_kind as enum (
  'email',
  'external_user_id',
  'student_identifier'
);

create type private.course_access_authorization_status as enum (
  'preauthorized',
  'not_preauthorized',
  'unverified'
);

create type private.course_membership_status as enum (
  'active',
  'suspended',
  'revoked'
);

-- Who ended a revoked membership. Course staff decided, so only they can
-- restore it; a lapsed external group membership is a fact the learner can
-- correct by requesting access again.
create type private.course_membership_revocation_source as enum (
  'course_staff',
  'external_provider'
);

create type private.course_membership_role as enum (
  'owner',
  'instructor',
  'learner'
);

-- Opaque adapter keys remain extensible values rather than an enum. The domain
-- centralizes the storage boundary so adding or renaming a provider format does
-- not require copying the same length and identifier checks across tables.
create domain private.external_provider_kind as text
check (
  value = btrim(value)
  and value ~ '^[a-z][a-z0-9_-]{0,63}$'
);

create domain private.course_definition_key as text
check (
  value ~ '^[a-z][a-z0-9-]{2,63}$'
);

create domain private.course_offering_key as text
check (
  value ~ '^[a-z][a-z0-9-]{2,127}$'
);

create domain private.external_provider_issuer as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 255
  and value !~ '[[:space:]]'
);

create domain private.external_provider_opaque_id as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 255
);

create domain private.external_provider_group_handle as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 255
);

create domain private.repository_template_owner as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 255
  and value !~ '[[:space:]]'
);

create domain private.repository_template_name as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 100
  and value !~ '[[:space:]]'
);

-- Free-text audit reasons and terminal explanations share one bound.
create domain private.reason_text as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 2000
);

create domain private.normalized_identifier_value as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 512
);

-- A 32-byte SHA-256 or HMAC-SHA-256 digest.
create domain private.sha256_digest as bytea
check (octet_length(value) = 32);

-- An operator label for a registered host.
create domain private.host_label as text
check (value = btrim(value) and char_length(value) between 1 and 128);

-- The database LOGIN role a registered host connects as.
create domain private.database_login_role as name
check (
  value::text = btrim(value::text)
  and value::text !~ '[[:space:]]'
  and char_length(value::text) between 1 and 63
);

-- A Unix user id, as reported by a peer credential check.
create domain private.unix_uid as bigint
check (value between 0 and 4294967295);

-- A host name or address a client connects to: no whitespace or control characters.
create domain private.network_host as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 255
  and value !~ '[[:cntrl:][:space:]]'
);

create domain private.network_port as integer
check (value between 1 and 65535);

-- A PGMQ message id; its receipt is the message's read count, a positive integer.
create domain private.queue_message_id as bigint
check (value > 0);

create domain private.positive_integer as integer
check (value > 0);

create domain private.nonnegative_integer as integer
check (value >= 0);

-- Authored score fractions stay deliberately small at the boundary. Derived
-- fractions use arbitrary-precision numeric components so summing unrelated
-- denominators never introduces floating-point rounding or bigint overflow.
create domain private.exact_fraction_numerator as integer
check (value between 0 and 1000000000);

create domain private.exact_fraction_denominator as integer
check (value between 1 and 1000000000);

create domain private.assignment_weight as integer
check (value between 0 and 1000000);

create type private.exact_fraction_input as (
  numerator private.exact_fraction_numerator,
  denominator private.exact_fraction_denominator
);

create type private.rational_value as (
  numerator numeric,
  denominator numeric
);

-- The answer byte bound is shared by publication input and stored contracts.
create domain private.assignment_answer_byte_limit as integer
check (value between 1 and 65536);

create type private.assignment_progress_status as enum (
  'not_started', 'in_progress', 'completed'
);

create domain private.assignment_key as text
check (
  value = btrim(value)
  and value ~ '^[a-z][a-z0-9_-]{2,127}$'
);

create domain private.assignment_group_key as text
check (
  value = btrim(value)
  and value ~ '^[a-z][a-z0-9_-]{1,63}$'
);

create domain private.assignment_subpart_key as text
check (
  value = btrim(value)
  and value ~ '^[a-z][a-z0-9_-]{0,63}$'
);

-- Learner-visible download metadata is validated independently from private
-- object locators. Names are one safe filename segment; media types are plain
-- type/subtype values without parameters.
create domain private.assignment_download_name as text
check (
  value = btrim(value)
  and octet_length(value) between 1 and 255
  and value not in ('.', '..')
  and position('/' in value) = 0
  and position(chr(92) in value) = 0
  and value !~ '[[:cntrl:]]'
);

create domain private.assignment_download_media_type as text
check (
  value = btrim(value)
  and octet_length(value) between 3 and 255
  and value ~ '^[A-Za-z0-9][A-Za-z0-9!#$%&''*+.^_`|~-]*/[A-Za-z0-9][A-Za-z0-9!#$%&''*+.^_`|~-]*$'
);

-- Keep the SemVer grammar in one function because worker range expressions
-- validate the same version token after removing their comparison operator.
create function private.valid_assignment_semver(p_value text)
returns boolean
language sql immutable set search_path = ''
as $function$
  select coalesce(
    p_value = pg_catalog.btrim(p_value)
    and pg_catalog.char_length(p_value) between 5 and 255
    and p_value ~ '^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?$',
    false
  );
$function$;

create function private.valid_sha256_hex(p_value text)
returns boolean
language sql immutable set search_path = ''
as $function$
  select coalesce(p_value ~ '^[0-9a-f]{64}$', false);
$function$;

create domain private.sha256_hex as text
check (value is null or private.valid_sha256_hex(value));

create domain private.assignment_semver as text
check (
  value is null or private.valid_assignment_semver(value)
);

create domain private.assignment_semver_range as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 255
  and value !~ '[[:cntrl:]]'
);

create domain private.assignment_capability as text
check (
  value = btrim(value)
  and value ~ '^[a-z][a-z0-9:_-]{0,63}$'
);

create domain private.assignment_idempotency_key as text
check (
  value = btrim(value)
  and char_length(value) between 8 and 128
  and value !~ '[[:space:]]'
);

create type private.assignment_backend as enum (
  'static',
  'artifact',
  'instance'
);

create type private.assignment_subpart_type as enum (
  'learner_answer',
  'shared_answer',
  'bookmark'
);

create type private.assignment_verifier_kind as enum (
  'shared',
  'generated'
);

create type private.assignment_grading_mode as enum (
  'automatic',
  'manual'
);

create type private.assignment_normalizer as enum (
  'exact-v1',
  'trim-v1'
);

create type private.assignment_availability as enum (
  'draft',
  'enabled',
  'disabled'
);

create type private.worker_kind as enum (
  'artifact_builder',
  'instance_worker'
);

create type private.worker_host_status as enum (
  'active',
  'draining',
  'disabled'
);

create type private.assignment_generation_status as enum (
  'pending',
  'ready',
  'failed',
  'cancelled',
  'superseded'
);

create type private.assignment_generation_slot as enum (
  'current',
  'pending'
);

create type private.assignment_verifier_algorithm as enum (
  'hmac-sha256-v1'
);

create type private.assignment_verifier_pepper_status as enum (
  'active',
  'retired'
);

create type private.assignment_submission_verdict as enum (
  'correct',
  'incorrect',
  'invalid_format',
  'verifier_error',
  'submitted_for_review'
);

create type private.assignment_grading_event_kind as enum (
  'award',
  'revoke',
  'restore',
  'review'
);

create type private.assignment_progress_source as enum (
  'verification',
  'manual_review'
);

-- API projections include bookmark completion, but durable grading progress
-- deliberately cannot: bookmark state has its own table and evidence model.
create type private.assignment_completion_source as enum (
  'bookmark',
  'verification',
  'manual_review'
);

create type private.assignment_generation_operation_kind as enum (
  'build_assignment_artifact',
  'provision_instance'
);

create type private.assignment_generation_operation_status as enum (
  'queued',
  'claimed',
  'completed',
  'failed',
  'cancelled'
);

create type private.assignment_generation_output_kind as enum (
  'download',
  'instruction_data'
);

create type private.assignment_instance_state as enum (
  'provisioning',
  'ready',
  'cleanup_pending',
  'stopped'
);

-- Learner-facing projection shared by generated files and optional instance
-- orchestration. This is a public contract type because browser RPCs return
-- it; private worker states remain implementation details.
create type public.assignment_workspace_state as enum (
  'not_started',
  'building',
  'waiting_for_capacity',
  'provisioning',
  'ready',
  'stopping',
  'stopped',
  'failed'
);

create type private.assignment_instance_control_kind as enum (
  'stop',
  'restart'
);

create type private.assignment_instance_control_status as enum (
  'queued',
  'claimed',
  'completed',
  'cancelled'
);

create type private.external_course_access_state as enum (
  'not_started',
  'invitation_pending',
  'sso_required',
  'active',
  'failed',
  'revoked'
);

create type private.external_invitation_method as enum (
  'email',
  'external_user_id'
);
