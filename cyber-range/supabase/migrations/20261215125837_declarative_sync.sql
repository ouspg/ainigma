SET local check_function_bodies = off;

ALTER TABLE "private"."managed_participants"
  ALTER COLUMN "flag_key_id" DROP NOT NULL;

CREATE OR REPLACE FUNCTION private.enroll_managed_participant (
  p_offering_id uuid,
  p_deadline    timestamp with time zone
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_profile_id uuid;
  v_flag_key_id uuid;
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
  -- Source releases derive flags exclusively in the registered builder.
  if not exists (
    select 1 from public.offerings o
    join private.track_releases r on r.id = o.track_release_id
    where o.id = p_offering_id and r.artifact_ref ~ '^source://sha256/[0-9a-f]{64}$'
  ) then
    select vault_secret_id into v_flag_key_id from private.task_flag_keys
    order by created_at desc, vault_secret_id desc limit 1;
    if not exists (
      select 1 from private.task_flag_keys as flag_key
      join vault.decrypted_secrets as secret on secret.id = flag_key.vault_secret_id
      where flag_key.vault_secret_id = v_flag_key_id
        and extensions.digest(secret.decrypted_secret, 'sha256') = flag_key.key_commitment
    ) then
      raise sqlstate 'PT503' using message = 'task_flag_key_unavailable';
    end if;
  end if;

  insert into public.profiles default values returning id into v_profile_id;
  insert into private.managed_participants (profile_id, offering_id, deadline, flag_key_id)
  values (v_profile_id, p_offering_id, p_deadline, v_flag_key_id);
  insert into public.offering_memberships (offering_id, profile_id, role)
  values (p_offering_id, v_profile_id, 'participant');
  perform private.record_offering_membership_event(
    p_offering_id, v_profile_id, null, null, 'participant', 'active', null, 'managed enrollment'
  );
  return v_profile_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.request_prebuilt_task_generation (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_task_version_id uuid,
  p_image_ref       text,
  p_image_digest    text,
  p_idempotency_key text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_created boolean;
  v_stage_count integer;
  v_verifier_count integer;
  v_generation_id uuid;
  v_pepper_id uuid;
begin
  if exists (select 1 from private.managed_participants
             where profile_id = p_profile_id and flag_key_id is null) then
    raise sqlstate 'PT409' using message = 'worker_build_required';
  end if;
  if p_idempotency_key is null or p_image_ref is null or not private.valid_sha256_hex(p_image_digest) then
    raise sqlstate 'PT400' using message = 'invalid_prebuilt_task';
  end if;

  select requested_id, created into strict v_generation_id, v_created
  from private.begin_managed_task_generation(p_profile_id, p_task_id, p_task_version_id, p_idempotency_key);

  -- Reuse is restricted to automatically verified generated answers. Legacy
  -- single-stage contracts permit any byte limit that fits the original flag.
  select count(*)::integer into v_stage_count from private.task_version_stages as stage
  where stage.task_version_id = p_task_version_id
  having count(*) between 1 and 64
    and bool_and(stage.allow_generated_answer_reuse and stage.normalizer = 'exact-v1'
      and stage.is_required and stage.weight > 0 and stage.max_answer_bytes >= 70)
    and (count(*) = 1 or bool_and(stage.max_answer_bytes = 128));
  if not found then
    raise sqlstate 'PT409' using message = 'invalid_prebuilt_stage';
  end if;

  insert into private.prebuilt_task_images (task_version_id, image_ref, image_digest)
  values (p_task_version_id, p_image_ref, p_image_digest) on conflict do nothing;
  if not exists (
    select 1 from private.prebuilt_task_images where task_version_id = p_task_version_id
      and image_ref = p_image_ref and image_digest = p_image_digest
  ) then
    raise sqlstate 'PT409' using message = 'prebuilt_image_conflict';
  end if;

  if not v_created then return v_generation_id; end if;
  v_pepper_id := private.active_task_verifier_pepper();
  with digests as materialized (
    select flags.stage_id, flags.stage_key, private.task_hmac_digest(v_pepper_id, flags.flag) as digest
    from private.managed_task_flags(p_profile_id, p_task_id) as flags
  )
  insert into private.task_verifiers (
    verifier_kind, task_version_id, stage_id, stage_key, generation_id,
    profile_id, task_id, offering_id, pepper_key_id, algorithm, expected_digest
  )
  select 'generated', p_task_version_id, stage_id, stage_key, v_generation_id,
    p_profile_id, p_task_id, generation.offering_id, v_pepper_id, 'hmac-sha256-v1', digest
  from digests cross join private.task_generations generation
  where generation.generation_id = v_generation_id and digest is not null;
  get diagnostics v_verifier_count = row_count;
  if v_verifier_count <> v_stage_count then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;
  perform private.enqueue_task_operation(v_generation_id, 'provision_instance');
  return v_generation_id;
end
$function$;
