-- Scenario assertions: each is exactly one pgTAP result

-- One pgTAP result: the verdict and, when it fails, why.
create function t.result(p_passed boolean, p_description text, p_detail text)
returns text language plpgsql set search_path = extensions
as $function$
begin
  if p_passed is null or p_description is null then
    raise invalid_parameter_value using message = 'incomplete_assertion';
  end if;
  if p_passed then
    return extensions.ok(true, p_description);
  end if;
  return extensions.ok(false, p_description) || E'\n' || extensions.diag(p_detail);
end;
$function$;

-- Pass when no difference is reported; otherwise list them.
create function t.differences(p_differences text[], p_description text)
returns text language sql set search_path = ''
as $function$
  select t.result(
    pg_catalog.cardinality(p_differences) = 0, p_description,
    pg_catalog.array_to_string(p_differences, E'\n')
  );
$function$;

-- The one-row, one-column query returns `p_expected`. Values are compared as
-- JSON, so the SQL type of the expectation does not have to match exactly.
create function t.is_json(p_actor text, p_sql text, p_expected jsonb, p_description text)
returns text language plpgsql security invoker set search_path = ''
as $function$
declare
  v_outcome t.outcome := t.run(p_actor, p_sql);
  v_actual jsonb;
  v_columns integer;
begin
  if v_outcome.sqlstate is null and pg_catalog.jsonb_array_length(v_outcome.result) = 1 then
    select pg_catalog.count(*), pg_catalog.min(entry.value::text)::jsonb
    into v_columns, v_actual
    from pg_catalog.jsonb_each(v_outcome.result -> 0) as entry;
  end if;
  return t.result(
    v_columns is not distinct from 1
      and v_actual is not distinct from coalesce(p_expected, 'null'::jsonb),
    p_description,
    p_actor || ' ' || t.describe(v_outcome) || ', expected '
      || coalesce(p_expected, 'null'::jsonb)::text
  );
end;
$function$;

create function t.is(p_actor text, p_sql text, p_expected text, p_description text)
returns text language sql security invoker set search_path = ''
as $function$
  select t.is_json(p_actor, p_sql, pg_catalog.to_jsonb(p_expected), p_description);
$function$;

create function t.is(p_actor text, p_sql text, p_expected anyelement, p_description text)
returns text language sql security invoker set search_path = ''
as $function$
  select t.is_json(p_actor, p_sql, pg_catalog.to_jsonb(p_expected), p_description);
$function$;

-- The query returns exactly `p_expected`: one row for a JSON object, or the
-- listed rows in order for a JSON array.
create function t.returns(p_actor text, p_sql text, p_expected jsonb, p_description text)
returns text language plpgsql security invoker set search_path = ''
as $function$
declare
  v_outcome t.outcome := t.run(p_actor, p_sql);
  v_expected jsonb := case
    when pg_catalog.jsonb_typeof(p_expected) = 'array' then p_expected
    else pg_catalog.jsonb_build_array(p_expected)
  end;
begin
  return t.result(
    v_expected is not null and v_outcome.sqlstate is null
      and v_outcome.result is not distinct from v_expected,
    p_description,
    p_actor || ' ' || t.describe(v_outcome) || ', expected ' || coalesce(v_expected::text, 'nothing')
  );
end;
$function$;

create function t.lives(p_actor text, p_sql text, p_description text)
returns text language plpgsql security invoker set search_path = ''
as $function$
declare
  v_outcome t.outcome := t.run(p_actor, p_sql);
begin
  return t.result(
    v_outcome.sqlstate is null, p_description, p_actor || ' ' || t.describe(v_outcome)
  );
end;
$function$;

-- The statement fails with exactly this SQLSTATE and, unless NULL, message.
create function t.denied(
  p_actor text, p_sql text, p_sqlstate text, p_message text, p_description text
)
returns text language plpgsql security invoker set search_path = ''
as $function$
declare
  v_outcome t.outcome := t.run(p_actor, p_sql);
begin
  return t.result(
    coalesce(
      v_outcome.sqlstate = p_sqlstate and (p_message is null or v_outcome.message = p_message),
      false
    ),
    p_description,
    p_actor || ' ' || t.describe(v_outcome) || ', expected '
      || coalesce(p_sqlstate, 'a SQLSTATE') || coalesce(' ' || p_message, '')
  );
