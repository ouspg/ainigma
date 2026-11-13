SET local check_function_bodies = off;

REVOKE ALL ON FUNCTION "private"."reject_mutation"() FROM "postgres";

REVOKE ALL ON FUNCTION "private"."request_auth_user_id"() FROM "postgres";

REVOKE ALL ON FUNCTION "private"."set_updated_at"() FROM "postgres";

DROP POLICY "course_announcements_function_access" ON "private"."course_announcements";

DROP POLICY "external_platform_webhook_function_access" ON "private"."external_platform_webhook_events";

DROP POLICY "course_memberships_function_owner_access" ON "public"."course_memberships";

DROP POLICY "courses_function_owner_access" ON "public"."courses";

DROP POLICY "profiles_function_owner_access" ON "public"."profiles";

ALTER FUNCTION "private"."reject_mutation"() OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."request_auth_user_id"() OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."set_updated_at"() OWNER TO "ainigma_function_owner";

ALTER POLICY "course_access_requests_function_access" ON "private"."course_access_requests" TO "ainigma_function_owner";

CREATE POLICY "course_access_requests_maintenance_access" ON "private"."course_access_requests"
  FOR ALL
  TO "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_announcements_function_access" ON "private"."course_announcements"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

ALTER POLICY "course_repository_provisioning_function_access" ON "private"."course_repository_provisioning" TO "ainigma_function_owner";

CREATE POLICY "course_repository_provisioning_maintenance_access" ON "private"."course_repository_provisioning"
  FOR ALL
  TO "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

ALTER POLICY "course_roster_allowlist_function_access" ON "private"."course_roster_allowlist" TO "ainigma_function_owner";

CREATE POLICY "course_roster_allowlist_maintenance_access" ON "private"."course_roster_allowlist"
  FOR ALL
  TO "ainigma_maintenance"
  USING (true)
  WITH CHECK (true);

ALTER POLICY "external_course_access_function_access" ON "private"."external_course_access" TO "ainigma_function_owner";

CREATE POLICY "external_course_access_maintenance_access" ON "private"."external_course_access"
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

CREATE POLICY "course_memberships_function_access" ON "public"."course_memberships"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "courses_function_access" ON "public"."courses"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "profiles_function_access" ON "public"."profiles"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."reject_mutation"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "private"."reject_mutation"() TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."set_updated_at"() FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "private"."set_updated_at"() TO "ainigma_function_owner";
