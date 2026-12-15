-- Only a trusted application operation can create or close a managed identity.
-- Its caller binds the profile and audits the actor in the same transaction.
create function private.enroll_managed_participant(p_offering_id uuid, p_deadline timestamptz)
returns uuid
language plpgsql
set search_path = ''
as $function$
declare
  v_profile_id uuid;
begin
  perform 1 from public.offerings as offering
  join private.managed_offerings as managed on managed.offering_id = offering.id
  where offering.id = p_offering_id and offering.status = 'published'
    and offering.track_release_id is not null
  for no key update of offering;
  if not found then
    raise sqlstate 'PT404' using message = 'offering_not_found';
  end if;
  if p_deadline is null or not isfinite(p_deadline) or p_deadline <= clock_timestamp() then
    raise sqlstate 'PT409' using message = 'task_deadline_closed';
  end if;

  -- Test the newest reference itself. Missing key material must not cause
  -- fallback to an older key, or leave a membership without usable scoring.
  if private.task_hmac_digest(private.active_task_verifier_pepper(), 'availability') is null then
    raise sqlstate 'PT503' using message = 'submission_fingerprint_unavailable';
  end if;
  insert into public.profiles default values returning id into v_profile_id;
  insert into private.managed_participants (profile_id, offering_id, deadline)
  values (v_profile_id, p_offering_id, p_deadline);
  insert into public.offering_memberships (offering_id, profile_id, role)
  values (p_offering_id, v_profile_id, 'participant');
  perform private.record_offering_membership_event(
    p_offering_id, v_profile_id, null, null, 'participant', 'active', null, 'managed enrollment'
  );
  return v_profile_id;
end
$function$;

create function private.close_managed_participant(p_offering_id uuid, p_profile_id uuid)
returns void
language plpgsql
set search_path = ''
as $function$
declare
  v_status private.offering_membership_status;
begin
  perform 1 from public.offerings where id = p_offering_id for no key update;
  select membership.status into v_status
  from public.offering_memberships as membership
  join private.managed_participants as participant using (offering_id, profile_id)
  where membership.offering_id = p_offering_id and membership.profile_id = p_profile_id
    and membership.role = 'participant'
  for no key update of membership;
  if not found then
    raise sqlstate 'PT404' using message = 'managed_participant_not_found';
  end if;
  if v_status = 'revoked' then return; end if;
  -- The membership revocation triggers cancel work and release cleanup.
  update public.offering_memberships set status = 'revoked', revoked_at = clock_timestamp(),
    revocation_source = 'managed_closure', suspended_at = null
  where offering_id = p_offering_id and profile_id = p_profile_id;
  perform private.record_offering_membership_event(
    p_offering_id, p_profile_id, 'participant', v_status, 'participant', 'revoked', null, 'managed closure'
  );
end
$function$;
