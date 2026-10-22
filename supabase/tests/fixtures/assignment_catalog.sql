-- Valid catalog inputs shared by the generation, grading, review, retention
-- and builder tests. Loading this include creates only temporary fixture data;
-- application rows are registered on demand through the original publisher RPCs.
-- Boundary inputs and expected results stay in the tests that exercise them.
create temporary table test_assignment_fixtures (
  assignment_key private.assignment_key primary key,
  course_definition_key text not null default 'test-course-a',
  assignment_version private.assignment_semver not null default '1.0.0',
  backend private.assignment_backend not null,
  points_numerator private.exact_fraction_numerator not null,
  points_denominator private.exact_fraction_denominator not null default 1,
  required_capabilities private.assignment_capability[] not null default '{}',
  required_labels jsonb not null default '{}',
  content_digest text,
  group_key private.assignment_group_key not null,
  -- Preserve the transport string exactly, including its UTC representation.
  submission_deadline text not null default '2099-01-01T00:00:00Z'
) on commit drop;

insert into test_assignment_fixtures (
  assignment_key, backend, points_numerator, group_key
) values
  ('static-one', 'static', 10, 'week-1'),
  ('grading-one', 'static', 7, 'grading-week'),
  ('staff-review-one', 'static', 5, 'staff-review-week'),
  ('retention-one', 'static', 3, 'retention-week');

insert into test_assignment_fixtures (
  assignment_key, backend, points_numerator, required_capabilities, group_key
) values
  ('artifact-one', 'artifact', 5, '{artifact:build}', 'week-1'),
  ('instance-one', 'instance', 5, '{instance:provision}', 'week-1');

insert into test_assignment_fixtures (
  assignment_key, backend, points_numerator, group_key, submission_deadline
) values
  ('expired-one', 'static', 1, 'week-2', '2000-01-01T00:00:00Z');

insert into test_assignment_fixtures (
  assignment_key, assignment_version, backend, points_numerator,
  required_capabilities, required_labels, group_key
) values
  ('builder-artifact-one', '1.2.3+build-7', 'artifact', 5, '{artifact:build}', '{"os":"linux"}', 'week-1'),
  ('builder-instance-one', '1.2.3', 'instance', 5, '{artifact:build}', '{"os":"linux"}', 'week-1');

create temporary table test_assignment_subpart_fixtures (
  assignment_key private.assignment_key not null references test_assignment_fixtures,
  subpart_key private.assignment_subpart_key not null,
  subpart_type private.assignment_subpart_type not null,
  weight private.assignment_weight not null,
  is_required boolean not null,
  normalizer private.assignment_normalizer,
  verifier_kind private.assignment_verifier_kind,
  max_answer_bytes private.assignment_answer_byte_limit,
  grading_mode private.assignment_grading_mode not null default 'automatic',
  allow_generated_answer_reuse boolean not null default false,
  shared_answer text,
  primary key (assignment_key, subpart_key)
) on commit drop;

insert into test_assignment_subpart_fixtures (
  assignment_key, subpart_key, subpart_type, weight, is_required,
  normalizer, verifier_kind, max_answer_bytes, shared_answer
) values
  ('static-one', 'bookmark', 'bookmark', 0, true, null, null, null, null),
  ('static-one', 'answer', 'learner_answer', 10, true, 'exact-v1', 'shared', 128, null),
  ('artifact-one', 'answer', 'learner_answer', 5, true, 'trim-v1', 'generated', 128, null),
  ('instance-one', 'answer', 'learner_answer', 5, true, 'exact-v1', 'generated', 128, null),
  ('expired-one', 'answer', 'learner_answer', 1, true, 'exact-v1', 'shared', 128, null),
  ('grading-one', 'required', 'learner_answer', 5, true, 'trim-v1', 'shared', 128, 'letmein'),
  ('grading-one', 'zero', 'shared_answer', 0, true, 'exact-v1', 'shared', 128, 'zero-answer'),
  ('grading-one', 'optional', 'learner_answer', 2, false, 'trim-v1', 'shared', 128, 'optional-answer'),
  ('grading-one', 'bookmark', 'bookmark', 0, false, null, null, null, null),
  ('staff-review-one', 'answer', 'learner_answer', 5, true, 'trim-v1', 'shared', 128, 'letmein'),
  ('retention-one', 'answer', 'learner_answer', 3, true, 'exact-v1', 'shared', 128, 'keep-me'),
  ('builder-artifact-one', 'answer', 'learner_answer', 5, true, 'trim-v1', 'generated', 128, null),
  ('builder-instance-one', 'answer', 'learner_answer', 5, true, 'exact-v1', 'generated', 128, null);

