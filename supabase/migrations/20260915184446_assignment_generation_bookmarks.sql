SET local check_function_bodies = off;

CREATE TABLE "private"."assignment_bookmarks" (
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
  "completed"                    boolean                        NOT NULL,
  "created_at"                   timestamp with time zone       NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                   timestamp with time zone       NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_bookmarks_id_course_unique" UNIQUE (profile_id, assignment_id, course_id, subpart_id),
  CONSTRAINT "assignment_bookmarks_pkey" PRIMARY KEY (profile_id, assignment_id, subpart_id)
);

ALTER TABLE "private"."assignment_bookmarks"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_bookmarks"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_generations" (
  "generation_id"                uuid                               NOT NULL DEFAULT gen_random_uuid(),
  "profile_id"                   uuid                               NOT NULL,
  "assignment_id"                uuid                               NOT NULL,
  "course_id"                    uuid                               NOT NULL,
  "course_definition_key"        text                               NOT NULL,
  "course_definition_release_id" uuid                               NOT NULL,
  "assignment_definition_id"     uuid                               NOT NULL,
  "assignment_version_id"        uuid                               NOT NULL,
  "assignment_key"               private.assignment_key             NOT NULL,
  "backend"                      private.assignment_backend         NOT NULL,
  "request_idempotency_key"      private.assignment_idempotency_key NOT NULL,
  "requested_at"                 timestamp with time zone           NOT NULL DEFAULT clock_timestamp(),
  "ready_at"                     timestamp with time zone,
  "failed_at"                    timestamp with time zone,
  "cancelled_at"                 timestamp with time zone,
  "superseded_at"                timestamp with time zone,
  "terminal_reason"              text,
  "created_at"                   timestamp with time zone           NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_generations_id_tuple_unique" UNIQUE (generation_id, profile_id, assignment_id, course_id),
  CONSTRAINT "assignment_generations_pkey" PRIMARY KEY (generation_id),
  CONSTRAINT "assignment_generations_reason_check"
    CHECK (((terminal_reason IS NULL) OR ((terminal_reason = btrim(terminal_reason)) AND ((char_length(terminal_reason) >= 1) AND (char_length(terminal_reason) <= 2000))))),
  CONSTRAINT "assignment_generations_request_unique" UNIQUE (profile_id, assignment_id, request_idempotency_key)
);

ALTER TABLE "private"."assignment_generations"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_generations"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_learner_states" (
  "profile_id"           uuid                     NOT NULL,
  "assignment_id"        uuid                     NOT NULL,
  "course_id"            uuid                     NOT NULL,
  "started_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "generation_locked_at" timestamp with time zone,
  "created_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"           timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_learner_states_assignment_unique" UNIQUE (profile_id, assignment_id, course_id),
  CONSTRAINT "assignment_learner_states_lock_check" CHECK (((generation_locked_at IS NULL) OR (generation_locked_at >= started_at))),
  CONSTRAINT "assignment_learner_states_pkey" PRIMARY KEY (profile_id, assignment_id)
);

ALTER TABLE "private"."assignment_learner_states"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_learner_states"
  FORCE ROW LEVEL SECURITY;

CREATE TYPE "private"."assignment_generation_slot" AS ENUM (
  'current',
  'pending'
);

ALTER TABLE "private"."assignment_generations"
  ADD COLUMN "slot" private.assignment_generation_slot;

CREATE TYPE "private"."assignment_generation_status" AS ENUM (
  'pending',
  'ready',
  'failed',
  'cancelled',
  'superseded'
);

ALTER TABLE "private"."assignment_generations"
  ADD COLUMN "status" private.assignment_generation_status NOT NULL;

