-- Durable learner state for generation requests and bookmark completion.
-- The learner-assignment row is the serialization point shared by generation
-- requests, future promotion, and grading transactions.

create table private.assignment_learner_states (
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  started_at timestamptz not null default clock_timestamp(),
  generation_locked_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_learner_states_pkey primary key (profile_id, assignment_id),
  constraint assignment_learner_states_assignment_unique unique (
    profile_id,
    assignment_id,
    course_id
  ),
  constraint assignment_learner_states_assignment_fkey foreign key (
    assignment_id,
    course_id
  ) references private.assignments (id, course_id) on delete restrict,
  constraint assignment_learner_states_membership_fkey foreign key (
    course_id,
    profile_id
  ) references public.course_memberships (course_id, profile_id) on delete restrict,
  constraint assignment_learner_states_lock_check check (
    generation_locked_at is null or generation_locked_at >= started_at
  )
);

create index assignment_learner_states_course_profile_idx
  on private.assignment_learner_states (course_id, profile_id, assignment_id);

create trigger assignment_learner_states_set_updated_at
before update on private.assignment_learner_states
for each row execute function private.set_updated_at();

create table private.assignment_generations (
  generation_id uuid primary key default gen_random_uuid(),
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  course_definition_key text not null,
  course_definition_release_id uuid not null,
  assignment_definition_id uuid not null,
  assignment_version_id uuid not null,
  assignment_key private.assignment_key not null,
  backend private.assignment_backend not null,
  slot private.assignment_generation_slot,
  status private.assignment_generation_status not null,
  request_idempotency_key private.assignment_idempotency_key not null,
  requested_at timestamptz not null default clock_timestamp(),
  ready_at timestamptz,
  failed_at timestamptz,
  cancelled_at timestamptz,
  superseded_at timestamptz,
  terminal_reason text,
  created_at timestamptz not null default clock_timestamp(),
  constraint assignment_generations_state_fkey foreign key (
    profile_id,
    assignment_id,
    course_id
  ) references private.assignment_learner_states (
    profile_id,
    assignment_id,
    course_id
  ) on delete restrict,
  constraint assignment_generations_membership_fkey foreign key (
    course_id,
    profile_id
  ) references public.course_memberships (course_id, profile_id) on delete restrict,
  constraint assignment_generations_assignment_fkey foreign key (
    assignment_id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) references private.assignments (
    id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) on delete restrict,
  constraint assignment_generations_version_fkey foreign key (
    assignment_version_id,
    assignment_definition_id,
    assignment_key
  ) references private.assignment_versions (
    id,
    assignment_definition_id,
    assignment_key
  ) on delete restrict,
  constraint assignment_generations_release_mapping_fkey foreign key (
    course_definition_release_id,
    course_definition_key,
    assignment_definition_id,
    assignment_version_id,
    assignment_key
  ) references private.course_release_assignments (
    course_definition_release_id,
    course_definition_key,
    assignment_definition_id,
    assignment_version_id,
    assignment_key
  ) on delete restrict,
  constraint assignment_generations_id_tuple_unique unique (
    generation_id,
    profile_id,
    assignment_id,
    course_id
  ),
  constraint assignment_generations_context_unique unique (
    generation_id, profile_id, assignment_id, course_id,
    course_definition_key, course_definition_release_id,
    assignment_definition_id, assignment_version_id, assignment_key
  ),
  constraint assignment_generations_request_unique unique (
    profile_id,
    assignment_id,
    request_idempotency_key
  ),
  constraint assignment_generations_lifecycle_check check (
    (
      status = 'pending'
      and slot = 'pending'
      and ready_at is null
      and failed_at is null
      and cancelled_at is null
      and superseded_at is null
      and terminal_reason is null
    )
    or (
      status = 'ready'
      and slot = 'current'
      and ready_at is not null
      and failed_at is null
      and cancelled_at is null
      and superseded_at is null
      and terminal_reason is null
    )
    or (
      status = 'failed'
      and slot is null
      and ready_at is null
      and failed_at is not null
      and cancelled_at is null
      and superseded_at is null
      and terminal_reason is not null
    )
    or (
      status = 'cancelled'
      and slot is null
      and ready_at is null
      and failed_at is null
      and cancelled_at is not null
      and superseded_at is null
      and terminal_reason is not null
    )
    or (
      status = 'superseded'
      and slot is null
      and ready_at is not null
      and failed_at is null
      and cancelled_at is null
      and superseded_at is not null
      and terminal_reason is null
    )
  ),
  constraint assignment_generations_reason_check check (
    terminal_reason is null
    or (
      terminal_reason = btrim(terminal_reason)
      and char_length(terminal_reason) between 1 and 2000
    )
  )
);

