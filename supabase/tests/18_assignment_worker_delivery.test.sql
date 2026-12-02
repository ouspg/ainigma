begin;
\ir fixtures/toolkit.sql
select extensions.no_plan();

-- Worker identities this suite registers, generated so none is hard-coded.
select t.remember(name, pg_catalog.gen_random_uuid()::text)
from unnest(array[
  'builder_host', 'builder_process', 'expired_reservation_process', 'instance_host', 'instance_process', 'replacement_process'
]) as name;

-- The Storage uploader presents a token naming the worker login it acts for.
select t.new_actor(
  'uploaderForLeaseHost', 'ainigma_artifact_storage_uploader', '{"worker_login": "postgres"}'
);
select t.new_actor(
  'uploaderForOtherHost', 'ainigma_artifact_storage_uploader', '{"worker_login": "another-builder"}'
);
select t.register_pepper();
select t.publish_assignments(array[
  'delivery-instance', 'delivery-static', 'delivery-other', 'delivery-other-instance',
  'delivery-download'
]);

-- An instance assignment must never sit in a group without a deadline: instance
-- provisioning and challenge connections are both refused without one. The rule
-- is database state, so it holds for publication, release advancement and
-- direct SQL rather than only for the caller that remembers to pass a deadline.
savepoint instance_deadline_invariant;
insert into private.assignment_groups (offering_id, group_key)
values ((select id from public.offerings where offering_key = (t.offering_row('a')).offering_key), 'delivery-no-deadline');
select extensions.throws_ok(
  $$update private.assignments
  set assignment_group_id = (select id from private.assignment_groups where group_key = 'delivery-no-deadline')
  where assignment_key = 'delivery-instance'$$,
  'PT400', 'instance_assignment_deadline_required',
  'an instance assignment cannot move into a group without a deadline');
select extensions.lives_ok(
  $$update private.assignments
  set assignment_group_id = (select id from private.assignment_groups where group_key = 'delivery-no-deadline')
  where assignment_key = 'delivery-static'$$,
  'a non-instance assignment may live in a group without a deadline');
select extensions.throws_ok(
  $$update private.assignment_groups set submission_deadline = null where group_key = 'delivery'$$,
  'PT400', 'instance_assignment_deadline_required',
  'the deadline instance assignments depend on cannot be removed');
select extensions.lives_ok(
  $$update private.assignment_groups set submission_deadline = submission_deadline + interval '1 day'
  where group_key = 'delivery'$$,
  'an instance assignment deadline stays extendable while it exists');
rollback to savepoint instance_deadline_invariant;
release savepoint instance_deadline_invariant;

select t.remember('assignment', t.assignment_id('delivery-instance')::text);
select t.remember('static', t.assignment_id('delivery-static')::text);
select t.remember('other', t.assignment_id('delivery-other')::text);
select t.remember('other_instance', t.assignment_id('delivery-other-instance')::text);
select t.remember('download_assignment', t.assignment_id('delivery-download')::text);
select t.is('memberCourseA',
  $$select workspace_state::text from public.get_my_assignment_workspace_status(t.id('assignment'))$$,
  'not_started', 'participant lab status starts without an infrastructure instance');
select t.remember('generation',
  t.value('memberCourseA', $$select generation_id::text from public.request_assignment_generation(
    t.id('assignment'), t.assignment_version('delivery-instance'), 'delivery-first')$$));
select t.is('memberCourseA',
  $$select workspace_state::text from public.get_my_assignment_workspace_status(t.id('assignment'))$$,
  'building', 'queued artifact work is exposed as preparing lab files');
select t.remember('download_generation',
  t.value('memberCourseA', $$select generation_id::text from public.request_assignment_generation(
    t.id('download_assignment'), t.assignment_version('delivery-download'), 'delivery-download-only')$$));
insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, host_label)
values (t.id('builder_host'), 'postgres', 'artifact_builder', 'delivery-builder');
select t.act('ainigma_artifact_builder',
  $$select private.start_worker_process(t.id('builder_process'))$$);
-- A deployed builder declares its contract on every claim. These lists stand in
-- for contracts that build every published version, nothing, an older patch,
-- the next major, or another track.
select t.remember('buildable', (
  select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    'track_key', version.track_key, 'assignment_key', version.assignment_key,
    'version', version.assignment_version))
  from private.assignment_versions as version)::text);
select t.remember('buildable_older', (
  select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    'track_key', version.track_key, 'assignment_key', version.assignment_key, 'version', '0.9.9'))
  from private.assignment_versions as version)::text);
select t.remember('buildable_next_major', (
  select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    'track_key', version.track_key, 'assignment_key', version.assignment_key, 'version', '2.0.0'))
  from private.assignment_versions as version)::text);
select t.remember('buildable_other_track', (
  select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    'track_key', 'another-track', 'assignment_key', version.assignment_key,
    'version', version.assignment_version))
  from private.assignment_versions as version)::text);
select t.is('ainigma_artifact_builder',
  $$select count(*)::integer from private.claim_next_assignment_work(
  t.id('builder_process'), 'build_assignment_artifact', 300, t.ref('buildable')::jsonb)$$,
  0, 'unsupported work is not delivered or consumed');
select t.denied('ainigma_artifact_builder',
  $$select private.claim_next_assignment_work(
  t.id('builder_process'), 'build_assignment_artifact')$$,
  'PT400', 'invalid_assignment_delivery_request', 'a build claim must declare its buildable versions');
select t.denied('ainigma_artifact_builder',
  $$select private.claim_next_assignment_work(
  t.id('builder_process'), 'build_assignment_artifact', 300,
  '[{"track_key":"x","assignment_key":"y","version":"1.0.0-rc.1"}]'::jsonb)$$,
  'PT400', 'invalid_assignment_delivery_request', 'declared versions use the assignment version grammar');
select t.denied('ainigma_artifact_builder',
  $$select private.claim_next_assignment_work(
  t.id('builder_process'), 'provision_instance')$$,
  'PT403', 'worker_capability_required', 'builder cannot dequeue instance provisioning');
select private.register_worker_assignment_support(t.id('builder_host'), 'instance');
select private.register_worker_assignment_support(t.id('builder_host'), 'artifact');
select t.is('ainigma_artifact_builder',
  $$select count(*)::integer from private.claim_next_assignment_work(
  t.id('builder_process'), 'build_assignment_artifact', 300, t.ref('buildable_older')::jsonb)$$,
  0, 'a builder never claims a version newer than its contract declares');
select t.is('ainigma_artifact_builder',
  $$select count(*)::integer from private.claim_next_assignment_work(
  t.id('builder_process'), 'build_assignment_artifact', 300, t.ref('buildable_next_major')::jsonb)$$,
  0, 'a new major does not build the previous major');
select t.is('ainigma_artifact_builder',
  $$select count(*)::integer from private.claim_next_assignment_work(
  t.id('builder_process'), 'build_assignment_artifact', 300, t.ref('buildable_other_track')::jsonb)$$,
  0, 'declared versions are scoped to their track');
select t.remember('build_op', result ->> 'operation_id'),
  t.remember('build_token', result -> 'claim' ->> 'lease_token')
from t.rows(
  'ainigma_artifact_builder',
  $$select * from private.claim_next_assignment_work(
    t.id('builder_process'), 'build_assignment_artifact', 300, t.ref('buildable')::jsonb)$$
) as result;
select t.is('ainigma_artifact_builder',
  $$select t.ref('build_op') <> ''$$, true, 'compatible builder discovers and claims queued work');
