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

-- JSON numbers are not necessarily integers. Validate their lexical form
-- before jsonb_populate_record can coerce a fractional value into an integer.
create function private.jsonb_is_nonnegative_integer(p_value jsonb)
returns boolean
language sql immutable set search_path = ''
as $function$
  select coalesce(
    pg_catalog.jsonb_typeof(p_value) = 'number'
    and p_value::text ~ '^(0|[1-9][0-9]*)$',
    false
  );
$function$;

-- Worker leases share one bounded retry/recovery contract across artifact and
-- instance operations. Keep the bound here instead of copying it into each RPC.
create function private.valid_worker_lease_seconds(p_lease_seconds integer)
returns boolean
language sql immutable set search_path = ''
as $function$
  select coalesce(p_lease_seconds between 30 and 3600, false);
$function$;

create function private.valid_reduced_fraction(
  p_numerator integer,
  p_denominator integer
)
returns boolean
language sql immutable set search_path = ''
as $function$
  select coalesce(
    p_numerator >= 0
    and p_denominator > 0
    and pg_catalog.gcd(p_numerator, p_denominator) = 1,
    false
  );
$function$;

create function private.valid_reduced_rational(
  p_numerator numeric,
  p_denominator numeric
)
returns boolean
language sql immutable set search_path = ''
as $function$
  select coalesce(
    p_numerator >= 0
    and p_denominator > 0
    and p_numerator = pg_catalog.trunc(p_numerator)
    and p_denominator = pg_catalog.trunc(p_denominator)
    and pg_catalog.gcd(p_numerator, p_denominator) = 1,
    false
  );
$function$;

create function private.valid_credit_rational(
  p_numerator numeric,
  p_denominator numeric
)
returns boolean
language sql immutable set search_path = ''
as $function$
  select private.valid_reduced_rational(p_numerator, p_denominator)
    and p_numerator <= p_denominator;
$function$;

create function private.reduce_rational(
  p_numerator numeric,
  p_denominator numeric
)
returns private.rational_value
language plpgsql immutable strict set search_path = ''
as $function$
declare
  v_divisor numeric;
begin
  if p_numerator < 0
    or p_denominator <= 0
    or p_numerator <> pg_catalog.trunc(p_numerator)
    or p_denominator <> pg_catalog.trunc(p_denominator)
  then
    raise invalid_parameter_value using message = 'invalid_rational';
  end if;

  v_divisor := pg_catalog.gcd(p_numerator, p_denominator);
  return row(
    pg_catalog.div(p_numerator, v_divisor),
    pg_catalog.div(p_denominator, v_divisor)
  )::private.rational_value;
end
$function$;

create function private.weighted_points(
  p_points_numerator numeric,
  p_points_denominator numeric,
  p_weight numeric,
  p_total_weight numeric,
  p_credit_numerator numeric,
  p_credit_denominator numeric
)
returns private.rational_value
language sql immutable strict set search_path = ''
as $function$
  select case
    when p_points_numerator = 0 or p_weight = 0 or p_credit_numerator = 0
      then row(0::numeric, 1::numeric)::private.rational_value
    else private.reduce_rational(
      p_points_numerator * p_weight * p_credit_numerator,
      p_points_denominator * p_total_weight * p_credit_denominator
    )
  end;
$function$;

create function private.add_rational(
  p_state private.rational_value,
  p_numerator numeric,
  p_denominator numeric
)
returns private.rational_value
language sql immutable strict set search_path = ''
as $function$
  select private.reduce_rational(
    (p_state).numerator * p_denominator
      + p_numerator * (p_state).denominator,
    (p_state).denominator * p_denominator
  );
$function$;

-- PostgreSQL aggregates have no per-aggregate search_path setting. The
-- transition function is schema-qualified and fixes search_path to empty;
-- Supabase's advisor currently reports the aggregate itself as a false positive.
create aggregate private.rational_sum(numeric, numeric) (
  sfunc = private.add_rational,
  stype = private.rational_value,
  initcond = '(0,1)',
  parallel = safe
);

create function private.parse_exact_fraction_input(p_value jsonb)
returns private.exact_fraction_input
language plpgsql stable set search_path = ''
as $function$
declare
  v_fraction private.exact_fraction_input;
