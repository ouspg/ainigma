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