select t.returns('ainigma_artifact_builder',
  $$select source_ref is not null and image_ref is null as value_1,
    track_key
  from private.get_assignment_work_input(t.id('build_op'), t.id('build_token'))$$,
  jsonb_build_object('value_1', true, 'track_key', (t.offering_row('a')).definition_key),
  'builder loads compiler source from the pinned release; leased builder input identifies the authored track');
select t.denied('ainigma_artifact_builder',
  $$select private.register_assignment_generation_output(
  t.id('build_op'), t.id('build_token'),
  'Invalid-Key', 'instruction_data', null, null, null, null, null, '{}'::jsonb)$$,
  'PT400', 'invalid_assignment_output', 'worker output keys are validated before table constraints');
select t.denied('ainigma_artifact_builder',
  $$select private.register_assignment_generation_output(
  t.id('build_op'), t.id('build_token'),
  'unsafe-name', 'download', '../challenge.bin', 'application/octet-stream',
  private.assignment_download_object_name(t.id('generation'), 'unsafe-name', repeat('a',64)), repeat('a',64), 1)$$,
  'PT400', 'invalid_assignment_download_metadata',
  'worker download metadata is rejected at the RPC boundary');
select t.denied('ainigma_artifact_builder',
  $$select private.register_assignment_generation_output(
  t.id('build_op'), t.id('build_token'),
  'wrong-path', 'download', 'wrong-path.bin', 'application/octet-stream',
  'another/generation/object', repeat('a',64), 1)$$,
  'PT400', 'invalid_assignment_download',
  'builder cannot register a noncanonical or cross-generation object');
select t.denied('ainigma_artifact_builder',
  $$do $probe$
  declare
    v_index integer;
    v_key text;
  begin
    for v_index in 1..17 loop
      v_key := 'count-' || v_index;
      perform private.register_assignment_generation_output(
        t.id('build_op'), t.id('build_token'), v_key, 'download', v_key || '.bin',
        'application/octet-stream',
        private.assignment_download_object_name(t.id('generation'), v_key, repeat('b',64)),
        repeat('b',64), 0
      );
    end loop;
  end
  $probe$;$$,
  'PT400', 'assignment_download_count_exceeded',
  'the database independently enforces the per-generation download count limit');
select t.denied('ainigma_artifact_builder',
  $$do $probe$
  declare
    v_index integer;
    v_key text;
    v_size bigint;
  begin
    for v_index in 1..5 loop
      v_key := 'size-' || v_index;
      v_size := case when v_index <= 4 then 52428800 else 1 end;
      perform private.register_assignment_generation_output(
        t.id('build_op'), t.id('build_token'), v_key, 'download', v_key || '.bin',
        'application/octet-stream',
        private.assignment_download_object_name(t.id('generation'), v_key, repeat('c',64)),
        repeat('c',64), v_size
      );
    end loop;
  end
  $probe$;$$,
  'PT400', 'assignment_download_total_size_exceeded',
  'the database independently enforces the per-generation total size limit');
select t.is('uploaderForLeaseHost',
  $$select private.can_upload_assignment_download_object(
    'assignment-downloads', t.ref('generation') || '/binary/' || repeat('a',64)
  )$$,
  true, 'scoped Storage worker may upload for its actively claimed generation');
select t.is('uploaderForLeaseHost',
  $$select not private.can_upload_assignment_download_object(
    'assignment-downloads', t.ref('download_generation') || '/binary/' || repeat('a',64)
  )$$,
  true, 'Storage worker cannot upload for a generation it has not claimed');
select t.is('uploaderForOtherHost',
  $$select not private.can_upload_assignment_download_object(
    'assignment-downloads', t.ref('generation') || '/binary/' || repeat('a',64)
  )$$,
  true, 'signed worker identity must match the host that owns the build lease');
-- STORAGE_E2E_BUILD_CLAIM_READY
select t.act('ainigma_artifact_builder',
  $$select private.register_generated_assignment_verifier(t.id('build_op'),
  t.id('build_token'), 'answer', 'unique-flag', t.id('pepper'))$$);
select t.remember('download_output',
  t.value('ainigma_artifact_builder', $$select private.register_assignment_generation_output(
    t.id('build_op'), t.id('build_token'),
    'binary', 'download', 'challenge.bin', 'application/octet-stream',
    private.assignment_download_object_name(t.id('generation'), 'binary', repeat('a',64)), repeat('a',64), 123)::text$$));
select t.remember('second_download_output',
  t.value('ainigma_artifact_builder', $$select private.register_assignment_generation_output(
    t.id('build_op'), t.id('build_token'),
    'starter', 'download', 'starter.zip', 'application/zip',
    private.assignment_download_object_name(t.id('generation'), 'starter', repeat('c',64)), repeat('c',64), 456)::text$$));
select t.remember('instruction_output',
  t.value('ainigma_artifact_builder', $$select private.register_assignment_generation_output(
    t.id('build_op'), t.id('build_token'),
    'parameters', 'instruction_data', null, null, null, null, null, '{"port":1234}')::text$$));
select t.lives('ainigma_artifact_builder',
  $$select private.register_assignment_generation_output(t.id('build_op'),
  t.id('build_token'), 'parameters', 'instruction_data',
  null, null, null, null, null, '{"port":1234}')$$,
  'identical output registration is idempotent');
select t.denied('ainigma_artifact_builder',
  $$select private.register_assignment_generation_output(t.id('build_op'),
  t.id('build_token'), 'parameters', 'instruction_data',
  null, null, null, null, null, '{"port":9999}')$$,
  'PT409', 'assignment_output_conflict', 'published output metadata cannot be replaced');
select t.denied('ainigma_artifact_builder',
  $$do $probe$ begin
    perform private.complete_assignment_artifact_build(t.id('build_op'),
      t.id('build_token'), 'private-image://vm-image', repeat('b',64));
    raise exception 'rollback completion';
  end $probe$;$$,
  'P0001', 'rollback completion', 'completion can roll back with its transaction');
select extensions.is(
  (select count(*)::integer from pgmq.q_build_assignment_artifact
  where message->>'operation_id' = t.ref('build_op')),
  1, 'rolled-back completion retains its delivery');
select extensions.is(
  (select status::text from private.assignment_generation_operations
  where operation_id = t.id('build_op')),
  'claimed', 'rolled-back completion retains its domain lease');
select t.act('ainigma_artifact_builder',
  $$select private.complete_assignment_artifact_build(t.id('build_op'),
  t.id('build_token'), 'private-image://vm-image', repeat('b',64))$$);
select t.remember('download_build_op', result ->> 'operation_id'),
  t.remember('download_build_token', result -> 'claim' ->> 'lease_token')
from t.rows(
  'ainigma_artifact_builder',
  $$select * from private.claim_next_assignment_work(
    t.id('builder_process'), 'build_assignment_artifact', 300, t.ref('buildable')::jsonb
  )$$
) as result;
select t.is('ainigma_artifact_builder',
  $$select generation_id::text from private.get_assignment_work_input(
    t.id('download_build_op'), t.id('download_build_token')
  )$$,
  t.ref('download_generation'), 'the second build claim is the download-only generation');
select t.denied('ainigma_artifact_builder',
  $$select private.complete_assignment_artifact_build(
  t.id('download_build_op'),
  t.id('download_build_token'),
  'artifact://download-only', repeat('e',64))$$,
  'PT409', 'assignment_download_output_required',
  'download-only generation cannot complete with zero downloads');
