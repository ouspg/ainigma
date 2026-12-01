begin;
\ir fixtures/toolkit.sql

select extensions.plan(55);

-- A shared scenario for the rows below: published assignments in both
-- offerings, generations and submissions in each, and a participant activity event.
select t.register_pepper();
select t.publish_assignments(array['scoring-one', 'static-one', 'manual-review-one']);
select t.publish_assignments(array['scoring-b', 'manual-review-b'], 'b');
select t.remember('scoring_generation', t.value('memberCourseA', $$select generation_id::text
  from public.request_assignment_generation(t.assignment_id('scoring-one'), t.assignment_version('scoring-one'), 'matrix-generation-scoring')$$));
select t.act('memberCourseA', $$select public.request_assignment_generation(t.assignment_id('manual-review-one'),
  t.assignment_version('manual-review-one'), 'matrix-generation-manual')$$);
select t.remember('submission', t.value('memberCourseA', $$select submission_id::text
  from public.submit_assignment_answer(t.assignment_id('scoring-one'), 'wrong', 'matrix-answer-wrong', 'required')$$));
select t.remember('manual_submission', t.value('memberCourseA', $$select submission_id::text
  from public.submit_assignment_answer(t.assignment_id('manual-review-one'), 'an essay for review', 'matrix-answer-manual', 'answer')$$));
select t.remember('activity', coalesce((select max(event_id)::text from private.participant_activity_events
  where profile_id = t.profile('memberCourseA')), '0'));
select t.act('memberCourseB', $$select public.request_assignment_generation(t.assignment_id('scoring-b', 'b'),
  t.assignment_version('scoring-b'), 'matrix-generation-b')$$);
select t.act('memberCourseB', $$select public.request_assignment_generation(t.assignment_id('manual-review-b', 'b'),
  t.assignment_version('manual-review-b'), 'matrix-generation-manual-b')$$);
select t.remember('b_submission', t.value('memberCourseB', $$select submission_id::text
  from public.submit_assignment_answer(t.assignment_id('scoring-b', 'b'), 'wrong', 'matrix-answer-b', 'required')$$));
select t.remember('b_manual_submission', t.value('memberCourseB', $$select submission_id::text
  from public.submit_assignment_answer(t.assignment_id('manual-review-b', 'b'), 'essay b', 'matrix-answer-manual-b', 'answer')$$));

