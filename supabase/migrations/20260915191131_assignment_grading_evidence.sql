SET local check_function_bodies = off;

CREATE TABLE "private"."assignment_grading_events" (
  "grading_event_id"             bigint                         GENERATED ALWAYS AS IDENTITY NOT NULL,
  "profile_id"                   uuid                           NOT NULL,
  "assignment_id"                uuid                           NOT NULL,
  "course_id"                    uuid                           NOT NULL,
  "course_definition_key"        text                           NOT NULL,
  "course_definition_release_id" uuid                           NOT NULL,
  "assignment_definition_id"     uuid                           NOT NULL,
  "assignment_version_id"        uuid                           NOT NULL,
  "assignment_key"               private.assignment_key         NOT NULL,
  "generation_id"                uuid                           NOT NULL,
  "subpart_id"                   uuid                           NOT NULL,
  "subpart_key"                  private.assignment_subpart_key NOT NULL,
  "source_submission_id"         uuid,
  "attempt_number"               private.positive_integer       NOT NULL,
  "points_awarded"               private.nonnegative_integer    NOT NULL,
  "reason"                       text,
  "created_at"                   timestamp with time zone       NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_grading_events_pkey" PRIMARY KEY (grading_event_id),
  CONSTRAINT "assignment_grading_events_reason_check" CHECK (((reason IS NULL) OR ((reason = btrim(reason)) AND ((char_length(reason) >= 1) AND (char_length(reason) <= 2000)))))
);

ALTER TABLE "private"."assignment_grading_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_grading_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_submission_answers" (
  "submission_id"     uuid                     NOT NULL,
  "profile_id"        uuid                     NOT NULL,
  "assignment_id"     uuid                     NOT NULL,
  "course_id"         uuid                     NOT NULL,
  "submitted_answer"  text                     NOT NULL,
  "normalized_answer" text,
  "created_at"        timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_submission_answers_normalized_length_check" CHECK (((normalized_answer IS NULL) OR (octet_length(normalized_answer) <= 65536))),
  CONSTRAINT "assignment_submission_answers_pkey" PRIMARY KEY (submission_id),
  CONSTRAINT "assignment_submission_answers_raw_length_check" CHECK ((octet_length(submitted_answer) <= 65536))
);

ALTER TABLE "private"."assignment_submission_answers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_submission_answers"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_submissions" (
  "submission_id"                uuid                               NOT NULL DEFAULT gen_random_uuid(),
  "profile_id"                   uuid                               NOT NULL,
  "assignment_id"                uuid                               NOT NULL,
  "course_id"                    uuid                               NOT NULL,
  "course_definition_key"        text                               NOT NULL,
  "course_definition_release_id" uuid                               NOT NULL,
  "assignment_definition_id"     uuid                               NOT NULL,
  "assignment_version_id"        uuid                               NOT NULL,
  "assignment_key"               private.assignment_key             NOT NULL,
  "generation_id"                uuid                               NOT NULL,
  "subpart_id"                   uuid                               NOT NULL,
  "subpart_key"                  private.assignment_subpart_key     NOT NULL,
  "idempotency_key"              private.assignment_idempotency_key NOT NULL,
  "fingerprint_pepper_key_id"    uuid                               NOT NULL,
  "submission_fingerprint"       bytea                              NOT NULL,
  "verifier_id"                  uuid,
  "attempt_number"               private.positive_integer           NOT NULL,
  "points_awarded"               private.nonnegative_integer        NOT NULL DEFAULT 0,
  "submitted_at"                 timestamp with time zone           NOT NULL DEFAULT clock_timestamp(),
  "answer_retention_until"       timestamp with time zone           NOT NULL,
  CONSTRAINT "assignment_submissions_fingerprint_check" CHECK ((octet_length(submission_fingerprint) = 32)),
  CONSTRAINT "assignment_submissions_id_tuple_unique" UNIQUE (submission_id, profile_id, assignment_id, course_id),
  CONSTRAINT "assignment_submissions_idempotency_unique" UNIQUE (profile_id, assignment_id, idempotency_key),
  CONSTRAINT "assignment_submissions_pkey" PRIMARY KEY (submission_id)
);

ALTER TABLE "private"."assignment_submissions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_submissions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_subpart_progress" (
  "profile_id"                   uuid                           NOT NULL,
  "assignment_id"                uuid                           NOT NULL,
  "course_id"                    uuid                           NOT NULL,
  "course_definition_key"        text                           NOT NULL,
  "course_definition_release_id" uuid                           NOT NULL,
  "assignment_definition_id"     uuid                           NOT NULL,
  "assignment_version_id"        uuid                           NOT NULL,
  "assignment_key"               private.assignment_key         NOT NULL,
  "subpart_id"                   uuid                           NOT NULL,
  "subpart_key"                  private.assignment_subpart_key NOT NULL,
  "source_generation_id"         uuid                           NOT NULL,
  "source_grading_event_id"      bigint                         NOT NULL,
  "points_earned"                private.nonnegative_integer    NOT NULL,
  "verified_at"                  timestamp with time zone       NOT NULL DEFAULT clock_timestamp(),
  "created_at"                   timestamp with time zone       NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                   timestamp with time zone       NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_subpart_progress_pkey" PRIMARY KEY (profile_id, assignment_id, subpart_id)
);

