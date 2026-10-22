-- Transaction-local predicates. Expectations and pgTAP messages stay in tests.
create function pg_temp.test_rls_enabled(p_table regclass)
returns boolean language sql stable security invoker set search_path = ''
as $function$
  select relrowsecurity from pg_catalog.pg_class where oid = p_table;
$function$;

create function pg_temp.test_rls_forced(p_table regclass)
returns boolean language sql stable security invoker set search_path = ''
as $function$
  select relforcerowsecurity from pg_catalog.pg_class where oid = p_table;
$function$;

-- These are table-level checks; column grants are tested separately.
create function pg_temp.test_table_privileges_absent(
  p_role regrole, p_tables regclass[], p_privilege text
)
returns boolean language sql stable security invoker set search_path = ''
as $function$
  select coalesce(
    p_role is not null and p_privilege is not null
    and cardinality(p_tables) > 0 and array_position(p_tables, null) is null
    and not exists (
      select 1 from unnest(p_tables) as relation(id)
      where pg_catalog.has_table_privilege(p_role::oid, relation.id, p_privilege)
    ), false
  );
$function$;

-- Each case explicitly states the expected effective EXECUTE grant. Typed
-- references reject misspelled roles/signatures; incomplete cases fail closed.
create type pg_temp.test_rpc_grant as (
  role_name regrole, routine regprocedure, allowed boolean
);
create function pg_temp.test_rpc_grants(variadic p_expected pg_temp.test_rpc_grant[])
returns boolean language sql stable security invoker set search_path = ''
as $function$
  select coalesce(bool_and(
    expected.role_name is not null and expected.routine is not null
    and expected.allowed is not null
    and pg_catalog.has_function_privilege(expected.role_name::oid, expected.routine, 'EXECUTE')
      = expected.allowed
  ), false)
  from unnest(p_expected) as expected;
$function$;
