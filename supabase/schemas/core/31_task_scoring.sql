-- Verifier material, immutable submission verdicts, retained answer payloads,
-- append-only scoring evidence, and the current verified-stage projection.

create table private.task_verifier_peppers (
  pepper_key_id uuid primary key default gen_random_uuid(),
  vault_secret_id uuid not null unique,
  algorithm private.task_verifier_algorithm not null default 'hmac-sha256-v1',
  status private.task_verifier_pepper_status not null default 'active',
  created_at timestamptz not null default clock_timestamp(),
  retired_at timestamptz,
  constraint task_verifier_peppers_lifecycle_check check (
    (status = 'active' and retired_at is null)
    or (status = 'retired' and retired_at is not null)
  )
);

create index task_verifier_peppers_active_idx
  on private.task_verifier_peppers (status, created_at desc);

create function private.active_task_verifier_pepper()
returns uuid
language sql stable set search_path = ''
begin atomic
  select pepper_key_id from private.task_verifier_peppers where status = 'active'
  order by created_at desc, pepper_key_id desc limit 1;
end;

create function private.register_task_verifier_pepper(
  p_vault_secret_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_pepper_key_id uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('task-key:' || p_vault_secret_id::text, 0));
  if exists (select 1 from private.task_flag_keys where vault_secret_id = p_vault_secret_id) then
    raise sqlstate 'PT409' using message = 'task_key_conflict';
  end if;
  if p_vault_secret_id is null
    or not exists (
      select 1
      from vault.decrypted_secrets as secret
      where secret.id = p_vault_secret_id
    )
  then
    raise sqlstate 'PT404' using message = 'vault_secret_not_found';
  end if;

  insert into private.task_verifier_peppers (vault_secret_id)
  values (p_vault_secret_id)
  on conflict (vault_secret_id) do nothing
  returning pepper_key_id into v_pepper_key_id;

  if v_pepper_key_id is null then
    select pepper.pepper_key_id
    into strict v_pepper_key_id
    from private.task_verifier_peppers as pepper
    where pepper.vault_secret_id = p_vault_secret_id;
  end if;

  return v_pepper_key_id;
end
$function$;

create function private.normalize_task_answer(
  p_normalizer private.task_normalizer,
  p_answer text
)
returns text
language plpgsql
immutable
strict
set search_path = ''
as $function$
begin
  return case p_normalizer
    when 'exact-v1' then p_answer
    when 'trim-v1' then btrim(p_answer)
  end;
end
$function$;

create function private.task_hmac_digest(
  p_pepper_key_id uuid,
  p_normalized_answer text
)
returns bytea
language sql
stable
security definer
set search_path = ''
begin atomic
  select extensions.hmac(
    p_normalized_answer,
    secret.decrypted_secret,
    'sha256'
  )
  from private.task_verifier_peppers as pepper
  join vault.decrypted_secrets as secret
    on secret.id = pepper.vault_secret_id
  where pepper.pepper_key_id = p_pepper_key_id
    and pepper.algorithm = 'hmac-sha256-v1';
end;

-- Compare all 32 bytes of these fixed-width HMACs. No branch or index
-- depends on which bytes differ, including when the first byte is wrong.
create function private.task_digest_matches(p_left private.sha256_digest, p_right private.sha256_digest)
returns boolean
language plpgsql immutable strict set search_path = ''
as $function$
declare
  v_difference integer := 0;
