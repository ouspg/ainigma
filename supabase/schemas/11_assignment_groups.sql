-- Offering-specific assignment groups own shared deadlines. Learner-specific
-- extensions are kept separately so one offering never changes another.

create table private.assignment_groups (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.courses (id) on delete restrict,
  group_key private.assignment_group_key not null,
  submission_deadline timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_groups_id_course_unique unique (id, course_id),
  constraint assignment_groups_course_key_unique unique (course_id, group_key)
);

create table private.assignment_group_learner_extensions (
  assignment_group_id uuid not null,
  course_id uuid not null,
  profile_id uuid not null,
  extended_until timestamptz not null,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  primary key (assignment_group_id, profile_id),
  constraint assignment_group_learner_extensions_group_fkey foreign key (
    assignment_group_id,
    course_id
  ) references private.assignment_groups (id, course_id) on delete restrict,
  constraint assignment_group_learner_extensions_membership_fkey foreign key (
    course_id,
    profile_id
  ) references public.course_memberships (course_id, profile_id) on delete restrict,
  constraint assignment_group_learner_extensions_id_course_profile_unique unique (
    assignment_group_id,
    course_id,
    profile_id
  )
);

create table private.assignment_group_deadline_events (
  id bigint generated always as identity primary key,
  assignment_group_id uuid not null,
  course_id uuid not null,
  target_profile_id uuid,
  previous_deadline timestamptz,
  new_deadline timestamptz not null,
  effective_deadline timestamptz not null,
  actor_profile_id uuid not null references public.profiles (id) on delete restrict,
  idempotency_key private.assignment_idempotency_key not null,
  reason text not null,
  created_at timestamptz not null default clock_timestamp(),
  constraint assignment_group_deadline_events_group_fkey foreign key (
    assignment_group_id,
    course_id
  ) references private.assignment_groups (id, course_id) on delete restrict,
  constraint assignment_group_deadline_events_target_membership_fkey foreign key (
    course_id,
    target_profile_id
  ) references public.course_memberships (course_id, profile_id) on delete restrict,
  constraint assignment_group_deadline_events_reason_check check (
    reason = btrim(reason) and char_length(reason) between 1 and 2000
  ),
  constraint assignment_group_deadline_events_target_check check (
    target_profile_id is null or target_profile_id <> actor_profile_id
  )
);

create unique index assignment_group_deadline_events_idempotency_uidx
  on private.assignment_group_deadline_events (
    assignment_group_id,
    course_id,
    actor_profile_id,
    idempotency_key
  );

create index assignment_groups_course_idx
  on private.assignment_groups (course_id, group_key);
create index assignment_group_extensions_profile_idx
  on private.assignment_group_learner_extensions (course_id, profile_id, assignment_group_id);
create index assignment_group_deadline_events_course_idx
  on private.assignment_group_deadline_events (course_id, created_at desc, id desc);
create index assignment_group_deadline_events_target_idx
  on private.assignment_group_deadline_events (course_id, target_profile_id, created_at desc, id desc);

create trigger assignment_groups_set_updated_at
before update on private.assignment_groups
for each row execute function private.set_updated_at();

create trigger assignment_group_learner_extensions_set_updated_at
before update on private.assignment_group_learner_extensions
for each row execute function private.set_updated_at();

create trigger assignment_group_deadline_events_reject_mutation
before update or delete on private.assignment_group_deadline_events
for each row execute function private.reject_mutation();

create function private.effective_assignment_group_deadline(
  p_assignment_group_id uuid,
  p_course_id uuid,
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

comment on table private.assignment_groups is
  'Offering-specific assignment groups and their shared submission deadlines.';
comment on table private.assignment_group_learner_extensions is
  'Current learner-specific deadline extensions constrained to the same offering membership.';
comment on table private.assignment_group_deadline_events is
  'Append-only audit evidence for global and learner-specific deadline extensions.';