-- The access matrix of the public API. Every public routine has a row, or the
-- first assertion fails, so an endpoint cannot be added without stating who
-- may call it. A row either gives a call against the scenario below, with the
-- actors it must succeed for, or names the suites whose scenarios cover it.
-- `returns` pins the output columns, so a new column is a visible decision.
create table t.rpc_access (
  routine regprocedure primary key,
  returns text not null,
  call text,
  allow text[],
  person_denied text[],
  covered_by text,
  check ((call is null) = (allow is null) and (call is null) <> (covered_by is null))
);
insert into t.rpc_access values
  ('public.add_offering_roster_allowlist_entry(text,public.offering_roster_identifier_kind,text)', 'jsonb',
    $$select public.add_offering_roster_allowlist_entry(t.offering('a'), 'email', 'matrix@student.example.test')$$,
    array['owner', 'instructor'], null, null),
  ('public.approve_offering_access_requests(text,uuid[])', 'integer',
    $$select * from public.approve_offering_access_requests(t.offering('a'), null)$$,
    array['owner', 'instructor'], null, null),
  ('public.clear_my_activity(bigint)', 'bigint',
    $$select * from public.clear_my_activity(t.ref('activity')::bigint)$$,
    array['memberCourseA'], null, null),
  ('public.extend_assignment_group_deadline(text,text,timestamp with time zone,text,text,uuid)', 'offering_key,group_key,target_profile_id,effective_deadline,event_id,extended_at',
    $$select * from public.extend_assignment_group_deadline(t.offering('a'), 'scoring-week', '2100-01-01T00:00:00Z', 'matrix probe', 'matrix-extension-1', null)$$,
    array['owner', 'instructor'], null, null),
  ('public.get_offering_assignment_submission(text,uuid)', 'submission_id,profile_id,participant_display_name,assignment_id,assignment_key,assignment_version,subpart_key,scoring_mode,verdict,automatic_points_awarded_numerator,automatic_points_awarded_denominator,attempt_number,generation_id,submitted_answer,answer_available,submitted_at,current_completed,current_points_awarded_numerator,current_points_awarded_denominator,completion_source,review_event_id,review_completed,review_credit_numerator,review_credit_denominator,review_points_awarded_numerator,review_points_awarded_denominator,review_feedback,reviewer_profile_id,reviewer_display_name,reviewer_role,reviewed_at',
    $$select * from public.get_offering_assignment_submission(t.offering('a'), t.id('submission'))$$,
    array['owner', 'instructor'], null, null),
  ('public.get_my_assignment_download(uuid,uuid)', 'output_id,output_key,download_name,media_type,object_ref,object_digest,size_bytes',
    null, null, null, 'suites 18'),
  ('public.get_my_assignment_generation(uuid)', 'assignment_id,assignment_key,current_generation_id,current_status,current_assignment_version,current_backend,pending_generation_id,pending_status,pending_assignment_version,pending_backend,generation_locked,started_at',
    $$select * from public.get_my_assignment_generation(t.assignment_id('scoring-one'))$$,
    array['memberCourseA', 'multiCourseParticipant'], null, null),
  ('public.get_my_assignment_instance(uuid)', 'instance_id,assignment_id,assignment_key,assignment_version,state,authorized_at,provisioning_deadline_at,expires_at,ready_at,stopped_at,connection_protocol,connection_host,connection_port',
    null, null, null, 'suites 14, 19'),
  ('public.get_my_assignment_outputs(uuid)', 'generation_id,output_id,output_key,output_kind,download_name,media_type,object_digest,size_bytes,instruction_data',
    $$select * from public.get_my_assignment_outputs(t.assignment_id('scoring-one'))$$,
    array['memberCourseA', 'multiCourseParticipant'], null, null),
  ('public.get_my_assignment_progress(text,text)', 'assignment_id,assignment_key,assignment_version,subpart_key,subpart_type,required,weight,available_points_numerator,available_points_denominator,earned_points_numerator,earned_points_denominator,completed,completion_source,bookmarked,effective_deadline,generation_locked,progress_status,required_subparts_completed,required_subparts_total,earned_points_total_numerator,earned_points_total_denominator,available_points_total_numerator,available_points_total_denominator,required_progress_percent',
    $$select * from public.get_my_assignment_progress(t.offering('a'), 'scoring-one')$$,
    array['memberCourseA', 'multiCourseParticipant'], null, null),
  ('public.get_my_assignment_submission(uuid)', 'submission_id,assignment_id,assignment_key,assignment_version,subpart_key,scoring_mode,verdict,automatic_points_awarded_numerator,automatic_points_awarded_denominator,attempt_number,generation_id,submitted_answer,answer_available,submitted_at,current_completed,current_points_awarded_numerator,current_points_awarded_denominator,completion_source,review_event_id,review_completed,review_credit_numerator,review_credit_denominator,review_points_awarded_numerator,review_points_awarded_denominator,review_feedback,reviewer_role,reviewed_at',
    $$select * from public.get_my_assignment_submission(t.id('submission'))$$,
    array['memberCourseA'], null, null),
  ('public.get_my_assignment_workspace_status(uuid)', 'assignment_id,assignment_key,assignment_version,has_instance,workspace_state,generation_id,instance_id,requested_at,failure_code,support_reference',
    null, null, null, 'suites 18, 19'),
  ('public.get_my_challenge_connection_status()', 'assignment_id,assignment_key,instance_state,connection_host,connection_port,challenge_enabled,max_concurrent_sessions,remaining_admissions,retry_at,session_duration_seconds,idle_timeout_seconds,max_input_bytes,max_output_bytes,last_outcome,last_outcome_at,bucket_capacity,refill_tokens,refill_period_seconds,rolling_hour_limit',
    $$select * from public.get_my_challenge_connection_status()$$, array['@people'], null, null),
  ('public.get_my_challenge_ticket()', 'ticket,generation,created_at,rotated_at',
    $$select * from public.get_my_challenge_ticket()$$, array['memberCourseA', 'memberCourseB', 'multiCourseParticipant', 'revokedParticipant', 'suspendedParticipant'], array['empty'], null),
  ('public.get_my_offering_access_state(text)', 'offering_access_state',
    $$select * from public.get_my_offering_access_state(t.offering('a'))$$, array['@people'], null, null),
  ('public.get_my_offering_membership(text)', 'offering_key,track_key,track_release_id',
    $$select * from public.get_my_offering_membership(t.offering('a'))$$, array['owner', 'instructor', 'memberCourseA', 'multiCourseParticipant'], array['empty'], null),
  ('public.get_my_offering_progress(text)', 'offering_key,required_subparts_completed,required_subparts_total,earned_points_numerator,earned_points_denominator,available_points_numerator,available_points_denominator,progress_percent,progress_status,locked_assignments',
    $$select * from public.get_my_offering_progress(t.offering('a'))$$, array['memberCourseA', 'multiCourseParticipant'], null, null),
  ('public.get_my_offering_repository(text)', 'jsonb',
    $$select * from public.get_my_offering_repository(t.offering('a'))$$, array['memberCourseA', 'multiCourseParticipant'], null, null),
  ('public.get_my_learning_workspace()', 'jsonb',
    $$select public.get_my_learning_workspace()$$, array['@people'], null, null),
  ('public.get_my_profile()', 'display_name,created_at,updated_at',
    $$select * from public.get_my_profile()$$, array['@people'], null, null),
  ('public.list_available_offerings()', 'offering_key,track_key,track_release_id,code,enrollment_mode,starts_at,ends_at,external_url',
    $$select * from public.list_available_offerings()$$, array['@people', 'anon', 'authenticated_without_subject', 'unprovisioned_user'], null, null),
  ('public.list_offering_access_requests(text,public.offering_access_request_status,text)', 'request_id,offering_key,display_name,external_user_id,external_user_handle,verified_email,reason,status,authorization_status,requested_at,decided_at,external_access_state',
    $$select * from public.list_offering_access_requests(t.offering('a'), 'pending', null)$$, array['owner', 'instructor'], null, null),
  ('public.list_offering_assignment_scores(text,text,bigint,integer)', 'profile_id,participant_display_name,assignment_id,assignment_key,assignment_version,subpart_key,required,weight,available_points_numerator,available_points_denominator,earned_points_numerator,earned_points_denominator,credit_numerator,credit_denominator,completion_source,generation_id,score_event_id,attempt_number,completed_at,effective_deadline,generation_locked',
    $$select * from public.list_offering_assignment_scores(t.offering('a'), null, null, 10)$$, array['owner', 'instructor'], null, null),
  ('public.list_offering_assignment_submissions(text,text,timestamp with time zone,uuid,integer)', 'submission_id,profile_id,participant_display_name,assignment_id,assignment_key,assignment_version,subpart_key,scoring_mode,verdict,automatic_points_awarded_numerator,automatic_points_awarded_denominator,attempt_number,generation_id,submitted_at,current_completed,current_points_awarded_numerator,current_points_awarded_denominator,completion_source,review_event_id,review_completed,review_credit_numerator,review_credit_denominator,review_points_awarded_numerator,review_points_awarded_denominator,reviewed_at',
    $$select * from public.list_offering_assignment_submissions(t.offering('a'), 'scoring-one', null, null, 10)$$,
    array['owner', 'instructor'], null, null),
  ('public.list_offering_roster(text)', 'display_name,role,status,created_at,suspended_at,revoked_at',
    $$select * from public.list_offering_roster(t.offering('a'))$$, array['owner', 'instructor'], null, null),
  ('public.list_my_activity(bigint,integer)', 'event_id,offering_key,track_key,assignment_id,assignment_key,activity_kind,occurred_at,is_cleared',
    $$select * from public.list_my_activity(null, 10)$$, array['@people'], null, null),
  ('public.list_my_assignment_instances(text,text)', 'instance_id,assignment_id,assignment_key,assignment_version,state,authorized_at,provisioning_deadline_at,expires_at,ready_at,stopped_at,connection_protocol,connection_host,connection_port',
    $$select * from public.list_my_assignment_instances(t.offering('a'), null)$$, array['memberCourseA', 'multiCourseParticipant'], null, null),
  ('public.list_my_assignment_submissions(text,text,timestamp with time zone,uuid,integer)', 'submission_id,assignment_id,assignment_key,assignment_version,subpart_key,scoring_mode,verdict,automatic_points_awarded_numerator,automatic_points_awarded_denominator,attempt_number,generation_id,submitted_at,current_completed,current_points_awarded_numerator,current_points_awarded_denominator,completion_source,review_event_id,review_completed,review_credit_numerator,review_credit_denominator,review_points_awarded_numerator,review_points_awarded_denominator,review_feedback,reviewer_role,reviewed_at',
    $$select * from public.list_my_assignment_submissions(t.offering('a'), 'scoring-one', null, null, 10)$$,
    array['memberCourseA', 'multiCourseParticipant'], null, null),
  ('public.list_my_offering_access_requests()', 'offering_key,track_key,request_id,status,reason,requested_at,decided_at,external_access_state',
    $$select * from public.list_my_offering_access_requests()$$, array['@people'], null, null),
  ('public.list_my_offerings()', 'jsonb',
    $$select public.list_my_offerings()$$, array['@people'], null, null),
  ('public.receive_external_platform_webhook(private.external_provider_kind,private.external_webhook_delivery_id,private.external_webhook_event_name,private.external_webhook_action,jsonb)', 'boolean',
    $$select public.receive_external_platform_webhook('github', 'matrix-delivery-1', 'membership', 'added', '{}')$$,
    array['service_role'], null, null),
  ('public.reject_offering_access_requests(text,uuid[],text)', 'integer',
    $$select * from public.reject_offering_access_requests(t.offering('a'), null, 'matrix probe')$$,
    array['owner', 'instructor'], null, null),
  ('public.request_assignment_generation(uuid,text,text)', 'assignment_id,assignment_key,assignment_version,backend,generation_id,status,slot,requested_at,ready_at',
    $$select * from public.request_assignment_generation(t.assignment_id('static-one'), t.assignment_version('static-one'), 'matrix-generation-static')$$,
    array['memberCourseA', 'multiCourseParticipant'], null, null),
  ('public.request_assignment_instance_restart(uuid,text)', 'control_operation_id,instance_id,generation_id,control_kind,control_status,successor_generation_id,successor_generation_status,instance_state,requested_at,completed_at',
    null, null, null, 'suites 14'),
  ('public.request_assignment_instance_stop(uuid,text)', 'control_operation_id,instance_id,generation_id,control_kind,control_status,successor_generation_id,successor_generation_status,instance_state,requested_at,completed_at',
    null, null, null, 'suites 14, 18'),
  ('public.request_offering_access(text,text)', 'jsonb',
    $$select * from public.request_offering_access(t.offering('b'), 'matrix probe')$$,
    array['@people'], null, null),
  ('public.request_my_offering_repository(text)', 'jsonb',
    null, null, null, 'suites 03, 05'),
  ('public.review_assignment_submission(text,uuid,boolean,integer,integer,text,text)', 'score_event_id,submission_id,profile_id,assignment_id,subpart_key,completed,points_awarded_numerator,points_awarded_denominator,credit_numerator,credit_denominator,feedback,reviewer_profile_id,reviewer_role,reviewed_at',
    $$select * from public.review_assignment_submission(t.offering('a'), t.id('manual_submission'), true, 1, 1, 'good work', 'matrix-review-1')$$,
    array['owner', 'instructor'], null, null),
  ('public.rotate_my_challenge_ticket(integer)', 'ticket,generation,created_at,rotated_at',
    $$select * from public.rotate_my_challenge_ticket(1)$$, array['memberCourseA', 'memberCourseB', 'multiCourseParticipant', 'revokedParticipant', 'suspendedParticipant'], null, null),
  ('public.set_offering_enrollment_mode(text,public.offering_enrollment_mode)', 'offering_enrollment_mode',
    $$select * from public.set_offering_enrollment_mode(t.offering('a'), 'closed')$$, array['owner', 'instructor'], null, null),
  ('public.set_my_assignment_bookmark(text,text,text,text,boolean)', 'offering_key,assignment_key,assignment_version,subpart_key,completed,updated_at',
    $$select * from public.set_my_assignment_bookmark(t.offering('a'), 'static-one', t.assignment_version('static-one'), 'bookmark', true)$$,
    array['memberCourseA', 'multiCourseParticipant'], null, null),
  ('public.submit_assignment_answer(uuid,text,text,text)', 'submission_id,assignment_id,subpart_key,verdict,points_awarded_numerator,points_awarded_denominator,attempt_number,generation_id,submitted_at',
    $$select * from public.submit_assignment_answer(t.assignment_id('scoring-one'), 'letmein', 'matrix-answer-right', 'required')$$,
    array['memberCourseA'], array['PT404', 'PT409'], null),
  ('public.update_my_profile(text)', 'display_name,created_at,updated_at',
    $$select * from public.update_my_profile('Matrix')$$, array['@people'], null, null);

