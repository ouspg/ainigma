-- One publisher call for a complete assignment contract and one offering. The
-- companion release-registration function records provenance first, normally
-- in the same client transaction.
-- Expected-release fencing prevents a delayed retry from rolling an offering back. NULL is the
-- explicit expected value for a rolling offering that has not reached its first release yet.
create function private.publish_assignment_release(
  p_offering_route_key text,
  p_release_id uuid,
  p_assignments jsonb,
  p_expected_release_id uuid
)
returns integer
language plpgsql security definer set search_path = ''
as $function$
declare
  v_offering public.offerings%rowtype;
  v_item jsonb;
  v_part_json jsonb;
  v_part private.assignment_subpart_input;
  v_points private.exact_fraction_input;
  v_definition_id uuid;
  v_version_id uuid;
  v_capabilities private.assignment_capability[];
  v_mapping jsonb := '[]'::jsonb;
  v_offering_assignments jsonb := '[]'::jsonb;
  v_count integer;
begin
  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array'
    or p_release_id is null then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
  end if;
  if jsonb_array_length(p_assignments) = 0 then
    raise sqlstate 'PT400' using message = 'empty_assignment_publication';
  end if;
  if exists (select 1 from jsonb_array_elements(p_assignments) as item(value)
    where not private.jsonb_matches_object_shape(item.value,
      '{"assignment_key":"string","assignment_version":"string","backend":"string","group_key":"string","points":"object","subparts":"array"}',
      '{"required_capabilities":"array","required_labels":"object","content_digest":"string","submission_deadline":"string","ingress_policy":"object"}'))
    or (select count(*) <> count(distinct value->>'assignment_key') from jsonb_array_elements(p_assignments)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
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
  -- subparts. Sort natural keys so multi-assignment publications also agree.
  perform pg_advisory_xact_lock(hashtextextended('assignment-release:' || p_release_id::text, 0));
  for v_item in select value from jsonb_array_elements(p_assignments) order by value->>'assignment_key'
  loop
    v_definition_id := private.register_assignment_definition(v_offering.track_key, v_item->>'assignment_key');
    v_points := private.parse_exact_fraction_input(v_item->'points');
    if exists (select 1 from jsonb_array_elements(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]')) as capability(value)
      where jsonb_typeof(value) <> 'string') then
      raise sqlstate 'PT400' using message = 'invalid_assignment_publication';
    end if;
    select coalesce(array_agg(value::private.assignment_capability), '{}'::private.assignment_capability[])
    into v_capabilities
    from jsonb_array_elements_text(coalesce(nullif(v_item->'required_capabilities', 'null'), '[]'));
    v_version_id := private.register_assignment_version(v_definition_id, v_item->>'assignment_version',
      (v_item->>'backend')::private.assignment_backend, v_points.numerator,
      v_points.denominator, v_capabilities,
      coalesce(nullif(v_item->'required_labels', 'null'), '{}'), v_item->>'content_digest');
    if exists (select 1 from jsonb_array_elements(v_item->'subparts') as part(value)
      group by value->>'subpart_key' having count(*) > 1) then
      raise sqlstate 'PT400' using message = 'duplicate_assignment_subpart';
    end if;
    for v_part_json in select value from jsonb_array_elements(v_item->'subparts') order by value->>'subpart_key'
    loop
      v_part := private.parse_assignment_subpart_input(v_part_json);
      if v_item->>'backend' = 'static'
        and v_part.scoring_mode = 'automatic'
        and v_part.verifier_kind = 'generated'
      then
        raise sqlstate 'PT400' using message = 'static_assignment_requires_shared_verifier';
      end if;
      perform private.register_assignment_version_subpart(v_version_id, v_part.subpart_key,
        v_part.subpart_type, v_part.weight, v_part.is_required, v_part.normalizer,
        v_part.verifier_kind, v_part.max_answer_bytes, v_part.scoring_mode,
        v_part.allow_generated_answer_reuse);
      if v_part.scoring_mode = 'automatic' and v_part.verifier_kind = 'shared' then
        perform private.register_shared_assignment_verifier(v_version_id, v_part.subpart_key,
          v_part.shared_answer, v_part.pepper_id);
      end if;
    end loop;
    if (select count(*) from private.assignment_version_subparts where assignment_version_id = v_version_id)
      <> jsonb_array_length(v_item->'subparts') then
      raise sqlstate 'PT409' using message = 'assignment_subpart_set_mismatch';
    end if;
    v_mapping := v_mapping || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'assignment_version', v_item->>'assignment_version');
    v_offering_assignments := v_offering_assignments || jsonb_build_object('assignment_key', v_item->>'assignment_key',
      'group_key', v_item->>'group_key', 'submission_deadline', v_item->>'submission_deadline',
      'ingress_policy', coalesce(nullif(v_item->'ingress_policy', 'null'::jsonb), '{}'::jsonb));
  end loop;
  perform private.publish_track_release_assignments(p_release_id, v_mapping);
  if (select count(*) from private.track_release_assignments where track_release_id = p_release_id)
    <> jsonb_array_length(p_assignments) then
    raise sqlstate 'PT409' using message = 'release_assignment_set_mismatch';
  end if;
  update public.offerings set track_release_id = p_release_id
  where id = v_offering.id and track_release_id is distinct from p_release_id;
  v_count := private.publish_offering_assignments(p_offering_route_key, v_offering_assignments);
  return v_count;
end
$function$;

comment on function private.publish_assignment_release(text, uuid, jsonb, uuid) is
  'Publisher-only atomic assignment release. The expected release is a compare-and-swap fence and may be NULL only for an offering awaiting its first release.';
