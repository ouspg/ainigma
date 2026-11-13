-- Grant assertions: the exact grantees among every audited role

-- Every role that is not a trusted platform role or a PostgreSQL built-in.
create function t.audited_roles()
returns setof regrole language sql stable set search_path = ''
as $function$
  select role_row.oid::regrole
  from pg_catalog.pg_roles as role_row
  where not role_row.rolsuper
    and role_row.rolname not like 'pg\_%' escape '\'
    and role_row.oid not in (select platform.role_name from t.platform_roles as platform);
$function$;

create function t.sorted(p_values text[])
returns text[] language sql immutable set search_path = ''
as $function$
  -- An explicit collation: when this function is inlined the argument's own
  -- collation would otherwise decide the order.
  select coalesce(pg_catalog.array_agg(distinct item collate "C" order by item collate "C"), '{}')
  from pg_catalog.unnest(p_values) as item;
$function$;

-- Each routine is executable by exactly `p_roles`; '{}' means by nobody.
create function t.executable_only_by(
  p_roles regrole[], p_description text, variadic p_routines regprocedure[]
)
returns text language sql stable set search_path = ''
as $function$
  select t.differences(
    case when p_roles is null or pg_catalog.array_position(p_routines, null) is not null
      then array['incomplete assertion'] else coalesce((
      select pg_catalog.array_agg(
        routine.id::text || ' is executable by ' || grantees.actual::text
        order by routine.id::text
      )
      from pg_catalog.unnest(p_routines) as routine(id)
      cross join lateral (
        select t.sorted(pg_catalog.array_agg(audited.role_name::text)) as actual
        from t.audited_roles() as audited(role_name)
        where pg_catalog.has_function_privilege(audited.role_name::oid, routine.id::oid, 'EXECUTE')
      ) as grantees
      where grantees.actual <> t.sorted(p_roles::text[])
    ), '{}') end,
    p_description
  );
$function$;

-- 'role:PRIVILEGE' for every audited role holding a privilege on the table,
-- whether granted on the table or on any of its columns.
create function t.table_grants(p_table regclass)
returns text[] language sql stable set search_path = ''
as $function$
  select t.sorted(pg_catalog.array_agg(audited.role_name::text || ':' || privilege.name))
  from t.audited_roles() as audited(role_name)
  cross join (values
    ('SELECT', true), ('INSERT', true), ('UPDATE', true), ('REFERENCES', true),
    ('DELETE', false), ('TRUNCATE', false), ('TRIGGER', false)
  ) as privilege(name, per_column)
  where pg_catalog.has_table_privilege(audited.role_name::oid, p_table::oid, privilege.name)
    or (privilege.per_column
      and pg_catalog.has_any_column_privilege(audited.role_name::oid, p_table::oid, privilege.name));
$function$;

-- Each table grants exactly `p_grants` ('role:PRIVILEGE'); '{}' means nothing.
create function t.tables_grant_only(
  p_grants text[], p_description text, variadic p_tables regclass[]
)
returns text language sql stable set search_path = ''
as $function$
  select t.differences(
    case when p_grants is null or pg_catalog.array_position(p_tables, null) is not null
      then array['incomplete assertion'] else coalesce((
      select pg_catalog.array_agg(
        relation.id::text || ' grants ' || t.table_grants(relation.id)::text
        order by relation.id::text
      )
      from pg_catalog.unnest(p_tables) as relation(id)
      where t.table_grants(relation.id) <> t.sorted(p_grants)
    ), '{}') end,
    p_description
  );
$function$;

-- No audited role holds any privilege on these tables.
create function t.tables_sealed(p_description text, variadic p_tables regclass[])
returns text language sql stable set search_path = ''
as $function$
  select t.tables_grant_only('{}', p_description, variadic p_tables);
$function$;