select extensions.is_empty(
  $$select routine.oid::regprocedure
    from pg_proc as routine
    where routine.pronamespace = 'public'::regnamespace
      and routine.oid not in (select access.routine from t.rpc_access as access)$$,
  'every public routine states who may call it or which suites cover it'
);
select extensions.is_empty(
  $$select access.routine, outputs.actual
    from t.rpc_access as access
    join pg_proc as routine on routine.oid = access.routine
    cross join lateral (
      select coalesce(
        (select string_agg(argument.name, ',' order by argument.position)
         from unnest(routine.proargnames, routine.proargmodes)
           with ordinality as argument(name, mode, position)
         where argument.mode in ('t', 'o')),
        format_type(routine.prorettype, null) || case when routine.proretset then '[]' else '' end
      ) as actual
    ) as outputs
    where outputs.actual <> access.returns$$,
  'every public routine returns exactly its declared output columns'
);

select t.only(
  access.call, access.allow, 'only its listed callers may call ' || access.routine::text,
  access.person_denied
)
from t.rpc_access as access
where access.call is not null
order by access.routine::text;

-- Object references from another offering: a caller who is staff or a participant
-- somewhere must not reach that offering's rows by naming them.
select t.only($$select * from public.get_offering_assignment_submission(t.offering('a'), t.id('b_submission'))$$,
  '{}', 'staff of one offering cannot read a submission of another by passing their own offering');
