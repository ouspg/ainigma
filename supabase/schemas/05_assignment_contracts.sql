-- Reusable publication grammar and subpart invariants. RPCs accept JSON at the
-- transport boundary, then immediately convert it to the existing domain types.
create function private.jsonb_matches_object_shape(
  p_value jsonb, p_required jsonb, p_optional jsonb default '{}'
)
returns boolean
language sql immutable set search_path = ''
as $function$
  select case when jsonb_typeof(p_value) is distinct from 'object' then false else
    p_value ?& array(select jsonb_object_keys(p_required))
    and not exists (
      select 1 from jsonb_each(p_value) as field(key, value)
      where not ((p_required || p_optional) ? field.key)
        or (jsonb_typeof(field.value) is distinct from (p_required || p_optional)->>field.key
          and not (p_optional ? field.key and field.value = 'null'::jsonb))
    ) end;
$function$;

-- Always returns true or false, never NULL (which a CHECK would accept).
create function private.valid_assignment_subpart_contract(
  p_type private.assignment_subpart_type, p_points integer,
  p_normalizer private.assignment_normalizer,
  p_verifier_kind private.assignment_verifier_kind, p_max_answer_bytes integer
)
returns boolean
language sql immutable set search_path = ''
as $function$
  select coalesce(p_points >= 0 and (
    (p_type = 'bookmark' and p_points = 0 and p_normalizer is null
      and p_verifier_kind is null and p_max_answer_bytes is null)
    or (p_type in ('learner_answer', 'shared_answer')
      and (p_type <> 'shared_answer' or p_points = 0)
      and p_normalizer is not null and p_verifier_kind is not null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
  ), false);
$function$;

create type private.assignment_subpart_input as (
  subpart_key private.assignment_subpart_key,
  subpart_type private.assignment_subpart_type,
  points private.nonnegative_integer,
  is_required boolean,
  normalizer private.assignment_normalizer,
  verifier_kind private.assignment_verifier_kind,
  max_answer_bytes private.assignment_answer_byte_limit,
  shared_answer text,
  pepper_id uuid
);

create function private.parse_assignment_subpart_input(p_value jsonb)
returns private.assignment_subpart_input
language plpgsql stable set search_path = ''
as $function$
declare v_part private.assignment_subpart_input;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"subpart_key":"string","subpart_type":"string","points":"number","is_required":"boolean"}',
    '{"normalizer":"string","verifier_kind":"string","max_answer_bytes":"number","shared_answer":"string","pepper_id":"string"}')
    or (p_value->>'points') !~ '^[0-9]+$'
    or (p_value->>'max_answer_bytes') !~ '^[0-9]+$' then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;
  v_part := jsonb_populate_record(null::private.assignment_subpart_input, p_value);
  if not private.valid_assignment_subpart_contract(v_part.subpart_type, v_part.points,
    v_part.normalizer, v_part.verifier_kind, v_part.max_answer_bytes)
    or (v_part.verifier_kind = 'shared' and (v_part.shared_answer is null or v_part.pepper_id is null))
    or (v_part.verifier_kind is distinct from 'shared' and (v_part.shared_answer is not null or v_part.pepper_id is not null)) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;
  return v_part;
end
$function$;

create function private.assignment_progress_status(
  p_required_total integer, p_required_completed integer, p_has_activity boolean
)
returns private.assignment_progress_status
language sql immutable set search_path = ''
as $function$
  select case
    when p_required_total > 0 and p_required_completed = p_required_total then 'completed'
    when p_has_activity then 'in_progress'
    else 'not_started'
  end::private.assignment_progress_status;
$function$;
