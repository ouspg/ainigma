SET local check_function_bodies = off;

CREATE TABLE "private"."learner_activity_events" (
  "event_id"      bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "profile_id"    uuid                     NOT NULL,
  "assignment_id" uuid                     NOT NULL,
  "course_id"     uuid                     NOT NULL,
  "generation_id" uuid                     NOT NULL,
  "occurred_at"   timestamp with time zone NOT NULL,
  "created_at"    timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "learner_activity_events_generation_key" UNIQUE (generation_id),
  CONSTRAINT "learner_activity_events_pkey" PRIMARY KEY (event_id),
  CONSTRAINT "learner_activity_events_profile_event_key" UNIQUE (profile_id, event_id),
  CONSTRAINT "learner_activity_events_time_check" CHECK ((created_at >= occurred_at))
);

ALTER TABLE "private"."learner_activity_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."learner_activity_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."learner_activity_inbox_states" (
  "profile_id"               uuid                     NOT NULL,
  "cleared_through_event_id" bigint                   NOT NULL,
  "created_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "learner_activity_inbox_states_pkey" PRIMARY KEY (profile_id)
);

ALTER TABLE "private"."learner_activity_inbox_states"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."learner_activity_inbox_states"
  FORCE ROW LEVEL SECURITY;

CREATE TYPE "private"."learner_activity_kind" AS ENUM (
  'artifact_ready',
  'vm_ready'
);

ALTER TABLE "private"."learner_activity_events"
  ADD COLUMN "event_kind" private.learner_activity_kind NOT NULL;