end;
$function$;

-- Tenant isolation. The statement is run as every person; each row it returns
-- must name something that person owns. `p_owner_sql` gets the row's
-- `p_column` value as $1 and the person's profile id as $2, and returns a row
-- when the person owns it. A check that sees no rows at all fails, because it
-- would prove nothing.
create function t.only_own(p_sql text, p_column text, p_owner_sql text, p_description text)
returns text language plpgsql security invoker set search_path = ''
as $function$
declare
  v_person text;
  v_outcome t.outcome;
  v_value text;
  v_owned boolean;
  v_seen integer := 0;
  v_violations text[] := '{}';
begin
  if p_sql is null or p_column is null or p_owner_sql is null or p_description is null then
    raise invalid_parameter_value using message = 'invalid_isolation_assertion';
  end if;
  for v_person in select actor.key from t.actors as actor where actor.kind = 'persona' order by actor.key loop
    v_outcome := t.probe(v_person, p_sql);
    continue when v_outcome.sqlstate is not null or v_outcome.result is null;
    for v_value in
      select row_value ->> p_column from pg_catalog.jsonb_array_elements(v_outcome.result) as row_value
    loop
      v_seen := v_seen + 1;
      execute pg_catalog.format('select exists (%s)', p_owner_sql) into v_owned using v_value, t.profile(v_person);
      if not v_owned then
        v_violations := v_violations || pg_catalog.format('%s received %s = %s', v_person, p_column, v_value);
      end if;
    end loop;
  end loop;
  if v_seen = 0 then
    v_violations := v_violations || 'no person received any row, so isolation was not exercised'::text;
  end if;
  return t.differences(v_violations, p_description);
end;
$function$;

-- Row-visibility boundary for row-level security. The statement is tried as
-- every actor with its effects rolled back. Actors in `p_allow` must get at
-- least one row; every other actor must get none or be refused with its
-- kind's denial or 42501, so a policy that leaks a single row to anyone else
-- fails, and a statement that breaks for another reason cannot pass as a
-- refusal. A write is tested by returning its affected rows.
create function t.visible_only(p_sql text, p_allow text[], p_description text)
returns text language plpgsql security invoker set search_path = ''
as $function$
declare
  v_actor record;
  v_outcome t.outcome;
  v_rows integer;
  v_violations text[] := '{}';
begin
  if p_allow is null or pg_catalog.array_position(p_allow, null) is not null or p_description is null
    or exists (
      select 1 from pg_catalog.unnest(p_allow) as allowed(key)
      where allowed.key not in (
        select actor.key from t.actors as actor where actor.kind <> 'platform_role'
      )
    )
  then
    raise invalid_parameter_value using message = 'invalid_visibility_assertion';
  end if;
  for v_actor in
    select actor.key, array[actor.denied_with, '42501'] as denied
    from t.actors as actor where actor.kind <> 'platform_role' order by actor.key
  loop
    v_outcome := t.probe(v_actor.key, p_sql);
    v_rows := coalesce(pg_catalog.jsonb_array_length(v_outcome.result), 0);
    if v_actor.key = any (p_allow) then
      if v_outcome.sqlstate is not null or v_rows = 0 then
        v_violations := v_violations || (v_actor.key || ' must see rows but ' || t.describe(v_outcome));
      end if;
    elsif coalesce(not v_outcome.sqlstate = any (v_actor.denied), v_rows > 0) then
      v_violations := v_violations || (v_actor.key || ' must see nothing or be refused with '
        || pg_catalog.array_to_string(v_actor.denied, '/') || ' but ' || t.describe(v_outcome));
    end if;
  end loop;
  return t.differences(v_violations, p_description);
end;
$function$;

-- Exactly `p_expected` rows of the table have the column values in `p_match`,
-- read as the test owner. Matching is JSON equality per named column, so the
-- SQL types need not be spelled out. An empty match, or a column the table
-- does not have, raises: a typo cannot pass by counting zero rows.
create function t.row_count(p_table regclass, p_match jsonb, p_expected integer, p_description text)
returns text language plpgsql security invoker set search_path = ''
as $function$
declare
  v_unknown text;
  v_count integer;
  v_found jsonb;
