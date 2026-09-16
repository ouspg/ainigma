SET local check_function_bodies = off;

DROP INDEX "private"."assignment_definitions_course_definition_idx";

DROP INDEX "private"."assignment_version_subparts_version_idx";

DROP INDEX "private"."assignment_versions_definition_idx";

ALTER TABLE "private"."assignment_version_subparts"
  DROP CONSTRAINT "assignment_version_subparts_contract_check";

ALTER TABLE "private"."assignment_version_subparts"
  DROP CONSTRAINT "assignment_version_subparts_shared_zero_check";

ALTER TABLE "private"."assignment_version_subparts"
  ALTER COLUMN "max_answer_bytes" DROP DEFAULT;

CREATE DOMAIN "private"."assignment_answer_byte_limit" AS integer CONSTRAINT "assignment_answer_byte_limit_check"
  CHECK (((VALUE >= 1) AND (VALUE <= 65536)));

ALTER TABLE "private"."assignment_version_subparts"
  ALTER COLUMN "max_answer_bytes" TYPE private.assignment_answer_byte_limit USING "max_answer_bytes"::private.assignment_answer_byte_limit;

CREATE TYPE "private"."assignment_progress_status" AS ENUM (
  'not_started',
  'in_progress',
  'completed'
);

CREATE TYPE "private"."assignment_subpart_input" AS (
  "subpart_key"      private.assignment_subpart_key,
  "subpart_type"     private.assignment_subpart_type,
  "points"           private.nonnegative_integer,
  "is_required"      boolean,
  "normalizer"       private.assignment_normalizer,
  "verifier_kind"    private.assignment_verifier_kind,
  "max_answer_bytes" private.assignment_answer_byte_limit,
  "shared_answer"    text,
  "pepper_id"        uuid
);

CREATE OR REPLACE FUNCTION private.assignment_progress_status (
  p_required_total     integer,
  p_required_completed integer,
  p_has_activity       boolean
)
  RETURNS private.assignment_progress_status
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select case
    when p_required_total > 0 and p_required_completed = p_required_total then 'completed'
    when p_has_activity then 'in_progress'
    else 'not_started'
  end::private.assignment_progress_status;
$function$;