select t.only($$select * from public.review_assignment_submission(t.offering('a'), t.id('b_manual_submission'),
    true, 1, 1, 'cross-offering', 'matrix-review-cross')$$,
  '{}', 'staff of one offering cannot review a submission of another');
select t.only($$select * from public.get_offering_assignment_submission(t.offering('b'), t.id('b_submission'))$$,
  array['owner'], 'only staff of the submission''s own offering can read it');
select t.only($$select * from public.get_my_assignment_submission(t.id('b_submission'))$$,
  array['memberCourseB'], 'a participant''s submission is readable only by that participant');
select t.only($$select * from public.submit_assignment_answer(t.assignment_id('scoring-b', 'b'), 'letmein',
    'matrix-answer-cross', 'required')$$,
  array['memberCourseB'], 'only the participant holding a generation can answer in that offering',
  array['PT404', 'PT409']);

-- Writes that name another offering's objects change nothing there. The owner
-- is staff of both offerings, which makes the confusion possible to try.
select t.act('emptyParticipant', $$select public.request_offering_access(t.offering('b'), 'cross-offering target')$$);
select t.remember('b_request', (select request_row.id::text from private.offering_access_requests as request_row
  where request_row.offering_id = t.offering_id('b') and request_row.requester_profile_id = t.profile('emptyParticipant')
    and request_row.status = 'pending'));
