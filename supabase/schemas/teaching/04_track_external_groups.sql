-- The external group used for access to a track.
-- A GitHub organization belongs to exactly one track.
create table private.track_external_groups (
  track_key private.track_key primary key references private.tracks (track_key) on delete restrict,
  provider_kind private.external_provider_kind not null,
  provider_issuer private.external_provider_issuer not null,
  external_group_id private.external_provider_opaque_id not null,
  external_group_handle private.external_provider_group_handle not null,
  repository_template_owner private.repository_template_owner not null,
  repository_template_name private.repository_template_name not null,
  email_domain_enforced boolean not null default true,
  -- Local pending/cancelled invitation cleanup policy, independent of provider
  -- retention. Expiry preserves approval history and permits a fresh request.
  invitation_retention_days integer not null default 7 check (invitation_retention_days between 1 and 365),
  created_at timestamptz not null default clock_timestamp(),
  constraint track_external_groups_repository_target_unique unique (
    track_key, external_group_id, external_group_handle
  )
);

create table private.track_external_email_domains (
  track_key private.track_key not null references private.track_external_groups (track_key) on delete cascade,
  domain_suffix text not null,
  primary key (track_key, domain_suffix),
  constraint track_external_email_domains_suffix_check check (
    domain_suffix = lower(btrim(domain_suffix))
    and domain_suffix !~ '[[:space:]@]'
    and domain_suffix !~ '(^[.]|[.]$|[.][.])'
    and domain_suffix ~ '^[a-z0-9-]+([.][a-z0-9-]+)*$'
  )
);

comment on table private.track_external_groups is
  'The trusted external provider group configured for each reusable track.';
comment on column private.track_external_groups.provider_kind is
  'Opaque provider adapter key used to route external membership and repository operations.';
comment on column private.track_external_groups.provider_issuer is
  'Trusted identity namespace used to select verified profile facts for this provider target.';
comment on column private.track_external_groups.external_group_id is
  'Stable provider group ID used for external membership verification when configured; the handle is only a display snapshot.';
comment on column private.track_external_groups.external_group_handle is
  'Current provider group handle for diagnostics and display; external_group_id is authoritative.';
comment on column private.track_external_groups.repository_template_owner is
  'Provider owner of the public repository template; it may differ from the access group.';
comment on column private.track_external_groups.repository_template_name is
  'Provider repository name of the public template used for participant repositories.';
comment on column private.track_external_groups.email_domain_enforced is
  'Whether email invitation targets must match the configured domain suffixes.';
comment on column private.track_external_groups.invitation_retention_days is
  'How long an unaccepted provider invitation remains locally recoverable.';
comment on table private.track_external_email_domains is
  'Allowed email domain suffixes for invitations to a track.';

create index track_external_groups_group_id_idx
  on private.track_external_groups (external_group_id);

create unique index track_external_groups_github_org_uidx
  on private.track_external_groups (provider_issuer, external_group_id)
  where provider_kind = 'github';

-- Admit the GitHub adapter configuration for one track. The persisted identifiers
-- remain provider-neutral because the external-access workflow consumes them through its adapter
-- contract. The provider target is immutable through this bootstrap operation: an exact replay
-- is a no-op, while a mismatch requires a future explicit reconfiguration workflow. An optional
-- invitation domain is an additive allowlist entry in the track's separate domain set.
create function private.configure_github_track(
  p_track_key text,
  p_external_group_id text,
  p_external_group_handle text,
  p_repository_template_owner text,
  p_repository_template_name text,
  p_invitation_email_domain text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_external_group private.track_external_groups%rowtype;
begin
  perform private.register_track(p_track_key);

  if num_nulls(
    p_external_group_id,
    p_external_group_handle,
    p_repository_template_owner,
    p_repository_template_name
  ) > 0 then
    raise sqlstate 'PT400' using message = 'github_configuration_incomplete';
  end if;

  if p_external_group_id !~ '^[1-9][0-9]*$' then
    raise sqlstate 'PT400' using message = 'github_external_group_id_invalid';
  end if;

  insert into private.track_external_groups (
    track_key,
    provider_kind,
    provider_issuer,
    external_group_id,
    external_group_handle,
    repository_template_owner,
    repository_template_name
  )
  values (
    p_track_key,
    'github',
    'https://api.github.com',
    p_external_group_id,
    p_external_group_handle,
    p_repository_template_owner,
    p_repository_template_name
  )
  on conflict (track_key) do nothing;

  select external_group.*
  into strict v_external_group
  from private.track_external_groups as external_group
  where external_group.track_key = p_track_key;

  if v_external_group.provider_kind <> 'github'
    or v_external_group.provider_issuer <> 'https://api.github.com'
    or v_external_group.external_group_id <> p_external_group_id
    or v_external_group.external_group_handle <> p_external_group_handle
    or v_external_group.repository_template_owner <> p_repository_template_owner
    or v_external_group.repository_template_name <> p_repository_template_name
  then
    raise sqlstate 'PT409' using message = 'track_external_configuration_conflict';
  end if;

  if p_invitation_email_domain is not null then
    insert into private.track_external_email_domains (
      track_key,
      domain_suffix
    )
    values (
      p_track_key,
      lower(btrim(p_invitation_email_domain))
    )
    on conflict (track_key, domain_suffix) do nothing;
  end if;
end
$function$;

comment on function private.configure_github_track(text, text, text, text, text, text) is
  'Publisher-only, retry-safe admission of GitHub adapter configuration into the provider-neutral track target. The identity issuer is the exact Supabase GitHub issuer https://api.github.com. Exact retries are no-ops and this operation never retargets an existing configuration.';