-- The role can SELECT exactly these columns of the table. Works for any role,
-- including trusted platform roles that the audits skip.
create function t.readable_columns(
  p_role regrole, p_table regclass, p_columns text[], p_description text
)
returns text language sql stable set search_path = ''
as $function$
  select t.differences(
    case when p_role is null or p_table is null or p_columns is null
      then array['incomplete assertion']
    when readable.actual <> t.sorted(p_columns)
      then array[p_role::text || ' reads ' || readable.actual::text || ' of ' || p_table::text]
    else '{}' end,
    p_description
  )
  from (
    select t.sorted(pg_catalog.array_agg(attribute.attname::text)) as actual
    from pg_catalog.pg_attribute as attribute
    where attribute.attrelid = p_table and attribute.attnum > 0 and not attribute.attisdropped
      and pg_catalog.has_column_privilege(p_role::oid, p_table::oid, attribute.attnum, 'SELECT')
  ) as readable;
$function$;

-- Schemas outside PostgreSQL's own and this toolkit that hold USAGE for
-- exactly `p_roles` among the audited roles.
create function t.schemas_used_only_by(
  p_roles regrole[], p_description text, variadic p_schemas regnamespace[]
)
returns text language sql stable set search_path = ''
as $function$
  select t.differences(
    case when p_roles is null or pg_catalog.array_position(p_schemas, null) is not null
      then array['incomplete assertion'] else coalesce((
      select pg_catalog.array_agg(
        namespace.id::text || ' is usable by ' || users.actual::text order by namespace.id::text
      )
      from pg_catalog.unnest(p_schemas) as namespace(id)
      cross join lateral (
        select t.sorted(pg_catalog.array_agg(audited.role_name::text)) as actual
        from t.audited_roles() as audited(role_name)
        where pg_catalog.has_schema_privilege(audited.role_name::oid, namespace.id::oid, 'USAGE')
      ) as users
      where users.actual <> t.sorted(p_roles::text[])
    ), '{}') end,
    p_description
  );
$function$;

-- Exactly `p_roles`, among the audited roles, hold any privilege on an
-- application routine or table. Their profiles are stated with t.role_can_only.
create function t.application_privileges_held_only_by(p_roles regrole[], p_description text)
returns text language sql stable set search_path = ''
as $function$
  select t.differences(
    case when p_roles is null then array['incomplete assertion']
      when holders.actual <> t.sorted(p_roles::text[]) then array['held by ' || holders.actual::text]
      else '{}' end,
    p_description
  )
  from (
    select t.sorted(pg_catalog.array_agg(audited.role_name::text)) as actual
    from t.audited_roles() as audited(role_name)
    where exists (
      select 1 from pg_catalog.pg_proc as routine
      where routine.pronamespace in (select app.schema_name from t.application_schemas as app)
        and pg_catalog.has_function_privilege(audited.role_name::oid, routine.oid, 'EXECUTE')
    ) or exists (
      select 1 from pg_catalog.pg_class as relation
      where relation.relnamespace in (select app.schema_name from t.application_schemas as app)
        and relation.relkind in ('r', 'p', 'v', 'm', 'f')
        and pg_catalog.has_any_column_privilege(
          audited.role_name::oid, relation.oid, 'SELECT, INSERT, UPDATE, REFERENCES'
        )
    ) or exists (
      select 1 from pg_catalog.pg_class as relation
      where relation.relnamespace in (select app.schema_name from t.application_schemas as app)
        and relation.relkind in ('r', 'p', 'v', 'm', 'f')
        and pg_catalog.has_table_privilege(
          audited.role_name::oid, relation.oid, 'DELETE, TRUNCATE, TRIGGER'
        )
    )
  ) as holders;
$function$;

-- A capability role's complete profile, as four results. Anything the role
-- holds beyond the listed capabilities fails, as does anything listed but
-- missing:
--   p_schemas   'schema:USAGE' / 'schema:CREATE' outside PostgreSQL's own schemas
--   p_executes  application routines it may execute
--   p_reads     'schema.table.column' it may SELECT in application tables
--   p_writes    'schema.table:PRIVILEGE' for every other table privilege
create function t.role_can_only(
  p_role regrole, p_schemas text[], p_executes regprocedure[], p_reads text[], p_writes text[]
)
returns setof text language plpgsql stable set search_path = ''
as $function$
declare
  v_actual text[];
  v_expected text[];