ALTER TABLE "private"."assignment_subpart_progress"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_subpart_progress"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_verifier_peppers" (
  "pepper_key_id"   uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "vault_secret_id" uuid                     NOT NULL,
  "created_at"      timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "retired_at"      timestamp with time zone,
  CONSTRAINT "assignment_verifier_peppers_pkey" PRIMARY KEY (pepper_key_id),
  CONSTRAINT "assignment_verifier_peppers_vault_secret_id_key" UNIQUE (vault_secret_id)
);

ALTER TABLE "private"."assignment_verifier_peppers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_verifier_peppers"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_verifiers" (
  "verifier_id"              uuid                             NOT NULL DEFAULT gen_random_uuid(),
  "verifier_kind"            private.assignment_verifier_kind NOT NULL,
  "assignment_version_id"    uuid                             NOT NULL,
  "assignment_definition_id" uuid                             NOT NULL,
  "assignment_key"           private.assignment_key           NOT NULL,
  "subpart_id"               uuid                             NOT NULL,
  "subpart_key"              private.assignment_subpart_key   NOT NULL,
  "generation_id"            uuid,
  "profile_id"               uuid,
  "assignment_id"            uuid,
  "course_id"                uuid,
  "pepper_key_id"            uuid                             NOT NULL,
  "expected_digest"          bytea                            NOT NULL,
  "created_at"               timestamp with time zone         NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_verifiers_digest_check" CHECK ((octet_length(expected_digest) = 32)),
  CONSTRAINT "assignment_verifiers_id_tuple_unique" UNIQUE (verifier_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_id, subpart_key),
  CONSTRAINT "assignment_verifiers_pkey" PRIMARY KEY (verifier_id),
  CONSTRAINT "assignment_verifiers_scope_check"
    CHECK
    ((((verifier_kind = 'shared'::private.assignment_verifier_kind) AND (generation_id IS NULL) AND (profile_id IS NULL) AND (assignment_id IS NULL) AND (course_id IS NULL)) OR
    ((verifier_kind = 'generated'::private.assignment_verifier_kind) AND (generation_id IS NOT NULL) AND (profile_id IS NOT NULL) AND (assignment_id IS NOT NULL) AND (course_id IS
    NOT NULL))))
);

ALTER TABLE "private"."assignment_verifiers"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_verifiers"
  FORCE ROW LEVEL SECURITY;

CREATE TYPE "private"."assignment_grading_event_kind" AS ENUM (
  'award',
  'revoke',
  'restore'
);

ALTER TABLE "private"."assignment_grading_events"
  ADD COLUMN "event_kind" private.assignment_grading_event_kind NOT NULL DEFAULT 'award'::private.assignment_grading_event_kind;

CREATE TYPE "private"."assignment_progress_source" AS ENUM (
  'verification'
);

ALTER TABLE "private"."assignment_subpart_progress"
  ADD COLUMN "source" private.assignment_progress_source NOT NULL DEFAULT 'verification'::private.assignment_progress_source;

CREATE TYPE "private"."assignment_submission_verdict" AS ENUM (
  'correct',
  'incorrect',
  'invalid_format',
  'verifier_error'
);

ALTER TABLE "private"."assignment_submissions"
  ADD COLUMN "verdict" private.assignment_submission_verdict NOT NULL;

CREATE TYPE "private"."assignment_verifier_algorithm" AS ENUM (
  'hmac-sha256-v1'
);

ALTER TABLE "private"."assignment_verifier_peppers"
  ADD COLUMN "algorithm" private.assignment_verifier_algorithm NOT NULL DEFAULT 'hmac-sha256-v1'::private.assignment_verifier_algorithm;

ALTER TABLE "private"."assignment_verifiers"
  ADD COLUMN "algorithm" private.assignment_verifier_algorithm NOT NULL;

CREATE TYPE "private"."assignment_verifier_pepper_status" AS ENUM (
  'active',
  'retired'
);

ALTER TABLE "private"."assignment_verifier_peppers"
  ADD COLUMN "status" private.assignment_verifier_pepper_status NOT NULL DEFAULT 'active'::private.assignment_verifier_pepper_status;

CREATE OR REPLACE FUNCTION private.assignment_hmac_digest (
  p_pepper_key_id     uuid,
  p_normalized_answer text
)
  RETURNS bytea
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT extensions.hmac(assignment_hmac_digest.p_normalized_answer, secret.decrypted_secret, 'sha256'::text)
  AS hmac
    FROM (private.assignment_verifier_peppers pepper
      JOIN vault.decrypted_secrets secret ON ((secret.id = pepper.vault_secret_id)))
   WHERE ((pepper.pepper_key_id = assignment_hmac_digest.p_pepper_key_id) AND (pepper.status = 'active'::private.assignment_verifier_pepper_status) AND (pepper.algorithm = 'hmac-sha256-v1'::private.assignment_verifier_algorithm));
