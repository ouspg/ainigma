-- Raw answer payloads are independently purgeable. Immutable submissions,
-- grading events, and progress projections remain after this cleanup.

create function private.purge_assignment_submission_answers(
  p_limit integer default 1000
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_limit integer;
  v_deleted integer;
begin
  v_limit := coalesce(p_limit, 1000);
  if v_limit < 1 or v_limit > 10000 then
    raise sqlstate 'PT400' using message = 'invalid_retention_batch_size';
  end if;

  with candidates as (
    select answer.submission_id
    from private.assignment_submission_answers as answer
    join private.assignment_submissions as submission
      on submission.submission_id = answer.submission_id
    where submission.answer_retention_until <= clock_timestamp()
    order by submission.answer_retention_until, answer.submission_id
    limit v_limit
  )
  delete from private.assignment_submission_answers as answer
  using candidates
  where answer.submission_id = candidates.submission_id;

  get diagnostics v_deleted = row_count;
  return v_deleted;
end
$function$;

comment on function private.purge_assignment_submission_answers(integer) is
  'Bounded maintenance purge of raw/normalized answer payloads; immutable grading evidence survives.';
