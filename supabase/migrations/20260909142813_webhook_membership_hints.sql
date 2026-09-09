SET local check_function_bodies = off;

DROP FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind);

CREATE OR REPLACE FUNCTION private.claim_external_platform_webhook (
  p_provider_kind private.external_provider_kind
)
  RETURNS TABLE (
    provider_kind text,
    delivery_id   text,
    event_name    text,
    action        text,
    lease_token   uuid,
    attempt_count integer,
    payload       jsonb
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if p_provider_kind is null then
    raise exception using errcode = 'invalid_parameter_value', message = 'invalid_external_provider_kind';
  end if;

  update private.external_platform_webhook_events as webhook
  set state = 'blocked',
      lease_token = null,
      lease_expires_at = null,
      next_attempt_at = null,
      last_error = 'webhook_attempts_exhausted',
      updated_at = clock_timestamp()
  where webhook.provider_kind = p_provider_kind
    and webhook.attempt_count >= 8
    and (
      (webhook.state = 'queued' and webhook.next_attempt_at <= clock_timestamp())
      or (webhook.state = 'processing' and webhook.lease_expires_at <= clock_timestamp())
    );

  return query
  with candidate as (
    select webhook.provider_kind, webhook.delivery_id
    from private.external_platform_webhook_events as webhook
    where webhook.provider_kind = p_provider_kind
      and (
        (webhook.state = 'queued' and webhook.next_attempt_at <= clock_timestamp())
        or (webhook.state = 'processing' and webhook.lease_expires_at <= clock_timestamp())
      )
      and webhook.attempt_count < 8
    order by webhook.created_at
    limit 1
    for update skip locked
  )
  update private.external_platform_webhook_events as webhook
  set state = 'processing',
      lease_token = extensions.gen_random_uuid(),
      lease_expires_at = clock_timestamp() + interval '5 minutes',
      attempt_count = webhook.attempt_count + 1,
      next_attempt_at = clock_timestamp(),
      last_error = null,
      updated_at = clock_timestamp()
  from candidate
  where webhook.provider_kind = candidate.provider_kind
    and webhook.delivery_id = candidate.delivery_id
  returning webhook.provider_kind::text,
            webhook.delivery_id::text,
            webhook.event_name::text,
            webhook.action::text,
            webhook.lease_token,
            webhook.attempt_count,
            webhook.payload;
end
$function$;

ALTER FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) OWNER TO "ainigma_function_owner";

REVOKE ALL ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."claim_external_platform_webhook"(private.external_provider_kind) TO "ainigma_external_provisioning_worker";