END;

ALTER FUNCTION "private"."assignment_hmac_digest"(uuid, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_submission_fingerprint (
  p_pepper_key_id uuid,
  p_context       text,
  p_answer        text
)
  RETURNS bytea
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.assignment_hmac_digest(p_pepper_key_id, ((p_context || chr(0)) || p_answer))
  AS assignment_hmac_digest;
END;

ALTER FUNCTION "private"."assignment_submission_fingerprint"(uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.normalize_assignment_answer (
  p_normalizer private.assignment_normalizer,
  p_answer     text
)
  RETURNS text
  LANGUAGE plpgsql
  IMMUTABLE
  STRICT
  SET search_path TO ''
  AS $function$
begin
  return case p_normalizer
    when 'exact-v1' then p_answer
    when 'trim-v1' then btrim(p_answer)
  end;
end
$function$;

ALTER FUNCTION "private"."normalize_assignment_answer"(private.assignment_normalizer, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_verifier_pepper (
  p_vault_secret_id uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

ALTER FUNCTION "private"."register_assignment_verifier_pepper"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_shared_assignment_verifier (
  p_assignment_version_id uuid,
  p_subpart_key           text,
  p_expected_answer       text,
  p_pepper_key_id         uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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

ALTER FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_progress (
  p_offering_key   text,
  p_assignment_key text
)
  RETURNS TABLE (
    assignment_key              text,
    assignment_version          text,
    subpart_key                 text,
    subpart_type                text,
    required                    boolean,
    available_points            integer,
    earned_points               integer,
    completed                   boolean,
    completion_source           text,
    bookmarked                  boolean,
    effective_deadline          timestamp with time zone,
    generation_locked           boolean,
    progress_status             text,
    required_subparts_completed integer,
    required_subparts_total     integer,
    earned_points_total         integer,
    available_points_total      integer,
    required_progress_percent   integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_effective_deadline timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id,
         assignment.id,
         assignment.assignment_key,
         version.assignment_version
  into v_course_id,
       v_assignment_id,
       v_assignment_key,
       v_assignment_version
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  v_effective_deadline := private.effective_assignment_deadline(
    v_assignment_id,
    v_course_id,
    v_actor_profile_id
  );

  return query
  with subpart_rows as (
    select subpart.id as subpart_id,
           subpart.subpart_key,
           subpart.subpart_type,
           subpart.is_required,
           subpart.points::integer as available_points,
           case
             when subpart.subpart_type = 'bookmark' then coalesce(bookmark.completed, false)
             else progress.profile_id is not null
           end as completed,
           case
             when subpart.subpart_type = 'bookmark' and bookmark.completed then 'bookmark'
             when subpart.subpart_type <> 'bookmark' and progress.profile_id is not null then 'verification'
             else null
           end as completion_source,
           coalesce(bookmark.completed, false) as bookmarked,
           coalesce(progress.points_earned, 0)::integer as earned_points
    from private.assignment_version_subparts as subpart
    left join private.assignment_subpart_progress as progress
      on progress.profile_id = v_actor_profile_id
     and progress.assignment_id = v_assignment_id
     and progress.subpart_id = subpart.id
     and progress.assignment_version_id = subpart.assignment_version_id
     and progress.assignment_definition_id = subpart.assignment_definition_id
     and progress.assignment_key = subpart.assignment_key
    left join private.assignment_bookmarks as bookmark
      on bookmark.profile_id = v_actor_profile_id
     and bookmark.assignment_id = v_assignment_id
     and bookmark.subpart_id = subpart.id
     and bookmark.assignment_version_id = subpart.assignment_version_id
     and bookmark.assignment_definition_id = subpart.assignment_definition_id
     and bookmark.assignment_key = subpart.assignment_key
    where subpart.assignment_version_id = (
      select assignment.assignment_version_id
      from private.assignments as assignment
      where assignment.id = v_assignment_id
        and assignment.course_id = v_course_id
    )
  ),
  activity as (
    select coalesce(state.started_at is not null, false)
      or exists (
        select 1
        from private.assignment_subpart_progress as progress
        where progress.profile_id = v_actor_profile_id
          and progress.assignment_id = v_assignment_id
      )
      or exists (
        select 1
        from private.assignment_bookmarks as bookmark
        where bookmark.profile_id = v_actor_profile_id
          and bookmark.assignment_id = v_assignment_id
      ) as has_activity
    from private.assignment_learner_states as state
    where state.profile_id = v_actor_profile_id
      and state.assignment_id = v_assignment_id
      and state.course_id = v_course_id
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           coalesce(sum(rows.earned_points), 0)::integer as earned_total,
           coalesce(sum(rows.available_points), 0)::integer as available_total,
           coalesce((select activity.has_activity from activity), false) as has_activity
    from subpart_rows as rows
  )
  select v_assignment_key::text,
         v_assignment_version::text,
         rows.subpart_key::text,
         rows.subpart_type::text,
         rows.is_required,
         rows.available_points,
         rows.earned_points,
         rows.completed,
         rows.completion_source,
         rows.bookmarked,
         v_effective_deadline,
         coalesce(state.generation_locked_at is not null, false),
         case
           when summary.required_total = 0 and summary.has_activity then 'in_progress'
           when summary.required_total = 0 then 'not_started'
           when summary.required_completed = summary.required_total then 'completed'
           when summary.has_activity then 'in_progress'
           else 'not_started'
         end,
         summary.required_completed,
         summary.required_total,
         summary.earned_total,
         summary.available_total,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end
  from subpart_rows as rows
  cross join summary
  left join private.assignment_learner_states as state
    on state.profile_id = v_actor_profile_id
   and state.assignment_id = v_assignment_id
   and state.course_id = v_course_id;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_progress"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_course_progress (
  p_offering_key text
)
  RETURNS TABLE (
    offering_key                text,
    required_subparts_completed integer,
    required_subparts_total     integer,
    earned_points               integer,
    available_points            integer,
    progress_percent            integer,
    progress_status             text,
    locked_assignments          integer
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
begin
  v_actor_profile_id := private.current_profile_id();

  select course.id
  into v_course_id
  from public.courses as course
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key;

  if not found then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  return query
  with subpart_rows as (
    select assignment.id as assignment_id,
           subpart.id as subpart_id,
           subpart.is_required,
           subpart.points::integer as available_points,
           case
             when subpart.subpart_type = 'bookmark' then coalesce(bookmark.completed, false)
             else progress.profile_id is not null
           end as completed,
           coalesce(progress.points_earned, 0)::integer as earned_points,
           state.generation_locked_at is not null as generation_locked,
           state.started_at is not null
             or progress.profile_id is not null
             or bookmark.profile_id is not null as has_activity
    from private.assignments as assignment
    join public.courses as course
      on course.id = assignment.course_id
     and course.course_definition_release_id = assignment.course_definition_release_id
    join private.assignment_version_subparts as subpart
      on subpart.assignment_version_id = assignment.assignment_version_id
     and subpart.assignment_definition_id = assignment.assignment_definition_id
     and subpart.assignment_key = assignment.assignment_key
    left join private.assignment_subpart_progress as progress
      on progress.profile_id = v_actor_profile_id
     and progress.assignment_id = assignment.id
     and progress.subpart_id = subpart.id
     and progress.assignment_version_id = subpart.assignment_version_id
     and progress.assignment_definition_id = subpart.assignment_definition_id
     and progress.assignment_key = subpart.assignment_key
    left join private.assignment_bookmarks as bookmark
      on bookmark.profile_id = v_actor_profile_id
     and bookmark.assignment_id = assignment.id
     and bookmark.subpart_id = subpart.id
     and bookmark.assignment_version_id = subpart.assignment_version_id
     and bookmark.assignment_definition_id = subpart.assignment_definition_id
     and bookmark.assignment_key = subpart.assignment_key
    left join private.assignment_learner_states as state
      on state.profile_id = v_actor_profile_id
     and state.assignment_id = assignment.id
     and state.course_id = assignment.course_id
    where assignment.course_id = v_course_id
  ),
  summary as (
    select count(*) filter (where rows.is_required)::integer as required_total,
           count(*) filter (where rows.is_required and rows.completed)::integer as required_completed,
           coalesce(sum(rows.earned_points), 0)::integer as earned_total,
           coalesce(sum(rows.available_points), 0)::integer as available_total,
           coalesce(bool_or(rows.has_activity), false) as has_activity,
           count(distinct rows.assignment_id) filter (where rows.generation_locked)::integer as locked_count
    from subpart_rows as rows
  )
  select p_offering_key,
         summary.required_completed,
         summary.required_total,
         summary.earned_total,
         summary.available_total,
         case
           when summary.required_total = 0 then null
           else summary.required_completed * 100 / summary.required_total
         end,
         case
           when summary.required_total = 0 and summary.has_activity then 'in_progress'
           when summary.required_total = 0 then 'not_started'
           when summary.required_completed = summary.required_total then 'completed'
           when summary.has_activity then 'in_progress'
           else 'not_started'
         end,
         summary.locked_count
  from summary;
end
$function$;

ALTER FUNCTION "public"."get_my_course_progress"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.submit_assignment_answer (
  p_assignment_id   uuid,
  p_answer          text,
  p_idempotency_key text,
  p_subpart_key     text DEFAULT NULL::text
)
  RETURNS TABLE (
    submission_id  uuid,
    assignment_id  uuid,
    subpart_key    text,
    verdict        text,
    points_awarded integer,
    attempt_number integer,
    generation_id  uuid,
    submitted_at   timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_requested_subpart_key private.assignment_subpart_key;
  v_idempotency_key private.assignment_idempotency_key;
  v_assignment private.assignments%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_subpart private.assignment_version_subparts%rowtype;
  v_existing_submission private.assignment_submissions%rowtype;
  v_existing_answer private.assignment_submission_answers%rowtype;
  v_verifier private.assignment_verifiers%rowtype;
  v_fingerprint_pepper_key_id uuid;
  v_submission_fingerprint bytea;
  v_normalized_answer text;
  v_computed_digest bytea;
  v_submission_verdict private.assignment_submission_verdict;
  v_submitted_verifier_id uuid;
  v_points_awarded integer := 0;
  v_attempt_number integer;
  v_answer_subpart_count integer;
  v_required_subpart_count integer;
  v_completed_required_subpart_count integer;
  v_already_completed boolean := false;
  v_grading_event_id bigint;
  v_deadline timestamptz;
  v_retention_until timestamptz;
  v_submission private.assignment_submissions%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();

  -- Assignment and active learner membership are resolved before validating
  -- any answer, idempotency, or subpart input.
  select assignment.*
  into v_assignment
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id
  for update of course, assignment;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  if p_answer is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'submission_required';
  end if;

  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;
  if p_subpart_key is not null then
    v_requested_subpart_key := p_subpart_key::private.assignment_subpart_key;
  end if;

  -- All mutable grading operations serialize on this row. A missing row means
  -- the learner has not requested a generation, so no answer can be graded.
  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_actor_profile_id
    and state.assignment_id = v_assignment.id
    and state.course_id = v_assignment.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_generation_required';
  end if;

  -- Matching retries are authorized first and returned before generation,
  -- deadline, or verifier checks. This preserves the original outcome after
  -- a supersession or a closed deadline.
  select submission.*
  into v_existing_submission
  from private.assignment_submissions as submission
  where submission.profile_id = v_actor_profile_id
    and submission.assignment_id = v_assignment.id
    and submission.idempotency_key = v_idempotency_key;

  if found then
    if v_requested_subpart_key is not null
      and v_existing_submission.subpart_key <> v_requested_subpart_key
    then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    select answer.*
    into v_existing_answer
    from private.assignment_submission_answers as answer
    where answer.submission_id = v_existing_submission.submission_id;

    if found then
      if v_existing_answer.submitted_answer is distinct from p_answer then
        raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
      end if;
    elsif private.assignment_submission_fingerprint(
      v_existing_submission.fingerprint_pepper_key_id,
      v_existing_submission.assignment_id::text || ':' || v_existing_submission.subpart_id::text,
      p_answer
    ) is distinct from v_existing_submission.submission_fingerprint then
      raise sqlstate 'PT409' using message = 'submission_idempotency_conflict';
    end if;

    return query
    select v_existing_submission.submission_id,
           v_existing_submission.assignment_id,
           v_existing_submission.subpart_key::text,
           v_existing_submission.verdict::text,
           v_existing_submission.points_awarded,
           v_existing_submission.attempt_number,
           v_existing_submission.generation_id,
           v_existing_submission.submitted_at;
    return;
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.course_id = v_assignment.course_id
    and generation.slot = 'current'
    and generation.status = 'ready'
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_generation_required';
  end if;

  if v_requested_subpart_key is null then
    select count(*)::integer
    into v_answer_subpart_count
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if v_answer_subpart_count <> 1 then
      raise sqlstate 'PT400' using message = 'answer_subpart_required';
    end if;

    select subpart.*
    into v_subpart
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');
  else
    select subpart.*
    into v_subpart
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_key = v_requested_subpart_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if not found then
      raise sqlstate 'PT404' using message = 'assignment_subpart_not_found';
    end if;
  end if;

  v_deadline := private.effective_assignment_deadline(
    v_assignment.id,
    v_assignment.course_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'assignment_deadline_closed';
  end if;

  if octet_length(p_answer) > 65536 then
    raise sqlstate 'PT400' using message = 'answer_too_large';
  end if;

  select pepper.pepper_key_id
  into v_fingerprint_pepper_key_id
  from private.assignment_verifier_peppers as pepper
  where pepper.status = 'active'
  order by pepper.created_at desc, pepper.pepper_key_id desc
  limit 1;

  if not found then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  v_normalized_answer := private.normalize_assignment_answer(
    v_subpart.normalizer,
    p_answer
  );

  if octet_length(p_answer) > v_subpart.max_answer_bytes
    or octet_length(v_normalized_answer) > v_subpart.max_answer_bytes
  then
    v_submission_verdict := 'invalid_format';
  else
    if v_subpart.verifier_kind = 'shared' then
      select verifier.*
      into v_verifier
      from private.assignment_verifiers as verifier
      where verifier.verifier_kind = 'shared'
        and verifier.assignment_version_id = v_generation.assignment_version_id
        and verifier.assignment_definition_id = v_generation.assignment_definition_id
        and verifier.assignment_key = v_generation.assignment_key
        and verifier.subpart_id = v_subpart.id
        and verifier.subpart_key = v_subpart.subpart_key
        and verifier.generation_id is null;
    else
      select verifier.*
      into v_verifier
      from private.assignment_verifiers as verifier
      where verifier.verifier_kind = 'generated'
        and verifier.assignment_version_id = v_generation.assignment_version_id
        and verifier.assignment_definition_id = v_generation.assignment_definition_id
        and verifier.assignment_key = v_generation.assignment_key
        and verifier.subpart_id = v_subpart.id
        and verifier.subpart_key = v_subpart.subpart_key
        and verifier.generation_id = v_generation.generation_id
        and verifier.profile_id = v_actor_profile_id
        and verifier.assignment_id = v_assignment.id
        and verifier.course_id = v_assignment.course_id;
    end if;

    if not found then
      v_submission_verdict := 'verifier_error';
    else
      v_computed_digest := private.assignment_hmac_digest(
        v_verifier.pepper_key_id,
        v_normalized_answer
      );

      if v_computed_digest is null then
        v_submission_verdict := 'verifier_error';
      elsif v_computed_digest = v_verifier.expected_digest then
        v_submission_verdict := 'correct';
        v_submitted_verifier_id := v_verifier.verifier_id;
      else
        v_submission_verdict := 'incorrect';
        v_submitted_verifier_id := v_verifier.verifier_id;
      end if;
    end if;
  end if;

  v_submission_fingerprint := private.assignment_submission_fingerprint(
    v_fingerprint_pepper_key_id,
    v_assignment.id::text || ':' || v_subpart.id::text,
    p_answer
  );

  if v_submission_fingerprint is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;

  select coalesce(max(submission.attempt_number), 0) + 1
  into v_attempt_number
  from private.assignment_submissions as submission
  where submission.profile_id = v_actor_profile_id
    and submission.assignment_id = v_assignment.id
    and submission.subpart_id = v_subpart.id;

  select exists (
    select 1
    from private.assignment_subpart_progress as progress
    where progress.profile_id = v_actor_profile_id
      and progress.assignment_id = v_assignment.id
      and progress.subpart_id = v_subpart.id
  )
  into v_already_completed;

  if v_submission_verdict = 'correct' and not v_already_completed then
    v_points_awarded := v_subpart.points;
  end if;

  v_retention_until := coalesce(v_deadline, clock_timestamp()) + interval '90 days';

  insert into private.assignment_submissions (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    generation_id,
    subpart_id,
    subpart_key,
    idempotency_key,
    fingerprint_pepper_key_id,
    submission_fingerprint,
    verdict,
    verifier_id,
    attempt_number,
    points_awarded,
    answer_retention_until
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    v_assignment.course_definition_key,
    v_assignment.course_definition_release_id,
    v_assignment.assignment_definition_id,
    v_assignment.assignment_version_id,
    v_assignment.assignment_key,
    v_generation.generation_id,
    v_subpart.id,
    v_subpart.subpart_key,
    v_idempotency_key,
    v_fingerprint_pepper_key_id,
    v_submission_fingerprint,
    v_submission_verdict,
    case
      when v_submission_verdict in ('correct', 'incorrect') then v_submitted_verifier_id
      else null
    end,
    v_attempt_number,
    v_points_awarded,
    v_retention_until
  )
  returning * into v_submission;

  insert into private.assignment_submission_answers (
    submission_id,
    profile_id,
    assignment_id,
    course_id,
    submitted_answer,
    normalized_answer
  )
  values (
    v_submission.submission_id,
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id,
    p_answer,
    v_normalized_answer
  );

  if v_submission_verdict = 'correct' and not v_already_completed then
    v_grading_event_id := null;

    insert into private.assignment_grading_events (
      event_kind,
      profile_id,
      assignment_id,
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      generation_id,
      subpart_id,
      subpart_key,
      source_submission_id,
      attempt_number,
      points_awarded
    )
    values (
      'award',
      v_actor_profile_id,
      v_assignment.id,
      v_assignment.course_id,
      v_assignment.course_definition_key,
      v_assignment.course_definition_release_id,
      v_assignment.assignment_definition_id,
      v_assignment.assignment_version_id,
      v_assignment.assignment_key,
      v_generation.generation_id,
      v_subpart.id,
      v_subpart.subpart_key,
      v_submission.submission_id,
      v_attempt_number,
      v_subpart.points
    )
    on conflict do nothing
    returning grading_event_id into v_grading_event_id;

    if v_grading_event_id is null then
      select event_row.grading_event_id
      into strict v_grading_event_id
      from private.assignment_grading_events as event_row
      where event_row.event_kind = 'award'
        and event_row.profile_id = v_actor_profile_id
        and event_row.assignment_id = v_assignment.id
        and event_row.subpart_id = v_subpart.id;
    end if;

    insert into private.assignment_subpart_progress (
      profile_id,
      assignment_id,
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      subpart_id,
      subpart_key,
      source_generation_id,
      source_grading_event_id,
      points_earned
    )
    values (
      v_actor_profile_id,
      v_assignment.id,
      v_assignment.course_id,
      v_assignment.course_definition_key,
      v_assignment.course_definition_release_id,
      v_assignment.assignment_definition_id,
      v_assignment.assignment_version_id,
      v_assignment.assignment_key,
      v_subpart.id,
      v_subpart.subpart_key,
      v_generation.generation_id,
      v_grading_event_id,
      v_subpart.points
    )
    on conflict on constraint assignment_subpart_progress_pkey do nothing;

    select count(*)::integer
    into v_required_subpart_count
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.is_required
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    select count(*)::integer
    into v_completed_required_subpart_count
    from private.assignment_version_subparts as subpart
    join private.assignment_subpart_progress as progress
      on progress.profile_id = v_actor_profile_id
     and progress.assignment_id = v_assignment.id
     and progress.subpart_id = subpart.id
     and progress.assignment_version_id = subpart.assignment_version_id
     and progress.assignment_definition_id = subpart.assignment_definition_id
     and progress.assignment_key = subpart.assignment_key
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.is_required
      and subpart.subpart_type in ('learner_answer', 'shared_answer');

    if v_required_subpart_count > 0
      and v_completed_required_subpart_count = v_required_subpart_count
    then
      update private.assignment_learner_states as state
      set generation_locked_at = coalesce(state.generation_locked_at, clock_timestamp())
      where state.profile_id = v_actor_profile_id
        and state.assignment_id = v_assignment.id
        and state.course_id = v_assignment.course_id;

      update private.assignment_generations as generation
      set slot = null,
          status = 'cancelled',
          cancelled_at = clock_timestamp(),
          terminal_reason = 'required_subparts_verified'
      where generation.profile_id = v_actor_profile_id
        and generation.assignment_id = v_assignment.id
        and generation.slot = 'pending';
    end if;
  end if;

  return query
  select v_submission.submission_id,
         v_submission.assignment_id,
         v_submission.subpart_key::text,
         v_submission.verdict::text,
         v_submission.points_awarded,
         v_submission.attempt_number,
         v_submission.generation_id,
         v_submission.submitted_at;
end
$function$;

ALTER FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_assignment_fkey"
    FOREIGN KEY (assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_grading_events"
  ADD CONSTRAINT "assignment_grading_events_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_assignment_fkey"
    FOREIGN KEY (assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submission_answers"
  ADD CONSTRAINT "assignment_submission_answers_submission_fkey" FOREIGN KEY (submission_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_submissions(submission_id, profile_id, assignment_id, course_id) ON DELETE CASCADE;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_points_shape_check" CHECK (((verdict = 'correct'::private.assignment_submission_verdict) OR ((points_awarded)::integer = 0)));

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_verdict_shape_check"
    CHECK ((((verdict = ANY (ARRAY['correct'::private.assignment_submission_verdict, 'incorrect'::private.assignment_submission_verdict])) AND (verifier_id IS
    NOT NULL)) OR
    ((verdict = ANY (ARRAY['invalid_format'::private.assignment_submission_verdict, 'verifier_error'::private.assignment_submission_verdict])) AND (verifier_id IS NULL))));

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_assignment_fkey"
    FOREIGN KEY (assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_generation_fkey" FOREIGN KEY (source_generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_grading_event_fkey" FOREIGN KEY (source_grading_event_id) REFERENCES private.assignment_grading_events(grading_event_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_subpart_progress"
  ADD CONSTRAINT "assignment_subpart_progress_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifier_peppers"
  ADD CONSTRAINT "assignment_verifier_peppers_lifecycle_check"
    CHECK
    ((((status = 'active'::private.assignment_verifier_pepper_status) AND (retired_at IS NULL)) OR ((status = 'retired'::private.assignment_verifier_pepper_status) AND (retired_at
    IS NOT NULL))));

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_fingerprint_pepper_fkey" FOREIGN KEY (fingerprint_pepper_key_id) REFERENCES private.assignment_verifier_peppers(pepper_key_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_submissions"
  ADD CONSTRAINT "assignment_submissions_verifier_fkey" FOREIGN KEY (verifier_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_id, subpart_key)
    REFERENCES private.assignment_verifiers(verifier_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_id, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_pepper_fkey" FOREIGN KEY (pepper_key_id) REFERENCES private.assignment_verifier_peppers(pepper_key_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_verifiers"
  ADD CONSTRAINT "assignment_verifiers_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

CREATE UNIQUE INDEX assignment_grading_events_award_uidx ON private.assignment_grading_events USING btree (profile_id, assignment_id, subpart_id)
  WHERE (event_kind = 'award'::private.assignment_grading_event_kind);

CREATE INDEX assignment_grading_events_course_created_idx ON private.assignment_grading_events USING btree (course_id, created_at DESC, grading_event_id DESC);

CREATE INDEX assignment_grading_events_learner_assignment_idx ON private.assignment_grading_events USING btree (profile_id, assignment_id, subpart_id, grading_event_id);

CREATE INDEX assignment_submission_answers_retention_idx ON private.assignment_submission_answers USING btree (created_at, submission_id);

CREATE INDEX assignment_submissions_course_created_idx ON private.assignment_submissions USING btree (course_id, submitted_at DESC, submission_id DESC);

CREATE INDEX assignment_submissions_learner_assignment_idx ON private.assignment_submissions USING btree (profile_id, assignment_id, subpart_id, submitted_at DESC);

CREATE INDEX assignment_subpart_progress_course_profile_idx ON private.assignment_subpart_progress USING btree (course_id, profile_id, assignment_id, subpart_key);

CREATE INDEX assignment_verifier_peppers_active_idx ON private.assignment_verifier_peppers USING btree (status, created_at DESC);

CREATE UNIQUE INDEX assignment_verifiers_generated_uidx ON private.assignment_verifiers USING btree (generation_id, subpart_id)
  WHERE (verifier_kind = 'generated'::private.assignment_verifier_kind);

CREATE UNIQUE INDEX assignment_verifiers_shared_uidx ON private.assignment_verifiers USING btree (assignment_version_id, subpart_id)
  WHERE (verifier_kind = 'shared'::private.assignment_verifier_kind);

CREATE INDEX assignment_verifiers_subpart_idx ON private.assignment_verifiers USING btree (assignment_version_id, subpart_key);

CREATE TRIGGER assignment_grading_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_grading_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_submissions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_submissions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_subpart_progress_set_updated_at
  BEFORE UPDATE ON private.assignment_subpart_progress
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE POLICY "assignment_grading_events_function_access" ON "private"."assignment_grading_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_submission_answers_function_access" ON "private"."assignment_submission_answers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_submissions_function_access" ON "private"."assignment_submissions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_subpart_progress_function_access" ON "private"."assignment_subpart_progress"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_verifier_peppers_function_access" ON "private"."assignment_verifier_peppers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_verifiers_function_access" ON "private"."assignment_verifiers"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

COMMENT ON FUNCTION "private"."register_assignment_verifier_pepper"(uuid) IS 'Register an opaque Vault secret reference without exposing Vault access to callers.';

COMMENT ON FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) IS 'Publisher-only shared verifier registration with Vault-backed HMAC self-test.';

COMMENT ON FUNCTION "public"."get_my_assignment_progress"(text, text) IS 'Return current learner subpart completion, points, bookmark state, deadline, and generation-lock summary.';

COMMENT ON FUNCTION "public"."get_my_course_progress"(text) IS 'Return current-release learner course totals without editable or independently stored totals.';

COMMENT ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) IS 'Learner-only current-generation submission with Vault-backed HMAC verification, durable attempts, and atomic award/progress updates.';

COMMENT ON TABLE "private"."assignment_grading_events" IS 'Append-only successful verification and point-award evidence; it contains no submitted or expected answer.';

COMMENT ON TABLE "private"."assignment_submission_answers" IS 'Separately retained raw/normalized answer payloads subject to bounded cleanup.';

COMMENT ON TABLE "private"."assignment_submissions" IS 'Immutable non-answer verdict and context evidence with durable idempotency and keyed fingerprint.';

COMMENT ON TABLE "private"."assignment_subpart_progress" IS 'Current projection of first successful verification for each learner assignment subpart.';

COMMENT ON TABLE "private"."assignment_verifier_peppers" IS 'Opaque references to Vault secrets; plaintext pepper values never enter the application schema.';

COMMENT ON TABLE "private"."assignment_verifiers" IS 'HMAC verifier material scoped to one shared version/subpart or one generated learner generation.';

REVOKE ALL ON FUNCTION "private"."assignment_hmac_digest"(uuid, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_submission_fingerprint"(uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."normalize_assignment_answer"(private.assignment_normalizer, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."register_assignment_verifier_pepper"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_verifier_pepper"(uuid) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_shared_assignment_verifier"(uuid, text, text, uuid) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_progress"(text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_progress"(text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_course_progress"(text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_course_progress"(text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."submit_assignment_answer"(uuid, text, text, text) TO "authenticated";

GRANT INSERT, SELECT ON TABLE "private"."assignment_grading_events" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_grading_events" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_submission_answers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_submission_answers" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_submissions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_submissions" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_subpart_progress" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_subpart_progress" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_verifier_peppers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_verifier_peppers" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_verifiers" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_verifiers" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_grading_event_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_progress_source" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_submission_verdict" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_verifier_algorithm" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_verifier_pepper_status" TO "postgres";
