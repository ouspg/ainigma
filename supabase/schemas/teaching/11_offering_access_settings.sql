-- How people join an Ainigma offering. Core offerings carry no admission
-- policy; the teaching module keeps one row per offering here. A trigger
-- creates it with the strict defaults in the same statement that creates the
-- offering, so every offering has exactly one row.
create table private.offering_access_settings (
  offering_id uuid primary key references public.offerings (id) on delete restrict,
  enrollment_mode public.offering_enrollment_mode not null default 'approval_required',
  membership_verification private.offering_membership_verification not null default 'external_membership'
);

comment on table private.offering_access_settings is
  'Teaching admission policy for one offering, created with the offering.';
comment on column private.offering_access_settings.enrollment_mode is
  'How access requests are decided: staff approval, the roster allowlist, or closed.';
comment on column private.offering_access_settings.membership_verification is
  'Post-approval offering membership gate: external_membership requires the configured provider group; approval_only relies on first-party identity and request approval.';

create function private.create_offering_access_settings()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  insert into private.offering_access_settings (offering_id) values (new.id);
  return null;
end
$function$;

create trigger offerings_create_access_settings
after insert on public.offerings
for each row execute function private.create_offering_access_settings();

-- The publisher's entry point for a course offering: the core offering plus
-- its membership verification. Verification is set when the offering is
-- created; a retry must ask for the same value, as with the owner.
create function private.provision_teaching_offering(
  p_offering_key text,
  p_track_key text,
  p_code text,
  p_owner_auth_user_id uuid,
  p_starts_at timestamptz default null,
  p_ends_at timestamptz default null,
  p_external_url text default null,
  p_membership_verification private.offering_membership_verification default 'approval_only',
  p_status private.offering_status default 'published'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_existing_verification private.offering_membership_verification;
  v_offering_id uuid;
begin
  if p_membership_verification is null then
    raise sqlstate 'PT400' using message = 'membership_verification_required';
  end if;

  -- Core provisioning takes the same lock, so no other attempt can create the
  -- offering between this read and the call below.
  perform private.lock_offering_key(p_track_key, p_offering_key);

  select settings.membership_verification
  into v_existing_verification
  from public.offerings as offering
  join private.offering_access_settings as settings on settings.offering_id = offering.id
  where offering.track_key = p_track_key
    and offering.offering_key = p_offering_key;

  v_offering_id := private.provision_live_offering(
    p_offering_key => p_offering_key,
    p_track_key => p_track_key,
    p_code => p_code,
    p_owner_auth_user_id => p_owner_auth_user_id,
    p_starts_at => p_starts_at,
    p_ends_at => p_ends_at,
    p_external_url => p_external_url,
    p_status => p_status
  );

  if v_existing_verification is null then
    update private.offering_access_settings
    set membership_verification = p_membership_verification
    where offering_id = v_offering_id;
  elsif v_existing_verification <> p_membership_verification then
    raise sqlstate 'PT409' using message = 'offering_membership_verification_conflict';
  end if;

  return v_offering_id;
end
$function$;

comment on function private.provision_teaching_offering(text, text, text, uuid, timestamptz, timestamptz, text, private.offering_membership_verification, private.offering_status) is
  'Publisher-only, retry-safe registration of a course offering: private.provision_live_offering plus the membership verification chosen at creation. A retry with a different verification fails instead of changing it.';