select t.remember('download_only_first',
  t.value('ainigma_artifact_builder', $$select private.register_assignment_generation_output(
    t.id('download_build_op'),
    t.id('download_build_token'),
    'archive', 'download', 'assignment.tar.gz', 'application/gzip',
    private.assignment_download_object_name(t.id('download_generation'), 'archive', repeat('e',64)), repeat('e',64), 100)::text$$));
select t.remember('download_only_second',
  t.value('ainigma_artifact_builder', $$select private.register_assignment_generation_output(
    t.id('download_build_op'),
    t.id('download_build_token'),
    'notes', 'download', 'README.txt', 'text/plain',
    private.assignment_download_object_name(t.id('download_generation'), 'notes', repeat('f',64)), repeat('f',64), 200)::text$$));
select t.act('ainigma_artifact_builder',
  $$select private.complete_assignment_artifact_build(
    t.id('download_build_op'), t.id('download_build_token'), 'artifact://download-only',
    repeat('e',64)
  )$$);

-- Storage boundary. The participant's download is served only through the
-- Storage policy; each probe below tries to reach it some other way.
savepoint storage_download_boundary;
create function t.read_object(p_operation text, p_bucket text, p_name text)
returns setof jsonb language plpgsql security invoker set search_path = ''
as $function$
begin
  perform pg_catalog.set_config('storage.operation', coalesce(p_operation, ''), true);
  return query select pg_catalog.to_jsonb(object) - 'metadata' from storage.objects as object
  where object.bucket_id = p_bucket and object.name = p_name;
end;
$function$;
select t.remember('download_object',
  private.assignment_download_object_name(t.id('download_generation'), 'archive', repeat('e', 64)));
insert into storage.objects (bucket_id, name) values ('assignment-downloads', t.ref('download_object'));
-- Browsers cannot call the check themselves (no USAGE on private); they reach
-- it only through the Storage policy, so every probe reads through the policy.
select t.visible_only(
  $$select * from t.read_object('object.get_authenticated', 'assignment-downloads', t.ref('download_object'))$$,
  array['memberCourseA', 'service_role'], 'the Storage read policy admits only the owning participant');
select t.visible_only(
  $$select 1 where private.can_download_assignment_object('assignment-downloads', t.ref('download_object'))$$,
  '{}', 'no browser or worker role can call the download check directly');
select t.visible_only(
  $$select * from t.read_object(null, 'assignment-downloads', t.ref('download_object'))$$,
  array['service_role'], 'outside a Storage read operation the object is invisible to browsers');
select t.visible_only(
  $$select * from t.read_object('object.list', 'assignment-downloads', t.ref('download_object'))$$,
  array['service_role'], 'listing is not a download operation');
insert into storage.buckets (id, name, public) values ('download-boundary-other', 'download-boundary-other', false);
insert into storage.objects (bucket_id, name)
select 'assignment-downloads', variant
from unnest(array[upper(t.ref('download_object')), t.ref('download_object') || '/',
  './' || t.ref('download_object'), replace(t.ref('download_object'), '/archive/', '/notes/'),
  split_part(t.ref('download_object'), '/', 1) || '/archive/' || repeat('0', 64)]) as variant
union all select 'download-boundary-other', t.ref('download_object');
select t.visible_only(
  $$select object.* from storage.objects as source
    cross join lateral t.read_object('object.get_authenticated', source.bucket_id, source.name) as object
    where source.name <> t.ref('download_object') and source.bucket_id = 'assignment-downloads'
      and split_part(source.name, '/', 1) ilike split_part(t.ref('download_object'), '/', 1)$$,
  array['service_role'], 'no altered object name, not even the sibling download, is served');
select t.visible_only(
  $$select * from t.read_object('object.get_authenticated', 'download-boundary-other', t.ref('download_object'))$$,
  array['service_role'], 'the same object name in another bucket is not a download');
select t.visible_only(
  $$update storage.objects set name = name || '.copy'
    where bucket_id = 'assignment-downloads' and name = t.ref('download_object') returning id$$,
  array['service_role'], 'no browser or worker role can rename a download');
select t.visible_only(
  $$insert into storage.objects (bucket_id, name)
    values ('assignment-downloads', split_part(t.ref('download_object'), '/', 1) || '/forged/' || repeat('1', 64))
    returning id$$,
  array['service_role'], 'only the service role can place an object outside an active build lease');
-- Each loss of standing ends the download.
savepoint download_standing;
select t.act('ainigma_maintenance', $$select private.transition_offering_membership(t.offering_id('a'),
  t.profile('memberCourseA'), 'participant', 'suspended', t.profile('owner'), 'download boundary')$$);
select t.visible_only(
  $$select * from t.read_object('object.get_authenticated', 'assignment-downloads', t.ref('download_object'))$$,
  array['service_role'], 'a suspended participant can no longer download');
rollback to savepoint download_standing;
update public.offerings set status = 'archived' where id = t.offering_id('a');
select t.visible_only(
  $$select * from t.read_object('object.get_authenticated', 'assignment-downloads', t.ref('download_object'))$$,
  array['service_role'], 'an archived offering serves no downloads');
rollback to savepoint download_standing;
update private.assignments set availability = 'disabled' where id = t.id('download_assignment');
select t.visible_only(
  $$select * from t.read_object('object.get_authenticated', 'assignment-downloads', t.ref('download_object'))$$,
  array['service_role'], 'a disabled assignment serves no downloads');
rollback to savepoint storage_download_boundary;
release savepoint storage_download_boundary;
select extensions.is(
  (select count(*)::integer from pgmq.q_build_assignment_artifact
  where message->>'operation_id' = t.ref('build_op')),
  0, 'builder completion removes the live delivery');
select extensions.is(
  (select count(*)::integer from pgmq.a_build_assignment_artifact
  where message->>'operation_id' = t.ref('build_op')),
  1, 'builder completion archives its delivery');
select t.is('uploaderForLeaseHost',
  $$select not private.can_upload_assignment_download_object(
    'assignment-downloads', t.ref('generation') || '/binary/' || repeat('a',64)
  )$$,
  true, 'Storage upload authority ends when the build lease is completed');
select t.denied('ainigma_artifact_builder',
  $$select private.register_assignment_generation_output(
  t.id('build_op'), t.id('build_token'),
  'late-download', 'download', 'late.bin', 'application/octet-stream',
  'private-object://late.bin', repeat('d',64), 1)$$,
  'PT404', 'assignment_work_not_found', 'build completion seals the worker-declared output set');
select t.is('memberCourseA',
  $$select workspace_state = 'ready' and not has_instance
  from public.get_my_assignment_workspace_status(t.id('download_assignment'))$$,
  true, 'a completed download-only generation is ready without a remote instance');
select t.is('memberCourseA',
  $$select jsonb_agg(
    jsonb_build_object('key', output_key, 'name', download_name, 'media_type', media_type) order by output_key
  ) from public.get_my_assignment_outputs(t.id('download_assignment')) where output_kind = 'download'$$,
  '[{"key":"archive","name":"assignment.tar.gz","media_type":"application/gzip"},
    {"key":"notes","name":"README.txt","media_type":"text/plain"}]'::jsonb,
  'download-only output metadata supports multiple named files');
select t.is('memberCourseA',
  $$select object_ref from public.get_my_assignment_download(
  t.id('download_assignment'),
  t.id('download_only_first'))$$,
  t.ref('download_generation') || '/archive/' || repeat('e',64),
  'download-only output can be resolved after generation readiness');
