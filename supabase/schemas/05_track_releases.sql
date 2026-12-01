-- Immutable compiler output built from the single living directory for a track.
create table private.track_releases (
  id uuid primary key default gen_random_uuid(),
  track_key private.track_key not null,
  source_commit_sha text not null,
  track_release_digest private.sha256_hex not null,
  artifact_ref text not null,
  created_at timestamptz not null default clock_timestamp(),
  constraint track_releases_external_group_fkey foreign key (
    track_key
  ) references private.track_external_groups (track_key) on delete restrict,
  constraint track_releases_source_commit_sha_check check (
    source_commit_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'
  ),
  constraint track_releases_artifact_ref_check check (
    artifact_ref = btrim(artifact_ref)
    and char_length(artifact_ref) between 1 and 2048
  ),
  constraint track_releases_id_definition_key_unique
    unique (id, track_key),
  constraint track_releases_definition_digest_unique
    unique (track_key, track_release_digest)
);

comment on table private.track_releases is
  'Immutable Ainigma compiler outputs for reusable tracks.';
comment on column private.track_releases.artifact_ref is
  'Immutable deployable artifact reference resolved by the compiler and deployment system.';

create index track_releases_latest_idx
  on private.track_releases (track_key, created_at desc, id);