select t.act('memberCourseB', $$select public.request_offering_access(t.offering('a'), 'own-offering target')$$);
select t.remember('a_request', (select request_row.id::text from private.offering_access_requests as request_row
  where request_row.offering_id = t.offering_id('a') and request_row.requester_profile_id = t.profile('memberCourseB')
    and request_row.status = 'pending'));
select t.is('owner', $$select public.approve_offering_access_requests(t.offering('a'),
    array[t.id('a_request'), t.id('b_request')])$$,
  1, 'an approval naming requests of two offerings approves only the one in its own offering');
select t.row_count('private.offering_access_requests', jsonb_build_object('id', t.id('a_request'), 'status', 'approved'),
  1, 'the request in the approving offering is approved');
select t.row_count('private.offering_access_requests', jsonb_build_object('id', t.id('b_request'), 'status', 'pending'),
  1, 'naming another offering''s request in an approval leaves it pending');
select t.is('owner', $$select public.reject_offering_access_requests(t.offering('a'), array[t.id('b_request')], 'cross')$$,
  0, 'a rejection naming another offering''s request rejects nothing');
select t.row_count('private.offering_access_requests', jsonb_build_object('id', t.id('b_request'), 'status', 'pending'),
  1, 'naming another offering''s request in a rejection leaves it pending');