select t.denied('memberCourseA',
  $$select * from public.get_my_assignment_download(
  t.id('assignment'),
  t.id('download_only_first'))$$,
  'PT404', 'assignment_output_not_found',
  'download resolution binds the output to the assignment route');
select t.is('memberCourseA',
  $$select has_instance
  from public.get_my_assignment_workspace_status(t.id('assignment'))$$,
  true, 'the combined generation identifies that it also has a remote instance');
select t.is('memberCourseA',
  $$select workspace_state::text from public.get_my_assignment_workspace_status(t.id('assignment'))$$,
  'waiting_for_capacity',
  'a built instance generation waiting for a worker is exposed as waiting for capacity');
select t.is('memberCourseA',
  $$select count(*)::integer from public.get_my_assignment_outputs(t.id('assignment'))$$, 0,
  'outputs remain hidden until the instance is ready');
select t.denied('memberCourseA',
  $$select * from public.get_my_assignment_download(
  t.id('assignment'),
  t.id('download_output'))$$,
  'PT404', 'assignment_output_not_found',
  'the first download cannot be resolved before instance readiness');
select t.denied('memberCourseA',
  $$select * from public.get_my_assignment_download(
  t.id('assignment'),
  t.id('second_download_output'))$$,
  'PT404', 'assignment_output_not_found',
  'the second download cannot be resolved before instance readiness');
update private.worker_hosts set database_login_role = 'delivery-builder-login'
where worker_host_id = t.id('builder_host');
insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, offering_id, host_label)
values (
  t.id('instance_host'),
  'postgres',
  'instance_worker',
  (select id from public.offerings where offering_key = (t.offering_row('a')).offering_key),
  'delivery-instance'
);
select private.register_worker_assignment_support(t.id('instance_host'), 'instance');
select t.act('ainigma_instance_worker',
  $$select private.start_worker_process(t.id('instance_process'))$$);
select t.remember('instance_op', result ->> 'operation_id'),
  t.remember('instance_token', result -> 'claim' ->> 'provision_lease_token'),
  t.remember('instance_token_old', result -> 'claim' ->> 'provision_lease_token'),
  t.remember('instance', result -> 'claim' ->> 'instance_id'),
  t.remember('incarnation', result -> 'claim' ->> 'instance_incarnation')
from t.rows(
  'ainigma_instance_worker',
  $$select * from private.claim_next_assignment_work(t.id('instance_process'), 'provision_instance')$$
) as result;
select t.is('ainigma_instance_worker',
  $$select image_ref from private.get_assignment_work_input(
  t.id('instance_op'), t.id('instance_token'))$$,
  'private-image://vm-image', 'instance worker consumes the committed builder image');
select t.denied('ainigma_instance_worker',
  $$select private.get_assignment_work_input(
  t.id('build_op'), t.id('build_token'))$$,
  'PT404', 'assignment_work_not_found', 'instance worker cannot use a builder lease');
select t.act('ainigma_instance_worker',
  $$select private.renew_assignment_instance_provision(t.id('instance_op'),
  t.id('instance_token'), 300)$$);
select extensions.ok(
  (select vt > clock_timestamp() from pgmq.q_provision_instance
  where message->>'operation_id' = t.ref('instance_op')),
  'domain renewal extends PGMQ visibility');
-- A replacement process on the same worker host fences the predecessor and
-- recovers its still-invisible delivery immediately. It must not wait for the
-- predecessor's five-minute PGMQ visibility timeout.

select t.act('ainigma_instance_worker',
  $$select private.start_worker_process(t.id('replacement_process'))$$);
select t.replace('instance_token', result -> 'claim' ->> 'provision_lease_token')
from t.rows(
  'ainigma_instance_worker',
  $$select * from private.claim_next_assignment_work(
    t.id('replacement_process'), 'provision_instance'
  )$$
) as result;
select t.is('ainigma_instance_worker',
  $$select t.ref('instance_token') <> t.ref('instance_token_old')$$, true,
  'a new host-local process generation immediately reclaims the fenced provision delivery');
select t.denied('ainigma_instance_worker',
  $$select private.renew_assignment_instance_provision(
    t.id('instance_op'), t.id('instance_token_old'), 300
  )$$,
  'PT409', 'assignment_operation_lease_conflict',
  'the predecessor lease token is fenced after recovery');
-- Expiry during an active lease is a terminal provision failure, not a
-- process fence. Its cleanup delivery must be ready before the RPC returns.
savepoint expired_active_provision;
update private.assignment_instances
set authorized_at = clock_timestamp() - interval '2 minutes',
    provisioning_deadline_at = clock_timestamp() - interval '1 second'
where instance_id = t.id('instance');
select t.denied('ainigma_instance_worker',
  $$select private.complete_assignment_instance_provision(
  t.id('instance_op'),
  t.id('instance_token'),
  t.id('instance'),
  t.id('incarnation'), 'provider-delivery')$$,
  'PT409', 'instance_provisioning_deadline_expired',
  'an active provision reports its hard deadline separately from fencing');
select t.act('ainigma_instance_worker',
  $$select private.fail_assignment_instance_provision(
  t.id('instance_op'),
  t.id('instance_token'),
  t.id('instance'),
  t.id('incarnation'),
  'instance_provisioning_deadline_expired')$$);
select extensions.ok(
  (select state = 'cleanup_pending' from private.assignment_instances
   where instance_id = t.id('instance'))
  and exists (select 1 from pgmq.a_provision_instance
              where message->>'operation_id' = t.ref('instance_op'))
  and exists (select 1 from private.assignment_instance_control_operations as control
              join pgmq.q_cleanup_instance as message
                on message.message->>'control_operation_id' = control.control_operation_id::text
              where control.instance_id = t.id('instance')
                and message.vt <= clock_timestamp() + interval '5 seconds'),
  'failed provision archives its delivery and queues immediate cleanup');
rollback to savepoint expired_active_provision;
release savepoint expired_active_provision;

-- A replacement worker must never receive an already expired reservation.
savepoint expired_reclaimed_provision;
update private.assignment_instances
set authorized_at = clock_timestamp() - interval '2 minutes',
    provisioning_deadline_at = clock_timestamp() - interval '1 second'
where instance_id = t.id('instance');
select t.act('ainigma_instance_worker',
  $$select private.start_worker_process(t.id('expired_reservation_process'))$$);
select t.is('ainigma_instance_worker',
  $$select count(*)::integer from private.claim_next_assignment_work(
  t.id('expired_reservation_process'), 'provision_instance')$$,
  0, 'replacement worker receives no expired provision');
select extensions.ok(
  (select state = 'cleanup_pending' from private.assignment_instances
   where instance_id = t.id('instance'))
  and (select status = 'failed' from private.assignment_generation_operations
       where operation_id = t.id('instance_op'))
  and exists (select 1 from pgmq.a_provision_instance
              where message->>'operation_id' = t.ref('instance_op'))
  and exists (select 1 from private.assignment_instance_control_operations as control
              join pgmq.q_cleanup_instance as message
                on message.message->>'control_operation_id' = control.control_operation_id::text
              where control.instance_id = t.id('instance')
                and message.vt <= clock_timestamp() + interval '5 seconds'),
  'expired reclaim atomically fails provision, archives delivery and queues cleanup');
rollback to savepoint expired_reclaimed_provision;
release savepoint expired_reclaimed_provision;

