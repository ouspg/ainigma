ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_definition_key_check";

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_group_id_check";

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_org_slug_check";

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_provider_issuer_check";

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_repository_template_name_chec";

ALTER TABLE "private"."course_definition_external_groups"
  DROP CONSTRAINT "course_definition_external_groups_repository_template_owner_che";

ALTER TABLE "private"."course_definition_releases"
  DROP CONSTRAINT "course_definition_releases_definition_key_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_attempt_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_group_handle_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_group_id_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_repository_id_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_repository_template_name_check";

ALTER TABLE "private"."course_repository_provisioning"
  DROP CONSTRAINT "course_repository_provisioning_repository_template_owner_check";

ALTER TABLE "private"."course_roster_allowlist"
  DROP CONSTRAINT "course_roster_allowlist_issuer_check";

ALTER TABLE "private"."course_roster_allowlist"
  DROP CONSTRAINT "course_roster_allowlist_scheme_check";

ALTER TABLE "private"."course_roster_allowlist"
  DROP CONSTRAINT "course_roster_allowlist_value_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_group_handle_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_invitation_id_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_invitation_target_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_membership_absences_check";

ALTER TABLE "private"."external_course_access"
  DROP CONSTRAINT "external_course_access_user_id_check";

ALTER TABLE "private"."external_platform_webhook_events"
  DROP CONSTRAINT "external_platform_webhook_attempt_check";

ALTER TABLE "private"."profile_identifiers"
  DROP CONSTRAINT "profile_identifiers_issuer_check";

ALTER TABLE "private"."profile_identifiers"
  DROP CONSTRAINT "profile_identifiers_normalized_value_check";

ALTER TABLE "private"."profile_identifiers"
  DROP CONSTRAINT "profile_identifiers_provider_identity_id_check";

ALTER TABLE "private"."profile_identifiers"
  DROP CONSTRAINT "profile_identifiers_scheme_version_check";

ALTER TABLE "public"."courses"
  DROP CONSTRAINT "courses_course_definition_key_check";

CREATE DOMAIN "private"."course_definition_key" AS text CONSTRAINT "course_definition_key_check"
  CHECK ((VALUE ~ '^[a-z][a-z0-9-]{2,63}$'::text));

CREATE DOMAIN "private"."external_provider_group_handle" AS text CONSTRAINT "external_provider_group_handle_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255))));

CREATE DOMAIN "private"."external_provider_issuer" AS text CONSTRAINT "external_provider_issuer_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:space:]]'::text)));

CREATE DOMAIN "private"."external_provider_opaque_id" AS text CONSTRAINT "external_provider_opaque_id_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255))));

CREATE DOMAIN "private"."nonnegative_integer" AS integer CONSTRAINT "nonnegative_integer_check"
  CHECK ((VALUE >= 0));

CREATE DOMAIN "private"."normalized_identifier_value" AS text CONSTRAINT "normalized_identifier_value_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 512))));

CREATE DOMAIN "private"."positive_integer" AS integer CONSTRAINT "positive_integer_check"
  CHECK ((VALUE > 0));

CREATE DOMAIN "private"."repository_template_name" AS text CONSTRAINT "repository_template_name_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 100)) AND (VALUE !~ '[[:space:]]'::text)));

CREATE DOMAIN "private"."repository_template_owner" AS text CONSTRAINT "repository_template_owner_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_groups_definition_key_check" CHECK (((course_definition_key)::private.course_definition_key IS NOT NULL));

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_groups_group_id_check" CHECK (((external_group_id)::private.external_provider_opaque_id IS NOT NULL));

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_groups_org_slug_check" CHECK (((external_group_handle)::private.external_provider_group_handle IS NOT NULL));

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_groups_provider_issuer_check" CHECK (((provider_issuer)::private.external_provider_issuer IS NOT NULL));

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_groups_repository_template_name_chec" CHECK (((repository_template_name)::private.repository_template_name IS NOT NULL));

ALTER TABLE "private"."course_definition_external_groups"
  ADD CONSTRAINT "course_definition_external_groups_repository_template_owner_che" CHECK (((repository_template_owner)::private.repository_template_owner IS NOT NULL));

