grant usage on schema private to ainigma_range_api;
grant select on private.range_verified_sessions, private.range_operators
  to ainigma_function_owner;
grant insert on private.range_operators to ainigma_function_owner;
grant execute on function private.register_range_operator(uuid, text), private.register_range_operator(uuid, text, text) to ainigma_maintenance;
grant select, insert on private.range_manifests to ainigma_function_owner;
grant select, insert, delete on private.range_historical_registrations to ainigma_function_owner;
grant select on private.range_current_inventories, private.range_builder_git_sources to ainigma_function_owner;
grant insert on private.managed_track_members, private.track_release_sources to ainigma_function_owner;
grant execute on function
  private.register_range_inventory(uuid, jsonb),
  private.range_builder_history(uuid, uuid),
  private.register_range_historical_release(uuid, uuid, text, jsonb)
to ainigma_artifact_builder;
grant select, insert on private.range_releases, private.range_requests, private.range_operator_starts,
  private.range_snapshots, private.range_activity_events, private.range_stream_events,
  private.range_audit to ainigma_function_owner;
grant select, insert, update on private.range_agents, private.range_keys,
  private.range_runs to ainigma_function_owner;
grant select, insert, update (runner, revision) on private.range_agent_runners to ainigma_function_owner;
grant select, insert on private.range_evaluations, private.range_evaluation_trials to ainigma_function_owner;
grant delete on private.range_requests, private.range_operator_starts, private.range_snapshots,
  private.range_activity_events, private.range_stream_events, private.range_runs,
  private.range_evaluations, private.range_evaluation_trials to ainigma_function_owner;
grant update (cancelled_at) on private.range_evaluations to ainigma_function_owner;
grant update (run_id, claim_id, claim_key_id, inference_requested_at, inference_requests) on private.range_evaluation_trials to ainigma_function_owner;
grant usage, select on sequence private.range_evaluation_trials_trial_id_seq to ainigma_function_owner;
grant select on private.range_provider_owners, private.range_provider_secrets to ainigma_function_owner;
grant select, insert, update, delete on private.range_runner_leases to ainigma_function_owner;
grant execute on function private.range_provider_store(uuid, text, text, text) to ainigma_function_owner;
grant select, insert, update (revision, name, models, efforts, connection, header_names, model_defaults)
  on private.range_compatible_endpoints to ainigma_function_owner;

grant execute on function
  private.range_provider_read(uuid, text),
  private.range_provider_write(uuid, text, text, text),
  private.range_compatible_list(uuid),
  private.range_compatible_save(uuid, jsonb, text, uuid),
  private.range_compatible_remove(uuid, text, uuid),
  private.range_login(text, jsonb),
  private.range_session(text, jsonb),
  private.range_logout(text, jsonb),
  private.range_challenges(text, jsonb),
  private.range_publish(text, jsonb),
  private.range_publish_selection(text, jsonb),
  private.range_agent(text, jsonb),
  private.range_save_agent_runner(text, jsonb),
  private.range_list_agents(text, jsonb),
  private.range_agent_detail(text, jsonb),
  private.range_disable_agent(text, jsonb),
  private.range_rotate_key(text, jsonb),
  private.range_issue_key(text, jsonb),
  private.range_revoke_key(text, jsonb),
  private.range_operator_start(text, jsonb),
  private.range_evaluation_policy(),
  private.range_operator_evaluation_policy(),
  private.range_evaluation_create(text, jsonb),
  private.range_evaluation_replay(text, jsonb),
  private.range_evaluation_list(text, jsonb),
  private.range_evaluation_get(text, jsonb),
  private.range_evaluation_cancel(text, jsonb),
  private.range_evaluation_delete(text, jsonb),
  private.range_evaluation_claim(text, jsonb),
  private.range_evaluation_inference(text, jsonb),
  private.range_runner_lease(jsonb),
  private.range_runner_heartbeat(jsonb),
  private.range_runner_release(jsonb),
  private.range_runner_cleanup(),
  private.range_release_history(text, jsonb),
  private.range_evidence(text, jsonb),
  private.range_start(text, jsonb),
  private.range_target(text, jsonb),
  private.range_issue_ingress_ticket(text, jsonb),
  private.range_submit(text, jsonb),
  private.range_snapshot(text, jsonb),
  private.range_close(text, jsonb),
  private.range_record_activity(text, jsonb),
  private.range_record_stream(text, jsonb),
  private.range_activity_events(text, jsonb),
  private.range_stream(text, jsonb),
  private.range_run(text, jsonb),
  private.range_activity(text, jsonb),
  private.range_cancel(text, jsonb),
  private.range_delete_run(text, jsonb),
  private.range_evaluation_plan_owner(text, uuid, text, text),
  private.range_standings(text, jsonb),
  private.range_expire()
to ainigma_range_api;
