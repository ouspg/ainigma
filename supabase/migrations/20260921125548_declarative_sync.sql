SET local check_function_bodies = off;

REVOKE ALL
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status)
  FROM "ainigma_maintenance";

COMMENT ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp with time zone, timestamp
  with time zone, text, private.course_membership_verification, private.course_offering_status) IS 'Temporary publisher-only bootstrap for a published offering that follows deployed web content. It intentionally leaves course_definition_release_id NULL; Auth user creation remains outside SQL, and assignment publication remains release-backed.';

REVOKE ALL
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status)
  FROM "ainigma_publisher";

GRANT EXECUTE
  ON FUNCTION "private"."provision_live_course_offering"(text, text, text, uuid, timestamp WITH time zone, timestamp
    WITH time zone, text, private.course_membership_verification, private.course_offering_status)
  TO "ainigma_publisher";