ALTER TABLE "private"."course_definition_releases"
  ADD CONSTRAINT "course_definition_releases_definition_key_check" CHECK (((course_definition_key)::private.course_definition_key IS NOT NULL));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_attempt_check" CHECK (((attempt_count)::private.nonnegative_integer IS NOT NULL));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_group_handle_check" CHECK (((external_group_handle)::private.external_provider_group_handle IS NOT NULL));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_group_id_check" CHECK (((external_group_id)::private.external_provider_opaque_id IS NOT NULL));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_repository_id_check" CHECK (((external_repository_id IS NULL) OR ((external_repository_id)::private.external_provider_opaque_id IS
    NOT NULL)));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_repository_template_name_check" CHECK (((repository_template_name)::private.repository_template_name IS NOT NULL));

ALTER TABLE "private"."course_repository_provisioning"
  ADD CONSTRAINT "course_repository_provisioning_repository_template_owner_check" CHECK (((repository_template_owner)::private.repository_template_owner IS NOT NULL));

ALTER TABLE "private"."course_roster_allowlist"
  ADD CONSTRAINT "course_roster_allowlist_issuer_check" CHECK (((identifier_issuer)::private.external_provider_issuer IS NOT NULL));

ALTER TABLE "private"."course_roster_allowlist"
  ADD CONSTRAINT "course_roster_allowlist_scheme_check" CHECK (((identifier_scheme_version)::private.positive_integer IS NOT NULL));

ALTER TABLE "private"."course_roster_allowlist"
  ADD CONSTRAINT "course_roster_allowlist_value_check" CHECK (((normalized_identifier_value)::private.normalized_identifier_value IS NOT NULL));

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_group_handle_check" CHECK (((external_group_handle IS NULL) OR ((external_group_handle)::private.external_provider_group_handle IS
    NOT NULL)));

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_group_id_check" CHECK (((external_group_id IS NULL) OR ((external_group_id)::private.external_provider_opaque_id IS NOT NULL)));

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_invitation_id_check" CHECK (((external_invitation_id IS NULL) OR ((external_invitation_id)::private.external_provider_opaque_id IS
    NOT NULL)));

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_invitation_target_check" CHECK (((invitation_target IS NULL) OR ((invitation_target)::private.normalized_identifier_value IS NOT NULL)));

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_membership_absences_check" CHECK (((consecutive_membership_absences)::private.nonnegative_integer IS NOT NULL));

ALTER TABLE "private"."external_course_access"
  ADD CONSTRAINT "external_course_access_user_id_check" CHECK (((external_user_id IS NULL) OR ((external_user_id)::private.external_provider_opaque_id IS NOT NULL)));

ALTER TABLE "private"."external_platform_webhook_events"
  ADD CONSTRAINT "external_platform_webhook_attempt_check" CHECK (((attempt_count)::private.nonnegative_integer IS NOT NULL));

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_issuer_check" CHECK (((issuer)::private.external_provider_issuer IS NOT NULL));

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_normalized_value_check" CHECK (((normalized_value)::private.normalized_identifier_value IS NOT NULL));

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_provider_identity_id_check" CHECK (((provider_identity_id IS NULL) OR ((provider_identity_id)::private.external_provider_opaque_id IS
    NOT NULL)));

ALTER TABLE "private"."profile_identifiers"
  ADD CONSTRAINT "profile_identifiers_scheme_version_check" CHECK (((scheme_version)::private.positive_integer IS NOT NULL));

ALTER TABLE "public"."courses"
  ADD CONSTRAINT "courses_course_definition_key_check" CHECK (((course_definition_key)::private.course_definition_key IS NOT NULL));

GRANT USAGE ON TYPE "private"."course_definition_key" TO "postgres";

GRANT USAGE ON TYPE "private"."external_provider_group_handle" TO "postgres";

GRANT USAGE ON TYPE "private"."external_provider_issuer" TO "postgres";

GRANT USAGE ON TYPE "private"."external_provider_opaque_id" TO "postgres";

GRANT USAGE ON TYPE "private"."nonnegative_integer" TO "postgres";

GRANT USAGE ON TYPE "private"."normalized_identifier_value" TO "postgres";

GRANT USAGE ON TYPE "private"."positive_integer" TO "postgres";

GRANT USAGE ON TYPE "private"."repository_template_name" TO "postgres";

GRANT USAGE ON TYPE "private"."repository_template_owner" TO "postgres";
