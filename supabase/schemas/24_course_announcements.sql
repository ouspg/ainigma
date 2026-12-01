-- Course-wide announcements are operational data. Authored long-form course
-- material remains in Git; this table stores only the dated participant feed item.
create table private.course_announcements (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.courses (id) on delete restrict,
  announcement_key text not null,
  title text not null,
  published_at timestamptz not null default clock_timestamp(),
  created_at timestamptz not null default clock_timestamp(),
  constraint course_announcements_course_key_unique unique (course_id, announcement_key),
  constraint course_announcements_key_check check (
    announcement_key ~ '^[a-z][a-z0-9-]{2,127}$'
  ),
  constraint course_announcements_title_check check (
    title = btrim(title)
    and char_length(title) between 1 and 240
    and title !~ '[[:cntrl:]]'
  )
);

create index course_announcements_course_published_idx
  on private.course_announcements (course_id, published_at desc, id desc);

create trigger course_announcements_reject_mutation
before update or delete on private.course_announcements
for each row execute function private.reject_mutation();

comment on table private.course_announcements is
  'Append-only dated announcements shown to active members of one course offering.';
