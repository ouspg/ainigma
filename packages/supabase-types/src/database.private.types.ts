
export type Json = string | number | boolean | null | { [key: string]: Json | undefined } | Json[]

export type Database = {

  "private": {
          Tables: {
            "auth_user_links": {
                  Row: {
                    "auth_user_id": string,"created_at": string,"profile_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "auth_user_id": string,"created_at"?: string,"profile_id": string
                  }
                  Update: {
                    "auth_user_id"?: string,"created_at"?: string,"profile_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "auth_user_links_auth_user_id_fkey"
      columns: ["auth_user_id"]
isOneToOne: true
      referencedRelation: "auth_users"
      referencedColumns: ["id"]
    }
                  ]
                },"categories": {
                  Row: {
                    "category_key": string,"created_at": string,"id": string,"offering_id": string,"submission_deadline": string | null,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "category_key": string,"created_at"?: string,"id"?: string,"offering_id": string,"submission_deadline"?: string | null,"updated_at"?: string
                  }
                  Update: {
                    "category_key"?: string,"created_at"?: string,"id"?: string,"offering_id"?: string,"submission_deadline"?: string | null,"updated_at"?: string
                  }
                  Relationships: [

                  ]
                },"category_deadline_events": {
                  Row: {
                    "actor_profile_id": string,"category_id": string,"created_at": string,"effective_deadline": string,"id": number,"idempotency_key": string,"new_deadline": string,"offering_id": string,"previous_deadline": string | null,"reason": string,"target_profile_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "actor_profile_id": string,"category_id": string,"created_at"?: string,"effective_deadline": string,"id"?: never,"idempotency_key": string,"new_deadline": string,"offering_id": string,"previous_deadline"?: string | null,"reason": string,"target_profile_id"?: string | null
                  }
                  Update: {
                    "actor_profile_id"?: string,"category_id"?: string,"created_at"?: string,"effective_deadline"?: string,"id"?: never,"idempotency_key"?: string,"new_deadline"?: string,"offering_id"?: string,"previous_deadline"?: string | null,"reason"?: string,"target_profile_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "category_deadline_events_group_fkey"
      columns: ["category_id","offering_id"]
isOneToOne: false
      referencedRelation: "categories"
      referencedColumns: ["id","offering_id"]
    },{
      foreignKeyName: "category_deadline_events_target_membership_fkey"
      columns: ["offering_id","target_profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    }
                  ]
                },"category_participant_extensions": {
                  Row: {
                    "category_id": string,"created_at": string,"extended_until": string,"offering_id": string,"profile_id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "category_id": string,"created_at"?: string,"extended_until": string,"offering_id": string,"profile_id": string,"updated_at"?: string
                  }
                  Update: {
                    "category_id"?: string,"created_at"?: string,"extended_until"?: string,"offering_id"?: string,"profile_id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "category_participant_extensions_group_fkey"
      columns: ["category_id","offering_id"]
isOneToOne: false
      referencedRelation: "categories"
      referencedColumns: ["id","offering_id"]
    },{
      foreignKeyName: "category_participant_extensions_membership_fkey"
      columns: ["offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    }
                  ]
                },"external_offering_access": {
                  Row: {
                    "accepted_at": string | null,"access_request_id": string,"consecutive_membership_absences": number,"external_group_handle": string | null,"external_group_id": string | null,"external_invitation_id": string | null,"external_user_handle": string | null,"external_user_id": string | null,"failure_code": string | null,"invitation_method": Database["private"]['Enums']["external_invitation_method"],"invitation_target": string | null,"invited_at": string | null,"last_checked_at": string | null,"offering_id": string,"profile_id": string,"state": Database["private"]['Enums']["external_offering_access_state"],"work_message_id": number | null
                  }
                  ComputedFields: never
                  Insert: {
                    "accepted_at"?: string | null,"access_request_id": string,"consecutive_membership_absences"?: number,"external_group_handle"?: string | null,"external_group_id"?: string | null,"external_invitation_id"?: string | null,"external_user_handle"?: string | null,"external_user_id"?: string | null,"failure_code"?: string | null,"invitation_method"?: Database["private"]['Enums']["external_invitation_method"],"invitation_target"?: string | null,"invited_at"?: string | null,"last_checked_at"?: string | null,"offering_id": string,"profile_id": string,"state"?: Database["private"]['Enums']["external_offering_access_state"],"work_message_id"?: number | null
                  }
                  Update: {
                    "accepted_at"?: string | null,"access_request_id"?: string,"consecutive_membership_absences"?: number,"external_group_handle"?: string | null,"external_group_id"?: string | null,"external_invitation_id"?: string | null,"external_user_handle"?: string | null,"external_user_id"?: string | null,"failure_code"?: string | null,"invitation_method"?: Database["private"]['Enums']["external_invitation_method"],"invitation_target"?: string | null,"invited_at"?: string | null,"last_checked_at"?: string | null,"offering_id"?: string,"profile_id"?: string,"state"?: Database["private"]['Enums']["external_offering_access_state"],"work_message_id"?: number | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "external_offering_access_request_offering_profile_fk"
      columns: ["access_request_id","offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "offering_access_requests"
      referencedColumns: ["id","offering_id","requester_profile_id"]
    }
                  ]
                },"external_platform_webhook_events": {
                  Row: {
                    "action": string | null,"attempt_count": number,"created_at": string,"delivery_id": string,"event_name": string,"last_error": string | null,"lease_token": string | null,"payload": NonNullable<Json>,"processed_at": string | null,"provider_kind": string,"state": Database["private"]['Enums']["external_platform_webhook_state"],"updated_at": string,"work_message_id": number | null,"work_receipt": number | null
                  }
                  ComputedFields: never
                  Insert: {
                    "action"?: string | null,"attempt_count"?: number,"created_at"?: string,"delivery_id": string,"event_name": string,"last_error"?: string | null,"lease_token"?: string | null,"payload": NonNullable<Json>,"processed_at"?: string | null,"provider_kind": string,"state"?: Database["private"]['Enums']["external_platform_webhook_state"],"updated_at"?: string,"work_message_id"?: number | null,"work_receipt"?: number | null
                  }
                  Update: {
                    "action"?: string | null,"attempt_count"?: number,"created_at"?: string,"delivery_id"?: string,"event_name"?: string,"last_error"?: string | null,"lease_token"?: string | null,"payload"?: NonNullable<Json>,"processed_at"?: string | null,"provider_kind"?: string,"state"?: Database["private"]['Enums']["external_platform_webhook_state"],"updated_at"?: string,"work_message_id"?: number | null,"work_receipt"?: number | null
                  }
                  Relationships: [

                  ]
                },"ingress_allowed_worker_endpoints": {
                  Row: {
                    "created_at": string,"endpoint_id": string,"ingress_host_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"endpoint_id": string,"ingress_host_id": string
                  }
                  Update: {
                    "created_at"?: string,"endpoint_id"?: string,"ingress_host_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "ingress_allowed_worker_endpoints_endpoint_id_fkey"
      columns: ["endpoint_id"]
isOneToOne: false
      referencedRelation: "worker_ingress_endpoints"
      referencedColumns: ["endpoint_id"]
    },{
      foreignKeyName: "ingress_allowed_worker_endpoints_ingress_host_id_fkey"
      columns: ["ingress_host_id"]
isOneToOne: false
      referencedRelation: "ingress_hosts"
      referencedColumns: ["ingress_host_id"]
    }
                  ]
                },"ingress_hosts": {
                  Row: {
                    "created_at": string,"current_process_generation": string | null,"database_login_role": unknown,"expected_peer_uid": number,"host_label": string,"ingress_host_id": string,"last_seen_at": string | null,"status": Database["private"]['Enums']["ingress_host_status"],"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"current_process_generation"?: string | null,"database_login_role": unknown,"expected_peer_uid": number,"host_label": string,"ingress_host_id": string,"last_seen_at"?: string | null,"status"?: Database["private"]['Enums']["ingress_host_status"],"updated_at"?: string
                  }
                  Update: {
                    "created_at"?: string,"current_process_generation"?: string | null,"database_login_role"?: unknown,"expected_peer_uid"?: number,"host_label"?: string,"ingress_host_id"?: string,"last_seen_at"?: string | null,"status"?: Database["private"]['Enums']["ingress_host_status"],"updated_at"?: string
                  }
                  Relationships: [

                  ]
                },"ingress_sessions": {
                  Row: {
                    "activated_at": string | null,"admitted_at": string,"close_reason": string | null,"closed_at": string | null,"endpoint_generation": string,"endpoint_id": string,"generation_id": string,"hard_deadline_at": string,"idle_timeout_seconds": number,"ingress_closed_at": string | null,"ingress_host_id": string,"ingress_input_bytes": number,"ingress_lease_expires_at": string,"ingress_output_bytes": number,"ingress_process_generation": string,"instance_id": string,"instance_incarnation": string,"managed_ticket_digest": string | null,"max_input_bytes": number,"max_output_bytes": number,"offering_id": string,"outcome": string | null,"policy_revision": number,"profile_id": string,"service_name": string,"session_id": string,"state": Database["private"]['Enums']["ingress_session_state"],"task_id": string,"ticket_generation": number | null,"updated_at": string,"worker_closed_at": string | null,"worker_host_id": string,"worker_input_bytes": number,"worker_lease_expires_at": string | null,"worker_output_bytes": number,"worker_process_generation": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "activated_at"?: string | null,"admitted_at": string,"close_reason"?: string | null,"closed_at"?: string | null,"endpoint_generation": string,"endpoint_id": string,"generation_id": string,"hard_deadline_at": string,"idle_timeout_seconds": number,"ingress_closed_at"?: string | null,"ingress_host_id": string,"ingress_input_bytes"?: number,"ingress_lease_expires_at": string,"ingress_output_bytes"?: number,"ingress_process_generation": string,"instance_id": string,"instance_incarnation": string,"managed_ticket_digest"?: string | null,"max_input_bytes": number,"max_output_bytes": number,"offering_id": string,"outcome"?: string | null,"policy_revision": number,"profile_id": string,"service_name"?: string,"session_id": string,"state"?: Database["private"]['Enums']["ingress_session_state"],"task_id": string,"ticket_generation"?: number | null,"updated_at"?: string,"worker_closed_at"?: string | null,"worker_host_id": string,"worker_input_bytes"?: number,"worker_lease_expires_at"?: string | null,"worker_output_bytes"?: number,"worker_process_generation"?: string | null
                  }
                  Update: {
                    "activated_at"?: string | null,"admitted_at"?: string,"close_reason"?: string | null,"closed_at"?: string | null,"endpoint_generation"?: string,"endpoint_id"?: string,"generation_id"?: string,"hard_deadline_at"?: string,"idle_timeout_seconds"?: number,"ingress_closed_at"?: string | null,"ingress_host_id"?: string,"ingress_input_bytes"?: number,"ingress_lease_expires_at"?: string,"ingress_output_bytes"?: number,"ingress_process_generation"?: string,"instance_id"?: string,"instance_incarnation"?: string,"managed_ticket_digest"?: string | null,"max_input_bytes"?: number,"max_output_bytes"?: number,"offering_id"?: string,"outcome"?: string | null,"policy_revision"?: number,"profile_id"?: string,"service_name"?: string,"session_id"?: string,"state"?: Database["private"]['Enums']["ingress_session_state"],"task_id"?: string,"ticket_generation"?: number | null,"updated_at"?: string,"worker_closed_at"?: string | null,"worker_host_id"?: string,"worker_input_bytes"?: number,"worker_lease_expires_at"?: string | null,"worker_output_bytes"?: number,"worker_process_generation"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "ingress_sessions_endpoint_fkey"
      columns: ["worker_host_id","endpoint_generation"]
isOneToOne: false
      referencedRelation: "worker_ingress_endpoints"
      referencedColumns: ["worker_host_id","endpoint_generation"]
    },{
      foreignKeyName: "ingress_sessions_endpoint_id_fkey"
      columns: ["endpoint_id"]
isOneToOne: false
      referencedRelation: "worker_ingress_endpoints"
      referencedColumns: ["endpoint_id"]
    },{
      foreignKeyName: "ingress_sessions_ingress_host_id_fkey"
      columns: ["ingress_host_id"]
isOneToOne: false
      referencedRelation: "ingress_hosts"
      referencedColumns: ["ingress_host_id"]
    },{
      foreignKeyName: "ingress_sessions_instance_fkey"
      columns: ["instance_id","instance_incarnation","generation_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_instances"
      referencedColumns: ["instance_id","instance_incarnation","generation_id","profile_id","task_id","offering_id"]
    },{
      foreignKeyName: "ingress_sessions_policy_fkey"
      columns: ["task_id","policy_revision"]
isOneToOne: false
      referencedRelation: "task_ingress_policies"
      referencedColumns: ["task_id","revision"]
    },{
      foreignKeyName: "ingress_sessions_task_fkey"
      columns: ["task_id","offering_id"]
isOneToOne: false
      referencedRelation: "tasks"
      referencedColumns: ["id","offering_id"]
    },{
      foreignKeyName: "ingress_sessions_worker_host_id_fkey"
      columns: ["worker_host_id"]
isOneToOne: false
      referencedRelation: "worker_hosts"
      referencedColumns: ["worker_host_id"]
    }
                  ]
                },"ingress_tickets": {
                  Row: {
                    "created_at": string,"generation": number,"profile_id": string,"revoked_at": string | null,"rotated_at": string | null,"token": string,"token_digest": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"generation"?: number,"profile_id": string,"revoked_at"?: string | null,"rotated_at"?: string | null,"token": string,"token_digest": string,"updated_at"?: string
                  }
                  Update: {
                    "created_at"?: string,"generation"?: number,"profile_id"?: string,"revoked_at"?: string | null,"rotated_at"?: string | null,"token"?: string,"token_digest"?: string,"updated_at"?: string
                  }
                  Relationships: [

                  ]
                },"managed_ingress_grants": {
                  Row: {
                    "expires_at": string,"instance_id": string,"issuer_id": string | null,"profile_id": string,"token_digest": string
                  }
                  ComputedFields: never
                  Insert: {
                    "expires_at": string,"instance_id": string,"issuer_id"?: string | null,"profile_id": string,"token_digest": string
                  }
                  Update: {
                    "expires_at"?: string,"instance_id"?: string,"issuer_id"?: string | null,"profile_id"?: string,"token_digest"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "managed_ingress_grants_instance_id_fkey"
      columns: ["instance_id"]
isOneToOne: false
      referencedRelation: "task_instances"
      referencedColumns: ["instance_id"]
    },{
      foreignKeyName: "managed_ingress_grants_profile_id_fkey"
      columns: ["profile_id"]
isOneToOne: false
      referencedRelation: "managed_participants"
      referencedColumns: ["profile_id"]
    }
                  ]
                },"managed_offerings": {
                  Row: {
                    "offering_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "offering_id": string
                  }
                  Update: {
                    "offering_id"?: string
                  }
                  Relationships: [

                  ]
                },"managed_participants": {
                  Row: {
                    "deadline": string,"flag_key_id": string | null,"offering_id": string,"profile_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "deadline": string,"flag_key_id"?: string | null,"offering_id": string,"profile_id": string
                  }
                  Update: {
                    "deadline"?: string,"flag_key_id"?: string | null,"offering_id"?: string,"profile_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "managed_participants_flag_key_fkey"
      columns: ["flag_key_id"]
isOneToOne: false
      referencedRelation: "task_flag_keys"
      referencedColumns: ["vault_secret_id"]
    },{
      foreignKeyName: "managed_participants_membership_fkey"
      columns: ["offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    },{
      foreignKeyName: "managed_participants_offering_fkey"
      columns: ["offering_id"]
isOneToOne: false
      referencedRelation: "managed_offerings"
      referencedColumns: ["offering_id"]
    }
                  ]
                },"managed_track_members": {
                  Row: {
                    "scope_key": string,"track_key": string
                  }
                  ComputedFields: never
                  Insert: {
                    "scope_key": string,"track_key": string
                  }
                  Update: {
                    "scope_key"?: string,"track_key"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "managed_track_members_scope_key_fkey"
      columns: ["scope_key"]
isOneToOne: false
      referencedRelation: "tracks"
      referencedColumns: ["track_key"]
    }
                  ]
                },"managed_worker_hosts": {
                  Row: {
                    "track_key": string,"worker_host_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "track_key": string,"worker_host_id": string
                  }
                  Update: {
                    "track_key"?: string,"worker_host_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "managed_worker_hosts_track_key_fkey"
      columns: ["track_key"]
isOneToOne: false
      referencedRelation: "tracks"
      referencedColumns: ["track_key"]
    },{
      foreignKeyName: "managed_worker_hosts_worker_host_id_fkey"
      columns: ["worker_host_id"]
isOneToOne: true
      referencedRelation: "worker_hosts"
      referencedColumns: ["worker_host_id"]
    }
                  ]
                },"offering_access_requests": {
                  Row: {
                    "decided_at": string | null,"decided_by": string | null,"decision_reason": string | null,"decision_source": Database["private"]['Enums']["offering_access_decision_source"],"id": string,"offering_id": string,"reason": string | null,"requested_at": string,"requested_role": Database["private"]['Enums']["offering_membership_role"],"requester_profile_id": string,"status": "pending"|"approved"|"rejected"|"cancelled"
                  }
                  ComputedFields: never
                  Insert: {
                    "decided_at"?: string | null,"decided_by"?: string | null,"decision_reason"?: string | null,"decision_source"?: Database["private"]['Enums']["offering_access_decision_source"],"id"?: string,"offering_id": string,"reason"?: string | null,"requested_at"?: string,"requested_role"?: Database["private"]['Enums']["offering_membership_role"],"requester_profile_id": string,"status"?: "pending"|"approved"|"rejected"|"cancelled"
                  }
                  Update: {
                    "decided_at"?: string | null,"decided_by"?: string | null,"decision_reason"?: string | null,"decision_source"?: Database["private"]['Enums']["offering_access_decision_source"],"id"?: string,"offering_id"?: string,"reason"?: string | null,"requested_at"?: string,"requested_role"?: Database["private"]['Enums']["offering_membership_role"],"requester_profile_id"?: string,"status"?: "pending"|"approved"|"rejected"|"cancelled"
                  }
                  Relationships: [

                  ]
                },"offering_access_settings": {
                  Row: {
                    "enrollment_mode": "approval_required"|"allowlist_auto"|"closed","membership_verification": Database["private"]['Enums']["offering_membership_verification"],"offering_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "enrollment_mode"?: "approval_required"|"allowlist_auto"|"closed","membership_verification"?: Database["private"]['Enums']["offering_membership_verification"],"offering_id": string
                  }
                  Update: {
                    "enrollment_mode"?: "approval_required"|"allowlist_auto"|"closed","membership_verification"?: Database["private"]['Enums']["offering_membership_verification"],"offering_id"?: string
                  }
                  Relationships: [

                  ]
                },"offering_announcements": {
                  Row: {
                    "announcement_key": string,"created_at": string,"id": string,"offering_id": string,"published_at": string,"title": string
                  }
                  ComputedFields: never
                  Insert: {
                    "announcement_key": string,"created_at"?: string,"id"?: string,"offering_id": string,"published_at"?: string,"title": string
                  }
                  Update: {
                    "announcement_key"?: string,"created_at"?: string,"id"?: string,"offering_id"?: string,"published_at"?: string,"title"?: string
                  }
                  Relationships: [

                  ]
                },"offering_membership_events": {
                  Row: {
                    "actor_profile_id": string | null,"created_at": string,"event_kind": Database["private"]['Enums']["offering_membership_event_kind"] | null,"id": number,"new_role": Database["private"]['Enums']["offering_membership_role"],"new_status": Database["private"]['Enums']["offering_membership_status"],"offering_id": string,"previous_role": Database["private"]['Enums']["offering_membership_role"] | null,"previous_status": Database["private"]['Enums']["offering_membership_status"] | null,"profile_id": string,"reason": string
                  }
                  ComputedFields: never
                  Insert: {
                    "actor_profile_id"?: string | null,"created_at"?: string,"event_kind"?: never,"id"?: never,"new_role": Database["private"]['Enums']["offering_membership_role"],"new_status": Database["private"]['Enums']["offering_membership_status"],"offering_id": string,"previous_role"?: Database["private"]['Enums']["offering_membership_role"] | null,"previous_status"?: Database["private"]['Enums']["offering_membership_status"] | null,"profile_id": string,"reason": string
                  }
                  Update: {
                    "actor_profile_id"?: string | null,"created_at"?: string,"event_kind"?: never,"id"?: never,"new_role"?: Database["private"]['Enums']["offering_membership_role"],"new_status"?: Database["private"]['Enums']["offering_membership_status"],"offering_id"?: string,"previous_role"?: Database["private"]['Enums']["offering_membership_role"] | null,"previous_status"?: Database["private"]['Enums']["offering_membership_status"] | null,"profile_id"?: string,"reason"?: string
                  }
                  Relationships: [

                  ]
                },"offering_repository_provisioning": {
                  Row: {
                    "access_request_id": string,"attempt_count": number,"created_at": string,"external_group_handle": string,"external_group_id": string,"external_repository_id": string | null,"external_repository_url": string | null,"last_error": string | null,"lease_token": string | null,"offering_id": string,"profile_id": string,"repository_name": string | null,"repository_template_name": string,"repository_template_owner": string,"state": Database["private"]['Enums']["repository_provisioning_state"],"track_key": string,"updated_at": string,"work_message_id": number | null,"work_receipt": number | null
                  }
                  ComputedFields: never
                  Insert: {
                    "access_request_id": string,"attempt_count"?: number,"created_at"?: string,"external_group_handle": string,"external_group_id": string,"external_repository_id"?: string | null,"external_repository_url"?: string | null,"last_error"?: string | null,"lease_token"?: string | null,"offering_id": string,"profile_id": string,"repository_name"?: string | null,"repository_template_name": string,"repository_template_owner": string,"state"?: Database["private"]['Enums']["repository_provisioning_state"],"track_key": string,"updated_at"?: string,"work_message_id"?: number | null,"work_receipt"?: number | null
                  }
                  Update: {
                    "access_request_id"?: string,"attempt_count"?: number,"created_at"?: string,"external_group_handle"?: string,"external_group_id"?: string,"external_repository_id"?: string | null,"external_repository_url"?: string | null,"last_error"?: string | null,"lease_token"?: string | null,"offering_id"?: string,"profile_id"?: string,"repository_name"?: string | null,"repository_template_name"?: string,"repository_template_owner"?: string,"state"?: Database["private"]['Enums']["repository_provisioning_state"],"track_key"?: string,"updated_at"?: string,"work_message_id"?: number | null,"work_receipt"?: number | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "offering_repository_provisioning_access_request_fkey"
      columns: ["access_request_id","offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "offering_access_requests"
      referencedColumns: ["id","offering_id","requester_profile_id"]
    },{
      foreignKeyName: "offering_repository_provisioning_repository_target_fkey"
      columns: ["track_key","external_group_id","external_group_handle"]
isOneToOne: false
      referencedRelation: "track_external_groups"
      referencedColumns: ["track_key","external_group_id","external_group_handle"]
    }
                  ]
                },"offering_roster_allowlist": {
                  Row: {
                    "id": string,"identifier_issuer": string,"identifier_kind": Database["private"]['Enums']["profile_identifier_kind"],"identifier_scheme_version": number,"imported_at": string,"imported_by": string | null,"normalized_identifier_value": string,"offering_id": string,"revoked_at": string | null,"role": Database["private"]['Enums']["offering_membership_role"],"source": string,"status": Database["private"]['Enums']["offering_roster_allowlist_status"]
                  }
                  ComputedFields: never
                  Insert: {
                    "id"?: string,"identifier_issuer": string,"identifier_kind": Database["private"]['Enums']["profile_identifier_kind"],"identifier_scheme_version": number,"imported_at"?: string,"imported_by"?: string | null,"normalized_identifier_value": string,"offering_id": string,"revoked_at"?: string | null,"role"?: Database["private"]['Enums']["offering_membership_role"],"source": string,"status"?: Database["private"]['Enums']["offering_roster_allowlist_status"]
                  }
                  Update: {
                    "id"?: string,"identifier_issuer"?: string,"identifier_kind"?: Database["private"]['Enums']["profile_identifier_kind"],"identifier_scheme_version"?: number,"imported_at"?: string,"imported_by"?: string | null,"normalized_identifier_value"?: string,"offering_id"?: string,"revoked_at"?: string | null,"role"?: Database["private"]['Enums']["offering_membership_role"],"source"?: string,"status"?: Database["private"]['Enums']["offering_roster_allowlist_status"]
                  }
                  Relationships: [

                  ]
                },"participant_activity_events": {
                  Row: {
                    "created_at": string,"event_id": number,"event_kind": Database["private"]['Enums']["participant_activity_kind"],"generation_id": string | null,"occurred_at": string,"offering_id": string,"offering_membership_event_id": number | null,"profile_id": string,"repository_profile_id": string | null,"task_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"event_id"?: never,"event_kind": Database["private"]['Enums']["participant_activity_kind"],"generation_id"?: string | null,"occurred_at": string,"offering_id": string,"offering_membership_event_id"?: number | null,"profile_id": string,"repository_profile_id"?: string | null,"task_id"?: string | null
                  }
                  Update: {
                    "created_at"?: string,"event_id"?: never,"event_kind"?: Database["private"]['Enums']["participant_activity_kind"],"generation_id"?: string | null,"occurred_at"?: string,"offering_id"?: string,"offering_membership_event_id"?: number | null,"profile_id"?: string,"repository_profile_id"?: string | null,"task_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "participant_activity_events_generation_fkey"
      columns: ["generation_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_generations"
      referencedColumns: ["generation_id","profile_id","task_id","offering_id"]
    },{
      foreignKeyName: "participant_activity_events_offering_membership_event_fkey"
      columns: ["offering_membership_event_id","profile_id","offering_id"]
isOneToOne: false
      referencedRelation: "offering_membership_events"
      referencedColumns: ["id","profile_id","offering_id"]
    },{
      foreignKeyName: "participant_activity_events_repository_fkey"
      columns: ["offering_id","repository_profile_id"]
isOneToOne: false
      referencedRelation: "offering_repository_provisioning"
      referencedColumns: ["offering_id","profile_id"]
    },{
      foreignKeyName: "participant_activity_events_task_fkey"
      columns: ["task_id","offering_id"]
isOneToOne: false
      referencedRelation: "tasks"
      referencedColumns: ["id","offering_id"]
    }
                  ]
                },"participant_activity_inbox_states": {
                  Row: {
                    "cleared_through_event_id": number,"created_at": string,"profile_id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "cleared_through_event_id": number,"created_at"?: string,"profile_id": string,"updated_at"?: string
                  }
                  Update: {
                    "cleared_through_event_id"?: number,"created_at"?: string,"profile_id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "participant_activity_inbox_states_cursor_fkey"
      columns: ["profile_id","cleared_through_event_id"]
isOneToOne: false
      referencedRelation: "participant_activity_events"
      referencedColumns: ["profile_id","event_id"]
    }
                  ]
                },"prebuilt_task_images": {
                  Row: {
                    "image_digest": string,"image_ref": string,"task_version_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "image_digest": string,"image_ref": string,"task_version_id": string
                  }
                  Update: {
                    "image_digest"?: string,"image_ref"?: string,"task_version_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "prebuilt_task_images_task_version_id_fkey"
      columns: ["task_version_id"]
isOneToOne: true
      referencedRelation: "task_versions"
      referencedColumns: ["id"]
    }
                  ]
                },"profile_identifiers": {
                  Row: {
                    "created_at": string,"id": string,"issuer": string,"kind": Database["private"]['Enums']["profile_identifier_kind"],"last_verified_at": string,"normalized_value": string,"profile_id": string,"provider_identity_id": string | null,"revoked_at": string | null,"scheme_version": number,"source_auth_user_id": string | null,"updated_at": string,"verified_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"id"?: string,"issuer": string,"kind": Database["private"]['Enums']["profile_identifier_kind"],"last_verified_at": string,"normalized_value": string,"profile_id": string,"provider_identity_id"?: string | null,"revoked_at"?: string | null,"scheme_version": number,"source_auth_user_id"?: string | null,"updated_at"?: string,"verified_at": string
                  }
                  Update: {
                    "created_at"?: string,"id"?: string,"issuer"?: string,"kind"?: Database["private"]['Enums']["profile_identifier_kind"],"last_verified_at"?: string,"normalized_value"?: string,"profile_id"?: string,"provider_identity_id"?: string | null,"revoked_at"?: string | null,"scheme_version"?: number,"source_auth_user_id"?: string | null,"updated_at"?: string,"verified_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "profile_identifiers_source_auth_user_id_fkey"
      columns: ["source_auth_user_id"]
isOneToOne: false
      referencedRelation: "auth_users"
      referencedColumns: ["id"]
    }
                  ]
                },"task_bookmarks": {
                  Row: {
                    "completed": boolean,"created_at": string,"offering_id": string,"profile_id": string,"stage_id": string,"stage_key": string,"task_definition_id": string,"task_id": string,"task_version_id": string,"track_release_id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "completed": boolean,"created_at"?: string,"offering_id": string,"profile_id": string,"stage_id": string,"stage_key": string,"task_definition_id": string,"task_id": string,"task_version_id": string,"track_release_id": string,"updated_at"?: string
                  }
                  Update: {
                    "completed"?: boolean,"created_at"?: string,"offering_id"?: string,"profile_id"?: string,"stage_id"?: string,"stage_key"?: string,"task_definition_id"?: string,"task_id"?: string,"task_version_id"?: string,"track_release_id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_bookmarks_membership_fkey"
      columns: ["offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    },{
      foreignKeyName: "task_bookmarks_release_mapping_fkey"
      columns: ["track_release_id","task_definition_id","task_version_id"]
isOneToOne: false
      referencedRelation: "track_release_tasks"
      referencedColumns: ["track_release_id","task_definition_id","task_version_id"]
    },{
      foreignKeyName: "task_bookmarks_stage_fkey"
      columns: ["stage_id","task_version_id","stage_key"]
isOneToOne: false
      referencedRelation: "task_version_stages"
      referencedColumns: ["id","task_version_id","stage_key"]
    },{
      foreignKeyName: "task_bookmarks_task_fkey"
      columns: ["task_id","offering_id","task_definition_id"]
isOneToOne: false
      referencedRelation: "tasks"
      referencedColumns: ["id","offering_id","task_definition_id"]
    }
                  ]
                },"task_definitions": {
                  Row: {
                    "created_at": string,"id": string,"task_key": string,"track_key": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"id"?: string,"task_key": string,"track_key": string
                  }
                  Update: {
                    "created_at"?: string,"id"?: string,"task_key"?: string,"track_key"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_definitions_track_fkey"
      columns: ["track_key"]
isOneToOne: false
      referencedRelation: "tracks"
      referencedColumns: ["track_key"]
    }
                  ]
                },"task_flag_keys": {
                  Row: {
                    "created_at": string,"key_commitment": string,"vault_secret_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"key_commitment": string,"vault_secret_id": string
                  }
                  Update: {
                    "created_at"?: string,"key_commitment"?: string,"vault_secret_id"?: string
                  }
                  Relationships: [

                  ]
                },"task_generation_artifacts": {
                  Row: {
                    "artifact_digest": string,"artifact_ref": string,"committed_at": string,"generation_id": string,"offering_id": string,"operation_id": string,"operation_kind": Database["private"]['Enums']["task_generation_operation_kind"],"profile_id": string,"task_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "artifact_digest": string,"artifact_ref": string,"committed_at"?: string,"generation_id": string,"offering_id": string,"operation_id": string,"operation_kind"?: Database["private"]['Enums']["task_generation_operation_kind"],"profile_id": string,"task_id": string
                  }
                  Update: {
                    "artifact_digest"?: string,"artifact_ref"?: string,"committed_at"?: string,"generation_id"?: string,"offering_id"?: string,"operation_id"?: string,"operation_kind"?: Database["private"]['Enums']["task_generation_operation_kind"],"profile_id"?: string,"task_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_generation_artifacts_generation_fkey"
      columns: ["generation_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_generations"
      referencedColumns: ["generation_id","profile_id","task_id","offering_id"]
    },{
      foreignKeyName: "task_generation_artifacts_operation_fkey"
      columns: ["operation_id","generation_id","profile_id","task_id","offering_id","operation_kind"]
isOneToOne: false
      referencedRelation: "task_generation_operations"
      referencedColumns: ["operation_id","generation_id","profile_id","task_id","offering_id","operation_kind"]
    }
                  ]
                },"task_generation_operations": {
                  Row: {
                    "attempt_count": number,"cancelled_at": string | null,"claimed_at": string | null,"completed_at": string | null,"failed_at": string | null,"generation_id": string,"lease_expires_at": string | null,"lease_token": string | null,"offering_id": string,"operation_id": string,"operation_kind": Database["private"]['Enums']["task_generation_operation_kind"],"process_generation": string | null,"profile_id": string,"requested_at": string,"status": Database["private"]['Enums']["task_generation_operation_status"],"task_id": string,"terminal_reason": string | null,"worker_host_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "attempt_count"?: number,"cancelled_at"?: string | null,"claimed_at"?: string | null,"completed_at"?: string | null,"failed_at"?: string | null,"generation_id": string,"lease_expires_at"?: string | null,"lease_token"?: string | null,"offering_id": string,"operation_id"?: string,"operation_kind": Database["private"]['Enums']["task_generation_operation_kind"],"process_generation"?: string | null,"profile_id": string,"requested_at"?: string,"status"?: Database["private"]['Enums']["task_generation_operation_status"],"task_id": string,"terminal_reason"?: string | null,"worker_host_id"?: string | null
                  }
                  Update: {
                    "attempt_count"?: number,"cancelled_at"?: string | null,"claimed_at"?: string | null,"completed_at"?: string | null,"failed_at"?: string | null,"generation_id"?: string,"lease_expires_at"?: string | null,"lease_token"?: string | null,"offering_id"?: string,"operation_id"?: string,"operation_kind"?: Database["private"]['Enums']["task_generation_operation_kind"],"process_generation"?: string | null,"profile_id"?: string,"requested_at"?: string,"status"?: Database["private"]['Enums']["task_generation_operation_status"],"task_id"?: string,"terminal_reason"?: string | null,"worker_host_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_generation_operations_generation_fkey"
      columns: ["generation_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_generations"
      referencedColumns: ["generation_id","profile_id","task_id","offering_id"]
    },{
      foreignKeyName: "task_generation_operations_worker_host_id_fkey"
      columns: ["worker_host_id"]
isOneToOne: false
      referencedRelation: "worker_hosts"
      referencedColumns: ["worker_host_id"]
    }
                  ]
                },"task_generation_outputs": {
                  Row: {
                    "download_name": string | null,"generation_id": string,"instruction_data": Json | null,"media_type": string | null,"object_digest": string | null,"object_ref": string | null,"offering_id": string,"operation_id": string,"operation_kind": Database["private"]['Enums']["task_generation_operation_kind"],"output_id": string,"output_key": string,"output_kind": Database["private"]['Enums']["task_generation_output_kind"],"profile_id": string,"size_bytes": number | null,"task_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "download_name"?: string | null,"generation_id": string,"instruction_data"?: Json | null,"media_type"?: string | null,"object_digest"?: string | null,"object_ref"?: string | null,"offering_id": string,"operation_id": string,"operation_kind"?: Database["private"]['Enums']["task_generation_operation_kind"],"output_id"?: string,"output_key": string,"output_kind": Database["private"]['Enums']["task_generation_output_kind"],"profile_id": string,"size_bytes"?: number | null,"task_id": string
                  }
                  Update: {
                    "download_name"?: string | null,"generation_id"?: string,"instruction_data"?: Json | null,"media_type"?: string | null,"object_digest"?: string | null,"object_ref"?: string | null,"offering_id"?: string,"operation_id"?: string,"operation_kind"?: Database["private"]['Enums']["task_generation_operation_kind"],"output_id"?: string,"output_key"?: string,"output_kind"?: Database["private"]['Enums']["task_generation_output_kind"],"profile_id"?: string,"size_bytes"?: number | null,"task_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_generation_outputs_operation_id_generation_id_profile_fkey"
      columns: ["operation_id","generation_id","profile_id","task_id","offering_id","operation_kind"]
isOneToOne: false
      referencedRelation: "task_generation_operations"
      referencedColumns: ["operation_id","generation_id","profile_id","task_id","offering_id","operation_kind"]
    }
                  ]
                },"task_generations": {
                  Row: {
                    "backend": Database["private"]['Enums']["task_backend"],"cancelled_at": string | null,"created_at": string,"failed_at": string | null,"generation_id": string,"offering_id": string,"profile_id": string,"ready_at": string | null,"request_idempotency_key": string,"requested_at": string,"slot": Database["private"]['Enums']["task_generation_slot"] | null,"status": Database["private"]['Enums']["task_generation_status"],"superseded_at": string | null,"task_definition_id": string,"task_id": string,"task_version_id": string,"terminal_reason": string | null,"track_release_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "backend": Database["private"]['Enums']["task_backend"],"cancelled_at"?: string | null,"created_at"?: string,"failed_at"?: string | null,"generation_id"?: string,"offering_id": string,"profile_id": string,"ready_at"?: string | null,"request_idempotency_key": string,"requested_at"?: string,"slot"?: Database["private"]['Enums']["task_generation_slot"] | null,"status": Database["private"]['Enums']["task_generation_status"],"superseded_at"?: string | null,"task_definition_id": string,"task_id": string,"task_version_id": string,"terminal_reason"?: string | null,"track_release_id": string
                  }
                  Update: {
                    "backend"?: Database["private"]['Enums']["task_backend"],"cancelled_at"?: string | null,"created_at"?: string,"failed_at"?: string | null,"generation_id"?: string,"offering_id"?: string,"profile_id"?: string,"ready_at"?: string | null,"request_idempotency_key"?: string,"requested_at"?: string,"slot"?: Database["private"]['Enums']["task_generation_slot"] | null,"status"?: Database["private"]['Enums']["task_generation_status"],"superseded_at"?: string | null,"task_definition_id"?: string,"task_id"?: string,"task_version_id"?: string,"terminal_reason"?: string | null,"track_release_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_generations_membership_fkey"
      columns: ["offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    },{
      foreignKeyName: "task_generations_release_mapping_fkey"
      columns: ["track_release_id","task_definition_id","task_version_id"]
isOneToOne: false
      referencedRelation: "track_release_tasks"
      referencedColumns: ["track_release_id","task_definition_id","task_version_id"]
    },{
      foreignKeyName: "task_generations_state_fkey"
      columns: ["profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_participant_states"
      referencedColumns: ["profile_id","task_id","offering_id"]
    },{
      foreignKeyName: "task_generations_task_fkey"
      columns: ["task_id","offering_id","task_definition_id"]
isOneToOne: false
      referencedRelation: "tasks"
      referencedColumns: ["id","offering_id","task_definition_id"]
    },{
      foreignKeyName: "task_generations_version_fkey"
      columns: ["task_version_id","task_definition_id"]
isOneToOne: false
      referencedRelation: "task_versions"
      referencedColumns: ["id","task_definition_id"]
    }
                  ]
                },"task_ingress_accounting": {
                  Row: {
                    "applied_revision": number,"bucket_tokens": number,"bucket_updated_at": string,"last_violation_at": string | null,"profile_id": string,"restriction_started_at": string | null,"restriction_until": string | null,"strikes": number,"task_id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "applied_revision": number,"bucket_tokens": number,"bucket_updated_at": string,"last_violation_at"?: string | null,"profile_id": string,"restriction_started_at"?: string | null,"restriction_until"?: string | null,"strikes"?: number,"task_id": string,"updated_at"?: string
                  }
                  Update: {
                    "applied_revision"?: number,"bucket_tokens"?: number,"bucket_updated_at"?: string,"last_violation_at"?: string | null,"profile_id"?: string,"restriction_started_at"?: string | null,"restriction_until"?: string | null,"strikes"?: number,"task_id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_ingress_accounting_policy_fkey"
      columns: ["task_id","applied_revision"]
isOneToOne: false
      referencedRelation: "task_ingress_policies"
      referencedColumns: ["task_id","revision"]
    },{
      foreignKeyName: "task_ingress_accounting_task_id_fkey"
      columns: ["task_id"]
isOneToOne: false
      referencedRelation: "tasks"
      referencedColumns: ["id"]
    }
                  ]
                },"task_ingress_policies": {
                  Row: {
                    "bucket_capacity": number,"cooldown_initial_seconds": number,"cooldown_max_seconds": number,"cooldown_second_seconds": number,"enabled": boolean,"idle_timeout_seconds": number,"max_concurrent_sessions": number,"max_input_bytes": number,"max_output_bytes": number,"published_at": string,"rate_limit_enabled": boolean,"refill_period_seconds": number,"refill_tokens": number,"revision": number,"rolling_hour_limit": number,"session_duration_seconds": number,"strike_decay_seconds": number,"task_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "bucket_capacity": number,"cooldown_initial_seconds": number,"cooldown_max_seconds": number,"cooldown_second_seconds": number,"enabled": boolean,"idle_timeout_seconds": number,"max_concurrent_sessions": number,"max_input_bytes": number,"max_output_bytes": number,"published_at"?: string,"rate_limit_enabled"?: boolean,"refill_period_seconds": number,"refill_tokens": number,"revision": number,"rolling_hour_limit": number,"session_duration_seconds": number,"strike_decay_seconds": number,"task_id": string
                  }
                  Update: {
                    "bucket_capacity"?: number,"cooldown_initial_seconds"?: number,"cooldown_max_seconds"?: number,"cooldown_second_seconds"?: number,"enabled"?: boolean,"idle_timeout_seconds"?: number,"max_concurrent_sessions"?: number,"max_input_bytes"?: number,"max_output_bytes"?: number,"published_at"?: string,"rate_limit_enabled"?: boolean,"refill_period_seconds"?: number,"refill_tokens"?: number,"revision"?: number,"rolling_hour_limit"?: number,"session_duration_seconds"?: number,"strike_decay_seconds"?: number,"task_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_ingress_policies_task_id_fkey"
      columns: ["task_id"]
isOneToOne: false
      referencedRelation: "tasks"
      referencedColumns: ["id"]
    }
                  ]
                },"task_instance_capacity": {
                  Row: {
                    "capacity_key": boolean,"global_resource_limit": number,"max_absolute_lifetime_seconds": number,"max_concurrent_provisioning": number,"max_lifetime_seconds": number,"provisioning_timeout_seconds": number,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "capacity_key"?: boolean,"global_resource_limit"?: number,"max_absolute_lifetime_seconds"?: number,"max_concurrent_provisioning"?: number,"max_lifetime_seconds"?: number,"provisioning_timeout_seconds"?: number,"updated_at"?: string
                  }
                  Update: {
                    "capacity_key"?: boolean,"global_resource_limit"?: number,"max_absolute_lifetime_seconds"?: number,"max_concurrent_provisioning"?: number,"max_lifetime_seconds"?: number,"provisioning_timeout_seconds"?: number,"updated_at"?: string
                  }
                  Relationships: [

                  ]
                },"task_instance_control_operations": {
                  Row: {
                    "attempt_count": number,"cancelled_at": string | null,"claimed_at": string | null,"completed_at": string | null,"control_kind": Database["private"]['Enums']["task_instance_control_kind"],"control_operation_id": string,"generation_id": string,"instance_id": string,"instance_incarnation": string,"lease_expires_at": string | null,"lease_token": string | null,"offering_id": string,"process_generation": string | null,"profile_id": string,"request_idempotency_key": string,"requested_at": string,"status": Database["private"]['Enums']["task_instance_control_status"],"successor_generation_id": string | null,"task_id": string,"terminal_reason": string | null,"updated_at": string,"worker_host_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "attempt_count"?: number,"cancelled_at"?: string | null,"claimed_at"?: string | null,"completed_at"?: string | null,"control_kind": Database["private"]['Enums']["task_instance_control_kind"],"control_operation_id"?: string,"generation_id": string,"instance_id": string,"instance_incarnation": string,"lease_expires_at"?: string | null,"lease_token"?: string | null,"offering_id": string,"process_generation"?: string | null,"profile_id": string,"request_idempotency_key": string,"requested_at"?: string,"status"?: Database["private"]['Enums']["task_instance_control_status"],"successor_generation_id"?: string | null,"task_id": string,"terminal_reason"?: string | null,"updated_at"?: string,"worker_host_id"?: string | null
                  }
                  Update: {
                    "attempt_count"?: number,"cancelled_at"?: string | null,"claimed_at"?: string | null,"completed_at"?: string | null,"control_kind"?: Database["private"]['Enums']["task_instance_control_kind"],"control_operation_id"?: string,"generation_id"?: string,"instance_id"?: string,"instance_incarnation"?: string,"lease_expires_at"?: string | null,"lease_token"?: string | null,"offering_id"?: string,"process_generation"?: string | null,"profile_id"?: string,"request_idempotency_key"?: string,"requested_at"?: string,"status"?: Database["private"]['Enums']["task_instance_control_status"],"successor_generation_id"?: string | null,"task_id"?: string,"terminal_reason"?: string | null,"updated_at"?: string,"worker_host_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_instance_control_instance_fkey"
      columns: ["instance_id","instance_incarnation","generation_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_instances"
      referencedColumns: ["instance_id","instance_incarnation","generation_id","profile_id","task_id","offering_id"]
    },{
      foreignKeyName: "task_instance_control_operations_worker_host_id_fkey"
      columns: ["worker_host_id"]
isOneToOne: false
      referencedRelation: "worker_hosts"
      referencedColumns: ["worker_host_id"]
    },{
      foreignKeyName: "task_instance_control_successor_generation_fkey"
      columns: ["successor_generation_id"]
isOneToOne: false
      referencedRelation: "task_generations"
      referencedColumns: ["generation_id"]
    }
                  ]
                },"task_instances": {
                  Row: {
                    "authorized_at": string,"connection_host": string | null,"connection_port": number | null,"connection_protocol": string | null,"created_at": string,"expires_at": string,"failure_reason": string | null,"generation_id": string,"instance_id": string,"instance_incarnation": string,"offering_id": string,"operation_id": string,"operation_kind": Database["private"]['Enums']["task_generation_operation_kind"],"process_generation": string,"profile_id": string,"provider_instance_ref": string | null,"provision_lease_token": string,"provisioning_deadline_at": string,"ready_at": string | null,"resource_units": number,"state": Database["private"]['Enums']["task_instance_state"],"stopped_at": string | null,"task_id": string,"updated_at": string,"worker_host_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "authorized_at"?: string,"connection_host"?: string | null,"connection_port"?: number | null,"connection_protocol"?: string | null,"created_at"?: string,"expires_at": string,"failure_reason"?: string | null,"generation_id": string,"instance_id"?: string,"instance_incarnation"?: string,"offering_id": string,"operation_id": string,"operation_kind"?: Database["private"]['Enums']["task_generation_operation_kind"],"process_generation": string,"profile_id": string,"provider_instance_ref"?: string | null,"provision_lease_token": string,"provisioning_deadline_at": string,"ready_at"?: string | null,"resource_units"?: number,"state": Database["private"]['Enums']["task_instance_state"],"stopped_at"?: string | null,"task_id": string,"updated_at"?: string,"worker_host_id": string
                  }
                  Update: {
                    "authorized_at"?: string,"connection_host"?: string | null,"connection_port"?: number | null,"connection_protocol"?: string | null,"created_at"?: string,"expires_at"?: string,"failure_reason"?: string | null,"generation_id"?: string,"instance_id"?: string,"instance_incarnation"?: string,"offering_id"?: string,"operation_id"?: string,"operation_kind"?: Database["private"]['Enums']["task_generation_operation_kind"],"process_generation"?: string,"profile_id"?: string,"provider_instance_ref"?: string | null,"provision_lease_token"?: string,"provisioning_deadline_at"?: string,"ready_at"?: string | null,"resource_units"?: number,"state"?: Database["private"]['Enums']["task_instance_state"],"stopped_at"?: string | null,"task_id"?: string,"updated_at"?: string,"worker_host_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_instances_generation_fkey"
      columns: ["generation_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_generations"
      referencedColumns: ["generation_id","profile_id","task_id","offering_id"]
    },{
      foreignKeyName: "task_instances_operation_fkey"
      columns: ["operation_id","generation_id","profile_id","task_id","offering_id","operation_kind"]
isOneToOne: false
      referencedRelation: "task_generation_operations"
      referencedColumns: ["operation_id","generation_id","profile_id","task_id","offering_id","operation_kind"]
    },{
      foreignKeyName: "task_instances_worker_host_id_fkey"
      columns: ["worker_host_id"]
isOneToOne: false
      referencedRelation: "worker_hosts"
      referencedColumns: ["worker_host_id"]
    }
                  ]
                },"task_participant_states": {
                  Row: {
                    "created_at": string,"generation_locked_at": string | null,"offering_id": string,"profile_id": string,"started_at": string,"task_id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"generation_locked_at"?: string | null,"offering_id": string,"profile_id": string,"started_at"?: string,"task_id": string,"updated_at"?: string
                  }
                  Update: {
                    "created_at"?: string,"generation_locked_at"?: string | null,"offering_id"?: string,"profile_id"?: string,"started_at"?: string,"task_id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_participant_states_membership_fkey"
      columns: ["offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    },{
      foreignKeyName: "task_participant_states_task_fkey"
      columns: ["task_id","offering_id"]
isOneToOne: false
      referencedRelation: "tasks"
      referencedColumns: ["id","offering_id"]
    }
                  ]
                },"task_request_limits": {
                  Row: {
                    "profile_id": string,"recent_requests": (string)[],"scope_key": string
                  }
                  ComputedFields: never
                  Insert: {
                    "profile_id": string,"recent_requests"?: (string)[],"scope_key": string
                  }
                  Update: {
                    "profile_id"?: string,"recent_requests"?: (string)[],"scope_key"?: string
                  }
                  Relationships: [

                  ]
                },"task_score_events": {
                  Row: {
                    "attempt_number": number,"created_at": string,"credit_denominator": number,"credit_numerator": number,"event_kind": Database["private"]['Enums']["task_score_event_kind"],"feedback": string | null,"generation_id": string,"idempotency_key": string | null,"offering_id": string,"points_awarded_denominator": number,"points_awarded_numerator": number,"profile_id": string,"reason": string | null,"review_completed": boolean | null,"reviewer_profile_id": string | null,"reviewer_role": Database["private"]['Enums']["offering_membership_role"] | null,"score_event_id": number,"source_submission_id": string | null,"stage_id": string,"stage_key": string,"task_id": string,"task_version_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "attempt_number": number,"created_at"?: string,"credit_denominator": number,"credit_numerator": number,"event_kind"?: Database["private"]['Enums']["task_score_event_kind"],"feedback"?: string | null,"generation_id": string,"idempotency_key"?: string | null,"offering_id": string,"points_awarded_denominator": number,"points_awarded_numerator": number,"profile_id": string,"reason"?: string | null,"review_completed"?: boolean | null,"reviewer_profile_id"?: string | null,"reviewer_role"?: Database["private"]['Enums']["offering_membership_role"] | null,"score_event_id"?: never,"source_submission_id"?: string | null,"stage_id": string,"stage_key": string,"task_id": string,"task_version_id": string
                  }
                  Update: {
                    "attempt_number"?: number,"created_at"?: string,"credit_denominator"?: number,"credit_numerator"?: number,"event_kind"?: Database["private"]['Enums']["task_score_event_kind"],"feedback"?: string | null,"generation_id"?: string,"idempotency_key"?: string | null,"offering_id"?: string,"points_awarded_denominator"?: number,"points_awarded_numerator"?: number,"profile_id"?: string,"reason"?: string | null,"review_completed"?: boolean | null,"reviewer_profile_id"?: string | null,"reviewer_role"?: Database["private"]['Enums']["offering_membership_role"] | null,"score_event_id"?: never,"source_submission_id"?: string | null,"stage_id"?: string,"stage_key"?: string,"task_id"?: string,"task_version_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_score_events_generation_fkey"
      columns: ["generation_id","profile_id","task_id","offering_id","task_version_id"]
isOneToOne: false
      referencedRelation: "task_generations"
      referencedColumns: ["generation_id","profile_id","task_id","offering_id","task_version_id"]
    },{
      foreignKeyName: "task_score_events_membership_fkey"
      columns: ["offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    },{
      foreignKeyName: "task_score_events_reviewer_membership_fkey"
      columns: ["offering_id","reviewer_profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    },{
      foreignKeyName: "task_score_events_stage_fkey"
      columns: ["stage_id","task_version_id","stage_key"]
isOneToOne: false
      referencedRelation: "task_version_stages"
      referencedColumns: ["id","task_version_id","stage_key"]
    },{
      foreignKeyName: "task_score_events_submission_fkey"
      columns: ["source_submission_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_submission_details"
      referencedColumns: ["submission_id","profile_id","task_id","offering_id"]
    },{
      foreignKeyName: "task_score_events_submission_fkey"
      columns: ["source_submission_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_submissions"
      referencedColumns: ["submission_id","profile_id","task_id","offering_id"]
    }
                  ]
                },"task_stage_progress": {
                  Row: {
                    "completed_at": string,"created_at": string,"credit_denominator": number,"credit_numerator": number,"offering_id": string,"profile_id": string,"source": Database["private"]['Enums']["task_progress_source"],"source_generation_id": string,"source_score_event_id": number,"stage_id": string,"stage_key": string,"task_id": string,"task_version_id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "completed_at"?: string,"created_at"?: string,"credit_denominator": number,"credit_numerator": number,"offering_id": string,"profile_id": string,"source"?: Database["private"]['Enums']["task_progress_source"],"source_generation_id": string,"source_score_event_id": number,"stage_id": string,"stage_key": string,"task_id": string,"task_version_id": string,"updated_at"?: string
                  }
                  Update: {
                    "completed_at"?: string,"created_at"?: string,"credit_denominator"?: number,"credit_numerator"?: number,"offering_id"?: string,"profile_id"?: string,"source"?: Database["private"]['Enums']["task_progress_source"],"source_generation_id"?: string,"source_score_event_id"?: number,"stage_id"?: string,"stage_key"?: string,"task_id"?: string,"task_version_id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_stage_progress_generation_fkey"
      columns: ["source_generation_id","profile_id","task_id","offering_id","task_version_id"]
isOneToOne: false
      referencedRelation: "task_generations"
      referencedColumns: ["generation_id","profile_id","task_id","offering_id","task_version_id"]
    },{
      foreignKeyName: "task_stage_progress_membership_fkey"
      columns: ["offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    },{
      foreignKeyName: "task_stage_progress_score_event_fkey"
      columns: ["source_score_event_id"]
isOneToOne: false
      referencedRelation: "task_score_events"
      referencedColumns: ["score_event_id"]
    },{
      foreignKeyName: "task_stage_progress_score_event_fkey"
      columns: ["source_score_event_id"]
isOneToOne: false
      referencedRelation: "task_submission_details"
      referencedColumns: ["review_event_id"]
    },{
      foreignKeyName: "task_stage_progress_stage_fkey"
      columns: ["stage_id","task_version_id","stage_key"]
isOneToOne: false
      referencedRelation: "task_version_stages"
      referencedColumns: ["id","task_version_id","stage_key"]
    }
                  ]
                },"task_submission_answers": {
                  Row: {
                    "created_at": string,"normalized_answer": string | null,"offering_id": string,"profile_id": string,"submission_id": string,"submitted_answer": string,"task_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"normalized_answer"?: string | null,"offering_id": string,"profile_id": string,"submission_id": string,"submitted_answer": string,"task_id": string
                  }
                  Update: {
                    "created_at"?: string,"normalized_answer"?: string | null,"offering_id"?: string,"profile_id"?: string,"submission_id"?: string,"submitted_answer"?: string,"task_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_submission_answers_submission_fkey"
      columns: ["submission_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_submission_details"
      referencedColumns: ["submission_id","profile_id","task_id","offering_id"]
    },{
      foreignKeyName: "task_submission_answers_submission_fkey"
      columns: ["submission_id","profile_id","task_id","offering_id"]
isOneToOne: false
      referencedRelation: "task_submissions"
      referencedColumns: ["submission_id","profile_id","task_id","offering_id"]
    }
                  ]
                },"task_submissions": {
                  Row: {
                    "answer_retention_until": string,"attempt_number": number,"credit_awarded_denominator": number,"credit_awarded_numerator": number,"fingerprint_pepper_key_id": string,"generation_id": string,"idempotency_key": string,"offering_id": string,"points_awarded_denominator": number,"points_awarded_numerator": number,"profile_id": string,"stage_id": string,"stage_key": string,"submission_fingerprint": string,"submission_id": string,"submitted_at": string,"task_id": string,"task_version_id": string,"verdict": Database["private"]['Enums']["task_submission_verdict"],"verifier_id": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "answer_retention_until": string,"attempt_number": number,"credit_awarded_denominator"?: number,"credit_awarded_numerator"?: number,"fingerprint_pepper_key_id": string,"generation_id": string,"idempotency_key": string,"offering_id": string,"points_awarded_denominator"?: number,"points_awarded_numerator"?: number,"profile_id": string,"stage_id": string,"stage_key": string,"submission_fingerprint": string,"submission_id"?: string,"submitted_at"?: string,"task_id": string,"task_version_id": string,"verdict": Database["private"]['Enums']["task_submission_verdict"],"verifier_id"?: string | null
                  }
                  Update: {
                    "answer_retention_until"?: string,"attempt_number"?: number,"credit_awarded_denominator"?: number,"credit_awarded_numerator"?: number,"fingerprint_pepper_key_id"?: string,"generation_id"?: string,"idempotency_key"?: string,"offering_id"?: string,"points_awarded_denominator"?: number,"points_awarded_numerator"?: number,"profile_id"?: string,"stage_id"?: string,"stage_key"?: string,"submission_fingerprint"?: string,"submission_id"?: string,"submitted_at"?: string,"task_id"?: string,"task_version_id"?: string,"verdict"?: Database["private"]['Enums']["task_submission_verdict"],"verifier_id"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_submissions_fingerprint_pepper_fkey"
      columns: ["fingerprint_pepper_key_id"]
isOneToOne: false
      referencedRelation: "task_verifier_peppers"
      referencedColumns: ["pepper_key_id"]
    },{
      foreignKeyName: "task_submissions_generation_fkey"
      columns: ["generation_id","profile_id","task_id","offering_id","task_version_id"]
isOneToOne: false
      referencedRelation: "task_generations"
      referencedColumns: ["generation_id","profile_id","task_id","offering_id","task_version_id"]
    },{
      foreignKeyName: "task_submissions_membership_fkey"
      columns: ["offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    },{
      foreignKeyName: "task_submissions_stage_fkey"
      columns: ["stage_id","task_version_id","stage_key"]
isOneToOne: false
      referencedRelation: "task_version_stages"
      referencedColumns: ["id","task_version_id","stage_key"]
    },{
      foreignKeyName: "task_submissions_verifier_fkey"
      columns: ["verifier_id","stage_id"]
isOneToOne: false
      referencedRelation: "task_verifiers"
      referencedColumns: ["verifier_id","stage_id"]
    }
                  ]
                },"task_verifier_peppers": {
                  Row: {
                    "algorithm": Database["private"]['Enums']["task_verifier_algorithm"],"created_at": string,"pepper_key_id": string,"retired_at": string | null,"status": Database["private"]['Enums']["task_verifier_pepper_status"],"vault_secret_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "algorithm"?: Database["private"]['Enums']["task_verifier_algorithm"],"created_at"?: string,"pepper_key_id"?: string,"retired_at"?: string | null,"status"?: Database["private"]['Enums']["task_verifier_pepper_status"],"vault_secret_id": string
                  }
                  Update: {
                    "algorithm"?: Database["private"]['Enums']["task_verifier_algorithm"],"created_at"?: string,"pepper_key_id"?: string,"retired_at"?: string | null,"status"?: Database["private"]['Enums']["task_verifier_pepper_status"],"vault_secret_id"?: string
                  }
                  Relationships: [

                  ]
                },"task_verifiers": {
                  Row: {
                    "algorithm": Database["private"]['Enums']["task_verifier_algorithm"],"created_at": string,"expected_digest": string,"generation_id": string | null,"offering_id": string | null,"pepper_key_id": string,"profile_id": string | null,"stage_id": string,"stage_key": string,"task_id": string | null,"task_version_id": string,"verifier_id": string,"verifier_kind": Database["private"]['Enums']["task_verifier_kind"]
                  }
                  ComputedFields: never
                  Insert: {
                    "algorithm": Database["private"]['Enums']["task_verifier_algorithm"],"created_at"?: string,"expected_digest": string,"generation_id"?: string | null,"offering_id"?: string | null,"pepper_key_id": string,"profile_id"?: string | null,"stage_id": string,"stage_key": string,"task_id"?: string | null,"task_version_id": string,"verifier_id"?: string,"verifier_kind": Database["private"]['Enums']["task_verifier_kind"]
                  }
                  Update: {
                    "algorithm"?: Database["private"]['Enums']["task_verifier_algorithm"],"created_at"?: string,"expected_digest"?: string,"generation_id"?: string | null,"offering_id"?: string | null,"pepper_key_id"?: string,"profile_id"?: string | null,"stage_id"?: string,"stage_key"?: string,"task_id"?: string | null,"task_version_id"?: string,"verifier_id"?: string,"verifier_kind"?: Database["private"]['Enums']["task_verifier_kind"]
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_verifiers_generation_fkey"
      columns: ["generation_id","profile_id","task_id","offering_id","task_version_id"]
isOneToOne: false
      referencedRelation: "task_generations"
      referencedColumns: ["generation_id","profile_id","task_id","offering_id","task_version_id"]
    },{
      foreignKeyName: "task_verifiers_pepper_fkey"
      columns: ["pepper_key_id"]
isOneToOne: false
      referencedRelation: "task_verifier_peppers"
      referencedColumns: ["pepper_key_id"]
    },{
      foreignKeyName: "task_verifiers_stage_fkey"
      columns: ["stage_id","task_version_id","stage_key"]
isOneToOne: false
      referencedRelation: "task_version_stages"
      referencedColumns: ["id","task_version_id","stage_key"]
    },{
      foreignKeyName: "task_verifiers_version_fkey"
      columns: ["task_version_id"]
isOneToOne: false
      referencedRelation: "task_versions"
      referencedColumns: ["id"]
    }
                  ]
                },"task_version_stages": {
                  Row: {
                    "allow_generated_answer_reuse": boolean,"created_at": string,"id": string,"is_required": boolean,"max_answer_bytes": number | null,"normalizer": Database["private"]['Enums']["task_normalizer"] | null,"scoring_mode": Database["private"]['Enums']["task_scoring_mode"],"stage_key": string,"stage_type": Database["private"]['Enums']["task_stage_type"],"task_definition_id": string,"task_key": string,"task_version_id": string,"verifier_kind": Database["private"]['Enums']["task_verifier_kind"] | null,"weight": number
                  }
                  ComputedFields: never
                  Insert: {
                    "allow_generated_answer_reuse"?: boolean,"created_at"?: string,"id"?: string,"is_required"?: boolean,"max_answer_bytes"?: number | null,"normalizer"?: Database["private"]['Enums']["task_normalizer"] | null,"scoring_mode"?: Database["private"]['Enums']["task_scoring_mode"],"stage_key": string,"stage_type": Database["private"]['Enums']["task_stage_type"],"task_definition_id": string,"task_key": string,"task_version_id": string,"verifier_kind"?: Database["private"]['Enums']["task_verifier_kind"] | null,"weight"?: number
                  }
                  Update: {
                    "allow_generated_answer_reuse"?: boolean,"created_at"?: string,"id"?: string,"is_required"?: boolean,"max_answer_bytes"?: number | null,"normalizer"?: Database["private"]['Enums']["task_normalizer"] | null,"scoring_mode"?: Database["private"]['Enums']["task_scoring_mode"],"stage_key"?: string,"stage_type"?: Database["private"]['Enums']["task_stage_type"],"task_definition_id"?: string,"task_key"?: string,"task_version_id"?: string,"verifier_kind"?: Database["private"]['Enums']["task_verifier_kind"] | null,"weight"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_version_stages_version_fkey"
      columns: ["task_version_id","task_definition_id","task_key"]
isOneToOne: false
      referencedRelation: "task_versions"
      referencedColumns: ["id","task_definition_id","task_key"]
    }
                  ]
                },"task_versions": {
                  Row: {
                    "backend": Database["private"]['Enums']["task_backend"],"content_digest": string | null,"created_at": string,"id": string,"points_denominator": number,"points_numerator": number,"required_capabilities": (unknown)[],"required_labels": NonNullable<Json>,"task_definition_id": string,"task_key": string,"task_version": string,"track_key": string
                  }
                  ComputedFields: never
                  Insert: {
                    "backend": Database["private"]['Enums']["task_backend"],"content_digest"?: string | null,"created_at"?: string,"id"?: string,"points_denominator": number,"points_numerator": number,"required_capabilities"?: (unknown)[],"required_labels"?: NonNullable<Json>,"task_definition_id": string,"task_key": string,"task_version": string,"track_key": string
                  }
                  Update: {
                    "backend"?: Database["private"]['Enums']["task_backend"],"content_digest"?: string | null,"created_at"?: string,"id"?: string,"points_denominator"?: number,"points_numerator"?: number,"required_capabilities"?: (unknown)[],"required_labels"?: NonNullable<Json>,"task_definition_id"?: string,"task_key"?: string,"task_version"?: string,"track_key"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "task_versions_definition_fkey"
      columns: ["task_definition_id","track_key","task_key"]
isOneToOne: false
      referencedRelation: "task_definitions"
      referencedColumns: ["id","track_key","task_key"]
    }
                  ]
                },"tasks": {
                  Row: {
                    "availability": Database["private"]['Enums']["task_availability"],"category_id": string,"created_at": string,"id": string,"ingress_policy_revision": number | null,"offering_id": string,"task_definition_id": string,"task_key": string,"task_version_id": string,"track_key": string,"track_release_id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "availability"?: Database["private"]['Enums']["task_availability"],"category_id": string,"created_at"?: string,"id"?: string,"ingress_policy_revision"?: number | null,"offering_id": string,"task_definition_id": string,"task_key": string,"task_version_id": string,"track_key": string,"track_release_id": string,"updated_at"?: string
                  }
                  Update: {
                    "availability"?: Database["private"]['Enums']["task_availability"],"category_id"?: string,"created_at"?: string,"id"?: string,"ingress_policy_revision"?: number | null,"offering_id"?: string,"task_definition_id"?: string,"task_key"?: string,"task_version_id"?: string,"track_key"?: string,"track_release_id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "tasks_definition_fkey"
      columns: ["task_definition_id","track_key","task_key"]
isOneToOne: false
      referencedRelation: "task_definitions"
      referencedColumns: ["id","track_key","task_key"]
    },{
      foreignKeyName: "tasks_group_fkey"
      columns: ["category_id","offering_id"]
isOneToOne: false
      referencedRelation: "categories"
      referencedColumns: ["id","offering_id"]
    },{
      foreignKeyName: "tasks_ingress_policy_fkey"
      columns: ["id","ingress_policy_revision"]
isOneToOne: false
      referencedRelation: "task_ingress_policies"
      referencedColumns: ["task_id","revision"]
    },{
      foreignKeyName: "tasks_release_fkey"
      columns: ["track_release_id","track_key"]
isOneToOne: false
      referencedRelation: "track_releases"
      referencedColumns: ["id","track_key"]
    },{
      foreignKeyName: "tasks_release_mapping_fkey"
      columns: ["track_release_id","track_key","task_definition_id","task_version_id","task_key"]
isOneToOne: false
      referencedRelation: "track_release_tasks"
      referencedColumns: ["track_release_id","track_key","task_definition_id","task_version_id","task_key"]
    },{
      foreignKeyName: "tasks_version_fkey"
      columns: ["task_version_id","task_definition_id","task_key"]
isOneToOne: false
      referencedRelation: "task_versions"
      referencedColumns: ["id","task_definition_id","task_key"]
    }
                  ]
                },"track_external_email_domains": {
                  Row: {
                    "domain_suffix": string,"track_key": string
                  }
                  ComputedFields: never
                  Insert: {
                    "domain_suffix": string,"track_key": string
                  }
                  Update: {
                    "domain_suffix"?: string,"track_key"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "track_external_email_domains_track_key_fkey"
      columns: ["track_key"]
isOneToOne: false
      referencedRelation: "track_external_groups"
      referencedColumns: ["track_key"]
    }
                  ]
                },"track_external_groups": {
                  Row: {
                    "created_at": string,"email_domain_enforced": boolean,"external_group_handle": string,"external_group_id": string,"invitation_retention_days": number,"provider_issuer": string,"provider_kind": string,"repository_template_name": string,"repository_template_owner": string,"track_key": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"email_domain_enforced"?: boolean,"external_group_handle": string,"external_group_id": string,"invitation_retention_days"?: number,"provider_issuer": string,"provider_kind": string,"repository_template_name": string,"repository_template_owner": string,"track_key": string
                  }
                  Update: {
                    "created_at"?: string,"email_domain_enforced"?: boolean,"external_group_handle"?: string,"external_group_id"?: string,"invitation_retention_days"?: number,"provider_issuer"?: string,"provider_kind"?: string,"repository_template_name"?: string,"repository_template_owner"?: string,"track_key"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "track_external_groups_track_key_fkey"
      columns: ["track_key"]
isOneToOne: true
      referencedRelation: "tracks"
      referencedColumns: ["track_key"]
    }
                  ]
                },"track_release_sources": {
                  Row: {
                    "inventory_digest": string,"track_release_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "inventory_digest": string,"track_release_id": string
                  }
                  Update: {
                    "inventory_digest"?: string,"track_release_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "track_release_sources_track_release_id_fkey"
      columns: ["track_release_id"]
isOneToOne: false
      referencedRelation: "track_releases"
      referencedColumns: ["id"]
    }
                  ]
                },"track_release_tasks": {
                  Row: {
                    "created_at": string,"sandbox_limits": Json | null,"service": Json | null,"task_definition_id": string,"task_key": string,"task_version_id": string,"track_key": string,"track_release_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"sandbox_limits"?: Json | null,"service"?: Json | null,"task_definition_id": string,"task_key": string,"task_version_id": string,"track_key": string,"track_release_id": string
                  }
                  Update: {
                    "created_at"?: string,"sandbox_limits"?: Json | null,"service"?: Json | null,"task_definition_id"?: string,"task_key"?: string,"task_version_id"?: string,"track_key"?: string,"track_release_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "track_release_tasks_definition_fkey"
      columns: ["task_definition_id","track_key","task_key"]
isOneToOne: false
      referencedRelation: "task_definitions"
      referencedColumns: ["id","track_key","task_key"]
    },{
      foreignKeyName: "track_release_tasks_release_fkey"
      columns: ["track_release_id","track_key"]
isOneToOne: false
      referencedRelation: "track_releases"
      referencedColumns: ["id","track_key"]
    },{
      foreignKeyName: "track_release_tasks_version_fkey"
      columns: ["task_version_id","task_definition_id","task_key"]
isOneToOne: false
      referencedRelation: "task_versions"
      referencedColumns: ["id","task_definition_id","task_key"]
    }
                  ]
                },"track_releases": {
                  Row: {
                    "artifact_ref": string,"created_at": string,"id": string,"source_commit_sha": string,"track_key": string,"track_release_digest": string
                  }
                  ComputedFields: never
                  Insert: {
                    "artifact_ref": string,"created_at"?: string,"id"?: string,"source_commit_sha": string,"track_key": string,"track_release_digest": string
                  }
                  Update: {
                    "artifact_ref"?: string,"created_at"?: string,"id"?: string,"source_commit_sha"?: string,"track_key"?: string,"track_release_digest"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "track_releases_track_fkey"
      columns: ["track_key"]
isOneToOne: false
      referencedRelation: "tracks"
      referencedColumns: ["track_key"]
    }
                  ]
                },"tracks": {
                  Row: {
                    "created_at": string,"track_key": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"track_key": string
                  }
                  Update: {
                    "created_at"?: string,"track_key"?: string
                  }
                  Relationships: [

                  ]
                },"worker_hosts": {
                  Row: {
                    "created_at": string,"current_process_generation": string | null,"database_login_role": unknown,"host_label": string,"last_seen_at": string | null,"offering_id": string | null,"status": Database["private"]['Enums']["worker_host_status"],"updated_at": string,"worker_host_id": string,"worker_kind": Database["private"]['Enums']["worker_kind"]
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"current_process_generation"?: string | null,"database_login_role": unknown,"host_label": string,"last_seen_at"?: string | null,"offering_id"?: string | null,"status"?: Database["private"]['Enums']["worker_host_status"],"updated_at"?: string,"worker_host_id": string,"worker_kind": Database["private"]['Enums']["worker_kind"]
                  }
                  Update: {
                    "created_at"?: string,"current_process_generation"?: string | null,"database_login_role"?: unknown,"host_label"?: string,"last_seen_at"?: string | null,"offering_id"?: string | null,"status"?: Database["private"]['Enums']["worker_host_status"],"updated_at"?: string,"worker_host_id"?: string,"worker_kind"?: Database["private"]['Enums']["worker_kind"]
                  }
                  Relationships: [

                  ]
                },"worker_ingress_endpoints": {
                  Row: {
                    "created_at": string,"enabled": boolean,"endpoint_generation": string,"endpoint_id": string,"expected_peer_uid": number | null,"remote_host": string | null,"remote_peer_identity": string | null,"remote_port": number | null,"transport": Database["private"]['Enums']["ingress_transport_kind"],"unix_socket_path": string | null,"updated_at": string,"worker_host_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"enabled"?: boolean,"endpoint_generation": string,"endpoint_id": string,"expected_peer_uid"?: number | null,"remote_host"?: string | null,"remote_peer_identity"?: string | null,"remote_port"?: number | null,"transport": Database["private"]['Enums']["ingress_transport_kind"],"unix_socket_path"?: string | null,"updated_at"?: string,"worker_host_id": string
                  }
                  Update: {
                    "created_at"?: string,"enabled"?: boolean,"endpoint_generation"?: string,"endpoint_id"?: string,"expected_peer_uid"?: number | null,"remote_host"?: string | null,"remote_peer_identity"?: string | null,"remote_port"?: number | null,"transport"?: Database["private"]['Enums']["ingress_transport_kind"],"unix_socket_path"?: string | null,"updated_at"?: string,"worker_host_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "worker_ingress_endpoints_worker_host_id_fkey"
      columns: ["worker_host_id"]
isOneToOne: false
      referencedRelation: "worker_hosts"
      referencedColumns: ["worker_host_id"]
    }
                  ]
                },"worker_release_registrations": {
                  Row: {
                    "process_generation": string,"release_digest": string,"worker_host_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "process_generation": string,"release_digest": string,"worker_host_id": string
                  }
                  Update: {
                    "process_generation"?: string,"release_digest"?: string,"worker_host_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "worker_release_registrations_worker_host_id_fkey"
      columns: ["worker_host_id"]
isOneToOne: false
      referencedRelation: "worker_hosts"
      referencedColumns: ["worker_host_id"]
    }
                  ]
                },"worker_task_support": {
                  Row: {
                    "capabilities": (unknown)[],"created_at": string,"labels": NonNullable<Json>,"task_backend": Database["private"]['Enums']["task_backend"],"worker_host_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "capabilities"?: (unknown)[],"created_at"?: string,"labels"?: NonNullable<Json>,"task_backend": Database["private"]['Enums']["task_backend"],"worker_host_id": string
                  }
                  Update: {
                    "capabilities"?: (unknown)[],"created_at"?: string,"labels"?: NonNullable<Json>,"task_backend"?: Database["private"]['Enums']["task_backend"],"worker_host_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "worker_task_support_worker_host_id_fkey"
      columns: ["worker_host_id"]
isOneToOne: false
      referencedRelation: "worker_hosts"
      referencedColumns: ["worker_host_id"]
    }
                  ]
                }
          }
          Views: {
            "active_participants": {
                  Row: {
                    "offering_id": string,"profile_id": string
                  }
                  ComputedFields: never
                  Insert: {
                           "offering_id"?: string | null,"profile_id"?: string | null
                         }
                        Update: {
                           "offering_id"?: string | null,"profile_id"?: string | null
                         }
                        Relationships: [

                  ]
                },"auth_identities": {
                  Row: {
                    "created_at": string | null,"id": string,"identity_data": NonNullable<Json>,"provider": string,"provider_id": string,"updated_at": string | null,"user_id": string
                  }
                  ComputedFields: never
                  Insert: {
                           "created_at"?: string | null,"id"?: string | null,"identity_data"?: Json | null,"provider"?: string | null,"provider_id"?: string | null,"updated_at"?: string | null,"user_id"?: string | null
                         }
                        Update: {
                           "created_at"?: string | null,"id"?: string | null,"identity_data"?: Json | null,"provider"?: string | null,"provider_id"?: string | null,"updated_at"?: string | null,"user_id"?: string | null
                         }
                        Relationships: [
                    {
      foreignKeyName: "identities_user_id_fkey"
      columns: ["user_id"]
isOneToOne: false
      referencedRelation: "auth_users"
      referencedColumns: ["id"]
    }
                  ]
                },"auth_users": {
                  Row: {
                    "created_at": string | null,"deleted_at": string | null,"id": string
                  }
                  ComputedFields: never
                  Insert: {
                           "created_at"?: string | null,"deleted_at"?: string | null,"id"?: string | null
                         }
                        Update: {
                           "created_at"?: string | null,"deleted_at"?: string | null,"id"?: string | null
                         }
                        Relationships: [

                  ]
                },"task_instance_images": {
                  Row: {
                    "generation_id": string,"image_digest": string,"image_ref": string
                  }
                  ComputedFields: never
                  Relationships: [

                  ]
                },"task_submission_details": {
                  Row: {
                    "answer_available": boolean | null,"attempt_number": number,"automatic_points_awarded_denominator": number,"automatic_points_awarded_numerator": number,"completion_source": Database["private"]['Enums']["task_completion_source"] | null,"current_completed": boolean | null,"current_points_awarded_denominator": number,"current_points_awarded_numerator": number,"generation_id": string,"offering_id": string,"profile_id": string,"review_completed": boolean | null,"review_credit_denominator": number | null,"review_credit_numerator": number | null,"review_event_id": number | null,"review_feedback": string | null,"review_points_awarded_denominator": number | null,"review_points_awarded_numerator": number | null,"reviewed_at": string | null,"reviewer_profile_id": string | null,"reviewer_role": Database["private"]['Enums']["offering_membership_role"] | null,"scoring_mode": Database["private"]['Enums']["task_scoring_mode"],"stage_key": string,"submission_id": string,"submitted_answer": string | null,"submitted_at": string,"task_id": string,"task_key": string,"task_version": string,"verdict": Database["private"]['Enums']["task_submission_verdict"]
                  }
                  ComputedFields: never
                  Relationships: [
                    {
      foreignKeyName: "task_submissions_membership_fkey"
      columns: ["offering_id","profile_id"]
isOneToOne: false
      referencedRelation: "active_participants"
      referencedColumns: ["offering_id","profile_id"]
    }
                  ]
                }
          }
          Functions: {
            "activate_offering_membership_from_request":
{ Args: { "p_access_request_id": string,"p_reason": string }; Returns: undefined
                           },
"active_task_verifier_pepper":
{ Args: Record<PropertyKey, never>; Returns: string
                           },
"add_offering_membership":
{ Args: { "p_actor_profile_id": string,"p_offering_id": string,"p_profile_id": string,"p_reason": string,"p_role": Database["private"]['Enums']["offering_membership_role"] }; Returns: undefined
                           },
"add_rational":
{ Args: { "p_denominator": number,"p_numerator": number,"p_state": Database["private"]['CompositeTypes']["rational_value"] }; Returns: Database["private"]['CompositeTypes']["rational_value"]
                          SetofOptions: {
        from: "*"
        to: "rational_value"
        isOneToOne: true
        isSetofReturn: false
      } },
"admit_ingress_connection":
{ Args: { "p_process_generation": string,"p_session_id": string,"p_token_digest": string }; Returns: {
              "admitted": boolean,"endpoint_generation": string,"endpoint_id": string,"expected_peer_uid": number,"hard_deadline_at": string,"idle_timeout_seconds": number,"max_input_bytes": number,"max_output_bytes": number,"policy_revision": number,"result_code": string,"retry_at": string,"session_id": string,"unix_socket_path": string
            }[]
                           },
"admit_managed_ingress_connection":
{ Args: { "p_expected_instance_id": string,"p_process_generation": string,"p_session_id": string,"p_token_digest": string }; Returns: {
              "admitted": boolean,"endpoint_generation": string,"endpoint_id": string,"expected_peer_uid": number,"hard_deadline_at": string,"idle_timeout_seconds": number,"max_input_bytes": number,"max_output_bytes": number,"policy_revision": number,"result_code": string,"retry_at": string,"session_id": string,"unix_socket_path": string
            }[]
                           },
"advance_open_offerings_to_release":
{ Args: { "p_track_release_id": string }; Returns: number
                           },
"backfill_ingress_tickets":
{ Args: { "p_after_profile_id"?: string,"p_limit"?: number }; Returns: {
              "last_profile_id": string,"processed": number
            }[]
                           },
"backfill_task_ingress_policies":
{ Args: { "p_after_task_id"?: string,"p_limit"?: number }; Returns: {
              "last_task_id": string,"processed": number
            }[]
                           },
"bind_ingress_worker_endpoint":
{ Args: { "p_endpoint_id": string,"p_ingress_host_id": string }; Returns: undefined
                           },
"bind_instance_worker_offering":
{ Args: { "p_offering_id": string,"p_worker_host_id": string }; Returns: string
                           },
"branch_offering":
{ Args: { "p_code": string,"p_ends_at"?: string,"p_external_url"?: string,"p_offering_key": string,"p_owner_profile_id": string,"p_starts_at"?: string,"p_track_release_id": string }; Returns: string
                           },
"build_offering_repository_name":
{ Args: { "p_offering_key": string,"p_user_handle": string }; Returns: string
                           },
"builder_supports_track":
{ Args: { "p_labels": Json,"p_track": string }; Returns: boolean
                           },
"can_download_task_object":
{ Args: { "p_bucket_id": string,"p_object_name": string }; Returns: boolean
                           },
"can_upload_task_download_object":
{ Args: { "p_bucket_id": string,"p_object_name": string }; Returns: boolean
                           },
"cancel_task_instance_generation":
{ Args: { "p_generation_id": string,"p_reason": string }; Returns: undefined
                           },
"claim_external_invitation":
{ Args: { "p_offering_id"?: string,"p_profile_id"?: string,"p_provider_kind": string }; Returns: {
              "invitation_method": string,"message_id": number,"offering_id": string,"profile_id": string,"receipt": number
            }[]
                           },
"claim_external_platform_webhook":
{ Args: { "p_provider_kind": string }; Returns: {
              "action": string,"attempt_count": number,"delivery_id": string,"event_name": string,"lease_token": string,"payload": Json,"provider_kind": string
            }[]
                           },
"claim_next_task_work":
{ Args: { "p_buildable"?: Json,"p_lease_seconds"?: number,"p_operation_kind": string,"p_process_generation": string }; Returns: {
              "claim": Json,"operation_id": string,"operation_kind": string
            }[]
                           },
"claim_offering_repository_provisioning":
{ Args: { "p_limit"?: number,"p_offering_id"?: string,"p_profile_id"?: string,"p_provider_kind"?: string }; Returns: {
              "access_request_id": string,"attempt_count": number,"external_group_handle": string,"external_group_id": string,"external_repository_id": string,"external_repository_url": string,"external_user_handle": string,"external_user_id": string,"lease_token": string,"offering_id": string,"offering_key": string,"profile_id": string,"provider_issuer": string,"provider_kind": string,"repository_name": string,"repository_template_name": string,"repository_template_owner": string
            }[]
                           },
"claim_task_artifact_build":
{ Args: { "p_lease_seconds"?: number,"p_operation_id": string,"p_process_generation": string }; Returns: {
              "backend": string,"generation_id": string,"lease_expires_at": string,"lease_token": string,"operation_id": string,"process_generation": string,"task_id": string,"task_version": string
            }[]
                           },
"claim_task_instance_cleanup":
{ Args: { "p_control_operation_id": string,"p_lease_seconds"?: number,"p_process_generation": string }; Returns: {
              "control_kind": string,"control_operation_id": string,"generation_id": string,"instance_id": string,"instance_incarnation": string,"lease_expires_at": string,"lease_token": string,"process_generation": string,"successor_generation_id": string
            }[]
                           },
"claim_task_instance_provision":
{ Args: { "p_lease_seconds"?: number,"p_operation_id": string,"p_process_generation": string }; Returns: {
              "expires_at": string,"generation_id": string,"instance_id": string,"instance_incarnation": string,"operation_id": string,"provision_lease_token": string,"provisioning_deadline_at": string,"task_id": string,"task_version": string
            }[]
                           },
"claim_worker_ingress_session":
{ Args: { "p_process_generation": string,"p_session_id": string }; Returns: {
              "claimed": boolean,"expected_ingress_peer_uid": number,"hard_deadline_at": string,"idle_timeout_seconds": number,"instance_id": string,"instance_incarnation": string,"managed_deadline_epoch": number,"managed_image_digest": string,"max_input_bytes": number,"max_output_bytes": number,"result_code": string,"service_name": string,"worker_lease_expires_at": string
            }[]
                           },
"close_ingress_sessions":
{ Args: { "p_process_generation": string,"p_reports": Json }; Returns: {
              "session_id": string,"state": Database["private"]['Enums']["ingress_session_state"]
            }[]
                           },
"close_managed_participant":
{ Args: { "p_offering_id": string,"p_profile_id": string }; Returns: undefined
                           },
"complete_external_invitation":
{ Args: { "p_error": string,"p_invitation_id": string,"p_member_login": string,"p_message_id": number,"p_offering_id": string,"p_profile_id": string,"p_receipt": number,"p_retryable": boolean }; Returns: undefined
                           },
"complete_external_platform_webhook":
{ Args: { "p_delivery_id": string,"p_lease_token": string,"p_provider_kind": string }; Returns: undefined
                           },
"complete_offering_repository_provisioning":
{ Args: { "p_external_repository_id": string,"p_external_repository_url": string,"p_lease_token": string,"p_offering_id": string,"p_profile_id": string,"p_repository_name": string }; Returns: undefined
                           },
"complete_task_artifact_build":
{ Args: { "p_artifact_digest": string,"p_artifact_ref": string,"p_lease_token": string,"p_operation_id": string }; Returns: {
              "artifact_digest": string,"generation_id": string,"generation_status": string,"operation_id": string,"operation_status": string,"slot": string
            }[]
                           },
"complete_task_instance_cleanup":
{ Args: { "p_control_operation_id": string,"p_instance_id": string,"p_instance_incarnation": string,"p_lease_token": string }; Returns: {
              "control_kind": string,"control_operation_id": string,"control_status": string,"generation_id": string,"instance_id": string,"instance_state": string,"successor_generation_id": string
            }[]
                           },
"complete_task_instance_provision":
{ Args: { "p_connection_host"?: string,"p_connection_port"?: number,"p_connection_protocol"?: string,"p_instance_id": string,"p_instance_incarnation": string,"p_operation_id": string,"p_provider_instance_ref": string,"p_provision_lease_token": string }; Returns: {
              "connection_host": string,"connection_port": number,"connection_protocol": string,"expires_at": string,"generation_id": string,"generation_status": string,"instance_id": string,"instance_incarnation": string,"instance_state": string,"operation_id": string,"operation_status": string,"provider_instance_ref": string,"slot": string
            }[]
                           },
"configure_github_track":
{ Args: { "p_external_group_handle": string,"p_external_group_id": string,"p_invitation_email_domain"?: string,"p_repository_template_name": string,"p_repository_template_owner": string,"p_track_key": string }; Returns: undefined
                           },
"configure_task_instance_capacity":
{ Args: { "p_global_resource_limit": number,"p_max_absolute_lifetime_seconds": number,"p_max_concurrent_provisioning": number,"p_max_lifetime_seconds": number,"p_provisioning_timeout_seconds": number }; Returns: undefined
                           },
"confirm_external_offering_access":
{ Args: { "p_external_group_handle": string,"p_external_group_id": string,"p_external_invitation_id": string,"p_external_user_handle": string,"p_external_user_id": string,"p_offering_id": string,"p_profile_id": string }; Returns: undefined
                           },
"consume_task_request_limit":
{ Args: { "p_consume"?: boolean,"p_profile_id": string,"p_task_id"?: string }; Returns: undefined
                           },
"current_ingress_host_id":
{ Args: Record<PropertyKey, never>; Returns: string
                           },
"current_ingress_relay_side":
{ Args: Record<PropertyKey, never>; Returns: string
                           },
"current_profile_id":
{ Args: Record<PropertyKey, never>; Returns: string
                           },
"current_worker_host_id":
{ Args: Record<PropertyKey, never>; Returns: string
                           },
"effective_category_deadline":
{ Args: { "p_category_id": string,"p_offering_id": string,"p_profile_id": string }; Returns: string
                           },
"effective_task_deadline":
{ Args: { "p_offering_id": string,"p_profile_id": string,"p_task_id": string }; Returns: string
                           },
"emit_task_instance_cleanup":
{ Args: { "p_control_operation_id": string,"p_delay_seconds"?: number }; Returns: undefined
                           },
"end_task_execution":
{ Args: { "p_profile_id": string,"p_reason": string,"p_task_id": string }; Returns: undefined
                           },
"enqueue_offering_repository_provisioning":
{ Args: { "p_offering_id": string,"p_profile_id": string }; Returns: boolean
                           },
"enqueue_task_generation_operation":
{ Args: { "p_generation_id": string }; Returns: string
                           },
"enqueue_task_operation":
{ Args: { "p_generation_id": string,"p_operation_kind": Database["private"]['Enums']["task_generation_operation_kind"] }; Returns: string
                           },
"enroll_managed_participant":
{ Args: { "p_deadline": string,"p_offering_id": string }; Returns: string
                           },
"ensure_auth_user_profile":
{ Args: { "p_auth_user_id": string }; Returns: string
                           },
"ensure_ingress_ticket":
{ Args: { "p_profile_id": string }; Returns: number
                           },
"ensure_task_instance_cleanup":
{ Args: { "p_delay_seconds"?: number,"p_instance_id": string }; Returns: string
                           },
"fail_task_artifact_build":
{ Args: { "p_lease_token": string,"p_operation_id": string,"p_reason": string }; Returns: {
              "generation_id": string,"generation_status": string,"operation_id": string,"operation_status": string
            }[]
                           },
"fail_task_instance_provision":
{ Args: { "p_instance_id": string,"p_instance_incarnation": string,"p_operation_id": string,"p_provision_lease_token": string,"p_reason": string }; Returns: {
              "generation_id": string,"generation_status": string,"instance_id": string,"instance_state": string,"operation_id": string,"operation_status": string
            }[]
                           },
"finish_work":
{ Args: { "p_delay"?: number,"p_message_id": number,"p_queue": string,"p_receipt": number }; Returns: boolean
                           },
"get_task_instance_input":
{ Args: { "p_lease_token": string,"p_operation_id": string }; Returns: {
              "deadline_epoch": number,"image_digest": string,"image_ref": string
            }[]
                           },
"get_task_work_input":
{ Args: { "p_lease_token": string,"p_operation_id": string }; Returns: {
              "backend": string,"generation_id": string,"image_digest": string,"image_ref": string,"input_schema_version": number,"source_digest": string,"source_ref": string,"task_key": string,"task_version": string,"track_key": string
            }[]
                           },
"has_offering_role":
{ Args: { "p_offering_id": string,"p_roles": (Database["private"]['Enums']["offering_membership_role"])[] }; Returns: boolean
                           },
"heartbeat_ingress_process":
{ Args: { "p_process_generation": string }; Returns: undefined
                           },
"heartbeat_worker_process":
{ Args: { "p_process_generation": string }; Returns: undefined
                           },
"holds_worker_lease":
{ Args: { "p_host": Omit<Database["private"]['Tables']["worker_hosts"]['Row'], Database["private"]['Tables']["worker_hosts"]['ComputedFields']>,"p_lease_token": string,"p_leased": Omit<Database["private"]['Tables']["task_generation_operations"]['Row'], Database["private"]['Tables']["task_generation_operations"]['ComputedFields']> }; Returns: boolean
                           } |
{ Args: { "p_host": Omit<Database["private"]['Tables']["worker_hosts"]['Row'], Database["private"]['Tables']["worker_hosts"]['ComputedFields']>,"p_lease_token": string,"p_leased": Omit<Database["private"]['Tables']["task_instance_control_operations"]['Row'], Database["private"]['Tables']["task_instance_control_operations"]['ComputedFields']> }; Returns: boolean
                           },
"ingress_credential_valid":
{ Args: { "p_session_id": string }; Returns: boolean
                           },
"instance_worker_serves_generation":
{ Args: { "p_generation_id": string,"p_worker_host_id": string }; Returns: boolean
                           },
"issue_managed_ingress_ticket":
{ Args: { "p_expires_at": string,"p_issuer_id": string,"p_profile_id": string,"p_task_id": string }; Returns: {
              "expires_at": string,"ticket": string
            }[]
                           },
"jsonb_is_nonnegative_integer":
{ Args: { "p_value": Json }; Returns: boolean
                           },
"jsonb_matches_object_shape":
{ Args: { "p_optional"?: Json,"p_required": Json,"p_value": Json }; Returns: boolean
                           },
"list_external_offering_access_to_reconcile":
{ Args: Record<PropertyKey, never>; Returns: {
              "access_request_id": string,"expected_external_group_handle": string,"expected_external_group_id": string,"external_email": string,"external_invitation_id": string,"external_user_handle": string,"external_user_id": string,"invitation_expired": boolean,"invitation_method": Database["private"]['Enums']["external_invitation_method"],"invitation_target": string,"offering_id": string,"offering_key": string,"profile_id": string,"provider_issuer": string,"provider_kind": string,"state": Database["private"]['Enums']["external_offering_access_state"]
            }[]
                           },
"list_ready_task_instances":
{ Args: { "p_process_generation": string }; Returns: {
              "instance_id": string,"instance_incarnation": string
            }[]
                           },
"lock_active_participant":
{ Args: { "p_offering_id": string,"p_profile_id": string }; Returns: undefined
                           },
"lock_ingress_participants":
{ Args: { "p_reports": Json }; Returns: (string)[]
                           },
"lock_ingress_route":
{ Args: { "p_ingress_host_id": string,"p_worker_host_id": string }; Returns: {
              "endpoint_generation": string,"endpoint_id": string,"expected_ingress_peer_uid": number,"expected_peer_uid": number,"ingress_caller": boolean,"ingress_process_generation": string,"unix_socket_path": string,"worker_caller": boolean,"worker_process_generation": string
            }[]
                           },
"lock_offering_key":
{ Args: { "p_offering_key": string,"p_track_key": string }; Returns: undefined
                           },
"lock_participant":
{ Args: { "p_offering_id": string,"p_profile_id": string }; Returns: boolean
                           },
"lock_task_operation":
{ Args: { "p_operation_id": string }; Returns: {
              "attempt_count": number,
"cancelled_at": string | null,
"claimed_at": string | null,
"completed_at": string | null,
"failed_at": string | null,
"generation_id": string,
"lease_expires_at": string | null,
"lease_token": string | null,
"offering_id": string,
"operation_id": string,
"operation_kind": Database["private"]['Enums']["task_generation_operation_kind"],
"process_generation": string | null,
"profile_id": string,
"requested_at": string,
"status": Database["private"]['Enums']["task_generation_operation_status"],
"task_id": string,
"terminal_reason": string | null,
"worker_host_id": string | null
            }
                          SetofOptions: {
        from: "*"
        to: "task_generation_operations"
        isOneToOne: true
        isSetofReturn: false
      } },
"lock_work":
{ Args: { "p_message_id": number,"p_queue": string,"p_receipt": number }; Returns: boolean
                           },
"lock_worker_host":
{ Args: { "p_kind": Database["private"]['Enums']["worker_kind"],"p_process_generation"?: string }; Returns: {
              "created_at": string,
"current_process_generation": string | null,
"database_login_role": unknown,
"host_label": string,
"last_seen_at": string | null,
"offering_id": string | null,
"status": Database["private"]['Enums']["worker_host_status"],
"updated_at": string,
"worker_host_id": string,
"worker_kind": Database["private"]['Enums']["worker_kind"]
            }
                          SetofOptions: {
        from: "*"
        to: "worker_hosts"
        isOneToOne: true
        isSetofReturn: false
      } },
"managed_track_allowed":
{ Args: { "p_scope": string,"p_track": string }; Returns: boolean
                           },
"new_ingress_ticket":
{ Args: Record<PropertyKey, never>; Returns: {
              "token": string,"token_digest": string
            }[]
                           },
"normalize_task_answer":
{ Args: { "p_answer": string,"p_normalizer": Database["private"]['Enums']["task_normalizer"] }; Returns: string
                           },
"offering_access_state":
{ Args: { "p_offering_id": string,"p_profile_id": string }; Returns: "requestable"|"enrollment_closed"|"pending"|"awaiting_external_access"|"active"|"suspended"|"revoked"
                           },
"parse_exact_fraction_input":
{ Args: { "p_value": Json }; Returns: Database["private"]['CompositeTypes']["exact_fraction_input"]
                          SetofOptions: {
        from: "*"
        to: "exact_fraction_input"
        isOneToOne: true
        isSetofReturn: false
      } },
"parse_task_stage_input":
{ Args: { "p_value": Json }; Returns: Database["private"]['CompositeTypes']["task_stage_input"]
                          SetofOptions: {
        from: "*"
        to: "task_stage_input"
        isOneToOne: true
        isSetofReturn: false
      } },
"pin_managed_offering":
{ Args: { "p_offering_id": string }; Returns: undefined
                           },
"provision_live_offering":
{ Args: { "p_code": string,"p_ends_at"?: string,"p_external_url"?: string,"p_offering_key": string,"p_owner_auth_user_id": string,"p_starts_at"?: string,"p_status"?: Database["private"]['Enums']["offering_status"],"p_track_key": string }; Returns: string
                           },
"provision_teaching_offering":
{ Args: { "p_code": string,"p_ends_at"?: string,"p_external_url"?: string,"p_membership_verification"?: Database["private"]['Enums']["offering_membership_verification"],"p_offering_key": string,"p_owner_auth_user_id": string,"p_starts_at"?: string,"p_status"?: Database["private"]['Enums']["offering_status"],"p_track_key": string }; Returns: string
                           },
"publish_offering_tasks":
{ Args: { "p_offering_route_key": string,"p_tasks": Json }; Returns: number
                           },
"publish_task_ingress_policy":
{ Args: { "p_override"?: Json,"p_task_id": string }; Returns: number
                           },
"publish_task_release":
{ Args: { "p_expected_release_id": string,"p_offering_route_key": string,"p_release_id": string,"p_tasks": Json }; Returns: number
                           },
"publish_track_release_tasks":
{ Args: { "p_tasks": Json,"p_track_release_id": string }; Returns: number
                           },
"purge_external_platform_webhook_events":
{ Args: { "p_retention"?: string }; Returns: number
                           },
"purge_task_submission_answers":
{ Args: { "p_limit"?: number }; Returns: number
                           },
"read_work":
{ Args: { "p_filter"?: Json,"p_queue": string }; Returns: {
              "message_id": number,"payload": Json,"receipt": number
            }[]
                           },
"reap_ingress_sessions":
{ Args: { "p_now"?: string,"p_profile_id": string,"p_task_id": string }; Returns: number
                           },
"reconcile_auth_identities":
{ Args: Record<PropertyKey, never>; Returns: {
              "auth_identity_id": string,"detail": string,"status": string
            }[]
                           },
"reconcile_auth_users":
{ Args: Record<PropertyKey, never>; Returns: {
              "action": string,"auth_user_id": string,"profile_id": string
            }[]
                           },
"record_external_offering_access_check_failure":
{ Args: { "p_failure_code": string,"p_offering_id": string,"p_profile_id": string }; Returns: undefined
                           },
"record_external_offering_access_invitation":
{ Args: { "p_external_invitation_id": string,"p_invitation_method": Database["private"]['Enums']["external_invitation_method"],"p_invitation_target": string,"p_offering_id": string,"p_profile_id": string }; Returns: undefined
                           },
"record_external_offering_access_membership_absence":
{ Args: { "p_offering_id": string,"p_profile_id": string }; Returns: boolean
                           },
"record_external_offering_access_status":
{ Args: { "p_failure_code"?: string,"p_offering_id": string,"p_profile_id": string,"p_state": Database["private"]['Enums']["external_offering_access_state"] }; Returns: undefined
                           },
"record_offering_membership_event":
{ Args: { "p_actor_profile_id": string,"p_new_role": Database["private"]['Enums']["offering_membership_role"],"p_new_status": Database["private"]['Enums']["offering_membership_status"],"p_offering_id": string,"p_previous_role": Database["private"]['Enums']["offering_membership_role"],"p_previous_status": Database["private"]['Enums']["offering_membership_status"],"p_profile_id": string,"p_reason": string }; Returns: undefined
                           },
"record_offering_repository_provisioning_failure":
{ Args: { "p_error_code": string,"p_lease_token": string,"p_offering_id": string,"p_profile_id": string,"p_retryable": boolean }; Returns: undefined
                           },
"reduce_rational":
{ Args: { "p_denominator": number,"p_numerator": number }; Returns: Database["private"]['CompositeTypes']["rational_value"]
                          SetofOptions: {
        from: "*"
        to: "rational_value"
        isOneToOne: true
        isSetofReturn: false
      } },
"register_generated_task_verifier":
{ Args: { "p_expected_answer": string,"p_lease_token": string,"p_operation_id": string,"p_pepper_key_id": string,"p_stage_key": string }; Returns: string
                           },
"register_ingress_host":
{ Args: { "p_database_login_role": unknown,"p_expected_peer_uid": number,"p_host_label": string,"p_ingress_host_id": string }; Returns: string
                           },
"register_managed_worker_host":
{ Args: { "p_database_login_role": unknown,"p_host_label": string,"p_track_key": string,"p_worker_host_id": string }; Returns: string
                           },
"register_scoped_worker_host":
{ Args: { "p_database_login_role": unknown,"p_host_label": string,"p_managed_track": string,"p_offering_id": string,"p_worker_host_id": string,"p_worker_kind": Database["private"]['Enums']["worker_kind"] }; Returns: string
                           },
"register_shared_task_verifier":
{ Args: { "p_expected_answer": string,"p_pepper_key_id": string,"p_stage_key": string,"p_task_version_id": string }; Returns: string
                           },
"register_task_definition":
{ Args: { "p_task_key": string,"p_track_key": string }; Returns: string
                           },
"register_task_generation_output":
{ Args: { "p_download_name"?: string,"p_instruction_data"?: Json,"p_lease_token": string,"p_media_type"?: string,"p_object_digest"?: string,"p_object_ref"?: string,"p_operation_id": string,"p_output_key": string,"p_output_kind": string,"p_size_bytes"?: number }; Returns: string
                           },
"register_task_verifier_pepper":
{ Args: { "p_vault_secret_id": string }; Returns: string
                           },
"register_task_version":
{ Args: { "p_backend": Database["private"]['Enums']["task_backend"],"p_content_digest"?: string,"p_points_denominator"?: number,"p_points_numerator": number,"p_required_capabilities"?: (string)[],"p_required_labels"?: Json,"p_task_definition_id": string,"p_task_version": string }; Returns: string
                           },
"register_task_version_stage":
{ Args: { "p_allow_generated_answer_reuse"?: boolean,"p_is_required"?: boolean,"p_max_answer_bytes"?: number,"p_normalizer"?: Database["private"]['Enums']["task_normalizer"],"p_scoring_mode"?: Database["private"]['Enums']["task_scoring_mode"],"p_stage_key": string,"p_stage_type": Database["private"]['Enums']["task_stage_type"],"p_task_version_id": string,"p_verifier_kind"?: Database["private"]['Enums']["task_verifier_kind"],"p_weight"?: number }; Returns: string
                           },
"register_track":
{ Args: { "p_track_key": string }; Returns: undefined
                           },
"register_track_release":
{ Args: { "p_artifact_ref": string,"p_source_commit_sha": string,"p_track_key": string,"p_track_release_digest": string }; Returns: string
                           },
"register_worker_host":
{ Args: { "p_database_login_role": unknown,"p_host_label": string,"p_offering_id"?: string,"p_worker_host_id": string,"p_worker_kind": Database["private"]['Enums']["worker_kind"] }; Returns: string
                           },
"register_worker_ingress_endpoint":
{ Args: { "p_enabled"?: boolean,"p_endpoint_generation": string,"p_endpoint_id": string,"p_expected_peer_uid"?: number,"p_remote_host"?: string,"p_remote_peer_identity"?: string,"p_remote_port"?: number,"p_transport": Database["private"]['Enums']["ingress_transport_kind"],"p_unix_socket_path"?: string,"p_worker_host_id": string }; Returns: string
                           },
"register_worker_task_support":
{ Args: { "p_capabilities"?: (string)[],"p_labels"?: Json,"p_task_backend": Database["private"]['Enums']["task_backend"],"p_worker_host_id": string }; Returns: undefined
                           },
"renew_ingress_sessions":
{ Args: { "p_process_generation": string,"p_reports": Json }; Returns: {
              "hard_deadline_at": string,"idle_timeout_seconds": number,"lease_expires_at": string,"max_input_bytes": number,"max_output_bytes": number,"renewed": boolean,"result_code": string,"session_id": string
            }[]
                           },
"renew_task_artifact_build":
{ Args: { "p_lease_seconds"?: number,"p_lease_token": string,"p_operation_id": string }; Returns: string
                           },
"renew_task_instance_cleanup":
{ Args: { "p_control_operation_id": string,"p_lease_seconds"?: number,"p_lease_token": string }; Returns: string
                           },
"renew_task_instance_provision":
{ Args: { "p_lease_seconds"?: number,"p_operation_id": string,"p_provision_lease_token": string }; Returns: string
                           },
"report_identity_anomalies":
{ Args: Record<PropertyKey, never>; Returns: {
              "anomaly": string,"auth_identity_id": string,"auth_user_id": string,"detail": string,"profile_id": string
            }[]
                           },
"report_task_instance_lost":
{ Args: { "p_instance_id": string,"p_instance_incarnation": string,"p_process_generation": string }; Returns: boolean
                           },
"repository_provisioning_identity":
{ Args: { "p_lease_token": string,"p_offering_id": string,"p_profile_id": string }; Returns: string
                           },
"request_auth_user_id":
{ Args: Record<PropertyKey, never>; Returns: string
                           },
"request_managed_task_generation":
{ Args: { "p_idempotency_key": string,"p_profile_id": string,"p_task_id": string,"p_task_version_id": string }; Returns: string
                           },
"require_artifact_build_scope":
{ Args: { "p_generation_id": string,"p_host_id": string }; Returns: string
                           },
"require_offering":
{ Args: { "p_offering_route_key": string,"p_roles": (Database["private"]['Enums']["offering_membership_role"])[] }; Returns: string
                           },
"require_worker_host":
{ Args: { "p_process_generation"?: string,"p_worker_kind": Database["private"]['Enums']["worker_kind"] }; Returns: {
              "created_at": string,
"current_process_generation": string | null,
"database_login_role": unknown,
"host_label": string,
"last_seen_at": string | null,
"offering_id": string | null,
"status": Database["private"]['Enums']["worker_host_status"],
"updated_at": string,
"worker_host_id": string,
"worker_kind": Database["private"]['Enums']["worker_kind"]
            }
                          SetofOptions: {
        from: "*"
        to: "worker_hosts"
        isOneToOne: true
        isSetofReturn: false
      } },
"reserve_ingress_connection":
{ Args: { "p_expected_instance_id": string,"p_process_generation": string,"p_session_id": string,"p_token_digest": string }; Returns: {
              "admitted": boolean,"endpoint_generation": string,"endpoint_id": string,"expected_peer_uid": number,"hard_deadline_at": string,"idle_timeout_seconds": number,"max_input_bytes": number,"max_output_bytes": number,"policy_revision": number,"result_code": string,"retry_at": string,"session_id": string,"unix_socket_path": string
            }[]
                           },
"score_task_answer":
{ Args: { "p_answer": string,"p_idempotency_key": string,"p_profile_id": string,"p_stage_key": string,"p_task_id": string }; Returns: {
              "attempt_number": number,"generation_id": string,"points_awarded_denominator": string,"points_awarded_numerator": string,"stage_key": string,"submission_id": string,"submitted_at": string,"task_id": string,"verdict": Database["private"]['Enums']["task_submission_verdict"]
            }[]
                           },
"send_participant_activity_broadcast":
{ Args: { "p_event_id": number,"p_profile_id": string }; Returns: undefined
                           },
"send_work":
{ Args: { "p_delay_seconds"?: number,"p_message": Json,"p_queue": string }; Returns: number
                           },
"set_worker_ingress_endpoint_enabled":
{ Args: { "p_enabled": boolean,"p_endpoint_id": string,"p_expected_generation": string }; Returns: string
                           },
"start_external_offering_access":
{ Args: { "p_request_id": string }; Returns: undefined
                           },
"start_ingress_process":
{ Args: { "p_process_generation": string }; Returns: string
                           },
"start_worker_process":
{ Args: { "p_process_generation": string }; Returns: string
                           },
"submit_managed_task_answer":
{ Args: { "p_answer": string,"p_idempotency_key": string,"p_profile_id": string,"p_task_id": string }; Returns: {
              "attempt_number": number,"generation_id": string,"points_awarded_denominator": string,"points_awarded_numerator": string,"stage_key": string,"submission_id": string,"submitted_at": string,"task_id": string,"verdict": Database["private"]['Enums']["task_submission_verdict"]
            }[]
                           } |
{ Args: { "p_answer": string,"p_idempotency_key": string,"p_profile_id": string,"p_stage_key": string,"p_task_id": string }; Returns: {
              "attempt_number": number,"generation_id": string,"points_awarded_denominator": string,"points_awarded_numerator": string,"stage_key": string,"submission_id": string,"submitted_at": string,"task_id": string,"verdict": Database["private"]['Enums']["task_submission_verdict"]
            }[]
                           },
"sync_auth_identity":
{ Args: { "p_identity_id": string }; Returns: string
                           },
"task_digest_matches":
{ Args: { "p_left": string,"p_right": string }; Returns: boolean
                           },
"task_download_object_name":
{ Args: { "p_generation_id": string,"p_object_digest": string,"p_output_key": string }; Returns: string
                           },
"task_execution_eligible":
{ Args: { "p_now"?: string,"p_offering_id": string,"p_profile_id": string,"p_task_id": string }; Returns: boolean
                           },
"task_generation_instance_prerequisites_complete":
{ Args: { "p_generation_id": string }; Returns: boolean
                           },
"task_hmac_digest":
{ Args: { "p_normalized_answer": string,"p_pepper_key_id": string }; Returns: string
                           },
"task_instance_control_result":
{ Args: { "p_control_operation_id": string,"p_profile_id": string }; Returns: {
              "completed_at": string,"control_kind": Database["private"]['Enums']["task_instance_control_kind"],"control_operation_id": string,"control_status": Database["private"]['Enums']["task_instance_control_status"],"generation_id": string,"instance_id": string,"instance_state": Database["private"]['Enums']["task_instance_state"],"requested_at": string,"successor_generation_id": string,"successor_generation_status": Database["private"]['Enums']["task_generation_status"]
            }[]
                           },
"task_progress_status":
{ Args: { "p_has_activity": boolean,"p_required_completed": number,"p_required_total": number }; Returns: Database["private"]['Enums']["task_progress_status"]
                           },
"task_queue_delivery":
{ Args: { "p_action": string,"p_operation_id": string,"p_queue": string,"p_visibility"?: number }; Returns: boolean
                           },
"task_required_answers_complete":
{ Args: { "p_profile_id": string,"p_task_id": string }; Returns: boolean
                           },
"task_stage_scores":
{ Args: { "p_offering_id": string,"p_profile_id": string,"p_task_id"?: string }; Returns: {
              "available_points_denominator": number,"available_points_numerator": number,"bookmarked": boolean,"completed": boolean,"completion_source": Database["private"]['Enums']["task_completion_source"],"earned_points_denominator": number,"earned_points_numerator": number,"generation_locked": boolean,"has_activity": boolean,"is_required": boolean,"stage_id": string,"stage_key": string,"stage_type": Database["private"]['Enums']["task_stage_type"],"task_id": string,"weight": number
            }[]
                           },
"task_submission_fingerprint":
{ Args: { "p_answer": string,"p_context": string,"p_pepper_key_id": string }; Returns: string
                           },
"task_version_buildable":
{ Args: { "p_buildable": Json,"p_version_id": string }; Returns: boolean
                           },
"task_version_compatible":
{ Args: { "p_declared": string,"p_version": string }; Returns: boolean
                           },
"task_version_stage_points":
{ Args: { "p_credit_denominator": number,"p_credit_numerator": number,"p_stage_id": string,"p_task_version_id": string }; Returns: Database["private"]['CompositeTypes']["rational_value"]
                          SetofOptions: {
        from: "*"
        to: "rational_value"
        isOneToOne: true
        isSetofReturn: false
      } },
"transfer_offering_ownership":
{ Args: { "p_actor_profile_id": string,"p_new_owner_profile_id": string,"p_offering_id": string,"p_reason": string }; Returns: undefined
                           },
"transition_offering_membership":
{ Args: { "p_actor_profile_id": string,"p_new_role": Database["private"]['Enums']["offering_membership_role"],"p_new_status": Database["private"]['Enums']["offering_membership_status"],"p_offering_id": string,"p_profile_id": string,"p_reason": string }; Returns: undefined
                           },
"try_lock_participant":
{ Args: { "p_offering_id": string,"p_profile_id": string }; Returns: boolean
                           },
"unique_active_profile_identifier":
{ Args: { "p_issuer": string,"p_kind": Database["private"]['Enums']["profile_identifier_kind"],"p_profile_id": string }; Returns: string
                           },
"upsert_verified_identifier":
{ Args: { "p_issuer": string,"p_kind": Database["private"]['Enums']["profile_identifier_kind"],"p_normalized_value": string,"p_profile_id": string,"p_provider_identity_id": string,"p_scheme_version": number,"p_source_auth_user_id": string,"p_verified_at": string }; Returns: string
                           },
"valid_credit_rational":
{ Args: { "p_denominator": number,"p_numerator": number }; Returns: boolean
                           },
"valid_ingress_relay_reports":
{ Args: { "p_reports": Json,"p_shape": Json }; Returns: boolean
                           },
"valid_reduced_fraction":
{ Args: { "p_denominator": number,"p_numerator": number }; Returns: boolean
                           },
"valid_reduced_rational":
{ Args: { "p_denominator": number,"p_numerator": number }; Returns: boolean
                           },
"valid_sha256_hex":
{ Args: { "p_value": string }; Returns: boolean
                           },
"valid_task_buildable":
{ Args: { "p_buildable": Json }; Returns: boolean
                           },
"valid_task_capabilities":
{ Args: { "p_capabilities": (string)[] }; Returns: boolean
                           },
"valid_task_labels":
{ Args: { "p_labels": Json }; Returns: boolean
                           },
"valid_task_sandbox_limits":
{ Args: { "p_limits": Json }; Returns: boolean
                           },
"valid_task_semver":
{ Args: { "p_value": string }; Returns: boolean
                           },
"valid_task_service":
{ Args: { "p_service": Json }; Returns: boolean
                           },
"valid_task_stage_contract":
{ Args: { "p_max_answer_bytes": number,"p_normalizer": Database["private"]['Enums']["task_normalizer"],"p_scoring_mode"?: Database["private"]['Enums']["task_scoring_mode"],"p_type": Database["private"]['Enums']["task_stage_type"],"p_verifier_kind": Database["private"]['Enums']["task_verifier_kind"],"p_weight": number }; Returns: boolean
                           },
"valid_worker_lease_seconds":
{ Args: { "p_lease_seconds": number }; Returns: boolean
                           },
"weighted_points":
{ Args: { "p_credit_denominator": number,"p_credit_numerator": number,"p_points_denominator": number,"p_points_numerator": number,"p_total_weight": number,"p_weight": number }; Returns: Database["private"]['CompositeTypes']["rational_value"]
                          SetofOptions: {
        from: "*"
        to: "rational_value"
        isOneToOne: true
        isSetofReturn: false
      } },
"worker_builds_release":
{ Args: { "p_host_id": string,"p_release_id": string }; Returns: boolean
                           },
"worker_recent":
{ Args: { "p_last_seen": string }; Returns: boolean
                           },
"worker_release_source":
{ Args: { "p_host_id": string,"p_release_id": string }; Returns: string
                           },
"worker_route_ready":
{ Args: { "p_worker_host_id": string }; Returns: boolean
                           },
"worker_supports_task_version":
{ Args: { "p_version_id": string,"p_worker_host_id": string }; Returns: boolean
                           }
          }
          Enums: {
            "external_invitation_method": "email"|"external_user_id","external_offering_access_state": "not_started"|"invitation_pending"|"sso_required"|"active"|"failed"|"revoked","external_platform_webhook_state": "queued"|"processing"|"processed"|"blocked","ingress_host_status": "active"|"draining"|"disabled","ingress_session_state": "reserved"|"active"|"closing"|"closed","ingress_transport_kind": "local_unix"|"remote_mtls","offering_access_authorization_status": "preauthorized"|"not_preauthorized"|"unverified","offering_access_decision_source": "owner"|"allowlist","offering_membership_event_kind": "created"|"transitioned","offering_membership_revocation_source": "staff"|"eligibility_check"|"managed_closure","offering_membership_role": "owner"|"staff"|"participant","offering_membership_status": "active"|"suspended"|"revoked","offering_membership_verification": "external_membership"|"approval_only","offering_roster_allowlist_status": "active"|"revoked","offering_status": "draft"|"published"|"archived","participant_activity_kind": "artifact_ready"|"instance_ready"|"repository_ready"|"offering_access_granted"|"task_completed","profile_identifier_kind": "email"|"external_user_id"|"external_user_handle"|"student_identifier","repository_provisioning_state": "queued"|"provisioning"|"retry_wait"|"ready"|"blocked","task_availability": "draft"|"enabled"|"disabled","task_backend": "static"|"artifact"|"instance","task_completion_source": "bookmark"|"solve"|"review","task_generation_operation_kind": "build_task_artifact"|"provision_instance","task_generation_operation_status": "queued"|"claimed"|"completed"|"failed"|"cancelled","task_generation_output_kind": "download"|"instruction_data","task_generation_slot": "current"|"pending","task_generation_status": "pending"|"ready"|"failed"|"cancelled"|"superseded","task_instance_control_kind": "stop"|"restart","task_instance_control_status": "queued"|"claimed"|"completed"|"cancelled","task_instance_state": "provisioning"|"ready"|"cleanup_pending"|"stopped","task_normalizer": "exact-v1"|"trim-v1","task_progress_source": "solve"|"review","task_progress_status": "not_started"|"in_progress"|"completed","task_score_event_kind": "solve"|"revoke"|"restore"|"review","task_scoring_mode": "automatic"|"manual","task_stage_type": "generated_answer"|"shared_answer"|"bookmark","task_submission_verdict": "correct"|"incorrect"|"invalid_format"|"verifier_error"|"submitted_for_review","task_verifier_algorithm": "hmac-sha256-v1","task_verifier_kind": "shared"|"generated","task_verifier_pepper_status": "active"|"retired","worker_host_status": "active"|"draining"|"disabled","worker_kind": "artifact_builder"|"instance_worker"
          }
          CompositeTypes: {
            "exact_fraction_input": {
                        "numerator": number | null,"denominator": number | null
                      },"rational_value": {
                        "numerator": number | null,"denominator": number | null
                      },"task_stage_input": {
                        "stage_key": string | null,"stage_type": Database["private"]['Enums']["task_stage_type"] | null,"weight": number | null,"is_required": boolean | null,"scoring_mode": Database["private"]['Enums']["task_scoring_mode"] | null,"normalizer": Database["private"]['Enums']["task_normalizer"] | null,"verifier_kind": Database["private"]['Enums']["task_verifier_kind"] | null,"max_answer_bytes": number | null,"shared_answer": string | null,"pepper_id": string | null,"allow_generated_answer_reuse": boolean | null
                      }
          }
        }
}

