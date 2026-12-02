-- Offering-specific categories own shared deadlines. Participant-specific
-- extensions are kept separately so one offering never changes another.

create table private.categories (
  id uuid primary key default gen_random_uuid(),
  offering_id uuid not null references public.offerings (id) on delete restrict,
  category_key private.category_key not null,
  submission_deadline timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint categories_id_offering_unique unique (id, offering_id),
  constraint categories_offering_key_unique unique (offering_id, category_key)
);

create table private.category_participant_extensions (
  category_id uuid not null,
  offering_id uuid not null,
  profile_id uuid not null,
  extended_until timestamptz not null,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  primary key (category_id, profile_id),
  constraint category_participant_extensions_group_fkey foreign key (
    category_id,
    offering_id
  ) references private.categories (id, offering_id) on delete restrict,
  constraint category_participant_extensions_membership_fkey foreign key (
    offering_id,
    profile_id
  ) references public.offering_memberships (offering_id, profile_id) on delete restrict,
  constraint category_participant_extensions_id_offering_profile_key unique (
    category_id,
    offering_id,
    profile_id
  )
);

create table private.category_deadline_events (
  id bigint generated always as identity primary key,
  category_id uuid not null,
  offering_id uuid not null,
  target_profile_id uuid,
  previous_deadline timestamptz,
  new_deadline timestamptz not null,
  effective_deadline timestamptz not null,
  actor_profile_id uuid not null references public.profiles (id) on delete restrict,
  idempotency_key private.task_idempotency_key not null,
  reason private.reason_text not null,
  created_at timestamptz not null default clock_timestamp(),
  constraint category_deadline_events_group_fkey foreign key (
    category_id,
    offering_id
  ) references private.categories (id, offering_id) on delete restrict,
  constraint category_deadline_events_target_membership_fkey foreign key (
    offering_id,
    target_profile_id
  ) references public.offering_memberships (offering_id, profile_id) on delete restrict,
  constraint category_deadline_events_target_check check (
    target_profile_id is null or target_profile_id <> actor_profile_id
  )
);

create unique index category_deadline_events_idempotency_uidx
  on private.category_deadline_events (
    category_id,
    offering_id,
    actor_profile_id,
    idempotency_key
  );

create index categories_offering_idx
  on private.categories (offering_id, category_key);
create index category_extensions_profile_idx
  on private.category_participant_extensions (offering_id, profile_id, category_id);
create index category_deadline_events_offering_idx
  on private.category_deadline_events (offering_id, created_at desc, id desc);
create index category_deadline_events_target_idx
  on private.category_deadline_events (offering_id, target_profile_id, created_at desc, id desc);

create trigger categories_set_updated_at
before update on private.categories
for each row execute function private.set_updated_at();

create trigger category_participant_extensions_set_updated_at
before update on private.category_participant_extensions
for each row execute function private.set_updated_at();

create trigger category_deadline_events_reject_mutation
before update or delete on private.category_deadline_events
for each row execute function private.reject_mutation();

create function private.effective_category_deadline(
  p_category_id uuid,
  p_offering_id uuid,
  p_profile_id uuid
)
returns timestamptz
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_effective_deadline timestamptz;
begin
  select case
    when group_row.submission_deadline is null then extension_row.extended_until
    when extension_row.extended_until is null then group_row.submission_deadline
    else greatest(group_row.submission_deadline, extension_row.extended_until)
  end
  into v_effective_deadline
  from private.categories as group_row
  left join private.category_participant_extensions as extension_row
    on extension_row.category_id = group_row.id
   and extension_row.offering_id = group_row.offering_id
   and extension_row.profile_id = p_profile_id
  where group_row.id = p_category_id
    and group_row.offering_id = p_offering_id;

  return v_effective_deadline;
end
$function$;

comment on table private.categories is
  'Offering-specific categories and their shared submission deadlines.';
comment on table private.category_participant_extensions is
  'Current participant-specific deadline extensions constrained to the same offering membership.';
comment on table private.category_deadline_events is
  'Append-only audit evidence for global and participant-specific deadline extensions.';
