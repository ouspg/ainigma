-- One publisher call for a complete task contract and one offering. The
-- companion release-registration function records provenance first, normally
-- in the same client transaction.
-- Expected-release fencing prevents a delayed retry from rolling an offering back. NULL is the
-- explicit expected value for a rolling offering that has not reached its first release yet.
create function private.publish_task_release(
  p_offering_route_key text,
  p_release_id uuid,
  p_tasks jsonb,
  p_expected_release_id uuid
)
returns integer
language plpgsql security definer set search_path = ''
as $function$
declare
  v_offering public.offerings%rowtype;
  v_item jsonb;
  v_part_json jsonb;
  v_part private.task_stage_input;
  v_points private.exact_fraction_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.task_capability[];
  v_mapping jsonb := '[]'::jsonb;
  v_offering_tasks jsonb := '[]'::jsonb;
  v_count integer;
begin
  if p_tasks is null or jsonb_typeof(p_tasks) <> 'array'
    or p_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_task_publication';
  end if;
  if jsonb_array_length(p_tasks) = 0 then
    raise sqlstate 'PT400' using message = 'empty_task_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_tasks) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"task_key":"string","task_version":"string","backend":"string","category_key":"string","points":"object","stages":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string","ingress_policy":"object","service":"object","sandbox_limits":"object"}'))
    or (select count(*) <> count(distinct value->>'task_key') from jsonb_array_elements(p_tasks)) then
    raise sqlstate 'PT400' using message = 'invalid_task_publication';
  end if;
  select * into v_offering from public.offerings where route_key = p_offering_route_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'offering_not_found'; end if;
  if v_offering.status = 'archived' then
    raise sqlstate 'PT409' using message = 'offering_archived';
  end if;
  if v_offering.track_release_id is distinct from p_expected_release_id
    and v_offering.track_release_id is distinct from p_release_id then
    raise sqlstate 'PT409' using message = 'track_release_changed';
  end if;
  if not exists (select 1 from private.track_releases
    where id = p_release_id and track_key = v_offering.track_key) then
    raise sqlstate 'PT404' using message = 'track_release_not_found';
  end if;
  -- Match the lower-level release publisher's lock order before registering
  -- stages. Sort natural keys so multi-task publications also agree.
  perform pg_advisory_xact_lock(hashtextextended('task-release:' || p_release_id::text, 0));
  for v_item in select value from jsonb_array_elements(p_tasks) order by value->>'task_key'
  loop
    v_definition_id := private.register_task_definition(v_offering.track_key, v_item->>'task_key');
    v_points := private.parse_exact_fraction_input(v_item->'points');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_task_publication';
    end if;
    select coalesce(array_agg(value::private.task_capability), '{}'::private.task_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_task_version(v_definition_id, v_item->>'task_version',
      (v_item->>'backend')::private.task_backend, v_points.numerator,
      v_points.denominator, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'stages') as part(value)
      group by value->>'stage_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_task_stage';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'stages') order by value->>'stage_key'
    loop
      v_part := private.parse_task_stage_input(v_part_json);
      if v_item->>'backend' = 'static'
        and v_part.scoring_mode = 'automatic'
        and v_part.verifier_kind = 'generated'
      then
        raise sqlstate 'PT400' using message = 'static_task_requires_shared_verifier';
      end if;
      perform private.register_task_version_stage(v_version_id, v_part.stage_key,
        v_part.stage_type, v_part.weight, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes, v_part.scoring_mode,
        v_part.allow_generated_answer_reuse);
      if v_part.scoring_mode = 'automatic' and v_part.verifier_kind = 'shared' then
        perform private.register_shared_task_verifier(v_version_id, v_part.stage_key,
          v_part.shared_answer, v_part.pepper_id);
      end if;
    end loop;
    if (select count(*) from private.task_version_stages where task_version_id = v_version_id)
      <> jsonb_array_length(v_item->'stages') then
      raise sqlstate 'PT409' using message = 'task_stage_set_mismatch';
    end if;
    -- Preserve explicit nulls so the mapping validator can reject them.
    select v_mapping || jsonb_object_agg(key, value) into v_mapping
    from jsonb_each(v_item) where key in ('task_key', 'task_version', 'service', 'sandbox_limits');
    v_offering_tasks := v_offering_tasks || jsonb_build_object('task_key', v_item->>'task_key',
      'category_key', v_item->>'category_key', 'submission_deadline', v_item->>'submission_deadline',
      'ingress_policy', coalesce(nullif(v_item->'ingress_policy', 'null'::jsonb), '{}'::jsonb));
  end loop;
  perform private.publish_track_release_tasks(p_release_id, v_mapping);
  if (select count(*) from private.track_release_tasks where track_release_id = p_release_id)
    <> jsonb_array_length(p_tasks) then
    raise sqlstate 'PT409' using message = 'release_task_set_mismatch';
  end if;
  update public.offerings set track_release_id = p_release_id
  where id = v_offering.id and track_release_id is distinct from p_release_id;
  v_count := private.publish_offering_tasks(p_offering_route_key, v_offering_tasks);
  return v_count;
end
$function$;

comment on function private.publish_task_release(text, uuid, jsonb, uuid) is
  'Publisher-only atomic task release. The expected release is a compare-and-swap fence and may be NULL only for an offering awaiting its first release.';