insert into test_assignment_subpart_fixtures (
  assignment_key, subpart_key, subpart_type, weight, is_required,
  normalizer, verifier_kind, max_answer_bytes, allow_generated_answer_reuse
) values
  ('builder-artifact-one', 'indicator', 'learner_answer', 0, false, 'exact-v1', 'generated', 128, true);

-- Read access to temporary input data only. The helpers are SECURITY INVOKER:
-- they neither switch roles nor grant authority on application tables or RPCs.
grant select on test_assignment_fixtures, test_assignment_subpart_fixtures to ainigma_publisher;

create function pg_temp.test_register_assignment_fixture(p_assignment_key text)
returns table (definition_id uuid, version_id uuid)
language plpgsql security invoker set search_path = ''
as $function$
declare
  v_fixture pg_temp.test_assignment_fixtures%rowtype;
begin
  select fixture.* into strict v_fixture
  from pg_temp.test_assignment_fixtures as fixture
  where fixture.assignment_key = p_assignment_key;
  definition_id := private.register_assignment_definition(
    v_fixture.course_definition_key, v_fixture.assignment_key
  );
  version_id := private.register_assignment_version(
    definition_id, v_fixture.assignment_version, v_fixture.backend,
    v_fixture.points_numerator, v_fixture.points_denominator,
    v_fixture.required_capabilities, v_fixture.required_labels, v_fixture.content_digest
  );
  return next;
end;
$function$;

create function pg_temp.test_register_subpart_fixture(
  p_assignment_key text, p_subpart_key text, p_version_id uuid
)
returns uuid
language plpgsql security invoker set search_path = ''
as $function$
declare
  v_fixture pg_temp.test_assignment_subpart_fixtures%rowtype;
begin
  select fixture.* into strict v_fixture
  from pg_temp.test_assignment_subpart_fixtures as fixture
  where fixture.assignment_key = p_assignment_key and fixture.subpart_key = p_subpart_key;
  return private.register_assignment_version_subpart(
    p_version_id, v_fixture.subpart_key, v_fixture.subpart_type, v_fixture.weight,
    v_fixture.is_required, v_fixture.normalizer, v_fixture.verifier_kind,
    v_fixture.max_answer_bytes, v_fixture.grading_mode, v_fixture.allow_generated_answer_reuse
  );
end;
$function$;

create function pg_temp.test_register_shared_verifier_fixture(
  p_assignment_key text, p_subpart_key text, p_version_id uuid, p_pepper_id uuid
)
returns uuid
language plpgsql security invoker set search_path = ''
as $function$
declare
  v_fixture pg_temp.test_assignment_subpart_fixtures%rowtype;
begin
  select fixture.* into strict v_fixture
  from pg_temp.test_assignment_subpart_fixtures as fixture
  where fixture.assignment_key = p_assignment_key and fixture.subpart_key = p_subpart_key;
  if v_fixture.shared_answer is null then
    raise invalid_parameter_value using message = 'test_shared_answer_not_found';
  end if;
  return private.register_shared_assignment_verifier(
    p_version_id, v_fixture.subpart_key, v_fixture.shared_answer, p_pepper_id
  );
end;
$function$;

create type pg_temp.test_assignment_manifests as (release jsonb, offering jsonb);
create function pg_temp.test_fixture_manifests(p_assignment_keys text[])
returns pg_temp.test_assignment_manifests
language plpgsql stable security invoker set search_path = ''
as $function$
declare
  v_key text;
  v_fixture pg_temp.test_assignment_fixtures%rowtype;
  v_manifests pg_temp.test_assignment_manifests := row('[]'::jsonb, '[]'::jsonb);
begin
  if p_assignment_keys is null or cardinality(p_assignment_keys) = 0
    or array_position(p_assignment_keys, null) is not null
  then
    raise invalid_parameter_value using message = 'invalid_test_fixture_selection';
  end if;
  foreach v_key in array p_assignment_keys loop
    select fixture.* into strict v_fixture
    from pg_temp.test_assignment_fixtures as fixture where fixture.assignment_key = v_key;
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