ALTER FUNCTION "private"."assignment_progress_status"(integer, integer, boolean) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.assignment_subpart_scores (
  p_profile_id    uuid,
  p_course_id     uuid,
  p_assignment_id uuid DEFAULT NULL::uuid
)
  RETURNS TABLE (
    assignment_id     uuid,
    subpart_id        uuid,
    subpart_key       private.assignment_subpart_key,
    subpart_type      private.assignment_subpart_type,
    is_required       boolean,
    available_points  integer,
    earned_points     integer,
    completed         boolean,
    completion_source text,
    bookmarked        boolean,
    generation_locked boolean,
    has_activity      boolean
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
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

CREATE OR REPLACE FUNCTION private.assignment_required_answers_complete (
  p_assignment_id uuid,
  p_profile_id    uuid
)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((count(*) > 0) AND bool_and(score.completed))
    FROM (private.assignments assignment
      CROSS JOIN LATERAL private.assignment_subpart_scores(assignment_required_answers_complete.p_profile_id, assignment.course_id, assignment.id)
        score(assignment_id, subpart_id, subpart_key, subpart_type, is_required, available_points, earned_points, completed, completion_source, bookmarked, generation_locked,
        has_activity))
   WHERE
     ((assignment.id = assignment_required_answers_complete.p_assignment_id) AND score.is_required AND (score.subpart_type = ANY
     (ARRAY['learner_answer'::private.assignment_subpart_type, 'shared_answer'::private.assignment_subpart_type])));
END;

ALTER FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.jsonb_matches_object_shape (
  p_value    jsonb,
  p_required jsonb,
  p_optional jsonb DEFAULT '{}'::jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select case when jsonb_typeof(p_value) is distinct from 'object' then false else
    p_value ?& array(select jsonb_object_keys(p_required))
    and not exists (
      select 1 from jsonb_each(p_value) as field(key, value)
      where not ((p_required || p_optional) ? field.key)
        or (jsonb_typeof(field.value) is distinct from (p_required || p_optional)->>field.key
          and not (p_optional ? field.key and field.value = 'null'::jsonb))
    ) end;
$function$;

ALTER FUNCTION "private"."jsonb_matches_object_shape"(jsonb, jsonb, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.parse_assignment_subpart_input (
  p_value jsonb
)
  RETURNS private.assignment_subpart_input
  LANGUAGE plpgsql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
declare v_part private.assignment_subpart_input;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"subpart_key":"string","subpart_type":"string","points":"number","is_required":"boolean"}',
    '{"normalizer":"string","verifier_kind":"string","max_answer_bytes":"number","shared_answer":"string","pepper_id":"string"}')
    or (p_value->>'points') !~ '^[0-9]+$'
    or (p_value->>'max_answer_bytes') !~ '^[0-9]+$' then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;
  v_part := jsonb_populate_record(null::private.assignment_subpart_input, p_value);
  if not private.valid_assignment_subpart_contract(v_part.subpart_type, v_part.points,
    v_part.normalizer, v_part.verifier_kind, v_part.max_answer_bytes)
    or (v_part.verifier_kind = 'shared' and (v_part.shared_answer is null or v_part.pepper_id is null))
    or (v_part.verifier_kind is distinct from 'shared' and (v_part.shared_answer is not null or v_part.pepper_id is not null)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;
  return v_part;
end
$function$;

ALTER FUNCTION "private"."parse_assignment_subpart_input"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_assignment_release (
  p_offering_key        text,
  p_release_id          uuid,
  p_assignments         jsonb,
  p_expected_release_id uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course public.courses%rowtype;
  v_item jsonb;
  v_part_json jsonb;
  v_part private.assignment_subpart_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.assignment_capability[];
  v_mapping jsonb := '[]';
  v_offering jsonb := '[]';
  v_count integer;
begin
  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array'
    or p_release_id is null or p_expected_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  if jsonb_array_length(p_assignments) = 0 then
    raise sqlstate 'PT400' using message = 'empty_assignment_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_assignments) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"assignment_key":"string","assignment_version":"string","backend":"string","group_key":"string","subparts":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string"}'))
    or (select count(*) <> count(distinct value->>'assignment_key') from jsonb_array_elements(p_assignments)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  select * into v_course from public.courses where offering_key = p_offering_key for update;
  if not found then raise sqlstate 'PT404' using message = 'course_not_found'; end if;
  if v_course.status = 'archived' then
    raise sqlstate 'PT409' using message = 'course_offering_archived';
  end if;
  if v_course.course_definition_release_id not in (p_expected_release_id, p_release_id) then
    raise sqlstate 'PT409' using message = 'course_release_changed';
  end if;
  if not exists (select 1 from private.course_definition_releases
    where id = p_release_id and course_definition_key = v_course.course_definition_key) then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;
  -- Match the lower-level release publisher's lock order before registering
  -- subparts. Sort natural keys so multi-assignment publications also agree.
  perform pg_advisory_xact_lock(hashtextextended('assignment-release:' || p_release_id::text, 0));
  for v_item in select value from jsonb_array_elements(p_assignments) order by value->>'assignment_key'
  loop
    v_definition_id := private.register_assignment_definition(v_course.course_definition_key, v_item->>'assignment_key');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;
    select coalesce(array_agg(value::private.assignment_capability), '{}'::private.assignment_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_assignment_version(v_definition_id, v_item->>'assignment_version',
      (v_item->>'backend')::private.assignment_backend, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'subparts') as part(value)
      group by value->>'subpart_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_assignment_subpart';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'subparts') order by value->>'subpart_key'
    loop
      v_part := private.parse_assignment_subpart_input(v_part_json);
      if v_item->>'backend' = 'static' and v_part.verifier_kind = 'generated' then
        raise sqlstate 'PT400' using message = 'static_assignment_requires_shared_verifier';
      end if;
      perform private.register_assignment_version_subpart(v_version_id, v_part.subpart_key,
        v_part.subpart_type, v_part.points, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes);
      if v_part.verifier_kind = 'shared' then
        perform private.register_shared_assignment_verifier(v_version_id, v_part.subpart_key,
          v_part.shared_answer, v_part.pepper_id);
      end if;
    end loop;
    if (select count(*) from private.assignment_version_subparts where assignment_version_id = v_version_id)
      <> jsonb_array_length(v_item->'subparts') then
      raise sqlstate 'PT409' using message = 'assignment_subpart_set_mismatch';
    end if;
    v_mapping := v_mapping || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'assignment_version', v_item->>'assignment_version');
    v_offering := v_offering || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'group_key', v_item->>'group_key', 'submission_deadline', v_item->>'submission_deadline');
  end loop;
  perform private.publish_course_release_assignments(p_release_id, v_mapping);
  if (select count(*) from private.course_release_assignments where course_definition_release_id = p_release_id)
    <> jsonb_array_length(p_assignments) then
    raise sqlstate 'PT409' using message = 'release_assignment_set_mismatch';
  end if;
  update public.courses set course_definition_release_id = p_release_id
  where id = v_course.id and course_definition_release_id <> p_release_id;
  v_count := private.publish_course_offering_assignments(p_offering_key, v_offering);
  return v_count;
