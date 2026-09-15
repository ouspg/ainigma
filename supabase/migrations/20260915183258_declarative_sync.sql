SET local check_function_bodies = off;

CREATE TABLE "private"."assignment_definitions" (
  "id"                    uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_definition_key" text                     NOT NULL,
  "created_at"            timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_definitions_definition_key_check" CHECK (((course_definition_key)::private.course_definition_key IS NOT NULL)),
  CONSTRAINT "assignment_definitions_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignment_definitions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_definitions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_group_deadline_events" (
  "id"                  bigint                   GENERATED ALWAYS AS IDENTITY NOT NULL,
  "assignment_group_id" uuid                     NOT NULL,
  "course_id"           uuid                     NOT NULL,
  "target_profile_id"   uuid,
  "previous_deadline"   timestamp with time zone,
  "new_deadline"        timestamp with time zone NOT NULL,
  "effective_deadline"  timestamp with time zone NOT NULL,
  "actor_profile_id"    uuid                     NOT NULL,
  "reason"              text                     NOT NULL,
  "created_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_group_deadline_events_pkey" PRIMARY KEY (id),
  CONSTRAINT "assignment_group_deadline_events_reason_check" CHECK (((reason = btrim(reason)) AND ((char_length(reason) >= 1) AND (char_length(reason) <= 2000)))),
  CONSTRAINT "assignment_group_deadline_events_target_check" CHECK (((target_profile_id IS NULL) OR (target_profile_id <> actor_profile_id)))
);

ALTER TABLE "private"."assignment_group_deadline_events"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_group_deadline_events"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_group_learner_extensions" (
  "assignment_group_id" uuid                     NOT NULL,
  "course_id"           uuid                     NOT NULL,
  "profile_id"          uuid                     NOT NULL,
  "extended_until"      timestamp with time zone NOT NULL,
  "created_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_group_learner_extensions_id_course_profile_unique" UNIQUE (assignment_group_id, course_id, profile_id),
  CONSTRAINT "assignment_group_learner_extensions_pkey" PRIMARY KEY (assignment_group_id, profile_id)
);

ALTER TABLE "private"."assignment_group_learner_extensions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_group_learner_extensions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_groups" (
  "id"                  uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_id"           uuid                     NOT NULL,
  "submission_deadline" timestamp with time zone,
  "created_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"          timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_groups_id_course_unique" UNIQUE (id, course_id),
  CONSTRAINT "assignment_groups_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignment_groups"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_groups"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_version_subparts" (
  "id"                       uuid                        NOT NULL DEFAULT gen_random_uuid(),
  "assignment_version_id"    uuid                        NOT NULL,
  "assignment_definition_id" uuid                        NOT NULL,
  "points"                   private.nonnegative_integer NOT NULL DEFAULT 0,
  "is_required"              boolean                     NOT NULL DEFAULT true,
  "max_answer_bytes"         private.positive_integer,
  "created_at"               timestamp with time zone    NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_version_subparts_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignment_version_subparts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_version_subparts"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignment_versions" (
  "id"                       uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "assignment_definition_id" uuid                     NOT NULL,
  "course_definition_key"    text                     NOT NULL,
  "required_labels"          jsonb                    NOT NULL DEFAULT '{}'::jsonb,
  "content_digest"           text,
  "created_at"               timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignment_versions_content_digest_check" CHECK (((content_digest IS NULL) OR (content_digest ~ '^[0-9a-f]{64}$'::text))),
  CONSTRAINT "assignment_versions_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignment_versions"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignment_versions"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."assignments" (
  "id"                           uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "course_id"                    uuid                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "course_definition_release_id" uuid                     NOT NULL,
  "assignment_definition_id"     uuid                     NOT NULL,
  "assignment_version_id"        uuid                     NOT NULL,
  "assignment_group_id"          uuid                     NOT NULL,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "assignments_id_course_unique" UNIQUE (id, course_id),
  CONSTRAINT "assignments_pkey" PRIMARY KEY (id)
);

ALTER TABLE "private"."assignments"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."assignments"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."course_release_assignments" (
  "course_definition_release_id" uuid                     NOT NULL,
  "course_definition_key"        text                     NOT NULL,
  "assignment_definition_id"     uuid                     NOT NULL,
  "assignment_version_id"        uuid                     NOT NULL,
  "created_at"                   timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "course_release_assignments_pkey" PRIMARY KEY (course_definition_release_id, assignment_definition_id)
);

ALTER TABLE "private"."course_release_assignments"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."course_release_assignments"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."worker_assignment_support" (
  "worker_host_id" uuid                     NOT NULL,
  "labels"         jsonb                    NOT NULL DEFAULT '{}'::jsonb,
  "created_at"     timestamp with time zone NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE "private"."worker_assignment_support"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_assignment_support"
  FORCE ROW LEVEL SECURITY;

CREATE TABLE "private"."worker_hosts" (
  "worker_host_id"             uuid                     NOT NULL,
  "database_login_role"        name                     NOT NULL,
  "host_label"                 text                     NOT NULL,
  "current_process_generation" uuid,
  "last_seen_at"               timestamp with time zone,
  "created_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  "updated_at"                 timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "worker_hosts_database_login_role_key" UNIQUE (database_login_role),
  CONSTRAINT "worker_hosts_label_check" CHECK (((host_label = btrim(host_label)) AND ((char_length(host_label) >= 1) AND (char_length(host_label) <= 128)))),
  CONSTRAINT "worker_hosts_pkey" PRIMARY KEY (worker_host_id),
  CONSTRAINT "worker_hosts_role_name_check"
    CHECK
    ((((database_login_role)::text = btrim((database_login_role)::text)) AND ((database_login_role)::text !~ '[[:space:]]'::text) AND ((char_length((database_login_role)::text) >=
    1) AND (char_length((database_login_role)::text) <= 63))))
);

ALTER TABLE "private"."worker_hosts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."worker_hosts"
  FORCE ROW LEVEL SECURITY;

CREATE DOMAIN "private"."assignment_capability" AS text CONSTRAINT "assignment_capability_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9:_-]{0,63}$'::text)));

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "required_capabilities" private.assignment_capability[] NOT NULL DEFAULT '{}'::private.assignment_capability[];

ALTER TABLE "private"."worker_assignment_support"
  ADD COLUMN "capabilities" private.assignment_capability[] NOT NULL DEFAULT '{}'::private.assignment_capability[];

CREATE DOMAIN "private"."assignment_group_key" AS text CONSTRAINT "assignment_group_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{1,63}$'::text)));

ALTER TABLE "private"."assignment_groups"
  ADD COLUMN "group_key" private.assignment_group_key NOT NULL;

CREATE DOMAIN "private"."assignment_idempotency_key" AS text CONSTRAINT "assignment_idempotency_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 8) AND (char_length(VALUE) <= 128)) AND (VALUE !~ '[[:space:]]'::text)));

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD COLUMN "idempotency_key" private.assignment_idempotency_key NOT NULL;

CREATE DOMAIN "private"."assignment_key" AS text CONSTRAINT "assignment_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{2,127}$'::text)));

ALTER TABLE "private"."assignment_definitions"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."assignments"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

ALTER TABLE "private"."course_release_assignments"
  ADD COLUMN "assignment_key" private.assignment_key NOT NULL;

CREATE DOMAIN "private"."assignment_semver_range" AS text CONSTRAINT "assignment_semver_range_check"
  CHECK (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 1) AND (char_length(VALUE) <= 255)) AND (VALUE !~ '[[:cntrl:]]'::text)));

ALTER TABLE "private"."worker_assignment_support"
  ADD COLUMN "assignment_version_range" private.assignment_semver_range NOT NULL;

CREATE DOMAIN "private"."assignment_semver" AS text CONSTRAINT "assignment_semver_check"
  CHECK
    (((VALUE = btrim(VALUE)) AND ((char_length(VALUE) >= 5) AND (char_length(VALUE) <= 255)) AND (VALUE ~
    '^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?$'::text)));

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "assignment_version" private.assignment_semver NOT NULL;

CREATE DOMAIN "private"."assignment_subpart_key" AS text CONSTRAINT "assignment_subpart_key_check"
  CHECK (((VALUE = btrim(VALUE)) AND (VALUE ~ '^[a-z][a-z0-9_-]{0,63}$'::text)));

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "subpart_key" private.assignment_subpart_key NOT NULL;

CREATE TYPE "private"."assignment_availability" AS ENUM (
  'draft',
  'enabled',
  'disabled'
);

ALTER TABLE "private"."assignments"
  ADD COLUMN "availability" private.assignment_availability NOT NULL DEFAULT 'enabled'::private.assignment_availability;

CREATE TYPE "private"."assignment_backend" AS ENUM (
  'static',
  'artifact',
  'vm'
);

ALTER TABLE "private"."assignment_versions"
  ADD COLUMN "backend" private.assignment_backend NOT NULL;

ALTER TABLE "private"."worker_assignment_support"
  ADD COLUMN "assignment_backend" private.assignment_backend NOT NULL;

CREATE TYPE "private"."assignment_normalizer" AS ENUM (
  'exact-v1',
  'trim-v1'
);

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "normalizer" private.assignment_normalizer;

CREATE TYPE "private"."assignment_subpart_type" AS ENUM (
  'learner_answer',
  'shared_answer',
  'bookmark'
);

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "subpart_type" private.assignment_subpart_type NOT NULL;

CREATE TYPE "private"."assignment_verifier_kind" AS ENUM (
  'shared',
  'generated'
);

ALTER TABLE "private"."assignment_version_subparts"
  ADD COLUMN "verifier_kind" private.assignment_verifier_kind;

CREATE TYPE "private"."worker_host_status" AS ENUM (
  'active',
  'draining',
  'disabled'
);

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "status" private.worker_host_status NOT NULL DEFAULT 'active'::private.worker_host_status;

CREATE TYPE "private"."worker_kind" AS ENUM (
  'artifact_builder',
  'vm_worker'
);

ALTER TABLE "private"."worker_hosts"
  ADD COLUMN "worker_kind" private.worker_kind NOT NULL;

CREATE OR REPLACE FUNCTION private.current_worker_host_id()
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT host.worker_host_id
    FROM private.worker_hosts host
   WHERE ((host.database_login_role = SESSION_USER) AND (host.status <> 'disabled'::private.worker_host_status));
END;

ALTER FUNCTION "private"."current_worker_host_id"() OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.effective_assignment_group_deadline (
  p_assignment_group_id uuid,
  p_course_id           uuid,
  p_profile_id          uuid
)
  RETURNS timestamp WITH time zone
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_effective_deadline timestamptz;
begin
  select case
    when group_row.submission_deadline is null then extension_row.extended_until
    when extension_row.extended_until is null then group_row.submission_deadline
    else greatest(group_row.submission_deadline, extension_row.extended_until)
  end
  into v_effective_deadline
  from private.assignment_groups as group_row
  left join private.assignment_group_learner_extensions as extension_row
    on extension_row.assignment_group_id = group_row.id
   and extension_row.course_id = group_row.course_id
   and extension_row.profile_id = p_profile_id
  where group_row.id = p_assignment_group_id
    and group_row.course_id = p_course_id;

  return v_effective_deadline;
end
$function$;

CREATE OR REPLACE FUNCTION private.effective_assignment_deadline (
  p_assignment_id uuid,
  p_course_id     uuid,
  p_profile_id    uuid
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
BEGIN ATOMIC
 SELECT private.effective_assignment_group_deadline(assignment.assignment_group_id, assignment.course_id, effective_assignment_deadline.p_profile_id)
  AS effective_assignment_group_deadline
    FROM private.assignments assignment
   WHERE ((assignment.id = effective_assignment_deadline.p_assignment_id) AND (assignment.course_id = effective_assignment_deadline.p_course_id));
END;

ALTER FUNCTION "private"."effective_assignment_deadline"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."effective_assignment_group_deadline"(uuid, uuid, uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_course_offering_assignments (
  p_offering_key text,
  p_assignments  jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_id uuid;
  v_course_definition_key text;
  v_release_id uuid;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_group_key private.assignment_group_key;
  v_deadline timestamptz;
  v_group_id uuid;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing private.assignments%rowtype;
  v_inserted integer := 0;
begin
  if p_offering_key is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;

  select course.id,
         course.course_definition_key,
         course.course_definition_release_id
  into v_course_id,
       v_course_definition_key,
       v_release_id
  from public.courses as course
  where course.offering_key = p_offering_key
  for update;

  if v_course_id is null then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
  loop
    if v_item->>'assignment_key' is null or v_item->>'group_key' is null then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_group_key := (v_item->>'group_key')::private.assignment_group_key;
    v_deadline := case
      when v_item ? 'submission_deadline'
        and v_item->>'submission_deadline' is not null
      then (v_item->>'submission_deadline')::timestamptz
      else null
    end;

    select group_row.id
    into v_group_id
    from private.assignment_groups as group_row
    where group_row.course_id = v_course_id
      and group_row.group_key = v_group_key
    for update;

    if v_group_id is null then
      insert into private.assignment_groups (
        course_id,
        group_key,
        submission_deadline
      )
      values (v_course_id, v_group_key, v_deadline)
      returning id into v_group_id;
    elsif (
      select group_row.submission_deadline
      from private.assignment_groups as group_row
      where group_row.id = v_group_id
    ) is distinct from v_deadline then
      raise sqlstate 'PT409' using message = 'assignment_group_deadline_mismatch';
    end if;

    select release_assignment.assignment_definition_id,
           release_assignment.assignment_version_id
    into v_definition_id,
         v_version_id
    from private.course_release_assignments as release_assignment
    where release_assignment.course_definition_release_id = v_release_id
      and release_assignment.course_definition_key = v_course_definition_key
      and release_assignment.assignment_key = v_assignment_key;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_not_published_in_release';
    end if;

    insert into private.assignments (
      course_id,
      course_definition_key,
      course_definition_release_id,
      assignment_definition_id,
      assignment_version_id,
      assignment_key,
      assignment_group_id
    )
    values (
      v_course_id,
      v_course_definition_key,
      v_release_id,
      v_definition_id,
      v_version_id,
      v_assignment_key,
      v_group_id
    )
    on conflict (course_id, assignment_key) do nothing
    returning * into v_existing;

    if v_existing.id is null then
      select assignment.*
      into strict v_existing
      from private.assignments as assignment
      where assignment.course_id = v_course_id
        and assignment.assignment_key = v_assignment_key
      for update;

      if v_existing.course_definition_release_id <> v_release_id
        or v_existing.assignment_definition_id <> v_definition_id
        or v_existing.assignment_version_id <> v_version_id
        or v_existing.assignment_group_id <> v_group_id
      then
        raise sqlstate 'PT409' using message = 'assignment_publication_conflict';
      end if;
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return v_inserted;
end
$function$;

ALTER FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.publish_course_release_assignments (
  p_course_definition_release_id uuid,
  p_assignments                  jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_course_definition_key text;
  v_item jsonb;
  v_assignment_key private.assignment_key;
  v_assignment_version private.assignment_semver;
  v_definition_id uuid;
  v_version_id uuid;
  v_existing_version_id uuid;
  v_inserted integer := 0;
begin
  if p_course_definition_release_id is null or p_assignments is null
    or pg_catalog.jsonb_typeof(p_assignments) <> 'array'
  then
    raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
  end if;

  select release.course_definition_key
  into v_course_definition_key
  from private.course_definition_releases as release
  where release.id = p_course_definition_release_id;

  if v_course_definition_key is null then
    raise sqlstate 'PT404' using message = 'course_definition_release_not_found';
  end if;

  for v_item in
    select value
    from pg_catalog.jsonb_array_elements(p_assignments) as item(value)
  loop
    if v_item->>'assignment_key' is null or v_item->>'assignment_version' is null then
      raise sqlstate 'PT400' using message = 'invalid_release_assignment_publication';
    end if;

    v_assignment_key := (v_item->>'assignment_key')::private.assignment_key;
    v_assignment_version := (v_item->>'assignment_version')::private.assignment_semver;

    select definition.id
    into v_definition_id
    from private.assignment_definitions as definition
    where definition.course_definition_key = v_course_definition_key
      and definition.assignment_key = v_assignment_key;

    select version.id
    into v_version_id
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition_id
      and version.assignment_version = v_assignment_version;

    if v_definition_id is null or v_version_id is null then
      raise sqlstate 'PT400' using message = 'assignment_version_not_registered';
    end if;

    insert into private.course_release_assignments (
      course_definition_release_id,
      course_definition_key,
      assignment_definition_id,
      assignment_version_id,
      assignment_key
    )
    values (
      p_course_definition_release_id,
      v_course_definition_key,
      v_definition_id,
      v_version_id,
      v_assignment_key
    )
    on conflict (course_definition_release_id, assignment_key) do nothing
    returning assignment_version_id into v_existing_version_id;

    if v_existing_version_id is null then
      select release_assignment.assignment_version_id
      into strict v_existing_version_id
      from private.course_release_assignments as release_assignment
      where release_assignment.course_definition_release_id = p_course_definition_release_id
        and release_assignment.assignment_key = v_assignment_key;

      if v_existing_version_id <> v_version_id then
        raise sqlstate 'PT409' using message = 'release_assignment_mapping_conflict';
      end if;
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return v_inserted;
end
$function$;

ALTER FUNCTION "private"."publish_course_release_assignments"(uuid, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_definition (
  p_course_definition_key text,
  p_assignment_key        text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_definition_id uuid;
  v_key private.assignment_key;
begin
  v_key := p_assignment_key::private.assignment_key;

  insert into private.assignment_definitions (
    course_definition_key,
    assignment_key
  )
  values (
    p_course_definition_key,
    v_key
  )
  on conflict (course_definition_key, assignment_key) do nothing
  returning id into v_definition_id;

  if v_definition_id is null then
    select definition.id
    into strict v_definition_id
    from private.assignment_definitions as definition
    where definition.course_definition_key = p_course_definition_key
      and definition.assignment_key = v_key;
  end if;

  return v_definition_id;
end
$function$;

ALTER FUNCTION "private"."register_assignment_definition"(text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_version (
  p_assignment_definition_id uuid,
  p_assignment_version       text,
  p_backend                  private.assignment_backend,
  p_required_capabilities    private.assignment_capability[] DEFAULT '{}'::private.assignment_capability[],
  p_required_labels          jsonb                           DEFAULT '{}'::jsonb,
  p_content_digest           text                            DEFAULT NULL::text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_version_id uuid;
  v_version private.assignment_semver;
  v_definition private.assignment_definitions%rowtype;
  v_existing private.assignment_versions%rowtype;
begin
  v_version := p_assignment_version::private.assignment_semver;

  select definition.*
  into v_definition
  from private.assignment_definitions as definition
  where definition.id = p_assignment_definition_id;

  if v_definition.id is null then
    raise sqlstate 'PT404' using message = 'assignment_definition_not_found';
  end if;

  insert into private.assignment_versions (
    assignment_definition_id,
    course_definition_key,
    assignment_key,
    assignment_version,
    backend,
    required_capabilities,
    required_labels,
    content_digest
  )
  values (
    v_definition.id,
    v_definition.course_definition_key,
    v_definition.assignment_key,
    v_version,
    p_backend,
    coalesce(p_required_capabilities, '{}'),
    coalesce(p_required_labels, '{}'),
    p_content_digest
  )
  on conflict (assignment_definition_id, assignment_version) do nothing
  returning id into v_version_id;

  if v_version_id is null then
    select version.*
    into strict v_existing
    from private.assignment_versions as version
    where version.assignment_definition_id = v_definition.id
      and version.assignment_version = v_version;

    if v_existing.backend <> p_backend
      or v_existing.required_capabilities <> coalesce(p_required_capabilities, '{}')
      or v_existing.required_labels <> coalesce(p_required_labels, '{}')
      or v_existing.content_digest is distinct from p_content_digest
    then
      raise sqlstate 'PT409' using message = 'assignment_version_metadata_mismatch';
    end if;

    v_version_id := v_existing.id;
  end if;

  return v_version_id;
end
$function$;

ALTER FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, private.assignment_capability[], jsonb, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_assignment_version_subpart (
  p_assignment_version_id uuid,
  p_subpart_key           text,
  p_subpart_type          private.assignment_subpart_type,
  p_points                integer                          DEFAULT 0,
  p_is_required           boolean                          DEFAULT true,
  p_normalizer            private.assignment_normalizer    DEFAULT NULL::private.assignment_normalizer,
  p_verifier_kind         private.assignment_verifier_kind DEFAULT NULL::private.assignment_verifier_kind,
  p_max_answer_bytes      integer                          DEFAULT NULL::integer
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_subpart_id uuid;
  v_subpart_key private.assignment_subpart_key;
  v_version private.assignment_versions%rowtype;
  v_existing private.assignment_version_subparts%rowtype;
begin
  v_subpart_key := p_subpart_key::private.assignment_subpart_key;

  select version.*
  into v_version
  from private.assignment_versions as version
  where version.id = p_assignment_version_id;

  if v_version.id is null then
    raise sqlstate 'PT404' using message = 'assignment_version_not_found';
  end if;

  insert into private.assignment_version_subparts (
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key,
    subpart_type,
    points,
    is_required,
    normalizer,
    verifier_kind,
    max_answer_bytes
  )
  values (
    v_version.id,
    v_version.assignment_definition_id,
    v_version.assignment_key,
    v_subpart_key,
    p_subpart_type,
    p_points,
    p_is_required,
    p_normalizer,
    p_verifier_kind,
    p_max_answer_bytes
  )
  on conflict (assignment_version_id, subpart_key) do nothing
  returning id into v_subpart_id;

  if v_subpart_id is null then
    select subpart.*
    into strict v_existing
    from private.assignment_version_subparts as subpart
    where subpart.assignment_version_id = v_version.id
      and subpart.subpart_key = v_subpart_key;

    if v_existing.subpart_type <> p_subpart_type
      or v_existing.points <> p_points
      or v_existing.is_required <> p_is_required
      or v_existing.normalizer is distinct from p_normalizer
      or v_existing.verifier_kind is distinct from p_verifier_kind
      or v_existing.max_answer_bytes is distinct from p_max_answer_bytes
    then
      raise sqlstate 'PT409' using message = 'assignment_subpart_metadata_mismatch';
    end if;

    v_subpart_id := v_existing.id;
  end if;

  return v_subpart_id;
end
$function$;

ALTER FUNCTION
  "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
  integer) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_worker_assignment_support (
  p_worker_host_id           uuid,
  p_assignment_backend       private.assignment_backend,
  p_assignment_version_range text,
  p_capabilities             private.assignment_capability[] DEFAULT '{}'::private.assignment_capability[],
  p_labels                   jsonb                           DEFAULT '{}'::jsonb
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_range private.assignment_semver_range;
begin
  v_range := p_assignment_version_range::private.assignment_semver_range;

  if p_worker_host_id is null or p_assignment_backend is null
    or not private.valid_assignment_semver_range(v_range::text)
  then
    raise sqlstate 'PT400' using message = 'invalid_worker_support';
  end if;

  if not exists (
    select 1 from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id
      and host.status <> 'disabled'
  ) then
    raise sqlstate 'PT404' using message = 'worker_host_not_found';
  end if;

  insert into private.worker_assignment_support (
    worker_host_id,
    assignment_backend,
    assignment_version_range,
    capabilities,
    labels
  )
  values (
    p_worker_host_id,
    p_assignment_backend,
    v_range,
    coalesce(p_capabilities, '{}'),
    coalesce(p_labels, '{}')
  )
  on conflict (worker_host_id, assignment_backend, assignment_version_range) do update
  set capabilities = excluded.capabilities,
      labels = excluded.labels;
end
$function$;

ALTER FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.register_worker_host (
  p_worker_host_id      uuid,
  p_database_login_role name,
  p_worker_kind         private.worker_kind,
  p_host_label          text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
  v_role oid;
  v_capability_role name;
begin
  if p_worker_host_id is null or p_database_login_role is null or p_worker_kind is null then
    raise sqlstate 'PT400' using message = 'invalid_worker_registration';
  end if;

  v_capability_role := case p_worker_kind
    when 'artifact_builder' then 'ainigma_artifact_builder'
    when 'vm_worker' then 'ainigma_vm_worker'
  end;

  select role_row.oid
  into v_role
  from pg_catalog.pg_roles as role_row
  where role_row.rolname = p_database_login_role
    and role_row.rolcanlogin
    and not role_row.rolsuper
    and not role_row.rolbypassrls
    and not role_row.rolcreaterole
    and not role_row.rolcreatedb
    and not role_row.rolreplication;

  if v_role is null then
    raise sqlstate 'PT400' using message = 'worker_login_role_not_eligible';
  end if;

  if not exists (
    select 1
    from pg_catalog.pg_auth_members as membership
    join pg_catalog.pg_roles as member_role on member_role.oid = membership.member
    join pg_catalog.pg_roles as capability_role on capability_role.oid = membership.roleid
    where member_role.oid = v_role
      and capability_role.rolname = v_capability_role
  ) then
    raise sqlstate 'PT400' using message = 'worker_login_role_capability_missing';
  end if;

  insert into private.worker_hosts (
    worker_host_id,
    database_login_role,
    worker_kind,
    host_label
  )
  values (
    p_worker_host_id,
    p_database_login_role,
    p_worker_kind,
    p_host_label
  )
  on conflict (worker_host_id) do nothing
  returning worker_host_id into v_worker_host_id;

  if v_worker_host_id is null then
    select host.worker_host_id
    into strict v_worker_host_id
    from private.worker_hosts as host
    where host.worker_host_id = p_worker_host_id;

    if exists (
      select 1
      from private.worker_hosts as host
      where host.worker_host_id = v_worker_host_id
        and (
          host.database_login_role <> p_database_login_role
          or host.worker_kind <> p_worker_kind
          or host.host_label <> p_host_label
        )
    ) then
      raise sqlstate 'PT409' using message = 'worker_registration_conflict';
    end if;
  end if;

  return v_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.start_worker_process (
  p_process_generation uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_worker_host_id uuid;
begin
  if p_process_generation is null then
    raise sqlstate 'PT400' using message = 'worker_process_generation_required';
  end if;

  v_worker_host_id := private.current_worker_host_id();
  if v_worker_host_id is null then
    raise sqlstate 'PT404' using message = 'worker_host_not_registered';
  end if;

  update private.worker_hosts as host
  set current_process_generation = p_process_generation,
      last_seen_at = clock_timestamp()
  where host.worker_host_id = v_worker_host_id
    and host.status = 'active';

  if not found then
    raise sqlstate 'PT403' using message = 'worker_host_not_active';
  end if;

  return v_worker_host_id;
end
$function$;

ALTER FUNCTION "private"."start_worker_process"(uuid) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_capabilities (
  p_capabilities private.assignment_capability[]
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((cardinality(p_capabilities) <= 32) AND (array_position(p_capabilities, (NULL::text)::private.assignment_capability) IS NULL) AND (NOT (EXISTS ( SELECT 1
            FROM unnest(valid_assignment_capabilities.p_capabilities) capability(VALUE)
           WHERE (((capability.value)::text <> btrim((capability.value)::text)) OR ((capability.value)::text !~ '^[a-z][a-z0-9:_-]{0,63}$'::text))))) AND
             (( SELECT count(*) AS count
            FROM unnest(valid_assignment_capabilities.p_capabilities) capability(VALUE)) = ( SELECT count(DISTINCT capability.value) AS count
            FROM unnest(valid_assignment_capabilities.p_capabilities) capability(VALUE))));
END;

ALTER FUNCTION "private"."valid_assignment_capabilities"(private.assignment_capability[]) OWNER TO "ainigma_function_owner";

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
            FROM jsonb_each_text(valid_assignment_labels.p_labels) label(key, VALUE)
           WHERE
             ((label.key !~ '^[a-z][a-z0-9_.:-]{0,63}$'::text) OR (label.value = btrim(''::text)) OR (label.value <> btrim(label.value)) OR (char_length(label.value) > 128))))));
END;

ALTER FUNCTION "private"."valid_assignment_labels"(jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.valid_assignment_semver_range (
  p_range text
)
  RETURNS boolean
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT ((btrim(p_range) = '*'::text) OR (NOT (EXISTS ( SELECT 1
            FROM unnest(regexp_split_to_array(btrim(valid_assignment_semver_range.p_range), '[[:space:]]+'::text)) range_part(VALUE)
           WHERE
             (range_part.value !~
             '^(\^|~|>=|<=|>|<|=)?(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?$'::text)))));
END;

ALTER FUNCTION "private"."valid_assignment_semver_range"(text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION public.extend_assignment_group_deadline (
  p_offering_key      text,
  p_group_key         text,
  p_new_deadline      timestamp with time zone,
  p_reason            text,
  p_idempotency_key   text,
  p_target_profile_id uuid                     DEFAULT NULL::uuid
)
  RETURNS TABLE (
    offering_key       text,
    group_key          text,
    target_profile_id  uuid,
    effective_deadline timestamp with time zone,
    event_id           bigint,
    extended_at        timestamp with time zone
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_actor_profile_id uuid := private.current_profile_id();
  v_group_key private.assignment_group_key;
  v_idempotency_key private.assignment_idempotency_key;
  v_course_id uuid;
  v_group_id uuid;
  v_group_deadline timestamptz;
  v_old_extension timestamptz;
  v_previous_deadline timestamptz;
  v_effective_deadline timestamptz;
  v_event private.assignment_group_deadline_events%rowtype;
  v_membership_role private.course_membership_role;
  v_membership_status private.course_membership_status;
begin
  v_group_key := p_group_key::private.assignment_group_key;
  v_idempotency_key := p_idempotency_key::private.assignment_idempotency_key;

  if p_new_deadline is null or p_new_deadline <= clock_timestamp() then
    raise sqlstate 'PT400' using message = 'deadline_must_be_in_the_future';
  end if;

  if p_reason is null
    or p_reason <> btrim(p_reason)
    or char_length(p_reason) not between 1 and 2000
  then
    raise sqlstate 'PT400' using message = 'invalid_deadline_extension_reason';
  end if;

  -- Lock in course -> group order, matching membership and publication paths.
  select course.id,
         group_row.id,
         group_row.submission_deadline
  into v_course_id,
       v_group_id,
       v_group_deadline
  from public.courses as course
  join private.assignment_groups as group_row
    on group_row.course_id = course.id
   and group_row.group_key = v_group_key
  where course.offering_key = p_offering_key
  for update of course, group_row;

  if v_course_id is null
    or not private.has_course_role(
      v_course_id,
      array['owner', 'instructor']::private.course_membership_role[]
    )
  then
    raise sqlstate 'PT404' using message = 'course_not_found';
  end if;

  if p_target_profile_id is not null then
    select membership.role, membership.status
    into v_membership_role, v_membership_status
    from public.course_memberships as membership
    where membership.course_id = v_course_id
      and membership.profile_id = p_target_profile_id
    for share;

    if v_membership_role is distinct from 'learner'
      or v_membership_status is distinct from 'active'
    then
      raise sqlstate 'PT404' using message = 'course_not_found';
    end if;

    select extension_row.extended_until
    into v_old_extension
    from private.assignment_group_learner_extensions as extension_row
    where extension_row.assignment_group_id = v_group_id
      and extension_row.course_id = v_course_id
      and extension_row.profile_id = p_target_profile_id
    for update;
  end if;

  select event_row.*
  into v_event
  from private.assignment_group_deadline_events as event_row
  where event_row.assignment_group_id = v_group_id
    and event_row.course_id = v_course_id
    and event_row.actor_profile_id = v_actor_profile_id
    and event_row.idempotency_key = v_idempotency_key;

  if v_event.id is not null then
    if v_event.target_profile_id is distinct from p_target_profile_id
      or v_event.new_deadline <> p_new_deadline
      or v_event.reason <> p_reason
    then
      raise sqlstate 'PT409' using message = 'deadline_extension_idempotency_conflict';
    end if;

    return query
    select p_offering_key,
           v_group_key::text,
           v_event.target_profile_id,
           v_event.effective_deadline,
           v_event.id,
           v_event.created_at;
    return;
  end if;

  if p_target_profile_id is null then
    if v_group_deadline is not null and p_new_deadline <= v_group_deadline then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    v_previous_deadline := v_group_deadline;
    update private.assignment_groups as group_row
    set submission_deadline = p_new_deadline
    where group_row.id = v_group_id
      and group_row.course_id = v_course_id;
  else
    v_previous_deadline := case
      when v_group_deadline is null then v_old_extension
      when v_old_extension is null then v_group_deadline
      else greatest(v_group_deadline, v_old_extension)
    end;

    if v_old_extension is not null and p_new_deadline <= v_old_extension then
      raise sqlstate 'PT400' using message = 'deadline_must_extend';
    end if;

    insert into private.assignment_group_learner_extensions (
      assignment_group_id,
      course_id,
      profile_id,
      extended_until
    )
    values (
      v_group_id,
      v_course_id,
      p_target_profile_id,
      p_new_deadline
    )
    on conflict (assignment_group_id, profile_id) do update
    set extended_until = excluded.extended_until;
  end if;

  v_effective_deadline := private.effective_assignment_group_deadline(
    v_group_id,
    v_course_id,
    p_target_profile_id
  );

  insert into private.assignment_group_deadline_events (
    assignment_group_id,
    course_id,
    target_profile_id,
    previous_deadline,
    new_deadline,
    effective_deadline,
    actor_profile_id,
    idempotency_key,
    reason
  )
  values (
    v_group_id,
    v_course_id,
    p_target_profile_id,
    v_previous_deadline,
    p_new_deadline,
    v_effective_deadline,
    v_actor_profile_id,
    v_idempotency_key,
    p_reason
  )
  returning * into v_event;

  return query
  select p_offering_key,
         v_group_key::text,
         v_event.target_profile_id,
         v_event.effective_deadline,
         v_event.id,
         v_event.created_at;
end
$function$;

ALTER FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."assignment_definitions"
  ADD CONSTRAINT "assignment_definitions_external_group_fkey" FOREIGN KEY (course_definition_key) REFERENCES private.course_definition_external_groups(course_definition_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_definitions"
  ADD CONSTRAINT "assignment_definitions_id_tuple_unique" UNIQUE (id, course_definition_key, assignment_key);

ALTER TABLE "private"."assignment_definitions"
  ADD CONSTRAINT "assignment_definitions_key_unique" UNIQUE (course_definition_key, assignment_key);

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD CONSTRAINT "assignment_group_deadline_events_actor_profile_id_fkey" FOREIGN KEY (actor_profile_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD CONSTRAINT "assignment_group_deadline_events_target_membership_fkey" FOREIGN KEY (course_id, target_profile_id) REFERENCES public.course_memberships(course_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_group_learner_extensions"
  ADD CONSTRAINT "assignment_group_learner_extensions_membership_fkey" FOREIGN KEY (course_id, profile_id) REFERENCES public.course_memberships(course_id, profile_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_groups"
  ADD CONSTRAINT "assignment_groups_course_id_fkey" FOREIGN KEY (course_id) REFERENCES public.courses(id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_groups"
  ADD CONSTRAINT "assignment_groups_course_key_unique" UNIQUE (course_id, group_key);

ALTER TABLE "private"."assignment_group_deadline_events"
  ADD CONSTRAINT "assignment_group_deadline_events_group_fkey" FOREIGN KEY (assignment_group_id, course_id) REFERENCES private.assignment_groups(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_group_learner_extensions"
  ADD CONSTRAINT "assignment_group_learner_extensions_group_fkey" FOREIGN KEY (assignment_group_id, course_id) REFERENCES private.assignment_groups(id, course_id)
    ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_contract_check"
    CHECK
    ((((subpart_type = 'bookmark'::private.assignment_subpart_type) AND ((points)::integer = 0) AND (normalizer IS NULL) AND (verifier_kind IS NULL) AND (max_answer_bytes IS NULL))
    OR ((subpart_type = ANY (ARRAY['learner_answer'::private.assignment_subpart_type, 'shared_answer'::private.assignment_subpart_type])) AND (normalizer IS
    NOT NULL) AND (verifier_kind IS NOT NULL) AND (((max_answer_bytes)::integer >= 1) AND ((max_answer_bytes)::integer <= 65536)))));

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_id_tuple_unique" UNIQUE (id, assignment_version_id, assignment_definition_id, subpart_key);

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_key_unique" UNIQUE (assignment_version_id, subpart_key);

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_shared_zero_check" CHECK (((subpart_type <> 'shared_answer'::private.assignment_subpart_type) OR ((points)::integer = 0)));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_definition_fkey" FOREIGN KEY (assignment_definition_id, course_definition_key, assignment_key)
    REFERENCES private.assignment_definitions(id, course_definition_key, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_definition_version_unique" UNIQUE (assignment_definition_id, assignment_version);

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_id_tuple_unique" UNIQUE (id, assignment_definition_id, assignment_key);

ALTER TABLE "private"."assignment_version_subparts"
  ADD CONSTRAINT "assignment_version_subparts_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_course_fkey" FOREIGN KEY (course_id, course_definition_key) REFERENCES public.courses(id, course_definition_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_course_key_unique" UNIQUE (course_id, assignment_key);

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_definition_fkey" FOREIGN KEY (assignment_definition_id, course_definition_key, assignment_key)
    REFERENCES private.assignment_definitions(id, course_definition_key, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_group_fkey" FOREIGN KEY (assignment_group_id, course_id) REFERENCES private.assignment_groups(id, course_id) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_id_course_key_unique" UNIQUE (id, course_id, assignment_key);

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_release_fkey" FOREIGN KEY (course_definition_release_id, course_definition_key)
    REFERENCES private.course_definition_releases(id, course_definition_key) ON DELETE RESTRICT;

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."course_release_assignments"
  ADD CONSTRAINT "course_release_assignments_definition_fkey" FOREIGN KEY (assignment_definition_id, course_definition_key, assignment_key)
    REFERENCES private.assignment_definitions(id, course_definition_key, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."course_release_assignments"
  ADD CONSTRAINT "course_release_assignments_key_unique" UNIQUE (course_definition_release_id, assignment_key);

ALTER TABLE "private"."course_release_assignments"
  ADD CONSTRAINT "course_release_assignments_release_fkey" FOREIGN KEY (course_definition_release_id, course_definition_key)
    REFERENCES private.course_definition_releases(id, course_definition_key) ON DELETE RESTRICT;

ALTER TABLE "private"."course_release_assignments"
  ADD
    CONSTRAINT "course_release_assignments_tuple_unique" UNIQUE
    (course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key);

ALTER TABLE "private"."assignments"
  ADD CONSTRAINT "assignments_release_mapping_fkey"
    FOREIGN KEY (course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    REFERENCES private.course_release_assignments(course_definition_release_id, course_definition_key, assignment_definition_id, assignment_version_id, assignment_key)
    ON DELETE RESTRICT;

ALTER TABLE "private"."course_release_assignments"
  ADD CONSTRAINT "course_release_assignments_version_fkey" FOREIGN KEY (assignment_version_id, assignment_definition_id, assignment_key)
    REFERENCES private.assignment_versions(id, assignment_definition_id, assignment_key) ON DELETE RESTRICT;

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_pkey" PRIMARY KEY (worker_host_id, assignment_backend, assignment_version_range);

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_worker_host_id_fkey" FOREIGN KEY (worker_host_id) REFERENCES private.worker_hosts(worker_host_id) ON DELETE RESTRICT;

CREATE INDEX assignment_definitions_course_definition_idx ON private.assignment_definitions USING btree (course_definition_key, assignment_key);

CREATE INDEX assignment_group_deadline_events_course_idx ON private.assignment_group_deadline_events USING btree (course_id, created_at DESC, id DESC);

CREATE UNIQUE INDEX assignment_group_deadline_events_idempotency_uidx ON private.assignment_group_deadline_events
  USING btree (assignment_group_id, course_id, actor_profile_id, idempotency_key);

CREATE INDEX assignment_group_deadline_events_target_idx ON private.assignment_group_deadline_events USING btree (course_id, target_profile_id, created_at DESC, id DESC);

CREATE INDEX assignment_group_extensions_profile_idx ON private.assignment_group_learner_extensions USING btree (course_id, profile_id, assignment_group_id);

CREATE INDEX assignment_groups_course_idx ON private.assignment_groups USING btree (course_id, group_key);

CREATE INDEX assignment_version_subparts_version_idx ON private.assignment_version_subparts USING btree (assignment_version_id, subpart_key);

CREATE INDEX assignment_versions_definition_idx ON private.assignment_versions USING btree (assignment_definition_id, assignment_version);

CREATE INDEX assignments_course_group_idx ON private.assignments USING btree (course_id, assignment_group_id, assignment_key);

CREATE INDEX assignments_definition_idx ON private.assignments USING btree (assignment_definition_id, course_id);

CREATE INDEX assignments_release_idx ON private.assignments USING btree (course_definition_release_id, course_id, assignment_key);

CREATE INDEX course_release_assignments_definition_idx ON private.course_release_assignments USING btree (assignment_definition_id, course_definition_release_id);

CREATE INDEX worker_assignment_support_backend_idx ON private.worker_assignment_support USING btree (assignment_backend, worker_host_id);

CREATE INDEX worker_hosts_status_idx ON private.worker_hosts USING btree (status, worker_host_id);

CREATE TRIGGER assignment_definitions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_definitions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_group_deadline_events_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_group_deadline_events
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_group_learner_extensions_set_updated_at
  BEFORE UPDATE ON private.assignment_group_learner_extensions
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_groups_set_updated_at
  BEFORE UPDATE ON private.assignment_groups
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER assignment_version_subparts_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_version_subparts
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignment_versions_reject_mutation
  BEFORE DELETE OR UPDATE ON private.assignment_versions
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER assignments_set_updated_at
  BEFORE UPDATE ON private.assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER course_release_assignments_reject_mutation
  BEFORE DELETE OR UPDATE ON private.course_release_assignments
  FOR EACH ROW
  EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER worker_hosts_set_updated_at
  BEFORE UPDATE ON private.worker_hosts
  FOR EACH ROW
  EXECUTE FUNCTION private.set_updated_at();

CREATE POLICY "assignment_definitions_function_access" ON "private"."assignment_definitions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_group_deadline_events_function_access" ON "private"."assignment_group_deadline_events"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_group_learner_extensions_function_access" ON "private"."assignment_group_learner_extensions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_groups_function_access" ON "private"."assignment_groups"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_version_subparts_function_access" ON "private"."assignment_version_subparts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignment_versions_function_access" ON "private"."assignment_versions"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "assignments_function_access" ON "private"."assignments"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "course_release_assignments_function_access" ON "private"."course_release_assignments"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "worker_assignment_support_function_access" ON "private"."worker_assignment_support"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

CREATE POLICY "worker_hosts_function_access" ON "private"."worker_hosts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

COMMENT ON FUNCTION "private"."current_worker_host_id"() IS 'Resolve worker authority from session_user; caller-supplied host IDs are not accepted.';

COMMENT ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) IS 'Publisher-only idempotent publication of release assignments into one offering.';

COMMENT ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp with time zone, text, text, uuid) IS 'Owner/instructor-only audited deadline extension; caller identity is derived from Auth.';

COMMENT ON TABLE "private"."assignment_definitions" IS 'Stable authored assignment identities within a reusable course definition.';

COMMENT ON TABLE "private"."assignment_group_deadline_events" IS 'Append-only audit evidence for global and learner-specific deadline extensions.';

COMMENT ON TABLE "private"."assignment_group_learner_extensions" IS 'Current learner-specific deadline extensions constrained to the same offering membership.';

COMMENT ON TABLE "private"."assignment_groups" IS 'Offering-specific assignment groups and their shared submission deadlines.';

COMMENT ON TABLE "private"."assignment_version_subparts" IS 'Immutable version-scoped interaction and scoring contracts.';

COMMENT ON TABLE "private"."assignment_versions" IS 'Immutable exact-SemVer assignment contracts. A version is not a content digest.';

COMMENT ON TABLE "private"."assignments" IS 'Offering-specific assignment identities pinned to one exact release and group.';

COMMENT ON TABLE "private"."course_release_assignments" IS 'Exact assignment-version mappings included in one compiler release.';

COMMENT ON TABLE "private"."worker_hosts" IS 'Operator-managed bindings between worker hosts and dedicated database login roles.';

GRANT USAGE ON TYPE "private"."assignment_capability" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_group_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_idempotency_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_key" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_semver" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_semver_range" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_subpart_key" TO "postgres";

REVOKE ALL ON FUNCTION "private"."current_worker_host_id"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_assignment_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."effective_assignment_group_deadline"(uuid, uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_course_offering_assignments"(text, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."publish_course_release_assignments"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."publish_course_release_assignments"(uuid, jsonb) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_assignment_definition"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_definition"(text, text) TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, private.assignment_capability[], jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_assignment_version"(uuid, text, private.assignment_backend, private.assignment_capability[], jsonb, text) TO "ainigma_publisher";

REVOKE ALL
  ON FUNCTION
    "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
    integer)
  FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION
    "private"."register_assignment_version_subpart"(uuid, text, private.assignment_subpart_type, integer, boolean, private.assignment_normalizer, private.assignment_verifier_kind,
    integer)
  TO "ainigma_publisher";

REVOKE ALL ON FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_assignment_support"(uuid, private.assignment_backend, text, private.assignment_capability[], jsonb) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."register_worker_host"(uuid, name, private.worker_kind, text) TO "ainigma_maintenance";

REVOKE ALL ON FUNCTION "private"."start_worker_process"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."start_worker_process"(uuid) TO "ainigma_artifact_builder", "ainigma_vm_worker";

REVOKE ALL ON FUNCTION "private"."valid_assignment_capabilities"(private.assignment_capability[]) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_assignment_labels"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."valid_assignment_semver_range"(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) FROM "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "ainigma_function_owner";

GRANT EXECUTE ON FUNCTION "public"."extend_assignment_group_deadline"(text, text, timestamp WITH time zone, text, text, uuid) TO "authenticated";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_artifact_builder";

GRANT USAGE ON SCHEMA "private" TO "ainigma_artifact_builder";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_publisher";

GRANT USAGE ON SCHEMA "private" TO "ainigma_publisher";

REVOKE ALL ON SCHEMA "private" FROM "ainigma_vm_worker";

GRANT USAGE ON SCHEMA "private" TO "ainigma_vm_worker";

GRANT INSERT, SELECT ON TABLE "private"."assignment_definitions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_definitions" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_group_deadline_events" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_group_deadline_events" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_group_learner_extensions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_group_learner_extensions" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignment_groups" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_groups" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_version_subparts" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_version_subparts" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."assignment_versions" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignment_versions" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."assignments" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."assignments" TO "postgres";

GRANT INSERT, SELECT ON TABLE "private"."course_release_assignments" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."course_release_assignments" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_assignment_support" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."worker_assignment_support" TO "postgres";

GRANT INSERT, SELECT, UPDATE ON TABLE "private"."worker_hosts" TO "ainigma_function_owner";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "private"."worker_hosts" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_availability" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_backend" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_normalizer" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_subpart_type" TO "postgres";

GRANT USAGE ON TYPE "private"."assignment_verifier_kind" TO "postgres";

GRANT USAGE ON TYPE "private"."worker_host_status" TO "postgres";

GRANT USAGE ON TYPE "private"."worker_kind" TO "postgres";

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_capabilities_check" CHECK (private.valid_assignment_capabilities(required_capabilities));

ALTER TABLE "private"."assignment_versions"
  ADD CONSTRAINT "assignment_versions_labels_check" CHECK (private.valid_assignment_labels(required_labels));

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_capabilities_check" CHECK (private.valid_assignment_capabilities(capabilities));

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_labels_check" CHECK (private.valid_assignment_labels(labels));

ALTER TABLE "private"."worker_assignment_support"
  ADD CONSTRAINT "worker_assignment_support_range_check" CHECK (private.valid_assignment_semver_range((assignment_version_range)::text));