-- However a provisioning lab ends, its provision ends with it, and the worker
-- holding it learns that apart from a lost lease: the lab's cleanup owns the
-- sandbox from here.
savepoint ended_provision;
select t.is('memberCourseA',
  $$select control_kind::text || '/' || control_status::text
  from public.request_assignment_instance_stop(t.id('instance'), 'provisioning-stop')$$,
  'stop/queued', 'a participant can stop a lab that is still provisioning');
select extensions.ok(
  (select status = 'cancelled' from private.assignment_generation_operations
   where operation_id = t.id('instance_op'))
  and (select count(*) = 1 and bool_and(message.vt <= clock_timestamp())
       from private.assignment_instance_control_operations as control
       join pgmq.q_cleanup_instance as message
         on message.message->>'control_operation_id' = control.control_operation_id::text
       where control.instance_id = t.id('instance') and control.status = 'queued'),
  'the stop ends the provision and makes the lab''s one cleanup due now');
select t.denied('ainigma_instance_worker', $$select private.renew_assignment_instance_provision(t.id('instance_op'), t.id('instance_token'), 300)$$,
  'PT409', 'instance_provision_superseded', 'renewing the provision of a stopped lab is not a lost lease');
select t.denied('ainigma_instance_worker', $$select private.complete_assignment_instance_provision(t.id('instance_op'), t.id('instance_token'),
    t.id('instance'), t.id('incarnation'), 'provider-delivery')$$,
  'PT409', 'instance_provision_superseded', 'a stopped lab never becomes ready');
select t.denied('ainigma_instance_worker',
  $$select private.fail_assignment_instance_provision(t.id('instance_op'), t.id('instance_token'),
    t.id('instance'), t.id('incarnation'), 'late failure')$$,
  'PT409', 'instance_provision_superseded', 'nor is its provision failed afterwards');
select t.denied('ainigma_instance_worker',
  $$select private.renew_assignment_instance_provision(t.id('instance_op'), t.id('instance_token_old'), 300)$$,
  'PT409', 'assignment_operation_lease_conflict', 'only the holder of the provision learns it was superseded');
rollback to savepoint ended_provision;
update private.assignment_participant_states set generation_locked_at = clock_timestamp()
where profile_id = t.profile('memberCourseA') and assignment_id = t.id('assignment');
select t.denied('ainigma_instance_worker', $$select private.complete_assignment_instance_provision(t.id('instance_op'), t.id('instance_token'),
    t.id('instance'), t.id('incarnation'), 'provider-delivery')$$,
  'PT409', 'instance_provision_superseded', 'completing the assignment ends the provision of its lab');
rollback to savepoint ended_provision;
update public.offerings set status = 'archived' where id = t.offering_id('a');
select t.denied('ainigma_instance_worker', $$select private.renew_assignment_instance_provision(t.id('instance_op'), t.id('instance_token'), 300)$$,
  'PT409', 'instance_provision_superseded', 'archiving the offering ends the provision of its labs');
rollback to savepoint ended_provision;
select t.act('ainigma_maintenance', $$select private.transition_offering_membership(t.offering_id('a'),
  t.profile('memberCourseA'), 'participant', 'suspended', t.profile('owner'), 'provisioning revocation')$$);
select t.denied('ainigma_instance_worker', $$select private.renew_assignment_instance_provision(t.id('instance_op'), t.id('instance_token'), 300)$$,
  'PT409', 'instance_provision_superseded', 'revoking a participant ends the provision of their lab');
rollback to savepoint ended_provision;
release savepoint ended_provision;
select t.is('memberCourseA',
  $$select workspace_state::text from public.get_my_assignment_workspace_status(t.id('assignment'))$$,
  'provisioning', 'a claimed instance operation is exposed as starting the lab environment');
select t.act('ainigma_instance_worker',
  $$select private.complete_assignment_instance_provision(t.id('instance_op'),
  t.id('instance_token'), t.id('instance'),
  t.id('incarnation'), 'provider-delivery')$$);
select extensions.is(
  (select count(*)::integer from pgmq.a_provision_instance
  where message->>'operation_id' = t.ref('instance_op')),
  1, 'readiness archives the instance delivery atomically');
select extensions.ok(
  exists (
  select 1
  from private.assignment_instance_control_operations as control
  join pgmq.q_cleanup_instance as message
    on message.message->>'control_operation_id' = control.control_operation_id::text
  where control.instance_id = t.id('instance')
    and control.status = 'queued'
    and message.vt > clock_timestamp()
),
  'readiness creates one delayed durable cleanup event');
select t.remember('activity_event',
  (
    select activity.event_id::text
    from private.participant_activity_events as activity
    where activity.generation_id = t.id('generation')
  ));
select extensions.ok(t.ref('activity_event') <> '',
  'instance readiness records one durable participant activity event');
select extensions.ok(
  exists (
    select 1
    from realtime.messages as message
    where message.topic = 'user:' || t.user_id('memberCourseA')::text
      and message.extension = 'broadcast'
      and message.event = 'activity_changed'
      and message.private
      and (message.payload ->> 'event_id')::bigint = t.ref('activity_event')::bigint
  ),
  'instance readiness emits a private Database Broadcast wake-up signal');
select t.is('memberCourseA',
  $$select workspace_state::text from public.get_my_assignment_workspace_status(t.id('assignment'))$$,
  'ready', 'a ready instance is exposed as ready to connect');
-- A lab whose VM died: only the owning host's current process may report it,
-- and the report makes its scheduled cleanup due at once.
savepoint lost_instance;
select t.denied('ainigma_instance_worker',
  $$select private.report_assignment_instance_lost(
    t.id('instance_process'), t.id('instance'), t.id('incarnation'))$$,
  'PT409', 'worker_process_fenced', 'a fenced process cannot report a lab lost');
select t.is('ainigma_instance_worker',
  $$select private.report_assignment_instance_lost(
    t.id('replacement_process'), t.id('instance'), pg_catalog.gen_random_uuid())::text$$,
  'false', 'a sandbox of another incarnation belongs to no open lab');
select t.is('ainigma_instance_worker',
  $$select private.report_assignment_instance_lost(
    t.id('replacement_process'), t.id('instance'), t.id('incarnation'))::text$$,
  'true', 'the owning process reports a lost lab, which still owns its sandbox');
select t.is('ainigma_instance_worker',
  $$select private.report_assignment_instance_lost(
    t.id('replacement_process'), t.id('instance'), t.id('incarnation'))::text$$,
  'true', 'repeating the report is harmless');
select extensions.ok(
  (select state = 'cleanup_pending' from private.assignment_instances
   where instance_id = t.id('instance'))
  and (select count(*) = 1 and bool_and(vt <= clock_timestamp()) from pgmq.q_cleanup_instance
       where message->>'instance_id' = t.ref('instance')),
  'a lost lab gets exactly one cleanup delivery, due now');
rollback to savepoint lost_instance;
release savepoint lost_instance;

-- A restart takes over the lab's one cleanup. A stop while a worker holds it
-- turns it into a plain stop and cancels the replacement lab; the worker keeps
-- its lease.
savepoint restart_then_stop;
select t.remember('restart', t.value('memberCourseA',
  $$select control_operation_id::text
  from public.request_assignment_instance_restart(t.id('instance'), 'delivery-restart')$$));
