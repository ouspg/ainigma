
export type Json = string | number | boolean | null | { [key: string]: Json | undefined } | Json[]

export type Database = {
  
  "public": {
          Tables: {
            "offering_memberships": {
                  Row: {
                    "created_at": string,"created_from_access_request_id": string | null,"offering_id": string,"profile_id": string,"revocation_source": "offering_staff"|"external_provider" | null,"revoked_at": string | null,"role": "owner"|"instructor"|"participant","status": "active"|"suspended"|"revoked","suspended_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"created_from_access_request_id"?: string | null,"offering_id": string,"profile_id": string,"revocation_source"?: "offering_staff"|"external_provider" | null,"revoked_at"?: string | null,"role": "owner"|"instructor"|"participant","status"?: "active"|"suspended"|"revoked","suspended_at"?: string | null
                  }
                  Update: {
                    "created_at"?: string,"created_from_access_request_id"?: string | null,"offering_id"?: string,"profile_id"?: string,"revocation_source"?: "offering_staff"|"external_provider" | null,"revoked_at"?: string | null,"role"?: "owner"|"instructor"|"participant","status"?: "active"|"suspended"|"revoked","suspended_at"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "offering_memberships_offering_id_fkey"
      columns: ["offering_id"]
isOneToOne: false
      referencedRelation: "offerings"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "offering_memberships_profile_id_fkey"
      columns: ["profile_id"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    }
                  ]
                },"offerings": {
                  Row: {
                    "code": string,"created_at": string,"ends_at": string | null,"enrollment_mode": Database["public"]['Enums']["offering_enrollment_mode"],"external_url": string | null,"id": string,"membership_verification": "external_membership"|"approval_only","offering_key": string,"route_key": string,"starts_at": string | null,"status": "draft"|"published"|"archived","track_key": string,"track_release_id": string | null,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "code": string,"created_at"?: string,"ends_at"?: string | null,"enrollment_mode"?: Database["public"]['Enums']["offering_enrollment_mode"],"external_url"?: string | null,"id"?: string,"membership_verification"?: "external_membership"|"approval_only","offering_key": string,"route_key"?: never,"starts_at"?: string | null,"status"?: "draft"|"published"|"archived","track_key": string,"track_release_id"?: string | null,"updated_at"?: string
                  }
                  Update: {
                    "code"?: string,"created_at"?: string,"ends_at"?: string | null,"enrollment_mode"?: Database["public"]['Enums']["offering_enrollment_mode"],"external_url"?: string | null,"id"?: string,"membership_verification"?: "external_membership"|"approval_only","offering_key"?: string,"route_key"?: never,"starts_at"?: string | null,"status"?: "draft"|"published"|"archived","track_key"?: string,"track_release_id"?: string | null,"updated_at"?: string
                  }
                  Relationships: [
                    
                  ]
                },"profiles": {
                  Row: {
                    "created_at": string,"display_name": string,"id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"display_name"?: string,"id"?: string,"updated_at"?: string
                  }
                  Update: {
                    "created_at"?: string,"display_name"?: string,"id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    
                  ]
                }
          }
          Views: {
            [_ in never]: never
          }
          Functions: {
            "add_offering_roster_allowlist_entry":
{ Args: { "p_identifier_kind": Database["public"]['Enums']["offering_roster_identifier_kind"],"p_identifier_value": string,"p_offering_route_key": string }; Returns: Json
                           },
"approve_offering_access_requests":
{ Args: { "p_offering_route_key": string,"p_request_ids"?: (string)[] }; Returns: number
                           },
"clear_my_activity":
{ Args: { "p_through_event_id": number }; Returns: number
                           },
"extend_assignment_group_deadline":
{ Args: { "p_group_key": string,"p_idempotency_key": string,"p_new_deadline": string,"p_offering_route_key": string,"p_reason": string,"p_target_profile_id"?: string }; Returns: {
              "effective_deadline": string,"event_id": number,"extended_at": string,"group_key": string,"offering_key": string,"target_profile_id": string
            }[]
                           },
"get_my_assignment_download":
{ Args: { "p_assignment_id": string,"p_output_id": string }; Returns: {
              "download_name": string,"media_type": string,"object_digest": string,"object_ref": string,"output_id": string,"output_key": string,"size_bytes": number
            }[]
                           },
"get_my_assignment_generation":
{ Args: { "p_assignment_id": string }; Returns: {
              "assignment_id": string,"assignment_key": string,"current_assignment_version": string,"current_backend": "static"|"artifact"|"instance","current_generation_id": string,"current_status": "pending"|"ready"|"failed"|"cancelled"|"superseded","generation_locked": boolean,"pending_assignment_version": string,"pending_backend": "static"|"artifact"|"instance","pending_generation_id": string,"pending_status": "pending"|"ready"|"failed"|"cancelled"|"superseded","started_at": string
            }[]
                           },
"get_my_assignment_instance":
{ Args: { "p_instance_id": string }; Returns: {
              "assignment_id": string,"assignment_key": string,"assignment_version": string,"authorized_at": string,"connection_host": string,"connection_port": number,"connection_protocol": string,"expires_at": string,"instance_id": string,"provisioning_deadline_at": string,"ready_at": string,"state": "provisioning"|"ready"|"cleanup_pending"|"stopped","stopped_at": string
            }[]
                           },
"get_my_assignment_outputs":
{ Args: { "p_assignment_id": string }; Returns: {
              "download_name": string,"generation_id": string,"instruction_data": Json,"media_type": string,"object_digest": string,"output_id": string,"output_key": string,"output_kind": "download"|"instruction_data","size_bytes": number
            }[]
                           },
"get_my_assignment_progress":
{ Args: { "p_assignment_key": string,"p_offering_route_key": string }; Returns: {
              "assignment_id": string,"assignment_key": string,"assignment_version": string,"available_points_denominator": string,"available_points_numerator": string,"available_points_total_denominator": string,"available_points_total_numerator": string,"bookmarked": boolean,"completed": boolean,"completion_source": "bookmark"|"solve"|"review","earned_points_denominator": string,"earned_points_numerator": string,"earned_points_total_denominator": string,"earned_points_total_numerator": string,"effective_deadline": string,"generation_locked": boolean,"progress_status": "not_started"|"in_progress"|"completed","required": boolean,"required_progress_percent": number,"required_subparts_completed": number,"required_subparts_total": number,"subpart_key": string,"subpart_type": "generated_answer"|"shared_answer"|"bookmark","weight": number
            }[]
                           },
"get_my_assignment_submission":
{ Args: { "p_submission_id": string }; Returns: {
              "answer_available": boolean,"assignment_id": string,"assignment_key": string,"assignment_version": string,"attempt_number": number,"automatic_points_awarded_denominator": string,"automatic_points_awarded_numerator": string,"completion_source": "bookmark"|"solve"|"review","current_completed": boolean,"current_points_awarded_denominator": string,"current_points_awarded_numerator": string,"generation_id": string,"review_completed": boolean,"review_credit_denominator": string,"review_credit_numerator": string,"review_event_id": number,"review_feedback": string,"review_points_awarded_denominator": string,"review_points_awarded_numerator": string,"reviewed_at": string,"reviewer_role": "owner"|"instructor"|"participant","scoring_mode": "automatic"|"manual","submission_id": string,"submitted_answer": string,"submitted_at": string,"subpart_key": string,"verdict": "correct"|"incorrect"|"invalid_format"|"verifier_error"|"submitted_for_review"
            }[]
                           },
"get_my_assignment_workspace_status":
{ Args: { "p_assignment_id": string }; Returns: {
              "assignment_id": string,"assignment_key": string,"assignment_version": string,"failure_code": string,"generation_id": string,"has_instance": boolean,"instance_id": string,"requested_at": string,"support_reference": string,"workspace_state": Database["public"]['Enums']["assignment_workspace_state"]
            }[]
                           },
"get_my_challenge_connection_status":
{ Args: Record<PropertyKey, never>; Returns: {
              "assignment_id": string,"assignment_key": string,"bucket_capacity": number,"challenge_enabled": boolean,"connection_host": string,"connection_port": number,"idle_timeout_seconds": number,"instance_state": "provisioning"|"ready"|"cleanup_pending"|"stopped","last_outcome": string,"last_outcome_at": string,"max_concurrent_sessions": number,"max_input_bytes": number,"max_output_bytes": number,"refill_period_seconds": number,"refill_tokens": number,"remaining_admissions": number,"retry_at": string,"rolling_hour_limit": number,"session_duration_seconds": number
            }[]
                           },
"get_my_challenge_ticket":
{ Args: Record<PropertyKey, never>; Returns: {
              "created_at": string,"generation": number,"rotated_at": string,"ticket": string
            }[]
                           },
"get_my_learning_workspace":
{ Args: Record<PropertyKey, never>; Returns: Json
                           },
"get_my_offering_access_state":
{ Args: { "p_offering_route_key": string }; Returns: Database["public"]['Enums']["offering_access_state"]
                           },
"get_my_offering_membership":
{ Args: { "p_offering_route_key": string }; Returns: {
              "offering_key": string,"track_key": string,"track_release_id": string
            }[]
                           },
"get_my_offering_progress":
{ Args: { "p_offering_route_key": string }; Returns: {
              "available_points_denominator": string,"available_points_numerator": string,"earned_points_denominator": string,"earned_points_numerator": string,"locked_assignments": number,"offering_key": string,"progress_percent": number,"progress_status": "not_started"|"in_progress"|"completed","required_subparts_completed": number,"required_subparts_total": number
            }[]
                           },
"get_my_offering_repository":
{ Args: { "p_offering_route_key": string }; Returns: Json
                           },
"get_my_profile":
{ Args: Record<PropertyKey, never>; Returns: {
              "created_at": string,"display_name": string,"updated_at": string
            }[]
                           },
"get_offering_assignment_submission":
{ Args: { "p_offering_route_key": string,"p_submission_id": string }; Returns: {
              "answer_available": boolean,"assignment_id": string,"assignment_key": string,"assignment_version": string,"attempt_number": number,"automatic_points_awarded_denominator": string,"automatic_points_awarded_numerator": string,"completion_source": "bookmark"|"solve"|"review","current_completed": boolean,"current_points_awarded_denominator": string,"current_points_awarded_numerator": string,"generation_id": string,"participant_display_name": string,"profile_id": string,"review_completed": boolean,"review_credit_denominator": string,"review_credit_numerator": string,"review_event_id": number,"review_feedback": string,"review_points_awarded_denominator": string,"review_points_awarded_numerator": string,"reviewed_at": string,"reviewer_display_name": string,"reviewer_profile_id": string,"reviewer_role": "owner"|"instructor"|"participant","scoring_mode": "automatic"|"manual","submission_id": string,"submitted_answer": string,"submitted_at": string,"subpart_key": string,"verdict": "correct"|"incorrect"|"invalid_format"|"verifier_error"|"submitted_for_review"
            }[]
                           },
"list_available_offerings":
{ Args: Record<PropertyKey, never>; Returns: {
              "code": string,"ends_at": string,"enrollment_mode": Database["public"]['Enums']["offering_enrollment_mode"],"external_url": string,"offering_key": string,"starts_at": string,"track_key": string,"track_release_id": string
            }[]
                           },
"list_my_activity":
{ Args: { "p_before_event_id"?: number,"p_limit"?: number }; Returns: {
              "activity_kind": "artifact_ready"|"instance_ready"|"repository_ready"|"offering_access_granted"|"assignment_completed","assignment_id": string,"assignment_key": string,"event_id": number,"is_cleared": boolean,"occurred_at": string,"offering_key": string,"track_key": string
            }[]
                           },
"list_my_assignment_instances":
{ Args: { "p_assignment_key"?: string,"p_offering_route_key": string }; Returns: {
              "assignment_id": string,"assignment_key": string,"assignment_version": string,"authorized_at": string,"connection_host": string,"connection_port": number,"connection_protocol": string,"expires_at": string,"instance_id": string,"provisioning_deadline_at": string,"ready_at": string,"state": "provisioning"|"ready"|"cleanup_pending"|"stopped","stopped_at": string
            }[]
                           },
"list_my_assignment_submissions":
{ Args: { "p_assignment_key": string,"p_cursor_submission_id"?: string,"p_cursor_submitted_at"?: string,"p_limit"?: number,"p_offering_route_key": string }; Returns: {
              "assignment_id": string,"assignment_key": string,"assignment_version": string,"attempt_number": number,"automatic_points_awarded_denominator": string,"automatic_points_awarded_numerator": string,"completion_source": "bookmark"|"solve"|"review","current_completed": boolean,"current_points_awarded_denominator": string,"current_points_awarded_numerator": string,"generation_id": string,"review_completed": boolean,"review_credit_denominator": string,"review_credit_numerator": string,"review_event_id": number,"review_feedback": string,"review_points_awarded_denominator": string,"review_points_awarded_numerator": string,"reviewed_at": string,"reviewer_role": "owner"|"instructor"|"participant","scoring_mode": "automatic"|"manual","submission_id": string,"submitted_at": string,"subpart_key": string,"verdict": "correct"|"incorrect"|"invalid_format"|"verifier_error"|"submitted_for_review"
            }[]
                           },
"list_my_offering_access_requests":
{ Args: Record<PropertyKey, never>; Returns: {
              "decided_at": string,"external_access_state": "not_started"|"invitation_pending"|"sso_required"|"active"|"failed"|"revoked","offering_key": string,"reason": string,"request_id": string,"requested_at": string,"status": Database["public"]['Enums']["offering_access_request_status"],"track_key": string
            }[]
                           },
"list_my_offerings":
{ Args: Record<PropertyKey, never>; Returns: Json
                           },
"list_offering_access_requests":
{ Args: { "p_authorization_filter"?: string,"p_offering_route_key": string,"p_status"?: Database["public"]['Enums']["offering_access_request_status"] }; Returns: {
              "authorization_status": "preauthorized"|"not_preauthorized"|"unverified","decided_at": string,"display_name": string,"external_access_state": "not_started"|"invitation_pending"|"sso_required"|"active"|"failed"|"revoked","external_user_handle": string,"external_user_id": string,"offering_key": string,"reason": string,"request_id": string,"requested_at": string,"status": Database["public"]['Enums']["offering_access_request_status"],"verified_email": string
            }[]
                           },
"list_offering_assignment_scores":
{ Args: { "p_assignment_key"?: string,"p_cursor_event_id"?: number,"p_limit"?: number,"p_offering_route_key": string }; Returns: {
              "assignment_id": string,"assignment_key": string,"assignment_version": string,"attempt_number": number,"available_points_denominator": string,"available_points_numerator": string,"completed_at": string,"completion_source": "bookmark"|"solve"|"review","credit_denominator": string,"credit_numerator": string,"earned_points_denominator": string,"earned_points_numerator": string,"effective_deadline": string,"generation_id": string,"generation_locked": boolean,"participant_display_name": string,"profile_id": string,"required": boolean,"score_event_id": number,"subpart_key": string,"weight": number
            }[]
                           },
"list_offering_assignment_submissions":
{ Args: { "p_assignment_key"?: string,"p_cursor_submission_id"?: string,"p_cursor_submitted_at"?: string,"p_limit"?: number,"p_offering_route_key": string }; Returns: {
              "assignment_id": string,"assignment_key": string,"assignment_version": string,"attempt_number": number,"automatic_points_awarded_denominator": string,"automatic_points_awarded_numerator": string,"completion_source": "bookmark"|"solve"|"review","current_completed": boolean,"current_points_awarded_denominator": string,"current_points_awarded_numerator": string,"generation_id": string,"participant_display_name": string,"profile_id": string,"review_completed": boolean,"review_credit_denominator": string,"review_credit_numerator": string,"review_event_id": number,"review_points_awarded_denominator": string,"review_points_awarded_numerator": string,"reviewed_at": string,"scoring_mode": "automatic"|"manual","submission_id": string,"submitted_at": string,"subpart_key": string,"verdict": "correct"|"incorrect"|"invalid_format"|"verifier_error"|"submitted_for_review"
            }[]
                           },
"list_offering_roster":
{ Args: { "p_offering_route_key": string }; Returns: {
              "created_at": string,"display_name": string,"revoked_at": string,"role": "owner"|"instructor"|"participant","status": "active"|"suspended"|"revoked","suspended_at": string
            }[]
                           },
"receive_external_platform_webhook":
{ Args: { "p_action": unknown,"p_delivery_id": unknown,"p_event_name": unknown,"p_payload": Json,"p_provider_kind": unknown }; Returns: boolean
                           },
"reject_offering_access_requests":
{ Args: { "p_decision_reason"?: string,"p_offering_route_key": string,"p_request_ids"?: (string)[] }; Returns: number
                           },
"request_assignment_generation":
{ Args: { "p_assignment_id": string,"p_assignment_version": string,"p_idempotency_key": string }; Returns: {
              "assignment_id": string,"assignment_key": string,"assignment_version": string,"backend": "static"|"artifact"|"instance","generation_id": string,"ready_at": string,"requested_at": string,"slot": "current"|"pending","status": "pending"|"ready"|"failed"|"cancelled"|"superseded"
            }[]
                           },
"request_assignment_instance_restart":
{ Args: { "p_idempotency_key": string,"p_instance_id": string }; Returns: {
              "completed_at": string,"control_kind": "stop"|"restart","control_operation_id": string,"control_status": "queued"|"claimed"|"completed"|"cancelled","generation_id": string,"instance_id": string,"instance_state": "provisioning"|"ready"|"cleanup_pending"|"stopped","requested_at": string,"successor_generation_id": string,"successor_generation_status": "pending"|"ready"|"failed"|"cancelled"|"superseded"
            }[]
                           },
"request_assignment_instance_stop":
{ Args: { "p_idempotency_key": string,"p_instance_id": string }; Returns: {
              "completed_at": string,"control_kind": "stop"|"restart","control_operation_id": string,"control_status": "queued"|"claimed"|"completed"|"cancelled","generation_id": string,"instance_id": string,"instance_state": "provisioning"|"ready"|"cleanup_pending"|"stopped","requested_at": string,"successor_generation_id": string,"successor_generation_status": "pending"|"ready"|"failed"|"cancelled"|"superseded"
            }[]
                           },
"request_my_offering_repository":
{ Args: { "p_offering_route_key": string }; Returns: Json
                           },
"request_offering_access":
{ Args: { "p_offering_route_key": string,"p_reason"?: string }; Returns: Json
                           },
"review_assignment_submission":
{ Args: { "p_completed": boolean,"p_feedback": string,"p_idempotency_key": string,"p_offering_route_key": string,"p_points_awarded_denominator": number,"p_points_awarded_numerator": number,"p_submission_id": string }; Returns: {
              "assignment_id": string,"completed": boolean,"credit_denominator": string,"credit_numerator": string,"feedback": string,"points_awarded_denominator": string,"points_awarded_numerator": string,"profile_id": string,"reviewed_at": string,"reviewer_profile_id": string,"reviewer_role": "owner"|"instructor"|"participant","score_event_id": number,"submission_id": string,"subpart_key": string
            }[]
                           },
"rotate_my_challenge_ticket":
{ Args: { "p_expected_generation": number }; Returns: {
              "created_at": string,"generation": number,"rotated_at": string,"ticket": string
            }[]
                           },
"set_my_assignment_bookmark":
{ Args: { "p_assignment_key": string,"p_assignment_version": string,"p_completed": boolean,"p_offering_route_key": string,"p_subpart_key": string }; Returns: {
              "assignment_key": string,"assignment_version": string,"completed": boolean,"offering_key": string,"subpart_key": string,"updated_at": string
            }[]
                           },
"set_offering_enrollment_mode":
{ Args: { "p_enrollment_mode": Database["public"]['Enums']["offering_enrollment_mode"],"p_offering_route_key": string }; Returns: Database["public"]['Enums']["offering_enrollment_mode"]
                           },
"submit_assignment_answer":
{ Args: { "p_answer": string,"p_assignment_id": string,"p_idempotency_key": string,"p_subpart_key"?: string }; Returns: {
              "assignment_id": string,"attempt_number": number,"generation_id": string,"points_awarded_denominator": string,"points_awarded_numerator": string,"submission_id": string,"submitted_at": string,"subpart_key": string,"verdict": "correct"|"incorrect"|"invalid_format"|"verifier_error"|"submitted_for_review"
            }[]
                           },
"update_my_profile":
{ Args: { "p_display_name": string }; Returns: {
              "created_at": string,"display_name": string,"updated_at": string
            }[]
                           }
          }
          Enums: {
            "assignment_workspace_state": "not_started"|"building"|"waiting_for_capacity"|"provisioning"|"ready"|"stopping"|"stopped"|"failed","offering_access_request_status": "pending"|"approved"|"rejected"|"cancelled","offering_access_state": "requestable"|"enrollment_closed"|"pending"|"awaiting_external_access"|"active"|"suspended"|"revoked","offering_enrollment_mode": "approval_required"|"allowlist_auto"|"closed","offering_roster_identifier_kind": "email"|"external_user_id"|"student_identifier"
          }
          CompositeTypes: {
            [_ in never]: never
          }
        }
}

type DatabaseWithoutInternals = Omit<Database, '__InternalSupabase'>

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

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
  "public": {
          Enums: {
            "assignment_workspace_state": ["not_started", "building", "waiting_for_capacity", "provisioning", "ready", "stopping", "stopped", "failed"],"offering_access_request_status": ["pending", "approved", "rejected", "cancelled"],"offering_access_state": ["requestable", "enrollment_closed", "pending", "awaiting_external_access", "active", "suspended", "revoked"],"offering_enrollment_mode": ["approval_required", "allowlist_auto", "closed"],"offering_roster_identifier_kind": ["email", "external_user_id", "student_identifier"]
          }
        }
} as const
