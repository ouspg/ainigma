-- Setup: published tasks through the real capability RPCs

-- The fixture helpers call the real publisher RPCs as the caller, so the actor
-- must be the publisher; loading them grants nothing.
create function t.register_task_fixture(p_task_key text)
returns table (definition_id uuid, version_id uuid)
language plpgsql security invoker set search_path = ''
as $function$
declare
  v_fixture t.task_fixtures%rowtype;
begin
  select fixture.* into strict v_fixture
  from t.task_fixtures as fixture
  where fixture.task_key = p_task_key;
  definition_id := private.register_task_definition(
    (t.offering_row(v_fixture.offering)).definition_key, v_fixture.task_key
  );
  version_id := private.register_task_version(
    definition_id, v_fixture.task_version, v_fixture.backend,
    v_fixture.points_numerator, v_fixture.points_denominator,
    v_fixture.required_capabilities, v_fixture.required_labels, v_fixture.content_digest
  );
  return next;
end;
$function$;

create function t.register_stage_fixture(
  p_task_key text, p_stage_key text, p_version_id uuid
)
returns uuid
language plpgsql security invoker set search_path = ''
as $function$
declare
  v_fixture t.stage_fixtures%rowtype;
begin
  select fixture.* into strict v_fixture
  from t.stage_fixtures as fixture
  where fixture.task_key = p_task_key and fixture.stage_key = p_stage_key;
  return private.register_task_version_stage(
    p_version_id, v_fixture.stage_key, v_fixture.stage_type, v_fixture.weight,
    v_fixture.is_required, v_fixture.normalizer, v_fixture.verifier_kind,
    v_fixture.max_answer_bytes, v_fixture.scoring_mode, v_fixture.allow_generated_answer_reuse
  );
end;
$function$;

create function t.register_shared_verifier_fixture(
  p_task_key text, p_stage_key text, p_version_id uuid, p_pepper_id uuid
)
returns uuid
language plpgsql security invoker set search_path = ''
as $function$
declare
  v_fixture t.stage_fixtures%rowtype;
begin
  select fixture.* into strict v_fixture
  from t.stage_fixtures as fixture
  where fixture.task_key = p_task_key and fixture.stage_key = p_stage_key;
  if v_fixture.shared_answer is null then
    raise invalid_parameter_value using message = 'test_shared_answer_not_found';
  end if;
  return private.register_shared_task_verifier(
    p_version_id, v_fixture.stage_key, v_fixture.shared_answer, p_pepper_id
  );
end;
$function$;

create type t.task_manifests as (release jsonb, offering jsonb);
create function t.fixture_manifests(p_task_keys text[])
returns t.task_manifests
language plpgsql stable security invoker set search_path = ''
as $function$
declare
  v_key text;
  v_fixture t.task_fixtures%rowtype;
  v_manifests t.task_manifests := row('[]'::jsonb, '[]'::jsonb);
begin
  if p_task_keys is null or cardinality(p_task_keys) = 0
    or array_position(p_task_keys, null) is not null
  then
    raise invalid_parameter_value using message = 'invalid_test_fixture_selection';
  end if;
  foreach v_key in array p_task_keys loop
    select fixture.* into strict v_fixture
    from t.task_fixtures as fixture where fixture.task_key = v_key;
    v_manifests.release := v_manifests.release || jsonb_build_array(jsonb_build_object(
      'task_key', v_fixture.task_key,
      'task_version', v_fixture.task_version
    ));
    v_manifests.offering := v_manifests.offering || jsonb_build_array(jsonb_build_object(
      'task_key', v_fixture.task_key,
      'category_key', v_fixture.category_key,
      'submission_deadline', v_fixture.submission_deadline
    ));
  end loop;
  return v_manifests;
end;
$function$;

-- Registers one verifier pepper as maintenance and remembers it as 'pepper'.
create function t.register_pepper()
returns void language plpgsql security invoker set search_path = ''
as $function$
declare
  v_secret_id uuid := vault.create_secret(
    pg_catalog.gen_random_uuid()::text, 'ainigma-test-pepper', 'temporary test secret', null
  );
  v_pepper_id uuid;
begin
  perform t.become('ainigma_maintenance');
  v_pepper_id := private.register_task_verifier_pepper(v_secret_id);
  perform t.reset();
  perform t.remember('pepper', v_pepper_id::text);
end;
$function$;

-- Publishes catalog fixtures into a offering as the publisher, in one release
-- and one offering manifest: definition, version, every stage, each shared
-- verifier, then the mappings. Anything but exactly these tasks raises.
create function t.publish_tasks(p_task_keys text[], p_offering text default 'a')
returns void language plpgsql security invoker set search_path = ''
as $function$
declare
  v_manifests t.task_manifests := t.fixture_manifests(p_task_keys);
  v_count integer := pg_catalog.cardinality(p_task_keys);
  v_key text;
  v_version_id uuid;
  v_stage t.stage_fixtures;
begin
  perform t.become('ainigma_publisher');
  foreach v_key in array p_task_keys loop
    select fixture.version_id into strict v_version_id
    from t.register_task_fixture(v_key) as fixture;
    for v_stage in
      select fixture.* from t.stage_fixtures as fixture
      where fixture.task_key = v_key order by fixture.stage_key
    loop
      perform t.register_stage_fixture(v_key, v_stage.stage_key, v_version_id);
      if v_stage.shared_answer is not null then
        perform t.register_shared_verifier_fixture(
          v_key, v_stage.stage_key, v_version_id, t.id('pepper')
        );
      end if;
    end loop;
  end loop;
  if private.publish_track_release_tasks(t.release_id(p_offering), v_manifests.release) <> v_count
    or private.publish_offering_tasks(t.offering(p_offering), v_manifests.offering) <> v_count
  then
    raise exception 'publishing % did not create exactly those tasks', p_task_keys;
  end if;
  perform t.reset();
end;
$function$;

create function t.publish_task(p_task_key text, p_offering text default 'a')
returns void language sql security invoker set search_path = ''
as $function$
  select t.publish_tasks(array[p_task_key], p_offering);
$function$;

-- Clears only the submission limiter ledger, so scoring scenarios do not
-- depend on wall-clock pacing. Scoring evidence stays intact.
create function t.reset_submission_window()
returns void language sql security definer set search_path = ''
as $function$
  delete from private.task_request_limits where scope_key like 'submission:%';
$function$;