select t.remember('restart_token', result ->> 'lease_token')
from t.rows('ainigma_instance_worker',
  $$select * from private.claim_assignment_instance_cleanup(t.id('restart'), t.id('replacement_process'))$$
) as result;
select t.is('memberCourseA',
  $$select control_operation_id::text || '/' || control_kind::text || '/' || control_status::text
    || '/' || coalesce(successor_generation_id::text, 'none')
  from public.request_assignment_instance_stop(t.id('instance'), 'delivery-restart-stop')$$,
  t.ref('restart') || '/stop/claimed/none', 'a stop during a restart joins its cleanup as a plain stop');
select extensions.ok(
  not exists (select 1 from private.assignment_generations
              where profile_id = t.profile('memberCourseA') and slot = 'pending'),
  'the stop cancels the replacement lab');
select t.lives('ainigma_instance_worker',
  $$select private.renew_assignment_instance_cleanup(t.id('restart'), t.id('restart_token'))$$,
  'the worker holding the restart keeps its lease through the stop');
rollback to savepoint restart_then_stop;
release savepoint restart_then_stop;
select extensions.throws_ok(
  $$update private.assignment_instances set failure_reason = 'not cleaning up'
    where instance_id = t.id('instance')$$,
  '23514', 'new row for relation "assignment_instances" violates check constraint "assignment_instances_failure_reason_check"',
  'a ready instance cannot carry a failure reason');
select t.is('memberCourseA',
  $$select activity.activity_kind::text || '/' || activity.is_cleared::text
  from public.list_my_activity(null, 50) as activity
  where activity.event_id = t.ref('activity_event')::bigint$$,
  'instance_ready/false', 'the owning participant sees the uncleared instance-ready activity');
select t.is('memberCourseB',
  $$select count(*)::integer
  from public.list_my_activity(null, 50) as activity
  where activity.event_id = t.ref('activity_event')::bigint$$,
  0, 'another participant cannot read the activity event');
select t.denied('memberCourseB',
  $$select public.clear_my_activity(t.ref('activity_event')::bigint)$$, 'PT404',
  'activity_not_found', 'another participant cannot clear the activity event');
select t.is('memberCourseA',
  $$select public.clear_my_activity(t.ref('activity_event')::bigint)$$,
  t.ref('activity_event')::bigint, 'the owning participant advances the durable clear cursor');
select t.is('memberCourseA',
  $$select activity.is_cleared
  from public.list_my_activity(null, 50) as activity
  where activity.event_id = t.ref('activity_event')::bigint$$,
  true, 'clearing hides the notification without deleting activity history');
select t.is('memberCourseA',
  $$select public.clear_my_activity(t.ref('activity_event')::bigint)$$,
  t.ref('activity_event')::bigint, 'clearing the same cursor is idempotent');
-- CONCURRENCY_INSTANCE_READY
-- Challenge sessions end with the access that admitted them. Admission needs a
-- relay's own database login, which only the concurrency harness has, so live
-- and finished sessions on the participant's ready lab are written directly here.
-- Every closing path must end the live ones and leave the finished one as it was.
savepoint challenge_session_closing;
select t.remember('closing_ingress', pg_catalog.gen_random_uuid()::text),
  t.remember('closing_endpoint', pg_catalog.gen_random_uuid()::text),
  t.remember('closing_endpoint_generation', pg_catalog.gen_random_uuid()::text),
  t.remember('closing_worker_host',
    (select worker_host_id::text from private.assignment_instances where instance_id = t.id('instance')));
insert into private.ingress_hosts (ingress_host_id, database_login_role, expected_peer_uid, host_label)
values (t.id('closing_ingress'), 'ingress_closing_probe', 700, 'closing-probe');
select t.act('ainigma_maintenance',
  $$select private.register_worker_ingress_endpoint(t.id('closing_endpoint'), t.id('closing_worker_host'),
    t.id('closing_endpoint_generation'), 'local_unix', '/run/ainigma-challenge/closing.sock', 701)$$);
select private.ensure_challenge_ticket(t.profile('memberCourseA'));

create function t.challenge_session(
  p_name text, p_state private.challenge_ingress_session_state,
  p_ingress_lease interval, p_worker_lease interval, p_time_limit interval default '5 minutes'
)
returns void language plpgsql security invoker set search_path = ''
as $function$
declare
  v_instance private.assignment_instances%rowtype;
  v_now timestamptz := pg_catalog.clock_timestamp();
begin
  perform t.remember(p_name, pg_catalog.gen_random_uuid()::text);
  select instance.* into strict v_instance
  from private.assignment_instances as instance where instance.instance_id = t.id('instance');
  insert into private.challenge_ingress_sessions (
    session_id, profile_id, assignment_id, offering_id, ticket_generation,
    instance_id, instance_incarnation, generation_id, ingress_host_id, ingress_process_generation,
    worker_host_id, worker_process_generation, endpoint_id, endpoint_generation, policy_revision,
    state, admitted_at, activated_at, hard_deadline_at, idle_timeout_seconds,
    max_input_bytes, max_output_bytes, ingress_lease_expires_at, worker_lease_expires_at,
    closed_at, outcome, close_reason
  )
  select t.id(p_name), v_instance.profile_id, v_instance.assignment_id, v_instance.offering_id,
    challenge_ticket.generation, v_instance.instance_id, v_instance.instance_incarnation, v_instance.generation_id,
    t.id('closing_ingress'), pg_catalog.gen_random_uuid(), v_instance.worker_host_id,
    case when p_state <> 'reserved' then pg_catalog.gen_random_uuid() end,
    t.id('closing_endpoint'), t.id('closing_endpoint_generation'), assignment.ingress_policy_revision,
    p_state, v_now, case when p_state <> 'reserved' then v_now end, v_now + p_time_limit, 120,
    1048576, 8388608, v_now + p_ingress_lease,
    case when p_state <> 'reserved' then v_now + p_worker_lease end,
    case when p_state = 'closed' then v_now end,
    case when p_state = 'closed' then 'relay_closed' end,
    case when p_state = 'closed' then 'finished before the change' end
  from private.challenge_tickets as challenge_ticket
  cross join private.assignments as assignment
  where challenge_ticket.profile_id = v_instance.profile_id and assignment.id = v_instance.assignment_id;
end
$function$;

-- Each named session as `name=state/outcome`, in name order.
create function t.challenge_session_states(p_names text[])
returns text language sql stable security invoker set search_path = ''
as $function$
  select pg_catalog.string_agg(
    name || '=' || session.state::text || '/' || coalesce(session.outcome, '-'), ' ' order by name)
  from pg_catalog.unnest(p_names) as name
  join private.challenge_ingress_sessions as session on session.session_id = t.id(name)
$function$;

select t.challenge_session('finished', 'closed', '-1 minute', '-1 minute');
select t.challenge_session('live_active', 'active', '30 seconds', '30 seconds');
select t.challenge_session('live_reserved', 'reserved', '30 seconds', null);

savepoint closing_path;
select t.act('ainigma_maintenance', $$select private.transition_offering_membership(t.offering_id('a'),
  t.profile('memberCourseA'), 'participant', 'revoked', t.profile('owner'), 'session closing test')$$);
select extensions.is(t.challenge_session_states(array['finished', 'live_active', 'live_reserved']),
  'finished=closed/relay_closed live_active=closing/membership_revoked live_reserved=closing/membership_revoked',
  'revoking a participant closes their live challenge sessions and leaves finished ones');
select t.row_count('private.assignment_instances',
  jsonb_build_object('instance_id', t.id('instance'), 'state', 'cleanup_pending'), 1,
  'revoking a participant also sends their lab to cleanup');
