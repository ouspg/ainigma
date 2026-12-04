begin;
\ir fixtures/toolkit.sql

select extensions.plan(4);

-- Every row-level security policy is either the generated function-owner rule
-- or listed here with its exact command, roles and conditions, as the
-- database prints them. Adding, widening or narrowing a policy is therefore a
-- visible change to this file. All policies here are permissive. Core rows hold
-- in every database; teaching rows only where that module is loaded.
create table t.reviewed_policies (
  table_name text, policy_name text, command text, roles text[], using_expression text,
  check_expression text, primary key (table_name, policy_name)
);
insert into t.reviewed_policies values
  ('storage.objects', 'task_downloads_participant_download', 'SELECT', '{authenticated}', $q$((bucket_id = 'assignment-downloads'::text) AND storage.allow_any_operation(ARRAY['object.get_authenticated_info'::text, 'object.get_authenticated'::text, 'object.sign'::text]) AND private.can_download_task_object(bucket_id, name))$q$,
    null),
  ('storage.objects', 'task_downloads_worker_upload', 'INSERT', '{ainigma_artifact_storage_uploader}', null,
    $q$((bucket_id = 'assignment-downloads'::text) AND private.can_upload_task_download_object(bucket_id, name))$q$);
\if :teaching_module
insert into t.reviewed_policies values
  ('private.offering_access_requests', 'offering_access_requests_maintenance_access', 'ALL', '{ainigma_maintenance}', $q$true$q$,
    $q$true$q$),
  ('private.track_external_email_domains', 'track_external_email_domains_worker_read', 'SELECT', '{ainigma_external_provisioning_worker}', $q$true$q$,
    null),
  ('private.track_external_groups', 'track_external_groups_worker_read', 'SELECT', '{ainigma_external_provisioning_worker}', $q$true$q$,
    null),
  ('private.offering_roster_allowlist', 'offering_roster_allowlist_maintenance_access', 'ALL', '{ainigma_maintenance}', $q$true$q$,
    $q$true$q$),
  ('private.external_offering_access', 'external_offering_access_maintenance_access', 'ALL', '{ainigma_maintenance}', $q$true$q$,
    $q$true$q$),
  ('private.external_platform_webhook_events', 'external_platform_webhook_events_maintenance_access', 'ALL', '{ainigma_maintenance}', $q$true$q$,
    $q$true$q$),
  ('public.offerings', 'offerings_select_external_provisioning', 'SELECT', '{ainigma_external_provisioning_worker}', $q$(EXISTS ( SELECT 1
   FROM private.track_external_groups organization
  WHERE ((organization.track_key)::text = (offerings.track_key)::text)))$q$,
    null),
  ('realtime.messages', 'participant_activity_broadcast_receive', 'SELECT', '{authenticated}', $q$((extension = 'broadcast'::text) AND (topic = ( SELECT realtime.topic() AS topic)) AND (( SELECT realtime.topic() AS topic) = ('user:'::text || (( SELECT auth.uid() AS uid))::text)))$q$,
    null);
\endif

select extensions.set_eq(
  $$select schemaname || '.' || tablename, policyname, cmd, roles::text[], qual, with_check
    from pg_policies
    where schemaname in ('public', 'private', 'storage', 'realtime')
      and policyname not like '%\_function\_access'$$,
  $$select * from t.reviewed_policies$$,
  'every hand-written policy is exactly the reviewed one');

select extensions.is_empty(
  $$select policyname from pg_policies
    where schemaname in ('public', 'private', 'storage', 'realtime') and permissive <> 'PERMISSIVE'$$,
  'no restrictive policy changes the reviewed meaning');

-- The generated rule: one policy per application table, for the function owner only.
select extensions.is_empty(
  $$select relation.oid::regclass::text, policy.policyname, policy.cmd, policy.roles, policy.qual, policy.with_check
    from pg_class as relation
    join t.application_schemas as app on app.schema_name = relation.relnamespace
    left join pg_policies as policy
      on policy.schemaname = relation.relnamespace::regnamespace::text
     and policy.tablename = relation.relname
     and policy.policyname = relation.relname || '_function_access'
    where relation.relkind in ('r', 'p')
      and (policy.policyname is null or policy.cmd <> 'ALL' or policy.roles <> '{ainigma_function_owner}'
        or policy.qual <> 'true' or policy.with_check <> 'true')$$,
  'every application table has exactly the generated function-owner policy');

-- A policy for a role that holds no privilege for its command is dead code: it
-- is never evaluated, so nothing tests it, and it misleads review.
select extensions.is_empty(
  $$select policy.schemaname || '.' || policy.tablename, policy.policyname, role_name
    from pg_policies as policy
    cross join unnest(policy.roles) as role_name
    where policy.schemaname in ('public', 'private', 'storage', 'realtime')
      and not exists (
        select 1 from unnest(case policy.cmd
          when 'ALL' then array['SELECT', 'INSERT', 'UPDATE', 'DELETE']
          else array[policy.cmd] end) as privilege(name)
        where has_table_privilege(role_name, format('%I.%I', policy.schemaname, policy.tablename), privilege.name)
           or (privilege.name in ('SELECT', 'INSERT', 'UPDATE')
             and has_any_column_privilege(role_name, format('%I.%I', policy.schemaname, policy.tablename), privilege.name))
      )$$,
  'no policy names a role that cannot use it');

select * from extensions.finish();
rollback;
