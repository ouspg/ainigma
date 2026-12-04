-- Types used only by Ainigma's teaching layer: offering access settings,
-- access requests, rosters, external provider groups and repository templates.

-- Public contract types are also authoritative for private storage. Keeping
-- one enum lets PostgREST decode typed RPC arguments without granting browser
-- roles access to the private schema.
create type public.offering_enrollment_mode as enum (
  'approval_required',
  'allowlist_auto',
  'closed'
);

-- Controls whether an approved request still needs a membership proof from
-- the configured external platform. First-party SSO uses the approval-only
-- path; the default preserves the existing external-membership gate.
create type private.offering_membership_verification as enum (
  'external_membership',
  'approval_only'
);

create type public.offering_access_request_status as enum (
  'pending',
  'approved',
  'rejected',
  'cancelled'
);

-- What a person may do about one offering. The access request RPC and the
-- offering page both read it from private.offering_access_state, so the browser
-- never derives it from memberships and requests itself.
create type public.offering_access_state as enum (
  'requestable',
  'enrollment_closed',
  'pending',
  'awaiting_external_access',
  'active',
  'suspended',
  'revoked'
);

-- The authenticated allowlist RPC accepts only identifier kinds that can
-- establish offering-roster membership. Keep this narrower than the private
-- profile identifier enum, which also contains display-only provider handles.
create type public.offering_roster_identifier_kind as enum (
  'email',
  'external_user_id',
  'student_identifier'
);

create type private.offering_access_authorization_status as enum (
  'preauthorized',
  'not_preauthorized',
  'unverified'
);

-- Opaque adapter keys remain extensible values rather than an enum. The domain
-- centralizes the storage boundary so adding or renaming a provider format does
-- not require copying the same length and identifier checks across tables.
create domain private.external_provider_kind as text
check (
  value = btrim(value)
  and value ~ '^[a-z][a-z0-9_-]{0,63}$'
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

create type private.external_offering_access_state as enum (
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
