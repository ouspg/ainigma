begin;
\ir fixtures/toolkit.sql

select extensions.plan(21);

-- The access matrix of the public API. Every public routine has a row, or the
-- first assertion fails, so an endpoint cannot be added without stating who
-- may call it. A row either gives a call that needs no prior state, with the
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
  ('public.add_course_roster_allowlist_entry(text,public.course_roster_identifier_kind,text)', 'jsonb',
    null, null, null, 'suites 03'),
  ('public.approve_course_access_requests(text,uuid[])', 'integer',
    null, null, null, 'suites 03, 05'),
  ('public.clear_my_activity(bigint)', 'bigint',
    null, null, null, 'suites 18'),
  ('public.extend_assignment_group_deadline(text,text,timestamp with time zone,text,text,uuid)', 'offering_key,group_key,target_profile_id,effective_deadline,event_id,extended_at',
    null, null, null, 'suites 08, 17'),
  ('public.get_course_assignment_submission(text,uuid)', 'submission_id,profile_id,learner_display_name,assignment_id,assignment_key,assignment_version,subpart_key,grading_mode,verdict,automatic_points_awarded_numerator,automatic_points_awarded_denominator,attempt_number,generation_id,submitted_answer,answer_available,submitted_at,current_completed,current_points_awarded_numerator,current_points_awarded_denominator,completion_source,review_event_id,review_completed,review_credit_numerator,review_credit_denominator,review_points_awarded_numerator,review_points_awarded_denominator,review_feedback,reviewer_profile_id,reviewer_display_name,reviewer_role,reviewed_at',
    null, null, null, 'suites 20'),
  ('public.get_my_assignment_download(uuid,uuid)', 'output_id,output_key,download_name,media_type,object_ref,object_digest,size_bytes',
    null, null, null, 'suites 18'),
  ('public.get_my_assignment_generation(uuid)', 'assignment_id,assignment_key,current_generation_id,current_status,current_assignment_version,current_backend,pending_generation_id,pending_status,pending_assignment_version,pending_backend,generation_locked,started_at',
    null, null, null, 'suites 09, 13'),
  ('public.get_my_assignment_instance(uuid)', 'instance_id,assignment_id,assignment_key,assignment_version,state,authorized_at,provisioning_deadline_at,expires_at,ready_at,stopped_at,connection_protocol,connection_host,connection_port',
    null, null, null, 'suites 14, 19'),
  ('public.get_my_assignment_outputs(uuid)', 'generation_id,output_id,output_key,output_kind,download_name,media_type,object_digest,size_bytes,instruction_data',
    null, null, null, 'suites 18, 19'),
  ('public.get_my_assignment_progress(text,text)', 'assignment_id,assignment_key,assignment_version,subpart_key,subpart_type,required,weight,available_points_numerator,available_points_denominator,earned_points_numerator,earned_points_denominator,completed,completion_source,bookmarked,effective_deadline,generation_locked,progress_status,required_subparts_completed,required_subparts_total,earned_points_total_numerator,earned_points_total_denominator,available_points_total_numerator,available_points_total_denominator,required_progress_percent',
    null, null, null, 'suites 10, 17, 19, 20'),
  ('public.get_my_assignment_submission(uuid)', 'submission_id,assignment_id,assignment_key,assignment_version,subpart_key,grading_mode,verdict,automatic_points_awarded_numerator,automatic_points_awarded_denominator,attempt_number,generation_id,submitted_answer,answer_available,submitted_at,current_completed,current_points_awarded_numerator,current_points_awarded_denominator,completion_source,review_event_id,review_completed,review_credit_numerator,review_credit_denominator,review_points_awarded_numerator,review_points_awarded_denominator,review_feedback,reviewer_role,reviewed_at',
    null, null, null, 'suites 20'),
  ('public.get_my_assignment_workspace_status(uuid)', 'assignment_id,assignment_key,assignment_version,has_instance,workspace_state,generation_id,instance_id,requested_at,failure_code,support_reference',
    null, null, null, 'suites 18, 19'),
  ('public.get_my_challenge_connection_status()', 'assignment_id,assignment_key,instance_state,connection_host,connection_port,challenge_enabled,max_concurrent_sessions,remaining_admissions,retry_at,session_duration_seconds,idle_timeout_seconds,max_input_bytes,max_output_bytes,last_outcome,last_outcome_at,bucket_capacity,refill_tokens,refill_period_seconds,rolling_hour_limit',
    $$select * from public.get_my_challenge_connection_status()$$, array['@people'], null, null),
  ('public.get_my_challenge_ticket()', 'ticket,generation,created_at,rotated_at',
    $$select * from public.get_my_challenge_ticket()$$, array['memberCourseA', 'memberCourseB', 'multiCourseLearner', 'revokedLearner', 'suspendedLearner'], array['empty'], null),
  ('public.get_my_course_membership(text)', 'offering_key,course_definition_key,course_definition_release_id',
    $$select * from public.get_my_course_membership(t.offering('a'))$$, array['owner', 'instructor', 'memberCourseA', 'multiCourseLearner'], array['empty'], null),
  ('public.get_my_course_progress(text)', 'offering_key,required_subparts_completed,required_subparts_total,earned_points_numerator,earned_points_denominator,available_points_numerator,available_points_denominator,progress_percent,progress_status,locked_assignments',
    $$select * from public.get_my_course_progress(t.offering('a'))$$, array['memberCourseA', 'multiCourseLearner'], null, null),
  ('public.get_my_course_repository(text)', 'jsonb',
    $$select * from public.get_my_course_repository(t.offering('a'))$$, array['memberCourseA', 'multiCourseLearner'], null, null),
  ('public.get_my_learning_workspace()', 'jsonb',
    $$select public.get_my_learning_workspace()$$, array['@people'], null, null),
  ('public.get_my_profile()', 'display_name,created_at,updated_at',
    $$select * from public.get_my_profile()$$, array['@people'], null, null),
  ('public.list_available_courses()', 'offering_key,course_definition_key,course_definition_release_id,code,enrollment_mode,starts_at,ends_at,external_url',
    $$select * from public.list_available_courses()$$, array['@people', 'anon', 'authenticated_without_subject', 'unprovisioned_user'], null, null),
  ('public.list_course_access_requests(text,public.course_access_request_status,text)', 'request_id,offering_key,display_name,external_user_id,external_user_handle,verified_email,reason,status,authorization_status,requested_at,decided_at,external_access_state',
    $$select * from public.list_course_access_requests(t.offering('a'), 'pending', null)$$, array['owner', 'instructor'], null, null),
  ('public.list_course_assignment_grades(text,text,bigint,integer)', 'profile_id,learner_display_name,assignment_id,assignment_key,assignment_version,subpart_key,required,weight,available_points_numerator,available_points_denominator,earned_points_numerator,earned_points_denominator,credit_numerator,credit_denominator,completion_source,generation_id,grading_event_id,attempt_number,verified_at,effective_deadline,generation_locked',
    $$select * from public.list_course_assignment_grades(t.offering('a'), null, null, 10)$$, array['owner', 'instructor'], null, null),
  ('public.list_course_assignment_submissions(text,text,timestamp with time zone,uuid,integer)', 'submission_id,profile_id,learner_display_name,assignment_id,assignment_key,assignment_version,subpart_key,grading_mode,verdict,automatic_points_awarded_numerator,automatic_points_awarded_denominator,attempt_number,generation_id,submitted_at,current_completed,current_points_awarded_numerator,current_points_awarded_denominator,completion_source,review_event_id,review_completed,review_credit_numerator,review_credit_denominator,review_points_awarded_numerator,review_points_awarded_denominator,reviewed_at',
    null, null, null, 'suites 11'),
  ('public.list_course_roster(text)', 'display_name,role,status,created_at,suspended_at,revoked_at',
    $$select * from public.list_course_roster(t.offering('a'))$$, array['owner', 'instructor'], null, null),
  ('public.list_my_activity(bigint,integer)', 'event_id,offering_key,course_definition_key,assignment_id,assignment_key,activity_kind,occurred_at,is_cleared',
    $$select * from public.list_my_activity(null, 10)$$, array['@people'], null, null),
  ('public.list_my_assignment_instances(text,text)', 'instance_id,assignment_id,assignment_key,assignment_version,state,authorized_at,provisioning_deadline_at,expires_at,ready_at,stopped_at,connection_protocol,connection_host,connection_port',
    $$select * from public.list_my_assignment_instances(t.offering('a'), null)$$, array['memberCourseA', 'multiCourseLearner'], null, null),
  ('public.list_my_assignment_submissions(text,text,timestamp with time zone,uuid,integer)', 'submission_id,assignment_id,assignment_key,assignment_version,subpart_key,grading_mode,verdict,automatic_points_awarded_numerator,automatic_points_awarded_denominator,attempt_number,generation_id,submitted_at,current_completed,current_points_awarded_numerator,current_points_awarded_denominator,completion_source,review_event_id,review_completed,review_credit_numerator,review_credit_denominator,review_points_awarded_numerator,review_points_awarded_denominator,review_feedback,reviewer_role,reviewed_at',
    null, null, null, 'suites 20'),
  ('public.list_my_course_access_requests()', 'offering_key,course_definition_key,request_id,status,reason,requested_at,decided_at,external_access_state',
    $$select * from public.list_my_course_access_requests()$$, array['@people'], null, null),
  ('public.list_my_courses()', 'jsonb',
    $$select public.list_my_courses()$$, array['@people'], null, null),
  ('public.receive_external_platform_webhook(private.external_provider_kind,private.external_webhook_delivery_id,private.external_webhook_event_name,private.external_webhook_action,jsonb)', 'boolean',
    null, null, null, 'suites 06'),
  ('public.reject_course_access_requests(text,uuid[],text)', 'integer',
    null, null, null, 'suites 03, 05'),
  ('public.request_assignment_generation(uuid,text,text)', 'assignment_id,assignment_key,assignment_version,backend,generation_id,status,slot,requested_at,ready_at',
    null, null, null, 'suites 09, 10, 11, 12, 13, 17, 18, 19, 20'),
  ('public.request_assignment_instance_restart(uuid,text)', 'control_operation_id,instance_id,generation_id,control_kind,control_status,successor_generation_id,successor_generation_status,instance_state,requested_at,completed_at',
    null, null, null, 'suites 14'),
  ('public.request_assignment_instance_stop(uuid,text)', 'control_operation_id,instance_id,generation_id,control_kind,control_status,successor_generation_id,successor_generation_status,instance_state,requested_at,completed_at',
    null, null, null, 'suites 14, 18'),
  ('public.request_course_access(text,text)', 'jsonb',
    null, null, null, 'suites 03, 05'),
  ('public.request_my_course_repository(text)', 'jsonb',
    null, null, null, 'suites 03, 05'),
  ('public.review_assignment_submission(text,uuid,boolean,integer,integer,text,text)', 'grading_event_id,submission_id,profile_id,assignment_id,subpart_key,completed,points_awarded_numerator,points_awarded_denominator,credit_numerator,credit_denominator,feedback,reviewer_profile_id,reviewer_role,reviewed_at',
    null, null, null, 'suites 20'),
  ('public.rotate_my_challenge_ticket(integer)', 'ticket,generation,created_at,rotated_at',
    $$select * from public.rotate_my_challenge_ticket(1)$$, array['memberCourseA', 'memberCourseB', 'multiCourseLearner', 'revokedLearner', 'suspendedLearner'], null, null),
  ('public.set_course_enrollment_mode(text,public.course_enrollment_mode)', 'course_enrollment_mode',
    $$select * from public.set_course_enrollment_mode(t.offering('a'), 'closed')$$, array['owner', 'instructor'], null, null),
  ('public.set_my_assignment_bookmark(text,text,text,text,boolean)', 'offering_key,assignment_key,assignment_version,subpart_key,completed,updated_at',
    null, null, null, 'suites 09, 10, 17'),
  ('public.submit_assignment_answer(uuid,text,text,text)', 'submission_id,assignment_id,subpart_key,verdict,points_awarded_numerator,points_awarded_denominator,attempt_number,generation_id,submitted_at',
    null, null, null, 'suites 10, 11, 12, 13, 17, 18, 19, 20'),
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

-- What a caller gets back never reaches beyond their own memberships.
select extensions.is_empty(
  $$select actor.key, course ->> 'offering_key'
    from t.actors as actor
    cross join lateral t.rows(
      actor.key, 'select jsonb_array_elements(public.list_my_courses() -> ''courses'') as course'
    ) as listed
    cross join lateral (select listed -> 'course' as course) as entry
    where actor.kind = 'persona'
      and not exists (
        select 1
        from public.course_memberships as membership
        join public.courses as offering on offering.id = membership.course_id
        where membership.profile_id = t.profile(actor.key)
          and membership.status = 'active'
          and offering.offering_key = course ->> 'offering_key'
      )$$,
  'list_my_courses returns only offerings the caller is an active member of'
);

select * from extensions.finish();
rollback;
