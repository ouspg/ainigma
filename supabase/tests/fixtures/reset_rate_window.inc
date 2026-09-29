-- Unit scenarios below exercise grading independently of wall-clock pacing.
-- Reset only the private limiter ledger between scenarios; production functions
-- and immutable grading evidence stay intact. Everything rolls back with the test.
create function pg_temp.reset_submission_window()
returns void
language sql security definer set search_path = ''
as $$
  delete from private.assignment_request_limits where scope_key like 'submission:%';
$$;
