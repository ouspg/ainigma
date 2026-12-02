-- Offering-wide announcements are operational data. Authored long-form offering
-- material remains in Git; this table stores only the dated participant feed item.
create table private.offering_announcements (
  id uuid primary key default gen_random_uuid(),
  offering_id uuid not null references public.offerings (id) on delete restrict,
  announcement_key text not null,
  title text not null,
  published_at timestamptz not null default clock_timestamp(),
  created_at timestamptz not null default clock_timestamp(),
  constraint offering_announcements_offering_key_unique unique (offering_id, announcement_key),
  constraint offering_announcements_key_check check (
    announcement_key ~ '^[a-z][a-z0-9-]{2,127}$'
  ),
  constraint offering_announcements_title_check check (
    title = btrim(title)
    and char_length(title) between 1 and 240
    and title !~ '[[:cntrl:]]'
  )
);

create index offering_announcements_offering_published_idx
  on private.offering_announcements (offering_id, published_at desc, id desc);

create trigger offering_announcements_reject_mutation
before update or delete on private.offering_announcements
for each row execute function private.reject_mutation();

comment on table private.offering_announcements is
  'Append-only dated announcements shown to active members of one offering.';