rollback to savepoint closing_path;

select t.act('ainigma_maintenance', $$select private.transition_offering_membership(t.offering_id('a'),
  t.profile('memberCourseA'), 'participant', 'suspended', t.profile('owner'), 'session closing test')$$);
select extensions.is(t.challenge_session_states(array['finished', 'live_active', 'live_reserved']),
  'finished=closed/relay_closed live_active=closing/membership_revoked live_reserved=closing/membership_revoked',
  'suspending a participant closes their live challenge sessions');
rollback to savepoint closing_path;

select t.act('ainigma_maintenance', $$select private.transition_offering_membership(t.offering_id('a'),
  t.profile('instructor'), 'instructor', 'suspended', t.profile('owner'), 'unrelated change')$$);
select extensions.is(t.challenge_session_states(array['finished', 'live_active', 'live_reserved']),
  'finished=closed/relay_closed live_active=active/- live_reserved=reserved/-',
  'another person''s membership change leaves the participant''s sessions running');
rollback to savepoint closing_path;

update private.assignment_participant_states
set generation_locked_at = clock_timestamp()
where profile_id = t.profile('memberCourseA') and assignment_id = t.id('assignment');
select extensions.is(t.challenge_session_states(array['finished', 'live_active', 'live_reserved']),
  'finished=closed/relay_closed live_active=closing/access_closed live_reserved=closing/access_closed',
  'completing the assignment closes its live challenge sessions');
select t.row_count('private.assignment_instances',
  jsonb_build_object('instance_id', t.id('instance'), 'state', 'cleanup_pending', 'failure_reason', 'assignment completed'),
  1, 'completing the assignment sends its lab to cleanup');
rollback to savepoint closing_path;

update public.offerings set status = 'archived' where id = t.offering_id('a');
select extensions.is(t.challenge_session_states(array['finished', 'live_active', 'live_reserved']),
  'finished=closed/relay_closed live_active=closing/offering_archived live_reserved=closing/offering_archived',
  'archiving the offering closes its live challenge sessions');
select t.row_count('private.assignment_instances',
  jsonb_build_object('instance_id', t.id('instance'), 'state', 'cleanup_pending'), 1,
  'archiving the offering sends its labs to cleanup');
rollback to savepoint closing_path;

select t.remember('ticket_generation', (select generation::text
  from private.challenge_tickets where profile_id = t.profile('memberCourseA')));
select t.act('memberCourseA', $$select * from public.rotate_my_challenge_ticket(t.ref('ticket_generation')::integer)$$);
select extensions.is(t.challenge_session_states(array['finished', 'live_active', 'live_reserved']),
  'finished=closed/relay_closed live_active=closing/ticket_rotated live_reserved=closing/ticket_rotated',
  'rotating the ticket closes the sessions it admitted');
rollback to savepoint closing_path;

-- The reaper ends exactly the sessions whose authorization lapsed.
select t.challenge_session('lapsed_reservation', 'reserved', '-1 second', null);
select t.challenge_session('lapsed_both', 'active', '-1 second', '-1 second');
select t.challenge_session('lapsed_ingress', 'active', '-1 second', '30 seconds');
select t.challenge_session('out_of_time', 'active', '30 seconds', '30 seconds', '-1 second');
select extensions.is(
  private.reap_challenge_ingress_sessions(t.profile('memberCourseA'), t.id('assignment')), 4,
  'the reaper ends every lapsed session and nothing else');
select extensions.is(t.challenge_session_states(array[
    'finished', 'lapsed_both', 'lapsed_ingress', 'lapsed_reservation', 'live_active', 'live_reserved', 'out_of_time']),
  'finished=closed/relay_closed lapsed_both=closed/authorization_expired lapsed_ingress=closing/authorization_expired'
  || ' lapsed_reservation=closed/reservation_expired live_active=active/- live_reserved=reserved/-'
  || ' out_of_time=closing/authorization_expired',
  'a session closes once both relays are gone and waits in closing while one relay may still report');
rollback to savepoint closing_path;

select extensions.throws_ok(
  $$select private.end_challenge_assignment_execution(t.profile('memberCourseA'), t.id('assignment'), ' padded ')$$,
  'PT400', 'invalid_assignment_execution_end', 'ending an execution needs a trimmed reason');
rollback to savepoint challenge_session_closing;
update private.assignment_instances
set expires_at = clock_timestamp()
where instance_id = t.id('instance');
select t.remember('expiry_control', control_operation_id::text)
from private.assignment_instance_control_operations
where instance_id = t.id('instance') and status = 'queued';
select t.remember('expiry_token', result ->> 'lease_token')
from t.rows(
  'ainigma_instance_worker',
  $$select * from private.claim_assignment_instance_cleanup(
    t.id('expiry_control'),
    t.id('replacement_process')
  )$$
) as result;
select extensions.is(
  (select state::text from private.assignment_instances
  where instance_id = t.id('instance')),
  'cleanup_pending', 'a due delayed cleanup event atomically starts cleanup');
select t.is('memberCourseA',
  $$select workspace_state::text from public.get_my_assignment_workspace_status(t.id('assignment'))$$,
  'stopping', 'cleanup in progress is exposed without offering a conflicting restart');
select t.remember('operation',
  t.value('memberCourseA', $$select 'storage.object.get_authenticated'$$));
select t.is('memberCourseA',
  $$select count(*)::integer from public.get_my_assignment_outputs(t.id('assignment'))$$, 3,
  'owner can list every committed output after instance readiness');
select t.is('memberCourseA',
  $$select count(*)::integer from public.get_my_assignment_outputs(
  t.id('assignment')) where output_kind = 'download'$$,
  2, 'one instance generation can expose multiple downloadable outputs');
select t.is('memberCourseA',
  $$select bool_and(not (to_jsonb(output) ? 'object_ref'))
  from public.get_my_assignment_outputs(t.id('assignment')) as output$$,
  true, 'participant API never exposes storage locators');
select t.is('memberCourseA',
  $$select object_ref from public.get_my_assignment_download(
  t.id('assignment'),
  t.id('download_output'))$$,
  t.ref('generation') || '/binary/' || repeat('a',64),
  'owner can resolve the first downloadable output after readiness');
select t.is('memberCourseA',
  $$select object_ref from public.get_my_assignment_download(
  t.id('assignment'),
  t.id('second_download_output'))$$,
  t.ref('generation') || '/starter/' || repeat('c',64),
  'owner can resolve the second downloadable output after readiness');
select t.is('memberCourseA',
  $$select count(*)::integer from public.get_my_assignment_outputs(
  t.id('download_assignment')) where output_kind = 'download'$$,
  2, 'a download-only generation exposes all of its downloadable outputs without an instance');
select t.denied('memberCourseA',
  $$select * from public.get_my_assignment_download(
  t.id('assignment'),
  t.id('instruction_output'))$$,
  'PT404', 'assignment_output_not_found', 'instruction data cannot be resolved as a download');
select t.replace('operation',
  t.value('memberCourseB', $$select 'storage.object.get_authenticated'$$));
select t.denied('memberCourseB',
  $$select public.get_my_assignment_workspace_status(t.id('assignment'))$$, 'PT404',
  'assignment_not_found', 'another participant cannot read this lab lifecycle');
select t.denied('memberCourseB',
  $$select public.get_my_assignment_outputs(t.id('assignment'))$$, 'PT404', 'assignment_not_found',
  'nonmember cannot read these outputs');