CREATE OR REPLACE FUNCTION private.validate_assignment_bookmark_subpart()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_subpart_type private.assignment_subpart_type;
begin
  select subpart.subpart_type
  into v_subpart_type
  from private.assignment_version_subparts as subpart
  where subpart.id = new.subpart_id
    and subpart.assignment_version_id = new.assignment_version_id
    and subpart.assignment_definition_id = new.assignment_definition_id
    and subpart.assignment_key = new.assignment_key
    and subpart.subpart_key = new.subpart_key;

  if v_subpart_type is distinct from 'bookmark' then
    raise exception using
      errcode = 'check_violation',
      message = 'bookmark_subpart_required';
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."validate_assignment_bookmark_subpart"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_assignment_generation (
  p_assignment_id uuid
)
  RETURNS TABLE (
    assignment_id              uuid,
    assignment_key             text,
    current_generation_id      uuid,
    current_status             text,
    current_assignment_version text,
    current_backend            text,
    pending_generation_id      uuid,
    pending_status             text,
    pending_assignment_version text,
    pending_backend            text,
    generation_locked          boolean,
    started_at                 timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_key private.assignment_key;
begin
  v_actor_profile_id := private.current_profile_id();

  select assignment.course_id, assignment.assignment_key
  into v_course_id, v_assignment_key
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where assignment.id = p_assignment_id;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  return query
  select p_assignment_id,
         v_assignment_key::text,
         current_generation.generation_id,
         current_generation.status::text,
         current_version.assignment_version::text,
         current_generation.backend::text,
         pending_generation.generation_id,
         pending_generation.status::text,
         pending_version.assignment_version::text,
         pending_generation.backend::text,
         state.generation_locked_at is not null,
         state.started_at
  from (select 1) as anchor
  left join private.assignment_learner_states as state
    on state.profile_id = v_actor_profile_id
   and state.assignment_id = p_assignment_id
   and state.course_id = v_course_id
  left join private.assignment_generations as current_generation
    on current_generation.profile_id = v_actor_profile_id
   and current_generation.assignment_id = p_assignment_id
   and current_generation.slot = 'current'
  left join private.assignment_versions as current_version
    on current_version.id = current_generation.assignment_version_id
   and current_version.assignment_definition_id = current_generation.assignment_definition_id
   and current_version.assignment_key = current_generation.assignment_key
  left join private.assignment_generations as pending_generation
    on pending_generation.profile_id = v_actor_profile_id
   and pending_generation.assignment_id = p_assignment_id
   and pending_generation.slot = 'pending'
  left join private.assignment_versions as pending_version
    on pending_version.id = pending_generation.assignment_version_id
   and pending_version.assignment_definition_id = pending_generation.assignment_definition_id
   and pending_version.assignment_key = pending_generation.assignment_key;
end
$function$;

ALTER FUNCTION "public"."get_my_assignment_generation"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.request_assignment_generation (
  p_assignment_id      uuid,
  p_assignment_version text,
  p_idempotency_key    text
)
  RETURNS TABLE (
    assignment_id      uuid,
    assignment_key     text,
    assignment_version text,
    backend            text,
    generation_id      uuid,
    status             text,
    slot               text,
    requested_at       timestamp with time zone,
    ready_at           timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_requested_version private.assignment_semver;
  v_idempotency_key private.assignment_idempotency_key;
  v_assignment private.assignments%rowtype;
  v_assignment_version private.assignment_semver;
  v_backend private.assignment_backend;
  v_state private.assignment_learner_states%rowtype;
  v_existing_generation private.assignment_generations%rowtype;
  v_current_generation private.assignment_generations%rowtype;
  v_pending_generation private.assignment_generations%rowtype;
  v_deadline timestamptz;
  v_generation private.assignment_generations%rowtype;
begin
  v_actor_profile_id := private.current_profile_id();

  -- Resolve membership before validating caller-supplied version/key domains.
  -- An unauthorized assignment therefore has one stable outward error.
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

  if p_assignment_version is null or p_idempotency_key is null then
    raise sqlstate 'PT400' using message = 'generation_request_required';
  end if;

  v_requested_version := p_assignment_version::private.assignment_semver;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  select version.assignment_version, version.backend
  into v_assignment_version, v_backend
  from private.assignment_versions as version
  where version.id = v_assignment.assignment_version_id
    and version.assignment_definition_id = v_assignment.assignment_definition_id
    and version.assignment_key = v_assignment.assignment_key;

  -- This row is the serialization point for current/pending replacement
  -- requests and the future grading/promotion transaction.
  insert into private.assignment_learner_states (
    profile_id,
    assignment_id,
    course_id
  )
  values (
    v_actor_profile_id,
    v_assignment.id,
    v_assignment.course_id
  )
  on conflict (profile_id, assignment_id) do nothing;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_actor_profile_id
    and state.assignment_id = v_assignment.id
  for update;

  -- Matching retries are returned after current authorization, even when the
  -- original generation is now superseded or the deadline has passed.
  select generation.*
  into v_existing_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.request_idempotency_key = v_idempotency_key;

  if found then
    if not exists (
      select 1
      from private.assignment_versions as version
      where version.id = v_existing_generation.assignment_version_id
        and version.assignment_definition_id = v_existing_generation.assignment_definition_id
        and version.assignment_key = v_existing_generation.assignment_key
        and version.assignment_version = v_requested_version
    ) then
      raise sqlstate 'PT409' using message = 'generation_idempotency_conflict';
    end if;

    return query
    select v_existing_generation.assignment_id,
           v_existing_generation.assignment_key::text,
           version.assignment_version::text,
           v_existing_generation.backend::text,
           v_existing_generation.generation_id,
           v_existing_generation.status::text,
           v_existing_generation.slot::text,
           v_existing_generation.requested_at,
           v_existing_generation.ready_at
    from private.assignment_versions as version
    where version.id = v_existing_generation.assignment_version_id
      and version.assignment_definition_id = v_existing_generation.assignment_definition_id
      and version.assignment_key = v_existing_generation.assignment_key;
    return;
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if v_assignment.availability <> 'enabled' then
    raise sqlstate 'PT409' using message = 'assignment_unavailable';
  end if;

  if v_requested_version <> v_assignment_version then
    raise sqlstate 'PT409' using message = 'assignment_version_mismatch';
  end if;

  v_deadline := private.effective_assignment_deadline(
    v_assignment.id,
    v_assignment.course_id,
    v_actor_profile_id
  );

  if v_deadline is not null and clock_timestamp() >= v_deadline then
    raise sqlstate 'PT409' using message = 'assignment_deadline_closed';
  end if;

  select generation.*
  into v_pending_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.slot = 'pending'
  for update;

  if found then
    raise sqlstate 'PT409' using message = 'generation_already_pending';
  end if;

  select generation.*
  into v_current_generation
  from private.assignment_generations as generation
  where generation.profile_id = v_actor_profile_id
    and generation.assignment_id = v_assignment.id
    and generation.slot = 'current'
  for update;

  insert into private.assignment_generations (
    profile_id,
    assignment_id,
    course_id,
    course_definition_key,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    assignment_key,
    backend,
    slot,
    status,
    request_idempotency_key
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
    v_backend,
    'pending',
    'pending',
    v_idempotency_key
  )
  returning * into v_generation;

  -- Static assignments have no external work, so their candidate is
  -- completed and promoted within this same transaction. Artifact and VM
  -- candidates remain pending until the orchestration stage completes them.
  if v_backend = 'static' then
    if v_current_generation.generation_id is not null then
      update private.assignment_generations as generation
      set slot = null,
          status = 'superseded',
          superseded_at = clock_timestamp()
      where generation.generation_id = v_current_generation.generation_id;
    end if;

    update private.assignment_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning * into v_generation;
  end if;

  return query
  select v_generation.assignment_id,
         v_generation.assignment_key::text,
         v_assignment_version::text,
         v_generation.backend::text,
         v_generation.generation_id,
         v_generation.status::text,
         v_generation.slot::text,
         v_generation.requested_at,
         v_generation.ready_at;
end
$function$;

ALTER FUNCTION "public"."request_assignment_generation"(uuid, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.set_my_assignment_bookmark (
  p_offering_key       text,
  p_assignment_key     text,
  p_assignment_version text,
  p_subpart_key        text,
  p_completed          boolean
)
  RETURNS TABLE (
    offering_key       text,
    assignment_key     text,
    assignment_version text,
    subpart_key        text,
    completed          boolean,
    updated_at         timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid;
  v_course_id uuid;
  v_assignment_id uuid;
  v_course_definition_key text;
  v_course_definition_release_id uuid;
  v_assignment_definition_id uuid;
  v_assignment_version_id uuid;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_subpart_id uuid;
  v_subpart_key private.assignment_subpart_key;
  v_updated_at timestamptz;
begin
  v_actor_profile_id := private.current_profile_id();

  if p_completed is null then
    raise sqlstate 'PT400' using message = 'bookmark_completion_required';
  end if;

  -- Assignment/version/subpart resolution and learner membership are one
  -- predicate, so staff, revoked learners, stale versions, and answer
  -- subparts receive the same not-found response.
  select course.id,
         assignment.id,
         assignment.course_definition_key,
         assignment.course_definition_release_id,
         assignment.assignment_definition_id,
         assignment.assignment_version_id,
         assignment.assignment_key,
         version.assignment_version,
         subpart.id,
         subpart.subpart_key
  into v_course_id,
       v_assignment_id,
       v_course_definition_key,
       v_course_definition_release_id,
       v_assignment_definition_id,
       v_assignment_version_id,
       v_assignment_key,
       v_assignment_version,
       v_subpart_id,
       v_subpart_key
  from public.courses as course
  join private.assignments as assignment
    on assignment.course_id = course.id
   and assignment.assignment_key = p_assignment_key
   and assignment.availability = 'enabled'
  join private.assignment_versions as version
    on version.id = assignment.assignment_version_id
   and version.assignment_definition_id = assignment.assignment_definition_id
   and version.assignment_key = assignment.assignment_key
   and version.assignment_version = p_assignment_version
  join private.assignment_version_subparts as subpart
    on subpart.assignment_version_id = version.id
   and subpart.assignment_definition_id = version.assignment_definition_id
   and subpart.assignment_key = version.assignment_key
   and subpart.subpart_key = p_subpart_key
   and subpart.subpart_type = 'bookmark'
  join public.course_memberships as membership
    on membership.course_id = course.id
   and membership.profile_id = v_actor_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where course.offering_key = p_offering_key
  for update of course;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_not_found';
  end if;

  insert into private.assignment_bookmarks (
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
    completed
  )
  values (
    v_actor_profile_id,
    v_assignment_id,
    v_course_id,
    v_course_definition_key,
    v_course_definition_release_id,
    v_assignment_definition_id,
    v_assignment_version_id,
    v_assignment_key,
    v_subpart_id,
    v_subpart_key,
    p_completed
  )
  on conflict (profile_id, assignment_id, subpart_id) do update
  set completed = excluded.completed
  returning assignment_bookmarks.updated_at into v_updated_at;

  return query
  select p_offering_key,
         v_assignment_key::text,
         v_assignment_version::text,
         v_subpart_key::text,
         p_completed,
         v_updated_at;
end
$function$;

ALTER FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_lifecycle_check"
    CHECK
    ((((status = 'pending'::private.assignment_generation_status) AND (slot = 'pending'::private.assignment_generation_slot) AND (ready_at IS NULL) AND (failed_at IS NULL) AND
    (cancelled_at IS NULL) AND (superseded_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'ready'::private.assignment_generation_status) AND (slot = 'current'::private.assignment_generation_slot) AND (ready_at IS
    NOT NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (superseded_at IS NULL) AND (terminal_reason IS NULL)) OR
    ((status = 'failed'::private.assignment_generation_status) AND (slot IS NULL) AND (ready_at IS NULL) AND (failed_at IS
    NOT NULL) AND (cancelled_at IS NULL) AND (superseded_at IS NULL) AND (terminal_reason IS
    NOT NULL)) OR ((status = 'cancelled'::private.assignment_generation_status) AND (slot IS NULL) AND (ready_at IS NULL) AND (failed_at IS NULL) AND (cancelled_at IS
    NOT NULL) AND (superseded_at IS NULL) AND (terminal_reason IS NOT NULL)) OR ((status = 'superseded'::private.assignment_generation_status) AND (slot IS NULL) AND (ready_at IS
    NOT NULL) AND (failed_at IS NULL) AND (cancelled_at IS NULL) AND (superseded_at IS NOT NULL) AND (terminal_reason IS NULL))));

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_release_mapping_fkey"
    FOREIGN KEY (course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.course_release_assignments(course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_learner_states"
  ADD CONSTRAINT "assignment_learner_states_assignment_fkey" FOREIGN KEY (assignment_id, course_id) REFERENCES private.assignments(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_state_fkey" FOREIGN KEY (profile_id, assignment_id, course_id)
    REFERENCES private.assignment_learner_states(profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_learner_states"
  ADD CONSTRAINT "assignment_learner_states_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD
    CONSTRAINT "assignments_generation_parent_unique" UNIQUE
    (id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key);

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_assignment_fkey"
    FOREIGN KEY (assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_generations"
  ADD CONSTRAINT "assignment_generations_assignment_fkey"
    FOREIGN KEY (assignment_id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.assignments(id, course_id, course_definition_key, course_definition_release_id, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

CREATE INDEX assignment_bookmarks_course_profile_idx ON private.assignment_bookmarks USING btree (course_id, profile_id, assignment_id, subpart_key);

CREATE INDEX assignment_generations_assignment_profile_idx ON private.assignment_generations USING btree (assignment_id, profile_id, created_at DESC);

CREATE INDEX assignment_generations_course_profile_idx ON private.assignment_generations USING btree (course_id, profile_id, created_at DESC);

CREATE UNIQUE INDEX assignment_generations_current_uidx ON private.assignment_generations USING btree (profile_id, assignment_id)
  WHERE (slot = 'current'::private.assignment_generation_slot);

CREATE UNIQUE INDEX assignment_generations_pending_uidx ON private.assignment_generations USING btree (profile_id, assignment_id)
  WHERE (slot = 'pending'::private.assignment_generation_slot);

CREATE INDEX assignment_learner_states_course_profile_idx ON private.assignment_learner_states USING btree (course_id, profile_id, assignment_id);

CREATE UNIQUE INDEX assignment_version_subparts_id_tuple_key_unique ON private.assignment_version_subparts
  USING btree (id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key);

ALTER TABLE "private"."assignment_bookmarks"
  ADD CONSTRAINT "assignment_bookmarks_subpart_fkey" FOREIGN KEY (subpart_id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key)
    REFERENCES private.assignment_version_subparts(id, assignment_version_id, assignment_definition_id, assignment_key, subpart_key) ON DELETE RESTRICT;

CREATE TRIGGER assignment_bookmarks_set_updated_at
  BEFORE UPDATE ON private.assignment_bookmarks
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_bookmarks_validate_subpart
  BEFORE INSERT OR UPDATE ON private.assignment_bookmarks
  FOR EACH ROW
  EXECUTE FUNCTION private.validate_assignment_bookmark_subpart();

CREATE TRIGGER assignment_learner_states_set_updated_at
  BEFORE UPDATE ON private.assignment_learner_states
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE POLICY "assignment_bookmarks_function_access" ON "private"."assignment_bookmarks"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_generations_function_access" ON "private"."assignment_generations"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_learner_states_function_access" ON "private"."assignment_learner_states"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

COMMENT ON FUNCTION "private"."validate_assignment_bookmark_subpart"() IS 'Defensive trigger validation preventing answer subparts from being stored as bookmarks.';

COMMENT ON FUNCTION "public"."get_my_assignment_generation"(uuid) IS 'Return only the authenticated learner current/pending generation summary.';

COMMENT ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) IS 'Learner-owned generation request with exact-version, deadline, lock, and idempotency enforcement.';

COMMENT ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) IS 'Set one authenticated learner bookmark without affecting grading or generation locks.';

COMMENT ON TABLE "private"."assignment_bookmarks" IS 'Learner-controlled completion projection restricted to bookmark subparts; it does not affect grades or generation locks.';

COMMENT ON TABLE "private"."assignment_generations" IS 'Durable learner generation history pinned to one exact offering release and assignment version.';

COMMENT ON TABLE "private"."assignment_learner_states" IS 'One serialized learner-assignment state row; generation requests, promotion, and grading lock this row.';

REVOKE ALL ON FUNCTION "private"."validate_assignment_bookmark_subpart"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_generation"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."get_my_assignment_generation"(uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_generation"(uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."get_my_assignment_generation"(uuid) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."request_assignment_generation"(uuid, text, text) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."set_my_assignment_bookmark"(text, text, text, text, boolean) TO "authenticated";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_bookmarks" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_bookmarks" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_generations" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_generations" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_learner_states" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_learner_states" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_slot" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_generation_status" TO "postgres";
