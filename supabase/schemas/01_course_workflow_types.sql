-- Stable offering states are database types so every write path shares one
-- definition. Provider-specific values remain text for extensibility.
create type private.course_offering_status as enum (
  'draft',
  'published',
  'archived'
);

create type private.course_enrollment_mode as enum (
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

create type private.course_access_request_status as enum (
  'pending',
  'approved',
  'rejected',
  'cancelled'
);

create type private.course_membership_status as enum (
  'active',
  'suspended',
  'revoked'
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

create domain private.normalized_identifier_value as text
check (
  value = btrim(value)
  and char_length(value) between 1 and 512
);

create domain private.positive_integer as integer
check (value > 0);

create domain private.nonnegative_integer as integer
check (value >= 0);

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

create domain private.assignment_semver as text
check (
  value = btrim(value)
  and char_length(value) between 5 and 255
  and value ~ '^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?$'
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
  'vm'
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
  'vm_worker'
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
  'verifier_error'
);

create type private.assignment_grading_event_kind as enum (
  'award',
  'revoke',
  'restore'
);

create type private.assignment_progress_source as enum (
  'verification'
);

create type private.assignment_generation_operation_kind as enum (
  'build_assignment_artifact',
  'provision_vm'
);

create type private.assignment_generation_operation_status as enum (
  'queued',
  'claimed',
  'completed',
  'failed',
  'cancelled'
);

create type private.assignment_vm_instance_state as enum (
  'provisioning',
  'running',
  'stopping',
  'unknown',
  'cleanup_pending',
  'stopped'
);

create type private.assignment_vm_desired_state as enum (
  'running',
  'stop_requested',
  'cleanup_requested',
  'stopped'
);

create type private.assignment_vm_observed_state as enum (
  'provisioning',
  'running',
  'stopping',
  'stopped',
  'unknown',
  'missing'
);

create type private.assignment_vm_cleanup_state as enum (
  'not_needed',
  'pending',
  'confirmed'
);

create type private.assignment_vm_control_kind as enum (
  'stop',
  'restart'
);

create type private.assignment_vm_control_status as enum (
  'queued',
  'claimed',
  'completed',
  'failed',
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
