begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(11);

-- Queue transport is private. Capability roles receive only domain RPCs;
-- possession of a worker credential cannot fabricate requests or arbitrary jobs.
select extensions.ok(not has_schema_privilege('authenticated', 'pgmq', 'USAGE'), 'browser cannot access PGMQ');
select extensions.ok(not has_schema_privilege('ainigma_external_provisioning_worker', 'pgmq', 'USAGE'), 'worker cannot access arbitrary queues');
select extensions.ok(not has_function_privilege('ainigma_external_provisioning_worker', 'private.send_work(text,jsonb,integer)', 'EXECUTE'), 'worker cannot inject generic work');
select extensions.ok(not has_function_privilege('authenticated', 'private.claim_external_invitation(text,uuid,uuid)', 'EXECUTE'), 'browser cannot claim invitations');
select extensions.ok(
  has_function_privilege('service_role', 'public.receive_external_platform_webhook(private.external_provider_kind,private.external_webhook_delivery_id,private.external_webhook_event_name,private.external_webhook_action,jsonb)', 'EXECUTE')
    and has_schema_privilege('service_role', 'private', 'USAGE')
    and has_type_privilege('service_role', 'private.external_provider_kind', 'USAGE')
    and has_type_privilege('service_role', 'private.external_webhook_delivery_id', 'USAGE')
    and has_type_privilege('service_role', 'private.external_webhook_event_name', 'USAGE')
    and has_type_privilege('service_role', 'private.external_webhook_action', 'USAGE')
    and not has_function_privilege('anon', 'public.receive_external_platform_webhook(private.external_provider_kind,private.external_webhook_delivery_id,private.external_webhook_event_name,private.external_webhook_action,jsonb)', 'EXECUTE')
    and not has_function_privilege('authenticated', 'public.receive_external_platform_webhook(private.external_provider_kind,private.external_webhook_delivery_id,private.external_webhook_event_name,private.external_webhook_action,jsonb)', 'EXECUTE')
    and not has_schema_privilege('authenticated', 'private', 'USAGE'),
  'only the Edge service role can call the webhook RPC with its private input types'
);

-- Ingress uniqueness and queue intent are a single transaction, including when
-- the transaction aborts. No orphan message or phantom successful ingress.
set local role service_role;
select extensions.ok(
  (
    select public.receive_external_platform_webhook(
      webhook.provider_kind,
      webhook.delivery_id,
      webhook.event_name,
      webhook.action,
      webhook.payload
    )
    from jsonb_to_record(
      '{"provider_kind":"queue-test","delivery_id":"queue-test-delivery","event_name":"organization","action":null,"payload":{}}'::jsonb
    ) as webhook(
      provider_kind private.external_provider_kind,
      delivery_id private.external_webhook_delivery_id,
      event_name private.external_webhook_event_name,
      action private.external_webhook_action,
      payload jsonb
    )
  ),
  'the service role converts JSON into the webhook RPC private domain arguments'
);
select extensions.ok(
  not (
    select public.receive_external_platform_webhook(
      webhook.provider_kind,
      webhook.delivery_id,
      webhook.event_name,
      webhook.action,
      webhook.payload
    )
    from jsonb_to_record(
      '{"provider_kind":"queue-test","delivery_id":"queue-test-delivery","event_name":"organization","action":null,"payload":{}}'::jsonb
    ) as webhook(
      provider_kind private.external_provider_kind,
      delivery_id private.external_webhook_delivery_id,
      event_name private.external_webhook_event_name,
      action private.external_webhook_action,
      payload jsonb
    )
  ),
  'the service role can retry a duplicate JSON webhook without enqueuing it again'
);
reset role;
select extensions.is((select count(*) from pgmq.q_external_webhooks where message->>'provider_kind' = 'queue-test'), 1::bigint, 'one message for one delivery');
set local role service_role;
do $$ begin
  perform public.receive_external_platform_webhook('queue-rollback', 'queue-rollback-delivery', 'organization', null, '{}');
  raise exception 'simulate transaction abort';
exception when raise_exception then null;
end $$;
reset role;
select extensions.is((select count(*) from private.external_platform_webhook_events where provider_kind = 'queue-rollback'), 0::bigint, 'aborted domain write rolls back');
select extensions.is((select count(*) from pgmq.q_external_webhooks where message->>'provider_kind' = 'queue-rollback'), 0::bigint, 'aborted queue write rolls back');
select extensions.is((select count(*) from private.claim_external_platform_webhook('different-provider')), 0::bigint, 'provider filter cannot consume another provider delivery');

select * from extensions.finish();
rollback;
