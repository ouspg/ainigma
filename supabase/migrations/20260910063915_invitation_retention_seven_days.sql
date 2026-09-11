ALTER TABLE "private"."course_definition_external_groups"
  ALTER COLUMN "invitation_retention_days" SET DEFAULT 7;

COMMENT ON COLUMN "private"."course_definition_external_groups"."invitation_retention_days" IS 'How long an unaccepted provider invitation remains locally recoverable; defaults to the provider seven-day invitation lifetime.';
