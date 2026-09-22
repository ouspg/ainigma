begin;

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance,
  ainigma_artifact_builder, ainigma_instance_worker;
grant ainigma_function_owner, ainigma_maintenance to postgres;

select extensions.plan(15);

select extensions.has_table('private', 'assignment_instance_capacity', 'instance capacity configuration exists');
select extensions.has_table('private', 'assignment_instances', 'instance event state exists');
select extensions.has_table('private', 'assignment_instance_control_operations', 'instance cleanup events are durable');
select extensions.ok(
  (select relrowsecurity and relforcerowsecurity from pg_class
   where oid = 'private.assignment_instances'::regclass)
  and (select relrowsecurity and relforcerowsecurity from pg_class
       where oid = 'private.assignment_instance_capacity'::regclass)
  and (select relrowsecurity and relforcerowsecurity from pg_class
       where oid = 'private.assignment_instance_control_operations'::regclass),
  'instance event tables have forced RLS'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_instances', 'SELECT')
    and not has_table_privilege('service_role', 'private.assignment_instances', 'SELECT')
    and not has_table_privilege('ainigma_instance_worker', 'private.assignment_instances', 'UPDATE')
    and not has_table_privilege('authenticated', 'private.assignment_instance_control_operations', 'SELECT')
    and not has_table_privilege('ainigma_instance_worker', 'private.assignment_instance_control_operations', 'UPDATE'),
  'workers and callers have no direct instance-state or control-table authority'
);
select extensions.ok(
  has_function_privilege('ainigma_instance_worker',
    'private.complete_assignment_instance_provision(uuid,uuid,uuid,uuid,text,text,text,integer)', 'EXECUTE')
    and has_function_privilege('ainigma_instance_worker',
      'private.claim_assignment_instance_cleanup(uuid,uuid,integer)', 'EXECUTE')
    and has_function_privilege('ainigma_instance_worker',
      'private.complete_assignment_instance_cleanup(uuid,uuid,uuid,uuid)', 'EXECUTE'),
  'instance workers receive only fenced provision and cleanup outcome RPCs'
);
select extensions.ok(
  has_function_privilege('ainigma_maintenance',
    'private.configure_assignment_instance_capacity(integer,integer,integer,integer,integer)', 'EXECUTE')
    and not has_function_privilege('ainigma_instance_worker',
      'private.configure_assignment_instance_capacity(integer,integer,integer,integer,integer)', 'EXECUTE'),
  'only maintenance configures capacity'
);
select extensions.ok(
  to_regprocedure('private.heartbeat_assignment_instance_instance(uuid,uuid,uuid,text)') is null
    and to_regprocedure('private.reconcile_assignment_instances(integer)') is null
    and to_regprocedure('private.reconcile_assignment_generation_work(integer)') is null,
  'health and reconciliation RPCs are absent'
);
select extensions.ok(
  not exists (
    select 1 from cron.job
    where jobname in ('reconcile-assignment-instance-instances', 'reconcile-assignment-generation-work')
  ),
  'no instance reconciliation cron jobs are installed'
);
select extensions.ok(
  enum_range(null::private.assignment_instance_state)::text
    = '{provisioning,ready,cleanup_pending,stopped}',
  'instance state describes events, not desired or observed health'
);
select extensions.ok(
  pg_get_function_result('public.get_my_assignment_instance(uuid)'::regprocedure) !~* 'provider_instance_ref|lease_token'
    and pg_get_function_result('public.list_my_assignment_instances(text,text)'::regprocedure) !~* 'provider_instance_ref|lease_token'
    and pg_get_function_result('public.get_my_assignment_instance(uuid)'::regprocedure) ~* 'connection_protocol',
  'learner APIs expose only non-secret connection descriptors'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.get_my_assignment_instance(uuid)', 'EXECUTE')
    and has_function_privilege('authenticated', 'public.list_my_assignment_instances(text,text)', 'EXECUTE')
    and has_function_privilege('authenticated', 'public.request_assignment_instance_stop(uuid,text)', 'EXECUTE')
    and has_function_privilege('authenticated', 'public.request_assignment_instance_restart(uuid,text)', 'EXECUTE')
    and not has_function_privilege('anon', 'public.request_assignment_instance_stop(uuid,text)', 'EXECUTE')
    and not has_function_privilege('service_role', 'public.request_assignment_instance_restart(uuid,text)', 'EXECUTE'),
  'only authenticated learners receive the public instance control API'
);
select extensions.ok(
  (select prosecdef and proconfig @> array['search_path=""']::text[]
   from pg_proc where oid = 'public.request_assignment_instance_stop(uuid,text)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=""']::text[]
       from pg_proc where oid = 'public.request_assignment_instance_restart(uuid,text)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=""']::text[]
       from pg_proc where oid = 'private.complete_assignment_instance_cleanup(uuid,uuid,uuid,uuid)'::regprocedure),
  'public control and cleanup RPCs are security-definer functions with an empty search path'
);
set local role ainigma_maintenance;
select extensions.lives_ok(
  $$select private.configure_assignment_instance_capacity(20, 2, 120, 2700, 7200)$$,
  'maintenance can set event-worker capacity'
);
select extensions.throws_ok(
  $$select private.configure_assignment_instance_capacity(20, 2, 29, 2700, 7200)$$,
  'PT400', 'invalid_instance_capacity_configuration',
  'provision timeout remains bounded'
);
reset role;

select * from extensions.finish();
rollback;
