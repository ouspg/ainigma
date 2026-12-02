begin;
\ir fixtures/toolkit.sql

select extensions.plan(41);

-- The complete grant manifest: every privilege each audited role holds on the
-- application's schemas, routines and tables. Anything granted beyond a list,
-- or missing from it, fails, so a grant can only change here, on purpose.
-- Roles are audited unless fixtures/world.sql names them a trusted platform
-- role. Behaviour behind these grants is tested in the scenario suites.

select t.application_privileges_held_only_by(
  '{ainigma_artifact_builder,ainigma_artifact_storage_uploader,ainigma_external_provisioning_worker,ainigma_ingress,ainigma_instance_worker,ainigma_maintenance,ainigma_publisher,anon,authenticated,service_role}',
  'no other audited role holds any privilege on application routines or tables'
);

select t.role_can_only(
  'ainigma_artifact_builder',
  p_schemas => array[
    'private:USAGE',
    'public:USAGE'
  ],
  p_executes => array[
    'private.assignment_download_object_name(uuid,text,text)',
    'private.claim_assignment_artifact_build(uuid,uuid,integer)',
    'private.claim_next_assignment_work(uuid,text,integer,jsonb)',
    'private.complete_assignment_artifact_build(uuid,uuid,text,text)',
    'private.fail_assignment_artifact_build(uuid,uuid,text)',
    'private.get_assignment_work_input(uuid,uuid)',
    'private.register_assignment_generation_output(uuid,uuid,text,text,text,text,text,text,bigint,jsonb)',
    'private.register_generated_assignment_verifier(uuid,uuid,text,text,uuid)',
    'private.renew_assignment_artifact_build(uuid,uuid,integer)',
    'private.start_worker_process(uuid)'
  ]::regprocedure[],
  p_reads => '{}',
  p_writes => '{}'
);

select t.role_can_only(
  'ainigma_artifact_storage_uploader',
  p_schemas => array[
    'private:USAGE',
    'public:USAGE',
    'storage:USAGE'
  ],
  p_executes => array[
    'private.can_upload_assignment_download_object(text,text)'
  ]::regprocedure[],
  p_reads => '{}',
  p_writes => '{}'
);

select t.role_can_only(
  'ainigma_external_provisioning_worker',
  p_schemas => array[
    'private:USAGE',
    'public:USAGE'
  ],
  p_executes => array[
    'private.claim_offering_repository_provisioning(integer,uuid,uuid,text)',
    'private.claim_external_invitation(text,uuid,uuid)',
    'private.claim_external_platform_webhook(private.external_provider_kind)',
    'private.complete_offering_repository_provisioning(uuid,uuid,uuid,text,text,text)',
    'private.complete_external_invitation(uuid,uuid,bigint,integer,text,text,text,boolean)',
    'private.complete_external_platform_webhook(private.external_provider_kind,private.external_webhook_delivery_id,uuid)',
    'private.confirm_external_offering_access(uuid,uuid,text,text,text,text,text)',
    'private.list_external_offering_access_to_reconcile()',
    'private.record_offering_repository_provisioning_failure(uuid,uuid,uuid,text,boolean)',
    'private.record_external_offering_access_check_failure(uuid,uuid,text)',
    'private.record_external_offering_access_membership_absence(uuid,uuid)',
    'private.record_external_offering_access_status(uuid,uuid,private.external_offering_access_state,text)',
    'private.repository_provisioning_identity(uuid,uuid,uuid)'
  ]::regprocedure[],
  p_reads => array[
    'private.track_external_email_domains.track_key',
    'private.track_external_email_domains.domain_suffix',
    'private.track_external_groups.track_key',
    'private.track_external_groups.email_domain_enforced',
    'public.offerings.track_key',
    'public.offerings.id'
  ],
  p_writes => '{}'
);

select t.role_can_only(
  'ainigma_ingress',
  p_schemas => array[
    'private:USAGE',
    'public:USAGE'
  ],
  p_executes => array[
    'private.admit_challenge_connection(bytea,uuid,uuid)',
    'private.close_challenge_sessions(uuid,jsonb)',
    'private.renew_challenge_sessions(uuid,jsonb)',
    'private.start_ingress_process(uuid)'
  ]::regprocedure[],
  p_reads => '{}',
  p_writes => '{}'
);

