-- Durable participant state for generation requests and bookmark completion.
-- The participant-task row is the serialization point shared by generation
-- requests, future promotion, and scoring transactions.

create table private.task_participant_states (
  profile_id uuid not null,
  task_id uuid not null,
  offering_id uuid not null,
  started_at timestamptz not null default clock_timestamp(),
  generation_locked_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint task_participant_states_pkey primary key (profile_id, task_id),
  constraint task_participant_states_task_unique unique (
    profile_id,
    task_id,
    offering_id
  ),
  constraint task_participant_states_task_fkey foreign key (
    task_id,
    offering_id
  ) references private.tasks (id, offering_id) on delete restrict,
  constraint task_participant_states_membership_fkey foreign key (
    offering_id,
    profile_id
  ) references public.offering_memberships (offering_id, profile_id) on delete restrict,
  constraint task_participant_states_lock_check check (
    generation_locked_at is null or generation_locked_at >= started_at
  )
);

create index task_participant_states_offering_profile_idx
  on private.task_participant_states (offering_id, profile_id, task_id);

create trigger task_participant_states_set_updated_at
before update on private.task_participant_states
for each row execute function private.set_updated_at();

create table private.task_generations (
  generation_id uuid primary key default gen_random_uuid(),
  profile_id uuid not null,
  task_id uuid not null,
  offering_id uuid not null,
  track_release_id uuid not null,
  task_definition_id uuid not null,
  task_version_id uuid not null,
  backend private.task_backend not null,
  slot private.task_generation_slot,
  status private.task_generation_status not null,
  request_idempotency_key private.task_idempotency_key not null,
  requested_at timestamptz not null default clock_timestamp(),
  ready_at timestamptz,
  failed_at timestamptz,
  cancelled_at timestamptz,
  superseded_at timestamptz,
  terminal_reason private.reason_text,
  created_at timestamptz not null default clock_timestamp(),
  constraint task_generations_state_fkey foreign key (
    profile_id,
    task_id,
    offering_id
  ) references private.task_participant_states (
    profile_id,
    task_id,
    offering_id
  ) on delete restrict,
  constraint task_generations_membership_fkey foreign key (
    offering_id,
    profile_id
  ) references public.offering_memberships (offering_id, profile_id) on delete restrict,
  constraint task_generations_task_fkey foreign key (task_id, offering_id, task_definition_id)
    references private.tasks (id, offering_id, task_definition_id) on delete restrict,
  constraint task_generations_version_fkey foreign key (task_version_id, task_definition_id)
    references private.task_versions (id, task_definition_id) on delete restrict,
  constraint task_generations_release_mapping_fkey foreign key (track_release_id, task_definition_id, task_version_id)
    references private.track_release_tasks
      (track_release_id, task_definition_id, task_version_id) on delete restrict,
  constraint task_generations_id_tuple_unique unique (
    generation_id,
    profile_id,
    task_id,
    offering_id
  ),
  constraint task_generations_context_unique unique (generation_id, profile_id, task_id, offering_id, task_version_id),
  constraint task_generations_request_unique unique (
    profile_id,
    task_id,
    request_idempotency_key
  ),
  constraint task_generations_lifecycle_check check (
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
  )
);

create unique index task_generations_current_uidx
  on private.task_generations (profile_id, task_id)
  where slot = 'current';

create unique index task_generations_pending_uidx
  on private.task_generations (profile_id, task_id)
  where slot = 'pending';

create index task_generations_task_profile_idx
  on private.task_generations (task_id, profile_id, created_at desc);
create index task_generations_offering_profile_idx
  on private.task_generations (offering_id, profile_id, created_at desc);

create table private.task_bookmarks (
  profile_id uuid not null,
  task_id uuid not null,
  offering_id uuid not null,
  track_release_id uuid not null,
  task_definition_id uuid not null,
  task_version_id uuid not null,
  stage_id uuid not null,
  stage_key private.task_stage_key not null,
  completed boolean not null,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint task_bookmarks_pkey primary key (profile_id, task_id, stage_key),
  constraint task_bookmarks_membership_fkey foreign key (
    offering_id,
    profile_id
  ) references public.offering_memberships (offering_id, profile_id) on delete restrict,
  constraint task_bookmarks_task_fkey foreign key (task_id, offering_id, task_definition_id)
    references private.tasks (id, offering_id, task_definition_id) on delete restrict,
  constraint task_bookmarks_release_mapping_fkey foreign key (track_release_id, task_definition_id, task_version_id)
    references private.track_release_tasks
      (track_release_id, task_definition_id, task_version_id) on delete restrict,
  constraint task_bookmarks_stage_fkey foreign key (stage_id, task_version_id, stage_key)
    references private.task_version_stages (id, task_version_id, stage_key) on delete restrict,
  constraint task_bookmarks_id_offering_unique unique (
    profile_id,
    task_id,
    offering_id,
    stage_id
  )
);

create index task_bookmarks_offering_profile_idx
  on private.task_bookmarks (offering_id, profile_id, task_id, stage_key);

create trigger task_bookmarks_set_updated_at
before update on private.task_bookmarks
for each row execute function private.set_updated_at();

create function private.validate_task_bookmark_stage()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_stage_type private.task_stage_type;
begin
  select stage.stage_type
  into v_stage_type
  from private.task_version_stages as stage
  where stage.id = new.stage_id
    and stage.task_version_id = new.task_version_id
    and stage.stage_key = new.stage_key;

  if v_stage_type is distinct from 'bookmark' then
    raise check_violation using message = 'bookmark_stage_required';
  end if;

  return new;
end
$function$;

create trigger task_bookmarks_validate_stage
before insert or update on private.task_bookmarks
for each row execute function private.validate_task_bookmark_stage();

comment on table private.task_participant_states is
  'One serialized participant-task state row; generation requests, promotion, and scoring lock this row.';
comment on table private.task_generations is
  'Durable participant generation history pinned to one exact offering release and task version.';
comment on table private.task_bookmarks is
  'Participant-controlled completion projection restricted to bookmark stages; it does not affect grades or generation locks.';
comment on function private.validate_task_bookmark_stage() is
  'Defensive trigger validation preventing answer stages from being stored as bookmarks.';
