-- Reusable publication grammar and stage invariants. RPCs accept JSON at the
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

-- Service defaults are resolved before publication. A present service must
-- fully describe the single port and its readiness probe.
create function private.valid_task_service(p_service jsonb)
returns boolean
language sql immutable set search_path = ''
begin atomic
  select private.jsonb_matches_object_shape(p_service, '{"port":"number","readiness":"object"}')
    and private.jsonb_is_nonnegative_integer(p_service->'port')
    and p_service->'port' between '1'::jsonb and '65535'::jsonb
    and case when p_service#>>'{readiness,type}' = 'http' then
      private.jsonb_matches_object_shape(p_service->'readiness',
        '{"type":"string","path":"string","status":"number"}')
      and private.jsonb_is_nonnegative_integer(p_service#>'{readiness,status}')
      and p_service#>'{readiness,status}' between '200'::jsonb and '299'::jsonb
      and octet_length(p_service#>>'{readiness,path}') between 1 and 256
      and (p_service#>>'{readiness,path}') collate "C" ~ '^/([a-zA-Z0-9._~-]+/)*[a-zA-Z0-9._~-]*$'
      and p_service#>>'{readiness,path}' !~ '/[.]{1,2}(/|$)'
    else p_service->'readiness' in ('{"type":"tcp"}'::jsonb, '{"type":"ssh"}'::jsonb)
    end;
end;

-- Unspecified resources inherit the worker's deployment limits.
create function private.valid_task_sandbox_limits(p_limits jsonb)
returns boolean language sql immutable strict set search_path = ''
begin atomic
  select private.jsonb_matches_object_shape(p_limits, '{}', '{"cpus":"number","memory_mib":"number"}')
    and p_limits <> '{}'::jsonb
    and (not p_limits ? 'cpus' or (
      private.jsonb_is_nonnegative_integer(p_limits->'cpus')
      and p_limits->'cpus' between '1'::jsonb and '16'::jsonb))
    and (not p_limits ? 'memory_mib' or (
      private.jsonb_is_nonnegative_integer(p_limits->'memory_mib')
      and p_limits->'memory_mib' between '64'::jsonb and '65536'::jsonb));
end;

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
create function private.valid_task_stage_contract(
  p_type private.task_stage_type, p_weight integer,
  p_normalizer private.task_normalizer,
  p_verifier_kind private.task_verifier_kind, p_max_answer_bytes integer,
  p_scoring_mode private.task_scoring_mode default 'automatic'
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

create type private.task_stage_input as (
  stage_key private.task_stage_key,
  stage_type private.task_stage_type,
  weight private.task_weight,
  is_required boolean,
  scoring_mode private.task_scoring_mode,
  normalizer private.task_normalizer,
  verifier_kind private.task_verifier_kind,
  max_answer_bytes private.task_answer_byte_limit,
  shared_answer text,
  pepper_id uuid,
  allow_generated_answer_reuse boolean
);

create function private.parse_task_stage_input(p_value jsonb)
returns private.task_stage_input
language plpgsql stable set search_path = ''
as $function$
declare v_part private.task_stage_input;
begin
  if not private.jsonb_matches_object_shape(p_value,
    '{"stage_key":"string","stage_type":"string","weight":"number","is_required":"boolean"}',
    '{"scoring_mode":"string","normalizer":"string","verifier_kind":"string","max_answer_bytes":"number","shared_answer":"string","pepper_id":"string","allow_generated_answer_reuse":"boolean"}')
    or not private.jsonb_is_nonnegative_integer(p_value->'weight')
    or (
      p_value ? 'max_answer_bytes'
      and p_value->'max_answer_bytes' <> 'null'::jsonb
      and not private.jsonb_is_nonnegative_integer(p_value->'max_answer_bytes')
    ) then
    raise sqlstate 'PT400' using message = 'invalid_task_stage_input';
  end if;

  begin
    v_part := jsonb_populate_record(null::private.task_stage_input, p_value);
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise sqlstate 'PT400' using message = 'invalid_task_stage_input';
  end;
  v_part.scoring_mode := coalesce(v_part.scoring_mode, 'automatic');
  v_part.allow_generated_answer_reuse := coalesce(v_part.allow_generated_answer_reuse, false);
  if not private.valid_task_stage_contract(v_part.stage_type, v_part.weight,
    v_part.normalizer, v_part.verifier_kind, v_part.max_answer_bytes, v_part.scoring_mode)
    or (v_part.allow_generated_answer_reuse and (
      v_part.stage_type <> 'generated_answer'
      or v_part.scoring_mode <> 'automatic'
      or v_part.verifier_kind is distinct from 'generated'))
    or (v_part.scoring_mode = 'automatic' and v_part.verifier_kind = 'shared'
      and (v_part.shared_answer is null or v_part.pepper_id is null))
    or ((v_part.scoring_mode <> 'automatic' or v_part.verifier_kind is distinct from 'shared')
      and (v_part.shared_answer is not null or v_part.pepper_id is not null)) then
    raise sqlstate 'PT400' using message = 'invalid_task_stage_input';
  end if;
  return v_part;
end
$function$;

create function private.task_progress_status(
  p_required_total integer, p_required_completed integer, p_has_activity boolean
)
returns private.task_progress_status
language sql immutable set search_path = ''
as $function$
  select case
    when p_required_total > 0 and p_required_completed = p_required_total then 'completed'
    when p_has_activity then 'in_progress'
    else 'not_started'
  end::private.task_progress_status;
$function$;
