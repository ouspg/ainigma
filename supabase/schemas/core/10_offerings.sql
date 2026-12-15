-- Declarative offerings: operational identity for authored tracks.
-- Offering identity remains separate from reusable track content and from cohort membership state.
create table public.offerings (
  id uuid primary key default gen_random_uuid(),
  offering_key private.offering_key not null,
  track_key private.track_key not null,
  -- A rolling offering may start before the first compiler release exists.
  -- Publication advances every non-archived offering, including from NULL.
  track_release_id uuid,
  code text not null,
  status private.offering_status not null default 'draft',
  starts_at timestamptz,
  ends_at timestamptz,
  external_url text,
  route_key text not null generated always as (track_key || '-' || offering_key) stored
    constraint offerings_route_key_unique unique,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint offerings_track_offering_unique unique (track_key, offering_key),
  constraint offerings_track_fkey foreign key (
    track_key
  ) references private.tracks (track_key) on delete restrict,
  constraint offerings_track_release_fkey foreign key (
    track_release_id,
    track_key
  ) references private.track_releases (id, track_key) on delete restrict,
  constraint offerings_id_track_key_unique unique (id, track_key),
  constraint offerings_code_check check (
    code = btrim(code) and char_length(code) between 1 and 32
  ),
  constraint offerings_time_window_check check (
    ends_at is null or starts_at is null or ends_at > starts_at
  ),
  constraint offerings_external_url_check check (
    external_url is null
    or (char_length(external_url) <= 2048 and external_url ~ '^https?://')
  )
);

comment on table public.offerings is
  'Operational offerings. Titles, navigation, and authored content remain in Git. Non-archived offerings follow successive compiler releases; a new offering may start without one and render the deployed web definition until the first release is published. Task publication still requires a concrete release.';
comment on column public.offerings.offering_key is
  'Immutable term or cohort key, unique within a track. Web routes append it to the track key; the stored value stays separate.';
comment on column public.offerings.track_key is
  'Immutable key of the reusable Git-authored track rendered for this offering.';
comment on column public.offerings.track_release_id is
  'Latest compiler release reached by this rolling offering. NULL means no compiler release has been published since the offering was created, so the web app follows deployed content by track_key. Non-archived offerings advance from NULL and between releases; archived offerings retain their final pointer. Task publication and scoring require a non-null value.';

create index offerings_track_key_idx
  on public.offerings (track_key);
create index offerings_track_release_id_idx
  on public.offerings (track_release_id);

create index offerings_status_window_idx
  on public.offerings (status, starts_at, ends_at);
create trigger offerings_set_updated_at
before update on public.offerings
for each row execute function private.set_updated_at();

-- Dedicated offerings take their first release once and use a separate
-- server-controlled execution window per managed participant.
create table private.managed_offerings (
  offering_id uuid primary key references public.offerings (id) on delete restrict
);

alter table private.managed_participants
  add constraint managed_participants_offering_fkey foreign key (offering_id)
  references private.managed_offerings (offering_id) on delete restrict;

create function private.pin_managed_offering(p_offering_id uuid)
returns void
language plpgsql
set search_path = ''
as $function$
begin
  perform 1 from public.offerings as offering where offering.id = p_offering_id
    and offering.track_release_id is null and offering.status <> 'archived'
  for no key update;
  if not found then
    if exists (select 1 from private.managed_offerings where offering_id = p_offering_id) then
      return;
    end if;
    raise sqlstate 'PT409' using message = 'empty_offering_required';
  end if;
  insert into private.managed_offerings (offering_id) values (p_offering_id)
  on conflict do nothing;
end
$function$;
