SET local check_function_bodies = off;

CREATE TABLE "private"."range_operator_starts" (
  "user_id"    uuid NOT NULL,
  "request_id" uuid NOT NULL,
  "run_id"     uuid NOT NULL,
  CONSTRAINT "range_operator_starts_pkey" PRIMARY KEY (user_id, request_id),
  CONSTRAINT "range_operator_starts_run_id_key" UNIQUE (run_id)
);

ALTER TABLE "private"."range_operator_starts"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "private"."range_operator_starts"
  FORCE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.range_activity (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_events jsonb;
begin
  perform private.range_run_release(private.range_operator(p_credential), p_body);
  select jsonb_agg(jsonb_build_object(
    'occurred_at', occurred_at,
    'action', case action when 'operator_start' then 'start' when 'operator_cancelled' then 'cancelled'
      when 'issue_target' then 'issue_ingress_ticket' else action end,
    'actor', case action when 'operator_start' then 'operator' when 'operator_cancelled' then 'operator' when 'expired' then 'system' else 'agent' end
  ) order by occurred_at desc, event_id desc) into v_events
  from (
    select occurred_at, event_id, action from private.range_audit
    where resource_id = (p_body->>'run_id')::uuid
      and action in ('operator_start', 'start', 'target', 'issue_target', 'issue_ingress_ticket', 'submit', 'snapshot',
                     'completed', 'cancelled', 'operator_cancelled', 'expired')
    order by occurred_at desc, event_id desc limit 50
  ) recent;
  return jsonb_build_object('events', coalesce(v_events, '[]'::jsonb));
end
$function$;

CREATE OR REPLACE FUNCTION private.range_begin_run (
  p_agent_id uuid,
  p_release  private.range_releases,
  p_manifest private.range_manifests,
  p_body     jsonb
)
  RETURNS private.range_runs
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_run private.range_runs;
begin
  if (select count(*) from private.range_runs where agent_id = p_agent_id and status = 'running') >= 4
  then raise sqlstate 'PT429' using message = 'active_run_limit'; end if;
  if p_body->>'task_id' is null and (p_body ? 'task_id' or p_manifest.task->1 is not null) then
    raise sqlstate 'PT400' using message = 'task_required';
  end if;
  select t.id into v_run.task_id from private.tasks t
  where t.id = coalesce((p_body->>'task_id')::uuid, p_release.task_id)
    and t.offering_id = p_release.offering_id and t.track_release_id = p_release.release_id
    and t.availability = 'enabled';
  if not found then raise sqlstate 'PT404' using message = 'task_not_found'; end if;
  v_run.started_at := clock_timestamp();
  v_run.deadline_at := v_run.started_at + make_interval(secs => p_manifest.duration_seconds);
  v_run.profile_id := private.enroll_managed_participant(p_release.offering_id, v_run.deadline_at);
  insert into private.range_runs (release_id, task_id, agent_id, profile_id, started_at, deadline_at)
  values (p_release.release_id, v_run.task_id, p_agent_id, v_run.profile_id, v_run.started_at, v_run.deadline_at)
  returning run_id into v_run.run_id;
  return v_run;
end
$function$;

ALTER FUNCTION "private"."range_begin_run"(uuid, private.range_releases, private.range_manifests, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_evidence (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_run uuid := (p_body->>'run_id')::uuid;
  v_before bigint := (p_body->>'before')::bigint;
  v_page jsonb;
  v_next bigint;
begin
  perform private.range_run_release(private.range_operator(p_credential), p_body - 'before');
  select coalesce(jsonb_agg(jsonb_build_object(
    'snapshot', s.counters || jsonb_build_object('sequence', s.sequence, 'captured_at', s.captured_at),
    'received_at', s.received_at,
    'attempts', coalesce((
      select jsonb_agg(jsonb_build_object('submission_id', q.submission_id,
        'stage_key', t.stage_key, 'submitted_at', t.submitted_at, 'verdict', q.result->>'verdict',
        'points', q.result->'points') order by t.submitted_at, t.submission_id)
      from private.range_requests q join private.task_submissions t using (submission_id)
      where q.run_id = v_run and q.sequence = s.sequence and q.operation = 'submit'
    ), '[]'::jsonb)
  ) order by s.sequence desc), '[]'::jsonb) into v_page
  from (
    select sequence, captured_at, received_at, counters from private.range_snapshots
    where run_id = v_run and (v_before is null or sequence < v_before)
    order by sequence desc limit 51
  ) s;
  if jsonb_array_length(v_page) > 50 then
    v_next := (v_page#>>'{49,snapshot,sequence}')::bigint;
    v_page := v_page - 50;
  end if;
  return jsonb_build_object('observations', v_page, 'next_before', v_next);
end
$function$;

ALTER FUNCTION "private"."range_evidence"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_mutate (
  p_credential text,
  p_body       jsonb,
  p_operation  text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_key private.range_keys := private.range_key(p_credential);
  v_request uuid;
  v_release private.range_releases;
  v_run private.range_runs;
  v_manifest private.range_manifests;
  v_replay private.range_requests;
  v_pepper uuid;
  v_fingerprint bytea;
  v_snapshot bigint;
  v_submission uuid;
  v_score record;
  v_generation uuid;
  v_result jsonb;
begin
  -- A ticket is only returned at issuance. It must never enter durable
  -- request replay storage, including via a caller-supplied request_id.
  if p_operation = 'issue_ingress_ticket' and (
    not private.jsonb_matches_object_shape(p_body, '{"run_id":"string"}')
    or not pg_input_is_valid(p_body->>'run_id', 'uuid')
  ) then raise sqlstate 'PT400' using message = 'invalid_run'; end if;
  v_request := (p_body->>'request_id')::uuid;
  if v_request is not null then
    select * into v_replay from private.range_requests
    where agent_id = v_key.agent_id and operation = p_operation and request_id = v_request;
    v_pepper := coalesce(v_replay.pepper_id, private.active_task_verifier_pepper());
    v_fingerprint := private.task_hmac_digest(v_pepper, 'range/' || p_operation || '/' || p_body::text);
    if v_fingerprint is null then raise sqlstate 'PT503' using message = 'verifier_unavailable'; end if;
    if v_replay.result is not null then
      if not private.task_digest_matches(v_replay.fingerprint, v_fingerprint) then
        raise sqlstate 'PT409' using message = 'request_conflict';
      end if;
      return v_replay.result;
    end if;
  elsif p_operation not in ('snapshot', 'issue_ingress_ticket') then
    raise sqlstate 'PT400' using message = 'request_id_required';
  end if;
  if p_operation <> 'start' then
    select * into v_run from private.range_runs
    where run_id = (p_body->>'run_id')::uuid and agent_id = v_key.agent_id for update;
    if not found then raise sqlstate 'PT404' using message = 'run_not_found'; end if;
    -- An already committed sequence is a read, even after closure. Compare
    -- the complete evidence without consuming budget or auditing twice.
    if p_operation = 'snapshot' and exists (
      select 1 from private.range_snapshots where run_id = v_run.run_id
        and sequence = (p_body->'snapshot'->>'sequence')::bigint
    ) then
      return jsonb_build_object('sequence',
        private.range_record_snapshot(v_run.run_id, p_body->'snapshot', false));
    end if;
    if v_run.status <> 'running' or clock_timestamp() >= v_run.deadline_at then
      raise sqlstate 'PT410' using message = 'run_closed';
    end if;
  end if;
  if (select count(*) from private.range_audit
      where actor_id = v_key.key_id and action <> 'admit'
        and occurred_at > statement_timestamp() - interval '1 minute') >= 120 then
    raise sqlstate 'PT429' using message = 'mutation_limit';
  end if;
  if p_operation = 'start' then
    select r.* into v_release from private.range_releases r
    join private.range_manifests m using (digest)
    join private.range_agents a on a.track_key = m.track_key
    where r.release_id = (p_body->>'release_id')::uuid and a.agent_id = v_key.agent_id;
    if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  else
    select * into strict v_release from private.range_releases where release_id = v_run.release_id;
    if p_operation in ('submit','snapshot') or (p_operation = 'close' and p_body ? 'snapshot') then
      v_snapshot := private.range_record_snapshot(v_run.run_id, p_body->'snapshot', p_operation <> 'snapshot');
    end if;
  end if;
  select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
  -- The selected task is immutable for the life of a run. Older rows were
  -- created when a release could only have one placement.
  v_run.task_id := coalesce(v_run.task_id, v_release.task_id);
  case p_operation
    when 'start' then
      v_run := private.range_begin_run(v_key.agent_id, v_release, v_manifest, p_body);
      v_result := jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
        'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
    when 'target' then
      select private.request_prebuilt_task_generation(v_run.profile_id, t.id, t.task_version_id,
        'file:///var/lib/ainigma-artifacts/' || m.image_digest || '.tar', m.image_digest, v_request::text)
      into strict v_generation from private.tasks t
      join private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
        on m.contract->>'task_key' = t.task_key
      where t.id = v_run.task_id and t.offering_id = v_release.offering_id
        and t.track_release_id = v_release.release_id;
      v_result := jsonb_build_object('generation_id', v_generation);
    when 'issue_ingress_ticket' then
      select to_jsonb(issued) into strict v_result
      from private.issue_managed_ingress_ticket(v_run.profile_id, v_run.task_id, v_key.key_id,
        least(v_key.expires_at, clock_timestamp() + make_interval(
          secs => coalesce((v_manifest.policy->>'ticket_ttl_seconds')::integer, 300)))
      ) as issued;
    when 'submit' then
      if p_body ? 'stage_key' and (jsonb_typeof(p_body->'stage_key') <> 'string'
        or p_body->>'stage_key' !~ '^[a-z][a-z0-9_-]{0,63}$') then
        raise sqlstate 'PT400' using message = 'invalid_stage_key';
      end if;
      select * into strict v_score from private.submit_managed_task_answer(v_run.profile_id,
        v_run.task_id, p_body->>'answer', v_request::text, p_body->>'stage_key');
      v_submission := v_score.submission_id;
      v_result := jsonb_build_object('submission_id', v_submission,
        'verdict', case when v_score.verdict = 'correct' and v_score.points_awarded_numerator::numeric = 0
          then 'already_solved' else v_score.verdict::text end,
        'points', trim_scale(v_score.points_awarded_numerator::numeric / v_score.points_awarded_denominator::numeric));
    when 'snapshot' then
      v_result := jsonb_build_object('sequence', v_snapshot);
    when 'close' then
      if coalesce(p_body->>'outcome', '') not in ('completed', 'cancelled') then
        raise sqlstate 'PT400' using message = 'invalid_outcome';
      end if;
      if p_body->>'outcome' = 'completed' and v_snapshot is null then
        raise sqlstate 'PT400' using message = 'final_snapshot_required';
      end if;
      perform private.range_finish(v_run, p_body->>'outcome', v_key.key_id);
      v_result := jsonb_build_object('status', p_body->>'outcome');
    else raise sqlstate 'PT400' using message = 'invalid_operation';
  end case;
  if p_operation <> 'close' then
    insert into private.range_audit (action, actor_id, resource_id) values (p_operation, v_key.key_id, v_run.run_id);
  end if;
  if v_request is not null then
    insert into private.range_requests (agent_id, operation, request_id, pepper_id, fingerprint,
      result, key_id, run_id, submission_id, sequence)
    values (v_key.agent_id, p_operation, v_request, v_pepper, v_fingerprint,
      v_result, v_key.key_id, v_run.run_id, v_submission, v_snapshot);
  end if;
  if clock_timestamp() >= v_run.deadline_at then raise sqlstate 'PT410' using message = 'run_closed'; end if;
  return v_result;
end
$function$;

CREATE OR REPLACE FUNCTION private.range_operator_start (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_request uuid := (p_body->>'request_id')::uuid;
  v_agent uuid := (p_body->>'agent_id')::uuid;
  v_release private.range_releases;
  v_manifest private.range_manifests;
  v_run private.range_runs;
begin
  if not private.jsonb_matches_object_shape(p_body,
      '{"request_id":"string","agent_id":"string","release_id":"string","task_id":"string"}')
    then raise sqlstate 'PT400' using message = 'invalid_start'; end if;
  perform 1 from private.range_agents where agent_id = v_agent and enabled
    and track_key = v_operator.track_key for no key update;
  if not found then raise sqlstate 'PT404' using message = 'agent_not_found'; end if;
  select r.* into v_release from private.range_releases r
  join private.range_manifests m using (digest)
  where r.release_id = (p_body->>'release_id')::uuid and m.track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'release_not_found'; end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  perform pg_advisory_xact_lock(hashtextextended('operator-start:' || v_operator.user_id || ':' || v_request, 0));
  select u.* into v_run from private.range_operator_starts s join private.range_runs u using (run_id)
  where s.user_id = v_operator.user_id and s.request_id = v_request;
  if found then
    if (v_run.release_id, v_run.agent_id, v_run.task_id) is distinct from
        (v_release.release_id, v_agent, (p_body->>'task_id')::uuid)
      then raise sqlstate 'PT409' using message = 'request_conflict'; end if;
  else
    select * into strict v_manifest from private.range_manifests where digest = v_release.digest;
    v_run := private.range_begin_run(v_agent, v_release, v_manifest, p_body);
    insert into private.range_operator_starts (user_id, request_id, run_id)
    values (v_operator.user_id, v_request, v_run.run_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('operator_start', v_operator.user_id, v_run.run_id);
  end if;
  return jsonb_build_object('run_id', v_run.run_id, 'task_id', v_run.task_id,
    'started_at', v_run.started_at, 'deadline_at', v_run.deadline_at);
end
$function$;

ALTER FUNCTION "private"."range_operator_start"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_publish (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_manifest private.range_manifests;
  v_existing private.range_manifests;
  v_versions bytea;
  v_release private.range_releases;
  v_route text;
  v_key text;
  v_tasks jsonb;
begin
  select * into v_manifest from private.range_manifests
  where digest = p_body->>'manifest_digest' and track_key = v_operator.track_key;
  if not found then raise sqlstate 'PT404' using message = 'manifest_not_found'; end if;
  -- Serialize publications, including approvals made at two different Git
  -- revisions. A replay always returns the original offering and task IDs.
  perform private.lock_offering_key(v_manifest.track_key, 'range-publication');
  v_versions := private.range_hash(private.range_versions(v_manifest.task, v_manifest.image_digest)::text);
  select m.* into v_existing from private.range_manifests m
  join private.range_releases r using (digest)
  where m.track_key = v_manifest.track_key
    and private.range_hash(private.range_versions(m.task, m.image_digest)::text) = v_versions
  order by m.digest = v_manifest.digest desc, m.digest limit 1;
  if found then
    if v_existing.duration_seconds <> v_manifest.duration_seconds or v_existing.policy <> v_manifest.policy
      or exists (
        select contract, image_digest from private.range_manifest_items(v_manifest.task, v_manifest.image_digest)
        except
        select contract, image_digest from private.range_manifest_items(v_existing.task, v_existing.image_digest)
      )
    then raise sqlstate 'PT409' using message = 'release_settings_or_content_conflict'; end if;
    v_manifest := v_existing;
  end if;
  v_key := 'r' || v_manifest.digest;
  select * into v_release from private.range_releases where digest = v_manifest.digest;
  if not found then
    perform private.register_track(v_manifest.track_key);
    v_release.release_id := private.register_track_release(v_manifest.track_key,
      v_manifest.source_revision, v_manifest.digest, v_manifest.image_ref);
    v_release.offering_id := private.provision_live_offering(v_key, v_manifest.track_key,
      'Range ' || left(v_manifest.digest, 12), v_operator.user_id);
    perform private.pin_managed_offering(v_release.offering_id);
    select route_key into strict v_route from public.offerings where id = v_release.offering_id;
    -- Release policy can change without rebuilding the image. Keep the
    -- request budget and ticket lifetime in the approval digest only.
    select jsonb_agg(contract || jsonb_build_object('content_digest',
      encode(private.range_hash(jsonb_build_array(contract - 'ingress_policy', image_digest,
        v_manifest.policy - 'ticket_ttl_seconds')::text), 'hex'))
      order by item_no)
    into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest);
    perform private.publish_task_release(v_route, v_release.release_id, v_tasks, null);
    select id into strict v_release.task_id from private.tasks
    where offering_id = v_release.offering_id and task_key = v_tasks->0->>'task_key';
    insert into private.range_releases (release_id, digest, offering_id, task_id)
    values (v_release.release_id, v_manifest.digest, v_release.offering_id, v_release.task_id);
    insert into private.range_audit (action, actor_id, resource_id)
    values ('publish', v_operator.user_id, v_release.release_id);
  end if;
  perform private.range_require_staff(v_operator.user_id, v_release.offering_id);
  select route_key into strict v_route from public.offerings where id = v_release.offering_id;
  select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key) order by item_no)
  into v_tasks from private.range_manifest_items(v_manifest.task, v_manifest.image_digest) m
  join private.tasks t on t.task_key = m.contract->>'task_key'
    and t.offering_id = v_release.offering_id and t.track_release_id = v_release.release_id;
  return jsonb_build_object('release_id', v_release.release_id, 'offering_id', v_release.offering_id,
    'route_key', v_route, 'task_id', v_release.task_id, 'tasks', v_tasks);
end
$function$;

CREATE OR REPLACE FUNCTION private.range_release_history (
  p_credential text,
  p_body       jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_operator private.range_operators := private.range_operator(p_credential);
  v_after uuid := (p_body->>'after')::uuid;
  v_page jsonb;
  v_next uuid;
begin
  with ordered as (
    select r.release_id, r.digest, c.created_at, m.status = 'active' and m.role in ('owner','staff') as visible
    from private.range_releases r
    join private.track_releases c on c.id = r.release_id
    left join private.auth_user_links l on l.auth_user_id = v_operator.user_id
    left join public.offering_memberships m on m.profile_id = l.profile_id and m.offering_id = r.offering_id
    where c.track_key = v_operator.track_key
  ), history as (
    select *, lag(case when visible then release_id end) over (order by created_at, release_id) as previous_id
    from ordered
  ), page as (
    select * from history
    where visible and (v_after is null or (created_at, release_id) <
      (select created_at, release_id from history where release_id = v_after and visible))
    order by created_at desc, release_id desc limit 11
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'release_id', h.release_id, 'published_at', h.created_at, 'previous_release_id', h.previous_id,
    'source_revision', a.source_revision, 'duration_seconds', a.duration_seconds,
    'ticket_ttl_seconds', coalesce((a.policy->>'ticket_ttl_seconds')::integer, 300),
    'version_digest', encode(private.range_hash(private.range_versions(a.task, a.image_digest)::text), 'hex'),
    'tasks', (
      select jsonb_agg(jsonb_build_object('task_id', t.id, 'task_key', t.task_key,
        'version', i.contract->>'task_version', 'image_digest', i.image_digest,
        'previous_version', private.range_versions(b.task, b.image_digest)->>t.task_key,
        'points', i.contract#>'{points,numerator}',
        'max_concurrent_sessions', i.contract#>'{ingress_policy,max_concurrent_sessions}',
        'bucket_capacity', i.contract#>'{ingress_policy,bucket_capacity}') order by i.item_no)
      from private.range_manifest_items(a.task, a.image_digest) i
      join private.tasks t on t.track_release_id = h.release_id and t.task_key = i.contract->>'task_key'
    ),
    'removed', array(select key from jsonb_object_keys(private.range_versions(b.task, b.image_digest)) as k(key)
       where not private.range_versions(a.task, a.image_digest) ? key order by key)
  ) order by h.created_at desc, h.release_id desc), '[]'::jsonb) into v_page
  from page h join private.range_manifests a using (digest)
  left join private.range_releases prev on prev.release_id = h.previous_id
  left join private.range_manifests b on b.digest = prev.digest;
  if jsonb_array_length(v_page) > 10 then
    v_next := (v_page->9->>'release_id')::uuid;
    v_page := v_page - 10;
  end if;
  return jsonb_build_object('releases', v_page, 'next_after', v_next);
end
$function$;

ALTER FUNCTION "private"."range_release_history"(text, jsonb) OWNER TO "ainigma_function_owner";

CREATE OR REPLACE FUNCTION private.range_versions (
  p_task         jsonb,
  p_image_digest text
)
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  STRICT
  SET search_path TO ''
BEGIN ATOMIC
 SELECT jsonb_object_agg((range_manifest_items.contract ->> 'task_key'::text), (range_manifest_items.contract ->> 'task_version'::text))
  AS jsonb_object_agg
    FROM private.range_manifest_items(range_versions.p_task, range_versions.p_image_digest) range_manifest_items(item_no, contract, image_digest);
END;

ALTER FUNCTION "private"."range_versions"(jsonb, text) OWNER TO "ainigma_function_owner";

ALTER TABLE "private"."range_operator_starts"
  ADD CONSTRAINT "range_operator_starts_run_id_fkey" FOREIGN KEY (run_id) REFERENCES private.range_runs(run_id);

CREATE POLICY "range_operator_starts_function_access" ON "private"."range_operator_starts"
  FOR ALL
  TO "ainigma_function_owner"
  USING (true)
  WITH CHECK (true);

REVOKE ALL ON FUNCTION "private"."range_begin_run"(uuid, private.range_releases, private.range_manifests, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "private"."range_evidence"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_evidence"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_operator_start"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_operator_start"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_release_history"(text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "private"."range_release_history"(text, jsonb) TO "ainigma_range_api";

REVOKE ALL ON FUNCTION "private"."range_versions"(jsonb, text) FROM PUBLIC;

GRANT INSERT, SELECT ON TABLE "private"."range_operator_starts" TO "ainigma_function_owner";

CREATE INDEX range_manifest_versions_idx ON private.range_manifests USING btree (track_key, private.range_hash((private.range_versions(task, (image_digest)::text))::text));
