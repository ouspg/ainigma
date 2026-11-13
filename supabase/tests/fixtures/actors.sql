-- Actors: run one statement as someone, then return to the test owner

-- RESET ROLE alone would leave the transaction-local JWT settings behind.
create function t.reset()
returns void language plpgsql security invoker set search_path = ''
as $function$
begin
  perform pg_catalog.set_config('request.jwt.claim.sub', null, true);
  perform pg_catalog.set_config('request.jwt.claims', null, true);
  perform pg_catalog.set_config('role', 'none', true);
end;
$function$;

-- Defines a caller that presents a signed token for `p_role` carrying
-- `p_claims`, such as a worker identity. It joins every boundary assertion.
create function t.new_actor(p_key text, p_role regrole, p_claims jsonb)
returns void language sql security invoker set search_path = ''
as $function$
  insert into t.claim_actors (key, role_name, claims) values (p_key, p_role, p_claims);
$function$;

create function t.become(p_actor text)
returns void language plpgsql security invoker set search_path = ''
as $function$
declare
  v_kind text;
  v_subject uuid;
  v_role text := p_actor;
  v_claims jsonb;
begin
  select actor.kind into strict v_kind from t.actors as actor where actor.key = p_actor;
  perform t.reset();
  if v_kind in ('persona', 'malformed') then
    v_role := 'authenticated';
    if v_kind = 'persona' then
      v_subject := t.user_id(p_actor);
    elsif p_actor = 'unprovisioned_user' then
      v_subject := t.id(p_actor);
    end if;
    -- A persona must exist and the unprovisioned user must not; a fixture typo
    -- then fails here instead of silently exercising another denial path.
    if (v_kind = 'persona') is distinct from
      exists (select 1 from auth.users as auth_user where auth_user.id = v_subject)
    then
      raise invalid_parameter_value using message = 'test_actor_identity_mismatch';
    end if;
    perform pg_catalog.set_config('request.jwt.claim.sub', v_subject::text, true);
    perform pg_catalog.set_config(
      'request.jwt.claims',
      pg_catalog.jsonb_strip_nulls(
        pg_catalog.jsonb_build_object('sub', v_subject::text, 'role', v_role)
      )::text,
      true
    );
  else
    if v_kind = 'claims' then
      select claim_actor.role_name::text, claim_actor.claims into strict v_role, v_claims
      from t.claim_actors as claim_actor where claim_actor.key = p_actor;
    elsif v_kind = 'api_role' then
      v_claims := '{}';
    end if;
    if not pg_catalog.pg_has_role(current_user, v_role, 'SET') then
      -- Membership only to assume the role; it confers nothing by inheritance.
      execute pg_catalog.format(
        'grant %I to %I with inherit false, set true', v_role, current_user
      );
    end if;
    if v_claims is not null then
      perform pg_catalog.set_config(
        'request.jwt.claims',
        (v_claims || pg_catalog.jsonb_build_object('role', v_role))::text, true
      );
    end if;
  end if;
  -- Change role last so a failure leaves the caller's context unchanged.
  perform pg_catalog.set_config('role', v_role, true);
end;
$function$;

create type t.outcome as (sqlstate text, message text, result jsonb);

-- Runs one statement as the actor and keeps its effects. `result` holds the
-- rows of a query as a JSON array, and is NULL for other statements.
create function t.run(p_actor text, p_sql text)
returns t.outcome language plpgsql security invoker set search_path = ''
as $function$
declare
  v_outcome t.outcome;
  v_sql text := pg_catalog.regexp_replace(p_sql, ';\s*$', '');
  v_row record;
begin
  perform t.become(p_actor);
  begin
    -- Row-returning statements, including writes with RETURNING and
    -- data-modifying WITH, report their rows.
    if v_sql ~* '^\s*(select|values|table|with)\M' or v_sql ~* '\mreturning\M' then
      v_outcome.result := '[]';
      for v_row in execute v_sql loop
        v_outcome.result := v_outcome.result || pg_catalog.jsonb_build_array(pg_catalog.to_jsonb(v_row));
      end loop;
    else
      execute v_sql;
    end if;
  exception when others then
    get stacked diagnostics
      v_outcome.sqlstate = returned_sqlstate, v_outcome.message = message_text;
  end;
  perform t.reset();
  return v_outcome;
end;
$function$;

-- As t.run, but the statement's effects are always rolled back.
create function t.probe(p_actor text, p_sql text)
returns t.outcome language plpgsql security invoker set search_path = ''
as $function$
declare
  v_outcome t.outcome;
begin
  begin
    v_outcome := t.run(p_actor, p_sql);
    raise exception using errcode = 'TPRBE';
  exception when sqlstate 'TPRBE' then
    null;
  end;
  return v_outcome;
end;
$function$;

create function t.describe(p_outcome t.outcome)
returns text language sql immutable set search_path = ''
as $function$
  select case
    when p_outcome.sqlstate is not null then p_outcome.sqlstate || ' ' || p_outcome.message
    when p_outcome.result is null then 'succeeded'
    else 'returned ' || pg_catalog.left(p_outcome.result::text, 200)
  end;
$function$;

-- A setup step that must succeed: runs the statement and raises if it fails.
create function t.act(p_actor text, p_sql text)
returns void language plpgsql security invoker set search_path = ''
as $function$
declare
  v_outcome t.outcome := t.run(p_actor, p_sql);
begin
  if v_outcome.sqlstate is not null then
    raise exception 'setup step failed for %: %', p_actor, t.describe(v_outcome);
  end if;
end;
$function$;

-- The single value of a one-row, one-column query, as text; NULL stays NULL.
create function t.value(p_actor text, p_sql text)
returns text language plpgsql security invoker set search_path = ''
as $function$
declare
  v_outcome t.outcome := t.run(p_actor, p_sql);
  v_value text;
begin
  if v_outcome.sqlstate is not null
    or pg_catalog.jsonb_array_length(v_outcome.result) is distinct from 1
  then
    raise exception 'expected one row from %, got: %', p_actor, t.describe(v_outcome);
  end if;
  select entry.value #>> '{}' into strict v_value
  from pg_catalog.jsonb_each(v_outcome.result -> 0) as entry;
  return v_value;
end;
$function$;

-- The rows of a query as JSON objects, for remembering several values at once.
create function t.rows(p_actor text, p_sql text)
returns setof jsonb language plpgsql security invoker set search_path = ''
as $function$
declare
  v_outcome t.outcome := t.run(p_actor, p_sql);
begin
  if v_outcome.sqlstate is not null or v_outcome.result is null then
    raise exception 'expected rows from %, got: %', p_actor, t.describe(v_outcome);
  end if;
  return query select row_value from pg_catalog.jsonb_array_elements(v_outcome.result) as row_value;
end;
$function$;