end
$function$;

ALTER FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_capabilities (
  p_capabilities private.assignment_capability[]
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((cardinality(p_capabilities) <= 32) AND (array_position(p_capabilities, (NULL::text)::private.assignment_capability) IS NULL) AND (( SELECT count(*) AS count
            FROM unnest(valid_assignment_capabilities.p_capabilities) capability(VALUE)) = ( SELECT count(DISTINCT capability.value) AS count
            FROM unnest(valid_assignment_capabilities.p_capabilities) capability(VALUE))));
END;

CREATE OR REPLACE FUNCTION private.valid_assignment_labels (
  p_labels jsonb
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((jsonb_typeof(p_labels) = 'object'::text) AND (( SELECT count(*) AS count
            FROM jsonb_object_keys(valid_assignment_labels.p_labels) label(key)) <= 64) AND (NOT (EXISTS ( SELECT 1
            FROM jsonb_each(valid_assignment_labels.p_labels) label(key, VALUE)
           WHERE
             ((label.key !~ '^[a-z][a-z0-9_.:-]{0,63}$'::text) OR (jsonb_typeof(label.value) <> 'string'::text) OR ((label.value #>> '{}'::text[]) = ''::text) OR ((label.value #>>
             '{}'::text[]) <> btrim((label.value #>> '{}'::text[]))) OR (char_length((label.value #>> '{}'::text[])) > 128))))));
END;

CREATE OR REPLACE FUNCTION private.valid_assignment_subpart_contract (
  p_type             private.assignment_subpart_type,
  p_points           integer,
  p_normalizer       private.assignment_normalizer,
  p_verifier_kind    private.assignment_verifier_kind,
  p_max_answer_bytes integer
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select coalesce(p_points >= 0 and (
    (p_type = 'bookmark' and p_points = 0 and p_normalizer is null
      and p_verifier_kind is null and p_max_answer_bytes is null)
    or (p_type in ('learner_answer', 'shared_answer')
      and (p_type <> 'shared_answer' or p_points = 0)
      and p_normalizer is not null and p_verifier_kind is not null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
  ), false);
$function$;

ALTER FUNCTION "private"."valid_assignment_subpart_contract"(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer)
  OWNER TO "ainigma_function_owner";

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
    select * from private.assignment_subpart_scores(v_actor_profile_id, v_course_id, v_assignment_id)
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
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity)::text,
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
    select * from private.assignment_subpart_scores(v_actor_profile_id, v_course_id)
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
         private.assignment_progress_status(summary.required_total, summary.required_completed, summary.has_activity)::text,
         summary.locked_count
  from summary;
end
$function$;

GRANT USAGE ON TYPE "private"."assignment_answer_byte_limit" TO "postgres";

REVOKE ALL ON FUNCTION "private"."assignment_progress_status"(integer, integer, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."assignment_subpart_scores"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."jsonb_matches_object_shape"(jsonb, jsonb, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."parse_assignment_subpart_input"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_assignment_release"(text, uuid, jsonb, uuid) TO "ainigma_publisher";

REVOKE ALL
  ON FUNCTION "private"."valid_assignment_subpart_contract"(private.assignment_subpart_type, integer, private.assignment_normalizer, private.assignment_verifier_kind, integer)
  FROM PUBLIC;

GRANT USAGE ON TYPE "private"."assignment_progress_status" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_subpart_input" TO "postgres";

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_contract_check"
    CHECK (private.valid_assignment_subpart_contract(subpart_type, (points)::integer, normalizer, verifier_kind, (max_answer_bytes)::integer));