select t.denied('memberCourseB',
  $$select * from public.get_my_assignment_download(
  t.id('assignment'),
  t.id('download_output'))$$,
  'PT404', 'assignment_output_not_found', 'another participant cannot resolve the download');
-- A stop during the claimed expiry cleanup joins it: the worker keeps its
-- lease and finishes the lab's one cleanup.
select t.remember('stop',
  t.value('memberCourseA', $$select control_operation_id::text from public.request_assignment_instance_stop(
    t.id('instance'), 'delivery-stop')$$));
select extensions.is(t.ref('stop'), t.ref('expiry_control'), 'a stop joins the cleanup in flight');
select t.is('memberCourseA',
  $$select control_kind::text || '/' || control_status::text || '/' || control_operation_id::text
  from public.request_assignment_instance_stop(t.id('instance'), 'delivery-stop')$$,
  'stop/claimed/' || t.ref('expiry_control'), 'repeating the stop joins the same cleanup');
select t.lives('ainigma_instance_worker',
  $$select private.renew_assignment_instance_cleanup(t.id('expiry_control'), t.id('expiry_token'))$$,
  'the worker holding the cleanup keeps its lease through a stop');
select t.act('ainigma_instance_worker',
  $$select private.complete_assignment_instance_cleanup(t.id('stop'),
  t.id('expiry_token'), t.id('instance'),
  t.id('incarnation'))$$);
select extensions.is(
  (select count(*)::integer from pgmq.a_cleanup_instance
  where message->>'control_operation_id' = t.ref('stop')),
  1, 'cleanup completion archives host-scoped work');
select t.is('memberCourseA',
  $$select workspace_state::text from public.get_my_assignment_workspace_status(t.id('assignment'))$$,
  'stopped', 'a cleaned-up instance allows the UI to offer a new lab');
select t.is('ainigma_instance_worker',
  $$select private.report_assignment_instance_lost(
    t.id('replacement_process'), t.id('instance'), t.id('incarnation'))::text$$,
  'false', 'a stopped lab owns no sandbox, so the worker removes a leftover one itself');

-- The domain intentionally permits only one live instance per participant. Test
-- the instance-only shape after the combined instance has been stopped.
update private.worker_hosts set database_login_role = 'delivery-instance-login'
where worker_host_id = t.id('instance_host');
update private.worker_hosts set database_login_role = 'postgres'
where worker_host_id = t.id('builder_host');
select t.remember('instance_only_generation',
  t.value('memberCourseA', $$select generation_id::text
    from public.request_assignment_generation(
      t.id('other_instance'), t.assignment_version('delivery-other-instance'),
      'delivery-instance-only'
    )$$));
select t.remember('instance_only_build_op', result ->> 'operation_id'),
  t.remember('instance_only_build_token', result -> 'claim' ->> 'lease_token')
from t.rows(
  'ainigma_artifact_builder',
  $$select * from private.claim_next_assignment_work(
    t.id('builder_process'), 'build_assignment_artifact', 300, t.ref('buildable')::jsonb
  )$$
) as result;
select t.is('ainigma_artifact_builder',
  $$select generation_id::text from private.get_assignment_work_input(
    t.id('instance_only_build_op'), t.id('instance_only_build_token')
  )$$,
  t.ref('instance_only_generation'), 'builder claims an instance-only generation with no downloads');
select t.act('ainigma_artifact_builder',
  $$select private.complete_assignment_artifact_build(
    t.id('instance_only_build_op'), t.id('instance_only_build_token'),
    'private-image://instance-only', repeat('d',64)
  )$$);
update private.worker_hosts set database_login_role = 'delivery-builder-login'
where worker_host_id = t.id('builder_host');
update private.worker_hosts set database_login_role = 'postgres'
where worker_host_id = t.id('instance_host');
select t.remember('instance_only_instance_op', result ->> 'operation_id'),
  t.remember('instance_only_instance_token', result -> 'claim' ->> 'provision_lease_token'),
  t.remember('instance_only_instance', result -> 'claim' ->> 'instance_id'),
  t.remember('instance_only_incarnation', result -> 'claim' ->> 'instance_incarnation')
from t.rows(
  'ainigma_instance_worker',
  $$select * from private.claim_next_assignment_work(
    t.id('replacement_process'), 'provision_instance'
  )$$
) as result;
select t.is('ainigma_instance_worker',
  $$select generation_id::text from private.get_assignment_work_input(
    t.id('instance_only_instance_op'), t.id('instance_only_instance_token')
  )$$,
  t.ref('instance_only_generation'), 'instance worker receives the instance-only generation');
select t.act('ainigma_instance_worker',
  $$select private.complete_assignment_instance_provision(
    t.id('instance_only_instance_op'), t.id('instance_only_instance_token'),
    t.id('instance_only_instance'), t.id('instance_only_incarnation'), 'provider-instance-only'
  )$$);
select extensions.is(
  (select count(*)::integer from pgmq.a_provision_instance
  where message->>'operation_id' = t.ref('instance_only_instance_op')),
  1, 'instance-only readiness archives its provisioning delivery atomically');
select t.is('memberCourseA',
  $$select count(*)::integer from public.get_my_assignment_outputs(
  t.id('other_instance'))$$,
  0, 'an instance-only generation becomes ready with no downloadable outputs');

-- Real limiter behavior: no resets between these calls or across regeneration.

select t.act('memberCourseA',
  $$select public.request_assignment_generation(t.id('static'), t.assignment_version('delivery-static'), 'rate-one')$$);
select t.act('memberCourseA',
  $$select public.submit_assignment_answer(t.id('static'), 'wrong', 'answer-one')$$);
select t.act('memberCourseA',
  $$select public.submit_assignment_answer(t.id('static'), 'wrong', 'answer-two')$$);
select t.act('memberCourseA',
  $$select public.request_assignment_generation(t.id('static'), t.assignment_version('delivery-static'), 'rate-two')$$);
select t.denied('memberCourseA',
  $$select public.submit_assignment_answer(t.id('static'),
  'wrong', 'answer-three')$$,
  'PT429', 'assignment_request_rate_limited',
  'regeneration cannot reset the two-per-minute submission budget');
select t.lives('memberCourseA',
  $$select public.submit_assignment_answer(t.id('static'),
  'wrong', 'answer-one')$$,
  'matching replay succeeds while rate limited');
update private.assignment_request_limits set recent_requests = array[clock_timestamp() - interval '2 minutes']
where scope_key = 'submission:' || t.ref('static');
select t.lives('memberCourseA',
  $$select public.submit_assignment_answer(t.id('static'),
  'wrong', 'answer-three')$$,
  'submission budget recovers after its rolling window');
delete from private.assignment_request_limits where scope_key = 'generation';
select t.act('memberCourseA',
  $$select public.request_assignment_generation(t.id('static'), t.assignment_version('delivery-static'), 'six-start-' || n)
  from generate_series(1,6) as n$$);
select t.denied('memberCourseA',
  $$select public.request_assignment_generation(t.id('other'),
  t.assignment_version('delivery-other'), 'seven-start')$$,
  'PT429', 'assignment_request_rate_limited', 'six-per-hour generation budget spans assignments');
select t.lives('memberCourseA',
  $$select public.request_assignment_generation(t.id('static'),
  t.assignment_version('delivery-static'), 'six-start-1')$$,
  'generation replay does not consume another start');
select * from extensions.finish();
rollback;