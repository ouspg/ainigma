SET local check_function_bodies = off;

DROP FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text);

CREATE OR REPLACE FUNCTION private.managed_task_flags (
  p_profile_id uuid,
  p_task_id    uuid
)
  RETURNS TABLE (
    stage_id  uuid,
    stage_key private.task_stage_key,
    flag      text
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT stage.id,
     stage.stage_key,
     (('flag{'::text || encode(extensions.hmac(
         CASE
             WHEN (count(*) OVER () = 1) THEN ((('managed-flag-v1:'::text || (managed_task_flags.p_profile_id)::text) || ':'::text) || (managed_task_flags.p_task_id)::text)
             ELSE
               ((((('managed-flag-v2:'::text || (managed_task_flags.p_profile_id)::text) || ':'::text) || (managed_task_flags.p_task_id)::text) || ':'::text) ||
               (stage.stage_key)::text)
         END, secret.decrypted_secret, 'sha256'::text), 'hex'::text)) || '}'::text)
    FROM ((((private.managed_participants participant
      JOIN private.task_flag_keys flag_key ON ((flag_key.vault_secret_id = participant.flag_key_id)))
      JOIN vault.decrypted_secrets secret ON ((secret.id = flag_key.vault_secret_id)))
      JOIN private.tasks task ON ((task.offering_id = participant.offering_id)))
      JOIN private.task_version_stages stage ON ((stage.task_version_id = task.task_version_id)))
   WHERE
     ((participant.profile_id = managed_task_flags.p_profile_id) AND (task.id = managed_task_flags.p_task_id) AND (extensions.digest(secret.decrypted_secret, 'sha256'::text) =
     (flag_key.key_commitment)::bytea));
END;

CREATE OR REPLACE FUNCTION private.managed_task_flag (
  p_profile_id uuid,
  p_task_id    uuid
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
BEGIN ATOMIC
 SELECT min(flags.flag)
  AS min
    FROM private.managed_task_flags(managed_task_flag.p_profile_id, managed_task_flag.p_task_id) flags(stage_id, stage_key, flag)
  HAVING (count(*) = 1);
END;

ALTER FUNCTION "private"."managed_task_flags"(uuid, uuid) OWNER TO "ainigma_function_owner";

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
  v_task private.tasks%rowtype;
  v_stage_count integer;
  v_verifier_count integer;
  v_generation_id uuid;
  v_pepper_id uuid;
begin
  perform private.lock_active_participant(task.offering_id, p_profile_id)
  from private.tasks as task where task.id = p_task_id;
  select task.* into v_task from private.tasks as task
  join private.managed_participants as participant on participant.offering_id = task.offering_id
  join private.task_versions as version on version.id = task.task_version_id
  where participant.profile_id = p_profile_id and task.id = p_task_id
    and task.task_version_id = p_task_version_id and version.backend = 'instance'
    and version.points_numerator > 0 and version.points_denominator = 1;
  if not found then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;
  if p_idempotency_key is null or p_image_ref is null or not private.valid_sha256_hex(p_image_digest) then
    raise sqlstate 'PT400' using message = 'invalid_prebuilt_task';
  end if;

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

  -- A committed request is replayable even after its generation ends. A
  -- different request for outstanding work joins that work until cleanup.
  select generation.generation_id into v_generation_id
  from private.task_generations as generation
  where generation.profile_id = p_profile_id and generation.task_id = p_task_id
    and generation.request_idempotency_key = p_idempotency_key;
  if found then return v_generation_id; end if;
  if not private.task_execution_eligible(p_profile_id, p_task_id, v_task.offering_id) then
    raise sqlstate 'PT409' using message = 'instance_execution_window_closed';
  end if;
  select generation.generation_id into v_generation_id
  from private.task_generations as generation
  left join private.task_instances as instance on instance.generation_id = generation.generation_id
  where generation.profile_id = p_profile_id and generation.task_id = p_task_id
    and (generation.slot = 'pending' or instance.state in ('provisioning', 'ready', 'cleanup_pending'));
  if found then return v_generation_id; end if;

  perform private.consume_task_request_limit(p_profile_id);
  v_pepper_id := private.active_task_verifier_pepper();

  insert into private.task_participant_states (profile_id, task_id, offering_id)
  values (p_profile_id, p_task_id, v_task.offering_id) on conflict do nothing;
  insert into private.task_generations (
    profile_id, task_id, offering_id, track_release_id, task_definition_id, task_version_id,
    backend, slot, status, request_idempotency_key
  ) values (
    p_profile_id, p_task_id, v_task.offering_id, v_task.track_release_id,
    v_task.task_definition_id, v_task.task_version_id, 'instance', 'pending', 'pending', p_idempotency_key
  ) returning generation_id into v_generation_id;
  with digests as materialized (
    select flags.stage_id, flags.stage_key, private.task_hmac_digest(v_pepper_id, flags.flag) as digest
    from private.managed_task_flags(p_profile_id, p_task_id) as flags
  )
  insert into private.task_verifiers (
    verifier_kind, task_version_id, stage_id, stage_key, generation_id,
    profile_id, task_id, offering_id, pepper_key_id, algorithm, expected_digest
  )
  select 'generated', p_task_version_id, stage_id, stage_key, v_generation_id,
    p_profile_id, p_task_id, v_task.offering_id, v_pepper_id, 'hmac-sha256-v1', digest
  from digests where digest is not null;
  get diagnostics v_verifier_count = row_count;
  if v_verifier_count <> v_stage_count then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;
  perform private.enqueue_task_operation(v_generation_id, 'provision_instance');
  return v_generation_id;
end
$function$;

CREATE OR REPLACE FUNCTION private.submit_managed_task_answer (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text,
  p_stage_key       text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if not exists (
    select 1 from private.managed_participants as managed
    join private.tasks as task on task.offering_id = managed.offering_id
    where managed.profile_id = p_profile_id and task.id = p_task_id
  ) then
    raise sqlstate 'PT404' using message = 'task_not_found';
  end if;
  return query select * from private.score_task_answer(
    p_profile_id, p_task_id, p_answer, p_idempotency_key, p_stage_key
  );
end
$function$;

CREATE OR REPLACE FUNCTION private.submit_managed_task_answer (
  p_profile_id      uuid,
  p_task_id         uuid,
  p_answer          text,
  p_idempotency_key text
)
  RETURNS TABLE (
    submission_id              uuid,
    task_id                    uuid,
    stage_key                  text,
    verdict                    private.task_submission_verdict,
    points_awarded_numerator   text,
    points_awarded_denominator text,
    attempt_number             integer,
    generation_id              uuid,
    submitted_at               timestamp with time zone
  )
  LANGUAGE sql
  SET search_path TO ''
BEGIN ATOMIC
 SELECT submit_managed_task_answer.submission_id,
     submit_managed_task_answer.task_id,
     submit_managed_task_answer.stage_key,
     submit_managed_task_answer.verdict,
     submit_managed_task_answer.points_awarded_numerator,
     submit_managed_task_answer.points_awarded_denominator,
     submit_managed_task_answer.attempt_number,
     submit_managed_task_answer.generation_id,
     submit_managed_task_answer.submitted_at
    FROM
      private.submit_managed_task_answer(submit_managed_task_answer.p_profile_id, submit_managed_task_answer.p_task_id, submit_managed_task_answer.p_answer,
      submit_managed_task_answer.p_idempotency_key,
      NULL::text)
      submit_managed_task_answer(submission_id, task_id, stage_key, verdict, points_awarded_numerator, points_awarded_denominator, attempt_number, generation_id, submitted_at);
END;

ALTER FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text) OWNER TO "ainigma_function_owner";

ALTER FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text, text) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.verified_managed_task_flag (
  p_generation_id uuid
)
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_flag text;
begin
  -- Drive verification from the complete stage set. A missing verifier must
  -- fail delivery of the entire bundle, even when the remaining flags match.
  select case when count(*) = 1 then min(flags.flag)
    else jsonb_object_agg(flags.stage_key, flags.flag)::text end
  into v_flag
  from private.task_generations as generation
  cross join lateral private.managed_task_flags(generation.profile_id, generation.task_id) as flags
  left join private.task_verifiers as verifier
    on verifier.generation_id = generation.generation_id
    and verifier.stage_id = flags.stage_id and verifier.verifier_kind = 'generated'
  where generation.generation_id = p_generation_id
  having bool_and(private.task_digest_matches(
    private.task_hmac_digest(verifier.pepper_key_id, flags.flag), verifier.expected_digest
  ) is true);
  if v_flag is null then
    raise sqlstate 'PT503' using message = 'task_verifier_unavailable';
  end if;
  return v_flag;
end
$function$;

REVOKE ALL ON FUNCTION "private"."managed_task_flags"(uuid, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."submit_managed_task_answer"(uuid, uuid, text, text, text) FROM PUBLIC;
