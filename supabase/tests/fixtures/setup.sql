-- Setup: published assignments through the real capability RPCs

-- The fixture helpers call the real publisher RPCs as the caller, so the actor
-- must be the publisher; loading them grants nothing.
create function t.register_assignment_fixture(p_assignment_key text)
returns table (definition_id uuid, version_id uuid)
language plpgsql security invoker set search_path = ''
as $function$
declare
  v_fixture t.assignment_fixtures%rowtype;
begin
  select fixture.* into strict v_fixture
  from t.assignment_fixtures as fixture
  where fixture.assignment_key = p_assignment_key;
  definition_id := private.register_assignment_definition(
    (t.offering_row(v_fixture.offering)).definition_key, v_fixture.assignment_key
  );
  version_id := private.register_assignment_version(
    definition_id, v_fixture.assignment_version, v_fixture.backend,
    v_fixture.points_numerator, v_fixture.points_denominator,
    v_fixture.required_capabilities, v_fixture.required_labels, v_fixture.content_digest
  );
  return next;
end;
$function$;

create function t.register_subpart_fixture(
  p_assignment_key text, p_subpart_key text, p_version_id uuid
)
returns uuid
language plpgsql security invoker set search_path = ''
as $function$
declare
  v_fixture t.subpart_fixtures%rowtype;
begin
  select fixture.* into strict v_fixture
  from t.subpart_fixtures as fixture
  where fixture.assignment_key = p_assignment_key and fixture.subpart_key = p_subpart_key;
  return private.register_assignment_version_subpart(
    p_version_id, v_fixture.subpart_key, v_fixture.subpart_type, v_fixture.weight,
    v_fixture.is_required, v_fixture.normalizer, v_fixture.verifier_kind,
    v_fixture.max_answer_bytes, v_fixture.scoring_mode, v_fixture.allow_generated_answer_reuse
  );
end;
$function$;

create function t.register_shared_verifier_fixture(
  p_assignment_key text, p_subpart_key text, p_version_id uuid, p_pepper_id uuid
)
returns uuid
language plpgsql security invoker set search_path = ''
as $function$
declare
  v_fixture t.subpart_fixtures%rowtype;
begin
  select fixture.* into strict v_fixture
  from t.subpart_fixtures as fixture
  where fixture.assignment_key = p_assignment_key and fixture.subpart_key = p_subpart_key;
  if v_fixture.shared_answer is null then
    raise invalid_parameter_value using message = 'test_shared_answer_not_found';
  end if;
  return private.register_shared_assignment_verifier(
    p_version_id, v_fixture.subpart_key, v_fixture.shared_answer, p_pepper_id
  );
end;
$function$;

create type t.assignment_manifests as (release jsonb, offering jsonb);
create function t.fixture_manifests(p_assignment_keys text[])
returns t.assignment_manifests
language plpgsql stable security invoker set search_path = ''
as $function$
declare
  v_key text;
  v_fixture t.assignment_fixtures%rowtype;
  v_manifests t.assignment_manifests := row('[]'::jsonb, '[]'::jsonb);
begin
  if p_assignment_keys is null or cardinality(p_assignment_keys) = 0
    or array_position(p_assignment_keys, null) is not null
  then
    raise invalid_parameter_value using message = 'invalid_test_fixture_selection';
  end if;
  foreach v_key in array p_assignment_keys loop
    select fixture.* into strict v_fixture
    from t.assignment_fixtures as fixture where fixture.assignment_key = v_key;
    v_manifests.release := v_manifests.release || jsonb_build_array(jsonb_build_object(
      'assignment_key', v_fixture.assignment_key,
      'assignment_version', v_fixture.assignment_version
    ));
    v_manifests.offering := v_manifests.offering || jsonb_build_array(jsonb_build_object(
      'assignment_key', v_fixture.assignment_key,
      'group_key', v_fixture.group_key,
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
  v_pepper_id := private.register_assignment_verifier_pepper(v_secret_id);
  perform t.reset();
  perform t.remember('pepper', v_pepper_id::text);
end;
$function$;

-- Publishes catalog fixtures into a offering as the publisher, in one release
-- and one offering manifest: definition, version, every subpart, each shared
-- verifier, then the mappings. Anything but exactly these assignments raises.
create function t.publish_assignments(p_assignment_keys text[], p_offering text default 'a')
returns void language plpgsql security invoker set search_path = ''
as $function$
declare
  v_manifests t.assignment_manifests := t.fixture_manifests(p_assignment_keys);
  v_count integer := pg_catalog.cardinality(p_assignment_keys);
  v_key text;
  v_version_id uuid;
  v_subpart t.subpart_fixtures;
begin
  perform t.become('ainigma_publisher');
  foreach v_key in array p_assignment_keys loop
    select fixture.version_id into strict v_version_id
    from t.register_assignment_fixture(v_key) as fixture;
    for v_subpart in
      select fixture.* from t.subpart_fixtures as fixture
      where fixture.assignment_key = v_key order by fixture.subpart_key
    loop
      perform t.register_subpart_fixture(v_key, v_subpart.subpart_key, v_version_id);
      if v_subpart.shared_answer is not null then
        perform t.register_shared_verifier_fixture(
          v_key, v_subpart.subpart_key, v_version_id, t.id('pepper')
        );
      end if;
    end loop;
  end loop;
  if private.publish_track_release_assignments(t.release_id(p_offering), v_manifests.release) <> v_count
    or private.publish_offering_assignments(t.offering(p_offering), v_manifests.offering) <> v_count
  then
    raise exception 'publishing % did not create exactly those assignments', p_assignment_keys;
  end if;
  perform t.reset();
end;
$function$;

create function t.publish_assignment(p_assignment_key text, p_offering text default 'a')
returns void language sql security invoker set search_path = ''
as $function$
  select t.publish_assignments(array[p_assignment_key], p_offering);
$function$;

-- Clears only the submission limiter ledger, so scoring scenarios do not
-- depend on wall-clock pacing. Scoring evidence stays intact.
create function t.reset_submission_window()
returns void language sql security definer set search_path = ''
as $function$
  delete from private.assignment_request_limits where scope_key like 'submission:%';
$function$;