CREATE OR REPLACE FUNCTION private.broadcast_learner_activity_change (
  p_profile_id uuid,
  p_event_id   bigint
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_auth_user_id uuid;
begin
  for v_auth_user_id in
    select link.auth_user_id
    from private.auth_user_links as link
    where link.profile_id = p_profile_id
    order by link.auth_user_id
  loop
    begin
      perform realtime.send(
        jsonb_build_object('event_id', p_event_id),
        'activity_changed',
        'user:' || v_auth_user_id::text,
        true
      );
    exception
      when others then
        raise warning 'best-effort learner activity broadcast failed for event %: %',
          p_event_id,
          sqlerrm;
    end;
  end loop;
end
$function$;

ALTER FUNCTION "private"."broadcast_learner_activity_change"(uuid, bigint) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.complete_assignment_artifact_build (
  p_operation_id    uuid,
  p_lease_token     uuid,
  p_artifact_ref    text,
  p_artifact_digest text
)
  RETURNS TABLE (
    operation_id      uuid,
    generation_id     uuid,
    operation_status  text,
    generation_status text,
    slot              text,
    artifact_digest   text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_host private.worker_hosts%rowtype;
  v_operation private.assignment_generation_operations%rowtype;
  v_generation private.assignment_generations%rowtype;
  v_state private.assignment_learner_states%rowtype;
  v_artifact private.assignment_generation_artifacts%rowtype;
begin
  perform private.lock_assignment_execution(target.course_id, target.profile_id, true)
  from private.assignment_generation_operations as target
  where target.operation_id = p_operation_id;

  if p_operation_id is null or p_lease_token is null
    or p_artifact_ref is null or p_artifact_digest is null
  then
    raise sqlstate 'PT400' using message = 'artifact_completion_request_required';
  end if;

  if p_artifact_ref <> btrim(p_artifact_ref)
    or char_length(p_artifact_ref) not between 1 and 2048
    or p_artifact_ref ~ '[[:cntrl:]]'
    or not private.valid_sha256_hex(p_artifact_digest)
  then
    raise sqlstate 'PT400' using message = 'invalid_artifact_provenance';
  end if;

  v_worker_host_id := private.current_worker_host_id();

  select host.*
  into v_host
  from private.worker_hosts as host
  where host.worker_host_id = v_worker_host_id;

  if not found then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  if v_host.status <> 'active' or v_host.worker_kind <> 'artifact_builder' then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  select operation.*
  into v_operation
  from private.assignment_generation_operations as operation
  where operation.operation_id = p_operation_id
  for update;

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_operation_not_found';
  end if;

  if v_operation.operation_kind <> 'build_assignment_artifact'
    or v_operation.worker_host_id <> v_worker_host_id
    or v_operation.process_generation <> v_host.current_process_generation
    or v_operation.lease_token <> p_lease_token
  then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_conflict';
  end if;

  if v_operation.status = 'completed' then
    select artifact.*
    into v_artifact
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_operation.generation_id
      and artifact.profile_id = v_operation.profile_id
      and artifact.assignment_id = v_operation.assignment_id
      and artifact.course_id = v_operation.course_id;

    if not found
      or v_artifact.artifact_ref <> p_artifact_ref
      or v_artifact.artifact_digest <> p_artifact_digest
    then
      raise sqlstate 'PT409' using message = 'artifact_completion_conflict';
    end if;

    select generation.*
    into v_generation
    from private.assignment_generations as generation
    where generation.generation_id = v_operation.generation_id
      and generation.profile_id = v_operation.profile_id
      and generation.assignment_id = v_operation.assignment_id
      and generation.course_id = v_operation.course_id;

    return query
    select v_operation.operation_id,
           v_operation.generation_id,
           v_operation.status::text,
           v_generation.status::text,
           v_generation.slot::text,
           v_artifact.artifact_digest;
    return;
  end if;

  if v_operation.status <> 'claimed' then
    raise sqlstate 'PT409' using message = 'assignment_operation_not_claimed';
  end if;

  if v_operation.lease_expires_at <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'assignment_operation_lease_expired';
  end if;

  select state.*
  into v_state
  from private.assignment_learner_states as state
  where state.profile_id = v_operation.profile_id
    and state.assignment_id = v_operation.assignment_id
    and state.course_id = v_operation.course_id
  for update;

  if not found then
    raise sqlstate 'PT409' using message = 'assignment_state_not_found';
  end if;

  select generation.*
  into v_generation
  from private.assignment_generations as generation
  where generation.generation_id = v_operation.generation_id
    and generation.profile_id = v_operation.profile_id
    and generation.assignment_id = v_operation.assignment_id
    and generation.course_id = v_operation.course_id
  for update;

  if not found
    or v_generation.slot <> 'pending'
    or v_generation.status <> 'pending'
  then
    raise sqlstate 'PT409' using message = 'assignment_generation_not_pending';
  end if;

  if v_state.generation_locked_at is not null then
    raise sqlstate 'PT409' using message = 'assignment_generation_locked';
  end if;

  if not exists (
    select 1
    from private.assignment_versions as version
    join private.worker_assignment_support as support
      on support.worker_host_id = v_worker_host_id
     and support.assignment_backend = v_generation.backend
     and private.assignment_version_satisfies_range(
       version.assignment_version,
       support.assignment_version_range
     )
     and support.capabilities @> version.required_capabilities
     and support.labels @> version.required_labels
    where version.id = v_generation.assignment_version_id
      and version.assignment_definition_id = v_generation.assignment_definition_id
      and version.assignment_key = v_generation.assignment_key
  ) then
    raise sqlstate 'PT409' using message = 'worker_assignment_compatibility_mismatch';
  end if;

  if exists (
    select 1
    from private.assignment_generation_artifacts as artifact
    where artifact.generation_id = v_generation.generation_id
  ) then
    raise sqlstate 'PT409' using message = 'artifact_already_committed';
  end if;

  if exists (
    select 1
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_generation.assignment_version_id
      and subpart.assignment_definition_id = v_generation.assignment_definition_id
      and subpart.assignment_key = v_generation.assignment_key
      and subpart.subpart_type in ('learner_answer', 'shared_answer')
      and subpart.grading_mode = 'automatic'
      and not exists (
        select 1
        from private.assignment_verifiers as verifier
        where verifier.assignment_version_id = subpart.assignment_version_id
          and verifier.assignment_definition_id = subpart.assignment_definition_id
          and verifier.assignment_key = subpart.assignment_key
          and verifier.subpart_id = subpart.id
          and verifier.subpart_key = subpart.subpart_key
          and (
            (
              subpart.verifier_kind = 'shared'
              and verifier.verifier_kind = 'shared'
              and verifier.generation_id is null
            )
            or (
              subpart.verifier_kind = 'generated'
              and verifier.verifier_kind = 'generated'
              and verifier.generation_id = v_generation.generation_id
              and verifier.profile_id = v_generation.profile_id
              and verifier.assignment_id = v_generation.assignment_id
              and verifier.course_id = v_generation.course_id
            )
          )
      )
  ) then
    raise sqlstate 'PT409' using message = 'assignment_verifiers_incomplete';
  end if;

  if v_generation.backend = 'artifact'
    and not exists (
      select 1
      from private.assignment_generation_outputs as output
      where output.generation_id = v_generation.generation_id
        and output.profile_id = v_generation.profile_id
        and output.assignment_id = v_generation.assignment_id
        and output.course_id = v_generation.course_id
        and output.output_kind = 'download'
    )
  then
    raise sqlstate 'PT409' using message = 'assignment_download_output_required';
  end if;

  insert into private.assignment_generation_artifacts (
    generation_id,
    profile_id,
    assignment_id,
    course_id,
    operation_id,
    operation_kind,
    artifact_ref,
    artifact_digest
  )
  values (
    v_generation.generation_id,
    v_generation.profile_id,
    v_generation.assignment_id,
    v_generation.course_id,
    v_operation.operation_id,
    v_operation.operation_kind,
    p_artifact_ref,
    p_artifact_digest
  )
  returning * into v_artifact;

  if v_generation.backend = 'artifact' then
    update private.assignment_generations as generation
    set slot = null,
        status = 'superseded',
        superseded_at = clock_timestamp()
    where generation.profile_id = v_generation.profile_id
      and generation.assignment_id = v_generation.assignment_id
      and generation.slot = 'current';

    update private.assignment_generations as generation
    set slot = 'current',
        status = 'ready',
        ready_at = clock_timestamp()
    where generation.generation_id = v_generation.generation_id
    returning generation.* into v_generation;
  end if;

  update private.assignment_generation_operations as operation
  set status = 'completed',
      completed_at = clock_timestamp()
  where operation.operation_id = v_operation.operation_id
  returning operation.* into v_operation;

  if v_generation.backend = 'vm' then
    perform private.enqueue_assignment_operation(
      v_generation.generation_id,
      'provision_vm'
    );
  end if;

  return query
  select v_operation.operation_id,
         v_operation.generation_id,
         v_operation.status::text,
         v_generation.status::text,
         v_generation.slot::text,
         v_artifact.artifact_digest;
end
$function$;

CREATE OR REPLACE FUNCTION private.record_ready_assignment_activity()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_event_id bigint;
  v_event_kind private.learner_activity_kind;
begin
  v_event_kind := case new.backend
    when 'artifact' then 'artifact_ready'::private.learner_activity_kind
    when 'vm' then 'vm_ready'::private.learner_activity_kind
  end;

  insert into private.learner_activity_events (
    profile_id,
    assignment_id,
    course_id,
    generation_id,
    event_kind,
    occurred_at
  )
  values (
    new.profile_id,
    new.assignment_id,
    new.course_id,
    new.generation_id,
    v_event_kind,
    new.ready_at
  )
  on conflict on constraint learner_activity_events_generation_key do nothing
  returning event_id into v_event_id;

  if v_event_id is not null then
    perform private.broadcast_learner_activity_change(new.profile_id, v_event_id);
  end if;

  return new;
end
$function$;

ALTER FUNCTION "private"."record_ready_assignment_activity"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.clear_my_activity (
  p_through_event_id bigint
)
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_cleared_through_event_id bigint;
begin
  if p_through_event_id is null or p_through_event_id <= 0 then
    raise sqlstate 'PT400' using message = 'invalid_activity_cursor';
  end if;

  perform 1
  from private.learner_activity_events as activity
  where activity.profile_id = v_profile_id
    and activity.event_id = p_through_event_id;

  if not found then
    raise sqlstate 'PT404' using message = 'activity_not_found';
  end if;

  insert into private.learner_activity_inbox_states as inbox (
    profile_id,
    cleared_through_event_id
  )
  values (v_profile_id, p_through_event_id)
  on conflict (profile_id) do update
  set cleared_through_event_id = greatest(
    inbox.cleared_through_event_id,
    excluded.cleared_through_event_id
  )
  where inbox.cleared_through_event_id < excluded.cleared_through_event_id
  returning inbox.cleared_through_event_id into v_cleared_through_event_id;

  if found then
    perform private.broadcast_learner_activity_change(
      v_profile_id,
      v_cleared_through_event_id
    );
  else
    select inbox.cleared_through_event_id
    into strict v_cleared_through_event_id
    from private.learner_activity_inbox_states as inbox
    where inbox.profile_id = v_profile_id;
  end if;

  return v_cleared_through_event_id;
end
$function$;

ALTER FUNCTION "public"."clear_my_activity"(bigint) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.get_my_learning_workspace()
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
  v_result jsonb;
begin
  with enrolled_courses as (
    select
      course.id,
      course.offering_key,
      course.course_definition_key,
      course.course_definition_release_id,
      course.starts_at,
      course.ends_at
    from public.courses as course
    join public.course_memberships as membership
      on membership.course_id = course.id
     and membership.profile_id = v_profile_id
     and membership.status = 'active'
    where course.status in ('published', 'archived')
      or membership.role in ('owner', 'instructor')
  ),
  course_progress as (
    select
      course.id as course_id,
      count(*) filter (where score.is_required)::integer as required_total,
      count(*) filter (where score.is_required and score.completed)::integer as required_completed,
      private.rational_sum(
        score.earned_points_numerator,
        score.earned_points_denominator
      ) as earned_points,
      private.rational_sum(
        score.available_points_numerator,
        score.available_points_denominator
      ) as available_points,
      coalesce(bool_or(score.has_activity), false) as has_activity
    from enrolled_courses as course
    left join lateral private.assignment_subpart_scores(v_profile_id, course.id) as score
      on true
    group by course.id
  )
  select jsonb_build_object(
    'as_of', current_timestamp,
    'courses', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'offering_key', course.offering_key,
            'course_definition_key', course.course_definition_key,
            'course_definition_release_id', course.course_definition_release_id,
            'starts_at', course.starts_at,
            'ends_at', course.ends_at,
            'required_activities_completed', progress.required_completed,
            'required_activities_total', progress.required_total,
            'earned_points_numerator', (progress.earned_points).numerator::text,
            'earned_points_denominator', (progress.earned_points).denominator::text,
            'available_points_numerator', (progress.available_points).numerator::text,
            'available_points_denominator', (progress.available_points).denominator::text,
            'progress_percent', case
              when progress.required_total = 0 then null
              else (progress.required_completed::bigint * 100 / progress.required_total)::integer
            end,
            'progress_status', private.assignment_progress_status(
              progress.required_total,
              progress.required_completed,
              progress.has_activity
            )
          )
          order by course.offering_key
        )
        from enrolled_courses as course
        join course_progress as progress on progress.course_id = course.id
      ),
      '[]'::jsonb
    ),
    'announcements', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', announcement.id,
            'offering_key', announcement.offering_key,
            'title', announcement.title,
            'published_at', announcement.published_at
          )
          order by announcement.published_at desc, announcement.id desc
        )
        from (
          select
            announcement.id,
            course.offering_key,
            announcement.title,
            announcement.published_at
          from private.course_announcements as announcement
          join enrolled_courses as course on course.id = announcement.course_id
          order by announcement.published_at desc, announcement.id desc
          limit 20
        ) as announcement
      ),
      '[]'::jsonb
    ),
    -- Agenda must come from real scheduling events. Keep its contract explicit
    -- and empty until that durable projection exists.
    'agenda', '[]'::jsonb,
    'activity', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'event_id', activity.event_id,
            'offering_key', activity.offering_key,
            'assignment_id', activity.assignment_id,
            'assignment_key', activity.assignment_key,
            'activity_kind', activity.activity_kind,
            'occurred_at', activity.occurred_at,
            'is_cleared', activity.is_cleared
          )
          order by activity.event_id desc
        )
        from public.list_my_activity(null, 50) as activity
      ),
      '[]'::jsonb
    )
  )
  into v_result;

  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION public.list_my_activity (
  p_before_event_id bigint  DEFAULT NULL::bigint,
  p_limit           integer DEFAULT 50
)
  RETURNS TABLE (
    event_id       bigint,
    offering_key   text,
    assignment_id  uuid,
    assignment_key text,
    activity_kind  private.learner_activity_kind,
    occurred_at    timestamp with time zone,
    is_cleared     boolean
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid := private.current_profile_id();
begin
  if p_limit is null or p_limit not between 1 and 100 then
    raise sqlstate 'PT400' using message = 'invalid_activity_page_size';
  end if;

  if p_before_event_id is not null and p_before_event_id <= 0 then
    raise sqlstate 'PT400' using message = 'invalid_activity_cursor';
  end if;

  return query
  select
    activity.event_id,
    course.offering_key,
    activity.assignment_id,
    generation.assignment_key::text,
    activity.event_kind,
    activity.occurred_at,
    activity.event_id <= coalesce(inbox.cleared_through_event_id, 0)
  from private.learner_activity_events as activity
  join private.assignment_generations as generation
    on generation.generation_id = activity.generation_id
   and generation.profile_id = activity.profile_id
   and generation.assignment_id = activity.assignment_id
   and generation.course_id = activity.course_id
  join public.courses as course
    on course.id = activity.course_id
  join public.course_memberships as membership
    on membership.course_id = activity.course_id
   and membership.profile_id = activity.profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  left join private.learner_activity_inbox_states as inbox
    on inbox.profile_id = activity.profile_id
  where activity.profile_id = v_profile_id
    and (p_before_event_id is null or activity.event_id < p_before_event_id)
  order by activity.event_id desc
  limit p_limit;
end
$function$;

ALTER FUNCTION "public"."list_my_activity"(bigint, integer) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."learner_activity_events"
  ADD CONSTRAINT "learner_activity_events_generation_fkey" FOREIGN KEY (generation_id, profile_id, assignment_id, course_id)
    REFERENCES private.assignment_generations(generation_id, profile_id, assignment_id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_inbox_states"
  ADD CONSTRAINT "learner_activity_inbox_states_cursor_fkey" FOREIGN KEY (profile_id, cleared_through_event_id) REFERENCES private.learner_activity_events(profile_id, event_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."learner_activity_inbox_states"
  ADD CONSTRAINT "learner_activity_inbox_states_profile_id_fkey" FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

CREATE TRIGGER assignment_generations_record_ready_activity
  AFTER UPDATE OF status ON private.assignment_generations
  FOR EACH ROW
  WHEN
    (((old.status = 'pending'::private.assignment_generation_status) AND (new.status = 'ready'::private.assignment_generation_status) AND (new.backend = ANY
    (ARRAY['artifact'::private.assignment_backend, 'vm'::private.assignment_backend]))))
  EXECUTE FUNCTION private.record_ready_assignment_activity();

CREATE TRIGGER learner_activity_events_immutable
  BEFORE DELETE OR UPDATE ON private.learner_activity_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER learner_activity_inbox_states_set_updated_at
  BEFORE UPDATE ON private.learner_activity_inbox_states
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE POLICY "learner_activity_events_function_access" ON "private"."learner_activity_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "learner_activity_inbox_states_function_access" ON "private"."learner_activity_inbox_states"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "learner_activity_broadcast_receive" ON "realtime"."messages"
  FOR SELECT
  TO "authenticated"
  USING (((EXTENSION = 'broadcast'::text) AND (( SELECT realtime.topic() AS topic) = ('user:'::text || (( SELECT auth.uid() AS uid))::text))));

COMMENT ON FUNCTION "public"."clear_my_activity"(bigint) IS 'Advance the authenticated learner clear cursor through one owned activity event.';

COMMENT ON FUNCTION "public"."list_my_activity"(bigint, integer) IS 'Return one bounded keyset page of the authenticated learner activity history.';

COMMENT ON TABLE "private"."learner_activity_events" IS 'Immutable learner-visible assignment readiness history; Broadcast is derived delivery only.';

COMMENT ON TABLE "private"."learner_activity_inbox_states" IS 'One monotonic per-profile cursor hiding recent notifications without deleting activity history.';

REVOKE ALL ON FUNCTION "private"."broadcast_learner_activity_change"(uuid, bigint) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."record_ready_assignment_activity"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."clear_my_activity"(bigint) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."clear_my_activity"(bigint) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."clear_my_activity"(bigint) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."clear_my_activity"(bigint) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."list_my_activity"(bigint, integer) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."list_my_activity"(bigint, integer) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_activity"(bigint, integer) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."list_my_activity"(bigint, integer) TO "authenticated";

GRANT INSERT, SELECT ON TABLE "private"."learner_activity_events" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."learner_activity_events" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."learner_activity_inbox_states" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."learner_activity_inbox_states" TO "postgres";

GRANT USAGE ON TYPE "private"."learner_activity_kind" TO "postgres";