create unique index assignment_generations_current_uidx
  on private.assignment_generations (profile_id, assignment_id)
  where slot = 'current';

create unique index assignment_generations_pending_uidx
  on private.assignment_generations (profile_id, assignment_id)
  where slot = 'pending';

create index assignment_generations_assignment_profile_idx
  on private.assignment_generations (assignment_id, profile_id, created_at desc);
create index assignment_generations_course_profile_idx
  on private.assignment_generations (course_id, profile_id, created_at desc);

create table private.assignment_bookmarks (
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  course_definition_key text not null,
  course_definition_release_id uuid not null,
  assignment_definition_id uuid not null,
  assignment_version_id uuid not null,
  assignment_key private.assignment_key not null,
  subpart_id uuid not null,
  subpart_key private.assignment_subpart_key not null,
  completed boolean not null,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint assignment_bookmarks_pkey primary key (profile_id, assignment_id, subpart_key),
  constraint assignment_bookmarks_membership_fkey foreign key (
    course_id,
    profile_id
  ) references public.course_memberships (course_id, profile_id) on delete restrict,
  constraint assignment_bookmarks_assignment_fkey foreign key (
    assignment_id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) references private.assignments (
    id,
    course_id,
    course_definition_key,
    assignment_definition_id,
    assignment_key
  ) on delete restrict,
  constraint assignment_bookmarks_release_mapping_fkey foreign key (
    course_definition_release_id, course_definition_key,
    assignment_definition_id, assignment_version_id, assignment_key
  ) references private.course_release_assignments (
    course_definition_release_id, course_definition_key,
    assignment_definition_id, assignment_version_id, assignment_key
  ) on delete restrict,
  constraint assignment_bookmarks_subpart_fkey foreign key (
    subpart_id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) references private.assignment_version_subparts (
    id,
    assignment_version_id,
    assignment_definition_id,
    assignment_key,
    subpart_key
  ) on delete restrict,
  constraint assignment_bookmarks_id_course_unique unique (
    profile_id,
    assignment_id,
    course_id,
    subpart_id
  )
);

create index assignment_bookmarks_course_profile_idx
  on private.assignment_bookmarks (course_id, profile_id, assignment_id, subpart_key);

create trigger assignment_bookmarks_set_updated_at
before update on private.assignment_bookmarks
for each row execute function private.set_updated_at();

create function private.validate_assignment_bookmark_subpart()
returns trigger
language plpgsql
set search_path = ''
as $function$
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

create trigger assignment_bookmarks_validate_subpart
before insert or update on private.assignment_bookmarks
for each row execute function private.validate_assignment_bookmark_subpart();

comment on table private.assignment_learner_states is
  'One serialized learner-assignment state row; generation requests, promotion, and grading lock this row.';
comment on table private.assignment_generations is
  'Durable learner generation history pinned to one exact offering release and assignment version.';
comment on table private.assignment_bookmarks is
  'Learner-controlled completion projection restricted to bookmark subparts; it does not affect grades or generation locks.';
comment on function private.validate_assignment_bookmark_subpart() is
  'Defensive trigger validation preventing answer subparts from being stored as bookmarks.';
