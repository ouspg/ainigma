SET local check_function_bodies = off;

REVOKE ALL ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) FROM "ainigma_maintenance";

GRANT EXECUTE ON FUNCTION "private"."purge_external_platform_webhook_events"(interval) TO "ainigma_maintenance";
