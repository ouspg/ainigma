CREATE TYPE "private"."course_access_decision_source" AS ENUM (
  'owner',
  'allowlist'
);

CREATE TYPE "private"."course_membership_event_kind" AS ENUM (
  'created',
  'transitioned'
);

CREATE TYPE "private"."course_roster_allowlist_status" AS ENUM (
  'active',
  'revoked'
);

CREATE TYPE "private"."profile_identifier_kind" AS ENUM (
  'email',
  'external_user_id',
  'external_user_handle',
  'student_identifier'
);

CREATE DOMAIN "private"."course_roster_identifier_kind" AS private.profile_identifier_kind CONSTRAINT "course_roster_identifier_kind_check"
  CHECK
    ((VALUE = ANY (ARRAY['email'::private.profile_identifier_kind, 'external_user_id'::private.profile_identifier_kind, 'student_identifier'::private.profile_identifier_kind])));

GRANT USAGE ON TYPE "private"."course_roster_identifier_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."course_access_decision_source" TO "postgres";

GRANT USAGE ON TYPE "private"."course_membership_event_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."course_roster_allowlist_status" TO "postgres";

GRANT USAGE ON TYPE "private"."profile_identifier_kind" TO "postgres";