begin
  for i in 0..31 loop
    v_difference := v_difference | (get_byte(p_left, i) # get_byte(p_right, i));
  end loop;
  return v_difference = 0;
end
$function$;

create function private.task_submission_fingerprint(
  p_pepper_key_id uuid,
  p_context text,
  p_answer text
)
returns bytea
language sql
stable
security definer
set search_path = ''
begin atomic
  select private.task_hmac_digest(
    p_pepper_key_id,
    p_context || pg_catalog.chr(31) || p_answer
  );
end;

create table private.task_verifiers (
  verifier_id uuid primary key default gen_random_uuid(),
  verifier_kind private.task_verifier_kind not null,
  task_version_id uuid not null,
  stage_id uuid not null,
  stage_key private.task_stage_key not null,
  generation_id uuid,
  profile_id uuid,
  task_id uuid,
  offering_id uuid,
  pepper_key_id uuid not null,
  algorithm private.task_verifier_algorithm not null,
  expected_digest private.sha256_digest not null,
  created_at timestamptz not null default clock_timestamp(),
  constraint task_verifiers_version_fkey foreign key (task_version_id)
    references private.task_versions (id) on delete restrict,
  constraint task_verifiers_stage_fkey foreign key (stage_id, task_version_id, stage_key)
    references private.task_version_stages (id, task_version_id, stage_key) on delete restrict,
  constraint task_verifiers_generation_fkey foreign key (generation_id, profile_id, task_id, offering_id, task_version_id)
    references private.task_generations (generation_id, profile_id, task_id, offering_id, task_version_id) on delete restrict,
  constraint task_verifiers_pepper_fkey foreign key (pepper_key_id)
    references private.task_verifier_peppers (pepper_key_id) on delete restrict,
  constraint task_verifiers_scope_check check (
    (
      verifier_kind = 'shared'
      and generation_id is null
      and profile_id is null
      and task_id is null
      and offering_id is null
    )
    or (
      verifier_kind = 'generated'
      and generation_id is not null
      and profile_id is not null
      and task_id is not null
      and offering_id is not null
    )
  ),
  constraint task_verifiers_id_tuple_unique unique (verifier_id, stage_id)
);

create unique index task_verifiers_shared_uidx
  on private.task_verifiers (task_version_id, stage_id)
  where verifier_kind = 'shared';
create unique index task_verifiers_generated_uidx
  on private.task_verifiers (generation_id, stage_id)
  where verifier_kind = 'generated';

create index task_verifiers_stage_idx
  on private.task_verifiers (task_version_id, stage_key);

create index task_verifiers_history_idx
  on private.task_verifiers (profile_id, task_id, stage_key)
  where verifier_kind = 'generated';

-- Shared verifiers are version-scoped and never retain the expected answer.
-- The caller is a publisher; the secret lookup and digest operation remain in
-- the function-owner boundary.
create function private.register_shared_task_verifier(
  p_task_version_id uuid,
  p_stage_key text,
  p_expected_answer text,
  p_pepper_key_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_stage private.task_version_stages%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.task_verifiers%rowtype;
  v_verifier_id uuid;
begin
  if p_expected_answer is null then
    raise sqlstate 'PT400' using message = 'expected_answer_required';
  end if;

  select stage.*
  into v_stage
  from private.task_version_stages as stage
  where stage.task_version_id = p_task_version_id
    and stage.stage_key = p_stage_key;

  if not found
    or v_stage.scoring_mode <> 'automatic'
    or v_stage.verifier_kind <> 'shared'
    or v_stage.stage_type = 'bookmark'
  then
    raise sqlstate 'PT404' using message = 'task_stage_not_found';
  end if;

  if octet_length(p_expected_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_task_answer(
    v_stage.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_stage.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.task_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.task_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  -- Compute a second digest before publication so a malformed Vault or crypto
  -- result cannot create a verifier that can never be self-tested.
  if v_expected_digest <> private.task_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  insert into private.task_verifiers (
    verifier_kind,
    task_version_id,
    stage_id,
    stage_key,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'shared',
    v_stage.task_version_id,
    v_stage.id,
    v_stage.stage_key,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (task_version_id, stage_id) where verifier_kind = 'shared'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.task_verifiers as verifier
    where verifier.verifier_kind = 'shared'
      and verifier.task_version_id = v_stage.task_version_id
      and verifier.stage_id = v_stage.id;

    if v_existing.pepper_key_id <> p_pepper_key_id
      or v_existing.algorithm <> 'hmac-sha256-v1'
      or v_existing.expected_digest <> v_expected_digest
    then
      raise sqlstate 'PT409' using message = 'shared_verifier_conflict';
    end if;

    v_verifier_id := v_existing.verifier_id;
  end if;

  return v_verifier_id;
end
$function$;

create table private.task_submissions (
  submission_id uuid primary key default gen_random_uuid(),
  profile_id uuid not null,
  task_id uuid not null,
  offering_id uuid not null,
  task_version_id uuid not null,
  generation_id uuid not null,
  stage_id uuid not null,
  stage_key private.task_stage_key not null,
  idempotency_key private.task_idempotency_key not null,
  fingerprint_pepper_key_id uuid not null,
  submission_fingerprint private.sha256_digest not null,
  verdict private.task_submission_verdict not null,
  verifier_id uuid,
  attempt_number private.positive_integer not null,
  credit_awarded_numerator numeric not null default 0,
  credit_awarded_denominator numeric not null default 1,
  points_awarded_numerator numeric not null default 0,
  points_awarded_denominator numeric not null default 1,
  submitted_at timestamptz not null default clock_timestamp(),
  answer_retention_until timestamptz not null,
  constraint task_submissions_id_tuple_unique unique (
    submission_id,
    profile_id,
    task_id,
    offering_id
  ),
  constraint task_submissions_membership_fkey foreign key (
    offering_id,
    profile_id
  ) references public.offering_memberships (offering_id, profile_id) on delete restrict,
  constraint task_submissions_generation_fkey foreign key (generation_id, profile_id, task_id, offering_id, task_version_id)
    references private.task_generations (generation_id, profile_id, task_id, offering_id, task_version_id) on delete restrict,
  constraint task_submissions_stage_fkey foreign key (stage_id, task_version_id, stage_key)
    references private.task_version_stages (id, task_version_id, stage_key) on delete restrict,
  constraint task_submissions_verifier_fkey foreign key (verifier_id, stage_id)
    references private.task_verifiers (verifier_id, stage_id) on delete restrict,
  constraint task_submissions_fingerprint_pepper_fkey foreign key (fingerprint_pepper_key_id)
    references private.task_verifier_peppers (pepper_key_id) on delete restrict,
  constraint task_submissions_idempotency_unique unique (
    profile_id,
    task_id,
    idempotency_key
  ),
  constraint task_submissions_verdict_shape_check check (
    (
      verdict in ('correct', 'incorrect')
      and verifier_id is not null
    )
    or (
      verdict in ('invalid_format', 'verifier_error', 'submitted_for_review')
      and verifier_id is null
    )
  ),
  constraint task_submissions_credit_check check (
    private.valid_credit_rational(credit_awarded_numerator, credit_awarded_denominator)
    and (verdict = 'correct' or credit_awarded_numerator = 0)
  ),
  constraint task_submissions_points_check check (
    private.valid_reduced_rational(points_awarded_numerator, points_awarded_denominator)
    and (verdict = 'correct' or points_awarded_numerator = 0)
  )
);

create index task_submissions_offering_created_idx
  on private.task_submissions (offering_id, submitted_at desc, submission_id desc);
create index task_submissions_participant_task_idx
  on private.task_submissions (profile_id, task_id, stage_key, attempt_number desc);
create index task_submissions_answer_retention_idx
  on private.task_submissions (answer_retention_until, submission_id);

create table private.task_submission_answers (
  submission_id uuid primary key,
  profile_id uuid not null,
  task_id uuid not null,
  offering_id uuid not null,
  submitted_answer text not null,
  normalized_answer text,
  created_at timestamptz not null default clock_timestamp(),
  constraint task_submission_answers_submission_fkey foreign key (
    submission_id,
    profile_id,
    task_id,
    offering_id
  ) references private.task_submissions (
    submission_id,
    profile_id,
    task_id,
    offering_id
  ) on delete cascade,
  constraint task_submission_answers_raw_length_check check (
    octet_length(submitted_answer) <= 65536
  ),
  constraint task_submission_answers_normalized_length_check check (
    normalized_answer is null or octet_length(normalized_answer) <= 65536
  )
);

create index task_submission_answers_retention_idx
  on private.task_submission_answers (created_at, submission_id);

create trigger task_submissions_reject_mutation
before update or delete on private.task_submissions
for each row execute function private.reject_mutation();

create function private.validate_task_submission_scoring_mode()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_scoring_mode private.task_scoring_mode;
begin
  select stage.scoring_mode
  into v_scoring_mode
  from private.task_version_stages as stage
  where stage.id = new.stage_id
    and stage.task_version_id = new.task_version_id
    and stage.stage_key = new.stage_key;

  if not found then
    return new;
  end if;

  if (
    v_scoring_mode = 'manual'
    and new.verdict not in ('submitted_for_review', 'invalid_format')
  ) or (
    v_scoring_mode = 'automatic'
    and new.verdict = 'submitted_for_review'
  ) then
    raise check_violation using message = 'task_submission_scoring_mode_mismatch';
  end if;

  return new;
end
$function$;

create trigger task_submissions_validate_scoring_mode
before insert on private.task_submissions
for each row execute function private.validate_task_submission_scoring_mode();

create table private.task_score_events (
  score_event_id bigint generated always as identity primary key,
  event_kind private.task_score_event_kind not null default 'solve',
  profile_id uuid not null,
  task_id uuid not null,
  offering_id uuid not null,
  task_version_id uuid not null,
  generation_id uuid not null,
  stage_id uuid not null,
  stage_key private.task_stage_key not null,
  source_submission_id uuid,
  attempt_number private.positive_integer not null,
  credit_numerator numeric not null,
  credit_denominator numeric not null,
  points_awarded_numerator numeric not null,
  points_awarded_denominator numeric not null,
  reviewer_profile_id uuid,
  reviewer_role private.offering_membership_role,
  review_completed boolean,
  feedback text,
  idempotency_key private.task_idempotency_key,
  reason private.reason_text,
  created_at timestamptz not null default clock_timestamp(),
  constraint task_score_events_membership_fkey foreign key (
    offering_id,
    profile_id
  ) references public.offering_memberships (offering_id, profile_id) on delete restrict,
  constraint task_score_events_generation_fkey foreign key (generation_id, profile_id, task_id, offering_id, task_version_id)
    references private.task_generations (generation_id, profile_id, task_id, offering_id, task_version_id) on delete restrict,
  constraint task_score_events_stage_fkey foreign key (stage_id, task_version_id, stage_key)
    references private.task_version_stages (id, task_version_id, stage_key) on delete restrict,
  constraint task_score_events_submission_fkey foreign key (
    source_submission_id,
    profile_id,
    task_id,
    offering_id
  ) references private.task_submissions (
    submission_id,
    profile_id,
    task_id,
    offering_id
  ) on delete restrict,
  constraint task_score_events_reviewer_membership_fkey foreign key (
    offering_id,
    reviewer_profile_id
  ) references public.offering_memberships (offering_id, profile_id) on delete restrict,
  constraint task_score_events_review_shape_check check (
    (
      event_kind = 'review'
      and source_submission_id is not null
      and reviewer_profile_id is not null
      and reviewer_role in ('owner', 'staff')
      and review_completed is not null
      and idempotency_key is not null
      and reason is null
    )
    or (
      event_kind <> 'review'
      and reviewer_profile_id is null
      and reviewer_role is null
      and review_completed is null
      and feedback is null
      and idempotency_key is null
    )
  ),
  constraint task_score_events_credit_check check (
    private.valid_credit_rational(credit_numerator, credit_denominator)
    and (event_kind <> 'solve' or (credit_numerator = 1 and credit_denominator = 1))
    and (event_kind <> 'review' or review_completed or credit_numerator = 0)
  ),
  constraint task_score_events_points_check check (
    private.valid_reduced_rational(points_awarded_numerator, points_awarded_denominator)
    and (event_kind <> 'review' or review_completed or points_awarded_numerator = 0)
  ),
  constraint task_score_events_feedback_check check (
    feedback is null
    or (
      pg_catalog.btrim(feedback) <> ''
      and pg_catalog.char_length(feedback) <= 10000
      and pg_catalog.octet_length(feedback) <= 65536
    )
  )
);

create unique index task_score_events_solve_uidx
  on private.task_score_events (profile_id, task_id, stage_key)
  where event_kind = 'solve';

create unique index task_score_events_review_idempotency_uidx
  on private.task_score_events (reviewer_profile_id, offering_id, idempotency_key)
  where event_kind = 'review';

create index task_score_events_offering_created_idx
  on private.task_score_events (offering_id, created_at desc, score_event_id desc);
create index task_score_events_participant_task_idx
  on private.task_score_events (profile_id, task_id, stage_id, score_event_id);
create index task_score_events_submission_review_idx
  on private.task_score_events (source_submission_id, score_event_id desc)
  where event_kind = 'review';
create index task_score_events_stage_review_idx
  on private.task_score_events (
    profile_id,
    task_id,
    stage_key,
    score_event_id desc
  ) where event_kind = 'review';
create index task_score_events_reviewer_membership_idx
  on private.task_score_events (offering_id, reviewer_profile_id)
  where reviewer_profile_id is not null;

create function private.validate_task_score_event()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_submission private.task_submissions%rowtype;
  v_reviewer_role private.offering_membership_role;
  v_reviewer_status private.offering_membership_status;
  v_offering_status private.offering_status;
  v_current_task_version_id uuid;
  v_current_stage_id uuid;
  v_current_max_points private.rational_value;
  v_expected_credit private.rational_value;
begin
  if new.event_kind <> 'review' then
    return new;
  end if;

  select submission.*
  into v_submission
  from private.task_submissions as submission
  where submission.submission_id = new.source_submission_id;

  if not found or row(
    new.profile_id,
    new.task_id,
    new.offering_id,
    new.task_version_id,
    new.generation_id,
    new.stage_id,
    new.stage_key,
    new.attempt_number
  ) is distinct from row(
    v_submission.profile_id,
    v_submission.task_id,
    v_submission.offering_id,
    v_submission.task_version_id,
    v_submission.generation_id,
    v_submission.stage_id,
    v_submission.stage_key,
    v_submission.attempt_number
  ) then
    raise check_violation using message = 'task_review_submission_mismatch';
  end if;

  select membership.role,
         membership.status,
         offering.status,
         task.task_version_id,
         current_stage.id
  into v_reviewer_role,
       v_reviewer_status,
       v_offering_status,
       v_current_task_version_id,
       v_current_stage_id
  from public.offerings as offering
  join public.offering_memberships as membership
    on membership.offering_id = offering.id
   and membership.profile_id = new.reviewer_profile_id
  join private.tasks as task
    on task.id = new.task_id
   and task.offering_id = offering.id
  join private.task_version_stages as current_stage
    on current_stage.task_version_id = task.task_version_id
   and current_stage.task_definition_id = task.task_definition_id
   and current_stage.task_key = task.task_key
   and current_stage.stage_key = new.stage_key
  where offering.id = new.offering_id;

  if not found
    or v_reviewer_status <> 'active'
    or v_reviewer_role not in ('owner', 'staff')
    or new.reviewer_role <> v_reviewer_role
    or v_offering_status = 'archived'
  then
    raise check_violation using message = 'task_review_contract_mismatch';
  end if;

  v_current_max_points := private.task_version_stage_points(
    v_current_task_version_id,
    v_current_stage_id,
    1,
    1
  );

  if new.points_awarded_numerator * (v_current_max_points).denominator
    > (v_current_max_points).numerator * new.points_awarded_denominator
  then
    raise check_violation using message = 'task_review_contract_mismatch';
  end if;

  v_expected_credit := case
    when not new.review_completed
      then row(0::numeric, 1::numeric)::private.rational_value
    when (v_current_max_points).numerator = 0
      then row(1::numeric, 1::numeric)::private.rational_value
    else private.reduce_rational(
      new.points_awarded_numerator * (v_current_max_points).denominator,
      new.points_awarded_denominator * (v_current_max_points).numerator
    )
  end;

  if new.credit_numerator <> (v_expected_credit).numerator
    or new.credit_denominator <> (v_expected_credit).denominator
  then
    raise check_violation using message = 'task_review_contract_mismatch';
  end if;

  return new;
end
$function$;

create trigger task_score_events_validate
before insert on private.task_score_events
for each row execute function private.validate_task_score_event();

create trigger task_score_events_reject_mutation
before update or delete on private.task_score_events
for each row execute function private.reject_mutation();

create table private.task_stage_progress (
  profile_id uuid not null,
  task_id uuid not null,
  offering_id uuid not null,
  task_version_id uuid not null,
  stage_id uuid not null,
  stage_key private.task_stage_key not null,
  source private.task_progress_source not null default 'solve',
  source_generation_id uuid not null,
  source_score_event_id bigint not null,
  credit_numerator numeric not null,
  credit_denominator numeric not null,
  completed_at timestamptz not null default clock_timestamp(),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint task_stage_progress_pkey primary key (profile_id, task_id, stage_key),
  constraint task_stage_progress_membership_fkey foreign key (
    offering_id,
    profile_id
  ) references public.offering_memberships (offering_id, profile_id) on delete restrict,
  constraint task_stage_progress_generation_fkey foreign key (source_generation_id, profile_id, task_id, offering_id, task_version_id)
    references private.task_generations (generation_id, profile_id, task_id, offering_id, task_version_id) on delete restrict,
  constraint task_stage_progress_stage_fkey foreign key (stage_id, task_version_id, stage_key)
    references private.task_version_stages (id, task_version_id, stage_key) on delete restrict,
  constraint task_stage_progress_score_event_fkey foreign key (source_score_event_id)
    references private.task_score_events (score_event_id) on delete restrict,
  constraint task_stage_progress_credit_check check (
    private.valid_credit_rational(credit_numerator, credit_denominator)
    and (
      source = 'review'
      or (credit_numerator = 1 and credit_denominator = 1)
    )
  )
);

create index task_stage_progress_offering_profile_idx
  on private.task_stage_progress (offering_id, profile_id, task_id, stage_key);

create function private.task_version_stage_points(
  p_task_version_id uuid,
  p_stage_id uuid,
  p_credit_numerator numeric,
  p_credit_denominator numeric
)
returns private.rational_value
language sql stable set search_path = ''
as $function$
  select private.weighted_points(
    version.points_numerator,
    version.points_denominator,
    stage.weight,
    weights.total_weight,
    p_credit_numerator,
    p_credit_denominator
  )
  from private.task_versions as version
  join private.task_version_stages as stage
    on stage.task_version_id = version.id
   and stage.task_definition_id = version.task_definition_id
   and stage.task_key = version.task_key
   and stage.id = p_stage_id
  cross join lateral (
    select sum(weight)::numeric as total_weight
    from private.task_version_stages
    where task_version_id = version.id
  ) as weights
  where version.id = p_task_version_id;
$function$;

-- One projection of current scoring rules onto durable completion. Stored
-- credit ratios are reweighted through the offering's current immutable
-- task version, so release advancement and rollback are deterministic.
create function private.task_stage_scores(
  p_profile_id uuid, p_offering_id uuid, p_task_id uuid default null
)
returns table (
  task_id uuid, stage_id uuid, stage_key private.task_stage_key,
  stage_type private.task_stage_type, is_required boolean, weight integer,
  available_points_numerator numeric, available_points_denominator numeric,
  earned_points_numerator numeric, earned_points_denominator numeric, completed boolean,
  completion_source private.task_completion_source,
  bookmarked boolean, generation_locked boolean, has_activity boolean
)
language sql stable set search_path = ''
as $function$
  with contracts as (
    select task.id as task_id,
           task.offering_id,
           task.task_definition_id,
           task.task_key,
           version.points_numerator,
           version.points_denominator,
           stage.id as stage_id,
           stage.stage_key,
           stage.stage_type,
           stage.is_required,
           stage.weight,
           sum(stage.weight) over (partition by task.id) as total_weight
    from private.tasks as task
    join private.task_versions as version
      on version.id = task.task_version_id
     and version.task_definition_id = task.task_definition_id
     and version.task_key = task.task_key
    join private.task_version_stages as stage
      on stage.task_version_id = task.task_version_id
     and stage.task_definition_id = task.task_definition_id
     and stage.task_key = task.task_key
    where task.offering_id = p_offering_id
      and (p_task_id is null or task.id = p_task_id)
  )
  select contract.task_id, contract.stage_id, contract.stage_key,
    contract.stage_type, contract.is_required, contract.weight::integer,
    (available).numerator, (available).denominator,
    (earned).numerator, (earned).denominator,
    case when contract.stage_type = 'bookmark' then coalesce(bookmark.completed, false)
      else progress.profile_id is not null end,
    (case when contract.stage_type = 'bookmark' and bookmark.completed then 'bookmark'
      when contract.stage_type <> 'bookmark' and progress.profile_id is not null
        then progress.source::text end)::private.task_completion_source,
    coalesce(bookmark.completed, false), state.generation_locked_at is not null,
    state.started_at is not null or progress.profile_id is not null or bookmark.profile_id is not null
  from contracts as contract
  left join private.task_stage_progress as progress
    on progress.profile_id = p_profile_id and progress.task_id = contract.task_id
   and progress.stage_key = contract.stage_key
  left join private.task_bookmarks as bookmark
    on bookmark.profile_id = p_profile_id and bookmark.task_id = contract.task_id
   and bookmark.stage_key = contract.stage_key
   and bookmark.task_definition_id = contract.task_definition_id
  left join private.task_participant_states as state
    on state.profile_id = p_profile_id and state.task_id = contract.task_id
   and state.offering_id = contract.offering_id
  cross join lateral private.weighted_points(
    contract.points_numerator,
    contract.points_denominator,
    contract.weight,
    contract.total_weight,
    1,
    1
  ) as available
  cross join lateral private.weighted_points(
    contract.points_numerator,
    contract.points_denominator,
    contract.weight,
    contract.total_weight,
    coalesce(progress.credit_numerator, 0),
    coalesce(progress.credit_denominator, 1)
  ) as earned;
$function$;

-- One projection of a submission: its automatic scoring, the participant's current
-- credit for the stage and the latest staff review. Every participant and staff
-- submission RPC reads it, so both see the same numbers. Raw answers stay
-- behind the offering-scoped SECURITY DEFINER wrappers.
create view private.task_submission_details
with (security_invoker = true)
as
select submission.submission_id,
       submission.profile_id,
       submission.task_id,
       submission.offering_id,
       task.task_key,
       version.task_version,
       submission.stage_key,
       submitted_stage.scoring_mode,
       submission.verdict,
       submission.points_awarded_numerator::numeric as automatic_points_awarded_numerator,
       submission.points_awarded_denominator::numeric as automatic_points_awarded_denominator,
       submission.attempt_number::integer as attempt_number,
       submission.generation_id,
       answer.submitted_answer,
       answer.submission_id is not null as answer_available,
       submission.submitted_at,
       progress.profile_id is not null as current_completed,
       coalesce(current_points.numerator, 0) as current_points_awarded_numerator,
       coalesce(current_points.denominator, 1) as current_points_awarded_denominator,
       progress.source::text::private.task_completion_source as completion_source,
       review.score_event_id as review_event_id,
       review.review_completed,
       review.credit_numerator as review_credit_numerator,
       review.credit_denominator as review_credit_denominator,
       review.points_awarded_numerator as review_points_awarded_numerator,
       review.points_awarded_denominator as review_points_awarded_denominator,
       review.feedback as review_feedback,
       review.reviewer_profile_id,
       review.reviewer_role,
       review.created_at as reviewed_at
from private.task_submissions as submission
join private.task_versions as version
  on version.id = submission.task_version_id
join private.task_version_stages as submitted_stage
  on submitted_stage.id = submission.stage_id
 and submitted_stage.task_version_id = submission.task_version_id
 and submitted_stage.stage_key = submission.stage_key
join private.tasks as task
  on task.id = submission.task_id
 and task.offering_id = submission.offering_id
left join private.task_version_stages as current_stage
  on current_stage.task_version_id = task.task_version_id
 and current_stage.task_definition_id = task.task_definition_id
 and current_stage.task_key = task.task_key
 and current_stage.stage_key = submission.stage_key
left join private.task_submission_answers as answer
  on answer.submission_id = submission.submission_id
 and answer.profile_id = submission.profile_id
 and answer.task_id = submission.task_id
 and answer.offering_id = submission.offering_id
left join private.task_stage_progress as progress
  on progress.profile_id = submission.profile_id
 and progress.task_id = submission.task_id
 and progress.offering_id = submission.offering_id
 and progress.stage_key = submission.stage_key
left join lateral private.task_version_stage_points(
  task.task_version_id,
  current_stage.id,
  coalesce(progress.credit_numerator, 0),
  coalesce(progress.credit_denominator, 1)
) as current_points on true
left join lateral (
  select event_row.*
  from private.task_score_events as event_row
  where event_row.event_kind = 'review'
    and event_row.source_submission_id = submission.submission_id
  order by event_row.score_event_id desc
  limit 1
) as review on true;

-- Shared by answer submission and publication-time lock refresh. Completion
-- follows stable keys, while the required set follows the offering contract.
create function private.task_required_answers_complete(
  p_task_id uuid,
  p_profile_id uuid
)
returns boolean
language sql
stable
set search_path = ''
begin atomic
  select count(*) > 0 and bool_and(score.completed)
  from private.tasks as task
  cross join lateral private.task_stage_scores(p_profile_id, task.offering_id, task.id) as score
  where task.id = p_task_id and score.is_required
    and score.stage_type in ('generated_answer', 'shared_answer');
end;

create trigger task_stage_progress_set_updated_at
before update on private.task_stage_progress
for each row execute function private.set_updated_at();

comment on table private.task_verifier_peppers is
  'Opaque references to Vault secrets; plaintext pepper values never enter the application schema.';
comment on table private.task_verifiers is
  'HMAC verifier material scoped to one shared version/stage or one generated participant generation.';
comment on table private.task_submissions is
  'Immutable non-answer verdict and context evidence with durable idempotency and keyed fingerprint.';
comment on table private.task_submission_answers is
  'Separately retained raw/normalized answer payloads subject to bounded cleanup.';
comment on table private.task_score_events is
  'Append-only solve and staff review evidence; it contains no submitted or expected answer.';
comment on table private.task_stage_progress is
  'Current completion and score projection; append-only scoring evidence remains authoritative history.';
comment on function private.register_task_verifier_pepper(uuid) is
  'Register an opaque Vault secret reference without exposing Vault access to callers.';
comment on function private.register_shared_task_verifier(uuid, text, text, uuid) is
  'Publisher-only shared verifier registration with Vault-backed HMAC self-test.';
