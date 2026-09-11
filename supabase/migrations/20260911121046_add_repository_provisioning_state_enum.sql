CREATE TYPE "private"."repository_provisioning_state" AS ENUM (
  'queued',
  'provisioning',
  'retry_wait',
  'ready',
  'blocked'
);

GRANT USAGE ON TYPE "private"."repository_provisioning_state" TO "postgres";
