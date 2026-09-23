-- Declarative course offerings: operational identity for authored course definitions.
-- Offering identity remains separate from reusable course content and from cohort membership state.
create table public.courses (
  id uuid primary key default gen_random_uuid(),
  offering_key text not null,
  course_definition_key text not null,
  -- A rolling offering may start before the first compiler release exists.
  -- Publication advances every non-archived offering, including from NULL.
  course_definition_release_id uuid,
  code text not null,
  status private.course_offering_status not null default 'draft',
  starts_at timestamptz,
  ends_at timestamptz,
  external_url text,
  membership_verification private.course_membership_verification not null default 'external_membership',
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint courses_offering_key_check check (
    offering_key ~ '^[a-z][a-z0-9-]{2,127}$'
  ),
  constraint courses_definition_offering_unique unique (course_definition_key, offering_key),
  constraint courses_course_definition_key_check check (
    (course_definition_key::private.course_definition_key) is not null
  ),
  constraint courses_course_definition_external_group_fkey foreign key (
    course_definition_key
  ) references private.course_definition_external_groups (course_definition_key) on delete restrict,
  constraint courses_course_definition_release_fkey foreign key (
    course_definition_release_id,
    course_definition_key
  ) references private.course_definition_releases (id, course_definition_key) on delete restrict,
  constraint courses_id_definition_key_unique unique (id, course_definition_key),
  constraint courses_code_check check (
    code = btrim(code) and char_length(code) between 1 and 32
  ),
  constraint courses_time_window_check check (
    ends_at is null or starts_at is null or ends_at > starts_at
  ),
  constraint courses_external_url_check check (
    external_url is null
    or (char_length(external_url) <= 2048 and external_url ~ '^https?://')
  )
);

comment on table public.courses is
  'Operational course offerings. Titles, navigation, and authored content remain in Git. Non-archived offerings follow successive compiler releases; a new offering may start without one and render the deployed web definition until the first release is published. Assignment publication still requires a concrete release.';
comment on column public.courses.offering_key is
  'Immutable term or cohort key, unique within a course definition. Web routes append it to the course definition key; the stored value stays separate.';
comment on column public.courses.course_definition_key is
  'Immutable key of the reusable Git-authored course definition rendered for this offering.';
comment on column public.courses.course_definition_release_id is
  'Latest compiler release reached by this rolling offering. NULL means no compiler release has been published since the offering was created, so the web app follows deployed content by course_definition_key. Non-archived offerings advance from NULL and between releases; archived offerings retain their final pointer. Assignment publication and grading require a non-null value.';
comment on column public.courses.membership_verification is
  'Post-approval course membership gate: external_membership requires the configured provider group; approval_only relies on first-party identity and request approval.';

create index courses_course_definition_key_idx
  on public.courses (course_definition_key);
create unique index courses_route_key_unique
  on public.courses ((course_definition_key || '-' || offering_key));
create index courses_course_definition_release_id_idx
  on public.courses (course_definition_release_id);

create index courses_status_window_idx
  on public.courses (status, starts_at, ends_at);
alter table public.courses
  add column enrollment_mode public.course_enrollment_mode not null default 'approval_required';

create trigger courses_set_updated_at
before update on public.courses
for each row execute function private.set_updated_at();
