begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(10);

-- Queue transport is private. Capability roles receive only domain RPCs;
-- possession of a worker credential cannot fabricate requests or arbitrary jobs.
select extensions.ok(not has_schema_privilege('authenticated', 'pgmq', 'USAGE'), 'browser cannot access PGMQ');
select extensions.ok(not has_schema_privilege('ainigma_external_provisioning_worker', 'pgmq', 'USAGE'), 'worker cannot access arbitrary queues');
select extensions.ok(not has_function_privilege('ainigma_external_provisioning_worker', 'private.send_work(text,jsonb,integer)', 'EXECUTE'), 'worker cannot inject generic work');
select extensions.ok(not has_function_privilege('authenticated', 'private.claim_external_invitation(text,uuid,uuid)', 'EXECUTE'), 'browser cannot claim invitations');

-- Ingress uniqueness and queue intent are a single transaction, including when
-- the transaction aborts. No orphan message or phantom successful ingress.
select extensions.ok(public.receive_external_platform_webhook('queue-test', 'queue-test-delivery', 'organization', null, '{}'), 'first delivery enqueues');
select extensions.ok(not public.receive_external_platform_webhook('queue-test', 'queue-test-delivery', 'organization', null, '{}'), 'duplicate delivery does not enqueue');
select extensions.is((select count(*) from pgmq.q_external_webhooks where message->>'provider_kind' = 'queue-test'), 1::bigint, 'one message for one delivery');
do $$ begin
  perform public.receive_external_platform_webhook('queue-rollback', 'queue-rollback-delivery', 'organization', null, '{}');
  raise exception using errcode = 'P0001', message = 'simulate transaction abort';
exception when raise_exception then null;
end $$;
select extensions.is((select count(*) from private.external_platform_webhook_events where provider_kind = 'queue-rollback'), 0::bigint, 'aborted domain write rolls back');
select extensions.is((select count(*) from pgmq.q_external_webhooks where message->>'provider_kind' = 'queue-rollback'), 0::bigint, 'aborted queue write rolls back');
select extensions.is((select count(*) from private.claim_external_platform_webhook('different-provider')), 0::bigint, 'provider filter cannot consume another provider delivery');

select * from extensions.finish();
rollback;