select t.role_can_only(
  'ainigma_instance_worker',
  p_schemas => array[
    'private:USAGE',
    'public:USAGE'
  ],
  p_executes => array[
    'private.claim_assignment_instance_cleanup(uuid,uuid,integer)',
    'private.claim_assignment_instance_provision(uuid,uuid,integer)',
    'private.claim_next_assignment_work(uuid,text,integer,jsonb)',
    'private.claim_worker_challenge_session(uuid,uuid)',
    'private.close_challenge_sessions(uuid,jsonb)',
    'private.complete_assignment_instance_cleanup(uuid,uuid,uuid,uuid)',
    'private.complete_assignment_instance_provision(uuid,uuid,uuid,uuid,text,text,text,integer)',
    'private.fail_assignment_instance_provision(uuid,uuid,uuid,uuid,text)',
    'private.get_assignment_work_input(uuid,uuid)',
    'private.renew_assignment_instance_cleanup(uuid,uuid,integer)',
    'private.renew_assignment_instance_provision(uuid,uuid,integer)',
    'private.renew_challenge_sessions(uuid,jsonb)',
    'private.report_assignment_instance_lost(uuid,uuid,uuid)',
    'private.start_worker_process(uuid)'
  ]::regprocedure[],
  p_reads => '{}',
  p_writes => '{}'
);

