-- The external group used for access to a course definition.
-- A GitHub organization belongs to exactly one course definition.
create table private.course_definition_external_groups (
  course_definition_key text primary key,
  provider_kind text not null,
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
  constraint course_definition_external_groups_definition_key_check check (
    (course_definition_key::private.course_definition_key) is not null
  ),
  -- Keep the established text ABI for reconciliation/provisioning functions;
  -- the domain cast still centralizes the provider-key format in one place.
  constraint course_definition_external_groups_provider_kind_check check (
    (provider_kind::private.external_provider_kind) is not null
  ),
  constraint course_definition_external_groups_repository_target_unique unique (
    course_definition_key, external_group_id, external_group_handle
  )
);

create table private.course_definition_external_email_domains (
  course_definition_key text not null references private.course_definition_external_groups (course_definition_key) on delete cascade,
  domain_suffix text not null,
  primary key (course_definition_key, domain_suffix),
  constraint course_definition_external_email_domains_suffix_check check (
    domain_suffix = lower(btrim(domain_suffix))
    and domain_suffix !~ '[[:space:]@]'
    and domain_suffix !~ '(^[.]|[.]$|[.][.])'
    and domain_suffix ~ '^[a-z0-9-]+([.][a-z0-9-]+)*$'
  )
);

comment on table private.course_definition_external_groups is
  'The trusted external provider group configured for each reusable course definition.';
comment on column private.course_definition_external_groups.provider_kind is
  'Opaque provider adapter key used to route external membership and repository operations.';
comment on column private.course_definition_external_groups.provider_issuer is
  'Trusted identity namespace used to select verified profile facts for this provider target.';
comment on column private.course_definition_external_groups.external_group_id is
  'Stable provider group ID used for external membership verification when configured; the handle is only a display snapshot.';
comment on column private.course_definition_external_groups.external_group_handle is
  'Current provider group handle for diagnostics and display; external_group_id is authoritative.';
comment on column private.course_definition_external_groups.repository_template_owner is
  'Provider owner of the public repository template; it may differ from the access group.';
comment on column private.course_definition_external_groups.repository_template_name is
  'Provider repository name of the public template used for student repositories.';
comment on column private.course_definition_external_groups.email_domain_enforced is
  'Whether email invitation targets must match the configured domain suffixes.';
comment on column private.course_definition_external_groups.invitation_retention_days is
  'How long an unaccepted provider invitation remains locally recoverable.';
comment on table private.course_definition_external_email_domains is
  'Allowed email domain suffixes for invitations to a course definition.';

create index course_definition_external_groups_group_id_idx
  on private.course_definition_external_groups (external_group_id);

create unique index course_definition_external_groups_github_org_uidx
  on private.course_definition_external_groups (provider_issuer, external_group_id)
  where provider_kind = 'github';
