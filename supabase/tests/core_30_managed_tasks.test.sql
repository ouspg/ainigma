begin;
\ir fixtures/toolkit.sql
select extensions.no_plan();

-- Exercise a managed task alongside the ordinary seeded teaching identities.
-- The caller of owner-only operations is the trusted application transaction.
select t.remember('offering', private.provision_live_offering(
  'managed-only', (t.offering_row('a')).track_key, 'M1', t.user_id('staff'))::text);
select private.pin_managed_offering(t.id('offering'));
select t.remember('release', private.register_track_release(
  (t.offering_row('a')).track_key, repeat('c', 40), repeat('d', 64), 'artifact://managed')::text);
select private.publish_task_release(
  (t.offering_row('a')).track_key || '-managed-only', t.id('release'),
  '[{"task_key":"managed-task","task_version":"1.0.0","backend":"instance","category_key":"http",
     "points":{"numerator":100,"denominator":1},
     "stages":[{"stage_key":"flag","stage_type":"generated_answer","is_required":true,
       "weight":1,"allow_generated_answer_reuse":true,"normalizer":"exact-v1",
       "verifier_kind":"generated","max_answer_bytes":256}]},
    {"task_key":"managed-parts","task_version":"1.0.0","backend":"instance","category_key":"http",
     "points":{"numerator":120,"denominator":1},
     "stages":[
       {"stage_key":"first","stage_type":"generated_answer","is_required":true,
        "weight":1,"allow_generated_answer_reuse":true,"normalizer":"exact-v1",
        "verifier_kind":"generated","max_answer_bytes":128},
       {"stage_key":"second","stage_type":"generated_answer","is_required":true,
        "weight":3,"allow_generated_answer_reuse":true,"normalizer":"exact-v1",
        "verifier_kind":"generated","max_answer_bytes":128}]}]', null);
select t.remember('task', id::text), t.remember('task-version', task_version_id::text)
from private.tasks where offering_id = t.id('offering') and task_key = 'managed-task';
select t.remember('parts', id::text), t.remember('parts-version', task_version_id::text)
from private.tasks where offering_id = t.id('offering') and task_key = 'managed-parts';
select t.act('ainigma_publisher', $$
  select private.publish_task_ingress_policy(t.id('task'), '{"max_concurrent_sessions":1}'::jsonb)
$$);
select private.advance_open_offerings_to_release(t.release_id('a'));
select extensions.is((select track_release_id from public.offerings where id = t.id('offering')),
  t.id('release'), 'bulk release advancement skips dedicated offerings');

select t.denied('ainigma_function_owner', $$select private.enroll_managed_participant(
  t.id('offering'), clock_timestamp() + interval '10 minutes')$$,
  'PT503', 'submission_fingerprint_unavailable', 'missing scoring material rejects enrollment');
select t.register_pepper();
select t.remember('participant', t.value('ainigma_function_owner',
  $$select private.enroll_managed_participant(t.id('offering'), clock_timestamp() + interval '10 minutes')$$));
select t.remember('other', t.value('ainigma_function_owner',
  $$select private.enroll_managed_participant(t.id('offering'), clock_timestamp() + interval '20 minutes')$$));
select extensions.ok(private.effective_task_deadline(t.id('task'), t.id('offering'), t.id('participant'))
  < private.effective_task_deadline(t.id('task'), t.id('offering'), t.id('other')),
  'each managed member has an independent deadline in the same offering');
select * from private.backfill_ingress_tickets();
select extensions.is_empty(
  $$select 1 from private.ingress_tickets where profile_id in (t.id('participant'), t.id('other'))$$,
  'neither enrollment nor backfill issues a human relay ticket');
select extensions.is_empty(
  $$select 1 from private.report_identity_anomalies() where profile_id = t.id('participant')$$,
  'a managed participant needs no fabricated Auth user');
select t.denied('ainigma_function_owner', $$select private.close_managed_participant(
  t.offering_id('a'), t.profile('memberCourseA'))$$,
  'PT404', 'managed_participant_not_found', 'managed closure cannot revoke a human membership');

create function t.request_managed(p_profile text, p_task text, p_key text)
returns uuid language sql set search_path = ''
as $function$
  select private.request_managed_task_generation(
    t.id(p_profile), t.id(p_task), t.id(p_task || '-version'), p_key
  );
$function$;
select t.remember('generation', t.value('ainigma_function_owner',
  $$select t.request_managed('participant', 'task', 'first-request')$$));
select t.is('ainigma_function_owner', $$select t.request_managed('participant', 'task', 'another-request')$$,
  t.id('generation'), 'outstanding requests coalesce before a worker claims them');
select extensions.is((select array_agg(operation_kind::text) from private.task_generation_operations
  where generation_id = t.id('generation')), array['build_task_artifact'],
  'a managed generation starts with exactly one build');
select t.row_count('private.task_verifiers', jsonb_build_object('generation_id', t.id('generation')),
  0, 'requesting a generation does not create verifiers');

select t.remember(name, gen_random_uuid()::text)
from unnest(array['builder', 'builder-process', 'worker', 'process',
  'ingress', 'relay', 'endpoint', 'revision', 'session']) as name;
insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, offering_id, host_label)
values (t.id('builder'), 'managed-test-builder-login', 'artifact_builder', null, 'managed-builder-test'),
  (t.id('worker'), session_user, 'instance_worker', t.id('offering'), 'managed-test');
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(t.id('builder'), 'instance')$$);
select t.act('ainigma_maintenance', $$select private.register_worker_task_support(t.id('worker'), 'instance')$$);
select t.act('ainigma_instance_worker', $$select private.start_worker_process(t.id('process'))$$);
select t.is('ainigma_instance_worker', $$select count(*)::integer
  from private.claim_next_task_work(t.id('process'), 'provision_instance')$$,
  0, 'an instance worker cannot provision before the build completes');

-- A single test connection represents both worker logins. Runtime RPCs still
-- derive host identity from the session login and check the operation lease.
create function t.use_managed_worker(p_worker text)
returns void language plpgsql set search_path = ''
as $function$
begin
  update private.worker_hosts
  set database_login_role = case when worker_host_id = t.id('builder')
    then 'managed-test-builder-login' else 'managed-test-instance-login' end
  where worker_host_id in (t.id('builder'), t.id('worker')) and database_login_role = session_user;
  update private.worker_hosts set database_login_role = session_user where worker_host_id = t.id(p_worker);
end
$function$;
select t.use_managed_worker('builder');
select t.act('ainigma_artifact_builder', $$select private.start_worker_process(t.id('builder-process'))$$);
select t.remember('buildable', jsonb_agg(jsonb_build_object('track_key', track_key,
  'task_key', task_key, 'version', task_version))::text)
from private.task_versions where id in (t.id('task-version'), t.id('parts-version'));
select t.remember('flag', 'flag{managed-fixture}'), t.remember('first', 'flag{stage-one-fixture}'),
  t.remember('second', 'flag{stage-two-fixture}');

create function t.claim_managed_build(p_name text, p_generation uuid)
returns void language plpgsql set search_path = ''
as $function$
declare
  v_work jsonb;
