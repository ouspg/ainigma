begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(32);

-- The capability role is not itself a connection identity or an escalation
-- path. Deployment supplies a separate restricted LOGIN role as its member.
select extensions.ok(
  not rolcanlogin and not rolsuper and not rolcreatedb and not rolcreaterole
    and not rolreplication and not rolbypassrls,
  'external provisioning capability role cannot log in or escalate'
)
from pg_roles
where rolname = 'ainigma_external_provisioning_worker';

select extensions.ok(
  has_schema_privilege('ainigma_external_provisioning_worker', 'private', 'USAGE'),
  'worker can resolve private RPCs'
);
select extensions.ok(
  not has_schema_privilege('ainigma_external_provisioning_worker', 'private', 'CREATE'),
  'worker cannot create objects in private schema'
);
select extensions.ok(
  not has_schema_privilege('ainigma_external_provisioning_worker', 'pgmq', 'USAGE'),
  'worker cannot access queue schema'
);

-- Every production SQL call in the crate must remain executable.
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.claim_external_invitation(text,uuid,uuid)', 'EXECUTE'), 'worker can claim invitations');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.complete_external_invitation(uuid,uuid,bigint,integer,text,text,text,boolean)', 'EXECUTE'), 'worker can complete invitations');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.list_external_course_access_to_reconcile()', 'EXECUTE'), 'worker can list access to reconcile');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.record_external_course_access_status(uuid,uuid,private.external_course_access_state,text)', 'EXECUTE'), 'worker can record access status');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.record_external_course_access_check_failure(uuid,uuid,text)', 'EXECUTE'), 'worker can record access check failures');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.record_external_course_access_membership_absence(uuid,uuid)', 'EXECUTE'), 'worker can record membership absences');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.confirm_external_course_access(uuid,uuid,text,text,text,text,text)', 'EXECUTE'), 'worker can confirm external access');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.claim_course_repository_provisioning(integer,uuid,uuid,text)', 'EXECUTE'), 'worker can claim repository jobs');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.repository_provisioning_identity(uuid,uuid,uuid)', 'EXECUTE'), 'worker can resolve repository identity');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.complete_course_repository_provisioning(uuid,uuid,uuid,text,text,text)', 'EXECUTE'), 'worker can complete repository jobs');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.record_course_repository_provisioning_failure(uuid,uuid,uuid,text,boolean)', 'EXECUTE'), 'worker can record repository failures');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.claim_external_platform_webhook(private.external_provider_kind)', 'EXECUTE'), 'worker can claim webhook deliveries');
select extensions.ok(has_function_privilege('ainigma_external_provisioning_worker', 'private.complete_external_platform_webhook(private.external_provider_kind,private.external_webhook_delivery_id,uuid)', 'EXECUTE'), 'worker can complete webhook deliveries');

-- Direct reads are limited to the columns used by database::invitation_data
-- and by the courses RLS policy.
select extensions.ok(has_column_privilege('ainigma_external_provisioning_worker', 'public.courses', 'id', 'SELECT'), 'worker can read course IDs');
select extensions.ok(has_column_privilege('ainigma_external_provisioning_worker', 'public.courses', 'course_definition_key', 'SELECT'), 'worker can read course definition keys');
select extensions.ok(has_column_privilege('ainigma_external_provisioning_worker', 'private.course_definition_external_groups', 'course_definition_key', 'SELECT'), 'worker can join external group configuration');
select extensions.ok(has_column_privilege('ainigma_external_provisioning_worker', 'private.course_definition_external_groups', 'email_domain_enforced', 'SELECT'), 'worker can read email-domain policy');
select extensions.ok(has_column_privilege('ainigma_external_provisioning_worker', 'private.course_definition_external_email_domains', 'course_definition_key', 'SELECT'), 'worker can join email-domain configuration');
select extensions.ok(has_column_privilege('ainigma_external_provisioning_worker', 'private.course_definition_external_email_domains', 'domain_suffix', 'SELECT'), 'worker can read email-domain suffixes');

-- No direct writes, broad table reads, generic queue operations, ingress, or
-- maintenance operations are part of the worker capability.
select extensions.is(
  count(*)::integer,
  0,
  'worker has no direct write privileges on application tables'
)
from pg_class as relation
join pg_namespace as schema on schema.oid = relation.relnamespace
cross join lateral (values ('INSERT'), ('UPDATE'), ('DELETE'), ('TRUNCATE'), ('REFERENCES'), ('TRIGGER')) as privilege(name)
where schema.nspname in ('public', 'private')
  and relation.relkind in ('r', 'p')
  and has_table_privilege('ainigma_external_provisioning_worker', relation.oid, privilege.name);

select extensions.is(
  count(*)::integer,
  0,
  'worker has no direct SELECT access to unrelated application tables'
)
from pg_class as relation
join pg_namespace as schema on schema.oid = relation.relnamespace
where schema.nspname in ('public', 'private')
  and relation.relkind in ('r', 'p')
  and relation.relname not in ('courses', 'course_definition_external_groups', 'course_definition_external_email_domains')
  and has_any_column_privilege('ainigma_external_provisioning_worker', relation.oid, 'SELECT');

select extensions.is(
  count(*)::integer,
  0,
  'worker cannot read unneeded columns on allowed tables'
)
from information_schema.columns as column_info
where (column_info.table_schema, column_info.table_name) in (
    ('public', 'courses'),
    ('private', 'course_definition_external_groups'),
    ('private', 'course_definition_external_email_domains')
  )
  and not (
    (column_info.table_name = 'courses' and column_info.column_name in ('id', 'course_definition_key'))
    or (column_info.table_name = 'course_definition_external_groups' and column_info.column_name in ('course_definition_key', 'email_domain_enforced'))
    or (column_info.table_name = 'course_definition_external_email_domains' and column_info.column_name in ('course_definition_key', 'domain_suffix'))
  )
  and has_column_privilege(
    'ainigma_external_provisioning_worker',
    format('%I.%I', column_info.table_schema, column_info.table_name),
    column_info.column_name,
    'SELECT'
  );

select extensions.ok(not has_function_privilege('ainigma_external_provisioning_worker', 'private.record_external_course_access_invitation(uuid,uuid,private.external_invitation_method,text,text)', 'EXECUTE'), 'worker cannot call unused invitation-recording RPC');
select extensions.ok(not has_function_privilege('ainigma_external_provisioning_worker', 'private.enqueue_course_repository_provisioning(uuid,uuid)', 'EXECUTE'), 'worker cannot enqueue repository jobs');
select extensions.ok(not has_function_privilege('ainigma_external_provisioning_worker', 'private.purge_external_platform_webhook_events(interval)', 'EXECUTE'), 'worker cannot purge webhook history');
select extensions.ok(not has_function_privilege('ainigma_external_provisioning_worker', 'private.send_work(text,jsonb,integer)', 'EXECUTE'), 'worker cannot inject generic queue work');
select extensions.ok(not has_function_privilege('ainigma_external_provisioning_worker', 'public.receive_external_platform_webhook(private.external_provider_kind,private.external_webhook_delivery_id,private.external_webhook_event_name,private.external_webhook_action,jsonb)', 'EXECUTE'), 'worker cannot receive webhook ingress');

grant ainigma_maintenance to postgres;
set local role ainigma_maintenance;
select extensions.lives_ok(
  $$select private.purge_external_platform_webhook_events(interval '7 days')$$,
  'maintenance can purge webhook history through the constrained function owner'
);
reset role;

select * from extensions.finish();
rollback;