begin
  if p_role is null or p_schemas is null or p_executes is null or p_reads is null
    or p_writes is null or pg_catalog.array_position(p_executes, null) is not null
    or p_role not in (select audited.role_name from t.audited_roles() as audited(role_name))
  then
    raise invalid_parameter_value using message = 'invalid_role_profile';
  end if;

  select t.sorted(pg_catalog.array_agg(namespace.nspname || ':' || privilege.name)) into v_actual
  from pg_catalog.pg_namespace as namespace
  cross join (values ('USAGE'), ('CREATE')) as privilege(name)
  where namespace.nspname not in ('pg_catalog', 'information_schema', 't')
    and namespace.nspname not like 'pg\_%' escape '\'
    and pg_catalog.has_schema_privilege(p_role::oid, namespace.oid, privilege.name);
  v_expected := t.sorted(p_schemas);
  return query select t.differences(
    case when v_actual = v_expected then '{}'
      else array['holds ' || v_actual::text, 'expected ' || v_expected::text] end,
    p_role::text || ' holds exactly its schema privileges'
  );

  select t.sorted(pg_catalog.array_agg(routine.oid::regprocedure::text)) into v_actual
  from pg_catalog.pg_proc as routine
  where routine.pronamespace in (select app.schema_name from t.application_schemas as app)
    and pg_catalog.has_function_privilege(p_role::oid, routine.oid, 'EXECUTE');
  v_expected := t.sorted(p_executes::text[]);
  return query select t.differences(
    array(
      select 'unexpected ' || item from pg_catalog.unnest(v_actual) as item
      where item <> all (v_expected)
      union all
      select 'missing ' || item from pg_catalog.unnest(v_expected) as item
      where item <> all (v_actual)
    ),
    p_role::text || ' executes exactly its application routines'
  );

  select t.sorted(pg_catalog.array_agg(
    relation.oid::regclass::text || '.' || attribute.attname
  )) into v_actual
  from pg_catalog.pg_class as relation
  join pg_catalog.pg_attribute as attribute
    on attribute.attrelid = relation.oid and attribute.attnum > 0 and not attribute.attisdropped
  where relation.relnamespace in (select app.schema_name from t.application_schemas as app)
    and relation.relkind in ('r', 'p', 'v', 'm', 'f')
    and pg_catalog.has_column_privilege(p_role::oid, relation.oid, attribute.attnum, 'SELECT');
  v_expected := t.sorted(p_reads);
  return query select t.differences(
    array(
      select 'unexpected ' || item from pg_catalog.unnest(v_actual) as item
      where item <> all (v_expected)
      union all
      select 'missing ' || item from pg_catalog.unnest(v_expected) as item
      where item <> all (v_actual)
    ),
    p_role::text || ' reads exactly its application columns'
  );

  select t.sorted(pg_catalog.array_agg(relation.oid::regclass::text || ':' || privilege.name))
  into v_actual
  from pg_catalog.pg_class as relation
  cross join (values
    ('INSERT', true), ('UPDATE', true), ('REFERENCES', true),
    ('DELETE', false), ('TRUNCATE', false), ('TRIGGER', false)
  ) as privilege(name, per_column)
  where relation.relnamespace in (select app.schema_name from t.application_schemas as app)
    and relation.relkind in ('r', 'p', 'v', 'm', 'f')
    and (pg_catalog.has_table_privilege(p_role::oid, relation.oid, privilege.name)
      or (privilege.per_column
        and pg_catalog.has_any_column_privilege(p_role::oid, relation.oid, privilege.name)));
  v_expected := t.sorted(p_writes);
  return query select t.differences(
    case when v_actual = v_expected then '{}'
      else array['holds ' || v_actual::text, 'expected ' || v_expected::text] end,
    p_role::text || ' holds exactly its table write privileges'
  );
end;
$function$;
