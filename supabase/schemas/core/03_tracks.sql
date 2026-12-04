-- The registry of reusable tracks. Releases, task definitions and offerings
-- belong to a registered track. Provider setup, such as Ainigma's GitHub
-- group, is a separate layer that references this row.
create table private.tracks (
  track_key private.track_key primary key,
  created_at timestamptz not null default clock_timestamp()
);

comment on table private.tracks is
  'Registered reusable tracks; the anchor for releases, task definitions and offerings.';

create trigger tracks_reject_mutation
before update or delete on private.tracks
for each row execute function private.reject_mutation();

-- Registering an existing track is a no-op, so retries are safe.
create function private.register_track(p_track_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if p_track_key is null or p_track_key = '' then
    raise sqlstate 'PT400' using message = 'track_key_required';
  end if;

  insert into private.tracks (track_key)
  values (p_track_key)
  on conflict (track_key) do nothing;
end
$function$;

comment on function private.register_track(text) is
  'Retry-safe track registration. Deployments call it through their own provider setup; it has no direct grant.';
