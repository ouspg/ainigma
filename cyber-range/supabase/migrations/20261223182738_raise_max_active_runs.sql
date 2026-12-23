SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION private.range_evaluation_policy()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT
   '{"max_tasks": 64, "max_trials": 100, "max_active_runs": 8, "max_repetitions": 20, "max_configurations": 8, "max_iteration_limit": 1000000, "max_timeout_seconds": 3600}'::jsonb
  AS jsonb;
END;
