begin;
\ir fixtures/toolkit.sql

select extensions.plan(7);

select extensions.ok(
  to_regprocedure('private.heartbeat_task_instance_instance(uuid,uuid,uuid,text)') is null
    and to_regprocedure('private.reconcile_task_instances(integer)') is null
    and to_regprocedure('private.reconcile_task_generation_work(integer)') is null,
  'health and reconciliation RPCs are absent');
-- pg_cron belongs to the teaching module; without it no job can be scheduled.
select pg_catalog.to_regclass('cron.job') is not null as cron_installed \gset
\if :cron_installed
select extensions.ok(
  not exists (
    select 1 from cron.job
    where jobname in ('reconcile-task-instance-instances', 'reconcile-task-generation-work')
  ),
  'no instance reconciliation cron jobs are installed');
\else
select extensions.pass('no instance reconciliation cron jobs are installed: pg_cron is absent');
\endif
select extensions.ok(
  enum_range(null::private.task_instance_state)::text
    = '{provisioning,ready,cleanup_pending,stopped}',
  'instance state describes events, not desired or observed health');
select extensions.ok(
  pg_get_function_result('public.get_my_task_instance(uuid)'::regprocedure) !~* 'provider_instance_ref|lease_token'
    and pg_get_function_result('public.list_my_task_instances(text,text)'::regprocedure) !~* 'provider_instance_ref|lease_token'
    and pg_get_function_result('public.get_my_task_instance(uuid)'::regprocedure) ~* 'connection_protocol',
  'participant APIs expose only non-secret connection descriptors');
select extensions.ok(
  (select prosecdef and proconfig @> array['search_path=""']::text[]
   from pg_proc where oid = 'public.request_task_instance_stop(uuid,text)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=""']::text[]
       from pg_proc where oid = 'public.request_task_instance_restart(uuid,text)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=""']::text[]
       from pg_proc where oid = 'private.complete_task_instance_cleanup(uuid,uuid,uuid,uuid)'::regprocedure),
  'public control and cleanup RPCs are security-definer functions with an empty search path');
select t.lives('ainigma_maintenance',
  $$select private.configure_task_instance_capacity(20, 2, 120, 2700, 7200)$$,
  'maintenance can set event-worker capacity');
select t.denied('ainigma_maintenance',
  $$select private.configure_task_instance_capacity(20, 2, 29, 2700, 7200)$$, 'PT400',
  'invalid_instance_capacity_configuration', 'provision timeout remains bounded');

select * from extensions.finish();
rollback;