begin
  if not private.jsonb_matches_object_shape(
    p_value,
    '{"numerator":"number","denominator":"number"}'
  )
    or not private.jsonb_is_nonnegative_integer(p_value->'numerator')
    or not private.jsonb_is_nonnegative_integer(p_value->'denominator')
    or p_value->>'denominator' = '0'
  then
    raise sqlstate 'PT400' using message = 'invalid_exact_fraction';
  end if;

  begin
    v_fraction := jsonb_populate_record(null::private.exact_fraction_input, p_value);
  exception
    when numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_exact_fraction';
  end;

  if not private.valid_reduced_fraction(v_fraction.numerator, v_fraction.denominator) then
    raise sqlstate 'PT400' using message = 'invalid_exact_fraction';
  end if;

  return v_fraction;
end
$function$;

-- Always returns true or false, never NULL (which a CHECK would accept).
create function private.valid_assignment_subpart_contract(
  p_type private.assignment_subpart_type, p_weight integer,
  p_normalizer private.assignment_normalizer,
  p_verifier_kind private.assignment_verifier_kind, p_max_answer_bytes integer,
  p_scoring_mode private.assignment_scoring_mode default 'automatic'
)
returns boolean
language sql immutable set search_path = ''
as $function$
  select coalesce(p_weight >= 0 and (
    (p_type = 'bookmark' and p_weight = 0 and p_normalizer is null
      and p_verifier_kind is null and p_max_answer_bytes is null
      and p_scoring_mode = 'automatic')
    or (p_scoring_mode = 'automatic'
      and p_type in ('generated_answer', 'shared_answer')
      and (p_type <> 'shared_answer' or p_weight = 0)
      and p_normalizer is not null and p_verifier_kind is not null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
    or (p_scoring_mode = 'manual'
      and p_type = 'generated_answer'
      and p_normalizer is null and p_verifier_kind is null
      and p_max_answer_bytes is not null and p_max_answer_bytes between 1 and 65536)
  ), false);
$function$;

create type private.assignment_subpart_input as (
  subpart_key private.assignment_subpart_key,
  subpart_type private.assignment_subpart_type,
  weight private.assignment_weight,
  is_required boolean,
  scoring_mode private.assignment_scoring_mode,
  normalizer private.assignment_normalizer,
  verifier_kind private.assignment_verifier_kind,
  max_answer_bytes private.assignment_answer_byte_limit,
  shared_answer text,
  pepper_id uuid,
  allow_generated_answer_reuse boolean
);

create function private.parse_assignment_subpart_input(p_value jsonb)
returns private.assignment_subpart_input
language plpgsql stable set search_path = ''
as $function$
declare v_part private.assignment_subpart_input;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"subpart_key":"string","subpart_type":"string","weight":"number","is_required":"boolean"}',
    '{"scoring_mode":"string","normalizer":"string","verifier_kind":"string","max_answer_bytes":"number","shared_answer":"string","pepper_id":"string","allow_generated_answer_reuse":"boolean"}')
    or not private.jsonb_is_nonnegative_integer(p_value->'weight')
    or (
      p_value ? 'max_answer_bytes'
      and p_value->'max_answer_bytes' <> 'null'::jsonb
      and not private.jsonb_is_nonnegative_integer(p_value->'max_answer_bytes')
    ) then
    raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end if;

  begin
    v_part := jsonb_populate_record(null::private.assignment_subpart_input, p_value);
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_subpart_input';
  end;
  v_part.scoring_mode := coalesce(v_part.scoring_mode, 'automatic');
  v_part.allow_generated_answer_reuse := coalesce(v_part.allow_generated_answer_reuse, false);
  if not private.valid_assignment_subpart_contract(v_part.subpart_type, v_part.weight,
    v_part.normalizer, v_part.verifier_kind, v_part.max_answer_bytes, v_part.scoring_mode)
    or (v_part.allow_generated_answer_reuse and (
      v_part.subpart_type <> 'generated_answer'
      or v_part.scoring_mode <> 'automatic'
      or v_part.verifier_kind is distinct from 'generated'))
    or (v_part.scoring_mode = 'automatic' and v_part.verifier_kind = 'shared'
      and (v_part.shared_answer is null or v_part.pepper_id is null))
    or ((v_part.scoring_mode <> 'automatic' or v_part.verifier_kind is distinct from 'shared')
      and (v_part.shared_answer is not null or v_part.pepper_id is not null)) then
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
