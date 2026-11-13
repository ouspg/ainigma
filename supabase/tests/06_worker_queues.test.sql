begin;
\ir fixtures/toolkit.sql
select extensions.plan(8);

select t.schemas_used_only_by('{}', 'no audited role may use this schema', 'pgmq');
-- The Edge function reaches the webhook RPC as service_role. That it can pass
-- the private input types is shown by the calls below.

-- Ingress uniqueness and queue intent are a single transaction, including when
-- the transaction aborts. No orphan message or phantom successful ingress.

select t.is('service_role',
  $$select public.receive_external_platform_webhook(
    webhook.provider_kind, webhook.delivery_id, webhook.event_name, webhook.action, webhook.payload
  )
  from jsonb_to_record(
    '{"provider_kind":"queue-test","delivery_id":"queue-test-delivery","event_name":"organization","action":null,"payload":{}}'::jsonb
  ) as webhook(
    provider_kind private.external_provider_kind, delivery_id private.external_webhook_delivery_id,
    event_name private.external_webhook_event_name, action private.external_webhook_action,
    payload jsonb
  )$$,
  true, 'the service role converts JSON into the webhook RPC private domain arguments');
select t.is('service_role',
  $$select not (
    select public.receive_external_platform_webhook(
      webhook.provider_kind, webhook.delivery_id, webhook.event_name, webhook.action,
      webhook.payload
    )
    from jsonb_to_record(
      '{"provider_kind":"queue-test","delivery_id":"queue-test-delivery","event_name":"organization","action":null,"payload":{}}'::jsonb
    ) as webhook(
      provider_kind private.external_provider_kind,
      delivery_id private.external_webhook_delivery_id,
      event_name private.external_webhook_event_name, action private.external_webhook_action,
      payload jsonb
    )
  )$$,
  true, 'the service role can retry a duplicate JSON webhook without enqueuing it again');
select extensions.is(
  (select count(*) from pgmq.q_external_webhooks where message->>'provider_kind' = 'queue-test'),
  1::bigint, 'one message for one delivery');
select t.act('service_role',
  $sql$do $$ begin
    perform public.receive_external_platform_webhook('queue-rollback', 'queue-rollback-delivery', 'organization', null, '{}');
    raise exception 'simulate transaction abort';
  exception when raise_exception then null;
  end $$$sql$);
select t.row_count(
  'private.external_platform_webhook_events', jsonb_build_object('provider_kind', 'queue-rollback'),
  0, 'aborted domain write rolls back');
select extensions.is(
  (select count(*) from pgmq.q_external_webhooks where message->>'provider_kind' = 'queue-rollback'),
  0::bigint, 'aborted queue write rolls back');
select extensions.is(
  (select count(*) from private.claim_external_platform_webhook('different-provider')), 0::bigint,
  'provider filter cannot consume another provider delivery');

select t.lives('ainigma_maintenance',
  $$select private.purge_external_platform_webhook_events(interval '7 days')$$,
  'maintenance can purge webhook history through the constrained function owner');

select * from extensions.finish();
rollback;