type DatabaseWithoutInternals = Omit<Database, '__InternalSupabase'>

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "private">]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never = never
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
  ? (DefaultSchema["Tables"] & DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
      Row: infer R
    }
    ? R
    : never
  : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
  ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
      Insert: infer I
    }
    ? I
    : never
  : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
  ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
      Update: infer U
    }
    ? U
    : never
  : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never = never
> = DefaultSchemaEnumNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
  ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
  : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never = never
> = PublicCompositeTypeNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
  ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
  : never

export const Constants = {
  "private": {
          Enums: {
            "external_invitation_method": ["email", "external_user_id"],"external_offering_access_state": ["not_started", "invitation_pending", "sso_required", "active", "failed", "revoked"],"external_platform_webhook_state": ["queued", "processing", "processed", "blocked"],"ingress_host_status": ["active", "draining", "disabled"],"ingress_session_state": ["reserved", "active", "closing", "closed"],"ingress_transport_kind": ["local_unix", "remote_mtls"],"offering_access_authorization_status": ["preauthorized", "not_preauthorized", "unverified"],"offering_access_decision_source": ["owner", "allowlist"],"offering_membership_event_kind": ["created", "transitioned"],"offering_membership_revocation_source": ["staff", "eligibility_check", "managed_closure"],"offering_membership_role": ["owner", "staff", "participant"],"offering_membership_status": ["active", "suspended", "revoked"],"offering_membership_verification": ["external_membership", "approval_only"],"offering_roster_allowlist_status": ["active", "revoked"],"offering_status": ["draft", "published", "archived"],"participant_activity_kind": ["artifact_ready", "instance_ready", "repository_ready", "offering_access_granted", "task_completed"],"profile_identifier_kind": ["email", "external_user_id", "external_user_handle", "student_identifier"],"repository_provisioning_state": ["queued", "provisioning", "retry_wait", "ready", "blocked"],"task_availability": ["draft", "enabled", "disabled"],"task_backend": ["static", "artifact", "instance"],"task_completion_source": ["bookmark", "solve", "review"],"task_generation_operation_kind": ["build_task_artifact", "provision_instance"],"task_generation_operation_status": ["queued", "claimed", "completed", "failed", "cancelled"],"task_generation_output_kind": ["download", "instruction_data"],"task_generation_slot": ["current", "pending"],"task_generation_status": ["pending", "ready", "failed", "cancelled", "superseded"],"task_instance_control_kind": ["stop", "restart"],"task_instance_control_status": ["queued", "claimed", "completed", "cancelled"],"task_instance_state": ["provisioning", "ready", "cleanup_pending", "stopped"],"task_normalizer": ["exact-v1", "trim-v1"],"task_progress_source": ["solve", "review"],"task_progress_status": ["not_started", "in_progress", "completed"],"task_score_event_kind": ["solve", "revoke", "restore", "review"],"task_scoring_mode": ["automatic", "manual"],"task_stage_type": ["generated_answer", "shared_answer", "bookmark"],"task_submission_verdict": ["correct", "incorrect", "invalid_format", "verifier_error", "submitted_for_review"],"task_verifier_algorithm": ["hmac-sha256-v1"],"task_verifier_kind": ["shared", "generated"],"task_verifier_pepper_status": ["active", "retired"],"worker_host_status": ["active", "draining", "disabled"],"worker_kind": ["artifact_builder", "instance_worker"]
          }
        }
} as const
