export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type Database = {
  private: {
    Tables: {
      assignment_bookmarks: {
        Row: {
          assignment_definition_id: string
          assignment_id: string
          assignment_version_id: string
          completed: boolean
          course_definition_release_id: string
          course_id: string
          created_at: string
          profile_id: string
          subpart_id: string
          subpart_key: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          assignment_definition_id: string
          assignment_id: string
          assignment_version_id: string
          completed: boolean
          course_definition_release_id: string
          course_id: string
          created_at?: string
          profile_id: string
          subpart_id: string
          subpart_key: string
          updated_at?: string
        }
        Update: {
          assignment_definition_id?: string
          assignment_id?: string
          assignment_version_id?: string
          completed?: boolean
          course_definition_release_id?: string
          course_id?: string
          created_at?: string
          profile_id?: string
          subpart_id?: string
          subpart_key?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_bookmarks_assignment_fkey"
            columns: ["assignment_id", "course_id", "assignment_definition_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id", "course_id", "assignment_definition_id"]
          },
          {
            foreignKeyName: "assignment_bookmarks_membership_fkey"
            columns: ["course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
          {
            foreignKeyName: "assignment_bookmarks_release_mapping_fkey"
            columns: [
              "course_definition_release_id",
              "assignment_definition_id",
              "assignment_version_id",
            ]
            isOneToOne: false
            referencedRelation: "course_release_assignments"
            referencedColumns: [
              "course_definition_release_id",
              "assignment_definition_id",
              "assignment_version_id",
            ]
          },
          {
            foreignKeyName: "assignment_bookmarks_subpart_fkey"
            columns: ["subpart_id", "assignment_version_id", "subpart_key"]
            isOneToOne: false
            referencedRelation: "assignment_version_subparts"
            referencedColumns: ["id", "assignment_version_id", "subpart_key"]
          },
        ]
      }
      assignment_definitions: {
        Row: {
          assignment_key: string
          course_definition_key: string
          created_at: string
          id: string
        }
        ComputedFields: never
        Insert: {
          assignment_key: string
          course_definition_key: string
          created_at?: string
          id?: string
        }
        Update: {
          assignment_key?: string
          course_definition_key?: string
          created_at?: string
          id?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_definitions_external_group_fkey"
            columns: ["course_definition_key"]
            isOneToOne: false
            referencedRelation: "course_definition_external_groups"
            referencedColumns: ["course_definition_key"]
          },
        ]
      }
      assignment_generation_artifacts: {
        Row: {
          artifact_digest: string
          artifact_ref: string
          assignment_id: string
          committed_at: string
          course_id: string
          generation_id: string
          operation_id: string
          operation_kind: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          profile_id: string
        }
        ComputedFields: never
        Insert: {
          artifact_digest: string
          artifact_ref: string
          assignment_id: string
          committed_at?: string
          course_id: string
          generation_id: string
          operation_id: string
          operation_kind?: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          profile_id: string
        }
        Update: {
          artifact_digest?: string
          artifact_ref?: string
          assignment_id?: string
          committed_at?: string
          course_id?: string
          generation_id?: string
          operation_id?: string
          operation_kind?: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          profile_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_generation_artifacts_generation_fkey"
            columns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generations"
            referencedColumns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
          {
            foreignKeyName: "assignment_generation_artifacts_operation_fkey"
            columns: [
              "operation_id",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "operation_kind",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generation_operations"
            referencedColumns: [
              "operation_id",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "operation_kind",
            ]
          },
        ]
      }
      assignment_generation_operations: {
        Row: {
          assignment_id: string
          attempt_count: number
          cancelled_at: string | null
          claimed_at: string | null
          completed_at: string | null
          course_id: string
          failed_at: string | null
          generation_id: string
          lease_expires_at: string | null
          lease_token: string | null
          operation_id: string
          operation_kind: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          process_generation: string | null
          profile_id: string
          requested_at: string
          status: Database["private"]["Enums"]["assignment_generation_operation_status"]
          terminal_reason: string | null
          worker_host_id: string | null
        }
        ComputedFields: never
        Insert: {
          assignment_id: string
          attempt_count?: number
          cancelled_at?: string | null
          claimed_at?: string | null
          completed_at?: string | null
          course_id: string
          failed_at?: string | null
          generation_id: string
          lease_expires_at?: string | null
          lease_token?: string | null
          operation_id?: string
          operation_kind: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          process_generation?: string | null
          profile_id: string
          requested_at?: string
          status?: Database["private"]["Enums"]["assignment_generation_operation_status"]
          terminal_reason?: string | null
          worker_host_id?: string | null
        }
        Update: {
          assignment_id?: string
          attempt_count?: number
          cancelled_at?: string | null
          claimed_at?: string | null
          completed_at?: string | null
          course_id?: string
          failed_at?: string | null
          generation_id?: string
          lease_expires_at?: string | null
          lease_token?: string | null
          operation_id?: string
          operation_kind?: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          process_generation?: string | null
          profile_id?: string
          requested_at?: string
          status?: Database["private"]["Enums"]["assignment_generation_operation_status"]
          terminal_reason?: string | null
          worker_host_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "assignment_generation_operations_generation_fkey"
            columns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generations"
            referencedColumns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
          {
            foreignKeyName: "assignment_generation_operations_worker_host_id_fkey"
            columns: ["worker_host_id"]
            isOneToOne: false
            referencedRelation: "worker_hosts"
            referencedColumns: ["worker_host_id"]
          },
        ]
      }
      assignment_generation_outputs: {
        Row: {
          assignment_id: string
          course_id: string
          download_name: string | null
          generation_id: string
          instruction_data: Json | null
          media_type: string | null
          object_digest: string | null
          object_ref: string | null
          operation_id: string
          operation_kind: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          output_id: string
          output_key: string
          output_kind: Database["private"]["Enums"]["assignment_generation_output_kind"]
          profile_id: string
          size_bytes: number | null
        }
        ComputedFields: never
        Insert: {
          assignment_id: string
          course_id: string
          download_name?: string | null
          generation_id: string
          instruction_data?: Json | null
          media_type?: string | null
          object_digest?: string | null
          object_ref?: string | null
          operation_id: string
          operation_kind?: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          output_id?: string
          output_key: string
          output_kind: Database["private"]["Enums"]["assignment_generation_output_kind"]
          profile_id: string
          size_bytes?: number | null
        }
        Update: {
          assignment_id?: string
          course_id?: string
          download_name?: string | null
          generation_id?: string
          instruction_data?: Json | null
          media_type?: string | null
          object_digest?: string | null
          object_ref?: string | null
          operation_id?: string
          operation_kind?: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          output_id?: string
          output_key?: string
          output_kind?: Database["private"]["Enums"]["assignment_generation_output_kind"]
          profile_id?: string
          size_bytes?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "assignment_generation_outputs_operation_id_generation_id_p_fkey"
            columns: [
              "operation_id",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "operation_kind",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generation_operations"
            referencedColumns: [
              "operation_id",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "operation_kind",
            ]
          },
        ]
      }
      assignment_generations: {
        Row: {
          assignment_definition_id: string
          assignment_id: string
          assignment_version_id: string
          backend: Database["private"]["Enums"]["assignment_backend"]
          cancelled_at: string | null
          course_definition_release_id: string
          course_id: string
          created_at: string
          failed_at: string | null
          generation_id: string
          profile_id: string
          ready_at: string | null
          request_idempotency_key: string
          requested_at: string
          slot:
            Database["private"]["Enums"]["assignment_generation_slot"] | null
          status: Database["private"]["Enums"]["assignment_generation_status"]
          superseded_at: string | null
          terminal_reason: string | null
        }
        ComputedFields: never
        Insert: {
          assignment_definition_id: string
          assignment_id: string
          assignment_version_id: string
          backend: Database["private"]["Enums"]["assignment_backend"]
          cancelled_at?: string | null
          course_definition_release_id: string
          course_id: string
          created_at?: string
          failed_at?: string | null
          generation_id?: string
          profile_id: string
          ready_at?: string | null
          request_idempotency_key: string
          requested_at?: string
          slot?:
            Database["private"]["Enums"]["assignment_generation_slot"] | null
          status: Database["private"]["Enums"]["assignment_generation_status"]
          superseded_at?: string | null
          terminal_reason?: string | null
        }
        Update: {
          assignment_definition_id?: string
          assignment_id?: string
          assignment_version_id?: string
          backend?: Database["private"]["Enums"]["assignment_backend"]
          cancelled_at?: string | null
          course_definition_release_id?: string
          course_id?: string
          created_at?: string
          failed_at?: string | null
          generation_id?: string
          profile_id?: string
          ready_at?: string | null
          request_idempotency_key?: string
          requested_at?: string
          slot?:
            Database["private"]["Enums"]["assignment_generation_slot"] | null
          status?: Database["private"]["Enums"]["assignment_generation_status"]
          superseded_at?: string | null
          terminal_reason?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "assignment_generations_assignment_fkey"
            columns: ["assignment_id", "course_id", "assignment_definition_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id", "course_id", "assignment_definition_id"]
          },
          {
            foreignKeyName: "assignment_generations_membership_fkey"
            columns: ["course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
          {
            foreignKeyName: "assignment_generations_release_mapping_fkey"
            columns: [
              "course_definition_release_id",
              "assignment_definition_id",
              "assignment_version_id",
            ]
            isOneToOne: false
            referencedRelation: "course_release_assignments"
            referencedColumns: [
              "course_definition_release_id",
              "assignment_definition_id",
              "assignment_version_id",
            ]
          },
          {
            foreignKeyName: "assignment_generations_state_fkey"
            columns: ["profile_id", "assignment_id", "course_id"]
            isOneToOne: false
            referencedRelation: "assignment_learner_states"
            referencedColumns: ["profile_id", "assignment_id", "course_id"]
          },
          {
            foreignKeyName: "assignment_generations_version_fkey"
            columns: ["assignment_version_id", "assignment_definition_id"]
            isOneToOne: false
            referencedRelation: "assignment_versions"
            referencedColumns: ["id", "assignment_definition_id"]
          },
        ]
      }
      assignment_grading_events: {
        Row: {
          assignment_id: string
          assignment_version_id: string
          attempt_number: number
          course_id: string
          created_at: string
          credit_denominator: number
          credit_numerator: number
          event_kind: Database["private"]["Enums"]["assignment_grading_event_kind"]
          feedback: string | null
          generation_id: string
          grading_event_id: number
          idempotency_key: string | null
          points_awarded_denominator: number
          points_awarded_numerator: number
          profile_id: string
          reason: string | null
          review_completed: boolean | null
          reviewer_profile_id: string | null
          reviewer_role:
            Database["private"]["Enums"]["course_membership_role"] | null
          source_submission_id: string | null
          subpart_id: string
          subpart_key: string
        }
        ComputedFields: never
        Insert: {
          assignment_id: string
          assignment_version_id: string
          attempt_number: number
          course_id: string
          created_at?: string
          credit_denominator: number
          credit_numerator: number
          event_kind?: Database["private"]["Enums"]["assignment_grading_event_kind"]
          feedback?: string | null
          generation_id: string
          grading_event_id?: never
          idempotency_key?: string | null
          points_awarded_denominator: number
          points_awarded_numerator: number
          profile_id: string
          reason?: string | null
          review_completed?: boolean | null
          reviewer_profile_id?: string | null
          reviewer_role?:
            Database["private"]["Enums"]["course_membership_role"] | null
          source_submission_id?: string | null
          subpart_id: string
          subpart_key: string
        }
        Update: {
          assignment_id?: string
          assignment_version_id?: string
          attempt_number?: number
          course_id?: string
          created_at?: string
          credit_denominator?: number
          credit_numerator?: number
          event_kind?: Database["private"]["Enums"]["assignment_grading_event_kind"]
          feedback?: string | null
          generation_id?: string
          grading_event_id?: never
          idempotency_key?: string | null
          points_awarded_denominator?: number
          points_awarded_numerator?: number
          profile_id?: string
          reason?: string | null
          review_completed?: boolean | null
          reviewer_profile_id?: string | null
          reviewer_role?:
            Database["private"]["Enums"]["course_membership_role"] | null
          source_submission_id?: string | null
          subpart_id?: string
          subpart_key?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_grading_events_generation_fkey"
            columns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "assignment_version_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generations"
            referencedColumns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "assignment_version_id",
            ]
          },
          {
            foreignKeyName: "assignment_grading_events_membership_fkey"
            columns: ["course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
          {
            foreignKeyName: "assignment_grading_events_reviewer_membership_fkey"
            columns: ["course_id", "reviewer_profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
          {
            foreignKeyName: "assignment_grading_events_submission_fkey"
            columns: [
              "source_submission_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_submission_details"
            referencedColumns: [
              "submission_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
          {
            foreignKeyName: "assignment_grading_events_submission_fkey"
            columns: [
              "source_submission_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_submissions"
            referencedColumns: [
              "submission_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
          {
            foreignKeyName: "assignment_grading_events_subpart_fkey"
            columns: ["subpart_id", "assignment_version_id", "subpart_key"]
            isOneToOne: false
            referencedRelation: "assignment_version_subparts"
            referencedColumns: ["id", "assignment_version_id", "subpart_key"]
          },
        ]
      }
      assignment_group_deadline_events: {
        Row: {
          actor_profile_id: string
          assignment_group_id: string
          course_id: string
          created_at: string
          effective_deadline: string
          id: number
          idempotency_key: string
          new_deadline: string
          previous_deadline: string | null
          reason: string
          target_profile_id: string | null
        }
        ComputedFields: never
        Insert: {
          actor_profile_id: string
          assignment_group_id: string
          course_id: string
          created_at?: string
          effective_deadline: string
          id?: never
          idempotency_key: string
          new_deadline: string
          previous_deadline?: string | null
          reason: string
          target_profile_id?: string | null
        }
        Update: {
          actor_profile_id?: string
          assignment_group_id?: string
          course_id?: string
          created_at?: string
          effective_deadline?: string
          id?: never
          idempotency_key?: string
          new_deadline?: string
          previous_deadline?: string | null
          reason?: string
          target_profile_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "assignment_group_deadline_events_group_fkey"
            columns: ["assignment_group_id", "course_id"]
            isOneToOne: false
            referencedRelation: "assignment_groups"
            referencedColumns: ["id", "course_id"]
          },
          {
            foreignKeyName: "assignment_group_deadline_events_target_membership_fkey"
            columns: ["course_id", "target_profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
        ]
      }
      assignment_group_learner_extensions: {
        Row: {
          assignment_group_id: string
          course_id: string
          created_at: string
          extended_until: string
          profile_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          assignment_group_id: string
          course_id: string
          created_at?: string
          extended_until: string
          profile_id: string
          updated_at?: string
        }
        Update: {
          assignment_group_id?: string
          course_id?: string
          created_at?: string
          extended_until?: string
          profile_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_group_learner_extensions_group_fkey"
            columns: ["assignment_group_id", "course_id"]
            isOneToOne: false
            referencedRelation: "assignment_groups"
            referencedColumns: ["id", "course_id"]
          },
          {
            foreignKeyName: "assignment_group_learner_extensions_membership_fkey"
            columns: ["course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
        ]
      }
      assignment_groups: {
        Row: {
          course_id: string
          created_at: string
          group_key: string
          id: string
          submission_deadline: string | null
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          course_id: string
          created_at?: string
          group_key: string
          id?: string
          submission_deadline?: string | null
          updated_at?: string
        }
        Update: {
          course_id?: string
          created_at?: string
          group_key?: string
          id?: string
          submission_deadline?: string | null
          updated_at?: string
        }
        Relationships: []
      }
      assignment_ingress_accounting: {
        Row: {
          applied_revision: number
          assignment_id: string
          bucket_tokens: number
          bucket_updated_at: string
          last_violation_at: string | null
          profile_id: string
          restriction_started_at: string | null
          restriction_until: string | null
          strikes: number
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          applied_revision: number
          assignment_id: string
          bucket_tokens: number
          bucket_updated_at: string
          last_violation_at?: string | null
          profile_id: string
          restriction_started_at?: string | null
          restriction_until?: string | null
          strikes?: number
          updated_at?: string
        }
        Update: {
          applied_revision?: number
          assignment_id?: string
          bucket_tokens?: number
          bucket_updated_at?: string
          last_violation_at?: string | null
          profile_id?: string
          restriction_started_at?: string | null
          restriction_until?: string | null
          strikes?: number
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_ingress_accounting_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignment_ingress_accounting_policy_fkey"
            columns: ["assignment_id", "applied_revision"]
            isOneToOne: false
            referencedRelation: "assignment_ingress_policies"
            referencedColumns: ["assignment_id", "revision"]
          },
        ]
      }
      assignment_ingress_policies: {
        Row: {
          assignment_id: string
          bucket_capacity: number
          cooldown_initial_seconds: number
          cooldown_max_seconds: number
          cooldown_second_seconds: number
          enabled: boolean
          idle_timeout_seconds: number
          max_concurrent_sessions: number
          max_input_bytes: number
          max_output_bytes: number
          published_at: string
          refill_period_seconds: number
          refill_tokens: number
          revision: number
          rolling_hour_limit: number
          session_duration_seconds: number
          strike_decay_seconds: number
        }
        ComputedFields: never
        Insert: {
          assignment_id: string
          bucket_capacity: number
          cooldown_initial_seconds: number
          cooldown_max_seconds: number
          cooldown_second_seconds: number
          enabled: boolean
          idle_timeout_seconds: number
          max_concurrent_sessions: number
          max_input_bytes: number
          max_output_bytes: number
          published_at?: string
          refill_period_seconds: number
          refill_tokens: number
          revision: number
          rolling_hour_limit: number
          session_duration_seconds: number
          strike_decay_seconds: number
        }
        Update: {
          assignment_id?: string
          bucket_capacity?: number
          cooldown_initial_seconds?: number
          cooldown_max_seconds?: number
          cooldown_second_seconds?: number
          enabled?: boolean
          idle_timeout_seconds?: number
          max_concurrent_sessions?: number
          max_input_bytes?: number
          max_output_bytes?: number
          published_at?: string
          refill_period_seconds?: number
          refill_tokens?: number
          revision?: number
          rolling_hour_limit?: number
          session_duration_seconds?: number
          strike_decay_seconds?: number
        }
        Relationships: [
          {
            foreignKeyName: "assignment_ingress_policies_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id"]
          },
        ]
      }
      assignment_instance_capacity: {
        Row: {
          capacity_key: boolean
          global_resource_limit: number
          max_absolute_lifetime_seconds: number
          max_concurrent_provisioning: number
          max_lifetime_seconds: number
          provisioning_timeout_seconds: number
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          capacity_key?: boolean
          global_resource_limit?: number
          max_absolute_lifetime_seconds?: number
          max_concurrent_provisioning?: number
          max_lifetime_seconds?: number
          provisioning_timeout_seconds?: number
          updated_at?: string
        }
        Update: {
          capacity_key?: boolean
          global_resource_limit?: number
          max_absolute_lifetime_seconds?: number
          max_concurrent_provisioning?: number
          max_lifetime_seconds?: number
          provisioning_timeout_seconds?: number
          updated_at?: string
        }
        Relationships: []
      }
      assignment_instance_control_operations: {
        Row: {
          assignment_id: string
          attempt_count: number
          cancelled_at: string | null
          claimed_at: string | null
          completed_at: string | null
          control_kind: Database["private"]["Enums"]["assignment_instance_control_kind"]
          control_operation_id: string
          course_id: string
          generation_id: string
          instance_id: string
          instance_incarnation: string
          lease_expires_at: string | null
          lease_token: string | null
          process_generation: string | null
          profile_id: string
          request_idempotency_key: string
          requested_at: string
          status: Database["private"]["Enums"]["assignment_instance_control_status"]
          successor_generation_id: string | null
          terminal_reason: string | null
          updated_at: string
          worker_host_id: string | null
        }
        ComputedFields: never
        Insert: {
          assignment_id: string
          attempt_count?: number
          cancelled_at?: string | null
          claimed_at?: string | null
          completed_at?: string | null
          control_kind: Database["private"]["Enums"]["assignment_instance_control_kind"]
          control_operation_id?: string
          course_id: string
          generation_id: string
          instance_id: string
          instance_incarnation: string
          lease_expires_at?: string | null
          lease_token?: string | null
          process_generation?: string | null
          profile_id: string
          request_idempotency_key: string
          requested_at?: string
          status?: Database["private"]["Enums"]["assignment_instance_control_status"]
          successor_generation_id?: string | null
          terminal_reason?: string | null
          updated_at?: string
          worker_host_id?: string | null
        }
        Update: {
          assignment_id?: string
          attempt_count?: number
          cancelled_at?: string | null
          claimed_at?: string | null
          completed_at?: string | null
          control_kind?: Database["private"]["Enums"]["assignment_instance_control_kind"]
          control_operation_id?: string
          course_id?: string
          generation_id?: string
          instance_id?: string
          instance_incarnation?: string
          lease_expires_at?: string | null
          lease_token?: string | null
          process_generation?: string | null
          profile_id?: string
          request_idempotency_key?: string
          requested_at?: string
          status?: Database["private"]["Enums"]["assignment_instance_control_status"]
          successor_generation_id?: string | null
          terminal_reason?: string | null
          updated_at?: string
          worker_host_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "assignment_instance_control_instance_fkey"
            columns: [
              "instance_id",
              "instance_incarnation",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_instances"
            referencedColumns: [
              "instance_id",
              "instance_incarnation",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
          {
            foreignKeyName: "assignment_instance_control_operations_worker_host_id_fkey"
            columns: ["worker_host_id"]
            isOneToOne: false
            referencedRelation: "worker_hosts"
            referencedColumns: ["worker_host_id"]
          },
          {
            foreignKeyName: "assignment_instance_control_successor_generation_fkey"
            columns: ["successor_generation_id"]
            isOneToOne: false
            referencedRelation: "assignment_generations"
            referencedColumns: ["generation_id"]
          },
        ]
      }
      assignment_instances: {
        Row: {
          assignment_id: string
          authorized_at: string
          connection_host: string | null
          connection_port: number | null
          connection_protocol: string | null
          course_id: string
          created_at: string
          expires_at: string
          failure_reason: string | null
          generation_id: string
          instance_id: string
          instance_incarnation: string
          operation_id: string
          operation_kind: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          process_generation: string
          profile_id: string
          provider_instance_ref: string | null
          provision_lease_token: string
          provisioning_deadline_at: string
          ready_at: string | null
          resource_units: number
          state: Database["private"]["Enums"]["assignment_instance_state"]
          stopped_at: string | null
          updated_at: string
          worker_host_id: string
        }
        ComputedFields: never
        Insert: {
          assignment_id: string
          authorized_at?: string
          connection_host?: string | null
          connection_port?: number | null
          connection_protocol?: string | null
          course_id: string
          created_at?: string
          expires_at: string
          failure_reason?: string | null
          generation_id: string
          instance_id?: string
          instance_incarnation?: string
          operation_id: string
          operation_kind?: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          process_generation: string
          profile_id: string
          provider_instance_ref?: string | null
          provision_lease_token: string
          provisioning_deadline_at: string
          ready_at?: string | null
          resource_units?: number
          state: Database["private"]["Enums"]["assignment_instance_state"]
          stopped_at?: string | null
          updated_at?: string
          worker_host_id: string
        }
        Update: {
          assignment_id?: string
          authorized_at?: string
          connection_host?: string | null
          connection_port?: number | null
          connection_protocol?: string | null
          course_id?: string
          created_at?: string
          expires_at?: string
          failure_reason?: string | null
          generation_id?: string
          instance_id?: string
          instance_incarnation?: string
          operation_id?: string
          operation_kind?: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          process_generation?: string
          profile_id?: string
          provider_instance_ref?: string | null
          provision_lease_token?: string
          provisioning_deadline_at?: string
          ready_at?: string | null
          resource_units?: number
          state?: Database["private"]["Enums"]["assignment_instance_state"]
          stopped_at?: string | null
          updated_at?: string
          worker_host_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_instances_generation_fkey"
            columns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generations"
            referencedColumns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
          {
            foreignKeyName: "assignment_instances_operation_fkey"
            columns: [
              "operation_id",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "operation_kind",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generation_operations"
            referencedColumns: [
              "operation_id",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "operation_kind",
            ]
          },
          {
            foreignKeyName: "assignment_instances_worker_host_id_fkey"
            columns: ["worker_host_id"]
            isOneToOne: false
            referencedRelation: "worker_hosts"
            referencedColumns: ["worker_host_id"]
          },
        ]
      }
      assignment_learner_states: {
        Row: {
          assignment_id: string
          course_id: string
          created_at: string
          generation_locked_at: string | null
          profile_id: string
          started_at: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          assignment_id: string
          course_id: string
          created_at?: string
          generation_locked_at?: string | null
          profile_id: string
          started_at?: string
          updated_at?: string
        }
        Update: {
          assignment_id?: string
          course_id?: string
          created_at?: string
          generation_locked_at?: string | null
          profile_id?: string
          started_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_learner_states_assignment_fkey"
            columns: ["assignment_id", "course_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id", "course_id"]
          },
          {
            foreignKeyName: "assignment_learner_states_membership_fkey"
            columns: ["course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
        ]
      }
      assignment_request_limits: {
        Row: {
          profile_id: string
          recent_requests: string[]
          scope_key: string
        }
        ComputedFields: never
        Insert: {
          profile_id: string
          recent_requests?: string[]
          scope_key: string
        }
        Update: {
          profile_id?: string
          recent_requests?: string[]
          scope_key?: string
        }
        Relationships: []
      }
      assignment_submission_answers: {
        Row: {
          assignment_id: string
          course_id: string
          created_at: string
          normalized_answer: string | null
          profile_id: string
          submission_id: string
          submitted_answer: string
        }
        ComputedFields: never
        Insert: {
          assignment_id: string
          course_id: string
          created_at?: string
          normalized_answer?: string | null
          profile_id: string
          submission_id: string
          submitted_answer: string
        }
        Update: {
          assignment_id?: string
          course_id?: string
          created_at?: string
          normalized_answer?: string | null
          profile_id?: string
          submission_id?: string
          submitted_answer?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_submission_answers_submission_fkey"
            columns: [
              "submission_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_submission_details"
            referencedColumns: [
              "submission_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
          {
            foreignKeyName: "assignment_submission_answers_submission_fkey"
            columns: [
              "submission_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_submissions"
            referencedColumns: [
              "submission_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
        ]
      }
      assignment_submissions: {
        Row: {
          answer_retention_until: string
          assignment_id: string
          assignment_version_id: string
          attempt_number: number
          course_id: string
          credit_awarded_denominator: number
          credit_awarded_numerator: number
          fingerprint_pepper_key_id: string
          generation_id: string
          idempotency_key: string
          points_awarded_denominator: number
          points_awarded_numerator: number
          profile_id: string
          submission_fingerprint: string
          submission_id: string
          submitted_at: string
          subpart_id: string
          subpart_key: string
          verdict: Database["private"]["Enums"]["assignment_submission_verdict"]
          verifier_id: string | null
        }
        ComputedFields: never
        Insert: {
          answer_retention_until: string
          assignment_id: string
          assignment_version_id: string
          attempt_number: number
          course_id: string
          credit_awarded_denominator?: number
          credit_awarded_numerator?: number
          fingerprint_pepper_key_id: string
          generation_id: string
          idempotency_key: string
          points_awarded_denominator?: number
          points_awarded_numerator?: number
          profile_id: string
          submission_fingerprint: string
          submission_id?: string
          submitted_at?: string
          subpart_id: string
          subpart_key: string
          verdict: Database["private"]["Enums"]["assignment_submission_verdict"]
          verifier_id?: string | null
        }
        Update: {
          answer_retention_until?: string
          assignment_id?: string
          assignment_version_id?: string
          attempt_number?: number
          course_id?: string
          credit_awarded_denominator?: number
          credit_awarded_numerator?: number
          fingerprint_pepper_key_id?: string
          generation_id?: string
          idempotency_key?: string
          points_awarded_denominator?: number
          points_awarded_numerator?: number
          profile_id?: string
          submission_fingerprint?: string
          submission_id?: string
          submitted_at?: string
          subpart_id?: string
          subpart_key?: string
          verdict?: Database["private"]["Enums"]["assignment_submission_verdict"]
          verifier_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "assignment_submissions_fingerprint_pepper_fkey"
            columns: ["fingerprint_pepper_key_id"]
            isOneToOne: false
            referencedRelation: "assignment_verifier_peppers"
            referencedColumns: ["pepper_key_id"]
          },
          {
            foreignKeyName: "assignment_submissions_generation_fkey"
            columns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "assignment_version_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generations"
            referencedColumns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "assignment_version_id",
            ]
          },
          {
            foreignKeyName: "assignment_submissions_membership_fkey"
            columns: ["course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
          {
            foreignKeyName: "assignment_submissions_subpart_fkey"
            columns: ["subpart_id", "assignment_version_id", "subpart_key"]
            isOneToOne: false
            referencedRelation: "assignment_version_subparts"
            referencedColumns: ["id", "assignment_version_id", "subpart_key"]
          },
          {
            foreignKeyName: "assignment_submissions_verifier_fkey"
            columns: ["verifier_id", "subpart_id"]
            isOneToOne: false
            referencedRelation: "assignment_verifiers"
            referencedColumns: ["verifier_id", "subpart_id"]
          },
        ]
      }
      assignment_subpart_progress: {
        Row: {
          assignment_id: string
          assignment_version_id: string
          course_id: string
          created_at: string
          credit_denominator: number
          credit_numerator: number
          profile_id: string
          source: Database["private"]["Enums"]["assignment_progress_source"]
          source_generation_id: string
          source_grading_event_id: number
          subpart_id: string
          subpart_key: string
          updated_at: string
          verified_at: string
        }
        ComputedFields: never
        Insert: {
          assignment_id: string
          assignment_version_id: string
          course_id: string
          created_at?: string
          credit_denominator: number
          credit_numerator: number
          profile_id: string
          source?: Database["private"]["Enums"]["assignment_progress_source"]
          source_generation_id: string
          source_grading_event_id: number
          subpart_id: string
          subpart_key: string
          updated_at?: string
          verified_at?: string
        }
        Update: {
          assignment_id?: string
          assignment_version_id?: string
          course_id?: string
          created_at?: string
          credit_denominator?: number
          credit_numerator?: number
          profile_id?: string
          source?: Database["private"]["Enums"]["assignment_progress_source"]
          source_generation_id?: string
          source_grading_event_id?: number
          subpart_id?: string
          subpart_key?: string
          updated_at?: string
          verified_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_subpart_progress_generation_fkey"
            columns: [
              "source_generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "assignment_version_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generations"
            referencedColumns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "assignment_version_id",
            ]
          },
          {
            foreignKeyName: "assignment_subpart_progress_grading_event_fkey"
            columns: ["source_grading_event_id"]
            isOneToOne: false
            referencedRelation: "assignment_grading_events"
            referencedColumns: ["grading_event_id"]
          },
          {
            foreignKeyName: "assignment_subpart_progress_grading_event_fkey"
            columns: ["source_grading_event_id"]
            isOneToOne: false
            referencedRelation: "assignment_submission_details"
            referencedColumns: ["review_event_id"]
          },
          {
            foreignKeyName: "assignment_subpart_progress_membership_fkey"
            columns: ["course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
          {
            foreignKeyName: "assignment_subpart_progress_subpart_fkey"
            columns: ["subpart_id", "assignment_version_id", "subpart_key"]
            isOneToOne: false
            referencedRelation: "assignment_version_subparts"
            referencedColumns: ["id", "assignment_version_id", "subpart_key"]
          },
        ]
      }
      assignment_verifier_peppers: {
        Row: {
          algorithm: Database["private"]["Enums"]["assignment_verifier_algorithm"]
          created_at: string
          pepper_key_id: string
          retired_at: string | null
          status: Database["private"]["Enums"]["assignment_verifier_pepper_status"]
          vault_secret_id: string
        }
        ComputedFields: never
        Insert: {
          algorithm?: Database["private"]["Enums"]["assignment_verifier_algorithm"]
          created_at?: string
          pepper_key_id?: string
          retired_at?: string | null
          status?: Database["private"]["Enums"]["assignment_verifier_pepper_status"]
          vault_secret_id: string
        }
        Update: {
          algorithm?: Database["private"]["Enums"]["assignment_verifier_algorithm"]
          created_at?: string
          pepper_key_id?: string
          retired_at?: string | null
          status?: Database["private"]["Enums"]["assignment_verifier_pepper_status"]
          vault_secret_id?: string
        }
        Relationships: []
      }
      assignment_verifiers: {
        Row: {
          algorithm: Database["private"]["Enums"]["assignment_verifier_algorithm"]
          assignment_id: string | null
          assignment_version_id: string
          course_id: string | null
          created_at: string
          expected_digest: string
          generation_id: string | null
          pepper_key_id: string
          profile_id: string | null
          subpart_id: string
          subpart_key: string
          verifier_id: string
          verifier_kind: Database["private"]["Enums"]["assignment_verifier_kind"]
        }
        ComputedFields: never
        Insert: {
          algorithm: Database["private"]["Enums"]["assignment_verifier_algorithm"]
          assignment_id?: string | null
          assignment_version_id: string
          course_id?: string | null
          created_at?: string
          expected_digest: string
          generation_id?: string | null
          pepper_key_id: string
          profile_id?: string | null
          subpart_id: string
          subpart_key: string
          verifier_id?: string
          verifier_kind: Database["private"]["Enums"]["assignment_verifier_kind"]
        }
        Update: {
          algorithm?: Database["private"]["Enums"]["assignment_verifier_algorithm"]
          assignment_id?: string | null
          assignment_version_id?: string
          course_id?: string | null
          created_at?: string
          expected_digest?: string
          generation_id?: string | null
          pepper_key_id?: string
          profile_id?: string | null
          subpart_id?: string
          subpart_key?: string
          verifier_id?: string
          verifier_kind?: Database["private"]["Enums"]["assignment_verifier_kind"]
        }
        Relationships: [
          {
            foreignKeyName: "assignment_verifiers_generation_fkey"
            columns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "assignment_version_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generations"
            referencedColumns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
              "assignment_version_id",
            ]
          },
          {
            foreignKeyName: "assignment_verifiers_pepper_fkey"
            columns: ["pepper_key_id"]
            isOneToOne: false
            referencedRelation: "assignment_verifier_peppers"
            referencedColumns: ["pepper_key_id"]
          },
          {
            foreignKeyName: "assignment_verifiers_subpart_fkey"
            columns: ["subpart_id", "assignment_version_id", "subpart_key"]
            isOneToOne: false
            referencedRelation: "assignment_version_subparts"
            referencedColumns: ["id", "assignment_version_id", "subpart_key"]
          },
          {
            foreignKeyName: "assignment_verifiers_version_fkey"
            columns: ["assignment_version_id"]
            isOneToOne: false
            referencedRelation: "assignment_versions"
            referencedColumns: ["id"]
          },
        ]
      }
      assignment_version_subparts: {
        Row: {
          allow_generated_answer_reuse: boolean
          assignment_definition_id: string
          assignment_key: string
          assignment_version_id: string
          created_at: string
          grading_mode: Database["private"]["Enums"]["assignment_grading_mode"]
          id: string
          is_required: boolean
          max_answer_bytes: number | null
          normalizer:
            Database["private"]["Enums"]["assignment_normalizer"] | null
          subpart_key: string
          subpart_type: Database["private"]["Enums"]["assignment_subpart_type"]
          verifier_kind:
            Database["private"]["Enums"]["assignment_verifier_kind"] | null
          weight: number
        }
        ComputedFields: never
        Insert: {
          allow_generated_answer_reuse?: boolean
          assignment_definition_id: string
          assignment_key: string
          assignment_version_id: string
          created_at?: string
          grading_mode?: Database["private"]["Enums"]["assignment_grading_mode"]
          id?: string
          is_required?: boolean
          max_answer_bytes?: number | null
          normalizer?:
            Database["private"]["Enums"]["assignment_normalizer"] | null
          subpart_key: string
          subpart_type: Database["private"]["Enums"]["assignment_subpart_type"]
          verifier_kind?:
            Database["private"]["Enums"]["assignment_verifier_kind"] | null
          weight?: number
        }
        Update: {
          allow_generated_answer_reuse?: boolean
          assignment_definition_id?: string
          assignment_key?: string
          assignment_version_id?: string
          created_at?: string
          grading_mode?: Database["private"]["Enums"]["assignment_grading_mode"]
          id?: string
          is_required?: boolean
          max_answer_bytes?: number | null
          normalizer?:
            Database["private"]["Enums"]["assignment_normalizer"] | null
          subpart_key?: string
          subpart_type?: Database["private"]["Enums"]["assignment_subpart_type"]
          verifier_kind?:
            Database["private"]["Enums"]["assignment_verifier_kind"] | null
          weight?: number
        }
        Relationships: [
          {
            foreignKeyName: "assignment_version_subparts_version_fkey"
            columns: [
              "assignment_version_id",
              "assignment_definition_id",
              "assignment_key",
            ]
            isOneToOne: false
            referencedRelation: "assignment_versions"
            referencedColumns: [
              "id",
              "assignment_definition_id",
              "assignment_key",
            ]
          },
        ]
      }
      assignment_versions: {
        Row: {
          assignment_definition_id: string
          assignment_key: string
          assignment_version: string
          backend: Database["private"]["Enums"]["assignment_backend"]
          content_digest: string | null
          course_definition_key: string
          created_at: string
          id: string
          points_denominator: number
          points_numerator: number
          required_capabilities: unknown[]
          required_labels: NonNullable<Json>
        }
        ComputedFields: never
        Insert: {
          assignment_definition_id: string
          assignment_key: string
          assignment_version: string
          backend: Database["private"]["Enums"]["assignment_backend"]
          content_digest?: string | null
          course_definition_key: string
          created_at?: string
          id?: string
          points_denominator: number
          points_numerator: number
          required_capabilities?: unknown[]
          required_labels?: NonNullable<Json>
        }
        Update: {
          assignment_definition_id?: string
          assignment_key?: string
          assignment_version?: string
          backend?: Database["private"]["Enums"]["assignment_backend"]
          content_digest?: string | null
          course_definition_key?: string
          created_at?: string
          id?: string
          points_denominator?: number
          points_numerator?: number
          required_capabilities?: unknown[]
          required_labels?: NonNullable<Json>
        }
        Relationships: [
          {
            foreignKeyName: "assignment_versions_definition_fkey"
            columns: [
              "assignment_definition_id",
              "course_definition_key",
              "assignment_key",
            ]
            isOneToOne: false
            referencedRelation: "assignment_definitions"
            referencedColumns: ["id", "course_definition_key", "assignment_key"]
          },
        ]
      }
      assignments: {
        Row: {
          assignment_definition_id: string
          assignment_group_id: string
          assignment_key: string
          assignment_version_id: string
          availability: Database["private"]["Enums"]["assignment_availability"]
          course_definition_key: string
          course_definition_release_id: string
          course_id: string
          created_at: string
          id: string
          ingress_policy_revision: number | null
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          assignment_definition_id: string
          assignment_group_id: string
          assignment_key: string
          assignment_version_id: string
          availability?: Database["private"]["Enums"]["assignment_availability"]
          course_definition_key: string
          course_definition_release_id: string
          course_id: string
          created_at?: string
          id?: string
          ingress_policy_revision?: number | null
          updated_at?: string
        }
        Update: {
          assignment_definition_id?: string
          assignment_group_id?: string
          assignment_key?: string
          assignment_version_id?: string
          availability?: Database["private"]["Enums"]["assignment_availability"]
          course_definition_key?: string
          course_definition_release_id?: string
          course_id?: string
          created_at?: string
          id?: string
          ingress_policy_revision?: number | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignments_definition_fkey"
            columns: [
              "assignment_definition_id",
              "course_definition_key",
              "assignment_key",
            ]
            isOneToOne: false
            referencedRelation: "assignment_definitions"
            referencedColumns: ["id", "course_definition_key", "assignment_key"]
          },
          {
            foreignKeyName: "assignments_group_fkey"
            columns: ["assignment_group_id", "course_id"]
            isOneToOne: false
            referencedRelation: "assignment_groups"
            referencedColumns: ["id", "course_id"]
          },
          {
            foreignKeyName: "assignments_ingress_policy_fkey"
            columns: ["id", "ingress_policy_revision"]
            isOneToOne: false
            referencedRelation: "assignment_ingress_policies"
            referencedColumns: ["assignment_id", "revision"]
          },
          {
            foreignKeyName: "assignments_release_fkey"
            columns: ["course_definition_release_id", "course_definition_key"]
            isOneToOne: false
            referencedRelation: "course_definition_releases"
            referencedColumns: ["id", "course_definition_key"]
          },
          {
            foreignKeyName: "assignments_release_mapping_fkey"
            columns: [
              "course_definition_release_id",
              "course_definition_key",
              "assignment_definition_id",
              "assignment_version_id",
              "assignment_key",
            ]
            isOneToOne: false
            referencedRelation: "course_release_assignments"
            referencedColumns: [
              "course_definition_release_id",
              "course_definition_key",
              "assignment_definition_id",
              "assignment_version_id",
              "assignment_key",
            ]
          },
          {
            foreignKeyName: "assignments_version_fkey"
            columns: [
              "assignment_version_id",
              "assignment_definition_id",
              "assignment_key",
            ]
            isOneToOne: false
            referencedRelation: "assignment_versions"
            referencedColumns: [
              "id",
              "assignment_definition_id",
              "assignment_key",
            ]
          },
        ]
      }
      auth_user_links: {
        Row: {
          auth_user_id: string
          created_at: string
          profile_id: string
        }
        ComputedFields: never
        Insert: {
          auth_user_id: string
          created_at?: string
          profile_id: string
        }
        Update: {
          auth_user_id?: string
          created_at?: string
          profile_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "auth_user_links_auth_user_id_fkey"
            columns: ["auth_user_id"]
            isOneToOne: true
            referencedRelation: "auth_users"
            referencedColumns: ["id"]
          },
        ]
      }
      challenge_ingress_sessions: {
        Row: {
          activated_at: string | null
          admitted_at: string
          assignment_id: string
          close_reason: string | null
          closed_at: string | null
          course_id: string
          credential_generation: number
          endpoint_generation: string
          endpoint_id: string
          generation_id: string
          hard_deadline_at: string
          idle_timeout_seconds: number
          ingress_closed_at: string | null
          ingress_host_id: string
          ingress_input_bytes: number
          ingress_lease_expires_at: string
          ingress_output_bytes: number
          ingress_process_generation: string
          instance_id: string
          instance_incarnation: string
          max_input_bytes: number
          max_output_bytes: number
          outcome: string | null
          policy_revision: number
          profile_id: string
          service_name: string
          session_id: string
          state: Database["private"]["Enums"]["challenge_ingress_session_state"]
          updated_at: string
          worker_closed_at: string | null
          worker_host_id: string
          worker_input_bytes: number
          worker_lease_expires_at: string | null
          worker_output_bytes: number
          worker_process_generation: string | null
        }
        ComputedFields: never
        Insert: {
          activated_at?: string | null
          admitted_at: string
          assignment_id: string
          close_reason?: string | null
          closed_at?: string | null
          course_id: string
          credential_generation: number
          endpoint_generation: string
          endpoint_id: string
          generation_id: string
          hard_deadline_at: string
          idle_timeout_seconds: number
          ingress_closed_at?: string | null
          ingress_host_id: string
          ingress_input_bytes?: number
          ingress_lease_expires_at: string
          ingress_output_bytes?: number
          ingress_process_generation: string
          instance_id: string
          instance_incarnation: string
          max_input_bytes: number
          max_output_bytes: number
          outcome?: string | null
          policy_revision: number
          profile_id: string
          service_name?: string
          session_id: string
          state?: Database["private"]["Enums"]["challenge_ingress_session_state"]
          updated_at?: string
          worker_closed_at?: string | null
          worker_host_id: string
          worker_input_bytes?: number
          worker_lease_expires_at?: string | null
          worker_output_bytes?: number
          worker_process_generation?: string | null
        }
        Update: {
          activated_at?: string | null
          admitted_at?: string
          assignment_id?: string
          close_reason?: string | null
          closed_at?: string | null
          course_id?: string
          credential_generation?: number
          endpoint_generation?: string
          endpoint_id?: string
          generation_id?: string
          hard_deadline_at?: string
          idle_timeout_seconds?: number
          ingress_closed_at?: string | null
          ingress_host_id?: string
          ingress_input_bytes?: number
          ingress_lease_expires_at?: string
          ingress_output_bytes?: number
          ingress_process_generation?: string
          instance_id?: string
          instance_incarnation?: string
          max_input_bytes?: number
          max_output_bytes?: number
          outcome?: string | null
          policy_revision?: number
          profile_id?: string
          service_name?: string
          session_id?: string
          state?: Database["private"]["Enums"]["challenge_ingress_session_state"]
          updated_at?: string
          worker_closed_at?: string | null
          worker_host_id?: string
          worker_input_bytes?: number
          worker_lease_expires_at?: string | null
          worker_output_bytes?: number
          worker_process_generation?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "challenge_ingress_sessions_assignment_fkey"
            columns: ["assignment_id", "course_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id", "course_id"]
          },
          {
            foreignKeyName: "challenge_ingress_sessions_endpoint_fkey"
            columns: ["worker_host_id", "endpoint_generation"]
            isOneToOne: false
            referencedRelation: "worker_ingress_endpoints"
            referencedColumns: ["worker_host_id", "endpoint_generation"]
          },
          {
            foreignKeyName: "challenge_ingress_sessions_endpoint_id_fkey"
            columns: ["endpoint_id"]
            isOneToOne: false
            referencedRelation: "worker_ingress_endpoints"
            referencedColumns: ["endpoint_id"]
          },
          {
            foreignKeyName: "challenge_ingress_sessions_ingress_host_id_fkey"
            columns: ["ingress_host_id"]
            isOneToOne: false
            referencedRelation: "ingress_hosts"
            referencedColumns: ["ingress_host_id"]
          },
          {
            foreignKeyName: "challenge_ingress_sessions_instance_fkey"
            columns: [
              "instance_id",
              "instance_incarnation",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_instances"
            referencedColumns: [
              "instance_id",
              "instance_incarnation",
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
          {
            foreignKeyName: "challenge_ingress_sessions_policy_fkey"
            columns: ["assignment_id", "policy_revision"]
            isOneToOne: false
            referencedRelation: "assignment_ingress_policies"
            referencedColumns: ["assignment_id", "revision"]
          },
          {
            foreignKeyName: "challenge_ingress_sessions_worker_host_id_fkey"
            columns: ["worker_host_id"]
            isOneToOne: false
            referencedRelation: "worker_hosts"
            referencedColumns: ["worker_host_id"]
          },
        ]
      }
      course_access_requests: {
        Row: {
          course_id: string
          decided_at: string | null
          decided_by: string | null
          decision_reason: string | null
          decision_source: Database["private"]["Enums"]["course_access_decision_source"]
          id: string
          reason: string | null
          requested_at: string
          requested_role: Database["private"]["Enums"]["course_membership_role"]
          requester_profile_id: string
          status: "pending" | "approved" | "rejected" | "cancelled"
        }
        ComputedFields: never
        Insert: {
          course_id: string
          decided_at?: string | null
          decided_by?: string | null
          decision_reason?: string | null
          decision_source?: Database["private"]["Enums"]["course_access_decision_source"]
          id?: string
          reason?: string | null
          requested_at?: string
          requested_role?: Database["private"]["Enums"]["course_membership_role"]
          requester_profile_id: string
          status?: "pending" | "approved" | "rejected" | "cancelled"
        }
        Update: {
          course_id?: string
          decided_at?: string | null
          decided_by?: string | null
          decision_reason?: string | null
          decision_source?: Database["private"]["Enums"]["course_access_decision_source"]
          id?: string
          reason?: string | null
          requested_at?: string
          requested_role?: Database["private"]["Enums"]["course_membership_role"]
          requester_profile_id?: string
          status?: "pending" | "approved" | "rejected" | "cancelled"
        }
        Relationships: []
      }
      course_announcements: {
        Row: {
          announcement_key: string
          course_id: string
          created_at: string
          id: string
          published_at: string
          title: string
        }
        ComputedFields: never
        Insert: {
          announcement_key: string
          course_id: string
          created_at?: string
          id?: string
          published_at?: string
          title: string
        }
        Update: {
          announcement_key?: string
          course_id?: string
          created_at?: string
          id?: string
          published_at?: string
          title?: string
        }
        Relationships: []
      }
      course_definition_external_email_domains: {
        Row: {
          course_definition_key: string
          domain_suffix: string
        }
        ComputedFields: never
        Insert: {
          course_definition_key: string
          domain_suffix: string
        }
        Update: {
          course_definition_key?: string
          domain_suffix?: string
        }
        Relationships: [
          {
            foreignKeyName: "course_definition_external_email_dom_course_definition_key_fkey"
            columns: ["course_definition_key"]
            isOneToOne: false
            referencedRelation: "course_definition_external_groups"
            referencedColumns: ["course_definition_key"]
          },
        ]
      }
      course_definition_external_groups: {
        Row: {
          course_definition_key: string
          created_at: string
          email_domain_enforced: boolean
          external_group_handle: string
          external_group_id: string
          invitation_retention_days: number
          provider_issuer: string
          provider_kind: string
          repository_template_name: string
          repository_template_owner: string
        }
        ComputedFields: never
        Insert: {
          course_definition_key: string
          created_at?: string
          email_domain_enforced?: boolean
          external_group_handle: string
          external_group_id: string
          invitation_retention_days?: number
          provider_issuer: string
          provider_kind: string
          repository_template_name: string
          repository_template_owner: string
        }
        Update: {
          course_definition_key?: string
          created_at?: string
          email_domain_enforced?: boolean
          external_group_handle?: string
          external_group_id?: string
          invitation_retention_days?: number
          provider_issuer?: string
          provider_kind?: string
          repository_template_name?: string
          repository_template_owner?: string
        }
        Relationships: []
      }
      course_definition_releases: {
        Row: {
          artifact_ref: string
          course_definition_key: string
          course_release_digest: string
          created_at: string
          id: string
          source_commit_sha: string
        }
        ComputedFields: never
        Insert: {
          artifact_ref: string
          course_definition_key: string
          course_release_digest: string
          created_at?: string
          id?: string
          source_commit_sha: string
        }
        Update: {
          artifact_ref?: string
          course_definition_key?: string
          course_release_digest?: string
          created_at?: string
          id?: string
          source_commit_sha?: string
        }
        Relationships: [
          {
            foreignKeyName: "course_definition_releases_external_group_fkey"
            columns: ["course_definition_key"]
            isOneToOne: false
            referencedRelation: "course_definition_external_groups"
            referencedColumns: ["course_definition_key"]
          },
        ]
      }
      course_membership_events: {
        Row: {
          actor_profile_id: string | null
          course_id: string
          created_at: string
          event_kind:
            Database["private"]["Enums"]["course_membership_event_kind"] | null
          id: number
          new_role: Database["private"]["Enums"]["course_membership_role"]
          new_status: Database["private"]["Enums"]["course_membership_status"]
          previous_role:
            Database["private"]["Enums"]["course_membership_role"] | null
          previous_status:
            Database["private"]["Enums"]["course_membership_status"] | null
          profile_id: string
          reason: string
        }
        ComputedFields: never
        Insert: {
          actor_profile_id?: string | null
          course_id: string
          created_at?: string
          event_kind?: never
          id?: never
          new_role: Database["private"]["Enums"]["course_membership_role"]
          new_status: Database["private"]["Enums"]["course_membership_status"]
          previous_role?:
            Database["private"]["Enums"]["course_membership_role"] | null
          previous_status?:
            Database["private"]["Enums"]["course_membership_status"] | null
          profile_id: string
          reason: string
        }
        Update: {
          actor_profile_id?: string | null
          course_id?: string
          created_at?: string
          event_kind?: never
          id?: never
          new_role?: Database["private"]["Enums"]["course_membership_role"]
          new_status?: Database["private"]["Enums"]["course_membership_status"]
          previous_role?:
            Database["private"]["Enums"]["course_membership_role"] | null
          previous_status?:
            Database["private"]["Enums"]["course_membership_status"] | null
          profile_id?: string
          reason?: string
        }
        Relationships: []
      }
      course_release_assignments: {
        Row: {
          assignment_definition_id: string
          assignment_key: string
          assignment_version_id: string
          course_definition_key: string
          course_definition_release_id: string
          created_at: string
        }
        ComputedFields: never
        Insert: {
          assignment_definition_id: string
          assignment_key: string
          assignment_version_id: string
          course_definition_key: string
          course_definition_release_id: string
          created_at?: string
        }
        Update: {
          assignment_definition_id?: string
          assignment_key?: string
          assignment_version_id?: string
          course_definition_key?: string
          course_definition_release_id?: string
          created_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "course_release_assignments_definition_fkey"
            columns: [
              "assignment_definition_id",
              "course_definition_key",
              "assignment_key",
            ]
            isOneToOne: false
            referencedRelation: "assignment_definitions"
            referencedColumns: ["id", "course_definition_key", "assignment_key"]
          },
          {
            foreignKeyName: "course_release_assignments_release_fkey"
            columns: ["course_definition_release_id", "course_definition_key"]
            isOneToOne: false
            referencedRelation: "course_definition_releases"
            referencedColumns: ["id", "course_definition_key"]
          },
          {
            foreignKeyName: "course_release_assignments_version_fkey"
            columns: [
              "assignment_version_id",
              "assignment_definition_id",
              "assignment_key",
            ]
            isOneToOne: false
            referencedRelation: "assignment_versions"
            referencedColumns: [
              "id",
              "assignment_definition_id",
              "assignment_key",
            ]
          },
        ]
      }
      course_repository_provisioning: {
        Row: {
          access_request_id: string
          attempt_count: number
          course_definition_key: string
          course_id: string
          created_at: string
          external_group_handle: string
          external_group_id: string
          external_repository_id: string | null
          external_repository_url: string | null
          last_error: string | null
          lease_token: string | null
          profile_id: string
          repository_name: string | null
          repository_template_name: string
          repository_template_owner: string
          state: Database["private"]["Enums"]["repository_provisioning_state"]
          updated_at: string
          work_message_id: number | null
          work_receipt: number | null
        }
        ComputedFields: never
        Insert: {
          access_request_id: string
          attempt_count?: number
          course_definition_key: string
          course_id: string
          created_at?: string
          external_group_handle: string
          external_group_id: string
          external_repository_id?: string | null
          external_repository_url?: string | null
          last_error?: string | null
          lease_token?: string | null
          profile_id: string
          repository_name?: string | null
          repository_template_name: string
          repository_template_owner: string
          state?: Database["private"]["Enums"]["repository_provisioning_state"]
          updated_at?: string
          work_message_id?: number | null
          work_receipt?: number | null
        }
        Update: {
          access_request_id?: string
          attempt_count?: number
          course_definition_key?: string
          course_id?: string
          created_at?: string
          external_group_handle?: string
          external_group_id?: string
          external_repository_id?: string | null
          external_repository_url?: string | null
          last_error?: string | null
          lease_token?: string | null
          profile_id?: string
          repository_name?: string | null
          repository_template_name?: string
          repository_template_owner?: string
          state?: Database["private"]["Enums"]["repository_provisioning_state"]
          updated_at?: string
          work_message_id?: number | null
          work_receipt?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "course_repository_provisioning_access_request_fkey"
            columns: ["access_request_id", "course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "course_access_requests"
            referencedColumns: ["id", "course_id", "requester_profile_id"]
          },
          {
            foreignKeyName: "course_repository_provisioning_repository_target_fkey"
            columns: [
              "course_definition_key",
              "external_group_id",
              "external_group_handle",
            ]
            isOneToOne: false
            referencedRelation: "course_definition_external_groups"
            referencedColumns: [
              "course_definition_key",
              "external_group_id",
              "external_group_handle",
            ]
          },
        ]
      }
      course_roster_allowlist: {
        Row: {
          course_id: string
          id: string
          identifier_issuer: string
          identifier_kind: Database["private"]["Enums"]["profile_identifier_kind"]
          identifier_scheme_version: number
          imported_at: string
          imported_by: string | null
          normalized_identifier_value: string
          revoked_at: string | null
          role: Database["private"]["Enums"]["course_membership_role"]
          source: string
          status: Database["private"]["Enums"]["course_roster_allowlist_status"]
        }
        ComputedFields: never
        Insert: {
          course_id: string
          id?: string
          identifier_issuer: string
          identifier_kind: Database["private"]["Enums"]["profile_identifier_kind"]
          identifier_scheme_version: number
          imported_at?: string
          imported_by?: string | null
          normalized_identifier_value: string
          revoked_at?: string | null
          role?: Database["private"]["Enums"]["course_membership_role"]
          source: string
          status?: Database["private"]["Enums"]["course_roster_allowlist_status"]
        }
        Update: {
          course_id?: string
          id?: string
          identifier_issuer?: string
          identifier_kind?: Database["private"]["Enums"]["profile_identifier_kind"]
          identifier_scheme_version?: number
          imported_at?: string
          imported_by?: string | null
          normalized_identifier_value?: string
          revoked_at?: string | null
          role?: Database["private"]["Enums"]["course_membership_role"]
          source?: string
          status?: Database["private"]["Enums"]["course_roster_allowlist_status"]
        }
        Relationships: []
      }
      external_course_access: {
        Row: {
          accepted_at: string | null
          access_request_id: string
          consecutive_membership_absences: number
          course_id: string
          external_group_handle: string | null
          external_group_id: string | null
          external_invitation_id: string | null
          external_user_handle: string | null
          external_user_id: string | null
          failure_code: string | null
          invitation_method: Database["private"]["Enums"]["external_invitation_method"]
          invitation_target: string | null
          invited_at: string | null
          last_checked_at: string | null
          profile_id: string
          state: Database["private"]["Enums"]["external_course_access_state"]
          work_message_id: number | null
        }
        ComputedFields: never
        Insert: {
          accepted_at?: string | null
          access_request_id: string
          consecutive_membership_absences?: number
          course_id: string
          external_group_handle?: string | null
          external_group_id?: string | null
          external_invitation_id?: string | null
          external_user_handle?: string | null
          external_user_id?: string | null
          failure_code?: string | null
          invitation_method?: Database["private"]["Enums"]["external_invitation_method"]
          invitation_target?: string | null
          invited_at?: string | null
          last_checked_at?: string | null
          profile_id: string
          state?: Database["private"]["Enums"]["external_course_access_state"]
          work_message_id?: number | null
        }
        Update: {
          accepted_at?: string | null
          access_request_id?: string
          consecutive_membership_absences?: number
          course_id?: string
          external_group_handle?: string | null
          external_group_id?: string | null
          external_invitation_id?: string | null
          external_user_handle?: string | null
          external_user_id?: string | null
          failure_code?: string | null
          invitation_method?: Database["private"]["Enums"]["external_invitation_method"]
          invitation_target?: string | null
          invited_at?: string | null
          last_checked_at?: string | null
          profile_id?: string
          state?: Database["private"]["Enums"]["external_course_access_state"]
          work_message_id?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "external_course_access_request_course_profile_fk"
            columns: ["access_request_id", "course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "course_access_requests"
            referencedColumns: ["id", "course_id", "requester_profile_id"]
          },
        ]
      }
      external_platform_webhook_events: {
        Row: {
          action: string | null
          attempt_count: number
          created_at: string
          delivery_id: string
          event_name: string
          last_error: string | null
          lease_token: string | null
          payload: NonNullable<Json>
          processed_at: string | null
          provider_kind: string
          state: Database["private"]["Enums"]["external_platform_webhook_state"]
          updated_at: string
          work_message_id: number | null
          work_receipt: number | null
        }
        ComputedFields: never
        Insert: {
          action?: string | null
          attempt_count?: number
          created_at?: string
          delivery_id: string
          event_name: string
          last_error?: string | null
          lease_token?: string | null
          payload: NonNullable<Json>
          processed_at?: string | null
          provider_kind: string
          state?: Database["private"]["Enums"]["external_platform_webhook_state"]
          updated_at?: string
          work_message_id?: number | null
          work_receipt?: number | null
        }
        Update: {
          action?: string | null
          attempt_count?: number
          created_at?: string
          delivery_id?: string
          event_name?: string
          last_error?: string | null
          lease_token?: string | null
          payload?: NonNullable<Json>
          processed_at?: string | null
          provider_kind?: string
          state?: Database["private"]["Enums"]["external_platform_webhook_state"]
          updated_at?: string
          work_message_id?: number | null
          work_receipt?: number | null
        }
        Relationships: []
      }
      ingress_allowed_worker_endpoints: {
        Row: {
          created_at: string
          endpoint_id: string
          ingress_host_id: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          endpoint_id: string
          ingress_host_id: string
        }
        Update: {
          created_at?: string
          endpoint_id?: string
          ingress_host_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "ingress_allowed_worker_endpoints_endpoint_id_fkey"
            columns: ["endpoint_id"]
            isOneToOne: false
            referencedRelation: "worker_ingress_endpoints"
            referencedColumns: ["endpoint_id"]
          },
          {
            foreignKeyName: "ingress_allowed_worker_endpoints_ingress_host_id_fkey"
            columns: ["ingress_host_id"]
            isOneToOne: false
            referencedRelation: "ingress_hosts"
            referencedColumns: ["ingress_host_id"]
          },
        ]
      }
      ingress_hosts: {
        Row: {
          created_at: string
          current_process_generation: string | null
          database_login_role: unknown
          expected_peer_uid: number
          host_label: string
          ingress_host_id: string
          last_seen_at: string | null
          status: Database["private"]["Enums"]["ingress_host_status"]
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          current_process_generation?: string | null
          database_login_role: unknown
          expected_peer_uid: number
          host_label: string
          ingress_host_id: string
          last_seen_at?: string | null
          status?: Database["private"]["Enums"]["ingress_host_status"]
          updated_at?: string
        }
        Update: {
          created_at?: string
          current_process_generation?: string | null
          database_login_role?: unknown
          expected_peer_uid?: number
          host_label?: string
          ingress_host_id?: string
          last_seen_at?: string | null
          status?: Database["private"]["Enums"]["ingress_host_status"]
          updated_at?: string
        }
        Relationships: []
      }
      learner_activity_events: {
        Row: {
          assignment_id: string | null
          course_id: string
          course_membership_event_id: number | null
          created_at: string
          event_id: number
          event_kind: Database["private"]["Enums"]["learner_activity_kind"]
          generation_id: string | null
          occurred_at: string
          profile_id: string
          repository_profile_id: string | null
        }
        ComputedFields: never
        Insert: {
          assignment_id?: string | null
          course_id: string
          course_membership_event_id?: number | null
          created_at?: string
          event_id?: never
          event_kind: Database["private"]["Enums"]["learner_activity_kind"]
          generation_id?: string | null
          occurred_at: string
          profile_id: string
          repository_profile_id?: string | null
        }
        Update: {
          assignment_id?: string | null
          course_id?: string
          course_membership_event_id?: number | null
          created_at?: string
          event_id?: never
          event_kind?: Database["private"]["Enums"]["learner_activity_kind"]
          generation_id?: string | null
          occurred_at?: string
          profile_id?: string
          repository_profile_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "learner_activity_events_assignment_fkey"
            columns: ["assignment_id", "course_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id", "course_id"]
          },
          {
            foreignKeyName: "learner_activity_events_course_membership_event_fkey"
            columns: ["course_membership_event_id", "profile_id", "course_id"]
            isOneToOne: false
            referencedRelation: "course_membership_events"
            referencedColumns: ["id", "profile_id", "course_id"]
          },
          {
            foreignKeyName: "learner_activity_events_generation_fkey"
            columns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
            isOneToOne: false
            referencedRelation: "assignment_generations"
            referencedColumns: [
              "generation_id",
              "profile_id",
              "assignment_id",
              "course_id",
            ]
          },
          {
            foreignKeyName: "learner_activity_events_repository_fkey"
            columns: ["course_id", "repository_profile_id"]
            isOneToOne: false
            referencedRelation: "course_repository_provisioning"
            referencedColumns: ["course_id", "profile_id"]
          },
        ]
      }
      learner_activity_inbox_states: {
        Row: {
          cleared_through_event_id: number
          created_at: string
          profile_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          cleared_through_event_id: number
          created_at?: string
          profile_id: string
          updated_at?: string
        }
        Update: {
          cleared_through_event_id?: number
          created_at?: string
          profile_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "learner_activity_inbox_states_cursor_fkey"
            columns: ["profile_id", "cleared_through_event_id"]
            isOneToOne: false
            referencedRelation: "learner_activity_events"
            referencedColumns: ["profile_id", "event_id"]
          },
        ]
      }
      learner_challenge_credentials: {
        Row: {
          created_at: string
          generation: number
          profile_id: string
          revoked_at: string | null
          rotated_at: string | null
          token: string
          token_digest: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          generation?: number
          profile_id: string
          revoked_at?: string | null
          rotated_at?: string | null
          token: string
          token_digest: string
          updated_at?: string
        }
        Update: {
          created_at?: string
          generation?: number
          profile_id?: string
          revoked_at?: string | null
          rotated_at?: string | null
          token?: string
          token_digest?: string
          updated_at?: string
        }
        Relationships: []
      }
      profile_identifiers: {
        Row: {
          created_at: string
          id: string
          issuer: string
          kind: Database["private"]["Enums"]["profile_identifier_kind"]
          last_verified_at: string
          normalized_value: string
          profile_id: string
          provider_identity_id: string | null
          revoked_at: string | null
          scheme_version: number
          source_auth_user_id: string | null
          updated_at: string
          verified_at: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          id?: string
          issuer: string
          kind: Database["private"]["Enums"]["profile_identifier_kind"]
          last_verified_at: string
          normalized_value: string
          profile_id: string
          provider_identity_id?: string | null
          revoked_at?: string | null
          scheme_version: number
          source_auth_user_id?: string | null
          updated_at?: string
          verified_at: string
        }
        Update: {
          created_at?: string
          id?: string
          issuer?: string
          kind?: Database["private"]["Enums"]["profile_identifier_kind"]
          last_verified_at?: string
          normalized_value?: string
          profile_id?: string
          provider_identity_id?: string | null
          revoked_at?: string | null
          scheme_version?: number
          source_auth_user_id?: string | null
          updated_at?: string
          verified_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "profile_identifiers_source_auth_user_id_fkey"
            columns: ["source_auth_user_id"]
            isOneToOne: false
            referencedRelation: "auth_users"
            referencedColumns: ["id"]
          },
        ]
      }
      worker_assignment_support: {
        Row: {
          assignment_backend: Database["private"]["Enums"]["assignment_backend"]
          assignment_version_range: string
          capabilities: unknown[]
          created_at: string
          labels: NonNullable<Json>
          worker_host_id: string
        }
        ComputedFields: never
        Insert: {
          assignment_backend: Database["private"]["Enums"]["assignment_backend"]
          assignment_version_range: string
          capabilities?: unknown[]
          created_at?: string
          labels?: NonNullable<Json>
          worker_host_id: string
        }
        Update: {
          assignment_backend?: Database["private"]["Enums"]["assignment_backend"]
          assignment_version_range?: string
          capabilities?: unknown[]
          created_at?: string
          labels?: NonNullable<Json>
          worker_host_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "worker_assignment_support_worker_host_id_fkey"
            columns: ["worker_host_id"]
            isOneToOne: false
            referencedRelation: "worker_hosts"
            referencedColumns: ["worker_host_id"]
          },
        ]
      }
      worker_hosts: {
        Row: {
          course_id: string | null
          created_at: string
          current_process_generation: string | null
          database_login_role: unknown
          host_label: string
          last_seen_at: string | null
          status: Database["private"]["Enums"]["worker_host_status"]
          updated_at: string
          worker_host_id: string
          worker_kind: Database["private"]["Enums"]["worker_kind"]
        }
        ComputedFields: never
        Insert: {
          course_id?: string | null
          created_at?: string
          current_process_generation?: string | null
          database_login_role: unknown
          host_label: string
          last_seen_at?: string | null
          status?: Database["private"]["Enums"]["worker_host_status"]
          updated_at?: string
          worker_host_id: string
          worker_kind: Database["private"]["Enums"]["worker_kind"]
        }
        Update: {
          course_id?: string | null
          created_at?: string
          current_process_generation?: string | null
          database_login_role?: unknown
          host_label?: string
          last_seen_at?: string | null
          status?: Database["private"]["Enums"]["worker_host_status"]
          updated_at?: string
          worker_host_id?: string
          worker_kind?: Database["private"]["Enums"]["worker_kind"]
        }
        Relationships: []
      }
      worker_ingress_endpoints: {
        Row: {
          created_at: string
          enabled: boolean
          endpoint_generation: string
          endpoint_id: string
          expected_peer_uid: number | null
          remote_host: string | null
          remote_peer_identity: string | null
          remote_port: number | null
          transport: Database["private"]["Enums"]["ingress_transport_kind"]
          unix_socket_path: string | null
          updated_at: string
          worker_host_id: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          enabled?: boolean
          endpoint_generation: string
          endpoint_id: string
          expected_peer_uid?: number | null
          remote_host?: string | null
          remote_peer_identity?: string | null
          remote_port?: number | null
          transport: Database["private"]["Enums"]["ingress_transport_kind"]
          unix_socket_path?: string | null
          updated_at?: string
          worker_host_id: string
        }
        Update: {
          created_at?: string
          enabled?: boolean
          endpoint_generation?: string
          endpoint_id?: string
          expected_peer_uid?: number | null
          remote_host?: string | null
          remote_peer_identity?: string | null
          remote_port?: number | null
          transport?: Database["private"]["Enums"]["ingress_transport_kind"]
          unix_socket_path?: string | null
          updated_at?: string
          worker_host_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "worker_ingress_endpoints_worker_host_id_fkey"
            columns: ["worker_host_id"]
            isOneToOne: false
            referencedRelation: "worker_hosts"
            referencedColumns: ["worker_host_id"]
          },
        ]
      }
    }
    Views: {
      active_learners: {
        Row: {
          course_id: string
          created_from_access_request_id: string | null
          profile_id: string
        }
        ComputedFields: never
        Insert: {
          course_id?: string | null
          created_from_access_request_id?: string | null
          profile_id?: string | null
        }
        Update: {
          course_id?: string | null
          created_from_access_request_id?: string | null
          profile_id?: string | null
        }
        Relationships: []
      }
      assignment_submission_details: {
        Row: {
          answer_available: boolean | null
          assignment_id: string
          assignment_key: string
          assignment_version: string
          attempt_number: number | null
          automatic_points_awarded_denominator: number
          automatic_points_awarded_numerator: number
          completion_source:
            Database["private"]["Enums"]["assignment_completion_source"] | null
          course_id: string
          current_completed: boolean | null
          current_points_awarded_denominator: number | null
          current_points_awarded_numerator: number | null
          generation_id: string
          grading_mode: Database["private"]["Enums"]["assignment_grading_mode"]
          profile_id: string
          review_completed: boolean | null
          review_credit_denominator: number | null
          review_credit_numerator: number | null
          review_event_id: number | null
          review_feedback: string | null
          review_points_awarded_denominator: number | null
          review_points_awarded_numerator: number | null
          reviewed_at: string | null
          reviewer_profile_id: string | null
          reviewer_role:
            Database["private"]["Enums"]["course_membership_role"] | null
          submission_id: string
          submitted_answer: string | null
          submitted_at: string
          subpart_key: string
          verdict: Database["private"]["Enums"]["assignment_submission_verdict"]
        }
        ComputedFields: never
        Relationships: [
          {
            foreignKeyName: "assignment_submissions_membership_fkey"
            columns: ["course_id", "profile_id"]
            isOneToOne: false
            referencedRelation: "active_learners"
            referencedColumns: ["course_id", "profile_id"]
          },
        ]
      }
      auth_identities: {
        Row: {
          created_at: string | null
          id: string
          identity_data: NonNullable<Json>
          provider: string
          provider_id: string
          updated_at: string | null
          user_id: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string | null
          id?: string | null
          identity_data?: Json | null
          provider?: string | null
          provider_id?: string | null
          updated_at?: string | null
          user_id?: string | null
        }
        Update: {
          created_at?: string | null
          id?: string | null
          identity_data?: Json | null
          provider?: string | null
          provider_id?: string | null
          updated_at?: string | null
          user_id?: string | null
        }
        Relationships: []
      }
      auth_users: {
        Row: {
          created_at: string | null
          deleted_at: string | null
          id: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string | null
          deleted_at?: string | null
          id?: string | null
        }
        Update: {
          created_at?: string | null
          deleted_at?: string | null
          id?: string | null
        }
        Relationships: []
      }
    }
    Functions: {
      activate_course_membership_from_request: {
        Args: { p_access_request_id: string; p_reason: string }
        Returns: undefined
      }
      add_course_membership: {
        Args: {
          p_actor_profile_id: string
          p_course_id: string
          p_profile_id: string
          p_reason: string
          p_role: Database["private"]["Enums"]["course_membership_role"]
        }
        Returns: undefined
      }
      add_rational: {
        Args: {
          p_denominator: number
          p_numerator: number
          p_state: Database["private"]["CompositeTypes"]["rational_value"]
        }
        Returns: Database["private"]["CompositeTypes"]["rational_value"]
        SetofOptions: {
          from: "*"
          to: "rational_value"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      admit_challenge_connection: {
        Args: {
          p_process_generation: string
          p_session_id: string
          p_token_digest: string
        }
        Returns: {
          admitted: boolean
          endpoint_generation: string
          endpoint_id: string
          expected_peer_uid: number
          hard_deadline_at: string
          idle_timeout_seconds: number
          max_input_bytes: number
          max_output_bytes: number
          policy_revision: number
          result_code: string
          retry_at: string
          session_id: string
          unix_socket_path: string
        }[]
      }
      advance_open_course_offerings_to_release: {
        Args: { p_course_definition_release_id: string }
        Returns: number
      }
      assignment_download_object_name: {
        Args: {
          p_generation_id: string
          p_object_digest: string
          p_output_key: string
        }
        Returns: string
      }
      assignment_generation_instance_prerequisites_complete: {
        Args: { p_generation_id: string }
        Returns: boolean
      }
      assignment_hmac_digest: {
        Args: { p_normalized_answer: string; p_pepper_key_id: string }
        Returns: string
      }
      assignment_instance_control_result: {
        Args: { p_control_operation_id: string; p_profile_id: string }
        Returns: {
          completed_at: string
          control_kind: Database["private"]["Enums"]["assignment_instance_control_kind"]
          control_operation_id: string
          control_status: Database["private"]["Enums"]["assignment_instance_control_status"]
          generation_id: string
          instance_id: string
          instance_state: Database["private"]["Enums"]["assignment_instance_state"]
          requested_at: string
          successor_generation_id: string
          successor_generation_status: Database["private"]["Enums"]["assignment_generation_status"]
        }[]
      }
      assignment_progress_status: {
        Args: {
          p_has_activity: boolean
          p_required_completed: number
          p_required_total: number
        }
        Returns: Database["private"]["Enums"]["assignment_progress_status"]
      }
      assignment_queue_delivery: {
        Args: {
          p_action: string
          p_operation_id: string
          p_queue: string
          p_visibility?: number
        }
        Returns: boolean
      }
      assignment_required_answers_complete: {
        Args: { p_assignment_id: string; p_profile_id: string }
        Returns: boolean
      }
      assignment_submission_fingerprint: {
        Args: { p_answer: string; p_context: string; p_pepper_key_id: string }
        Returns: string
      }
      assignment_subpart_scores: {
        Args: {
          p_assignment_id?: string
          p_course_id: string
          p_profile_id: string
        }
        Returns: {
          assignment_id: string
          available_points_denominator: number
          available_points_numerator: number
          bookmarked: boolean
          completed: boolean
          completion_source: Database["private"]["Enums"]["assignment_completion_source"]
          earned_points_denominator: number
          earned_points_numerator: number
          generation_locked: boolean
          has_activity: boolean
          is_required: boolean
          subpart_id: string
          subpart_key: unknown
          subpart_type: Database["private"]["Enums"]["assignment_subpart_type"]
          weight: number
        }[]
      }
      assignment_version_satisfies_range: {
        Args: { p_range: unknown; p_version: unknown }
        Returns: boolean
      }
      assignment_version_subpart_points: {
        Args: {
          p_assignment_version_id: string
          p_credit_denominator: number
          p_credit_numerator: number
          p_subpart_id: string
        }
        Returns: Database["private"]["CompositeTypes"]["rational_value"]
        SetofOptions: {
          from: "*"
          to: "rational_value"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      backfill_assignment_ingress_policies: {
        Args: { p_after_assignment_id?: string; p_limit?: number }
        Returns: {
          last_assignment_id: string
          processed: number
        }[]
      }
      backfill_learner_challenge_credentials: {
        Args: { p_after_profile_id?: string; p_limit?: number }
        Returns: {
          last_profile_id: string
          processed: number
        }[]
      }
      bind_ingress_worker_endpoint: {
        Args: { p_endpoint_id: string; p_ingress_host_id: string }
        Returns: undefined
      }
      bind_instance_worker_offering: {
        Args: { p_course_id: string; p_worker_host_id: string }
        Returns: string
      }
      branch_course_offering: {
        Args: {
          p_code: string
          p_course_definition_release_id: string
          p_ends_at?: string
          p_external_url?: string
          p_membership_verification?: Database["private"]["Enums"]["course_membership_verification"]
          p_offering_key: string
          p_owner_profile_id: string
          p_starts_at?: string
        }
        Returns: string
      }
      build_course_repository_name: {
        Args: { p_offering_key: string; p_user_handle: string }
        Returns: string
      }
      can_download_assignment_object: {
        Args: { p_bucket_id: string; p_object_name: string }
        Returns: boolean
      }
      can_upload_assignment_download_object: {
        Args: { p_bucket_id: string; p_object_name: string }
        Returns: boolean
      }
      cancel_assignment_instance_generation: {
        Args: { p_generation_id: string; p_reason: string }
        Returns: undefined
      }
      challenge_execution_eligible: {
        Args: {
          p_assignment_id: string
          p_course_id: string
          p_now?: string
          p_profile_id: string
        }
        Returns: boolean
      }
      claim_assignment_artifact_build: {
        Args: {
          p_lease_seconds?: number
          p_operation_id: string
          p_process_generation: string
        }
        Returns: {
          assignment_id: string
          assignment_version: string
          backend: string
          generation_id: string
          lease_expires_at: string
          lease_token: string
          operation_id: string
          process_generation: string
        }[]
      }
      claim_assignment_instance_cleanup: {
        Args: {
          p_control_operation_id: string
          p_lease_seconds?: number
          p_process_generation: string
        }
        Returns: {
          control_kind: string
          control_operation_id: string
          generation_id: string
          instance_id: string
          instance_incarnation: string
          lease_expires_at: string
          lease_token: string
          process_generation: string
          successor_generation_id: string
        }[]
      }
      claim_assignment_instance_provision: {
        Args: {
          p_lease_seconds?: number
          p_operation_id: string
          p_process_generation: string
        }
        Returns: {
          assignment_id: string
          assignment_version: string
          expires_at: string
          generation_id: string
          instance_id: string
          instance_incarnation: string
          operation_id: string
          provision_lease_token: string
          provisioning_deadline_at: string
        }[]
      }
      claim_course_repository_provisioning: {
        Args: {
          p_course_id?: string
          p_limit?: number
          p_profile_id?: string
          p_provider_kind?: string
        }
        Returns: {
          access_request_id: string
          attempt_count: unknown
          course_id: string
          external_group_handle: unknown
          external_group_id: unknown
          external_repository_id: unknown
          external_repository_url: string
          external_user_handle: string
          external_user_id: unknown
          lease_token: string
          offering_key: unknown
          profile_id: string
          provider_issuer: unknown
          provider_kind: string
          repository_name: string
          repository_template_name: unknown
          repository_template_owner: unknown
        }[]
      }
      claim_external_invitation: {
        Args: {
          p_course_id?: string
          p_profile_id?: string
          p_provider_kind: string
        }
        Returns: {
          course_id: string
          invitation_method: string
          message_id: number
          profile_id: string
          receipt: number
        }[]
      }
      claim_external_platform_webhook: {
        Args: { p_provider_kind: unknown }
        Returns: {
          action: string
          attempt_count: unknown
          delivery_id: string
          event_name: string
          lease_token: string
          payload: Json
          provider_kind: string
        }[]
      }
      claim_next_assignment_work: {
        Args: {
          p_lease_seconds?: number
          p_operation_kind: string
          p_process_generation: string
        }
        Returns: {
          claim: Json
          operation_id: string
          operation_kind: string
        }[]
      }
      claim_worker_challenge_session: {
        Args: { p_process_generation: string; p_session_id: string }
        Returns: {
          claimed: boolean
          expected_ingress_peer_uid: number
          hard_deadline_at: string
          idle_timeout_seconds: number
          instance_id: string
          instance_incarnation: string
          max_input_bytes: number
          max_output_bytes: number
          result_code: string
          service_name: string
          worker_lease_expires_at: string
        }[]
      }
      close_challenge_sessions: {
        Args: { p_process_generation: string; p_reports: Json }
        Returns: {
          session_id: string
          state: Database["private"]["Enums"]["challenge_ingress_session_state"]
        }[]
      }
      complete_assignment_artifact_build: {
        Args: {
          p_artifact_digest: string
          p_artifact_ref: string
          p_lease_token: string
          p_operation_id: string
        }
        Returns: {
          artifact_digest: string
          generation_id: string
          generation_status: string
          operation_id: string
          operation_status: string
          slot: string
        }[]
      }
      complete_assignment_instance_cleanup: {
        Args: {
          p_control_operation_id: string
          p_instance_id: string
          p_instance_incarnation: string
          p_lease_token: string
        }
        Returns: {
          control_kind: string
          control_operation_id: string
          control_status: string
          generation_id: string
          instance_id: string
          instance_state: string
          successor_generation_id: string
        }[]
      }
      complete_assignment_instance_provision: {
        Args: {
          p_connection_host?: string
          p_connection_port?: number
          p_connection_protocol?: string
          p_instance_id: string
          p_instance_incarnation: string
          p_operation_id: string
          p_provider_instance_ref: string
          p_provision_lease_token: string
        }
        Returns: {
          connection_host: string
          connection_port: number
          connection_protocol: string
          expires_at: string
          generation_id: string
          generation_status: string
          instance_id: string
          instance_incarnation: string
          instance_state: string
          operation_id: string
          operation_status: string
          provider_instance_ref: string
          slot: string
        }[]
      }
      complete_course_repository_provisioning: {
        Args: {
          p_course_id: string
          p_external_repository_id: string
          p_external_repository_url: string
          p_lease_token: string
          p_profile_id: string
          p_repository_name: string
        }
        Returns: undefined
      }
      complete_external_invitation: {
        Args: {
          p_course_id: string
          p_error: string
          p_invitation_id: string
          p_member_login: string
          p_message_id: number
          p_profile_id: string
          p_receipt: number
          p_retryable: boolean
        }
        Returns: undefined
      }
      complete_external_platform_webhook: {
        Args: {
          p_delivery_id: unknown
          p_lease_token: string
          p_provider_kind: unknown
        }
        Returns: undefined
      }
      configure_assignment_instance_capacity: {
        Args: {
          p_global_resource_limit: number
          p_max_absolute_lifetime_seconds: number
          p_max_concurrent_provisioning: number
          p_max_lifetime_seconds: number
          p_provisioning_timeout_seconds: number
        }
        Returns: undefined
      }
      configure_github_course_definition: {
        Args: {
          p_course_definition_key: string
          p_external_group_handle: string
          p_external_group_id: string
          p_invitation_email_domain?: string
          p_repository_template_name: string
          p_repository_template_owner: string
        }
        Returns: undefined
      }
      confirm_external_course_access: {
        Args: {
          p_course_id: string
          p_external_group_handle: string
          p_external_group_id: string
          p_external_invitation_id: string
          p_external_user_handle: string
          p_external_user_id: string
          p_profile_id: string
        }
        Returns: undefined
      }
      consume_assignment_request_limit: {
        Args: {
          p_assignment_id?: string
          p_consume?: boolean
          p_profile_id: string
        }
        Returns: undefined
      }
      course_access_state: {
        Args: { p_course_id: string; p_profile_id: string }
        Returns:
          | "requestable"
          | "enrollment_closed"
          | "pending"
          | "awaiting_external_access"
          | "active"
          | "suspended"
          | "revoked"
      }
      current_challenge_relay_side: {
        Args: Record<PropertyKey, never>
        Returns: string
      }
      current_ingress_host_id: {
        Args: Record<PropertyKey, never>
        Returns: string
      }
      current_profile_id: { Args: Record<PropertyKey, never>; Returns: string }
      current_worker_host_id: {
        Args: Record<PropertyKey, never>
        Returns: string
      }
      effective_assignment_deadline: {
        Args: {
          p_assignment_id: string
          p_course_id: string
          p_profile_id: string
        }
        Returns: string
      }
      effective_assignment_group_deadline: {
        Args: {
          p_assignment_group_id: string
          p_course_id: string
          p_profile_id: string
        }
        Returns: string
      }
      emit_assignment_instance_cleanup: {
        Args: { p_control_operation_id: string; p_delay_seconds?: number }
        Returns: undefined
      }
      end_challenge_assignment_execution: {
        Args: {
          p_assignment_id: string
          p_profile_id: string
          p_reason: string
        }
        Returns: undefined
      }
      enqueue_assignment_generation_operation: {
        Args: { p_generation_id: string }
        Returns: string
      }
      enqueue_assignment_operation: {
        Args: {
          p_generation_id: string
          p_operation_kind: Database["private"]["Enums"]["assignment_generation_operation_kind"]
        }
        Returns: string
      }
      enqueue_course_repository_provisioning: {
        Args: { p_course_id: string; p_profile_id: string }
        Returns: boolean
      }
      ensure_assignment_instance_cleanup: {
        Args: { p_delay_seconds?: number; p_instance_id: string }
        Returns: string
      }
      ensure_auth_user_profile: {
        Args: { p_auth_user_id: string }
        Returns: string
      }
      ensure_learner_challenge_credential: {
        Args: { p_profile_id: string }
        Returns: number
      }
      fail_assignment_artifact_build: {
        Args: {
          p_lease_token: string
          p_operation_id: string
          p_reason: string
        }
        Returns: {
          generation_id: string
          generation_status: string
          operation_id: string
          operation_status: string
        }[]
      }
      fail_assignment_instance_provision: {
        Args: {
          p_instance_id: string
          p_instance_incarnation: string
          p_operation_id: string
          p_provision_lease_token: string
          p_reason: string
        }
        Returns: {
          generation_id: string
          generation_status: string
          instance_id: string
          instance_state: string
          operation_id: string
          operation_status: string
        }[]
      }
      finish_work: {
        Args: {
          p_delay?: number
          p_message_id: number
          p_queue: string
          p_receipt: number
        }
        Returns: boolean
      }
      get_assignment_work_input: {
        Args: { p_lease_token: string; p_operation_id: string }
        Returns: {
          assignment_key: string
          assignment_version: string
          backend: string
          course_definition_key: string
          generation_id: string
          image_digest: string
          image_ref: string
          input_schema_version: number
          source_digest: string
          source_ref: string
        }[]
      }
      has_course_role: {
        Args: {
          p_course_id: string
          p_roles: Database["private"]["Enums"]["course_membership_role"][]
        }
        Returns: boolean
      }
      holds_worker_lease:
        | {
            Args: {
              p_host: Omit<
                Database["private"]["Tables"]["worker_hosts"]["Row"],
                Database["private"]["Tables"]["worker_hosts"]["ComputedFields"]
              >
              p_lease_token: string
              p_leased: Omit<
                Database["private"]["Tables"]["assignment_generation_operations"]["Row"],
                Database["private"]["Tables"]["assignment_generation_operations"]["ComputedFields"]
              >
            }
            Returns: boolean
          }
        | {
            Args: {
              p_host: Omit<
                Database["private"]["Tables"]["worker_hosts"]["Row"],
                Database["private"]["Tables"]["worker_hosts"]["ComputedFields"]
              >
              p_lease_token: string
              p_leased: Omit<
                Database["private"]["Tables"]["assignment_instance_control_operations"]["Row"],
                Database["private"]["Tables"]["assignment_instance_control_operations"]["ComputedFields"]
              >
            }
            Returns: boolean
          }
      jsonb_is_nonnegative_integer: {
        Args: { p_value: Json }
        Returns: boolean
      }
      jsonb_matches_object_shape: {
        Args: { p_optional?: Json; p_required: Json; p_value: Json }
        Returns: boolean
      }
      list_external_course_access_to_reconcile: {
        Args: Record<PropertyKey, never>
        Returns: {
          access_request_id: string
          course_id: string
          expected_external_group_handle: unknown
          expected_external_group_id: unknown
          external_email: unknown
          external_invitation_id: unknown
          external_user_handle: string
          external_user_id: unknown
          invitation_expired: boolean
          invitation_method: Database["private"]["Enums"]["external_invitation_method"]
          invitation_target: unknown
          offering_key: string
          profile_id: string
          provider_issuer: unknown
          provider_kind: string
          state: Database["private"]["Enums"]["external_course_access_state"]
        }[]
      }
      lock_assignment_execution: {
        Args: {
          p_course_id: string
          p_profile_id: string
          p_require_active?: boolean
        }
        Returns: undefined
      }
      lock_assignment_operation: {
        Args: { p_operation_id: string }
        Returns: {
          assignment_id: string
          attempt_count: number
          cancelled_at: string | null
          claimed_at: string | null
          completed_at: string | null
          course_id: string
          failed_at: string | null
          generation_id: string
          lease_expires_at: string | null
          lease_token: string | null
          operation_id: string
          operation_kind: Database["private"]["Enums"]["assignment_generation_operation_kind"]
          process_generation: string | null
          profile_id: string
          requested_at: string
          status: Database["private"]["Enums"]["assignment_generation_operation_status"]
          terminal_reason: string | null
          worker_host_id: string | null
        }
        SetofOptions: {
          from: "*"
          to: "assignment_generation_operations"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      lock_work: {
        Args: { p_message_id: number; p_queue: string; p_receipt: number }
        Returns: boolean
      }
      new_challenge_ticket: {
        Args: Record<PropertyKey, never>
        Returns: {
          token: string
          token_digest: string
        }[]
      }
      normalize_assignment_answer: {
        Args: {
          p_answer: string
          p_normalizer: Database["private"]["Enums"]["assignment_normalizer"]
        }
        Returns: string
      }
      parse_assignment_subpart_input: {
        Args: { p_value: Json }
        Returns: Database["private"]["CompositeTypes"]["assignment_subpart_input"]
        SetofOptions: {
          from: "*"
          to: "assignment_subpart_input"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      parse_exact_fraction_input: {
        Args: { p_value: Json }
        Returns: Database["private"]["CompositeTypes"]["exact_fraction_input"]
        SetofOptions: {
          from: "*"
          to: "exact_fraction_input"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      provision_live_course_offering: {
        Args: {
          p_code: string
          p_course_definition_key: string
          p_ends_at?: string
          p_external_url?: string
          p_membership_verification?: Database["private"]["Enums"]["course_membership_verification"]
          p_offering_key: string
          p_owner_auth_user_id: string
          p_starts_at?: string
          p_status?: Database["private"]["Enums"]["course_offering_status"]
        }
        Returns: string
      }
      publish_assignment_ingress_policy: {
        Args: { p_assignment_id: string; p_override?: Json }
        Returns: number
      }
      publish_assignment_release: {
        Args: {
          p_assignments: Json
          p_course_route_key: string
          p_expected_release_id: string
          p_release_id: string
        }
        Returns: number
      }
      publish_course_offering_assignments: {
        Args: { p_assignments: Json; p_course_route_key: string }
        Returns: number
      }
      publish_course_release_assignments: {
        Args: { p_assignments: Json; p_course_definition_release_id: string }
        Returns: number
      }
      purge_assignment_submission_answers: {
        Args: { p_limit?: number }
        Returns: number
      }
      purge_external_platform_webhook_events: {
        Args: { p_retention?: string }
        Returns: number
      }
      read_work: {
        Args: { p_filter?: Json; p_queue: string }
        Returns: {
          message_id: number
          payload: Json
          receipt: number
        }[]
      }
      reap_challenge_ingress_sessions: {
        Args: { p_assignment_id: string; p_now?: string; p_profile_id: string }
        Returns: number
      }
      reconcile_auth_identities: {
        Args: Record<PropertyKey, never>
        Returns: {
          auth_identity_id: string
          detail: string
          status: string
        }[]
      }
      reconcile_auth_users: {
        Args: Record<PropertyKey, never>
        Returns: {
          action: string
          auth_user_id: string
          profile_id: string
        }[]
      }
      record_course_membership_event: {
        Args: {
          p_actor_profile_id: string
          p_course_id: string
          p_new_role: Database["private"]["Enums"]["course_membership_role"]
          p_new_status: Database["private"]["Enums"]["course_membership_status"]
          p_previous_role: Database["private"]["Enums"]["course_membership_role"]
          p_previous_status: Database["private"]["Enums"]["course_membership_status"]
          p_profile_id: string
          p_reason: string
        }
        Returns: undefined
      }
      record_course_repository_provisioning_failure: {
        Args: {
          p_course_id: string
          p_error_code: string
          p_lease_token: string
          p_profile_id: string
          p_retryable: boolean
        }
        Returns: undefined
      }
      record_external_course_access_check_failure: {
        Args: {
          p_course_id: string
          p_failure_code: string
          p_profile_id: string
        }
        Returns: undefined
      }
      record_external_course_access_invitation: {
        Args: {
          p_course_id: string
          p_external_invitation_id: string
          p_invitation_method: Database["private"]["Enums"]["external_invitation_method"]
          p_invitation_target: string
          p_profile_id: string
        }
        Returns: undefined
      }
      record_external_course_access_membership_absence: {
        Args: { p_course_id: string; p_profile_id: string }
        Returns: boolean
      }
      record_external_course_access_status: {
        Args: {
          p_course_id: string
          p_failure_code?: string
          p_profile_id: string
          p_state: Database["private"]["Enums"]["external_course_access_state"]
        }
        Returns: undefined
      }
      reduce_rational: {
        Args: { p_denominator: number; p_numerator: number }
        Returns: Database["private"]["CompositeTypes"]["rational_value"]
        SetofOptions: {
          from: "*"
          to: "rational_value"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      register_assignment_definition: {
        Args: { p_assignment_key: string; p_course_definition_key: string }
        Returns: string
      }
      register_assignment_generation_output: {
        Args: {
          p_download_name?: string
          p_instruction_data?: Json
          p_lease_token: string
          p_media_type?: string
          p_object_digest?: string
          p_object_ref?: string
          p_operation_id: string
          p_output_key: string
          p_output_kind: string
          p_size_bytes?: number
        }
        Returns: string
      }
      register_assignment_verifier_pepper: {
        Args: { p_vault_secret_id: string }
        Returns: string
      }
      register_assignment_version: {
        Args: {
          p_assignment_definition_id: string
          p_assignment_version: string
          p_backend: Database["private"]["Enums"]["assignment_backend"]
          p_content_digest?: string
          p_points_denominator?: number
          p_points_numerator: number
          p_required_capabilities?: unknown[]
          p_required_labels?: Json
        }
        Returns: string
      }
      register_assignment_version_subpart: {
        Args: {
          p_allow_generated_answer_reuse?: boolean
          p_assignment_version_id: string
          p_grading_mode?: Database["private"]["Enums"]["assignment_grading_mode"]
          p_is_required?: boolean
          p_max_answer_bytes?: number
          p_normalizer?: Database["private"]["Enums"]["assignment_normalizer"]
          p_subpart_key: string
          p_subpart_type: Database["private"]["Enums"]["assignment_subpart_type"]
          p_verifier_kind?: Database["private"]["Enums"]["assignment_verifier_kind"]
          p_weight?: number
        }
        Returns: string
      }
      register_course_definition_release: {
        Args: {
          p_artifact_ref: string
          p_course_definition_key: string
          p_course_release_digest: string
          p_source_commit_sha: string
        }
        Returns: string
      }
      register_generated_assignment_verifier: {
        Args: {
          p_expected_answer: string
          p_lease_token: string
          p_operation_id: string
          p_pepper_key_id: string
          p_subpart_key: string
        }
        Returns: string
      }
      register_ingress_host: {
        Args: {
          p_database_login_role: unknown
          p_expected_peer_uid: number
          p_host_label: string
          p_ingress_host_id: string
        }
        Returns: string
      }
      register_shared_assignment_verifier: {
        Args: {
          p_assignment_version_id: string
          p_expected_answer: string
          p_pepper_key_id: string
          p_subpart_key: string
        }
        Returns: string
      }
      register_worker_assignment_support: {
        Args: {
          p_assignment_backend: Database["private"]["Enums"]["assignment_backend"]
          p_assignment_version_range: string
          p_capabilities?: unknown[]
          p_labels?: Json
          p_worker_host_id: string
        }
        Returns: undefined
      }
      register_worker_host: {
        Args: {
          p_course_id?: string
          p_database_login_role: unknown
          p_host_label: string
          p_worker_host_id: string
          p_worker_kind: Database["private"]["Enums"]["worker_kind"]
        }
        Returns: string
      }
      register_worker_ingress_endpoint: {
        Args: {
          p_enabled?: boolean
          p_endpoint_generation: string
          p_endpoint_id: string
          p_expected_peer_uid?: number
          p_remote_host?: string
          p_remote_peer_identity?: string
          p_remote_port?: number
          p_transport: Database["private"]["Enums"]["ingress_transport_kind"]
          p_unix_socket_path?: string
          p_worker_host_id: string
        }
        Returns: string
      }
      renew_assignment_artifact_build: {
        Args: {
          p_lease_seconds?: number
          p_lease_token: string
          p_operation_id: string
        }
        Returns: string
      }
      renew_assignment_instance_cleanup: {
        Args: {
          p_control_operation_id: string
          p_lease_seconds?: number
          p_lease_token: string
        }
        Returns: string
      }
      renew_assignment_instance_provision: {
        Args: {
          p_lease_seconds?: number
          p_operation_id: string
          p_provision_lease_token: string
        }
        Returns: string
      }
      renew_challenge_sessions: {
        Args: { p_process_generation: string; p_reports: Json }
        Returns: {
          hard_deadline_at: string
          idle_timeout_seconds: number
          lease_expires_at: string
          max_input_bytes: number
          max_output_bytes: number
          renewed: boolean
          result_code: string
          session_id: string
        }[]
      }
      report_identity_anomalies: {
        Args: Record<PropertyKey, never>
        Returns: {
          anomaly: string
          auth_identity_id: string
          auth_user_id: string
          detail: string
          profile_id: string
        }[]
      }
      repository_provisioning_identity: {
        Args: {
          p_course_id: string
          p_lease_token: string
          p_profile_id: string
        }
        Returns: string
      }
      request_auth_user_id: {
        Args: Record<PropertyKey, never>
        Returns: string
      }
      require_course: {
        Args: {
          p_course_route_key: string
          p_roles: Database["private"]["Enums"]["course_membership_role"][]
        }
        Returns: string
      }
      require_worker_host: {
        Args: {
          p_process_generation?: string
          p_worker_kind: Database["private"]["Enums"]["worker_kind"]
        }
        Returns: {
          course_id: string | null
          created_at: string
          current_process_generation: string | null
          database_login_role: unknown
          host_label: string
          last_seen_at: string | null
          status: Database["private"]["Enums"]["worker_host_status"]
          updated_at: string
          worker_host_id: string
          worker_kind: Database["private"]["Enums"]["worker_kind"]
        }
        SetofOptions: {
          from: "*"
          to: "worker_hosts"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      send_learner_activity_broadcast: {
        Args: { p_event_id: number; p_profile_id: string }
        Returns: undefined
      }
      send_work: {
        Args: { p_delay_seconds?: number; p_message: Json; p_queue: string }
        Returns: number
      }
      set_worker_ingress_endpoint_enabled: {
        Args: {
          p_enabled: boolean
          p_endpoint_id: string
          p_expected_generation: string
        }
        Returns: string
      }
      start_external_course_access: {
        Args: { p_request_id: string }
        Returns: undefined
      }
      start_ingress_process: {
        Args: { p_process_generation: string }
        Returns: string
      }
      start_worker_process: {
        Args: { p_process_generation: string }
        Returns: string
      }
      sync_auth_identity: { Args: { p_identity_id: string }; Returns: string }
      transfer_course_ownership: {
        Args: {
          p_actor_profile_id: string
          p_course_id: string
          p_new_owner_profile_id: string
          p_reason: string
        }
        Returns: undefined
      }
      transition_course_membership: {
        Args: {
          p_actor_profile_id: string
          p_course_id: string
          p_new_role: Database["private"]["Enums"]["course_membership_role"]
          p_new_status: Database["private"]["Enums"]["course_membership_status"]
          p_profile_id: string
          p_reason: string
        }
        Returns: undefined
      }
      unique_active_profile_identifier: {
        Args: {
          p_issuer: string
          p_kind: Database["private"]["Enums"]["profile_identifier_kind"]
          p_profile_id: string
        }
        Returns: string
      }
      upsert_verified_identifier: {
        Args: {
          p_issuer: string
          p_kind: Database["private"]["Enums"]["profile_identifier_kind"]
          p_normalized_value: string
          p_profile_id: string
          p_provider_identity_id: string
          p_scheme_version: number
          p_source_auth_user_id: string
          p_verified_at: string
        }
        Returns: string
      }
      valid_assignment_capabilities: {
        Args: { p_capabilities: unknown[] }
        Returns: boolean
      }
      valid_assignment_labels: { Args: { p_labels: Json }; Returns: boolean }
      valid_assignment_semver: { Args: { p_value: string }; Returns: boolean }
      valid_assignment_semver_range: {
        Args: { p_range: string }
        Returns: boolean
      }
      valid_assignment_subpart_contract: {
        Args: {
          p_grading_mode?: Database["private"]["Enums"]["assignment_grading_mode"]
          p_max_answer_bytes: number
          p_normalizer: Database["private"]["Enums"]["assignment_normalizer"]
          p_type: Database["private"]["Enums"]["assignment_subpart_type"]
          p_verifier_kind: Database["private"]["Enums"]["assignment_verifier_kind"]
          p_weight: number
        }
        Returns: boolean
      }
      valid_credit_rational: {
        Args: { p_denominator: number; p_numerator: number }
        Returns: boolean
      }
      valid_reduced_fraction: {
        Args: { p_denominator: number; p_numerator: number }
        Returns: boolean
      }
      valid_reduced_rational: {
        Args: { p_denominator: number; p_numerator: number }
        Returns: boolean
      }
      valid_sha256_hex: { Args: { p_value: string }; Returns: boolean }
      valid_worker_lease_seconds: {
        Args: { p_lease_seconds: number }
        Returns: boolean
      }
      weighted_points: {
        Args: {
          p_credit_denominator: number
          p_credit_numerator: number
          p_points_denominator: number
          p_points_numerator: number
          p_total_weight: number
          p_weight: number
        }
        Returns: Database["private"]["CompositeTypes"]["rational_value"]
        SetofOptions: {
          from: "*"
          to: "rational_value"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      worker_supports_assignment_version: {
        Args: { p_version_id: string; p_worker_host_id: string }
        Returns: boolean
      }
    }
    Enums: {
      assignment_availability: "draft" | "enabled" | "disabled"
      assignment_backend: "static" | "artifact" | "instance"
      assignment_completion_source:
        "bookmark" | "verification" | "manual_review"
      assignment_generation_operation_kind:
        "build_assignment_artifact" | "provision_instance"
      assignment_generation_operation_status:
        "queued" | "claimed" | "completed" | "failed" | "cancelled"
      assignment_generation_output_kind: "download" | "instruction_data"
      assignment_generation_slot: "current" | "pending"
      assignment_generation_status:
        "pending" | "ready" | "failed" | "cancelled" | "superseded"
      assignment_grading_event_kind: "award" | "revoke" | "restore" | "review"
      assignment_grading_mode: "automatic" | "manual"
      assignment_instance_control_kind: "stop" | "restart"
      assignment_instance_control_status:
        "queued" | "claimed" | "completed" | "cancelled"
      assignment_instance_state:
        "provisioning" | "ready" | "cleanup_pending" | "stopped"
      assignment_normalizer: "exact-v1" | "trim-v1"
      assignment_progress_source: "verification" | "manual_review"
      assignment_progress_status: "not_started" | "in_progress" | "completed"
      assignment_submission_verdict:
        | "correct"
        | "incorrect"
        | "invalid_format"
        | "verifier_error"
        | "submitted_for_review"
      assignment_subpart_type: "learner_answer" | "shared_answer" | "bookmark"
      assignment_verifier_algorithm: "hmac-sha256-v1"
      assignment_verifier_kind: "shared" | "generated"
      assignment_verifier_pepper_status: "active" | "retired"
      challenge_ingress_session_state:
        "reserved" | "active" | "closing" | "closed"
      course_access_authorization_status:
        "preauthorized" | "not_preauthorized" | "unverified"
      course_access_decision_source: "owner" | "allowlist"
      course_membership_event_kind: "created" | "transitioned"
      course_membership_revocation_source: "course_staff" | "external_provider"
      course_membership_role: "owner" | "instructor" | "learner"
      course_membership_status: "active" | "suspended" | "revoked"
      course_membership_verification: "external_membership" | "approval_only"
      course_offering_status: "draft" | "published" | "archived"
      course_roster_allowlist_status: "active" | "revoked"
      external_course_access_state:
        | "not_started"
        | "invitation_pending"
        | "sso_required"
        | "active"
        | "failed"
        | "revoked"
      external_invitation_method: "email" | "external_user_id"
      external_platform_webhook_state:
        "queued" | "processing" | "processed" | "blocked"
      ingress_host_status: "active" | "draining" | "disabled"
      ingress_transport_kind: "local_unix" | "remote_mtls"
      learner_activity_kind:
        | "artifact_ready"
        | "instance_ready"
        | "repository_ready"
        | "course_access_granted"
        | "assignment_completed"
      profile_identifier_kind:
        | "email"
        | "external_user_id"
        | "external_user_handle"
        | "student_identifier"
      repository_provisioning_state:
        "queued" | "provisioning" | "retry_wait" | "ready" | "blocked"
      worker_host_status: "active" | "draining" | "disabled"
      worker_kind: "artifact_builder" | "instance_worker"
    }
    CompositeTypes: {
      assignment_subpart_input: {
        subpart_key: unknown
        subpart_type:
          Database["private"]["Enums"]["assignment_subpart_type"] | null
        weight: unknown
        is_required: boolean | null
        grading_mode:
          Database["private"]["Enums"]["assignment_grading_mode"] | null
        normalizer: Database["private"]["Enums"]["assignment_normalizer"] | null
        verifier_kind:
          Database["private"]["Enums"]["assignment_verifier_kind"] | null
        max_answer_bytes: unknown
        shared_answer: string | null
        pepper_id: string | null
        allow_generated_answer_reuse: boolean | null
      }
      exact_fraction_input: {
        numerator: unknown
        denominator: unknown
      }
      rational_value: {
        numerator: number | null
        denominator: number | null
      }
    }
  }
}

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">

type DefaultSchema = DatabaseWithoutInternals[Extract<
  keyof Database,
  "private"
>]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] &
        DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] &
        DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R
      }
      ? R
      : never
    : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    keyof DefaultSchema["Tables"] | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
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
    keyof DefaultSchema["Tables"] | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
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
    keyof DefaultSchema["Enums"] | { schema: keyof DatabaseWithoutInternals },
  EnumName extends (DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never) = never,
> = DefaultSchemaEnumNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends (PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never) = never,
> = PublicCompositeTypeNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never

export const Constants = {
  private: {
    Enums: {
      assignment_availability: ["draft", "enabled", "disabled"],
      assignment_backend: ["static", "artifact", "instance"],
      assignment_completion_source: [
        "bookmark",
        "verification",
        "manual_review",
      ],
      assignment_generation_operation_kind: [
        "build_assignment_artifact",
        "provision_instance",
      ],
      assignment_generation_operation_status: [
        "queued",
        "claimed",
        "completed",
        "failed",
        "cancelled",
      ],
      assignment_generation_output_kind: ["download", "instruction_data"],
      assignment_generation_slot: ["current", "pending"],
      assignment_generation_status: [
        "pending",
        "ready",
        "failed",
        "cancelled",
        "superseded",
      ],
      assignment_grading_event_kind: ["award", "revoke", "restore", "review"],
      assignment_grading_mode: ["automatic", "manual"],
      assignment_instance_control_kind: ["stop", "restart"],
      assignment_instance_control_status: [
        "queued",
        "claimed",
        "completed",
        "cancelled",
      ],
      assignment_instance_state: [
        "provisioning",
        "ready",
        "cleanup_pending",
        "stopped",
      ],
      assignment_normalizer: ["exact-v1", "trim-v1"],
      assignment_progress_source: ["verification", "manual_review"],
      assignment_progress_status: ["not_started", "in_progress", "completed"],
      assignment_submission_verdict: [
        "correct",
        "incorrect",
        "invalid_format",
        "verifier_error",
        "submitted_for_review",
      ],
      assignment_subpart_type: ["learner_answer", "shared_answer", "bookmark"],
      assignment_verifier_algorithm: ["hmac-sha256-v1"],
      assignment_verifier_kind: ["shared", "generated"],
      assignment_verifier_pepper_status: ["active", "retired"],
      challenge_ingress_session_state: [
        "reserved",
        "active",
        "closing",
        "closed",
      ],
      course_access_authorization_status: [
        "preauthorized",
        "not_preauthorized",
        "unverified",
      ],
      course_access_decision_source: ["owner", "allowlist"],
      course_membership_event_kind: ["created", "transitioned"],
      course_membership_revocation_source: [
        "course_staff",
        "external_provider",
      ],
      course_membership_role: ["owner", "instructor", "learner"],
      course_membership_status: ["active", "suspended", "revoked"],
      course_membership_verification: ["external_membership", "approval_only"],
      course_offering_status: ["draft", "published", "archived"],
      course_roster_allowlist_status: ["active", "revoked"],
      external_course_access_state: [
        "not_started",
        "invitation_pending",
        "sso_required",
        "active",
        "failed",
        "revoked",
      ],
      external_invitation_method: ["email", "external_user_id"],
      external_platform_webhook_state: [
        "queued",
        "processing",
        "processed",
        "blocked",
      ],
      ingress_host_status: ["active", "draining", "disabled"],
      ingress_transport_kind: ["local_unix", "remote_mtls"],
      learner_activity_kind: [
        "artifact_ready",
        "instance_ready",
        "repository_ready",
        "course_access_granted",
        "assignment_completed",
      ],
      profile_identifier_kind: [
        "email",
        "external_user_id",
        "external_user_handle",
        "student_identifier",
      ],
      repository_provisioning_state: [
        "queued",
        "provisioning",
        "retry_wait",
        "ready",
        "blocked",
      ],
      worker_host_status: ["active", "draining", "disabled"],
      worker_kind: ["artifact_builder", "instance_worker"],
    },
  },
} as const