select t.only($$select * from public.extend_assignment_group_deadline(t.offering('a'), 'scoring-week',
    '2100-01-01T00:00:00Z', 'cross-offering participant', 'matrix-extension-cross', t.profile('memberCourseB'))$$,
  '{}', 'a deadline extension cannot target a participant who is not in the offering',
  array['PT404']);

-- Every row returned to a person is that person's own.
select t.only_own($$select * from public.list_my_assignment_submissions(t.offering('a'), 'scoring-one', null, null, 50)$$,
  'submission_id', $$select 1 from private.assignment_submissions where submission_id = $1::uuid and profile_id = $2$$,
  'a participant lists only their own submissions');
select t.only_own($$select * from public.list_my_assignment_submissions(t.offering('b'), 'scoring-b', null, null, 50)$$,
  'submission_id', $$select 1 from private.assignment_submissions where submission_id = $1::uuid and profile_id = $2$$,
  'a fellow participant of an offering lists none of its other participants'' submissions');
select t.only_own($$select * from public.list_my_activity(null, 50)$$,
  'event_id', $$select 1 from private.participant_activity_events where event_id = $1::bigint and profile_id = $2$$,
  'a person lists only their own activity');
select t.only_own($$select * from public.list_my_offering_access_requests()$$,
  'request_id', $$select 1 from private.offering_access_requests where id = $1::uuid and requester_profile_id = $2$$,
  'a person lists only their own access requests');

-- What a caller gets back never reaches beyond their own memberships.
select extensions.is_empty(
  $$select actor.key, offering ->> 'offering_key'
    from t.actors as actor
    cross join lateral t.rows(
      actor.key, 'select jsonb_array_elements(public.list_my_offerings() -> ''offerings'') as offering'
    ) as listed
    cross join lateral (select listed -> 'offering' as offering) as entry
    where actor.kind = 'persona'
      and not exists (
        select 1
        from public.offering_memberships as membership
        join public.offerings as offering on offering.id = membership.offering_id
        where membership.profile_id = t.profile(actor.key)
          and membership.status = 'active'
          and offering.offering_key = offering ->> 'offering_key'
      )$$,
  'list_my_offerings returns only offerings the caller is an active member of'
);

select * from extensions.finish();
rollback;