begin
  if p_table is null or p_expected is null or p_description is null
    or pg_catalog.jsonb_typeof(p_match) is distinct from 'object' or p_match = '{}'::jsonb
  then
    raise invalid_parameter_value using message = 'invalid_row_count_assertion';
  end if;
  select pg_catalog.string_agg(column_name, ', ') into v_unknown
  from pg_catalog.jsonb_object_keys(p_match) as named(column_name)
  where not exists (
    select 1 from pg_catalog.pg_attribute as attribute
    where attribute.attrelid = p_table and attribute.attname = named.column_name
      and attribute.attnum > 0 and not attribute.attisdropped
  );
  if v_unknown is not null then
    raise undefined_column using message = pg_catalog.format('%s has no column %s', p_table, v_unknown);
  end if;
  execute pg_catalog.format(
    'select pg_catalog.count(*)::integer, pg_catalog.jsonb_agg(pg_catalog.to_jsonb(row_value))'
    ' from %s as row_value where pg_catalog.to_jsonb(row_value) @> $1', p_table
  ) into v_count, v_found using p_match;
  return t.result(
    v_count = p_expected, p_description,
    pg_catalog.format('%s rows of %s match %s, expected %s: %s',
      v_count, p_table, p_match, p_expected, pg_catalog.left(coalesce(v_found::text, '[]'), 400))
  );
end;
$function$;

-- Deny-by-default boundary. The statement is tried as every actor in the
-- world with its effects rolled back. Actors in `p_allow` must succeed; every
-- other actor must be refused with the SQLSTATE the world assigns to its kind,
-- or with 42501 when the role itself holds no grant.
-- `p_person_denied` replaces that expectation for people only, for an API
-- that refuses a known person differently; listing 'empty' in it accepts a
-- query that returns no rows as their denial, and then an allowed actor must
-- get at least one row. In `p_allow`, '@people' stands for every person.
create function t.only(
  p_sql text, p_allow text[], p_description text, p_person_denied text[] default null
)
returns text language plpgsql security invoker set search_path = ''
as $function$
declare
  v_actor record;
  v_outcome t.outcome;
  v_empty_denies boolean := coalesce('empty' = any (p_person_denied), false);
  v_allow text[] := pg_catalog.array_remove(p_allow, '@people') || case
    when '@people' = any (p_allow)
      then array(select actor.key from t.actors as actor where actor.kind = 'persona')
    else '{}' end;
  v_violations text[] := '{}';
begin
  if p_allow is null or pg_catalog.array_position(p_allow, null) is not null
    or pg_catalog.cardinality(p_person_denied) = 0
    or pg_catalog.array_position(p_person_denied, null) is not null or p_description is null
    or exists (
      select 1 from pg_catalog.unnest(v_allow) as allowed(key)
      where allowed.key not in (
        select actor.key from t.actors as actor where actor.kind <> 'platform_role'
      )
    )
  then
    raise invalid_parameter_value using message = 'invalid_boundary_assertion';
  end if;
  for v_actor in
    select actor.key, actor.kind = 'persona' and v_empty_denies as empty_denies, case
        when actor.kind = 'persona' and p_person_denied is not null then p_person_denied
        else array[actor.denied_with]
      end || '42501'::text as denied
    from t.actors as actor
    where actor.kind <> 'platform_role' order by actor.key
  loop
    v_outcome := t.probe(v_actor.key, p_sql);
    if v_actor.key = any (v_allow) then
      if v_outcome.sqlstate is not null or (v_empty_denies and v_outcome.result = '[]'::jsonb) then
        v_violations := v_violations
          || (v_actor.key || ' must be allowed but ' || t.describe(v_outcome));
      end if;
    elsif not coalesce(
      v_outcome.sqlstate = any (v_actor.denied)
        or (v_actor.empty_denies and v_outcome.result = '[]'::jsonb),
      false
    ) then
      v_violations := v_violations || (
        v_actor.key || ' must be refused with ' || pg_catalog.array_to_string(v_actor.denied, '/')
        || ' but ' || t.describe(v_outcome)
      );
    end if;
  end loop;
  return t.differences(v_violations, p_description);
end;
$function$;
