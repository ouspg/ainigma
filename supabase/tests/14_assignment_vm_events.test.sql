begin;

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance,
  ainigma_artifact_builder, ainigma_vm_worker;
grant ainigma_function_owner, ainigma_maintenance to postgres;

select extensions.plan(13);

select extensions.has_table('private', 'assignment_vm_capacity', 'VM capacity configuration exists');
select extensions.has_table('private', 'assignment_vm_instances', 'VM event state exists');
select extensions.has_table('private', 'assignment_vm_control_operations', 'VM cleanup events are durable');
select extensions.ok(
  (select relrowsecurity and relforcerowsecurity from pg_class
   where oid = 'private.assignment_vm_instances'::regclass),
  'VM event state has forced RLS'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_vm_instances', 'SELECT')
    and not has_table_privilege('ainigma_vm_worker', 'private.assignment_vm_instances', 'UPDATE'),
  'workers and browsers have no direct VM-state authority'
);
select extensions.ok(
  has_function_privilege('ainigma_vm_worker',
    'private.complete_assignment_vm_provision(uuid,uuid,uuid,uuid,text,text,text,integer)', 'EXECUTE')
    and has_function_privilege('ainigma_vm_worker',
      'private.claim_assignment_vm_cleanup(uuid,uuid,integer)', 'EXECUTE')
    and has_function_privilege('ainigma_vm_worker',
      'private.complete_assignment_vm_cleanup(uuid,uuid,uuid,uuid)', 'EXECUTE'),
  'VM workers receive only fenced provision and cleanup outcome RPCs'
);
select extensions.ok(
  has_function_privilege('ainigma_maintenance',
    'private.configure_assignment_vm_capacity(integer,integer,integer,integer,integer)', 'EXECUTE')
    and not has_function_privilege('ainigma_vm_worker',
      'private.configure_assignment_vm_capacity(integer,integer,integer,integer,integer)', 'EXECUTE'),
  'only maintenance configures capacity'
);
select extensions.ok(
  to_regprocedure('private.heartbeat_assignment_vm_instance(uuid,uuid,uuid,text)') is null
    and to_regprocedure('private.reconcile_assignment_vm_instances(integer)') is null
    and to_regprocedure('private.reconcile_assignment_generation_work(integer)') is null,
  'health and reconciliation RPCs are absent'
);
select extensions.ok(
  not exists (
    select 1 from cron.job
    where jobname in ('reconcile-assignment-vm-instances', 'reconcile-assignment-generation-work')
  ),
  'no VM reconciliation cron jobs are installed'
);
select extensions.ok(
  enum_range(null::private.assignment_vm_instance_state)::text
    = '{provisioning,ready,cleanup_pending,stopped}',
  'VM state describes events, not desired or observed health'
);
select extensions.ok(
  pg_get_function_result('public.get_my_assignment_instance(uuid)'::regprocedure) !~* 'provider_instance_ref|lease_token'
    and pg_get_function_result('public.get_my_assignment_instance(uuid)'::regprocedure) ~* 'connection_protocol',
  'learner API exposes only a non-secret connection descriptor'
);
set local role ainigma_maintenance;
select extensions.lives_ok(
  $$select private.configure_assignment_vm_capacity(20, 2, 120, 2700, 7200)$$,
  'maintenance can set event-worker capacity'
);
select extensions.throws_ok(
  $$select private.configure_assignment_vm_capacity(20, 2, 29, 2700, 7200)$$,
  'PT400', 'invalid_vm_capacity_configuration',
  'provision timeout remains bounded'
);
reset role;

select * from extensions.finish();
rollback;
