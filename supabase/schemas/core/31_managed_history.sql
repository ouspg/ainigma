-- Retain historical references without permitting new key registrations or
-- prebuilt deliveries. Scoring must never reuse a prior flag key as a pepper.
create table private.task_flag_keys (
  vault_secret_id uuid primary key,
  key_commitment private.sha256_digest not null,
  created_at timestamptz not null default clock_timestamp()
);

alter table private.managed_participants
  add constraint managed_participants_flag_key_fkey foreign key (flag_key_id)
  references private.task_flag_keys (vault_secret_id) on delete restrict;

create table private.prebuilt_task_images (
  task_version_id uuid primary key references private.task_versions (id) on delete restrict,
  image_ref text not null check (
    char_length(image_ref) <= 2048
    and image_ref ~ '^file:///([a-zA-Z0-9_-][a-zA-Z0-9._-]*/)*[a-zA-Z0-9_-][a-zA-Z0-9._-]*$'
  ),
  image_digest private.sha256_hex not null
);

create trigger prebuilt_task_images_reject_mutation
before update or delete on private.prebuilt_task_images
for each row execute function private.reject_mutation();