select t.role_can_only(
  'ainigma_maintenance',
  p_schemas => array[
    'extensions:USAGE',
    'private:USAGE',
    'public:USAGE'
  ],
  p_executes => array[
    'private.activate_offering_membership_from_request(uuid,text)',
    'private.add_offering_membership(uuid,uuid,private.offering_membership_role,uuid,text)',
    'private.advance_open_offerings_to_release(uuid)',
    'private.backfill_assignment_ingress_policies(uuid,integer)',
    'private.backfill_challenge_tickets(uuid,integer)',
    'private.bind_ingress_worker_endpoint(uuid,uuid)',
    'private.bind_instance_worker_offering(uuid,uuid)',
    'private.branch_offering(text,uuid,text,uuid,timestamp with time zone,timestamp with time zone,text,private.offering_membership_verification)',
    'private.claim_offering_repository_provisioning(integer,uuid,uuid,text)',
    'private.complete_offering_repository_provisioning(uuid,uuid,uuid,text,text,text)',
    'private.configure_assignment_instance_capacity(integer,integer,integer,integer,integer)',
    'private.confirm_external_offering_access(uuid,uuid,text,text,text,text,text)',
    'private.enqueue_offering_repository_provisioning(uuid,uuid)',
    'private.ensure_auth_user_profile(uuid)',
    'private.list_external_offering_access_to_reconcile()',
    'private.purge_assignment_submission_answers(integer)',
    'private.purge_external_platform_webhook_events(interval)',
    'private.reconcile_auth_identities()',
    'private.reconcile_auth_users()',
    'private.record_offering_repository_provisioning_failure(uuid,uuid,uuid,text,boolean)',
    'private.record_external_offering_access_check_failure(uuid,uuid,text)',
    'private.record_external_offering_access_invitation(uuid,uuid,private.external_invitation_method,text,text)',
    'private.record_external_offering_access_membership_absence(uuid,uuid)',
    'private.record_external_offering_access_status(uuid,uuid,private.external_offering_access_state,text)',
    'private.register_assignment_verifier_pepper(uuid)',
    'private.register_track_release(text,text,text,text)',
    'private.register_ingress_host(uuid,name,text,bigint)',
    'private.register_worker_assignment_support(uuid,private.assignment_backend,private.assignment_capability[],jsonb)',
    'private.register_worker_host(uuid,name,private.worker_kind,text,uuid)',
    'private.register_worker_ingress_endpoint(uuid,uuid,uuid,private.ingress_transport_kind,text,bigint,text,integer,text,boolean)',
    'private.report_identity_anomalies()',
    'private.set_worker_ingress_endpoint_enabled(uuid,uuid,boolean)',
    'private.sync_auth_identity(uuid)',
    'private.transfer_offering_ownership(uuid,uuid,uuid,text)',
    'private.transition_offering_membership(uuid,uuid,private.offering_membership_role,private.offering_membership_status,uuid,text)'
  ]::regprocedure[],
  p_reads => array[
    'private.offering_access_requests.offering_id',
    'private.offering_access_requests.decided_at',
    'private.offering_access_requests.decided_by',
    'private.offering_access_requests.decision_reason',
    'private.offering_access_requests.decision_source',
    'private.offering_access_requests.id',
    'private.offering_access_requests.reason',
    'private.offering_access_requests.requested_at',
    'private.offering_access_requests.requested_role',
    'private.offering_access_requests.requester_profile_id',
    'private.offering_access_requests.status',
    'private.offering_roster_allowlist.offering_id',
    'private.offering_roster_allowlist.id',
    'private.offering_roster_allowlist.identifier_issuer',
    'private.offering_roster_allowlist.identifier_kind',
    'private.offering_roster_allowlist.identifier_scheme_version',
    'private.offering_roster_allowlist.imported_at',
    'private.offering_roster_allowlist.imported_by',
    'private.offering_roster_allowlist.normalized_identifier_value',
    'private.offering_roster_allowlist.revoked_at',
    'private.offering_roster_allowlist.role',
    'private.offering_roster_allowlist.source',
    'private.offering_roster_allowlist.status',
    'private.external_offering_access.accepted_at',
    'private.external_offering_access.access_request_id',
    'private.external_offering_access.consecutive_membership_absences',
    'private.external_offering_access.offering_id',
    'private.external_offering_access.external_group_handle',
    'private.external_offering_access.external_group_id',
    'private.external_offering_access.external_invitation_id',
    'private.external_offering_access.external_user_handle',
    'private.external_offering_access.external_user_id',
    'private.external_offering_access.failure_code',
    'private.external_offering_access.invitation_method',
    'private.external_offering_access.invitation_target',
    'private.external_offering_access.invited_at',
    'private.external_offering_access.last_checked_at',
    'private.external_offering_access.profile_id',
    'private.external_offering_access.state',
    'private.external_offering_access.work_message_id',
    'private.external_platform_webhook_events.action',
    'private.external_platform_webhook_events.attempt_count',
    'private.external_platform_webhook_events.created_at',
    'private.external_platform_webhook_events.delivery_id',
    'private.external_platform_webhook_events.event_name',
    'private.external_platform_webhook_events.last_error',
    'private.external_platform_webhook_events.lease_token',
    'private.external_platform_webhook_events.payload',
    'private.external_platform_webhook_events.processed_at',
    'private.external_platform_webhook_events.provider_kind',
    'private.external_platform_webhook_events.state',
    'private.external_platform_webhook_events.updated_at',
    'private.external_platform_webhook_events.work_message_id',
    'private.external_platform_webhook_events.work_receipt'
  ],
  p_writes => array[
    'private.offering_access_requests:INSERT',
    'private.offering_access_requests:UPDATE',
    'private.offering_roster_allowlist:INSERT',
    'private.offering_roster_allowlist:UPDATE',
    'private.external_offering_access:INSERT',
    'private.external_offering_access:UPDATE',
    'private.external_platform_webhook_events:INSERT',
    'private.external_platform_webhook_events:UPDATE'
  ]
);

select t.role_can_only(
  'ainigma_publisher',
  p_schemas => array[
    'private:USAGE',
    'public:USAGE'
  ],
  p_executes => array[
    'private.configure_github_track(text,text,text,text,text,text)',
    'private.provision_live_offering(text,text,text,uuid,timestamp with time zone,timestamp with time zone,text,private.offering_membership_verification,private.offering_status)',
    'private.publish_assignment_ingress_policy(uuid,jsonb)',
    'private.publish_assignment_release(text,uuid,jsonb,uuid)',
    'private.publish_offering_assignments(text,jsonb)',
    'private.publish_track_release_assignments(uuid,jsonb)',
    'private.register_assignment_definition(text,text)',
    'private.register_assignment_version_subpart(uuid,text,private.assignment_subpart_type,integer,boolean,private.assignment_normalizer,private.assignment_verifier_kind,integer,private.assignment_scoring_mode,boolean)',
    'private.register_assignment_version(uuid,text,private.assignment_backend,integer,integer,private.assignment_capability[],jsonb,text)',
    'private.register_track_release(text,text,text,text)',
    'private.register_shared_assignment_verifier(uuid,text,text,uuid)'
  ]::regprocedure[],
  p_reads => '{}',
  p_writes => '{}'
);

