-- Verifier material, immutable submission verdicts, retained answer payloads,
-- append-only grading evidence, and the current verified-subpart projection.

create table private.assignment_verifier_peppers (
  pepper_key_id uuid primary key default gen_random_uuid(),
  vault_secret_id uuid not null unique,
  algorithm private.assignment_verifier_algorithm not null default 'hmac-sha256-v1',
  status private.assignment_verifier_pepper_status not null default 'active',
  created_at timestamptz not null default clock_timestamp(),
  retired_at timestamptz,
  constraint assignment_verifier_peppers_lifecycle_check check (
    (status = 'active' and retired_at is null)
    or (status = 'retired' and retired_at is not null)
  )
);

create index assignment_verifier_peppers_active_idx
  on private.assignment_verifier_peppers (status, created_at desc);

create function private.register_assignment_verifier_pepper(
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
  if p_vault_secret_id is null
    or not exists (
      select 1
      from vault.decrypted_secrets as secret
      where secret.id = p_vault_secret_id
    )
  then
    raise sqlstate 'PT404' using message = 'vault_secret_not_found';
  end if;

  insert into private.assignment_verifier_peppers (vault_secret_id)
  values (p_vault_secret_id)
  on conflict (vault_secret_id) do nothing
  returning pepper_key_id into v_pepper_key_id;

  if v_pepper_key_id is null then
    select pepper.pepper_key_id
    into strict v_pepper_key_id
    from private.assignment_verifier_peppers as pepper
    where pepper.vault_secret_id = p_vault_secret_id;
  end if;

  return v_pepper_key_id;
end
$function$;

create function private.normalize_assignment_answer(
  p_normalizer private.assignment_normalizer,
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

create function private.assignment_hmac_digest(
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
  from private.assignment_verifier_peppers as pepper
  join vault.decrypted_secrets as secret
    on secret.id = pepper.vault_secret_id
  where pepper.pepper_key_id = p_pepper_key_id
    and pepper.algorithm = 'hmac-sha256-v1';
end;

create function private.assignment_submission_fingerprint(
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
  select private.assignment_hmac_digest(
    p_pepper_key_id,
    p_context || pg_catalog.chr(31) || p_answer
  );
end;

create table private.assignment_verifiers (
  verifier_id uuid primary key default gen_random_uuid(),
  verifier_kind private.assignment_verifier_kind not null,
  assignment_version_id uuid not null,
  assignment_definition_id uuid not null,
  assignment_key private.assignment_key not null,
  subpart_id uuid not null,
  subpart_key private.assignment_subpart_key not null,
  generation_id uuid,
  profile_id uuid,
  assignment_id uuid,
  course_id uuid,
  pepper_key_id uuid not null,
  algorithm private.assignment_verifier_algorithm not null,
  expected_digest bytea not null,
  created_at timestamptz not null default clock_timestamp(),
  constraint assignment_verifiers_version_fkey foreign key (
    assignment_version_id,
    assignment_definition_id,
    assignment_key
  ) references private.assignment_versions (
    id,
    assignment_definition_id,
    assignment_key
  ) on delete restrict,
  constraint assignment_verifiers_subpart_fkey foreign key (
    subpart_id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) references private.assignment_version_subparts (
    id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) on delete restrict,
  constraint assignment_verifiers_generation_fkey foreign key (
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) references private.assignment_generations (
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ) on delete restrict,
  constraint assignment_verifiers_pepper_fkey foreign key (pepper_key_id)
    references private.assignment_verifier_peppers (pepper_key_id) on delete restrict,
  constraint assignment_verifiers_scope_check check (
    (
      verifier_kind = 'shared'
      and generation_id is null
      and profile_id is null
      and assignment_id is null
      and course_id is null
    )
    or (
      verifier_kind = 'generated'
      and generation_id is not null
      and profile_id is not null
      and assignment_id is not null
      and course_id is not null
    )
  ),
  constraint assignment_verifiers_digest_check check (octet_length(expected_digest) = 32),
  constraint assignment_verifiers_id_tuple_unique unique (
    verifier_id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_id,
    subpart_key
  )
);

create unique index assignment_verifiers_shared_uidx
  on private.assignment_verifiers (assignment_version_id, subpart_id)
  where verifier_kind = 'shared';
create unique index assignment_verifiers_generated_uidx
  on private.assignment_verifiers (generation_id, subpart_id)
  where verifier_kind = 'generated';

create index assignment_verifiers_subpart_idx
  on private.assignment_verifiers (assignment_version_id, subpart_key);

create index assignment_verifiers_history_idx
  on private.assignment_verifiers (profile_id, assignment_id, subpart_key)
  where verifier_kind = 'generated';

-- Shared verifiers are version-scoped and never retain the expected answer.
-- The caller is a publisher; the secret lookup and digest operation remain in
-- the function-owner boundary.
create function private.register_shared_assignment_verifier(
  p_assignment_version_id uuid,
  p_subpart_key text,
  p_expected_answer text,
  p_pepper_key_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_subpart private.assignment_version_subparts%rowtype;
  v_normalized_answer text;
  v_expected_digest bytea;
  v_existing private.assignment_verifiers%rowtype;
  v_verifier_id uuid;
begin
  if p_expected_answer is null then
    raise sqlstate 'PT400' using message = 'expected_answer_required';
  end if;

  select subpart.*
  into v_subpart
  from private.assignment_version_subparts as subpart
  where subpart.assignment_version_id = p_assignment_version_id
    and subpart.subpart_key = p_subpart_key;

  if not found
    or v_subpart.verifier_kind <> 'shared'
    or v_subpart.subpart_type = 'bookmark'
  then
    raise sqlstate 'PT404' using message = 'assignment_subpart_not_found';
  end if;

  if octet_length(p_expected_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_expected_answer
  );

  if octet_length(v_normalized_answer) > v_subpart.max_answer_bytes then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  if not exists (
    select 1
    from private.assignment_verifier_peppers as pepper
    where pepper.pepper_key_id = p_pepper_key_id
      and pepper.status = 'active'
      and pepper.algorithm = 'hmac-sha256-v1'
  ) then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  v_expected_digest := private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  );

  if v_expected_digest is null then
    raise sqlstate 'PT409' using message = 'verifier_pepper_unavailable';
  end if;

  -- Compute a second digest before publication so a malformed Vault or crypto
  -- result cannot create a verifier that can never be self-tested.
  if v_expected_digest <> private.assignment_hmac_digest(
    p_pepper_key_id,
    v_normalized_answer
  ) then
    raise sqlstate 'PT500' using message = 'verifier_self_test_failed';
  end if;

  insert into private.assignment_verifiers (
    verifier_kind,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_id,
    subpart_key,
    pepper_key_id,
    algorithm,
    expected_digest
  )
  values (
    'shared',
    v_subpart.assignment_version_id,
    v_subpart.assignment_definition_id,
    v_subpart.assignment_key,
    v_subpart.id,
    v_subpart.subpart_key,
    p_pepper_key_id,
    'hmac-sha256-v1',
    v_expected_digest
  )
  on conflict (assignment_version_id, subpart_id) where verifier_kind = 'shared'
  do nothing
  returning verifier_id into v_verifier_id;

  if v_verifier_id is null then
    select verifier.*
    into strict v_existing
    from private.assignment_verifiers as verifier
    where verifier.verifier_kind = 'shared'
      and verifier.assignment_version_id = v_subpart.assignment_version_id
      and verifier.subpart_id = v_subpart.id;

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

create table private.assignment_submissions (
  submission_id uuid primary key default gen_random_uuid(),
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  course_definition_key text not null,
  course_definition_release_id uuid not null,
  assignment_definition_id uuid not null,
  assignment_version_id uuid not null,
  assignment_key private.assignment_key not null,
  generation_id uuid not null,
  subpart_id uuid not null,
  subpart_key private.assignment_subpart_key not null,
  idempotency_key private.assignment_idempotency_key not null,
  fingerprint_pepper_key_id uuid not null,
  submission_fingerprint bytea not null,
  verdict private.assignment_submission_verdict not null,
  verifier_id uuid,
  attempt_number private.positive_integer not null,
  points_awarded private.nonnegative_integer not null default 0,
  submitted_at timestamptz not null default clock_timestamp(),
  answer_retention_until timestamptz not null,
  constraint assignment_submissions_id_tuple_unique unique (
    submission_id,
    profile_id,
    assignment_id,
    course_id
  ),
  constraint assignment_submissions_membership_fkey foreign key (
    course_id,
    profile_id
  ) references public.course_memberships (course_id, profile_id) on delete restrict,
  constraint assignment_submissions_assignment_fkey foreign key (
    assignment_id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) references private.assignments (
    id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) on delete restrict,
  constraint assignment_submissions_generation_fkey foreign key (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    course_definition_key, course_definition_release_id,
    assignment_definition_id, assignment_version_id, assignment_key
  ) references private.assignment_generations (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    course_definition_key, course_definition_release_id,
    assignment_definition_id, assignment_version_id, assignment_key
  ) on delete restrict,
  constraint assignment_submissions_subpart_fkey foreign key (
    subpart_id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) references private.assignment_version_subparts (
    id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) on delete restrict,
  constraint assignment_submissions_verifier_fkey foreign key (
    verifier_id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_id,
    subpart_key
  ) references private.assignment_verifiers (
    verifier_id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_id,
    subpart_key
  ) on delete restrict,
  constraint assignment_submissions_fingerprint_pepper_fkey foreign key (fingerprint_pepper_key_id)
    references private.assignment_verifier_peppers (pepper_key_id) on delete restrict,
  constraint assignment_submissions_idempotency_unique unique (
    profile_id,
    assignment_id,
    idempotency_key
  ),
  constraint assignment_submissions_fingerprint_check check (octet_length(submission_fingerprint) = 32),
  constraint assignment_submissions_verdict_shape_check check (
    (
      verdict in ('correct', 'incorrect')
      and verifier_id is not null
    )
    or (
      verdict in ('invalid_format', 'verifier_error')
      and verifier_id is null
    )
  ),
  constraint assignment_submissions_points_shape_check check (
    verdict = 'correct' or points_awarded = 0
  )
);

create index assignment_submissions_course_created_idx
  on private.assignment_submissions (course_id, submitted_at desc, submission_id desc);
create index assignment_submissions_learner_assignment_idx
  on private.assignment_submissions (profile_id, assignment_id, subpart_key, attempt_number desc);
create index assignment_submissions_answer_retention_idx
  on private.assignment_submissions (answer_retention_until, submission_id);

create table private.assignment_submission_answers (
  submission_id uuid primary key,
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  submitted_answer text not null,
  normalized_answer text,
  created_at timestamptz not null default clock_timestamp(),
  constraint assignment_submission_answers_submission_fkey foreign key (
    submission_id,
    profile_id,
    assignment_id,
    course_id
  ) references private.assignment_submissions (
    submission_id,
    profile_id,
    assignment_id,
    course_id
  ) on delete cascade,
  constraint assignment_submission_answers_raw_length_check check (
    octet_length(submitted_answer) <= 65536
  ),
  constraint assignment_submission_answers_normalized_length_check check (
    normalized_answer is null or octet_length(normalized_answer) <= 65536
  )
);

create index assignment_submission_answers_retention_idx
  on private.assignment_submission_answers (created_at, submission_id);

create trigger assignment_submissions_reject_mutation
before update or delete on private.assignment_submissions
for each row execute function private.reject_mutation();

create table private.assignment_grading_events (
  grading_event_id bigint generated always as identity primary key,
  event_kind private.assignment_grading_event_kind not null default 'award',
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  course_definition_key text not null,
  course_definition_release_id uuid not null,
  assignment_definition_id uuid not null,
  assignment_version_id uuid not null,
  assignment_key private.assignment_key not null,
  generation_id uuid not null,
  subpart_id uuid not null,
  subpart_key private.assignment_subpart_key not null,
  source_submission_id uuid,
  attempt_number private.positive_integer not null,
  points_awarded private.nonnegative_integer not null,
  reason text,
  created_at timestamptz not null default clock_timestamp(),
  constraint assignment_grading_events_membership_fkey foreign key (
    course_id,
    profile_id
  ) references public.course_memberships (course_id, profile_id) on delete restrict,
  constraint assignment_grading_events_assignment_fkey foreign key (
    assignment_id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) references private.assignments (
    id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) on delete restrict,
  constraint assignment_grading_events_generation_fkey foreign key (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    course_definition_key, course_definition_release_id,
    assignment_definition_id, assignment_version_id, assignment_key
  ) references private.assignment_generations (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    course_definition_key, course_definition_release_id,
    assignment_definition_id, assignment_version_id, assignment_key
  ) on delete restrict,
  constraint assignment_grading_events_subpart_fkey foreign key (
    subpart_id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) references private.assignment_version_subparts (
    id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) on delete restrict,
  constraint assignment_grading_events_reason_check check (
    reason is null
    or (reason = btrim(reason) and char_length(reason) between 1 and 2000)
  )
);

create unique index assignment_grading_events_award_uidx
  on private.assignment_grading_events (profile_id, assignment_id, subpart_key)
  where event_kind = 'award';

create index assignment_grading_events_course_created_idx
  on private.assignment_grading_events (course_id, created_at desc, grading_event_id desc);
create index assignment_grading_events_learner_assignment_idx
  on private.assignment_grading_events (profile_id, assignment_id, subpart_id, grading_event_id);

create trigger assignment_grading_events_reject_mutation
before update or delete on private.assignment_grading_events
for each row execute function private.reject_mutation();

create table private.assignment_subpart_progress (
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  course_definition_key text not null,
  course_definition_release_id uuid not null,
  assignment_definition_id uuid not null,
  assignment_version_id uuid not null,
  assignment_key private.assignment_key not null,
  subpart_id uuid not null,
  subpart_key private.assignment_subpart_key not null,
  source private.assignment_progress_source not null default 'verification',
  source_generation_id uuid not null,
  source_grading_event_id bigint not null,
  points_earned private.nonnegative_integer not null,
  verified_at timestamptz not null default clock_timestamp(),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_subpart_progress_pkey primary key (profile_id, assignment_id, subpart_key),
  constraint assignment_subpart_progress_membership_fkey foreign key (
    course_id,
    profile_id
  ) references public.course_memberships (course_id, profile_id) on delete restrict,
  constraint assignment_subpart_progress_assignment_fkey foreign key (
    assignment_id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) references private.assignments (
    id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) on delete restrict,
  constraint assignment_subpart_progress_generation_fkey foreign key (
    source_generation_id,
    profile_id,
    assignment_id,
    course_id,
    course_definition_key, course_definition_release_id,
    assignment_definition_id, assignment_version_id, assignment_key
  ) references private.assignment_generations (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    course_definition_key, course_definition_release_id,
    assignment_definition_id, assignment_version_id, assignment_key
  ) on delete restrict,
  constraint assignment_subpart_progress_subpart_fkey foreign key (
    subpart_id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) references private.assignment_version_subparts (
    id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) on delete restrict,
  constraint assignment_subpart_progress_grading_event_fkey foreign key (source_grading_event_id)
    references private.assignment_grading_events (grading_event_id) on delete restrict
);

create index assignment_subpart_progress_course_profile_idx
  on private.assignment_subpart_progress (course_id, profile_id, assignment_id, subpart_key);

-- One projection of current scoring rules onto durable completion. Historical
-- award values are deliberately not used to price the current offering.
create function private.assignment_subpart_scores(
  p_profile_id uuid, p_course_id uuid, p_assignment_id uuid default null
)
returns table (
  assignment_id uuid, subpart_id uuid, subpart_key private.assignment_subpart_key,
  subpart_type private.assignment_subpart_type, is_required boolean,
  available_points integer, earned_points integer, completed boolean,
  completion_source text, bookmarked boolean, generation_locked boolean, has_activity boolean
)
language sql stable set search_path = ''
as $function$
  select assignment.id, subpart.id, subpart.subpart_key, subpart.subpart_type,
    subpart.is_required, subpart.points::integer,
    case when progress.profile_id is not null then subpart.points else 0 end::integer,
    case when subpart.subpart_type = 'bookmark' then coalesce(bookmark.completed, false)
      else progress.profile_id is not null end,
    case when subpart.subpart_type = 'bookmark' and bookmark.completed then 'bookmark'
      when subpart.subpart_type <> 'bookmark' and progress.profile_id is not null then 'verification' end,
    coalesce(bookmark.completed, false), state.generation_locked_at is not null,
    state.started_at is not null or progress.profile_id is not null or bookmark.profile_id is not null
  from private.assignments as assignment
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = assignment.assignment_version_id
   and subpart.assignment_definition_id = assignment.assignment_definition_id
   and subpart.assignment_key = assignment.assignment_key
  left join private.assignment_subpart_progress as progress
    on progress.profile_id = p_profile_id and progress.assignment_id = assignment.id
   and progress.subpart_key = subpart.subpart_key
   and progress.assignment_definition_id = subpart.assignment_definition_id
   and progress.assignment_key = subpart.assignment_key
  left join private.assignment_bookmarks as bookmark
    on bookmark.profile_id = p_profile_id and bookmark.assignment_id = assignment.id
   and bookmark.subpart_key = subpart.subpart_key
   and bookmark.assignment_definition_id = subpart.assignment_definition_id
   and bookmark.assignment_key = subpart.assignment_key
  left join private.assignment_learner_states as state
    on state.profile_id = p_profile_id and state.assignment_id = assignment.id
   and state.course_id = assignment.course_id
  where assignment.course_id = p_course_id
    and (p_assignment_id is null or assignment.id = p_assignment_id);
$function$;

-- Shared by answer submission and publication-time lock refresh. Completion
-- follows stable keys, while the required set follows the offering contract.
create function private.assignment_required_answers_complete(
  p_assignment_id uuid,
  p_profile_id uuid
)
returns boolean
language sql
stable
set search_path = ''
begin atomic
  select count(*) > 0 and bool_and(score.completed)
  from private.assignments as assignment
  cross join lateral private.assignment_subpart_scores(p_profile_id, assignment.course_id, assignment.id) as score
  where assignment.id = p_assignment_id and score.is_required
    and score.subpart_type in ('learner_answer', 'shared_answer');
end;

create trigger assignment_subpart_progress_set_updated_at
before update on private.assignment_subpart_progress
for each row execute function private.set_updated_at();

comment on table private.assignment_verifier_peppers is
  'Opaque references to Vault secrets; plaintext pepper values never enter the application schema.';
comment on table private.assignment_verifiers is
  'HMAC verifier material scoped to one shared version/subpart or one generated learner generation.';
comment on table private.assignment_submissions is
  'Immutable non-answer verdict and context evidence with durable idempotency and keyed fingerprint.';
comment on table private.assignment_submission_answers is
  'Separately retained raw/normalized answer payloads subject to bounded cleanup.';
comment on table private.assignment_grading_events is
  'Append-only successful verification and point-award evidence; it contains no submitted or expected answer.';
comment on table private.assignment_subpart_progress is
  'Current projection of first successful verification for each learner assignment subpart.';
comment on function private.register_assignment_verifier_pepper(uuid) is
  'Register an opaque Vault secret reference without exposing Vault access to callers.';
comment on function private.register_shared_assignment_verifier(uuid, text, text, uuid) is
  'Publisher-only shared verifier registration with Vault-backed HMAC self-test.';