begin
  perform t.use_managed_worker('builder');
  select result into strict v_work
  from t.rows('ainigma_artifact_builder', $$select * from private.claim_next_task_work(
    t.id('builder-process'), 'build_task_artifact', 300, t.ref('buildable')::jsonb)$$) as result;
  if (v_work#>>'{claim,generation_id}')::uuid is distinct from p_generation then
    raise exception 'artifact builder claimed the wrong managed generation';
  end if;
  perform t.remember(p_name || '-build-operation', v_work->>'operation_id');
  perform t.remember(p_name || '-build-lease', v_work#>>'{claim,lease_token}');
end
$function$;

create function t.complete_managed_build(p_name text, p_digest text, p_answers jsonb, p_pepper uuid)
returns void language plpgsql set search_path = ''
as $function$
declare
  v_operation uuid := t.id(p_name || '-build-operation');
  v_lease uuid := t.id(p_name || '-build-lease');
begin
  perform t.act('ainigma_artifact_builder', format($sql$
    select private.register_generated_task_verifier(%L, %L, stage.key, stage.value, %L)
    from jsonb_each_text(%L::jsonb) as stage$sql$, v_operation, v_lease, p_pepper, p_answers));
  perform t.act('ainigma_artifact_builder', format(
    'select private.complete_task_artifact_build(%L, %L, %L, %L)',
    v_operation, v_lease, 'sha256:' || p_digest, p_digest));
end
$function$;

select t.remember('queued-build-operation', operation_id::text)
from private.task_generation_operations
where generation_id = t.id('generation') and operation_kind = 'build_task_artifact';
savepoint expired_build_in_queue;
update private.managed_participants set deadline = clock_timestamp() - interval '1 second'
where profile_id = t.id('participant');
select t.returns('ainigma_artifact_builder', $$select operation_id from private.claim_next_task_work(
  t.id('builder-process'), 'build_task_artifact', 300, t.ref('buildable')::jsonb)$$,
  '[]', 'a managed deadline fences queued builds before membership cleanup');
select t.denied('ainigma_artifact_builder', $$select * from private.claim_task_artifact_build(
  t.id('queued-build-operation'), t.id('builder-process'))$$,
  'PT409', 'instance_execution_window_closed', 'the direct build claim honors the managed deadline');
select t.row_count('public.offering_memberships', jsonb_build_object('profile_id', t.id('participant'),
  'offering_id', t.id('offering'), 'status', 'active'), 1, 'the expired build still has an active membership');
rollback to savepoint expired_build_in_queue;

select t.claim_managed_build('initial', t.id('generation'));
select t.denied('ainigma_artifact_builder', $$select private.register_task_generation_output(
  t.id('initial-build-operation'), t.id('initial-build-lease'), 'extra', 'instruction_data',
  p_instruction_data => '{"key":"value"}')$$, 'PT403', 'managed_instance_output_only',
  'a managed lease cannot register teaching outputs');
select t.act('ainigma_artifact_builder', $$select private.register_generated_task_verifier(
  t.id('initial-build-operation'), t.id('initial-build-lease'), 'flag', t.ref('flag'), t.id('pepper'))$$);
savepoint expired_build_lease;
update private.managed_participants set deadline = clock_timestamp() - interval '1 second'
where profile_id = t.id('participant');
select t.denied('ainigma_artifact_builder', $$select private.renew_task_artifact_build(
  t.id('initial-build-operation'), t.id('initial-build-lease'))$$,
  'PT409', 'instance_execution_window_closed', 'a build lease cannot renew after the managed deadline');
select t.denied('ainigma_artifact_builder', $$select private.register_generated_task_verifier(
  t.id('initial-build-operation'), t.id('initial-build-lease'), 'flag', t.ref('flag'), t.id('pepper'))$$,
  'PT409', 'instance_execution_window_closed', 'the managed deadline fences verifier registration retries');
select t.denied('ainigma_artifact_builder', $$select private.complete_task_artifact_build(
  t.id('initial-build-operation'), t.id('initial-build-lease'), 'sha256:' || repeat('a', 64), repeat('a', 64))$$,
  'PT409', 'instance_execution_window_closed', 'an expired managed build cannot publish its completed image');
rollback to savepoint expired_build_lease;
select t.denied('ainigma_artifact_builder', $$select private.complete_task_artifact_build(
  t.id('initial-build-operation'), t.id('initial-build-lease'), 'file:///artifacts/fixture.tar', repeat('a', 64))$$,
  'PT400', 'invalid_artifact_provenance', 'managed builds require a content-addressed image reference');
select t.complete_managed_build('initial', repeat('a', 64), jsonb_build_object('flag', t.ref('flag')), t.id('pepper'));
select t.denied('ainigma_artifact_builder', $$select private.complete_task_artifact_build(
  t.id('initial-build-operation'), t.id('initial-build-lease'), 'sha256:' || repeat('b', 64), repeat('b', 64))$$,
  'PT409', 'artifact_completion_conflict', 'replaying completion cannot change the image');
select t.row_count('private.task_verifiers', jsonb_build_object('generation_id', t.id('generation'),
  'stage_key', 'flag', 'pepper_key_id', t.id('pepper')), 1, 'the builder commits a stage verifier');
select extensions.is((select expected_digest::bytea from private.task_verifiers
  where generation_id = t.id('generation') and stage_key = 'flag'),
  private.task_hmac_digest(t.id('pepper'), t.ref('flag'))::bytea, 'the persisted verifier is a keyed digest');
select t.use_managed_worker('worker');
select t.act('ainigma_instance_worker', $$select private.heartbeat_worker_process(t.id('process'))$$);
select t.remember('queued-provision', operation_id::text)
from private.task_generation_operations
where generation_id = t.id('generation') and operation_kind = 'provision_instance';
select t.denied('ainigma_instance_worker', $$select * from private.claim_task_instance_provision(
  t.id('queued-provision'), t.id('process'))$$, 'PT409', 'worker_route_unavailable',
  'a managed provision cannot bind directly to a worker without ingress');
insert into private.ingress_hosts (ingress_host_id, database_login_role, expected_peer_uid, host_label)
values (t.id('ingress'), session_user, 700, 'managed-ingress');
select t.act('ainigma_ingress', $$select private.start_ingress_process(t.id('relay'))$$);
select private.register_worker_ingress_endpoint(t.id('endpoint'), t.id('worker'), t.id('revision'),
  'local_unix', '/run/ainigma-challenge/managed.sock', 701, null, null, null, true);
select private.bind_ingress_worker_endpoint(t.id('ingress'), t.id('endpoint'));
select t.is('ainigma_instance_worker', $$select count(*)::integer
  from private.claim_next_task_work(t.id('process'), 'provision_instance')$$,
  0, 'a registered ingress must report ready before a worker can take a managed provision');
select t.act('ainigma_ingress', $$select private.heartbeat_ingress_process(t.id('relay'))$$);
savepoint expired_queue;
update private.managed_participants set deadline = clock_timestamp() - interval '1 second'
where profile_id = t.id('participant');
select t.is('ainigma_instance_worker', $$select count(*)::integer
  from private.claim_next_task_work(t.id('process'), 'provision_instance')$$,
  0, 'work that expired in the queue is never claimed');
select t.row_count('private.task_generation_operations',
  jsonb_build_object('generation_id', t.id('generation'), 'status', 'cancelled'),
  1, 'a queued expiry retires its delivery without a worker lease');
rollback to savepoint expired_queue;

select t.remember('operation', result ->> 'operation_id'),
  t.remember('token', result -> 'claim' ->> 'provision_lease_token'),
  t.remember('instance', result -> 'claim' ->> 'instance_id'),
  t.remember('incarnation', result -> 'claim' ->> 'instance_incarnation')
from t.rows('ainigma_instance_worker',
  $$select * from private.claim_next_task_work(t.id('process'), 'provision_instance')$$) as result;
select t.is_json('ainigma_instance_worker', $$select to_jsonb(input)
  from private.get_task_instance_input(t.id('operation'), t.id('token')) input$$,
  (select jsonb_build_object('image_ref', 'sha256:' || repeat('a', 64), 'image_digest', repeat('a', 64),
    'deadline_epoch', floor(extract(epoch from expires_at))::bigint)
  from private.task_instances where instance_id = t.id('instance')),
  'the instance input contains only the built image and deadline');
select t.denied('ainigma_instance_worker',
  $$select * from private.get_task_instance_input(t.id('operation'), gen_random_uuid())$$,
  'PT404', 'task_work_not_found', 'a stale lease cannot retrieve instance input');
select t.act('ainigma_instance_worker', $$select private.complete_task_instance_provision(
    t.id('operation'), t.id('token'), t.id('instance'), t.id('incarnation'), 'managed-instance')$$);
select t.denied('ainigma_instance_worker',
  $$select * from private.get_task_instance_input(t.id('operation'), t.id('token'))$$,
  'PT404', 'task_work_not_found', 'completion ends access to the private input');

select t.remember('issuer', gen_random_uuid()::text);
select t.denied('ainigma_function_owner', $$select * from private.issue_managed_ingress_ticket(
  t.id('other'), t.id('task'), t.id('issuer'), clock_timestamp() + interval '1 minute')$$,
  'PT404', 'instance_not_available', 'a ticket requires a ready instance belonging to the participant');
select t.denied('ainigma_function_owner', $$select * from private.issue_managed_ingress_ticket(
  t.id('participant'), gen_random_uuid(), t.id('issuer'), clock_timestamp() + interval '1 minute')$$,
  'PT404', 'instance_not_available', 'a ticket cannot select a different task on the same profile');
select t.is('ainigma_function_owner', $$select expires_at from private.issue_managed_ingress_ticket(
  t.id('participant'), t.id('task'), t.id('issuer'), clock_timestamp() + interval '1 day')$$,
  (select least(m.deadline, i.expires_at) from private.managed_participants m
   join private.task_instances i using (profile_id) where i.instance_id = t.id('instance')),
  'even a long authorization cannot exceed the instance or membership deadline');
select t.remember('digest', encode(sha256(
  decode(translate(substr(issued->>'ticket', 6), '-_', '+/') || '=', 'base64')
), 'hex')), t.remember('ticket-expiry', issued->>'expires_at')
from t.rows('ainigma_function_owner', $$select * from private.issue_managed_ingress_ticket(
  t.id('participant'), t.id('task'), t.id('issuer'), clock_timestamp() + interval '1 minute')$$) as issued;
select t.remember('human-digest', encode(token_digest, 'hex')) from private.ingress_tickets
where profile_id = t.profile('memberCourseA');
select t.is('ainigma_ingress', $$select result_code from private.admit_managed_ingress_connection(
  decode(t.ref('human-digest'),'hex'), gen_random_uuid(), t.id('relay'), t.id('instance'))$$,
  'invalid_ticket', 'a teaching ticket cannot authorize managed ingress');
select t.is('ainigma_ingress', $$select result_code from private.admit_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'))$$,
  'invalid_ticket', 'a managed ticket cannot use unscoped teaching admission');
select t.denied('ainigma_ingress', $$select * from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'), null)$$,
  'PT400', 'invalid_ingress_admission_request', 'managed ingress requires an instance');
select t.is('ainigma_ingress', $$select result_code from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'), gen_random_uuid())$$,
  'invalid_ticket', 'an incorrect instance cannot spend a ticket or discover a route');
savepoint short_grant;
update private.managed_ingress_grants set expires_at = clock_timestamp() + interval '3 seconds'
where issuer_id = t.id('issuer');
select t.remember('short-expiry', expires_at::text) from private.managed_ingress_grants
where issuer_id = t.id('issuer');
select t.is('ainigma_ingress', $$select admitted and hard_deadline_at = t.ref('short-expiry')::timestamptz
  from private.admit_managed_ingress_connection(
    decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance'))$$,
  true, 'a short grant caps the managed relay at its exact expiry');
rollback to savepoint short_grant;

select t.is('ainigma_ingress', $$select admitted and hard_deadline_at < t.ref('ticket-expiry')::timestamptz
    and hard_deadline_at between clock_timestamp() and clock_timestamp() + interval '5 seconds'
  from private.admit_managed_ingress_connection(
    decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance'))$$,
  true, 'a longer reusable grant still limits each relay to the revocation window');
select t.is('ainigma_ingress', $$select admitted from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance'))$$,
  true, 'replaying the same admission is idempotent');
select t.is('ainigma_ingress', $$select result_code from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'), t.id('instance'))$$,
  'session_limit', 'a second request shares the task concurrency policy');

savepoint disabled_rate_limit;
select t.act('ainigma_publisher', $$
  select private.publish_task_ingress_policy(t.id('task'), '{"rate_limit_enabled":false}'::jsonb)
$$);
select t.is('ainigma_ingress', $$select admitted from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'), t.id('instance'))$$,
  true, 'disabling rate limits bypasses concurrency and admission throttling');
rollback to savepoint disabled_rate_limit;

savepoint replace_ingress_process;
select t.is('ainigma_ingress', $$select private.start_ingress_process(gen_random_uuid())$$,
  t.id('ingress'), 'a replacement process starts on the same registered ingress host');
select t.denied('ainigma_ingress', $$select * from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance'))$$,
  'PT409', 'ingress_process_fenced', 'the old ingress process cannot replay its reservation');
select t.is_json('ainigma_instance_worker', $$select jsonb_strip_nulls(to_jsonb(claim))
  from private.claim_worker_ingress_session(t.id('session'), t.id('process')) as claim$$,
  '{"claimed":false,"result_code":"authorization_expired"}',
  'the worker denies a reservation from a replaced ingress process without exposing backend details');
select t.row_count('private.ingress_sessions', jsonb_build_object('session_id', t.id('session'),
  'state', 'closing', 'outcome', 'claim_denied', 'activated_at', null,
  'worker_process_generation', null, 'worker_lease_expires_at', null),
  1, 'a fenced reservation moves to cleanup without activating the worker');
rollback to savepoint replace_ingress_process;

savepoint disable_ingress_endpoint;
select t.act('ainigma_maintenance', $$select private.set_worker_ingress_endpoint_enabled(
  t.id('endpoint'), t.id('revision'), false)$$);
select t.is('ainigma_ingress', $$select result_code from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'), t.id('instance'))$$,
  'route_unavailable', 'a disabled endpoint cannot admit new connections');
select t.is_json('ainigma_instance_worker', $$select jsonb_strip_nulls(to_jsonb(claim))
  from private.claim_worker_ingress_session(t.id('session'), t.id('process')) as claim$$,
  '{"claimed":false,"result_code":"authorization_expired"}',
  'the worker denies a pending claim after its endpoint is disabled');
rollback to savepoint disable_ingress_endpoint;

savepoint replace_ingress_endpoint;
select t.remember('replacement-endpoint', gen_random_uuid()::text);
select t.act('ainigma_maintenance', $$select private.set_worker_ingress_endpoint_enabled(
  t.id('endpoint'), t.id('revision'), false)$$);
select t.act('ainigma_maintenance', $$select private.register_worker_ingress_endpoint(
  t.id('replacement-endpoint'), t.id('worker'), gen_random_uuid(), 'local_unix',
  '/run/ainigma-challenge/replacement.sock', 702, null, null, null, true)$$);
select t.act('ainigma_maintenance', $$select private.bind_ingress_worker_endpoint(
  t.id('ingress'), t.id('replacement-endpoint'))$$);
select t.is_json('ainigma_ingress', $$select jsonb_strip_nulls(to_jsonb(admission))
  from private.admit_managed_ingress_connection(
    decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance')) as admission$$,
  '{"admitted":false,"result_code":"route_unavailable"}',
  'replaying a reservation cannot combine its endpoint identity with the replacement socket');
rollback to savepoint replace_ingress_endpoint;

savepoint rotate_ticket;
select t.act('ainigma_function_owner', $$select * from private.issue_managed_ingress_ticket(
  t.id('participant'), t.id('task'), t.id('issuer'), clock_timestamp() + interval '1 minute')$$);
select t.is('ainigma_ingress', $$select result_code from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), t.id('session'), t.id('relay'), t.id('instance'))$$,
  'invalid_ticket', 'a rotated ticket cannot replay a reservation');
select t.returns('ainigma_instance_worker', $$select claimed, result_code, managed_image_digest, managed_deadline_epoch
  from private.claim_worker_ingress_session(t.id('session'), t.id('process'))$$,
  '{"claimed":false,"result_code":"authorization_expired","managed_image_digest":null,"managed_deadline_epoch":null}',
  'rotation denies a pending worker claim without disclosing its image or deadline');
rollback to savepoint rotate_ticket;

savepoint expire_ticket;
update private.managed_ingress_grants set expires_at = clock_timestamp() - interval '1 second'
where issuer_id = t.id('issuer');
select t.is('ainigma_ingress', $$select result_code from private.admit_managed_ingress_connection(
  decode(t.ref('digest'),'hex'), gen_random_uuid(), t.id('relay'), t.id('instance'))$$,
  'invalid_ticket', 'expiry takes effect before any cleanup pass');
rollback to savepoint expire_ticket;

select t.returns('ainigma_instance_worker', $$select claimed, managed_image_digest, managed_deadline_epoch,
    managed_deadline_epoch > floor(extract(epoch from hard_deadline_at)) as keeps_instance_deadline
  from private.claim_worker_ingress_session(t.id('session'), t.id('process'))$$,
  (select jsonb_build_object('claimed', true, 'managed_image_digest', repeat('a', 64),
    'managed_deadline_epoch', floor(extract(epoch from expires_at))::bigint, 'keeps_instance_deadline', true)
  from private.task_instances where instance_id = t.id('instance')),
  'managed ingress receives the provisioned image digest and the original instance deadline');
select t.returns('ainigma_instance_worker', $$select claimed, result_code, managed_image_digest, managed_deadline_epoch
  from private.claim_worker_ingress_session(t.id('session'), t.id('process'))$$,
  '{"claimed":false,"result_code":"session_not_claimable","managed_image_digest":null,"managed_deadline_epoch":null}',
  'a second claim of the active session omits its managed image and deadline');
savepoint revoke_ticket;
delete from private.managed_ingress_grants where issuer_id = t.id('issuer');
select extensions.ok(not private.ingress_credential_valid(t.id('session')),
  'the renewal check sees revocation even after the worker has claimed the session');
rollback to savepoint revoke_ticket;

-- Reject even transient raw-answer inserts before the scoring function
-- could remove them. Regular teaching submissions still retain their data.
create trigger reject_managed_answer_retention
before insert on private.task_submission_answers
for each row when (new.profile_id in (t.id('participant'), t.id('other'))) execute function private.reject_mutation();

-- A replacement preserves the previous scoring generation until readiness.
savepoint replace_instance;
select t.act('ainigma_instance_worker', $$select private.report_task_instance_lost(
  t.id('process'), t.id('instance'), t.id('incarnation'))$$);
select t.is('ainigma_function_owner', $$select t.request_managed('participant', 'task', 'during-cleanup')$$,
  t.id('generation'),
  'an instance awaiting cleanup still reserves the slot');
select t.remember('cleanup', result->>'operation_id'),
  t.remember('cleanup-token', result->'claim'->>'lease_token')
from t.rows('ainigma_instance_worker',
  $$select * from private.claim_next_task_work(t.id('process'), 'cleanup_instance')$$) as result;
select t.act('ainigma_instance_worker', $$select private.complete_task_instance_cleanup(
  t.id('cleanup'), t.id('cleanup-token'), t.id('instance'), t.id('incarnation'))$$);
select t.remember('replacement', t.value('ainigma_function_owner',
  $$select t.request_managed('participant', 'task', 'replacement')$$));
select extensions.isnt(t.id('replacement'), t.id('generation'), 'confirmed cleanup permits a fresh generation');
savepoint solve_before_claim;
select t.is('ainigma_function_owner', $$select generation_id from private.submit_managed_task_answer(
  t.id('participant'), t.id('task'), t.ref('flag'), 'early-solve')$$, t.id('generation'),
  'the previous verifier remains usable while a replacement is queued');
select t.row_count('private.task_generation_operations',
  jsonb_build_object('generation_id', t.id('replacement'), 'status', 'cancelled'),
  1, 'a solve also cancels the queued replacement delivery');
rollback to savepoint solve_before_claim;
select t.claim_managed_build('replacement', t.id('replacement'));
select t.complete_managed_build('replacement', repeat('c', 64),
  jsonb_build_object('flag', t.ref('flag')), t.id('pepper'));
select extensions.ok((select original.expected_digest = replacement.expected_digest
  from private.task_verifiers original cross join private.task_verifiers replacement
  where original.generation_id = t.id('generation') and replacement.generation_id = t.id('replacement')),
  'rebuilding with a stable flag preserves its verifier across generations');
select t.use_managed_worker('worker');
select t.remember('replacement-operation', result->>'operation_id'),
  t.remember('replacement-lease', result->'claim'->>'provision_lease_token')
from t.rows('ainigma_instance_worker',
  $$select * from private.claim_next_task_work(t.id('process'), 'provision_instance')$$) as result;
select t.is('ainigma_instance_worker', $$select image_digest from private.get_task_instance_input(
  t.id('replacement-operation'), t.id('replacement-lease'))$$,
  repeat('c', 64), 'replacement provisioning uses its own committed build');
rollback to savepoint replace_instance;

-- A separate participant runs a weighted task through the same provisioner.
select t.remember('parts-generation', t.value('ainigma_function_owner',
  $$select t.request_managed('other', 'parts', 'parts-request')$$));
select t.is('ainigma_function_owner', $$select t.request_managed('other', 'parts', 'parts-request')$$,
  t.id('parts-generation'),
  'the same request reuses the whole generation');
select t.claim_managed_build('parts', t.id('parts-generation'));
select t.act('ainigma_artifact_builder', $$select private.register_generated_task_verifier(
  t.id('parts-build-operation'), t.id('parts-build-lease'), 'first', t.ref('first'), t.id('pepper'))$$);
select t.denied('ainigma_artifact_builder', $$select private.complete_task_artifact_build(
  t.id('parts-build-operation'), t.id('parts-build-lease'), 'sha256:' || repeat('b', 64), repeat('b', 64))$$,
  'PT409', 'task_verifiers_incomplete', 'the build cannot publish an image with an incomplete verifier set');
select t.act('ainigma_artifact_builder', $$select private.register_generated_task_verifier(
  t.id('parts-build-operation'), t.id('parts-build-lease'), 'second', t.ref('second'), t.id('pepper'))$$);
select t.denied('ainigma_artifact_builder', $$select private.complete_task_artifact_build(
  t.id('parts-build-operation'), t.id('parts-build-lease'), 'sha256:' || repeat('a', 64), repeat('a', 64))$$,
  'PT409', 'managed_image_reused', 'a new build cannot reuse the image committed for another managed generation');
select t.row_count('private.task_instance_images', jsonb_build_object('generation_id', t.id('parts-generation')),
  0, 'a failed build completion does not expose an image');
select t.complete_managed_build('parts', repeat('b', 64),
  jsonb_build_object('first', t.ref('first'), 'second', t.ref('second')), t.id('pepper'));
select t.row_count('private.task_verifiers', jsonb_build_object('generation_id', t.id('parts-generation')),
  2, 'one verifier is committed for each stage');
select t.use_managed_worker('worker');
select t.remember('parts-operation', result->>'operation_id'),
  t.remember('parts-token', result->'claim'->>'provision_lease_token'),
  t.remember('parts-instance', result->'claim'->>'instance_id'),
  t.remember('parts-incarnation', result->'claim'->>'instance_incarnation')
from t.rows('ainigma_instance_worker',
  $$select * from private.claim_next_task_work(t.id('process'), 'provision_instance')$$) as result;
select t.is_json('ainigma_instance_worker', $$select to_jsonb(input) - 'deadline_epoch'
  from private.get_task_instance_input(t.id('parts-operation'), t.id('parts-token')) input$$,
  jsonb_build_object('image_ref', 'sha256:' || repeat('b', 64), 'image_digest', repeat('b', 64)),
  'weighted tasks also expose only image coordinates and the deadline to the instance worker');
select t.act('ainigma_instance_worker', $$select private.complete_task_instance_provision(
  t.id('parts-operation'), t.id('parts-token'), t.id('parts-instance'), t.id('parts-incarnation'), 'parts-instance')$$);

select t.denied('ainigma_function_owner', $$select * from private.submit_managed_task_answer(
  t.id('other'), t.id('parts'), t.ref('first'), 'no-stage')$$,
  'PT400', 'answer_stage_required', 'the single-stage API cannot guess the intended stage');
select t.denied('ainigma_function_owner', $$select * from private.submit_managed_task_answer(
  t.id('other'), t.id('parts'), t.ref('first'), 'unknown-stage', 'unknown')$$,
  'PT404', 'task_stage_not_found', 'an answer must name a published stage');
savepoint missing_verifier;
delete from private.task_verifiers where generation_id = t.id('parts-generation') and stage_key = 'second';
select t.denied('ainigma_function_owner', $$select * from private.submit_managed_task_answer(
  t.id('other'), t.id('parts'), t.ref('second'), 'missing-verifier', 'second')$$,
  'PT503', 'task_verifier_unavailable', 'a stage with no verifier returns an availability failure');
select t.row_count('private.task_submissions', jsonb_build_object('generation_id', t.id('parts-generation')),
  0, 'a verifier failure leaves the attempt unrecorded');
rollback to savepoint missing_verifier;
select t.returns('ainigma_function_owner', $$select verdict, attempt_number from private.submit_managed_task_answer(
  t.id('other'), t.id('parts'), t.ref('second'), 'parts-cross', 'first')$$,
  '{"verdict":"incorrect","attempt_number":1}', 'an otherwise valid flag cannot solve another stage');
select t.returns('ainigma_function_owner', $$select verdict, points_awarded_numerator, points_awarded_denominator
  from private.submit_managed_task_answer(t.id('other'), t.id('parts'), t.ref('first'), 'parts-first', 'first')$$,
  '{"verdict":"correct","points_awarded_numerator":"30","points_awarded_denominator":"1"}',
  'the first stage earns its weighted share');
select t.denied('ainigma_function_owner', $$select * from private.submit_managed_task_answer(
  t.id('other'), t.id('parts'), t.ref('first'), 'parts-first', 'second')$$,
  'PT409', 'submission_idempotency_conflict', 'a retry cannot switch stages');
select t.is('ainigma_function_owner', $$select points_awarded_numerator from private.submit_managed_task_answer(
  t.id('other'), t.id('parts'), t.ref('first'), 'parts-repeat', 'first')$$,
  '0', 'a second submission of the solved stage earns no credit');
select t.lives('ainigma_function_owner', $$select * from private.issue_managed_ingress_ticket(
  t.id('other'), t.id('parts'), t.id('issuer'), clock_timestamp() + interval '1 minute')$$,
  'partial credit keeps the instance available for ingress');

savepoint replace_parts;
select t.act('ainigma_instance_worker', $$select private.report_task_instance_lost(
  t.id('process'), t.id('parts-instance'), t.id('parts-incarnation'))$$);
select t.remember('parts-cleanup', result->>'operation_id'),
  t.remember('parts-cleanup-token', result->'claim'->>'lease_token')
from t.rows('ainigma_instance_worker',
  $$select * from private.claim_next_task_work(t.id('process'), 'cleanup_instance')$$) as result;
select t.act('ainigma_instance_worker', $$select private.complete_task_instance_cleanup(
  t.id('parts-cleanup'), t.id('parts-cleanup-token'), t.id('parts-instance'), t.id('parts-incarnation'))$$);
select t.remember('rotated-pepper', private.register_task_verifier_pepper(
  vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex')))::text);
select t.remember('parts-replacement', t.value('ainigma_function_owner',
  $$select t.request_managed('other', 'parts', 'parts-replace')$$));
select extensions.isnt(t.id('parts-replacement'), t.id('parts-generation'),
  'cleaning up a weighted task allows a fresh generation');
select t.claim_managed_build('parts-replacement', t.id('parts-replacement'));
select t.denied('ainigma_artifact_builder', $$select private.register_generated_task_verifier(
  t.id('parts-replacement-build-operation'), t.id('parts-replacement-build-lease'),
  'second', t.ref('first'), t.id('rotated-pepper'))$$,
  'PT409', 'managed_flag_changed', 'rotating the verifier pepper does not let a replacement change a stage flag');
select t.complete_managed_build('parts-replacement', repeat('d', 64),
  jsonb_build_object('first', t.ref('first'), 'second', t.ref('second')), t.id('rotated-pepper'));
select t.row_count('private.task_verifiers', jsonb_build_object('generation_id', t.id('parts-generation'),
  'pepper_key_id', t.id('pepper')), 2, 'previous stage verifiers remain tied to their original pepper');
select t.row_count('private.task_verifiers', jsonb_build_object('generation_id', t.id('parts-replacement'),
  'pepper_key_id', t.id('rotated-pepper')), 2, 'a replacement registers all stage verifiers with the new pepper');
rollback to savepoint replace_parts;

select t.is('ainigma_function_owner', $$select points_awarded_numerator from private.submit_managed_task_answer(
  t.id('other'), t.id('parts'), t.ref('second'), 'parts-second', 'second')$$,
  '90', 'the last stage earns the remaining credit');
select t.is('ainigma_function_owner', $$select points_awarded_numerator from private.submit_managed_task_answer(
  t.id('other'), t.id('parts'), t.ref('first'), 'parts-first', 'first')$$,
  '30', 'a matching replay after completion returns its original award');
select t.row_count('private.task_score_events', jsonb_build_object('task_id', t.id('parts')),
  2, 'only one score event per stage survives retries');
select t.row_count('private.task_submission_answers', jsonb_build_object('task_id', t.id('parts')),
  0, 'neither correct nor incorrect stage flags are retained');
select t.row_count('private.task_instances', jsonb_build_object('instance_id', t.id('parts-instance'), 'state', 'cleanup_pending'),
  1, 'completion starts cleanup only after the final stage');
select t.denied('ainigma_function_owner', $$select * from private.issue_managed_ingress_ticket(
  t.id('other'), t.id('parts'), t.id('issuer'), clock_timestamp() + interval '1 minute')$$,
  'PT404', 'instance_not_available', 'completion prevents further ingress');

savepoint expired_window;
update private.managed_participants set deadline = clock_timestamp() - interval '1 second'
where profile_id = t.id('participant');
select t.denied('ainigma_function_owner', $$select * from private.submit_managed_task_answer(
  t.id('participant'), t.id('task'), t.ref('flag'), 'late-attempt')$$,
  'PT409', 'task_deadline_closed', 'the managed deadline takes effect independently of a closure job');
rollback to savepoint expired_window;

savepoint missing_key;
select private.register_task_verifier_pepper(vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex')));
delete from vault.secrets where id = (
  select vault_secret_id from private.task_verifier_peppers where pepper_key_id = t.id('pepper'));
select t.denied('ainigma_function_owner', $$select * from private.submit_managed_task_answer(
  t.id('participant'), t.id('task'), 'wrong', 'attempt-1')$$, 'PT503', 'task_verifier_unavailable',
  'missing verification material never consumes an attempt');
rollback to savepoint missing_key;
select t.returns('ainigma_function_owner', $$select verdict, attempt_number from private.submit_managed_task_answer(
  t.id('participant'), t.id('task'), upper(t.ref('flag')), 'attempt-1')$$,
  '{"verdict":"incorrect","attempt_number":1}', 'managed answers are case-sensitive');
savepoint throttle;
select t.act('ainigma_function_owner', $$select * from private.submit_managed_task_answer(
  t.id('participant'), t.id('task'), 'wrong', 'second-wrong')$$);
select t.denied('ainigma_function_owner', $$select * from private.submit_managed_task_answer(
  t.id('participant'), t.id('task'), t.ref('flag'), 'attempt-2')$$,
  'PT429', 'task_request_rate_limited', 'the failed-answer limit rejects even a correct new guess');
select t.is('ainigma_function_owner', $$select attempt_number from private.submit_managed_task_answer(
  t.id('participant'), t.id('task'), upper(t.ref('flag')), 'attempt-1')$$,
  1, 'an authorized replay returns its original attempt without consuming budget');
rollback to savepoint throttle;
select t.returns('ainigma_function_owner', $$select verdict, points_awarded_numerator
  from private.submit_managed_task_answer(t.id('participant'), t.id('task'),
    E'\t ' || t.ref('flag') || E'\r\n', 'attempt-2')$$,
  '{"verdict":"correct","points_awarded_numerator":"100"}', 'surrounding ASCII whitespace is ignored');
select t.returns('ainigma_function_owner', $$select verdict, points_awarded_numerator
  from private.submit_managed_task_answer(t.id('participant'), t.id('task'), t.ref('flag'), 'attempt-3')$$,
  '{"verdict":"correct","points_awarded_numerator":"0"}', 'an already solved answer earns no more points');
select t.row_count('private.task_submission_answers', jsonb_build_object('profile_id', t.id('participant')),
  0, 'managed answers are never written to retention storage');
select t.row_count('private.task_score_events', jsonb_build_object('profile_id', t.id('participant')),
  1, 'there is only one solve event');
select t.act('ainigma_function_owner',
  $$select private.close_managed_participant(t.id('offering'), t.id('participant'))$$);
select t.row_count('private.task_instances', jsonb_build_object('instance_id', t.id('instance'), 'state', 'cleanup_pending'),
  1, 'closure leaves durable cleanup pending');
select t.row_count('private.ingress_sessions', jsonb_build_object('session_id', t.id('session'), 'state', 'closing'),
  1, 'closure also terminates managed routing');

select * from extensions.finish();
rollback;