select t.role_can_only(
  'anon',
  p_schemas => array[
    'auth:USAGE',
    'extensions:USAGE',
    'graphql:USAGE',
    'graphql_public:USAGE',
    'public:USAGE',
    'realtime:USAGE',
    'storage:USAGE',
    'supabase_functions:USAGE'
  ],
  p_executes => array[
    'public.list_available_offerings()'
  ]::regprocedure[],
  p_reads => '{}',
  p_writes => '{}'
);

select t.role_can_only(
  'authenticated',
  p_schemas => array[
    'auth:USAGE',
    'extensions:USAGE',
    'graphql:USAGE',
    'graphql_public:USAGE',
    'public:USAGE',
    'realtime:USAGE',
    'storage:USAGE',
    'supabase_functions:USAGE'
  ],
  p_executes => array[
    'private.can_download_assignment_object(text,text)',
    'public.add_offering_roster_allowlist_entry(text,public.offering_roster_identifier_kind,text)',
    'public.approve_offering_access_requests(text,uuid[])',
    'public.clear_my_activity(bigint)',
    'public.extend_assignment_group_deadline(text,text,timestamp with time zone,text,text,uuid)',
    'public.get_offering_assignment_submission(text,uuid)',
    'public.get_my_assignment_download(uuid,uuid)',
    'public.get_my_assignment_generation(uuid)',
    'public.get_my_assignment_instance(uuid)',
    'public.get_my_assignment_outputs(uuid)',
    'public.get_my_assignment_progress(text,text)',
    'public.get_my_assignment_submission(uuid)',
    'public.get_my_assignment_workspace_status(uuid)',
    'public.get_my_challenge_connection_status()',
    'public.get_my_challenge_ticket()',
    'public.get_my_offering_access_state(text)',
    'public.get_my_offering_membership(text)',
    'public.get_my_offering_progress(text)',
    'public.get_my_offering_repository(text)',
    'public.get_my_learning_workspace()',
    'public.get_my_profile()',
    'public.list_available_offerings()',
    'public.list_offering_access_requests(text,public.offering_access_request_status,text)',
    'public.list_offering_assignment_scores(text,text,bigint,integer)',
    'public.list_offering_assignment_submissions(text,text,timestamp with time zone,uuid,integer)',
    'public.list_offering_roster(text)',
    'public.list_my_activity(bigint,integer)',
    'public.list_my_assignment_instances(text,text)',
    'public.list_my_assignment_submissions(text,text,timestamp with time zone,uuid,integer)',
    'public.list_my_offering_access_requests()',
    'public.list_my_offerings()',
    'public.reject_offering_access_requests(text,uuid[],text)',
    'public.request_assignment_generation(uuid,text,text)',
    'public.request_assignment_instance_restart(uuid,text)',
    'public.request_assignment_instance_stop(uuid,text)',
    'public.request_offering_access(text,text)',
    'public.request_my_offering_repository(text)',
    'public.review_assignment_submission(text,uuid,boolean,integer,integer,text,text)',
    'public.rotate_my_challenge_ticket(integer)',
    'public.set_offering_enrollment_mode(text,public.offering_enrollment_mode)',
    'public.set_my_assignment_bookmark(text,text,text,text,boolean)',
    'public.submit_assignment_answer(uuid,text,text,text)',
    'public.update_my_profile(text)'
  ]::regprocedure[],
  p_reads => '{}',
  p_writes => '{}'
);

select t.role_can_only(
  'service_role',
  p_schemas => array[
    'auth:USAGE',
    'extensions:USAGE',
    'graphql:USAGE',
    'graphql_public:USAGE',
    'private:USAGE',
    'public:USAGE',
    'realtime:USAGE',
    'storage:USAGE',
    'supabase_functions:USAGE'
  ],
  p_executes => array[
    'public.receive_external_platform_webhook(private.external_provider_kind,private.external_webhook_delivery_id,private.external_webhook_event_name,private.external_webhook_action,jsonb)'
  ]::regprocedure[],
  p_reads => '{}',
  p_writes => '{}'
);

select * from extensions.finish();
rollback;
