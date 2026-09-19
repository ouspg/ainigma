SET local check_function_bodies = off;

REVOKE ALL ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) FROM "postgres";

ALTER FUNCTION "private"."purge_external_platform_webhook_events"(interval) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) TO "ainigma_function_owner";

REVOKE ALL ON TABLE "private"."external_platform_webhook_events" FROM "ainigma_function_owner";

GRANT DELETE, INSERT, SELECT, UPDATE ON TABLE "private"."external_platform_webhook_events" TO "ainigma_function_owner";
